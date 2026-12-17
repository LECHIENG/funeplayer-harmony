// Ported 1:1 from kit/screens/.../music/lists/ListPane.kt (GPL-3.0-or-later).
//
// The lists page's per-pane state: geometry, scroll track, focus, press rings,
// glow slots and the scrollbar fade. One `ListPane` is one list; `HistoryModel`
// and `ListViewModel` each own one, `PlaylistsModel` one too.
//
// Ported here: the model (ListPane.kt:46-193), the word caches (`ListLines` /
// `listWords`, :183-193 and :233-240), and the shared painter half
// (`ListPaneDraw` :195-217, `listLines` :219-231). The painters' `DrawRecord` /
// `name` arguments are dropped, as everywhere else in this port.
//
// Fidelity notes.
//   * `wake: Channel<Unit>` has no coroutine counterpart here; `poke()` calls a
//     host-supplied callback instead, the same way the hub's pump is driven.
//   * `mutableIntStateOf` fields become plain numbers: the port redraws from one
//     frame callback, so there is no snapshot to notify.
//   * `lists: List<ListTouch>` is the original's way to reach a lazy list's
//     `count` / `toRow` / `toPx`. The port has no lazy list (`ListTouch` keeps
//     only the scroll physics, kit/touch/Arbiter.ets), so `go` applies those
//     three to this pane's own `RowTrack` directly.
//   * `track.resize(spec)` is `resizeSpec`, `track.rescale(ppu, to, spec)` is
//     `rescaleSpec` — ArkTS cannot overload, and `resize`/`count` would collide
//     with field names.
//   * `look`'s `focus.revision` / `press.revision` reads only keyed Compose
//     recomposition; there is no equivalent read here.
//   * `ListPaneDraw`'s `HashMap<RowModel, RowInk>` relies on Kotlin's data-class
//     equality. The port's RowModel has no value equality, so `ink` only hits
//     when the host reuses the same RowModel instances between frames.
//   * `ListGeo.thumb` is non-null in the same cases `listThumbOf` is; the
//     Kotlin return type is nullable for the same reason.

import { drawing } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Row } from '../../../api/Library';
import { FocusTrack, focusAfterScrollFlat } from '../../../Focus';
import { Glow, GlowPair } from '../../../Glow';
import { LitRow } from '../../../PressSlots';
import { TailPress } from '../TailPress';
import type { TailHost } from '../TailPress';
import { RowSpec, RowTrack, ThumbFade } from '../../../np/ThumbFade';
import { Role, Roles, Scale, fx, px, px64, roleFont, rolePx } from '../../../Fonts';
import { pen64, penPx } from '../../../Layout';
import { RowModel, Rows } from '../../../Rows';
import { RowGlow, RowInk, listRow, rowModelKey } from '../../../RowsPaint';
import { alpha255 } from '../../../Alpha';
import { TextFace, Word, word as wordMeasure } from '../../../text/Words';
import { drawWord } from '../../../text/Draw';
import { ThumbRect, listThumbOf } from '../../../Thumb';
import { Tok } from '../../../../gen/Tok';
import { Paging } from '../Paging';
import { hubScrollInto } from '../hub/HubPagePaint';
import { RowRasterCache } from '../hub/RowRaster';

/**
 * The lists' row raster cache — the M13-rows slice, the hub raster's
 * (RowRaster.ets) extension to every page that draws its rows through
 * `ListPaneDraw` (the queue, list-view and playlists pages).
 *
 * One list row costs a measure plus six clip groups plus two word paths, and
 * the `page split rest` probe measured the queue at 22 ms a frame (35 words)
 * redrawing rows whose pixels had not changed. The cache is content-addressed
 * (`rowModelKey` plus the pane's own draw state): a steady row blits instead
 * of re-measuring and re-drawing, a changed row misses and redraws, and a row
 * with a press glow keeps the vector path it animates on. Module-level
 * because `ListPaneDraw` is rebuilt every frame, while the rows it draws are
 * not — the same reasoning as the hub's (HubPagePaint.ets).
 */
