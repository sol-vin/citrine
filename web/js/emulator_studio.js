// =============================================================================
// Citrine Web Studio — PlayStation 2 Emulator Controller (`Play` Tab)
// =============================================================================
// Manages the lazy-mounted, process-isolated `emulator/host.html` iframe
// running TabStationToo (`pcsx2-wasm`, GPL-3.0) over `window.postMessage` IPC:
//   - 0 MB RAM / 0 B network until first Play or initialization
//   - Persistent PS2 BIOS storage in IndexedDB (`citrine_ps2_bios_v1`) +
//     zero-click loopback `/api/local-bios` discovery under `citrine editor`
//   - Full USB Controller & Xbox 360 Controller auto-detection (`045e:028e`
//     XInput, raw Linux `xpad`, and DirectInput), Xbox <-> DualShock 2 mapping,
//     cross-frame focus-independent polling, dual-motor rumble & custom remapper
//   - Live Citrine SPRAM (`0xDEADBEEF`) Heap / GC / Scratch / Canary telemetry
//   - Collapsible PS2 EE/IOP `puts` Console drawer & PNG screenshot capture
// =============================================================================

import { formatBytes, triggerDownloadFileOrBlob } from './storage.js';

const BIOS_DB_NAME = 'citrine_ps2_bios_v1';
const BIOS_STORE = 'bios';
const BIOS_KEY = 'active_bios';

export const PAD_INPUTS = [
  'Up', 'Right', 'Down', 'Left',
  'Triangle', 'Circle', 'Cross', 'Square',
  'Select', 'Start',
  'L1', 'L2', 'R1', 'R2', 'L3', 'R3', 'Analog',
  'LUp', 'LRight', 'LDown', 'LLeft',
  'RUp', 'RRight', 'RDown', 'RLeft',
];
const PAD_INDEX = Object.fromEntries(PAD_INPUTS.map((n, i) => [n, i]));

const STD_BUTTON_MAP = {
  0: 'Cross',     // Xbox 360 A -> Cross
  1: 'Circle',    // Xbox 360 B -> Circle
  2: 'Square',    // Xbox 360 X -> Square
  3: 'Triangle',  // Xbox 360 Y -> Triangle
  4: 'L1',        // Xbox 360 LB -> L1
  5: 'R1',        // Xbox 360 RB -> R1
  8: 'Select',    // Xbox 360 Back -> Select
  9: 'Start',     // Xbox 360 Start -> Start
  10: 'L3',       // Xbox 360 LS -> L3
  11: 'R3',       // Xbox 360 RS -> R3
  12: 'Up',
  13: 'Down',
  14: 'Left',
  15: 'Right',
  16: 'Analog',   // Xbox Guide -> Analog
};

const XBOX360_PIDS = new Set(['028e', '028f', '0291', '0719', '02a0', '02a1', '02a9']);
const LOGITECH_WHEEL_PIDS = new Set(['c294', 'c298', 'c299', 'c29a', 'c29b', 'c24f', 'c262']);

const REMAP_WIZARD_STEPS = [
  { input: 'Cross', label: 'Cross (✕) — Xbox 360 A (Bottom)' },
  { input: 'Circle', label: 'Circle (○) — Xbox 360 B (Right)' },
  { input: 'Square', label: 'Square (□) — Xbox 360 X (Left)' },
  { input: 'Triangle', label: 'Triangle (△) — Xbox 360 Y (Top)' },
  { input: 'L1', label: 'L1 — Xbox 360 LB (Left Bumper)' },
  { input: 'R1', label: 'R1 — Xbox 360 RB (Right Bumper)' },
  { input: 'L2', label: 'L2 — Xbox 360 LT (Left Trigger)' },
  { input: 'R2', label: 'R2 — Xbox 360 RT (Right Trigger)' },
  { input: 'Select', label: 'Select — Xbox 360 Back / View' },
  { input: 'Start', label: 'Start — Xbox 360 Start / Menu' },
  { input: 'L3', label: 'L3 — Left Stick Click (LS)' },
  { input: 'R3', label: 'R3 — Right Stick Click (RS)' },
  { input: 'Up', label: 'D-Pad Up' },
  { input: 'Down', label: 'D-Pad Down' },
  { input: 'Left', label: 'D-Pad Left' },
  { input: 'Right', label: 'D-Pad Right' },
];

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// -----------------------------------------------------------------------------
// USB & Xbox 360 Controller Classifier + Multi-Layout Mapper (Shared in Parent)
// -----------------------------------------------------------------------------
export function extractUsbVidPid(rawId) {
  const id = String(rawId || '');
  let m = /Vendor:\s*([0-9a-f]{4})\s+Product:\s*([0-9a-f]{4})/i.exec(id);
  if (m) return { vid: m[1].toLowerCase(), pid: m[2].toLowerCase() };
  m = /^([0-9a-f]{4})-([0-9a-f]{4})-/i.exec(id);
  if (m) return { vid: m[1].toLowerCase(), pid: m[2].toLowerCase() };
  m = /VID_([0-9a-f]{4})&PID_([0-9a-f]{4})/i.exec(id);
  if (m) return { vid: m[1].toLowerCase(), pid: m[2].toLowerCase() };
  return { vid: '', pid: '' };
}

export function classifyUsbController(gp) {
  const rawId = String((gp && gp.id) || '');
  const mapping = String((gp && gp.mapping) || '');
  const { vid, pid } = extractUsbVidPid(rawId);
  const axesLen = (gp && gp.axes && gp.axes.length) || 0;
  const btnLen = (gp && gp.buttons && gp.buttons.length) || 0;

  const cleanName = (fallback) => {
    let s = rawId
      .replace(/\s*\((?:XInput\s+)?STANDARD GAMEPAD[^)]*\)\s*$/i, '')
      .replace(/\s*\(Vendor:[^)]*\)\s*$/i, '')
      .replace(/^[0-9a-f]{4}-[0-9a-f]{4}-/i, '')
      .trim();
    if (fallback === 'Xbox 360 Controller' && (!s || /^xinput$/i.test(s) || /^xbox\s*360/i.test(s))) {
      return 'Xbox 360 Controller';
    }
    return s || fallback;
  };

  const isXbox360 =
    /xbox\s*360|x-box\s*360/i.test(rawId) ||
    (vid === '045e' && XBOX360_PIDS.has(pid)) ||
    /^xinput$/i.test(rawId.trim()) ||
    (/xinput\s+standard\s+gamepad/i.test(rawId) && !/xbox\s*(one|series)|dualsense|dualshock|switch/i.test(rawId));

  if (isXbox360) {
    let layout = 'standard';
    if (mapping !== 'standard') {
      if (axesLen >= 6) layout = 'xbox360_xpad_raw';
      else if (axesLen >= 5 && btnLen <= 12) layout = 'xbox360_dinput_raw';
    }
    return {
      kind: 'xbox360',
      badge: 'Xbox 360 USB',
      layout,
      deadzone: 0.12,
      vid: vid || '045e',
      pid: pid || '028e',
      displayName: cleanName('Xbox 360 Controller'),
    };
  }

  if (vid === '045e' || /xbox\s*(one|series|wireless|elite)/i.test(rawId)) {
    return {
      kind: 'xbox_modern',
      badge: 'Xbox USB',
      layout: mapping === 'standard' ? 'standard' : axesLen >= 6 ? 'xbox360_xpad_raw' : 'standard',
      deadzone: 0.10,
      vid,
      pid,
      displayName: cleanName('Xbox Controller'),
    };
  }

  if (vid === '054c' || /dualshock|dualsense|playstation|ps4|ps5|wireless controller/i.test(rawId)) {
    return {
      kind: 'playstation',
      badge: 'PlayStation USB',
      layout: mapping === 'standard' ? 'standard' : 'ps_dinput_raw',
      deadzone: 0.09,
      vid,
      pid,
      displayName: cleanName('PlayStation Controller'),
    };
  }

  if (vid === '057e' || /switch\s*pro|pro\s*controller|joy-con|nintendo/i.test(rawId)) {
    return {
      kind: 'nintendo',
      badge: 'Nintendo USB',
      layout: 'standard',
      deadzone: 0.10,
      vid,
      pid,
      displayName: cleanName('Nintendo Controller'),
    };
  }

  if ((vid === '046d' && LOGITECH_WHEEL_PIDS.has(pid)) || /driving\s*force|g29|g920|g27|g25/i.test(rawId)) {
    return {
      kind: 'usb_wheel',
      badge: 'USB Racing Wheel',
      layout: 'standard',
      deadzone: 0.04,
      vid,
      pid,
      displayName: cleanName('USB Racing Wheel'),
    };
  }

  return {
    kind: 'generic_usb',
    badge: mapping === 'standard' ? 'USB Gamepad' : 'USB HID Pad',
    layout: mapping === 'standard' ? 'standard' : 'generic_dinput_raw',
    deadzone: 0.11,
    vid,
    pid,
    displayName: cleanName('USB Gamepad'),
  };
}

