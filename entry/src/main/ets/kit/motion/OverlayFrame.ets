// Ported 1:1 from kit/kit/.../kit/motion/OverlayFrame.kt (GPL-3.0-or-later).
//
// `rememberOverlayFrame` is a coroutine loop around `withFrameMillis`: it runs
// `step(t)` on every frame while the overlay is moving or the host says it is
// animating, and otherwise sleeps until `overlay.revision` or `version()`
// changes — or, when `wakeAt(t)` gives a deadline, until that deadline passes.
// This port has one frame pump instead of `withFrameMillis` and no
// `snapshotFlow`, so the loop is an explicit machine the pump drives:
//
//   * `arm(now)` is `remember(overlay) { mutableLongStateOf(maxOf(overlay.start,
//     overlay.risen, now())) }` — the frame the loop starts from.
//   * `frameAt(t)` is one iteration of the `while (true)`: it captures `seen`,
//     takes the frame, runs `step(t)`, and either keeps running (`continue`) or
//     goes to sleep on the pair `overlay.revision to version()` / the deadline.
//   * a sleeping loop is polled by the pump: `frameAt` answers false, and leaves
//     `frame` alone, until the pair differs from `seen` or the deadline is
//     reached. That is `snapshotFlow { … }.first { it != seen }` with
//     `withTimeoutOrNull(w - t)` around it.
//
// Fidelity notes.
//   * `seen` is captured at the top of every iteration, before the frame, so a
//     revision / version change made *by* `step` is not what wakes the next
//     iteration — only a change made after it.
//   * `frame` is not advanced while the loop sleeps, so a draw that happens in
//     the meantime paints the overlay at the last frame the loop stepped.
//   * `check(w > t)` is kept: `wakeAt` owes a time after now.

import { Overlay } from './Motion';

/** `rememberOverlayFrame`: one overlay's frame loop, driven by the host's pump. */
export class OverlayFrame {
  private readonly overlay: Overlay;
  private readonly busy: (now: number) => boolean;
  private readonly dueOf: (now: number) => number | null;
  private readonly seenOf: () => number;
  private readonly onFrame: (t: number) => void;
  private frame_: number = 0;
  private seenRevision: number = 0;
  private seenVersion: number = 0;
  private awake_: boolean = true;
  private due_: number | null = null;

  constructor(overlay: Overlay, busy: (now: number) => boolean,
    dueOf: (now: number) => number | null, seenOf: () => number, onFrame: (t: number) => void) {
    this.overlay = overlay;
    this.busy = busy;
    this.dueOf = dueOf;
    this.seenOf = seenOf;
    this.onFrame = onFrame;
  }

  /** `remember(overlay) { mutableLongStateOf(maxOf(overlay.start, overlay.risen, now())) }`. */
  arm(now: number): void {
    this.frame_ = Math.max(this.overlay.start, this.overlay.risen, now);
    this.awake_ = true;
    this.due_ = null;
  }

  /** `frame.value`: the frame the last step ran at. */
  get frame(): number {
    return this.frame_;
  }

  /** Whether the loop is running, as opposed to waiting for a change. */
  get awake(): boolean {
    return this.awake_;
  }

  /** The deadline a sleeping loop waits for; null when it waits for a change. */
  get due(): number | null {
    return this.due_;
  }

  /** One beat of the loop; true when it stepped. */
  frameAt(t: number): boolean {
    if (!this.awake_) {
      const changed = this.overlay.revision !== this.seenRevision || this.seenOf() !== this.seenVersion;
      if (!changed && (this.due_ === null || t < this.due_)) {
        return false;
      }
      this.awake_ = true;
    }
    this.seenRevision = this.overlay.revision;
    this.seenVersion = this.seenOf();
    this.frame_ = t;
    this.onFrame(t);
    if (this.overlay.moving(t) || this.busy(t)) {
      this.due_ = null;
      return true;
    }
    const w = this.dueOf(t);
    if (w !== null && w <= t) {
      throw new Error('wakeAt returns a time after now');
    }
    this.due_ = w;
    this.awake_ = false;
    return true;
  }
}
