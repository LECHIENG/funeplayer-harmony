// Ported 1:1 from kit/kit/.../kit/Thumb.kt (geometry half) (GPL-3.0-or-later).
//
// The scrollbar thumb: a small rounded bar down the right edge that appears while
// a list is moving and fades a second and a half after it stops. This file owns
// where the bar sits and how opaque it is; `ThumbFade` — the timing state machine
// — was ported earlier in `kit/np/ThumbFade.ets` and is re-exported from here so
// callers have one import.
//
// Fidelity notes.
//   * `thumbOf` is pure integer arithmetic. `len` and `y` both add `HALF` before
//     dividing, which rounds to nearest rather than truncating, and both use Long
//     intermediates so a long list cannot overflow. `Math.trunc` reproduces the
//     Long division; the operands are non-negative, so it equals floor.
//   * `scrolled.coerceIn(0L, room)` clamps before the multiplication. `room` is
//     positive here because the early return already rejected `content <= view`.
//   * `w = s.widthPx / ppu` is Float division, then `px(w - scrollbar_width, ppu)`
//     rounds. The port keeps that order: divide, subtract, scale, round.
//   * `ThumbRect` is a plain four-field holder; the original is a `class` with
//     `val`s and no equality, so the port is too.
//   * `thumbProps` maps "no thumb" to `(0, 0)` rather than null, because the
//     caller writes both numbers into a layer's translation and alpha.
//   * `listThumbOf` has two overloads — one taking a count and pitch, one taking a
//     `RowTrack` — because the two list kinds track scroll position differently.
//     The port names them apart: `listThumbOf` and `trackThumbOf`.

import { Edges } from './Edges';
import { Scale, px } from './Fonts';
import { Tok } from '../gen/Tok';
import { RowTrack } from './np/ThumbFade';

/** `HALF`: divisor used to round a division to nearest. */
const HALF = 2;

/** `ThumbRect`: the bar's four pixel edges. */
export class ThumbRect {
  readonly x0: number;
  readonly y0: number;
  readonly x1: number;
  readonly y1: number;

  constructor(x0: number, y0: number, x1: number, y1: number) {
    this.x0 = x0;
    this.y0 = y0;
    this.x1 = x1;
    this.y1 = y1;
  }
}

/**
 * `thumbOf(s, top, bottom, view, content, scrolled, ppu)`: where the thumb sits,
 * or null when there is nothing to scroll.
 *
 * `view` is how much the viewport shows, `content` how much there is, and
 * `scrolled` how far down the user is. The thumb's length is proportional to
 * `view / content`; its position is proportional to `scrolled` over the room left
 * to scroll.
 */
export function thumbOf(s: Scale, top: number, bottom: number, view: number, content: number,
  scrolled: number, ppu: number = s.ppu): ThumbRect | null {
  const t = bottom - top;
  const m = px(Tok.scrollbar_min, ppu);
  if (view <= 0 || content <= view || t - m <= px(1, ppu)) {
    return null;
  }
  const len = m + Math.trunc((Math.trunc((t - m) * view) + Math.trunc(content / HALF)) / content);
  const room = content - view;
  const sc = scrolled < 0 ? 0 : (scrolled > room ? room : scrolled);
  const y = top + Math.trunc((Math.trunc((t - len) * sc) + Math.trunc(room / HALF)) / room);
  const w = s.widthPx / ppu;
  return new ThumbRect(px(w - Tok.scrollbar_width, ppu), y, px(w, ppu), y + len);
}

/**
 * `listThumbOf(s, top, bottom, count, pitch, scrolled)`: the thumb for a list of
 * `count` rows at a fixed `pitch`.
 *
 * The viewport shows the whole band, so `view` is `bottom - top` and `content` is
 * the full list height.
 */
export function listThumbOf(s: Scale, top: number, bottom: number, count: number,
  pitch: number, scrolled: number): ThumbRect | null {
  return thumbOf(s, top, bottom, bottom - top, count * pitch, scrolled);
}

/**
 * `listThumbOf(s, top, bottom, t)`: the same, driven by a `RowTrack`.
 *
 * A `RowTrack` carries variable row heights, so the content height comes from
 * `topOf(count)` rather than a uniform pitch, and the offset is its scroll `q`.
 */
export function trackThumbOf(s: Scale, top: number, bottom: number,
  t: RowTrack): ThumbRect | null {
  return thumbOf(s, top, bottom, bottom - top, t.topOf(t.count), t.q);
}

/** `ThumbProps`: the layer's vertical offset and opacity. */
export class ThumbProps {
  readonly y: number;
  readonly alpha: number;

  constructor(y: number, alpha: number) {
    this.y = y;
    this.alpha = alpha;
  }
}

/**
 * `thumbProps(at, fade)`: the props for a thumb, or an invisible one when there
 * is no thumb to show.
 *
 * The caller writes `y` into a layer translation and `alpha` into its opacity, so
 * "no thumb" is `(0, 0)` — fully transparent at the top — rather than null.
 */
export function thumbProps(at: ThumbRect | null, fade: number): ThumbProps {
  return at == null ? new ThumbProps(0, 0) : new ThumbProps(at.y0, fade);
}

/**
 * `thumb(r, fade)`: the bar's colour alpha.
 *
 * The original draws a white rect at `scrollbar_alpha * fade`; the port returns
 * that product so a painter can apply it, since the drawing itself needs a
 * DrawScope.
 */
export function thumbAlpha(fade: number): number {
  return Tok.scrollbar_alpha * fade;
}

/** `ThumbRect` as an `Edges`, which is how a painter clips to the bar. */
export function thumbEdges(r: ThumbRect): Edges {
  return new Edges(r.x0, r.y0, r.x1, r.y1);
}