export function mapUsbGamepadToDualShock2(gp, profile, out, remapOverride) {
  out.fill(0);
  const buttons = gp.buttons || [];
  const axes = gp.axes || [];
  const dz = (profile && profile.deadzone) || 0.11;

  const applyStick = (x, y, up, down, left, right) => {
    const rx = x || 0;
    const ry = y || 0;
    const mag = Math.hypot(rx, ry);
    if (!(mag > dz)) return;
    const k = Math.min(1, (mag - dz) / (1 - dz)) / mag;
    const sx = rx * k;
    const sy = ry * k;
    const q = (v) => Math.round(Math.min(1, Math.abs(v)) * 255) / 255;
    if (sy < 0) out[PAD_INDEX[up]] = Math.max(out[PAD_INDEX[up]], q(sy));
    else if (sy > 0) out[PAD_INDEX[down]] = Math.max(out[PAD_INDEX[down]], q(sy));
    if (sx < 0) out[PAD_INDEX[left]] = Math.max(out[PAD_INDEX[left]], q(sx));
    else if (sx > 0) out[PAD_INDEX[right]] = Math.max(out[PAD_INDEX[right]], q(sx));
  };

  const pressed = (idx) => Boolean(buttons[idx] && (buttons[idx].pressed || buttons[idx].value > 0.5));
  const analog = (idx) => {
    const b = buttons[idx];
    if (!b) return 0;
    const v = b.pressed && !b.value ? 1 : Number(b.value || 0);
    return v > 0.05 ? Math.min(1, v) : 0;
  };

  if (remapOverride && remapOverride.buttons) {
    for (const [padName, bi] of Object.entries(remapOverride.buttons)) {
      const idx = PAD_INDEX[padName];
      if (idx === undefined || typeof bi !== 'number') continue;
      if (padName === 'L2' || padName === 'R2') out[idx] = analog(bi);
      else if (pressed(bi)) out[idx] = 1;
    }
    applyStick(axes[0], axes[1], 'LUp', 'LDown', 'LLeft', 'LRight');
    if (axes.length >= 4) {
      const rxIdx = profile.layout === 'xbox360_xpad_raw' ? 3 : 2;
      const ryIdx = profile.layout === 'xbox360_xpad_raw' ? 4 : 3;
      applyStick(axes[rxIdx], axes[ryIdx], 'RUp', 'RDown', 'RLeft', 'RRight');
    }
    return;
  }

  if (profile.layout === 'xbox360_xpad_raw') {
    const rawMap = {
      0: 'Cross', 1: 'Circle', 2: 'Square', 3: 'Triangle',
      4: 'L1', 5: 'R1', 6: 'Select', 7: 'Start', 8: 'Analog', 9: 'L3', 10: 'R3',
    };
    for (const [bi, name] of Object.entries(rawMap)) {
      if (pressed(Number(bi))) out[PAD_INDEX[name]] = 1;
    }
    if (buttons.length >= 15) {
      if (pressed(11)) out[PAD_INDEX.Left] = 1;
      if (pressed(12)) out[PAD_INDEX.Right] = 1;
      if (pressed(13)) out[PAD_INDEX.Up] = 1;
      if (pressed(14)) out[PAD_INDEX.Down] = 1;
    }
    if (axes.length >= 6) {
      const lt = axes[2] < -0.95 ? 0 : Math.max(0, Math.min(1, (axes[2] + 1) * 0.5));
      const rt = axes[5] < -0.95 ? 0 : Math.max(0, Math.min(1, (axes[5] + 1) * 0.5));
      if (lt > 0.05) out[PAD_INDEX.L2] = lt;
      if (rt > 0.05) out[PAD_INDEX.R2] = rt;
    }
    if (axes.length >= 8) {
      if (axes[6] < -0.5) out[PAD_INDEX.Left] = 1;
      else if (axes[6] > 0.5) out[PAD_INDEX.Right] = 1;
      if (axes[7] < -0.5) out[PAD_INDEX.Up] = 1;
      else if (axes[7] > 0.5) out[PAD_INDEX.Down] = 1;
    }
    applyStick(axes[0], axes[1], 'LUp', 'LDown', 'LLeft', 'LRight');
    applyStick(axes[3], axes[4], 'RUp', 'RDown', 'RLeft', 'RRight');
    return;
  }

  if (profile.layout === 'xbox360_dinput_raw') {
    const diMap = {
      0: 'Cross', 1: 'Circle', 2: 'Square', 3: 'Triangle',
      4: 'L1', 5: 'R1', 6: 'Select', 7: 'Start', 8: 'L3', 9: 'R3',
    };
    for (const [bi, name] of Object.entries(diMap)) {
      if (pressed(Number(bi))) out[PAD_INDEX[name]] = 1;
    }
    const z = axes[2] || 0;
    if (z > 0.06) out[PAD_INDEX.L2] = Math.min(1, z);
    else if (z < -0.06) out[PAD_INDEX.R2] = Math.min(1, -z);
    applyStick(axes[0], axes[1], 'LUp', 'LDown', 'LLeft', 'LRight');
    applyStick(axes[3], axes[4], 'RUp', 'RDown', 'RLeft', 'RRight');
    return;
  }

  if (profile.layout === 'ps_dinput_raw' || profile.layout === 'generic_dinput_raw') {
    const rawPs = {
      0: 'Square', 1: 'Cross', 2: 'Circle', 3: 'Triangle',
      4: 'L1', 5: 'R1', 6: 'L2', 7: 'R2',
      8: 'Select', 9: 'Start', 10: 'L3', 11: 'R3', 12: 'Analog',
    };
    for (const [bi, name] of Object.entries(rawPs)) {
      if (name === 'L2' || name === 'R2') out[PAD_INDEX[name]] = analog(Number(bi));
      else if (pressed(Number(bi))) out[PAD_INDEX[name]] = 1;
    }
    if (buttons.length >= 16) {
      if (pressed(12)) out[PAD_INDEX.Up] = 1;
      if (pressed(13)) out[PAD_INDEX.Down] = 1;
      if (pressed(14)) out[PAD_INDEX.Left] = 1;
      if (pressed(15)) out[PAD_INDEX.Right] = 1;
    }
    applyStick(axes[0], axes[1], 'LUp', 'LDown', 'LLeft', 'LRight');
    applyStick(axes[2], axes.length >= 6 ? axes[5] : axes[3], 'RUp', 'RDown', 'RLeft', 'RRight');
    return;
  }

  for (const [bi, name] of Object.entries(STD_BUTTON_MAP)) {
    if (pressed(Number(bi))) out[PAD_INDEX[name]] = 1;
  }
  const l2 = analog(6);
  const r2 = analog(7);
  if (l2 > 0) out[PAD_INDEX.L2] = l2;
  if (r2 > 0) out[PAD_INDEX.R2] = r2;
  applyStick(axes[0], axes[1], 'LUp', 'LDown', 'LLeft', 'LRight');
  applyStick(axes[2], axes[3], 'RUp', 'RDown', 'RLeft', 'RRight');
}

// -----------------------------------------------------------------------------
// BIOS IndexedDB Persistence & Validation
// -----------------------------------------------------------------------------
function openBiosDb() {
  return new Promise((resolve, reject) => {
    if (typeof indexedDB === 'undefined') return reject(new Error('IndexedDB unavailable'));
    const req = indexedDB.open(BIOS_DB_NAME, 1);
    req.onupgradeneeded = (ev) => {
      const db = ev.target.result;
      if (!db.objectStoreNames.contains(BIOS_STORE)) db.createObjectStore(BIOS_STORE);
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error || new Error('BIOS DB open failed'));
  });
}

async function readSavedBiosFromIdb() {
  try {
    const db = await openBiosDb();
    return await new Promise((resolve) => {
      const tx = db.transaction(BIOS_STORE, 'readonly');
      const req = tx.objectStore(BIOS_STORE).get(BIOS_KEY);
      req.onsuccess = () => resolve(req.result || null);
      req.onerror = () => resolve(null);
    });
  } catch (_) {
    return null;
  }
}

async function writeSavedBiosToIdb(record) {
  const db = await openBiosDb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(BIOS_STORE, 'readwrite');
    tx.objectStore(BIOS_STORE).put(record, BIOS_KEY);
    tx.oncomplete = () => resolve(true);
    tx.onerror = () => reject(tx.error);
  });
}

export async function clearEmulatorDatabases() {
  if (typeof indexedDB === 'undefined') return;
  for (const name of [BIOS_DB_NAME, 'citrine_ps2_memcards_v1', 'citrine_ps2_jit_cache_v1']) {
    await new Promise((res) => {
      const r = indexedDB.deleteDatabase(name);
      const t = setTimeout(res, 200);
      r.onsuccess = () => { clearTimeout(t); res(); };
      r.onerror = () => { clearTimeout(t); res(); };
      r.onblocked = () => { clearTimeout(t); res(); };
    });
  }
}

export function validatePs2BiosHeader(bytes, rawName) {
  if (!(bytes instanceof Uint8Array) || bytes.byteLength < 4 * 1024 * 1024) {
    throw new Error(`Invalid PS2 BIOS size (${formatBytes(bytes ? bytes.byteLength : 0)}; expected 4 MB .bin/.rom).`);
  }
  const dec = new TextDecoder('ascii');
  let romdirOffset = -1;
  const limit = Math.min(bytes.byteLength - 64, 512 * 1024);
  for (let i = 0; i < limit; i += 16) {
    if (
      bytes[i] === 0x52 && bytes[i + 1] === 0x45 && bytes[i + 2] === 0x53 &&
      bytes[i + 3] === 0x45 && bytes[i + 4] === 0x54 && bytes[i + 5] === 0x00 &&
      bytes[i + 16] === 0x52 && bytes[i + 17] === 0x4f && bytes[i + 18] === 0x4d &&
      bytes[i + 19] === 0x44 && bytes[i + 20] === 0x49 && bytes[i + 21] === 0x52
    ) {
      romdirOffset = i;
      break;
    }
  }
  if (romdirOffset < 0) {
    throw new Error('File is not a valid PlayStation 2 BIOS (missing RESET/ROMDIR table).');
  }
  let dataOffset = 0;
  let romver = '';
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  for (let pos = romdirOffset; pos + 16 <= bytes.byteLength; pos += 16) {
    if (bytes[pos] === 0) break;
    let end = pos;
    while (end < pos + 10 && bytes[end] !== 0) end++;
    const name = dec.decode(bytes.subarray(pos, end));
    const sz = dv.getUint32(pos + 12, true);
    if (name === 'ROMVER' && dataOffset + 14 <= bytes.byteLength) {
      romver = dec.decode(bytes.subarray(dataOffset, dataOffset + 14)).replace(/\0/g, '').trim();
      break;
    }
    dataOffset += (sz + 15) & ~15;
  }
  if (!romver || romver.length < 12) {
    throw new Error('PlayStation 2 BIOS is missing a valid ROMVER signature.');
  }
  const regionMap = { A: 'USA (NTSC-U)', E: 'Europe (PAL)', J: 'Japan (NTSC-J)', H: 'Asia', C: 'China' };
  const region = regionMap[romver[4]] || `Region ${romver[4]}`;
  const ver = `v${romver.slice(0, 2)}.${romver.slice(2, 4)}`;
  const d = romver.slice(6, 14);
  const date = /^\d{8}$/.test(d) ? `${d.slice(0, 4)}-${d.slice(4, 6)}-${d.slice(6, 8)}` : d;
  const filename = String(rawName || 'scph39001.bin').replace(/[^a-zA-Z0-9._-]/g, '_') || 'scph39001.bin';
  return {
    filename,
    version: ver,
    region,
    date,
    description: `${region} • ${ver} (${date})`,
    size: bytes.byteLength,
  };
}

