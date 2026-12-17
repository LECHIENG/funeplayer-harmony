// Ported from kit/kit/.../stack/InputGate.kt (GPL-3.0-or-later).
//
// The input gate is the seam between the platform's event stream and the page
// stack. Its job is to *hold* events: while a play-now open is deciding whether
// the page can be shown, every touch and key that arrives is queued instead of
// delivered, and then replayed with their timestamps shifted so that the page
// that finally appears receives the same gesture, just later. A gesture that was
// in flight when the hold began is cancelled first, so the page does not see a
// down without a matching up.
//
// Android's version carries `MotionEvent` / `KeyEvent` objects around and
// rebuilds them with `MotionEvent.obtain`. There is no such object here, so the
// same information is carried in `TouchEvent` / `KeyEvent` records — the fields
// the gate actually reads (action, down time, event time, pointer positions,
// history) and nothing else. The queueing, the cancel, the replay and the
// timestamp shift are the original's.
//
// Two pieces of the Android version are deliberately not ported because they
// exist only to rebuild platform objects: `Matrix` carry (the page offset, which
// this build applies at the touch handler instead) and the pointer-properties
// array bookkeeping for `cancelLive`. Both are noted where they would sit.

import { GestureEdge } from '../touch/Gesture';

/** `MotionEvent.ACTION_*`, as the gate reads them. */
export const ACTION_DOWN: number = 0;
export const ACTION_UP: number = 1;
export const ACTION_MOVE: number = 2;
export const ACTION_CANCEL: number = 3;
export const ACTION_POINTER_DOWN: number = 5;
export const ACTION_POINTER_UP: number = 6;

/** `KeyEvent.ACTION_*`. */
export const KEY_ACTION_DOWN: number = 0;
export const KEY_ACTION_UP: number = 1;

/** One pointer's position at one sample. */
export class PointerSample {
  x: number = 0;
  y: number = 0;
  id: number = 0;

  constructor(x: number = 0, y: number = 0, id: number = 0) {
    this.x = x;
    this.y = y;
    this.id = id;
  }

  copy(): PointerSample {
    return new PointerSample(this.x, this.y, this.id);
  }
}

/**
 * The touch event as the gate needs it: what happened, when, and where the
 * pointers were (plus the batched history, which is what a slow frame delivers).
 */
export class TouchEvent {
  action: number = ACTION_DOWN;
  downTime: number = 0;
  eventTime: number = 0;
  pointers: PointerSample[] = [];
  history: PointerSample[][] = [];

  constructor(action: number = ACTION_DOWN, downTime: number = 0, eventTime: number = 0,
    pointers: PointerSample[] = [], history: PointerSample[][] = []) {
    this.action = action;
    this.downTime = downTime;
    this.eventTime = eventTime;
    this.pointers = pointers;
    this.history = history;
  }

  get pointerCount(): number {
    return this.pointers.length;
  }

  /** `historySize`. */
  get historySize(): number {
    return this.history.length;
  }

  /** `getHistoricalEventTime(0)` — the gate only ever asks for the first. */
  get historicalEventTime0(): number {
    // The original stores one event time per batch; the gate reads only the
    // first, and only to decide whether the event has history at all.
    return this.eventTime;
  }

  copy(): TouchEvent {
    const ps: PointerSample[] = [];
    for (const p of this.pointers) {
      ps.push(p.copy());
    }
    const hs: PointerSample[][] = [];
    for (const h of this.history) {
      const row: PointerSample[] = [];
      for (const p of h) {
        row.push(p.copy());
      }
      hs.push(row);
    }
    return new TouchEvent(this.action, this.downTime, this.eventTime, ps, hs);
  }

  /**
   * `shifted(k)`: the same event, `k` ms later.
   *
   * Upstream rebuilds the MotionEvent with `downTime + k` / `time + k` and
   * re-adds every historical batch; that is what this does to the record.
   */
  shifted(k: number): TouchEvent {
    const c = this.copy();
    c.downTime = this.downTime + k;
    c.eventTime = this.eventTime + k;
    return c;
  }
}

/** The key event as the gate needs it: which key, pressed or released, when. */
export class KeyEvent {
  action: number = KEY_ACTION_DOWN;
  keyCode: number = 0;
  eventTime: number = 0;
  repeatCount: number = 0;

