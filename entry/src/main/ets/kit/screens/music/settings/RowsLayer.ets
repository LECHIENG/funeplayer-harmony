// Ported 1:1 from kit/screens/.../settings/RowsLayer.kt (GPL-3.0-or-later) — the
// draw half and the layer's logic half — plus the two declarations of
// `screens/music/Morph.kt` that the draw half names (`Morph.kt:23`,
// `Morph.kt:50-52`).
//
// What this file is. `RowsDraw<R, L>` (`RowsLayer.kt:52-70`) is the contract a
// rows page's draw half answers: the model, the band the rows live in, the
// accent, an optional morph source for the pivot labels, the per-row look, one
// row, the whole content of a pivot at a scroll offset, that pivot's scrollbar,
// and the trim of the ink cache. `SettingsDraw` (`SettingsPaint.ets`) is the
// port's settings-page version of it, specialised to `SettingRow` /
// `SettingLook` and folded into its own file; this is the generic declaration
// the EQ page's `EqDraw` stands on. `PageSideOf` and `pageSideOf` are the word
// side of a pivot label and the factory that builds it from `morphSide` with
// `header = false`.
//
// `RowsLayer<R, L>` is the layer's logic half, as a plain class the host drives
// frame by frame: the two private helpers `stateAt` / `switchThumb`
// (`RowsLayer.kt:72-81`), the `SideEffect` body (:113-121), one turn of the
// frame loop and its wait (:124-136), the aim's landing loop (:144-171), and
// the row hit test and row tap (:173-210).
//
// What is NOT ported: the layer's Compose body (`RowsLayer.kt:212-257`) — the
// original builds the page out of pieces the port has none of: `PageLayer`,
// `Canvas`, `Column` / `Box` / `graphicsLayer`, `FuneList` over a
// `LazyListState`, `ThumbLayer`, `PageChrome`, `Modifier.pivotWatch`,
// `rememberCoast` / `Coast`, `tapTarget`, `settingsSwitch`, `pivotChromeAt`,
// `snapshotFlow` and the `withFrameMillis` loop. `m.lists = listOf(t)` has no
// landing place either (`RowsPage.lists` is not ported), so `haltList` /
// `landAim` stay no-ops. In this port the settings page's layer is host-side:
// `pages/Index.ets` owns the page's touch, its draw and its scrollbar (the
// settings thumb is `Index`'s `drawSettingsThumb` over its own `switchThumb`,
// `RowsLayer.kt:252-255`), and the switch's alpha / translation live in
// `SettingsPaint.rest()`. The pure parts a painter needs (`clipped`,
// `shifted`, `thumbOf`) are already ported (`stack/MoveTypes.ets`,
// `kit/Thumb.ets`).
//
// Fidelity notes of the layer half.
//   * `state: LazyListState` has no counterpart. Its two readers are the list's
//     own scroll, `scrollOf(state, tops)` (`SettingsLayer.kt:19-22`), which the
//     host answers through `scroll()`, and `dispatchRawDelta`, which is the
//     host's `Track.by` — the port's `Track` is exactly that seam
//     (`touch/Scroll.ets`).
//   * `t = ListTouch(Kind.List, state, s, scope, coast = coast)` is built here
//     over the host's track with `s.touchPpu` / `s.stdPpu` / `s.ppu`; the port's
//     `Scale` has no separate touch density, so `touchPpu` is `s.ppu`, the
//     substitution the host makes for every list. The port's `ListTouch` has no
//     `state` / `coast` / `scope`, and its `stop()` (the coroutine clock's
//     teardown) has no caller.
//   * `live`, `visible`, `frozen`, `snap`, `bands`, `onBack` and `leavesLit` fed
//     the pieces that are not ported; `live` stays, as a field the host sets
//     the way a recomposition would re-read the parameter, and so do `draw` and
//     `chrome` through `rebind` — a rows page rebuilds its draw half and its
//     chrome while the layer itself lives on.
//   * `frame` (`mutableLongStateOf`) is the time the loop last ran, which is
//     what the `switching` / `side` / `chromeAt` derived states read; only
//     `switching` has a reader here.
//   * `(e / d).coerceIn(0f, 1f)` is a Float division in Kotlin, so `Math.fround`
//     keeps it; `Math.round` is round-half-up in both.
//   * `rows.getOrNull(r)` is a bounds-checked read.
//
// Fidelity notes.
//   * `Color` is an ARGB `number`, as everywhere else in this port.
//   * `rec: DrawRecord?` and `name: String` are gone with the recorder, the way
//     `SettingsPaint.ets` drops them, so `row` and `content` take the canvas
//     and the look and nothing else.
//   * `val side: PageSideOf? get() = null` — an ArkTS interface cannot carry a
//     default getter, so `side` is an optional property: a draw that does not
//     declare it reads as the original's null.
//   * `Int` px are `number`.
//   * `pageSideOf(m, fonts, s, density, covers)` takes the measurer, the font
//     resolver, the density and the covers; the port's `morphSide` takes the
//     scale alone, so the factory takes `s` and nothing else.

