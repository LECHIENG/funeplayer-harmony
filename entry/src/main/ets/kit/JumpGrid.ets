// Ported 1:1 from kit/kit/.../kit/JumpGrid.kt (state machine + geometry)
// (GPL-3.0-or-later).
//
// The jump grid is the alphabet picker: a grid of letter tiles, a search tile and
// an exit tile, with one tile focused at a time. This file holds everything that
// is arithmetic or state:
//
//   * `Jump`      — the slot/item mapping and the tile geometry.
//   * `JumpGrid`  — focus, press slots, the scroll target, hit testing.
//   * `JumpCells` — the per-slot integer rectangle at a scale.
//   * `jumpThumb` — the scrollbar rectangle.
//   * `JumpScroll`/`jumpScroll` — the animated scroll to a row.
//   * `Section`   — imported, because the grid is exactly `Section.count` tiles.
//
// `JumpInk` / `jumpInk` / `jumpGridDraw` — the painter (JumpGrid.kt:26-79), on a
// `drawing.Canvas` instead of a DrawScope.
//
// Not here: the `JumpGridOverlay` composable, whose pointer plumbing is the
// host's. `glowOf` / `pressGlow` / `glyphPress` are wired below; the state they
// read is all in this file.
//
// Fidelity notes.
//   * Every `Tok` constant is declared in the generated tables as a decimal
//     literal, so reading it gives a double; Kotlin reads a `Float`. `f()` is
//     applied to each one at the point of use, because `19.54` and `19.54f` are
//     different numbers and the difference survives a single add — it is what
//     made `rowTop` land one ulp off before this was fixed.
//   * `Jump.slotOf` / `itemOf` are the inverse pair around the two special slots
//     (exit at 0, search at LATIN+1 = 28), with the search section itself
//     (SEARCH = Section.count) living at slot 28 and every later section shifted
//     up by `exitCells`. The port keeps the branch order, because `slotOf(EXIT)`
//     and `slotOf(SEARCH)` must both be answered before the range tests.
//   * `rows` uses `(slotCount + cols - 1) / cols` — an integer ceil-div. ArkTS
//     numbers are doubles, so it is spelled with `Math.trunc`.
//   * `content()` adds three terms one at a time, each rounded to Float, so each
//     step gets its own `f()`; a single rounding at the end is a different number.
//   * `open` copies the availability array with `copyInto`, which copies only as
//     many elements as the source has and leaves the tail alone — it does not
//     clear it. The port does the same, so a short array keeps the previous
//     library's tail.
//   * `offsetFor` is a two-branch correction, not a clamp: if the tile's top is
//     above the edge it scrolls so the tile sits at the edge (or to 0 for the
//     first row), else if its bottom is below the edge it scrolls so the bottom
//     sits at the edge. The result is then clamped to `[0, limit]`.
//   * `stepFocus` walks slots in the direction asked and stops at the first
//     slot whose item `takes`; `takes` is EXIT, SEARCH, or an available section.
//     An unavailable section is skipped, not clamped, so a step can travel many
//     slots.
//   * `focusAfterScroll` only runs when the focused slot left the band. It picks
//     a direction from which edge was crossed, then scans from that edge inward,
//     which is why it can jump across the whole grid in one call.
//   * `hit` offsets by `jumpGap/2` on both axes — the gap is centred on the tile
//     boundary, so the hit cell starts half a gap before the tile. Both quotients
//     are rounded to Float before the truncation, because Kotlin divides Float by
//     Float.
//   * `step` only re-aims the scroll when not dragging and when the target would
//     actually change; `aims` counts those re-aims, which is what the verifier
//     watches to prove the guard.
//   * `wakeAt` takes the minimum of the fade's wake-up and the press slots' due
//     time, after dropping the fade's -1 sentinel.
//   * `JumpCells` measures at `stdPpu`, not `ppu`: the grid is laid out in
//     standard pixels so it does not reflow with the display density.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { px, Role, Roles, roleFont, rolePx, Scale } from './Fonts';
import { Tok } from '../gen/Tok';
import { Edges } from './Edges';
import { PressSlots } from './PressSlots';
import { Glow } from './Glow';
import { ThumbFade } from './np/ThumbFade';
import { ThumbRect, thumbOf } from './Thumb';
import { Curves } from './motion/Curves';
import { Section } from './Section';
import { alpha255 } from './Alpha';
import { Glyphs } from '../gen/Glyphs';
import { drawGlyph } from './GlyphDraw';
import { pen64, pen64Px, penPx } from './Layout';
import { Rows } from './Rows';
import { pressGlow } from './RowsPaint';
import { HomeGlowText } from './home/Home';
import { TextFace, Word, word as wordMeasure } from './text/Words';
import { drawWord } from './text/Draw';
import { Ink, glyphPress } from './np/NpDraw';
import { drawThumb } from './np/LyricsDraw';

