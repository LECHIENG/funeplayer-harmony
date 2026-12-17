// Ported 1:1 from kit/kit/.../kit/Menu.kt (`MenuForm`, `Menu`, `Menu.thumbBar`,
// lines 27-379 and 603-619) (GPL-3.0-or-later).
//
// The menu is both the dialog and the bottom sheet: one list of rows, a pinned
// prefix, an optional title, optional per-row values, optional swatches, and
// optional two-line "lead" rows. This file is everything that is state or
// arithmetic:
//
//   * `Menu.open` / `value` / `cells` / `leadParts` / `swatches` — the content
//     setters. Every one of them ends in `change()`, which bumps both counters.
//   * `Menu.plan` — the layout. It decides how many rows fit, which row is at
//     the top, whether the pinned prefix has to give way, and where each row's
//     top edge lands.
//   * `Menu.scrollTo` / `step` / `press` / `lift` / `settle` / `backTarget`.
//
// Not here: `DrawScope.menu` (line 533) and `menuInk` (line 446). The first
// draws, the second shapes text.
//
// Naming, where ArkTS forced a change:
//   * Kotlin has both a `mark` property and a `mark(i)` method, and both a
//     `swatches` property and a `swatches(colors)` method. ArkTS has one
//     namespace per class, so the setters are `markAt` and `setSwatches`.
//   * Kotlin's `version`/`content`/`panelTop` are `mutableIntStateOf`; they are
//     plain fields here. `version` and `content` are still bumped exactly where
//     the original bumps them, because the counts are observable.
//
// Fidelity notes.
//   * `plan` reads `Tok`-derived numbers only through `ink`, so it never touches
//     a Float constant and cannot pick up the 1-ulp double-vs-Float trap that
//     `JumpGrid` hit. `thumbBar` does read `ink.ppu`, which the ink carries.
//   * `clamp` is the original's three-way clamp, *not* `coerceIn`: it returns
//     `lo` when `v < lo` even when `lo > hi`, where `coerceIn` would throw.
//     `plan` relies on that — `maxFirst` can be negative.
//   * `plan`'s two divisions `(room - pinH) / pitch` are Kotlin `Int` division,
//     i.e. truncation toward zero, spelled `Math.trunc`.
//   * `plan` reads `free` only in the "tall list" branch and `flow` only after
//     the pinned prefix gives way; both are fields, not locals, so `settle` can
//     hand them back.
//   * `scrollTo`'s `first + shown - pin <= lead` is the "the focused row would
//     be above the visible window" test; when it fires the menu goes `free`
//     rather than moving focus.
//   * `press` clears the glow only when the new pressed row differs from the
//     glow's key, so pressing the same row twice keeps the glow running.
//   * `settle` writes `panelTop` only for a sheet; a dialog sets it to -1.

import { Edges } from './Edges';
import { Scale } from './Fonts';
import { Tok } from '../gen/Tok';
import { Glow } from './Glow';
import { ThumbFade } from './np/ThumbFade';
import { ThumbRect, thumbOf } from './Thumb';
import { FocusTrack } from './Focus';
import { MenuInk, MenuPlan, MenuRow, MenuSlot } from './MenuInk';
import { OverKind, Overlay } from './motion/Motion';
import { pen64Px, penFloor } from './Layout';

/** `PAIR`: the divisor for centring a line in its pitch, and the wrap pair. */
const PAIR = 2;

/** `MenuForm`: a bottom sheet or a centred dialog. */
export enum MenuForm { Sheet, Dlg }

/** `clamp`: the original's three-way clamp, which never throws. */
function clamp(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (hi < v ? hi : v);
}

/** `Menu`: one dialog or sheet. */
export class Menu {
  form: MenuForm = MenuForm.Dlg;
  title: string = '';
  items: string[] = [];
  readOnly: boolean = false;
  lead: number = 0;
  mark: number = -1;
  edit: number = -1;
  mixedRow: number = -1;
  mixedTitle: boolean = false;
  valueSheet: boolean = false;
  cellsOn: boolean = false;
  values: string[] = [];
  mixed: boolean[] = [];
  wraps: string[] = [];
  subs: string[] = [];
  wrapLeadOn: boolean = false;
  swatchColors: number[] = [];
  pressed: number = -1;
  version: number = 0;
  content: number = 0;

  readonly focus: FocusTrack = new FocusTrack();
  readonly glow: Glow = new Glow();
  readonly fade: ThumbFade = new ThumbFade();
  private wrapOn: boolean = false;
  private free: boolean = false;
  private flow: boolean = false;
  private unglow: boolean = false;
  first: number = 0;
  shown: number = 0;
  pin: number = 0;
  maxFirst: number = 0;
  drawnFirst: number = 0;
  placed: MenuPlan | null = null;
  confirm: boolean = false;
  held: boolean = false;
  topPx: number = 0;
  bottomPx: number = 0;
  panelTop: number = -1;

