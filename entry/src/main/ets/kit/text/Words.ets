import { FontCover } from '../../gen/FontCover';
import { Metrics } from '../../gen/Metrics';
import { Tok } from '../../gen/Tok';
import { Case } from '../Fonts';
import { Grapheme } from './Grapheme';
import { Bidi, DIRECTION_DEFAULT_LEFT_TO_RIGHT, DIRECTION_LEFT_TO_RIGHT, DIRECTION_RIGHT_TO_LEFT } from './Bidi';
import { GlyphRun, charCount, codePointsOf } from './GlyphRun';
import { Lang } from './Lang';

/** One laid-out fragment of a word, positioned relative to the word's origin. */
export class WordRun {
  /** Index into the string this fragment covers. */
  readonly start: number;
  readonly end: number;
  /** Font file the fragment is drawn with. */
  readonly file: number;
  readonly size: number;
  readonly track: number;
  /** Pen x of the fragment within the word, and the correction applied on top. */
  readonly x: number;
  readonly dx: number;
  /** Baseline shift, used to raise Han to its optical centre. */
  readonly dy: number;
  readonly rtl: boolean;
  /**
   * True when the fragment must be laid out with content-based direction
   * rather than an explicit one, as `TextDirection.ContentOrLtr` does in
   * Words.kt. The word then has a single fragment covering the whole string,
   * so the draw layer resolves bidi itself instead of trusting `rtl`.
   */
  readonly own: boolean;

  constructor(start: number, end: number, file: number, size: number, track: number,
    x: number, dx: number, dy: number, rtl: boolean, own: boolean) {
    this.start = start;
    this.end = end;
    this.file = file;
    this.size = size;
    this.track = track;
    this.x = x;
    this.dx = dx;
    this.dy = dy;
    this.rtl = rtl;
    this.own = own;
  }
}

/** A shaped word: its fragments, total width and ink box. */
export class Word {
  readonly text: string;
  readonly runs: WordRun[];
  readonly width: number;
  readonly inkLeft: number;
  readonly inkRight: number;
  readonly inkTop: number;
  readonly inkBottom: number;

  constructor(text: string, runs: WordRun[], width: number,
    inkLeft: number, inkRight: number, inkTop: number, inkBottom: number) {
    this.text = text;
    this.runs = runs;
    this.width = width;
    this.inkLeft = inkLeft;
    this.inkRight = inkRight;
    this.inkTop = inkTop;
    this.inkBottom = inkBottom;
  }

  get inked(): boolean {
    return this.inkRight > this.inkLeft && this.inkBottom > this.inkTop;
  }

  static readonly none: Word = new Word('', [], 0, 0, 0, 0, 0);
}

/**
 * Which face a fragment draws with, as `Cjk` in Words.kt.
 *
 * Plain constants rather than an enum: the differential tests run these files
 * through Node's strip-only TypeScript support, which does not lower enums.
 */
const CJK_NONE = 0;
const CJK_HAN = 1;
const CJK_NOTO = 2;
const CJK_KOREAN = 3;
const CJK_BLANK = 4;
type Cjk = number;

/** One fragment before layout: a range, whether the styled face covers it, its direction and face. */
class Piece {
  start: number;
  end: number;
  covered: boolean;
  rtl: boolean;
  cjk: Cjk;

  constructor(start: number, end: number, covered: boolean, rtl: boolean, cjk: Cjk = CJK_NONE) {
    this.start = start;
    this.end = end;
    this.covered = covered;
    this.rtl = rtl;
    this.cjk = cjk;
  }

  get han(): boolean {
    return this.cjk === CJK_HAN;
  }

  get blank(): boolean {
    return this.cjk === CJK_BLANK;
  }
}

const ALM = 0x061C;
const CGJ = 0x034F;
const BOM = 0xFEFF;
const ZWSP = 0x200B;
const RLM = 0x200F;
const LRE = 0x202A;
const RLO = 0x202E;
const WJ = 0x2060;
const INVISIBLE_PLUS = 0x2064;
const LRI = 0x2066;
const PDI = 0x2069;
const VS1 = 0xFE00;
const VS16 = 0xFE0F;
const VS17 = 0xE0100;
const VS256 = 0xE01EF;

const HAN_A = 0x3400;
const HAN_A_END = 0x4DBF;
const HAN = 0x4E00;
const CJK_UNIFIED_END = 0x9FFF;
const CJK_COMPAT = 0xF900;
const CJK_COMPAT_END = 0xFAFF;
const CJK_PLANE2 = 0x20000;
const HAN_B_END = 0x3134F;
const HAN_SUP = 0x2F800;
const HAN_SUP_END = 0x2FA1F;
const ITERATION = 0x3005;
const ITERATION_END = 0x3007;
const HANGZHOU = 0x3021;
const HANGZHOU_END = 0x3029;
const VERTICAL_ITERATION = 0x303B;

