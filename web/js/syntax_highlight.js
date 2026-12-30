// =============================================================================
// Citrine Web Studio — CodeMirror 6 Syntax Highlighting & 102-Palette Engine
// =============================================================================
// Provides:
//   1. Enhanced Crystal + Citrine PS2 DSL StreamLanguage (`citrineCrystalLang`):
//      - Full Crystal numeric literal type suffixes (`60.0_f32`, `0x10_u32`, `255_u8`)
//      - Distinct `@ivar` / `@@cvar` / `$global` vs `.method` property calls
//      - Crystal declaration macros (`property`, `getter`, `setter`, `record`, etc.)
//      - Citrine PS2 SDK & compile-time asset DSL builtins (`main_loop`, `draw_model`,
//        `disc_layout`, `export_overlay`, `bake_texture`, `add_model`, etc.)
//      - Proper `CamelCase` Type/Module vs `SCREAMING_CAPS` Constant classification
//   2. Multi-Format Editor Highlighting:
//      - Crystal (`.cr`), YAML (`.yml`/`.yaml`), JSON (`.json`),
//        Markdown (`.md`), and PlayStation 2 `SYSTEM.CNF` / config (`.cnf`/`.rc`)
//   3. Palette-Adaptive Contrast-Checked Syntax Theme (`syncSyntaxPalette`):
//      - Automatically adapts `--syn-*` CSS custom properties across all 102
//        SOL.VIN palettes (editorial `Warm Paper`, multi-hue `Monokai`/`GameStation2`,
//        and retro phosphor/LCD `Trash80`/`PlayToy`/`DigitalGuy`) with WCAG contrast
//        enforcement so every token stays legible on light and dark backgrounds.
// =============================================================================

import {
  HighlightStyle,
  StreamLanguage,
  tags,
  crystal,
  yaml,
} from '../vendor/codemirror.bundle.js';

const CRYSTAL_DECL_KEYWORDS = new Set([
  'getter', 'getter?', 'getter!',
  'property', 'property?', 'property!',
  'setter', 'record', 'delegate',
  'class_getter', 'class_getter?', 'class_getter!',
  'class_property', 'class_property?', 'class_property!',
  'class_setter',
  'annotation', 'forall',
  'typeof', 'sizeof', 'instance_sizeof', 'offsetof', 'pointerof',
  'uninitialized', 'asm', 'is_a?', 'responds_to?', 'as', 'as?', 'nil?',
]);

const CITRINE_DSL_BUILTINS = new Set([
  'puts', 'print', 'p', 'pp', 'sprintf', 'raise', 'spawn', 'loop', 'sleep', 'exit',
  'init_window', 'close_window', 'window_open?', 'window_should_close?', 'window_should_close',
  'set_target_fps', 'set_video_mode', 'get_fps', 'get_delta_time', 'get_frame_time',
  'get_screen_width', 'get_screen_height', 'screen_width', 'screen_height',
  'main_loop', 'begin_drawing', 'end_drawing', 'begin_mode_3d', 'end_mode_3d',
  'clear_background', 'draw_2d', 'draw_3d', 'draw_text', 'draw_text_ex', 'draw_fps',
  'draw_rectangle', 'draw_rectangle_rec', 'draw_rectangle_lines', 'draw_circle', 'draw_circle_lines', 'draw_line',
  'draw_triangle', 'draw_triangle_3d', 'draw_cube', 'draw_cube_wires', 'draw_grid',
  'draw_model', 'draw_model_ex', 'draw_mesh', 'draw_billboard', 'draw_texture', 'draw_texture_rec', 'draw_texture_pro',
  'load_model', 'unload_model', 'load_texture', 'unload_texture', 'load_sound', 'play_sound', 'stop_sound', 'unload_sound',
  'load_music_stream', 'play_music_stream', 'pause_music_stream', 'resume_music_stream', 'stop_music_stream', 'unload_music_stream',
  'button_down?', 'button_pressed?', 'button_released?', 'get_analog', 'set_rumble',
  'bake_texture', 'bake_font', 'bake_sound', 'bake_model', 'bake_mesh',
  'disc_layout', 'export_overlay',
  'add_model', 'add_model_dir', 'add_model_collection',
  'add_font', 'add_font_dir', 'add_track', 'add_album', 'add_video',
  'build_model_disc!', 'build_font_disc!', 'build_album_disc!', 'build_video_disc!',
]);