  get atTop(): boolean {
    return this.first <= this.pin;
  }

  get freeView(): boolean {
    return this.free;
  }

  /** `glowing`: false after `dropGlow` until the next `press`. */
  get glowing(): boolean {
    return !this.unglow;
  }

  private bump(): void {
    this.version++;
  }

  private change(): void {
    this.content++;
    this.version++;
  }

  animating(now: number): boolean {
    return this.focus.animating(now) || this.glow.moving(now) || this.fade.fading(now);
  }

  wakeAt(now: number): number | null {
    const a = this.glow.due(now);
    const f = this.fade.wakeAt(now);
    const b = f >= 0 ? f : null;
    if (a === null && b === null) {
      return null;
    }
    if (a === null) {
      return b;
    }
    if (b === null) {
      return a;
    }
    return Math.min(a, b);
  }

  lift(now: number): void {
    const was = this.held;
    this.held = false;
    if (this.fade.release(now) || was) {
      this.bump();
    }
  }

  /** `tick`: advance the scrollbar fade against the current plan. */
  tick(now: number, ink: MenuInk, plan: MenuPlan, s: Scale): void {
    this.fade.track(this.thumbBar(ink, plan, s) !== null,
      plan.first !== this.drawnFirst || this.held, now);
    if (!this.held) {
      this.fade.release(now);
    }
    this.drawnFirst = plan.first;
  }

  /**
   * `open(f, title, items, now, readOnly, mixedRow, mixedTitle, lead, confirm)`.
   *
   * The order matters: `pin`/`maxFirst` are zeroed *before* the mixed flags are
   * written, `lead` is clamped against the new `items`, and `focus.set` runs
   * after `focus.attach` so the row lands without animation.
   */
  open(f: MenuForm, title: string, items: string[], now: number, readOnly: boolean = false,
    mixedRow: number = -1, mixedTitle: boolean = false, lead: number = 0,
    confirm: boolean = false): void {
    this.form = f;
    this.confirm = confirm;
    this.held = false;
    this.readOnly = readOnly;
    this.valueSheet = false;
    this.wrapOn = false;
    this.cellsOn = false;
    this.mark = -1;
    this.edit = -1;
    this.values = [];
    this.mixed = [];
    this.wraps = [];
    this.subs = [];
    this.wrapLeadOn = false;
    this.swatchColors = [];
    this.pin = 0;
    this.maxFirst = 0;
    this.mixedTitle = mixedTitle;
    this.mixedRow = mixedRow;
    this.lead = readOnly ? 0 : clamp(lead, 0, Math.max(0, items.length - 1));
    this.title = title;
    this.items = items;
    this.focus.attach();
    this.focus.set(this.lead, items.length, now, false);
    this.first = 0;
    this.drawnFirst = 0;
    this.fade.reset();
    this.shown = items.length;
    this.free = false;
    this.flow = false;
    this.pressed = -1;
    this.unglow = false;
    this.glow.clear();
    this.panelTop = -1;
    this.change();
  }

  /** `value(focusRow, mark, wrap, now)`: turn the menu into a value picker. */
  value(focusRow: number, mark: number, wrap: boolean, now: number): void {
    this.valueSheet = true;
    this.mark = mark;
    this.wrapOn = wrap;
    this.free = false;
    this.focus.set(clamp(focusRow, this.lead, Math.max(this.lead, this.items.length - 1)),
      this.items.length, now, false);
    this.change();
  }

  /** `mark(i)`, renamed: the field already owns the name. */
  markAt(i: number): void {
    this.mark = i;
    this.bump();
  }

  cells(values: string[], mixed: boolean[], edit: number): void {
    this.cellsOn = true;
    this.values = values;
    this.mixed = mixed;
    this.edit = edit;
    this.change();
  }

  leadParts(wraps: string[], subs: string[] = []): void {
    this.wraps = wraps;
    this.subs = subs;
    this.change();
  }

  wrapLead(): void {
    this.wrapLeadOn = true;
    this.change();
  }

  /** `swatches(colors)`, renamed: the field already owns the name. */
  setSwatches(colors: number[]): void {
    this.swatchColors = colors;
    this.change();
  }

  frame(top: number, bottom: number): void {
    this.topPx = top;
    this.bottomPx = bottom;
    this.bump();
  }

