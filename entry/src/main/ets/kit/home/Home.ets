// Ported 1:1 from kit/kit/.../kit/home/Home.kt (GPL-3.0-or-later).
//
// The state and geometry half. Left behind, because they need a TextMeasurer, a
// DrawScope or a Bitmap: `homeInk` (the shaper pass), `DrawScope.homeMenu` and
// `pressGlow`. Everything that decides a number is here.
import { Edges } from '../Edges';
import { FocusTrack } from '../Focus';
import { Glow } from '../Glow';
import { LitRow, PressSlots } from '../PressSlots';
import { Leg, Press } from '../motion/Motion';
import { Curves } from '../motion/Curves';
import { Metrics, Roles, rolePx, Scale } from '../Fonts';
import { pen64, pen64Px, penFloor, penPx } from '../Layout';
import { Tok } from '../../gen/Tok';
import { Word } from '../text/Words';

function f(v: number): number {
  return Math.fround(v);
}

/**
 * `pxf(u, ppu)` as `Home.kt` sees it: Kotlin's `(u * ppu).roundToInt()` multiplies
 * two Floats, so the product is rounded to Float *before* the round-to-int. The
 * shared `Fonts.px` multiplies in double, which differs by one pixel whenever the
 * product lands within a double's-width of a .5 boundary (91.6f * 1.25f is the
 * first such case: the Float product is exactly 114.5 and rounds to 115, while
 * the double product is 114.49999999999999 and rounds to 114).
 */
function pxf(u: number, ppu: number): number {
  return Math.round(f(f(u) * f(ppu)));
}

const HALF = 2;
const GROW = 3;

export const WATERMARK = 'fune';

/** `HomeEntry`: one row of the home list. */
export interface HomeEntry {
  word: string;
  sub: string;
  ring: boolean;
}

/** The three numbers of a glyph ink box that `subDropOf` reads. */
export class HomeRect {
  readonly bottom: number;
  readonly right: number;
  readonly left: number;

  constructor(bottom: number, right: number, left: number) {
    this.bottom = bottom;
    this.right = right;
    this.left = left;
  }
}

/** `GlowText`, which Glow.kt's raster half owns; only its numbers are read. */
export class HomeGlowText {
  readonly word: Word;
  readonly x64: number;
  readonly base: number;
  readonly px: number;

  constructor(word: Word, x64: number, base: number, px: number) {
    this.word = word;
    this.x64 = x64;
    this.base = base;
    this.px = px;
  }
}

/** `homeBaseline(i)`. */
export function homeBaseline(i: number): number {
  return f(f(Tok.homeFirstBaseline) + f(f(i) * f(Tok.homePitch)));
}

/** `HomeInk`: the measured rows, their ink boxes and their glow text. */
export class HomeInk {
  readonly s: Scale;
  readonly keys: HomeEntry[];
  readonly names: Word[];
  readonly subs: Word[];
  readonly watermark: Word;
  readonly drops: number[];
  private readonly x64v: number;
  private readonly itemPxv: number;
  private readonly basesV: number[];
  private readonly rectsV: Edges[];
  private readonly glowNamesV: HomeGlowText[][];

  constructor(s: Scale, keys: HomeEntry[], names: Word[], subs: Word[], watermark: Word,
    drops: number[]) {
    this.s = s;
    this.keys = keys;
    this.names = names;
    this.subs = subs;
    this.watermark = watermark;
    this.drops = drops;
    this.x64v = pen64(f(Tok.homeTextX), s.stdPpu);
    this.itemPxv = rolePx(Roles.homeItem, s, s.stdPpu);
    const bases: number[] = [];
    const rects: Edges[] = [];
    const glows: HomeGlowText[][] = [];
    for (let i = 0; i < keys.length; i++) {
      const b = pxf(homeBaseline(i), s.stdPpu);
      bases.push(b);
      rects.push(itemRect(this, i, this.x64v, b, s));
      glows.push([new HomeGlowText(names[i], this.x64v, b, this.itemPxv)]);
    }
    this.basesV = bases;
    this.rectsV = rects;
    this.glowNamesV = glows;
  }

  /** `x64`: the pen x of the name column. */
  get x64(): number {
    return this.x64v;
  }

  /** `itemPx`: the rendered size of the item role. */
  get itemPx(): number {
    return this.itemPxv;
  }

  /** `bases`: the baseline of each row, in pixels. */
  get bases(): number[] {
    return this.basesV;
  }

  rect(i: number): Edges {
    return this.rectsV[i];
  }

  glowText(i: number): HomeGlowText[] {
    return this.glowNamesV[i];
  }