const HALF = 2;

/** Words.kt's bidiIgnorable: characters that take no visual space of their own. */
export function bidiIgnorable(cp: number): boolean {
  return cp === ALM || cp === CGJ || cp === BOM || (cp >= ZWSP && cp <= RLM) ||
    (cp >= LRE && cp <= RLO) || (cp >= WJ && cp <= INVISIBLE_PLUS) ||
    (cp >= LRI && cp <= PDI) || (cp >= VS1 && cp <= VS16) || (cp >= VS17 && cp <= VS256);
}

/** Words.kt's hanCp, from SaverChars.kt. */
export function hanCp(c: number): boolean {
  return (c >= HAN_A && c <= HAN_A_END) || (c >= HAN && c <= CJK_UNIFIED_END) ||
    (c >= CJK_COMPAT && c <= CJK_COMPAT_END) || (c >= CJK_PLANE2 && c <= HAN_B_END) ||
    (c >= HAN_SUP && c <= HAN_SUP_END) || (c >= ITERATION && c <= ITERATION_END) ||
    (c >= HANGZHOU && c <= HANGZHOU_END) || c === VERTICAL_ITERATION;
}

/** Control, line and paragraph separators, as `blankCp` in Words.kt. */
function blankCp(cp: number): boolean {
  return cp <= 0x1F || cp === 0x2028 || cp === 0x2029;
}

/** Applies the role's case, as `cased` in Text.kt. */
export function cased(text: string, c: Case): string {
  switch (c) {
    case Case.Lower: {
      let out = '';
      for (let i = 0; i < text.length; i++) {
        const ch = text.charAt(i);
        out += ch >= 'A' && ch <= 'Z' ? ch.toLowerCase() : ch;
      }
      return out;
    }
    case Case.Upper: {
      let out = '';
      for (let i = 0; i < text.length; i++) {
        const ch = text.charAt(i);
        out += ch >= 'a' && ch <= 'z' ? ch.toUpperCase() : ch;
      }
      return out;
    }
    default:
      return text;
  }
}

/** The grapheme cluster boundaries of `t`, as offsets. */
function clusters(t: string): number[] {
  return new Grapheme(t).all();
}

/** Words.kt's `tracked`: how many code points in [start, end) are not bidi-ignorable. */
function tracked(t: string, start: number, end: number): number {
  let n = 0;
  let i = start;
  while (i < end) {
    const cp = cpAt(t, i);
    if (!bidiIgnorable(cp)) {
      n++;
    }
    i += charCount(t, i);
  }
  return n;
}

function cpAt(t: string, i: number): number {
  const cp = t.codePointAt(i);
  return cp === undefined ? 0 : cp;
}

/** Words.kt's `cjkOf`. */
function cjkOf(cp: number, hanOn: boolean): Cjk {
  if (blankCp(cp) || bidiIgnorable(cp)) {
    return CJK_BLANK;
  }
  switch (FontCover.face(cp)) {
    case FontCover.NOTO:
      return hanOn && hanCp(cp) ? CJK_HAN : CJK_NOTO;
    case FontCover.NANUM:
      return CJK_KOREAN;
    default:
      return CJK_NONE;
  }
}

/** Words.kt's `cjkIn`: does the string need per-cluster face splitting? */
function cjkIn(t: string): boolean {
  let i = 0;
  while (i < t.length) {
    const cp = cpAt(t, i);
    const f = FontCover.face(cp);
    if (f === FontCover.NOTO || f === FontCover.NANUM || blankCp(cp)) {
      return true;
    }
    i += charCount(t, i);
  }
  return false;
}

/**
 * Words.kt's `cjkSplit`: split each piece at grapheme boundaries and regroup
 * consecutive clusters that share a face, keeping Han clusters separate so each
 * can be rounded onto a pixel boundary.
 */
function cjkSplit(t: string, pieces: Piece[], hanOn: boolean): Piece[] {
  const out: Piece[] = [];
  for (const r of pieces) {
    const b = clusters(t.substring(r.start, r.end));
    for (let k = 0; k + 1 < b.length; k++) {
      const at = b[k];
      const next = b[k + 1];
      const kind = cjkOf(cpAt(t, r.start + at), hanOn);
      const last = out.length > 0 ? out[out.length - 1] : null;
      if (last !== null && last.cjk === kind && kind !== CJK_HAN) {
        last.end = r.start + next;
      } else {
        out.push(new Piece(r.start + at, r.start + next, r.covered, r.rtl, kind));
      }
    }
  }
  return out;
}