/** `f`: round to Float, the precision every Kotlin `Float` operation keeps. */
function f(v: number): number {
  return Math.fround(v);
}

/** `LATIN`: the number of Latin sections (a–z), before the kana rows. */
const LATIN = 27;
/** `HALF`: the divisor for centring and for the hit-test gap. */
const HALF = 2;

/** `Jump`: the slot/item mapping and the tile geometry. */
export class Jump {
  /** `EXIT`: the exit tile, which is item -1 and slot 0. */
  static readonly EXIT: number = -1;
  /** `NONE`: "no item here", one below EXIT. */
  static readonly NONE: number = -2;

  /** `SEARCH`: the search item, which sits after every section. */
  static get SEARCH(): number {
    return Section.count;
  }

  /** `cols`: tiles per row. */
  static get cols(): number {
    return Math.trunc(f(Tok.jumpCols));
  }

  /** `exitCells`: how many slots the exit and search tiles take up. */
  private static get exitCells(): number {
    return Math.trunc(f(Tok.jumpExitCells));
  }

  /** `slotCount`: every section plus the exit and search slots. */
  static get slotCount(): number {
    return Section.count + Jump.exitCells;
  }

  /**
   * `rows`: the ceil of slotCount/cols.
   *
   * Written as a ceil-div even though it never rounds: slotCount is 40 and cols
   * is 4, so the quotient is exact. Dropping the `+ cols - 1` is mutation M8 in
   * tools/mut_jump.py and is equivalent for every token table (proven).
   */
  static get rows(): number {
    return Math.trunc((Jump.slotCount + Jump.cols - 1) / Jump.cols);
  }

  /** `searchSlot`: the fixed slot the search tile occupies. */
  private static get searchSlot(): number {
    return LATIN + 1;
  }

  /** `tile`: the drawn size of a tile, i.e. the pitch minus the gap. */
  static get tile(): number {
    return f(f(Tok.jumpPitch) - f(Tok.jumpGap));
  }

  /** `slotOf(i)`: the slot an item lives in. */
  static slotOf(i: number): number {
    if (i === Jump.EXIT) {
      return 0;
    }
    if (i === Jump.SEARCH) {
      return Jump.searchSlot;
    }
    if (i < LATIN) {
      return i + 1;
    }
    return i + Jump.exitCells;
  }

  /** `itemOf(slot)`: the item in a slot. */
  static itemOf(slot: number): number {
    if (slot === 0) {
      return Jump.EXIT;
    }
    if (slot === Jump.searchSlot) {
      return Jump.SEARCH;
    }
    // `slot < searchSlot` and `slot <= searchSlot` answer the same thing here,
    // because the equal case was taken by the branch above; mutation M5 in
    // tools/mut_jump.py is therefore an equivalent mutation (proven, not assumed).
    if (slot < Jump.searchSlot) {
      return slot - 1;
    }
    return slot - Jump.exitCells;
  }

  /** `rowTop(slot)`: the y of a slot's row, in logical units. */
  static rowTop(slot: number): number {
    return f(f(Tok.jumpTop) + f(Math.trunc(slot / Jump.cols) * f(Tok.jumpPitch)));
  }

