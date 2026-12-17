// Ported 1:1 from kit/screens/.../nowplaying/LyricsPaint.kt
// (GPL-3.0-or-later).
//
// The drawing half of that file: the lyric text ink (`LyricsInk`), the row
// geometry that turns a `LyricColumn` or the plain list into drawable rows
// (`lyricColumnRows`, `lyricPlain`, `lyricPlainRows`, `lyricPlainBar`), and the
// draw functions (`lyricRows`, `npLyricColumn`, `npLyricPlain`).
//
// `lyricWords` / `strong` / `lyricDir` / `lyricLineDir` are ported too, since
// they decide the direction a lyric line lays out in — a wrong direction is a
// visibly wrong page even when every number matches.
//
// Fidelity notes.
//   * `pen64` is `Math.round(u * ppu * 64)` over Float arithmetic, so each
//     product is frounded exactly as the original does.
//   * `rowDraw`'s `x1` clamps against `cap` (the scrollbar column) with `ceil`
//     over a Float, so `Math.ceil(Math.fround(...))`.
//   * `lyricPlainRows` walks from `(off / pitch).toInt()`, a truncating Long
//     division; `off` is an fx value and `pitch` an fx value, so the ratio is
//     small and truncation toward zero is `Math.trunc`.
//   * `clipRect` + `word` in the original is one clip then one text draw per
//     row; here it is `canvas.save()` / `clipRect` / `drawWord` / `restore`.
//   * The composable (`NpLyrics`) and the list touch (`plainTouch`) are ArkUI
//     concerns and live in the probe page, not here.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../gen/Tok';
import { Role, Scale, fx, px, roleFont, rolePx } from '../Fonts';
import { Edges } from '../Edges';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, textWidth, word } from '../text/Words';
import {
  DIRECTION_DEFAULT_LEFT_TO_RIGHT, DIRECTION_LEFT_TO_RIGHT, DIRECTION_RIGHT_TO_LEFT,
} from '../text/Bidi';
import { Ucd } from '../../gen/Ucd';
import { charCount } from '../text/GlyphRun';
import { nextCluster, wrapRanges } from '../Wrap';
import { NpLayout } from './NpLayout';
import {
  LyricBlock, LyricColumn, LyricTable, lyricAlpha,
} from './LyricTable';
import type { LyricInk } from './LyricTable';
import { LyricsModel, LyricAt } from './LyricsModel';
import { RowSpec, fxOfPx, px64 as px64Row } from './ThumbFade';
import { NowPlayingModel } from './NowPlayingModel';
import { NpHalf } from './NpSplit';
import { Ink } from './NpDraw';
import { ThumbRect, thumbOf } from '../Thumb';
export { ThumbRect, thumbOf };

const PEN = 64;
const A256 = 256;
const SPEED_PCT = 100;

function f(v: number): number {
  return Math.fround(v);
}

/** `pen64(u, ppu)` from Layout.kt. */
function pen64(u: number, ppu: number): number {
  return Math.round(f(f(f(u) * f(ppu)) * PEN));
}

/** `pen64(px)`: a pixel width as a 1/64 pen coordinate. */
function pen64Px(v: number): number {
  return Math.round(f(f(v) * PEN));
}

// ------------------------------------------------------------- direction

/**
 * `lyricWords`: strips leading whitespace and any leading `[..]` tags, which is
 * what the lyric line is measured from.
 */
export function lyricWords(s: string): string {
  let t = s;
  while (true) {
    let i = 0;
    while (i < t.length && (t.charAt(i) === ' ' || t.charAt(i) === '\t')) {
      i++;
    }
    t = t.substring(i);
    if (t.length === 0) {
      return t;
    }
    const e = t.charAt(0) === '[' ? t.indexOf(']') : -1;
    if (e < 0) {
      return t;
    }
    t = t.substring(e + 1);
  }
}

// UCharacter direction classes the `strong` scan distinguishes, as the ICU
// ECharacterDirection values the original compares against.
const DIR_LTR = 0;
const DIR_RTL = 1;
const DIR_LRI = 5;
const DIR_RLI = 6;
const DIR_FSI = 7;
const DIR_PDI = 8;
const DIR_RTL_ARABIC = 4;