/**
 * Words.kt's `visual`: order the pieces left to right.
 *
 * A string needing no bidi work keeps its pieces in logical order. Otherwise
 * each piece is cut at bidi level changes and the pieces are reordered visually.
 */
function visual(t: string, runs: Piece[], base: number): Piece[] {
  if (base !== DIRECTION_RIGHT_TO_LEFT && !Bidi.requiresBidi(t)) {
    return runs.map((r) => new Piece(r.start, r.end, r.covered, false));
  }
  const bidi = new Bidi(t, base);
  const pieces: Piece[] = [];
  const levels: number[] = [];
  for (const r of runs) {
    let i = r.start;
    while (i < r.end) {
      const level = bidi.getLevelAt(i);
      let j = i + 1;
      while (j < r.end && bidi.getLevelAt(j) === level) {
        j++;
      }
      pieces.push(new Piece(i, j, r.covered, (level & 1) === 1));
      levels.push(level);
      i = j;
    }
  }
  const order = Bidi.reorderVisually(levels, 0, pieces.length);
  return order.map((k) => pieces[k]);
}

/** Words.kt's `whole`: the string as a single covered piece, ordered visually. */
function whole(t: string, base: number): Piece[] {
  return visual(t, [new Piece(0, t.length, true, false)], base);
}

/** Words.kt's `blankAdvance`: control characters get their font's advance, no kerning. */
function blankAdvance(t: string, r: Piece, size: number, track: number): number {
  let w = 0;
  let i = r.start;
  while (i < r.end) {
    const cp = cpAt(t, i);
    if (!bidiIgnorable(cp) && FontCover.face(cp) !== FontCover.NONE) {
      w += FontCover.controlEm(cp) * size + track;
    }
    i += charCount(t, i);
  }
  return w;
}

/** Words.kt's `hanRise`. */
function hanRise(p: GlyphRun): number {
  return Tok.fontHanRise * p.size;
}

/**
 * The faces a word draws with, as `Paints` in Words.kt.
 *
 * `regular` is the Normal-weight face, used for runs the styled face does not
 * cover. The CJK faces are derived lazily because most words never touch them.
 */
export class Paints {
  readonly paint: GlyphRun;
  readonly regular: GlyphRun;
  private cjkRun: GlyphRun | null = null;
  private hanRun: GlyphRun | null = null;
  private hangulRun: GlyphRun | null = null;

  constructor(paint: GlyphRun, regular: GlyphRun) {
    this.paint = paint;
    this.regular = regular;
  }

  get cjk(): GlyphRun {
    if (this.cjkRun === null) {
      this.cjkRun = new GlyphRun(FontCover.FILE_NOTOSANSHANS_DEMILIGHT, this.paint.size, this.paint.track);
    }
    return this.cjkRun;
  }

  get han(): GlyphRun {
    if (this.hanRun === null) {
      this.hanRun = this.cjk.resized(this.cjk.size * Tok.fontHanEm);
    }
    return this.hanRun;
  }

  get hangul(): GlyphRun {
    if (this.hangulRun === null) {
      this.hangulRun = new GlyphRun(FontCover.FILE_NANUMGOTHIC_BOLD, this.paint.size, this.paint.track);
    }
    return this.hangulRun;
  }

  /** The face a piece draws with, as `paintFor`. */
  paintFor(r: Piece): GlyphRun {
    switch (r.cjk) {
      case CJK_HAN:
        return this.han;
      case CJK_NOTO:
        return this.cjk;
      case CJK_KOREAN:
        return this.hangul;
      default:
        return r.covered ? this.paint : this.regular;
    }
  }

  /** The same face with letterSpacing cleared, as `flatFor`. */
  flatFor(r: Piece): GlyphRun {
    switch (r.cjk) {
      case CJK_HAN:
        return this.han.flat();
      case CJK_NOTO:
        return this.cjk.flat();
      case CJK_KOREAN:
        return this.hangul.flat();
      default:
        return (r.covered ? this.paint : this.regular).flat();
    }
  }
}

/**
 * Words.kt's `reportedTracks`: how many letterSpacing gaps the platform
 * actually applied to a part, which can be fewer than the cluster count when
 * the face has no spacing at its ends.
 */
function reportedTracks(p: GlyphRun, flat: GlyphRun, track: number, t: string, rtl: boolean): number {
  if (track === 0) {
    return 0;
  }
  const a = p.advance(t, 0, t.length, rtl);
  const b = flat.advance(t, 0, t.length, rtl);
  return Math.round((a - b) / track);
}

