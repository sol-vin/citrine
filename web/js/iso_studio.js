// =============================================================================
// Citrine Web Studio — Disc & ISO9660 / UDF 1.02 Studio (`[ DISC & ISO STUDIO ]`)
// =============================================================================
// Visualizes physical 2,048-byte LBA placement across CD-ROM and 4.70 GB
// single-layer DVD-ROM images, configures `SYSTEM.CNF` / `.PAK` packing,
// inspects dropped `.ISO` / `.PAK` archives client-side, and triggers
// zero-RAM-copy `.ISO` downloads straight from OPFS!
// =============================================================================

import { formatBytes } from './storage.js';

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export class IsoStudioController {
  constructor(mountEl, callbacks) {
    this.mountEl = mountEl;
    this.cb = callbacks; // { getDiscConfig, setDiscConfig, buildIso, downloadLastIso, inspectDroppedIso }
    this.lastBuild = null;
    this.render();
  }

  setBuildReport(report) {
    this.lastBuild = report;
    this.render();
  }

  render() {
    const cfg = this.cb.getDiscConfig();
    const rep = this.lastBuild;

    let mapBarHtml = '';
    let extentsRowsHtml = '';
    let tocRowsHtml = '';

    if (rep && rep.ok) {
      const totSec = Math.max(1, Number(rep.total_sectors || 1));
      const items = rep.lba_items || [];
      const segments = items.map((it, idx) => {
        const pct = Math.max(1.5, ((it.sectors || 1) / totSec) * 100);
        const cls = it.is_system
          ? 'lba-seg-sys'
          : it.is_pak
          ? 'lba-seg-pak'
          : /\.(cvf|cas|pss|raw)$/i.test(it.iso_path)
          ? 'lba-seg-stream'
          : 'lba-seg-data';
        return `<div class="lba-seg ${cls}" style="flex-grow:${pct.toFixed(2)}" title="${escHtml(it.iso_path)} | LBA ${it.start_lba}..${it.end_lba} (${it.sectors} sectors, ${formatBytes(it.byte_size)})">${escHtml(it.iso_path)}</div>`;
      });
      mapBarHtml = `
        <div class="iso-summary-strip">
          <div>
            <strong>Built Disc:</strong> <code>${escHtml(rep.media_type)}</code>
            <span class="wb-badge">${formatBytes(rep.iso_bytes)} (${rep.total_sectors} × 2048B sectors)</span>
            <span class="wb-badge">DVD-5 Usage: ${rep.dvd_usage_percent}%</span>
            <span class="wb-badge">${rep.elapsed_ms} ms</span>
          </div>
          <button type="button" id="iso-btn-download" class="export-btn export-btn-primary">[ ⬇ DOWNLOAD PS2 .ISO ]</button>
        </div>
        <div class="lba-map-legend">
          <span><i class="lba-dot lba-seg-sys"></i> SYSTEM.CNF / BOOT.ELF / IRX</span>
          <span><i class="lba-dot lba-seg-pak"></i> Contiguous CPA1 .PAK Zone</span>
          <span><i class="lba-dot lba-seg-stream"></i> Zero-Seek .CAS / .CVF Stream</span>
          <span><i class="lba-dot lba-seg-data"></i> Loose ISO9660 Data</span>
        </div>
        <div class="lba-map-bar">${segments.join('')}</div>
      `;

      extentsRowsHtml = items
        .map(
          (it) => `
          <tr>
            <td><code>${escHtml(it.iso_path)}</code></td>
            <td>${escHtml(it.zone)}</td>
            <td><code>${it.start_lba} .. ${it.end_lba}</code></td>
            <td>${it.sectors}</td>
            <td>${formatBytes(it.byte_size)}</td>
            <td>${it.is_system ? 'BOOT/SYS' : it.is_pak ? `PAK (${it.pak_entries_count || 0} files)` : 'LOOSE'}</td>
          </tr>`
        )
        .join('');

      tocRowsHtml = (rep.toc_entries || [])
        .map(
          (te) => `
          <tr>
            <td><code>${escHtml(te.logical_path)}</code></td>
            <td><code>LBA ${te.disc_lba}</code></td>
            <td>${formatBytes(te.byte_size)}</td>
            <td>Zone #${te.zone_id}</td>
            <td>${te.packed ? 'PAK' : 'LOOSE'}${te.stream ? ' • STREAM' : ''}</td>
          </tr>`
        )
        .join('');
    }

    this.mountEl.innerHTML = `
      <div class="wb-scroll">
        <div class="wb-convert-bar">
          <label>Optical Media
            <select id="iso-cfg-media" class="select-control">
              <option value="auto" ${cfg.mediaType === 'auto' ? 'selected' : ''}>Auto (CD &lt; 614 MB / DVD UDF Bridge)</option>
              <option value="cd" ${cfg.mediaType === 'cd' ? 'selected' : ''}>CD-ROM (ISO9660 Mode 1)</option>
              <option value="dvd" ${cfg.mediaType === 'dvd' ? 'selected' : ''}>PS2 DVD-ROM (ISO9660 + UDF 1.02 Bridge)</option>
            </select>
          </label>
          <label class="wb-chk" title="Pack assets/ into sector-aligned CPA1 ASSETS.PAK">
            <input type="checkbox" id="iso-cfg-pak" ${!cfg.loose ? 'checked' : ''} /> Pack .PAK Archive
          </label>
          <label class="wb-chk" title="Compile with release optimizations & strip debug maps">
            <input type="checkbox" id="iso-cfg-rel" ${cfg.release ? 'checked' : ''} /> Release Mode
          </label>
          <button type="button" id="iso-btn-build" class="export-btn export-btn-primary">[ BUILD BOOTABLE PS2 .ISO ]</button>
          <label class="export-btn wb-file-btn" title="Inspect any local .ISO or .PAK file client-side">
            [ INSPECT LOCAL .ISO / .PAK ]
            <input type="file" id="iso-file-inspect" accept=".iso,.pak" class="hidden" />
          </label>
        </div>

        ${
          rep && rep.ok
            ? `
              ${mapBarHtml}
              <h4 class="wb-section-title">[ PHYSICAL ISO9660 / UDF 1.02 EXTENT TABLE ]</h4>
              <div class="wb-table-wrap">
                <table class="wb-table">
                  <thead><tr><th>ISO Path</th><th>Zone</th><th>Physical LBA</th><th>Sectors</th><th>Size</th><th>Kind</th></tr></thead>
                  <tbody>${extentsRowsHtml}</tbody>
                </table>
              </div>
              ${
                tocRowsHtml
                  ? `<h4 class="wb-section-title">[ MASTER DISC.TOC (O(1) FNV-1A STREAMING TABLE) ]</h4>
                     <div class="wb-table-wrap">
                       <table class="wb-table">
                         <thead><tr><th>Virtual Asset Path</th><th>Physical LBA</th><th>Bytes</th><th>Zone</th><th>Flags</th></tr></thead>
                         <tbody>${tocRowsHtml}</tbody>
                       </table>
                     </div>`
                  : ''
              }
            `
            : `
              <div class="wb-empty-card iso-idle-card">
                <h3>[ PLAYSTATION 2 OPTICAL DISC MASTERING ]</h3>
                <p>Click <strong>[ BUILD BOOTABLE PS2 .ISO ]</strong> (or press <code>Ctrl+Shift+B</code>) to compile your Crystal source to MIPS R5900 machine code (<code>BOOT.ELF</code>), generate <code>SYSTEM.CNF</code>, pack sector-aligned <code>CPA1</code> <code>.PAK</code> archives, and master a bootable ISO9660 / UDF 1.02 disc image ready for <strong>PCSX2</strong> or PlayStation 2 hardware.</p>
                <div id="iso-external-inspect-box"></div>
              </div>
            `
        }
        <div id="iso-dropped-report"></div>
      </div>
    `;

    const mediaSel = this.mountEl.querySelector('#iso-cfg-media');
    const pakChk = this.mountEl.querySelector('#iso-cfg-pak');
    const relChk = this.mountEl.querySelector('#iso-cfg-rel');
    const syncCfg = () => {
      this.cb.setDiscConfig({
        mediaType: mediaSel.value,
        loose: !pakChk.checked,
        release: relChk.checked,
      });
    };
    mediaSel.addEventListener('change', syncCfg);
    pakChk.addEventListener('change', syncCfg);
    relChk.addEventListener('change', syncCfg);

    const btnBuild = this.mountEl.querySelector('#iso-btn-build');
    if (btnBuild) btnBuild.addEventListener('click', () => this.cb.buildIso());

    const btnDl = this.mountEl.querySelector('#iso-btn-download');
    if (btnDl) btnDl.addEventListener('click', () => this.cb.downloadLastIso());

    const inpInspect = this.mountEl.querySelector('#iso-file-inspect');
    if (inpInspect) {
      inpInspect.addEventListener('change', async () => {
        const f = inpInspect.files && inpInspect.files[0];
        if (f) await this.inspectExternalDiscOrPak(f);
      });
    }
  }

  async inspectExternalDiscOrPak(file) {
    const box = this.mountEl.querySelector('#iso-dropped-report');
    if (!box) return;
    box.innerHTML = `<div class="wb-loading">Scanning <code>${escHtml(file.name)}</code> (${formatBytes(file.size)})…</div>`;

    try {
      // Read first 256 KB slice only (zero multi-GB RAM read!) to parse ECMA-119 PVD & Root Directory or CPA1 header!
      const headSlice = new Uint8Array(await file.slice(0, Math.min(file.size, 262144)).arrayBuffer());
      const dv = new DataView(headSlice.buffer);
      const dec = new TextDecoder('ascii');

      if (headSlice.length >= 32 && dec.decode(headSlice.subarray(0, 4)) === 'CPA1') {
        const entryCount = dv.getUint32(8, true);
        const rows = [];
        let off = 32;
        for (let i = 0; i < Math.min(entryCount, 512) && off + 64 <= headSlice.length; i++) {
          const sec = dv.getUint32(off + 4, true);
          const bsz = dv.getUint32(off + 8, true);
          const nlen = Math.min(47, headSlice[off + 15]);
          const name = new TextDecoder('utf-8').decode(headSlice.subarray(off + 16, off + 16 + nlen));
          rows.push(`<tr><td><code>${escHtml(name)}</code></td><td>Sector +${sec}</td><td>${formatBytes(bsz)}</td></tr>`);
          off += 64;
        }
        box.innerHTML = `
          <h4 class="wb-section-title">[ EXTERNAL CPA1 .PAK ARCHIVE: ${escHtml(file.name)} (${entryCount} entries, ${formatBytes(file.size)}) ]</h4>
          <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Path</th><th>Offset</th><th>Size</th></tr></thead><tbody>${rows.join('')}</tbody></table></div>
        `;
        return;
      }

      // ECMA-119 Primary Volume Descriptor at Sector 16 (offset 32768)
      if (headSlice.length >= 34816 && dec.decode(headSlice.subarray(32769, 32774)) === 'CD001') {
        const sysId = dec.decode(headSlice.subarray(32768 + 8, 32768 + 40)).trim();
        const volId = dec.decode(headSlice.subarray(32768 + 40, 32768 + 72)).trim();
        const volSpaceSectors = dv.getUint32(32768 + 80, true);
        const rootRecOff = 32768 + 156;
        const rootLba = dv.getUint32(rootRecOff + 2, true);
        const rootLen = dv.getUint32(rootRecOff + 10, true);

        const rootBytes = new Uint8Array(
          await file.slice(rootLba * 2048, rootLba * 2048 + Math.min(rootLen, 65536)).arrayBuffer()
        );
        const rdv = new DataView(rootBytes.buffer);
        const entries = [];
        let p = 0;
        while (p < rootBytes.length) {
          const recLen = rootBytes[p];
          if (recLen === 0) {
            p = (Math.floor(p / 2048) + 1) * 2048;
            continue;
          }
          const extLba = rdv.getUint32(p + 2, true);
          const dataLen = rdv.getUint32(p + 10, true);
          const flags = rootBytes[p + 25];
          const idLen = rootBytes[p + 32];
          if (idLen > 0 && !(idLen === 1 && (rootBytes[p + 33] === 0 || rootBytes[p + 33] === 1))) {
            const name = dec.decode(rootBytes.subarray(p + 33, p + 33 + idLen));
            entries.push({ name, lba: extLba, size: dataLen, isDir: (flags & 2) !== 0 });
          }
          p += recLen;
        }

        const rows = entries
          .map(
            (e) =>
              `<tr><td><code>${escHtml(e.name)}</code></td><td>LBA ${e.lba}</td><td>${e.isDir ? 'DIR' : formatBytes(e.size)}</td></tr>`
          )
          .join('');
        box.innerHTML = `
          <h4 class="wb-section-title">[ INSPECTED ISO9660 DISC: ${escHtml(file.name)} — Vol "${escHtml(volId)}" (${escHtml(sysId)}, ${volSpaceSectors} sectors) ]</h4>
          <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Root Entry</th><th>Start LBA</th><th>Size</th></tr></thead><tbody>${rows}</tbody></table></div>
        `;
        return;
      }

      box.innerHTML = `<div class="wb-error">Unrecognized ISO9660 or CPA1 header in <code>${escHtml(file.name)}</code>.</div>`;
    } catch (err) {
      box.innerHTML = `<div class="wb-error">Failed inspecting archive: ${escHtml(err.message)}</div>`;
    }
  }
}
