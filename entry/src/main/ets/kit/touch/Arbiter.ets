// Ported from kit/kit/.../touch/Arbiter.kt: the `Modifier.arbiter` gesture
// sequencer (GPL-3.0-or-later).
//
// What is ported is the decision logic of one finger, not the Compose
// plumbing: `awaitEachGesture` / `awaitPointerEvent` become `down` / `move` /
// `up` / `cancel` calls from ArkUI's `onTouch`, and the long-press
// `withTimeoutOrNull` becomes a deadline the host checks on its frame timer
// (`longDue`), which is the same rule — "no event arrived before `keyHoldMs`".
//
// What is NOT ported: the modal/layer bookkeeping (`place`, `block`, `tapAt`
// over many slots, `modal`), `ListAim` and the row taps — the host decides which
// list a press landed on and answers its own row hit test, so the arbiter takes
// the list as an argument instead of looking it up in a layout tree. `ListTouch`
// is ported as far as a port without a lazy list can take it: the `Scroll`
// physics over a `Track` the host owns, the `lift` a release leaves for the next
// frame, and `frame(now)`, which the original runs on its own coroutine clock
// and this port runs from the host's frame pump. The class keeps the shape of
// the original — `live`, `cancels`, `taken`, `panned`, `list` — so the paths
// that are present read the same as upstream.
//
// The gesture machine itself is `Gesture.ets`, which is differentially verified
// against the original Gesture.kt (tools/gen/verify_gesture.mjs). This file is
// the sequencing around it, verified against a transcription driver on the
// Kotlin side (tools/gen/verify_arbiter.mjs) and, finally, on the device.

import { hilog } from '@kit.PerformanceAnalysisKit';
import { Tok } from '../../gen/Tok';
import { px } from '../Fonts';
import { Axis, Gesture, GestureEdge, GestureState, Slop, Swipe, axisOf } from './Gesture';
import { Edge, Kind, Scroll, Track, Velocity } from './Scroll';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';

/**
 * `panStart`: how far a sideways drag runs before the page's own pan takes it,
 * in board units. The arbiter's `touchSlop` (25u) is the radius that separates a
 * tap from a *swipe* — a quarter of the board on this scale — and making a page
 * wait for it means the first tenth of the screen of a pivot drag moves
 * nothing. The pan is not a swipe: it follows the finger, so it only has to be
 * sure the finger is not a tap。起手阈值降到 4u（约 21px），并且平移起点用
 * 按下点回填，前段位移不再丢失，手指从第一帧起就 1:1 跟手。
 */
const PAN_START_UNITS: number = 4;
/** 列表纵向起滑阈值（board 单位）：降到 2u（约 10px），同样从按下点回填位移，
 *  起手和惯性接管都是全页面统一的一条路径。 */
const LIST_START_UNITS: number = 2;

/** `Tap`, as much of it as a page without lists uses. */
export class Tap {
  onPress: () => void = () => {};
  onCancel: () => void = () => {};
  onTap: () => void = () => {};
  onLong: (() => boolean) | null = null;
  onAt: ((x: number, y: number) => void) | null = null;
  onCut: (() => void) | null = null;
}

/** `Pan`. */
export interface Pan {
  begin(x: number, origin: number, downX: number, downY: number): boolean;
  drag(x: number): void;
  end(s: number): void;
  cancel(): void;
}

/** `Swipes`. */
export class Swipes {
  edges: boolean = false;
  bottom: boolean = false;
  turn: boolean = false;
  acts: (s: number) => boolean = () => false;
  onSwipe: (s: number, edge: number) => void = () => {};
  pan: Pan | null = null;
}

/**
 * `ListTouch` (Arbiter.kt:57-220), narrowed to what a port without a lazy list
 * needs.
 *
 * Ported: the `Scroll` over the host's `Track`, `sync` (which is what starts the
 * original's clock), `grab` / `halt` / `land` / `cancel` / `endDrag`, the `lift`
 * a release leaves for the next frame, and `frame(now)`.
 *
 * Not ported, because the port has no `LazyListState`: `state`, `cross`, the
 * `count` / `toRow` / `toPx` / `topOf` passthroughs (the host owns the track and
 * reads it directly), `rowTap` / `band` / `box` (the host answers its own row hit
 * test), and `aim` / `landAim`. `stop` / `stopped` are the coroutine clock's
 * teardown, which the host's pump does not need.
 */