/**
 * Words.kt's `spacedAtEnds`: whether the face adds letterSpacing after the last
 * cluster too. Probed with a single "x", exactly as the original does.
 */
const spacedEdges = new Map<number, boolean>();

function spacedAtEnds(p: GlyphRun): boolean {
  const hit = spacedEdges.get(p.file);
  if (hit !== undefined) {
    return hit;
  }
  const probe = new GlyphRun(p.file, p.size, 1);
  const flat = p.flat();
  const on = Math.abs(probe.measure('x') - flat.measure('x')) >= probe.size / HALF;
  spacedEdges.set(p.file, on);
  return on;
}

/** Words.kt's `shiftOf`: how far letterSpacing pushes a cluster's ink. */
const shifts = new Map<string, number>();

function shiftOf(p: GlyphRun, c: string): number {
  if (p.track === 0) {
    return 0;
  }
  const key = `${p.file}|${p.size}|${p.track}|${c}`;
  const hit = shifts.get(key);
  if (hit !== undefined) {
    return hit;
  }
  const a = p.inkOf(c, 0, c.length, false);
  const b = p.flat().inkOf(c, 0, c.length, false);
  const v = a === null || b === null ? 0 : a[0] - b[0];
  shifts.set(key, v);
  return v;
}

/** The first inked cluster walking the piece in its own direction, as `inked`. */
class Lead {
  readonly c: string;
  readonly before: number;

  constructor(c: string, before: number) {
    this.c = c;
    this.before = before;
  }
}

function inked(p: GlyphRun, t: string, start: number, end: number, backward: boolean, before: number): Lead | null {
  let i = backward ? end : start;
  let n = before;
  while (backward ? i > start : i < end) {
    const size = backward ? charCountBefore(t, i) : charCount(t, i);
    const at = backward ? i - size : i;
    const c = t.substring(at, at + size);
    if (p.inkOf(c, 0, c.length, false) !== null) {
      return new Lead(c, n);
    }
    const cp = cpAt(t, at);
    if (!bidiIgnorable(cp)) {
      n++;
    }
    i = backward ? at : at + size;
  }
  return null;
}

function charCountBefore(t: string, i: number): number {
  if (i >= 2) {
    const lo = t.charCodeAt(i - 1);
    if (lo >= 0xDC00 && lo <= 0xDFFF) {
      const hi = t.charCodeAt(i - 2);
      if (hi >= 0xD800 && hi <= 0xDBFF) {
        return 2;
      }
    }
  }
  return 1;
}

/**
 * Words.kt's `leftInked`: the cluster whose ink sits furthest left once the
 * bidi runs are laid out visually, and how many tracked clusters precede it.
 */
function leftInked(p: GlyphRun, t: string, base: number): Lead | null {
  if (base !== DIRECTION_RIGHT_TO_LEFT && !Bidi.requiresBidi(t)) {
    return inked(p, t, 0, t.length, false, 0);
  }
  const bidi = new Bidi(t, base);
  const levels: number[] = [];
  for (let r = 0; r < bidi.getRunCount(); r++) {
    levels.push(bidi.getRunLevel(r));
  }
  const order = Bidi.reorderVisually(levels, 0, bidi.getRunCount());
  let before = 0;
  for (const i of order) {
    const s = bidi.getRunStart(i);
    const e = bidi.getRunLimit(i);
    const hit = inked(p, t, s, e, (bidi.getRunLevel(i) & 1) === 1, before);
    if (hit !== null) {
      return hit;
    }
    before += tracked(t, s, e);
  }
  return null;
}

/**
 * Words.kt's `inkOf(p, s, rtl, c)`: the ink box of a string when drawn in a
 * given direction, with the probe cluster's own offset removed so mixed-direction
 * strings measure the same as their left-most cluster.
 */
function inkOfDir(p: GlyphRun, s: string, rtl: boolean, c: string): number[] | null {
  if (rtl) {
    return p.inkOf(String.fromCharCode(RLM) + s, 0, s.length + 1, false);
  }
  if (!Bidi.requiresBidi(s)) {
    return p.inkOf(s, 0, s.length, false);
  }
  const mark = p.inkOf(String.fromCharCode(0x200E) + c, 0, c.length + 1, false);
  const plain = p.inkOf(c, 0, c.length, false);
  const shift = mark === null || plain === null ? 0 : mark[0] - plain[0];
  const box = p.inkOf(String.fromCharCode(0x200E) + s, 0, s.length + 1, false);
  if (box === null) {
    return null;
  }
  return [box[0] - shift, box[1], box[2] - shift, box[3]];
}

