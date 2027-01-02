// =============================================================================
// Citrine Web Studio — Disc & ISO9660 / UDF 1.02 Studio (`Disc & ISO` Tab)
// =============================================================================
// Compact, narrow-pane friendly optical disc layout & mastering dashboard:
//   - 1-row toolbar (Media selector, .PAK toggle, Build .ISO, Save .ISO, Inspect)
//   - 4-card KPI overview (Format, Size, 2048B Sectors, TOC Entries)
//   - Clean tooltipped LBA bar (hides overlapping labels on narrow segments)
//   - Switchable `DISC.TOC` vs `Physical Extents` table with live search filter
//     and full-height sticky headers + `.td-truncate` tooltips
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
    this.cb = callbacks; // { getDiscConfig, setDiscConfig, buildIso, downloadLastIso, getFocusIconClass }
    this.lastBuild = null;
    this.activeTable = 'toc'; // 'toc' | 'extents'
    this.filterQuery = '';
    this.render();
  }

  setBuildReport(report) {
    this.lastBuild = report;
    if (report && report.ok) {
      const tocLen = (report.toc_entries || []).length;
      this.activeTable = tocLen > 0 ? 'toc' : 'extents';
    }
    this.render();
  }

  render() {
    const cfg = this.cb.getDiscConfig();
    const rep = this.lastBuild;
    const focusIcon = this.cb.getFocusIconClass ? this.cb.getFocusIconClass() : 'fa-solid fa-expand';

    const topBarHtml = `
      <div class="subtab-bar">
        <div class="subtab-bar-group">
          <select id="iso-cfg-media" class="select-control compact-select" title="Target PlayStation 2 optical disc format (Auto selects CD-ROM or UDF 1.02 DVD Bridge)">
            <option value="auto" ${cfg.mediaType === 'auto' ? 'selected' : ''}>Auto (CD / DVD UDF)</option>
            <option value="cd" ${cfg.mediaType === 'cd' ? 'selected' : ''}>CD-ROM (ISO9660)</option>
            <option value="dvd" ${cfg.mediaType === 'dvd' ? 'selected' : ''}>DVD-ROM (UDF 1.02)</option>
          </select>
          <label class="wb-chk" title="Pack static assets/ into 2,048-byte sector-aligned CPA1 ASSETS.PAK archive">
            <input type="checkbox" id="iso-cfg-pak" ${!cfg.loose ? 'checked' : ''} />
            <span>.PAK</span>
          </label>
          <label class="wb-chk" title="Enable release bytecode optimizations &amp; unchecked R5900 pointer fast-paths (--release)">
            <input type="checkbox" id="iso-cfg-release" ${cfg.release ? 'checked' : ''} />
            <span>Release</span>
          </label>
          <button type="button" id="iso-btn-build" class="export-btn mini-btn export-btn-primary icon-btn" title="Compile BOOT.ELF &amp; master bootable PlayStation 2 .ISO (Ctrl+Shift+B)">
            <i class="fa-solid fa-compact-disc"></i>
            <span>Build .ISO</span>
          </button>
          ${
            rep && rep.ok
              ? `<button type="button" id="iso-btn-play" class="export-btn mini-btn mini-btn-accent icon-btn" title="Boot ${escHtml(rep.media_type)} .ISO directly inside the Play tab PS2 Emulator">
                  <i class="fa-solid fa-play"></i>
                  <span>Play .ISO</span>
                </button>
                <button type="button" id="iso-btn-download" class="export-btn mini-btn icon-btn" title="Download ${escHtml(rep.media_type)} .ISO (${formatBytes(rep.iso_bytes)})">
                  <i class="fa-solid fa-download"></i>
                  <span>Save .ISO</span>
                </button>`
              : ''
          }
        </div>
        <div class="subtab-bar-group">
          <label class="export-btn mini-btn wb-file-btn icon-btn" title="Inspect any local .ISO disc or CPA1 .PAK archive client-side">
            <i class="fa-solid fa-magnifying-glass"></i>
            <span>Inspect</span>
            <input type="file" id="iso-file-inspect" accept=".iso,.pak" class="hidden" />
          </label>
          <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="iso" title="Toggle Disc &amp; ISO Focus Mode (Esc to exit)">
            <i class="${escHtml(focusIcon)}"></i>
          </button>
        </div>
      </div>
    `;

    let bodyHtml = '';
    if (rep && rep.ok) {
      const totSec = Math.max(1, Number(rep.total_sectors || 1));
      const items = rep.lba_items || [];
      const tocEntries = rep.toc_entries || [];

      const segments = items.map((it) => {
        const rawPct = ((it.sectors || 1) / totSec) * 100;
        const grow = Math.max(1.2, rawPct);
        const cls = it.is_system
          ? 'lba-seg-sys'
          : it.is_pak
          ? 'lba-seg-pak'
          : /\.(cvf|cas|pss|raw)$/i.test(it.iso_path)
          ? 'lba-seg-stream'
          : 'lba-seg-data';
        const shortName = String(it.iso_path || '').split('/').pop();
        const label = rawPct >= 11 ? escHtml(shortName) : '';
        const tip = `${it.iso_path} • Zone: ${it.zone} • LBA ${it.start_lba}..${it.end_lba} (${it.sectors} sectors, ${formatBytes(it.byte_size)})`;
        return `<div class="lba-seg ${cls}" style="flex-grow:${grow.toFixed(2)}" title="${escHtml(tip)}">${label}</div>`;
      });

      bodyHtml = `
        <div class="iso-kpi-grid">
          <div class="iso-kpi-card" title="Optical format: ${escHtml(rep.media_type)} • Built in ${rep.elapsed_ms} ms">
            <span class="iso-kpi-label">Optical Media</span>
            <span class="iso-kpi-val">${escHtml(rep.media_type)}</span>
          </div>
          <div class="iso-kpi-card" title="${rep.iso_bytes.toLocaleString()} bytes (${rep.dvd_usage_percent}% of 4.70 GB DVD-5)">
            <span class="iso-kpi-label">Disc Size</span>
            <span class="iso-kpi-val">${formatBytes(rep.iso_bytes)}</span>
          </div>
          <div class="iso-kpi-card" title="${rep.total_sectors.toLocaleString()} × 2,048-byte Mode 1 / UDF logical blocks">
            <span class="iso-kpi-label">2048B Sectors</span>
            <span class="iso-kpi-val">${Number(rep.total_sectors).toLocaleString()}</span>
          </div>
          <div class="iso-kpi-card" title="${tocEntries.length} virtual filesystem asset entries indexed in DISC.TOC • ${items.length} physical ISO extents">
            <span class="iso-kpi-label">DISC.TOC Files</span>
            <span class="iso-kpi-val">${tocEntries.length} (${items.length} ext)</span>
          </div>
        </div>

        <div class="lba-map-card">
          <div class="lba-map-legend">
            <span title="SYSTEM.CNF, BOOT.ELF &amp; IOP modules (innermost fast-boot LBAs)"><i class="lba-dot lba-seg-sys"></i>Boot/ELF</span>
            <span title="2,048-byte sector-aligned CPA1 .PAK archives"><i class="lba-dot lba-seg-pak"></i>.PAK</span>
            <span title="Contiguous zero-seek .CAS audio &amp; .CVF FMV streams"><i class="lba-dot lba-seg-stream"></i>Stream</span>
            <span title="Loose ISO9660 / UDF 1.02 files &amp; DISC.TOC"><i class="lba-dot lba-seg-data"></i>Data</span>
            <span style="margin-left:auto" title="Hover any segment below to inspect exact LBA range &amp; byte size">Hover bar for LBA details</span>
          </div>
          <div class="lba-map-bar">${segments.join('')}</div>
        </div>

        <div class="iso-tables-tabs">
          <div class="subtab-bar-group">
            <button type="button" class="export-btn mini-btn ${this.activeTable === 'toc' ? 'active' : ''}" data-iso-tbl="toc" title="O(1) FNV-1a virtual filesystem entries accessible via Citrine VFS">
              DISC.TOC (${tocEntries.length})
            </button>
            <button type="button" class="export-btn mini-btn ${this.activeTable === 'extents' ? 'active' : ''}" data-iso-tbl="extents" title="Physical ISO9660 / UDF 1.02 disc files &amp; LBA extents">
              Physical Extents (${items.length})
            </button>
          </div>
          <input id="iso-table-filter" type="text" class="compact-search" placeholder="Filter disc files…" value="${escHtml(this.filterQuery)}" autocomplete="off" />
        </div>

        <div id="iso-active-table-wrap" class="wb-table-wrap"></div>
      `;
    } else {
      bodyHtml = `
        <div class="wb-empty-card iso-idle-card">
          <h3><i class="fa-solid fa-compact-disc"></i> PlayStation 2 Optical Disc Mastering</h3>
          <p>Click <strong>Build .ISO</strong> above (or press <code>Ctrl+Shift+B</code>) to compile <code>BOOT.ELF</code>, generate <code>SYSTEM.CNF</code>, pack 2,048-byte aligned <code>CPA1</code> archives, and master a bootable ISO9660 / UDF 1.02 disc image ready for <strong>PCSX2</strong> or PlayStation 2 hardware.</p>
        </div>
      `;
    }

    this.mountEl.innerHTML = `
      <div class="iso-shell">
        ${topBarHtml}
        <div class="wb-scroll">
          ${bodyHtml}
          <div id="iso-dropped-report"></div>
        </div>
      </div>
    `;

    this.renderActiveTableContents();

    const mediaSel = this.mountEl.querySelector('#iso-cfg-media');
    const pakChk = this.mountEl.querySelector('#iso-cfg-pak');
    const relChk = this.mountEl.querySelector('#iso-cfg-release');
    const syncCfg = () => {
      this.cb.setDiscConfig({
        mediaType: mediaSel.value,
        loose: !pakChk.checked,
        release: Boolean(relChk && relChk.checked),
      });
    };
    mediaSel.addEventListener('change', syncCfg);
    pakChk.addEventListener('change', syncCfg);
    if (relChk) relChk.addEventListener('change', syncCfg);

    const btnBuild = this.mountEl.querySelector('#iso-btn-build');
    if (btnBuild) btnBuild.addEventListener('click', () => this.cb.buildIso());

    const btnPlay = this.mountEl.querySelector('#iso-btn-play');
    if (btnPlay && this.cb.playLastIso) btnPlay.addEventListener('click', () => this.cb.playLastIso());

    const btnDl = this.mountEl.querySelector('#iso-btn-download');
    if (btnDl) btnDl.addEventListener('click', () => this.cb.downloadLastIso());

    this.mountEl.querySelectorAll('[data-iso-tbl]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.activeTable = btn.dataset.isoTbl;
        this.mountEl.querySelectorAll('[data-iso-tbl]').forEach((b) => {
          b.classList.toggle('active', b.dataset.isoTbl === this.activeTable);
        });
        this.renderActiveTableContents();
      });
    });

    const filterInput = this.mountEl.querySelector('#iso-table-filter');
    if (filterInput) {
      filterInput.addEventListener('input', () => {
        this.filterQuery = filterInput.value;
        this.renderActiveTableContents();
      });
    }

    const inpInspect = this.mountEl.querySelector('#iso-file-inspect');
    if (inpInspect) {
      inpInspect.addEventListener('change', async () => {
        const f = inpInspect.files && inpInspect.files[0];
        if (f) await this.inspectExternalDiscOrPak(f);
      });
    }
  }

  renderActiveTableContents() {
    const wrap = this.mountEl.querySelector('#iso-active-table-wrap');
    const rep = this.lastBuild;
    if (!wrap || !rep || !rep.ok) return;

    const q = this.filterQuery.trim().toLowerCase();

    if (this.activeTable === 'toc') {
      const allToc = rep.toc_entries || [];
      const list = q ? allToc.filter((te) => String(te.logical_path || '').toLowerCase().includes(q)) : allToc;
      const rows = list
        .map((te) => {
          const mode = `${te.packed ? 'PAK' : 'LOOSE'}${te.stream ? ' • STRM' : ''}`;
          const tip = `${te.logical_path} • LBA ${te.disc_lba} • ${te.byte_size.toLocaleString()} B • Zone #${te.zone_id} (${mode})`;
          return `
            <tr title="${escHtml(tip)}">
              <td class="td-truncate"><code>${escHtml(te.logical_path)}</code></td>
              <td><code>${te.disc_lba}</code></td>
              <td>${formatBytes(te.byte_size)}</td>
              <td>${escHtml(mode)}</td>
            </tr>
          `;
        })
        .join('');
      wrap.innerHTML = `
        <table class="wb-table">
          <thead><tr><th>Virtual VFS Path</th><th>LBA</th><th>Size</th><th>Storage</th></tr></thead>
          <tbody>${rows || '<tr><td colspan="4" class="wb-muted">No DISC.TOC entries match filter.</td></tr>'}</tbody>
        </table>
      `;
    } else {
      const allExt = rep.lba_items || [];
      const list = q
        ? allExt.filter(
            (it) =>
              String(it.iso_path || '').toLowerCase().includes(q) ||
              String(it.zone || '').toLowerCase().includes(q)
          )
        : allExt;
      const rows = list
        .map((it) => {
          const kind = it.is_system ? 'BOOT' : it.is_pak ? `PAK (${it.pak_entries_count || 0})` : 'FILE';
          const tip = `${it.iso_path} • Zone: ${it.zone} • LBA ${it.start_lba}..${it.end_lba} (${it.sectors} sectors, ${it.byte_size.toLocaleString()} B) • ${kind}`;
          return `
            <tr title="${escHtml(tip)}">
              <td class="td-truncate"><code>${escHtml(it.iso_path)}</code></td>
              <td><code>${it.start_lba}..${it.end_lba}</code></td>
              <td>${it.sectors}</td>
              <td>${formatBytes(it.byte_size)}</td>
            </tr>
          `;
        })
        .join('');
      wrap.innerHTML = `
        <table class="wb-table">
          <thead><tr><th>ISO9660 / UDF Path</th><th>LBA Range</th><th>Sectors</th><th>Size</th></tr></thead>
          <tbody>${rows || '<tr><td colspan="4" class="wb-muted">No extents match filter.</td></tr>'}</tbody>
        </table>
      `;
    }
  }

  async inspectExternalDiscOrPak(file) {
    const box = this.mountEl.querySelector('#iso-dropped-report');
    if (!box) return;
    box.innerHTML = `<div class="wb-loading">Scanning <code>${escHtml(file.name)}</code> (${formatBytes(file.size)})…</div>`;

    try {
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
          rows.push(`<tr title="${escHtml(name)} • Sector +${sec} • ${bsz} B"><td class="td-truncate"><code>${escHtml(name)}</code></td><td>+${sec}</td><td>${formatBytes(bsz)}</td></tr>`);
          off += 64;
        }
        box.innerHTML = `
          <h4 class="wb-section-title">Inspected CPA1 .PAK: ${escHtml(file.name)} (${entryCount} entries, ${formatBytes(file.size)})</h4>
          <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Path</th><th>Sector</th><th>Size</th></tr></thead><tbody>${rows.join('')}</tbody></table></div>
        `;
        return;
      }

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
              `<tr title="${escHtml(e.name)} • LBA ${e.lba}"><td class="td-truncate"><code>${escHtml(e.name)}</code></td><td>${e.lba}</td><td>${e.isDir ? 'DIR' : formatBytes(e.size)}</td></tr>`
          )
          .join('');
        box.innerHTML = `
          <h4 class="wb-section-title">Inspected ISO9660: ${escHtml(file.name)} — "${escHtml(volId)}" (${escHtml(sysId)}, ${volSpaceSectors} sectors)</h4>
          <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Root Entry</th><th>LBA</th><th>Size</th></tr></thead><tbody>${rows}</tbody></table></div>
        `;
        return;
      }

      box.innerHTML = `<div class="wb-error">Unrecognized ISO9660 or CPA1 header in <code>${escHtml(file.name)}</code>.</div>`;
    } catch (err) {
      box.innerHTML = `<div class="wb-error">Failed inspecting archive: ${escHtml(err.message)}</div>`;
    }
  }
}
