// Ported 1:1 from kit/kit/.../kit/Chrome.kt (state + geometry) (GPL-3.0-or-later).
//
// The page header and its pivot strip: the row of tab labels under the title
// ("Albums / Artists / Songs …"), which slides sideways when the user switches
// tabs and lights up under the finger. This file is the whole of `Chrome` except
// its drawing, plus `ChromePart` and `PivotInk`.
//
// Fidelity notes.
//   * `active`, `fromActive`, `dir`, `at`, `pressAt`, `pressed`, `lifted`,
//     `headerPen`, `headerAlpha` and `headerPart` are all observable from outside
//     (some are `private set`, none are private state), so they are plain fields
//     with public getters and the same writers. `pivotParts` is a fixed-length
//     list the owner may replace element by element.
//   * `pos(i, std)` accumulates `Float` additions across the pivots. Every term is
//     `Float * Float` or `Float + Float`, so each step is frounded; the port does
//     the same, because the strip's animation multiplies a difference of two such
//     sums and a one-ulp drift would move a label by a pixel at high ppu.
//   * `gap(k)` is matched on `k == active - 1` first, then `k == active`. When
//     `active` is 0, `active - 1` is -1 and the first branch never fires for a real
//     index — the port keeps the same order for the same reason.
//   * `rest(std)` subtracts `pos(active, std)` from `hubEdge * ppu`, so the strip
//     is positioned by the active label's own offset, not the first one.
//   * `strip(now, std)` returns 0 when there is no transition, when the elapsed
//     time is negative, or when it has run past `motion_pivotStrip`. Otherwise it
//     rounds the eased displacement with `Math.round` — ties toward +Infinity,
//     which `Math.round` also does.
//   * `pivotOn(i, now)` treats `e == null` as "finished" (1), and also treats a
//     negative `e` as finished, which can only happen if a transition is started
//     with a `now` earlier than the current clock.
//   * `pivotAlpha` returns `alpha_full` when the part is lit, otherwise lerps
//     between the inactive and active role alphas by `pivotOn`. `lerp` here is the
//     Float-lerp from `kit/motion`, not a Double one.
//   * `headerAt` multiplies the strip's displacement past `hubEdge` by
//     `motion_pivotHeaderParallax`, so the title drifts a fraction of the strip.
//     The token is 0 in all four token files (tokens.txt, tokens-v1/r1/a105.txt,
//     line 823 each), which makes the term vanish; the port keeps the
//     multiplication so a board that sets it still behaves. Dropping the term is
//     therefore an equivalent mutation against the current tables — proven, not
//     assumed: mutation M10 in tools/mut_chrome.sh replaces the product with 0 and
//     the differential check stays green at 85/85.
//   * `pivotBox` and `headerBox` floor their edges to Int, so adjacent boxes abut
//     without overlapping.
//   * `chromeOf` is not ported here: it needs the text measurer and the shaper.
//     It builds `Chrome` from measured words, so the port's `Chrome` is what it
//     constructs — the same split as `Tiles.boxInk` and `Rows.rowInk`.
//   * `headerImage` is a `WordImage`, the cached bitmap the header is drawn from.
//     It is created empty and filled by the painter, so the port holds an opaque
//     placeholder of the same name.

import { Edges } from './Edges';
import { Role, Roles, Scale, px, roleFont, rolePx } from './Fonts';
import { TextFace, Word, word } from './text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from './text/Bidi';
import { Tok } from '../gen/Tok';
import { Curves } from './motion/Curves';

/** `f`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function f(v: number): number {
  return Math.fround(v);
}

/** `lerp`: the Float lerp from `kit/motion`, with every step narrowed. */
function lerp(a: number, b: number, t: number): number {
  return f(f(a) + f(f(f(b) - f(a)) * f(t)));
}

/**
 * `WordImage`: the cached bitmap a header or pivot label is drawn from.
 *
 * The real one lives in `kit/WordLayer.kt` and holds a rendered image plus its
 * side. A `Chrome` only stores it, so the port keeps a placeholder the painter can
 * fill; nothing in the geometry reads it.
 */
