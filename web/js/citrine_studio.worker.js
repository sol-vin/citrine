// =============================================================================
// Citrine Web Studio — Engine 1: Primary Studio WebAssembly Worker
// =============================================================================
// Runs `citrine_studio.wasm.gz` (Citrine PS2 compiler, R5900/MMI/GIF dissector,
// ISO9660 + UDF 1.02 DVD/CD builder, statically embedded FFmpeg 7.1.1, all 5
// PS2 asset conversion & inspection pipelines, and Opal TUI / CLI over PTY).
//
// Features:
//   - Instant warm boot from `CacheStorage` (`DecompressionStream('gzip')`)
//   - Direct OPFS `FileSystemSyncAccessHandle` streaming sink (`/opfs_out`) so
//     multi-hundred-MB / multi-GB `.ISO` builds write straight to disk with
//     < 8 MB RAM and export via zero-copy `FileHandle.getFile()`!
//   - Synchronous `Atomics.wait` + 8 MB `SharedArrayBuffer` pipe to
//     `citrine_tool_compiler.worker.js` for `{{ run("tools/*.cr") }}` macros
//   - `SharedArrayBuffer` Virtual PTY for interactive `xterm.js` & `citrine ui`
// =============================================================================

import {
  fetchBytesWithProgress,
  gunzipIfNeeded,
  isValidWasmBinary,
  loadWasmManifest,
  loadCachedArtifact,
  evaluateEmscriptenModuleFactory,
} from './wasm_loader.js';

const PTY_SEQ = 0;
const PTY_WRITE_HEAD = 1;
const PTY_READ_TAIL = 2;
const PTY_RAW_MODE = 3;
const PTY_ECHO_MODE = 4;
const PTY_COLS = 5;
const PTY_ROWS = 6;
const PTY_EOF_FLAG = 7;
const PTY_INTR_FLAG = 8;
const PTY_RING_OFFSET = 64;
const PTY_RING_MASK = 65535;

let studioInitPromise = null;
let studioMod = null;
let baseUrl = '';
let manifest = null;

// 8 MB SharedArrayBuffer streaming pipe for top-level sibling macro-tool worker
let toolLatchSab = null;
let toolXferSab = null;

// Active Virtual PTY state for CLI / Opal TUI invocations
let activePtyCtx = null;

// Active OPFS SyncAccessHandle sink for zero-RAM-copy `.ISO` streaming
let activeOpfsIsoSink = null;
let opfsDeviceRegistered = false;

// Ensure `asyncify.*` Wasm import stubs are always present on instantiation
const origStudioInstantiate = WebAssembly.instantiate.bind(WebAssembly);
WebAssembly.instantiate = function (source, imports) {
  if (imports && typeof imports === 'object' && !imports.asyncify) {
    imports.asyncify = {
      start_unwind() {},
      stop_unwind() {},
      start_rewind() {},
      stop_rewind() {},
    };
  }
  return origStudioInstantiate(source, imports);
};

function mkdirpSync(FS, dirPath) {
  const parts = String(dirPath).split('/').filter(Boolean);
  let cur = '';
  for (const p of parts) {
    cur += '/' + p;
    try { FS.mkdir(cur); } catch (_) {}
  }
}

function cleanDirSync(FS, dirPath) {
  let entries = [];
  try { entries = FS.readdir(dirPath); } catch (_) { return; }
  for (const name of entries) {
    if (name === '.' || name === '..') continue;
    const full = dirPath.replace(/\/+$/, '') + '/' + name;
    try {
      const st = FS.stat(full);
      if (FS.isDir(st.mode)) {
        cleanDirSync(FS, full);
        FS.rmdir(full);
      } else {
        FS.unlink(full);
      }
    } catch (_) {}
  }
}

function dumpWorkspaceSnapshot(FS, rootDir) {
  const out = {};
  function walk(cur, relPrefix) {
    let entries = [];
    try { entries = FS.readdir(cur); } catch (_) { return; }
    for (const name of entries) {
      if (name === '.' || name === '..') continue;
      const full = `${cur}/${name}`;
      const rel = relPrefix ? `${relPrefix}/${name}` : name;
      try {
        const st = FS.stat(full);
        if (FS.isDir(st.mode)) {
          walk(full, rel);
        } else {
          out[rel] = FS.readFile(full).slice(0);
        }
      } catch (_) {}
    }
  }
  walk(rootDir, '');
  return out;
}