const listRowRasters: RowRasterCache = new RowRasterCache();
/** How many rest passes the raster probe reports, and how many it has seen. */
const LIST_RASTER_PROBE_PASSES: number = 3000;
let listRasterProbe: number = 0;
/** One rest pass's cache activity, reset by `beginRasterFrame`. */
let rasterHits: number = 0;
let rasterMisses: number = 0;
let rasterMade: number = 0;

function f(v: number): number {
  return Math.fround(v);
}

/** `fx(s.board.page_countBaseline)` and friends stay in fixed point until `px64`. */

/** `ListGeo` — ListPane.kt:46-55: where a pane's rows start, end and sit. */
export class ListGeo {
  readonly s: Scale;
  /** `top`: the first row's y, in px. */
  readonly top: number;
  /** `bottom`: the content's bottom edge, in px (std scale). */
  readonly bottom: number;
  /** `view`: how many px of rows the band shows. */
  readonly view: number;
  /** `x`: the left edge of a row's text, in px. */
  readonly x: number;
  /** `countBase`: the baseline of the "N songs" line. */
  readonly countBase: number;
  /** `emptyBase`: the baseline of the empty-state hint. */
  readonly emptyBase: number;
  /** `pitch`: the row pitch, in px. */
  readonly pitch: number;

  constructor(s: Scale, rowsTop: number, pitch: number) {
    this.s = s;
    this.top = px(rowsTop, s.ppu);
    this.bottom = px(s.stdContentBottom, s.stdPpu);
    this.view = this.bottom - this.top;
    this.x = penPx(pen64(Tok.hubEdge, s.ppu));
    this.countBase = px64(fx(s.board.page_countBaseline), fx(s.ppu));
    this.emptyBase = px64(fx(rowsTop) + fx(Tok.qpHintDrop), fx(s.ppu));
    this.pitch = pitch;
  }

  /** `thumb(count, off)`: the scrollbar for this geometry. */
  thumb(count: number, off: number): ThumbRect | null {
    return listThumbOf(this.s, this.top, this.bottom, count, this.pitch, off);
  }
}

/** `ListLook` — ListPane.kt:57: what one row needs from the model. */
export class ListLook {
  readonly alpha: number;
  readonly focused: boolean;
  /** `glow`: the press glow's level on this row, or null. */
  readonly glow: number | null;
  /** `back`: the glow is the outgoing slot. */
  readonly back: boolean;

  constructor(alpha: number, focused: boolean, glow: number | null, back: boolean = false) {
    this.alpha = alpha;
    this.focused = focused;
    this.glow = glow;
    this.back = back;
  }
}

/** `ListPane` — one list's state, ListPane.kt:59-181. */
export class ListPane implements TailHost {
  /** `track`: the scroll offset in px. */
  readonly track: RowTrack = new RowTrack(1, 0);
  /** `ppu`: pixels per unit, from the last layout. */
  ppu: number = 0;
  /** `counted`: the row count `go` last installed, or -1. */
  counted: number = -1;
  /** `focus`: the focused row plus the cross fade. */
  readonly focus: FocusTrack = new FocusTrack();
  /** `press`: the press rings, with the rows-page tail on a tap (`TailPress`). */
  readonly press: TailPress;
  /** `glow`: the two glow slots behind the rings. */
  readonly glow: GlowPair = new GlowPair();
  /**
   * `lit`: the row a press landed on, flashed to full alpha until the focus
   * cross-fade ends — the rows pages' `LitRow` (RowsPage.kt:94), ported onto
   * this pane so a tap leaves the same tail it leaves on a settings row.
   */
  readonly lit: LitRow = new LitRow();
  /** `focusEnd`: when the focus cross-fade the press started ends. */
  private focusEnd: number = 0;
  /** `litUntil`: the last moment the flash is still on. */
  private litUntil: number = -1;
  /** `fade`: the scrollbar's hold-then-fade alpha. */
  readonly fade: ThumbFade = new ThumbFade();
  /** `paging`: the window for listings too long to read at once. */
  paging: Paging | null = null;
  /** `whole`: the listing, when it was short enough to read in one go. */
  whole: Row[] | null = null;
  /** `pitch`: the row pitch, from the last layout. */
  pitch: number = 1;
  /** `view`: the band height, from the last layout. */
  view: number = 0;
  /** `aim`: the offset the list is being aimed at, or -1 (ListPane.kt:71). */
  aim: number = -1;
  /** `aims`: bumped on every `aimTo`, so a host can tell a new aim. */
  aims: number = 0;
  /** `aimed`: the implementation's own aim cursor. */
  aimed: number = 0;
  /** `present(i)`: can row `i` be drawn? Hosts override it (PlaylistsModel.kt:27). */
  present: (i: number) => boolean;
  /** `poke()`: the original's wake channel, a host callback here. */
  private readonly onPoke: (() => void) | null;