  /** `cellX(slot)`: the x of a slot's column, in logical units. */
  static cellX(slot: number): number {
    return f(f(Tok.jumpLeft) + f((slot % Jump.cols) * f(Tok.jumpPitch)));
  }

  /** `content()`: the full scrollable height, one edge past the last tile. */
  static content(): number {
    const lastRow = f(f(Tok.jumpTop) + f((Jump.rows - 1) * f(Tok.jumpPitch)));
    return f(f(lastRow + Jump.tile) + f(Tok.edge));
  }
}

/** `JumpGrid`: focus, press slots, scroll target and hit testing. */
export class JumpGrid {
  readonly avail: boolean[] = new Array<boolean>(Section.count).fill(false);
  private focus_: number = Jump.EXIT;
  readonly press: PressSlots = new PressSlots();
  readonly glow: Glow = new Glow();
  readonly backGlow: Glow = new Glow();
  private fade_: ThumbFade = new ThumbFade();
  private bottom_: number = 0.0;
  private opens_: number = 0;
  private aims_: number = 0;
  offset: number = 0.0;
  private target_: number = 0.0;
  dragging: boolean = false;
  moved: boolean = false;

  /** `focus`: the focused item, EXIT or SEARCH or a section index. */
  get focus(): number {
    return this.focus_;
  }

  /** `fade`: the scrollbar fade state. */
  get fade(): ThumbFade {
    return this.fade_;
  }

  /** `bottom`: the bottom of the visible area, in logical units. */
  get bottom(): number {
    return this.bottom_;
  }

  /** `opens`: how many times the grid has been opened, for change detection. */
  get opens(): number {
    return this.opens_;
  }

  /** `aims`: how many times the scroll target was re-aimed. */
  get aims(): number {
    return this.aims_;
  }

  /** `target`: the scroll target the animation is heading for. */
  get target(): number {
    return this.target_;
  }

  /**
   * `open(available, section, bottomU)`: (re)initialise for a new library.
   *
   * Copies the availability array, clears the press slots and both glows, then
   * picks the initial focus: the requested section if available, else the first
   * available section, else EXIT. The offset snaps to the focus with no slack.
   */
  open(available: boolean[], section: number, bottomU: number): void {
    // `copyInto` copies only as many elements as the source has and leaves the
    // rest alone, so a short array does not clear the tail.
    for (let i = 0; i < available.length && i < Section.count; i++) {
      this.avail[i] = available[i];
    }
    this.press.reset();
    this.glow.clear();
    this.backGlow.clear();
    this.bottom_ = bottomU;
    if (this.has(section)) {
      this.focus_ = section;
    } else {
      let first = Jump.EXIT;
      for (let i = 0; i < Section.count; i++) {
        if (this.avail[i]) {
          first = i;
          break;
        }
      }
      this.focus_ = first;
    }
    this.offset = this.offsetFor(this.focus_, 0.0);
    this.target_ = this.offset;
    this.fade_ = new ThumbFade();
    this.moved = false;
    this.opens_++;
  }

  /** `follow(off)`: track a drag, moving both the offset and the target. */
  follow(off: number): void {
    this.offset = off;
    this.target_ = off;
  }

  /** `has(i)`: is section `i` present in this library? */
  has(i: number): boolean {
    return i >= 0 && i < Section.count && this.avail[i];
  }

  /** `takes(i)`: can focus land on item `i`? EXIT and SEARCH always can. */
  private takes(i: number): boolean {
    return i === Jump.EXIT || i === Jump.SEARCH || this.avail[i];
  }

  /** `limit()`: the largest valid offset. */
  limit(): number {
    return Math.max(0.0, f(Jump.content() - this.bottom_));
  }

  /**
   * `offsetFor(i, off)`: the offset that brings item `i` into view.
   *
   * Two branches, checked in this order: the tile's top is above the edge (scroll
   * so the top sits at the edge, or to 0 for the first row), else its bottom is
   * below the edge (scroll so the bottom sits at the edge). Then clamped.
   */
  offsetFor(i: number, off: number): number {
    const slot = Jump.slotOf(i);
    const top = Jump.rowTop(slot);
    const end = f(top + Jump.tile);
    const edge = f(Tok.edge);
    let o = off;
    if (f(top - o) < edge) {
      o = slot < Jump.cols ? 0.0 : f(top - edge);
    } else if (f(end - o) > f(this.bottom_ - edge)) {
      o = f(end - f(this.bottom_ - edge));
    }
    return Math.min(Math.max(o, 0.0), this.limit());
  }