function registerOpfsStreamingIsoFilesystem(FS) {
  if (opfsDeviceRegistered) return;
  mkdirpSync(FS, '/opfs_out');

  const OpfsSinkFS = {
    mount() {
      return OpfsSinkFS.createNode(null, '/', 0o040777, 0);
    },
    createNode(parent, name, mode, dev) {
      const node = FS.createNode(parent, name, mode, dev);
      node.node_ops = OpfsSinkFS.node_ops;
      node.stream_ops = OpfsSinkFS.stream_ops;
      return node;
    },
    node_ops: {
      getattr(node) {
        const isDir = FS.isDir(node.mode);
        let sz = 4096;
        if (!isDir && activeOpfsIsoSink && activeOpfsIsoSink.name === node.name) {
          try { sz = activeOpfsIsoSink.handle.getSize(); } catch (_) { sz = activeOpfsIsoSink.written || 0; }
        }
        return {
          dev: 1,
          ino: node.id,
          mode: node.mode,
          nlink: 1,
          uid: 0,
          gid: 0,
          rdev: node.rdev,
          size: sz,
          atime: new Date(),
          mtime: new Date(),
          ctime: new Date(),
          blksize: 2048,
          blocks: Math.ceil(sz / 2048),
        };
      },
      setattr(node, attr) {
        if (attr.size !== undefined && activeOpfsIsoSink && activeOpfsIsoSink.name === node.name) {
          activeOpfsIsoSink.handle.truncate(attr.size);
          activeOpfsIsoSink.written = attr.size;
        }
      },
      lookup(parent, name) {
        if (activeOpfsIsoSink && activeOpfsIsoSink.name === name) {
          return OpfsSinkFS.createNode(parent, name, 0o100666, 0);
        }
        throw new FS.ErrnoError(44); // ENOENT
      },
      mknod(parent, name, mode, dev) {
        return OpfsSinkFS.createNode(parent, name, mode, dev);
      },
      readdir() {
        const list = ['.', '..'];
        if (activeOpfsIsoSink) list.push(activeOpfsIsoSink.name);
        return list;
      },
    },
    stream_ops: {
      open(stream) {
        if (
          activeOpfsIsoSink &&
          activeOpfsIsoSink.name === stream.node.name &&
          (stream.flags & 512) !== 0 // O_TRUNC
        ) {
          activeOpfsIsoSink.handle.truncate(0);
          activeOpfsIsoSink.written = 0;
        }
      },
      close() {
        if (activeOpfsIsoSink) {
          try { activeOpfsIsoSink.handle.flush(); } catch (_) {}
        }
      },
      read(stream, buffer, offset, length, position) {
        if (!activeOpfsIsoSink || length <= 0) return 0;
        const dst = new Uint8Array(buffer.buffer, buffer.byteOffset + offset, length);
        return activeOpfsIsoSink.handle.read(dst, { at: position });
      },
      write(stream, buffer, offset, length, position) {
        if (!activeOpfsIsoSink || length <= 0) return 0;
        // FileSystemSyncAccessHandle rejects SharedArrayBuffer views; slice if needed
        let src = new Uint8Array(buffer.buffer, buffer.byteOffset + offset, length);
        if (typeof SharedArrayBuffer !== 'undefined' && buffer.buffer instanceof SharedArrayBuffer) {
          src = src.slice(0);
        }
        const n = activeOpfsIsoSink.handle.write(src, { at: position });
        const endPos = position + n;
        if (endPos > activeOpfsIsoSink.written) activeOpfsIsoSink.written = endPos;
        return n;
      },
      llseek(stream, offset, whence) {
        let pos = offset;
        if (whence === 1) pos += stream.position;
        else if (whence === 2) {
          pos += activeOpfsIsoSink ? activeOpfsIsoSink.handle.getSize() : 0;
        }
        if (pos < 0) throw new FS.ErrnoError(28);
        return pos;
      },
    },
  };

  try {
    FS.mount(OpfsSinkFS, {}, '/opfs_out');
    opfsDeviceRegistered = true;
  } catch (err) {
    console.warn('[CitrineStudioWorker] OPFS direct mount fallback:', err);
  }
}

function ensureMacroToolBuffers() {
  if (!toolLatchSab && typeof SharedArrayBuffer !== 'undefined') {
    toolLatchSab = new SharedArrayBuffer(64);
    toolXferSab = new SharedArrayBuffer(8 * 1024 * 1024); // 8 MB streaming chunk pipe
  }
}

function invokeMacroToolSync(reqJsonStr) {
  if (typeof SharedArrayBuffer === 'undefined' || typeof Atomics === 'undefined') {
    return {
      exitCode: 127,
      stdout: '',
      stderr: 'Cross-Origin Isolation (SharedArrayBuffer) is required to run compile-time {{ run("tools/*.cr") }} macros in the browser. Reload the page so coi-serviceworker activates.',
    };
  }

  ensureMacroToolBuffers();
  const latch = new Int32Array(toolLatchSab);
  const xfer = new Uint8Array(toolXferSab);
  Atomics.store(latch, 0, 0);
  Atomics.store(latch, 1, 0);
  Atomics.store(latch, 2, 0);

  const filesSnapshot = dumpWorkspaceSnapshot(studioMod.FS, '/work/project');
  let toolLabel = 'tools/*.cr';
  try {
    const parsedReq = JSON.parse(reqJsonStr);
    if (parsedReq && parsedReq.tool_script) {
      const s = String(parsedReq.tool_script);
      const argsStr = Array.isArray(parsedReq.args) && parsedReq.args.length > 0 ? ` ${parsedReq.args.join(' ')}` : '';
      toolLabel = `${s.replace(/^\/work\/project\//, '')}${argsStr}`;
    }
  } catch (_) {}
  emitBuildLog('stage', `Invoking compile-time Crystal tool: ${toolLabel}`, `Running ${toolLabel}`);
  self.postMessage({ type: 'status', text: `Running ${toolLabel}…` });

  // Dispatch to the main window thread (`app.js`), which owns `citrine_tool_compiler.worker.js`
  // as a top-level sibling Dedicated Worker! Spawning a nested sub-worker from inside this
  // worker deadlocks in Chromium Blink because nested ES-module subresource loading proxies
  // through the parent worker thread while it is blocked in `Atomics.wait`.
  self.postMessage({
    type: 'invoke-macro-tool',
    baseUrl,
    reqJson: reqJsonStr,
    filesSnapshot,
    latchSab: toolLatchSab,
    xferSab: toolXferSab,
  });

  // Synchronously drain 1..N chunks from `toolXferSab` via `Atomics.wait`
  const chunks = [];
  let totalLen = 0;
  while (true) {
    while (Atomics.load(latch, 0) === 0) {
      Atomics.wait(latch, 0, 0, 100);
    }
    const state = Atomics.load(latch, 0);
    const chunkLen = Atomics.load(latch, 1);

    if (state === -1) {
      const errMsg = new TextDecoder('utf-8').decode(xfer.slice(0, chunkLen));
      return { exitCode: 1, stdout: '', stderr: errMsg };
    }

    const slice = new Uint8Array(chunkLen);
    slice.set(xfer.subarray(0, chunkLen));
    chunks.push(slice);
    totalLen += chunkLen;

    if (state === 1) {
      break;
    }
    // state === 2 (more chunks): signal ready for next chunk
    Atomics.store(latch, 0, 0);
    Atomics.notify(latch, 0, 1);
  }

  const packed = new Uint8Array(totalLen);
  let pos = 0;
  for (const c of chunks) {
    packed.set(c, pos);
    pos += c.byteLength;
  }

  const headerLen = new DataView(packed.buffer).getUint32(0, true);
  const metaJson = new TextDecoder('utf-8').decode(packed.subarray(4, 4 + headerLen));
  const meta = JSON.parse(metaJson);

  let dataOff = 4 + headerLen;
  const emittedSummary = [];
  for (const f of meta.files || []) {
    const fileBytes = packed.subarray(dataOff, dataOff + f.size);
    dataOff += f.size;

    const cleanRel = String(f.path).replace(/\\/g, '/').replace(/^\/+/, '');
    const full = `/work/project/${cleanRel}`;
    const slash = full.lastIndexOf('/');
    if (slash > 0) mkdirpSync(studioMod.FS, full.slice(0, slash));
    studioMod.FS.writeFile(full, fileBytes);
    emittedSummary.push({ path: cleanRel, size: f.size, bytes: fileBytes.slice(0) });
  }

  if (emittedSummary.length > 0) {
    self.postMessage({ type: 'tool-emitted-files', files: emittedSummary });
  }

  return {
    exitCode: meta.exitCode | 0,
    stdout: meta.stdout || '',
    stderr: meta.stderr || '',
  };
}

