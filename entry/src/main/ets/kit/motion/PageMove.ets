// Ported 1:1 from kit/kit/.../kit/motion/PageMove.kt (GPL-3.0-or-later).
//
// PageMove is the page-transition engine: a transition is a list of MoveLegs,
// each animating one property of one Part from `from` to `to` over
// [delay, delay + dur], and a base matrix holding each Part/Prop's resting
// value. `at(part, prop, t)` resolves the value at a time.
//
// Fidelity notes:
//   * Kotlin Float boundaries are reproduced with Math.fround, as in Curves.ets
//     and Motion.ets. Every Float field, parameter and return is frounded, and
//     Float arithmetic is frounded per operation, since Kotlin rounds each
//     intermediate to Float.
//   * `ms(v: Float): Int` is `v.toInt()`, truncation toward zero.
//   * `px(u, ppu)` is Scale.kt's `(u * ppu).roundToInt()` — half away from zero.
//   * Part and Prop are ordinals: they index `base` and are compared with `==`,
//     so the enum member order below must match Part.entries / Prop.entries.

import { Keys, Moves } from '../../gen/Moves';
import { Tok } from '../../gen/Tok';
import { Board, BOARDS } from '../../gen/TokBoard';
import type { Curve } from './Curves';
import { Curves } from './Curves';
import { px } from '../Fonts';
import { lerp } from './Motion';

const SLIDE_OUT = 300;
const SLIDE_IN = 500;
const HALF = 2.0;
const SPLIT = 2;
const MS_PER_S = 1000.0;

