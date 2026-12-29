// =============================================================================
// Citrine Web Studio — Hardware Inspector (`[ INSPECTOR // ELF · R5900 · GIF ]`)
// =============================================================================
// Displays Emotion Engine 16 KB Scratchpad RAM & 32 MB RDRAM hardware budgets,
// pure-Crystal MIPS R5900 + 128-bit MMI disassembly, branch delay-slot hazard
// audits, Citrine-32 `.cbc` bytecode, ELF32 segments/sections, and GS GIFtags.
// =============================================================================

import { formatBytes } from './storage.js';

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export class HardwareInspectorController {
  constructor(mountEl, callbacks) {
    this.mountEl = mountEl;
    this.cb = callbacks; // { compileAndInspect(symbol, count) }
    this.lastReport = null;
    this.activeSubTab = 'r5900'; // 'r5900' | 'cbc' | 'elf' | 'gif'
    this.currentSymbol = 'main';
    this.currentCount = 96;
    this.render();
  }

  setCompileReport(report) {
    this.lastReport = report;
    if (report && report.r5900 && report.r5900.symbol) {
      this.currentSymbol = report.r5900.symbol;
    }
    this.render();
  }

  render() {
    const rep = this.lastReport;
    if (!rep || !rep.ok) {
      this.mountEl.innerHTML = `
        <div class="wb-empty-state">
          <div class="wb-empty-card">
            <h3>[ EMOTION ENGINE ELF · R5900 · GS GIF · SPRAM INSPECTOR ]</h3>
            <p>Click <strong>[ COMPILE &amp; INSPECT ]</strong> (or press <code>Ctrl+Enter</code>) to compile your workspace and inspect MIPS R5900 + 128-bit MMI machine instructions, branch delay-slot safety, 16 KB Scratchpad RAM register allocation, ELF32 segments, and Graphic Synthesizer 128-bit GIFtags.</p>
            <button type="button" id="insp-btn-run-empty" class="export-btn export-btn-primary">[ COMPILE &amp; INSPECT NOW ]</button>
          </div>
        </div>
      `;
      const btn = this.mountEl.querySelector('#insp-btn-run-empty');
      if (btn) btn.addEventListener('click', () => this.cb.compileAndInspect(this.currentSymbol, this.currentCount));
      return;
    }

    const b = rep.budget || {};
    const spramPct = Math.min(100, ((b.max_frame_registers || 0) / (b.spram_capacity_regs || 1024)) * 100).toFixed(1);
    const rdramPct = Math.min(100, ((rep.elf_bytes || 0) / (32 * 1024 * 1024)) * 100).toFixed(2);
    const elfOk = rep.elf_audit && rep.elf_audit.valid;
    const ds = (rep.r5900 && rep.r5900.delay_slots) || { branches: 0, filled: 0, nop: 0 };

    const symList = (rep.r5900 && rep.r5900.symbols) || [];
    const symOptions = symList
      .map(
        (s) =>
          `<option value="${escHtml(s.name)}" ${s.name === this.currentSymbol ? 'selected' : ''}>${escHtml(s.name)} (${s.vaddr})</option>`
      )
      .join('');

    let bodyHtml = '';
    if (this.activeSubTab === 'r5900') {
      const lines = (rep.r5900 && rep.r5900.lines) || [];
      bodyHtml = `
        <div class="insp-toolbar">
          <label>Symbol
            <select id="insp-sym-select" class="select-control">
              ${symOptions || `<option value="${escHtml(this.currentSymbol)}">${escHtml(this.currentSymbol)}</option>`}
            </select>
          </label>
          <label>Instructions
            <select id="insp-cnt-select" class="select-control">
              <option value="64" ${this.currentCount === 64 ? 'selected' : ''}>64</option>
              <option value="96" ${this.currentCount === 96 ? 'selected' : ''}>96</option>
              <option value="256" ${this.currentCount === 256 ? 'selected' : ''}>256</option>
              <option value="512" ${this.currentCount === 512 ? 'selected' : ''}>512</option>
            </select>
          </label>
          <span class="wb-badge">Branches: ${ds.branches} (Filled Delay Slots: ${ds.filled}, NOP: ${ds.nop})</span>
        </div>
        <pre class="insp-code-pre">${escHtml(lines.join('\n') || 'No disassembly lines for symbol.')}</pre>
      `;
    } else if (this.activeSubTab === 'cbc') {
      bodyHtml = `<pre class="insp-code-pre">${escHtml(rep.cbc_disasm || '')}</pre>`;
    } else if (this.activeSubTab === 'elf') {
      const segRows = ((rep.elf_audit && rep.elf_audit.segments) || [])
        .map(
          (s) =>
            `<tr><td><code>${escHtml(s.name)}</code></td><td><code>${s.vaddr}</code></td><td>${formatBytes(s.vsize)}</td><td>${formatBytes(s.filesz)}</td><td><code>${escHtml(s.perm)}</code></td></tr>`
        )
        .join('');
      const secRows = ((rep.elf_audit && rep.elf_audit.sections) || [])
        .map(
          (s) =>
            `<tr><td><code>${escHtml(s.name)}</code></td><td><code>${s.vaddr}</code></td><td>${formatBytes(s.vsize)}</td><td><code>${escHtml(s.perm)}</code></td><td>${escHtml(s.kind)}</td></tr>`
        )
        .join('');
      const checks = ((rep.elf_audit && rep.elf_audit.checks) || [])
        .map((c) => `<li>✓ ${escHtml(c)}</li>`)
        .join('');
      bodyHtml = `
        <ul class="insp-checks-list">${checks}</ul>
        <h4 class="wb-section-title">[ ELF32 PT_LOAD SEGMENTS (Entry ${escHtml(rep.entry_point)}) ]</h4>
        <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Segment</th><th>VAddr</th><th>MemSize</th><th>FileSize</th><th>Perm</th></tr></thead><tbody>${segRows}</tbody></table></div>
        <h4 class="wb-section-title">[ ELF32 SECTION HEADERS ]</h4>
        <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Section</th><th>VAddr</th><th>Size</th><th>Perm</th><th>Type</th></tr></thead><tbody>${secRows}</tbody></table></div>
      `;
    } else if (this.activeSubTab === 'gif') {
      const gifRows = (rep.gif_packets || [])
        .map(
          (g) =>
            `<tr><td>#${g.index}</td><td><code>${escHtml(g.offset)}</code></td><td><code>${escHtml(g.reg_name)}</code></td><td>${escHtml(g.description)}</td></tr>`
        )
        .join('');
      bodyHtml = `
        <h4 class="wb-section-title">[ GRAPHIC SYNTHESIZER 128-BIT DMA CHANNEL 2 (GIF) PACKET DISSECTION ]</h4>
        <div class="wb-table-wrap">
          <table class="wb-table">
            <thead><tr><th>QWord</th><th>Offset</th><th>GS Register</th><th>Decoded Hardware Fields</th></tr></thead>
            <tbody>${gifRows || '<tr><td colspan="4">No static .rodata GIFtag table present</td></tr>'}</tbody>
          </table>
        </div>
      `;
    }

    this.mountEl.innerHTML = `
      <div class="wb-scroll">
        <div class="insp-gauges-grid">
          <div class="insp-gauge-box">
            <div class="insp-gauge-top">
              <strong>16 KB Scratchpad RAM (0x70000000)</strong>
              <span>${b.max_frame_registers || 0} / 1024 VRegs (${spramPct}%)</span>
            </div>
            <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, spramPct)}%"></div></div>
            <small class="wb-meta">Peak Function: <code>${escHtml(b.max_frame_func_name || '__main__')}</code> • Bytecode: ${formatBytes(rep.cbc_bytes)} (${b.functions_count || 0} fns)</small>
          </div>
          <div class="insp-gauge-box">
            <div class="insp-gauge-top">
              <strong>32 MB EE Direct RDRAM &amp; BOOT.ELF</strong>
              <span>${formatBytes(rep.elf_bytes)} (${rdramPct}%)</span>
            </div>
            <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, rdramPct)}%"></div></div>
            <small class="wb-meta">ELF Map Audit: <strong>${elfOk ? 'PASS' : 'WARN'}</strong> • Compiled in ${rep.elapsed_ms} ms</small>
          </div>
        </div>

        <div class="insp-subtabs">
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'r5900' ? 'active' : ''}" data-subtab="r5900">[ R5900 MIPS + MMI ]</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'cbc' ? 'active' : ''}" data-subtab="cbc">[ CITRINE-32 .CBC ]</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'elf' ? 'active' : ''}" data-subtab="elf">[ ELF32 MEMORY MAP ]</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'gif' ? 'active' : ''}" data-subtab="gif">[ GS GIFTAG PACKETS ]</button>
        </div>

        ${bodyHtml}
      </div>
    `;

    this.mountEl.querySelectorAll('[data-subtab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.activeSubTab = btn.dataset.subtab;
        this.render();
      });
    });

    const symSel = this.mountEl.querySelector('#insp-sym-select');
    const cntSel = this.mountEl.querySelector('#insp-cnt-select');
    const refreshDisasm = () => {
      this.currentSymbol = symSel ? symSel.value : this.currentSymbol;
      this.currentCount = cntSel ? parseInt(cntSel.value, 10) || 96 : this.currentCount;
      this.cb.compileAndInspect(this.currentSymbol, this.currentCount);
    };
    if (symSel) symSel.addEventListener('change', refreshDisasm);
    if (cntSel) cntSel.addEventListener('change', refreshDisasm);
  }
}