  subDrop(i: number): number {
    return pxf(f(f(this.drops[i]) + f(f(Tok.capHeight) * f(Roles.homeSubtitle.size))), this.s.stdPpu);
  }
}

/**
 * `subDropOf`: how far below the baseline the subtitle sits, which moves down
 * when the name has a descender that would collide with it.
 */
export function homeSubDropOf(name: HomeRect[], sub: Word, sp: number): number {
  if (sub.text.length === 0) {
    return f(Tok.homeSubtitleDrop);
  }
  const x = penPx(pen64(f(Tok.homeSubtitleX), sp));
  const y0 = f(pxf(f(f(Tok.homeSubtitleDrop) + f(f(Tok.capHeight) * f(Roles.homeSubtitle.size))), sp)
    + f(sub.inkTop));
  let tail = false;
  for (let i = 0; i < name.length; i++) {
    const r = name[i];
    if (f(r.bottom) > y0 && f(r.right) > f(x + f(sub.inkLeft)) && f(r.left) < f(x + f(sub.inkRight))) {
      tail = true;
      break;
    }
  }
  return tail ? f(Tok.homeSubtitleTailDrop) : f(Tok.homeSubtitleDrop);
}

/** `HomeGeo`: where the rows sit and how far the list can scroll. */
export class HomeGeo {
  readonly s: Scale;
  readonly count: number;
  readonly view: number;
  readonly limit: number;
  readonly contentPx: number;
  readonly watermarkBaseline: number;

  constructor(s: Scale, count: number) {
    this.s = s;
    this.count = count;
    const sp = s.stdPpu;
    const view = f(f(f(f(s.board.homeWatermarkBaseline) - f(Tok.homeWatermarkGap))
      - f(Tok.homeFirstBaseline)) + f(Tok.homePitch));
    this.view = view;
    const raw = f(f(f(count) * f(Tok.homePitch)) - view);
    this.limit = raw < 1.0 ? 0.0 : raw;
    this.contentPx = s.heightPx + pxf(this.limit, sp);
    const last = f(homeBaseline(count - 1) + f(Tok.homeWatermarkGap));
    this.watermarkBaseline = Math.max(f(s.board.homeWatermarkBaseline), last);
  }

  baseline(i: number): number {
    return homeBaseline(i);
  }

  ringHit(): Edges {
    const sp = this.s.stdPpu;
    return new Edges(0, 0, pxf(f(Tok.homeBarX), sp), pxf(f(Tok.homeRingHitBottom), sp));
  }

  itemHit(i: number): Edges {
    const sp = this.s.stdPpu;
    const top = f(this.baseline(i) - f(Tok.homeBarTop));
    return new Edges(pxf(f(Tok.homeBarX), sp), pxf(top, sp), this.s.widthPx,
      pxf(f(top + f(Tok.homePitch)), sp));
  }

  offU(offPx: number): number {
    return f(f(offPx) / f(this.s.stdPpu));
  }

  want(item: number, offArg: number): number {
    const off = f(offArg);
    const top = f(f(item) * f(Tok.homePitch));
    if (top < off) {
      return top;
    }
    if (f(top + f(Tok.homePitch)) > f(off + this.view)) {
      return f(f(top + f(Tok.homePitch)) - this.view);
    }
    return off;
  }
}

/** `HomeItemRest`: one row's animated numbers. */
export class HomeItemRest {
  readonly enter: number;
  readonly alpha: number;
  readonly focus: number;
  readonly sub: number;
  readonly zoom: number;
  readonly glow: number | null;

  constructor(enter: number, alpha: number, focus: number, sub: number, zoom: number,
    glow: number | null) {
    this.enter = f(enter);
    this.alpha = f(alpha);
    this.focus = f(focus);
    this.sub = f(sub);
    this.zoom = f(zoom);
    this.glow = glow;
  }
}

/** `HomeRest`: every row plus the ring. */
export class HomeRest {
  readonly items: HomeItemRest[];
  readonly ring: number;
  readonly ringLit: number;

  constructor(items: HomeItemRest[], ring: number, ringLit: number) {
    this.items = items;
    this.ring = f(ring);
    this.ringLit = f(ringLit);
  }
}

/** `HomeLook`: the values a dimmed or transitioning home page draws with. */
export class HomeLook {
  readonly items: number;
  readonly sel: number;
  readonly selAlpha: number;
  readonly sub: number;
  readonly ring: number;
  readonly mark: number;

