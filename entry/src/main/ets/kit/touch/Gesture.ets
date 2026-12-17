// Ported 1:1 from kit/kit/.../touch/Gesture.kt (GPL-3.0-or-later).
//
// The gesture machine under the arbiter: slop, axis, the horizontal "turn"
// that lets a list scroll vertically before committing to a swipe, and the
// lift-velocity extrapolation that decides a flick that ends between samples.
//
// Fidelity. Every arithmetic step in the original is Float, so every step here
// is `Math.fround`ed: `dx * dx + dy * dy` rounds each product and then the sum,
// and `abs(dy) * ALONG <= abs(dx) * ACROSS` rounds both products before the
// compare. `ALONG`/`ACROSS` are Floats, as upstream.
//
// The differential test (tools/gen/verify_gesture.mjs) replays recorded scripts
// against tools/kotlin-ref/gesture_ref.txt, which the ORIGINAL Gesture.kt
// produced, and compares the raw bits of `originX` / `liftX` — so the Float
// rounding above is checked, not assumed.

import { px } from '../Fonts';

/** `Axis`: Kotlin's declaration order, so the numbers match. */
export class Axis {
  static readonly Vertical: number = 0;
  static readonly Horizontal: number = 1;
}

/** `Swipe`. */
export class Swipe {
  static readonly None: number = 0;
  static readonly Left: number = 1;
  static readonly Right: number = 2;
  static readonly Up: number = 3;
  static readonly Down: number = 4;
}

export const SWIPE_NAMES: string[] = ['None', 'Left', 'Right', 'Up', 'Down'];

/** `Gesture.State`. */
export class GestureState {
  static readonly Idle: number = 0;
  static readonly Pending: number = 1;
  static readonly Vertical: number = 2;
  static readonly Horizontal: number = 3;
  static readonly NoCommit: number = 4;
}

export const STATE_NAMES: string[] = ['Idle', 'Pending', 'Vertical', 'Horizontal', 'NoCommit'];

/** `Gesture.Edge`. */
export class GestureEdge {
  static readonly None: number = 0;
  static readonly Left: number = 1;
  static readonly Right: number = 2;
}

export const EDGE_NAMES: string[] = ['None', 'Left', 'Right'];

const ALONG: number = 10.0;
const ACROSS: number = 14.0;

function f(v: number): number {
  return Math.fround(v);
}

/** `axisOf`. */
export function axisOf(dx: number, dy: number): number {
  return Math.abs(f(dy)) < Math.abs(f(dx)) ? Axis.Horizontal : Axis.Vertical;
}

/** `Slop(slop, swipe)`: the tap radius and the swipe threshold, both in px. */
export class Slop {
  readonly slop: number;
  readonly swipe: number;

  constructor(slop: number, swipe: number) {
    this.slop = f(slop);
    this.swipe = f(swipe);
  }

  /** `Slop(Tok.touchSlop, Tok.gesture_swipe)` at a scale's touch density. */
  static at(touchSlop: number, gestureSwipe: number, touchPpu: number): Slop {
    return new Slop(px(touchSlop, touchPpu), px(gestureSwipe, touchPpu));
  }

  tap(x0: number, y0: number, x1: number, y1: number): boolean {
    const dx = f(f(x1) - f(x0));
    const dy = f(f(y1) - f(y0));
    return f(f(f(dx * dx) + f(dy * dy))) <= f(this.slop * this.slop);
  }

  swipeOf(dx: number, dy: number): number {
    const adx = Math.abs(f(dx));
    const ady = Math.abs(f(dy));
    if (adx <= this.swipe || f(adx * ALONG) <= f(ady * ACROSS)) {
      return Swipe.None;
    }
    return f(dx) < 0 ? Swipe.Left : Swipe.Right;
  }

  swipeUpOf(dx: number, dy: number): number {
    const adx = Math.abs(f(dx));
    const ady = Math.abs(f(dy));
    if (f(dy) >= f(-this.swipe) || f(ady * ALONG) <= f(adx * ACROSS)) {
      return Swipe.None;
    }
    return Swipe.Up;
  }

  swipeDownOf(dx: number, dy: number): number {
    const adx = Math.abs(f(dx));
    const ady = Math.abs(f(dy));
    if (f(dy) <= this.swipe || f(ady * ALONG) <= f(adx * ACROSS)) {
      return Swipe.None;
    }
    return Swipe.Down;
  }
}