  constructor(onPoke: (() => void) | null = null) {
    this.onPoke = onPoke;
    this.press = new TailPress(this);
    this.focus.attach();
    this.present = (i: number): boolean => this.row(i) !== null;
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    if (this.onPoke !== null) {
      this.onPoke();
    }
  }

  /** `row(i)`: the row at an absolute index, from whichever read holds it. */
  row(i: number): Row | null {
    const w = this.whole;
    if (w !== null) {
      return i >= 0 && i < w.length ? w[i] : null;
    }
    const p = this.paging;
    if (p === null) {
      return null;
    }
    const win = p.window();
    return win === null ? null : win.row(i);
  }

  /** `geometry(spec)`: adopt a new layout. */
  geometry(spec: RowSpec): void {
    this.pitch = Math.max(1, spec.pitch);
    this.view = spec.view;
    this.track.resizeSpec(spec);
  }

  /** `scaleTo(to, spec)`: rescale the track, then adopt the new geometry. */
  scaleTo(to: number, spec: RowSpec): void {
    if (this.ppu > 0 && this.ppu !== to) {
      this.track.rescaleSpec(this.ppu, to, spec);
    }
    this.ppu = to;
    this.geometry(spec);
  }

  /** `look(i, now, focusShown, on, off)`: one row's alpha, focus and glow. */
  look(i: number, now: number, focusShown: boolean, on: number, off: number): ListLook {
    const alpha = this.lit.on(i, now) ? Tok.alpha_full : this.focus.rowAlpha(i, now, on, off);
    const back = this.glow.glow.key !== i && this.glow.back.key === i;
    const lit = (this.glow.glow.key === i || back) ? this.press.lit(i, now) : null;
    return new ListLook(alpha, focusShown && i === this.focus.row, lit, back);
  }

  /** `animating(now)`: does anything in this pane still need frames? */
  animating(now: number): boolean {
    return this.focus.animating(now)
      || this.press.staleIn(this.track.drawFirst,
        this.track.rowAt(this.track.q + this.track.view - 1), 1, now)
      || this.glow.glow.moving(now) || this.glow.back.moving(now) || this.fade.fading(now)
      || this.litUntil > now;
  }

  /** `wakeAt(now)`: the next moment this pane needs a frame, or null. */
  wakeAt(now: number): number | null {
    let best: number | null = this.press.due(now);
    const b = this.fade.wakeAt(now);
    if (b >= 0 && (best === null || b < best)) {
      best = b;
    }
    if (this.litUntil > now && (best === null || this.litUntil < best)) {
      best = this.litUntil;
    }
    return best;
  }

  /** `tick(now, thumb, moving)`: advance the fade and retire dead glows. */
  tick(now: number, thumb: boolean, moving: boolean): void {
    this.fade.track(thumb, moving, now);
    const gs: Glow[] = [this.glow.glow, this.glow.back];
    for (let i = 0; i < gs.length; i++) {
      const g = gs[i];
      const k = g.key;
      if (k === null) {
        continue;
      }
      if (!this.press.framed(k, now) && this.press.lit(k, now) === 0) {
        g.clear();
      }
    }
  }

