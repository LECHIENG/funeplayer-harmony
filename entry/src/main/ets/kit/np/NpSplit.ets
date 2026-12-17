// Ported 1:1 from kit/screens/.../nowplaying/NpSplit.kt (GPL-3.0-or-later).
//
// Fidelity notes. `ux`/`uy` divide by `g.p` in Float and `holds` compares the
// result against the `from`/`to` bounds, so each boundary is frounded the way
// Kotlin's Float arithmetic rounds it. `npFlat` uses the Float infinities, which
// compare correctly against every finite `u`.
//
// The fold case (NpSplit.of) builds two Scales from a folded window. It is
// ported in full, including the `bar > lg.bar.y0` rejection, because that is
// what decides whether a folded device shows one page or two.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../gen/Tok';
import { Insets, Nav, Scale, Surface, Window } from '../Fonts';
import { scale } from '../Scale';
import { NpLayout } from './NpLayout';

/**
 * `NpPart` from NpSplit.kt, as a constant set.
 *
 * An enum would be the natural shape, but this file also runs under Node's
 * strip-only TypeScript, which does not lower enums — and ArkTS rejects an
 * untyped object literal.
 */
export class NpPart {
  static readonly Status: number = 0;
  static readonly Back: number = 1;
  static readonly Top: number = 2;
  static readonly Art: number = 3;
  static readonly Mark: number = 4;
  static readonly Times: number = 5;
  static readonly Title: number = 6;
  static readonly Rings: number = 7;
}

export const NP_PART_NAMES: string[] = ['Status', 'Back', 'Top', 'Art', 'Mark', 'Times', 'Title', 'Rings'];

/** `NP_PARTS`, `NP_UPPER`, `NP_LOWER` as bit masks over the NpPart values. */
export const NP_PARTS = 0xFF;
export const NP_UPPER = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4);
export const NP_LOWER = (1 << 5) | (1 << 6) | (1 << 7);

function f(v: number): number {
  return Math.fround(v);
}

function bits(v: number): number {
  const d = new DataView(new ArrayBuffer(4));
  d.setFloat32(0, v);
  return d.getUint32(0);
}

export class NpHalf {
  readonly g: NpLayout;
  readonly x: number;
  readonly y: number;
  readonly dy: number;
  /** A bit mask over `NpPart`, as `Set<NpPart>` in Kotlin. */
  readonly parts: number;
  readonly from: number;
  readonly to: number;
  readonly flat: boolean;
  readonly clip: number;

  constructor(g: NpLayout, x: number, y: number, dy: number, parts: number, from: number,
    to: number, flat: boolean = false) {
    this.g = g;
    this.x = x;
    this.y = y;
    this.dy = dy;
    this.parts = parts;
    this.from = from;
    this.to = to;
    this.flat = flat;
    this.clip = g.s.heightPx - dy;
  }

  ux(wx: number): number {
    return f(f(f(wx) - f(this.x)) / f(this.g.p));
  }

  uy(wy: number): number {
    return f(f(f(wy) - f(this.y) + f(this.dy)) / f(this.g.p));
  }

  holds(wx: number, wy: number): boolean {
    if (wx < this.x || wx >= this.x + this.g.s.widthPx || wy < this.y || wy >= this.y + this.clip) {
      return false;
    }
    const u = this.uy(wy);
    return u >= this.from && u < this.to;
  }

  ringHolds(wx: number, wy: number): boolean {
    const r = this.g.ringRect;
    const lx = wx - this.x;
    const ly = wy - this.y + this.dy;
    return (this.parts & (1 << NpPart.Back)) !== 0
      && lx >= r.x0 && lx < r.x1 && ly >= r.y0 && ly < r.y1;
  }
}

/** `npFlat` from NpSplit.kt. */
export function npFlat(g: NpLayout): NpHalf {
  return new NpHalf(g, 0, 0, 0, NP_PARTS, -Infinity, Infinity, true);
}

