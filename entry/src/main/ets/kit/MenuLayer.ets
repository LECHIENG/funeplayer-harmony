// Ported 1:1 from kit/kit/.../kit/MenuLayer.kt (state machine + pivot)
// (GPL-3.0-or-later).
//
// The menu overlay: a sheet that slides up from the bottom, or a dialog that
// scales in from the centre. Two things here are behaviour rather than painting:
//
//   * `dialogPivot` — the point a dialog scales around, half a pixel past centre
//     so the scaled content lands on the same pixel grid.
//   * `swipeDownClose` — the drag-to-dismiss gesture. It is a small state machine
//     with a subtle rule: a downward fling only closes the sheet when the gesture
//     never scrolled, never crossed the slop, started at the top, and the overlay
//     has not moved under it since the gesture began.
//
// Fidelity notes.
//   * `swipeDownClose` is ported as `SwipeClose`, an explicit state machine that
//     takes pointer samples. The original drives it from `awaitEachGesture`; the
//     port exposes `begin`/`sample`/`finish` so the decision can be replayed
//     without a pointer stream, and the real host calls the same three.
//   * The `motionSeq` capture is taken *before* `down()`, and every later test
//     compares `overlay.movedSeq <= seq`. So an overlay that moved after the
//     gesture began suppresses both the scroll branch and the close. The port
//     keeps the capture point.
//   * `low` tracks the highest point reached (smallest `y`), across both the
//     historical samples and the current one, and it persists after the gesture
//     ends because it is only used at release.
//   * `moved` is sticky: once `onY` reports it scrolled, the gesture can never
//     close, even if a later sample would not have scrolled.
//   * `atTop` and `scrolled()` are read once — `atTop` at begin, `scrolled()` at
//     release — so a list that scrolls back to the top mid-gesture still counts as
//     scrolled.
//   * The release test's order is `movedSeq <= seq`, then `atTop`, then `!moved`,
//     then `!scrolled()`, then `y0 - low <= slop.slop`, then `swiped`. Every term
//     is a guard, so the order only matters for short-circuiting the callbacks;
//     `scrolled()` is only called when the earlier terms pass, which the port keeps.
//   * `begin` returning false means the gesture is ignored entirely: no `down()`,
//     no `end()`. The original's `return@awaitEachGesture` does the same.
//   * `end()` runs in a `finally`, so it is called even when the pointer stream
//     breaks early. The port calls it from `finish` and from `abort`.
//   * The drawing half (`faded`, `menuLayer`, `MenuOverlay`, `sheetDrag`) is not
//     here; it needs a DrawScope, a Paint layer, and the Compose pointer plumbing.

import { Scale } from './Fonts';
import { Slop, Swipe } from './touch/Gesture';
import { Overlay, motionSeq } from './motion/Motion';

/** `HALF`: the divisor for the dialog pivot. */
const HALF = 2;
/** `PX_CENTRE`: the half-pixel nudge that puts scaled content on the pixel grid. */
const PX_CENTRE = 0.5;

/**
 * `dialogPivot(w, h)`: the point a dialog scales around.
 *
 * Half the surface plus half a pixel in each direction, so a scale about it keeps
 * the content centred on whole pixels rather than straddling a boundary.
 */
export function dialogPivot(w: number, h: number): number[] {
  return [Math.trunc(w / HALF) + PX_CENTRE, Math.trunc(h / HALF) + PX_CENTRE];
}

/**
 * `SwipeClose`: the drag-to-dismiss decision machine.
 *
 * The host calls `begin` on the first down; if it returns false the gesture is
 * ignored and `begin` has had no side effects. Otherwise the host feeds every
 * pointer event's `y` samples to `sample` and calls `finish` on release, which
 * returns whether the sheet should close. `abort` is the `finally` path.
 *
 * The callbacks mirror the original's closures:
 *   * `down()` runs once at begin.
 *   * `atTop()` is read once at begin.
 *   * `scrolled()` is read once at release, and only if the earlier guards pass.
 *   * `onY(y0, y)` reports whether a sample scrolled the list; a true result makes
 *     the gesture permanently non-closing.
 *   * `close()` runs when the gesture decides to dismiss.
 *   * `end()` runs once, on either path.
 */