  /** `inBand(slot, off)`: is the slot fully inside the edge insets? */
  inBand(slot: number, off: number): boolean {
    const top = f(Jump.rowTop(slot) - off);
    const edge = f(Tok.edge);
    return top >= edge && f(top + Jump.tile) <= f(this.bottom_ - edge);
  }

  /** `setFocus(i, now)`: move focus and prime the press slots for it. */
  private setFocus(i: number, now: number): void {
    this.focus_ = i;
    this.press.focus(i, i !== Jump.EXIT, now);
  }

  /**
   * `stepFocus(delta, now)`: move focus by `delta` slots, skipping unavailable
   * sections. Returns whether focus moved.
   */
  private stepFocus(delta: number, now: number): boolean {
    let s = Jump.slotOf(this.focus_) + delta;
    while (s >= 0 && s < Jump.slotCount) {
      const i = Jump.itemOf(s);
      if (this.takes(i)) {
        this.setFocus(i, now);
        return true;
      }
      s += delta;
    }
    return false;
  }

  /**
   * `focusAfterScroll(off, now)`: after a scroll settles, pull focus back into
   * the band if it left it.
   *
   * Scans from the edge the focus went off, not from the focus itself, so a fast
   * scroll can move focus many rows.
   */
  focusAfterScroll(off: number, now: number): void {
    const fs = Jump.slotOf(this.focus_);
    if (this.inBand(fs, off)) {
      return;
    }
    const d = f(Jump.rowTop(fs) - off) < f(Tok.edge) ? 1 : -1;
    let s = d > 0 ? 0 : Jump.slotCount - 1;
    while (s >= 0 && s < Jump.slotCount) {
      if (this.inBand(s, off)) {
        const i = Jump.itemOf(s);
        if (this.takes(i)) {
          // The `i !== focus` test can never fail here: the guard at the top
          // returned when focus's own slot was in band, `itemOf` is injective over
          // 0..39, and this slot is in band while focus's is not. Mutation M28 in
          // tools/mut_jump.py drops the test and is equivalent (proven).
          if (i !== this.focus_) {
            this.setFocus(i, now);
          }
          return;
        }
      }
      s += d;
    }
  }

  /**
   * `hit(x, y, off)`: the item under a point, or NONE.
   *
   * The cell origin is half a gap before the tile, so the gap belongs to the
   * earlier tile; `col >= cols` is a guard for the ragged last row, not a clamp.
   */
  hit(x: number, y: number, off: number): number {
    const halfGap = f(f(Tok.jumpGap) / HALF);
    const cx = f(x - f(f(Tok.jumpLeft) - halfGap));
    const cy = f(f(y + off) - f(f(Tok.jumpTop) - halfGap));
    if (cx < 0 || cy < 0) {
      return Jump.NONE;
    }
    const col = Math.trunc(f(cx / f(Tok.jumpPitch)));
    const slot = Math.trunc(Math.trunc(f(cy / f(Tok.jumpPitch))) * Jump.cols + col);
    if (col >= Jump.cols || slot >= Jump.slotCount) {
      return Jump.NONE;
    }
    const i = Jump.itemOf(slot);
    return this.takes(i) ? i : Jump.NONE;
  }

  /** `down(i, now)`: a finger landed on item `i`. */
  down(i: number, now: number): void {
    this.focus_ = i;
    this.press.down(i, now);
  }

  /**
   * `step(delta, now)`: a keyboard step, which also re-aims the scroll.
   *
   * The re-aim is skipped while dragging and when the target would not change;
   * `aims` counts only the ones that did change.
   */
  step(delta: number, now: number): boolean {
    const moved = this.stepFocus(delta, now);
    const to = this.offsetFor(this.focus_, this.target_);
    if (this.dragging || to === this.target_) {
      return moved;
    }
    this.target_ = to;
    this.aims_++;
    return true;
  }

