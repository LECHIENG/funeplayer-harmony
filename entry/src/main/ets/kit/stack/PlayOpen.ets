// Ported 1:1 from kit/kit/.../stack/PlayOpen.kt and stack/Held.kt
// (GPL-3.0-or-later).
//
// `PlayOpen` is the handle a "play this now" tap gets: the stack holds the input
// gate shut while it decides whether the new page can be shown, and the handle
// tells it when the page is ready or when it failed, or lets it expire after
// `boundMs`. `Held` is the record of a press the stack is watching for a hold
// gesture: when it started, what it started on, which edge band it came from,
// and the `seq` it was armed under (so a turn that happened in between makes the
// hold stale).
//
// Upstream `onMain` asserts the caller is on the Android main thread. There is
// one thread here, so the check has nothing to assert.

import { GestureEdge } from '../touch/Gesture';

/** `PlayOpen.State`. */
export enum PlayOpenState {
  Pending,
  Local,
  Armed,
  Released,
  Refused,
}

/** `PlayOpen`: the handle a play-now tap returns. */
export class PlayOpen {
  readonly tapAt: number;
  readonly boundMs: number;
  private readonly onDone: (h: PlayOpen) => void;
  private readonly onFail: (h: PlayOpen) => void;

  state: PlayOpenState = PlayOpenState.Pending;
  latch: number = -1; // -1 null, 0 Done, 1 Fail
  doneAt: number = -1;

  constructor(tapAt: number, boundMs: number, onDone: (h: PlayOpen) => void,
    onFail: (h: PlayOpen) => void) {
    this.tapAt = tapAt;
    this.boundMs = boundMs;
    this.onDone = onDone;
    this.onFail = onFail;
  }

  /** `bound`: the moment the open gives up. */
  get bound(): number {
    return this.tapAt + this.boundMs;
  }

  done(): void {
    this.onDone(this);
  }

  fail(): void {
    this.onFail(this);
  }
}

/** `Latch`. */
export const LATCH_NONE: number = -1;
export const LATCH_DONE: number = 0;
export const LATCH_FAIL: number = 1;

/** `OpenForm`: which way a play open treats the page it is replacing. */
export enum OpenForm {
  Push,
  Cut,
  Keep,
}

/** `Held`: a press the stack is watching for a hold. */
export class Held {
  readonly at: number;
  readonly target: boolean;
  readonly band: GestureEdge;
  readonly seq: number;
  readonly dev: boolean;

  constructor(at: number, target: boolean, band: GestureEdge, seq: number, dev: boolean = false) {
    this.at = at;
    this.target = target;
    this.band = band;
    this.seq = seq;
    this.dev = dev;
  }
}

/** `onMain`: upstream checks the Android main thread; there is only one here. */
export function onMain(what: string): void {
}