export class SwipeClose {
  private readonly overlay: Overlay;
  private readonly slop: () => Slop;
  private readonly now: () => number;
  private readonly down: () => void;
  private readonly top: () => boolean;
  private readonly scrolled: () => boolean;
  private readonly close: () => void;
  private readonly end: () => void;
  private readonly onY: (y0: number, y: number) => boolean;

  /** The sequence captured before `down()`; later comparisons use `<=`. */
  private seq: number = 0;
  private x0: number = 0;
  private y0: number = 0;
  private low: number = 0;
  private moved: boolean = false;
  private atTop: boolean = false;
  private live: boolean = false;

  constructor(overlay: Overlay, slop: () => Slop, now: () => number, down: () => void,
    top: () => boolean, scrolled: () => boolean, close: () => void,
    end: () => void, onY: (y0: number, y: number) => boolean) {
    this.overlay = overlay;
    this.slop = slop;
    this.now = now;
    this.down = down;
    this.top = top;
    this.scrolled = scrolled;
    this.close = close;
    this.end = end;
    this.onY = onY;
  }

  /** `low`: the highest point reached (the smallest `y`), for the release test. */
  get lowest(): number {
    return this.low;
  }

  /** `moved`: whether any sample scrolled the list. */
  get didMove(): boolean {
    return this.moved;
  }

  /** `seq`: the motion sequence captured at begin. */
  get captured(): number {
    return this.seq;
  }

  /** Whether the gesture was accepted (i.e. `begin` did not return early). */
  get active(): boolean {
    return this.live;
  }

  /**
   * `begin(x0, y0)`: start a gesture; returns false when it must be ignored.
   *
   * The original returns early — before `down()` and before `end()` would be
   * armed — when the overlay is closing or already moving. The port does the same
   * and leaves `live` false, so `finish`/`abort` are no-ops.
   */
  begin(x0: number, y0: number): boolean {
    if (this.overlay.closing || this.overlay.moving(this.now())) {
      this.live = false;
      return false;
    }
    this.seq = motionSeq();
    this.down();
    this.atTop = this.top();
    this.x0 = x0;
    this.y0 = y0;
    this.low = y0;
    this.moved = false;
    this.live = true;
    return true;
  }

  /**
   * `sample(ys, x, y, pressed)`: feed one pointer event.
   *
   * `ys` are the event's historical `y` values in order, followed by the current
   * `y`; the original walks them all. Returns whether the loop should stop (the
   * pointer was released, or the event is missing the tracked pointer).
   */
  sample(ys: number[], x: number, y: number, pressed: boolean): boolean {
    if (!this.live) {
      return true;
    }
    for (let i = 0; i < ys.length; i++) {
      const yy = ys[i];
      this.low = Math.min(this.low, yy);
      if (this.overlay.movedSeq <= this.seq && this.onY(this.y0, yy)) {
        this.moved = true;
      }
    }
    if (!pressed) {
      const swiped = this.slop().swipeDownOf(Math.fround(x - this.x0),
        Math.fround(y - this.y0)) === Swipe.Down;
      if (this.overlay.movedSeq <= this.seq && this.atTop && !this.moved && !this.scrolled()
        && Math.fround(this.y0 - this.low) <= this.slop().slop && swiped) {
        this.close();
      }
      return true;
    }
    return false;
  }

  /**
   * `finish()`: the `finally` path. Runs `end()` once if the gesture was accepted.
   *
   * The original's `finally` runs even when the loop breaks on a missing pointer,
   * so the host calls this from both the release path and any early exit.
   */
  finish(): void {
    if (!this.live) {
      return;
    }
    this.live = false;
    this.end();
  }

  /** `abort()`: an alias for `finish`, named for the early-exit case. */
  abort(): void {
    this.finish();
  }
}