  constructor(items: number, sel: number, selAlpha: number, sub: number,
    ring: number = items, mark: number = items) {
    this.items = f(items);
    this.sel = sel;
    this.selAlpha = f(selAlpha);
    this.sub = f(sub);
    this.ring = f(ring);
    this.mark = f(mark);
  }
}

/** `HomeMenu`: the press, focus, glow and enter-animation state of the page. */
export class HomeMenu {
  readonly count: number;
  readonly focus: FocusTrack = new FocusTrack();
  readonly items: PressSlots = new PressSlots();
  readonly ring: Press = new Press();
  readonly lit: LitRow = new LitRow();
  readonly glow: Glow = new Glow();
  private readonly ends: number[];
  private litUntil: number = 0;
  private enterAt: number | null = null;
  private aimV: number = 0.0;
  private aimsV: number = 0;
  private aimingV: boolean = false;
  private restOffV: number = 0.0;
  private restPxV: number = -1;

  constructor(count: number) {
    this.count = count;
    const e: number[] = [];
    for (let i = 0; i < count; i++) {
      e.push(0);
    }
    this.ends = e;
  }

  get aim(): number {
    return this.aimV;
  }

  get aims(): number {
    return this.aimsV;
  }

  get aiming(): boolean {
    return this.aimingV;
  }

  /** `enterAt`: when the enter animation started, or null when it is over. */
  get enteredAt(): number | null {
    return this.enterAt;
  }

  enter(now: number): void {
    this.enterAt = now;
  }

  enterAtOf(i: number, now: number): number {
    const t = this.enterAt;
    if (t === null) {
      return 1.0;
    }
    const leg = new Leg(0.0, 1.0, f(f(i) * f(Tok.motion_homeEnterStagger)),
      f(Tok.motion_homeEnter), Curves.decel);
    return leg.at(f(f(now) - f(t)));
  }

  peek(now: number): number {
    const t = this.enterAt;
    if (t === null) {
      return 1.0;
    }
    const leg = new Leg(0.0, 1.0, 0.0, f(Tok.motion_homeEnterPeek), Curves.decel);
    return leg.at(f(f(now) - f(t)));
  }

  private entering(now: number): boolean {
    const t = this.enterAt;
    if (t === null) {
      return false;
    }
    const span = Math.max(f(f(f(this.count - 1) * f(Tok.motion_homeEnterStagger))
      + f(Tok.motion_homeEnter)), f(Tok.motion_homeEnterPeek));
    return f(f(now) - f(t)) < span;
  }

  move(to: number, now: number, animate: boolean): void {
    const from = this.focus.row;
    if (to === from || to < 0 || to >= this.count) {
      return;
    }
    const end = now + (animate ? Math.trunc(f(Tok.motion_focusAlpha)) : 0);
    this.ends[from] = end;
    this.ends[to] = end;
    this.focus.set(to, this.count, now, animate);
  }

  down(i: number, now: number): void {
    this.lit.up();
    this.glow.clear();
    this.move(i, now, true);
    this.items.down(i, now);
    this.lit.down(i, this.ends[i]);
    this.glow.down(i, now);
  }

  ringDown(now: number): void {
    this.lit.up();
    this.glow.clear();
    this.ring.down(f(now));
  }

  land(): void {
    this.enterAt = null;
    this.items.reset();
    this.ring.reset();
    this.lit.drop();
    this.litUntil = 0;
    this.glow.clear();
  }

  cancel(now: number): void {
    this.ring.cancel(f(now));
    this.items.cancel(now);
    this.lit.up();
  }