  /** `aimTo(q)`: aim the list at an offset. */
  aimTo(q: number): void {
    this.aim = q;
    this.aims = this.aims + 1;
  }

  /** `into(r)`: aim the list at row `r`. */
  into(r: number): void {
    this.aimTo(hubScrollInto(r * this.pitch, this.pitch, this.track.q, this.view));
  }

  /** `afterScroll(off, size, now)`: pull focus back into the band. */
  afterScroll(off: number, size: number, now: number): void {
    this.focus.dropUnpress();
    if (size === 0) {
      return;
    }
    const r = focusAfterScrollFlat(this.focus.row, size, off, this.view, this.pitch);
    if (r !== this.focus.row) {
      this.focus.set(r, size, now, false);
    }
  }

  /** `go(size, row, px)`: install a row count, then scroll to a row or offset. */
  go(size: number, row: number | null = null, pxOff: number | null = null): void {
    // ListPane.kt:137-149 routes these through `lists.firstOrNull()`; the port's
    // ListTouch has no lazy-list passthroughs, so the track takes them directly.
    this.track.countTo(size, this.track.first);
    if (row !== null) {
      this.track.toRow(row);
    }
    if (pxOff !== null) {
      this.track.at(pxOff);
    }
    this.counted = size;
  }

  /** `place(i, size, now, animate)`: put focus on row `i` and scroll to it. */
  place(i: number, size: number, now: number, animate: boolean): void {
    if (size === 0) {
      return;
    }
    const r = Math.min(Math.max(i, 0), size - 1);
    this.focus.set(r, size, now, animate);
    if (animate) {
      this.go(size);
      this.into(r);
    } else {
      this.go(size, r);
    }
    this.poke();
  }

  /** `down(r, size, at)`: a finger landed on row `r`. */
  down(r: number, size: number, at: number): void {
    const was = this.focus.row;
    this.focus.set(r, size, at, true);
    this.focus.setUnpress(was);
    this.press.down(r, at);
    this.glow.arm(r, at);
  }