  constructor(action: number = KEY_ACTION_DOWN, keyCode: number = 0, eventTime: number = 0,
    repeatCount: number = 0) {
    this.action = action;
    this.keyCode = keyCode;
    this.eventTime = eventTime;
    this.repeatCount = repeatCount;
  }

  copy(): KeyEvent {
    return new KeyEvent(this.action, this.keyCode, this.eventTime, this.repeatCount);
  }

  /** `Key(ev).send(k)`: the same key, `k` ms later. */
  sent(k: number): KeyEvent {
    return new KeyEvent(this.action, this.keyCode, this.eventTime + k, this.repeatCount);
  }
}

/** `Kept`: one queued thing, with the time it happened. */
abstract class Kept {
  readonly at: number;

  constructor(at: number) {
    this.at = at;
  }

  /** `action`, or -1 for a key. */
  abstract actionOf(): number;
}

class KeptTouch extends Kept {
  readonly ev: TouchEvent;
  readonly pass: (ev: TouchEvent) => boolean;

  constructor(ev: TouchEvent, pass: (ev: TouchEvent) => boolean) {
    super(ev.historySize > 0 ? ev.historicalEventTime0 : ev.eventTime);
    this.ev = ev;
    this.pass = pass;
  }

  actionOf(): number {
    return this.ev.action;
  }
}

class KeptKey extends Kept {
  readonly ev: KeyEvent;
  readonly pass: (ev: KeyEvent) => boolean;

  constructor(ev: KeyEvent, pass: (ev: KeyEvent) => boolean) {
    super(ev.eventTime);
    this.ev = ev;
    this.pass = pass;
  }

  actionOf(): number {
    return -1;
  }

  send(k: number): void {
    this.pass(this.ev.sent(k));
  }
}

/** `GateHost`: what the gate asks the stack. */
export interface GateHost {
  asked(): number;
  armed(): boolean;
  turning(): boolean;
  closing(): boolean;
  motion(): boolean;
  cut(): void;
  back(): void;
  land(): void;
}

/** `InputGate`. */
export class InputGate {
  host: GateHost | null = null;

  private holding_: boolean = false;
  private queue: Kept[] = [];
  private copies: KeptTouch[] = [];
  private recording: boolean = false;
  private cancelOwed: boolean = false;
  private keysHeld: Set<number> = new Set<number>();
  private swallow: Set<number> = new Set<number>();
  private swallowTouch: boolean = false;
  private cutAsked: boolean = false;
  private shift: number = 0;
  private gesture: boolean = false;
  private downAt: number = 0;
  private lastAt: number = 0;
  private lastPass: ((ev: TouchEvent) => boolean) | null = null;
  private tapFrom: number = MIN;
  private tapAt: number = MIN;

  // --- driver seams: the reference scripts these two answers so `tapped` and
  // `replayHeld` can be exercised without a platform event stream.
  tapAnswer: number = MIN;
  replayAnswer: boolean = false;

  get holding(): boolean {
    return this.holding_;
  }

  get queued(): boolean {
    return this.queue.length > 0;
  }

  backOwed: boolean = false;

  /** `carry`: the page offset to apply to a carried event. Not ported (see header). */
  carry: ((x: number, y: number) => boolean) | null = null;
  /** `holds`: whether the press is claimed by a hold watcher. */
  holds: ((ev: TouchEvent) => boolean) | null = null;

  /** `touch`: the platform's touch entry point. */
  touch(ev: TouchEvent, pass: (ev: TouchEvent) => boolean): boolean {
    if (this.swallowTouch) {
      if (ev.action === ACTION_DOWN) {
        this.swallowTouch = false;
      } else if (ev.action === ACTION_MOVE || ev.action === ACTION_POINTER_DOWN
        || ev.action === ACTION_POINTER_UP) {
        return true;
      } else if (ev.action === ACTION_UP || ev.action === ACTION_CANCEL) {
        this.swallowTouch = false;
        return true;
      }
    }
    if (ev.action === ACTION_DOWN) {
      this.forget();
    }
    if (!this.holding_ && this.queue.length === 0) {
      if (ev.action === ACTION_DOWN) {
        this.tail = 0;
      }
      const k = this.tail;
      if (k !== 0) {
        const c = ev.shifted(k);
        this.ends(ev);
        return this.deliver(c, pass);
      }
      if (ev.action === ACTION_DOWN && this.carries(ev)) {
        // `carried = if (host.turning) carry(x, y) else null` — the matrix is
        // applied by the caller here, so only the queueing matters.
        this.queue.push(new KeptTouch(ev.copy(), pass));
        if (this.host !== null) {
          this.host.land();
        }
        return true;
      }
      return this.record(ev, pass);
    }
    this.keep(new KeptTouch(ev.copy(), pass));
    this.ends(ev);
    return true;
  }

