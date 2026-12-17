// Ported 1:1 from kit/kit/.../kit/scrub/Scrub.kt and
// kit/kit/.../kit/scrub/EdgeScrub.kt (GPL-3.0-or-later).
//
// What is here: `ScrubZone`, `Scrub<T>` and the `Modifier.edgeScrub` gesture. The
// gesture is a state object the host drives with `down` / `move` / `up` / `cancel`
// instead of `awaitEachGesture` / `awaitPointerEvent`, because the shell has one
// input gate and no pointer-input coroutine to suspend in.
//
// What is not ported, and why:
//   * `systemGestureExclusion { ... }` — the rect that keeps the system back
//     gesture off the band is a Compose modifier with no ArkUI equivalent on a
//     canvas, so the band exists only as the gesture's own zone.
//   * `Platform.exclusionCapPx(density)` — it only narrows that exclusion rect
//     (`.lowest(cap)`), never the zone or the band the gesture itself reads.
//   * `haptic.performHapticFeedback(SegmentFrequentTick)` — the port has no
//     haptic channel, so a bucket change only calls `onBucket`.
//   * `pointerInput(bandPx, slopPx, reachPx, arbiter, layer)`'s restart keys: the
//     host builds one scrub per press, so there is nothing to restart.
//   * `arbiter.modal > layer` — the port's `Arbiter` has no modal bookkeeping
//     (see its header), so the host answers `covered` from the stack's overlay.
//
// Fidelity notes.
//   * Every Float in the original is `Math.fround`ed here, as Gesture.ets does:
//     `dx * dx + dy * dy` rounds each product and then the sum, `slopPx * slopPx`
//     is rounded before the compare, and `y * count / height` rounds the product
//     and then the quotient.
//   * Kotlin `Float.toInt()` truncates toward zero; `coerceIn` clamps.
//   * `letters.toList()` is `buckets.slice()`: a gesture keeps its own copy of the
//     buckets it started with, which is what `rememberUpdatedState` gives the
//     original — the buckets of the press, not of a later recomposition.
//   * `c.consume()` is the answer of `move` / `up`: the host reads it the way the
//     original's arbiter reads `c.isConsumed` (Arbiter.kt:657-665).

import { Axis, axisOf } from '../touch/Gesture';

function f(v: number): number {
  return Math.fround(v);
}

/** `ScrubZone`: the band a scrub starts in, and the band it maps `y` through. */
export class ScrubZone {
  readonly left: number;
  readonly top: number;
  readonly right: number;
  readonly bottom: number;

  constructor(left: number, top: number, right: number, bottom: number) {
    this.left = f(left);
    this.top = f(top);
    this.right = f(right);
    this.bottom = f(bottom);
  }

  /** `contains(x, y)`: `x in left..right && y in top..bottom`, both ends closed. */
  contains(x: number, y: number): boolean {
    return x >= this.left && x <= this.right && y >= this.top && y <= this.bottom;
  }

  /** `lowest(h)`: `copy(top = max(top, bottom - h))`. */
  lowest(h: number): ScrubZone {
    return new ScrubZone(this.left, Math.max(this.top, f(this.bottom - h)), this.right,
      this.bottom);
  }

  /** `copy(top = ...)`: the one copy the gesture makes. */
  withTop(top: number): ScrubZone {
    return new ScrubZone(this.left, top, this.right, this.bottom);
  }
}

/** `Scrub<T>`: which bucket of a list a finger is over. */
export class Scrub<T> {
  private readonly buckets: T[];
  private index: number = -1;
  private activeV: boolean = false;

  constructor(buckets: T[]) {
    this.buckets = buckets;
  }

  /** `active`. */
  get active(): boolean {
    return this.activeV;
  }

  /** `bucket`: `buckets.getOrNull(index)`. */
  get bucket(): T | null {
    return this.index >= 0 && this.index < this.buckets.length ? this.buckets[this.index] : null;
  }

  /** `down(x, y, zone)`. */
  down(x: number, y: number, zone: ScrubZone): boolean {
    this.index = -1;
    this.activeV = this.buckets.length > 0 && zone.contains(x, y);
    return this.activeV;
  }

  /** `move(y, band)`: the bucket `y` is over, when it changed. */
  move(y: number, band: ScrubZone): T | null {
    if (!this.activeV) {
      return null;
    }
    const i = Scrub.at(this.buckets.length, f(y - band.top), f(band.bottom - band.top));
    if (i === this.index) {
      return null;
    }
    this.index = i;
    return this.buckets[i];
  }

