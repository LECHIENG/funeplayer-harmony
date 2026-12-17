// Ported 1:1 from kit/kit/.../kit/Tiles.kt (geometry half) (GPL-3.0-or-later).
//
// A "box" tile is the placeholder a collection or playlist shows when it has no
// art: a hairline inset ring plus the item's name wrapped into its bottom corner.
// Everything here decides where those two things go; the drawing itself needs a
// text measurer and a DrawScope and lives elsewhere, exactly as in the original.
//
// Fidelity notes.
//   * `placed64(width, track64) = pen64(width) - track64`. `pen64(Float)` is the
//     single-argument overload that rounds an already-computed pixel width, so
//     the port calls `pen64Px`, not `pen64(u, ppu)`. Getting this wrong scales
//     the caption by ppu a second time — the same trap as `Layout.row`.
//   * `Tiles.pitch(role)` is `captionPitch * fx(role.size) / libSize`, all Long
//     integer arithmetic. Kotlin's Long division truncates toward zero and the
//     operands are positive, so `Math.trunc` reproduces it; the two multiplications
//     are kept in that order because truncation is not associative.
//   * `captionBase`, `captionPitch` and `libSize` are `fx(...)` of Float tokens,
//     i.e. fixed point with 16 fractional bits, computed once. They are read from
//     `fx` at construction, so the port does the same.
//   * `base(t, i, rows, role, ppu)` delegates to the Long overload with
//     `pitch(role)` and `fx(ppu)`. `fx(ppu)` matters: `px64` takes a Long ppu.
//   * `inner` insets by `px(boxInset + boxLine / HALF, ppu)`, where `boxLine / HALF`
//     is Float division of 1 by 2.
//   * `line(t, ppu)` is exactly `Rows.insetRing(t, boxInset, boxLine, ppu)`.
//   * `BoxInk.x(w)` picks the pen position: right-to-left lays the word out
//     `placed64(w.width, track64)` to the left of `x64`; left-to-right starts at
//     `x64`. `penPx` converts back to a Float pixel.
//   * `boxInk` (Tiles.kt:51-65) wraps the name through the ported `wrapRanges` /
//     `nextCluster` / `textWidth` and the ported `Bidi`, so a box tile's caption
//     breaks exactly where the original breaks it.

import { Edges } from './Edges';
import { Role, px, fx, px64, cased, Case } from './Fonts';
import { pen64, pen64Px, penPx } from './Layout';
import { Rows } from './Rows';
import { Word, word, textWidth } from './text/Words';
import type { TextFace } from './text/Words';
import type { Cover } from './text/Words';
import { Bidi, DIRECTION_DEFAULT_LEFT_TO_RIGHT, DIRECTION_LEFT_TO_RIGHT, DIRECTION_RIGHT_TO_LEFT } from './text/Bidi';
import { wrapRanges, nextCluster } from './Wrap';
import { Tok } from '../gen/Tok';

/** `HALF`: divisor used to centre a stroke on an edge. */
const HALF = 2;

/** `BoxInk`: a box tile's wrapped caption, ready to draw. */
export class BoxInk {
  readonly lines: Word[];
  readonly rtl: boolean;
  readonly x64: number;
  readonly pitch: number;
  readonly ppu: number;
  readonly track64: number;

  constructor(lines: Word[], rtl: boolean, x64: number, pitch: number, ppu: number,
    track64: number) {
    this.lines = lines;
    this.rtl = rtl;
    this.x64 = x64;
    this.pitch = pitch;
    this.ppu = ppu;
    this.track64 = track64;
  }

  /** `x(w)`: where this word's pen starts, honouring the writing direction. */
  x(w: Word): number {
    return this.rtl ? penPx(this.x64 - Tiles.placed64(w.width, this.track64)) : penPx(this.x64);
  }
}

export class Tiles {
  private constructor() {}

  /** `placed64(width, track64)`: a pixel width in pen units, less tracking. */
  static placed64(width: number, track64: number): number {
    return pen64Px(width) - track64;
  }