// -----------------------------------------------------------------------------
// EmulatorStudioController
// -----------------------------------------------------------------------------
export class EmulatorStudioController {
  constructor(mountEl, callbacks) {
    this.mountEl = mountEl;
    this.cb = callbacks; // { buildAndPlayIso, getFocusIconClass, onEscapeFocus, onStatus }
    this.iframe = null;
    this.hostReady = false;
    this.hostBooting = false;
    this.reqSeq = 0;
    this.pendingCalls = new Map();

    // BIOS state
    this.biosRecord = null; // { meta, bytes, source: 'idb' | 'local-loopback' | 'user' }
    this.biosChecked = false;
    this.biosError = '';
    this.showBiosDrawer = false;

    // Display & performance preferences
    this.fastBoot = true;
    this.rendererPref = 'hw'; // 'hw' | 'sw'
    this.upscale = 1; // 1 | 2
    this.crisp = false;
    this.tvShader = 0; // 0 none, 1 scanlines, 8 CRT-Geom, 9 CRT Glow
    this.aspect = '4-3';
    this.eeCycleRate = 0; // 0, -1, -2, -3
    this.keepUp = false;
    this.volume = 85;
    this.muted = false;

    // Live VM & Citrine telemetry
    this.stats = {
      vmState: 0,
      speed: 0,
      vps: 0,
      vsync: 0,
      presented: 0,
      width: 640,
      height: 448,
      displayPath: 'webgpu',
      eeUsage: 0,
      gsUsage: 0,
      vu1Usage: 0,
      citrine: null,
    };
    this.lastBootTarget = null; // { kind: 'iso' | 'elf', name, file?, bytes? }
    this.queuedBootFn = null;

    // Console logs
    this.logs = []; // { stream, text, isGame }
    this.consoleOpen = true;
    this.consoleFilter = 'game'; // 'game' | 'all'

    // USB & Xbox 360 Controller management
    this.controllersOpen = false;
    this.showVirtualPad = false;
    this.hostDevices = [];
    this.parentDevices = new Map(); // index -> { index, id, mapping, profile, port, usbWheelPort, remapKey, state, canRumble }
    this.customRemaps = this.loadSavedRemaps();
    this.remapWizard = null; // { gamepadIndex, remapKey, deviceName, stepIdx, captured: {}, baselinePressed: Set }
    this.rumbleEnabled = true;
    this.keyboardPort = 1;
    this.keyboardCaptured = false;
    this.lastParentSent = [new Float32Array(PAD_INPUTS.length), new Float32Array(PAD_INPUTS.length)];

    this.onWindowMessage = this.onWindowMessage.bind(this);
    window.addEventListener('message', this.onWindowMessage);
    this.parentPadTimer = 0;
    const scheduleParentPadPoll = () => {
      if (this.parentPadTimer) clearTimeout(this.parentPadTimer);
      const fast = this.parentDevices.size > 0 && this.hostReady;
      this.parentPadTimer = setTimeout(() => {
        this.pollParentUsbGamepads(false);
        scheduleParentPadPoll();
      }, fast ? 8 : 400);
    };
    this.scheduleParentPadPoll = scheduleParentPadPoll;
    window.addEventListener('gamepadconnected', () => {
      this.pollParentUsbGamepads(true);
      scheduleParentPadPoll();
    });
    window.addEventListener('gamepaddisconnected', () => {
      this.pollParentUsbGamepads(true);
      scheduleParentPadPoll();
    });
    scheduleParentPadPoll();

    this.renderShell();
    this.ensureBiosDiscovered();
  }

  loadSavedRemaps() {
    try {
      return JSON.parse(localStorage.getItem('citrine_ps2_usb_remaps_v1') || '{}') || {};
    } catch (_) {
      return {};
    }
  }