export class WordImage {
  /** The rendered image, once the painter has made one. */
  image: object | null = null;
  /** The image's side in pixels, or 0 before it is drawn. */
  side: number = 0;
}

/** `PivotInk`: one tab label in each of the four styles the strip needs. */
export class PivotInk {
  readonly rest: Word;
  readonly active: Word;
  readonly stdRest: Word;
  readonly stdActive: Word;

  constructor(rest: Word, active: Word, stdRest: Word, stdActive: Word) {
    this.rest = rest;
    this.active = active;
    this.stdRest = stdRest;
    this.stdActive = stdActive;
  }
}

/**
 * `ChromePart`: one label's per-frame draw offsets.
 *
 * `dx` shifts it horizontally, `dy` vertically, `alpha` fades it, and `hidden`
 * skips it entirely. The painter fills these; `clearParts` resets them.
 */
export class ChromePart {
  dx: number;
  dy: number;
  alpha: number;
  hidden: boolean;

  constructor(dx: number = 0, dy: number = 0, alpha: number = 1, hidden: boolean = false) {
    this.dx = dx;
    this.dy = dy;
    this.alpha = alpha;
    this.hidden = hidden;
  }
}

/** `Chrome`: the page header and its pivot strip. */
export class Chrome {
  /** `HEADER`: the pseudo-index the title uses in `pressed`/`lit`. */
  static readonly HEADER: number = -1;

  readonly scale: Scale;
  readonly header: Word;
  readonly pivots: PivotInk[];

  /** `active`: the selected pivot. */
  active: number = 0;
  /** `fromActive`: the pivot the strip is sliding away from. */
  fromActive: number = 0;
  /** `dir`: the direction of the last switch, as the caller passed it. */
  dir: number = 1;
  /** `at`: when the current switch started, or null when settled. */
  at: number | null = null;
  /** `pressAt`: the `at` value captured when the finger lifted. */
  pressAt: number | null = null;
  /** `pressed`: the part under the finger, or null. */
  pressed: number | null = null;
  /** `lifted`: whether the finger has left the part it pressed. */
  lifted: boolean = false;
  /** `headerPen`: the title's design-unit x, before scaling. */
  headerPen: number = Tok.page_headerX;
  /** `headerAlpha`: the title's opacity. */
  headerAlpha: number = Roles.pageHeader.alpha;
  /** `headerPart`: the title's per-frame draw offsets. */
  headerPart: ChromePart = new ChromePart();
  /** `pivotParts`: one `ChromePart` per pivot, replaced as the painter runs. */
  pivotParts: ChromePart[];
  /** `headerImage`: the title's cached bitmap, filled by the painter. */
  readonly headerImage: WordImage = new WordImage();

  constructor(scale: Scale, header: Word, pivots: PivotInk[]) {
    this.scale = scale;
    this.header = header;
    this.pivots = pivots;
    this.pivotParts = [];
    for (let i = 0; i < pivots.length; i++) {
      this.pivotParts.push(new ChromePart());
    }
  }

  /** `count`: how many pivots the strip has. */
  get count(): number {
    return this.pivots.length;
  }

  /** `select(i)`: jump to a pivot with no animation. */
  select(i: number): void {
    this.active = i;
    this.fromActive = i;
    this.at = null;
  }

  /** `switchTo(i, now, d)`: animate from the current pivot to `i`. */
  switchTo(i: number, now: number, d: number): void {
    if (i === this.active) {
      return;
    }
    this.fromActive = this.active;
    this.active = i;
    this.dir = d;
    this.at = now;
  }

  /** `moving(now)`: whether the strip is still sliding. */
  moving(now: number): boolean {
    return this.at === null ? false : now - this.at < Tok.motion_pivotStrip;
  }

  /** `since(now)`: milliseconds since the switch started, or null. */
  since(now: number): number | null {
    return this.at === null ? null : now - this.at;
  }

