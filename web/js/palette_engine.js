/**
 * PaletteEngine - Dynamic Color Palette Swapping, Cross-Subdomain Cookie Engine,
 * Catalog Picker Modal, and Real-Time Tab Synchronization for SOL.VIN (Deterministic Indexing)
 * Zero-dependency UMD/Browser module exported from sol-vin/sol.vin.
 */
(function(root) {
  'use strict';

  function maskIcon(file) {
    return '<span class="project-icon-svg" data-svg-src="src/web/svgs/' + file + '" style="-webkit-mask-image: url(\'./icons/' + file + '\'); mask-image: url(\'./icons/' + file + '\'); -webkit-mask-repeat: no-repeat; mask-repeat: no-repeat; -webkit-mask-position: center; mask-position: center; -webkit-mask-size: contain; mask-size: contain; background-color: currentColor; display: inline-block; width: 1em; height: 1em; vertical-align: -0.125em;"></span>';
  }

  var DEFAULT_FA_ICONS = {
    palette: maskIcon('palette.svg'),
    dice: maskIcon('dice.svg'),
    xmark: maskIcon('xmark.svg'),
    bracketLeft: maskIcon('bracket-square.svg'),
    bracketRight: maskIcon('bracket-square-right.svg')
  };

  function getFaIcons() {
    var injected = (root && root.SOLVIN_PALETTE_ICONS) || (typeof window !== 'undefined' && window.SOLVIN_PALETTE_ICONS);
    return Object.assign({}, DEFAULT_FA_ICONS, injected || {});
  }

  var FA_ICONS = getFaIcons();

  function createEngineInstance(customConfig) {
    var cfg = Object.assign({
      buttonId: 'palette-swap-btn',
      colorPreviewId: 'palette-color-preview',
      nameLabelId: 'palette-name-label',
      modalOverlayId: 'palette-picker-modal-overlay',
      modalGridId: 'palette-picker-grid',
      modalCloseId: 'palette-picker-modal-close',
      modalRandomId: 'palette-picker-random-btn',
      modalTitleId: 'palette-picker-modal-title',
      modalTitleText: 'THEME // Palette Selector // Color Catalog',
      modalRandomLabel: '[ RANDOM // Palette ]',
      modalDescriptionText: 'Select a theme palette from the catalog below to instantly customize site appearance:',
      storageKey: 'solvin_palette_id',
      channelName: 'solvin_palette_channel',
      holdDuration: 2000,
      spinnerDelay: 500,
      autoInjectModal: true,
      onChange: null
    }, customConfig || {});

    var PaletteEngine = {
      ICONS: FA_ICONS,
      config: cfg,
      palettes: [],
      currentPalette: null,
      currentIndex: 0,
      STORAGE_KEY: cfg.storageKey,
      CHANNEL_NAME: cfg.channelName,
      channel: null,

      /**
       * Updates configuration options on this PaletteEngine instance.
       */
      configure: function(options) {
        if (!options) return this;
        Object.assign(this.config, options);
        if (options.storageKey) this.STORAGE_KEY = options.storageKey;
        if (options.channelName) this.CHANNEL_NAME = options.channelName;
        return this;
      },

      /**
       * Creates an isolated PaletteEngine instance with custom configuration.
       */
      createInstance: function(options) {
        return createEngineInstance(options);
      },

      /**
       * Renders the canonical `#palette-swap-btn` HTML markup.
       */
      renderSwapButtonHtml: function(options) {
        var o = Object.assign({}, this.config, options || {});
        var defaultName = (this.currentPalette && (this.currentPalette.name || this.currentPalette.id)) || o.defaultLabel || 'Warm Paper';
        var tooltip = o.tooltip || 'Left-click: Next | Right-click: Prev | Left Hold: Palette Selection Menu | Right Hold: Reset Default';
        return '<button id="' + o.buttonId + '" class="palette-swap-btn" type="button" aria-label="Swap Color Palette" data-tooltip="' + tooltip + '">' +
               '[ PALETTE: <span id="' + o.colorPreviewId + '" class="palette-color-preview">●</span><span id="' + o.nameLabelId + '">' + defaultName + '</span> ]' +
               '</button>';
      },

      /**
       * Renders the canonical `#palette-picker-modal-overlay` catalog grid HTML markup using FontAwesome SVGs.
       */
      renderModalHtml: function(options) {
        var o = Object.assign({}, this.config, options || {});
        var icons = getFaIcons();
        this.ICONS = icons;
        return '<div id="' + o.modalOverlayId + '" class="skill-modal-overlay" role="dialog" aria-modal="true" aria-labelledby="' + o.modalTitleId + '">' +
               '  <div class="terminal-window skill-modal-window palette-picker-window">' +
               '    <div class="window-header window-header-flex">' +
               '      <h1 id="' + o.modalTitleId + '" class="window-title palette-modal-title">' +
               '        <span class="window-header-icon" title="Theme Palette Selector">' + icons.palette + '</span>' + o.modalTitleText +
               '      </h1>' +
               '      <div class="window-controls">' +
               '        <button type="button" id="' + o.modalCloseId + '" class="window-btn window-btn-close" title="Close Catalog">' +
               '<span class="window-btn-bracket">' + icons.bracketLeft + '</span>' +
               '<span class="window-btn-icon-wrap">' + icons.xmark + '</span>' +
               '<span class="window-btn-bracket">' + icons.bracketRight + '</span>' +
               '</button>' +
               '      </div>' +
               '    </div>' +
               '    <div class="window-body palette-modal-body">' +
               '      <div class="palette-modal-top-bar">' +
               '        <p class="palette-modal-text">' + o.modalDescriptionText + '</p>' +
               '        <button id="' + o.modalRandomId + '" type="button" class="export-btn export-btn-bold-sm" title="Pick Random Palette">' + icons.dice + ' ' + o.modalRandomLabel + '</button>' +
               '      </div>' +
               '      <div id="' + o.modalGridId + '"></div>' +
               '    </div>' +
               '  </div>' +
               '</div>';
      },

      /**
       * Mounts the canonical `#palette-swap-btn` into a target container selector or element.
       */
      mountButton: function(targetContainer, options) {
        if (typeof document === 'undefined') return null;
        var container = typeof targetContainer === 'string' ? document.querySelector(targetContainer) : targetContainer;
        if (!container) return null;
        container.innerHTML = this.renderSwapButtonHtml(options);
        var btn = document.getElementById((options && options.buttonId) || this.config.buttonId);
        if (this.currentPalette) {
          this.updateButtonLabel(this.currentPalette);
        }
        return btn;
      },

      /**
       * Ensures `#palette-picker-modal-overlay` exists in `document.body`, injecting it if missing.
       */
      ensureModal: function(options) {
        if (typeof document === 'undefined' || !document.body) return null;
        var overlayId = (options && options.modalOverlayId) || this.config.modalOverlayId;
        var existing = document.getElementById(overlayId);
        if (existing) return existing;
        var wrapper = document.createElement('div');
        wrapper.innerHTML = this.renderModalHtml(options);
        var modalEl = wrapper.firstElementChild;
        if (modalEl) {
          document.body.appendChild(modalEl);
          this._bindModalEvents();
        }
        return modalEl;
      },

      /**
       * Resolves multi-label root domain for setting shared domain cookies across subdomains.
       * Only returns domains with dots (e.g. sol.vin, dev.sol.vin, lvh.me) because modern
       * browsers reject domain= attributes on single-label domains like localhost.
       */
      getRootDomain: function() {
        if (typeof window === 'undefined' || !window.location) return null;
        var host = window.location.hostname;
        if (!host) return null;
        var isIp = /^(\d{1,3}\.){3}\d{1,3}$/.test(host) || host.includes(':');
        if (isIp || host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.github.io')) return null;
        var parts = host.split('.');
        if (parts.length < 2) return null;
        return parts.slice(-2).join('.');
      },

      /**
       * Reads a cookie value by name from document.cookie.
       */
      getCookie: function(name) {
        if (typeof document === 'undefined' || typeof document.cookie !== 'string') return null;
        var match = document.cookie.match(new RegExp('(?:^|; )' + name.replace(/([\.$?*|{}\(\)\[\]\\\/\+^])/g, '\\$1') + '=([^;]*)'));
        return match ? decodeURIComponent(match[1]) : null;
      },

      /**
       * Writes a cookie. Scopes to root domain if multi-label domain (e.g. domain=sol.vin).
       */
      setCookie: function(name, value, days) {
        if (typeof document !== 'undefined') {
          var rootDomain = this.getRootDomain();
          var expires = days ? '; max-age=' + (days * 86400) : '';
          var secure = (typeof window !== 'undefined' && window.location && window.location.protocol === 'https:') ? '; Secure' : '';
          var cookieStr = name + '=' + encodeURIComponent(value) + expires + '; path=/; SameSite=Lax' + secure;
          if (rootDomain) {
            cookieStr += '; domain=' + rootDomain;
          }
          document.cookie = cookieStr;
        }
        try {
          if (typeof localStorage !== 'undefined') {
            localStorage.setItem(name, value);
          }
        } catch (e) {}
      },

      /**
       * Retrieves saved palette ID from cookies (with localStorage fallback for static hosts).
       */
      getSavedPaletteId: function() {
        var c = this.getCookie(this.STORAGE_KEY);
        if (c) return c;
        try {
          if (typeof localStorage !== 'undefined') {
            return localStorage.getItem(this.STORAGE_KEY);
          }
        } catch (e) {}
        return null;
      },

      /**
       * Resolves variable color keys against defined color dictionary.
       */
      getResolvedColors: function(palette) {
        if (!palette) return {};
        if (!palette.variables && palette.colors) {
          return palette.colors;
        }
        var colorDefs = palette.palette_colors || palette.colors || {};
        var vars = palette.variables || palette.colors || {};
        var resolved = {};
        for (var key in vars) {
          if (Object.prototype.hasOwnProperty.call(vars, key)) {
            var val = vars[key];
            if (typeof val === 'object' && val !== null) {
              val = val.value;
            }
            if (typeof val === 'string' && colorDefs[val]) {
              resolved[key] = (typeof colorDefs[val] === 'object' && colorDefs[val] !== null) ? colorDefs[val].value : colorDefs[val];
            } else {
              resolved[key] = val;
            }
          }
        }
        return resolved;
      },

      /**
       * Applies CSS variable overrides to documentElement and updates active dataset attributes.
       */
      applyPalette: function(palette) {
        if (!palette || typeof document === 'undefined' || !document.documentElement) return;
        var colors = this.getResolvedColors(palette);
        if (!colors) return;
        var rootEl = document.documentElement;
        for (var key in colors) {
          if (Object.prototype.hasOwnProperty.call(colors, key)) {
            var val = colors[key];
            var cssVarName = '--' + key.replace(/_/g, '-');
            rootEl.style.setProperty(cssVarName, val);
          }
        }
        if (!colors.cube) {
          var textVal = colors.cube_stroke_color || colors.text_color || '#1c1c1e';
          rootEl.style.setProperty('--cube', textVal);
        }
        if (!colors.cube_hover) {
          var hoverVal = colors.border_active || colors.accent_color || colors.text_color || '#1c1c1e';
          rootEl.style.setProperty('--cube-hover', hoverVal);
        }
        rootEl.style.setProperty('--cube-stroke-color', colors.cube || colors.cube_stroke_color || colors.text_color || '#1c1c1e');
        rootEl.setAttribute('data-palette', palette.id || '');
        this.updateButtonLabel(palette);
        this.updateDuotoneFilter(palette);
        this.refreshChartColors();
        if (typeof this.config.onChange === 'function') {
          try { this.config.onChange(palette, colors); } catch(e) {}
        }
        try {
          if (typeof document !== 'undefined' && document.dispatchEvent && typeof CustomEvent === 'function') {
            document.dispatchEvent(new CustomEvent('palettechange', { detail: { palette: palette, colors: colors } }));
          }
        } catch(e) {}
      },

      /**
       * Refreshes all active Chart.js chart instances on the page if Chart.js is loaded.
       */
      refreshChartColors: function() {
        if (typeof window !== 'undefined' && window.Chart && window.Chart.instances) {
          var instances = window.Chart.instances;
          for (var id in instances) {
            if (Object.prototype.hasOwnProperty.call(instances, id)) {
              var chart = instances[id];
              if (chart && typeof chart.update === 'function') {
                chart.update();
              }
            }
          }
        }
      },

      /**
       * Parses CSS hex/rgb color string into normalized RGB values [0..1].
       */
      parseColorToRgb: function(colorStr) {
        if (colorStr === null || colorStr === undefined) return { r: 0, g: 0, b: 0 };
        if (typeof colorStr !== 'string') {
          if (typeof colorStr === 'object' && colorStr !== null && colorStr.value) {
            colorStr = String(colorStr.value);
          } else {
            colorStr = String(colorStr);
          }
        }
        colorStr = colorStr.trim();
        if (!colorStr) return { r: 0, g: 0, b: 0 };

        var cleanHex = colorStr.startsWith('#') ? colorStr.substring(1) : colorStr;
        if (/^[0-9a-fA-F]{3}$/.test(cleanHex) || /^[0-9a-fA-F]{6}$/.test(cleanHex)) {
          if (cleanHex.length === 3) {
            cleanHex = cleanHex[0] + cleanHex[0] + cleanHex[1] + cleanHex[1] + cleanHex[2] + cleanHex[2];
          }
          var num = parseInt(cleanHex, 16);
          if (!isNaN(num)) {
            return {
              r: ((num >> 16) & 255) / 255,
              g: ((num >> 8) & 255) / 255,
              b: (num & 255) / 255
            };
          }
        }
        var match = colorStr.match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i);
        if (match) {
          return {
            r: parseInt(match[1], 10) / 255,
            g: parseInt(match[2], 10) / 255,
            b: parseInt(match[3], 10) / 255
          };
        }
        return { r: 0, g: 0, b: 0 };
      },

      /**
       * Calculates feColorMatrix 5x4 matrix values string for interpolating between
       * duotone color palette mapping (progress t=0.0) and full-color original image (progress t=1.0).
       */
      getDuotoneMatrixValues: function(palette, t) {
        t = Math.max(0, Math.min(1, typeof t === 'number' ? t : 0));
        var startVal = '#1c1c1e';
        var endVal = '#faf6ee';

        var colors = this.getResolvedColors(palette);
        if (colors && Object.keys(colors).length > 0) {
          if (colors.filter_start_color) {
            startVal = colors.filter_start_color;
          } else if (colors.text_color) {
            startVal = colors.text_color;
          }
          if (colors.filter_end_color) {
            endVal = colors.filter_end_color;
          } else if (colors.bg_color) {
            endVal = colors.bg_color;
          }
        } else if (typeof window !== 'undefined' && window.getComputedStyle && typeof document !== 'undefined' && document.documentElement) {
          var rootStyles = getComputedStyle(document.documentElement);
          if (rootStyles) {
            var getVar = function(prop) {
              var raw = rootStyles.getPropertyValue(prop);
              return (typeof raw === 'string' && raw) ? raw.trim() : '';
            };
            startVal = getVar('--filter-start-color') || getVar('--text-color') || startVal;
            endVal = getVar('--filter-end-color') || getVar('--bg-color') || endVal;
          }
        }

        var bg = this.parseColorToRgb(endVal);
        var txt = this.parseColorToRgb(startVal);

        var dr = bg.r - txt.r;
        var dg = bg.g - txt.g;
        var db = bg.b - txt.b;

        var invT = 1 - t;

        var rR = invT * dr * 0.2126 + t;
        var rG = invT * dr * 0.7152;
        var rB = invT * dr * 0.0722;
        var rC = invT * txt.r;

        var gR = invT * dg * 0.2126;
        var gG = invT * dg * 0.7152 + t;
        var gB = invT * dg * 0.0722;
        var gC = invT * txt.g;

        var bR = invT * db * 0.2126;
        var bG = invT * db * 0.7152;
        var bB = invT * db * 0.0722 + t;
        var bC = invT * txt.b;

        return [
          rR.toFixed(4), rG.toFixed(4), rB.toFixed(4), 0, rC.toFixed(4),
          gR.toFixed(4), gG.toFixed(4), gB.toFixed(4), 0, gC.toFixed(4),
          bR.toFixed(4), bG.toFixed(4), bB.toFixed(4), 0, bC.toFixed(4),
          0, 0, 0, 1, 0
        ].join(' ');
      },

      /**
       * Updates SVG feColorMatrix values with current palette text and bg colors.
       */
      updateDuotoneFilter: function(palette) {
        if (typeof document === 'undefined') return;
        var self = this;
        this._activePalette = palette;
        var globalMatrix = document.getElementById('palette-duotone-matrix');
        if (globalMatrix) {
          globalMatrix.setAttribute('values', this.getDuotoneMatrixValues(palette, 0));
        }

        var svgContainer = document.getElementById('duotone-svg-container');
        if (!svgContainer) return;

        var activeFilters = svgContainer.querySelectorAll('feColorMatrix[data-duotone-matrix]');
        for (var f = 0; f < activeFilters.length; f++) {
          var mat = activeFilters[f];
          var img = mat._boundImg;
          var currentT = (img && typeof img._duotoneProgress === 'number') ? img._duotoneProgress : 0;
          mat.setAttribute('values', self.getDuotoneMatrixValues(palette, currentT));
        }
      },

      /**
       * Updates the UI button text label and color dot if elements are present in DOM.
       */
      updateButtonLabel: function(palette) {
        if (typeof document === 'undefined' || !palette) return;
        var label = document.getElementById(this.config.nameLabelId);
        if (label) {
          label.textContent = palette.name || palette.id;
        }
        var preview = document.getElementById(this.config.colorPreviewId);
        if (preview) {
          var colors = this.getResolvedColors(palette);
          var secColor = colors.accent_secondary || colors.accent_color || colors.text_color;
          if (secColor) preview.style.color = secColor;
        }
      },

      openPaletteModal: function() {
        if (typeof document === 'undefined') return;
        var modalOverlay = document.getElementById(this.config.modalOverlayId);
        if (!modalOverlay && this.config.autoInjectModal) {
          modalOverlay = this.ensureModal();
        }
        var modalGrid = document.getElementById(this.config.modalGridId);
        if (!modalOverlay || !modalGrid) return;

        this.renderPaletteGrid();
        modalOverlay.style.cssText = 'display: flex !important; z-index: 999999;';
        if (document.body) {
          document.body.style.overflow = 'hidden';
        }
      },

      closePaletteModal: function() {
        if (typeof document === 'undefined') return;
        var modalOverlay = document.getElementById(this.config.modalOverlayId);
        if (!modalOverlay) return;
        modalOverlay.style.cssText = 'display: none !important;';
        if (document.body) {
          document.body.style.overflow = '';
        }
      },

      renderPaletteGrid: function() {
        if (typeof document === 'undefined') return;
        var modalGrid = document.getElementById(this.config.modalGridId);
        if (!modalGrid || !this.palettes) return;

        var self = this;
        modalGrid.innerHTML = '';

        for (var i = 0; i < this.palettes.length; i++) {
          (function(idx) {
            var pal = self.palettes[idx];
            var btn = document.createElement('button');
            btn.type = 'button';
            btn.className = 'export-btn palette-grid-item-btn';
            btn.setAttribute('data-palette-id', pal.id || '');
            btn.setAttribute('data-palette-index', String(idx));

            var colors = self.getResolvedColors(pal);
            var bg = colors.bg_color || '#faf6ee';
            var txt = colors.text_color || '#1c1c1e';
            var border = colors.border_color || '#1c1c1e';
            var shadow = colors.shadow_color || border;
            var circleColor = colors.accent_secondary || colors.accent_color || txt;

            btn.style.cssText = 'background: ' + bg + ' !important; color: ' + txt + ' !important; border: 2px solid ' + border + ' !important; box-shadow: 2px 2px 0px ' + shadow + ' !important; padding: 0.6rem 0.8rem; font-size: 0.85rem; font-weight: bold; cursor: pointer; text-align: left; display: flex; align-items: center; justify-content: space-between; font-family: monospace; border-radius: 3px;';

            if (idx === self.currentIndex) {
              btn.style.outline = '2px solid ' + txt;
              btn.classList.add('is-active');
            }

            btn.innerHTML = '<span style="display: flex; align-items: center; gap: 0.4rem; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;">' +
                            '<span style="color: ' + circleColor + '; font-size: 0.9rem;">●</span> ' +
                            '<span>' + (pal.name || pal.id) + '</span>' +
                            '</span>' +
                            '<span style="font-size: 0.75rem; opacity: 0.75;">[ #' + (idx + 1) + ' ]</span>';

            btn.addEventListener('click', function(e) {
              e.preventDefault();
              self.selectIndex(idx);
              self.closePaletteModal();
            });

            modalGrid.appendChild(btn);
          })(i);
        }
      },

      findPaletteIndexById: function(id) {
        if (!id || !this.palettes) return -1;
        for (var i = 0; i < this.palettes.length; i++) {
          if (this.palettes[i].id === id) return i;
        }
        return -1;
      },

      selectById: function(id) {
        var idx = this.findPaletteIndexById(id);
        if (idx >= 0) {
          this.selectIndex(idx);
          return true;
        }
        return false;
      },

      selectIndex: function(idx) {
        if (!this.palettes || this.palettes.length === 0) return;
        var safeIdx = (idx % this.palettes.length + this.palettes.length) % this.palettes.length;
        this.currentIndex = safeIdx;
        this.currentPalette = this.palettes[safeIdx];
        this.applyPalette(this.currentPalette);

        if (this.currentPalette && this.currentPalette.id) {
          this.setCookie(this.STORAGE_KEY, this.currentPalette.id, 365);
          if (this.channel) {
            try { this.channel.postMessage({ id: this.currentPalette.id, index: safeIdx }); } catch(e) {}
          }
        }
      },

      nextPalette: function() {
        if (!this.palettes || this.palettes.length === 0) return;
        this.selectIndex(this.currentIndex + 1);
      },

      prevPalette: function() {
        if (!this.palettes || this.palettes.length === 0) return;
        this.selectIndex(this.currentIndex - 1);
      },

      resetDefaultPalette: function() {
        this.selectIndex(0);
      },

      randomPalette: function() {
        if (!this.palettes || this.palettes.length === 0) return;
        if (this.palettes.length === 1) {
          this.selectIndex(0);
          return;
        }
        var randomIdx = this.currentIndex;
        do {
          randomIdx = Math.floor(Math.random() * this.palettes.length);
        } while (randomIdx === this.currentIndex);
        this.selectIndex(randomIdx);
      },

      syncFromStorage: function() {
        var savedId = this.getSavedPaletteId();
        if (savedId) {
          var idx = this.findPaletteIndexById(savedId);
          if (idx >= 0 && idx !== this.currentIndex) {
            this.selectIndex(idx);
          }
        }
      },

      initHead: function(palettes) {
        this.palettes = palettes || (typeof window !== 'undefined' && window.SITE_PALETTES) || [];
        var savedId = this.getSavedPaletteId();
        var idx = this.findPaletteIndexById(savedId);
        if (idx < 0) idx = 0;
        this.selectIndex(idx);
      },

      initDuotoneImages: function(scope) {
        if (typeof document === 'undefined') return;
        scope = scope || document;
        var self = this;

        // 1. Unwrap any legacy wrapper spans (.photo-filter-container) and remove legacy overlay elements
        var containers = scope.querySelectorAll('.photo-filter-container');
        for (var c = 0; c < containers.length; c++) {
          var cont = containers[c];
          var realImg = cont.querySelector('img:not(.photo-filter-overlay)');
          if (realImg && cont.parentNode) {
            cont.parentNode.insertBefore(realImg, cont);
          }
          cont.remove();
        }
        var legacyOverlays = scope.querySelectorAll('.photo-filter-overlay, .duotone-overlay-img');
        for (var k = 0; k < legacyOverlays.length; k++) {
          legacyOverlays[k].remove();
        }

        var svgContainer = document.getElementById('duotone-svg-container');
        if (!svgContainer && document.body) {
          svgContainer = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
          svgContainer.id = 'duotone-svg-container';
          svgContainer.setAttribute('aria-hidden', 'true');
          svgContainer.style.cssText = 'position: absolute; width: 0; height: 0; overflow: hidden; opacity: 0; pointer-events: none;';
          document.body.appendChild(svgContainer);
        }
        if (!svgContainer) return;

        if (!self._duotoneCounter) self._duotoneCounter = 0;

        // 2. Query all img tags
        var imgs = scope.querySelectorAll('img');
        for (var i = 0; i < imgs.length; i++) {
          var img = imgs[i];

          // 3. Check for explicit filter opt-out attribute filter="0" or data-filter="0"
          if (img.getAttribute('filter') === '0' || img.getAttribute('data-filter') === '0') {
            img.classList.remove('duotone-filtered');
            img.style.filter = 'none';
            img.style.webkitFilter = 'none';
            continue;
          }

          // 4. Check for opt-out container classes / attributes or Image Viewer Modal
          if (img.id === 'image-viewer-img' ||
              img.closest('#gui-image-modal, .image-viewer-window, .image-viewer-body, [data-monochrome="false"], [data-palette-filter="false"], .no-monochrome, .no-palette-filter, .is-pdf, .pdf-resume-container, .is-export')) {
            img.classList.remove('duotone-filtered');
            img.style.filter = 'none';
            img.style.webkitFilter = 'none';
            continue;
          }

          // 5. Skip icons, SVGs, header logo
          var src = (img.currentSrc || img.src || '').toLowerCase();
          if (img.closest('.terminal-logo, .terminal-header, #header-cube-app, .render-svg-icon, .skill-icon-svg, .article-link-brand-icon, .rss-link-btn, .accolade-link-btn') ||
              img.classList.contains('article-link-brand-icon') ||
              (src.indexOf('.svg') !== -1 && !img.closest('[data-palette-filter="true"]')) ||
              (src.indexOf('/icons/') !== -1 && !img.closest('[data-palette-filter="true"]'))) {
            continue;
          }

          // 6. Assign unique SVG filter for each img
          if (!img._duotoneFilterId) {
            self._duotoneCounter++;
            img._duotoneFilterId = 'duotone-filter-img-' + self._duotoneCounter;

            var filterElem = document.createElementNS('http://www.w3.org/2000/svg', 'filter');
            filterElem.setAttribute('id', img._duotoneFilterId);
            filterElem.setAttribute('color-interpolation-filters', 'sRGB');

            var matrixElem = document.createElementNS('http://www.w3.org/2000/svg', 'feColorMatrix');
            matrixElem.setAttribute('type', 'matrix');
            matrixElem.setAttribute('data-duotone-matrix', 'true');
            matrixElem._boundImg = img;
            matrixElem.setAttribute('values', self.getDuotoneMatrixValues(self._activePalette || self.currentPalette, 0));

            filterElem.appendChild(matrixElem);
            svgContainer.appendChild(filterElem);

            img._duotoneMatrixElem = matrixElem;
            img._duotoneProgress = 0; // 0 = duotone, 1 = full color
          }

          // Apply SVG filter directly to img element
          img.classList.add('duotone-filtered');
          img.style.filter = 'url(#' + img._duotoneFilterId + ')';
          img.style.webkitFilter = 'url(#' + img._duotoneFilterId + ')';

          // 7. Bind 2-second hover transition loop (JS requestAnimationFrame)
          if (!img._duotoneEventsBound) {
            img._duotoneEventsBound = true;

            var bindAnimation = function(targetImg) {
              var startAnim = function(targetProgress) {
                if (targetImg._duotoneAnimId) {
                  cancelAnimationFrame(targetImg._duotoneAnimId);
                  targetImg._duotoneAnimId = null;
                }

                var startProgress = typeof targetImg._duotoneProgress === 'number' ? targetImg._duotoneProgress : 0;
                var duration = 2000; // 2 seconds
                var startTime = null;

                function step(timestamp) {
                  if (!startTime) startTime = timestamp;
                  var elapsed = timestamp - startTime;
                  var p = Math.min(1, elapsed / duration);

                  // Smooth cubic ease-in-out curve
                  var easedP = p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2;

                  targetImg._duotoneProgress = startProgress + (targetProgress - startProgress) * easedP;

                  if (targetImg._duotoneMatrixElem) {
                    targetImg._duotoneMatrixElem.setAttribute('values', self.getDuotoneMatrixValues(self._activePalette || self.currentPalette, targetImg._duotoneProgress));
                  }

                  if (p < 1) {
                    targetImg._duotoneAnimId = requestAnimationFrame(step);
                  } else {
                    targetImg._duotoneProgress = targetProgress;
                    targetImg._duotoneAnimId = null;
                  }
                }

                targetImg._duotoneAnimId = requestAnimationFrame(step);
              };

              var hoverTarget = targetImg.closest('.photo-carousel-container, .photo-carousel-wrapper, .game-carousel-wrapper, .gallery-main-frame, .carousel-main-frame') || targetImg;

              hoverTarget.addEventListener('mouseenter', function() {
                startAnim(1.0);
              });

              hoverTarget.addEventListener('mouseleave', function() {
                startAnim(0.0);
              });
            };

            bindAnimation(img);
          }
        }
      },

      _bindModalEvents: function() {
        if (typeof document === 'undefined') return;
        var self = this;
        var closeBtn = document.getElementById(this.config.modalCloseId);
        var modalOverlay = document.getElementById(this.config.modalOverlayId);
        var randomBtn = document.getElementById(this.config.modalRandomId);

        if (randomBtn && !randomBtn._paletteBound) {
          randomBtn._paletteBound = true;
          randomBtn.addEventListener('click', function(e) {
            e.preventDefault();
            self.randomPalette();
            if (modalOverlay && modalOverlay.style.display !== 'none') {
              self.renderPaletteGrid();
            }
          });
        }
        if (closeBtn && !closeBtn._paletteBound) {
          closeBtn._paletteBound = true;
          closeBtn.addEventListener('click', function(e) {
            e.preventDefault();
            self.closePaletteModal();
          });
        }
        if (modalOverlay && !modalOverlay._paletteBound) {
          modalOverlay._paletteBound = true;
          modalOverlay.addEventListener('click', function(e) {
            if (e.target === modalOverlay) self.closePaletteModal();
          });
        }
      },

      initDom: function(options) {
        if (options) this.configure(options);
        if (this._domInitialized) return;
        this._domInitialized = true;
        var self = this;

        if (!this.currentPalette && (!this.palettes || this.palettes.length === 0)) {
          if (typeof window !== 'undefined' && window.SITE_PALETTES && window.SITE_PALETTES.length > 0) {
            this.initHead(window.SITE_PALETTES);
          }
        }

        if (this.currentPalette) {
          this.updateButtonLabel(this.currentPalette);
          this.updateDuotoneFilter(this.currentPalette);
        } else {
          this.updateDuotoneFilter(null);
        }

        this.initDuotoneImages();

        if (typeof window !== 'undefined' && 'MutationObserver' in window && typeof document !== 'undefined' && document.body) {
          var domObserver = new MutationObserver(function() {
            self.initDuotoneImages();
          });
          domObserver.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
        }

        try {
          if (typeof window !== 'undefined' && 'BroadcastChannel' in window && !this.channel) {
            this.channel = new BroadcastChannel(this.CHANNEL_NAME);
            this.channel.onmessage = function(e) {
              if (e && e.data) {
                if (typeof e.data.index === 'number' && e.data.index >= 0 && e.data.index < self.palettes.length) {
                  if (e.data.index !== self.currentIndex) {
                    self.selectIndex(e.data.index);
                  }
                } else if (e.data.id) {
                  var idx = self.findPaletteIndexById(e.data.id);
                  if (idx >= 0 && idx !== self.currentIndex) {
                    self.selectIndex(idx);
                  }
                }
              }
            };
          }
        } catch(e) {}

        if (typeof window !== 'undefined') {
          window.addEventListener('visibilitychange', function() {
            if (typeof document !== 'undefined' && !document.hidden) self.syncFromStorage();
          });
          window.addEventListener('focus', function() {
            self.syncFromStorage();
          });
        }

        this._bindModalEvents();

        if (typeof document !== 'undefined') {
          document.addEventListener('keydown', function(e) {
            var modalOverlay = document.getElementById(self.config.modalOverlayId);
            if (e.key === 'Escape' && modalOverlay && modalOverlay.style.display !== 'none') {
              self.closePaletteModal();
            }
          });

          var btn = document.getElementById(this.config.buttonId);
          var HoldClickCtrl = (typeof window !== 'undefined' && window.HoldClick) || (root && root.HoldClick);
          if (btn && HoldClickCtrl) {
            HoldClickCtrl.attach(btn, {
              holdDuration: this.config.holdDuration,
              spinnerDelay: this.config.spinnerDelay,
              onLeftClick: function() { self.nextPalette(); },
              onRightClick: function() { self.prevPalette(); },
              onLeftHold: function() { self.openPaletteModal(); },
              onRightHold: function() { self.resetDefaultPalette(); }
            });
          }
        }
      }
    };

    return PaletteEngine;
  }

  var singletonEngine = createEngineInstance();

  if (root) {
    root.PaletteEngine = singletonEngine;
  }
  if (typeof module !== 'undefined' && module.exports) {
    module.exports = singletonEngine;
  }
})(typeof window !== 'undefined' ? window : (typeof globalThis !== 'undefined' ? globalThis : this));
