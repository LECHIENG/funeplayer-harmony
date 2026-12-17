// Ported 1:1 from kit/kit/.../kit/Focus.kt (GPL-3.0-or-later).
//
// Focus keeps a list's keyboard focus on a row that is actually on screen. It is
// pure arithmetic plus a two-leg animation:
//
//   * `focusAfterScrollFlat` / `focusAfterScrollTrack` — the two Kotlin
//     overloads, split into distinct names because ArkTS has no overloading.
//     Both answer "which row should own focus after the list scrolled", either
//     keeping the row when it is still inside the visible band, or picking the
//     row nearest the edge that was crossed.
//   * `scrollInto` — the inverse: what offset makes `[top, top+extent)` visible.
//   * `FocusTrack` — the focused row plus the cross-fade between the old and the
//     new row, held in two `Leg`s (`into` and `out`) that share one duration.
//
// Fidelity notes.
//   * `LONG_AGO` is `Long.MIN_VALUE shr 1`, i.e. `-4611686018427387904`. Kotlin's
//     `shr` on a `Long` takes an `Int` shift count, so this is an arithmetic
//     shift of the sign bit, not `>>> 1`. In JS the value is a double but it is
//     exactly representable, so `now - LONG_AGO` stays exact for any `now` a
//     frame clock can produce.
//   * `focusAfterScroll` over a flat triple is `Long` arithmetic throughout:
//     `(band + pitch - 1) / pitch` and `(off + view) / pitch` are integer
//     divisions that floor toward zero, and every input here is non-negative, so
//     `Math.floor` is the same thing. `Math.trunc` is used to mirror the Kotlin
//     `toInt()` truncation explicitly.
//   * `scrollInto`'s first branch is a `when` with three arms; the first arm is a
//     disjunction of two conditions and the value it yields is a nested `if`.
//   * `FocusTrack.set` reads `into.at(now - intoAt)` *before* overwriting
//     `prev`/`out`/`into`, so the outgoing leg starts from wherever the incoming
//     one had reached. Reordering those lines changes the result.
//   * `set` with `animate === false` sets `intoAt`/`outAt` to `LONG_AGO`, which
//     makes `animating` false for those legs until the next animated `set`.
//   * `unpress` returns `count > 0`, not "did the row change": the row may
//     already be at `kept`, in which case `set` is a no-op but the two legs are
//     still reset and `revision` still bumps.
//
// Proven-equivalent details (each was mutated and survived 26,091 assertions;
// the proof is in `tools/mut_focus.py`'s EQUIVALENT table, so they are kept as
// written rather than "simplified"):
//   * `top < band` / `top <= band` at the `pick` sites cannot differ, because
//     reaching `pick` with `first !== last` requires both `pitch > view` (to
//     fail the early return at equality) and `view > ~2*pitch` (to separate
//     `first` from `last`).
//   * `Math.min(Math.max(off, 0), collapse)` in the band is redundant for
//     `RowTrack` input, whose `q` is already clamped to `[0, max]`.
//   * `scrollInto`'s far arm with `>=` yields `o`, i.e. the else-arm's value, on
//     the one input where the comparison differs.
//   * `intoAt` and `outAt` are only ever written together, so `rowAlpha`'s
//     outgoing leg could read either stamp; `outAt` is redundant in the original.
//   * `unpress` overwrites both legs with zero-duration ones, so whether it
//     animates the `set` is unobservable.
//   * `animating`'s two disjuncts compare the same numbers (`end === a` and
//     `intoAt === outAt` for every `set`), so either alone is enough.

import { Leg, lerp } from './motion/Motion';
import { RowTrack } from './np/ThumbFade';
import { Tok } from '../gen/Tok';

/** `LONG_AGO`: `Long.MIN_VALUE shr 1`, the "this leg finished long ago" stamp. */
const LONG_AGO = -4611686018427387904;

/** `HALF` is unused by Focus; kept out so the module has no dead constants. */

/**
 * `focusAfterScroll(row, count, off, view, pitch, collapse)` — the flat form.
 *
 * Keeps `row` when its band `[row*pitch, row*pitch + pitch)` sits inside
 * `[off - collapse, off + view)`; otherwise takes the first row at or below the
 * band start when the row scrolled off the top, and the last row that is fully
 * visible when it scrolled off the bottom.
 */
export function focusAfterScrollFlat(row: number, count: number, off: number, view: number,
  pitch: number, collapse: number = 0): number {
  if (count === 0) {
    return row;
  }
  const top = row * pitch;
  const band = off - Math.min(Math.max(off, 0), collapse);
  if (top >= band && top + pitch <= off + view) {
    return row;
  }
  const first = Math.trunc((band + pitch - 1) / pitch);
  const last = Math.max(first, Math.trunc((off + view) / pitch) - 1);
  const pick = top < band ? first : last;
  return Math.min(Math.max(pick, 0), count - 1);
}

/**
 * `focusAfterScroll(row, t, collapse)` — the `RowTrack` form.
 *
 * `collapse` defaults to `t.collapse ? t.above : 0` in Kotlin; ArkTS cannot
 * default a parameter from another parameter, so the sentinel `-1` means
 * "derive it".
 */