/** `Lift(swipe, turned, x, origin)`. */
export class Lift {
  readonly swipe: number;
  readonly turned: boolean;
  readonly x: number;
  readonly origin: number;

  constructor(swipe: number, turned: boolean, x: number, origin: number) {
    this.swipe = swipe;
    this.turned = turned;
    this.x = f(x);
    this.origin = f(origin);
  }
}

/** `Gesture.Sample`: one pointer position with its uptime. */
class Sample {
  readonly x: number;
  readonly y: number;
  readonly ms: number;

  constructor(x: number, y: number, ms: number) {
    this.x = f(x);
    this.y = f(y);
    this.ms = ms;
  }
}

/**
 * `Gesture`: the machine the arbiter drives from `arm` to `up`.
 *
 * `state` is `Pending` from `arm` until the finger leaves the slop radius, and
 * then `Horizontal` or `Vertical` — except under `turn`, where a horizontal
 * gesture that goes vertical is handed back (`Vertical`) instead of committing.
 */
export class Gesture {
  private readonly s: Slop;

  private st: number = GestureState.Idle;
  private ed: number = GestureEdge.None;
  private isTurned: boolean = false;
  private ox: number = 0.0;
  private lx0: number = 0.0;

  private y0: number = 0.0;
  private ax: number = 0.0;
  private ay: number = 0.0;
  private px0: number = 0.0;
  private py0: number = 0.0;
  private lx: number = 0.0;
  private ly: number = 0.0;
  private prev: Sample = new Sample(0.0, 0.0, 0);
  private last: Sample = new Sample(0.0, 0.0, 0);
  private samples: number = 0;
  private bottom: boolean = false;
  private vertical: boolean = false;
  private isDown: boolean = false;
  private turnOn: boolean = false;
  private land: boolean = false;
  private kept: boolean = false;

  constructor(s: Slop) {
    this.s = s;
  }

  get state(): number {
    return this.st;
  }

  get edge(): number {
    return this.ed;
  }

  get turned(): boolean {
    return this.isTurned;
  }

  get originX(): number {
    return this.ox;
  }

  get liftX(): number {
    return this.lx0;
  }

  /** `arm(x, y, edge, bottom, turn, ms)`. */
  arm(x: number, y: number, edge: number = GestureEdge.None, bottom: boolean = false,
    turn: boolean = false, ms: number = 0): void {
    this.st = GestureState.Pending;
    this.last = new Sample(x, y, ms);
    this.samples = 1;
    this.ox = f(x);
    this.y0 = f(y);
    this.ed = edge;
    this.bottom = bottom;
    this.turnOn = turn;
    this.vertical = false;
    this.isDown = false;
    this.isTurned = false;
    this.land = false;
    this.kept = false;
  }

  /** `armVertical(x, y, down, ms)`. */
  armVertical(x: number, y: number, down: boolean, ms: number = 0): void {
    this.arm(x, y, GestureEdge.None, false, false, ms);
    this.vertical = true;
    this.isDown = down;
  }

  cancel(): void {
    if (this.st !== GestureState.Idle) {
      this.st = GestureState.NoCommit;
    }
  }

  keep(): void {
    this.kept = true;
  }

  move(x: number, y: number, ms: number = 0): boolean {
    this.prev = this.last;
    this.last = new Sample(x, y, ms);
    this.samples++;
    if (this.st === GestureState.Vertical && this.turnOn) {
      return this.turn(x, y);
    }
    if (this.st === GestureState.Horizontal && this.isTurned && this.turnOn && !this.kept
      && axisOf(f(f(x) - this.ox), f(f(y) - this.y0)) === Axis.Vertical) {
      this.st = GestureState.Vertical;
      this.isTurned = false;
      this.ax = f(x);
      this.px0 = f(x);
      this.ay = f(y);
      this.py0 = f(y);
      return false;
    }
    if (this.st !== GestureState.Pending || this.s.tap(this.ox, this.y0, x, y)) {
      return false;
    }
    this.st = axisOf(f(f(x) - this.ox), f(f(y) - this.y0)) === Axis.Horizontal
      ? GestureState.Horizontal : GestureState.Vertical;
    this.ax = f(x);
    this.px0 = f(x);
    this.ay = f(y);
    this.py0 = f(y);
    return true;
  }