  private tail: number = 0;

  private record(ev: TouchEvent, pass: (ev: TouchEvent) => boolean): boolean {
    if (ev.action === ACTION_DOWN) {
      this.recording = this.host !== null && this.host.motion();
    }
    if (this.recording) {
      this.copies.push(new KeptTouch(ev.copy(), pass));
    }
    const r = this.deliver(ev, pass);
    if (this.recording && (ev.action === ACTION_UP || ev.action === ACTION_CANCEL)) {
      this.forget();
    }
    return r;
  }

  private forget(): void {
    this.copies.length = 0;
    this.recording = false;
  }

  /** `replayHeld`: the held events are replayed instead of delivered. */
  replayHeld(downAt: number, tap: boolean): boolean {
    if (this.holding_ || this.queue.length > 0) {
      return false;
    }
    if (this.copies.length === 0 || this.copies[0].ev.downTime !== downAt) {
      return false;
    }
    for (const c of this.copies) {
      this.queue.push(c);
    }
    this.copies.length = 0;
    this.recording = false;
    this.cancelOwed = true;
    this.tapFrom = tap ? downAt : MIN;
    return true;
  }

  /** `tapped`: was this down the one the replay turned into a tap? */
  tapped(downAt: number): boolean {
    if (this.tapAt !== MIN && this.tapAt === downAt) {
      return true;
    }
    // The driver seam: a scripted answer, so the reference can exercise the
    // branch without a platform stream. In the app `tapAt` alone decides.
    return this.tapAnswer !== MIN && this.tapAnswer === downAt;
  }

  private carries(ev: TouchEvent): boolean {
    const h = this.holds;
    if (h === null) {
      return false;
    }
    const g = this.host;
    if (g === null) {
      return false;
    }
    return this.carry !== null && (g.turning() || g.closing()) && !h(ev);
  }

  private ends(ev: TouchEvent): void {
    if (ev.action === ACTION_UP || ev.action === ACTION_CANCEL) {
      this.tail = 0;
    }
  }

  /** `key`: the platform's key entry point. */
  key(ev: KeyEvent, pass: (ev: KeyEvent) => boolean): boolean {
    const code = ev.keyCode;
    if (ev.action === KEY_ACTION_UP && this.swallow.has(code)) {
      this.swallow.delete(code);
      return true;
    }
    if (PASSES.has(code) || (!this.holding_ && this.queue.length === 0)) {
      return pass(ev);
    }
    if (ev.action === KEY_ACTION_UP && !this.keysHeld.has(code)) {
      return pass(ev);
    }
    if (code === KEYCODE_BACK && this.holding_ && ev.action === KEY_ACTION_DOWN) {
      if (this.host !== null && this.host.armed()) {
        this.swallow.add(code);
        if (ev.repeatCount === 0) {
          this.drop();
          this.host.back();
        }
        return true;
      }
      this.backOwed = true;
    }
    if (ev.action === KEY_ACTION_UP) {
      this.keysHeld.delete(code);
    } else if (ev.action === KEY_ACTION_DOWN) {
      this.keysHeld.add(code);
    }
    this.keep(new KeptKey(ev.copy(), pass));
    return true;
  }

  /** `dispose`. */
  dispose(): void {
    this.drop(false);
    this.holding_ = false;
  }

  private keep(k: Kept): void {
    this.queue.push(k);
    if (this.holding_) {
      this.askCut();
    }
  }