/**
 * ICU's `UCharacter.getDirection`, as the subset `strong` reads.
 *
 * The port's UCD tables carry the Bidi_Class, which is what ICU's
 * `ECharacterDirection` is derived from; the mapping below is the one ICU uses.
 */
function charDirection(c: number): number {
  switch (Ucd.bidiOf(c)) {
    case Ucd.BIDI_L:
      return DIR_LTR;
    case Ucd.BIDI_R:
      return DIR_RTL;
    case Ucd.BIDI_AL:
      return DIR_RTL_ARABIC;
    case Ucd.BIDI_LRI:
      return DIR_LRI;
    case Ucd.BIDI_RLI:
      return DIR_RLI;
    case Ucd.BIDI_FSI:
      return DIR_FSI;
    case Ucd.BIDI_PDI:
      return DIR_PDI;
    default:
      return -1;
  }
}

/**
 * `strong`: the first strong direction outside any isolate, or null.
 *
 * `iso` counts isolates, so a strong character inside one does not decide.
 */
function strong(s: string): number | null {
  const t = lyricWords(s);
  let i = 0;
  let iso = 0;
  while (i < t.length) {
    const c = t.codePointAt(i) as number;
    i += charCount(t, i);
    switch (charDirection(c)) {
      case DIR_PDI:
        if (iso > 0) {
          iso--;
        }
        break;
      case DIR_LRI:
      case DIR_RLI:
      case DIR_FSI:
        iso++;
        break;
      case DIR_LTR:
        if (iso === 0) {
          return DIRECTION_LEFT_TO_RIGHT;
        }
        break;
      case DIR_RTL:
      case DIR_RTL_ARABIC:
        if (iso === 0) {
          return DIRECTION_RIGHT_TO_LEFT;
        }
        break;
      default:
        break;
    }
  }
  return null;
}

/** `lyricDir`: the direction a whole lyric set lays out in. */
export function lyricDir(texts: string[]): number {
  for (let i = 0; i < texts.length; i++) {
    const d = strong(texts[i]);
    if (d !== null) {
      return d;
    }
  }
  return DIRECTION_LEFT_TO_RIGHT;
}

/** `lyricLineDir`: one line's own direction, falling back to the set's. */
export function lyricLineDir(line: string, dir: number): number {
  const d = strong(line);
  return d !== null ? d : dir;
}

// ------------------------------------------------------------- text ink

/** `LyricsInk`: the wrapped words of every lyric line, in the roles they draw. */
export class LyricsInk implements LyricInk {
  readonly t: LyricTable;
  readonly g: NpLayout;
  readonly lines: string[] | null;
  readonly next: string;
  private readonly title: string;
  private readonly plainTexts: string[];
  readonly dir: number;
  private readonly width64: number;
  private readonly cache = new Map<string, Word[]>();
  private readonly covers = new Map<number, Cover>();
  readonly plain: (Word | null)[];

  constructor(t: LyricTable, g: NpLayout, lines: string[] | null, title: string, next: string,
    plainTexts: string[]) {
    this.t = t;
    this.g = g;
    this.lines = lines;
    this.title = title;
    this.next = next;
    this.plainTexts = plainTexts;
    this.dir = lyricDir(lines === null || lines.length === 0 ? plainTexts : lines);
    this.width64 = pen64(f(Tok.canvasW - Tok.edge) - f(Tok.edge), g.p);
    const out: (Word | null)[] = [];
    for (let i = 0; i < plainTexts.length; i++) {
      const s = plainTexts[i];
      if (s.length === 0) {
        out.push(null);
      } else {
        const ws = this.wrap(s, t.plain, lyricLineDir(s, this.dir));
        for (let k = 0; k < ws.length; k++) {
          out.push(ws[k]);
        }
      }
    }
    this.plain = out;
  }