export class ListTouch {
  readonly scroll: Scroll;
  /** `over`: the overscroll offset in px, as the host's `translationY = -over` reads it. */
  over: number = 0;
  /** `moving`: the list is coasting, or a release is waiting for the next frame. */
  moving: boolean = false;
  /** `dragging`: the finger owns the list. */
  dragging: boolean = false;
  /** `pressed`: a finger is down inside the list's box. */
  pressed: boolean = false;
  /** `onScroll(at)`: the list moved under a finger or under a fling. */
  onScroll: (t: number) => void = () => {};
  /** `cuts`: bumped by `cancel` / `endDrag`, which is how a gesture notices. */
  cuts: number = 0;
  /**
   * `aim`: the offset the list is being aimed at, or null (Arbiter.kt:107). The
   * port keeps the number itself instead of the original's `ListAim` box.
   */
  aim: number | null = null;
  private lift: number | null = null;

  constructor(kind: Kind, touchPpu: number, stdPpu: number, ppu: number, track: Track,
    edge: Edge = Edge.Follow) {
    this.scroll = new Scroll(kind, touchPpu, stdPpu, ppu, track, edge);
  }

  /** `sync()`: publish the scroll's state — the original starts the clock here. */
  sync(): void {
    this.over = this.scroll.over;
    this.moving = this.scroll.moving || this.lift !== null;
    this.dragging = this.scroll.dragging;
  }

  /** `grab(at)`: a finger landed; answers whether a fling was still fast. */
  grab(at: number): boolean {
    const v = this.lift;
    this.lift = null;
    if (v !== null) {
      this.scroll.release(at, v);
    }
    const fast = this.scroll.grab(at);
    this.sync();
    return fast;
  }

  /** `land()`: the overscroll return is still running; stop it now. */
  land(): void {
    if (!this.scroll.returning) {
      return;
    }
    this.scroll.halt();
    this.sync();
  }

  /** `halt()`: stop everything. */
  halt(): void {
    if (this.lift === null && !this.scroll.moving) {
      return;
    }
    this.lift = null;
    this.scroll.endDrag();
    this.scroll.halt();
    this.sync();
  }

  /** `cancel()`: the gesture was cut; the list stops dead. */
  cancel(): void {
    this.cuts = this.cuts + 1;
    this.lift = null;
    this.scroll.endDrag();
    this.scroll.halt();
    this.sync();
  }

  /** `endDrag()`: the finger is gone, the motion stays. */
  endDrag(): void {
    this.cuts = this.cuts + 1;
    this.scroll.endDrag();
    this.sync();
  }

  /** `release(fingerV)`: the lift's velocity, handed to the next frame. */
  release(fingerV: number): void {
    this.lift = fingerV;
    this.sync();
  }

  /**
   * `landAim()`: a press lands a pending aim at once and clears it (Arbiter.kt:131-135).
   * The offset is answered rather than applied: this port's list does not own its
   * track (see the class comment), so the host writes it.
   */
  landAim(): number | null {
    const to = this.aim;
    this.aim = null;
    return to;
  }

  /** `frame(now)`: one tick of the clock. */
  frame(now: number): void {
    const v = this.lift;
    if (v !== null) {
      this.lift = null;
      this.scroll.release(now, v);
    } else {
      const fl = this.scroll.flinging;
      this.scroll.step(now);
      if (fl) {
        this.onScroll(now);
      }
    }
    this.sync();
  }
}

/** `Arbiter.Live`: the finger currently down, and what it owns. */
class Live {
  tap: Tap | null = null;
  faded: Tap | null = null;
  list: ListTouch | null = null;
  pan: Pan | null = null;
  inside: boolean = false;
  modal: number = 0;
  seq: number = 0;
  ends: boolean = false;
}

/**
 * One finger, sequenced the way `Modifier.arbiter` sequences it.
 *
 * The host drives it with the canvas' own pixel coordinates and the event
 * timestamps, plus `width` / `height` for the edge and bottom bands, and calls
 * `longDue(now)` from its frame timer so a still finger can turn into a long
 * press.
 */
export class Arbiter {
  readonly slop: Slop;
  readonly gesture: Gesture;

  private readonly swipes: Swipes;
  private readonly width: number;
  private readonly height: number;
  private readonly touchPpu: number;
  /** `panStart`: the radius a sideways drag crosses to become a pan (px). */
  private readonly panStart: number;
  /** `listStart`: the vertical radius a press must leave before it drags a list (px). */
  private readonly listStart: number;

  private tap: Tap | null = null;
  private live: Live | null = null;
  private cancels: number = 0;
  /** The list the press landed in, and the one it lit (`under`). */
  private list: ListTouch | null = null;  private under: ListTouch | null = null;
  /** `vel`: the finger's y samples, for the fling a release hands to the list. */
  private vel: Velocity = new Velocity(Tok.motion_flingWindow);
  /** `dragging`: the finger owns the list. */
  private dragging: boolean = false;
  /** `cut`: the list's `cuts` when the press went down. */
  private cut: number = 0;