/** Part.entries.size and Prop.entries.size, the dimensions of `base`. */
const PART_COUNT = 55;
const PROP_COUNT = 7;

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Float.toInt()`: truncation toward zero. */
function toInt(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

function ms(v: number): number {
  return toInt(f(v));
}

function coerceIn(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}

function maxOf(a: number, b: number): number {
  return a > b ? a : b;
}

export enum MoveKind { T2, T2n, T2w, T4h, T4n, T3, T4, T3m, T4m, T7, T8, T3c, T3a, T4a, T3z, T4z, None }

export enum Part {
  Leave, LeaveHeader, LeavePivots, LeaveGround, LeaveWord, Content, Header, Zoom, Pivots, Ground, Word, Look, Home,
  Sub, Peek, Tile, NpIn, NpOut, NpLeave, NpEdge, NpPeek, NpUnder, NpPhoto, NpRing, NpArtist, NpAlbum, NpTitle, NpRings,
  NpTimeR, NpTimeL, NpBar, NpShuffle, NpNext, NpStatus, NpUHeader, NpURow0, NpURow1, NpURow2, NpURow3, NpURows, NpUArtist,
  NpLArtist, NpLRow1, NpLRows, NpLHead, NpLPivot, NpLName, NpLRing0, NpLRing1, NpLRing2, NpLLabel, NpLPress,
  Face, HomeTurn,
}

export enum Prop { A, S, X, Y, R, PX, PY }

export enum ContentForm { Zoom, Step, Rest }

export enum WordLeg { HomeOpen, HomeBack, Push, Pop, Grow, Shrink }

export enum MorphKind { None, Pivot, Row }

export enum NpForm { Page, Front, Ring }

export enum NpLeave { Pane, Album, Detail }

/** Kotlin's `Set<Part>`; membership is all the engine needs. */
export class PartSet {
  private readonly members: Set<number> = new Set<number>();

  constructor(members: Part[] = []) {
    for (const p of members) {
      this.members.add(p);
    }
  }

  add(p: Part): void {
    this.members.add(p);
  }

  addAll(group: PartSet): void {
    for (const p of group.toArray()) {
      this.members.add(p);
    }
  }

  remove(p: Part): void {
    this.members.delete(p);
  }

  removeAll(group: PartSet): void {
    for (const p of group.toArray()) {
      this.members.delete(p);
    }
  }

  has(p: Part): boolean {
    return this.members.has(p);
  }

  any(): boolean {
    return this.members.size > 0;
  }

  none(): boolean {
    return this.members.size === 0;
  }

  /** The members, for `for (p in group)` over a Kotlin Set. */
  toArray(): Part[] {
    const out: Part[] = [];
    this.members.forEach((v: number): void => {
      out.push(v as Part);
    });
    return out;
  }

  /** `group.intersect(held)`, as a new set. */
  intersect(group: PartSet): PartSet {
    const out = new PartSet();
    for (const p of group.toArray()) {
      if (this.members.has(p)) {
        out.add(p);
      }
    }
    return out;
  }
}

export const leaveGroup: PartSet = new PartSet([Part.Leave, Part.LeaveHeader, Part.LeavePivots, Part.LeaveGround, Part.LeaveWord]);

export const arriveGroup: PartSet = new PartSet([Part.Content, Part.Header, Part.Pivots]);

export const npInGroup: PartSet = new PartSet([
  Part.NpIn, Part.NpRing, Part.NpArtist, Part.NpAlbum, Part.NpTitle, Part.NpRings, Part.NpTimeR, Part.NpTimeL, Part.NpBar,
  Part.NpShuffle, Part.NpNext, Part.NpStatus, Part.NpPhoto,
]);

export const npLeaveGroup: PartSet = new PartSet([
  Part.NpLArtist, Part.NpLRow1, Part.NpLRows, Part.NpLHead, Part.NpLPivot, Part.NpLName, Part.NpLRing0, Part.NpLRing1,
  Part.NpLRing2, Part.NpLLabel, Part.NpLPress,
]);

export const npUnderGroup: PartSet = new PartSet([
  Part.NpUnder, Part.NpUHeader, Part.NpURow0, Part.NpURow1, Part.NpURow2, Part.NpURow3, Part.NpURows, Part.NpUArtist,
]);

export const wordGroup: PartSet = new PartSet([Part.Word, Part.LeaveWord]);

export class NpPlane {
  readonly angle: number;
  readonly angleHold: number;
  readonly angleLand: number;
  readonly slideX: number;
  readonly slideHold: number;
  readonly slideLand: number;
  readonly hingeFrom: number;
  readonly hingeHold: number;
  readonly hingeTo: number;
  readonly hingeLand: number;

  constructor(angle: number, angleHold: number, angleLand: number, slideX: number, slideHold: number,
    slideLand: number, hingeFrom: number, hingeHold: number, hingeTo: number, hingeLand: number) {
    this.angle = f(angle);
    this.angleHold = f(angleHold);
    this.angleLand = f(angleLand);
    this.slideX = f(slideX);
    this.slideHold = f(slideHold);
    this.slideLand = f(slideLand);
    this.hingeFrom = f(hingeFrom);
    this.hingeHold = f(hingeHold);
    this.hingeTo = f(hingeTo);
    this.hingeLand = f(hingeLand);
  }

  static of(b: Board): NpPlane {
    return new NpPlane(
      b.motion_t7PlaneAngle, b.motion_t7PlaneHold, b.motion_t7PlaneLand, b.motion_t7SlideX, b.motion_t7SlideHold,
      b.motion_t7SlideLand, b.motion_t7HingeFrom, b.motion_t7HingeHold, b.motion_t7HingeTo, b.motion_t7HingeLand,
    );
  }
}

function formOf(mode: string): ContentForm {
  if (mode === 'step') {
    return ContentForm.Step;
  }
  if (mode === 'rest') {
    return ContentForm.Rest;
  }
  return ContentForm.Zoom;
}

function scaled(k: Keys, u: number): Keys {
  const v: number[] = [];
  for (let i = 0; i < k.v.length; i++) {
    v.push(f(f(k.v[i]) * f(u)));
  }
  return new Keys(k.t.slice(), v);
}

/** A (part, start, land) triple, as the `Triple`s in npGroup/albumLeave/detailLeave. */
class Ramp {
  readonly part: Part;
  readonly start: number;
  readonly land: number;

  constructor(part: Part, start: number, land: number) {
    this.part = part;
    this.start = start;
    this.land = land;
  }
}

export class MoveLeg {
  readonly part: Part;
  readonly prop: Prop;
  from: number;
  readonly to: number;
  delay: number;
  dur: number;
  curve: Curve;
  readonly pin: number;

  constructor(part: Part, prop: Prop, from: number, to: number, delay: number, dur: number,
    curve: Curve = Curves.linear, pin: number = 0) {
    this.part = part;
    this.prop = prop;
    this.from = f(from);
    this.to = f(to);
    this.delay = delay;
    this.dur = dur;
    this.curve = curve;
    this.pin = pin;
  }

  get end(): number {
    return this.delay + this.dur;
  }

  at(e: number): number {
    if (this.dur <= 0) {
      return e >= this.delay ? this.to : this.from;
    }
    if (e <= this.delay) {
      return this.from;
    }
    if (e >= this.end) {
      return this.to;
    }
    return lerp(this.from, this.to, this.curve.at(f(f(f(e) - f(this.delay)) / f(this.dur))));
  }
}

export class MoveForms {
  leaveFade: boolean = true;
  content: ContentForm = ContentForm.Zoom;
  chromeSlide: boolean = true;
  headerZoom: boolean = true;
  t3mFade: boolean = true;
  wordMorph: boolean = true;
  hubRows: ContentForm = ContentForm.Zoom;
  pageRows: ContentForm = ContentForm.Zoom;
  t2PivotY: number;
  plane: NpPlane;

  constructor(leaveFade: boolean = true, content: ContentForm = ContentForm.Zoom, chromeSlide: boolean = true,
    headerZoom: boolean = true, t3mFade: boolean = true, wordMorph: boolean = true,
    hubRows: ContentForm = ContentForm.Zoom, pageRows: ContentForm = ContentForm.Zoom,
    t2PivotY: number = 0.0, plane: NpPlane = NpPlane.of(BOARDS[2])) {
    this.leaveFade = leaveFade;
    this.content = content;
    this.chromeSlide = chromeSlide;
    this.headerZoom = headerZoom;
    this.t3mFade = t3mFade;
    this.wordMorph = wordMorph;
    this.hubRows = hubRows;
    this.pageRows = pageRows;
    this.t2PivotY = f(t2PivotY);
    this.plane = plane;
  }

  copy(content: ContentForm = this.content): MoveForms {
    return new MoveForms(this.leaveFade, content, this.chromeSlide, this.headerZoom, this.t3mFade,
      this.wordMorph, this.hubRows, this.pageRows, this.t2PivotY, this.plane);
  }

  /** MoveForms.board(b): the forms the design tokens select for board b. */
  static board(b: Board): MoveForms {
    return new MoveForms(
      Tok.motion_leaveFade === 'fade',
      formOf(Tok.motion_contentZoom),
      Tok.motion_chromeSlide === 'slide',
      Tok.motion_headerForm === 'zoom',
      Tok.motion_t3mForm === 'fade',
      Tok.motion_wordForm === 'morph',
      formOf(Tok.motion_contentHubRows),
      formOf(Tok.motion_contentPageRows),
      b.motion_t2PivotY,
      NpPlane.of(b),
    );
  }
}

export class MoveEnds {
  private pivotX_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get pivotX(): number {
    return this.pivotX_;
  }

  set pivotX(v: number) {
    this.pivotX_ = Math.fround(v);
  }
  private pivotY_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get pivotY(): number {
    return this.pivotY_;
  }

  set pivotY(v: number) {
    this.pivotY_ = Math.fround(v);
  }
  private wordS0_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordS0(): number {
    return this.wordS0_;
  }

  set wordS0(v: number) {
    this.wordS0_ = Math.fround(v);
  }
  private wordS1_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordS1(): number {
    return this.wordS1_;
  }

  set wordS1(v: number) {
    this.wordS1_ = Math.fround(v);
  }
  private wordX0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordX0(): number {
    return this.wordX0_;
  }

  set wordX0(v: number) {
    this.wordX0_ = Math.fround(v);
  }
  private wordX1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordX1(): number {
    return this.wordX1_;
  }

  set wordX1(v: number) {
    this.wordX1_ = Math.fround(v);
  }
  private wordY0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordY0(): number {
    return this.wordY0_;
  }

  set wordY0(v: number) {
    this.wordY0_ = Math.fround(v);
  }
  private wordY1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get wordY1(): number {
    return this.wordY1_;
  }

  set wordY1(v: number) {
    this.wordY1_ = Math.fround(v);
  }
  private tileS0_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileS0(): number {
    return this.tileS0_;
  }

  set tileS0(v: number) {
    this.tileS0_ = Math.fround(v);
  }
  private tileS1_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileS1(): number {
    return this.tileS1_;
  }

  set tileS1(v: number) {
    this.tileS1_ = Math.fround(v);
  }
  private tileX0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileX0(): number {
    return this.tileX0_;
  }

  set tileX0(v: number) {
    this.tileX0_ = Math.fround(v);
  }
  private tileX1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileX1(): number {
    return this.tileX1_;
  }

  set tileX1(v: number) {
    this.tileX1_ = Math.fround(v);
  }
  private tileY0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileY0(): number {
    return this.tileY0_;
  }

  set tileY0(v: number) {
    this.tileY0_ = Math.fround(v);
  }
  private tileY1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tileY1(): number {
    return this.tileY1_;
  }

  set tileY1(v: number) {
    this.tileY1_ = Math.fround(v);
  }
  private peek0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get peek0(): number {
    return this.peek0_;
  }

  set peek0(v: number) {
    this.peek0_ = Math.fround(v);
  }
  private peek1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get peek1(): number {
    return this.peek1_;
  }

  set peek1(v: number) {
    this.peek1_ = Math.fround(v);
  }
  private sub_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get sub(): number {
    return this.sub_;
  }

  set sub(v: number) {
    this.sub_ = Math.fround(v);
  }
  private look_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get look(): number {
    return this.look_;
  }

  set look(v: number) {
    this.look_ = Math.fround(v);
  }
  private morphS0_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphS0(): number {
    return this.morphS0_;
  }

  set morphS0(v: number) {
    this.morphS0_ = Math.fround(v);
  }
  private morphS1_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphS1(): number {
    return this.morphS1_;
  }

  set morphS1(v: number) {
    this.morphS1_ = Math.fround(v);
  }
  private morphX0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphX0(): number {
    return this.morphX0_;
  }

  set morphX0(v: number) {
    this.morphX0_ = Math.fround(v);
  }
  private morphX1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphX1(): number {
    return this.morphX1_;
  }

  set morphX1(v: number) {
    this.morphX1_ = Math.fround(v);
  }
  private morphY0_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphY0(): number {
    return this.morphY0_;
  }

  set morphY0(v: number) {
    this.morphY0_ = Math.fround(v);
  }
  private morphY1_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get morphY1(): number {
    return this.morphY1_;
  }

  set morphY1(v: number) {
    this.morphY1_ = Math.fround(v);
  }
  morph: boolean = false;
  morphHeaderIn: boolean = false;
  morphHeaderOut: boolean = false;
  grounds: boolean = false;
  zoom: boolean = true;
  pivots: boolean = true;
  word: boolean = false;
  morphKind: MorphKind = MorphKind.None;
  morphBack: boolean = false;
  rows: boolean = false;
  retarget: boolean = false;
  private rowsDx_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get rowsDx(): number {
    return this.rowsDx_;
  }

  set rowsDx(v: number) {
    this.rowsDx_ = Math.fround(v);
  }
  endAt: number = 0;
  npForm: NpForm = NpForm.Page;
  npLeave: NpLeave = NpLeave.Pane;
  npCut: boolean = false;
  npHome: boolean = false;
  npArtist: boolean = false;
  turn: boolean = false;
  plug: boolean = false;
  npQueue: boolean = false;
  colHold: boolean = false;
  tileBack: boolean = false;
  colBack: boolean = false;
  thumb: boolean = false;
  leaveRows: boolean = false;
  private pxU_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get pxU(): number {
    return this.pxU_;
  }

  set pxU(v: number) {
    this.pxU_ = Math.fround(v);
  }
  private homeU_: number = 1.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get homeU(): number {
    return this.homeU_;
  }

  set homeU(v: number) {
    this.homeU_ = Math.fround(v);
  }
  private sw_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get sw(): number {
    return this.sw_;
  }

  set sw(v: number) {
    this.sw_ = Math.fround(v);
  }
  private sh_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get sh(): number {
    return this.sh_;
  }

  set sh(v: number) {
    this.sh_ = Math.fround(v);
  }
  private zoomX_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get zoomX(): number {
    return this.zoomX_;
  }

  set zoomX(v: number) {
    this.zoomX_ = Math.fround(v);
  }
  private zoomY_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get zoomY(): number {
    return this.zoomY_;
  }

  set zoomY(v: number) {
    this.zoomY_ = Math.fround(v);
  }
  private zoomBase_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get zoomBase(): number {
    return this.zoomBase_;
  }

  set zoomBase(v: number) {
    this.zoomBase_ = Math.fround(v);
  }
  private lheadBase_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get lheadBase(): number {
    return this.lheadBase_;
  }

  set lheadBase(v: number) {
    this.lheadBase_ = Math.fround(v);
  }
  private tapX_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tapX(): number {
    return this.tapX_;
  }

  set tapX(v: number) {
    this.tapX_ = Math.fround(v);
  }
  private tapY_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get tapY(): number {
    return this.tapY_;
  }

  set tapY(v: number) {
    this.tapY_ = Math.fround(v);
  }
  lhead: boolean = false;
  private slideX_: number = 0.0;

  /** Kotlin stores this as a Float, so every assignment is frounded. */
  get slideX(): number {
    return this.slideX_;
  }

  set slideX(v: number) {
    this.slideX_ = Math.fround(v);
  }
  rowWord: string | null = null;

  /**
   * `MoveEnds.copy(...)`: Kotlin's data-class copy, with the two arguments
   * PageStack actually passes. Every other field is carried over, which is what
   * a data-class copy does for the ones you do not name.
   */
  copy(retarget: boolean = this.retarget, rows: boolean = this.rows): MoveEnds {
    const e = new MoveEnds();
    e.pivotX = this.pivotX;
    e.pivotY = this.pivotY;
    e.wordS0 = this.wordS0;
    e.wordS1 = this.wordS1;
    e.wordX0 = this.wordX0;
    e.wordX1 = this.wordX1;
    e.wordY0 = this.wordY0;
    e.wordY1 = this.wordY1;
    e.tileS0 = this.tileS0;
    e.tileS1 = this.tileS1;
    e.tileX0 = this.tileX0;
    e.tileX1 = this.tileX1;
    e.tileY0 = this.tileY0;
    e.tileY1 = this.tileY1;
    e.peek0 = this.peek0;
    e.peek1 = this.peek1;
    e.sub = this.sub;
    e.look = this.look;
    e.morphS0 = this.morphS0;
    e.morphS1 = this.morphS1;
    e.morphX0 = this.morphX0;
    e.morphX1 = this.morphX1;
    e.morphY0 = this.morphY0;
    e.morphY1 = this.morphY1;
    e.morph = this.morph;
    e.morphHeaderIn = this.morphHeaderIn;
    e.morphHeaderOut = this.morphHeaderOut;
    e.grounds = this.grounds;
    e.zoom = this.zoom;
    e.pivots = this.pivots;
    e.word = this.word;
    e.morphKind = this.morphKind;
    e.morphBack = this.morphBack;
    e.rows = rows;
    e.retarget = retarget;
    e.rowsDx = this.rowsDx;
    e.endAt = this.endAt;
    e.npForm = this.npForm;
    e.npLeave = this.npLeave;
    e.npCut = this.npCut;
    e.npHome = this.npHome;
    e.npArtist = this.npArtist;
    e.turn = this.turn;
    e.plug = this.plug;
    e.npQueue = this.npQueue;
    e.colHold = this.colHold;
    e.tileBack = this.tileBack;
    e.colBack = this.colBack;
    e.thumb = this.thumb;
    e.leaveRows = this.leaveRows;
    e.pxU = this.pxU;
    e.homeU = this.homeU;
    e.sw = this.sw;
    e.sh = this.sh;
    e.zoomX = this.zoomX;
    e.zoomY = this.zoomY;
    e.zoomBase = this.zoomBase;
    e.lheadBase = this.lheadBase;
    e.tapX = this.tapX;
    e.tapY = this.tapY;
    e.lhead = this.lhead;
    e.slideX = this.slideX;
    e.rowWord = this.rowWord;
    return e;
  }
}

export function npInk(l: NpLeave = NpLeave.Pane): number {
  if (l === NpLeave.Album) {
    return ms(Tok.motion_t7AlbEnd) + ms(Tok.motion_npDark);
  }
  if (l === NpLeave.Detail) {
    return ms(Tok.motion_t7DetailEnd) + ms(Tok.motion_npDark);
  }
  return ms(Tok.motion_t7PaneInk);
}

class Off {
  readonly p: Part;
  readonly q: Prop;
  readonly at: number;
  readonly d: number;

  constructor(p: Part, q: Prop, at: number, d: number) {
    this.p = p;
    this.q = q;
    this.at = at;
    this.d = f(d);
  }
}

export class PageMove {
  private kind_: MoveKind = MoveKind.T3;
  private t0_: number = 0;
  private live_: boolean = false;
  private reversed_: boolean = false;
  private wordEnd_: number = 0;
  private cut_: boolean = false;

  private swap: number = 0;
  private end: number = 0;
  private endAtMs: number = 0;
  private held: PartSet = new PartSet();
  private tied: PartSet = new PartSet();
  private morph: boolean = true;
  private list: MoveLeg[] = [];
  private offs: Off[] = [];
  private readonly base: number[][] = [];
  /**
   * `(part, prop)` 索引：每条腿只属于一个桶，桶内按 delay 升序（同 delay 保持加入顺序）。
   * 旧实现每读一个属性都要扫整张 list 三四遍，转场一帧上百次读取就是几千次比较；
   * 计划在动画期间不变，首次读取时懒构建一次即可。
   */
  private legIndex: MoveLeg[][] | null = null;
  private offIndex: Off[][] | null = null;

  constructor() {
    for (let p = 0; p < PART_COUNT; p++) {
      const row: number[] = [];
      for (let q = 0; q < PROP_COUNT; q++) {
        row.push(0.0);
      }
      this.base.push(row);
    }
  }

  get kind(): MoveKind {
    return this.kind_;
  }

  get t0(): number {
    return this.t0_;
  }

  get live(): boolean {
    return this.live_;
  }

  get reversed(): boolean {
    return this.reversed_;
  }

  get wordEnd(): number {
    return this.wordEnd_;
  }

  get cut(): boolean {
    return this.cut_;
  }

  get legs(): MoveLeg[] {
    return this.list;
  }

  get swapAt(): number {
    return this.t0_ + this.swap;
  }

  get endAt(): number {
    return this.t0_ + this.end;
  }

  stop(): void {
    this.live_ = false;
  }

  private keyOf(p: Part, q: Prop): number {
    return p * PROP_COUNT + q;
  }

  private buildLegIndex(): MoveLeg[][] {
    const idx: MoveLeg[][] = [];
    for (let i = 0; i < PART_COUNT * PROP_COUNT; i++) {
      idx.push([]);
    }
    for (const l of this.list) {
      const bucket = idx[this.keyOf(l.part, l.prop)];
      // 计划构建阶段通常已按顺序追加；插入排序守住 delay 升序与同 delay 的稳定顺序。
      let pos = bucket.length;
      while (pos > 0 && bucket[pos - 1].delay > l.delay) {
        pos--;
      }
      if (pos === bucket.length) {
        bucket.push(l);
      } else {
        bucket.splice(pos, 0, l);
      }
    }
    this.legIndex = idx;
    return idx;
  }

  private bucket(p: Part, q: Prop): MoveLeg[] {
    const idx = this.legIndex === null ? this.buildLegIndex() : this.legIndex;
    return idx[this.keyOf(p, q)];
  }

  private offBucket(p: Part, q: Prop): Off[] {
    let idx = this.offIndex;
    if (idx === null) {
      idx = [];
      for (let i = 0; i < PART_COUNT * PROP_COUNT; i++) {
        idx.push([]);
      }
      for (const o of this.offs) {
        idx[this.keyOf(o.p, o.q)].push(o);
      }
      this.offIndex = idx;
    }
    return idx[this.keyOf(p, q)];
  }

  leg(p: Part, q: Prop): MoveLeg | null {
    const bucket = this.bucket(p, q);
    return bucket.length === 0 ? null : bucket[0];
  }

  last(p: Part, q: Prop): MoveLeg | null {
    const bucket = this.bucket(p, q);
    return bucket.length === 0 ? null : bucket[bucket.length - 1];
  }

  legsOf(p: Part, q: Prop): number {
    return this.bucket(p, q).length;
  }

  /** `span(p, q)`: the first leg's from and the last leg's to, or null. */
  span(p: Part, q: Prop): number[] | null {
    const first = this.leg(p, q);
    if (first === null) {
      return null;
    }
    const z = this.last(p, q);
    if (z === null) {
      return null;
    }
    return [first.from, z.to];
  }

  private active(p: Part, q: Prop, e: number): MoveLeg | null {
    const bucket = this.bucket(p, q);
    if (bucket.length === 0) {
      return null;
    }
    // 桶内按 delay 升序：二分找最后一个 delay <= e 的腿，其余情况回退到首腿。
    let lo = 0;
    let hi = bucket.length;
    while (lo < hi) {
      const mid = (lo + hi) >>> 1;
      if (bucket[mid].delay <= e) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo === 0 ? bucket[0] : bucket[lo - 1];
  }

  has(p: Part, q: Prop): boolean {
    return this.leg(p, q) !== null;
  }

  hold(p: Part): void {
    this.held.add(p);
  }

  holdGroup(group: PartSet): void {
    this.held.addAll(group);
  }

  isHeld(p: Part): boolean {
    return this.held.has(p);
  }

  private tie(p: Part): void {
    this.tied.add(p);
  }

  private value(p: Part, q: Prop, at: number): number {
    const b = this.base[p][q];
    let v = b;
    const offs = this.offBucket(p, q);
    if (offs.length > 0) {
      for (const o of offs) {
        if (at >= o.at) {
          v = f(v + o.d);
        }
      }
    }
    const bucket = this.bucket(p, q);
    if (bucket.length === 0) {
      return v;
    }
    const first = bucket[0];
    let e = at;
    if (this.isHeld(p)) {
      if (!wordGroup.has(p)) {
        return b;
      }
      e = Math.min(e, first.delay - 1);
    } else if (this.tied.has(p) && this.heldAnyWord()) {
      e = Math.min(e, first.delay - 1);
    } else if (p === Part.Leave && this.isHeld(Part.Content) && !this.cut_) {
      const z = this.last(p, q) !== null ? this.last(p, q) as MoveLeg : first;
      e = Math.min(e, z.dur > Moves.kTail ? z.end - Moves.kTail : z.delay - 1);
    }
    const act = this.active(p, q, e);
    const use = act !== null ? act : first;
    return f(f(v - b) + use.at(e));
  }

  private heldAnyWord(): boolean {
    return this.isHeld(Part.Word) || this.isHeld(Part.LeaveWord);
  }

  at(p: Part, q: Prop, t: number): number {
    return this.value(p, q, t - this.t0_);
  }

  moving(p: Part, t: number): boolean {
    const e = t - this.t0_;
    for (const l of this.list) {
      if (l.part === p && l.dur > 0 && e > l.delay && e < l.end) {
        return true;
      }
    }
    return false;
  }

  partEnd(p: Part): number {
    let m = -1;
    let any = false;
    for (const l of this.list) {
      if (l.part === p && (!any || l.end > m)) {
        m = l.end;
        any = true;
      }
    }
    return this.t0_ + (any ? m : 0);
  }

  set(p: Part, q: Prop, v: number): void {
    this.base[p][q] = f(v);
  }

  from(p: Part, q: Prop, v: number): void {
    const l = this.leg(p, q);
    if (l !== null) {
      l.from = f(v);
    } else {
      this.set(p, q, v);
    }
  }

  fadeFrom(p: Part, a: number): void {
    const first = this.leg(p, Prop.A);
    if (first === null || first.from !== 1.0 || this.legsOf(p, Prop.A) <= 1) {
      this.from(p, Prop.A, a);
      return;
    }
    let i = -1;
    for (let k = 0; k < this.list.length; k++) {
      if (this.list[k].part === p && this.list[k].prop === Prop.A) {
        i = k;
        break;
      }
    }
    for (let k = i; k < this.list.length; k++) {
      const l = this.list[k];
      if (l.part === p && l.prop === Prop.A) {
        this.list[k] = new MoveLeg(l.part, l.prop, f(l.from * f(a)), f(l.to * f(a)), l.delay, l.dur, l.curve, l.pin);
      }
    }
    this.legIndex = null;
  }

  private erase(p: Part, q: Prop): void {
    this.list = this.list.filter((l: MoveLeg): boolean => !(l.part === p && l.prop === q));
    this.legIndex = null;
  }

  clear(p: Part): void {
    this.list = this.list.filter((l: MoveLeg): boolean => l.part !== p);
    this.legIndex = null;
  }

  land(p: Part): void {
    for (let q = 0; q < PROP_COUNT; q++) {
      const z = this.last(p, q as Prop);
      if (z !== null) {
        this.base[p][q] = z.to;
      }
    }
    this.clear(p);
  }

  add(l: MoveLeg): void {
    this.erase(l.part, l.prop);
    this.list.push(l);
    this.legIndex = null;
  }

  private append(l: MoveLeg): void {
    this.list.push(l);
    this.legIndex = null;
  }

  private keys(p: Part, q: Prop, t: number[], v: number[], c: Curve, delay: number): void {
    this.erase(p, q);
    const n = t.length;
    if (n <= 0) {
      return;
    }
    if (n === 1) {
      this.append(new MoveLeg(p, q, v[0], v[0], delay + t[0], 0));
      return;
    }
    for (let i = 0; i < n - 1; i++) {
      this.append(new MoveLeg(p, q, v[i], v[i + 1], delay + t[i], Math.max(0, t[i + 1] - t[i]), c));
    }
  }

  private keysK(p: Part, q: Prop, k: Keys, c: Curve = Curves.linear, delay: number = 0): void {
    this.keys(p, q, k.t, k.v, c, delay);
  }

  private stepKeys(p: Part, q: Prop, k: Keys, delay: number = 0): void {
    this.step(p, q, 0.0, k.v[0], delay + k.t[0]);
    for (let i = 0; i < k.t.length - 1; i++) {
      this.append(new MoveLeg(p, q, k.v[i], k.v[i + 1], delay + k.t[i], k.t[i + 1] - k.t[i]));
    }
  }

  pivot(p: Part, x: number, y: number, at: number): void {
    const e = at;
    const s = this.value(p, Prop.S, e);
    const px0 = this.value(p, Prop.PX, e);
    const py0 = this.value(p, Prop.PY, e);
    this.offs.push(new Off(p, Prop.X, at, f(f(1.0 - s) * f(f(px0) - f(x)))));
    this.offs.push(new Off(p, Prop.Y, at, f(f(1.0 - s) * f(f(py0) - f(y)))));
    this.offIndex = null;
    this.append(new MoveLeg(p, Prop.PX, px0, x, at, 0));
    this.append(new MoveLeg(p, Prop.PY, py0, y, at, 0));
    this.finish();
  }

  private ramp(p: Part, q: Prop, from: number, to: number, delay: number, dur: number, c: Curve): void {
    this.add(new MoveLeg(p, q, from, to, delay, Math.max(dur, 0), c));
  }

  private step(p: Part, q: Prop, from: number, to: number, delay: number): void {
    this.add(new MoveLeg(p, q, from, to, delay, 0));
  }

  private finish(): void {
    this.legIndex = null;
    let e = maxOf(this.end, this.swap);
    for (const l of this.list) {
      e = maxOf(e, l.end);
    }
    this.end = e;
    if (this.endAtMs > 0) {
      this.end = maxOf(this.swap, this.endAtMs);
    }
  }

  wordLegs(k: WordLeg, e: MoveEnds, delay: number = 0): number {
    const box = (p: Part, s0: number, s1: number, x0: number, x1: number, y0: number, y1: number,
      sd: number, sl: number, xd: number, xl: number, yd: number, yl: number, sc: Curve, xc: Curve, yc: Curve): void => {
      if (!this.morph) {
        return;
      }
      this.ramp(p, Prop.S, s0, s1, delay + sd, sl, sc);
      this.ramp(p, Prop.X, x0, x1, delay + xd, xl, xc);
      this.ramp(p, Prop.Y, y0, y1, delay + yd, yl, yc);
    };

    const word = (sd: number, sl: number, xd: number, xl: number, yd: number, yl: number,
      sc: Curve, xc: Curve, yc: Curve, out: number): void => {
      box(Part.Word, e.wordS0, e.wordS1, e.wordX0, e.wordX1, e.wordY0, e.wordY1, sd, sl, xd, xl, yd, yl, sc, xc, yc);
      this.step(Part.Word, Prop.A, 1.0, 0.0, delay + out);
    };

    const chain = (q: Prop, v0: number, v1: number, k: Keys, progress: boolean, from: number): void => {
      const t: number[] = [];
      const v: number[] = [];
      if (from >= 0) {
        t.push(from);
        v.push(v0);
      }
      for (let i = 0; i < k.t.length; i++) {
        t.push(k.t[i]);
        v.push(progress ? lerp(v0, v1, k.v[i]) : k.v[i]);
      }
      this.keys(Part.Word, q, t, v, Curves.linear, delay);
    };

    const t4md = ms(Tok.motion_t4mDelay);
    if (k === WordLeg.HomeOpen) {
      const wl = ms(Tok.motion_t2Word);
      const bd = ms(Tok.motion_t2BaseDelay);
      const bl = ms(Tok.motion_t2Base);
      const out = maxOf(wl, bd + bl);
      if (this.morph) {
        chain(Prop.S, e.wordS0, e.wordS1, Moves.kT2Scale, false, 0);
        this.ramp(Part.Word, Prop.X, e.wordX0, e.wordX1, delay + bd, bl, Curves.easeOut);
        chain(Prop.Y, e.wordY0, e.wordY1, Moves.kT2Base, true, -1);
        this.keysK(Part.Face, Prop.A, Moves.kT2Face, Curves.linear, delay);
      }
      this.step(Part.Word, Prop.A, 1.0, 0.0, delay + out);
      return delay + out;
    }
    if (k === WordLeg.HomeBack) {
      const bl = ms(Tok.motion_t4hBox);
      if (this.morph) {
        const sk = Moves.kT4hScale;
        const t: number[] = [0];
        const v: number[] = [e.wordS0];
        for (let i = 0; i < sk.t.length; i++) {
          t.push(sk.t[i]);
          v.push(sk.v[i]);
        }
        t.push(Moves.kT4hScaleEnd);
        v.push(e.wordS1);
        this.keys(Part.Word, Prop.S, t, v, Curves.linear, delay);
        this.ramp(Part.Word, Prop.X, e.wordX0, e.wordX1, delay, bl, Curves.powOut15);
        chain(Prop.Y, e.wordY0, e.wordY1, Moves.kT4hBase, true, -1);
        this.keysK(Part.Face, Prop.A, Moves.kT4hFace, Curves.linear, delay);
      }
      this.step(Part.Word, Prop.A, 1.0, 0.0, delay + ms(Tok.motion_t4hSwap));
      return delay + maxOf(Moves.kT4hScaleEnd, bl);
    }
    if (k === WordLeg.Push) {
      if (e.morphKind === MorphKind.Row) {
        if (this.morph) {
          chain(Prop.S, e.morphS0, e.morphS1, Moves.kT3RowScale, false, 0);
          this.ramp(Part.Word, Prop.X, e.morphX0, e.morphX1, delay, Moves.kT3RowWordIn, Curves.easeOut);
          const mid = f(e.morphY1 + f(f(Moves.kT3RowWordDrop) * f(e.pxU)));
          this.ramp(Part.Word, Prop.Y, e.morphY0, mid, delay, Moves.kT3RowWordIn, Curves.easeOut);
          const b = Moves.kT3RowBase;
          for (let i = 0; i < b.t.length - 1; i++) {
            this.append(new MoveLeg(Part.Word, Prop.Y, lerp(mid, e.morphY1, b.v[i]), lerp(mid, e.morphY1, b.v[i + 1]),
              delay + b.t[i], b.t[i + 1] - b.t[i]));
          }
        }
        this.keysK(Part.Word, Prop.A, Moves.kT3RowWordA, Curves.linear, delay);
        this.append(new MoveLeg(Part.Word, Prop.A, 1.0, 0.0, delay + Moves.kT3RowWordEnd, 0));
        return delay + Moves.kT3RowWordEnd;
      }
      const l = ms(Tok.motion_morphPush);
      box(Part.Word, e.morphS0, e.morphS1, e.morphX0, e.morphX1, e.morphY0, e.morphY1,
        t4md, l, t4md, l, t4md, l, Curves.cubicOut, Curves.cubicOut, Curves.cubicOut);
      this.step(Part.Word, Prop.A, 1.0, 0.0, delay + t4md + l);
      return delay + t4md + l;
    }
    if (k === WordLeg.Pop) {
      if (e.morphKind === MorphKind.Row) {
        if (this.morph) {
          const s0 = e.morphS0;
          const s1 = e.morphS1;
          const ds = f(s0 - s1);
          const w = Moves.kT4RowWord;
          const n = w.t.length + 1;
          const t: number[] = new Array<number>(n);
          const ss: number[] = new Array<number>(n);
          const xs: number[] = new Array<number>(n);
          const ys: number[] = new Array<number>(n);
          ss[0] = s0;
          xs[0] = e.morphX0;
          ys[0] = e.morphY0;
          for (let i = 0; i < w.t.length; i++) {
            const s = f(f(w.v[i]) * f(s1));
            const p = ds !== 0.0 ? coerceIn(f(f(f(s0) - s) / ds), 0.0, 1.0) : 1.0;
            t[i + 1] = w.t[i];
            ss[i + 1] = s;
            xs[i + 1] = lerp(e.morphX0, e.morphX1, p);
            ys[i + 1] = lerp(e.morphY0, e.morphY1, p);
          }
          this.keys(Part.Word, Prop.S, t, ss, Curves.linear, delay);
          this.keys(Part.Word, Prop.X, t, xs, Curves.linear, delay);
          this.keys(Part.Word, Prop.Y, t, ys, Curves.linear, delay);
          for (const l of this.list) {
            if (l.part === Part.Word && l.delay === delay && l.prop !== Prop.A) {
              l.curve = Curves.easeOut;
            }
          }
        }
        const a = Moves.kT4RowWordA;
        this.keysK(Part.Word, Prop.A, a, Curves.linear, delay);
        this.append(new MoveLeg(Part.Word, Prop.A, a.v[a.v.length - 1], 0.0, delay + Moves.kT4RowWordOut, 0));
        return delay + Moves.kT4RowWordOut;
      }
      const l = ms(Tok.motion_morphPop);
      box(Part.Word, e.morphS0, e.morphS1, e.morphX0, e.morphX1, e.morphY0, e.morphY1,
        t4md, l, t4md, l, t4md, l, Curves.cubicOut, Curves.cubicOut, Curves.cubicOut);
      this.keysK(Part.Word, Prop.A, Moves.kT4PivWordA, Curves.linear, delay);
      return delay + Moves.kT4PivWordOut;
    }
    if (k === WordLeg.Grow) {
      const ld = ms(Tok.motion_t3mLabelDelay);
      const ll = ms(Tok.motion_t3mLabel);
      const bd = ms(Tok.motion_t3mBaseDelay);
      const bl = ms(Tok.motion_t3mBase);
      const out = maxOf(ld + ll, bd + bl);
      word(ld, ll, ld, ll, bd, bl, Curves.easeOut, Curves.easeOut, Curves.cubicOut, out);
      return delay + out;
    }
    const l = ms(Tok.motion_t4m);
    word(t4md, l, t4md, l, t4md, l, Curves.cubicOut, Curves.cubicOut, Curves.cubicOut, t4md + l);
    return delay + t4md + l;
  }

  private rowsIn(e: MoveEnds, forms: MoveForms): void {
    const t2 = this.kind_ === MoveKind.T2 || this.kind_ === MoveKind.T2n;
    this.clear(Part.Content);
    this.set(Part.Content, Prop.S, 1.0);
    if (forms.content === ContentForm.Rest) {
      this.step(Part.Content, Prop.A, 0.0, 1.0, 0);
      this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    } else {
      const rl = ms(t2 ? Tok.motion_rowsT2 : Tok.motion_rows);
      this.ramp(Part.Content, Prop.S, Tok.motion_rowsDy, 1.0, 0, rl, Curves.powOut15);
      this.ramp(Part.Content, Prop.X, e.rowsDx, 0.0, 0, rl, Curves.powOut15);
      if (forms.content === ContentForm.Step) {
        this.step(Part.Content, Prop.A, 0.0, 1.0, 0);
      } else if (t2) {
        const ink = e.plug ? Moves.kT2nPlugInk : Moves.kT2RowsInk;
        this.step(Part.Content, Prop.A, 0.0, Tok.motion_rowsT2Alpha, ink);
        this.append(new MoveLeg(Part.Content, Prop.A, Tok.motion_rowsT2Alpha, 1.0, ink, ms(Tok.motion_rowsT2Fade)));
      } else {
        this.ramp(Part.Content, Prop.A, 0.0, 1.0, ms(Tok.motion_rowsT3FadeDelay), ms(Tok.motion_rowsT3Fade), Curves.smoothStep);
      }
    }
    if (t2) {
      this.erase(Part.Ground, Prop.A);
      const a = this.list.filter((l: MoveLeg): boolean => l.part === Part.Content && l.prop === Prop.A);
      for (const g of a) {
        this.append(new MoveLeg(Part.Ground, Prop.A, g.from, g.to, g.delay, g.dur, g.curve, g.pin));
      }
      this.hold(Part.Ground);
    }
  }

  private popIn(e: MoveEnds, forms: MoveForms): void {
    const after = ms(Tok.motion_contentAfter);
    const from = ms(Tok.motion_leave);
    const word = this.wordEnd_ > 0 ? this.wordEnd_ : ms(Tok.motion_headerDelay) + ms(Tok.motion_header);
    const out = maxOf(word + after, from + after);
    this.clear(Part.Content);
    if (this.kind_ === MoveKind.T4m || this.kind_ === MoveKind.T4a) {
      this.set(Part.Content, Prop.S, 1.0);
      if (e.colBack) {
        this.ramp(Part.Content, Prop.A, 0.0, 1.0, ms(Tok.motion_t3cBackDelay), ms(Tok.motion_t3cBack), Curves.linear);
      } else if (forms.content === ContentForm.Rest || forms.content === ContentForm.Step) {
        this.step(Part.Content, Prop.A, 0.0, 1.0, word);
      } else {
        this.ramp(Part.Content, Prop.A, 0.0, 1.0, word, ms(Tok.motion_t4mFade), Curves.linear);
      }
      return;
    }
    if (forms.content === ContentForm.Zoom) {
      this.add(new MoveLeg(Part.Content, Prop.A, 0.0, 1.0, from, out - from, Curves.linear, after));
    } else {
      this.step(Part.Content, Prop.A, 0.0, 1.0, from);
    }
    if (!e.rows && forms.content !== ContentForm.Rest) {
      this.add(new MoveLeg(Part.Content, Prop.S, Tok.motion_contentScale, 1.0, from, out - from, Curves.easeOut, after));
    } else {
      this.set(Part.Content, Prop.S, 1.0);
    }
  }

  private pageIn(e: MoveEnds, forms: MoveForms): void {
    const hd = ms(Tok.motion_headerDelay);
    const hl = ms(Tok.motion_header);
    if (!e.zoom) {
      this.step(Part.Header, Prop.A, 0.0, 1.0, hd);
    } else if (!forms.headerZoom) {
      this.step(Part.Header, Prop.A, 0.0, 1.0, hd + hl);
    } else {
      this.ramp(Part.Zoom, Prop.S, Tok.motion_headerZoom, 1.0, hd, hl, Curves.easeOut);
      this.step(Part.Zoom, Prop.A, 0.0, 1.0, hd);
      this.step(Part.Header, Prop.A, 0.0, 1.0, hd + hl);
    }
    this.set(Part.Zoom, Prop.PX, e.zoomX);
    this.set(Part.Zoom, Prop.PY, e.zoomY);
    if (e.pivots) {
      const pd = ms(Tok.motion_pivotDelay);
      const pl = ms(Tok.motion_pivotIn);
      const pf = ms(Tok.motion_pivotFade);
      if (this.kind_ === MoveKind.T4m) {
        this.keysK(Part.Pivots, Prop.A, Moves.kT4PivPivots);
      } else if (forms.chromeSlide) {
        this.ramp(Part.Pivots, Prop.X, e.pivotX, 0.0, pd, pl, Curves.easeOut);
        this.ramp(Part.Pivots, Prop.Y, e.pivotY, 0.0, pd, pl, Curves.easeOut);
        this.ramp(Part.Pivots, Prop.A, 0.0, 1.0, pd, pf, Curves.linear);
      } else {
        this.step(Part.Pivots, Prop.A, 0.0, 1.0, pd + pl);
      }
    }
    if (e.grounds) {
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_groundDelay), ms(Tok.motion_ground), Curves.linear);
    }
    if (this.kind_ === MoveKind.T4 || this.kind_ === MoveKind.T4m || this.kind_ === MoveKind.T4a) {
      this.popIn(e, forms);
      return;
    }
    const cd = ms(Tok.motion_contentDelay);
    const cl = ms(Tok.motion_content);
    if (forms.content === ContentForm.Rest) {
      this.step(Part.Content, Prop.A, 0.0, 1.0, cd + cl);
      this.set(Part.Content, Prop.S, 1.0);
    } else {
      this.ramp(Part.Content, Prop.S, Tok.motion_contentScale, 1.0, cd, cl, Curves.easeOut);
      if (forms.content === ContentForm.Step) {
        this.step(Part.Content, Prop.A, 0.0, 1.0, cd);
      } else {
        this.ramp(Part.Content, Prop.A, 0.0, 1.0, cd, cl, Curves.linear);
      }
    }
    if (e.rows) {
      this.rowsIn(e, forms);
    }
  }

  private tileBack(e: MoveEnds): void {
    if (!e.tileBack) {
      return;
    }
    const l = ms(Tok.motion_tileBack);
    this.ramp(Part.Tile, Prop.S, e.tileS0, e.tileS1, 0, l, Curves.cubicOut);
    this.ramp(Part.Tile, Prop.X, e.tileX0, e.tileX1, 0, l, Curves.cubicOut);
    this.ramp(Part.Tile, Prop.Y, e.tileY0, e.tileY1, 0, l, Curves.cubicOut);
    this.set(Part.Tile, Prop.A, 1.0);
  }

  private tileIn(e: MoveEnds): void {
    const td = ms(Tok.motion_t3mTileDelay);
    const tl = ms(Tok.motion_t3mTile);
    this.ramp(Part.Tile, Prop.S, e.tileS0, e.tileS1, td, tl, Curves.cubicOut);
    this.ramp(Part.Tile, Prop.X, e.tileX0, e.tileX1, td, tl, Curves.cubicOut);
    this.ramp(Part.Tile, Prop.Y, e.tileY0, e.tileY1, td, tl, Curves.cubicOut);
    this.set(Part.Tile, Prop.A, 1.0);
  }

  private grounds(e: MoveEnds): void {
    const g = ms(Tok.motion_ground);
    if (e.grounds) {
      this.ramp(Part.LeaveGround, Prop.A, 1.0, 0.0, 0, g, Curves.linear);
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, 0, g, Curves.linear);
    } else {
      this.set(Part.LeaveGround, Prop.A, 1.0);
    }
  }

  private fadeOrStep(p: Part, dur: number, fade: boolean): void {
    if (fade) {
      this.ramp(p, Prop.A, 1.0, 0.0, 0, dur, Curves.linear);
    } else {
      this.step(p, Prop.A, 1.0, 0.0, 0);
    }
  }

  private leavePage(e: MoveEnds, forms: MoveForms, dur: number, header: boolean): void {
    this.fadeOrStep(Part.Leave, dur, forms.leaveFade);
    if (header) {
      this.fadeOrStep(Part.LeaveHeader, dur, forms.leaveFade);
    }
    if (e.grounds) {
      this.ramp(Part.LeaveGround, Prop.A, 1.0, 0.0, 0, forms.leaveFade ? dur : 0, Curves.linear);
    } else {
      this.set(Part.LeaveGround, Prop.A, 1.0);
    }
  }

  private leaveGround(e: MoveEnds, forms: MoveForms): void {
    if (e.grounds) {
      this.ramp(Part.LeaveGround, Prop.A, 1.0, 0.0, 0, forms.leaveFade ? ms(Tok.motion_leave) : 0, Curves.linear);
    } else {
      this.set(Part.LeaveGround, Prop.A, 1.0);
    }
  }

  private popGrounds(e: MoveEnds): void {
    if (e.grounds) {
      this.ramp(Part.LeaveGround, Prop.A, 1.0, 0.0, 0, ms(Tok.motion_ground), Curves.linear);
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_groundDelay), ms(Tok.motion_ground), Curves.linear);
    } else {
      this.set(Part.LeaveGround, Prop.A, 1.0);
    }
  }

  private colLegs(e: MoveEnds, forms: MoveForms): void {
    this.swap = ms(Tok.motion_swap);
    this.cut_ = true;
    this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    this.fadeOrStep(Part.LeaveHeader, ms(Tok.motion_leave), forms.leaveFade);
    this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    this.grounds(e);
    let we = maxOf(ms(Tok.motion_t3mLabelDelay) + ms(Tok.motion_t3mLabel),
      ms(Tok.motion_t3mBaseDelay) + ms(Tok.motion_t3mBase));
    if (e.word) {
      this.wordEnd_ = this.wordLegs(WordLeg.Grow, e);
      we = this.wordEnd_;
    }
    this.step(Part.Header, Prop.A, 0.0, 1.0, 0);
    this.tie(Part.Header);
    // 原版等“大标题生长”约 0.5s 后才把列表淡入，期间整页近乎纯黑，手感像
    // 点字母后黑屏卡住。鸿蒙优化：列表从第一帧就用 100ms 淡入，配合推入前
    // 已同步好的行数据，转场一开始就能看到专辑行。
    // 列表第一帧即出现（推入前已同步好行数据），彻底去掉“先黑屏再填行”。
    this.step(Part.Content, Prop.A, 0.0, 1.0, 0);
    this.set(Part.Content, Prop.S, 1.0);
  }

  private artLegs(e: MoveEnds, forms: MoveForms): void {
    this.swap = ms(Tok.motion_swap);
    this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
    this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    this.grounds(e);
    this.tileIn(e);
    if (forms.t3mFade) {
      this.ramp(Part.Content, Prop.A, 0.0, 1.0, Moves.kT3aIn, Moves.kT3aLand - Moves.kT3aIn, Curves.linear);
    } else {
      this.step(Part.Content, Prop.A, 0.0, 1.0, Moves.kT3aIn);
    }
    this.set(Part.Content, Prop.S, 1.0);
    const rest = f(e.tileY1 + f(e.tileS1 / HALF));
    const t: number[] = [];
    const v: number[] = [];
    let at = 0;
    while (at < Moves.kT3aLand) {
      const bottom = f(this.value(Part.Tile, Prop.Y, at) + f(this.value(Part.Tile, Prop.S, at) / HALF));
      t.push(at);
      v.push(f(f(bottom - rest) * f(Moves.kT3aRide)));
      at += Moves.kTail;
    }
    t.push(Moves.kT3aLand);
    v.push(0.0);
    this.keys(Part.Content, Prop.Y, t, v, Curves.linear, 0);
    if (e.colHold) {
      this.step(Part.Header, Prop.A, 0.0, 1.0, 0);
      return;
    }
    let we = Moves.kT3aLand;
    if (e.word) {
      this.wordEnd_ = this.wordLegs(WordLeg.Grow, e);
      we = this.wordEnd_;
    }
    this.step(Part.Header, Prop.A, 0.0, 1.0, we);
    this.tie(Part.Header);
  }

  private zoomLegs(e: MoveEnds, s: Keys | null, a: Keys, pxv: number, header: number): void {
    if (s !== null) {
      this.keysK(Part.Zoom, Prop.S, s);
    } else {
      this.erase(Part.Zoom, Prop.S);
    }
    this.stepKeys(Part.Zoom, Prop.A, a);
    this.set(Part.Zoom, Prop.PX, f(f(pxv) * f(e.sw)));
    this.set(Part.Zoom, Prop.PY, e.zoomBase);
    this.step(Part.Header, Prop.A, 0.0, 1.0, header);
  }

  private artBackLegs(e: MoveEnds, forms: MoveForms): void {
    const fade = ms(Tok.motion_t4aFade);
    this.fadeOrStep(Part.Leave, fade, forms.leaveFade);
    this.fadeOrStep(Part.LeaveHeader, fade, forms.leaveFade);
    this.set(Part.LeaveGround, Prop.A, 1.0);
    this.tileBack(e);
    if (e.colHold) {
      this.swap = 0;
      this.keysK(Part.Content, Prop.A, Moves.kT4aCut);
      this.set(Part.Content, Prop.S, 1.0);
      this.set(Part.Pivots, Prop.A, 1.0);
      this.set(Part.Ground, Prop.A, 1.0);
      this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
      this.step(Part.Header, Prop.A, 0.0, 1.0, 0);
      return;
    }
    this.swap = ms(Tok.motion_swap);
    if (e.word) {
      this.wordEnd_ = this.wordLegs(WordLeg.Shrink, e);
    }
    this.pageIn(e, forms);
  }

  private pageZoom(e: MoveEnds): void {
    this.swap = ms(Tok.motion_swap);
    for (const p of [Part.Leave, Part.LeaveHeader, Part.LeavePivots]) {
      this.step(p, Prop.A, 1.0, 0.0, Moves.kT3zCut);
    }
    this.set(Part.LeaveGround, Prop.A, 1.0);
    this.keysK(Part.Content, Prop.S, Moves.kT3zScale);
    this.stepKeys(Part.Content, Prop.A, Moves.kT3zA);
    this.keysK(Part.Content, Prop.PX, scaled(Moves.kT3zX, e.sw));
    this.set(Part.Content, Prop.PY, f(f(Moves.kT3zY) * f(e.sh)));
    this.step(Part.Header, Prop.A, 0.0, 1.0, Moves.kT3zLand);
    this.step(Part.Pivots, Prop.A, 0.0, 1.0, Moves.kT3zLand);
    this.hold(Part.Header);
    this.hold(Part.Pivots);
    if (e.grounds) {
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_groundDelay), ms(Tok.motion_ground), Curves.linear);
    }
  }

  private pageFade(e: MoveEnds): void {
    this.swap = ms(Tok.motion_swap);
    for (const p of [Part.Leave, Part.LeaveHeader, Part.LeavePivots]) {
      this.keysK(p, Prop.A, Moves.kT4zA);
    }
    this.ramp(Part.Leave, Prop.Y, 0.0, f(f(Moves.kT4zDrop) * f(e.pxU)), 0, Moves.kT4zDropLen, Curves.linear);
    this.set(Part.LeaveGround, Prop.A, 1.0);
    for (const p of [Part.Header, Part.Pivots]) {
      this.step(p, Prop.A, 0.0, Moves.kT4zHeader0, Moves.kT4zHeader);
      this.append(new MoveLeg(p, Prop.A, Moves.kT4zHeader0, 1.0, Moves.kT4zHeader, Moves.kT4zHeaderLand - Moves.kT4zHeader));
    }
    this.keysK(Part.Content, Prop.A, Moves.kT4zCut);
    this.set(Part.Content, Prop.S, 1.0);
    if (e.grounds) {
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_groundDelay), ms(Tok.motion_ground), Curves.linear);
    }
  }

  private rowsOut(e: MoveEnds, home: boolean): void {
    if (!e.leaveRows) {
      return;
    }
    if (home) {
      this.keysK(Part.Leave, Prop.S, Moves.kT4hPitch);
      this.keysK(Part.Leave, Prop.X, scaled(Moves.kT4hDx, e.pxU));
      return;
    }
    this.keysK(Part.Leave, Prop.S, Moves.kT4RowPitch);
    this.keysK(Part.Leave, Prop.X, scaled(Moves.kT4RowDx, e.pxU));
    this.keysK(Part.Leave, Prop.Y, scaled(Moves.kT4RowDy, e.pxU));
  }

  private rowPush(e: MoveEnds, forms: MoveForms): void {
    this.cut_ = true;
    this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    if (e.lhead) {
      this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
      this.keysK(Part.LeaveWord, Prop.S, Moves.kT3OldHeader);
      this.ramp(Part.LeaveWord, Prop.Y, 0.0, f(f(Moves.kT3OldRise) * f(e.pxU)), 0, Moves.kT3OldOut, Curves.linear);
      this.set(Part.LeaveWord, Prop.A, 1.0);
      this.step(Part.LeaveWord, Prop.A, 1.0, 0.0, Moves.kT3OldOut);
      this.set(Part.LeaveWord, Prop.PX, f(f(Moves.kT3OldHeaderX) * f(e.sw)));
      this.set(Part.LeaveWord, Prop.PY, e.lheadBase);
    } else if (e.morphHeaderOut) {
      this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
    }
    this.leaveGround(e, forms);
    this.wordEnd_ = this.wordLegs(WordLeg.Push, e);
    this.pageIn(e, forms);
    if (e.rows && forms.content !== ContentForm.Rest) {
      const r = Moves.kT3Rows;
      this.keysK(Part.Content, Prop.S, r);
      const v: number[] = [];
      for (let i = 0; i < r.v.length; i++) {
        v.push(f(f(e.rowsDx) * f(f(f(1.0 - f(r.v[i])) / f(1.0 - f(Tok.motion_rowsDy))))));
      }
      this.keysK(Part.Content, Prop.X, new Keys(r.t.slice(), v));
    }
    this.step(Part.Header, Prop.A, 0.0, 1.0, this.wordEnd_);
    this.tie(Part.Header);
  }

  private pivotPush(e: MoveEnds, forms: MoveForms): void {
    if (forms.leaveFade) {
      this.keysK(Part.Leave, Prop.S, Moves.kT3List);
      this.keysK(Part.Leave, Prop.A, Moves.kT3ListA);
      this.set(Part.Leave, Prop.PX, e.tapX);
      this.set(Part.Leave, Prop.PY, e.tapY);
    } else {
      this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    }
    this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    if (e.lhead) {
      this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
      this.keysK(Part.LeaveWord, Prop.S, Moves.kT3PivHeader);
      this.ramp(Part.LeaveWord, Prop.Y, 0.0, f(f(Moves.kT3PivRise) * f(e.pxU)), 0, Moves.kT3PivRiseEnd, Curves.linear);
      this.keysK(Part.LeaveWord, Prop.A, Moves.kT3PivHeaderA);
      this.set(Part.LeaveWord, Prop.PX, f(f(Moves.kT3PivHeaderX) * f(e.sw)));
      this.set(Part.LeaveWord, Prop.PY, e.lheadBase);
    } else if (e.morphHeaderOut) {
      this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
    }
    if (e.grounds) {
      this.ramp(Part.LeaveGround, Prop.A, 1.0, 0.0, 0, forms.leaveFade ? ms(Tok.motion_leave) : 0, Curves.linear);
      this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_groundDelay), ms(Tok.motion_ground), Curves.linear);
    } else {
      this.set(Part.LeaveGround, Prop.A, 1.0);
    }
    this.wordEnd_ = this.wordLegs(WordLeg.Push, e);
    this.step(Part.Header, Prop.A, 0.0, 1.0, this.wordEnd_);
    this.tie(Part.Header);
    if (e.thumb) {
      const k = Moves.kT3Thumb;
      const sv: number[] = [];
      const xv: number[] = [];
      const yv: number[] = [];
      for (let i = 0; i < k.v.length; i++) {
        sv.push(f(e.tileS0 + f(f(e.tileS1 - e.tileS0) * f(k.v[i]))));
        xv.push(f(e.tileX0 + f(f(e.tileX1 - e.tileX0) * f(k.v[i]))));
        yv.push(f(e.tileY0 + f(f(e.tileY1 - e.tileY0) * f(k.v[i]))));
      }
      this.keysK(Part.Tile, Prop.S, new Keys(k.t.slice(), sv));
      this.keysK(Part.Tile, Prop.X, new Keys(k.t.slice(), xv));
      this.keysK(Part.Tile, Prop.Y, new Keys(k.t.slice(), yv));
      this.set(Part.Tile, Prop.A, 1.0);
    }
    if (e.pivots) {
      this.keysK(Part.Pivots, Prop.S, Moves.kT3PivRow);
      this.step(Part.Pivots, Prop.A, 0.0, Moves.kT3PivRowA0, Moves.kT3PivRowIn);
      this.append(new MoveLeg(Part.Pivots, Prop.A, Moves.kT3PivRowA0, 1.0, Moves.kT3PivRowIn,
        Moves.kT3PivRowLand - Moves.kT3PivRowIn));
      this.set(Part.Pivots, Prop.PX, f(f(Moves.kT3PivRowX) * f(e.sw)));
      this.set(Part.Pivots, Prop.PY, f(f(Moves.kT3PivRowY) * f(e.sh)));
    }
    this.step(Part.Content, Prop.A, 0.0, 1.0, Moves.kT3PivContent);
    this.set(Part.Content, Prop.S, 1.0);
  }

  private rowPop(e: MoveEnds, forms: MoveForms): void {
    this.rowsOut(e, false);
    if (forms.leaveFade) {
      this.keysK(Part.Leave, Prop.A, Moves.kT4RowA);
      if (forms.chromeSlide) {
        this.pivotsOut(e);
      }
      this.keysK(Part.LeavePivots, Prop.A, Moves.kT4PivPivotsA);
    } else {
      this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
      this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    }
    this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
    this.popGrounds(e);
    this.wordEnd_ = this.wordLegs(WordLeg.Pop, e);
    if (e.zoom && forms.headerZoom) {
      this.zoomLegs(e, Moves.kT4RowZoom, Moves.kT4RowZoomA, Moves.kT4RowZoomX, Moves.kT4RowHeader);
    } else {
      this.step(Part.Header, Prop.A, 0.0, 1.0, Moves.kT4RowHeader);
    }
    if (e.pivots) {
      this.ramp(Part.Pivots, Prop.A, 0.0, 1.0, Moves.kT4RowIn, Moves.kT4RowInLen, Curves.easeOut);
    }
    this.ramp(Part.Content, Prop.A, 0.0, 1.0, Moves.kT4RowIn, Moves.kT4RowInLen, Curves.easeOut);
    this.set(Part.Content, Prop.S, 1.0);
  }

  private pivotsOut(e: MoveEnds): void {
    this.ramp(Part.LeavePivots, Prop.X, 0.0, f(f(Moves.kT4PivPivotsDx) * f(e.pxU)), 0, Moves.kT4PivPivotsMove, Curves.easeOut);
    this.ramp(Part.LeavePivots, Prop.Y, 0.0, f(f(Moves.kT4PivPivotsDy) * f(e.pxU)), 0, Moves.kT4PivPivotsMove, Curves.easeOut);
  }

  private pivotPop(e: MoveEnds, forms: MoveForms): void {
    if (forms.leaveFade) {
      this.keysK(Part.Leave, Prop.A, Moves.kT4PivLeave);
    } else {
      this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    }
    if (forms.chromeSlide) {
      this.pivotsOut(e);
    }
    this.keysK(Part.LeavePivots, Prop.A, Moves.kT4PivPivotsA);
    this.step(Part.LeaveHeader, Prop.A, 1.0, 0.0, 0);
    this.popGrounds(e);
    this.wordEnd_ = this.wordLegs(WordLeg.Pop, e);
    if (e.zoom && forms.headerZoom) {
      this.zoomLegs(e, null, Moves.kT4PivZoomA, Moves.kT4PivZoomX, Moves.kT4PivHeader);
      this.ramp(Part.Zoom, Prop.S, Tok.motion_headerZoom, 1.0, Moves.kT4PivZoomIn,
        Moves.kT4PivHeader - Moves.kT4PivZoomIn, Curves.easeOut);
    } else {
      this.step(Part.Header, Prop.A, 0.0, 1.0, Moves.kT4PivHeader);
    }
    if (e.pivots) {
      this.keysK(Part.Pivots, Prop.A, Moves.kT4PivPivots);
    }
    this.stepKeys(Part.Content, Prop.A, Moves.kT4PivRows);
    this.set(Part.Content, Prop.S, 1.0);
  }

  private pushPop(k: MoveKind, e: MoveEnds, forms: MoveForms): void {
    this.swap = ms(Tok.motion_swap);
    const row = e.morph && e.morphKind === MorphKind.Row;
    const pivot = e.morph && e.morphKind === MorphKind.Pivot;
    if (k === MoveKind.T3 && row) {
      this.rowPush(e, forms);
      return;
    }
    if (k === MoveKind.T3 && pivot) {
      this.pivotPush(e, forms);
      return;
    }
    if (k === MoveKind.T4 && row) {
      this.rowPop(e, forms);
      return;
    }
    if (k === MoveKind.T4 && pivot) {
      this.pivotPop(e, forms);
      return;
    }
    const leave = ms(Tok.motion_leave);
    if (k === MoveKind.T3 && e.npQueue) {
      this.cut_ = true;
      for (const p of [Part.Leave, Part.LeaveHeader, Part.LeavePivots]) {
        this.step(p, Prop.A, 1.0, 0.0, 0);
      }
      this.leaveGround(e, forms);
    } else {
      this.leavePage(e, forms, leave, true);
      this.fadeOrStep(Part.LeavePivots, leave, forms.leaveFade);
    }
    if (k === MoveKind.T4m && e.word) {
      this.wordEnd_ = this.wordLegs(WordLeg.Shrink, e);
    }
    this.pageIn(e, forms);
  }

  private t3m(e: MoveEnds, forms: MoveForms): void {
    this.swap = ms(Tok.motion_swap);
    this.step(Part.Leave, Prop.A, 1.0, 0.0, 0);
    this.fadeOrStep(Part.LeaveHeader, ms(Tok.motion_leave), forms.leaveFade);
    this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    this.grounds(e);
    this.tileIn(e);
    let we = maxOf(ms(Tok.motion_t3mLabelDelay) + ms(Tok.motion_t3mLabel),
      ms(Tok.motion_t3mBaseDelay) + ms(Tok.motion_t3mBase));
    if (e.word) {
      this.wordEnd_ = this.wordLegs(WordLeg.Grow, e);
      we = this.wordEnd_;
    }
    this.step(Part.Header, Prop.A, 0.0, 1.0, we);
    this.tie(Part.Header);
    const fd = ms(Tok.motion_t3mFadeDelay);
    if (forms.t3mFade) {
      this.ramp(Part.Content, Prop.A, 0.0, 1.0, fd, ms(Tok.motion_t3mFade), Curves.linear);
    } else {
      this.step(Part.Content, Prop.A, 0.0, 1.0, fd);
    }
    this.set(Part.Content, Prop.S, 1.0);
  }

  private t2(k: MoveKind, e: MoveEnds, forms: MoveForms): void {
    const word = k === MoveKind.T2 && e.word;
    this.swap = ms(word ? Tok.motion_t2Swap : Tok.motion_swap);
    this.step(Part.Home, Prop.A, 1.0, 0.0, 0);
    this.ramp(Part.Peek, Prop.A, e.peek0, 0.0, 0, ms(Tok.motion_t2Peek), Curves.linear);
    if (!word) {
      this.pageIn(e, forms);
      return;
    }
    this.wordEnd_ = this.wordLegs(WordLeg.HomeOpen, e);
    this.step(Part.Header, Prop.A, 0.0, 1.0, this.wordEnd_);
    this.tie(Part.Header);
    this.tie(Part.Face);
    if (e.pivots && forms.chromeSlide) {
      this.keysK(Part.Pivots, Prop.S, Moves.kT2PivS);
      this.keysK(Part.Pivots, Prop.X, scaled(Moves.kT2PivX, e.pxU));
      this.stepKeys(Part.Pivots, Prop.A, Moves.kT2PivA);
      this.set(Part.Pivots, Prop.PX, f(f(Tok.motion_t2PivotX) * f(e.pxU)));
      this.set(Part.Pivots, Prop.PY, f(f(forms.t2PivotY) * f(e.pxU)));
    } else if (e.pivots) {
      const a = Moves.kT2PivA;
      this.step(Part.Pivots, Prop.A, 0.0, 1.0, a.t[a.t.length - 1]);
    }
    if (e.rows) {
      this.rowsIn(e, forms);
      return;
    }
    this.ramp(Part.Ground, Prop.A, 0.0, 1.0, ms(Tok.motion_t2GroundDelay), ms(Tok.motion_t2Ground), Curves.linear);
    const cd = ms(Tok.motion_t2ContentDelay);
    const cl = ms(Tok.motion_t2Content);
    if (forms.content === ContentForm.Rest) {
      this.step(Part.Content, Prop.A, 0.0, 1.0, cd + cl);
    } else {
      this.ramp(Part.Content, Prop.S, Tok.motion_contentScale, 1.0, cd, cl, Curves.easeOut);
      const ad = ms(Tok.motion_t2FadeDelay);
      if (forms.content === ContentForm.Step) {
        this.step(Part.Content, Prop.A, 0.0, 1.0, ad);
      } else {
        this.ramp(Part.Content, Prop.A, 0.0, 1.0, ad, ms(Tok.motion_t2Fade), Curves.linear);
      }
    }
  }

  private t2w(e: MoveEnds): void {
    this.swap = SLIDE_OUT;
    const c = Curves.expOut6;
    this.ramp(Part.Home, Prop.A, 1.0, 0.0, 0, SLIDE_OUT, c);
    this.ramp(Part.Home, Prop.X, 0.0, f(-e.slideX), 0, SLIDE_OUT, c);
    this.set(Part.Peek, Prop.A, e.peek0);
    for (const p of [Part.Content, Part.Header, Part.Pivots, Part.Ground]) {
      this.ramp(p, Prop.A, 0.0, 1.0, SLIDE_OUT, SLIDE_IN, c);
    }
    this.ramp(Part.Content, Prop.X, e.slideX, 0.0, SLIDE_OUT, SLIDE_IN, c);
  }

  private t4h(k: MoveKind, e: MoveEnds, forms: MoveForms): void {
    if (k === MoveKind.T4n && e.turn) {
      this.turnLegs(e);
      return;
    }
    const word = k === MoveKind.T4h && e.word;
    const pl = ms(Tok.motion_t4hPivot);
    const cl = ms(Tok.motion_t4hContent);
    this.swap = word ? ms(Tok.motion_t4hSwap) : cl;
    this.leavePage(e, forms, cl, !word);
    this.rowsOut(e, true);
    if (forms.leaveFade && forms.chromeSlide) {
      this.ramp(Part.LeavePivots, Prop.X, 0.0, e.pivotX, 0, pl, Curves.easeIn);
      this.ramp(Part.LeavePivots, Prop.Y, 0.0, e.pivotY, 0, pl, Curves.easeIn);
      this.ramp(Part.LeavePivots, Prop.A, 1.0, 0.0, 0, pl, Curves.easeIn);
    } else if (forms.leaveFade) {
      this.ramp(Part.LeavePivots, Prop.A, 1.0, 0.0, 0, pl, Curves.easeIn);
    } else {
      this.step(Part.LeavePivots, Prop.A, 1.0, 0.0, 0);
    }
    const hd = this.swap;
    const hl = word ? ms(Tok.motion_t4hItems) : Moves.kT4nItems;
    // 回菜单的主菜单项用 easeOut 渐显，和缩小的标题字同拍收住，不再 33ms 硬弹出。
    this.ramp(Part.Home, Prop.A, 0.0, 1.0, hd, hl, word ? Curves.easeOut : Curves.linear);
    this.ramp(Part.Peek, Prop.A, 0.0, e.peek1, ms(Tok.motion_t4hPeekDelay), ms(Tok.motion_t4hPeek), Curves.linear);
    if (word) {
      this.wordEnd_ = this.wordLegs(WordLeg.HomeBack, e);
      this.step(Part.Look, Prop.A, 0.0, e.look, hd);
      this.append(new MoveLeg(Part.Look, Prop.A, e.look, 1.0, hd, hl));
      this.tie(Part.Look);
      this.tie(Part.Face);
      this.ramp(Part.Sub, Prop.A, 0.0, e.sub, ms(Tok.motion_t4hSubDelay), ms(Tok.motion_t4hSub), Curves.easeOut);
    } else {
      this.ramp(Part.Sub, Prop.A, 0.0, e.sub, hd, hl, Curves.linear);
    }
  }

  private npGroup(ink: number, e: MoveEnds, forms: MoveForms): void {
    const fade = ms(Tok.motion_t7Fade);
    const b = ink - ms(Tok.motion_t7PaneInk);
    const pl = forms.plane;
    const hold = (q: Prop, v: number, from: number, held: number, endV: number, land: number, c: Curve): void => {
      this.add(new MoveLeg(Part.NpIn, q, v, v, b + from, ms(held) - from));
      this.append(new MoveLeg(Part.NpIn, q, v, endV, b + ms(held), ms(land) - ms(held), c));
    };
    hold(Prop.R, pl.angle, ms(Tok.motion_t7PaneInk), pl.angleHold, 0.0, pl.angleLand, Curves.cubicOut);
    hold(Prop.X, f(f(pl.slideX) * f(e.pxU)), 0, pl.slideHold, 0.0, pl.slideLand, Curves.expOut6);
    hold(Prop.PX, f(f(pl.hingeFrom) * f(e.pxU)), 0, pl.hingeHold, f(f(pl.hingeTo) * f(e.pxU)), pl.hingeLand, Curves.easeIn);
    const lead = Curves.easeOut.at(f(f(Moves.kT7InkLead) / f(fade)));
    const first = (p: Part): void => {
      this.step(p, Prop.A, 0.0, lead, ink);
      this.append(new MoveLeg(p, Prop.A, lead, 1.0, ink, fade - Moves.kT7InkLead, Curves.easeOut));
    };
    first(Part.NpIn);
    const ramps: Ramp[] = [
      new Ramp(Part.NpArtist, Tok.motion_t7PartArtist, Tok.motion_t7LandArtist),
      new Ramp(Part.NpAlbum, Tok.motion_t7PartAlbum, Tok.motion_t7LandAlbum),
      new Ramp(Part.NpTitle, Tok.motion_t7PartTitle, Tok.motion_t7LandTitle),
      new Ramp(Part.NpRings, Tok.motion_t7PartRings, Tok.motion_t7LandRings),
      new Ramp(Part.NpTimeR, Tok.motion_t7PartTimeR, Tok.motion_t7LandTimeR),
      new Ramp(Part.NpBar, Tok.motion_t7PartTimeR, Tok.motion_t7LandTimeR),
      new Ramp(Part.NpTimeL, Tok.motion_t7PartTimeL, Tok.motion_t7LandTimeL),
      new Ramp(Part.NpShuffle, Tok.motion_t7PartShuffle, Tok.motion_t7LandShuffle),
      new Ramp(Part.NpNext, Tok.motion_t7PartNext, Tok.motion_t7LandNext),
    ];
    for (const r of ramps) {
      this.ramp(r.part, Prop.A, 0.0, 1.0, ink + ms(r.start), ms(r.land) - ms(r.start), Curves.easeOut);
    }
    this.step(Part.NpStatus, Prop.A, 0.0, 1.0, ink + ms(Tok.motion_t7Status));
    this.keysK(Part.NpRing, Prop.X, scaled(Moves.kT7RingX, e.pxU), Curves.linear, ink);
    this.keysK(Part.NpRing, Prop.Y, scaled(Moves.kT7RingY, e.pxU), Curves.linear, ink);
    this.keysK(Part.NpRing, Prop.S, Moves.kT7RingS, Curves.linear, ink);
    this.keysK(Part.NpRing, Prop.R, Moves.kT7RingR, Curves.linear, ink);
    first(Part.NpRing);
    this.step(Part.NpPhoto, Prop.A, 0.0, 1.0, ink + ms(Tok.motion_t7Rest));
  }

  private t8Legs(e: MoveEnds): void {
    const out = ms(Tok.motion_t8OutEnd);
    const inAt = out + ms(Tok.motion_npDark);
    this.ramp(Part.NpOut, Prop.R, 0.0, Tok.motion_t8OutAngle, ms(Tok.motion_t8OutDelay), ms(Tok.motion_t8Out), Curves.powIn15);
    this.ramp(Part.NpOut, Prop.A, 1.0, Moves.kT8OutFaintA, Moves.kT8OutFaint, Moves.kT8OutFaintEnd - Moves.kT8OutFaint, Curves.linear);
    this.append(new MoveLeg(Part.NpOut, Prop.A, Moves.kT8OutFaintA, 0.0, out, 0));
    this.step(Part.NpStatus, Prop.A, 0.0, 0.0, 0);
    this.keysK(Part.NpRing, Prop.X, scaled(Moves.kT8RingX, e.pxU));
    this.keysK(Part.NpRing, Prop.Y, scaled(Moves.kT8RingY, e.pxU));
    this.keysK(Part.NpRing, Prop.S, Moves.kT8RingS);
    this.keysK(Part.NpRing, Prop.R, Moves.kT8RingR);
    this.step(Part.NpRing, Prop.A, 1.0, 0.0, Moves.kT8RingGone);
    if (e.npCut) {
      for (const p of npUnderGroup.toArray()) {
        this.step(p, Prop.A, 0.0, 1.0, inAt);
      }
      this.step(Part.Sub, Prop.A, 0.0, 1.0, inAt);
      this.step(Part.NpPeek, Prop.A, 0.0, 1.0, inAt);
      return;
    }
    if (e.npForm === NpForm.Front) {
      this.keysK(Part.NpUnder, Prop.X, scaled(Moves.kT8PaneX, e.pxU), Curves.linear, inAt);
      this.keysK(Part.NpUnder, Prop.R, Moves.kT8PaneR, Curves.linear, inAt);
      this.ramp(Part.NpUnder, Prop.A, 0.0, 1.0, inAt, ms(Tok.motion_t8InFade), Curves.linear);
      this.keysK(Part.NpPeek, Prop.X, scaled(Moves.kT8PeekX, e.pxU), Curves.linear, inAt);
      this.keysK(Part.NpPeek, Prop.Y, scaled(Moves.kT8PeekY, e.pxU), Curves.linear, inAt);
      this.keysK(Part.NpPeek, Prop.R, Moves.kT8PeekR, Curves.linear, inAt);
      this.keysK(Part.NpPeek, Prop.A, Moves.kT8PeekA, Curves.linear, inAt);
      return;
    }
    if (e.npHome) {
      this.ramp(Part.NpUnder, Prop.R, Moves.kT8HomeR, 0.0, inAt, Moves.kT8HomeTurn, Curves.easeOut);
      this.ramp(Part.NpUnder, Prop.X, f(f(Moves.kT8HomeX) * f(e.pxU)), 0.0, inAt, Moves.kT8HomeSlide, Curves.linear);
      this.set(Part.NpUnder, Prop.PX, f(f(Moves.kT8HomeHinge) * f(e.pxU)));
      this.ramp(Part.NpUnder, Prop.A, 0.0, 1.0, inAt, Moves.kT8HomeFade, Curves.linear);
      this.ramp(Part.Sub, Prop.A, 0.0, 1.0, inAt + Moves.kT8SubDelay, Moves.kT8Sub, Curves.linear);
      this.keysK(Part.NpPeek, Prop.X, scaled(Moves.kT8HomePeekX, e.pxU), Curves.linear, inAt);
      this.keysK(Part.NpPeek, Prop.R, Moves.kT8HomePeekR, Curves.linear, inAt);
      this.step(Part.NpPeek, Prop.A, 0.0, 1.0, inAt + Moves.kT8HomePeekIn);
      return;
    }
    if (e.npArtist) {
      this.keysK(Part.NpUnder, Prop.R, Moves.kT8ArtistR, Curves.linear, inAt);
      this.keysK(Part.NpUnder, Prop.X, scaled(Moves.kT8ArtistX, e.pxU), Curves.linear, inAt);
    } else {
      this.keysK(Part.NpUnder, Prop.R, Moves.kT8Turn, Curves.linear, inAt);
    }
    this.stepKeys(Part.NpUnder, Prop.A, Moves.kT8Head, inAt);
    this.stepKeys(Part.NpUHeader, Prop.A, Moves.kT8Header, inAt);
    this.stepKeys(Part.NpURow0, Prop.A, Moves.kT8Row0, inAt);
    this.stepKeys(Part.NpURow1, Prop.A, Moves.kT8Row1, inAt);
    this.stepKeys(Part.NpURow2, Prop.A, Moves.kT8Row2, inAt);
    this.stepKeys(Part.NpURow3, Prop.A, Moves.kT8Row3, inAt);
    this.stepKeys(Part.NpURows, Prop.A, Moves.kT8Rows, inAt);
    this.stepKeys(Part.NpUArtist, Prop.A, Moves.kT8Artist, inAt);
    if (!e.npArtist) {
      return;
    }
    const a = Moves.kT8ArtistA;
    this.step(Part.NpUnder, Prop.A, 0.0, a.v[0], inAt + a.t[0]);
    this.append(new MoveLeg(Part.NpUnder, Prop.A, a.v[0], a.v[1], inAt + a.t[0], a.t[1] - a.t[0], Curves.easeOut));
    this.step(Part.NpURows, Prop.A, 0.0, 1.0, inAt + Moves.kT8ArtistRest);
  }

  private turnLegs(e: MoveEnds): void {
    const inAt = Moves.kT4nOut + ms(Tok.motion_npDark);
    this.swap = Moves.kT4nOut;
    this.ramp(Part.Leave, Prop.R, 0.0, Tok.motion_t8OutAngle, ms(Tok.motion_t8OutDelay), ms(Tok.motion_t8Out), Curves.powIn15);
    this.step(Part.Leave, Prop.A, 1.0, 0.0, Moves.kT4nOut);
    this.step(Part.LeaveGround, Prop.A, 1.0, 0.0, 0);
    this.ramp(Part.HomeTurn, Prop.R, Moves.kT4nInR, 0.0, inAt, Moves.kT4nIn, Curves.cubicOut);
    this.ramp(Part.HomeTurn, Prop.X, f(f(Moves.kT4nInX) * f(e.homeU)), 0.0, inAt, Moves.kT4nInSlide, Curves.linear);
    this.set(Part.HomeTurn, Prop.PX, f(f(Moves.kT4nInHinge) * f(e.homeU)));
    this.step(Part.HomeTurn, Prop.A, 0.0, 1.0, inAt);
    this.ramp(Part.Sub, Prop.A, 0.0, 1.0, inAt + Moves.kT4nSubDelay, Moves.kT4nSub, Curves.linear);
    this.step(Part.Peek, Prop.A, 0.0, e.peek1, inAt);
    this.ramp(Part.Peek, Prop.X, f(f(Moves.kT4nPeekX) * f(e.homeU)), 0.0, inAt, Moves.kT4nPeek, Curves.easeOut);
  }

  private albumLeave(e: MoveEnds): void {
    const inMs = ms(Tok.motion_t7AlbSlideIn);
    const end = ms(Tok.motion_t7AlbSlide);
    const fade = ms(Tok.motion_t7AlbFade);
    const x0 = f(f(-Tok.motion_t7AlbSlideInX) * f(e.pxU));
    const x1 = f(f(-Tok.motion_t7AlbSlideX) * f(e.pxU));
    const bands: Ramp[] = [
      new Ramp(Part.NpLArtist, 0.0, Tok.motion_t7AlbEnd),
      new Ramp(Part.NpLRow1, 0.0, Tok.motion_t7AlbRow1Gone),
      new Ramp(Part.NpLRows, 0.0, Tok.motion_t7AlbRowsGone),
    ];
    for (const band of bands) {
      const p = band.part;
      this.ramp(p, Prop.X, 0.0, x0, 0, inMs, Curves.easeIn);
      this.append(new MoveLeg(p, Prop.X, x0, x1, inMs, end - inMs));
      this.ramp(p, Prop.A, 1.0, Tok.motion_t7AlbFadeA, 0, fade, Curves.linear);
      this.append(new MoveLeg(p, Prop.A, Tok.motion_t7AlbFadeA, 0.0, fade, ms(band.land) - fade));
    }
  }

  private detailLeave(e: MoveEnds): void {
    const dim = ms(Tok.motion_t7DetailDim);
    const half = Math.floor((dim + 1) / SPLIT);
    const stepX = f(f(-Tok.motion_t7DetailStep) * f(e.pxU));
    const dims: Ramp[] = [
      new Ramp(Part.NpLPivot, 0.0, Tok.motion_t7Detail17Pivot),
      new Ramp(Part.NpLName, 0.0, Tok.motion_t7Detail17Name),
      new Ramp(Part.NpLRing0, 0.0, Tok.motion_t7Detail17Ring0),
      new Ramp(Part.NpLRing1, 0.0, Tok.motion_t7Detail17Ring1),
      new Ramp(Part.NpLRing2, 0.0, Tok.motion_t7Detail17Ring2),
      new Ramp(Part.NpLLabel, 0.0, Tok.motion_t7Detail17Label),
    ];
    for (const d of dims) {
      this.ramp(d.part, Prop.A, 1.0, d.land, 0, half, Curves.linear);
      this.append(new MoveLeg(d.part, Prop.A, d.land, 0.0, half, dim - half));
    }
    this.step(Part.NpLPress, Prop.A, 1.0, 0.0, dim);
    this.step(Part.NpLPivot, Prop.X, 0.0, stepX, 0);
    this.step(Part.NpLName, Prop.X, 0.0, stepX, 0);
    const head = Moves.kT7DetailHeadA;
    this.keysK(Part.NpLHead, Prop.A, head);
    const last = head.t[head.t.length - 1];
    const v = f(f(f(Tok.motion_t7DetailHeadV) * f(e.pxU)) / f(MS_PER_S));
    this.ramp(Part.NpLHead, Prop.X, stepX, f(f(stepX) - f(f(v) * f(last))), 0, last, Curves.linear);
    this.ramp(Part.NpLHead, Prop.Y, 0.0, f(f(-v) * f(last - half)), half, last - half, Curves.linear);
  }

  private npLegs(k: MoveKind, e: MoveEnds, forms: MoveForms): void {
    if (k === MoveKind.T8) {
      this.t8Legs(e);
      return;
    }
    if (e.npLeave === NpLeave.Album) {
      this.albumLeave(e);
    } else if (e.npLeave === NpLeave.Detail) {
      this.detailLeave(e);
    }
    this.keysK(Part.NpLeave, Prop.R, Moves.kT7PaneR);
    this.keysK(Part.NpLeave, Prop.X, scaled(Moves.kT7PaneX, e.pxU));
    this.keysK(Part.NpLeave, Prop.PX, scaled(Moves.kT7PanePX, e.pxU));
    this.ramp(Part.NpLeave, Prop.A, 1.0, 0.0, Moves.kT7PaneFade, Moves.kT7PaneGone - Moves.kT7PaneFade, Curves.easeIn);
    this.append(new MoveLeg(Part.NpLeave, Prop.A, 0.0, 0.0, ms(Tok.motion_t7PaneEnd), 0));
    if (e.npForm === NpForm.Front) {
      this.keysK(Part.NpPeek, Prop.X, scaled(Moves.kT7PeekX, e.pxU));
      this.keysK(Part.NpPeek, Prop.Y, scaled(Moves.kT7PeekY, e.pxU));
      this.keysK(Part.NpPeek, Prop.R, Moves.kT7PeekR);
      this.keysK(Part.NpPeek, Prop.A, Moves.kT7PeekA);
    }
    const ink = npInk(e.npLeave);
    if (e.npCut) {
      for (const p of npInGroup.toArray()) {
        this.step(p, Prop.A, 0.0, 1.0, ink);
      }
      return;
    }
    this.npGroup(ink, e, forms);
  }

  start(k: MoveKind, t0: number, e: MoveEnds, forms: MoveForms): void {
    this.kind_ = k;
    this.t0_ = t0;
    this.live_ = true;
    this.reversed_ = false;
    this.morph = forms.wordMorph;
    this.list = [];
    this.offs = [];
    this.legIndex = null;
    this.offIndex = null;
    for (const row of this.base) {
      for (let q = 0; q < row.length; q++) {
        row[q] = q === Prop.S ? 1.0 : 0.0;
      }
    }
    this.swap = 0;
    this.end = 0;
    this.wordEnd_ = 0;
    this.endAtMs = e.endAt;
    this.held = new PartSet();
    this.tied = new PartSet();
    this.cut_ = false;
    if (k === MoveKind.T3 || k === MoveKind.T4 || k === MoveKind.T4m) {
      this.pushPop(k, e, forms);
    } else if (k === MoveKind.T3c) {
      this.colLegs(e, forms);
    } else if (k === MoveKind.T3a) {
      this.artLegs(e, forms);
    } else if (k === MoveKind.T4a) {
      this.artBackLegs(e, forms);
    } else if (k === MoveKind.T3z) {
      this.pageZoom(e);
    } else if (k === MoveKind.T4z) {
      this.pageFade(e);
    } else if (k === MoveKind.T3m) {
      this.t3m(e, forms);
    } else if (k === MoveKind.T2 || k === MoveKind.T2n) {
      this.t2(k, e, forms);
    } else if (k === MoveKind.T2w) {
      this.t2w(e);
    } else if (k === MoveKind.T4h || k === MoveKind.T4n) {
      this.t4h(k, e, forms);
    } else if (k === MoveKind.T7 || k === MoveKind.T8) {
      this.npLegs(k, e, forms);
    }
    if (k !== MoveKind.T3m && k !== MoveKind.T3a && this.list.some((l: MoveLeg): boolean =>
      l.part === Part.Content && l.prop === Prop.A)) {
      this.hold(Part.Content);
    }
    this.finish();
  }

  reverse(now: number): void {
    const e = Math.max(now - this.t0_, 0);
    let out = 0;
    const back: MoveLeg[] = [];
    for (const l of this.list) {
      const first = this.leg(l.part, l.prop);
      if (first !== l) {
        continue;
      }
      const z = this.last(l.part, l.prop) !== null ? this.last(l.part, l.prop) as MoveLeg : l;
      const ran = z.end - first.delay;
      const v = this.value(l.part, l.prop, e);
      const r = ran <= 0
        ? new MoveLeg(l.part, l.prop, v, first.from, e >= first.delay ? e - first.delay : 0, 0)
        : new MoveLeg(l.part, l.prop, v, first.from, 0, coerceIn(e - first.delay, 0, ran));
      out = maxOf(out, r.end);
      back.push(r);
    }
    this.list = back;
    this.offs = [];
    this.legIndex = null;
    this.offIndex = null;
    this.t0_ = now;
    this.swap = 0;
    this.end = out;
    this.endAtMs = 0;
    this.held = new PartSet();
    this.tied = new PartSet();
    this.reversed_ = true;
  }

  shift(p: Part, by: number, from: number = -9007199254740991): void {
    if (by <= 0) {
      return;
    }
    for (const l of this.list) {
      if (l.part === p && (this.isHeld(p) || this.t0_ + l.delay >= from)) {
        l.delay += by;
      }
    }
    this.finish();
  }

  release(p: Part, at: number): number {
    return this.releaseGroup(new PartSet([p]), at);
  }

  releaseGroup(group: PartSet, at: number): number {
    const rel = this.held.intersect(group);
    if (rel.none()) {
      return 0;
    }
    this.held.removeAll(rel);
    const tail = Moves.kTail;
    const shown = at - this.t0_;
    const r = Math.max(shown - tail, 0);
    let first = Number.MAX_SAFE_INTEGER;
    let firstA = Number.MAX_SAFE_INTEGER;
    for (const l of this.list) {
      if (!rel.has(l.part) || l.pin !== 0) {
        continue;
      }
      first = Math.min(first, l.delay);
      if (l.prop === Prop.A) {
        firstA = Math.min(firstA, l.delay);
      }
    }
    if (this.cut_ && firstA !== Number.MAX_SAFE_INTEGER) {
      first = firstA;
    }
    const d = first === Number.MAX_SAFE_INTEGER ? 0 : Math.max(0, r - first);
    for (const l of this.list) {
      if (!rel.has(l.part)) {
        continue;
      }
      if (l.pin !== 0) {
        const endAt = l.end;
        const s = Math.max(l.delay, r);
        l.delay = s;
        l.dur = Math.max(endAt - s, l.pin);
      } else {
        l.delay += d;
      }
    }
    if (rel.has(Part.Content) && !this.cut_) {
      for (let q = 0; q < PROP_COUNT; q++) {
        const z = this.last(Part.Leave, q as Prop);
        if (z === null) {
          continue;
        }
        if (z.end >= shown + tail) {
          continue;
        }
        if (z.dur <= 0) {
          z.delay = shown + tail;
        } else {
          z.dur = shown + tail - z.delay;
        }
      }
    }
    this.finish();
    return d;
  }

  releaseWords(at: number): number {
    let any = false;
    for (const p of [Part.Word, Part.LeaveWord]) {
      if (this.isHeld(p)) {
        any = true;
      }
    }
    if (!any) {
      return 0;
    }
    this.held.removeAll(wordGroup);
    const r = Math.max(at - this.t0_, 0);
    let first: number | null = null;
    for (const l of this.list) {
      if (wordGroup.has(l.part) && (first === null || l.delay < first)) {
        first = l.delay;
      }
    }
    const d = first === null ? 0 : Math.max(0, r - first);
    for (const l of this.list) {
      if (wordGroup.has(l.part) || this.tied.has(l.part)) {
        l.delay += d;
      }
    }
    this.wordEnd_ += d;
    this.finish();
    return d;
  }

  npPop(delay: number): void {
    for (const l of this.list) {
      if (arriveGroup.has(l.part) && l.delay < delay) {
        const endAt = l.end;
        l.delay = delay;
        l.dur = Math.max(0, endAt - delay);
      }
    }
    this.finish();
  }

  npRelease(at: number): number {
    let any = false;
    for (const p of npInGroup.toArray()) {
      if (this.isHeld(p)) {
        any = true;
      }
    }
    if (!any) {
      return 0;
    }
    this.held.removeAll(npInGroup);
    let first: number | null = null;
    for (const l of this.list) {
      if (npInGroup.has(l.part) && l.prop === Prop.A && (first === null || l.delay < first)) {
        first = l.delay;
      }
    }
    if (first === null) {
      return 0;
    }
    const d = Math.max(0, at - this.t0_ - Moves.kTail - first);
    this.npShift(d);
    return d;
  }

  npShift(by: number): void {
    if (by <= 0) {
      return;
    }
    for (const l of this.list) {
      if (npInGroup.has(l.part)) {
        l.delay += by;
      }
    }
    if (this.endAtMs > 0) {
      this.endAtMs += by;
    }
    this.finish();
  }

  /** PageMove.popAnchor: where a T4 pop zooms toward. */
  static popAnchor(k: MoveKind, top: number, h: number, stdPpu: number): number {
    return k === MoveKind.T4 ? top : h - px(Tok.motion_t4hRowsYa, stdPpu);
  }
}
