// Ported 1:1 from kit/screens/.../nowplaying/LyricRows.kt
// (GPL-3.0-or-later).
//
// The whole platform-independent half of that file lives here: `lyricAlpha`,
// `lyricEdge`, `LyricTable`, the block/form/draw/column data classes and the
// `LyricRows` object (`blocks`, `pair`, `column`). `LyricInk` is declared as an
// interface, exactly as in the original; the drawing half (LyricsPaint.kt)
// implements it against the text engine.
//
// Fidelity notes.
//   * Every counter is a Kotlin Long. In JS doubles they stay exact for the
//     ranges involved: the fx values are 2^16 * a fraction below 2^17, and the
//     largest product `fxMul` forms is around 2^34, well inside 2^53.
//   * Kotlin's `Long /` truncates toward zero while JS `/` produces a double, so
//     every integer division in the original is `Math.trunc` here.
//   * `fxMul(a, b)` is `a * b shr 16`, an arithmetic shift, which floors — the
//     port's `fxMul` already does `Math.floor`.
//   * `Math.floorDiv(-x, ONE)` is the ceiling: `lyricEdge` is a ceiling in
//     fixed point, so `-Math.floor(-v / ONE)`.
//   * `LyricBlock` is a data class and `pair` uses `copy`, so the port copies
//     field by field; the differential dump compares the fields, not identity.

import { Tok } from '../../gen/Tok';
import { Case, Role, Roles, Scale, fx, fxInt, fxMul, px64 } from '../Fonts';
// `LYRIC_NONE` / `LYRIC_TITLE` are declared in LyricRows.kt itself; the port
// already had them in LyricsModel.ets (which does not import this file), so
// they are imported from there rather than declared twice.
import { LYRIC_NONE, LYRIC_TITLE } from './LyricsModel';

const HALF = 2;
const ONE = fxInt(1);
const A256 = 256;

/** `lyricAlpha`: a 0..1 fixed-point alpha as 0..256, clamped at both ends. */
export function lyricAlpha(a: number): number {
  const c = a < 0 ? 0 : (a > ONE ? ONE : a);
  return px64(c, fxInt(A256));
}

/** `lyricEdge`: the ceiling of a fixed-point `u` at `ppu`, in px. */
export function lyricEdge(u: number, ppu: number): number {
  return -Math.floor(-fxMul(u, ppu) / ONE);
}

function lerp(a: number, b: number, t: number): number {
  return a + fxMul(b - a, t);
}

/** `mixed(r)`: the album role forced to Mixed case. */
function mixed(r: Role): Role {
  return new Role(r.size, r.weight, Case.Mixed, r.alpha, r.tracking);
}

export class LyricTable {
  readonly big: Role;
  readonly next: Role;
  readonly plain: Role;
  readonly cp: number;
  readonly np: number;
  readonly ap: number;
  readonly top: number;
  readonly bottom: number;

  constructor(big: Role, next: Role, plain: Role, cp: number, np: number, ap: number,
    top: number, bottom: number) {
    this.big = big;
    this.next = next;
    this.plain = plain;
    this.cp = cp;
    this.np = np;
    this.ap = ap;
    this.top = top;
    this.bottom = bottom;
  }

  role(big: boolean): Role {
    return big ? this.big : this.next;
  }

  /** Kotlin Long division: truncates toward zero. */
  end(pitch: number): number {
    return this.top + Math.trunc((this.bottom - this.top) / pitch) * pitch;
  }

  baseline(pitch: number, size: number, slot: number, ppu: number): number {
    return px64(slot + Math.trunc((pitch + fxMul(fx(Tok.capHeight), fx(size))) / HALF), ppu);
  }

  static of(s: Scale): LyricTable {
    const top = fx(Tok.npTextTop);
    return new LyricTable(Roles.npTitle, Roles.npNext, mixed(Roles.npAlbum),
      fx(Tok.npLyricPitch), fx(Tok.npNextPitch), fx(Tok.npAlbumBaseline) - top,
      top, fx(s.board.npLyricBottom));
  }
}

/**
 * What the lyric geometry needs from the text engine: how many rows a line
 * wraps to, and the ink extents of a row.
 */
