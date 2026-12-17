// Quickplay: the panel in the home screen's left margin.
//
// Ported from kit/kit/.../kit/quickplay/Quickplay.kt. This is the half of the
// home screen M1 never had: the home is not one column of menu rows, it is the
// menu *plus* this panel underneath it, and the panel is what shows Pins /
// History / New tiles plus the playing-or-paused caption.
//
// What is here: geometry, text placement and the tile slots. A tile goes through
// the original's `artTile`: the cover the host answers for
// (`st.art(t.item.art, r.w)`), else its caption box (`qpBoxes` / `boxTile`), else
// the `Ink.tile` fill. With an empty library the original shows exactly what this
// file draws: three headers and the "press and hold ..." hint under Pins.
//
// Fidelity notes.
//   * `QpU` is the original's private u-unit block; every member maps to a
//     Tok.qp* constant that the generator already emitted into Tok.ets.
//   * Heights are kept in u units (Long in Kotlin, number here) and only
//     converted at the draw call, because sectionTop/sectionHeight are pure
//     arithmetic on u and rounding them early would drift down the column.
//   * The original wraps the whole panel in `layered(aq)` (a saveLayer at the
//     peek alpha), and so does this file: `drawQuickplayPanel` opens one layer
//     at `aq` and every element inside draws at its own alpha — a cover at full,
//     a caption box's ring at `boxLineAlpha`, its words at the role's alpha. A
//     per-element multiply was the old reading and it differs wherever the panel
//     draws over itself: a box's words over its ring, a glow over its tile, a
//     focus border over the frame. In a real layer those composite as one
//     flattened group first and only then fade.
//   * `rec.move(qpPeekX, qpPeekY)` then `rec.zoom(qpPeekScale)` becomes one
//     concat: T * S with the scale about the panel origin, which is what
//     DrawRecord's move-then-zoom composition equals.

import { drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../gen/Tok';
import { Metrics, Role, Roles, Scale, px, roleFont, rolePx } from '../Fonts';
import { pen64, pen64Px, penPx } from '../Layout';
import { Track as ScrollTrack } from '../touch/Scroll';
import { drawWord } from '../text/Draw';
import { TextFace, Word, word } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import { alpha255 } from '../Alpha';
import { Edges } from '../Edges';
import { Rows } from '../Rows';
import { BoxInk, Tiles, boxInk } from '../Tiles';
import { PressSlots } from '../PressSlots';
import { TileGlowAt, paintTileGlow, tileGlowOf, tileGlowReach } from '../np/NpDraw';
import { M3, qpProjection, t6 } from '../proj/Proj';
import { HomeLook } from '../home/Home';
import { Leg } from '../motion/Motion';
import { Curves } from '../motion/Curves';
import { layered } from '../stack/MoveTypes';
import type { ArtImage } from '../art/Art';

/** `Math.fround`, the same rounding the rest of the kit uses. */
function f(v: number): number {
  return Math.fround(v);
}

/** Section tags, as in Quickplay.kt: QP_PINS=0, history=1, NEW=2, QP_PLAYING=3. */
export const QP_PINS: number = 0;
const QP_HISTORY: number = 1;
const NEW: number = 2;
export const QP_PLAYING: number = 3;
/** Kept for the section loop, which walks the three real sections. */
const SECTIONS: number = 3;
const COLUMNS: number = 2;
/** `SIDES` / `PASSES` (Quickplay.kt:91-92): a tile's band has two borders, and `clamp` tries twice. */
const SIDES: number = 2;
const PASSES: number = 2;
/** `FX` (Scale.kt:71): one u unit in the fixed-point the original keeps its u in. */
const FX: number = 65536;

export const QP_NOW: string = 'Playing';
export const QP_PAUSED: string = 'Paused';
export const QP_HINT: string = 'press and hold a media item to pin it to quickplay.';
export const QP_HEADERS: string[] = ['Pins', 'History', 'New'];

/**
 * `QpTile` (Quickplay.kt:96): one tile — the section it belongs to and the item
 * it stands for. The item is flattened to primitives on purpose: this file must
 * not import `QpItem.ets`, which imports this one for `QpTiles`.
 */
export class QpTile {
  readonly section: number;
  readonly kind: number;
  readonly id: number;
  readonly title: string;

  constructor(section: number, kind: number, id: number, title: string) {
    this.section = section;
    this.kind = kind;
    this.id = id;
    this.title = title;
  }
}

/** `QpTiles`: every tile, what each section holds, and whether the caption says paused. */
export class QpTiles {
  /** Every tile, the playing one first — the original's `QpTiles.tiles`. */
  readonly tiles: QpTile[];
  readonly counts: number[];
  readonly paused: boolean;
  readonly total: number;
  /** Whether a track is on at all — the original's `tiles[0].section == QP_PLAYING`. */
  readonly hasPlaying: boolean;

  constructor(tiles: QpTile[], counts: number[], paused: boolean, total: number, hasPlaying: boolean) {
    this.tiles = tiles;
    this.counts = counts;
    this.paused = paused;
    this.total = total;
    this.hasPlaying = hasPlaying;
  }

  /**
   * `empty`: the state a fresh install is in, which the shell draws.
   *
   * The original's `QpData.EMPTY` still carries a placeholder PLAYING tile, so
   * the home draws "Paused" over an empty art slot and every section below
   * starts one `playSpan` lower. Reporting zero tiles dropped both the caption
   * and that offset, which is exactly why Pins sat ~300px higher than the
   * original's empty home.
   */
  static empty(): QpTiles {
    return new QpTiles([], [0, 0, 0], true, 0, true);
  }
}

/** `QpInk`: the measured headers, the two caption words and the hint lines. */
export class QpInk {
  readonly headers: Word[];
  readonly now: Word;
  readonly paused: Word;
  readonly hint: Word[];

  constructor(headers: Word[], now: Word, paused: Word, hint: Word[]) {
    this.headers = headers;
    this.now = now;
    this.paused = paused;
    this.hint = hint;
  }
}

/**
 * `QpLook` (Quickplay.kt:369): what one frame of the panel needs to know about the
 * presses — the focused tile, whether each tile is framed / lit / ringing, and
 * whether the focus came from a key.
 */
export class QpLook {
  readonly focus: number;
  readonly framed: boolean[];
  readonly revision: number;
  readonly shown: boolean;
  readonly lit: number[];
  readonly ring: number[];
  readonly key: boolean;

  constructor(focus: number, framed: boolean[], revision: number, shown: boolean = true,
    lit: number[] = [], ring: number[] = [], key: boolean = false) {
    this.focus = focus;
    this.framed = framed;
    this.revision = revision;
    this.shown = shown;
    this.lit = lit;
    this.ring = ring;
    this.key = key;
  }
}

/**
 * `QpPan` (Quickplay.kt:275-367): the panel's peek / front clock.
 *
 * `at(now)` is the progress a frame draws: 0 is the peeked panel, 1 is the full
 * one. `show(front, now)` starts a run from the opposite end over
 * `Tok.motion_quickplay` on `Curves.easeOut`, `begin` / `drag` / `end` let a
 * finger carry the panel, `run` springs from wherever a drag left it, and
 * `settle(now)` is the tick that ends a run — it marks the panel `still` and,
 * when the panel is no longer in front, takes it off the screen (`shown = false`).
 *
 * `snap(l, off, waiting)` is the tile list `qpRingCut` cuts: the panel's own
 * rects at the offset the pan starts from, minus the ones the window does not
 * show.
 */
export class QpPan {
  private frontV: boolean = false;
  private shownV: boolean = false;
  private stillV: boolean = true;
  private activeV: boolean = false;
  private leg: Leg = new Leg(0.0, 0.0, 0.0, 0.0);
  private t0: number = 0;
  private draggingV: boolean = false;
  private dragAtV: number = 0.0;
  private x0: number = 0.0;
  private left: boolean = false;
  /** `tiles` (Quickplay.kt:290-291): what `qpRingCut` cuts, set by `snap`. */
  private tilesV: Edges[] = [];

  get front(): boolean {
    return this.frontV;
  }

  get shown(): boolean {
    return this.shownV;
  }

  get still(): boolean {
    return this.stillV;
  }

  get active(): boolean {
    return this.activeV;
  }

  /** `dragged`: is a finger carrying the panel? */
  get dragged(): boolean {
    return this.draggingV;
  }

  /**
   * `at(now)`: the progress at `now`, as a Float.
   *
   * `(now - t0).toFloat()` — the subtraction is a Long in the original and only
   * the difference is narrowed. Rounding the two timestamps first would be a
   * different number: an epoch millisecond is past 2^40, where a Float's step is
   * 2^17 ms, so `f(now) - f(t0)` is 0 for a whole 445 ms run and the panel never
   * leaves its first frame.
   */
  at(now: number): number {
    return this.draggingV ? this.dragAtV : this.leg.at(f(now - this.t0));
  }

  /** `moved(now)`: has the panel left the end it started at? */
  moved(now: number): boolean {
    if (!this.left && this.at(now) !== (this.activeV ? 0.0 : 1.0)) {
      this.left = true;
    }
    return this.left;
  }

  /** `moving(now)`: is the panel behind the clock, or in a finger's hand? */
  moving(now: number): boolean {
    return this.draggingV || f(now - this.t0) < this.leg.end;
  }

  /** `run(front, now)`: spring from wherever the panel is to the nearer end. */
  run(front: boolean, now: number): void {
    const t: number = this.at(now);
    const to: number = front ? 1.0 : 0.0;
    this.draggingV = false;
    this.frontV = front;
    this.shownV = true;
    this.stillV = false;
    this.leg = new Leg(t, to, 0.0, f(f(Tok.motion_quickplay) * f(Math.abs(f(to - t)))),
      Curves.easeOut);
    this.t0 = now;
  }

  /** `show(front, now)`: run to the front or back from the other end. */
  show(front: boolean, now: number): void {
    this.draggingV = false;
    this.activeV = front;
    this.left = false;
    this.frontV = front;
    this.shownV = true;
    this.stillV = false;
    this.leg = new Leg(front ? 0.0 : 1.0, front ? 1.0 : 0.0, 0.0, f(Tok.motion_quickplay),
      Curves.easeOut);
    this.t0 = now;
  }

  /** `begin(x)`: a finger took the panel at `x`. */
  begin(x: number): void {
    this.x0 = x;
    this.activeV = !this.frontV;
    this.left = false;
    this.dragAtV = this.frontV ? 1.0 : 0.0;
    this.draggingV = true;
    this.shownV = true;
    this.stillV = false;
  }

  /**
   * `drag(x, stdPpu)`: the finger moved to `x`.
   *
   * The travel is the menu's own slide, `motion_quickplayMenuX` u: a finger that
   * moves the whole slide takes the panel from end to end.
   */
  drag(x: number, stdPpu: number): void {
    if (!this.draggingV) {
      return;
    }
    const base: number = this.frontV ? 1.0 : 0.0;
    const v: number = f(f(base)
      + f(f(f(x) - f(this.x0)) / f(f(Tok.motion_quickplayMenuX) * f(stdPpu))));
    this.dragAtV = Math.min(1.0, Math.max(0.0, v));
  }

  /** `end(commit, now)`: the finger lifted — `commit` is the direction it went. */
  end(commit: boolean, now: number): void {
    if (this.draggingV) {
      this.run(commit !== this.frontV, now);
    }
  }

  /** `leave(now)`: the gesture was cut — run back. */
  leave(now: number): void {
    if (this.draggingV) {
      this.run(false, now);
    }
  }

  /** `land(now)`: stop a run where it was heading. */
  land(now: number): void {
    if (this.draggingV) {
      return;
    }
    this.leg = new Leg(this.leg.to, this.leg.to, 0.0, 0.0);
    this.t0 = now;
    this.settle(now);
  }

  /** `settle(now)`: the tick that ends a run. */
  settle(now: number): void {
    if (this.moving(now)) {
      return;
    }
    this.stillV = true;
    if (!this.frontV) {
      this.shownV = false;
    }
  }

  /** `tiles` (Quickplay.kt:290): the rects `qpRingCut` fills with the bg. */
  get tiles(): Edges[] {
    return this.tilesV;
  }

  /**
   * `snap(l, off, waiting)` (Quickplay.kt:300-303): the tiles the window shows
   * at `off` (u), with the focus border's reach on the bottom edge — the list
   * is empty while the panel is still waiting for its data.
   */
  snap(l: QpLayout, off: number, waiting: boolean): void {
    const b: number = px(f(Tok.focus_border), l.s.stdPpu);
    const out: Edges[] = [];
    if (!waiting) {
      const n: number = l.tiles.tiles.length;
      for (let i = 0; i < n; i++) {
        const r: Edges = l.rect(i, off);
        if (r.y0 < l.s.heightPx && r.y1 + b > 0) {
          out.push(r);
        }
      }
    }
    this.tilesV = out;
  }
}

/**
 * `QuickplayPress`: the press and focus half of `QuickplayState`
 * (Quickplay.kt:513-568) — `down` / `cancel` / `tap` / `look` / `animating` /
 * `wakeAt`, over the ported `PressSlots`.
 *
 * The rest of `QuickplayState` is not ported: the pan, the scroll position, the
 * art cache, the aim and the keyboard focus (`keyMove` / `keySelect`) all belong
 * to the expanded panel, and this one is only ever drawn peeked.
 *
 * Fidelity notes.
 *   * `tap(i, now)` answers false unless `i` is still the pressed tile. That is
 *     the original's veto for a finger that left the tile's tap box, and the
 *     caller plays nothing when it fails.
 *   * `look` reads `press.look(i, now)` for the lit list, not `press.lit`: the
 *     former is the one that stores what the frame showed, which is what lets
 *     `animating` (through `PressSlots.staleAny`) go false once the glow rests.
 *   * `revision` is bumped by every mutation, as upstream, where `rememberLook`
 *     recomposes on it. The port's pump redraws from `animating` and `dirty`, so
 *     nothing reads it yet.
 */
export class QuickplayPress {
  readonly press: PressSlots = new PressSlots();
  focus: number = 0;
  keyFocus: boolean = false;
  revision: number = 0;
  private pressed: number = -1;

  /** `down(i, now)`: the finger landed on tile `i`, which takes focus. */
  down(i: number, now: number): void {
    this.revision++;
    this.keyFocus = false;
    this.focus = i;
    this.pressed = i;
    this.press.down(i, now);
  }

  /** `cancel(now)`: the gesture was vetoed; the ring fades out. */
  cancel(now: number): void {
    this.revision++;
    this.pressed = -1;
    this.press.cancel(now);
  }

  /** `resetPresses()`: a long press took the tile away — both slots stop at once. */
  resetPresses(): void {
    this.revision++;
    this.pressed = -1;
    this.press.reset();
  }

  /** `tap(i, now)`: tile `i` was activated — false when it is not the pressed one. */
  tap(i: number, now: number): boolean {
    this.revision++;
    if (this.pressed !== i) {
      return false;
    }
    this.pressed = -1;
    this.press.tap(now);
    return true;
  }

  /** `look(count, now, hideFocus)`: one frame's press state for every tile. */
  look(count: number, now: number, hideFocus: boolean = false): QpLook {
    const framed: boolean[] = [];
    const lit: number[] = [];
    const ring: number[] = [];
    for (let i = 0; i < count; i++) {
      framed.push(this.press.framed(i, now));
      lit.push(this.press.look(i, now));
      ring.push(this.press.ring(i, now));
    }
    return new QpLook(this.focus, framed, this.revision, !hideFocus, lit, ring, this.keyFocus);
  }

  /** `animating(now)`: `st.animating` without the pan — is a press behind the clock? */
  animating(now: number): boolean {
    return this.press.staleAny(now);
  }

  /** `wakeAt(now)`: `st.wakeAt`. */
  wakeAt(now: number): number | null {
    return this.press.due(now);
  }
}

/**
 * `QuickplayScroll`: the scroll half of `QuickplayState` (Quickplay.kt:462-558) —
 * the rested / asked answer, the aim, and the rebuild when the tiles change.
 *
 * `pos` is what the panel draws at and what the hit boxes are built on: the
 * list's own px offset while it moves, and the last rested u position once it
 * has stopped. `ask` is how a jump is hidden — the answer is held at `pos` until
 * the list itself reports the px it was asked for.
 */
export class QuickplayScroll {
  private readonly press: QuickplayPress;
  private rested: number = 0;
  private restedPx: number = -1;
  private asked: boolean = false;
  /** `aim`: the u offset a tap is easing to. */
  aim: number = 0;
  aims: number = 0;
  aiming: boolean = false;
  private shownPlaying: boolean = false;
  private shownCount: number = 0;

  constructor(press: QuickplayPress) {
    this.press = press;
  }

  /** `rest(pos, px)`: the list came to rest at `pos` (u), reported as `px`. */
  rest(pos: number, px: number): void {
    this.rested = pos;
    this.restedPx = px;
    this.asked = false;
  }

  /** `ask(pos, px)`: hold the answer at `pos` until the list reports `px`. */
  ask(pos: number, px: number): void {
    this.rest(pos, px);
    this.asked = true;
  }

  /** `forget()`: the list's offset is no longer the one it rested at. */
  forget(): void {
    this.restedPx = -1;
    this.asked = false;
  }

  /** `pos(px, over, moving, l)` (Quickplay.kt:480-483). */
  pos(px: number, over: number, moving: boolean, l: QpLayout): number {
    if (this.asked && (moving || px === this.restedPx)) {
      this.asked = false;
    }
    return this.asked || (!moving && over === 0 && px === this.restedPx)
      ? this.rested : l.ofPx(f(f(px) + f(over)));
  }

  /**
   * `build(l, pos)` (Quickplay.kt:485-498): the tiles were rebuilt. Answers the
   * u position the playing slot's arrival / departure moved the panel to, or null
   * when nothing moved.
   */
  build(l: QpLayout, pos: number): number | null {
    const had: boolean = this.shownPlaying;
    const prev: number = this.shownCount;
    const count: number = l.tiles.tiles.length;
    this.shownPlaying = l.playing;
    this.shownCount = count;
    if (had !== l.playing && prev > 0) {
      this.press.focus = this.press.focus + (l.playing ? 1 : -1);
    }
    this.press.focus = Math.min(Math.max(this.press.focus, 0), Math.max(0, count - 1));
    this.aiming = false;
    this.press.resetPresses();
    if (had === l.playing || pos <= 0) {
      return null;
    }
    const to: number = f(pos + (l.playing ? l.playSpan : -l.playSpan));
    return Math.min(Math.max(to, 0), l.limit);
  }

  /** `into(l, pos)` (Quickplay.kt:541-548): a tap aims the focused tile into view. */
  into(l: QpLayout, pos: number): void {
    const focus: number = this.press.focus;
    if (focus < 0 || focus >= l.tiles.tiles.length) {
      return;
    }
    const y: number = l.visible(focus, this.aiming ? this.aim : pos, l.headerAsc());
    if (y === pos) {
      return;
    }
    this.aim = y;
    this.aiming = true;
    this.aims++;
  }

  /** `stopAim()` (Quickplay.kt:550-552). */
  stopAim(): void {
    this.aiming = false;
  }

  /** `landAim()` (Quickplay.kt:554-558): the pending aim, once. */
  landAim(): number | null {
    if (!this.aiming) {
      return null;
    }
    this.aiming = false;
    return this.aim;
  }
}

/**
 * `QpTrack`: the panel's own `FuneList` as a `Scroll.Track`.
 *
 * The original's list is one item holding the whole panel (Quickplay.kt:779-784),
 * so `firstVisibleItemScrollOffset` is the panel's whole scroll offset in px and
 * `dispatchRawDelta` is clamped to `contentPx - heightPx`. The layout is a field
 * rather than a captured value, because `syncQp` rebuilds it.
 */
export class QpTrack implements ScrollTrack {
  layout: QpLayout | null = null;
  /** `state.firstVisibleItemScrollOffset`, in px. */
  offset: number = 0;

  get canMove(): boolean {
    return this.limitPx > 0;
  }

  by(delta: number): number {
    const before: number = this.offset;
    const to: number = Math.min(Math.max(before + delta, 0), this.limitPx);
    this.offset = to;
    return to - before;
  }

  atEnd(forward: boolean): boolean {
    return forward ? this.offset >= this.limitPx : this.offset <= 0;
  }

  /** `state.requestScrollToItem(0, px)`: the one item, at `px`. */
  scrollTo(px: number): void {
    this.offset = Math.min(Math.max(px, 0), this.limitPx);
  }

  private get limitPx(): number {
    const l: QpLayout | null = this.layout;
    return l === null ? 0 : l.contentPx - l.s.heightPx;
  }
}

/** `faceOf`: one role's TextFace, tracking in em (see HomeDraw.ets:73). */
function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/**
 * `qpHintLines`: greedy word wrap at `max64` pen units.
 *
 * Same loop as Quickplay.kt:120 — a word that would overflow starts a new line,
 * and the accepted line is kept otherwise.
 */
function hintLines(text: string, max64: number, width: (t: string) => number): string[] {
  const out: string[] = [];
  let line: string = '';
  const words: string[] = text.split(' ');
  for (let i = 0; i < words.length; i++) {
    const w: string = words[i];
    const next: string = line.length === 0 ? w : `${line} ${w}`;
    if (line.length > 0 && width(next) > max64) {
      out.push(line);
      line = w;
    } else {
      line = next;
    }
  }
  if (line.length > 0) {
    out.push(line);
  }
  return out;
}

/**
 * `measureQpInk`: `qpInk(m, fonts, s, density, status)`.
 *
 * `status` is empty on the home screen; the caption then falls back to QP_HINT
 * for the hint block, exactly as the original does.
 */
export function measureQpInk(s: Scale, status: string): QpInk {
  const sp = s.stdPpu;
  const headFace = faceOf(Roles.quickplayHeader, s, sp);
  const hintFace = faceOf(Roles.qpHint, s, sp);
  const headers: Word[] = [];
  for (let i = 0; i < QP_HEADERS.length; i++) {
    headers.push(word(QP_HEADERS[i], Roles.quickplayHeader.cased, headFace, headFace, null,
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT));
  }
  const now = word(QP_NOW, Roles.quickplayHeader.cased, headFace, headFace, null,
    s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const paused = word(QP_PAUSED, Roles.quickplayHeader.cased, headFace, headFace, null,
    s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const max64: number = pen64(f(Tok.qpHintW), sp);
  const stripped: string = status.length === 0 ? QP_HINT : status;
  // `max64` is in 1/64 px; `Word.width` is plain px. Comparing the two directly
  // never trips (46800 vs a few hundred), which is why the hint stayed on one
  // overlong line until this was fixed — convert the measured width up instead.
  const lines: string[] = hintLines(stripped, max64, (t: string): number => {
    const w = word(t, Roles.qpHint.cased, hintFace, hintFace, null,
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    return pen64Px(f(w.width));
  });
  const hint: Word[] = [];
  for (let i = 0; i < lines.length; i++) {
    hint.push(word(lines[i], Roles.qpHint.cased, hintFace, hintFace, null,
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT));
  }
  return new QpInk(headers, now, paused, hint);
}

/** `QpLayout`: `QpLayout(s, q, hintLines)`. All heights are u units. */
export class QpLayout {
  readonly s: Scale;
  readonly tiles: QpTiles;
  readonly paused: boolean;
  readonly playing: boolean;
  readonly hintLines: number;
  readonly ppu: number;
  /** `panelPx`: the panel's full width in px (qpW = 183.9 u of 240). */
  readonly panelPx: number;
  /** `caption` (Quickplay.kt:178): the role a caption box wraps its name in. */
  readonly caption: Role = Roles.boxCaption;
  /** `playSpan` (Quickplay.kt:175): the room the playing slot takes above the sections. */
  readonly playSpan: number;
  /** `border` (Quickplay.kt:176): the focus border, in u. */
  private readonly borderU: number;

  constructor(s: Scale, tiles: QpTiles, hintLines: number) {
    this.s = s;
    this.tiles = tiles;
    this.hintLines = hintLines;
    this.ppu = f(s.stdPpu);
    this.paused = tiles.paused;
    // The original reads this off the first tile's section; QpTiles carries it
    // as an explicit flag instead, since this port has no tile list yet.
    this.playing = tiles.hasPlaying;
    this.panelPx = Math.round(f(f(Tok.qpW) * f(s.stdPpu)));
    const playArt: number = f(f(f(COLUMNS) * f(Tok.qpTile)) + f(Tok.qpGutter));
    this.playSpan = f(f(f(Tok.qpPlayTop) + playArt) + f(Tok.qpPlayGap));
    this.borderU = this.ofPx(px(f(Tok.focus_border), this.ppu));
  }

  /** `sectionHeight(k)`, in u. */
  sectionHeight(k: number): number {
    if (k === 0 && this.tiles.counts[0] === 0) {
      const extra: number = this.hintLines - 1 > 0 ? this.hintLines - 1 : 0;
      return f(f(Tok.qpHintBase) + f(f(Tok.qpHintStep) * f(extra)));
    }
    const rows: number = Math.floor((this.tiles.counts[k] + 1) / COLUMNS);
    if (rows <= 0) {
      return f(Tok.qpTileTop);
    }
    return f(f(Tok.qpTileTop) + f(f(f(rows) * f(Tok.qpTile)) + f(f(rows - 1) * f(Tok.qpGutter))));
  }

  /** `sectionGap(k)`, in u. */
  sectionGap(k: number): number {
    return k === 0 && this.tiles.counts[0] === 0 ? f(Tok.qpHintGap) : f(Tok.qpSectionGap);
  }

  /** `sectionTop(k)`, in u. */
  sectionTop(k: number): number {
    let top: number = f(Tok.qpBaseline);
    if (k === QP_PLAYING) {
      return top;
    }
    if (this.playing) {
      top = f(top + this.playSpan);
    }
    for (let i = 0; i < k; i++) {
      top = f(top + f(this.sectionHeight(i) + this.sectionGap(i)));
    }
    return top;
  }

  /** `hintTop(i)`, in u. */
  hintTop(i: number): number {
    return f(f(this.sectionTop(QP_PINS) + f(Tok.qpHintBase)) + f(f(i) * f(Tok.qpHintStep)));
  }

  /** `local(i)`: the tile's index inside its own section (Quickplay.kt:200-206). */
  local(i: number): number {
    const k: number = this.tiles.tiles[i].section;
    if (k === QP_PLAYING) {
      return 0;
    }
    let first: number = this.playing ? 1 : 0;
    for (let j = 0; j < k; j++) {
      first += this.tiles.counts[j];
    }
    return i - first;
  }

  /** `tileTop(i)`, in u (Quickplay.kt:208-212). */
  tileTop(i: number): number {
    const t: QpTile = this.tiles.tiles[i];
    if (t.section === QP_PLAYING) {
      return f(f(this.sectionTop(QP_PLAYING)) + f(Tok.qpPlayTop));
    }
    const row: number = Math.floor(this.local(i) / COLUMNS);
    return f(f(f(this.sectionTop(t.section)) + f(Tok.qpTileTop))
      + f(f(row) * f(f(Tok.qpTile) + f(Tok.qpGutter))));
  }

  /** `tileX(i)`, in u (Quickplay.kt:214). */
  tileX(i: number): number {
    const col: number = this.local(i) % COLUMNS;
    return f(f(Tok.qpEdge) + f(f(col) * f(f(Tok.qpTile) + f(Tok.qpGutter))));
  }

  /** `tileSide(i)`, in u (Quickplay.kt:216). */
  tileSide(i: number): number {
    if (this.tiles.tiles[i].section === QP_PLAYING) {
      return f(f(f(COLUMNS) * f(Tok.qpTile)) + f(Tok.qpGutter));
    }
    return f(Tok.qpTile);
  }

  /** `rect(i, off)`: the tile's px rect (Quickplay.kt:226-231). */
  rect(i: number, off: number): Edges {
    const x: number = this.pxOf(this.tileX(i));
    const y: number = this.pxOf(f(f(this.tileTop(i)) - f(off)));
    const side: number = this.pxOf(this.tileSide(i));
    return new Edges(x, y, x + side, y + side);
  }

  /** `pxOf(u)`: u units to px, rounded as `px64` does. */
  pxOf(u: number): number {
    return Math.round(f(f(u) * f(this.ppu)));
  }

  /**
   * `ofPx(px)` (Quickplay.kt:224): px back to u, as `fxOfPx` rounds it — the px
   * is taken to 1/65536 and the division truncates.
   */
  ofPx(px: number): number {
    const a: number = Math.round(f(px) * FX);
    const b: number = Math.round(this.ppu * FX);
    return Math.trunc((a * FX) / b) / FX;
  }

  /** `firstSection()` (Quickplay.kt:198): the section the panel opens with. */
  firstSection(): number {
    return this.playing ? QP_PLAYING : (this.tiles.counts[0] > 0 ? 0 : 1);
  }

  /** `limit` (Quickplay.kt:218): how far the panel can scroll, in u. */
  get limit(): number {
    const end: number = f(f(f(this.sectionTop(NEW)) + f(this.sectionHeight(NEW))) + f(Tok.qpEndPad));
    const v: number = f(end - f(this.s.stdH));
    return v > 0 ? v : 0;
  }

  /** `contentPx` (Quickplay.kt:220): the list's content height in px. */
  get contentPx(): number {
    return this.s.heightPx + this.pxOf(this.limit);
  }

  /**
   * `span(focus, asc)` (Quickplay.kt:233-241): the band the focused tile needs,
   * in u, or null when there is no such tile.
   */
  private span(focus: number, asc: number): number[] | null {
    const n: number = this.tiles.tiles.length;
    if (focus < 0 || focus >= n) {
      return null;
    }
    const t: QpTile = this.tiles.tiles[focus];
    const side: number = this.ofPx(this.pxOf(this.tileSide(focus)));
    let top: number = f(f(this.tileTop(focus)) - this.borderU);
    const bottom: number = f(f(top + side) + f(f(SIDES) * this.borderU));
    if (this.local(focus) < COLUMNS) {
      top = t.section === this.firstSection() ? 0 : f(f(this.sectionTop(t.section)) - asc);
    }
    return [top, bottom];
  }

  /** `visible(focus, target, asc)` (Quickplay.kt:243-249): the offset that shows the focus. */
  visible(focus: number, target: number, asc: number): number {
    const sp: number[] | null = this.span(focus, asc);
    if (sp === null) {
      return target;
    }
    const view: number = f(this.s.stdH);
    let y: number = target;
    if (f(sp[1]) > f(y + view)) {
      y = f(sp[1] - view);
    }
    if (sp[0] < y) {
      y = sp[0];
    }
    return Math.min(Math.max(y, 0), this.limit);
  }

  /**
   * `clamp(focus, off)` (Quickplay.kt:251-270): the tile nearest the focus that
   * the panel still shows — the first pass wants the focus's own column.
   */
  clamp(focus: number, off: number): number {
    const n: number = this.tiles.tiles.length;
    if (focus < 0 || focus >= n) {
      return focus;
    }
    const view: number = f(this.s.stdH);
    const top: number = this.tileTop(focus);
    if (top >= off && f(top + this.tileSide(focus)) <= f(off + view)) {
      return focus;
    }
    let best: number = -1;
    let dist: number = 0;
    for (let pass = 0; pass < PASSES; pass++) {
      if (best >= 0) {
        break;
      }
      for (let i = 0; i < n; i++) {
        const ty: number = this.tileTop(i);
        if ((pass === 0 && this.local(i) % COLUMNS !== this.local(focus) % COLUMNS)
          || ty < off || f(ty + this.tileSide(i)) > f(off + view)) {
          continue;
        }
        const d: number = Math.abs(f(ty - top));
        if (best < 0 || d < dist) {
          best = i;
          dist = d;
        }
      }
    }
    return best >= 0 ? best : focus;
  }

  /** `headerAsc()` (Quickplay.kt:272): a section header's ascent, in u. */
  headerAsc(): number {
    return this.ofPx(Metrics.ascent(rolePx(Roles.quickplayHeader, this.s, this.ppu)));
  }

  /** `x`: the header column's pen x in px. */
  get textX(): number {
    return penPx(pen64(f(Tok.qpTextX), this.ppu));
  }

  /**
   * The playing art slot, as `QpLayout.tileTop/tileX/tileSide` compute it for a
   * tile whose section is QP_PLAYING: x is the panel edge, y sits `qpPlayTop`
   * below the caption baseline, and the side spans both columns plus the gutter
   * (`playArt`). With no cover and no caption the original fills this rect with
   * `Ink.tile` (#202020), which is the dark square under "Paused" on an empty
   * home.
   */
  get playSlotLeft(): number {
    return this.pxOf(f(Tok.qpEdge));
  }

  get playSlotTop(): number {
    return this.pxOf(f(f(this.sectionTop(QP_PLAYING)) + f(Tok.qpPlayTop)));
  }

  get playSlotSide(): number {
    return this.pxOf(f(f(f(COLUMNS) * f(Tok.qpTile)) + f(Tok.qpGutter)));
  }

  /**
   * `playSlotPeek`: where the playing slot lands on screen in the peeked state.
   *
   * The panel is drawn through the matrix in `drawQuickplayPanel` -
   * `[k 0 tx / 0 k ty / 0 0 1]` with k = qpPeekScale - so a local point maps to
   * `k*local + t`. Hit testing has to undo exactly that, otherwise the touchable
   * rect and the painted one disagree by the scale factor, which is the class of
   * bug that reads as "the slot is 200px lower than it looks".
   *
   * Only the playing slot is exposed for now: it is the one tile that exists on
   * an empty library and the one that owns the click-to-now-playing gesture.
   */
  playSlotPeek(): Edges {
    const sp: number = this.ppu;
    const k: number = f(Tok.qpPeekScale);
    const tx: number = f(f(Tok.qpPeekX) * f(sp));
    const ty: number = f(f(Tok.qpPeekY) * f(sp));
    const x0: number = f(f(k * this.playSlotLeft) + tx);
    const y0: number = f(f(k * this.playSlotTop) + ty);
    const side: number = f(k * this.playSlotSide);
    return new Edges(x0, y0, f(x0 + side), f(y0 + side));
  }

  /**
   * `tilePeek(i)`: where section tile `i` lands on screen in the peeked state,
   * or null when the painter does not draw it.
   *
   * Same `k * local + t` as `playSlotPeek`, applied to `rect(i, 0)`: the panel
   * is drawn at `off = 0` (`drawQuickplayPanel`), so a hit rect built on any
   * other offset would not be the rectangle on screen. The original's tap
   * targets are `pxAt(l.rect(i, 0L))` (Quickplay.kt:782), one box per tile.
   *
   * A tile the painter skips has no rect to hit — `drawQuickplay` drops a tile
   * whose `y0 >= s.heightPx` or `y1 <= 0`, and the panel's clip is that same
   * `s.heightPx`, so below it nothing is painted.
   */
  tilePeek(i: number): Edges | null {
    const r: Edges = this.rect(i, 0);
    if (r.y0 >= this.s.heightPx || r.y1 <= 0) {
      return null;
    }
    const sp: number = this.ppu;
    const k: number = f(Tok.qpPeekScale);
    const tx: number = f(f(Tok.qpPeekX) * f(sp));
    const ty: number = f(f(Tok.qpPeekY) * f(sp));
    const x0: number = f(f(k * r.x0) + tx);
    const y0: number = f(f(k * r.y0) + ty);
    const side: number = f(k * r.w);
    return new Edges(x0, y0, f(x0 + side), f(y0 + side));
  }
}

/** `qpAlpha(t, peek)`: the peek fade, reaching qpPeekAlpha when t is 0. */
export function qpAlpha(t: number, peek: number): number {
  return f(f(f(Tok.qpPeekAlpha) + f(f(1 - Tok.qpPeekAlpha) * f(t))) * f(peek));
}

/**
 * `qpMenuLook(t)` (Quickplay.kt:668-671): the menu's look while the panel is
 * opening — every item dims to `motion_quickplayAlpha`, the watermark fades out
 * with `(1 - t)` and the ring follows the items.
 */
export function qpMenuLook(t: number): HomeLook {
  const am: number = f(1.0 + f(f(t) * f(f(Tok.motion_quickplayAlpha) - 1.0)));
  return new HomeLook(am, -1, 0.0, f(f(Roles.homeSubtitle.alpha) * f(am)), am,
    f(f(1.0 - f(t)) * f(am)));
}

/**
 * `peekHit(s)` (Quickplay.kt:695-698): the strip a tap opens the panel from —
 * the peeked panel's own box, x from the window's left edge.
 */
export function peekHit(s: Scale): Edges {
  const sp: number = s.stdPpu;
  return new Edges(0, px(f(Tok.qpPeekY), sp),
    px(f(f(Tok.qpPeekX) + f(f(Tok.qpW) * f(Tok.qpPeekScale))), sp),
    px(f(f(Tok.qpPeekY) + f(f(s.stdH) * f(Tok.qpPeekScale))), sp));
}

/**
 * `menuPeek(s, panelPx)` (Quickplay.kt:682-690): where the menu lands once the
 * panel is in front — the four window corners through `t6(1)`, their bounding
 * box, never reaching left of the panel.
 */
export function menuPeek(s: Scale, panelPx: number): Edges {
  const m: M3 = t6(1.0, s.stdPpu, s.widthPx);
  const w: number = f(s.widthPx);
  const h: number = f(s.heightPx);
  let minX: number = m.mapX(0.0, 0.0);
  let maxX: number = minX;
  let minY: number = m.mapY(0.0, 0.0);
  let maxY: number = minY;
  const xs: number[] = [w, 0.0, w];
  const ys: number[] = [0.0, h, h];
  for (let i = 0; i < xs.length; i++) {
    const x: number = m.mapX(xs[i], ys[i]);
    const y: number = m.mapY(xs[i], ys[i]);
    minX = Math.min(minX, x);
    maxX = Math.max(maxX, x);
    minY = Math.min(minY, y);
    maxY = Math.max(maxY, y);
  }
  const x0: number = Math.max(panelPx, Math.floor(minX) - 1);
  const x1: number = Math.min(s.widthPx, Math.ceil(maxX) + 1);
  const y0: number = Math.max(0, Math.floor(minY) - 1);
  const y1: number = Math.min(s.heightPx, Math.ceil(maxY) + 1);
  return new Edges(x0, y0, x1, y1);
}

/**
 * `fillSlot`: `DrawScope.fill(e, 1f, Ink.tile)` — the third branch of `artTile`,
 * taken when a tile has neither a cover nor a caption box. Solid, no stroke.
 */
function fillSlot(canvas: drawing.Canvas, brush: drawing.Brush, x0: number, y0: number,
  side: number): void {
  brush.setColor(Tok.color_tile);
  brush.setAlpha(alpha255(1.0));
  canvas.save();
  canvas.attachBrush(brush);
  canvas.drawRect(x0, y0, x0 + side, y0 + side);
  canvas.detachBrush();
  canvas.restore();
}

/**
 * `QpBoxes` (Quickplay.kt:570-574): one tile's box ink, made once per index.
 *
 * The original is `made.getOrPut(i) { make(i) }`; a tile that cannot be boxed
 * answers null and stays null, so the map has to keep the null.
 */
export class QpBoxes {
  private readonly make: (i: number) => BoxInk | null;
  private readonly made: Map<number, BoxInk | null> = new Map<number, BoxInk | null>();

  constructor(make: (i: number) => BoxInk | null) {
    this.make = make;
  }

  get(i: number): BoxInk | null {
    if (this.made.has(i)) {
      const hit: BoxInk | null | undefined = this.made.get(i);
      return hit === undefined ? null : hit;
    }
    const ink: BoxInk | null = this.make(i);
    this.made.set(i, ink);
    return ink;
  }
}

/**
 * `qpBoxes` (Quickplay.kt:576-585): every tile's caption box, measured from the
 * layout's own rect at offset 0 in the layout's caption role.
 *
 * The playing tile wraps to `Tok.boxLinesPlaying`, every other tile to
 * `Tok.boxLines`. `covers` is null: the port's `boxInk` reads one cover per font
 * file and every role here resolves to the same file.
 */
export function qpBoxes(l: QpLayout): QpBoxes {
  const s: Scale = l.s;
  const sp: number = s.stdPpu;
  const role: Role = l.caption;
  const style: TextFace = faceOf(role, s, sp);
  return new QpBoxes((i: number): BoxInk | null => {
    if (i < 0 || i >= l.tiles.tiles.length) {
      return null;
    }
    const t: QpTile = l.tiles.tiles[i];
    const lines: number = Math.trunc(t.section === QP_PLAYING ? Tok.boxLinesPlaying : Tok.boxLines);
    return boxInk(t.title, role, style, style, l.rect(i, 0), lines, sp, null, s.board.fontHanMinPx);
  });
}

/**
 * `drawQuickplay`: `DrawScope.quickplay` restricted to the text layer plus the
 * tiles.
 *
 * The original draws every tile through `artTile`: cover, else caption box, else
 * `Ink.tile`. The playing tile's cover is what `art` carries; a section tile's
 * cover is `artOf(kind, id, side)` — the host answers for `st.art(t.item.art,
 * r.w)` (Quickplay.kt:605), because a `QpTile` carries no art ref. A tile with
 * no cover, or one whose cover is not the rect's own side, keeps the
 * placeholder fill.
 *
 * Every element draws at its own alpha here: the panel's fade is the layer
 * `drawQuickplayPanel` opens around this call, never a per-element multiply.
 *
 * `waiting` is `st.waiting` (Quickplay.kt:595, :601): the panel has no data yet,
 * so the hint is not drawn and neither is a single tile — the headers are all
 * that is on screen.
 */
export function drawQuickplay(canvas: drawing.Canvas, l: QpLayout, ink: QpInk,
  off: number, brush: drawing.Brush, art: ArtImage | null,
  artOf: (kind: number, id: number, side: number) => ArtImage | null,
  look: QpLook, active: boolean, boxes: QpBoxes,
  boxedOf: (i: number, side: number) => boolean, waiting: boolean): void {
  const x: number = l.textX;
  const headAlpha: number = alpha255(f(Roles.quickplayHeader.alpha));
  const hintAlpha: number = alpha255(f(Roles.qpHint.alpha));
  // The brush must carry the colour as well as the alpha: `drawWord` attaches
  // it directly, so an alpha-only brush paints with whatever default colour the
  // brush was born with. This is the same ordering HomeDraw uses for the menu.
  if (l.playing) {
    brush.setColor(0xFFFFFFFF);
    brush.setAlpha(headAlpha);
    const cap: Word = l.paused ? ink.paused : ink.now;
    drawWord(canvas, brush, cap, x, l.pxOf(f(l.sectionTop(QP_PLAYING) - f(off))));
  }
  brush.setColor(0xFFFFFFFF);
  brush.setAlpha(headAlpha);
  for (let k = 0; k < SECTIONS; k++) {
    drawWord(canvas, brush, ink.headers[k], x, l.pxOf(f(l.sectionTop(k) - f(off))));
  }
  if (l.tiles.counts[QP_PINS] === 0 && !waiting) {
    brush.setColor(0xFFFFFFFF);
    brush.setAlpha(hintAlpha);
    for (let i = 0; i < ink.hint.length; i++) {
      drawWord(canvas, brush, ink.hint[i], x, l.pxOf(f(l.hintTop(i) - f(off))));
    }
  }
  // Caption first, tile after: that is the original's order, and the tile sits
  // below the baseline so it never covers the caption.
  //
  // Quickplay.kt:598-613: one loop over every tile, the playing one included —
  // `qpTiles` puts it first, so its index is 0 and `rect(0, off)` is the slot
  // `playSlotLeft/Top/Side` describe. The glows are collected here and painted
  // after the loop, so a glow never sits under a neighbour's cover.
  const b: number = px(Tok.focus_border, l.s.stdPpu);
  const glows: TileGlowAt[] = [];
  const holes: Edges[] = [];
  const count: number = waiting ? 0 : l.tiles.tiles.length;
  for (let i = 0; i < count; i++) {
    const t: QpTile = l.tiles.tiles[i];
    const r: Edges = l.rect(i, off);
    if (r.y0 >= l.s.heightPx || r.y1 <= 0) {
      continue;
    }
    const img: ArtImage | null = t.section === QP_PLAYING ? art : artOf(t.kind, t.id, r.w);
    const border: number = active && look.shown && look.key && i === look.focus ? b : 0;
    // Quickplay.kt:607: a tile with no cover wears its caption box when the host
    // says the art is missing or was refused — `st.boxed(t.item.art, r.w)`.
    const box: BoxInk | null = img === null && boxedOf(i, r.w) ? boxes.get(i) : null;
    const level: number = i < look.ring.length && look.ring[i] > 0 && i < look.lit.length
      ? look.lit[i] : 0;
    if (drawArtTile(canvas, brush, r, img, box, l.caption, l.s.stdPpu)) {
      holes.push(r);
    }
    if (level > 0) {
      glows.push(tileGlowOf(r, box !== null, f(level), l.s));
    }
    if (border > 0) {
      drawBorder(canvas, brush, r, border);
    }
  }
  for (let i = 0; i < glows.length; i++) {
    paintTileGlow(canvas, glows[i], holes, l.s);
  }
}

/**
 * `artTile` (Tiles.kt:81-88): the cover fills the slot; a tile with no cover but
 * a caption box draws the box; anything else is the `Ink.tile` fill. A cover that
 * is not the slot's exact side (the decoder is asked for that side) keeps the
 * placeholder, exactly as the painter's width check does on now playing.
 * Answers whether the cover was painted, which is the original's `img != null`
 * test for a glow hole.
 */
function drawArtTile(canvas: drawing.Canvas, brush: drawing.Brush, r: Edges,
  art: ArtImage | null, box: BoxInk | null, role: Role, ppu: number): boolean {
  const map = art === null ? null : art.pixelMap();
  if (art !== null && map !== null && art.width === r.w) {
    brush.setColor(0xFFFFFFFF);
    brush.setAlpha(alpha255(1.0));
    canvas.save();
    canvas.attachBrush(brush);
    canvas.drawImage(map, r.x0, r.y0);
    canvas.detachBrush();
    canvas.restore();
    return true;
  }
  if (box !== null) {
    drawBoxTile(canvas, brush, r, box, role, ppu);
    return false;
  }
  fillSlot(canvas, brush, r.x0, r.y0, r.w);
  return false;
}

/**
 * `boxTile` (Tiles.kt:70-79): the inset hairline ring at `boxLineAlpha`, then
 * the wrapped name clipped to the box's inner rect, row by row from the bottom.
 *
 * There is no tile fill under a box — the original draws the ring straight onto
 * whatever is behind it, which is what makes a boxed tile read as an outline.
 */
function drawBoxTile(canvas: drawing.Canvas, brush: drawing.Brush, t: Edges, ink: BoxInk,
  role: Role, ppu: number): void {
  const ring: number = alpha255(f(Tok.boxLineAlpha));
  if (ring > 0) {
    const bars: Edges[] = Tiles.line(t, ppu);
    brush.setColor(0xFFFFFFFF);
    brush.setAlpha(ring);
    canvas.save();
    canvas.attachBrush(brush);
    for (let i = 0; i < bars.length; i++) {
      canvas.drawRect(bars[i].x0, bars[i].y0, bars[i].x1, bars[i].y1);
    }
    canvas.detachBrush();
    canvas.restore();
  }
  if (ink.lines.length === 0) {
    return;
  }
  const a: number = alpha255(f(role.alpha));
  if (a <= 0) {
    return;
  }
  const inner: Edges = Tiles.inner(t, ppu);
  brush.setColor(0xFFFFFFFF);
  brush.setAlpha(a);
  canvas.save();
  canvas.clipRect(drawing.RectUtils.makeLtrb(inner.x0, inner.y0, inner.x1, inner.y1));
  for (let i = 0; i < ink.lines.length; i++) {
    const w: Word = ink.lines[i];
    drawWord(canvas, brush, w, ink.x(w), Tiles.base64(t, i, ink.lines.length, ink.pitch, ink.ppu));
  }
  canvas.restore();
}

/**
 * `artTile`'s border (Tiles.kt:87): four white bars just outside the tile, one
 * `focus_border` thick. Only a key-focused tile on an active panel wears one, and
 * a peeked panel is never active — the port keeps the test rather than the answer.
 */
function drawBorder(canvas: drawing.Canvas, brush: drawing.Brush, r: Edges, border: number): void {
  const bars: Edges[] = Rows.ringRects(r, border);
  brush.setColor(0xFFFFFFFF);
  brush.setAlpha(alpha255(1.0));
  canvas.save();
  canvas.attachBrush(brush);
  for (let i = 0; i < bars.length; i++) {
    canvas.drawRect(bars[i].x0, bars[i].y0, bars[i].x1, bars[i].y1);
  }
  canvas.detachBrush();
  canvas.restore();
}

/**
 * `drawQuickplayPanel`: `DrawScope.qpPanel` (Quickplay.kt:638-646) — the panel
 * at progress `t` under the layer alpha `aq`.
 *
 * Geometry is `qpProjection(t)`: at t = 0 the panel is scaled by `qpPeekScale`
 * and moved to `qpPeekX/qpPeekY`, at t = 1 it is the identity, i.e. the full
 * panel from the window's left edge. The clip is the panel's own width plus
 * `tileGlowReach` (Quickplay.kt:643), so a glow on the right column is not cut
 * at the panel's edge.
 *
 * `aq` is the original's `layered(aq)`: `qpAlpha(0, 1)` = `qpPeekAlpha` (0.4) on
 * the peeked home, 1 once the panel is in front, and nothing at all when it is
 * 0. Measured against the original, header peak 37 and hint peak 106 both land
 * on 0.4 of what this file draws at layer 1 (96 / 255). The old "too faint"
 * reading was not alpha at all — the brush had no colour and `drawWord` attaches
 * it as-is.
 *
 * The layer is the original's: one `saveLayer` over the whole page at `aq`,
 * opened before the projection so the layer is in page space, and skipped when
 * `aq` is 1 — which is what the ring cut relies on when it redraws the panel
 * inside its own `saveLayer(r, cut)`.
 */
export function drawQuickplayPanel(canvas: drawing.Canvas, l: QpLayout, ink: QpInk,
  brush: drawing.Brush, art: ArtImage | null,
  artOf: (kind: number, id: number, side: number) => ArtImage | null,
  look: QpLook, active: boolean, boxes: QpBoxes,
  boxedOf: (i: number, side: number) => boolean, t: number, aq: number, off: number,
  waiting: boolean): void {
  if (aq <= 0) {
    return;
  }
  const m: M3 = qpProjection(t, l.ppu);
  layered(canvas, f(aq), (): void => {
    canvas.save();
    const mat: drawing.Matrix = new drawing.Matrix();
    mat.setMatrix([m.a, m.b, m.c, m.d, m.e, m.f, m.g, m.h, m.i]);
    canvas.concatMatrix(mat);
    const w: number = Math.min(f(l.panelPx) + tileGlowReach(l.s), l.s.widthPx);
    const h: number = f(l.s.heightPx);
    // clipRect takes a common2D.Rect, which is what RectUtils.makeLtrb returns.
    canvas.clipRect(drawing.RectUtils.makeLtrb(0, 0, w, h));
    drawQuickplay(canvas, l, ink, off, brush, art, artOf, look, active, boxes, boxedOf, waiting);
    canvas.restore();
  });
}
