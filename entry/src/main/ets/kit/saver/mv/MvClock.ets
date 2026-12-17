// Ported from kit/kit/.../kit/saver/mv/MvClock.kt (GPL-3.0-or-later):
// the saver-MV position clock — dead-reckons the track position between
// updates with a small gain correction and snaps on seeks.

import { WORD_SLACK_MS } from '../SaverWords';

const RATE: number = 1024;
const GAIN: number = 4;
const REACH: number = 256;
const TWO: number = 2;

export class MvClock {
  private at: number = -1;
  private pos: number = 0;
  private top: number = 0;
  private rate: number = RATE;
  private run: boolean = false;
  private step: number = 0;
  lastRaw: number = -1;
  lastNow: number = -1;

  reset(): void {
    this.at = -1;
    this.step = 0;
    this.lastRaw = -1;
    this.lastNow = -1;
  }

  raw(p: (() => number) | null, now: number): number {
    return p === null ? -1 : p();
  }

  posAt(p: (() => number) | null, now: number): number {
    if (this.at < 0) {
      return this.raw(p, now);
    }
    const ahead = this.run ? Math.min(Math.floor((now - this.at) * this.rate / RATE), this.top - this.pos) : 0;
    return this.pos + Math.max(0, ahead);
  }

  stepAt(p: (() => number) | null, now: number): boolean {
    const raw = this.raw(p, now);
    const est = this.posAt(p, now);
    if (raw < 0 || p === null) {
      this.at = -1;
      this.step = 0;
      this.run = false;
    } else {
      const running = p() > raw;
      const d = this.lastRaw >= 0 ? raw - this.lastRaw : 0;
      if (!running) {
        this.step = 0;
      } else if (d > 0 && d <= WORD_SLACK_MS) {
        this.step = d;
      }
      const err = raw + Math.floor(this.step / TWO) - est;
      const snap = this.at < 0 || err > WORD_SLACK_MS || err < -WORD_SLACK_MS || (!running && est < raw);
      this.pos = snap ? raw : est;
      this.at = now;
      this.top = raw + WORD_SLACK_MS;
      this.rate = (snap || !running) ? RATE
        : RATE + Math.max(-REACH, Math.min(REACH, err * GAIN));
      this.run = running;
    }
    const seek = raw >= 0 && this.lastRaw >= 0 && this.lastNow >= 0
      && (raw < this.lastRaw - WORD_SLACK_MS || raw > this.lastRaw + (now - this.lastNow) + WORD_SLACK_MS);
    if (seek) {
      this.pos = raw;
    }
    this.lastRaw = raw;
    this.lastNow = now;
    return seek;
  }
}