  /** `up()`. */
  up(): void {
    this.activeV = false;
    this.index = -1;
  }

  /** `Scrub.at(count, y, height)`. */
  static at(count: number, y: number, height: number): number {
    if (count <= 1 || height <= 0) {
      return 0;
    }
    const v = f(f(y * count) / height);
    const i = v < 0 ? Math.ceil(v) : Math.floor(v);
    return i < 0 ? 0 : (i > count - 1 ? count - 1 : i);
  }

  /** `Scrub.zone(width, height, edge)`: the right edge band of a box. */
  static zone(width: number, height: number, edge: number): ScrubZone {
    return new ScrubZone(f(width - edge), 0, width, height);
  }
}

/**
 * `Modifier.edgeScrub`: one press on the right edge band.
 *
 * `down` is `awaitFirstDown` plus the two early returns; `move` is one
 * `awaitPointerEvent(Initial)`; `up` is the pointer leaving. A press the scrub
 * does not own answers `false` from `down`, and the host drops the object.
 */
export class EdgeScrub<T> {
  private readonly bandPx: number;
  private readonly slopPx: number;
  private readonly reachPx: number;
  private readonly buckets: T[];
  private readonly onBucket: (b: T) => void;
  private readonly covered: () => boolean;
  private zone: ScrubZone | null = null;
  private band: ScrubZone | null = null;
  private s: Scrub<T> | null = null;
  private x0: number = 0;
  private y0: number = 0;
  private on: boolean = false;

  constructor(bandPx: number, slopPx: number, reachPx: number, buckets: T[],
    onBucket: (b: T) => void, covered: () => boolean) {
    this.bandPx = f(bandPx);
    this.slopPx = f(slopPx);
    this.reachPx = f(reachPx);
    this.buckets = buckets;
    this.onBucket = onBucket;
    this.covered = covered;
  }

  /** Whether the gesture is still inside its `awaitEachGesture` loop. */
  get live(): boolean {
    return this.on;
  }

  /** `awaitFirstDown` and the two early returns: does the scrub own this press? */
  down(x: number, y: number, width: number, height: number): boolean {
    this.on = false;
    this.s = null;
    this.zone = null;
    this.band = null;
    const zone = Scrub.zone(width, height, this.bandPx);
    if (this.covered()) {
      return false;
    }
    if (this.buckets.length === 0 || !zone.contains(x, y)) {
      return false;
    }
    this.zone = zone;
    this.band = zone.lowest(this.reachPx);
    this.x0 = x;
    this.y0 = y;
    this.on = true;
    return true;
  }

  /**
   * One later event. Answers whether the scrub consumed it (`c.consume()`): a
   * move inside the slop is `continue` (not consumed), a horizontal one is
   * `break` (not consumed, the swipe belongs to the page), and from the first
   * vertical move past the slop on, every event is consumed.
   */
  move(x: number, y: number): boolean {
    if (!this.on) {
      return false;
    }
    if (this.covered()) {
      this.end();
      return false;
    }
    if (this.s === null) {
      const dx = f(x - this.x0);
      const dy = f(y - this.y0);
      if (f(f(dx * dx) + f(dy * dy)) <= f(this.slopPx * this.slopPx)) {
        return false;
      }
      if (axisOf(dx, dy) === Axis.Horizontal) {
        this.end();
        return false;
      }
      const s = new Scrub<T>(this.buckets.slice());
      const zone = this.zone;
      const band = this.band;
      if (zone === null || band === null || !s.down(this.x0, this.y0, zone)) {
        this.s = s;
        this.end();
        return false;
      }
      this.s = s;
      this.band = band.withTop(Math.min(band.top, y));
    }
    const s2 = this.s;
    const b2 = this.band;
    if (s2 === null || b2 === null) {
      return false;
    }
    const hit = s2.move(y, b2);
    if (hit !== null) {
      this.onBucket(hit);
    }
    return true;
  }

  /** The pointer lifted: `if (s != null) c.consume(); break`. */
  up(): boolean {
    if (!this.on) {
      return false;
    }
    const took = this.s !== null;
    this.end();
    return took;
  }

  /** The pointer went away without a lift (`?: break`), or the press was cut. */
  cancel(): void {
    this.end();
  }

  /** `s?.up()`: whatever ends the loop leaves the scrub at rest. */
  private end(): void {
    const s = this.s;
    this.s = null;
    this.on = false;
    if (s !== null) {
      s.up();
    }
  }
}