function dumpCCppWorkspaceSnapshot(FS, rootDir) {
  const out = {};
  const cExtRe = /\.(?:c|cc|cpp|cxx|h|hh|hpp|hxx|inl)$/i;
  function walk(cur, relPrefix) {
    let entries = [];
    try { entries = FS.readdir(cur); } catch (_) { return; }
    for (const name of entries) {
      if (name === '.' || name === '..' || name === '.citrine') continue;
      const full = `${cur}/${name}`;
      const rel = relPrefix ? `${relPrefix}/${name}` : name;
      try {
        const st = FS.stat(full);
        if (FS.isDir(st.mode)) {
          walk(full, rel);
        } else if (cExtRe.test(name)) {
          out[rel] = FS.readFile(full).slice(0);
        }
      } catch (_) {}
    }
  }
  walk(rootDir, '');
  return out;
}

function invokeCCompilerSync(reqJsonStr) {
  if (typeof SharedArrayBuffer === 'undefined' || typeof Atomics === 'undefined') {
    return {
      exitCode: 127,
      objBytes: null,
      errFile: '',
      errLine: 1,
      errCol: 1,
      diagnostics: 'Cross-Origin Isolation (SharedArrayBuffer) is required to compile C/C++ sources to PS2 MIPS R5900 in the browser. Reload the page so coi-serviceworker activates.',
    };
  }

  ensureMacroToolBuffers();
  const latch = new Int32Array(toolLatchSab);
  const xfer = new Uint8Array(toolXferSab);
  Atomics.store(latch, 0, 0);
  Atomics.store(latch, 1, 0);
  Atomics.store(latch, 2, 0);

  const filesSnapshot = dumpCCppWorkspaceSnapshot(studioMod.FS, '/work/project');
  let srcLabel = 'c_src/*.c';
  try {
    const parsedReq = JSON.parse(reqJsonStr);
    if (parsedReq && parsedReq.source_path) {
      srcLabel = String(parsedReq.source_path).replace(/^\/work\/project\//, '');
    }
  } catch (_) {}

  emitBuildLog('stage', `Compiling C/C++ translation unit → MIPS R5900 (.o): ${srcLabel}`, `Clang MIPS: ${srcLabel}`);
  self.postMessage({ type: 'status', text: `Clang 24 MIPS: ${srcLabel}…` });

  // Route through `app.js` main thread to top-level sibling `citrine_tool_compiler.worker.js`
  self.postMessage({
    type: 'invoke-c-compiler',
    baseUrl,
    reqJson: reqJsonStr,
    filesSnapshot,
    latchSab: toolLatchSab,
    xferSab: toolXferSab,
  });

  const chunks = [];
  let totalLen = 0;
  while (true) {
    while (Atomics.load(latch, 0) === 0) {
      Atomics.wait(latch, 0, 0, 100);
    }
    const state = Atomics.load(latch, 0);
    const chunkLen = Atomics.load(latch, 1);

    if (state === -1) {
      const errMsg = new TextDecoder('utf-8').decode(xfer.slice(0, chunkLen));
      return { exitCode: 1, objBytes: null, errFile: '', errLine: 1, errCol: 1, diagnostics: errMsg };
    }

    const slice = new Uint8Array(chunkLen);
    slice.set(xfer.subarray(0, chunkLen));
    chunks.push(slice);
    totalLen += chunkLen;

    if (state === 1) break;
    Atomics.store(latch, 0, 0);
    Atomics.notify(latch, 0, 1);
  }

  const packed = new Uint8Array(totalLen);
  let pos = 0;
  for (const c of chunks) {
    packed.set(c, pos);
    pos += c.byteLength;
  }

  const headerLen = new DataView(packed.buffer).getUint32(0, true);
  const metaJson = new TextDecoder('utf-8').decode(packed.subarray(4, 4 + headerLen));
  const meta = JSON.parse(metaJson);
  const objOff = 4 + headerLen;
  const objLen = meta.objSize | 0;
  const objBytes = objLen > 0 ? packed.subarray(objOff, objOff + objLen).slice(0) : null;

  return {
    exitCode: meta.exitCode | 0,
    objBytes,
    errFile: meta.errFile || '',
    errLine: meta.errLine | 0,
    errCol: meta.errCol | 0,
    diagnostics: meta.diagnostics || '',
  };
}

// -----------------------------------------------------------------------------
// Virtual PTY Hooks (`__citrineHost`) for `citrine` CLI & `citrine ui` Opal TUI
// -----------------------------------------------------------------------------
function installCitrineHostHooks() {
  globalThis.__citrineHost = {
    invokeMacroTool(reqStr) {
      return invokeMacroToolSync(reqStr);
    },
    invokeCCompiler(reqStr) {
      return invokeCCompilerSync(reqStr);
    },
    ptySetMode(rawMode, echoMode) {
      if (!activePtyCtx) return 0;
      activePtyCtx.raw = rawMode ? 1 : 0;
      activePtyCtx.echo = echoMode ? 1 : 0;
      if (activePtyCtx.ctrl) {
        Atomics.store(activePtyCtx.ctrl, PTY_RAW_MODE, activePtyCtx.raw);
        Atomics.store(activePtyCtx.ctrl, PTY_ECHO_MODE, activePtyCtx.echo);
      }
      self.postMessage({ type: 'pty-mode', raw: activePtyCtx.raw, echo: activePtyCtx.echo });
      return 0;
    },
    ptyGetMode() {
      if (!activePtyCtx) return { raw: 0, echo: 1 };
      return {
        raw: activePtyCtx.ctrl ? Atomics.load(activePtyCtx.ctrl, PTY_RAW_MODE) : activePtyCtx.raw,
        echo: activePtyCtx.ctrl ? Atomics.load(activePtyCtx.ctrl, PTY_ECHO_MODE) : activePtyCtx.echo,
      };
    },
    ptyHasReady() {
      if (!activePtyCtx) return 0;
      return activePtyCtx.hasReady();
    },
    ptyRead(heapU8, dstPtr, maxLen, nonblocking) {
      if (!activePtyCtx) return 0;
      return activePtyCtx.read(heapU8, dstPtr, maxLen, nonblocking);
    },
    waitMs(ms) {
      if (!activePtyCtx || ms <= 0) return 0;
      return activePtyCtx.waitMs(ms);
    },
  };
}

function createPtySessionContext(ptySab, requestId, flushStdioFn) {
  const hasSab = Boolean(ptySab && typeof SharedArrayBuffer !== 'undefined' && ptySab instanceof SharedArrayBuffer);
  const ctrl = hasSab ? new Int32Array(ptySab, 0, 16) : null;
  const ring = hasSab ? new Uint8Array(ptySab, PTY_RING_OFFSET, 65536) : null;
  const cookedEdit = [];
  const cookedReady = [];
  let cookedPos = 0;
  let cookedEof = false;

  const ctx = {
    ctrl,
    ring,
    raw: 0,
    echo: 1,
    popRingByte() {
      if (!ctrl) return -1;
      const head = Atomics.load(ctrl, PTY_WRITE_HEAD);
      const tail = Atomics.load(ctrl, PTY_READ_TAIL);
      if (head <= tail) return -1;
      const b = ring[tail & PTY_RING_MASK];
      Atomics.store(ctrl, PTY_READ_TAIL, tail + 1);
      return b;
    },
    peekRingByte() {
      if (!ctrl) return -1;
      const head = Atomics.load(ctrl, PTY_WRITE_HEAD);
      const tail = Atomics.load(ctrl, PTY_READ_TAIL);
      if (head <= tail) return -1;
      return ring[tail & PTY_RING_MASK];
    },
    pumpCooked() {
      const echo = (ctrl ? Atomics.load(ctrl, PTY_ECHO_MODE) : ctx.echo) !== 0;
      const echoBuf = [];
      const flushEcho = () => {
        if (echoBuf.length > 0) {
          self.postMessage({ type: 'pty-stdout', requestId, text: new TextDecoder('utf-8').decode(new Uint8Array(echoBuf)) });
          echoBuf.length = 0;
        }
      };

      while (true) {
        const b = ctx.popRingByte();
        if (b < 0) break;
        if (b === 0x03) {
          flushEcho();
          if (echo) self.postMessage({ type: 'pty-stdout', requestId, text: '^C\r\n' });
          cookedEof = true;
          break;
        } else if (b === 0x04) {
          flushEcho();
          if (cookedEdit.length > 0) {
            cookedReady.push(...cookedEdit);
            cookedEdit.length = 0;
          } else {
            cookedEof = true;
          }
        } else if (b === 0x7f || b === 0x08) {
          flushEcho();
          if (cookedEdit.length > 0) {
            while (cookedEdit.length > 0) {
              const p = cookedEdit.pop();
              if ((p & 0xc0) !== 0x80) break;
            }
            if (echo) self.postMessage({ type: 'pty-stdout', requestId, text: '\b \b' });
          }
        } else if (b === 0x0d || b === 0x0a) {
          flushEcho();
          if (echo) self.postMessage({ type: 'pty-stdout', requestId, text: '\r\n' });
          cookedReady.push(...cookedEdit, 0x0a);
          cookedEdit.length = 0;
        } else if (b >= 0x20 || b === 0x09 || b >= 0x80) {
          cookedEdit.push(b);
          if (echo) echoBuf.push(b);
        }
      }
      flushEcho();
      if (ctrl && Atomics.load(ctrl, PTY_EOF_FLAG) !== 0) {
        if (cookedEdit.length > 0) {
          cookedReady.push(...cookedEdit);
          cookedEdit.length = 0;
        }
        cookedEof = true;
      }
    },
    hasReady() {
      const isRaw = (ctrl ? Atomics.load(ctrl, PTY_RAW_MODE) : ctx.raw) !== 0;
      if (isRaw) {
        return ctx.peekRingByte() >= 0 ? 1 : 0;
      }
      ctx.pumpCooked();
      return cookedPos < cookedReady.length ? 1 : 0;
    },
    waitMs(ms) {
      flushStdioFn();
      if (ctrl && typeof Atomics !== 'undefined' && typeof Atomics.wait === 'function') {
        const seq = Atomics.load(ctrl, PTY_SEQ);
        Atomics.wait(ctrl, PTY_SEQ, seq, ms);
      }
      return 0;
    },
    read(heapU8, dstPtr, maxLen, nonblocking) {
      if (maxLen <= 0) return 0;
      flushStdioFn();
      if (!ctrl) return 0;

      while (true) {
        if (Atomics.load(ctrl, PTY_INTR_FLAG) !== 0) {
          Atomics.store(ctrl, PTY_INTR_FLAG, 0);
          return 0;
        }
        const isRaw = Atomics.load(ctrl, PTY_RAW_MODE) !== 0;
        if (isRaw) {
          const b0 = ctx.popRingByte();
          if (b0 >= 0) {
            let copied = 0;
            heapU8[dstPtr + copied++] = b0;
            if (b0 === 0x1b && maxLen > 1 && ctx.peekRingByte() === 0x5b) {
              heapU8[dstPtr + copied++] = ctx.popRingByte();
              while (copied < maxLen) {
                const nxt = ctx.peekRingByte();
                if (nxt < 0) break;
                heapU8[dstPtr + copied++] = ctx.popRingByte();
                if (nxt >= 0x40 && nxt <= 0x7e) break;
              }
            }
            return copied;
          }
          if (Atomics.load(ctrl, PTY_EOF_FLAG) !== 0) return 0;
          if (nonblocking) return -2;
          ctx.waitMs(25);
        } else {
          ctx.pumpCooked();
          const avail = cookedReady.length - cookedPos;
          if (avail > 0) {
            const n = Math.min(maxLen, avail);
            for (let i = 0; i < n; i++) heapU8[dstPtr + i] = cookedReady[cookedPos++];
            if (cookedPos >= cookedReady.length) {
              cookedReady.length = 0;
              cookedPos = 0;
            }
            return n;
          }
          if (cookedEof) return 0;
          if (nonblocking) return -2;
          ctx.waitMs(25);
        }
      }
    },
  };
  return ctx;
}

const buildLogChannel =
  typeof BroadcastChannel !== 'undefined' ? new BroadcastChannel('citrine_build_logs_v1') : null;

function emitBuildLog(level, text, stage = '') {
  const clean = String(text || '').replace(/\r/g, '');
  if (!clean.trim() && !stage) return;
  const payload = {
    type: 'build-log',
    source: 'studio',
    level,
    text: clean,
    stage,
    ts: Date.now(),
  };
  if (buildLogChannel) {
    try { buildLogChannel.postMessage(payload); } catch (_) {}
  }
  try { self.postMessage(payload); } catch (_) {}
}

// Stdout / stderr streaming accumulator for CLI commands & live compiler logs
const cliOutBytes = [];
const cliErrBytes = [];
const buildOutLineBytes = [];
const buildErrLineBytes = [];
let activeCliReqId = 0;
let activeBuildCapture = false;

function flushBuildLineBuffer(buf, level) {
  if (buf.length === 0) return;
  const line = new TextDecoder('utf-8').decode(new Uint8Array(buf)).trimEnd();
  buf.length = 0;
  if (line.trim()) {
    emitBuildLog(level, line);
  }
}

function flushCliStdio() {
  if (cliOutBytes.length > 0) {
    const txt = new TextDecoder('utf-8').decode(new Uint8Array(cliOutBytes));
    cliOutBytes.length = 0;
    if (activeCliReqId > 0) {
      self.postMessage({ type: 'pty-stdout', requestId: activeCliReqId, text: txt });
    }
  }
  if (cliErrBytes.length > 0) {
    const txt = new TextDecoder('utf-8').decode(new Uint8Array(cliErrBytes));
    cliErrBytes.length = 0;
    if (activeCliReqId > 0) {
      self.postMessage({ type: 'pty-stderr', requestId: activeCliReqId, text: txt });
    }
  }
}

async function ensureStudioInitialized() {
  if (studioInitPromise) return studioInitPromise;
  studioInitPromise = (async () => {
    baseUrl = new URL('../', self.location.href).href;
    manifest = await loadWasmManifest(baseUrl);
    installCitrineHostHooks();

    const tag = manifest.studioSha256 || 'dev';
    const [wasmRes, jsRes] = await Promise.all([
      loadCachedArtifact(
        baseUrl,
        'studio-wasm',
        tag,
        async () => {
          const gzUrl = new URL('wasm/citrine_studio.wasm.gz', baseUrl).href;
          const gz = await fetchBytesWithProgress(gzUrl, manifest.studioGzBytes, (loaded, total) => {
            const pct = total > 0 ? Math.min(94, Math.round((loaded / total) * 94)) : 50;
            const mb = (loaded / (1024 * 1024)).toFixed(1);
            const totStr = total > 0 ? ` / ${(total / (1024 * 1024)).toFixed(1)} MB` : ' MB';
            self.postMessage({
              type: 'boot-status',
              text: `Downloading Citrine PS2 Studio (${mb}${totStr})…`,
              percent: pct,
            });
          });
          self.postMessage({ type: 'boot-status', text: 'Decompressing Citrine PS2 + FFmpeg WebAssembly…', percent: 96 });
          return await gunzipIfNeeded(gz);
        },
        isValidWasmBinary
      ),
      loadCachedArtifact(
        baseUrl,
        'studio-js',
        tag,
        async () => fetchBytesWithProgress(new URL('wasm/citrine_studio.js', baseUrl).href, 0),
        (b) => b && b.byteLength > 512
      ),
    ]);

    self.postMessage({ type: 'boot-status', text: 'Booting Citrine Emotion Engine toolchain…', percent: 98 });
    evaluateEmscriptenModuleFactory(
      new TextDecoder('utf-8').decode(jsRes.bytes),
      'CitrineStudioModule',
      new URL('wasm/citrine_studio.js', baseUrl).href
    );

    studioMod = await self.CitrineStudioModule({
      wasmBinary: wasmRes.bytes,
      locateFile: (p) => new URL('wasm/' + p, baseUrl).href,
      preRun: [
        (m) => {
          m.FS.init(
            () => null,
            (ch) => {
              if (ch === null || ch === undefined) return;
              const b = ch & 0xff;
              if (activeCliReqId > 0) {
                cliOutBytes.push(b);
                if (b === 10 || cliOutBytes.length >= 1024) flushCliStdio();
              } else if (activeBuildCapture) {
                if (b === 10) flushBuildLineBuffer(buildOutLineBytes, 'info');
                else if (b !== 13) buildOutLineBytes.push(b);
              }
            },
            (ch) => {
              if (ch === null || ch === undefined) return;
              const b = ch & 0xff;
              if (activeCliReqId > 0) {
                cliErrBytes.push(b);
                if (b === 10 || cliErrBytes.length >= 1024) flushCliStdio();
              } else if (activeBuildCapture) {
                if (b === 10) flushBuildLineBuffer(buildErrLineBytes, 'tool');
                else if (b !== 13) buildErrLineBytes.push(b);
              }
            }
          );
        },
      ],
    });

    mkdirpSync(studioMod.FS, '/work/project');
    mkdirpSync(studioMod.FS, '/tmp');
    registerOpfsStreamingIsoFilesystem(studioMod.FS);

    const rc = studioMod.ccall('citrine_studio_wasm_init', 'number', [], []);
    if (rc !== 0) {
      throw new Error(`citrine_studio_wasm_init failed with exit code ${rc}`);
    }

    const verPtr = studioMod.ccall('citrine_studio_wasm_version', 'number', [], []);
    const verJson = studioMod.UTF8ToString(verPtr);
    studioMod._free(verPtr);
    const verInfo = JSON.parse(verJson);

    self.postMessage({
      type: 'ready',
      version: verInfo,
      fromCache: wasmRes.fromCache,
      manifest,
    });
    return studioMod;
  })();
  return studioInitPromise;
}

function callJsonExport(fnName, payloadStr) {
  const ptr = studioMod.ccall(fnName, 'number', ['string'], [payloadStr]);
  if (!ptr) {
    throw new Error(`${fnName} returned null pointer`);
  }
  const str = studioMod.UTF8ToString(ptr);
  studioMod._free(ptr);
  return JSON.parse(str);
}

function syncWorkspaceToFs(filesMap, resetClean = false) {
  const FS = studioMod.FS;
  const root = '/work/project';
  mkdirpSync(FS, root);
  if (resetClean) {
    cleanDirSync(FS, root);
  }
  const enc = new TextEncoder();
  for (const rel of Object.keys(filesMap || {})) {
    const cleanRel = rel.replace(/\\/g, '/').replace(/^\/+/, '');
    if (!cleanRel || cleanRel.includes('..')) continue;
    const full = `${root}/${cleanRel}`;
    const slash = full.lastIndexOf('/');
    if (slash > 0) mkdirpSync(FS, full.slice(0, slash));
    const val = filesMap[rel];
    FS.writeFile(full, typeof val === 'string' ? enc.encode(val) : new Uint8Array(val));
  }
}

let msgQueue = Promise.resolve();
self.onmessage = (ev) => {
  const data = ev.data || {};
  msgQueue = msgQueue
    .then(() => handleMessage(data))
    .catch((err) => {
      console.error('[CitrineStudioWorker] Queue error:', err);
      if (data.requestId) {
        self.postMessage({
          type: 'rpc-result',
          requestId: data.requestId,
          result: { ok: false, error: err && err.message ? err.message : String(err) },
        });
      }
    });
};

async function handleMessage(data) {
  const { cmd, requestId } = data;

  if (cmd === 'init') {
    try {
      await ensureStudioInitialized();
    } catch (err) {
      studioInitPromise = null;
      self.postMessage({
        type: 'boot-error',
        error: err && err.message ? err.message : String(err),
      });
    }
    return;
  }

  await ensureStudioInitialized();

  if (cmd === 'sync-workspace') {
    syncWorkspaceToFs(data.files, Boolean(data.clean));
    self.postMessage({ type: 'rpc-result', requestId, result: { ok: true } });
    return;
  }

  if (cmd === 'format') {
    const res = callJsonExport('citrine_studio_wasm_format', data.source || '');
    self.postMessage({ type: 'rpc-result', requestId, result: res });
    return;
  }

  if (cmd === 'extract-docs') {
    if (data.files) syncWorkspaceToFs(data.files, Boolean(data.clean));
    const res = callJsonExport(
      'citrine_studio_wasm_extract_docs',
      JSON.stringify({
        project_dir: '/work/project',
        project_name: data.projectName || 'Game Project',
        entry: data.entry || 'main.cr',
        include_clibs: Boolean(data.includeClibs),
      })
    );
    self.postMessage({ type: 'rpc-result', requestId, result: res });
    return;
  }

  if (cmd === 'compile') {
    if (data.files) syncWorkspaceToFs(data.files, Boolean(data.clean));
    const entry = `/work/project/${String(data.entry || 'main.cr').replace(/^\/+/, '')}`;
    emitBuildLog('stage', `Compiling ${entry.replace('/work/project/', '')} → Citrine-32 .cbc → MIPS R5900 BOOT.ELF${data.release ? ' (--release)' : ''}…`, 'Compiling BOOT.ELF');
    activeBuildCapture = true;
    let res;
    try {
      res = callJsonExport(
        'citrine_studio_wasm_compile',
        JSON.stringify({
          entry_path: entry,
          project_dir: '/work/project',
          release: Boolean(data.release),
          disasm_symbol: data.disasmSymbol || 'main',
          disasm_count: data.disasmCount || 96,
        })
      );
    } finally {
      try { if (studioMod._wavellite_flush_stdio) studioMod._wavellite_flush_stdio(); } catch (_) {}
      flushBuildLineBuffer(buildOutLineBytes, 'info');
      flushBuildLineBuffer(buildErrLineBytes, 'tool');
      activeBuildCapture = false;
    }
    if (res && res.ok) {
      emitBuildLog('success', `BOOT.ELF compiled (${res.elf_bytes} B, ${res.cbc_bytes} B bytecode) in ${res.elapsed_ms} ms.`, 'BOOT.ELF Ready');
    } else if (res) {
      emitBuildLog('error', `Compile failed: ${res.error || 'Syntax/compile error'} (line ${res.line || 1})`, 'Compile Failed');
    }
    if (res.ok && data.includeElfBytes && res.elf_path) {
      try {
        res.elfBytes = studioMod.FS.readFile(res.elf_path).slice(0);
      } catch (_) {}
    }
    self.postMessage({ type: 'rpc-result', requestId, result: res });
    return;
  }

  if (cmd === 'build-iso') {
    if (data.files) syncWorkspaceToFs(data.files, Boolean(data.clean));
    const entry = `/work/project/${String(data.entry || 'main.cr').replace(/^\/+/, '')}`;
    const isoStorageName = `${data.projectId || 'citrine_game'}.iso`;
    emitBuildLog('stage', `Starting PlayStation 2 .ISO build from ${entry.replace('/work/project/', '')} (media=${data.mediaType || 'auto'}, pak=${!data.loose})…`, 'Mastering PS2 .ISO');

    // Attempt zero-RAM-copy OPFS SyncAccessHandle sink first
    let outputIsoPath = '/tmp/game.iso';
    let usedOpfsStream = false;
    let syncHandle = null;

    if (
      opfsDeviceRegistered &&
      typeof navigator !== 'undefined' &&
      navigator.storage &&
      typeof navigator.storage.getDirectory === 'function'
    ) {
      try {
        const root = await navigator.storage.getDirectory();
        const buildDir = await root.getDirectoryHandle('citrine_builds', { create: true });
        const fh = await buildDir.getFileHandle(isoStorageName, { create: true });
        if (typeof fh.createSyncAccessHandle === 'function') {
          syncHandle = await fh.createSyncAccessHandle();
          syncHandle.truncate(0);
          activeOpfsIsoSink = { name: isoStorageName, handle: syncHandle, written: 0 };
          outputIsoPath = `/opfs_out/${isoStorageName}`;
          usedOpfsStream = true;
        }
      } catch (err) {
        console.warn('[CitrineStudioWorker] OPFS SyncAccessHandle unavailable, falling back to MEMFS:', err);
        syncHandle = null;
        activeOpfsIsoSink = null;
      }
    }

    let res;
    activeBuildCapture = true;
    try {
      res = callJsonExport(
        'citrine_studio_wasm_build_iso',
        JSON.stringify({
          entry_path: entry,
          project_dir: '/work/project',
          output_iso: outputIsoPath,
          release: Boolean(data.release),
          loose: Boolean(data.loose),
          media_type: data.mediaType || 'auto',
          boot_screen: data.bootScreen,
        })
      );
    } finally {
      try { if (studioMod._wavellite_flush_stdio) studioMod._wavellite_flush_stdio(); } catch (_) {}
      flushBuildLineBuffer(buildOutLineBytes, 'info');
      flushBuildLineBuffer(buildErrLineBytes, 'tool');
      activeBuildCapture = false;
      if (syncHandle) {
        try { syncHandle.flush(); } catch (_) {}
        try { syncHandle.close(); } catch (_) {}
        activeOpfsIsoSink = null;
      }
    }

    if (res && res.ok) {
      emitBuildLog(
        'success',
        `Mastered ${res.media_type} (${res.iso_bytes} bytes, ${res.total_sectors} sectors, ${(res.toc_entries || []).length} DISC.TOC entries) in ${res.elapsed_ms} ms.`,
        'PS2 .ISO Ready'
      );
    } else if (res) {
      emitBuildLog('error', `ISO build failed: ${res.error || 'Build error'}`, 'ISO Build Failed');
    }

    if (res.ok) {
      if (usedOpfsStream) {
        res.opfsIsoName = isoStorageName;
        res.storageMode = 'opfs-zero-copy';
      } else {
        const isoBytes = studioMod.FS.readFile(outputIsoPath).slice(0);
        try { studioMod.FS.unlink(outputIsoPath); } catch (_) {}
        res.isoBytes = isoBytes;
        res.storageMode = 'memfs';
        self.postMessage({ type: 'rpc-result', requestId, result: res }, [isoBytes.buffer]);
        return;
      }
    }
    self.postMessage({ type: 'rpc-result', requestId, result: res });
    return;
  }

  if (cmd === 'convert-asset') {
    if (data.inputBytes && data.inputPath) {
      const cleanRel = String(data.inputPath).replace(/\\/g, '/').replace(/^\/+/, '');
      const full = `/work/project/${cleanRel}`;
      const slash = full.lastIndexOf('/');
      if (slash > 0) mkdirpSync(studioMod.FS, full.slice(0, slash));
      studioMod.FS.writeFile(full, new Uint8Array(data.inputBytes));
    }
    const inFull = `/work/project/${String(data.inputPath).replace(/^\/+/, '')}`;
    const outRel = data.outputPath ? String(data.outputPath).replace(/^\/+/, '') : '';
    const outFull = outRel ? `/work/project/${outRel}` : '';

    const reqPayload = Object.assign({}, data.options || {}, {
      input_path: inFull,
      output_path: outFull,
      kind: data.kind || 'auto',
    });
    const res = callJsonExport('citrine_studio_wasm_convert_asset', JSON.stringify(reqPayload));
    if (res.ok && res.output_path) {
      const outBytes = studioMod.FS.readFile(res.output_path).slice(0);
      res.relOutputPath = res.output_path.replace(/^\/work\/project\//, '');
      res.outputBytesData = outBytes;
      // If 3D model conversion also emitted companion `.cbt` textures, return them too!
      if (Array.isArray(res.textures)) {
        res.companionFiles = [];
        for (const tp of res.textures) {
          try {
            const tb = studioMod.FS.readFile(tp).slice(0);
            res.companionFiles.push({
              path: String(tp).replace(/^\/work\/project\//, ''),
              bytes: tb,
            });
          } catch (_) {}
        }
      }
      self.postMessage({ type: 'rpc-result', requestId, result: res });
      return;
    }
    self.postMessage({ type: 'rpc-result', requestId, result: res });
    return;
  }

  if (cmd === 'inspect-asset') {
    if (data.fileBytes && data.path) {
      const cleanRel = String(data.path).replace(/\\/g, '/').replace(/^\/+/, '');
      const full = `/work/project/${cleanRel}`;
      const slash = full.lastIndexOf('/');
      if (slash > 0) mkdirpSync(studioMod.FS, full.slice(0, slash));
      studioMod.FS.writeFile(full, new Uint8Array(data.fileBytes));
    }
    const targetFull = data.path.startsWith('/')
      ? data.path
      : `/work/project/${String(data.path).replace(/^\/+/, '')}`;
    const rgbaTmp = '/tmp/citrine_preview.rgba';
    const pcmTmp = '/tmp/citrine_preview.pcm';
    try { studioMod.FS.unlink(rgbaTmp); } catch (_) {}
    try { studioMod.FS.unlink(pcmTmp); } catch (_) {}

    const res = callJsonExport(
      'citrine_studio_wasm_inspect_asset',
      JSON.stringify({
        path: targetFull,
        frame_index: data.frameIndex || 0,
        page_index: data.pageIndex || 0,
        preview_rgba_path: rgbaTmp,
        preview_pcm_path: pcmTmp,
      })
    );

    const transfers = [];
    if (res.ok && res.preview_rgba_path) {
      try {
        const rgba = studioMod.FS.readFile(res.preview_rgba_path).slice(0);
        res.rgbaBytes = rgba;
        transfers.push(rgba.buffer);
      } catch (_) {}
    }
    if (res.ok && res.preview_pcm_path) {
      try {
        const pcm = studioMod.FS.readFile(res.preview_pcm_path).slice(0);
        res.pcmBytes = pcm;
        transfers.push(pcm.buffer);
      } catch (_) {}
    }
    self.postMessage({ type: 'rpc-result', requestId, result: res }, transfers);
    return;
  }

  if (cmd === 'read-fs-file') {
    const full = data.path.startsWith('/') ? data.path : `/work/project/${data.path}`;
    try {
      const bytes = studioMod.FS.readFile(full).slice(0);
      self.postMessage(
        { type: 'rpc-result', requestId, result: { ok: true, bytes } },
        [bytes.buffer]
      );
    } catch (err) {
      self.postMessage({
        type: 'rpc-result',
        requestId,
        result: { ok: false, error: err && err.message ? err.message : String(err) },
      });
    }
    return;
  }

  if (cmd === 'run-cli') {
    if (data.files) syncWorkspaceToFs(data.files, false);
    activeCliReqId = requestId;
    activePtyCtx = createPtySessionContext(data.ptySab, requestId, flushCliStdio);
    let exitCode = 0;
    try {
      exitCode = studioMod.ccall(
        'citrine_studio_wasm_run_cli',
        'number',
        ['string'],
        [
          JSON.stringify({
            args: Array.isArray(data.args) ? data.args : ['help'],
            cwd: '/work/project',
          }),
        ]
      );
    } catch (err) {
      if (err && (err.name === 'ExitStatus' || typeof err.status === 'number')) {
        exitCode = err.status | 0;
      } else {
        cliErrBytes.push(
          ...new TextEncoder().encode(`\n[Citrine CLI Error] ${err && err.message ? err.message : String(err)}\n`)
        );
        exitCode = 1;
      }
    } finally {
      try { if (studioMod._wavellite_flush_stdio) studioMod._wavellite_flush_stdio(); } catch (_) {}
      flushCliStdio();
      activePtyCtx = null;
      activeCliReqId = 0;
    }

    // Collect any files written by `citrine compile`, `citrine iso`, `citrine import`, or `citrine new`!
    const snapshot = dumpWorkspaceSnapshot(studioMod.FS, '/work/project');
    self.postMessage({
      type: 'cli-exit',
      requestId,
      exitCode,
      workspaceSnapshot: snapshot,
    });
  }
}
