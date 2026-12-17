// Ported 1:1 from app/src/main/kotlin/net/seilent/funeplayer/launcher/ui/LyricsOffset.kt
// (GPL-3.0-or-later): the app's `OffsetEdit` behind the lyric-offset sheet.
//
// What is not ported: `entry(adjust)`'s body and the private `set(ms)` it would
// hand to a typed entry. The original asks the host to have an offset typed
// (`typed(offsetAsk(shownMs, adjust, ::set))`); the typed-entry branch has no
// host in this port — `fieldHold` / `fieldNumber` / `fieldEntry` and `TypedRun`
// are not ported — so `entry` does nothing, and `hasEntry` keeps the value the
// original leaves it at: the interface's own default (`OffsetEdit.kt:10`).
//
// `store` is the original's `(track, ms) -> Unit`: what `keep` settles on.

import { TypedAsk } from '../kit/screens/host/TypedEntry';
import type { OffsetEdit } from '../kit/np/OffsetEdit';
import { OffsetSheet, offsetAsk } from '../kit/np/AdjustHud';

const STEP_MS = 100;
const COARSE_MS = 1000;

export class LyricsOffset implements OffsetEdit {
  readonly hasEntry: boolean = true;
  private readonly track: number;
  private readonly typed: (ask: TypedAsk) => boolean;
  private readonly store: (track: number, ms: number) => void;
  private shown: number;
  private editingOn: boolean = false;
  private from: number;

  constructor(track: number, start: number, store: (track: number, ms: number) => void,
    typed: (ask: TypedAsk) => boolean) {
    this.track = track;
    this.shown = start;
    this.from = start;
    this.typed = typed;
    this.store = store;
  }

  get shownMs(): number {
    return this.shown;
  }

  get editing(): boolean {
    return this.editingOn;
  }

  begin(): void {
    this.from = this.shown;
    this.editingOn = true;
  }

  step(d: number): void {
    this.move(d * STEP_MS);
  }

  coarse(d: number): void {
    this.move(d * COARSE_MS);
  }

  keep(): void {
    this.editingOn = false;
    if (this.shown === this.from) {
      return;
    }
    this.from = this.shown;
    this.store(this.track, this.shown);
  }

  restore(): void {
    this.shown = this.from;
    this.editingOn = false;
  }

  /** `entry(adjust)` (LyricsOffset.kt:48-50): the host is asked to have the offset typed. */
  entry(adjust: boolean): void {
    this.typed(offsetAsk(this.shown, adjust, (ms: number): void => {
      this.set(ms);
    }));
  }

  end(): void {
  }

  /** `set(ms)` (LyricsOffset.kt:54-58): what the typed entry settles on. */
  private set(ms: number): void {
    this.shown = ms;
    this.from = ms;
    this.store(this.track, ms);
  }

  private move(ms: number): void {
    if (this.editingOn) {
      this.shown = Math.min(Math.max(this.shown + ms, -OffsetSheet.MAX_MS), OffsetSheet.MAX_MS);
    }
  }
}