  private x0: number = 0.0;
  private y0: number = 0.0;
  private t0: number = 0;
  private longOn: boolean = false;
  private held: boolean = false;
  private took: boolean = false;
  private panned: Pan | null = null;
  private longMs: number = 0;
  private taken: boolean = false;

  downAt: number = 0;
  upAt: number = 0;

  constructor(swipes: Swipes, width: number, height: number, touchPpu: number) {
    this.swipes = swipes;
    this.width = width;
    this.height = height;
    this.touchPpu = touchPpu;
    this.slop = Slop.at(Tok.touchSlop, Tok.gesture_swipe, touchPpu);
    this.panStart = px(PAN_START_UNITS, touchPpu);
    this.listStart = px(LIST_START_UNITS, touchPpu);
    this.gesture = new Gesture(this.slop);
    this.longMs = Tok.input_keyHoldMs;
  }

  /** `edgeAt`: which screen edge the press started on. */
  edgeAt(x: number): number {
    if (x < px(Tok.gesture_edge, this.touchPpu)) {
      return GestureEdge.Left;
    }
    if (x >= this.width - px(Tok.gesture_edgeRight, this.touchPpu)) {
      return GestureEdge.Right;
    }
    return GestureEdge.None;
  }

  /** Whether a finger is down. */
  get finger(): boolean {
    return this.live !== null;
  }

  /** `downAt`..`now` has reached the hold threshold with no event in between. */
  longDue(now: number): boolean {
    return this.live !== null && this.longOn && !this.held && now - this.t0 >= this.longMs;
  }

  /**
   * The press: arm the gesture machine, arm the tap, and remember what the
   * finger started on. `tap` may be null (a press outside every tap target), and
   * so may `list` (a press outside every list box).
   *
   * `caught` is the original's rule that a finger which grabs a list that is
   * still moving presses nothing: the tap is dropped before it is armed.
   */
  down(x: number, y: number, t: number, tap: Tap | null, list: ListTouch | null = null): void {
    // A press that arrives while the previous gesture is still live ends it the way
    // the original's per-pointer loop does when its pointer goes away
    // (Arbiter.kt:709-721). Dropping it silently stranded a held pan: the hub's
    // `PivotMotion.dragging` stayed true and the page kept its drag offset for good.
    if (this.live !== null) {
      this.finish(this.live);
    }
    this.x0 = x;
    this.y0 = y;
    this.t0 = t;
    this.downAt = t;
    this.held = false;
    this.took = false;
    this.panned = null;
    this.taken = false;
    this.dragging = false;
    const vel = new Velocity(Tok.motion_flingWindow);
    vel.add(t, y);
    this.vel = vel;
    this.list = list;
    this.under = list;
    this.cut = list === null ? 0 : list.cuts;
    if (list !== null) {
      list.pressed = true;
    }
    const caught = list !== null && list.grab(t);
    const tp = caught ? null : tap;
    this.tap = tp;
    if (tp !== null) {
      tp.onPress();
      if (tp.onAt !== null) {
        tp.onAt(x, y);
      }
    }
    const g = new Live();
    g.tap = tp;
    g.list = list;
    g.modal = 0;
    g.seq = this.cancels;
    this.live = g;
    this.longOn = tp !== null && tp.onLong !== null;
    const edge = this.swipes.edges ? this.edgeAt(x) : GestureEdge.None;
    const bottom = this.swipes.bottom
      && y >= this.height - px(Tok.gesture_bottom, this.touchPpu);
    this.gesture.arm(x, y, edge, bottom, this.swipes.turn, t);
    if (bottom) {
      // The bottom band belongs to the reveal, never to the list under it.
      this.list = null;
      g.list = null;
    }
  }

