// Ported 1:1 from kit/kit/.../PressSlots.kt (GPL-3.0-or-later).
//
// Which row is pressed, and the press animation each row is running. Two slots
// exist because a press can be replaced while the old one is still fading out:
// `on` is the row the finger is on now, `back` is the one that was just let go
// and is still shrinking. `LitRow` is the "this row was just activated" flash,
// which outlives the finger.
//
// Fidelity notes.
//   * `Press` is the port's class (kit/motion/Motion.ets), already verified with
//     the motion reference. This file only sequences it.
//   * `var revision by mutableIntStateOf(0)` becomes a plain field with an
//     increment: the port redraws from one frame callback, so there is no
//     snapshot to notify.
//   * `PressSlot(item, p)` is a value pair; `PressSlots` reassigns whole slots
//     rather than mutating them, exactly as the original does.
//   * `listOfNotNull(a, b).minOrNull()` becomes an explicit two-way minimum, and
//     `ceil(it).toLong()` is `Math.ceil`.
//   * `rest()` uses `scale(now) == 1f` — exact float equality, as upstream.

import { Press } from './motion/Motion';

/** `LitRow`: the row that was just activated, and how long its flash lasts. */
export class LitRow {
  private revision_: number = 0;
  private row: number = -1;
  private end: number = 0;
  private until: number = -1;

  /** `revision`: bumped by every mutation, so a painter can skip a redraw. */
  get revision(): number {
    return this.revision_;
  }

  /** `down(r, fadeEnd)`: this row is lit, and will fade out at `fadeEnd`. */
  down(r: number, fadeEnd: number): void {
    this.revision_++;
    this.row = r;
    this.end = fadeEnd;
    this.until = -1;
  }

  /** `up()`: the finger left; start the fade at the end the press was given. */
  up(): void {
    this.revision_++;
    if (this.row >= 0 && this.until < 0) {
      this.until = this.end;
    }
  }

  /** `drop()`: forget the row without fading. */
  drop(): void {
    this.revision_++;
    this.row = -1;
    this.until = -1;
  }

  /** `on(r, now)`: is row `r` still lit at `now`? */
  on(r: number, now: number): boolean {
    return r >= 0 && r === this.row && (this.until < 0 || now < this.until);
  }
}

/** `PressSlot`: one row index plus the press animation running on it. */
export class PressSlot {
  readonly item: number;
  readonly p: Press;

  constructor(item: number = -1, p: Press = new Press()) {
    this.item = item;
    this.p = p;
  }
}

/**
 * `PressSlots`: the two live slots, and every query the painters make.
 *
 * `down` moves `on` to a new row, handing the outgoing animation to `back` so it
 * can finish fading; if the new row was already in `back`, its animation is
 * adopted instead of restarted, which is what makes a quick re-press continuous.
 */
export class PressSlots {
  private revision_: number = 0;
  private on_: PressSlot = new PressSlot();
  private back_: PressSlot = new PressSlot();
  private key: boolean = false;

  /** `revision`. */
  get revision(): number {
    return this.revision_;
  }

  /** `on`: the row under the finger. */
  get on(): PressSlot {
    return this.on_;
  }

  /** `back`: the row that was just let go and is still animating. */
  get back(): PressSlot {
    return this.back_;
  }

  /** `rest(s, now)`: is this slot already visually at rest? */
  private rest(s: PressSlot, now: number): boolean {
    return s.item < 0 || (!s.p.moving(now) && s.p.scale(now) === 1.0);
  }

  /** `down(item, now)`: the finger landed on `item`. */
  down(item: number, now: number): void {
    this.revision_++;
    if (item !== this.on_.item) {
      let again = new PressSlot(item);
      if (item === this.back_.item) {
        again = new PressSlot(item, this.back_.p);
        this.back_ = new PressSlot();
      }
      this.letGo(now);
      this.on_ = again;
    }
    this.on_.p.down(now);
  }

  /** `letGo(now)`: the finger left the current row. */
  letGo(now: number): void {
    this.revision_++;
    if (this.rest(this.on_, now)) {
      this.on_ = new PressSlot();
      return;
    }
    this.on_.p.cancel(now);
    this.back_ = this.on_;
    this.on_ = new PressSlot();
  }

  /** `focus(item, pressable, now)`: the keyboard focus moved. */
  focus(item: number, pressable: boolean, now: number): void {
    this.revision_++;
    if (this.key && this.on_.item !== item) {
      if (pressable) {
        this.down(item, now);
      } else {
        this.letGo(now);
      }
      return;
    }
    if (this.on_.item < 0 || this.on_.item === item || !this.on_.p.held) {
      return;
    }
    if (pressable) {
      this.down(item, now);
    } else {
      this.letGo(now);
    }
  }

  /** `keyDown(item, pressable, now)`. */
  keyDown(item: number, pressable: boolean, now: number): void {
    this.revision_++;
    this.key = true;
    if (pressable) {
      this.down(item, now);
    }
  }

  /** `keyUp(now)`. */
  keyUp(now: number): void {
    this.revision_++;
    this.key = false;
    this.on_.p.keyUp(now);
  }

  /** `tap(now, acts)`: the row was activated. */
  tap(now: number, acts: boolean = true): void {
    this.revision_++;
    this.on_.p.tap(now, acts);
  }