  /** `thumbOn(s)`: is there a scrollbar to draw? */
  thumbOn(s: Scale): boolean {
    return jumpThumb(this, s, this.offset) !== null;
  }

  /** `keyDown(now)`: a key was pressed with focus where it is. */
  keyDown(now: number): void {
    this.press.keyDown(this.focus_, this.focus_ !== Jump.EXIT, now);
  }

  /** `keyUp(now)`. */
  keyUp(now: number): void {
    this.press.keyUp(now);
  }

  /** `animating(now)`: does anything need a frame? */
  animating(now: number): boolean {
    return this.press.staleAny(now) || this.fade_.fading(now);
  }

  /** `wakeAt(now)`: the next moment a frame is needed, or null. */
  wakeAt(now: number): number | null {
    const fw = this.fade_.wakeAt(now);
    const fadeWake: number | null = fw >= 0 ? fw : null;
    const due = this.press.due(now);
    if (fadeWake === null && due === null) {
      return null;
    }
    if (fadeWake === null) {
      return due;
    }
    if (due === null) {
      return fadeWake;
    }
    return Math.min(fadeWake, due);
  }
}

/** `JumpCells`: the integer rectangle of each slot, measured at `stdPpu`. */
export class JumpCells {
  private readonly sp: number;
  private readonly xs: number[];
  private readonly tile: number;

  constructor(s: Scale) {
    this.sp = s.stdPpu;
    this.xs = new Array<number>(Jump.slotCount);
    for (let i = 0; i < Jump.slotCount; i++) {
      this.xs[i] = px(Jump.cellX(i), this.sp);
    }
    this.tile = px(Jump.tile, this.sp);
  }

  /** `at(slot, off)`: the slot's rectangle, scrolled by `off`. */
  at(slot: number, off: number): Edges {
    const y = px(f(Jump.rowTop(slot) - off), this.sp);
    return new Edges(this.xs[slot], y, this.xs[slot] + this.tile, y + this.tile);
  }
}

/**
 * `jumpThumb(g, s, off)`: the scrollbar rectangle, or null when it does not fit.
 *
 * The view is the band between the two edges and the content is `limit + bottom`,
 * so the thumb's length is the visible fraction of the scrollable extent.
 */
export function jumpThumb(g: JumpGrid, s: Scale, off: number): ThumbRect | null {
  const sp = s.stdPpu;
  const bottomPx = px(g.bottom, sp);
  const limitPx = px(g.limit(), sp);
  // `thumbOf` clamps `scrolled` into `[0, content - view]` itself, so the outer
  // clamp here is redundant; mutation M44 in tools/mut_jump.py removes it and is
  // equivalent (proven).
  const scrolled = Math.min(px(off, sp), limitPx);
  return thumbOf(s, px(f(Tok.edge), sp), px(f(g.bottom - f(Tok.edge)), sp), bottomPx,
    limitPx + bottomPx, scrolled, sp);
}

/** `JumpScroll`: the eased scroll to a row. */
export class JumpScroll {
  readonly from: number;
  readonly to: number;
  readonly start: number;

  constructor(from: number, to: number, start: number) {
    this.from = f(from);
    this.to = f(to);
    this.start = start;
  }

  /** `at(now)`: the offset at `now`. */
  at(now: number): number {
    const d = f(Tok.motion_jumpScroll);
    // Two redundancies, both proven equivalent by tools/mut_jump.py against every
    // token table: `motion_jumpScroll` is 600 everywhere, so `d <= 0` never holds
    // (M46); and `Curves.decel.at` starts with `clamp01`, so the `1.0` ceiling is
    // applied again inside the call (M47).
    const t = d <= 0.0 ? 1.0 : Math.min(Math.max(f(f(now - this.start) / d), 0.0), 1.0);
    return f(this.from + f(f(this.to - this.from) * Curves.decel.at(t)));
  }