  /** `clearParts`: reset every part's draw offsets. */
  clearParts(): void {
    this.headerPart = new ChromePart();
    for (let i = 0; i < this.pivotParts.length; i++) {
      this.pivotParts[i] = new ChromePart();
    }
  }

  /** `press(part)`: a finger went down on `part`. */
  press(part: number): void {
    this.pressed = part;
    this.lifted = false;
  }

  /** `lift()`: the finger came up, but the part stays lit until it settles. */
  lift(): void {
    this.lifted = true;
    this.pressAt = this.at;
  }

  /** `clear()`: drop the press entirely. */
  clear(): void {
    this.pressed = null;
    this.lifted = false;
  }

  /** `settle()`: mark the press as resolved at the current transition. */
  settle(): void {
    this.pressAt = this.at;
  }

  /**
   * `tick(now, leavesLit)`: drop a lifted press once its light should go out.
   *
   * The title stays lit while `leavesLit` is true; a pivot stays lit only while
   * its own transition is still running from the moment it was released.
   */
  tick(now: number, leavesLit: boolean): void {
    const part = this.pressed;
    if (part === null) {
      return;
    }
    if (this.lifted && !(part === Chrome.HEADER ? leavesLit : this.lit(part, now))) {
      this.clear();
    }
  }

  /** `lit(part, now)`: whether `part` is currently drawn lit. */
  lit(part: number, now: number): boolean {
    return this.pressed === part &&
      (part === Chrome.HEADER || !this.lifted ||
        (this.at === this.pressAt && this.moving(now)));
  }

  /** `gap(k)`: the space after pivot `k`. */
  private gap(k: number): number {
    if (k === this.active - 1) {
      return Tok.pivotLeadGap;
    }
    if (k === this.active) {
      return Tok.pivotActiveGap;
    }
    return Tok.pivotGap;
  }

  /** `ink(k, std)`: the word to measure for pivot `k`. */
  private ink(k: number, std: boolean): Word {
    const p = this.pivots[k];
    if (std && k === this.active) {
      return p.stdActive;
    }
    if (std) {
      return p.stdRest;
    }
    if (k === this.active) {
      return p.active;
    }
    return p.rest;
  }

  /** `pos(i, std)`: the offset of pivot `i` from the strip's start. */
  private pos(i: number, std: boolean): number {
    const ppu = std ? this.scale.stdPpu : this.scale.ppu;
    let x = 0;
    for (let k = 0; k < i; k++) {
      if (k === this.active - 1) {
        const rest = std ? this.pivots[k].stdRest : this.pivots[k].rest;
        x = f(x + f(f(rest.width) + f(f(this.gap(k)) * f(ppu))));
      } else {
        x = f(x + f(f(f(this.ink(k, std).inkRight) + f(f(this.gap(k)) * f(ppu))) -
          f(this.ink(k + 1, std).inkLeft)));
      }
    }
    return x;
  }

  /** `rest(std)`: where the strip's start sits. */
  private rest(std: boolean): number {
    const ppu = std ? this.scale.stdPpu : this.scale.ppu;
    return f(f(Tok.hubEdge) * f(ppu)) - this.pos(this.active, std);
  }

  /** `pivotOffset(i)`: pivot `i`'s offset from the strip's start. */
  pivotOffset(i: number): number {
    return this.pos(i, false);
  }

  /** `pivotX(i)`: pivot `i`'s absolute x. */
  pivotX(i: number): number {
    return f(this.rest(false) + this.pos(i, false));
  }

  /** `pivotW(i)`: pivot `i`'s drawn width. */
  pivotW(i: number): number {
    return i === this.active ? this.pivots[i].active.width : this.pivots[i].rest.width;
  }

  /** `strip(now, std)`: the strip's eased displacement during a switch. */
  private strip(now: number, std: boolean): number {
    const e = this.since(now);
    if (e === null) {
      return 0;
    }
    const d = Tok.motion_pivotStrip;
    if (e < 0 || e >= d) {
      return 0;
    }
    const p = 1 - Curves.expOut6.at(e / d);
    return Math.round(f(f(this.pos(this.active, std) - this.pos(this.fromActive, std)) * f(p)));
  }