import { drawing } from '@kit.ArkGraphics2D';
import { Role, Scale } from '../../../Fonts';
import { Chrome } from '../../../Chrome';
import { lerp } from '../../../motion/Motion';
import { WordSide } from '../../../stack/MoveTypes';
import { ThumbRect } from '../../../Thumb';
import { ListTouch, Tap } from '../../../touch/Arbiter';
import { Kind, Track } from '../../../touch/Scroll';
import { morphSide } from '../hub/HubPagePaint';
import { AimKind } from './SettingsModel';
import type { RowsPage } from './RowsPage';

/**
 * `PageSideOf` (Morph.kt:23): a word's morph source — its text, role, look,
 * pen position and the pivot it belongs to.
 */
export type PageSideOf = (text: string, role: Role, look: number, x: number, y: number,
  pivot: number) => WordSide;

/**
 * `pageSideOf(...)` (Morph.kt:50-52): the page's own morph source for a pivot
 * label — `morphSide` with `header = false`.
 */
export function pageSideOf(s: Scale): PageSideOf {
  return (text: string, role: Role, look: number, x: number, y: number, pivot: number): WordSide =>
    morphSide(s, text, role, false, look, x, y, pivot);
}

/** `RowsDraw<R, L>` (RowsLayer.kt:52-70): the draw half of a rows page. */
export interface RowsDraw<R, L> {
  /** `m`: the page model — pivots, rows, panes, the scrollbar's fade. */
  readonly m: RowsPage<R>;
  /** `s`: the scale the band and the scrollbar are measured at. */
  readonly s: Scale;
  /** `top` / `bottom` / `view`: the rows' band, in px. */
  readonly top: number;
  readonly bottom: number;
  readonly view: number;
  /** `accent`: the page's accent colour. */
  readonly accent: number;
  /** `side`: a pivot label's morph source; absent means the header's own. */
  readonly side?: PageSideOf | null;

  /** `look(p, i, now)`: row `i` of pivot `p`, as it looks at `now`. */
  look(p: number, i: number, now: number): L;

  /** `row(r, look)`: one row, at the canvas's origin. */
  row(canvas: drawing.Canvas, r: R, look: L): void;

  /** `content(p, off, look)`: every row of pivot `p` the band shows, at `off`. */
  content(canvas: drawing.Canvas, p: number, off: number, look: (i: number) => L): void;

  /** `thumbAt(p, off)`: pivot `p`'s scrollbar at scroll `off`, or null. */
  thumbAt(p: number, off: number): ThumbRect | null;

  /** `keep()`: forget the ink of rows that are gone. */
  keep(): void;
}

/**
 * What `stateAt` answers: the row a scroll of `px` sits in, and how far into
 * that row it is — the two fields the original's `LazyListState(i, offset)`
 * carries that the layer reads.
 */
export class RowState {
  readonly index: number;
  readonly offset: number;

  constructor(index: number, offset: number) {
    this.index = index;
    this.offset = offset;
  }
}

/**
 * `stateAt(px, tops)` (RowsLayer.kt:72-76): the last row whose top is at or
 * above `px`, and the rest of `px` inside it. The original hands the pair to
 * `LazyListState`, which the port does not have; nothing reads the answer here
 * yet, so it is the arithmetic alone.
 */
export function stateAt(px: number, tops: number[]): RowState {
  let i: number = 0;
  for (let k = 0; k < tops.length; k++) {
    if (tops[k] <= px) {
      i = k;
    }
  }
  return new RowState(i, tops.length === 0 ? 0 : px - tops[i]);
}

/**
 * `switchThumb(m, now)` (RowsLayer.kt:78-81): the scrollbar's fade — the page's
 * own, or the one the switch began with, riding the pivot motion's alpha. The
 * host has the same function for the settings page (`pages/Index.ets`).
 */