export function focusAfterScrollTrack(row: number, t: RowTrack, collapse: number = -1): number {
  if (t.count === 0) {
    return row;
  }
  const c = collapse < 0 ? (t.collapse ? t.above : 0) : collapse;
  const band = t.q - Math.min(Math.max(t.q, 0), c);
  const end = t.q + t.view;
  if (t.topOf(row) >= band && t.topOf(row + 1) <= end) {
    return row;
  }
  const at = t.rowAt(band);
  const first = t.topOf(at) < band ? at + 1 : at;
  const last = Math.max(first, t.rowAt(end) - 1);
  const pick = t.topOf(row) < band ? first : last;
  return Math.min(Math.max(pick, 0), t.count - 1);
}

/**
 * `scrollInto(top, extent, t, off, firstDocks)`: the offset that brings
 * `[top, top + extent)` into view, clamped to the track's extent.
 *
 * The first arm fires when the top scrolled above the band start (or when the
 * list is scrolled but `top` is 0 and the first row is not allowed to dock).
 * Its value is a nested `if`: `top + collapse` normally, but 0 when `top` is 0
 * and the first row is not docking.
 */
export function scrollInto(top: number, extent: number, t: RowTrack, off: number = -1,
  firstDocks: boolean = false): number {
  const o = off < 0 ? t.q : off;
  const collapse = t.collapse ? t.above : 0;
  let want: number;
  if (top < o - Math.min(Math.max(o, 0), collapse) || (top === 0 && o > 0 && !firstDocks)) {
    want = (top !== 0 || firstDocks) ? top + collapse : 0;
  } else if (top + extent > o + t.view) {
    want = top + extent - t.view;
  } else {
    want = o;
  }
  return Math.min(Math.max(want, 0), t.max);
}

/** `FocusTrack`: the focused row and the cross-fade between rows. */
export class FocusTrack {
  /** `revision`: bumped on every real change, so a composable can key on it. */
  revision: number = 0;
  /** `row`: the row that owns focus. */
  row: number = 0;
  private prev: number = -1;
  private into: Leg = new Leg(1, 1, 0, 0);
  private intoAt: number = 0;
  private out: Leg = new Leg(0, 0, 0, 0);
  private outAt: number = 0;
  private kept: number = -1;

  /** `attach()`: a new list, so start over at row 0 with no animation. */
  attach(): void {
    this.revision++;
    this.row = 0;
    this.prev = -1;
    this.kept = -1;
    this.into = new Leg(1, 1, 0, 0);
    this.out = new Leg(0, 0, 0, 0);
  }

  /**
   * `rowAlpha(r, now, focused, other)`: the alpha of row `r`.
   *
   * The incoming row fades `other -> focused` on `into`; the outgoing row fades
   * `focused -> other` on `out` (whose `from` is wherever `into` had reached).
   */
  rowAlpha(r: number, now: number, focused: number, other: number): number {
    if (r === this.row) {
      return lerp(other, focused, this.into.at(now - this.intoAt));
    }
    if (r === this.prev) {
      return lerp(other, focused, this.out.at(now - this.outAt));
    }
    return other;
  }

  /**
   * `set(r, count, now, animate)`: move focus to `r`.
   *
   * A no-op when `count` is 0 or the row is unchanged. The outgoing leg starts
   * from `into.at(now - intoAt)`, i.e. from wherever the previous fade had got
   * to, so an interrupted fade does not snap.
   */
  set(r: number, count: number, now: number, animate: boolean): void {
    this.kept = -1;
    if (count === 0) {
      return;
    }
    const to = Math.min(Math.max(r, 0), count - 1);
    if (to === this.row) {
      return;
    }
    this.revision++;
    const a = animate ? Tok.motion_focusAlpha : 0;
    const at = animate ? now : LONG_AGO;
    const was = this.into.at(now - this.intoAt);
    this.prev = this.row;
    this.out = new Leg(was, 0, 0, a);
    this.outAt = at;
    this.into = new Leg(0, 1, 0, a);
    this.intoAt = at;
    this.row = to;
  }

  /** `setUnpress(r)`: remember where to snap back to after a press. */
  setUnpress(r: number): void {
    this.kept = r;
  }

  /** `dropUnpress()`: forget the snap-back target. */
  dropUnpress(): void {
    this.kept = -1;
  }

  /**
   * `unpress(count, now)`: snap focus back to the remembered row.
   *
   * Returns `count > 0`, matching the original, and bumps `revision` even when
   * the row did not move — the legs are reset either way.
   */
  unpress(count: number, now: number): boolean {
    if (this.kept < 0) {
      return false;
    }
    this.set(this.kept, count, now, false);
    this.into = new Leg(1, 1, 0, 0);
    this.out = new Leg(0, 0, 0, 0);
    this.revision++;
    return count > 0;
  }

  /** `afterScroll(count, off, view, pitch, now)`: re-home focus after a scroll. */
  afterScroll(count: number, off: number, view: number, pitch: number, now: number): void {
    this.set(focusAfterScrollFlat(this.row, count, off, view, pitch), count, now, false);
  }

  /** `afterScroll(t, now)`: the `RowTrack` form. */
  afterScrollTrack(t: RowTrack, now: number): void {
    this.set(focusAfterScrollTrack(this.row, t), t.count, now, false);
  }

  /** `animating(now)`: is either leg still running? */
  animating(now: number): boolean {
    return now - this.intoAt < this.into.end || now - this.outAt < this.out.end;
  }
}
