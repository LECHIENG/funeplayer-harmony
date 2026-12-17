// Ported 1:1 from kit/screens/.../music/artist/ArtistPaint.kt's `detailRing`
// and ArtistModel.kt's `RingLook` (GPL-3.0-or-later).
//
// The three detail rings (play / add / shuffle) the album and artist pages put
// between the header block and the rows. The original keeps them in the artist
// package because both pages draw them; this port has no artist page yet, so the
// shared half lives here on its own.
//
// Fidelity notes.
//   * `rec` (the transition recorder) and the `GridRecord` halo edges are
//     dropped, as everywhere else in this port: the halo itself is still drawn
//     by `ringPress`, only the recorded edges are not.
//   * `Offset(cx, cy)` and the `Float` diameter/stroke become the port's
//     `drawRing` / `drawGlyph` arguments, which take the same centre and sizes.

import { drawing } from '@kit.ArkGraphics2D';
import { Glyph } from '../../../../gen/Glyphs';
import { Scale, px } from '../../../Fonts';
import { drawGlyph, drawRing } from '../../../GlyphDraw';
import { Inks, ringPress } from '../../../np/NpDraw';
import { Tok } from '../../../../gen/Tok';

/** `ArtistGeo.RING_HALF` (ArtistModel.kt:125). */
export const RING_HALF: number = 2;

/** `RingLook` — ArtistModel.kt:162: one ring's focus and press level. */
export class RingLook {
  readonly focused: boolean;
  readonly lit: number;

  constructor(focused: boolean, lit: number) {
    this.focused = focused;
    this.lit = lit;
  }

  /** `copy(lit = ...)`. */
  withLit(lit: number): RingLook {
    return new RingLook(this.focused, lit);
  }
}

/**
 * `detailRing` — ArtistPaint.kt:93-113: one ring, its glyph and its press halo.
 *
 * The focused ring is drawn with `Tok.ringStrokeFocused` at full alpha, the
 * others with `Tok.ringStrokeIdle` at `Tok.alpha_mid`; `a` is the caller's fade.
 */
export function detailRing(canvas: drawing.Canvas, inks: Inks, g: Glyph, cx: number, cy: number,
  d: number, l: RingLook, s: Scale, a: number = 1): void {
  const stroke: number = px(l.focused ? Tok.ringStrokeFocused : Tok.ringStrokeIdle, s.stdPpu);
  const al: number = (l.focused ? Tok.alpha_full : Tok.alpha_mid) * a;
  if (l.lit > 0) {
    ringPress(canvas, inks, d, stroke, cx, cy, l.lit, a);
  }
  drawRing(canvas, inks.pen, cx, cy, d, stroke, al);
  drawGlyph(canvas, inks.brush, inks.pen, g, cx, cy, d / RING_HALF, al);
}