  /** `step`: one move sample. */
  move(x: number, y: number, t: number): void {
    const g = this.live;
    if (g === null) {
      return;
    }
    // Any real drag cancels a pending long press: sliding across a cover/row
    // must never open its context menu, even while the list or pan has not yet
    // taken ownership of the gesture.
    if (this.longOn && (Math.abs(x - this.x0) > this.panStart || Math.abs(y - this.y0) > this.panStart)) {
      this.longOn = false;
    }
    this.cutOff();
    const l = this.list;
    if (l !== null) {
      this.vel.add(t, y);
    }
    // M13-track: a sideways drag over a pivot page is the pan's from the first
    // few pixels. Waiting for the 25u *tap* radius left the page standing still
    // for a tenth of the screen before it began to follow the finger, which is
    // exactly what "does not follow" feels like; `begin` measures from the
    // touch down so the page then tracks the finger one to one. The tap is cut
    // only when the pan really takes the drag — the original's own order
    // (Arbiter.kt:616: `begin` first, `swipeTake` after), so a page whose pan
    // refuses the drag (now playing, whose pan is nothing) keeps its tap, and
    // a seek drag lives on to its own lift instead of dying at the cut.
    if (this.panned === null && !this.dragging && this.tap !== null && this.swipes.pan !== null
      && !this.took && Math.abs(x - this.x0) > this.panStart
      && Math.abs(x - this.x0) > Math.abs(y - this.y0)) {
      if (this.begin(x, this.x0)) {
        this.swipeTake();
      }
    }
    // The same for a list: a vertical drag owns the list from the first few
    // pixels, not from the tap radius. The tap is cut here (`drop` without a
    // cut is the original's "the press is over, the list keeps it").
    const lb = this.list;
    if (!this.dragging && this.panned === null && lb !== null && this.tap !== null
      && Math.abs(y - this.y0) > this.listStart && Math.abs(y - this.y0) > Math.abs(x - this.x0)) {
      // 从按下点起算：同一事件接下来就会 drag(y)，阈值前的那段位移一并补回。
      this.drop(false);
      this.dragging = true;
      lb.scroll.begin(this.y0);
      lb.sync();
    }
    if (this.dragging) {
      if (l !== null) {
        l.scroll.drag(y, this.vel.perS());
        l.onScroll(t);
        l.sync();
      }
    } else if (!this.slop.tap(this.x0, this.y0, x, y)) {
      this.drop(false);
      const ll = this.list;
      if (ll !== null) {
        if (axisOf(x - this.x0, y - this.y0) === Axis.Horizontal) {
          // A sideways drag belongs to the pan, so the list lets go.
          this.list = null;
          g.list = null;
        } else {
          this.dragging = true;
          ll.scroll.begin(this.y0);
          ll.sync();
        }
      }
    } else if (this.tap !== null && this.tap.onAt !== null) {
      this.tap.onAt(x, y);
    }
    g.inside = true;
    const locked = this.gesture.move(x, y, t);
    if (locked && this.gesture.state === GestureState.Horizontal && !this.gesture.turned
      && this.begin(x, this.gesture.originX)) {
      this.swipeTake();
    }
    if (this.gesture.turned && !this.took && this.swipes.acts(this.gesture.commitAt(x, y))) {
      this.took = true;
      this.gesture.keep();
      this.swipeTake();
      this.begin(x, this.gesture.originX);
    }
    if (this.panned !== null) {
      this.panned.drag(x);
    }
    g.inside = false;
  }

  /** The long-press deadline fired: `tap.onLong()`, then the press is over. */
  long(t: number): boolean {
    const g = this.live;
    const tap = this.tap;
    if (g === null || tap === null || tap.onLong === null || this.held) {
      return false;
    }
    this.longOn = false;
    g.tap = null;
    if (!tap.onLong()) {
      // Arbiter.kt:637-645: `long = false` is set before `onLong` runs, and a
      // press that was not consumed only gets its `g.tap` back — the deadline is
      // not re-armed, so `onLong` answers once per press.
      g.tap = tap;
      return false;
    }
    this.held = true;
    this.take();
    this.gesture.cancel();
    this.finish(g);
    return true;
  }

  /** `up`: the release, with the lift-commit path for a bare lift. */
  up(x: number, y: number, t: number, bare: boolean): void {
    const g = this.live;
    if (g === null) {
      return;
    }
    this.upAt = t;
    this.cutOff();
    if (bare && !this.took) {
      g.inside = true;
      const lift = this.gesture.liftCommit(x, y, t);
      if (lift.turned && this.swipes.acts(lift.swipe)) {
        this.took = true;
        this.gesture.keep();
        this.swipeTake();
        this.begin(lift.x, lift.origin);
      }
      g.inside = false;
    }
    const l = this.list;
    if (l !== null) {
      this.vel.add(t, y);
    }
    g.tap = null;
    if (this.dragging) {
      // The lift's velocity is the fling the next frame starts with.
      if (l !== null) {
        l.release(this.vel.perS());
      }
      this.dragging = false;
    } else {
      const tap = this.tap;
      if (tap !== null && !this.held && this.slop.tap(this.x0, this.y0, x, y)) {
        tap.onTap();
      } else if (tap !== null) {
        tap.onCancel();
      }
    }
    this.tap = null;
    const s = this.gesture.up(x, y, t, bare);
    const p = this.panned;
    g.inside = true;
    if (p !== null) {
      this.panned = null;
      p.drag(this.gesture.liftX);
      // A pan that began before the gesture machine committed is still
      // `Pending` at the lift, so `gesture.up` answers `None`; the direction the
      // page should run to is the finger's own displacement, which is what the
      // gesture would have answered once it committed.
      const dir = s !== Swipe.None ? s : this.slop.swipeOf(x - this.x0, y - this.y0);
      p.end(dir);
    } else if (s !== Swipe.None && this.swipes.acts(s)) {
      this.swipes.onSwipe(s, this.gesture.edge);
    }
    this.finish(g);
  }