const ACRONYM_MODULE_TAGS = new Set([
  'GL', 'UI', 'IO', 'GC', 'FS', 'VU0', 'ISO', 'ELF', 'IOP', 'SPU', 'DMA', 'GIF',
  'VFS', 'USB', 'HDD', 'TCP', 'UDP', 'NET', 'RNG', 'FPS', 'UDF', 'CBF', 'CBM',
  'CBT', 'CVF', 'CAS', 'PAK', 'SFX',
]);

const CRYSTAL_NUM_SUFFIX_RE = /^_?(?:f32|f64|i8|i16|i32|i64|i128|u8|u16|u32|u64|u128)\b/;

// Enhanced Crystal + Citrine PS2 DSL mode wrapping `@codemirror/legacy-modes/mode/crystal`
const citrineCrystalParser = {
  name: 'crystal',
  startState() {
    return crystal.startState ? crystal.startState(2) : {};
  },
  copyState(st) {
    return crystal.copyState ? crystal.copyState(st) : Object.assign({}, st);
  },
  token(stream, st) {
    const tok = crystal.token(stream, st);
    if (!tok) return null;

    const cur = stream.current().trim();

    // 1. Consume Crystal typed numeric suffixes (`60.0_f32`, `0x10_u32`, `255_u8`) as part of `number`
    if (tok === 'number') {
      stream.match(CRYSTAL_NUM_SUFFIX_RE);
      return 'number';
    }

    // 2. Separate `@ivar` / `@@cvar` / `$global` (`variable-2`) from `.method_call` (`property`)
    if (tok === 'property') {
      const c0 = cur.charCodeAt(0);
      if (c0 === 64 || c0 === 36) {
        return 'variable-2';
      }
      return 'property';
    }

    // 3. Separate `SCREAMING_CAPS` constants (`qualifier` -> `tags.modifier`) from `CamelCase` Types (`tag`)
    if (tok === 'tag') {
      if (cur.length >= 2 && /^[A-Z][A-Z0-9_]+$/.test(cur) && !ACRONYM_MODULE_TAGS.has(cur) && (cur.length >= 3 || /[0-9_]/.test(cur))) {
        return 'qualifier';
      }
      return 'tag';
    }

    // 4. Promote Crystal macro declarations & Citrine PS2 DSL helpers
    if (tok === 'variable') {
      if (CRYSTAL_DECL_KEYWORDS.has(cur)) return 'keyword';
      if (CITRINE_DSL_BUILTINS.has(cur)) return 'builtin';
    }

    return tok;
  },
  indent: crystal.indent ? crystal.indent.bind(crystal) : undefined,
  languageData: {
    commentTokens: { line: '#' },
    closeBrackets: { brackets: ['(', '[', '{', "'", '"'] },
  },
};

// Lightweight JSON StreamLanguage
const jsonParser = {
  name: 'json',
  startState() {
    return { inString: false, escaped: false, afterBraceOrComma: true };
  },
  token(stream, st) {
    if (!st.inString && stream.eatSpace()) return null;

    if (st.inString) {
      while (!stream.eol()) {
        const ch = stream.next();
        if (st.escaped) {
          st.escaped = false;
        } else if (ch === '\\') {
          st.escaped = true;
        } else if (ch === '"') {
          st.inString = false;
          break;
        }
      }
      if (!st.inString) {
        const isKey = /^\s*:/.test(stream.string.slice(stream.pos));
        return isKey ? 'attribute' : 'string';
      }
      return 'string';
    }

    const ch = stream.peek();
    if (ch === '"') {
      stream.next();
      st.inString = true;
      st.escaped = false;
      return this.token(stream, st);
    }
    if (stream.match(/^-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/)) {
      return 'number';
    }
    if (stream.match(/^(?:true|false|null)\b/)) {
      return 'atom';
    }
    if (stream.match(/^[{}\[\]:,]/)) {
      return 'punctuation';
    }
    stream.next();
    return null;
  },
};