  /**
   * `press(i, now)`: a finger landed on row `i`.
   *
   * Only rows at or below `lead` press, and only when the menu is editable. The
   * glow is cleared when the pressed row is not the glowing row, then started
   * when the glowing row is not the pressed row — so re-pressing the glowing row
   * leaves it alone.
   */
  press(i: number, now: number): void {
    this.pressed = (i >= this.lead && !this.readOnly) ? i : -1;
    this.unglow = false;
    if (this.pressed < 0 || this.pressed !== this.glow.key) {
      this.glow.clear();
    }
    if (this.pressed >= 0 && this.glow.key !== this.pressed) {
      this.glow.down(this.pressed, now);
    }
    this.bump();
  }

  dropGlow(): void {
    this.unglow = true;
    this.glow.clear();
    this.bump();
  }

  freeAt(first: number): void {
    this.first = first;
    this.free = true;
    this.bump();
  }

  /**
   * `scrollTo(to, now)`: move the window, keeping focus inside it.
   *
   * Returns false when nothing moved. Going `free` (swatches, a flowed prefix, or
   * a window that would put `lead` above itself) skips the focus correction.
   */
  scrollTo(to: number, now: number): boolean {
    const n = this.items.length;
    if (this.shown >= n) {
      return false;
    }
    const f = clamp(to, this.pin, Math.max(this.pin, this.maxFirst));
    if (f === this.first) {
      return false;
    }
    this.first = f;
    this.bump();
    if (this.swatchColors.length > 0 || this.flow || this.first + this.shown - this.pin <= this.lead) {
      this.free = true;
      return true;
    }
    const fr = clamp(this.focus.row, this.first, this.first + this.shown - this.pin - 1);
    if (fr !== this.focus.row) {
      this.focus.set(fr, n, now, false);
    }
    return true;
  }

  /**
   * `step(delta, now, hold)`: a keyboard step.
   *
   * Inside the row range the focus moves one row and the window follows. At the
   * ends it wraps to the opposite end when `wrap` is on and the list has at least
   * a pair below `lead` — but not while `hold`, which is what makes a held key
   * stop at the end instead of spinning.
   */
  step(delta: number, now: number, hold: boolean = false): boolean {
    if (this.readOnly) {
      return this.scrollTo(this.first + delta, now);
    }
    const n = this.items.length;
    const to = this.focus.row + delta;
    if (to >= this.lead && to < n) {
      this.focus.set(this.focus.row + (delta > 0 ? 1 : -1), n, now, true);
      this.free = false;
      this.bump();
      return true;
    }
    if (!this.wrapOn || hold || n - this.lead < PAIR) {
      return false;
    }
    this.focus.set(delta > 0 ? this.lead : n - 1, n, now, true);
    this.free = false;
    this.bump();
    return true;
  }

  /**
   * `backTarget(x, y, o, now, bandTop)`: should a back gesture be swallowed?
   *
   * True above the status band, and — for a sheet still moving — inside the
   * panel's risen area. Then: inside a row is never a back target; for a dialog,
   * anywhere but the title; for a sheet, anywhere above the panel.
   */
  backTarget(x: number, y: number, o: Overlay, now: number, bandTop: number): boolean {
    const p = this.placed;
    if (p === null) {
      return false;
    }
    if (y >= bandTop) {
      return false;
    }
    if (o.kind === OverKind.Sheet && !o.closing && o.moving(now)) {
      const h = p.panelH;
      if (y < this.bottomPx - h + Math.round(o.sheet(now).dy * h)) {
        return true;
      }
    }
    let inRow = false;
    for (let i = 0; i < p.rows.length; i++) {
      const r = p.rows[i];
      if (y >= r.top && y < r.top + r.h) {
        inRow = true;
        break;
      }
    }
    if (inRow) {
      return false;
    }
    if (this.form === MenuForm.Dlg) {
      const t = p.titleRect;
      if (t === null) {
        return true;
      }
      return !(x >= t.x0 && x < t.x1 && y >= t.y0 && y < t.y1);
    }
    return y < this.bottomPx - p.panelH;
  }

  /** `settle(p)`: adopt a plan as the live layout. */
  settle(p: MenuPlan): void {
    this.placed = p;
    this.panelTop = this.form === MenuForm.Sheet ? this.bottomPx - p.panelH : -1;
    this.first = p.first;
    this.shown = p.shown;
    this.pin = p.pin;
    this.maxFirst = p.maxFirst;
    this.flow = p.flow;
  }