  saveRemaps() {
    try {
      localStorage.setItem('citrine_ps2_usb_remaps_v1', JSON.stringify(this.customRemaps));
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // BIOS Discovery (IndexedDB first, then `citrine editor` loopback auto-detect)
  // ---------------------------------------------------------------------------
  async ensureBiosDiscovered() {
    if (this.biosRecord) return this.biosRecord;
    const saved = await readSavedBiosFromIdb();
    if (saved && saved.bytes && saved.meta) {
      const bytes = saved.bytes instanceof Uint8Array ? saved.bytes : new Uint8Array(saved.bytes);
      this.biosRecord = { meta: saved.meta, bytes, source: 'idb' };
      this.biosChecked = true;
      this.updateUiStatus();
      return this.biosRecord;
    }

    // Probe local loopback `citrine editor` `/api/local-bios/info`
    try {
      const resp = await fetch('./api/local-bios/info', { cache: 'no-store', credentials: 'same-origin' });
      if (resp.ok) {
        const info = await resp.json();
        if (info && info.ok && info.available) {
          const dataResp = await fetch('./api/local-bios/data', { cache: 'no-store', credentials: 'same-origin' });
          if (dataResp.ok) {
            const bytes = new Uint8Array(await dataResp.arrayBuffer());
            const meta = validatePs2BiosHeader(bytes, info.filename || 'scph39001.bin');
            this.biosRecord = { meta, bytes, source: 'local-loopback' };
            this.biosChecked = true;
            this.appendLog('info', `[BIOS] Auto-loaded local PCSX2 BIOS: ${meta.filename} (${meta.description})`);
            this.updateUiStatus();
            return this.biosRecord;
          }
        }
      }
    } catch (_) {}

    this.biosChecked = true;
    this.updateUiStatus();
    return null;
  }

  async ingestUserBiosFile(fileOrBytes, rawName) {
    this.biosError = '';
    try {
      const bytes =
        fileOrBytes instanceof Uint8Array
          ? fileOrBytes
          : new Uint8Array(await fileOrBytes.arrayBuffer());
      const name = rawName || (fileOrBytes && fileOrBytes.name) || 'ps2_bios.bin';
      const meta = validatePs2BiosHeader(bytes, name);
      await writeSavedBiosToIdb({ meta, bytes: bytes.slice(0) });
      this.biosRecord = { meta, bytes, source: 'user' };
      this.showBiosDrawer = false;
      this.appendLog('info', `[BIOS] Installed ${meta.filename} (${meta.description})`);
      if (this.hostReady) {
        await this.callHost('load-bios', { filename: meta.filename, bytes });
      }
      this.updateUiStatus();
      if (this.queuedBootFn) {
        const fn = this.queuedBootFn;
        this.queuedBootFn = null;
        await fn();
      }
      return meta;
    } catch (err) {
      this.biosError = err && err.message ? err.message : String(err);
      this.updateUiStatus();
      throw err;
    }
  }

  async forgetSavedBios() {
    await clearEmulatorDatabases();
    this.biosRecord = null;
    this.showBiosDrawer = true;
    this.updateUiStatus();
  }

  // ---------------------------------------------------------------------------
  // Lazy Iframe Lifecycle & postMessage RPC
  // ---------------------------------------------------------------------------
  async ensureHostMounted() {
    if (this.iframe && this.hostReady) return;
    if (this.hostMountPromise) return this.hostMountPromise;

    this.hostBooting = true;
    this.updateUiStatus();

    this.hostMountPromise = new Promise((resolve, reject) => {
      const slot = this.mountEl.querySelector('#emu-iframe-slot');
      if (!slot) {
        this.hostBooting = false;
        this.hostMountPromise = null;
        return reject(new Error('Emulator viewport mount missing'));
      }
      slot.innerHTML = '';
      const ifr = document.createElement('iframe');
      ifr.id = 'emu-host-iframe';
      ifr.className = 'emu-host-iframe';
      ifr.title = 'TabStationToo PlayStation 2 Emulator Viewport';
      ifr.setAttribute('allow', 'gamepad; autoplay; fullscreen; hid');
      const qs = this.rendererPref === 'sw' ? '?renderer=sw' : '';
      ifr.src = `./emulator/host.html${qs}`;
      this.iframe = ifr;
      this.hostReady = false;

      const timeout = setTimeout(() => {
        this.hostBooting = false;
        this.hostMountPromise = null;
        reject(new Error('Timed out waiting for pcsx2-wasm host iframe to initialize.'));
      }, 60000);

      this.hostReadyResolver = () => {
        clearTimeout(timeout);
        this.hostBooting = false;
        this.hostMountPromise = null;
        resolve();
      };
      this.hostReadyRejecter = (err) => {
        clearTimeout(timeout);
        this.hostBooting = false;
        this.hostMountPromise = null;
        reject(err);
      };

      slot.appendChild(ifr);
    });

    await this.hostMountPromise;

    if (this.biosRecord) {
      await this.callHost('load-bios', {
        filename: this.biosRecord.meta.filename,
        bytes: this.biosRecord.bytes,
      });
    }
    await this.syncDisplayAndAudioSettings();
  }

  unloadHost() {
    if (this.iframe) {
      try {
        this.iframe.src = 'about:blank';
        this.iframe.remove();
      } catch (_) {}
      this.iframe = null;
    }
    this.hostReady = false;
    this.hostBooting = false;
    this.hostMountPromise = null;
    this.stats.vmState = 0;
    this.stats.speed = 0;
    this.stats.vps = 0;
    this.stats.citrine = null;
    this.appendLog('info', '[Emulator] Unloaded pcsx2-wasm runtime and freed 512 MB SharedArrayBuffer.');
    this.updateUiStatus();
  }

  postToHost(payload, transfer) {
    if (!this.iframe || !this.iframe.contentWindow) return;
    this.iframe.contentWindow.postMessage({ target: 'citrine-ps2-host', ...payload }, '*', transfer || []);
  }

  callHost(cmd, payload = {}, timeoutMs = 20000) {
    return new Promise((resolve, reject) => {
      if (!this.iframe || !this.iframe.contentWindow) {
        return reject(new Error('Emulator host iframe is not mounted.'));
      }
      const reqId = `req_${++this.reqSeq}`;
      const timer = setTimeout(() => {
        this.pendingCalls.delete(reqId);
        reject(new Error(`Emulator host command '${cmd}' timed out.`));
      }, timeoutMs);
      this.pendingCalls.set(reqId, (res) => {
        clearTimeout(timer);
        if (res && res.ok === false) reject(new Error(res.error || `Command ${cmd} failed`));
        else resolve(res);
      });
      this.postToHost({ cmd, reqId, ...payload });
    });
  }

  async syncDisplayAndAudioSettings() {
    if (!this.hostReady) return;
    await this.callHost('set-display', {
      upscale: this.upscale,
      crisp: this.crisp,
      tvShader: this.tvShader,
      aspect: this.aspect,
    }).catch(() => {});
    await this.callHost('set-performance', {
      eeCycleRate: this.eeCycleRate,
      keepUp: this.keepUp,
    }).catch(() => {});
    await this.callHost('set-audio', {
      volume: this.volume,
      muted: this.muted,
    }).catch(() => {});
    await this.callHost('set-rumble', { enabled: this.rumbleEnabled }).catch(() => {});
    for (const [remapKey, remap] of Object.entries(this.customRemaps)) {
      await this.callHost('set-pad-remap', { remapKey, remap }).catch(() => {});
    }
  }

  onWindowMessage(ev) {
    const m = ev.data;
    if (!m || m.source !== 'citrine-ps2-host') return;
    if (this.iframe && ev.source !== this.iframe.contentWindow) return;

    switch (m.type) {
      case 'ready': {
        this.hostReady = true;
        this.stats.displayPath = m.displayPath || this.stats.displayPath;
        if (this.hostReadyResolver) {
          const r = this.hostReadyResolver;
          this.hostReadyResolver = null;
          r();
        }
        this.updateUiStatus();
        break;
      }
      case 'reply': {
        const fn = this.pendingCalls.get(m.reqId);
        if (fn) {
          this.pendingCalls.delete(m.reqId);
          fn(m);
        }
        break;
      }
      case 'stats': {
        const wasRunning = this.stats.vmState === 2;
        this.stats = Object.assign(this.stats, m);
        if (!wasRunning && this.stats.vmState === 2) {
          this.lastParentSent[0].fill(-1);
          this.lastParentSent[1].fill(-1);
          this.pollParentUsbGamepads(false);
        }
        this.renderLiveTelemetryOnly();
        break;
      }
      case 'console': {
        this.appendLog(m.stream || 'stdout', m.text || '');
        break;
      }
      case 'controllers': {
        this.hostDevices = m.devices || [];
        this.keyboardPort = m.keyboardPort ?? this.keyboardPort;
        this.keyboardCaptured = Boolean(m.keyboardCaptured);
        this.updateControllersBanner();
        if (this.controllersOpen) this.renderControllersDrawerContents();
        break;
      }
      case 'rumble': {
        this.playParentRumble(m.port || 1, m.strong || 0, m.weak || 0);
        break;
      }
      case 'escape-focus': {
        if (this.cb.onEscapeFocus) this.cb.onEscapeFocus();
        break;
      }
      case 'error': {
        this.appendLog('stderr', `[Emulator Error] ${m.message || 'Unknown error'}`);
        if (this.hostReadyRejecter) {
          const rej = this.hostReadyRejecter;
          this.hostReadyRejecter = null;
          this.hostReadyResolver = null;
          rej(new Error(m.message || 'Emulator failed to load'));
        }
        this.updateUiStatus();
        break;
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Boot Entry Points (`.ISO` File/Blob & `BOOT.ELF` Bytes)
  // ---------------------------------------------------------------------------
  async bootIsoFile(fileOrBlob, displayName = 'citrine_game.iso') {
    this.lastBootTarget = { kind: 'iso', name: displayName, file: fileOrBlob };
    await this.ensureBiosDiscovered();
    if (!this.biosRecord) {
      this.queuedBootFn = () => this.bootIsoFile(fileOrBlob, displayName);
      this.showBiosDrawer = true;
      this.updateUiStatus();
      if (this.cb.onStatus) this.cb.onStatus('ready', 'Select PS2 BIOS in Play tab to start');
      return false;
    }

    await this.ensureHostMounted();
    await this.callHost('boot-iso', {
      file: fileOrBlob,
      name: displayName,
      fastBoot: this.fastBoot,
    }, 30000);
    this.appendLog('info', `[Boot] Fast-booting ${displayName} (${formatBytes(fileOrBlob.size || 0)})…`);
    this.updateUiStatus();
    return true;
  }

  async bootElfBytes(elfBytes, displayName = 'BOOT.ELF') {
    const copy = elfBytes instanceof Uint8Array ? elfBytes.slice(0) : new Uint8Array(elfBytes);
    this.lastBootTarget = { kind: 'elf', name: displayName, bytes: copy };
    await this.ensureBiosDiscovered();
    if (!this.biosRecord) {
      this.queuedBootFn = () => this.bootElfBytes(copy, displayName);
      this.showBiosDrawer = true;
      this.updateUiStatus();
      if (this.cb.onStatus) this.cb.onStatus('ready', 'Select PS2 BIOS in Play tab to boot ELF');
      return false;
    }

    await this.ensureHostMounted();
    await this.callHost('boot-elf', {
      bytes: copy,
      name: displayName,
    }, 30000);
    this.appendLog('info', `[Boot] Booting ${displayName} (${formatBytes(copy.byteLength)})…`);
    this.updateUiStatus();
    return true;
  }

  async stopVm() {
    if (!this.hostReady) return;
    await this.callHost('stop');
    this.updateUiStatus();
  }

  // ---------------------------------------------------------------------------
  // Parent-Frame USB & Xbox 360 Controller Polling + Remap Wizard + Rumble
  // ---------------------------------------------------------------------------
  pollParentUsbGamepads(forceUi) {
    if (!navigator.getGamepads) return;
    let list;
    try {
      list = navigator.getGamepads();
    } catch (_) {
      return;
    }
    if (!list) return;

    let changed = false;
    for (let i = 0; i < list.length; i++) {
      const gp = list[i];
      if (!gp || !gp.connected) continue;
      let dev = this.parentDevices.get(gp.index);
      if (!dev) {
        const profile = classifyUsbController(gp);
        const rank = this.parentDevices.size;
        const remapKey = profile.vid && profile.pid ? `${profile.vid}:${profile.pid}` : String(gp.id || 'usb').slice(0, 64);
        dev = {
          index: gp.index,
          id: gp.id,
          mapping: gp.mapping || '',
          profile,
          remapKey,
          port: rank === 0 ? 1 : rank === 1 ? 2 : 0,
          usbWheelPort: -1,
          canRumble: Boolean(gp.vibrationActuator && typeof gp.vibrationActuator.playEffect === 'function'),
          state: new Float32Array(PAD_INPUTS.length),
        };
        this.parentDevices.set(gp.index, dev);
        changed = true;
        this.appendLog(
          'info',
          `[USB Controller] Detected ${profile.displayName} (${profile.badge}${profile.vid ? ` • ${profile.vid}:${profile.pid}` : ''}) → Player ${dev.port || 'Off'}`
        );
      }

      if (this.remapWizard && this.remapWizard.gamepadIndex === gp.index) {
        this.stepRemapWizard(gp);
        continue;
      }

      mapUsbGamepadToDualShock2(gp, dev.profile, dev.state, this.customRemaps[dev.remapKey]);
    }

    for (const [idx, dev] of this.parentDevices.entries()) {
      const gp = list[idx];
      if (!gp || !gp.connected) {
        this.parentDevices.delete(idx);
        changed = true;
        this.appendLog('info', `[USB Controller] Disconnected ${dev.profile.displayName}`);
      }
    }

    // Forward parent USB pad state when parent window holds focus (so Xbox 360 works while editing!)
    const iframeFocused = document.activeElement === this.iframe;
    if (this.hostReady && !iframeFocused) {
      for (let port = 1; port <= 2; port++) {
        const merged = new Float32Array(PAD_INPUTS.length);
        for (const dev of this.parentDevices.values()) {
          if (dev.port !== port) continue;
          for (let k = 0; k < PAD_INPUTS.length; k++) {
            if (dev.state[k] > merged[k]) merged[k] = dev.state[k];
          }
        }
        const prev = this.lastParentSent[port - 1];
        let diff = false;
        for (let k = 0; k < PAD_INPUTS.length; k++) {
          if (Math.abs(merged[k] - prev[k]) > 0.002) {
            diff = true;
            break;
          }
        }
        if (diff) {
          prev.set(merged);
          this.postToHost({ cmd: 'external-pad', port, values: Array.from(merged) });
        }
      }
    } else if (this.hostReady && iframeFocused) {
      // Clear parent-forwarded overlay so iframe's direct poll owns 100%
      for (let port = 1; port <= 2; port++) {
        const prev = this.lastParentSent[port - 1];
        if (prev.some((v) => v > 0)) {
          prev.fill(0);
          this.postToHost({ cmd: 'external-pad', port, values: Array.from(prev) });
        }
      }
    }

    if (changed || forceUi) {
      this.updateControllersBanner();
      if (this.controllersOpen) this.renderControllersDrawerContents();
    }
  }

  playParentRumble(port, strong, weak) {
    if (!this.rumbleEnabled || !navigator.getGamepads) return;
    if (document.activeElement === this.iframe) return; // iframe already rumbles directly
    const list = navigator.getGamepads();
    for (const dev of this.parentDevices.values()) {
      if (dev.port !== port) continue;
      const gp = list && list[dev.index];
      const act = gp && gp.vibrationActuator;
      if (!act || typeof act.playEffect !== 'function') continue;
      try {
        if (strong > 0 || weak > 0) {
          act.playEffect('dual-rumble', {
            duration: 1000,
            strongMagnitude: strong,
            weakMagnitude: weak,
          }).catch(() => {});
        } else if (typeof act.reset === 'function') {
          act.reset().catch(() => {});
        }
      } catch (_) {}
    }
  }

  startRemapWizard(gamepadIndex) {
    const dev = this.parentDevices.get(gamepadIndex) ||
      this.getMergedControllerList().find((d) => d.index === gamepadIndex);
    if (!dev) return;
    const list = navigator.getGamepads ? navigator.getGamepads() : [];
    const gp = list && list[gamepadIndex];
    const baseline = new Set();
    if (gp && gp.buttons) {
      gp.buttons.forEach((b, idx) => {
        if (b && (b.pressed || b.value > 0.5)) baseline.add(idx);
      });
    }
    this.remapWizard = {
      gamepadIndex,
      remapKey: dev.remapKey || (dev.vid && dev.pid ? `${dev.vid}:${dev.pid}` : dev.name),
      deviceName: dev.name || (dev.profile && dev.profile.displayName) || 'USB Controller',
      stepIdx: 0,
      captured: {},
      waitingRelease: baseline.size > 0,
    };
    this.renderControllersDrawerContents();
  }

  stepRemapWizard(gp) {
    const wiz = this.remapWizard;
    if (!wiz || !gp || !gp.buttons) return;
    const anyDown = gp.buttons.some((b) => b && (b.pressed || b.value > 0.6));
    if (wiz.waitingRelease) {
      if (!anyDown) wiz.waitingRelease = false;
      return;
    }
    for (let bi = 0; bi < gp.buttons.length; bi++) {
      const b = gp.buttons[bi];
      if (b && (b.pressed || b.value > 0.65)) {
        const step = REMAP_WIZARD_STEPS[wiz.stepIdx];
        wiz.captured[step.input] = bi;
        wiz.stepIdx++;
        wiz.waitingRelease = true;
        if (wiz.stepIdx >= REMAP_WIZARD_STEPS.length) {
          const remap = { buttons: Object.assign({}, wiz.captured) };
          this.customRemaps[wiz.remapKey] = remap;
          this.saveRemaps();
          if (this.hostReady) {
            this.callHost('set-pad-remap', { remapKey: wiz.remapKey, remap }).catch(() => {});
          }
          this.remapWizard = null;
        }
        this.renderControllersDrawerContents();
        return;
      }
    }
  }

  getMergedControllerList() {
    if (this.hostDevices && this.hostDevices.length > 0) {
      return this.hostDevices.map((d) => ({
        ...d,
        remapKey: d.vid && d.pid ? `${d.vid}:${d.pid}` : String(d.id || d.name).slice(0, 64),
      }));
    }
    const out = [];
    for (const dev of this.parentDevices.values()) {
      const active = [];
      for (let i = 0; i < PAD_INPUTS.length; i++) {
        if (dev.state[i] >= 0.25) active.push(PAD_INPUTS[i]);
      }
      out.push({
        index: dev.index,
        id: dev.id,
        name: dev.profile.displayName,
        kind: dev.profile.kind,
        badge: dev.profile.badge,
        layout: dev.profile.layout,
        vid: dev.profile.vid,
        pid: dev.profile.pid,
        port: dev.port,
        usbWheelPort: dev.usbWheelPort,
        canRumble: dev.canRumble,
        remapKey: dev.remapKey,
        hasCustomRemap: Boolean(this.customRemaps[dev.remapKey]),
        activeInputs: active.slice(0, 6),
      });
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // Logging Filtering (`Game Output` vs `All PCSX2 Logs`)
  // ---------------------------------------------------------------------------
  isNoisePcsx2Line(line) {
    return (
      /^(?:pcsx2-wasm:|WebGPU|Host::|VMManager|CDVD|BiosFound|EE\/|IOP\/|SPU2|PAD:|Pad:|MTGS|GameDB|\(GameDB\)|\(SYSTEM\.CNF\)|ELF\s*\(|HLE|DEV9|USB|vtlb|microVU|Loading\s|Applying\s|#\s*Initialize|PlayStation 2 ==|ROM directory)/i.test(line) ||
      /^\(0x[0-9a-f]+\)$/i.test(line)
    );
  }

  appendLog(stream, rawText) {
    const cleanRaw = String(rawText || '').replace(/\x1b\[[0-9;]*[a-zA-Z]/g, '');
    const lines = cleanRaw.split(/\r?\n/);
    for (const line of lines) {
      const stripped = line.replace(/[\x00-\x08\x0b-\x1f]/g, '').replace(/^\[\s*\d+\.\d+\]\s*/, '');
      const trimmed = stripped.trim();
      if (!trimmed) continue;
      const isGame = stream === 'info' || !this.isNoisePcsx2Line(trimmed);
      this.logs.push({ stream, text: stripped, isGame });
    }
    if (this.logs.length > 1500) {
      this.logs = this.logs.slice(-1500);
    }
    this.renderConsolePre();
  }

  // ---------------------------------------------------------------------------
  // DOM Rendering & Event Wiring
  // ---------------------------------------------------------------------------
  renderShell() {
    const focusIcon = this.cb.getFocusIconClass ? this.cb.getFocusIconClass() : 'fa-solid fa-expand';
    this.mountEl.innerHTML = `
      <div class="emu-shell">
        <!-- Row 1: Primary Emulator Transport, Graphics, Audio & USB Controller Bar -->
        <div class="subtab-bar emu-toolbar">
          <div class="subtab-bar-group">
            <button type="button" id="emu-btn-play" class="export-btn mini-btn export-btn-primary icon-btn" title="Compile active workspace, master PS2 .ISO &amp; boot/reboot in TabStationToo (Ctrl+Shift+R)">
              <i class="fa-solid fa-play"></i>
              <span id="emu-btn-play-label">Play .ISO</span>
            </button>
            <button type="button" id="emu-btn-stop" class="export-btn mini-btn icon-btn" title="Stop running PlayStation 2 VM" disabled>
              <i class="fa-solid fa-stop"></i>
              <span>Stop</span>
            </button>
            <button type="button" id="emu-btn-unload" class="export-btn mini-btn icon-btn hidden" title="Power off &amp; unload pcsx2-wasm iframe (frees 512 MB SharedArrayBuffer)">
              <i class="fa-solid fa-power-off"></i>
            </button>
            <label class="wb-chk" title="Skip Sony PlayStation 2 BIOS intro animation on disc boot">
              <input type="checkbox" id="emu-chk-fastboot" checked />
              <span>Fast</span>
            </label>
            <select id="emu-sel-scale" class="select-control compact-select" title="Graphics Synthesizer renderer &amp; internal resolution">
              <option value="hw1" selected>WebGPU 1×</option>
              <option value="hw2">WebGPU 2×</option>
              <option value="sw1">Software 2D</option>
            </select>
            <select id="emu-sel-shader" class="select-control compact-select" title="CRT &amp; pixel presentation filter">
              <option value="smooth" selected>Smooth</option>
              <option value="crisp">Crisp Pixel</option>
              <option value="crt8">CRT-Geom</option>
              <option value="crt9">CRT Glow</option>
              <option value="scan1">Scanlines</option>
            </select>
            <select id="emu-sel-aspect" class="select-control compact-select" title="Display aspect ratio">
              <option value="4-3" selected>4:3</option>
              <option value="16-9">16:9</option>
              <option value="stretch">Fill</option>
            </select>
          </div>

          <div class="subtab-bar-group">
            <button type="button" id="emu-btn-controllers" class="export-btn mini-btn icon-btn" title="Configure USB Controllers, Xbox 360 Mapping, Rumble, Keyboard &amp; Virtual DualShock 2">
              <i class="fa-solid fa-gamepad"></i>
              <span id="emu-pad-badge">Pads</span>
            </button>
            <button type="button" id="emu-btn-mute" class="export-btn mini-btn icon-btn" title="Mute / Unmute SPU2 Web Audio">
              <i id="emu-icon-vol" class="fa-solid fa-volume-high"></i>
            </button>
            <button type="button" id="emu-btn-savestate" class="export-btn mini-btn icon-btn" title="Quick Save State (F1)">
              <i class="fa-solid fa-bookmark"></i>
            </button>
            <button type="button" id="emu-btn-loadstate" class="export-btn mini-btn icon-btn" title="Quick Load State (F3)">
              <i class="fa-solid fa-rotate-left"></i>
            </button>
            <button type="button" id="emu-btn-snap" class="export-btn mini-btn icon-btn" title="Save current GS frame as .PNG screenshot">
              <i class="fa-solid fa-camera"></i>
            </button>
            <button type="button" id="emu-btn-bios" class="export-btn mini-btn icon-btn" title="Manage PlayStation 2 BIOS (.bin / .rom)">
              <i class="fa-solid fa-microchip"></i>
              <span id="emu-bios-pill">BIOS</span>
            </button>
            <button type="button" id="emu-btn-fullscreen" class="export-btn mini-btn icon-btn" title="Fullscreen Emulator Viewport">
              <i class="fa-solid fa-up-right-and-down-left-from-center"></i>
            </button>
            <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="play" title="Toggle Play Tab Focus Mode">
              <i class="${escHtml(focusIcon)}"></i>
            </button>
          </div>
        </div>

        <!-- Row 2: Live PS2 & Citrine SPRAM Telemetry HUD Strip -->
        <div id="emu-telemetry-bar" class="emu-telemetry-bar">
          <span id="emu-kpi-state" class="wb-badge">Idle (0 MB)</span>
          <span id="emu-kpi-speed" class="wb-meta">Speed: —</span>
          <span id="emu-kpi-threads" class="wb-meta">EE/GS: —</span>
          <span id="emu-kpi-citrine" class="wb-meta hidden"></span>
          <span id="emu-kpi-pad" class="wb-meta" style="margin-left:auto">Keyboard (P1)</span>
        </div>

        <!-- Collapsible Drawer A: BIOS Intake / Management -->
        <div id="emu-bios-drawer" class="emu-drawer hidden">
          <div class="emu-bios-card">
            <div class="emu-bios-head">
              <strong><i class="fa-solid fa-microchip"></i> PlayStation 2 BIOS Setup (100% Local Browser Storage)</strong>
              <button type="button" id="emu-bios-close" class="export-btn mini-btn">Close</button>
            </div>
            <p class="wb-meta" id="emu-bios-status-text">
              TabStationToo requires a 4 MB PlayStation 2 BIOS dump (e.g. <code>SCPH-39001.bin</code>) from your own console. It is validated locally and cached in IndexedDB — never uploaded anywhere.
            </p>
            <div id="emu-bios-error" class="load-github-error hidden"></div>
            <div class="subtab-bar-group" style="margin-top:0.35rem">
              <label class="export-btn mini-btn export-btn-primary wb-file-btn icon-btn">
                <i class="fa-solid fa-folder-open"></i>
                <span>Select PS2 BIOS (.bin / .rom)</span>
                <input type="file" id="emu-inp-bios" accept=".bin,.rom,.rom0,application/octet-stream" class="hidden" />
              </label>
              <button type="button" id="emu-btn-forget-bios" class="export-btn mini-btn danger-btn hidden">
                <i class="fa-solid fa-trash-can"></i> Forget Saved BIOS
              </button>
            </div>
          </div>
        </div>

        <!-- Collapsible Drawer B: USB Controllers, Xbox 360 Mapping, Rumble & Virtual Pad -->
        <div id="emu-controllers-drawer" class="emu-drawer hidden"></div>

        <!-- Main Emulator Viewport Area -->
        <div id="emu-viewport-box" class="emu-viewport-box">
          <div id="emu-idle-splash" class="emu-idle-splash">
            <div class="wb-empty-card emu-splash-card">
              <h3><i class="fa-solid fa-tv"></i> PlayStation 2 In-Browser Emulator (TabStationToo)</h3>
              <p>Run your Crystal PlayStation 2 game directly inside Citrine Web Studio via <strong>PCSX2 WebAssembly</strong> (EE/IOP/VU1 JIT + WebGPU GS hardware rasterizer + SPU2 Web Audio + USB Xbox 360 / DualShock gamepad support).</p>
              <div class="subtab-bar-group" style="justify-content:center;margin-top:0.45rem">
                <button type="button" id="emu-splash-play" class="export-btn export-btn-primary icon-btn">
                  <i class="fa-solid fa-play"></i>
                  <span>Build &amp; Play .ISO (Ctrl+Shift+R)</span>
                </button>
                <label class="export-btn wb-file-btn icon-btn" title="Boot any local PlayStation 2 .ISO or .ELF file directly">
                  <i class="fa-solid fa-compact-disc"></i>
                  <span>Boot Local .ISO / .ELF</span>
                  <input type="file" id="emu-inp-local-disc" accept=".iso,.bin,.chd,.cso,.zso,.elf" class="hidden" />
                </label>
              </div>
              <div id="emu-splash-usb-hint" class="wb-meta" style="margin-top:0.45rem">
                Plug in an <strong>Xbox 360</strong>, Xbox, DualSense/DualShock, or USB controller and press any button to auto-detect.
              </div>
            </div>
          </div>
          <div id="emu-iframe-slot" class="emu-iframe-slot hidden"></div>
        </div>

        <!-- Optional Compact On-Screen Virtual DualShock 2 Bar -->
        <div id="emu-vpad-bar" class="emu-vpad-bar hidden"></div>

        <!-- Collapsible Bottom Drawer: Live PS2 EE / IOP Console Output -->
        <div class="emu-console-panel">
          <div class="emu-console-header">
            <div class="subtab-bar-group">
              <button type="button" id="emu-btn-toggle-console" class="export-btn mini-btn icon-btn">
                <i id="emu-console-chevron" class="fa-solid fa-chevron-down"></i>
                <span>PS2 Console (puts / EE / IOP)</span>
              </button>
              <button type="button" id="emu-filter-game" class="export-btn mini-btn active" title="Show Crystal puts output &amp; game messages">Game</button>
              <button type="button" id="emu-filter-all" class="export-btn mini-btn" title="Show full PCSX2 core &amp; WebGPU diagnostic log">All Logs</button>
            </div>
            <div class="subtab-bar-group">
              <select id="emu-sel-clock" class="select-control compact-select" title="EE CPU cycle rate (underclock helps slower laptops hit 60 FPS)">
                <option value="0" selected>EE 100%</option>
                <option value="-1">EE 75%</option>
                <option value="-2">EE 60%</option>
                <option value="-3">EE 50%</option>
              </select>
              <button type="button" id="emu-btn-copy-log" class="export-btn mini-btn" title="Copy PS2 console output"><i class="fa-regular fa-copy"></i></button>
              <button type="button" id="emu-btn-clear-log" class="export-btn mini-btn" title="Clear PS2 console output"><i class="fa-solid fa-eraser"></i></button>
            </div>
          </div>
          <pre id="emu-console-pre" class="emu-console-pre"></pre>
        </div>

        <!-- Clean GPL-3.0 Standalone Runtime Attribution Footer -->
        <footer class="emu-license-footer">
          <span>Emulator: <a href="https://github.com/TabStationToo/TabStationToo" target="_blank" rel="noopener">TabStationToo</a> (built on <a href="https://github.com/PCSX2/pcsx2" target="_blank" rel="noopener">PCSX2</a>) • Standalone <a href="./emulator/COPYING.GPLv3" target="_blank" rel="noopener">GPL-3.0</a> runtime (<a href="https://github.com/sol-vin/tabstationtoo" target="_blank" rel="noopener">Source</a>)</span>
        </footer>
      </div>
    `;

    this.renderVirtualPadBar();
    this.wireEvents();
    this.updateUiStatus();
  }

  renderVirtualPadBar() {
    const bar = this.mountEl.querySelector('#emu-vpad-bar');
    if (!bar) return;
    const btns = [
      ['Up', '↑'], ['Down', '↓'], ['Left', '←'], ['Right', '→'],
      ['Square', '□'], ['Cross', '✕'], ['Circle', '○'], ['Triangle', '△'],
      ['L1', 'L1'], ['R1', 'R1'], ['L2', 'L2'], ['R2', 'R2'],
      ['Select', 'Select'], ['Start', 'Start'],
    ];
    bar.innerHTML = `
      <span class="wb-meta">Virtual Pad (P1):</span>
      ${btns
        .map(
          ([input, lbl]) =>
            `<button type="button" class="export-btn mini-btn emu-vpad-btn" data-vpad="${input}">${lbl}</button>`
        )
        .join('')}
    `;
    bar.querySelectorAll('[data-vpad]').forEach((btn) => {
      const name = btn.dataset.vpad;
      const send = (val) => {
        btn.classList.toggle('active', val > 0);
        if (this.hostReady) this.postToHost({ cmd: 'virtual-pad', input: name, value: val });
      };
      btn.addEventListener('pointerdown', (e) => {
        e.preventDefault();
        btn.setPointerCapture(e.pointerId);
        send(1);
      });
      btn.addEventListener('pointerup', () => send(0));
      btn.addEventListener('pointercancel', () => send(0));
    });
  }

  renderControllersDrawerContents() {
    const drawer = this.mountEl.querySelector('#emu-controllers-drawer');
    if (!drawer) return;
    const devices = this.getMergedControllerList();

    if (this.remapWizard) {
      const step = REMAP_WIZARD_STEPS[this.remapWizard.stepIdx];
      drawer.innerHTML = `
        <div class="emu-pad-card">
          <div class="emu-bios-head">
            <strong><i class="fa-solid fa-wand-magic-sparkles"></i> Mapping ${escHtml(this.remapWizard.deviceName)} (${this.remapWizard.stepIdx + 1}/${REMAP_WIZARD_STEPS.length})</strong>
            <button type="button" id="emu-remap-cancel" class="export-btn mini-btn">Cancel</button>
          </div>
          <p class="wb-meta" style="margin:0.35rem 0">
            Press the button on your USB controller for: <strong>${escHtml(step.label)}</strong>
          </p>
          <button type="button" id="emu-remap-skip" class="export-btn mini-btn">Skip This Control</button>
        </div>
      `;
      drawer.querySelector('#emu-remap-cancel')?.addEventListener('click', () => {
        this.remapWizard = null;
        this.renderControllersDrawerContents();
      });
      drawer.querySelector('#emu-remap-skip')?.addEventListener('click', () => {
        this.remapWizard.stepIdx++;
        if (this.remapWizard.stepIdx >= REMAP_WIZARD_STEPS.length) {
          const remap = { buttons: Object.assign({}, this.remapWizard.captured) };
          this.customRemaps[this.remapWizard.remapKey] = remap;
          this.saveRemaps();
          if (this.hostReady) this.callHost('set-pad-remap', { remapKey: this.remapWizard.remapKey, remap }).catch(() => {});
          this.remapWizard = null;
        }
        this.renderControllersDrawerContents();
      });
      return;
    }

    const deviceRows =
      devices.length === 0
        ? `<div class="wb-meta" style="padding:0.35rem 0">No USB controllers detected yet. Plug in an <strong>Xbox 360</strong>, Xbox One/Series, DualShock/DualSense, Switch Pro, or USB gamepad and press any face button.</div>`
        : devices
            .map((d) => {
              const activeStr =
                d.activeInputs && d.activeInputs.length > 0
                  ? `<span class="wb-badge">${escHtml(d.activeInputs.join(' + '))}</span>`
                  : `<span class="wb-meta">${d.vid ? `${escHtml(d.vid)}:${escHtml(d.pid)}` : escHtml(d.layout || 'standard')}</span>`;
              return `
                <div class="emu-usb-row">
                  <div class="emu-usb-info">
                    <strong><i class="fa-brands fa-usb"></i> ${escHtml(d.name)}</strong>
                    <span class="wb-badge">${escHtml(d.badge)}</span>
                    ${activeStr}
                  </div>
                  <div class="subtab-bar-group">
                    <select class="select-control compact-select" data-pad-port-idx="${d.index}" title="Assign to PlayStation 2 DualShock 2 Controller Port">
                      <option value="1" ${d.port === 1 ? 'selected' : ''}>PS2 Port 1</option>
                      <option value="2" ${d.port === 2 ? 'selected' : ''}>PS2 Port 2</option>
                      <option value="0" ${!d.port ? 'selected' : ''}>Unplugged</option>
                    </select>
                    <select class="select-control compact-select" data-usb-wheel-idx="${d.index}" title="Optional PS2 OHCI USB Port 1/2 Driving Force Wheel Emulation">
                      <option value="-1" ${d.usbWheelPort === -1 || d.usbWheelPort === undefined ? 'selected' : ''}>USB Wheel: Off</option>
                      <option value="0" ${d.usbWheelPort === 0 ? 'selected' : ''}>PS2 USB 1 (Driving Force Pro)</option>
                      <option value="1" ${d.usbWheelPort === 1 ? 'selected' : ''}>PS2 USB 2 (Driving Force Pro)</option>
                    </select>
                    <button type="button" class="export-btn mini-btn" data-remap-idx="${d.index}" title="Customize button mapping for this USB controller">
                      ${d.hasCustomRemap ? 'Remapped' : 'Remap'}
                    </button>
                    ${
                      d.hasCustomRemap
                        ? `<button type="button" class="export-btn mini-btn" data-reset-remap="${escHtml(d.remapKey)}" title="Restore default auto-detected mapping">Reset</button>`
                        : ''
                    }
                  </div>
                </div>
              `;
            })
            .join('');

    drawer.innerHTML = `
      <div class="emu-pad-card">
        <div class="emu-bios-head">
          <strong><i class="fa-solid fa-gamepad"></i> USB Controllers, Xbox 360 Auto-Mapper &amp; DualShock 2 Ports</strong>
          <div class="subtab-bar-group">
            <label class="wb-chk" title="Enable DualShock 2 large &amp; small vibration motors on Xbox 360 / XInput / DualSense USB pads">
              <input type="checkbox" id="emu-chk-rumble" ${this.rumbleEnabled ? 'checked' : ''} />
              <span>Rumble</span>
            </label>
            <button type="button" id="emu-btn-test-rumble" class="export-btn mini-btn">Test Rumble</button>
            <label class="wb-chk" title="Show clickable on-screen DualShock 2 buttons below the viewport">
              <input type="checkbox" id="emu-chk-vpad" ${this.showVirtualPad ? 'checked' : ''} />
              <span>On-Screen Pad</span>
            </label>
            <button type="button" id="emu-pad-close" class="export-btn mini-btn">Close</button>
          </div>
        </div>

        <div class="emu-usb-list">${deviceRows}</div>

        <div class="emu-mapping-grid">
          <div>
            <strong>Xbox 360 USB → PS2 DualShock 2</strong>
            <div class="wb-meta">
              <code>A → ✕ Cross</code> • <code>B → ○ Circle</code> • <code>X → □ Square</code> • <code>Y → △ Triangle</code> •
              <code>LB/RB → L1/R1</code> • <code>LT/RT → Analog L2/R2</code> • <code>Back/Start → Select/Start</code> •
              <code>LS/RS → L3/R3</code> • <code>Guide → Analog</code> • <code>L/R Sticks + D-Pad</code>
            </div>
          </div>
          <div>
            <strong>Keyboard (<select id="emu-sel-kbd-port" class="select-control compact-select" style="display:inline-block;width:auto;padding:0 4px">
              <option value="1" ${this.keyboardPort === 1 ? 'selected' : ''}>Port 1</option>
              <option value="2" ${this.keyboardPort === 2 ? 'selected' : ''}>Port 2</option>
              <option value="0" ${this.keyboardPort === 0 ? 'selected' : ''}>Off</option>
            </select>)</strong>
            <div class="wb-meta">
              <code>IJKL → △□✕○</code> • <code>Arrows → D-Pad</code> • <code>WASD → L-Stick</code> • <code>TFGH → R-Stick</code> •
              <code>Q/E → L1/R1</code> • <code>1/3 → L2/R2</code> • <code>Enter → Start</code> • <code>Esc → Release</code>
            </div>
          </div>
        </div>
      </div>
    `;

    drawer.querySelector('#emu-pad-close')?.addEventListener('click', () => {
      this.controllersOpen = false;
      drawer.classList.add('hidden');
    });
    drawer.querySelector('#emu-chk-rumble')?.addEventListener('change', (e) => {
      this.rumbleEnabled = e.target.checked;
      if (this.hostReady) this.callHost('set-rumble', { enabled: this.rumbleEnabled }).catch(() => {});
    });
    drawer.querySelector('#emu-btn-test-rumble')?.addEventListener('click', () => {
      this.playParentRumble(1, 0.85, 0.45);
      setTimeout(() => this.playParentRumble(1, 0, 0), 380);
      if (this.hostReady) this.callHost('test-rumble', { port: 1 }).catch(() => {});
    });
    drawer.querySelector('#emu-chk-vpad')?.addEventListener('change', (e) => {
      this.showVirtualPad = e.target.checked;
      this.mountEl.querySelector('#emu-vpad-bar')?.classList.toggle('hidden', !this.showVirtualPad);
    });
    drawer.querySelector('#emu-sel-kbd-port')?.addEventListener('change', (e) => {
      this.keyboardPort = Number(e.target.value) || 0;
      if (this.hostReady) this.callHost('set-keyboard-port', { port: this.keyboardPort }).catch(() => {});
      this.updateControllersBanner();
    });

    drawer.querySelectorAll('[data-pad-port-idx]').forEach((sel) => {
      sel.addEventListener('change', () => {
        const idx = Number(sel.dataset.padPortIdx);
        const port = Number(sel.value) || 0;
        const pDev = this.parentDevices.get(idx);
        if (pDev) pDev.port = port;
        if (this.hostReady) this.callHost('set-pad-port', { index: idx, port }).catch(() => {});
        this.updateControllersBanner();
      });
    });

    drawer.querySelectorAll('[data-usb-wheel-idx]').forEach((sel) => {
      sel.addEventListener('change', () => {
        const idx = Number(sel.dataset.usbWheelIdx);
        const usbPort = Number(sel.value);
        const pDev = this.parentDevices.get(idx);
        if (pDev) pDev.usbWheelPort = usbPort;
        if (this.hostReady) {
          this.callHost('set-usb-wheel', {
            gamepadIndex: idx,
            usbPort: usbPort >= 0 ? usbPort : 0,
            wheelType: usbPort >= 0 ? 1 : -1, // 1 = Driving Force Pro
          }).catch(() => {});
        }
      });
    });

    drawer.querySelectorAll('[data-remap-idx]').forEach((btn) => {
      btn.addEventListener('click', () => this.startRemapWizard(Number(btn.dataset.remapIdx)));
    });

    drawer.querySelectorAll('[data-reset-remap]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const key = btn.dataset.resetRemap;
        delete this.customRemaps[key];
        this.saveRemaps();
        if (this.hostReady) this.callHost('set-pad-remap', { remapKey: key, remap: null }).catch(() => {});
        this.renderControllersDrawerContents();
      });
    });
  }

  wireEvents() {
    const q = (sel) => this.mountEl.querySelector(sel);

    q('#emu-btn-play')?.addEventListener('click', () => this.cb.buildAndPlayIso());
    q('#emu-splash-play')?.addEventListener('click', () => this.cb.buildAndPlayIso());
    q('#emu-btn-stop')?.addEventListener('click', () => this.stopVm());
    q('#emu-btn-unload')?.addEventListener('click', () => this.unloadHost());

    q('#emu-chk-fastboot')?.addEventListener('change', (e) => {
      this.fastBoot = e.target.checked;
    });

    q('#emu-sel-scale')?.addEventListener('change', async (e) => {
      const val = e.target.value;
      const nextRenderer = val === 'sw1' ? 'sw' : 'hw';
      this.upscale = val === 'hw2' ? 2 : 1;
      if (nextRenderer !== this.rendererPref) {
        this.rendererPref = nextRenderer;
        if (this.iframe) {
          const prevTarget = this.lastBootTarget;
          this.unloadHost();
          if (prevTarget) {
            if (prevTarget.kind === 'iso' && prevTarget.file) await this.bootIsoFile(prevTarget.file, prevTarget.name);
            else if (prevTarget.kind === 'elf' && prevTarget.bytes) await this.bootElfBytes(prevTarget.bytes, prevTarget.name);
          }
          return;
        }
      }
      if (this.hostReady) await this.callHost('set-display', { upscale: this.upscale }).catch(() => {});
    });

    q('#emu-sel-shader')?.addEventListener('change', async (e) => {
      const v = e.target.value;
      this.crisp = v === 'crisp';
      this.tvShader = v === 'crt8' ? 8 : v === 'crt9' ? 9 : v === 'scan1' ? 1 : 0;
      if (this.hostReady) {
        await this.callHost('set-display', { crisp: this.crisp, tvShader: this.tvShader }).catch(() => {});
      }
    });

    q('#emu-sel-aspect')?.addEventListener('change', async (e) => {
      this.aspect = e.target.value;
      if (this.hostReady) await this.callHost('set-display', { aspect: this.aspect }).catch(() => {});
    });

    q('#emu-sel-clock')?.addEventListener('change', async (e) => {
      this.eeCycleRate = Number(e.target.value) || 0;
      if (this.hostReady) await this.callHost('set-performance', { eeCycleRate: this.eeCycleRate }).catch(() => {});
    });

    q('#emu-btn-mute')?.addEventListener('click', async () => {
      this.muted = !this.muted;
      q('#emu-icon-vol').className = this.muted ? 'fa-solid fa-volume-xmark' : 'fa-solid fa-volume-high';
      if (this.hostReady) await this.callHost('set-audio', { muted: this.muted }).catch(() => {});
    });

    q('#emu-btn-savestate')?.addEventListener('click', () => {
      if (this.hostReady) this.callHost('save-state', {}).catch(() => {});
    });
    q('#emu-btn-loadstate')?.addEventListener('click', () => {
      if (this.hostReady) this.callHost('load-state', {}).catch(() => {});
    });

    q('#emu-btn-snap')?.addEventListener('click', async () => {
      if (!this.hostReady) return;
      const res = await this.callHost('screenshot', {}).catch(() => null);
      if (res && res.ok && res.dataUrl) {
        const resp = await fetch(res.dataUrl);
        const blob = await resp.blob();
        await triggerDownloadFileOrBlob(blob, `citrine_ps2_vsync_${this.stats.vsync || 0}.png`);
      }
    });

    q('#emu-btn-fullscreen')?.addEventListener('click', () => {
      const box = q('#emu-viewport-box');
      if (!box) return;
      if (document.fullscreenElement) document.exitFullscreen().catch(() => {});
      else if (box.requestFullscreen) box.requestFullscreen().catch(() => {});
    });

    q('#emu-btn-bios')?.addEventListener('click', () => {
      this.showBiosDrawer = !this.showBiosDrawer;
      this.updateUiStatus();
    });
    q('#emu-bios-close')?.addEventListener('click', () => {
      this.showBiosDrawer = false;
      this.updateUiStatus();
    });
    q('#emu-inp-bios')?.addEventListener('change', async (e) => {
      const f = e.target.files && e.target.files[0];
      if (f) await this.ingestUserBiosFile(f, f.name).catch(() => {});
      e.target.value = '';
    });
    q('#emu-btn-forget-bios')?.addEventListener('click', () => this.forgetSavedBios());

    q('#emu-btn-controllers')?.addEventListener('click', () => {
      this.controllersOpen = !this.controllersOpen;
      const dr = q('#emu-controllers-drawer');
      if (dr) {
        dr.classList.toggle('hidden', !this.controllersOpen);
        if (this.controllersOpen) this.renderControllersDrawerContents();
      }
    });

    q('#emu-inp-local-disc')?.addEventListener('change', async (e) => {
      const f = e.target.files && e.target.files[0];
      e.target.value = '';
      if (!f) return;
      if (/\.elf$/i.test(f.name)) {
        const bytes = new Uint8Array(await f.arrayBuffer());
        await this.bootElfBytes(bytes, f.name);
      } else {
        await this.bootIsoFile(f, f.name);
      }
    });

    q('#emu-btn-toggle-console')?.addEventListener('click', () => {
      this.consoleOpen = !this.consoleOpen;
      q('#emu-console-pre')?.classList.toggle('hidden', !this.consoleOpen);
      const chev = q('#emu-console-chevron');
      if (chev) chev.className = this.consoleOpen ? 'fa-solid fa-chevron-down' : 'fa-solid fa-chevron-right';
    });
    q('#emu-filter-game')?.addEventListener('click', () => {
      this.consoleFilter = 'game';
      q('#emu-filter-game')?.classList.add('active');
      q('#emu-filter-all')?.classList.remove('active');
      this.renderConsolePre();
    });
    q('#emu-filter-all')?.addEventListener('click', () => {
      this.consoleFilter = 'all';
      q('#emu-filter-all')?.classList.add('active');
      q('#emu-filter-game')?.classList.remove('active');
      this.renderConsolePre();
    });
    q('#emu-btn-clear-log')?.addEventListener('click', () => {
      this.logs = [];
      this.renderConsolePre();
    });
    q('#emu-btn-copy-log')?.addEventListener('click', async () => {
      const txt = this.getFilteredLogLines().join('\n');
      try { await navigator.clipboard.writeText(txt); } catch (_) {}
    });
  }

  getFilteredLogLines() {
    return this.logs
      .filter((l) => this.consoleFilter === 'all' || l.isGame)
      .map((l) => l.text);
  }

  renderConsolePre() {
    const pre = this.mountEl.querySelector('#emu-console-pre');
    if (!pre) return;
    const lines = this.getFilteredLogLines();
    pre.textContent = lines.length > 0 ? lines.slice(-300).join('\n') : 'Waiting for PlayStation 2 EE / IOP console output…';
    pre.scrollTop = pre.scrollHeight;
  }

  updateControllersBanner() {
    const devices = this.getMergedControllerList();
    const badge = this.mountEl.querySelector('#emu-pad-badge');
    const kpiPad = this.mountEl.querySelector('#emu-kpi-pad');
    const splashHint = this.mountEl.querySelector('#emu-splash-usb-hint');

    const xbox360 = devices.find((d) => d.kind === 'xbox360');
    if (badge) {
      badge.textContent = xbox360 ? 'Xbox 360' : devices.length > 0 ? `USB (${devices.length})` : 'Pads';
    }
    if (kpiPad) {
      if (devices.length > 0) {
        const summary = devices
          .map((d) => `${d.kind === 'xbox360' ? 'Xbox 360' : d.name} (P${d.port || '-'})`)
          .join(' • ');
        kpiPad.textContent = summary;
      } else {
        kpiPad.textContent = this.keyboardCaptured ? `Keyboard Active (P${this.keyboardPort})` : `Keyboard (P${this.keyboardPort})`;
      }
    }
    if (splashHint && devices.length > 0) {
      splashHint.innerHTML = `<i class="fa-solid fa-circle-check"></i> USB Controller Ready: <strong>${escHtml(devices.map((d) => `${d.name} [${d.badge}]`).join(', '))}</strong>`;
    }
  }

  renderLiveTelemetryOnly() {
    const q = (sel) => this.mountEl.querySelector(sel);
    const stNames = ['Ready', 'Starting…', 'Running', 'Stopped', 'Error'];
    const st = this.stats.vmState || 0;
    const kpiState = q('#emu-kpi-state');
    const kpiSpeed = q('#emu-kpi-speed');
    const kpiThreads = q('#emu-kpi-threads');
    const kpiCitrine = q('#emu-kpi-citrine');
    const stopBtn = q('#emu-btn-stop');
    const playLabel = q('#emu-btn-play-label');

    if (playLabel) {
      playLabel.textContent = st === 2 ? 'Rebuild & Reboot' : 'Play .ISO';
    }
    if (kpiState) {
      kpiState.textContent = !this.iframe
        ? 'Idle (0 MB)'
        : `${stNames[st] || 'Ready'} • ${this.stats.displayPath === 'webgpu' ? 'WebGPU' : 'SW 2D'}`;
    }
    if (stopBtn) stopBtn.disabled = !(st === 1 || st === 2);

    if (st === 2) {
      if (kpiSpeed) {
        kpiSpeed.textContent = `${Math.round(this.stats.speed || 0)}% • ${(this.stats.vps || 0).toFixed(1)} FPS`;
      }
      if (kpiThreads) {
        kpiThreads.textContent = `EE ${Math.round(this.stats.eeUsage || 0)}% • GS ${Math.round(this.stats.gsUsage || 0)}%`;
      }
      const cit = this.stats.citrine;
      if (kpiCitrine && cit && cit.active) {
        const heapKb = Math.round((cit.liveHeapBytes || 0) / 1024);
        const scrKb = ((cit.scratchBytes || 0) / 1024).toFixed(1);
        const canaryBadge = cit.canariesOk ? 'SPRAM OK' : 'CANARY FAULT';
        kpiCitrine.textContent = `Citrine Heap: ${heapKb} KB (GC #${cit.gcCycles}) • Scratch: ${scrKb} KB • ${canaryBadge}`;
        kpiCitrine.classList.remove('hidden');
      } else if (kpiCitrine) {
        kpiCitrine.classList.add('hidden');
      }
    } else {
      if (kpiSpeed) kpiSpeed.textContent = 'Speed: —';
      if (kpiThreads) kpiThreads.textContent = 'EE/GS: —';
      if (kpiCitrine) kpiCitrine.classList.add('hidden');
    }
  }

  updateUiStatus() {
    const q = (sel) => this.mountEl.querySelector(sel);
    const hasIframe = Boolean(this.iframe);
    q('#emu-idle-splash')?.classList.toggle('hidden', hasIframe);
    q('#emu-iframe-slot')?.classList.toggle('hidden', !hasIframe);
    q('#emu-btn-unload')?.classList.toggle('hidden', !hasIframe);

    const biosDrawer = q('#emu-bios-drawer');
    if (biosDrawer) biosDrawer.classList.toggle('hidden', !this.showBiosDrawer);

    const biosPill = q('#emu-bios-pill');
    const biosStatus = q('#emu-bios-status-text');
    const forgetBtn = q('#emu-btn-forget-bios');
    const errBox = q('#emu-bios-error');

    if (this.biosRecord) {
      const m = this.biosRecord.meta;
      if (biosPill) biosPill.textContent = `BIOS ✓`;
      if (biosStatus) {
        const srcLabel =
          this.biosRecord.source === 'local-loopback'
            ? 'Auto-detected from local PCSX2 installation'
            : 'Saved in browser IndexedDB';
        biosStatus.innerHTML = `Active BIOS: <strong>${escHtml(m.filename)}</strong> — ${escHtml(m.description)} (${escHtml(srcLabel)}).`;
      }
      if (forgetBtn) forgetBtn.classList.toggle('hidden', this.biosRecord.source === 'local-loopback');
    } else {
      if (biosPill) biosPill.textContent = 'BIOS !';
      if (forgetBtn) forgetBtn.classList.add('hidden');
    }

    if (errBox) {
      errBox.textContent = this.biosError;
      errBox.classList.toggle('hidden', !this.biosError);
    }

    const playLabel = q('#emu-btn-play-label');
    if (playLabel) {
      playLabel.textContent = this.stats.vmState === 2 ? 'Rebuild & Reboot' : 'Play .ISO';
    }

    this.updateControllersBanner();
    this.renderLiveTelemetryOnly();
    this.renderConsolePre();
  }

  getAutomationState() {
    return {
      hostMounted: Boolean(this.iframe),
      hostReady: this.hostReady,
      biosLoaded: Boolean(this.biosRecord),
      biosMeta: this.biosRecord ? this.biosRecord.meta : null,
      biosSource: this.biosRecord ? this.biosRecord.source : null,
      vmState: this.stats.vmState,
      speed: this.stats.speed,
      vps: this.stats.vps,
      vsync: this.stats.vsync,
      presented: this.stats.presented,
      displayPath: this.stats.displayPath,
      citrineTelemetry: this.stats.citrine,
      controllers: this.getMergedControllerList(),
      logsCount: this.logs.length,
      gameLogs: this.logs.filter((l) => l.isGame).map((l) => l.text),
    };
  }
}