  /** `inner(t, ppu)`: the box's rect, inset past its hairline. */
  static inner(t: Edges, ppu: number): Edges {
    const g = px(Tok.boxInset + Tok.boxLine / HALF, ppu);
    return new Edges(t.x0 + g, t.y0 + g, t.x1 - g, t.y1 - g);
  }

  /** `captionBase`: `fx(boxInset) + fx(boxCaptionBase)`, in pen units. */
  private static readonly captionBase: number = fx(Tok.boxInset) + fx(Tok.boxCaptionBase);
  /** `captionPitch`: `fx(boxCaptionPitch)`, in pen units. */
  private static readonly captionPitch: number = fx(Tok.boxCaptionPitch);
  /** `libSize`: `fx(type_boxCaptionLib_size)`, the caption's reference size. */
  private static readonly libSize: number = fx(Tok.type_boxCaptionLib_size);

  /**
   * `pitch(role)`: the distance between caption lines, in pen units.
   *
   * `captionPitch * fx(role.size) / libSize`, all Long. The order is kept because
   * the intermediate truncation is observable.
   */
  static pitch(role: Role): number {
    return Math.trunc(Math.trunc(Tiles.captionPitch * fx(role.size)) / Tiles.libSize);
  }

  /** `base(t, i, rows, role, ppu)`: the baseline of caption row `i`, as pixels. */
  static base(t: Edges, i: number, rows: number, role: Role, ppu: number): number {
    return Tiles.base64(t, i, rows, Tiles.pitch(role), fx(ppu));
  }

  /** `base(t, i, rows, pitch, ppu)`: the same, with the pitch already resolved. */
  static base64(t: Edges, i: number, rows: number, pitch: number, ppu: number): number {
    return t.y1 - px64(Tiles.captionBase + (rows - 1 - i) * pitch, ppu);
  }

  /** `line(t, ppu)`: the four bars of the box's inset ring. */
  static line(t: Edges, ppu: number): Edges[] {
    return Rows.insetRing(t, Tok.boxInset, Tok.boxLine, ppu);
  }
}

/**
 * `boxInk` — Tiles.kt:51-65. The name, cased and wrapped to the box's inner
 * width, broken into at most `lines` rows anchored at the bottom-left (or
 * bottom-right when the text's base direction is RTL).
 */
export function boxInk(name: string, role: Role, style: TextFace, regular: TextFace,
  t: Edges, lines: number, ppu: number, covers: Cover | null, hanMinPx: number): BoxInk {
  const text = cased(name, role.cased);
  const rtl = text.length > 0 && !new Bidi(text, DIRECTION_DEFAULT_LEFT_TO_RIGHT).baseIsLeftToRight();
  const inset64 = pen64(Tok.boxInset + Tok.boxCaptionX, ppu);
  const x64 = rtl ? pen64Px(t.x1) - inset64 : pen64Px(t.x0) + inset64;
  const track64 = pen64(role.tracking, ppu);
  if (text.length === 0 || lines <= 0) {
    return new BoxInk([], rtl, x64, 0, 0, track64);
  }
  const inner = Tiles.inner(t, ppu);
  const avail = rtl ? x64 - pen64Px(inner.x0) : pen64Px(inner.x1) - x64;
  const base = rtl ? DIRECTION_RIGHT_TO_LEFT : DIRECTION_LEFT_TO_RIGHT;
  const width = textWidth(role.cased, style, regular, covers, hanMinPx, base);
  const rows = wrapRanges(text, avail, lines,
    (b: number, e: number): number => e > b ? Tiles.placed64(width(text.substring(b, e)), track64) : 0,
    (p: number, e: number): number => nextCluster(text, p, e));
  const words: Word[] = [];
  for (let i = 0; i < rows.length; i++) {
    const r = rows[i];
    const end = i === rows.length - 1 ? text.length : r[1];
    words.push(word(text.substring(r[0], end), role.cased, style, regular, covers, hanMinPx, base));
  }
  return new BoxInk(words, rtl, x64, Tiles.pitch(role), fx(ppu), track64);
}
