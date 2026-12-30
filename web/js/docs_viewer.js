// =============================================================================
// Citrine Web Studio — Unified Citrine SDK & Live Game Docs Viewer (`Docs` Tab)
// =============================================================================
// Compact, container-responsive documentation viewer for narrow split panes
// and full-width Focus Mode, covering BOTH:
//   1. Active Game Documentation (`Game` — live `Crystal::Parser` AST + MD)
//   2. Citrine SDK Learning Tracks & Architecture Guides (`Guides`)
//   3. Citrine PS2 Game & Compile-Time Asset Tools API (`PS2 API`)
// =============================================================================

import {
  CITRINE_SDK_VERSION,
  CITRINE_SDK_GUIDES,
  CITRINE_SDK_TYPES,
} from './citrine_docs_catalog.generated.js';

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function kindBadgeLabel(kind) {
  switch (kind) {
    case 'class': return 'CLS';
    case 'struct': return 'STR';
    case 'record': return 'REC';
    case 'module': return 'MOD';
    case 'enum': return 'ENM';
    case 'alias': return 'ALS';
    case 'annotation': return 'ANN';
    case 'script': return 'SCR';
    default: return String(kind || 'TYP').slice(0, 3).toUpperCase();
  }
}

function sdkSubsystemGroup(requirePath) {
  const r = String(requirePath || 'citrine');
  if (r === 'citrine') return '01 · Core Engine';
  if (r.includes('draw2d') || r === 'citrine/draw') return '02 · 2D Graphics';
  if (r.includes('draw3d') || r.includes('billboard') || r.includes('particles3d') || r.includes('gl') || r.includes('camera')) {
    return '03 · 3D & Camera';
  }
  if (r.includes('audio')) return '04 · Audio & SPU2';
  if (r.includes('video')) return '05 · FMV Video';
  if (r.includes('collision3d') || r.includes('fps') || r.includes('physics')) return '06 · Physics & FPS';
  if (r.includes('ui') || r.includes('input')) return '07 · UI & Input';
  if (r.includes('overlay') || r.includes('fs') || r.includes('io') || r.includes('assets') || r.includes('scene')) {
    return '08 · VFS & Overlays';
  }
  if (r.includes('concurrency')) return '09 · Concurrency';
  if (r.includes('hardware') || r.includes('shader') || r.includes('compute')) return '10 · PS2 Hardware';
  if (r === 'citrine/tools') return '11 · Build Tools';
  return '12 · Math & Utils';
}