  get rtl(): boolean {
    return this.dir === DIRECTION_RIGHT_TO_LEFT;
  }

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  private face(role: Role): TextFace {
    const s = this.g.s;
    const size = rolePx(role, s, this.g.p);
    const file = roleFont(role, s, this.g.p);
    return new TextFace(file, size, f(role.tracking * this.g.p) / size);
  }

  private wrap(text: string, role: Role, base: number): Word[] {
    if (text.length === 0) {
      return [];
    }
    const s = this.g.s;
    const style = this.face(role);
    const regular = new TextFace(style.file, style.size, style.track);
    const covers = this.cover(style.file);
    const tw = textWidth(role.cased, style, regular, covers, s.board.fontHanMinPx, base);
    const width64 = this.width64;
    const rows = wrapRanges(text, width64, 0x7FFFFFFF,
      (b: number, e: number): number => (e > b ? pen64Px(tw(text.substring(b, e))) : 0),
      (p: number, e: number): number => nextCluster(text, p, e));
    const out: Word[] = [];
    for (let i = 0; i < rows.length; i++) {
      const b = rows[i][0];
      const e = rows[i][1];
      out.push(word(text.substring(b, e), role.cased, style, regular, covers,
        s.board.fontHanMinPx, base));
    }
    return out;
  }

  words(line: number, big: boolean): Word[] {
    const key = line + '|' + (big ? '1' : '0');
    const hit = this.cache.get(key);
    if (hit !== undefined) {
      return hit;
    }
    let made: Word[];
    if (line >= 0 && this.lines !== null) {
      const s = this.lines[line];
      made = this.wrap(s, this.t.role(big), lyricLineDir(s, this.dir));
    } else {
      made = this.wrap(big ? this.title : this.next, this.t.role(big),
        DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    }
    this.cache.set(key, made);
    return made;
  }

  rows(line: number, big: boolean): number {
    return this.words(line, big).length;
  }

  top(line: number, big: boolean): number {
    const ws = this.words(line, big);
    return ws.length === 0 ? 0 : Math.ceil(-ws[0].inkTop);
  }

  bottom(line: number, big: boolean, row: number): number {
    return Math.ceil(this.words(line, big)[row].inkBottom);
  }
}

// ------------------------------------------------------------ row geometry

/** `LyricRowDraw`: one drawable row — its word, pen x, baseline, alpha and clip. */
export class LyricRowDraw {
  readonly word: Word;
  readonly x64: number;
  readonly base: number;
  readonly alpha: number;
  readonly x0: number;
  readonly y0: number;
  readonly x1: number;
  readonly y1: number;

  constructor(w: Word, x64: number, base: number, alpha: number, x0: number, y0: number,
    x1: number, y1: number) {
    this.word = w;
    this.x64 = x64;
    this.base = base;
    this.alpha = alpha;
    this.x0 = x0;
    this.y0 = y0;
    this.x1 = x1;
    this.y1 = y1;
  }
}

function rowDraw(w: Word, x64: number, base: number, a: number, x0: number, y0: number,
  x1: number, y1: number, cap: number): LyricRowDraw {
  const over = Math.ceil(Math.max(0, f(f(w.inkRight) - f(w.width))));
  return new LyricRowDraw(w, x64, base, a, x0, y0, Math.max(x1, Math.min(cap, x1 + over)), y1);
}

/** `lyricColumnRows`: the rows a synced column draws, old and new forms alike. */
export function lyricColumnRows(g: NpLayout, t: LyricTable, c: LyricColumn,
  wordsOf: (k: LyricBlock) => Word[], rtl: boolean): LyricRowDraw[] {
  const ppu = fx(g.p);
  const x0 = px(Tok.edge, g.p);
  const x1 = px(f(Tok.canvasW - Tok.edge), g.p);
  const left64 = pen64(Tok.edge, g.p);
  const right64 = pen64(f(Tok.canvasW - Tok.edge), g.p);
  const cap = px(Tok.scrollbar_x, g.p);
  const out: LyricRowDraw[] = [];
  for (let d = 0; d < c.draws.length; d++) {
    const dr = c.draws[d];
    for (let pass = 0; pass < 2; pass++) {
      const form = pass === 0 ? dr.old : dr.new;
      if (form === null) {
        continue;
      }
      const a8 = lyricAlpha(form.alpha);
      if (a8 <= 0) {
        continue;
      }
      const k = form.block;
      const w = wordsOf(k);
      const n = k.big ? Math.min(w.length, k.rows) : w.length;
      let slot = dr.top;
      for (let i = 0; i < n; i++) {
        const x = (rtl && k.line >= 0) ? right64 - pen64Px(w[i].width) : left64;
        out.push(rowDraw(w[i], x, t.baseline(k.pitch, t.role(k.big).size, slot, ppu),
          f(a8 / A256), x0, dr.y0, x1, dr.y1, cap));
        slot += k.pitch;
      }
    }
  }
  return out;
}

/** `LyricPlain`: the plain-list band and its row spec. */
export class LyricPlain {
  readonly y0: number;
  readonly y1: number;
  readonly spec: RowSpec;

