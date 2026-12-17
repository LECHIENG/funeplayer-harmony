// Ported 1:1 from kit/screens/.../host/SeekHold.kt (GPL-3.0-or-later).
//
// The seek hold: one long press that walks the position with `SeekRamp` while
// the volume HUD (or the now-playing page) shows the readout, and at the end of
// the track waits for the player to land on the next one instead of running
// past it.
//
// What is not ported, and why:
//   * the coroutine plumbing — `scope`, `poke: Channel`, `idle(at)`,
//     `wakeAt(at)`, `call: Job?`, `events: Job?`, `withTimeoutOrNull` and
//     `after?.join()`. The shell has one frame pump that ticks every frame, so
//     there is nothing to wait on; `send` and `runIn` call the player
//     synchronously, so a call is never in flight and `call?.isActive` is
//     always false; and the player events arrive through `edge`, which the
//     shell forwards from its engine-event callback instead of collecting a
//     flow.
//   * `outcome(e)` — `PLAYING` is the original's list of "the player is busy"
//     exception classes; the port's `next()` / `seek()` do not throw those, so
//     every error takes the original's `outcome` path: log the message and end
//     the hold.
//
// Fidelity notes.
//   * Kotlin `Long` is `number` here. Every Long is a millisecond stamp, a
//     position or a duration, far below 2^53, so the arithmetic stays exact.
//   * ArkTS forbids a field and a method with the same name, so the `holds`
//     method is `holdsOf` (the `holds` set keeps its name) and the three
//     observable properties keep their names over `dirV` / `targetV` / `durV`.

import { Tok } from '../../../gen/Tok';
import { Card } from '../../api/Library';
import { EngineEvent } from '../../play/Engine';
import { PlayerState, Repeat } from '../../np/Track';
import { VolumeHud } from '../../overlay/Volume';
import { SeekRamp, SeekStep } from '../../scrub/SeekRamp';

/** `Hold`: which input is holding the seek. */
export enum Hold { Glyph, Key }

/** `Refuse`: what makes a seek hold impossible right now. */
export class Refuse {
  readonly variant: boolean;
  readonly card: Card;

  constructor(variant: boolean, card: Card) {
    this.variant = variant;
    this.card = card;
  }
}

/** What `SeekHold` needs of the player: the two calls the hold makes. */
export interface SeekPlayer {
  next(): void;

  seek(ms: number): void;
}

/** `SeekHold`: one hold over one seek drag. */
export class SeekHold {
  private readonly hud: VolumeHud;
  private readonly log: (line: string) => void;
  private readonly now: () => number;
  private readonly moved: (dir: number, pos: number, dur: number) => void;
  private readonly ramp: SeekRamp = new SeekRamp();
  private readonly holds: Set<Hold> = new Set<Hold>();
  private readonly keys: (() => boolean)[] = [];
  private player: SeekPlayer | null = null;
  private track: number | null = null;
  private service: boolean = false;
  private askIndex: number = -1;
  private asking: boolean = false;
  private landTrack: number | null = null;
  private gone: boolean = false;
  private followed: number = 0;
  private followAt: number = -1;
  private opened: boolean = false;
  private gen: number = 0;
  private edgeGen: number = -1;
  private dirV: number = 0;
  private targetV: number = 0;
  private durV: number = 0;

  constructor(hud: VolumeHud, log: (line: string) => void, now: () => number,
    moved: (dir: number, pos: number, dur: number) => void) {
    this.hud = hud;
    this.log = log;
    this.now = now;
    this.moved = moved;
  }

  get dir(): number {
    return this.dirV;
  }

  get target(): number {
    return this.targetV;
  }

  get dur(): number {
    return this.durV;
  }

  get on(): boolean {
    return this.ramp.on;
  }

  /** `holds(h)`. */
  holdsOf(h: Hold): boolean {
    return this.holds.has(h);
  }

  start(dir: number, h: Hold, at: number, p: SeekPlayer, st: PlayerState, pos: number,
    from: Refuse, held: () => boolean, open: () => boolean): boolean {
    if (from.variant || from.card !== Card.Present || st.queueSize === 0
      || (st.track === null && st.service === null)) {
      return false;
    }
    if (h === Hold.Glyph && st.durationMs <= 0) {
      return false;
    }
    if (this.ramp.on) {
      this.ramp.join(dir, at);
    } else {
      const d = st.durationMs;
      if (dir > 0 && d <= 0) {
        return false;
      }
      this.gen++;
      this.edgeGen = this.gen;
      this.opened = open();
      this.ramp.start(dir, at, pos, d);
      this.player = p;
      this.track = st.track;
      this.service = st.track === null && st.service !== null;
      this.asking = false;
      this.landTrack = null;
      this.gone = false;
      this.followed = pos;
      this.followAt = -1;
    }
    this.holds.add(h);
    if (h === Hold.Key) {
      this.keys.push(held);
    }
    return true;
  }