export interface LyricInk {
  rows(line: number, big: boolean): number;

  top(line: number, big: boolean): number;

  bottom(line: number, big: boolean, row: number): number;
}

export class LyricBlock {
  readonly line: number;
  readonly big: boolean;
  readonly top: number;
  readonly rows: number;
  readonly pitch: number;
  readonly alpha: number;

  constructor(line: number, big: boolean, top: number, rows: number, pitch: number, alpha: number) {
    this.line = line;
    this.big = big;
    this.top = top;
    this.rows = rows;
    this.pitch = pitch;
    this.alpha = alpha;
  }

  get h(): number {
    return this.rows * this.pitch;
  }

  /** `data class copy`, narrowed to what `pair` changes. */
  copy(top: number): LyricBlock {
    return new LyricBlock(this.line, this.big, top, this.rows, this.pitch, this.alpha);
  }
}

export class LyricBlocks {
  readonly list: LyricBlock[];
  readonly vis: number;

  constructor(list: LyricBlock[], vis: number) {
    this.list = list;
    this.vis = vis;
  }
}

export class LyricForm {
  readonly block: LyricBlock;
  readonly alpha: number;

  constructor(block: LyricBlock, alpha: number) {
    this.block = block;
    this.alpha = alpha;
  }
}

export class LyricDraw {
  readonly line: number;
  readonly top: number;
  readonly h: number;
  readonly y0: number;
  readonly y1: number;
  readonly old: LyricForm | null;
  readonly new: LyricForm | null;
  readonly change: boolean;

  constructor(line: number, top: number, h: number, y0: number, y1: number,
    old: LyricForm | null, neu: LyricForm | null, change: boolean) {
    this.line = line;
    this.top = top;
    this.h = h;
    this.y0 = y0;
    this.y1 = y1;
    this.old = old;
    this.new = neu;
    this.change = change;
  }
}

export class LyricColumn {
  readonly draws: LyricDraw[];
  readonly bottom: number;

  constructor(draws: LyricDraw[], bottom: number) {
    this.draws = draws;
    this.bottom = bottom;
  }
}

/** A block pair being interpolated, as `Span` in the original. */
class Span {
  fa: LyricBlock | null;
  fb: LyricBlock | null;
  top: number;
  h: number;
  held: boolean = false;

  constructor(fa: LyricBlock | null, fb: LyricBlock | null, top: number, h: number) {
    this.fa = fa;
    this.fb = fb;
    this.top = top;
    this.h = h;
  }
}

function none(line: number): boolean {
  return line === LYRIC_NONE;
}

export class LyricRows {
  private constructor() {}

  static blocks(t: LyricTable, line: number, lines: string[] | null, next: string,
    ink: LyricInk): LyricBlocks {
    const texts = none(line) ? null : lines;
    const isNone = texts === null;
    let i = 0;
    const nextIndex = (): number => {
      if (texts === null) {
        return (i++ === 0 && next.length > 0) ? LYRIC_TITLE : LYRIC_NONE;
      }
      while (i < texts.length) {
        const k = i++;
        if (texts[k].length > 0) {
          return k;
        }
      }
      return LYRIC_NONE;
    };
    let curN = (isNone || line >= 0)
      ? Math.max(ink.rows(isNone ? LYRIC_TITLE : line, true), 1) : 0;
    const room = t.bottom - t.top;
    curN = Math.min(curN, Math.trunc(room / t.cp));
    const used = curN * t.cp;
    const prevN = (!isNone && line >= 1) ? ink.rows(line - 1, false) : 0;
    const after = isNone ? 0 : line + 1;
    i = after;
    const more = nextIndex() !== LYRIC_NONE;
    const out: LyricBlock[] = [];
    let slot = t.top;
    if (prevN > 0 && used + prevN * t.np + (more ? t.np : 0) <= room) {
      out.push(new LyricBlock(line - 1, false, slot, prevN, t.np, fx(Tok.alpha_low)));
      slot += prevN * t.np;
    }
    if (curN > 0) {
      out.push(new LyricBlock(isNone ? LYRIC_TITLE : line, true, slot, curN, t.cp, fx(t.big.alpha)));
      slot += curN * t.cp;
    }
    i = after;
    while (slot + t.np <= t.bottom) {
      const k = nextIndex();
      if (k === LYRIC_NONE) {
        break;
      }
      const b = new LyricBlock(k, false, slot, ink.rows(k, false), t.np, fx(t.next.alpha));
      out.push(b);
      const fit = Math.min(b.rows, Math.trunc((t.bottom - slot) / t.np));
      if (fit < b.rows) {
        return new LyricBlocks(out, slot + fit * t.np);
      }
      slot += b.h;
    }
    return new LyricBlocks(out, slot);
  }