/** Words.kt's `widthOf`: the total width of the pieces, rounding Han onto pixels. */
function widthOf(pieces: Piece[], t: string, ps: Paints, track: number): number {
  let w = 0;
  for (const r of pieces) {
    if (r.blank) {
      w += blankAdvance(t, r, ps.paint.size, track);
      continue;
    }
    const full = width64Of(ps.paintFor(r), ps.flatFor(r), track, t, r.start, r.end, r.rtl);
    if (!r.han) {
      w += full;
      continue;
    }
    const adv = ps.flatFor(r).advance(t, r.start, r.end, r.rtl);
    w = Math.round(w) + Math.round(adv) + full - adv;
  }
  return w;
}

/**
 * Words.kt's `width64Of`: the flat advance plus letterSpacing for every run the
 * face actually spaces. Arabic is never spaced, matching the original.
 */
function width64Of(p: GlyphRun, flat: GlyphRun, track: number, t: string, start: number, end: number, rtl: boolean): number {
  const base = flat.advance(t, start, end, rtl);
  if (track === 0) {
    return base;
  }
  let spaced = 0;
  for (const r of scriptRuns(t, start, end)) {
    if (tracked(t, r.start, r.end) > 0 && r.script !== SCRIPT_ARABIC) {
      spaced += tracked(t, r.start, r.end);
    }
  }
  return base + spaced * track;
}

const SCRIPT_ARABIC = 1;

/** Words.kt's `scriptRuns`: split [start, end) into runs of one Unicode script. */
class ScriptRun {
  start: number;
  end: number;
  script: number;

  constructor(start: number, end: number, script: number) {
    this.start = start;
    this.end = end;
    this.script = script;
  }
}

const SCRIPT_NONE = -1;
const SCRIPT_INHERITED = 0;

function joinedArabic(cp: number): boolean {
  return (cp >= 0x0600 && cp <= 0x06FF) || (cp >= 0x0750 && cp <= 0x077F) ||
    (cp >= 0x0870 && cp <= 0x08FF) || (cp >= 0xFB50 && cp <= 0xFDFF) ||
    (cp >= 0xFE70 && cp <= 0xFEFF) || (cp >= 0x10EFD && cp <= 0x10EFF);
}

function scriptOf(t: string, start: number, end: number): number {
  let i = start;
  while (i < end) {
    const cp = cpAt(t, i);
    if (joinedArabic(cp)) {
      return SCRIPT_ARABIC;
    }
    const s = scriptOfCp(cp);
    if (s !== SCRIPT_INHERITED) {
      return s;
    }
    i += charCount(t, i);
  }
  return SCRIPT_NONE;
}

function scriptRuns(t: string, start: number, end: number): ScriptRun[] {
  const b = clusters(t.substring(start, end));
  const out: ScriptRun[] = [];
  let from = start;
  let script = SCRIPT_NONE;
  for (let k = 0; k + 1 < b.length; k++) {
    const at = b[k];
    const next = b[k + 1];
    const s = scriptOf(t, start + at, start + next);
    if (s !== SCRIPT_NONE) {
      if (script !== SCRIPT_NONE && s !== script) {
        out.push(new ScriptRun(from, start + at, script));
        from = start + at;
      }
      script = s;
    }
  }
  out.push(new ScriptRun(from, end, script));
  return out;
}

/** Unicode script of a code point, as `Character.UnicodeScript.of`, reduced to what matters here. */
function scriptOfCp(cp: number): number {
  // Arabic is already caught by joinedArabic. Everything else that can appear in
  // a spaced run is treated as its own script, except Inherited (marks), which
  // takes the script of the text before it.
  if (cp >= 0x0300 && cp <= 0x036F) {
    return SCRIPT_INHERITED;
  }
  if (cp >= 0x200C && cp <= 0x200D) {
    return SCRIPT_INHERITED;
  }
  if (cp >= 0xFE00 && cp <= 0xFE0F) {
    return SCRIPT_INHERITED;
  }
  return 2;
}

/** `Words.kt`'s `shown`: apply face splitting when the string needs it. */
function shown(t: string, pieces: Piece[], ps: Paints, hanMinPx: number): Piece[] {
  return cjkIn(t) ? cjkSplit(t, pieces, ps.paint.size >= hanMinPx) : pieces;
}

/**
 * Probe: how many words the engine has laid out since the last reset.
 *
 * A page build measures every word of its chrome and rows here; counting them
 * says whether a push's cost is shaping or something else.
 */
let shapedWords: number = 0;

export function wordShapes(): number {
  return shapedWords;
}

export function resetWordShapes(): void {
  shapedWords = 0;
}