export function renderMarkdownHtml(mdText) {
  if (!mdText || !mdText.trim()) return '';
  const lines = String(mdText).replace(/\r\n/g, '\n').split('\n');
  const out = [];
  let inCode = false;
  let codeLang = '';
  let codeBuf = [];
  let listType = null;
  let tableRows = [];

  const closeList = () => {
    if (listType) {
      out.push(`</${listType}>`);
      listType = null;
    }
  };

  const flushTable = () => {
    if (tableRows.length === 0) return;
    let html = '<div class="wb-table-wrap"><table class="wb-table">';
    tableRows.forEach((rowCells, rIdx) => {
      if (rIdx === 1 && rowCells.every((c) => /^:?-+:?$/.test(c.trim()))) return;
      const tag = rIdx === 0 ? 'th' : 'td';
      if (rIdx === 0) html += '<thead>';
      if (rIdx === 2 || (rIdx === 1 && !tableRows[1].every((c) => /^:?-+:?$/.test(c.trim())))) {
        if (rIdx === 1) html += '</thead><tbody>';
      }
      if (rIdx === 2) html += '</thead><tbody>';
      html += '<tr>' + rowCells.map((c) => `<${tag}>${formatInlineMd(c.trim())}</${tag}>`).join('') + '</tr>';
    });
    if (tableRows.length === 1) html += '</thead>';
    else html += '</tbody>';
    html += '</table></div>';
    out.push(html);
    tableRows = [];
  };

  const formatInlineMd = (raw) => {
    const codeSpans = [];
    let s = escHtml(raw).replace(/`([^`]+)`/g, (_, code) => {
      const idx = codeSpans.length;
      codeSpans.push(`<code>${code}</code>`);
      return `\u0000CODE${idx}\u0000`;
    });
    s = s
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/\*([^*\n]+)\*/g, '<em>$1</em>')
      .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+|\.\/[^\s)]+|[^\s)]+\.md)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>');
    return s.replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeSpans[Number(idx)] || '');
  };

  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const trimmed = raw.trim();

    if (inCode) {
      if (trimmed.startsWith('```')) {
        const codeStr = codeBuf.join('\n');
        out.push(`
          <div class="docs-code-card">
            <div class="docs-code-head">
              <span>${escHtml(codeLang || 'crystal')}</span>
              <button type="button" class="export-btn mini-btn icon-btn" data-copy-code="${escHtml(codeStr)}" title="Copy code snippet"><i class="fa-regular fa-copy"></i> Copy</button>
            </div>
            <pre class="docs-code-pre"><code>${escHtml(codeStr)}</code></pre>
          </div>
        `);
        inCode = false;
        codeLang = '';
        codeBuf = [];
      } else {
        codeBuf.push(raw);
      }
      continue;
    }

    if (trimmed.startsWith('```')) {
      closeList();
      flushTable();
      inCode = true;
      codeLang = trimmed.slice(3).trim();
      codeBuf = [];
      continue;
    }

    if (trimmed.startsWith('|') && trimmed.endsWith('|') && trimmed.length > 2) {
      closeList();
      const cells = trimmed.slice(1, -1).split('|');
      tableRows.push(cells);
      continue;
    } else if (tableRows.length > 0) {
      flushTable();
    }

    if (!trimmed) {
      closeList();
      continue;
    }

    if (/^---+$/.test(trimmed)) {
      closeList();
      out.push('<hr class="docs-hr" />');
      continue;
    }

    const hMatch = /^(#{1,5})\s+(.+)$/.exec(trimmed);
    if (hMatch) {
      closeList();
      const lvl = Math.min(5, hMatch[1].length + 1);
      out.push(`<h${lvl} class="docs-h docs-h${hMatch[1].length}">${formatInlineMd(hMatch[2])}</h${lvl}>`);
      continue;
    }

    if (trimmed.startsWith('>')) {
      closeList();
      out.push(`<blockquote class="docs-quote">${formatInlineMd(trimmed.replace(/^>\s?/, ''))}</blockquote>`);
      continue;
    }

    const ulMatch = /^[-*•]\s+(.+)$/.exec(trimmed);
    if (ulMatch) {
      if (listType !== 'ul') {
        closeList();
        listType = 'ul';
        out.push('<ul class="docs-list">');
      }
      out.push(`<li>${formatInlineMd(ulMatch[1])}</li>`);
      continue;
    }

    const olMatch = /^\d+\.\s+(.+)$/.exec(trimmed);
    if (olMatch) {
      if (listType !== 'ol') {
        closeList();
        listType = 'ol';
        out.push('<ol class="docs-list">');
      }
      out.push(`<li>${formatInlineMd(olMatch[1])}</li>`);
      continue;
    }

    closeList();
    out.push(`<p class="docs-p">${formatInlineMd(trimmed)}</p>`);
  }

  closeList();
  flushTable();
  if (inCode && codeBuf.length > 0) {
    out.push(`<pre class="docs-code-pre"><code>${escHtml(codeBuf.join('\n'))}</code></pre>`);
  }
  return out.join('\n');
}

export class DocsViewerController {
  constructor(mountEl, callbacks) {
    this.mountEl = mountEl;
    this.cb = callbacks; // { extractGameDocs, jumpToSource(file, line), openAsset(relPath), copyText(str), getFocusIconClass }
    this.scope = 'game'; // 'game' | 'guides' | 'api'
    this.query = '';
    this.gameDocs = null;
    this.navCollapsed = false;
    this.selectedId = '__game_overview__';
    this.sdkTypeByName = new Map();
    for (const t of CITRINE_SDK_TYPES) {
      this.sdkTypeByName.set(t.full_name, t);
      if (!this.sdkTypeByName.has(t.short_name)) {
        this.sdkTypeByName.set(t.short_name, t);
      }
    }
    this.renderShell();
  }