/** `List<NpHalf>.at`: the half under the point, or the one whose back ring is. */
export function halvesAt(halves: NpHalf[], wx: number, wy: number): NpHalf | null {
  for (let i = 0; i < halves.length; i++) {
    if (halves[i].holds(wx, wy)) {
      return halves[i];
    }
  }
  for (let i = 0; i < halves.length; i++) {
    if (halves[i].ringHolds(wx, wy)) {
      return halves[i];
    }
  }
  return null;
}

/** `List<NpHalf>.holding`: the first half that contains `p`. */
export function halvesHolding(halves: NpHalf[], p: number): NpHalf {
  for (let i = 0; i < halves.length; i++) {
    if ((halves[i].parts & (1 << p)) !== 0) {
      return halves[i];
    }
  }
  throw new Error(`no half holds ${NP_PART_NAMES[p]}`);
}

/** `NpSplit` from NpSplit.kt. */
export class NpSplit {
  readonly upper: NpHalf;
  readonly lower: NpHalf;
  readonly halves: NpHalf[];

  constructor(upper: NpHalf, lower: NpHalf) {
    this.upper = upper;
    this.lower = lower;
    this.halves = [upper, lower];
  }

  /**
   * `NpSplit.of`: the two halves of a folded window, or null when the fold does
   * not leave room for the lower half's progress bar.
   */
  static of(w: Window, nav: Nav, foldTop: number, foldBottom: number, left: number): NpSplit | null {
    if (foldTop <= 0 || foldBottom >= w.heightPx) {
      return null;
    }
    const n = w.navigationBars;
    const c = w.cutout;
    const up = scale(
      new Window(w.widthPx, foldTop, w.statusBars, new Insets(n.left, 0, n.right, 0),
        w.systemGestures, new Insets(c.left, c.top, c.right, 0), emptyInsets()),
      nav, Surface.NowPlaying);
    const low = scale(
      new Window(w.widthPx, w.heightPx - foldBottom, emptyInsets(), new Insets(n.left, 0, n.right, 0),
        w.systemGestures, new Insets(c.left, 0, c.right, c.bottom), emptyInsets()),
      nav, Surface.NowPlaying);    const ug = new NpLayout(up);
    const lg = new NpLayout(low);
    const bar = nav === Nav.Buttons ? n.bottom : 0;
    if (bar > lg.bar.y0) {
      return null;
    }
    const upper = new NpHalf(ug, up.left - left, 0, 0, NP_UPPER, -Infinity,
      up.board.npArtTop + up.board.npArt);
    const lower = new NpHalf(lg, low.left - left, foldBottom, bar, NP_LOWER,
      low.board.npArtTop + low.board.npArt, Infinity);
    return new NpSplit(upper, lower);
  }
}

function emptyInsets(): Insets {
  return new Insets(0, 0, 0, 0);
}

/** `Half.from` / `Half.to` as raw bits, for the differential dump. */
export function halfBits(h: NpHalf): string {
  const names: string[] = [];
  for (let i = 0; i < NP_PART_NAMES.length; i++) {
    if ((h.parts & (1 << i)) !== 0) {
      names.push(NP_PART_NAMES[i]);
    }
  }
  names.sort();
  return `HALF x=${h.x} y=${h.y} dy=${h.dy} clip=${h.clip} flat=${h.flat} parts=${names.join(',')}`
    + ` from=${bits(h.from)} to=${bits(h.to)}`;
}

/**
 * `npHalf` from NpSplit.kt: the half's own translate + clip, then `body`.
 *
 * A flat half draws in page space untouched. A split half translates to its
 * origin, clips to the part of the screen it occupies, then translates back up
 * by its scroll offset — so a half that scrolls past the fold clips instead of
 * bleeding into the other half.
 */
export function npHalf(canvas: drawing.Canvas, h: NpHalf, body: () => void): void {
  if (h.flat) {
    body();
    return;
  }
  canvas.save();
  canvas.translate(f(h.x), f(h.y));
  const r: common2D.Rect = { left: 0, top: 0, right: f(h.g.s.widthPx), bottom: f(h.clip) };
  canvas.clipRect(r, drawing.ClipOp.INTERSECT, true);
  canvas.translate(0, f(-h.dy));
  body();
  canvas.restore();
}