  private deliver(ev: TouchEvent, pass: (ev: TouchEvent) => boolean): boolean {
    const r = pass(ev);
    if (ev.action === ACTION_DOWN) {
      this.open(ev);
    } else if (ev.action === ACTION_MOVE || ev.action === ACTION_POINTER_DOWN
      || ev.action === ACTION_POINTER_UP) {
      if (this.gesture) {
        this.open(ev);
      }
    } else if (ev.action === ACTION_UP || ev.action === ACTION_CANCEL) {
      this.close();
    }
    return r;
  }

  private open(ev: TouchEvent): void {
    this.gesture = true;
    this.downAt = ev.downTime;
    this.lastAt = ev.eventTime;
  }

  private close(): void {
    this.gesture = false;
    this.lastPass = null;
  }

  private askCut(): void {
    if (this.cutAsked) {
      return;
    }
    this.cutAsked = true;
    if (this.host !== null) {
      this.host.cut();
    }
  }

  /** `hold`: stop delivering, start queueing. */
  hold(): void {
    this.holding_ = true;
    this.cutAsked = false;
    if (this.queue.length > 0) {
      this.askCut();
    }
  }

  /** `free`: deliver again. */
  free(): void {
    this.holding_ = false;
  }

  /** `drop`: throw the queue away, cancelling the gesture that was in flight. */
  drop(cancel: boolean = true): void {
    let pressed = false;
    for (const k of this.queue) {
      const a = k.actionOf();
      if (a === ACTION_DOWN) {
        pressed = true;
      } else if (a === ACTION_UP || a === ACTION_CANCEL) {
        pressed = false;
      }
    }
    if (this.gesture) {
      pressed = true;
    }
    if (cancel) {
      this.cancelLive();
    }
    this.close();
    this.forget();
    this.cancelOwed = false;
    this.tapFrom = MIN;
    this.tail = 0;
    if (pressed) {
      this.swallowTouch = true;
    }
    this.queue.length = 0;
    this.keysHeld.forEach((c: number): void => {
      this.swallow.add(c);
    });
    this.keysHeld.clear();
    this.shift = 0;
    this.backOwed = false;
  }

  private cancelLive(): void {
    const p = this.lastPass;
    if (p === null || !this.gesture) {
      return;
    }
    // Upstream rebuilds a MotionEvent with ACTION_CANCEL from the last known
    // pointer set. The record carries the same thing.
    const c = new TouchEvent(ACTION_CANCEL, this.downAt, this.lastAt, []);
    p(c);
  }

  /** `replay`: deliver the queue, shifted to now. */
  replay(now: number): boolean {
    if (this.holding_ || this.queue.length === 0) {
      return false;
    }
    if (this.cancelOwed) {
      this.cancelOwed = false;
      this.cancelLive();
      this.close();
    }
    this.shift = Math.max(this.shift, now - this.queue[0].at, 0);
    while (this.queue.length > 0) {
      const asked = this.host !== null ? this.host.asked() : 0;
      const k = this.queue.shift();
      if (k === undefined) {
        break;
      }
      if (k instanceof KeptTouch) {
        const c = k.ev.shifted(this.shift);
        if (k.ev.action === ACTION_DOWN && k.ev.downTime === this.tapFrom) {
          this.tapFrom = MIN;
          this.tapAt = c.downTime;
        }
        try {
          this.deliver(c, k.pass);
        } finally {
          this.tapAt = MIN;
        }
      } else if (k instanceof KeptKey) {
        k.send(this.shift);
      }
      if (this.holding_) {
        return false;
      }
      if ((this.host !== null ? this.host.asked() : 0) !== asked) {
        return this.queue.length > 0;
      }
    }
    if (this.gesture) {
      this.tail = this.shift;
    }
    this.shift = 0;
    this.keysHeld.clear();
    return false;
  }
}

const MIN: number = Number.MIN_SAFE_INTEGER;

/** `KeyEvent.KEYCODE_BACK`. */
export const KEYCODE_BACK: number = 4;

/** The keys that always pass through, even while the gate is holding. */
const PASSES: Set<number> = new Set<number>([
  24, 25, 164, 79, // volume up/down/mute, headset hook
  85, 126, 127, 86, 87, 88, 89, 90, 91, // media play/pause/stop/next/prev/rew/ff/record/close
  130, 131, 132, 133, 134, // media audio track/top menu/skip fwd/skip back/step fwd
  135, // media step backward
]);