  /**
   * `tailDown` (`TailPress`): a press landed on `key`; the row flashes to full
   * alpha until the focus cross-fade the press started ends (RowsPage.kt:302-315).
   */
  tailDown(key: number, now: number): void {
    this.focusEnd = now + Math.trunc(Tok.motion_focusAlpha);
    this.lit.up();
    this.lit.down(key, this.focusEnd);
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailTap` (`TailPress`): the row was activated; the flash ends at `focusEnd`. */
  tailTap(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailUp` (`TailPress`): the press was cancelled, or the activation taken back. */
  tailUp(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailDrop` (`TailPress`): nothing animates any more. */
  tailDrop(): void {
    this.lit.drop();
    this.litUntil = -1;
  }

  /** `cut()`: the gesture was cut; the rings go without spending their fade. */
  cut(): void {
    this.press.drop();
    this.glow.off();
  }

  /** `reset()`: every animation cleared. */
  reset(): void {
    this.press.reset();
    this.glow.off();
  }
}

/**
 * `ListLines` — ListPane.kt:183-193: cached count and hint words.
 *
 * `count` keeps at most two entries; the moment a third distinct count text
 * arrives the cache is dropped, because the original assumes only two panels can
 * be alive at once and does not want an unbounded map.
 */
export class ListLines {
  private readonly countOf: (text: string) => Word;
  private readonly lineOf: (text: string) => Word;
  private readonly counts: Map<string, Word> = new Map<string, Word>();
  private readonly lines: Map<string, Word> = new Map<string, Word>();

  constructor(countOf: (text: string) => Word, lineOf: (text: string) => Word) {
    this.countOf = countOf;
    this.lineOf = lineOf;
  }

  /** `count(text)`: the measured count word. */
  count(text: string): Word {
    if (!this.counts.has(text) && this.counts.size > 1) {
      this.counts.clear();
    }
    const have = this.counts.get(text);
    if (have !== undefined) {
      return have;
    }
    const w = this.countOf(text);
    this.counts.set(text, w);
    return w;
  }

  /** `line(text)`: the measured hint word. */
  line(text: string): Word {
    const have = this.lines.get(text);
    if (have !== undefined) {
      return have;
    }
    const w = this.lineOf(text);
    this.lines.set(text, w);
    return w;
  }
}

/** `faceOf(role, s, ppu)` — the same TextFace construction RowsPaint.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  return new TextFace(file, size, f(f(role.tracking) * f(ppu)) / size);
}

/**
 * `listWords(s)` — ListPane.kt:233-240: the two measuring closures.
 *
 * The count role is measured at `s.ppu`; the hint role at `s.stdPpu`, which is
 * the original's `roleStyle(..., ppu = s.stdPpu)`.
 */
export function listWords(s: Scale): ListLines {
  const countFace = faceOf(Roles.listCount, s, s.ppu);
  const hintFace = faceOf(Roles.quickplayHint, s, s.stdPpu);
  return new ListLines(
    (t: string): Word => wordMeasure(t, Roles.listCount.cased, countFace, countFace,
      null, s.board.fontHanMinPx),
    (t: string): Word => wordMeasure(t, Roles.quickplayHint.cased, hintFace, hintFace,
      null, s.board.fontHanMinPx));
}

/**
 * `ListPaneDraw` — ListPane.kt:195-217: the shared half of every lists painter.
 *
 * Holds the measured inks (one per row) plus the count/hint word caches, and
 * draws one row through `listRow`. `accentOff` is passed both to the ink builder
 * (the host's `inkOf`) and to the row painter, as the original does.
 */
export class ListPaneDraw {
  readonly geo: ListGeo;
  private readonly inkOf: (r: RowModel) => RowInk;
  readonly words: ListLines;
  readonly accent: number;
  readonly accentOff: boolean;
  private readonly inks: Map<RowModel, RowInk> = new Map<RowModel, RowInk>();

  constructor(geo: ListGeo, inkOf: (r: RowModel) => RowInk, words: ListLines,
    accent: number, accentOff: boolean) {
    this.geo = geo;
    this.inkOf = inkOf;
    this.words = words;
    this.accent = accent;
    this.accentOff = accentOff;
  }

  /** `s`: the scale the geometry was built from. */
  get s(): Scale {
    return this.geo.s;
  }

  /** `ink(r)`: the measured row, cached by RowModel identity (see header). */
  ink(r: RowModel): RowInk {
    const have = this.inks.get(r);
    if (have !== undefined) {
      return have;
    }
    const k = this.inkOf(r);
    this.inks.set(r, k);
    return k;
  }

  /** `keep(models)`: drop every ink whose model is no longer drawn. */
  keep(models: Set<RowModel>): void {
    const drop: RowModel[] = [];
    this.inks.forEach((_v: RowInk, k: RowModel) => {
      if (!models.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.inks.delete(drop[i]);
    }
  }

  /**
   * `paneRow(g, look, k, ..., focusShown)`: draw one row.
   *
   * The original's `rec` and `name` only fed `DrawRecord`; `press` is always 1
   * and `art` always null on this path (the lists painters draw no cover).
   */
  paneRow(canvas: drawing.Canvas, rowTopPx: number, g: GlowPair, look: ListLook,
    k: RowInk | null, focusShown: boolean): void {
    if (k === null) {
      return;
    }
    const glow = look.glow === null ? null
      : new RowGlow(look.back ? g.back : g.glow, look.glow);
    listRow(canvas, k, this.s, rowTopPx, look.focused, null, focusShown, 0,
      look.alpha, this.accent, glow, this.accentOff);
  }

  /**
   * `beginRasterFrame()`: start a rest pass — re-arm the raster budget and the
   * probe counters. Every lists painter's `rest` calls this first, the same
   * convention the hub's `rest` keeps (HubPagePaint.ets).
   */
  beginRasterFrame(): void {
    listRowRasters.beginFrame();
    rasterHits = 0;
    rasterMisses = 0;
    rasterMade = 0;
  }

  /** The raster probe: report the pass's rest cost and cache activity, capped. */
  logRasterPass(restT0: number): void {
    if (listRasterProbe < LIST_RASTER_PROBE_PASSES && (rasterHits + rasterMisses) > 0) {
      listRasterProbe = listRasterProbe + 1;
      hilog.info(0x0F0E, 'FuneShell', 'list raster pass: rest=%{public}d hit=%{public}d '
        + 'miss=%{public}d made=%{public}d held=%{public}d',
        Date.now() - restT0, rasterHits, rasterMisses, rasterMade, listRowRasters.size());
    }
  }

  /**
   * `paneRowCached(g, look, model, focusShown)`: one row through the module
   * raster cache. The key folds everything `rowInk` and `listRow` bake
   * (`rowModelKey`) plus this pane's draw state (focus, alpha, accent,
   * focusShown, band geometry), so a steady row blits its baked pixels and a
   * changed row misses. A row with a press glow keeps the vector path it
   * animates on; a miss the frame's raster budget does not cover draws vector
   * — exactly the hub's rules (HubPagePaint.ets `rowOf`).
   */
  paneRowCached(canvas: drawing.Canvas, rowTopPx: number, g: GlowPair, look: ListLook,
    model: RowModel, focusShown: boolean): void {
    if (look.glow !== null) {
      this.paneRow(canvas, rowTopPx, g, look, this.ink(model), focusShown);
      return;
    }
    const w: number = canvas.getWidth();
    const key: string = `${rowModelKey(model)}:${look.focused}:${look.alpha.toFixed(2)}`
      + `:${this.accent}:${this.accentOff}:${focusShown}:${w}:${this.s.ppu}`;
    const cached = listRowRasters.get(key);
    if (cached !== null) {
      rasterHits = rasterHits + 1;
      canvas.drawImage(cached.pm, 0, rowTopPx);
      return;
    }
    rasterMisses = rasterMisses + 1;
    if (listRowRasters.claim()) {
      const bandH: number = Rows.pitch(this.s, model.collection, model.song);
      const target = listRowRasters.target(w, bandH);
      if (target !== null) {
        const rc = new drawing.Canvas(target);
        rc.clear(0x00000000);
        listRow(rc, this.ink(model), this.s, 0, look.focused, null, focusShown, 0,
          look.alpha, this.accent, null, this.accentOff);
        listRowRasters.put(key, target, bandH, false);
        rasterMade = rasterMade + 1;
        canvas.drawImage(target, 0, rowTopPx);
        return;
      }
    }
    this.paneRow(canvas, rowTopPx, g, look, this.ink(model), focusShown);
  }
}

/**
 * `listLines(geo, w, count, countAlpha, empty)` — ListPane.kt:219-231.
 *
 * Two optional white lines at the left edge: the "N songs" count, faded by
 * `countAlpha`, and the empty-state hint at the quickplay hint's alpha.
 */
export function listLines(canvas: drawing.Canvas, geo: ListGeo, w: ListLines,
  count: string | null, countAlpha: number, empty: string | null): void {
  if (count !== null) {
    drawLineWord(canvas, w.count(count), geo.x, geo.countBase,
      Roles.listCount.alpha * countAlpha);
  }
  if (empty !== null) {
    drawLineWord(canvas, w.line(empty), geo.x, geo.emptyBase,
      Roles.quickplayHint.alpha);
  }
}

/** `word(w, x, base, Ink.white, alpha)` — one white line word. */
const lineWordBrush: drawing.Brush = new drawing.Brush();
lineWordBrush.setColor(0xFFFFFFFF);

function drawLineWord(canvas: drawing.Canvas, w: Word, x: number, base: number,
  alpha: number): void {
  lineWordBrush.setAlpha(alpha255(alpha));
  drawWord(canvas, lineWordBrush, w, x, base);
}