/**
 * Words already shaped, keyed by every input that decides the layout.
 *
 * A `Word` is immutable and its text repeats heavily — the same header, pivot
 * and row words are measured again on every page build and every settings sync
 * — so shaping the same string twice is pure cost. The cache is bounded: a
 * library with thousands of rows would otherwise keep every word it ever drew.
 */
const wordMemo = new Map<string, Word>();
const WORD_MEMO_MAX = 4096;

/** A style the text engine can lay out: face file, pixel size and letterSpacing in em. */
export class TextFace {
  readonly file: number;
  readonly size: number;
  readonly track: number;

  constructor(file: number, size: number, track: number) {
    this.file = file;
    this.size = size;
    this.track = track;
  }

  run(): GlyphRun {
    return new GlyphRun(this.file, this.size, this.track);
  }
}

/**
 * Lays out `text`, mirroring `TextMeasurer.word` in Words.kt.
 *
 * `covers` is the styled face's code-point coverage, used to fall back to the
 * regular weight for characters the face lacks. Pass null when the face is
 * Regular, in which case no fallback applies.
 */
export function word(text: string, roleCased: Case, style: TextFace, regular: TextFace,
  covers: Cover | null, hanMinPx: number, base: number = DIRECTION_DEFAULT_LEFT_TO_RIGHT): Word {
  const t = cased(Lang.tr(text), roleCased);
  if (t.length === 0) {
    return Word.none;
  }
  const key = `${roleCased}\u0000${style.file},${style.size},${style.track}|${regular.file}`
    + `|${covers === null ? -1 : covers.id}|${hanMinPx}|${base}|${t}`;
  const hit = wordMemo.get(key);
  if (hit !== undefined) {
    return hit;
  }
  shapedWords = shapedWords + 1;
  const lacked = style.file === regular.file || covers === null ? null : covers.runs(t).filter((r) => !r.covered);
  const fixed = base === DIRECTION_LEFT_TO_RIGHT || base === DIRECTION_RIGHT_TO_LEFT;
  const paint = style.run();
  const track = paint.track * paint.size;
  const ps = new Paints(paint, lacked === null ? paint : regular.run());
  const split = cjkIn(t);
  const levels = lacked === null ? shown(t, whole(t, base), ps, hanMinPx) : [];
  const one = lacked === null && !split;
  let pieces: Piece[];
  if (lacked !== null) {
    // Words.kt passes the cover runs straight to visual(); here the ranges
    // become pieces first, since visual() cuts them at bidi level changes.
    const lacks = lacked.map((r) => new Piece(r.start, r.end, r.covered, false));
    pieces = shown(t, visual(t, lacks, base), ps, hanMinPx);
  } else if (split) {
    pieces = levels;
  } else {
    pieces = [new Piece(0, t.length, true, base === DIRECTION_RIGHT_TO_LEFT)];
  }
  const rise = hanRise(paint);
  const out: WordRun[] = [];
  let pen = 0;
  let ink: number[] | null = null;
  for (let i = 0; i < pieces.length; i++) {
    const r = pieces[i];
    if (r.blank) {
      pen += blankAdvance(t, r, paint.size, track);
      continue;
    }
    if (r.han) {
      pen = Math.round(pen);
    }
    const p = ps.paintFor(r);
    const part = t.substring(r.start, r.end);
    const dy = r.han ? -rise : 0;
    const own = one && !fixed;
    const fp = ps.flatFor(r);
    const adv = one
      ? levels.reduce((w, q) => w + fp.advance(t, q.start, q.end, q.rtl), 0)
      : fp.advance(part, 0, part.length, r.rtl);
    const lead = leftInked(p, part, own ? base : (r.rtl ? DIRECTION_RIGHT_TO_LEFT : DIRECTION_LEFT_TO_RIGHT));
    let dx = 0;
    if (lead !== null) {
      const b = own ? p.inkOf(part, 0, part.length, false) : inkOfDir(p, part, r.rtl, lead.c);
      if (b !== null) {
        if (spacedAtEnds(p)) {
          const fb = own ? fp.inkOf(part, 0, part.length, false) : inkOfDir(fp, part, r.rtl, lead.c);
          if (fb !== null) {
            dx = fb[0] - b[0] + lead.before * track;
          }
        }
        const at = [pen + b[0] + dx, b[1] + dy, pen + b[2] + dx, b[3] + dy];
        ink = ink === null ? at : [
          Math.min(ink[0], at[0]), Math.min(ink[1], at[1]),
          Math.max(ink[2], at[2]), Math.max(ink[3], at[3])
        ];
      }
    }
    out.push(new WordRun(r.start, r.end, p.file, p.size, p.track, pen, dx, dy, r.rtl, own));
    if (i < pieces.length - 1) {
      pen += (r.han ? Math.round(adv) : adv) + reportedTracks(p, fp, track, part, r.rtl) * track;
    }
  }
  const width = widthOf(lacked === null ? levels : pieces, t, ps, track);
  const made = ink === null
    ? new Word(t, out, width, 0, width, 0, 0)
    : new Word(t, out, width, ink[0], ink[2], ink[1], ink[3]);
  if (wordMemo.size >= WORD_MEMO_MAX) {
    wordMemo.clear();
  }
  wordMemo.set(key, made);
  return made;
}