export function switchThumb<R>(m: RowsPage<R>, now: number): number {
  if (m.switchAt === null || !m.switching(now)) {
    return m.fade.at(now);
  }
  return (m.motion.thumbIn(now) ? m.fade.at(now) : m.switchFade) * m.motion.thumbAlpha(now);
}

/**
 * `RowsLayer<R, L>` (RowsLayer.kt:83-257): the logic half of a rows page's
 * layer — touch, tick, wake and aim — as a plain class the host drives.
 *
 * Nothing is wired: no host builds a layer, and the settings page still runs
 * its own inline copy (`pages/Index.ets`).
 */
export class RowsLayer<R, L> {
  readonly m: RowsPage<R>;
  draw: RowsDraw<R, L>;
  chrome: Chrome;
  /** `t` (RowsLayer.kt:108): the list's touch, built over the host's track. */
  readonly t: ListTouch;
  /** The host's list motion, which `t` scrolls and the aim dispatches into. */
  private readonly track: Track;
  /** `now` (RowsLayer.kt:90). */
  private readonly now: () => number;
  /** `live` (RowsLayer.kt:91): may a press be delivered? */
  live: boolean;
  private readonly onTap: (r: R) => void;
  private readonly onHold: ((r: R) => boolean) | null;
  /** `scrollOf(state, tops)`: the list's own scroll, in list px. */
  private readonly scroll: () => number;
  /** `frame` (RowsLayer.kt:102): the time the loop last ran. */
  private frame_: number = 0;
  /** The aim effect's own state (RowsLayer.kt:144-171), one frame per call. */
  private aimSeen: number = 0;
  private aimLive: boolean = false;
  private aimFrom: number = 0;
  private aimTo: number = 0;
  private aimT0: number = -1;
  private aimE: number = 0;
  private aimCut: number = 0;
  private aimCuts: number = 0;

  constructor(m: RowsPage<R>, draw: RowsDraw<R, L>, chrome: Chrome, track: Track,
    scroll: () => number, now: () => number, live: boolean, onTap: (r: R) => void,
    onHold: ((r: R) => boolean) | null = null) {
    this.m = m;
    this.draw = draw;
    this.chrome = chrome;
    this.t = new ListTouch(Kind.List, draw.s.ppu, draw.s.stdPpu, draw.s.ppu, track);
    this.track = track;
    this.scroll = scroll;
    this.now = now;
    this.live = live;
    this.onTap = onTap;
    this.onHold = onHold;
  }

  /**
   * The host's page rebuilt its draw half or its chrome: the layer reads the ones
   * the paint draws from, the way a recomposition re-reads the parameters
   * (`RowsLayer.kt:83-91`). The list touch `t` is built once, over the track the
   * layer was made with, so it is not rebuilt here.
   */
  rebind(draw: RowsDraw<R, L>, chrome: Chrome): void {
    this.draw = draw;
    this.chrome = chrome;
  }

  /**
   * The `SideEffect` body (RowsLayer.kt:113-121), minus `m.lists = listOf(t)`:
   * forget the ink of rows that are gone, hand the list's scroll to the model,
   * and bring the strip's selected pivot back to the model's once the switch is
   * over. `switching` is the derived state, so it reads `frame`.
   */
  side(): void {
    this.draw.keep();
    this.t.onScroll = (at: number): void => {
      this.m.afterScroll(this.scroll(), at);
      this.m.poke();
    };
    if (!this.m.switching(this.frame_) && this.chrome.active !== this.m.pivot) {
      this.chrome.select(this.m.pivot);
    }
  }

  /**
   * One turn of the frame loop (RowsLayer.kt:124-136): the page's tick, and
   * whether the loop goes straight on to the next frame. When it does not, the
   * original waits for the next frame or for a poke — the host sleeps until
   * `wakeAt()` or the next `m.poke()`, which bumps `m.wakes`.
   */
  frame(at: number): boolean {
    this.frame_ = at;
    const moving: boolean = this.t.moving || this.t.scroll.dragging
      || this.m.aimKind !== AimKind.None;
    this.m.tick(at, this.draw.thumbAt(this.m.pivot, this.m.pane.px) !== null, moving);
    return this.m.animating(at) || moving;
  }

  /** The loop's wait (RowsLayer.kt:133-134): the next moment the page needs a frame. */
  wakeAt(): number | null {
    return this.m.wakeAt(this.frame_);
  }