  /**
   * `plan(ink)`: lay the menu out.
   *
   * Three regimes:
   *   * a short list — every row fits, `maxFirst` stays 0;
   *   * a pinned list (a sheet with values or cells, or with lead parts) — the
   *     first `pin` rows stay put and the rest scroll under them, unless the
   *     pinned block plus one row does not fit, in which case the prefix gives
   *     way and `flow` is set;
   *   * everything else — a plain window of `vis - pin` rows.
   *
   * In the read-only or flowed case the window is chosen by filling from the
   * bottom (`last`) and then from the focused row upward (`from`), which is what
   * makes a read-only menu open on its end rather than its start.
   */
  plan(ink: MenuInk): MenuPlan {
    const n = this.items.length;
    const pitch = ink.pitch;
    const edge = ink.edge;
    const titleH = ink.titleH;
    let pin = ink.pin;
    let first = this.first;
    const h: number[] = [];
    for (let i = 0; i < ink.rows.length; i++) {
      h.push(ink.rows[i].h);
    }
    let pinH = 0;
    for (let i = 0; i < Math.min(pin, n); i++) {
      pinH += h[i];
    }
    let maxFirst = 0;
    let vis = n;
    let flow = false;
    if (n > 0) {
      const head = this.form === MenuForm.Sheet
        ? this.topPx + PAIR * edge + titleH
        : ink.dialogTop;
      const room = this.bottomPx - head;
      if (!this.readOnly) {
        vis = clamp(pin + Math.trunc((room - pinH) / pitch), Math.min(n, pin + 1), n);
        if (pin > 0 && head + pinH + (vis - pin) * pitch > this.bottomPx) {
          pin = 0;
          pinH = 0;
          flow = true;
        }
      }
      if (this.readOnly || flow) {
        let used = 0;
        let last = n;
        while (last > 0 && used + h[last - 1] <= room) {
          used += h[--last];
        }
        maxFirst = Math.min(last, n - 1);
        if (!this.readOnly && !this.free) {
          const fr = clamp(this.focus.row, this.lead, n - 1);
          let from = fr + 1;
          used = 0;
          while (from > 0 && used + h[from - 1] <= room) {
            used += h[--from];
          }
          first = clamp(first, Math.min(from, fr), fr);
        }
        first = clamp(first, 0, maxFirst);
        used = 0;
        vis = 0;
        while (first + vis < n && (vis === 0 || used + h[first + vis] <= room)) {
          used += h[first + vis];
          vis++;
        }
      } else {
        const roomRows = vis - pin;
        const fr = clamp(this.focus.row, pin, n - 1);
        maxFirst = n - roomRows;
        first = this.free
          ? clamp(first, pin, Math.max(pin, n - roomRows))
          : clamp(first, Math.max(pin, fr - roomRows + 1), Math.min(fr, n - roomRows));
      }
    } else {
      first = pin;
    }
    const order: number[] = [];
    for (let it = 0; it < vis; it++) {
      order.push(it < pin ? it : first + it - pin);
    }
    let rowsH = 0;
    for (let i = 0; i < order.length; i++) {
      rowsH += h[order[i]];
    }
    let panelH = 0;
    let titleBase = 0;
    let top = 0;
    if (this.form === MenuForm.Sheet) {
      panelH = edge + titleH + rowsH + edge;
      const y0 = this.bottomPx - panelH;
      titleBase = y0 + edge + ink.titleAscent;
      top = y0 + edge + titleH;
    } else {
      panelH = 0;
      titleBase = ink.dialogTitleBase;
      top = ink.dialogTop;
    }
    const rows: MenuSlot[] = [];
    let rt = top;
    for (let i = 0; i < order.length; i++) {
      const idx = order[i];
      rows.push(new MenuSlot(idx, rt, h[idx]));
      rt += h[idx];
    }
    let titleRect: Edges | null = null;
    if (this.title.length > 0 && titleH > 0) {
      titleRect = new Edges(edge, titleBase - ink.titleAscent,
        Math.min(ink.titleClip, edge + penFloor(pen64Px(ink.title.width))),
        titleBase + ink.titleDescent);
    }
    return new MenuPlan(pitch, top, pinH, rowsH, panelH, titleBase, titleRect, rows,
      first, pin, vis, maxFirst, flow);
  }

  /**
   * `Menu.thumbBar(ink, plan, s)`: the sheet's scrollbar, or null.
   *
   * `view` is the scrollable block (`total - most`, i.e. everything except the
   * rows that can never be at the top) and `scrolled` is the height of the rows
   * above the window. A dialog never has one.
   */
  thumbBar(ink: MenuInk, plan: MenuPlan, s: Scale): ThumbRect | null {
    const n = this.items.length;
    let bar: ThumbRect | null = null;
    if (this.form === MenuForm.Sheet && plan.maxFirst > plan.pin) {
      let total = 0;
      let above = 0;
      let most = 0;
      for (let i = plan.pin; i < n; i++) {
        const hh = ink.rows[i].h;
        total += hh;
        if (i < plan.first) {
          above += hh;
        }
        if (i < plan.maxFirst) {
          most += hh;
        }
      }
      bar = thumbOf(s, plan.top + plan.pinH, this.bottomPx, total - most, total, above, ink.ppu);
    }
    return bar;
  }
}