  renderShell() {
    const focusIcon = this.cb.getFocusIconClass ? this.cb.getFocusIconClass() : 'fa-solid fa-expand';
    this.mountEl.innerHTML = `
      <div class="docs-shell">
        <div class="subtab-bar">
          <div class="subtab-bar-group" role="tablist">
            <button type="button" id="docs-btn-toggle-nav" class="export-btn mini-btn icon-btn" title="Toggle documentation topics sidebar">
              <i class="fa-solid fa-bars"></i>
            </button>
            <button type="button" class="export-btn mini-btn icon-btn active" data-docs-scope="game" title="Live AST &amp; Markdown documentation for your active PlayStation 2 game">
              <i class="fa-solid fa-gamepad"></i>
              <span>Game</span>
              <span id="docs-cnt-game" class="docs-pill-cnt">0</span>
            </button>
            <button type="button" class="export-btn mini-btn icon-btn" data-docs-scope="guides" title="Citrine PS2 SDK learning tracks &amp; hardware architecture guides">
              <i class="fa-solid fa-compass"></i>
              <span>Guides</span>
              <span id="docs-cnt-guides" class="docs-pill-cnt">${CITRINE_SDK_GUIDES.length}</span>
            </button>
            <button type="button" class="export-btn mini-btn icon-btn" data-docs-scope="api" title="Citrine PlayStation 2 Game &amp; Compile-Time Tools API reference">
              <i class="fa-solid fa-cube"></i>
              <span>PS2 API</span>
              <span id="docs-cnt-api" class="docs-pill-cnt">${CITRINE_SDK_TYPES.length}</span>
            </button>
          </div>
          <div class="subtab-bar-group">
            <input id="docs-search-input" type="text" class="compact-search" placeholder="Search docs…" title="Search game classes/methods, SDK guides, or PS2 APIs" autocomplete="off" spellcheck="false" />
            <button type="button" id="docs-btn-refresh" class="export-btn mini-btn icon-btn" title="Refresh live Crystal AST docs from workspace">
              <i class="fa-solid fa-arrows-rotate"></i>
            </button>
            <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="docs" title="Toggle Docs Focus Mode (Esc to exit)">
              <i class="${escHtml(focusIcon)}"></i>
            </button>
          </div>
        </div>
        <div id="docs-split" class="docs-split">
          <aside id="docs-sidebar" class="docs-sidebar" aria-label="Documentation Navigation"></aside>
          <article id="docs-article" class="docs-article" aria-live="polite"></article>
        </div>
      </div>
    `;

    this.splitEl = this.mountEl.querySelector('#docs-split');
    this.sidebarEl = this.mountEl.querySelector('#docs-sidebar');
    this.articleEl = this.mountEl.querySelector('#docs-article');
    this.searchEl = this.mountEl.querySelector('#docs-search-input');
    this.cntGameEl = this.mountEl.querySelector('#docs-cnt-game');
    this.cntGuidesEl = this.mountEl.querySelector('#docs-cnt-guides');
    this.cntApiEl = this.mountEl.querySelector('#docs-cnt-api');

    const btnToggleNav = this.mountEl.querySelector('#docs-btn-toggle-nav');
    btnToggleNav.addEventListener('click', () => {
      this.navCollapsed = !this.navCollapsed;
      this.splitEl.classList.toggle('docs-nav-collapsed', this.navCollapsed);
    });

    this.mountEl.querySelectorAll('[data-docs-scope]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.setScope(btn.dataset.docsScope);
      });
    });

    this.searchEl.addEventListener('input', () => {
      this.query = this.searchEl.value.trim();
      this.renderNavigationAndArticle(false);
    });

    const btnRefresh = this.mountEl.querySelector('#docs-btn-refresh');
    btnRefresh.addEventListener('click', () => this.refreshGameDocs(true));

    this.renderNavigationAndArticle(true);
  }

  setScope(newScope, targetSelectionId = null) {
    this.scope = newScope;
    this.mountEl.querySelectorAll('[data-docs-scope]').forEach((b) => {
      b.classList.toggle('active', b.dataset.docsScope === newScope);
    });
    if (targetSelectionId) {
      this.selectedId = targetSelectionId;
    } else if (newScope === 'game') {
      this.selectedId = '__game_overview__';
    } else if (newScope === 'guides') {
      this.selectedId = CITRINE_SDK_GUIDES[0] ? CITRINE_SDK_GUIDES[0].id : '';
    } else if (newScope === 'api') {
      const def = CITRINE_SDK_TYPES.find((t) => t.full_name === 'Citrine') || CITRINE_SDK_TYPES[0];
      this.selectedId = def ? def.full_name : '';
    }
    this.renderNavigationAndArticle(true);
  }

  async refreshGameDocs(preserveSelection = false) {
    if (!this.cb.extractGameDocs) return;
    const prevSel = this.selectedId;
    try {
      const res = await this.cb.extractGameDocs();
      if (res && res.ok) {
        this.gameDocs = res;
        if (!preserveSelection && this.scope === 'game') {
          this.selectedId = '__game_overview__';
        } else if (preserveSelection) {
          this.selectedId = prevSel;
        }
        this.renderNavigationAndArticle(false);
      }
    } catch (err) {
      console.warn('[DocsViewer] extractGameDocs failed:', err);
    }
  }

  matchesTypeQuery(t, qLow) {
    if (!qLow) return true;
    if (t.full_name.toLowerCase().includes(qLow)) return true;
    if ((t.summary || '').toLowerCase().includes(qLow)) return true;
    if ((t.doc || '').toLowerCase().includes(qLow)) return true;
    if ((t.require_path || '').toLowerCase().includes(qLow)) return true;
    const methods = [
      ...(t.constructors || []),
      ...(t.class_methods || []),
      ...(t.instance_methods || []),
      ...(t.macros || []),
    ];
    if (methods.some((m) => m.name.toLowerCase().includes(qLow) || m.signature.toLowerCase().includes(qLow))) {
      return true;
    }
    if ((t.properties || []).some((p) => p.name.toLowerCase().includes(qLow))) return true;
    if ((t.constants || []).some((c) => c.name.toLowerCase().includes(qLow))) return true;
    return false;
  }

  matchesGuideQuery(g, qLow) {
    if (!qLow) return true;
    return (
      g.title.toLowerCase().includes(qLow) ||
      g.track.toLowerCase().includes(qLow) ||
      (g.summary || '').toLowerCase().includes(qLow) ||
      (g.markdown || '').toLowerCase().includes(qLow)
    );
  }

  renderNavigationAndArticle(resetScroll) {
    const qLow = this.query.toLowerCase();

    const gameTypes = (this.gameDocs && this.gameDocs.types) || [];
    const gamePages = (this.gameDocs && this.gameDocs.pages) || [];
    const filteredGameTypes = gameTypes.filter((t) => this.matchesTypeQuery(t, qLow));
    const filteredGamePages = gamePages.filter(
      (p) => !qLow || p.title.toLowerCase().includes(qLow) || p.content.toLowerCase().includes(qLow)
    );
    const filteredGuides = CITRINE_SDK_GUIDES.filter((g) => this.matchesGuideQuery(g, qLow));
    const filteredApi = CITRINE_SDK_TYPES.filter((t) => this.matchesTypeQuery(t, qLow));

    this.cntGameEl.textContent = String(1 + filteredGamePages.length + filteredGameTypes.length);
    this.cntGuidesEl.textContent = String(filteredGuides.length);
    this.cntApiEl.textContent = String(filteredApi.length);

    if (this.scope === 'game') {
      this.renderGameSidebarAndArticle(filteredGamePages, filteredGameTypes, qLow);
    } else if (this.scope === 'guides') {
      this.renderGuidesSidebarAndArticle(filteredGuides);
    } else {
      this.renderApiSidebarAndArticle(filteredApi);
    }

    if (resetScroll && this.articleEl) {
      this.articleEl.scrollTop = 0;
    }
    this.wireArticleInteractions();
  }

  // ---------------------------------------------------------------------------
  // Scope 1: Live Current Game Documentation
  // ---------------------------------------------------------------------------
  renderGameSidebarAndArticle(pages, types, qLow) {
    let navHtml = `<div class="tree-group-label">Active Game</div>`;
    navHtml += `
      <div class="tree-item ${this.selectedId === '__game_overview__' ? 'active' : ''}" data-doc-id="__game_overview__" title="Game Overview, GS resolution, subsystems &amp; symbols">
        <span class="tree-item-name">★ Overview</span>
        <span class="tree-item-meta">HUD</span>
      </div>
    `;

    if (pages.length > 0) {
      navHtml += `<div class="tree-group-label">Docs (${pages.length})</div>`;
      for (const p of pages) {
        navHtml += `
          <div class="tree-item ${this.selectedId === p.id ? 'active' : ''}" data-doc-id="${escHtml(p.id)}" title="${escHtml(p.title)} (${escHtml(p.file)})">
            <span class="tree-item-name">${escHtml(p.title)}</span>
            <span class="tree-item-meta">MD</span>
          </div>
        `;
      }
    }

    if (types.length > 0) {
      navHtml += `<div class="tree-group-label">Symbols (${types.length})</div>`;
      for (const t of types) {
        const id = `gtype:${t.full_name}`;
        navHtml += `
          <div class="tree-item ${this.selectedId === id ? 'active' : ''}" data-doc-id="${escHtml(id)}" title="${escHtml(t.full_name)} (${escHtml(t.file)}:${t.line})">
            <span class="tree-item-name">${escHtml(t.full_name)}</span>
            <span class="tree-item-meta">${kindBadgeLabel(t.kind)}</span>
          </div>
        `;
      }
    } else if (!qLow) {
      navHtml += `<div class="docs-nav-hint">Add <code># doc comments</code> above classes, structs, or defs in your game to document them live.</div>`;
    }

    this.sidebarEl.innerHTML = navHtml;
    this.wireSidebarClicks();

    if (!this.gameDocs) {
      this.articleEl.innerHTML = `<div class="wb-loading">Extracting live Crystal AST documentation…</div>`;
      return;
    }

    if (this.selectedId.startsWith('gtype:')) {
      const tName = this.selectedId.slice('gtype:'.length);
      const found = ((this.gameDocs && this.gameDocs.types) || []).find((t) => t.full_name === tName);
      if (found) {
        this.articleEl.innerHTML = this.renderTypeArticleHtml(found, true);
        return;
      }
    }

    const foundPage = ((this.gameDocs && this.gameDocs.pages) || []).find((p) => p.id === this.selectedId);
    if (foundPage) {
      this.articleEl.innerHTML = `
        <div class="docs-type-header">
          <div>
            <span class="wb-badge">${escHtml(foundPage.category)}</span>
            <h2 class="docs-title">${escHtml(foundPage.title)}</h2>
          </div>
          <button type="button" class="export-btn mini-btn icon-btn" data-jump-file="${escHtml(foundPage.file)}" data-jump-line="1" title="Open ${escHtml(foundPage.file)} in editor">
            <i class="fa-solid fa-arrow-up-right-from-square"></i> ${escHtml(foundPage.file)}
          </button>
        </div>
        <div class="docs-md-body">${renderMarkdownHtml(foundPage.content)}</div>
      `;
      return;
    }

    const gm = this.gameDocs.game_meta || {};
    const warns = (this.gameDocs.warnings || [])
      .map(
        (w) =>
          `<div class="docs-warn-banner"><span>Syntax warning in <code>${escHtml(w.file)}:${w.line}</code> — ${escHtml(w.message)}</span><button type="button" class="export-btn mini-btn" data-jump-file="${escHtml(w.file)}" data-jump-line="${w.line}">Jump</button></div>`
      )
      .join('');

    const reqPills = (gm.requires || [])
      .map((r) => {
        const isCitrine = r === 'citrine' || r.startsWith('citrine/');
        return isCitrine
          ? `<button type="button" class="export-btn mini-btn" data-open-sdk-req="${escHtml(r)}" title="Open Citrine PS2 API docs for ${escHtml(r)}">${escHtml(r)}</button>`
          : `<span class="wb-badge" title="Local module require">${escHtml(r)}</span>`;
      })
      .join('');

    const assetPills = (gm.referenced_assets || [])
      .slice(0, 24)
      .map(
        (a) =>
          `<button type="button" class="export-btn mini-btn" data-open-asset="${escHtml(a)}" title="Inspect ${escHtml(a)} in Assets tab">${escHtml(a.split('/').pop())}</button>`
      )
      .join('');

    const typeSummaryRows = ((this.gameDocs && this.gameDocs.types) || [])
      .map((t) => {
        const mCount =
          (t.constructors || []).length +
          (t.class_methods || []).length +
          (t.instance_methods || []).length +
          (t.macros || []).length;
        const summary = t.summary || `${(t.properties || []).length} props • ${mCount} methods • ${(t.constants || []).length} consts`;
        return `
          <tr title="${escHtml(t.full_name)} — ${escHtml(summary)} (${escHtml(t.file)}:${t.line})">
            <td><span class="wb-badge">${kindBadgeLabel(t.kind)}</span></td>
            <td class="td-truncate">
              <a href="#" data-select-doc="gtype:${escHtml(t.full_name)}"><strong>${escHtml(t.full_name)}</strong></a>
              <span class="wb-meta"> — ${escHtml(summary)}</span>
            </td>
            <td>
              <button type="button" class="export-btn mini-btn icon-btn" data-jump-file="${escHtml(t.file)}" data-jump-line="${t.line}" title="Jump to ${escHtml(t.file)}:${t.line}">
                <i class="fa-solid fa-arrow-up-right-from-square"></i> L${t.line}
              </button>
            </td>
          </tr>
        `;
      })
      .join('');

    this.articleEl.innerHTML = `
      ${warns}
      <div class="docs-type-header">
        <div>
          <span class="wb-badge" title="${gm.window_title ? `GS Window: ${escHtml(gm.window_title)}` : 'Active Workspace'}">${gm.window_width || 640}×${gm.window_height || 448} @ ${gm.target_fps || 60} FPS</span>
          <span class="wb-badge">${gm.source_files_count || 1} .cr • ${gm.total_lines_of_code || 0} LOC</span>
          <h2 class="docs-title">${escHtml(this.gameDocs.project_name)}</h2>
        </div>
      </div>

      ${
        this.gameDocs.overview_markdown
          ? `<div class="docs-overview-box">${renderMarkdownHtml(this.gameDocs.overview_markdown)}</div>`
          : `<div class="docs-overview-box"><p class="docs-p">Add a leading <code># ...</code> header comment in <code>main.cr</code> or a <code>README.md</code> file to document your game's controls and architecture here.</p></div>`
      }

      ${
        reqPills
          ? `<h4 class="wb-section-title">Citrine Subsystems</h4><div class="docs-pill-cloud">${reqPills}</div>`
          : ''
      }

      ${
        assetPills
          ? `<h4 class="wb-section-title">Referenced Disc Assets</h4><div class="docs-pill-cloud">${assetPills}</div>`
          : ''
      }

      <h4 class="wb-section-title">Game Symbols (${((this.gameDocs && this.gameDocs.types) || []).length})</h4>
      ${
        typeSummaryRows
          ? `<div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Kind</th><th>Symbol &amp; Summary</th><th>Src</th></tr></thead><tbody>${typeSummaryRows}</tbody></table></div>`
          : `<p class="wb-muted">No custom classes, structs, functions, or constants declared yet.</p>`
      }
    `;
  }

  // ---------------------------------------------------------------------------
  // Scope 2: Citrine SDK Guides
  // ---------------------------------------------------------------------------
  renderGuidesSidebarAndArticle(guides) {
    const byTrack = new Map();
    for (const g of guides) {
      if (!byTrack.has(g.track)) byTrack.set(g.track, []);
      byTrack.get(g.track).push(g);
    }

    if (!guides.some((g) => g.id === this.selectedId) && guides[0]) {
      this.selectedId = guides[0].id;
    }

    let navHtml = '';
    for (const [track, items] of byTrack.entries()) {
      navHtml += `<div class="tree-group-label" title="${escHtml(track)}">${escHtml(track)}</div>`;
      for (const g of items) {
        navHtml += `
          <div class="tree-item ${this.selectedId === g.id ? 'active' : ''}" data-doc-id="${escHtml(g.id)}" title="${escHtml(g.title)} — ${escHtml(g.summary || '')}">
            <span class="tree-item-name">${escHtml(g.title)}</span>
          </div>
        `;
      }
    }
    this.sidebarEl.innerHTML = navHtml || '<div class="docs-nav-hint">No guides match filter.</div>';
    this.wireSidebarClicks();

    const activeGuide = guides.find((g) => g.id === this.selectedId) || CITRINE_SDK_GUIDES[0];
    if (!activeGuide) {
      this.articleEl.innerHTML = '<p class="wb-muted">No guide selected.</p>';
      return;
    }

    this.articleEl.innerHTML = `
      <div class="docs-type-header">
        <div>
          <span class="wb-badge">Citrine v${escHtml(CITRINE_SDK_VERSION)} • ${escHtml(activeGuide.track)}</span>
        </div>
      </div>
      <div class="docs-md-body">${renderMarkdownHtml(activeGuide.markdown)}</div>
    `;
  }

  // ---------------------------------------------------------------------------
  // Scope 3: Citrine PS2 API Reference
  // ---------------------------------------------------------------------------
  renderApiSidebarAndArticle(types) {
    const grouped = new Map();
    for (const t of types) {
      const grp = sdkSubsystemGroup(t.require_path);
      if (!grouped.has(grp)) grouped.set(grp, []);
      grouped.get(grp).push(t);
    }
    const sortedGroups = Array.from(grouped.keys()).sort();

    if (!types.some((t) => t.full_name === this.selectedId) && types[0]) {
      this.selectedId = types[0].full_name;
    }

    let navHtml = '';
    for (const grp of sortedGroups) {
      navHtml += `<div class="tree-group-label">${escHtml(grp)}</div>`;
      for (const t of grouped.get(grp)) {
        const displayName = t.full_name.replace(/^Citrine::/, '');
        navHtml += `
          <div class="tree-item ${this.selectedId === t.full_name ? 'active' : ''}" data-doc-id="${escHtml(t.full_name)}" title="${escHtml(t.full_name)} (${escHtml(t.summary || t.kind)})">
            <span class="tree-item-name">${escHtml(displayName)}</span>
            <span class="tree-item-meta">${kindBadgeLabel(t.kind)}</span>
          </div>
        `;
      }
    }
    this.sidebarEl.innerHTML = navHtml || '<div class="docs-nav-hint">No API types match filter.</div>';
    this.wireSidebarClicks();

    const activeType = types.find((t) => t.full_name === this.selectedId);
    if (!activeType) {
      this.articleEl.innerHTML = '<p class="wb-muted">No matching API symbol.</p>';
      return;
    }
    this.articleEl.innerHTML = this.renderTypeArticleHtml(activeType, false);
  }

  // ---------------------------------------------------------------------------
  // Shared Compact Type Reference Renderer
  // ---------------------------------------------------------------------------
  renderTypeArticleHtml(t, isGameType) {
    const reqSnippet = t.require_path ? `require "${t.require_path}"` : '';
    const actionBtn = isGameType
      ? `<button type="button" class="export-btn mini-btn mini-btn-accent icon-btn" data-jump-file="${escHtml(t.file)}" data-jump-line="${t.line}" title="Jump to ${escHtml(t.file)}:${t.line} in code editor"><i class="fa-solid fa-arrow-up-right-from-square"></i> ${escHtml(t.file)}:${t.line}</button>`
      : reqSnippet
      ? `<button type="button" class="export-btn mini-btn icon-btn" data-copy-code="${escHtml(reqSnippet)}" title="Copy ${escHtml(reqSnippet)}"><i class="fa-regular fa-copy"></i> ${escHtml(reqSnippet)}</button>`
      : '';

    const constRows = (t.constants || [])
      .map(
        (c) => `
        <tr title="${escHtml(c.name)}${c.value ? ` = ${c.value}` : ''}${c.doc ? ` — ${c.doc}` : ''}">
          <td><code><strong>${escHtml(c.name)}</strong></code></td>
          <td class="td-truncate">${c.value ? `<code>${escHtml(c.value)}</code>` : ''}</td>
          <td>${escHtml(c.doc || '')} ${
            isGameType
              ? `<button type="button" class="export-btn mini-btn" data-jump-file="${escHtml(c.file)}" data-jump-line="${c.line}" title="Jump to ${escHtml(c.file)}:${c.line}">L${c.line}</button>`
              : ''
          }</td>
        </tr>`
      )
      .join('');

    const propRows = (t.properties || [])
      .map((p) => {
        const tip = `${p.name} (${p.access}) : ${p.type_name || 'auto'}${p.default_value ? ` = ${p.default_value}` : ''}${p.doc ? ` — ${p.doc}` : ''}`;
        return `
          <tr title="${escHtml(tip)}">
            <td><code><strong>${escHtml(p.name)}</strong></code> <span class="wb-meta">(${escHtml(p.access)})</span></td>
            <td>${this.linkifyTypeSig(p.type_name)}${p.default_value ? ` <span class="wb-meta">= ${escHtml(p.default_value)}</span>` : ''}</td>
            <td>${escHtml(p.doc || '')} ${
              isGameType
                ? `<button type="button" class="export-btn mini-btn" data-jump-file="${escHtml(p.file)}" data-jump-line="${p.line}" title="Jump to ${escHtml(p.file)}:${p.line}">L${p.line}</button>`
                : ''
            }</td>
          </tr>
        `;
      })
      .join('');

    const renderMethodSection = (title, list, prefixChar) => {
      if (!list || list.length === 0) return '';
      const qLow = this.query.toLowerCase();
      const cards = list
        .map((m) => {
          const highlight = qLow && (m.name.toLowerCase().includes(qLow) || m.signature.toLowerCase().includes(qLow)) ? 'docs-method-match' : '';
          return `
            <div class="docs-method-card ${highlight}">
              <div class="docs-method-sig-row">
                <code class="docs-method-sig">${prefixChar}${escHtml(m.signature)}</code>
                <div class="wb-zoom-btns">
                  ${m.return_type ? `<span class="wb-meta">→ ${this.linkifyTypeSig(m.return_type)}</span>` : ''}
                  ${
                    isGameType
                      ? `<button type="button" class="export-btn mini-btn icon-btn" data-jump-file="${escHtml(m.file)}" data-jump-line="${m.line}" title="Jump to ${escHtml(m.file)}:${m.line}"><i class="fa-solid fa-arrow-up-right-from-square"></i> L${m.line}</button>`
                      : ''
                  }
                </div>
              </div>
              ${m.doc ? `<div class="docs-method-doc">${renderMarkdownHtml(m.doc)}</div>` : ''}
            </div>
          `;
        })
        .join('');
      return `<h4 class="wb-section-title">${escHtml(title)} (${list.length})</h4><div class="docs-method-list">${cards}</div>`;
    };

    const inh = [];
    if (t.superclass) {
      inh.push(`<span>${t.kind === 'alias' ? 'Aliases' : 'Inherits'}: ${this.linkifyTypeSig(t.superclass)}</span>`);
    }
    if (t.includes && t.includes.length > 0) {
      inh.push(`<span>Includes: ${t.includes.map((x) => this.linkifyTypeSig(x)).join(', ')}</span>`);
    }

    return `
      <div class="docs-type-header">
        <div>
          <span class="wb-badge">${escHtml(t.kind.toUpperCase())}</span>
          <h2 class="docs-title">${escHtml(t.full_name)}</h2>
          ${inh.length > 0 ? `<div class="docs-inheritance">${inh.join(' • ')}</div>` : ''}
        </div>
        ${actionBtn}
      </div>

      ${t.doc ? `<div class="docs-md-body">${renderMarkdownHtml(t.doc)}</div>` : ''}

      ${
        constRows
          ? `<h4 class="wb-section-title">Constants (${t.constants.length})</h4>
             <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Name</th><th>Value</th><th>Notes</th></tr></thead><tbody>${constRows}</tbody></table></div>`
          : ''
      }

      ${
        propRows
          ? `<h4 class="wb-section-title">Properties (${t.properties.length})</h4>
             <div class="wb-table-wrap"><table class="wb-table"><thead><tr><th>Property</th><th>Type</th><th>Description</th></tr></thead><tbody>${propRows}</tbody></table></div>`
          : ''
      }

      ${renderMethodSection('Constructors', t.constructors, '')}
      ${renderMethodSection('Class Methods', t.class_methods, '')}
      ${renderMethodSection('Macros', t.macros, '')}
      ${renderMethodSection('Instance Methods', t.instance_methods, '#')}
    `;
  }

  linkifyTypeSig(typeStr) {
    if (!typeStr) return '<span class="wb-muted">auto</span>';
    return escHtml(typeStr).replace(/\b([A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*)\b/g, (match) => {
      if (this.gameDocs && (this.gameDocs.types || []).some((gt) => gt.full_name === match || gt.short_name === match)) {
        const gt = this.gameDocs.types.find((x) => x.full_name === match || x.short_name === match);
        return `<a href="#" data-jump-type-game="${escHtml(gt.full_name)}" title="View game symbol ${escHtml(gt.full_name)}"><code>${match}</code></a>`;
      }
      if (this.sdkTypeByName.has(match)) {
        const st = this.sdkTypeByName.get(match);
        return `<a href="#" data-jump-type-sdk="${escHtml(st.full_name)}" title="View Citrine SDK symbol ${escHtml(st.full_name)}"><code>${match}</code></a>`;
      }
      return `<code>${match}</code>`;
    });
  }

  wireSidebarClicks() {
    this.sidebarEl.querySelectorAll('[data-doc-id]').forEach((item) => {
      item.addEventListener('click', () => {
        this.selectedId = item.dataset.docId;
        this.renderNavigationAndArticle(true);
      });
    });
  }

  wireArticleInteractions() {
    this.articleEl.querySelectorAll('[data-copy-code]').forEach((btn) => {
      btn.addEventListener('click', async () => {
        const txt = btn.dataset.copyCode;
        if (this.cb.copyText) await this.cb.copyText(txt);
        const orig = btn.innerHTML;
        btn.textContent = 'Copied!';
        setTimeout(() => { btn.innerHTML = orig; }, 1300);
      });
    });

    this.articleEl.querySelectorAll('[data-jump-file]').forEach((btn) => {
      btn.addEventListener('click', () => {
        if (this.cb.jumpToSource) {
          this.cb.jumpToSource(btn.dataset.jumpFile, parseInt(btn.dataset.jumpLine, 10) || 1);
        }
      });
    });

    this.articleEl.querySelectorAll('[data-select-doc]').forEach((a) => {
      a.addEventListener('click', (e) => {
        e.preventDefault();
        this.selectedId = a.dataset.selectDoc;
        this.renderNavigationAndArticle(true);
      });
    });

    this.articleEl.querySelectorAll('[data-jump-type-sdk]').forEach((a) => {
      a.addEventListener('click', (e) => {
        e.preventDefault();
        this.setScope('api', a.dataset.jumpTypeSdk);
      });
    });

    this.articleEl.querySelectorAll('[data-jump-type-game]').forEach((a) => {
      a.addEventListener('click', (e) => {
        e.preventDefault();
        this.setScope('game', `gtype:${a.dataset.jumpTypeGame}`);
      });
    });

    this.articleEl.querySelectorAll('[data-open-sdk-req]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const req = btn.dataset.openSdkReq;
        const match = CITRINE_SDK_TYPES.find((t) => t.require_path === req) || CITRINE_SDK_TYPES[0];
        this.setScope('api', match ? match.full_name : null);
      });
    });

    this.articleEl.querySelectorAll('[data-open-asset]').forEach((btn) => {
      btn.addEventListener('click', () => {
        if (this.cb.openAsset) this.cb.openAsset(btn.dataset.openAsset);
      });
    });
  }
}