  constructor(y0: number, y1: number, spec: RowSpec) {
    this.y0 = y0;
    this.y1 = y1;
    this.spec = spec;
  }
}

/** `lyricPlain`: the band the unsynced lyric list occupies. */
export function lyricPlain(g: NpLayout, t: LyricTable): LyricPlain {
  const ppu = fx(g.p);
  const y0 = px64Row(t.top, ppu);
  const y1 = px64Row(t.end(t.ap), ppu);
  return new LyricPlain(y0, y1, new RowSpec(px64Row(t.ap, ppu) + 1, y1 - y0, 0, t.ap, ppu));
}

/** `lyricPlainRows`: the visible rows of the plain list at scroll `q`. */
export function lyricPlainRows(g: NpLayout, t: LyricTable, rows: (Word | null)[], q: number,
  end: boolean, rtl: boolean): LyricRowDraw[] {
  const ppu = fx(g.p);
  const pitch = t.ap;
  const top = t.top;
  const bottom = t.end(pitch);
  const plain = lyricPlain(g, t);
  const off = fxOfPx(f(q), ppu);
  const x0 = px(Tok.edge, g.p);
  const x1 = px(f(Tok.canvasW - Tok.edge), g.p);
  const left64 = pen64(Tok.edge, g.p);
  const right64 = pen64(f(Tok.canvasW - Tok.edge), g.p);
  const cap = px(Tok.scrollbar_x, g.p);
  const roomY1 = px64Row(t.bottom, ppu);
  const a = f(lyricAlpha(fx(t.plain.alpha)) / A256);
  const out: LyricRowDraw[] = [];
  let i = Math.trunc(off / pitch);
  while (i < rows.length) {
    const slot = top + i * pitch - off;
    if (slot >= bottom) {
      break;
    }
    const w = rows[i];
    if (w !== null) {
      const base = t.baseline(pitch, t.plain.size, slot, ppu);
      const ry1 = (end && i + 1 === rows.length)
        ? Math.max(plain.y1, Math.min(roomY1, base + Math.ceil(w.inkBottom))) : plain.y1;
      out.push(rowDraw(w, rtl ? right64 - pen64Px(w.width) : left64, base, a,
        x0, plain.y0, x1, ry1, cap));
    }
    i++;
  }
  return out;
}

/** `lyricPlainBar`: the plain list's scrollbar thumb, or null when it fits. */
export function lyricPlainBar(g: NpLayout, p: LyricPlain, m: LyricsModel): ThumbRect | null {
  const track = m.plainTrack;
  return thumbOf(g.s, p.y0, p.y1, p.y1 - p.y0, track.topOf(track.count), track.q, g.p);
}

/** `lyricTarget`: the half's plain-list band, as a touch target. */
export function lyricTarget(h: NpHalf, plain: LyricPlain): Edges {
  const top = h.y - h.dy;
  return new Edges(h.x + px(Tok.edge, h.g.p), top + plain.y0,
    h.x + px(f(Tok.canvasW - Tok.edge), h.g.p), top + plain.y1);
}

// ------------------------------------------------------------------ draw

/**
 * `lyricRows`: one clip and one text draw per row.
 *
 * The alpha is carried on the brush, so the words draw through the same brush
 * the page already uses.
 */
export function lyricRows(canvas: drawing.Canvas, brush: drawing.Brush,
  rows: LyricRowDraw[], alpha: number): void {
  for (let i = 0; i < rows.length; i++) {
    const r = rows[i];
    if (r.y1 <= r.y0 || r.x1 <= r.x0) {
      continue;
    }
    const clip: common2D.Rect = {
      left: r.x0, top: r.y0, right: r.x1, bottom: r.y1,
    };
    canvas.save();
    canvas.clipRect(clip, drawing.ClipOp.INTERSECT, true);
    brush.setAlpha(Math.round(f(f(r.alpha) * f(alpha)) * 255));
    drawWord(canvas, brush, r.word, f(r.x64 / PEN), f(r.base));
    canvas.restore();
  }
}

/** `npLyricColumn`: a synced lyric column. */
export function npLyricColumn(canvas: drawing.Canvas, brush: drawing.Brush, g: NpLayout,
  c: LyricColumn, ink: LyricsInk, alpha: number): void {
  lyricRows(canvas, brush,
    lyricColumnRows(g, ink.t, c, (k: LyricBlock): Word[] => ink.words(k.line, k.big), ink.rtl),
    alpha);
}

/** `npLyricPlain`: the unsynced lyric list and its scrollbar. */
export function npLyricPlain(canvas: drawing.Canvas, brush: drawing.Brush, g: NpLayout,
  m: LyricsModel, ink: LyricsInk, now: number, alpha: number): void {
  const track = m.plainTrack;
  lyricRows(canvas, brush,
    lyricPlainRows(g, ink.t, ink.plain, track.q, track.q >= track.max, ink.rtl), alpha);
  const bar = lyricPlainBar(g, lyricPlain(g, ink.t), m);
  if (bar === null) {
    return;
  }
  drawThumb(canvas, brush, bar, f(f(m.plainFade.at(now)) * f(alpha)));
}

/** `thumb` from Thumb.kt: the scrollbar rectangle at `fade`. */
export function drawThumb(canvas: drawing.Canvas, brush: drawing.Brush, r: ThumbRect,
  fade: number): void {
  brush.setColor(Ink.WHITE);
  brush.setAlpha(Math.round(f(f(Tok.scrollbar_alpha) * f(fade)) * 255));
  // Thumb.kt:146 is `drawRect(Ink.white, alpha = Tok.scrollbar_alpha)`: the paint
  // carries the colour and the alpha. This SDK's `drawRect` takes no paint, so
  // the brush has to be attached — without it the rect is drawn in whatever
  // brush the canvas happens to have, which is how the bar went missing.
  canvas.attachBrush(brush);
  canvas.drawRect({ left: r.x0, top: r.y0, right: r.x1, bottom: r.y1 });
  canvas.detachBrush();
}

// ------------------------------------------------------------ lyricAt

/** `lyricAt`: the playback position a lyric frame is drawn for. */
export function lyricAt(np: NowPlayingModel, now: number, nanos: number): LyricAt {
  const p = np.phone;
  const pos = np.position(now, nanos);
  if (p !== null) {
    const pct = f(f(p.speed) * SPEED_PCT);
    const speed = Number.isFinite(pct) ? Math.max(Math.round(pct), 1) : SPEED_PCT;
    return new LyricAt(np.shownAt(now).track, np.shown.track, pos, true,
      p.playing && !np.seeking, speed);
  }
  return new LyricAt(np.shownAt(now).track, np.state.track, pos, false,
    np.state.playing && !np.seeking, np.state.anchor.speedPct);
}

// ------------------------------------------------------------------ wrap
//
// `nextCluster` and `wrapRanges` are not re-implemented here: they live in
// kit/Wrap.ets, ported 1:1 from kit/kit/.../kit/Wrap.kt and differentially
// verified against it (tools/gen/verify_wrap.mjs). They are re-exported so the
// callers in this file and in pages/Index.ets keep the same import path.

export { nextCluster, wrapRanges };
