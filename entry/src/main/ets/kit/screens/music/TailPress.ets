// Port-side addition — there is no counterpart in the original (GPL-3.0-or-later).
//
// What this file is. The music pages (hub, playlists, list view, queue) arm their
// press through `PressSlots`, whose `tap(now, acts = true)` cuts the ring and the
// lit value the moment a tap acts (`cutAt = now`, Motion.ets `Press.tap`). The
// rows pages — settings, home, menu, jump grid — instead keep the row alive after
// the finger: `LitRow` flashes the row to full alpha until the focus cross-fade
// ends, and `Glow.idleUp` holds the glow until the touch-return delay. This file
// lets a music pane answer a tap the rows-page way without the host changing a
// single call site: `TailPress` *is* the pane's `PressSlots`, so `pane.press.tap(now)`
// keeps working.
//
// What it changes, and what it does not.
//   * `tap` passes `acts = false` to `Press.tap`, so `cutAt` becomes the
//     touch-return delay instead of `now` — the same hold `Glow.idleUp` gives
//     (`until = now + Tok.motion_touchReturnDelay`, then the level ends).
//   * `untap` / `cancel` are untouched: `Press.cancel` fades the scale and the lit
//     value over `Tok.motion_press`, which is what `Glow.fade` does.
//   * `down` is untouched; the pane is only told about it.
//   * The pane is told about every press event so it can run its `LitRow`.

import { PressSlots } from '../../PressSlots';

/** `TailHost`: the pane a `TailPress` reports to. */
export interface TailHost {
  /** `tailDown(key, now)`: a finger (or the keyboard) landed on `key`. */
  tailDown(key: number, now: number): void;

  /** `tailTap(now)`: the press became a tap that acts. */
  tailTap(now: number): void;

  /** `tailUp(now)`: the press was cancelled, or the activation was taken back. */
  tailUp(now: number): void;

  /** `tailDrop()`: everything stops without animating. */
  tailDrop(): void;
}

/** `TailPress`: a pane's press slots that leave the rows-page tail on a tap. */
export class TailPress extends PressSlots {
  private readonly host: TailHost;

  constructor(host: TailHost) {
    super();
    this.host = host;
  }

  down(item: number, now: number): void {
    super.down(item, now);
    this.host.tailDown(item, now);
  }

  tap(now: number, acts: boolean = true): void {
    // `acts` is ignored on purpose: an acting tap must not cut the ring and the
    // glow the way the music pages' `acts = true` does.
    super.tap(now, false);
    this.host.tailTap(now);
  }

  untap(now: number): void {
    super.untap(now);
    this.host.tailUp(now);
  }

  cancel(now: number): void {
    super.cancel(now);
    this.host.tailUp(now);
  }

  drop(): void {
    super.drop();
    this.host.tailDrop();
  }

  reset(): void {
    super.reset();
    this.host.tailDrop();
  }
}