  private turn(x: number, y: number): boolean {
    if (this.land) {
      this.land = false;
      const on = f(f(x) - this.lx);
      const was = f(this.lx - this.ax);
      if (on === 0.0 || (on < 0) !== (was < 0)) {
        this.ax = this.lx;
        this.ay = this.ly;
      }
    } else if (!this.s.tap(this.px0, this.py0, x, y)
      && axisOf(f(f(x) - this.ax), f(f(y) - this.ay)) === Axis.Horizontal) {
      this.land = true;
      this.lx = f(x);
      this.px0 = f(x);
      this.ly = f(y);
      this.py0 = f(y);
      return false;
    }
    this.px0 = f(x);
    this.py0 = f(y);
    if (axisOf(f(f(x) - this.ax), f(f(y) - this.ay)) === Axis.Vertical) {
      this.ax = f(x);
      this.ay = f(y);
      return false;
    }
    if (this.s.tap(this.ax, this.ay, x, y)) {
      return false;
    }
    this.st = GestureState.Horizontal;
    this.ox = this.ax;
    this.y0 = this.ay;
    this.ed = GestureEdge.None;
    this.isTurned = true;
    return true;
  }

  /** `commitAt`. */
  commitAt(x: number, y: number): number {
    return this.st === GestureState.Horizontal
      ? this.s.swipeOf(f(f(x) - this.ox), f(f(y) - this.y0))
      : Swipe.None;
  }

  /** `backs`: whether a swipe from `edge` goes back. */
  backs(s: number): boolean {
    return (this.ed === GestureEdge.Left && s === Swipe.Right)
      || (this.ed === GestureEdge.Right && s === Swipe.Left);
  }

  private liftPoint(ms: number, bare: boolean): Sample | null {
    if (!bare || this.samples <= 1
      || (this.st !== GestureState.Vertical && this.st !== GestureState.Horizontal)) {
      return null;
    }
    const step = this.last.ms - this.prev.ms;
    const gap = ms - this.last.ms;
    if (step <= 0 || gap < 0 || gap > step) {
      return null;
    }
    return new Sample(
      f(this.last.x + f(f(f(this.last.x - this.prev.x) * gap) / step)),
      f(this.last.y + f(f(f(this.last.y - this.prev.y) * gap) / step)),
      ms);
  }

  private copy(): Gesture {
    const g = new Gesture(this.s);
    g.st = this.st;
    g.ed = this.ed;
    g.isTurned = this.isTurned;
    g.ox = this.ox;
    g.lx0 = this.lx0;
    g.y0 = this.y0;
    g.ax = this.ax;
    g.ay = this.ay;
    g.px0 = this.px0;
    g.py0 = this.py0;
    g.lx = this.lx;
    g.ly = this.ly;
    g.prev = this.prev;
    g.last = this.last;
    g.samples = this.samples;
    g.bottom = this.bottom;
    g.vertical = this.vertical;
    g.isDown = this.isDown;
    g.turnOn = this.turnOn;
    g.land = this.land;
    g.kept = this.kept;
    return g;
  }

  /** `liftCommit`: the swipe the *copy* would report, plus where it lifted. */
  liftCommit(x: number, y: number, ms: number): Lift {
    const g = this.copy();
    const swipe = g.up(x, y, ms, true);
    return new Lift(swipe, g.turned, g.liftX, g.originX);
  }

  up(x: number, y: number, ms: number = 0, bare: boolean = false): number {
    let ux = f(x);
    let uy = f(y);
    const p = this.liftPoint(ms, bare);
    if (p !== null) {
      this.move(p.x, p.y, ms);
      ux = p.x;
      uy = p.y;
    }
    this.lx0 = ux;
    const was = this.st;
    this.st = GestureState.Idle;
    const dx = f(ux - this.ox);
    const dy = f(uy - this.y0);
    if (this.vertical) {
      if (was !== GestureState.Pending && was !== GestureState.Vertical) {
        return Swipe.None;
      }
      if (this.s.swipeUpOf(dx, dy) === Swipe.Up) {
        return Swipe.Up;
      }
      return this.isDown ? this.s.swipeDownOf(dx, dy) : Swipe.None;
    }
    if (this.bottom && (was === GestureState.Pending || was === GestureState.Vertical)
      && this.s.swipeUpOf(dx, dy) === Swipe.Up) {
      return Swipe.Up;
    }
    if (was !== GestureState.Pending && was !== GestureState.Horizontal) {
      return Swipe.None;
    }
    return this.s.swipeOf(dx, dy);
  }
}