/** Words.kt's `textWidth`: the width a string would occupy, without building runs. */
export function textWidth(roleCased: Case, style: TextFace, regular: TextFace,
  covers: Cover | null, hanMinPx: number, base: number = DIRECTION_DEFAULT_LEFT_TO_RIGHT): (s: string) => number {
  const paint = style.run();
  const track = paint.track * paint.size;
  const useCover = style.file !== regular.file && covers !== null;
  if (!useCover) {
    const ps = new Paints(paint, paint);
    return (s: string) => {
      const t = cased(Lang.tr(s), roleCased);
      return widthOf(shown(t, whole(t, base), ps, hanMinPx), t, ps, track);
    };
  }
  const ps = new Paints(paint, regular.run());
  return (s: string) => {
    const t = cased(Lang.tr(s), roleCased);
    const runs = (covers as Cover).runs(t).map((r) => new Piece(r.start, r.end, r.covered, false));
    return widthOf(shown(t, visual(t, runs, base), ps, hanMinPx), t, ps, track);
  };
}

/** The per-cluster ink boxes of a string, as `glyphInks` in Words.kt. */
export function glyphInks(text: string, roleCased: Case, style: TextFace, hanMinPx: number): number[][] {
  const t = cased(Lang.tr(text), roleCased);
  const paint = style.run();
  const track = paint.track * paint.size;
  const ps = new Paints(paint, paint);
  const pieces = shown(t, whole(t, DIRECTION_DEFAULT_LEFT_TO_RIGHT), ps, hanMinPx);
  const rise = hanRise(paint);
  const out: number[][] = [];
  let pen = 0;
  for (let i = 0; i < pieces.length; i++) {
    const r = pieces[i];
    if (r.blank) {
      pen += blankAdvance(t, r, paint.size, track);
      continue;
    }
    if (r.han) {
      pen = Math.round(pen);
    }
    const p = ps.paintFor(r);
    const part = t.substring(r.start, r.end);
    const n = part.length;
    const full = p.advance(part, 0, n, r.rtl);
    const dy = r.han ? -rise : 0;
    const b = clusters(part);
    for (let k = 0; k + 1 < b.length; k++) {
      const at = b[k];
      const next = b[k + 1];
      const c = part.substring(at, next);
      const g = p.inkOf(c, 0, c.length, false);
      if (g !== null) {
        const x = pen - shiftOf(p, c) +
          (r.rtl ? full - p.advanceTo(part, 0, n, true, next) : p.advanceTo(part, 0, n, false, at));
        out.push([x + g[0], g[1] + dy, x + g[2], g[3] + dy]);
      }
    }
    if (i < pieces.length - 1) {
      const fp = ps.flatFor(r);
      const adv = fp.advance(part, 0, n, r.rtl);
      pen += (r.han ? Math.round(adv) : adv) + reportedTracks(p, fp, track, part, r.rtl) * track;
    }
  }
  return out;
}

/** One glyph of a word with the geometry the saver's collision engine needs. */
export class SaverGlyph {
  readonly file: number;
  readonly size: number;
  readonly gid: number;
  /** Pen x from the word's origin. */
  readonly x: number;
  /** Baseline shift (the Han rise) from the word's baseline. */
  readonly y: number;
  /** Ink box `[left, top, right, bottom]` in pixels relative to the pen, or null. */
  readonly ink: number[] | null;
  /** First UTF-16 index of the cluster, in the word's text. */
  readonly byte: number;

  constructor(file: number, size: number, gid: number, x: number, y: number,
    ink: number[] | null, byte: number) {
    this.file = file;
    this.size = size;
    this.gid = gid;
    this.x = x;
    this.y = y;
    this.ink = ink;
    this.byte = byte;
  }
}

/**
 * The visual-order ranges of `text[start, end)` under content-based direction,
 * mirroring `ownPieces` in Draw.ets (which is not exported).
 */