  endHold(h: Hold, at: number): void {
    if (!this.holds.delete(h)) {
      return;
    }
    if (h === Hold.Key) {
      this.keys.length = 0;
    }
    if (this.holds.size === 0 && this.ramp.on) {
      this.ramp.release(at);
    }
  }

  /** `edge(e)`: the player events this hold's generation cares about. */
  edge(e: EngineEvent): void {
    if (this.edgeGen !== this.gen || !this.ramp.on || this.gone) {
      return;
    }
    if (e.kind === EngineEvent.ENDED) {
      if (e.track === this.track && !this.ramp.waiting) {
        this.gone = true;
      }
    } else if (e.kind === EngineEvent.STARTED) {
      if (this.ramp.waiting && this.asking) {
        this.landTrack = e.track;
      } else if (e.track !== this.track || this.ramp.edgeHeld) {
        this.gone = true;
      }
    }
  }

  tick(at: number, st: PlayerState, pos: number, variant: boolean, plate: boolean): boolean {
    if (!this.ramp.on) {
      return false;
    }
    if (variant || this.gone || (!this.ramp.waiting && st.track !== this.track)) {
      this.end(false, at);
      return false;
    }
    if (this.holds.has(Hold.Key)) {
      let removed = false;
      for (let i = this.keys.length - 1; i >= 0; i--) {
        if (!this.keys[i]()) {
          this.keys.splice(i, 1);
          removed = true;
        }
      }
      if (removed && this.keys.length === 0) {
        this.holds.delete(Hold.Key);
        if (this.holds.size === 0 && !this.ramp.released) {
          this.ramp.release(at);
        }
      }
    }
    if (this.ramp.waiting) {
      if (this.asking && (st.index === this.askIndex + 1
        || (this.landTrack !== null && st.track === this.landTrack))) {
        this.asking = false;
        this.landTrack = null;
        this.track = st.track;
        this.followed = pos;
        if (st.durationMs <= 0) {
          this.end(false, at);
          return false;
        }
        if (this.ramp.land(at, st.durationMs)) {
          this.end(true, at);
          return false;
        }
      } else if (at >= this.ramp.waitEnd()) {
        this.end(false, at);
        return false;
      } else {
        return true;
      }
    }
    if (this.ramp.finalDue() >= 0) {
      if (at < this.ramp.finalDue()) {
        return true;
      }
      this.ramp.finalStep();
      this.end(true, at);
      return false;
    }
    if (this.ramp.step(at) === SeekStep.RUN_IN) {
      if (st.index >= st.queueSize - 1 && st.repeat !== Repeat.All) {
        this.ramp.holdEdge();
      } else if (!this.runIn(at, st)) {
        return false;
      }
    }
    if (this.dirV !== this.ramp.dir || this.targetV !== this.ramp.target
      || this.durV !== this.ramp.dur) {
      this.dirV = this.ramp.dir;
      this.targetV = this.ramp.target;
      this.durV = this.ramp.dur;
      this.moved(this.dirV, this.targetV, this.durV);
    }
    if (plate) {
      this.hud.seekShow(this.ramp.dir, this.ramp.target, this.ramp.dur, at, this.opened);
      this.hud.keyHold(this.holds.has(Hold.Key), at);
      this.opened = false;
    }
    this.follow(at);
    return true;
  }

  private runIn(at: number, st: PlayerState): boolean {
    const p = this.player;
    if (p === null) {
      return true;
    }
    const g = this.gen;
    this.asking = true;
    this.askIndex = st.index;
    try {
      p.next();
    } catch (e) {
      this.log(`seek hold: ${(e as Error).message}`);
      if (g === this.gen && this.ramp.on) {
        this.end(false, this.now());
      }
    }
    if (st.playing) {
      return true;
    }
    this.end(false, at);
    return false;
  }

  private follow(at: number): void {
    if (this.ramp.waiting || this.service || this.ramp.target === this.followed) {
      return;
    }
    if (this.followAt >= 0 && at - this.followAt < Math.trunc(Tok.seekTickMs)) {
      return;
    }
    this.followed = this.ramp.target;
    this.followAt = at;
    this.send(this.ramp.target);
  }

  private send(ms: number): void {
    const p = this.player;
    if (p === null) {
      return;
    }
    const g = this.gen;
    try {
      p.seek(ms);
    } catch (e) {
      this.log(`seek hold: ${(e as Error).message}`);
      if (g === this.gen && this.ramp.on) {
        this.end(false, this.now());
      }
    }
  }

  end(final: boolean, at: number): void {
    if (!this.ramp.on) {
      return;
    }
    if (final && this.ramp.target !== this.followed) {
      this.send(this.ramp.target);
    }
    this.ramp.stop();
    this.holds.clear();
    this.keys.length = 0;
    this.asking = false;
    this.landTrack = null;
    this.gone = false;
    this.opened = false;
    this.dirV = 0;
    this.targetV = 0;
    this.durV = 0;
    this.moved(0, 0, 0);
    this.hud.keyHold(false, at);
    if (final) {
      this.hud.seekFinal(at);
    } else {
      this.hud.seekDrop(at);
    }
  }
}