  tap(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.ends[this.focus.row]);
    this.ring.tap(f(now));
    this.items.tap(now);
  }

  into(offArg: number, geo: HomeGeo): void {
    const off = f(offArg);
    const w = geo.want(this.focus.row, off);
    if (w === off) {
      return;
    }
    this.aimV = w;
    this.aimingV = true;
    this.aimsV++;
  }

  stopAim(): void {
    this.aimingV = false;
  }

  landAim(): number | null {
    if (!this.aimingV) {
      return null;
    }
    this.aimingV = false;
    return this.aimV;
  }

  rest(offArg: number, pxv: number): void {
    this.restOffV = f(offArg);
    this.restPxV = pxv;
  }

  moved(pxv: number): void {
    if (pxv !== this.restPxV) {
      this.restPxV = -1;
    }
  }

  off(pxv: number, geo: HomeGeo): number {
    return pxv === this.restPxV ? this.restOffV : geo.offU(pxv);
  }

  shift(geo: HomeGeo, pxNow: number): number {
    if (this.restPxV < 0 || pxNow !== this.restPxV) {
      return 0.0;
    }
    return f(this.restOffV - geo.offU(this.restPxV));
  }

  afterScroll(offArg: number, geo: HomeGeo, now: number): void {
    const off = f(offArg);
    const pitch = f(Tok.homePitch);
    const top = f(f(this.focus.row) * pitch);
    if (top >= off && f(top + pitch) <= f(off + geo.view)) {
      return;
    }
    const first = Math.trunc(Math.ceil(f(off / pitch)));
    const last = Math.max(first, Math.trunc(Math.floor(f(f(off + geo.view) / pitch))) - 1);
    const pick = top < off ? first : last;
    this.move(clampInt(pick, 0, this.count - 1), now, false);
  }

  tick(now: number): void {
    const k = this.glow.key;
    if (k !== null && this.items.lit(k, now) === 0.0 && !this.lit.on(k, now)) {
      this.glow.clear();
    }
  }

  animating(now: number): boolean {
    return this.entering(now) || this.focus.animating(now) || this.items.staleAny(now)
      || this.ring.stale(f(now)) || this.glow.moving(now);
  }

  wakeAt(now: number): number | null {
    let best: number | null = null;
    const a = this.items.due(now);
    if (a !== null) {
      best = a;
    }
    const rd = this.ring.due(f(now));
    if (rd !== null) {
      const b = Math.ceil(rd);
      best = best === null ? b : Math.min(best, b);
    }
    if (this.litUntil > now) {
      best = best === null ? this.litUntil : Math.min(best, this.litUntil);
    }
    return best;
  }

  ringAlpha(lit: boolean, now: number): number {
    const base = (lit || this.ring.held) ? f(Tok.alpha_full) : f(Tok.alpha_mid);
    return f(base * this.peek(now));
  }

  restAt(now: number, ringLit: boolean): HomeRest {
    this.focus.revision;
    this.items.revision;
    this.ring.revision;
    this.lit.revision;
    const g = this.glow.key;
    const out: HomeItemRest[] = [];
    for (let i = 0; i < this.count; i++) {
      const e = this.enterAtOf(i, now);
      const fo = this.focus.rowAlpha(i, now, f(Roles.homeItem.alpha), f(Tok.type_homeItem_alphaDim));
      const a = this.lit.on(i, now) ? f(Tok.alpha_full) : fo;
      out.push(new HomeItemRest(e, f(e * a), fo, f(e * f(Roles.homeSubtitle.alpha)), 1.0,
        g === i ? this.items.lit(i, now) : null));
    }
    return new HomeRest(out, this.ringAlpha(ringLit, now), this.ring.lit(f(now)));
  }
}

/** `homeGlowReach`: how far the item glow bleeds past the ink box. */
export function homeGlowReach(s: Scale): number {
  return pxf(f(s.board.homeGlowDilate), s.stdPpu) + pxf(f(s.board.homeGlow), s.stdPpu);
}

/** `homeRingHaloReach`. */
export function homeRingHaloReach(ppu: number): number {
  return pxf(f(Tok.homeRingHalo), ppu) + pxf(f(Tok.homeRingHaloSpread), ppu);
}

/** `homeRingRect`: the ring's dirty rect, optionally including its halo. */
export function homeRingRect(s: Scale, offArg: number, halo: boolean = true): Edges {
  const off = f(offArg);
  const sp = s.stdPpu;
  const cx = pxf(f(Tok.homeRingX), sp);
  const cy = pxf(f(f(Tok.homeRingY) - off), sp);
  const r = Math.trunc(pxf(f(Tok.homeRingSize), sp) / HALF) + 1 + (halo ? homeRingHaloReach(sp) : 0);
  return new Edges(cx - r, cy - r, cx + r, cy + r);
}

function clampInt(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}

/** `itemRect`: the ink box of one row, widened by the glow's reach. */
export function itemRect(ink: HomeInk, i: number, x64: number, base: number, s: Scale): Edges {
  const sp = s.stdPpu;
  const ip = rolePx(Roles.homeItem, s, sp);
  const subPx = rolePx(Roles.homeSubtitle, s, sp);
  const subBase = base + ink.subDrop(i);
  const x = penFloor(x64);
  const reach = homeGlowReach(s);
  const a = penFloor(f(pen64Px(ink.names[i].width) + pen64Px(f(reach))));
  const b = penFloor(f(pen64(f(Tok.homeSubtitleX), sp) + pen64Px(ink.subs[i].width)));
  const w = a > b ? a : b;
  return new Edges(x - GROW, base - Metrics.ascent(ip) - reach - GROW, x + w + GROW,
    subBase + Metrics.descent(subPx) + GROW);
}
