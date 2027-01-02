// =============================================================================
// Citrine Web Studio — Unified Citrine SDK & Live Game Docs Viewer (`Docs` Tab)
// =============================================================================
// Compact, container-responsive documentation viewer for narrow split panes
// and full-width Focus Mode, covering:
//   1. Active Game Documentation (`Game` — live `Crystal::Parser` AST + MD)
//   2. Citrine SDK Learning Tracks & Architecture Guides (`Guides`)
//   3. Citrine PS2 Game & Compile-Time Asset Tools API (`PS2 API`, pinned with
//      `Top Level` right at the top, collapsible reference zones, navigable
//      Properties minimum height, and palette-aware syntax highlighting)
// =============================================================================

import {
  CITRINE_SDK_VERSION,
  CITRINE_SDK_GUIDES,
  CITRINE_SDK_TYPES,
} from './citrine_docs_catalog.generated.js';
import { highlightCodeToHtml } from './syntax_highlight.js';

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function kindBadgeLabel(kind) {
  switch (kind) {
    case 'toplevel':
    case 'script':
      return 'TOP';
    case 'class': return 'CLS';
    case 'struct': return 'STR';
    case 'record': return 'REC';
    case 'module': return 'MOD';
    case 'enum': return 'ENM';
    case 'alias': return 'ALS';
    case 'annotation': return 'ANN';
    case 'lib': return 'LIB';
    case 'cstruct': return 'CST';
    case 'cunion': return 'CUN';
    case 'type': return 'TYP';
    default: return String(kind || 'TYP').slice(0, 3).toUpperCase();
  }
}

function kindFullBadge(kind) {
  if (kind === 'toplevel' || kind === 'script') return 'TOP LEVEL';
  if (kind === 'lib') return 'C LIB';
  if (kind === 'cstruct') return 'C STRUCT';
  if (kind === 'cunion') return 'C UNION';
  if (kind === 'type') return 'C TYPEDEF';
  return String(kind || 'type').toUpperCase();
}