  /** `done(now)`: has the scroll finished? */
  done(now: number): boolean {
    return now - this.start >= f(Tok.motion_jumpScroll);
  }
}

/**
 * `jumpScroll(row, pitchU, posU, limitU, now)`: aim a scroll at a row.
 *
 * The target is clamped, then the start is pulled to within `jumpScrollCut` of it
 * so a long jump does not animate across the whole grid.
 */
export function jumpScroll(row: number, pitchU: number, posU: number, limitU: number,
  now: number): JumpScroll {
  const to = Math.min(Math.max(f(f(row * pitchU) - f(Tok.motion_jumpScrollRest)),
    0.0), Math.max(0.0, limitU));
  const cut = f(Tok.motion_jumpScrollCut);
  let from: number;
  if (f(to - posU) > cut) {
    from = f(to - cut);
  } else if (f(posU - to) > cut) {
    from = f(to + cut);
  } else {
    from = posU;
  }
  return new JumpScroll(from, to, now);
}

/** `JumpInk` — JumpGrid.kt:221: the exit word and the `Section.count` letters. */
export class JumpInk {
  readonly exit: Word;
  readonly letters: Word[];

  constructor(exit: Word, letters: Word[]) {
    this.exit = exit;
    this.letters = letters;
  }
}

/** `faceOf(role, s, ppu)` — the same TextFace construction Chrome.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  return new TextFace(file, size, f(f(role.tracking) * f(ppu)) / size);
}

/**
 * `jumpInk(s)` — JumpGrid.kt:119-128: both inks, measured at `stdPpu`.
 *
 * The original hands the letters the styled face's coverage (`covers`) so a
 * letter the bold face lacks falls back to the regular weight. This port has no
 * coverage table for these two faces and passes null, as every other word in the
 * port does; the fallback therefore never runs.
 */
export function jumpInk(s: Scale): JumpInk {
  const sp: number = s.stdPpu;
  const han: number = s.board.fontHanMinPx;
  const exitRole: Role = Roles.jumpExit;
  const exitFace = faceOf(exitRole, s, sp);
  const cellRole: Role = Roles.jumpCell;
  const cellFace = faceOf(cellRole, s, sp);
  const letters: Word[] = [];
  for (let i = 0; i < Section.count; i++) {
    letters.push(wordMeasure(Section.letter(i), cellRole.cased, cellFace, cellFace, null, han));
  }
  return new JumpInk(wordMeasure('exit', exitRole.cased, exitFace, exitFace, null, han), letters);
}

/** `border(t, bw, alpha)` — JumpGrid.kt:26-28: the four bars of a tile's outline. */
function border(canvas: drawing.Canvas, t: Edges, bw: number, alpha: number): void {
  const brush = new drawing.Brush();
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(alpha));
  const rects = Rows.letterBorder(t, bw);
  for (let i = 0; i < rects.length; i++) {
    const rect: common2D.Rect = {
      left: rects[i].x0, top: rects[i].y0, right: rects[i].x1, bottom: rects[i].y1,
    };
    canvas.attachBrush(brush);
    canvas.drawRect(rect);
    canvas.detachBrush();
  }
}

/**
 * `JumpGrid.glowOf(i, lit, now)` — JumpGrid.kt:245-249: which of the two glows
 * follows letter `i`, or null when neither press slot owns it. The slot test
 * comes first, so a letter that is in neither slot never touches a glow.
 */
function glowOf(g: JumpGrid, i: number, lit: number, now: number): Glow | null {
  if (i === g.press.on.item) {
    return g.glow.follow(i, lit, g.press.framed(i, now));
  }
  if (i === g.press.back.item) {
    return g.backGlow.follow(i, lit, g.press.framed(i, now));
  }
  return null;
}

/**
 * `DrawScope.jumpGrid` — JumpGrid.kt:36-79.
 *
 * The search tile's press halo (`glyphPress`, JumpGrid.kt:272-273) and the
 * letter's press glow (`glowOf` + `pressGlow`, JumpGrid.kt:289) are both wired:
 * the first through `GlowCache.glyph`, the second through `RowsPaint`'s shared
 * text glow.
 */