  /** `cancel`: the gesture was cut from outside (a page turn, a scrim). */
  cancel(): void {
    const g = this.live;
    if (g === null) {
      return;
    }
    this.drop(false);
    const l = this.list;
    this.list = null;
    g.list = null;
    this.dragging = false;
    if (l !== null) {
      // `cut(g)`: a press that was taken keeps its drag, one that was cancelled
      // does not.
      if (g.ends) {
        l.endDrag();
      } else {
        l.cancel();
      }
    }
    if (this.panned !== null) {
      const p = this.panned;
      this.panned = null;
      p.cancel();
    }
    this.gesture.cancel();
    this.finish(g);
  }

  /**
   * `take(cut)`: the press is over without a gesture — a long press that was
   * consumed, or a swipe that took the finger. The list ends its drag and keeps
   * whatever motion it had.
   */
  private take(cut: boolean = false): void {
    this.drop(cut);
    const l = this.list;
    if (l !== null) {
      if (this.dragging) {
        l.scroll.endDrag();
      }
      l.sync();
    }
    this.list = null;
    this.dragging = false;
    const g = this.live;
    if (g !== null) {
      g.list = null;
    }
  }

  /**
   * `cutOff()`: the list was cancelled or its drag ended from outside while this
   * finger is still down, so this gesture no longer owns it.
   */
  private cutOff(): void {
    const l = this.list;
    if (l === null || l.cuts === this.cut) {
      return;
    }
    this.drop(true);
    this.list = null;
    this.dragging = false;
    const g = this.live;
    if (g !== null) {
      g.list = null;
    }
  }

  /**
   * `finish(g)`: the gesture is over.
   *
   * Arbiter.kt:709-721 is the original's `finally` for the per-pointer loop: it
   * cuts the tap, ends a held list drag and cancels a held pan. `up` and `cancel`
   * do all three before they get here, so this only has work when the gesture is
   * dropped from outside — `long`, or a press that arrives while the previous
   * gesture is still live.
   */
  private finish(g: Live | null): void {
    if (g !== null && this.live === g) {
      this.live = null;
    }
    const u = this.under;
    if (u !== null) {
      u.pressed = false;
      this.under = null;
    }
    const l = this.list;
    const p = this.panned;
    const held = this.dragging && l !== null;
    if (this.tap !== null || held || p !== null) {
      hilog.info(DOMAIN, TAG, 'arbiter strand: tap=%{public}s list=%{public}s pan=%{public}s',
        String(this.tap !== null), String(held), String(p !== null));
    }
    this.drop(true);
    if (held && l !== null) {
      l.scroll.endDrag();
      l.sync();
    }
    if (p !== null) {
      p.cancel();
    }
    this.tap = null;
    this.panned = null;
    this.list = null;
    this.dragging = false;
    this.taken = true;
  }

  private drop(cut: boolean): void {
    const g = this.live;
    if (g !== null) {
      g.tap = null;
    }
    const tap = this.tap;
    if (tap !== null) {
      if (cut && tap.onCut !== null) {
        tap.onCut();
      } else {
        tap.onCancel();
      }
      if (!cut && g !== null) {
        g.faded = tap;
      }
    }
    this.tap = null;
    this.longOn = false;
  }

  private swipeTake(): void {
    const g = this.live;
    let f: Tap | null = null;
    if (g !== null) {
      f = g.faded;
      g.faded = null;
    }
    this.take(true);
    this.taken = true;
    if (f !== null && f.onCut !== null) {
      f.onCut();
    }
  }

  private begin(x: number, origin: number): boolean {
    const p = this.swipes.pan;
    if (p === null || this.panned !== null) {
      return false;
    }
    if (!p.begin(x, origin, this.x0, this.y0)) {
      return false;
    }
    this.panned = p;
    if (this.live !== null) {
      this.live.pan = p;
    }
    return true;
  }
}