  /**
   * The aim's landing loop (RowsLayer.kt:144-171), one frame per call: ease the
   * list from where it is to `m.aim` over `m.aimMs` along `m.aimCurve`, and end
   * it — `aimEnded` — when the time is up, when a finger takes the list, or when
   * the aim is cut.
   */
  aim(at: number): void {
    const m: RowsPage<R> = this.m;
    if (m.aimAt !== this.aimSeen) {
      // `LaunchedEffect(m, m.aimAt)`: a new aim cancels the running effect, whose
      // `finally` then hands `aimEnded` an older `aimed` and answers nothing.
      this.aimSeen = m.aimAt;
      this.aimLive = m.aimAt !== 0;
      this.aimFrom = this.scroll();
      this.aimTo = m.aim;
      this.aimCut = m.aimCut;
      this.aimCuts = this.t.cuts;
      this.aimT0 = -1;
      this.aimE = 0;
      if (this.aimLive && m.aimMs <= 0 && !this.t.scroll.dragging && !this.t.moving) {
        this.dispatch(this.aimTo - this.aimFrom);
      }
    }
    if (!this.aimLive) {
      return;
    }
    const d: number = m.aimMs;
    if (!(this.aimE < d) || this.t.scroll.dragging || this.t.moving || m.aimCut !== this.aimCut
      || this.t.cuts !== this.aimCuts) {
      this.aimLive = false;
      m.aimEnded(this.aimSeen);
      return;
    }
    if (this.aimT0 < 0) {
      this.aimT0 = at;
    }
    this.aimE = at - this.aimT0;
    if (m.aimCut === this.aimCut && this.t.cuts === this.aimCuts) {
      const at: number = Math.min(Math.max(Math.fround(this.aimE / d), 0), 1);
      const want: number = Math.round(lerp(this.aimFrom, this.aimTo, m.aimCurve.at(at)));
      this.dispatch(want - this.scroll());
    }
    if (!(this.aimE < d)) {
      this.aimLive = false;
      m.aimEnded(this.aimSeen);
    }
  }

  /**
   * `dispatchRawDelta(delta)`: the list moves by `delta` through the host's
   * track, and the model hears about the new offset the way the snapshot
   * collector (`RowsLayer.kt:137-143`) lets it hear — `t.onScroll` is what the
   * host's own aim does with a scroll the list did not make.
   */
  private dispatch(delta: number): void {
    this.track.by(delta);
    this.t.onScroll(this.now());
  }

  /** `rowAt(y, i)` (RowsLayer.kt:173-178): the row whose box holds `y`, or `i`. */
  rowAt(y: number, i: number): number {
    const p: number = this.m.pivot;
    const tops: number[] = this.m.tops(p);
    const c: number = Math.trunc(y - this.draw.s.headerDrop - this.draw.top) + this.scroll();
    let r: number = -1;
    for (let k = 0; k < tops.length; k++) {
      if (tops[k] <= c) {
        r = k;
      }
    }
    const rows: R[] = this.m.rows(p);
    return r >= 0 && r < rows.length ? r : i;
  }

  /** `rowTap(i)` (RowsLayer.kt:180-210): the tap target of row `i`. */
  rowTap(i: number): Tap {
    let r: number = i;
    let started: boolean = false;
    const tap: Tap = new Tap();
    tap.onPress = (): void => {
      started = false;
    };
    tap.onCancel = (): void => {
      this.m.cancel(this.now());
      this.m.poke();
    };
    tap.onTap = (): void => {
      if (this.live) {
        const row: R | null = this.m.tap(r, this.now());
        if (row !== null) {
          this.onTap(row);
        }
      }
      this.m.poke();
    };
    const hold: ((r: R) => boolean) | null = this.onHold;
    tap.onLong = hold === null ? null : (): boolean => {
      const rows: R[] = this.m.rows(this.m.pivot);
      const row: R | null = r >= 0 && r < rows.length ? rows[r] : null;
      return this.live && row !== null && hold(row);
    };
    tap.onAt = (_x: number, y: number): void => {
      if (!started) {
        started = true;
        r = this.rowAt(y, i);
        if (this.live) {
          this.m.stopAim();
          this.m.down(r, this.now());
          this.m.poke();
        }
      }
    };
    tap.onCut = (): void => {
      this.m.cut();
      this.m.poke();
    };
    return tap;
  }
}