export function jumpGridDraw(canvas: drawing.Canvas, g: JumpGrid, ink: JumpInk,
  cells: JumpCells, s: Scale, off: number, now: number): void {
  const sp: number = s.stdPpu;
  const brush = new drawing.Brush();
  brush.setColor(Ink.WHITE);
  const pen = new drawing.Pen();
  pen.setColor(Ink.WHITE);
  const e = cells.at(Jump.slotOf(Jump.EXIT), off);
  if (e.y1 > 0) {
    // `pen64(ink.exit.width) / HALF` is a Long division upstream, so it truncates.
    const ex64 = pen64(Tok.jumpExitCx, sp) - Math.trunc(pen64Px(ink.exit.width) / HALF);
    const exitPx = rolePx(Roles.jumpExit, s, sp);
    const base = e.y0 + px(Tok.jumpExitTop - Tok.jumpTop, sp) + Math.round(exitPx * Tok.capHeight);
    brush.setAlpha(alpha255(g.focus === Jump.EXIT ? Tok.alpha_full : Roles.jumpExit.alpha));
    drawWord(canvas, brush, ink.exit, penPx(ex64), base);
  }
  const st = cells.at(Jump.slotOf(Jump.SEARCH), off);
  if (st.y1 > 0) {
    const focused = g.focus === Jump.SEARCH;
    const bw = px(focused ? Tok.letterTileBorderFocused : Tok.letterTileBorder, sp);
    const ba = focused ? Tok.alpha_full : Tok.alpha_low;
    const lit = g.press.look(Jump.SEARCH, now);
    border(canvas, st, bw, ba);
    const cx = (st.x0 + st.x1) / HALF;
    const cy = (st.y0 + st.y1) / HALF;
    const gi = px(Tok.jumpSearchGlyph, sp);
    glyphPress(canvas, Glyphs.searchRing, gi, cx, cy, lit, sp);
    glyphPress(canvas, Glyphs.searchHandle, gi, cx, cy, lit, sp);
    drawGlyph(canvas, brush, pen, Glyphs.searchRing, cx, cy, gi, Roles.letterGlyph.alpha);
    drawGlyph(canvas, brush, pen, Glyphs.searchHandle, cx, cy, gi, Roles.letterGlyph.alpha);
  }
  for (let i = 0; i < Section.count; i++) {
    const t = cells.at(Jump.slotOf(i), off);
    if (t.y1 <= 0 || t.y0 >= s.heightPx) {
      continue;
    }
    const focused = g.focus === i;
    const bw = px(focused ? Tok.letterTileBorderFocused : Tok.letterTileBorder, sp);
    const ba = focused ? Tok.alpha_full : Tok.alpha_low;
    const lit = g.press.look(i, now);
    if (g.avail[i]) {
      border(canvas, t, bw, ba);
    }
    // The glyph is clipped to its tile, as the original's `clipRect` does.
    canvas.save();
    const box: common2D.Rect = { left: t.x0, top: t.y0, right: t.x1, bottom: t.y1 };
    canvas.clipRect(box, drawing.ClipOp.INTERSECT, true);
    const l = ink.letters[i];
    const x = (t.x1 - px(Tok.jumpLetterInsetX, sp)) - l.width;
    const base = t.y1 - px(Tok.jumpLetterInsetBaseline, sp);
    const gl = glowOf(g, i, lit, now);
    if (gl !== null) {
      // `pen64(x)` upstream is the single-argument overload, i.e. pixels to pen
      // units — `pen64Px` here.
      pressGlow(canvas, gl, [new HomeGlowText(l, pen64Px(x), base, rolePx(Roles.jumpCell, s, sp))],
        t, sp, gl.level(now));
    }
    brush.setAlpha(alpha255(g.avail[i] ? Roles.jumpCell.alpha : Tok.jump_emptyAlpha));
    drawWord(canvas, brush, l, x, base);
    canvas.restore();
  }
  const bar = jumpThumb(g, s, off);
  if (bar !== null) {
    drawThumb(canvas, brush, bar, f(g.fade.at(now)));
  }
}