function sdkSubsystemGroup(typeObj) {
  if (typeObj && (typeObj.kind === 'toplevel' || typeObj.full_name === 'Top Level')) {
    return '00 · Top Level';
  }
  const r = String((typeObj && typeObj.require_path) || 'citrine');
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
      codeSpans.push(`<code class="docs-inline-code">${code}</code>`);
      return `\u0000CODE${idx}\u0000`;
    });
    s = s
      .replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>')
      .replace(/\*([^*\n]+)\*/g, '<em>$1</em>')
      .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+|\.\/[^\s)]+|[^\s)]+\.md)\)/g, '<a href="$2" target="_blank" rel="noopener">$1</a>');
    return s.replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeSpans[Number(idx)] || '');
  };

  const emitCodeCard = (rawCode, langTag) => {
    const cleanLang = (langTag || 'crystal').trim() || 'crystal';
    const highlightedHtml = highlightCodeToHtml(rawCode, cleanLang);
    out.push(`
      <div class="docs-code-card" data-code-lang="${escHtml(cleanLang)}">
        <div class="docs-code-head">
          <span>${escHtml(cleanLang)}</span>
          <button type="button" class="export-btn mini-btn icon-btn" data-copy-code="${escHtml(rawCode)}" title="Copy code snippet"><i class="fa-regular fa-copy"></i> Copy</button>
        </div>
        <pre class="docs-code-pre"><code class="docs-code-block">${highlightedHtml}</code></pre>
      </div>
    `);
  };

  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    const trimmed = raw.trim();

    if (inCode) {
      if (trimmed.startsWith('```')) {
        emitCodeCard(codeBuf.join('\n'), codeLang);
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
    emitCodeCard(codeBuf.join('\n'), codeLang);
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
    this.includeClibs = false;
    this.navCollapsed = false;
    this.selectedId = '__game_overview__';
    this.collapsedZones = new Set();
    this.collapsedSidebarGroups = new Set();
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
            <button type="button" class="export-btn mini-btn icon-btn" data-docs-scope="api" title="Citrine PlayStation 2 Top-Level, Game &amp; Compile-Time Tools API reference">
              <i class="fa-solid fa-cube"></i>
              <span>PS2 API</span>
              <span id="docs-cnt-api" class="docs-pill-cnt">${CITRINE_SDK_TYPES.length}</span>
            </button>
          </div>
          <div class="subtab-bar-group">
            <button type="button" id="docs-btn-toggle-clibs" class="export-btn mini-btn icon-btn" title="Include project-defined C lib blocks, C structs/unions, and fun bindings/exports (--clibs)">
              <i class="fa-solid fa-plug"></i>
              <span>C Libs</span>
              <span id="docs-cnt-clibs" class="docs-pill-cnt" style="display:none">0</span>
            </button>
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
    this.btnClibsEl = this.mountEl.querySelector('#docs-btn-toggle-clibs');
    this.cntClibsEl = this.mountEl.querySelector('#docs-cnt-clibs');

    if (this.btnClibsEl) {
      this.btnClibsEl.addEventListener('click', () => {
        this.setIncludeClibs(!this.includeClibs, true);
      });
    }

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
      const def =
        CITRINE_SDK_TYPES.find((t) => t.full_name === 'Top Level' || t.kind === 'toplevel') ||
        CITRINE_SDK_TYPES.find((t) => t.full_name === 'Citrine') ||
        CITRINE_SDK_TYPES[0];
      this.selectedId = def ? def.full_name : '';
    }
    this.renderNavigationAndArticle(true);
  }

  setIncludeClibs(enabled, refreshNow = true) {
    this.includeClibs = Boolean(enabled);
    this.syncClibsToggleButton();
    if (refreshNow) {
      this.refreshGameDocs(true);
    }
  }

  syncClibsToggleButton() {
    if (!this.btnClibsEl) return;
    this.btnClibsEl.style.display = this.scope === 'game' ? '' : 'none';
    this.btnClibsEl.classList.toggle('active', this.includeClibs);
    if (this.cntClibsEl) {
      const hiddenCnt = (!this.includeClibs && this.gameDocs && this.gameDocs.hidden_clib_count) || 0;
      if (hiddenCnt > 0) {
        this.cntClibsEl.style.display = '';
        this.cntClibsEl.textContent = `+${hiddenCnt}`;
      } else {
        this.cntClibsEl.style.display = 'none';
      }
    }
  }

  async refreshGameDocs(preserveSelection = false) {
    if (!this.cb.extractGameDocs) return;
    const prevSel = this.selectedId;
    try {
      const res = await this.cb.extractGameDocs({ includeClibs: this.includeClibs });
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
      ...(t.functions || []),
      ...(t.instance_methods || []),
      ...(t.macros || []),
    ];
    if (methods.some((m) => m.name.toLowerCase().includes(qLow) || m.signature.toLowerCase().includes(qLow))) {
      return true;
    }
    if ((t.annotations || []).some((a) => a.toLowerCase().includes(qLow))) return true;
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

  renderSidebarGroupHeader(groupKey, label, count) {
    const forceOpen = Boolean(this.query);
    const collapsed = !forceOpen && this.collapsedSidebarGroups.has(groupKey);
    return `
      <div class="tree-group-label tree-group-toggle ${collapsed ? 'is-collapsed' : ''}" data-toggle-nav-group="${escHtml(groupKey)}" title="Click to ${collapsed ? 'expand' : 'collapse'} ${escHtml(label)}">
        <span class="tree-group-left">
          <i class="fa-solid fa-chevron-right tree-group-chevron"></i>
          <span>${escHtml(label)}</span>
        </span>
        ${count != null ? `<span class="tree-group-cnt">${count}</span>` : ''}
      </div>
    `;
  }

  isSidebarGroupOpen(groupKey) {
    if (this.query) return true;
    return !this.collapsedSidebarGroups.has(groupKey);
  }

  renderCollapsibleZone(zoneKey, title, count, iconCls, bodyHtml, extraZoneCls = '', flushBody = false) {
    const forceOpen = Boolean(this.query);
    const isOpen = forceOpen || !this.collapsedZones.has(zoneKey);
    return `
      <details class="docs-zone ${extraZoneCls}" data-zone-key="${escHtml(zoneKey)}" ${isOpen ? 'open' : ''}>
        <summary class="docs-zone-summary">
          <span class="docs-zone-title-wrap">
            <i class="fa-solid fa-chevron-right docs-zone-chevron"></i>
            <i class="${escHtml(iconCls)} docs-zone-icon"></i>
            <span>${escHtml(title)}</span>
          </span>
          <span class="docs-zone-count">${count}</span>
        </summary>
        <div class="docs-zone-body ${flushBody ? 'docs-zone-body-flush' : ''}">${bodyHtml}</div>
      </details>
    `;
  }

  renderToggleAllZonesButton(zoneKeys) {
    if (!zoneKeys || zoneKeys.length < 2) return '';
    const allCollapsed = zoneKeys.every((k) => this.collapsedZones.has(k));
    const icon = allCollapsed ? 'fa-solid fa-angles-down' : 'fa-solid fa-angles-up';
    const label = allCollapsed ? 'Expand All' : 'Collapse All';
    return `
      <button type="button" class="export-btn mini-btn icon-btn" data-docs-toggle-all-zones="${allCollapsed ? 'expand' : 'collapse'}" title="${label} sections on this page">
        <i class="${icon}"></i> ${label}
      </button>
    `;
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
    this.syncClibsToggleButton();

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
      const grpKey = 'game:docs';
      navHtml += this.renderSidebarGroupHeader(grpKey, 'Docs', pages.length);
      if (this.isSidebarGroupOpen(grpKey)) {
        for (const p of pages) {
          navHtml += `
            <div class="tree-item ${this.selectedId === p.id ? 'active' : ''}" data-doc-id="${escHtml(p.id)}" title="${escHtml(p.title)} (${escHtml(p.file)})">
              <span class="tree-item-name">${escHtml(p.title)}</span>
              <span class="tree-item-meta">MD</span>
            </div>
          `;
        }
      }
    }

    if (types.length > 0) {
      const grpKey = 'game:symbols';
      navHtml += this.renderSidebarGroupHeader(grpKey, 'Symbols', types.length);
      if (this.isSidebarGroupOpen(grpKey)) {
        for (const t of types) {
          const id = `gtype:${t.full_name}`;
          const isTop = t.kind === 'script' || t.kind === 'toplevel';
          navHtml += `
            <div class="tree-item ${isTop ? 'tree-item-toplevel' : ''} ${this.selectedId === id ? 'active' : ''}" data-doc-id="${escHtml(id)}" title="${escHtml(t.full_name)} (${escHtml(t.file)}:${t.line})">
              <span class="tree-item-name">${escHtml(t.full_name)}</span>
              <span class="tree-item-meta">${kindBadgeLabel(t.kind)}</span>
            </div>
          `;
        }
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
          <div class="docs-header-actions">
            <button type="button" class="export-btn mini-btn icon-btn" data-jump-file="${escHtml(foundPage.file)}" data-jump-line="1" title="Open ${escHtml(foundPage.file)} in editor">
              <i class="fa-solid fa-arrow-up-right-from-square"></i> ${escHtml(foundPage.file)}
            </button>
          </div>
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

    const reqList = gm.requires || [];
    const reqPills = reqList
      .map((r) => {
        const isCitrine = r === 'citrine' || r.startsWith('citrine/');
        return isCitrine
          ? `<button type="button" class="export-btn mini-btn" data-open-sdk-req="${escHtml(r)}" title="Open Citrine PS2 API docs for ${escHtml(r)}">${escHtml(r)}</button>`
          : `<span class="wb-badge" title="Local module require">${escHtml(r)}</span>`;
      })
      .join('');

    const assetList = (gm.referenced_assets || []).slice(0, 24);
    const assetPills = assetList
      .map(
        (a) =>
          `<button type="button" class="export-btn mini-btn" data-open-asset="${escHtml(a)}" title="Inspect ${escHtml(a)} in Assets tab">${escHtml(a.split('/').pop())}</button>`
      )
      .join('');

    const allGameTypes = (this.gameDocs && this.gameDocs.types) || [];
    const typeSummaryRows = allGameTypes
      .map((t) => {
        const mCount =
          (t.constructors || []).length +
          (t.class_methods || []).length +
          (t.functions || []).length +
          (t.instance_methods || []).length +
          (t.macros || []).length;
        const summary = t.summary || `${(t.properties || []).length} props • ${mCount} methods • ${(t.constants || []).length} consts`;
        return `
          <tr title="${escHtml(t.full_name)} — ${escHtml(summary)} (${escHtml(t.file)}:${t.line})">
            <td><span class="wb-badge">${kindBadgeLabel(t.kind)}</span></td>
            <td>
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

    const overviewZoneKeys = [];
    if (reqPills) overviewZoneKeys.push('game_subsystems');
    if (assetPills) overviewZoneKeys.push('game_assets');
    overviewZoneKeys.push('game_symbols');

    this.articleEl.innerHTML = `
      ${warns}
      <div class="docs-type-header">
        <div>
          <span class="wb-badge" title="${gm.window_title ? `GS Window: ${escHtml(gm.window_title)}` : 'Active Workspace'}">${gm.window_width || 640}×${gm.window_height || 448} @ ${gm.target_fps || 60} FPS</span>
          <span class="wb-badge">${gm.source_files_count || 1} .cr • ${gm.total_lines_of_code || 0} LOC</span>
          <h2 class="docs-title">${escHtml(this.gameDocs.project_name)}</h2>
        </div>
        <div class="docs-header-actions">
          ${this.renderToggleAllZonesButton(overviewZoneKeys)}
        </div>
      </div>

      ${
        this.gameDocs.overview_markdown
          ? `<div class="docs-overview-box">${renderMarkdownHtml(this.gameDocs.overview_markdown)}</div>`
          : `<div class="docs-overview-box"><p class="docs-p">Add a leading <code># ...</code> header comment in <code>main.cr</code> or a <code>README.md</code> file to document your game's controls and architecture here.</p></div>`
      }

      ${
        reqPills
          ? this.renderCollapsibleZone(
              'game_subsystems',
              'Citrine Subsystems',
              reqList.length,
              'fa-solid fa-layer-group',
              `<div class="docs-pill-cloud">${reqPills}</div>`
            )
          : ''
      }

      ${
        assetPills
          ? this.renderCollapsibleZone(
              'game_assets',
              'Referenced Disc Assets',
              assetList.length,
              'fa-solid fa-compact-disc',
              `<div class="docs-pill-cloud">${assetPills}</div>`
            )
          : ''
      }

      ${this.renderCollapsibleZone(
        'game_symbols',
        'Game Symbols',
        allGameTypes.length,
        'fa-solid fa-sitemap',
        typeSummaryRows
          ? `<div class="wb-table-wrap docs-symbols-table-wrap"><table class="wb-table"><thead><tr><th>Kind</th><th>Symbol &amp; Summary</th><th>Src</th></tr></thead><tbody>${typeSummaryRows}</tbody></table></div>`
          : `<div style="padding:0.5rem 0.6rem"><p class="wb-muted">No custom classes, structs, functions, or constants declared yet.</p></div>`,
        'docs-zone-symbols',
        true
      )}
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
      const grpKey = `guide:${track}`;
      navHtml += this.renderSidebarGroupHeader(grpKey, track, items.length);
      if (this.isSidebarGroupOpen(grpKey)) {
        for (const g of items) {
          navHtml += `
            <div class="tree-item ${this.selectedId === g.id ? 'active' : ''}" data-doc-id="${escHtml(g.id)}" title="${escHtml(g.title)} — ${escHtml(g.summary || '')}">
              <span class="tree-item-name">${escHtml(g.title)}</span>
            </div>
          `;
        }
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
  // Scope 3: Citrine PS2 API Reference (`Top Level` pinned right at the top!)
  // ---------------------------------------------------------------------------
  renderApiSidebarAndArticle(types) {
    const grouped = new Map();
    for (const t of types) {
      const grp = sdkSubsystemGroup(t);
      if (!grouped.has(grp)) grouped.set(grp, []);
      grouped.get(grp).push(t);
    }
    const sortedGroups = Array.from(grouped.keys()).sort();

    if (!types.some((t) => t.full_name === this.selectedId) && types[0]) {
      this.selectedId = types[0].full_name;
    }

    let navHtml = '';
    for (const grp of sortedGroups) {
      const items = grouped.get(grp);
      const grpKey = `api:${grp}`;
      navHtml += this.renderSidebarGroupHeader(grpKey, grp, items.length);
      if (this.isSidebarGroupOpen(grpKey)) {
        for (const t of items) {
          const isTop = t.kind === 'toplevel' || t.full_name === 'Top Level';
          const displayName = isTop ? 'Top Level' : t.full_name.replace(/^Citrine::/, '');
          navHtml += `
            <div class="tree-item ${isTop ? 'tree-item-toplevel' : ''} ${this.selectedId === t.full_name ? 'active' : ''}" data-doc-id="${escHtml(t.full_name)}" title="${escHtml(t.full_name)} (${escHtml(t.summary || t.kind)})">
              <span class="tree-item-name">${isTop ? '★ Top Level' : escHtml(displayName)}</span>
              <span class="tree-item-meta">${kindBadgeLabel(t.kind)}</span>
            </div>
          `;
        }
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
  // Shared Type & Top-Level Reference Renderer (Collapsible Zones + Highlighting)
  // ---------------------------------------------------------------------------
  renderTypeArticleHtml(t, isGameType) {
    const isTopLevel = t.kind === 'toplevel' || t.kind === 'script';
    const reqSnippet = t.require_path ? `require "${t.require_path}"` : '';
    const actionBtn = isGameType
      ? `<button type="button" class="export-btn mini-btn mini-btn-accent icon-btn" data-jump-file="${escHtml(t.file)}" data-jump-line="${t.line}" title="Jump to ${escHtml(t.file)}:${t.line} in code editor"><i class="fa-solid fa-arrow-up-right-from-square"></i> ${escHtml(t.file)}:${t.line}</button>`
      : reqSnippet
      ? `<button type="button" class="export-btn mini-btn icon-btn" data-copy-code="${escHtml(reqSnippet)}" title="Copy ${escHtml(reqSnippet)}"><i class="fa-regular fa-copy"></i> ${escHtml(reqSnippet)}</button>`
      : '';

    const constRows = (t.constants || [])
      .map((c) => {
        const valHtml = c.value
          ? /^[A-Z][A-Za-z0-9_:]*/.test(c.value) && this.sdkTypeByName.has(c.value)
            ? this.linkifyTypeSig(c.value)
            : `<code>${highlightCodeToHtml(c.value, 'crystal')}</code>`
          : '';
        const noteHtml = c.doc ? renderMarkdownHtml(c.doc) : '';
        return `
          <tr title="${escHtml(c.name)}${c.value ? ` = ${c.value}` : ''}${c.doc ? ` — ${c.doc}` : ''}">
            <td><code class="docs-sym-const">${escHtml(c.name)}</code></td>
            <td class="td-truncate">${valHtml}</td>
            <td>${noteHtml} ${
              isGameType
                ? `<button type="button" class="export-btn mini-btn" data-jump-file="${escHtml(c.file)}" data-jump-line="${c.line}" title="Jump to ${escHtml(c.file)}:${c.line}">L${c.line}</button>`
                : ''
            }</td>
          </tr>`;
      })
      .join('');

    const propRows = (t.properties || [])
      .map((p) => {
        const tip = `${p.name} (${p.access}) : ${p.type_name || 'auto'}${p.default_value ? ` = ${p.default_value}` : ''}${p.doc ? ` — ${p.doc}` : ''}`;
        const defHtml = p.default_value
          ? ` <span class="wb-meta">=</span> <code>${highlightCodeToHtml(p.default_value, 'crystal')}</code>`
          : '';
        return `
          <tr title="${escHtml(tip)}">
            <td><code class="docs-sym-prop">${escHtml(p.name)}</code> <span class="wb-meta">(${escHtml(p.access)})</span></td>
            <td>${this.linkifyTypeSig(p.type_name)}${defHtml}</td>
            <td>${p.doc ? renderMarkdownHtml(p.doc) : ''} ${
              isGameType
                ? `<button type="button" class="export-btn mini-btn" data-jump-file="${escHtml(p.file)}" data-jump-line="${p.line}" title="Jump to ${escHtml(p.file)}:${p.line}">L${p.line}</button>`
                : ''
            }</td>
          </tr>
        `;
      })
      .join('');

    const renderMethodZone = (zoneKey, title, iconCls, list, prefixChar) => {
      if (!list || list.length === 0) return '';
      const qLow = this.query.toLowerCase();
      const cards = list
        .map((m) => {
          const highlight = qLow && (m.name.toLowerCase().includes(qLow) || m.signature.toLowerCase().includes(qLow)) ? 'docs-method-match' : '';
          const sigHtml =
            (prefixChar ? `<span class="cm-syn-punct">${escHtml(prefixChar)}</span>` : '') +
            highlightCodeToHtml(m.signature, 'crystal');
          return `
            <div class="docs-method-card ${highlight}">
              <div class="docs-method-sig-row">
                <code class="docs-method-sig">${sigHtml}</code>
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
      return this.renderCollapsibleZone(
        zoneKey,
        title,
        list.length,
        iconCls,
        `<div class="docs-method-list">${cards}</div>`,
        `docs-zone-${zoneKey}`
      );
    };

    const activeZones = [];
    if (constRows) activeZones.push('constants');
    if (propRows) activeZones.push('properties');
    if ((t.constructors || []).length > 0) activeZones.push('constructors');
    if ((t.class_methods || []).length > 0) activeZones.push('class_methods');
    if ((t.functions || []).length > 0) activeZones.push('c_functions');
    if ((t.macros || []).length > 0) activeZones.push('macros');
    if ((t.instance_methods || []).length > 0) {
      activeZones.push(isTopLevel ? 'toplevel_methods' : 'instance_methods');
    }

    const inh = [];
    if (t.annotations && t.annotations.length > 0) {
      inh.push(...t.annotations.map((a) => `<code>${escHtml(a)}</code>`));
    }
    if (t.superclass) {
      const supLabel = t.kind === 'alias' || t.kind === 'type' ? 'Aliases' : 'Inherits';
      inh.push(`<span>${supLabel}: ${this.linkifyTypeSig(t.superclass)}</span>`);
    }
    if (t.includes && t.includes.length > 0) {
      inh.push(`<span>Includes: ${t.includes.map((x) => this.linkifyTypeSig(x)).join(', ')}</span>`);
    }

    const constTitle = isTopLevel ? 'Constants & Type Aliases' : 'Constants';

    return `
      <div class="docs-type-header">
        <div>
          <span class="wb-badge">${escHtml(kindFullBadge(t.kind))}</span>
          <h2 class="docs-title">${escHtml(t.full_name)}</h2>
          ${inh.length > 0 ? `<div class="docs-inheritance">${inh.join(' • ')}</div>` : ''}
        </div>
        <div class="docs-header-actions">
          ${this.renderToggleAllZonesButton(activeZones)}
          ${actionBtn}
        </div>
      </div>

      ${t.doc ? `<div class="docs-md-body">${renderMarkdownHtml(t.doc)}</div>` : ''}

      ${
        constRows
          ? this.renderCollapsibleZone(
              'constants',
              constTitle,
              t.constants.length,
              'fa-solid fa-hashtag',
              `<div class="wb-table-wrap docs-consts-table-wrap"><table class="wb-table"><thead><tr><th>Name</th><th>Value / Target</th><th>Notes</th></tr></thead><tbody>${constRows}</tbody></table></div>`,
              'docs-zone-constants',
              true
            )
          : ''
      }

      ${
        propRows
          ? this.renderCollapsibleZone(
              'properties',
              'Properties',
              t.properties.length,
              'fa-solid fa-sliders',
              `<div class="wb-table-wrap docs-props-table-wrap"><table class="wb-table"><thead><tr><th>Property</th><th>Type</th><th>Description</th></tr></thead><tbody>${propRows}</tbody></table></div>`,
              'docs-zone-properties',
              true
            )
          : ''
      }

      ${renderMethodZone('constructors', 'Constructors', 'fa-solid fa-wand-magic-sparkles', t.constructors, '')}
      ${renderMethodZone('class_methods', 'Class Methods', 'fa-solid fa-bolt', t.class_methods, '')}
      ${renderMethodZone('c_functions', t.kind === 'lib' ? 'C Functions (fun)' : 'C-ABI Exports (fun)', 'fa-solid fa-plug', t.functions, '')}
      ${renderMethodZone('macros', isTopLevel ? 'Top-Level Macros' : 'Macros', 'fa-solid fa-code', t.macros, '')}
      ${
        isTopLevel
          ? renderMethodZone('toplevel_methods', 'Top-Level Methods', 'fa-solid fa-terminal', t.instance_methods, '')
          : renderMethodZone('instance_methods', 'Instance Methods', 'fa-solid fa-cube', t.instance_methods, '#')
      }
    `;
  }

  linkifyTypeSig(typeStr) {
    if (!typeStr) return '<span class="wb-muted">auto</span>';
    return escHtml(typeStr).replace(/\b([A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*)\b/g, (match) => {
      if (this.gameDocs && (this.gameDocs.types || []).some((gt) => gt.full_name === match || gt.short_name === match)) {
        const gt = this.gameDocs.types.find((x) => x.full_name === match || x.short_name === match);
        return `<a href="#" class="docs-type-link" data-jump-type-game="${escHtml(gt.full_name)}" title="View game symbol ${escHtml(gt.full_name)}"><code class="docs-sym-type">${match}</code></a>`;
      }
      if (this.sdkTypeByName.has(match)) {
        const st = this.sdkTypeByName.get(match);
        return `<a href="#" class="docs-type-link" data-jump-type-sdk="${escHtml(st.full_name)}" title="View Citrine SDK symbol ${escHtml(st.full_name)}"><code class="docs-sym-type">${match}</code></a>`;
      }
      return `<code class="docs-sym-type">${match}</code>`;
    });
  }

  wireSidebarClicks() {
    this.sidebarEl.querySelectorAll('[data-toggle-nav-group]').forEach((grpEl) => {
      grpEl.addEventListener('click', () => {
        const key = grpEl.dataset.toggleNavGroup;
        if (!key) return;
        if (this.collapsedSidebarGroups.has(key)) {
          this.collapsedSidebarGroups.delete(key);
        } else {
          this.collapsedSidebarGroups.add(key);
        }
        this.renderNavigationAndArticle(false);
      });
    });

    this.sidebarEl.querySelectorAll('[data-doc-id]').forEach((item) => {
      item.addEventListener('click', () => {
        this.selectedId = item.dataset.docId;
        this.renderNavigationAndArticle(true);
      });
    });
  }

  wireArticleInteractions() {
    this.articleEl.querySelectorAll('details.docs-zone[data-zone-key]').forEach((det) => {
      det.addEventListener('toggle', () => {
        if (this.query) return;
        const key = det.dataset.zoneKey;
        if (!key) return;
        if (det.open) {
          this.collapsedZones.delete(key);
        } else {
          this.collapsedZones.add(key);
        }
        this.syncToggleAllButtonLabel();
      });
    });

    const toggleAllBtn = this.articleEl.querySelector('[data-docs-toggle-all-zones]');
    if (toggleAllBtn) {
      toggleAllBtn.addEventListener('click', () => {
        const zones = Array.from(this.articleEl.querySelectorAll('details.docs-zone[data-zone-key]'));
        const anyOpen = zones.some((z) => z.open);
        for (const z of zones) {
          const key = z.dataset.zoneKey;
          if (anyOpen) {
            z.open = false;
            if (key) this.collapsedZones.add(key);
          } else {
            z.open = true;
            if (key) this.collapsedZones.delete(key);
          }
        }
        this.syncToggleAllButtonLabel();
      });
    }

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
        const match =
          CITRINE_SDK_TYPES.find((t) => t.require_path === req && t.kind !== 'toplevel') ||
          CITRINE_SDK_TYPES[0];
        this.setScope('api', match ? match.full_name : null);
      });
    });

    this.articleEl.querySelectorAll('[data-open-asset]').forEach((btn) => {
      btn.addEventListener('click', () => {
        if (this.cb.openAsset) this.cb.openAsset(btn.dataset.openAsset);
      });
    });
  }

  syncToggleAllButtonLabel() {
    const btn = this.articleEl.querySelector('[data-docs-toggle-all-zones]');
    if (!btn) return;
    const zones = Array.from(this.articleEl.querySelectorAll('details.docs-zone[data-zone-key]'));
    const allCollapsed = zones.length > 0 && zones.every((z) => !z.open);
    btn.dataset.docsToggleAllZones = allCollapsed ? 'expand' : 'collapse';
    btn.innerHTML = allCollapsed
      ? '<i class="fa-solid fa-angles-down"></i> Expand All'
      : '<i class="fa-solid fa-angles-up"></i> Collapse All';
  }
}