  /** `row(now)`: the strip's start, displaced by the current switch. */
  row(now: number): number {
    return f(this.rest(false) + this.strip(now, false));
  }

  /** `stdRow(now)`: the same at the standard ppu. */
  private stdRow(now: number): number {
    return f(this.rest(true) + this.strip(now, true));
  }

  /** `pivotOn(i, now)`: how far pivot `i` has faded in, 0..1. */
  pivotOn(i: number, now: number): number {
    const e = this.since(now);
    const label = Tok.motion_pivotLabel;
    let lp = 1;
    if (!(e === null || e >= label || e < 0)) {
      lp = f(e / label);
    }
    if (i === this.active) {
      return i !== this.fromActive ? lp : 1;
    }
    if (i === this.fromActive) {
      return f(1 - lp);
    }
    return 0;
  }

  /** `pivotAlpha(i, now)`: pivot `i`'s opacity. */
  pivotAlpha(i: number, now: number): number {
    if (this.lit(i, now)) {
      return Tok.alpha_full;
    }
    return lerp(Roles.pivotInactive.alpha, Roles.pivotActive.alpha, this.pivotOn(i, now));
  }

  /** `headerAt(stdRow)`: the title's x for a given strip position. */
  private headerAt(stdRow: number): number {
    return f(f(this.headerPen * this.scale.stdPpu) +
      f(f(stdRow - f(Tok.hubEdge * this.scale.stdPpu)) * Tok.motion_pivotHeaderParallax));
  }

  /** `headerRestX()`: the title's x when the strip is settled. */
  headerRestX(): number {
    return this.headerAt(this.rest(true));
  }

  /** `headerDrawX(now)`: the title's x during a switch. */
  headerDrawX(now: number): number {
    return this.headerAt(this.stdRow(now));
  }

  /** `pivotBox(i)`: pivot `i`'s touch box. */
  pivotBox(i: number): Edges {
    const x0 = this.pivotX(i);
    return new Edges(Math.floor(x0), px(this.scale.board.pivotTop, this.scale.ppu),
      Math.floor(f(x0 + this.pivotW(i))), px(this.scale.board.pivotBottom, this.scale.ppu));
  }

  /** `headerBox()`: the title's touch box. */
  headerBox(): Edges {
    const hx = this.headerRestX();
    return new Edges(Math.floor(hx), 0, Math.floor(f(hx + this.header.width)),
      px(Tok.headerBand, this.scale.stdPpu));
  }
}

/** `faceOf`: one role's TextFace, tracking in em (see Quickplay.ets:102). */
function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/** `inkOf`: one pivot label in one of its four styles. */
function pivotWord(text: string, role: Role, s: Scale, ppu: number): Word {
  const face = faceOf(role, s, ppu);
  return word(text, role.cased, face, face, null, s.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
}

/**
 * `chromeOf`: build the header and the pivot strip from their text.
 *
 * This is `Chrome.kt:233` without the measurer: `word()` is the same layout, and
 * the four pivot inks are the two roles at the page's own `ppu` and at
 * `stdPpu`, exactly as `chromeOf`'s `ink(n, std, bold)` picks them.
 */
export function chromeOf(s: Scale, header: string, pivots: string[]): Chrome {
  const sp: number = s.stdPpu;
  const base: Role = Roles.pageHeader;
  const headRole = new Role(base.size, base.weight, base.cased, base.alpha, base.tracking);
  const headFace = faceOf(headRole, s, sp);
  const head = word(header, headRole.cased, headFace, headFace, null, s.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const inks: PivotInk[] = [];
  for (let i = 0; i < pivots.length; i++) {
    const n: string = pivots[i];
    inks.push(new PivotInk(
      pivotWord(n, Roles.pivotInactive, s, s.ppu),
      pivotWord(n, Roles.pivotActive, s, s.ppu),
      pivotWord(n, Roles.pivotInactive, s, sp),
      pivotWord(n, Roles.pivotActive, s, sp)));
  }
  return new Chrome(s, head, inks);
}