// Lightweight Markdown StreamLanguage (`README.md`, `docs/*.md`)
const markdownParser = {
  name: 'markdown',
  startState() {
    return { inFence: false };
  },
  token(stream, st) {
    if (stream.sol()) {
      if (stream.match(/^\s*```.*$/)) {
        st.inFence = !st.inFence;
        return 'meta';
      }
      if (st.inFence) {
        stream.skipToEnd();
        return 'string-2';
      }
      if (stream.match(/^\s*#{1,6}\s+.*$/)) {
        return 'header';
      }
      if (stream.match(/^\s*>\s?.*$/)) {
        return 'quote';
      }
      if (stream.match(/^\s*(?:[-*+]|\d+\.)\s+/)) {
        return 'keyword';
      }
      if (stream.match(/^\s*(?:---|\*\*\*|___)\s*$/)) {
        return 'meta';
      }
    }

    if (st.inFence) {
      stream.skipToEnd();
      return 'string-2';
    }

    if (stream.match(/^`[^`]+`/)) return 'string-2';
    if (stream.match(/^\*\*[^*]+\*\*/)) return 'strong';
    if (stream.match(/^\[[^\]]+\]\([^)]+\)/)) return 'link';
    if (stream.match(/^<!--[\s\S]*?-->/)) return 'comment';

    stream.next();
    while (!stream.eol() && !/[`*\[<]/.test(stream.peek())) {
      stream.next();
    }
    return null;
  },
};

// Lightweight PlayStation 2 `SYSTEM.CNF` / INI / `.rc` StreamLanguage
const cnfParser = {
  name: 'cnf',
  startState() {
    return { seenEq: false };
  },
  token(stream, st) {
    if (stream.sol()) st.seenEq = false;
    if (stream.eatSpace()) return null;

    if (stream.match(/^[#;].*$/)) return 'comment';
    if (stream.sol() && stream.match(/^\[[^\]]+\]/)) return 'header';

    if (!st.seenEq && stream.match(/^[A-Za-z_][A-Za-z0-9_.-]*(?=\s*=)/)) {
      return 'attribute';
    }
    if (stream.match(/^=/)) {
      st.seenEq = true;
      return 'operator';
    }
    if (stream.match(/^"(?:[^"\\]|\\.)*"/)) return 'string';
    if (stream.match(/^(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?)\b/)) return 'number';
    if (stream.match(/^(?:true|false|yes|no|NTSC|PAL)\b/i)) return 'atom';
    if (st.seenEq) {
      stream.skipToEnd();
      return 'string';
    }
    stream.next();
    return null;
  },
};

export const citrineCrystalLang = StreamLanguage.define(citrineCrystalParser);
export const citrineYamlLang = StreamLanguage.define(yaml);
export const citrineJsonLang = StreamLanguage.define(jsonParser);
export const citrineMarkdownLang = StreamLanguage.define(markdownParser);
export const citrineCnfLang = StreamLanguage.define(cnfParser);

export function getLanguageExtensionForPath(relPath) {
  const lower = String(relPath || '').toLowerCase();
  if (/\.ya?ml$/.test(lower)) return citrineYamlLang;
  if (/\.json$/.test(lower)) return citrineJsonLang;
  if (/\.md$/.test(lower)) return citrineMarkdownLang;
  if (/\.(?:cnf|rc|ini|cfg)$/.test(lower)) return citrineCnfLang;
  if (/\.cr$/.test(lower) || !lower.includes('.')) return citrineCrystalLang;
  return [];
}

// CodeMirror 6 HighlightStyle bound to dynamic `--syn-*` CSS custom properties
export const studioHighlightStyle = HighlightStyle.define([
  {
    tag: [tags.keyword, tags.controlKeyword, tags.definitionKeyword, tags.moduleKeyword, tags.operatorKeyword],
    color: 'var(--syn-keyword)',
    fontWeight: '700',
    class: 'cm-syn-keyword',
  },
  {
    tag: [tags.tagName, tags.typeName, tags.className, tags.namespace],
    color: 'var(--syn-type)',
    fontWeight: '600',
    class: 'cm-syn-type',
  },
  {
    tag: [tags.modifier, tags.constant(tags.variableName)],
    color: 'var(--syn-const)',
    fontWeight: '600',
    class: 'cm-syn-const',
  },
  {
    tag: [tags.definition(tags.variableName), tags.definition(tags.propertyName)],
    color: 'var(--syn-def)',
    fontWeight: '700',
    class: 'cm-syn-def',
  },
  {
    tag: [tags.propertyName, tags.function(tags.variableName), tags.function(tags.propertyName)],
    color: 'var(--syn-func)',
    class: 'cm-syn-func',
  },
  {
    tag: [tags.standard(tags.variableName)],
    color: 'var(--syn-builtin)',
    fontWeight: '600',
    class: 'cm-syn-builtin',
  },
  {
    tag: [tags.special(tags.variableName), tags.self],
    color: 'var(--syn-ivar)',
    class: 'cm-syn-ivar',
  },
  {
    tag: [tags.attributeName],
    color: 'var(--syn-attr)',
    fontWeight: '600',
    class: 'cm-syn-attr',
  },
  {
    tag: [tags.string, tags.docString, tags.character],
    color: 'var(--syn-string)',
    textDecoration: 'none',
    class: 'cm-syn-string',
  },
  {
    tag: [tags.special(tags.string), tags.regexp, tags.escape],
    color: 'var(--syn-regex)',
    textDecoration: 'none',
    class: 'cm-syn-regex',
  },
  {
    tag: [tags.number, tags.integer, tags.float],
    color: 'var(--syn-number)',
    class: 'cm-syn-number',
  },
  {
    tag: [tags.atom, tags.bool, tags.null],
    color: 'var(--syn-atom)',
    fontWeight: '600',
    class: 'cm-syn-atom',
  },
  {
    tag: [tags.meta, tags.annotation, tags.processingInstruction],
    color: 'var(--syn-macro)',
    fontWeight: '600',
    class: 'cm-syn-macro',
  },
  {
    tag: [tags.operator, tags.compareOperator, tags.logicOperator, tags.arithmeticOperator, tags.bitwiseOperator, tags.typeOperator],
    color: 'var(--syn-operator)',
    class: 'cm-syn-operator',
  },
  {
    tag: [tags.punctuation, tags.bracket, tags.paren, tags.brace, tags.squareBracket, tags.separator],
    color: 'var(--syn-punct)',
    class: 'cm-syn-punct',
  },
  {
    tag: [tags.heading, tags.heading1, tags.heading2, tags.heading3],
    color: 'var(--syn-keyword)',
    fontWeight: '700',
    class: 'cm-syn-heading',
  },
  {
    tag: [tags.strong],
    color: 'var(--syn-def)',
    fontWeight: '700',
  },
  {
    tag: [tags.link, tags.url],
    color: 'var(--syn-func)',
    textDecoration: 'underline',
  },
  {
    tag: [tags.quote],
    color: 'var(--syn-string)',
    fontStyle: 'italic',
  },
  {
    tag: [tags.comment, tags.lineComment, tags.blockComment, tags.docComment],
    color: 'var(--syn-comment)',
    fontStyle: 'italic',
    class: 'cm-syn-comment',
  },
]);

// -----------------------------------------------------------------------------
// Color Math & Contrast-Verified 102-Palette Syntax Color Derivation
// -----------------------------------------------------------------------------
const LIGHT_STUDIO_DEFAULTS = {
  keyword: '#b42318',  // Editorial crimson
  type: '#b54708',     // Warm burnt amber
  const: '#9a3412',    // Deep rust constant
  def: '#175cd3',      // Royal sapphire
  func: '#1d4ed8',     // Cobalt method
  builtin: '#7c3aed',  // Electric violet DSL builtin
  ivar: '#0e7090',     // Deep cyan @ivar
  attr: '#185abc',     // YAML/JSON key blue
  string: '#067647',   // Forest emerald string
  regex: '#0f766e',    // Teal regex/interpolation
  number: '#6941c6',   // Royal purple numeric literal
  atom: '#9333ea',     // Amethyst :symbol / Bool / nil
  macro: '#c11574',    // Magenta {{ macro }} / @[Annotation]
  operator: '#344054', // Crisp slate operator
  comment: '#667085',  // Muted slate italic comment
};

const DARK_STUDIO_DEFAULTS = {
  keyword: '#ff7b72',  // Coral rose
  type: '#ffa657',     // Warm amber gold
  const: '#f2cc60',    // Bright gold constant
  def: '#79c0ff',      // Crisp sky blue
  func: '#a5d6ff',     // Ice blue method
  builtin: '#d2a8ff',  // Lavender DSL builtin
  ivar: '#56d4dd',     // Bright cyan @ivar
  attr: '#79c0ff',     // YAML/JSON key blue
  string: '#7ee787',   // Mint emerald string
  regex: '#56d4dd',    // Aqua regex/interpolation
  number: '#d2a8ff',   // Soft violet numeric literal
  atom: '#e2c5ff',     // Pale amethyst :symbol / Bool / nil
  macro: '#f778ba',    // Hot pink {{ macro }} / @[Annotation]
  operator: '#c9d1d9', // Crisp silver operator
  comment: '#8b949e',  // Muted steel italic comment
};

export function parseCssColorRgb(raw) {
  if (!raw || typeof raw !== 'string') return null;
  const s = raw.trim();
  if (s.startsWith('#')) {
    const hex = s.slice(1);
    if (hex.length === 3) {
      return {
        r: parseInt(hex[0] + hex[0], 16),
        g: parseInt(hex[1] + hex[1], 16),
        b: parseInt(hex[2] + hex[2], 16),
      };
    }
    if (hex.length >= 6) {
      return {
        r: parseInt(hex.slice(0, 2), 16),
        g: parseInt(hex.slice(2, 4), 16),
        b: parseInt(hex.slice(4, 6), 16),
      };
    }
  }
  const m = s.match(/^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)/i);
  if (m) {
    return {
      r: Math.min(255, parseInt(m[1], 10)),
      g: Math.min(255, parseInt(m[2], 10)),
      b: Math.min(255, parseInt(m[3], 10)),
    };
  }
  return null;
}

function rgbToHex({ r, g, b }) {
  const clamp = (v) => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, '0');
  return `#${clamp(r)}${clamp(g)}${clamp(b)}`;
}

function rgbToHsl({ r, g, b }) {
  const rn = r / 255;
  const gn = g / 255;
  const bn = b / 255;
  const max = Math.max(rn, gn, bn);
  const min = Math.min(rn, gn, bn);
  const l = (max + min) * 0.5;
  if (max === min) return { h: 0, s: 0, l };
  const d = max - min;
  const s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
  let h = 0;
  if (max === rn) h = (gn - bn) / d + (gn < bn ? 6 : 0);
  else if (max === gn) h = (bn - rn) / d + 2;
  else h = (rn - gn) / d + 4;
  return { h: h * 60, s, l };
}

function hslToRgb({ h, s, l }) {
  const hn = (((h % 360) + 360) % 360) / 360;
  const sn = Math.max(0, Math.min(1, s));
  const ln = Math.max(0, Math.min(1, l));
  if (sn === 0) {
    const v = Math.round(ln * 255);
    return { r: v, g: v, b: v };
  }
  const hue2rgb = (p, q, t) => {
    let tt = t;
    if (tt < 0) tt += 1;
    if (tt > 1) tt -= 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 1 / 2) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  };
  const q = ln < 0.5 ? ln * (1 + sn) : ln + sn - ln * sn;
  const p = 2 * ln - q;
  return {
    r: Math.round(hue2rgb(p, q, hn + 1 / 3) * 255),
    g: Math.round(hue2rgb(p, q, hn) * 255),
    b: Math.round(hue2rgb(p, q, hn - 1 / 3) * 255),
  };
}

export function relativeLuminance({ r, g, b }) {
  const lin = (c) => {
    const s = c / 255;
    return s <= 0.03928 ? s / 12.92 : Math.pow((s + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
}

export function contrastRatio(rgbA, rgbB) {
  const l1 = relativeLuminance(rgbA);
  const l2 = relativeLuminance(rgbB);
  const hi = Math.max(l1, l2);
  const lo = Math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

function ensureContrastHex(hexOrRgb, bgRgb, isDark, minRatio = 4.3) {
  const startRgb = typeof hexOrRgb === 'string' ? parseCssColorRgb(hexOrRgb) : hexOrRgb;
  if (!startRgb) return isDark ? '#e6edf3' : '#1c1c1e';
  if (contrastRatio(startRgb, bgRgb) >= minRatio) return rgbToHex(startRgb);

  const hsl = rgbToHsl(startRgb);
  let curL = hsl.l;
  let bestRgb = startRgb;
  let bestRatio = contrastRatio(startRgb, bgRgb);

  for (let step = 0; step < 28; step++) {
    curL = isDark ? Math.min(0.96, curL + 0.03) : Math.max(0.06, curL - 0.03);
    const cand = hslToRgb({ h: hsl.h, s: hsl.s, l: curL });
    const ratio = contrastRatio(cand, bgRgb);
    if (ratio > bestRatio) {
      bestRatio = ratio;
      bestRgb = cand;
    }
    if (ratio >= minRatio) {
      return rgbToHex(cand);
    }
  }
  return rgbToHex(bestRgb);
}

function hueDistance(h1, h2) {
  const d = Math.abs(h1 - h2) % 360;
  return d > 180 ? 360 - d : d;
}

function colorDistanceSq(a, b) {
  const dr = a.r - b.r;
  const dg = a.g - b.g;
  const db = a.b - b.b;
  return dr * dr + dg * dg + db * db;
}

export function computeSyntaxScheme(palette, resolvedColors = {}, mode = 'auto') {
  const bgRgb =
    parseCssColorRgb(resolvedColors.bg_window || resolvedColors.bgWindow || resolvedColors.bg_color || resolvedColors.bgColor) ||
    { r: 250, g: 246, b: 238 };
  const fgRgb =
    parseCssColorRgb(resolvedColors.text_color || resolvedColors.textColor) ||
    { r: 28, g: 28, b: 30 };
  const dimRgb =
    parseCssColorRgb(resolvedColors.text_dim || resolvedColors.textDim) ||
    { r: 102, g: 112, b: 133 };

  const bgLum = relativeLuminance(bgRgb);
  const isDark = bgLum < 0.36;
  const fgHex = ensureContrastHex(fgRgb, bgRgb, isDark, 4.5);
  const commentHex = ensureContrastHex(dimRgb, bgRgb, isDark, 3.1);

  if (mode === 'off') {
    return {
      paletteKind: 'off',
      isDark,
      vars: {
        '--syn-keyword': fgHex,
        '--syn-type': fgHex,
        '--syn-const': fgHex,
        '--syn-def': fgHex,
        '--syn-func': fgHex,
        '--syn-builtin': fgHex,
        '--syn-ivar': fgHex,
        '--syn-attr': fgHex,
        '--syn-string': fgHex,
        '--syn-regex': fgHex,
        '--syn-number': fgHex,
        '--syn-atom': fgHex,
        '--syn-macro': fgHex,
        '--syn-operator': fgHex,
        '--syn-punct': fgHex,
        '--syn-comment': commentHex,
      },
    };
  }

  const baseDefaults = isDark ? DARK_STUDIO_DEFAULTS : LIGHT_STUDIO_DEFAULTS;
  const buildFromBase = (kind) => ({
    paletteKind: kind,
    isDark,
    vars: {
      '--syn-keyword': ensureContrastHex(baseDefaults.keyword, bgRgb, isDark, 4.3),
      '--syn-type': ensureContrastHex(baseDefaults.type, bgRgb, isDark, 4.2),
      '--syn-const': ensureContrastHex(baseDefaults.const, bgRgb, isDark, 4.2),
      '--syn-def': ensureContrastHex(baseDefaults.def, bgRgb, isDark, 4.3),
      '--syn-func': ensureContrastHex(baseDefaults.func, bgRgb, isDark, 4.2),
      '--syn-builtin': ensureContrastHex(baseDefaults.builtin, bgRgb, isDark, 4.2),
      '--syn-ivar': ensureContrastHex(baseDefaults.ivar, bgRgb, isDark, 4.2),
      '--syn-attr': ensureContrastHex(baseDefaults.attr, bgRgb, isDark, 4.2),
      '--syn-string': ensureContrastHex(baseDefaults.string, bgRgb, isDark, 4.2),
      '--syn-regex': ensureContrastHex(baseDefaults.regex, bgRgb, isDark, 4.2),
      '--syn-number': ensureContrastHex(baseDefaults.number, bgRgb, isDark, 4.2),
      '--syn-atom': ensureContrastHex(baseDefaults.atom, bgRgb, isDark, 4.2),
      '--syn-macro': ensureContrastHex(baseDefaults.macro, bgRgb, isDark, 4.2),
      '--syn-operator': ensureContrastHex(baseDefaults.operator, bgRgb, isDark, 3.8),
      '--syn-punct': fgHex,
      '--syn-comment': ensureContrastHex(
        colorDistanceSq(dimRgb, fgRgb) < 900 ? baseDefaults.comment : dimRgb,
        bgRgb,
        isDark,
        3.2
      ),
    },
  });

  if (mode === 'vivid') {
    return buildFromBase('vivid');
  }

  // Gather candidate chroma colors from the active SOL.VIN palette
  const rawPool = [];
  const orderedKeys = [
    'border_active', 'accent_color', 'link_color',
    'accent_secondary', 'accent_tertiary', 'accent_quaternary',
    'cube_hover', 'border_color',
  ];
  for (const k of orderedKeys) {
    const v = resolvedColors[k];
    const rgb = parseCssColorRgb(v);
    if (rgb) rawPool.push(rgb);
  }
  const pCols = (palette && palette.palette_colors) || {};
  for (const k of Object.keys(pCols)) {
    const v = typeof pCols[k] === 'object' && pCols[k] ? pCols[k].value : pCols[k];
    const rgb = parseCssColorRgb(v);
    if (rgb) rawPool.push(rgb);
  }

  // Analyze chroma & distinct hue clusters in the palette
  const chromatic = [];
  const hueClusters = [];
  let maxSat = 0;

  for (const rgb of rawPool) {
    if (colorDistanceSq(rgb, bgRgb) < 1200) continue;
    const hsl = rgbToHsl(rgb);
    if (hsl.s > maxSat) maxSat = hsl.s;
    if (hsl.s >= 0.22 && hsl.l > 0.06 && hsl.l < 0.96) {
      chromatic.push({ rgb, hsl });
      if (!hueClusters.some((ch) => hueDistance(ch, hsl.h) < 28)) {
        hueClusters.push(hsl.h);
      }
    }
  }

  // Case 1: Neutral / Editorial palettes (e.g. `Warm Paper`, `Monochrome`, `Inversion`)
  // Use our crisp editorial light/dark studio semantic hues so code bursts with clarity!
  if (maxSat < 0.22 || chromatic.length === 0) {
    return buildFromBase(isDark ? 'editorial-dark' : 'editorial-light');
  }

  // Case 2: Authentic Single-Hue Retro Hardware CRT / LCD palettes
  // (e.g. `Trash80` / `Nuke` green CRT, `DigitalGuy` Virtual Boy red, `PlayToy` Game Boy LCD, `Aperture` amber CRT)
  const fgHsl = rgbToHsl(fgRgb);
  const bgHsl = rgbToHsl(bgRgb);
  if (hueClusters.length === 1 && (fgHsl.s >= 0.35 || bgHsl.s >= 0.35)) {
    const domH = hueClusters[0];
    const domS = Math.max(0.45, Math.min(0.95, Math.max(fgHsl.s, bgHsl.s)));
    const mk = (dh, sMul, lTarget, minC = 4.1) =>
      ensureContrastHex(
        hslToRgb({ h: domH + dh, s: Math.min(1, domS * sMul), l: lTarget }),
        bgRgb,
        isDark,
        minC
      );

    return {
      paletteKind: 'retro-phosphor',
      isDark,
      vars: {
        '--syn-keyword': mk(0, 1.0, isDark ? 0.74 : 0.20, 4.5),
        '--syn-type': mk(16, 0.92, isDark ? 0.68 : 0.25, 4.2),
        '--syn-const': mk(-14, 0.95, isDark ? 0.72 : 0.24, 4.2),
        '--syn-def': mk(8, 1.0, isDark ? 0.80 : 0.18, 4.6),
        '--syn-func': mk(18, 0.88, isDark ? 0.70 : 0.24, 4.2),
        '--syn-builtin': mk(-18, 0.92, isDark ? 0.72 : 0.22, 4.2),
        '--syn-ivar': mk(24, 0.82, isDark ? 0.66 : 0.27, 4.1),
        '--syn-attr': mk(10, 0.90, isDark ? 0.72 : 0.23, 4.2),
        '--syn-string': mk(-22, 0.85, isDark ? 0.66 : 0.26, 4.1),
        '--syn-regex': mk(-26, 0.88, isDark ? 0.68 : 0.25, 4.1),
        '--syn-number': mk(26, 0.95, isDark ? 0.74 : 0.22, 4.2),
        '--syn-atom': mk(22, 0.92, isDark ? 0.72 : 0.23, 4.2),
        '--syn-macro': mk(-16, 1.0, isDark ? 0.76 : 0.20, 4.3),
        '--syn-operator': fgHex,
        '--syn-punct': fgHex,
        '--syn-comment': ensureContrastHex(dimRgb, bgRgb, isDark, 3.0),
      },
    };
  }

  // Case 3: Multi-Hue SOL.VIN Palettes (`Monokai`, `GameStation`, `GameStation2`, `FOS`, `A64`, `Candy`, `M64`, etc.)
  // Pick distinct contrast-enforced colors from the palette first, then supplement from Studio defaults!
  const pickedHexes = [];
  const pickedRgbs = [];

  for (const item of chromatic) {
    const adjHex = ensureContrastHex(item.rgb, bgRgb, isDark, 4.25);
    const adjRgb = parseCssColorRgb(adjHex);
    if (!adjRgb) continue;
    if (colorDistanceSq(adjRgb, fgRgb) < 550) continue;
    if (pickedRgbs.some((pr) => colorDistanceSq(pr, adjRgb) < 1600)) continue;
    pickedHexes.push(adjHex);
    pickedRgbs.push(adjRgb);
  }

  const slotFallbackOrder = [
    baseDefaults.keyword,
    baseDefaults.def,
    baseDefaults.string,
    baseDefaults.type,
    baseDefaults.number,
    baseDefaults.ivar,
    baseDefaults.macro,
    baseDefaults.builtin,
  ];
  for (const fbHex of slotFallbackOrder) {
    if (pickedHexes.length >= 8) break;
    const adjHex = ensureContrastHex(fbHex, bgRgb, isDark, 4.25);
    const adjRgb = parseCssColorRgb(adjHex);
    if (adjRgb && !pickedRgbs.some((pr) => colorDistanceSq(pr, adjRgb) < 1400)) {
      pickedHexes.push(adjHex);
      pickedRgbs.push(adjRgb);
    }
  }
  while (pickedHexes.length < 8) {
    pickedHexes.push(fgHex);
  }

  const cKeyword = pickedHexes[0];
  const cDef = pickedHexes[1];
  const cString = pickedHexes[2];
  const cType = pickedHexes[3];
  const cNumber = pickedHexes[4];
  const cIvar = pickedHexes[5];
  const cMacro = pickedHexes[6];
  const cBuiltin = pickedHexes[7];

  return {
    paletteKind: 'palette-multi',
    isDark,
    vars: {
      '--syn-keyword': cKeyword,
      '--syn-type': cType,
      '--syn-const': cType,
      '--syn-def': cDef,
      '--syn-func': cDef,
      '--syn-builtin': cBuiltin,
      '--syn-ivar': cIvar,
      '--syn-attr': cDef,
      '--syn-string': cString,
      '--syn-regex': cIvar,
      '--syn-number': cNumber,
      '--syn-atom': cNumber,
      '--syn-macro': cMacro,
      '--syn-operator': fgHex,
      '--syn-punct': fgHex,
      '--syn-comment': ensureContrastHex(
        colorDistanceSq(dimRgb, fgRgb) < 900 ? baseDefaults.comment : dimRgb,
        bgRgb,
        isDark,
        3.2
      ),
    },
  };
}

let lastActiveSyntaxScheme = null;

export function syncSyntaxPalette(palette, resolvedColors = {}, mode = 'auto') {
  const scheme = computeSyntaxScheme(palette, resolvedColors, mode);
  lastActiveSyntaxScheme = scheme;
  if (typeof document !== 'undefined' && document.documentElement) {
    const rootStyle = document.documentElement.style;
    for (const [k, v] of Object.entries(scheme.vars)) {
      rootStyle.setProperty(k, v);
    }
    document.documentElement.setAttribute('data-syntax-kind', scheme.paletteKind);
  }
  return scheme;
}

export function getActiveSyntaxScheme() {
  return lastActiveSyntaxScheme;
}
