// =============================================================================
// Citrine Web Studio — Compile & Hardware Inspector (`Compile` Tab)
// =============================================================================
// Houses the `Compile .ELF` action, Release toggle, Compiler Logs trigger,
// Emotion Engine 16 KB Scratchpad RAM & 32 MB RDRAM hardware budgets,
// pure-Crystal MIPS R5900 + 128-bit MMI disassembly, Citrine-32 `.cbc`
// bytecode, ELF32 segments/sections, and Graphic Synthesizer 128-bit GIFtags.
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
    this.cb = callbacks; // { compileAndInspect, getReleaseMode, setReleaseMode, openCompilerLogs, getFocusIconClass }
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
    const isRelease = this.cb.getReleaseMode ? Boolean(this.cb.getReleaseMode()) : false;
    const focusIcon = this.cb.getFocusIconClass ? this.cb.getFocusIconClass() : 'fa-solid fa-expand';

    const topBarHtml = `
      <div class="subtab-bar">
        <div class="subtab-bar-group">
          <button type="button" id="btn-compile-elf" class="export-btn mini-btn export-btn-primary icon-btn" title="Compile entry .cr to MIPS R5900 BOOT.ELF &amp; inspect hardware budgets (Ctrl+Enter)">
            <i class="fa-solid fa-hammer"></i>
            <span>Compile .ELF</span>
          </button>
          ${
            rep && rep.ok
              ? `<button type="button" id="btn-boot-elf" class="export-btn mini-btn mini-btn-accent icon-btn" title="Quick-boot compiled BOOT.ELF directly in the Play tab PS2 Emulator">
                  <i class="fa-solid fa-play"></i>
                  <span>Boot .ELF</span>
                </button>`
              : ''
          }
          <label class="wb-chk" title="Enable release bytecode optimizations &amp; strip debug maps (--release)">
            <input type="checkbox" id="compile-chk-release" ${isRelease ? 'checked' : ''} />
            <span>Release</span>
          </label>
          <button type="button" class="export-btn mini-btn icon-btn" data-open-compiler-logs="1" title="Open live Compiler &amp; Asset Packer Logs modal">
            <i class="fa-solid fa-list-ul"></i>
            <span>Logs</span>
          </button>
        </div>
        <div class="subtab-bar-group">
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'r5900' ? 'active' : ''}" data-subtab="r5900" title="MIPS R5900 + 128-bit MMI machine code disassembly">R5900</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'cbc' ? 'active' : ''}" data-subtab="cbc" title="Citrine-32 register VM bytecode">Bytecode</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'elf' ? 'active' : ''}" data-subtab="elf" title="ELF32 PT_LOAD segments &amp; section headers">ELF Map</button>
          <button type="button" class="export-btn mini-btn ${this.activeSubTab === 'gif' ? 'active' : ''}" data-subtab="gif" title="Graphic Synthesizer 128-bit DMA Channel 2 GIFtag packets">GIFtags</button>
          <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="compile" title="Toggle Compile Tab Focus Mode (Esc to exit)">
            <i class="${escHtml(focusIcon)}"></i>
          </button>
        </div>
      </div>
    `;

    if (!rep || !rep.ok) {
      this.mountEl.innerHTML = `
        <div class="compile-shell">
          ${topBarHtml}
          <div class="wb-empty-state">
            <div class="wb-empty-card">
              <h3><i class="fa-solid fa-microchip"></i> Emotion Engine BOOT.ELF Compiler &amp; Hardware Inspector</h3>
              <p>Click <strong>Compile .ELF</strong> above (or press <code>Ctrl+Enter</code>) to compile your active Crystal workspace to PlayStation 2 MIPS R5900 machine code and inspect 16 KB Scratchpad RAM budgets, delay-slot safety, ELF32 segments, and GS GIFtags.</p>
              <div>
                <button type="button" id="insp-btn-run-empty" class="export-btn mini-btn export-btn-primary icon-btn">
                  <i class="fa-solid fa-hammer"></i>
                  <span>Compile &amp; Inspect Now</span>
                </button>
              </div>
            </div>
          </div>
        </div>
      `;
      this.wireCommonEvents();
      const emptyBtn = this.mountEl.querySelector('#insp-btn-run-empty');
      if (emptyBtn) {
        emptyBtn.addEventListener('click', () => this.cb.compileAndInspect(this.currentSymbol, this.currentCount));
      }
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
          <label title="Select ELF function symbol to disassemble">Symbol
            <select id="insp-sym-select" class="select-control compact-select">
              ${symOptions || `<option value="${escHtml(this.currentSymbol)}">${escHtml(this.currentSymbol)}</option>`}
            </select>
          </label>
          <label title="Number of 32-bit R5900 instructions to decode">Count
            <select id="insp-cnt-select" class="select-control compact-select">
              <option value="64" ${this.currentCount === 64 ? 'selected' : ''}>64</option>
              <option value="96" ${this.currentCount === 96 ? 'selected' : ''}>96</option>
              <option value="256" ${this.currentCount === 256 ? 'selected' : ''}>256</option>
              <option value="512" ${this.currentCount === 512 ? 'selected' : ''}>512</option>
            </select>
          </label>
          <span class="wb-badge" title="Branch delay-slot hazard audit: ${ds.branches} branches (${ds.filled} useful delay slots, ${ds.nop} safe NOPs)">
            Branches: ${ds.branches} (Filled: ${ds.filled} • NOP: ${ds.nop})
          </span>
        </div>
        <pre class="insp-code-pre">${escHtml(lines.join('\n') || 'No disassembly lines for symbol.')}</pre>
      `;
    } else if (this.activeSubTab === 'cbc') {
      bodyHtml = `<pre class="insp-code-pre">${escHtml(rep.cbc_disasm || '')}</pre>`;
    } else if (this.activeSubTab === 'elf') {
      const segRows = ((rep.elf_audit && rep.elf_audit.segments) || [])
        .map(
          (s) =>
            `<tr><td><code>${escHtml(s.name)}</code></td><td><code>${escHtml(s.vaddr)}</code></td><td>${formatBytes(s.vsize)}</td><td>${formatBytes(s.filesz)}</td><td><code>${escHtml(s.perm)}</code></td></tr>`
        )
        .join('');
      const secRows = ((rep.elf_audit && rep.elf_audit.sections) || [])
        .map(
          (s) =>
            `<tr><td><code>${escHtml(s.name)}</code></td><td><code>${escHtml(s.vaddr)}</code></td><td>${formatBytes(s.vsize)}</td><td><code>${escHtml(s.perm)}</code></td><td>${escHtml(s.kind)}</td></tr>`
        )
        .join('');
      const checks = ((rep.elf_audit && rep.elf_audit.checks) || [])
        .map((c) => `<li><i class="fa-solid fa-check"></i> ${escHtml(c)}</li>`)
        .join('');
      bodyHtml = `
        <ul class="insp-checks-list">${checks}</ul>
        <h4 class="wb-section-title">ELF32 PT_LOAD Segments (Entry ${escHtml(rep.entry_point)})</h4>
        <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Segment</th><th>VAddr</th><th>MemSize</th><th>FileSize</th><th>Perm</th></tr></thead><tbody>${segRows}</tbody></table></div>
        <h4 class="wb-section-title">ELF32 Section Headers</h4>
        <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Section</th><th>VAddr</th><th>Size</th><th>Perm</th><th>Type</th></tr></thead><tbody>${secRows}</tbody></table></div>
      `;
    } else if (this.activeSubTab === 'gif') {
      const gifRows = (rep.gif_packets || [])
        .map(
          (g) =>
            `<tr><td>#${g.index}</td><td><code>${escHtml(g.offset)}</code></td><td><code>${escHtml(g.reg_name)}</code></td><td class="td-truncate" title="${escHtml(g.description)}">${escHtml(g.description)}</td></tr>`
        )
        .join('');
      bodyHtml = `
        <h4 class="wb-section-title">Graphic Synthesizer 128-bit DMA Ch2 (GIF) Packet Dissection</h4>
        <div class="wb-table-wrap">
          <table class="wb-table">
            <thead><tr><th>QW</th><th>Offset</th><th>GS Reg</th><th>Decoded Hardware Fields</th></tr></thead>
            <tbody>${gifRows || '<tr><td colspan="4">No static .rodata GIFtag table present</td></tr>'}</tbody>
          </table>
        </div>
      `;
    }

    this.mountEl.innerHTML = `
      <div class="compile-shell">
        ${topBarHtml}
        <div class="wb-scroll">
          <div class="insp-gauges-grid">
            <div class="insp-gauge-box" title="Emotion Engine 16 KB Scratchpad RAM (0x70000000) — Peak function: ${escHtml(b.max_frame_func_name || '__main__')} (${b.functions_count || 0} compiled functions)">
              <div class="insp-gauge-top">
                <strong>16 KB SPRAM</strong>
                <span>${b.max_frame_registers || 0}/1024 VRegs (${spramPct}%)</span>
              </div>
              <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, spramPct)}%"></div></div>
              <small class="wb-meta">Peak: <code>${escHtml(b.max_frame_func_name || '__main__')}</code> • .CBC: ${formatBytes(rep.cbc_bytes)}</small>
            </div>
            <div class="insp-gauge-box" title="32 MB Emotion Engine Direct RDRAM — ELF32 audit: ${elfOk ? 'PASS' : 'WARN'}, compiled in ${rep.elapsed_ms} ms">
              <div class="insp-gauge-top">
                <strong>32 MB RDRAM (BOOT.ELF)</strong>
                <span>${formatBytes(rep.elf_bytes)} (${rdramPct}%)</span>
              </div>
              <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, rdramPct)}%"></div></div>
              <small class="wb-meta">Audit: <strong>${elfOk ? 'PASS' : 'WARN'}</strong> • ${rep.elapsed_ms} ms • ${b.functions_count || 0} fns</small>
            </div>
          </div>

          ${bodyHtml}
        </div>
      </div>
    `;

    this.wireCommonEvents();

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

  wireCommonEvents() {
    const btnCompile = this.mountEl.querySelector('#btn-compile-elf');
    if (btnCompile) {
      btnCompile.addEventListener('click', () => this.cb.compileAndInspect(this.currentSymbol, this.currentCount));
    }
    const btnBootElf = this.mountEl.querySelector('#btn-boot-elf');
    if (btnBootElf && this.cb.bootLastElf) {
      btnBootElf.addEventListener('click', () => this.cb.bootLastElf());
    }
    const relChk = this.mountEl.querySelector('#compile-chk-release');
    if (relChk && this.cb.setReleaseMode) {
      relChk.addEventListener('change', () => this.cb.setReleaseMode(relChk.checked));
    }
    const logBtn = this.mountEl.querySelector('[data-open-compiler-logs]');
    if (logBtn && this.cb.openCompilerLogs) {
      logBtn.addEventListener('click', () => this.cb.openCompilerLogs());
    }
    this.mountEl.querySelectorAll('[data-subtab]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.activeSubTab = btn.dataset.subtab;
        this.render();
      });
    });
  }
}