  /** `untap(now)`: the activation was taken back. */
  untap(now: number): void {
    this.revision_++;
    this.on_.p.untap(now);
  }

  /** `hold(now)`: a long press started on both live slots. */
  hold(now: number): void {
    this.revision_++;
    this.on_.p.hold(now);
    this.back_.p.hold(now);
  }

  /** `cutRing(now)`: drop the ring on both live slots. */
  cutRing(now: number): void {
    this.revision_++;
    this.on_.p.cutRing(now);
    this.back_.p.cutRing(now);
  }

  /** `held`: is a row held down right now? */
  get held(): boolean {
    return this.on_.item >= 0 && this.on_.p.held;
  }

  /** `cancel(now)`: the gesture was cancelled. */
  cancel(now: number): void {
    this.revision_++;
    this.key = false;
    this.on_.p.cancel(now);
  }

  /** `drop()`: everything stops without animating. */
  drop(): void {
    this.revision_++;
    this.on_.p.drop();
    this.back_.p.drop();
  }

  /** `reset()`: both slots cleared. */
  reset(): void {
    this.revision_++;
    this.on_ = new PressSlot();
    this.back_ = new PressSlot();
    this.key = false;
  }

  /** `of(item)`: the press animation for a row, if either slot owns it. */
  private of(item: number): Press | null {
    if (item < 0) {
      return null;
    }
    if (item === this.on_.item) {
      return this.on_.p;
    }
    if (item === this.back_.item) {
      return this.back_.p;
    }
    return null;
  }

  /** `look(item, now)`. */
  look(item: number, now: number): number {
    const p = this.of(item);
    return p === null ? 0.0 : p.look(now);
  }

  /** `look(now)`: advance both live animations. */
  lookAll(now: number): void {
    if (this.on_.item >= 0) {
      this.on_.p.look(now);
    }
    if (this.back_.item >= 0) {
      this.back_.p.look(now);
    }
  }

  /** `lit(item, now)`. */
  lit(item: number, now: number): number {
    const p = this.of(item);
    return p === null ? 0.0 : p.lit(now);
  }

  /** `ring(item, now)`. */
  ring(item: number, now: number): number {
    const p = this.of(item);
    return p === null ? 0.0 : p.ring(now);
  }

  /**
   * `PressSlots.glowing(now)` — HubPaint.kt:441-443. True while either slot has a
   * ring that is both armed and lit; that is what tells the grid its glow layer
   * has something to draw.
   */
  glowing(now: number): boolean {
    const a = this.on_;
    const b = this.back_;
    return (a.item >= 0 && a.p.ring(now) > 0 && a.p.lit(now) > 0)
      || (b.item >= 0 && b.p.ring(now) > 0 && b.p.lit(now) > 0);
  }

  /** `scale(item, now)`: 1 when nothing is pressing that row. */
  scale(item: number, now: number): number {
    const p = this.of(item);
    return p === null ? 1.0 : p.scale(now);
  }

  /** `stale(item, now)`: is this row's animation behind the clock? */
  stale(item: number, now: number): boolean {
    return item >= 0 && ((item === this.on_.item && this.on_.p.stale(now))
      || (item === this.back_.item && this.back_.p.stale(now)));
  }

  /** `framed(item, now)`. */
  framed(item: number, now: number): boolean {
    return item >= 0 && ((item === this.on_.item && this.on_.p.framed(now))
      || (item === this.back_.item && this.back_.p.framed(now)));
  }

  /** `stale(now)`: is any live animation behind the clock? */
  staleAny(now: number): boolean {
    return (this.on_.item >= 0 && this.on_.p.stale(now))
      || (this.back_.item >= 0 && this.back_.p.stale(now));
  }

  /**
   * `due(now)`: the next moment either slot needs a frame, or null.
   *
   * Both candidates are rounded up to a whole millisecond, then the smaller is
   * taken — the original's `listOfNotNull(a, b).minOrNull()`.
   */
  due(now: number): number | null {
    const a = this.on_.item >= 0 ? this.on_.p.due(now) : null;
    const b = this.back_.item >= 0 ? this.back_.p.due(now) : null;
    if (a === null && b === null) {
      return null;
    }
    let best = 0;
    if (a === null) {
      best = b as number;
    } else if (b === null) {
      best = a;
    } else {
      best = Math.min(a, b);
    }
    return Math.ceil(best);
  }

  /**
   * `staleIn(lo, hi, cols, now)` (screens/music/Press.kt:5): is a press ring
   * inside rows `lo..hi` behind the clock?
   *
   * The row of an item is `item / cols`, so the test is done on the ring's item
   * rather than on a row: a ring belongs to the cell it was pressed on, and the
   * cell is what has to be redrawn.
   */
  staleIn(lo: number, hi: number, cols: number, now: number): boolean {
    const a = this.on_.item >= 0 && Math.trunc(this.on_.item / cols) >= lo
      && Math.trunc(this.on_.item / cols) <= hi && this.on_.p.stale(now);
    const b = this.back_.item >= 0 && Math.trunc(this.back_.item / cols) >= lo
      && Math.trunc(this.back_.item / cols) <= hi && this.back_.p.stale(now);
    return a || b;
  }
}
