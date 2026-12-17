// Ported 1:1 from kit/kit/.../kit/scrub/SeekRamp.kt (GPL-3.0-or-later).
//
// The seek drag's curve: `target` walks toward the track edge in steps that get
// bigger the longer the finger is held, and at the edge it waits for the player
// to land on the next track instead of running past the end.
//
// Fidelity notes. Kotlin's `Long` arithmetic is exact here because every value
// stays under 2^53 (durations are capped at 3.6e6 ms), so plain JS numbers are
// used and every division is `Math.trunc` — Kotlin's Long `/` truncates toward
// zero, which is what the step schedule depends on. `max`/`min`/`coerceIn` are
// inlined as Math.max / Math.min / a clamp, and `Tok` values are the generated
// floats converted to the Long the original asks for with `toLong()`.

import { Tok } from '../../gen/Tok';

/** `SeekRamp.Step`. */
export class SeekStep {
  static readonly NONE: number = 0;
  static readonly MOVED: number = 1;
  static readonly RUN_IN: number = 2;

  static nameOf(v: number): string {
    switch (v) {
      case SeekStep.MOVED:
        return 'Moved';
      case SeekStep.RUN_IN:
        return 'RunIn';
      default:
        return 'None';
    }
  }
}

/** `SeekRamp`: the state machine behind one seek drag. */
export class SeekRamp {
  private _dir: number = 0;
  private _steps: number = 0;
  private _target: number = 0;
  private _dur: number = 0;
  private _edgeHeld: boolean = false;

  private t0: number = 0;
  private stood: number = 0;
  private next: number = 0;
  private carry: number = 0;
  private waitAt: number = -1;
  private finalAt: number = -1;
  private finalSize: number = 0;
  private finalOwed: boolean = false;

  get dir(): number {
    return this._dir;
  }

  get steps(): number {
    return this._steps;
  }

  get target(): number {
    return this._target;
  }

  get dur(): number {
    return this._dur;
  }

  get edgeHeld(): boolean {
    return this._edgeHeld;
  }

  get on(): boolean {
    return this._dir !== 0;
  }

  get waiting(): boolean {
    return this.waitAt >= 0;
  }

  get released(): boolean {
    return this.finalAt >= 0 || this.finalOwed;
  }

  /** `margin()`: the distance from the end a forward drag stops short of. */
  private margin(): number {
    return Math.trunc(Tok.seekEndMarginMs);
  }

  start(dir: number, now: number, from: number, dur: number): void {
    this._dir = dir;
    this._steps = 0;
    this.t0 = now;
    this.next = now;
    this.stood = 0;
    this.carry = 0;
    this.waitAt = -1;
    this.finalAt = -1;
    this.finalSize = 0;
    this._edgeHeld = false;
    this.finalOwed = false;
    this._target = dir > 0 ? Math.min(from, Math.max(0, dur - this.margin())) : from;
    this._dur = dur;
  }

  join(dir: number, now: number): void {
    this._dir = dir;
    if (dir < 0) {
      this._edgeHeld = false;
    }
    this.finalAt = -1;
    this.next = Math.max(this.next, now);
    this.finalOwed = false;
  }

  stepDue(): number {
    if (this._dir !== 0 && this.waitAt < 0 && this.finalAt < 0 && !this._edgeHeld && !this.finalOwed
      && !(this._dir < 0 && this._target === 0)) {
      return this.next;
    }
    return -1;
  }

  finalDue(): number {
    return this._dir !== 0 ? this.finalAt : -1;
  }

  waitEnd(): number {
    return this._dir !== 0 && this.waitAt >= 0 ? this.waitAt + Math.trunc(Tok.seekRunInMs) : -1;
  }

  sizeAt(at: number): number {
    const stage = Math.trunc(Math.max(0, at - this.t0 - this.stood) / Math.trunc(Tok.seekStageMs));
    return Math.min(Math.trunc(Tok.seekTickStepMs) * (1 + stage), Math.trunc(Tok.seekStepMaxMs));
  }

  step(now: number): number {
    let r = SeekStep.NONE;
    while (this.stepDue() >= 0 && now >= this.next) {
      const size = this.sizeAt(this.next);
      const edge = this._dur - this.margin();
      if (this._dir > 0 && this._target >= edge) {
        this.carry = this._target + size - edge + size;
        this.waitAt = this.next;
        return SeekStep.RUN_IN;
      }
      const to = this._dir > 0 ? Math.min(edge, this._target + size)
        : Math.max(0, this._target - size);
      this.next += Math.trunc(Tok.seekRampMs);
      this._steps++;
      if (to !== this._target) {
        this._target = to;
        r = SeekStep.MOVED;
      }
    }
    return r;
  }

  holdEdge(): void {
    this.waitAt = -1;
    this._edgeHeld = true;
  }

  land(now: number, dur: number): boolean {
    this._dur = dur;
    this._target = Math.min(Math.max(this.carry, 0), Math.max(0, dur - this.margin()));
    this.stood += now - this.waitAt;
    this.waitAt = -1;
    this.next = now + Math.trunc(Tok.seekRampMs);
    return this.finalOwed;
  }

  release(now: number): void {
    if (this.waitAt >= 0) {
      this.finalOwed = true;
    } else {
      this.finalAt = now + Math.trunc(Tok.motion_volumePressOff);
      this.finalSize = this.sizeAt(now);
    }
  }

  finalStep(): number {
    const edge = Math.max(0, this._dur - this.margin());
    this._target = this._dir > 0 ? Math.min(edge, this._target + this.finalSize)
      : Math.max(0, this._target - this.finalSize);
    return this._target;
  }

  stop(): void {
    this._dir = 0;
  }
}