function ownPieces(text: string, start: number, end: number): Piece[] {
  const sub = text.substring(start, end);
  if (!Bidi.requiresBidi(sub)) {
    return [new Piece(start, end, true, false)];
  }
  const bidi = new Bidi(text, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const pieces: Piece[] = [];
  const levels: number[] = [];
  let i = start;
  while (i < end) {
    const level = bidi.getLevelAt(i);
    let j = i + 1;
    while (j < end && bidi.getLevelAt(j) === level) {
      j++;
    }
    pieces.push(new Piece(i, j, true, (level & 1) === 1));
    levels.push(level);
    i = j;
  }
  const order = Bidi.reorderVisually(levels, 0, levels.length);
  const out: Piece[] = [];
  for (let k = 0; k < order.length; k++) {
    out.push(pieces[order[k]]);
  }
  return out;
}

/**
 * The per-glyph boxes of a word, in visual order, as `SaverText.compose` builds
 * the original's `Text.g`. Content-based runs are split by bidi level first, so
 * the pen advances across them exactly as `wordGlyphs` draws them.
 */
export function wordGlyphBoxes(w: Word): SaverGlyph[] {
  const out: SaverGlyph[] = [];
  for (let i = 0; i < w.runs.length; i++) {
    const r = w.runs[i];
    if (r.own) {
      const parts = ownPieces(w.text, r.start, r.end);
      let pen = r.x + r.dx;
      for (let q = 0; q < parts.length; q++) {
        const p = parts[q];
        const run = new GlyphRun(r.file, r.size, r.track);
        const placed = run.placedGlyphs(w.text, p.start, p.end, p.rtl);
        for (let k = 0; k < placed.length; k++) {
          out.push(new SaverGlyph(r.file, r.size, placed[k].gid, pen + placed[k].x, r.dy,
            placed[k].ink, placed[k].first));
        }
        pen += run.advance(w.text, p.start, p.end, p.rtl);
      }
      continue;
    }
    const run = new GlyphRun(r.file, r.size, r.track);
    const placed = run.placedGlyphs(w.text, r.start, r.end, r.rtl);
    const base = r.x + r.dx;
    for (let k = 0; k < placed.length; k++) {
      out.push(new SaverGlyph(r.file, r.size, placed[k].gid, base + placed[k].x, r.dy,
        placed[k].ink, placed[k].first));
    }
  }
  return out;
}

/** A range of text the styled face covers or does not, as `CoverRun` in Cover.kt. */
export class CoverRun {
  readonly start: number;
  readonly end: number;
  readonly covered: boolean;

  constructor(start: number, end: number, covered: boolean) {
    this.start = start;
    this.end = end;
    this.covered = covered;
  }
}

/**
 * The code points a font face covers, as `Cover` in Cover.kt.
 *
 * Built from the font's cmap ranges so the engine can fall back to the regular
 * weight exactly where the original does.
 */
export class Cover {
  private readonly starts: number[];
  private readonly ends: number[];
  /** Identity for the word cache: two covers over the same font answer the same. */
  readonly id: number;

  constructor(starts: number[], ends: number[]) {
    this.starts = starts;
    this.ends = ends;
    this.id = Cover.next++;
  }

  private static next: number = 0;

  has(cp: number): boolean {
    let lo = 0;
    let hi = this.starts.length - 1;
    while (lo <= hi) {
      const mid = (lo + hi) >>> 1;
      if (cp < this.starts[mid]) {
        hi = mid - 1;
      } else if (cp > this.ends[mid]) {
        lo = mid + 1;
      } else {
        return true;
      }
    }
    return false;
  }

  /**
   * Cover.kt's `runs`: the text cut at cluster boundaries into covered and
   * uncovered ranges. A bidi-ignorable cluster takes the state of the range
   * before it, so an accent never starts an uncovered range on its own.
   */
  runs(text: string): CoverRun[] {
    const out: CoverRun[] = [];
    const b = clusters(text);
    for (let k = 0; k + 1 < b.length; k++) {
      const i = b[k];
      const next = b[k + 1];
      const cp = cpAt(text, i);
      const last = out.length > 0 ? out[out.length - 1] : null;
      const on = last !== null && bidiIgnorable(cp) ? last.covered : this.has(cp);
      if (last !== null && last.covered === on) {
        out[out.length - 1] = new CoverRun(last.start, next, on);
      } else {
        out.push(new CoverRun(i, next, on));
      }
    }
    return out;
  }

  /** The coverage of a bundled font file, built from its cmap. */
  static ofFile(file: number): Cover {
    const cps = Metrics.cpsOf(file);
    const starts: number[] = [];
    const ends: number[] = [];
    for (const cp of cps) {
      if (ends.length > 0 && ends[ends.length - 1] === cp - 1) {
        ends[ends.length - 1] = cp;
      } else {
        starts.push(cp);
        ends.push(cp);
      }
    }
    return new Cover(starts, ends);
  }
}
