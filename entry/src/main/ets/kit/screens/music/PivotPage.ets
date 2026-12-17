// Ported 1:1 from kit/screens/.../music/PivotPage.kt (GPL-3.0-or-later).
//
// The base class for a page you can swipe sideways between pivots. It adds the
// eight verbs the swipe arbiter and the frame pump call, and nothing else: every
// page that has pivots implements them in its own terms (the hub shifts focus
// between panes, the queue slides a single list).
//
// Fidelity notes.
//   * `abstract val switchDir` becomes a field with a default of 1, because
//     ArkTS has no abstract properties. `HubModel` assigns it in `switchTo`.
//   * The `Modifier` helpers at the bottom of the original (`pivotWatch`,
//     `pivotPan`) are Compose plumbing and belong to the host, not here — the
//     `pivotPan` *function* below is the `Pan` it builds, which is plain logic,
//     and `pivotWatch` is the host's first-down hook (`Index`'s `tap.onPress`).
//   * `pivotSwitchEnd()` is kept whole: it is the length of the pivot transition,
//     and both the model and the chrome ask for it.
//   * `pivot` lives on `PageModel`, exactly as the original's `PageModels.kt:20`
//     puts it there, so `pivotSwitch` / `pivotLand` can read it off a `PivotPage`.

import { Tok } from '../../../gen/Tok';
import { PageModel } from './MusicPage';
import { Chrome } from '../../Chrome';
import type { Pan } from '../../touch/Arbiter';
import { Swipe } from '../../touch/Gesture';

/** `pivotSwitchEnd()`: how long a pivot switch takes, in milliseconds. */
export function pivotSwitchEnd(): number {
  return Math.trunc(Tok.motion_pivotOut + Math.max(Tok.motion_pivotRows, Tok.motion_pivotRowFade));
}

/** `pivotBy(s)`: which way a horizontal swipe moves the pivot — PivotPage.kt:68-72. */
export function pivotBy(s: number): number {
  if (s === Swipe.Left) {
    return 1;
  }
  if (s === Swipe.Right) {
    return -1;
  }
  return 0;
}

/** `pivotSwitch(m, chrome, to, now)`: PivotPage.kt:58-66. */
export function pivotSwitch(m: PivotPage, chrome: Chrome, to: number, now: number): void {
  if (to === m.pivot) {
    if (m.toTop(now)) {
      m.poke();
    }
    return;
  }
  m.haltList();
  if (m.switchTo(to, now)) {
    chrome.switchTo(m.pivot, now, m.switchDir);
  }
  m.poke();
}

/** `pivotLand(m, chrome, now)`: PivotPage.kt:51-56 — a switch that is still moving lands. */
export function pivotLand(m: PivotPage, chrome: Chrome, now: number): void {
  if (!m.motionActive(now)) {
    return;
  }
  m.land();
  chrome.select(m.pivot);
  m.poke();
}

/** `pivotPan`'s `Pan`: PivotPage.kt:74-96. */
class PivotPan implements Pan {
  private readonly m: PivotPage;
  private readonly chrome: Chrome;
  private readonly ppu: () => number;
  private readonly now: () => number;
  private readonly ok: () => boolean;
  private from: number = 0.0;

  constructor(m: PivotPage, chrome: Chrome, ppu: () => number, now: () => number, ok: () => boolean) {
    this.m = m;
    this.chrome = chrome;
    this.ppu = ppu;
    this.now = now;
    this.ok = ok;
  }

  begin(x: number, origin: number, downX: number, downY: number): boolean {
    if (!this.ok()) {
      return false;
    }
    this.from = origin;
    this.m.unpress(this.now());
    this.drag(x);
    return true;
  }

  drag(x: number): void {
    this.m.drag((x - this.from) / this.ppu(), this.now());
    this.m.poke();
  }

  end(s: number): void {
    const d = pivotBy(s);
    const t = this.now();
    if (d !== 0 && this.m.canSwitch(d)) {
      pivotSwitch(this.m, this.chrome, this.m.pivot + d, t);
    } else {
      this.m.release(t);
    }
    this.m.poke();
  }

  /** `Pan.cancel()` is `end(Swipe.None)` upstream (Arbiter.kt:462). */
  cancel(): void {
    this.end(Swipe.None);
  }
}

/** `pivotPan(m, chrome, ppu, now, ok)`: PivotPage.kt:74-96. */
export function pivotPan(m: PivotPage, chrome: Chrome, ppu: () => number, now: () => number,
  ok: () => boolean): Pan {
  return new PivotPan(m, chrome, ppu, now, ok);
}

export abstract class PivotPage extends PageModel {
  /** `switchDir`: +1 when the incoming pivot is to the right, -1 when left. */
  switchDir: number = 1;

  /** `canSwitch(d)`: is there a pivot `d` away? */
  abstract canSwitch(d: number): boolean;

  /** `switchTo(p, now)`: start moving to pivot `p`; false when it is the same one. */
  abstract switchTo(p: number, now: number): boolean;

  /** `drag(dxU)`: the finger moved, in units. */
  abstract drag(dxU: number, now: number): void;

  /** `release(now)`: the finger lifted. */
  abstract release(now: number): void;

  /** `land()`: the switch is over. */
  abstract land(): void;

  /** `dragX(now, ppu)`: how far the whole page is offset, in pixels. */
  abstract dragX(now: number, ppu: number): number;

  /** `motionActive(now)`: is a pivot switch still moving? */
  abstract motionActive(now: number): boolean;

  /** `toTop(now)`: the same pivot was asked for again; scroll it to the top. */
  toTop(now: number): boolean {
    return false;
  }

  /** `haltList()`: stop whatever list is coasting. */
  abstract haltList(): void;

  /** `poke()`: wake the frame pump because something changed. */
  abstract poke(): void;

  /** `unpress(now)`: a press that was holding focus ended. */
  unpress(now: number): void {
  }

  /** `dropUnpress()`: forget every held press. */
  dropUnpress(): void {
  }
}