  static pair(a: LyricBlock[], b: LyricBlock[], t: LyricTable, ink: LyricInk): LyricBlock[] {
    if (a.length === 0) {
      return a;
    }
    const first = a[0].line;
    const last = a[a.length - 1].line;
    const out: LyricBlock[] = a.slice();
    const off = (line: number): LyricBlock =>
      new LyricBlock(line, false, 0, ink.rows(line, false), t.np, 0);
    for (let k = b.length - 1; k >= 0; k--) {
      const x = b[k];
      if (x.line < first && !out.some((q) => q.line === x.line)) {
        const v = off(x.line);
        out.unshift(v.copy(out[0].top - v.h));
      }
    }
    for (let k = 0; k < b.length; k++) {
      const x = b[k];
      if (x.line > last && !out.some((q) => q.line === x.line)) {
        const tail = out[out.length - 1];
        out.push(off(x.line).copy(tail.top + tail.h));
      }
    }
    return out;
  }

  static column(t: LyricTable, from: number, to: number, p: number, ppu: number,
    lines: string[] | null, next: string, ink: LyricInk): LyricColumn {
    const bb = LyricRows.blocks(t, to, lines, next, ink);
    let a = bb.list;
    let b = bb.list;
    let visA = bb.vis;
    if (from !== to) {
      const ab = LyricRows.blocks(t, from, lines, next, ink);
      visA = ab.vis;
      a = LyricRows.pair(ab.list, b, t, ink);
      b = LyricRows.pair(b, a, t, ink);
    }
    const half = Math.trunc(ONE / HALF);
    const ds: Span[] = [];
    const drawn = (line: number): Span => {
      for (let k = 0; k < ds.length; k++) {
        const d = ds[k];
        if ((d.fa !== null && d.fa.line === line) || (d.fb !== null && d.fb.line === line)) {
          return d;
        }
      }
      throw new Error('no span draws ' + line);
    };
    if (from === to) {
      for (let k = 0; k < b.length; k++) {
        const x = b[k];
        ds.push(new Span(x, x, x.top, x.h));
      }
    } else {
      for (let k = 0; k < a.length; k++) {
        const x = a[k];
        let y: LyricBlock | null = null;
        for (let j = 0; j < b.length; j++) {
          if (b[j].line === x.line) {
            y = b[j];
            break;
          }
        }
        if (y !== null) {
          ds.push(new Span(x, y, lerp(x.top, y.top, p), lerp(x.h, y.h, p)));
        }
      }
      let enter: Span | null = null;
      let nx: Span | null = null;
      for (let k = ds.length - 1; k >= 0; k--) {
        const d = ds[k];
        if (d.fb !== null && d.fb.line === to) {
          enter = d;
          break;
        }
      }
      for (let k = 0; k < ds.length; k++) {
        const d = ds[k];
        if (d.fb !== null && d.fb.line > to) {
          nx = d;
          break;
        }
      }
      if (enter !== null) {
        const e = enter as Span;
        const n = nx as Span | null;
        const held = n !== null && (n.fb as LyricBlock).top > (n.fa as LyricBlock).top;
        if (held) {
          for (let k = 0; k < ds.length; k++) {
            const d = ds[k];
            if ((d.fb as LyricBlock).line <= to) {
              continue;
            }
            const kk = p < half ? (d.fa as LyricBlock) : (d.fb as LyricBlock);
            d.held = true;
            d.top = kk.top;
            d.h = kk.h;
          }
        }
        let lim = 0;
        if (held) {
          const nn = n as Span;
          lim = p < half ? (nn.fa as LyricBlock).top : (nn.fb as LyricBlock).top;
        } else if (n !== null) {
          const nn = n as Span;
          lim = lerp((nn.fa as LyricBlock).top, (nn.fb as LyricBlock).top, p);
        } else {
          lim = t.bottom;
        }
        const ek = p < half ? (e.fa as LyricBlock) : (e.fb as LyricBlock);
        e.h = Math.min(e.top + ek.h, lim) - e.top;
      }
      for (let i = a.length - 1; i >= 0; i--) {
        const x = a[i];
        if (b.some((q) => q.line === x.line)) {
          continue;
        }
        const h = fxMul(x.h, ONE - p);
        const top = (i + 1 < a.length) ? drawn(a[i + 1].line).top - h : x.top;
        ds.push(new Span(x, null, top, h));
      }
      for (let i = 0; i < b.length; i++) {
        const y = b[i];
        if (a.some((q) => q.line === y.line)) {
          continue;
        }
        let top = y.top;
        if (i > 0) {
          const r = drawn(b[i - 1].line);
          top = r.top + r.h + (y.top - (b[i - 1].top + b[i - 1].h));
        }
        ds.push(new Span(null, y, top, fxMul(y.h, p)));
      }
    }
    const bottom = Math.max(visA, bb.vis);
    const colY0 = lyricEdge(t.top, ppu);
    const colY1 = lyricEdge(bottom, ppu);
    const roomY1 = lyricEdge(t.bottom, ppu);
    const base = (k: LyricBlock, slot: number): number =>
      t.baseline(k.pitch, t.role(k.big).size, slot, ppu);
    const rowsOf = (k: LyricBlock): number =>
      k.big ? Math.min(ink.rows(k.line, true), k.rows) : ink.rows(k.line, false);
    const draws: LyricDraw[] = [];
    for (let s = 0; s < ds.length; s++) {
      const d = ds[s];
      const fa = d.fa;
      const fb = d.fb;
      const change = fa !== null && fb !== null && fa.big !== fb.big;
      const swap = change || d.held;
      let ao = 0;
      let an = 0;
      let fo: LyricBlock | null = null;
      let fn: LyricBlock | null = null;
      if (fa !== null && fb !== null && !swap) {
        an = lerp(fa.alpha, fb.alpha, p);
        fn = fb;
      } else if (fa !== null && fb !== null) {
        ao = p < half ? fxMul(fa.alpha, ONE - HALF * p) : 0;
        an = p < half ? 0 : fxMul(fb.alpha, HALF * p - ONE);
        fo = fa;
        fn = fb;
      } else if (fa !== null) {
        ao = fxMul(fa.alpha, ONE - p);
        fo = fa;
      } else {
        an = fxMul((fb as LyricBlock).alpha, p);
        fn = fb;
      }
      let y0 = Math.max(colY0, lyricEdge(d.top, ppu));
      let y1 = Math.max(y0, Math.min(colY1, lyricEdge(d.top + d.h, ppu)));
      const grow = (k: LyricBlock): void => {
        const n = rowsOf(k);
        if (n === 0) {
          return;
        }
        const e = lyricEdge(d.top, ppu);
        if (e >= colY0 && e < colY1) {
          y0 = Math.max(colY0, Math.min(y0, base(k, d.top) - ink.top(k.line, k.big)));
        }
        if (d.h === k.h && lyricEdge(d.top + d.h, ppu) <= colY1 && (fa === null || fa.alpha > 0)) {
          const tail = base(k, d.top + (n - 1) * k.pitch) + ink.bottom(k.line, k.big, n - 1);
          y1 = Math.max(y1, Math.min(roomY1, tail));
        }
      };
      if (fo !== null && lyricAlpha(ao) > 0) {
        grow(fo);
      }
      if (fn !== null && lyricAlpha(an) > 0) {
        grow(fn);
      }
      const line = fb !== null ? fb.line : (fa as LyricBlock).line;
      draws.push(new LyricDraw(line, d.top, d.h, y0, y1,
        fo === null ? null : new LyricForm(fo, ao),
        fn === null ? null : new LyricForm(fn, an), change));
    }
    return new LyricColumn(draws, bottom);
  }
}
