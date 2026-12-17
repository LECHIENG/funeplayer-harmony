// Ported 1:1 from kit/kit/.../stack/MovePaint.kt (GPL-3.0-or-later), lines 331-866:
// the transition sides, the morph/leave/fade records, the MoveCtx the painter
// drives, and the camera/carry geometry helpers that decide where each page
// sits mid-move.
//
// Conventions (same split as MoveTypes.ets):
//   * `rec: DrawRecord?` and `name: String` are gone; the recorder fed nothing
//     that this side reads back.
//   * `DrawScope` receivers become an explicit `canvas: drawing.Canvas` argument.
//   * android.graphics.Matrix is replaced by proj/Proj.ets' `M3`; the compose()
//     step the Compose original did is dropped.
//   * Float boundaries are narrowed with Math.fround where the arithmetic is
//     precision sensitive; roundToInt is Math.round.
//
// Gaps inherited from the MoveTypes.ets split (not redeclared in MoveTypes):
//   * `formOf(kind, f)` was in MovePaint.kt 311-315 but is not exported from
//     MoveTypes.ets; it lives in this file.
//   * SLIDE_X / SLIDE_W are declared here; TAIL_STEP / REACH_STEP / REACH_PAD /
//     PANE_TILES are declared alongside MovePaint.ets, where the timers that
//     read them live.

import {
  Bands, bandsOrRest, EdgePart, foldWord, HomePaint, NpBands, PagePaint, Place, WordSide, rowTop,
} from './MoveTypes';
import {
  ContentForm, MoveEnds, MoveForms, MorphKind, MoveKind, NpForm, NpLeave, PageMove, Part, Prop,
} from '../motion/PageMove';
import { PageKind, Turn } from './PageStack';
import { M3, camTurn, facing, inverse, t6, turn } from '../proj/Proj';
import { Metrics, Roles, Scale, px, rolePx } from '../Fonts';
import { Edges } from '../Edges';
import { Chrome } from '../Chrome';
import { Tok } from '../../gen/Tok';
import { Moves } from '../../gen/Moves';
import { Word } from '../text/Words';

function f(v: number): number {
  return Math.fround(v);
}

/** Number of leaving bands the NP page may split into before the split is dropped. */
export const NP_LEAVE_BANDS: number = 9;

/** Shared divisor for a two-point average. */
export const MID: number = 2;

// ---- recorder-part labels (Kotlin MovePaint.kt 517-531); kept for parity. ----
export const NP_OUT: string = 'np.out';
export const NP_PEEK: string = 'np.peek';
export const NP_PANE: string = 'np.pane';
export const NP_PANE_REACH: string = 'np.pane.reach';
export const NP_PEEK_CUT: string = 'np.peek.cut';
export const NP_LEAVE_REACH: string = 'np.leave.reach';
export const NP_HOME: string = 'np.home';
export const NP_SUB: string = 'np.sub';
export const NP_UNDER: string = 'np.under.';
export const NP_LEAVE: string = 'np.leave';
export const NP_LBAND: string = 'np.lband.';
export const NP_PART: string = 'np.part.';
export const NP_RING: string = 'np.ring';
export const TURN_LEAVE: string = 'turn.leave';
export const TURN_HOME: string = 'turn.home';

/** Tok.motion_npIn == NP_TURN selects the turning (rather than cut) NP entry. */
const NP_TURN: string = 'turn';

/** The home side of a move: its paint, the scale, and the home offset. */
export class HomeSide {
  readonly scale: Scale;
  readonly paint: HomePaint;
  readonly off: number;

  constructor(scale: Scale, paint: HomePaint, off: number) {
    this.scale = scale;
    this.paint = paint;
    this.off = off;
  }
}

/** A page side of a move: its paint and scale. */
export class PageSide {
  readonly scale: Scale;
  readonly paint: PagePaint;

  constructor(scale: Scale, paint: PagePaint) {
    this.scale = scale;
    this.paint = paint;
  }
}

/** A header/row word flying between two sides during a morph. */
export class Morph {
  readonly a: WordSide;
  readonly b: WordSide;
  readonly push: boolean;

  constructor(a: WordSide, b: WordSide, push: boolean) {
    this.a = a;
    this.b = b;
    this.push = push;
  }

  get word(): WordSide {
    return this.push ? this.b : this.a;
  }

  get other(): WordSide {
    return this.push ? this.a : this.b;
  }
}

/** A leaving header word: the word, its pen x, its baseline, and its alpha. */
export class LeaveWord {
  readonly word: Word;
  readonly pen: number;
  readonly base: number;
  readonly alpha: number;

  constructor(word: Word, pen: number, base: number, alpha: number) {
    this.word = word;
    this.pen = pen;
    this.base = base;
    this.alpha = alpha;
  }
}

/** A word that fades out after a cancelled morph. */
export class Fade {
  readonly word: Word;
  readonly s: number;
  readonly x: number;
  readonly y: number;
  readonly a: number;

  constructor(word: Word, s: number, x: number, y: number, a: number) {
    this.word = word;
    this.s = s;
    this.x = x;
    this.y = y;
    this.a = a;
  }
}

/** Camera eye for a NP page: depth, hinge and eye distance in pixels. */
export class NpEye {
  readonly d: number;
  readonly hinge: number;
  readonly eye: number;

  constructor(d: number, hinge: number, eye: number) {
    this.d = d;
    this.hinge = hinge;
    this.eye = eye;
  }
}

/** The leaving/out camera for a T4n turn, plus the home camera eye. */
export class TurnEye {
  readonly out: NpEye;
  readonly inD: number;
  readonly inEye: number;
  readonly cx: number;

  constructor(out: NpEye, inD: number, inEye: number, cx: number) {
    this.out = out;
    this.inD = inD;
    this.inEye = inEye;
    this.cx = cx;
  }
}

/**
 * MoveCtx: everything the transition painter needs for one turn, gathered from
 * the two sides and the MoveEnds the legs landed on.
 */
export class MoveCtx {
  readonly ends: MoveEnds;
  readonly kind: MoveKind;
  readonly home: HomeSide | null;
  readonly from: PageSide | null;
  readonly to: PageSide | null;
  readonly rows: boolean;
  readonly ya: number;
  readonly word: Word | null;
  readonly wordLook: number;
  readonly item: number;
  readonly zoom: Word | null;
  readonly zoomPen: number;
  readonly zoomBase: number;
  readonly zoomAlpha: number;
  readonly morph: Morph | null;
  readonly morphLook: number;
  readonly leaveBands: Bands | null;
  readonly leaveWord: LeaveWord | null;
  readonly fades: Fade[];
  readonly fadeAt: number;
  readonly xa: number;
  readonly cut: number | null;
  readonly leaveAt: Place | null;
  readonly leaveCut: number | null;
  readonly leaveAnchor: number;
  readonly thumbAt: number;
  readonly leaveThumb: number;
  readonly arriveThumb: number;
  readonly leaveDx: number;
  readonly face: Word | null;
  readonly album: number;
  readonly tileSide: PageSide | null;
  readonly barX: number;
  readonly leaveBarX: number;
  readonly pivotRow: Edges | null;
  readonly hides: PageSide[];
  readonly turnEye: TurnEye | null;
  readonly rowHide: PageSide | null;
  readonly hideRow: number;
  readonly rowBottom: number;
  readonly npBands: EdgePart[];

  tail: number = -1;
  leaveTail: number = -1;
  pivotReach: number = -1;

  constructor(
    ends: MoveEnds,
    kind: MoveKind,
    home: HomeSide | null = null,
    from: PageSide | null = null,
    to: PageSide | null = null,
    rows: boolean = false,
    ya: number = 0,
    word: Word | null = null,
    wordLook: number = 0,
    item: number = -1,
    zoom: Word | null = null,
    zoomPen: number = 0,
    zoomBase: number = 0,
    zoomAlpha: number = 0,
    morph: Morph | null = null,
    morphLook: number = 0,
    leaveBands: Bands | null = null,
    leaveWord: LeaveWord | null = null,
    fades: Fade[] = [],
    fadeAt: number = 0,
    xa: number = 0,
    cut: number | null = null,
    leaveAt: Place | null = null,
    leaveCut: number | null = null,
    leaveAnchor: number = 0,
    thumbAt: number = 0,
    leaveThumb: number = 0,
    arriveThumb: number = 0,
    leaveDx: number = 0,
    face: Word | null = null,
    album: number = -1,
    tileSide: PageSide | null = null,
    barX: number = Number.MAX_VALUE,
    leaveBarX: number = Number.MAX_VALUE,
    pivotRow: Edges | null = null,
    hides: PageSide[] = [],
    turnEye: TurnEye | null = null,
    rowHide: PageSide | null = null,
    hideRow: number = -1,
    rowBottom: number = -1,
    npBands: EdgePart[] = [],
  ) {
    this.ends = ends;
    this.kind = kind;
    this.home = home;
    this.from = from;
    this.to = to;
    this.rows = rows;
    this.ya = ya;
    this.word = word;
    this.wordLook = wordLook;
    this.item = item;
    this.zoom = zoom;
    this.zoomPen = zoomPen;
    this.zoomBase = zoomBase;
    this.zoomAlpha = zoomAlpha;
    this.morph = morph;
    this.morphLook = morphLook;
    this.leaveBands = leaveBands;
    this.leaveWord = leaveWord;
    this.fades = fades;
    this.fadeAt = fadeAt;
    this.xa = xa;
    this.cut = cut;
    this.leaveAt = leaveAt;
    this.leaveCut = leaveCut;
    this.leaveAnchor = leaveAnchor;
    this.thumbAt = thumbAt;
    this.leaveThumb = leaveThumb;
    this.arriveThumb = arriveThumb;
    this.leaveDx = leaveDx;
    this.face = face;
    this.album = album;
    this.tileSide = tileSide;
    this.barX = barX;
    this.leaveBarX = leaveBarX;
    this.pivotRow = pivotRow;
    this.hides = hides;
    this.turnEye = turnEye;
    this.rowHide = rowHide;
    this.hideRow = hideRow;
    this.rowBottom = rowBottom;
    this.npBands = npBands;
  }

  get scale(): Scale | null {
    return (this.to ?? this.from)?.scale ?? this.home?.scale ?? null;
  }

  get lift(): boolean {
    return this.rows;
  }

  /**
   * Carry the current ctx onto a retargeted turn: the already-landed parts keep
   * their geometry, parts still moving are re-read from the new legs.
   */
  carry(old: MoveCtx, v: PageMove, at: number): MoveCtx {
    const cur = (p: Part, q: Prop): number => v.at(p, q, at);
    const ca = cur(Part.Content, Prop.A);
    const oldTo: PagePaint | null = old.to === null ? null : old.to.paint;
    const cs = cur(Part.Content, Prop.S);
    const cx = Math.round(cur(Part.Content, Prop.X));
    const slid = old.kind === MoveKind.T2w && oldTo !== null && ca > 0;
    const on = old.rows && oldTo !== null && ca > 0;
    const bands: Bands | null = slid
      ? this.leaveBands
      : (!on || oldTo === null ? null : bandsOrRest(oldTo));

    const at0 = this.leaveAt;
    let held: Place | null;
    if (slid && at0 !== null) {
      held = new Place(1, cx, 0, at0.xa, at0.ya);
    } else if (on) {
      held = new Place(cs, cx, 0, old.xa, old.ya);
    } else {
      held = null;
    }

    const sc = this.scale;
    let anchor: number;
    if (held === null || slid) {
      anchor = this.leaveAnchor;
    } else if (oldTo !== null && sc !== null && bands !== null) {
      anchor = PageMove.popAnchor(this.kind, oldTo.top(), sc.heightPx, sc.stdPpu);
    } else {
      anchor = 0;
    }

    const zw = old.zoom;
    const zoomed = zw !== null && cur(Part.Zoom, Prop.A) > 0 && cur(Part.Header, Prop.A) <= 0;
    const leave: LeaveWord | null = (zoomed && this.morph === null && zw !== null)
      ? new LeaveWord(zw, old.zoomPen, old.zoomBase, old.zoomAlpha)
      : this.leaveWord;

    const om = old.morph;
    const wasMorph = om !== null && at < v.t0 + v.wordEnd;
    const nm = this.morph;
    const back = wasMorph && om !== null && nm !== null &&
      nm.word.text === om.word.text && nm.other.text === om.other.text;

    let fades: Fade[] = [];
    if (om !== null && wasMorph && !back) {
      fades = [new Fade(
        om.word.word,
        cur(Part.Word, Prop.S),
        cur(Part.Word, Prop.X),
        cur(Part.Word, Prop.Y),
        old.morphLook * cur(Part.Word, Prop.A),
      )];
    }

    const e = old.ends.copy();
    e.morphBack = back;

    const c = new MoveCtx(
      e, this.kind, this.home, this.from, this.to, this.rows, this.ya, this.word, this.wordLook,
      this.item, this.zoom, this.zoomPen, this.zoomBase, this.zoomAlpha, this.morph, this.morphLook,
      bands, leave, fades, at, this.xa, this.cut, held, held !== null ? old.cut : this.leaveCut,
      anchor, old.thumbAt, old.arriveThumb, old.leaveThumb, slid ? cx : 0,
      this.face, this.album, this.tileSide, this.barX,
      bands !== null ? old.barX : this.leaveBarX, this.pivotRow, this.hides,
      null, this.rowHide, this.hideRow, this.rowBottom, []);
    if (bands !== null) {
      c.leaveTail = Math.max(old.tail, 0);
    }
    return c;
  }

  /** The empty ctx a settled, non-moving page uses. */
  static None: MoveCtx = new MoveCtx(new MoveEnds(), MoveKind.None, null, null, null, false, 0,
    null, 0, -1, null, 0, 0, 0, null, 0);
}

/** Which content form the page kind wants, per MoveForms. */
function formOf(kind: PageKind, f: MoveForms): ContentForm {
  if (kind === PageKind.Grid) {
    return f.content;
  }
  if (kind === PageKind.Hub) {
    return f.hubRows;
  }
  return f.pageRows;
}

/** Header baseline for a scale: token baseline plus the home header drop. */
function headerBase(s: Scale): number {
  return px(Tok.page_headerBaseline, s.stdPpu) + s.headerDrop;
}

/** Design unit to pixels at the standard ppu. */
function stdPx(u: number, s: Scale): number {
  return u * s.stdPpu;
}

/** Design unit to pixels at a given ppu, as a Float. */
function whole(u: number, ppu: number): number {
  return px(u, ppu);
}

/** MoveEnds for a NP (T7/T8) turn. */
export function npEnds(k: MoveKind, np: PageSide | null, home: HomeSide | null,
  form: NpForm, toHome: boolean = false): MoveEnds {
  const sp = (np?.scale ?? home?.scale)?.stdPpu;
  if (sp === undefined || sp === null) {
    const ne = new MoveEnds();
    ne.npForm = form;
    return ne;
  }
  const e = new MoveEnds();
  e.npForm = form;
  e.npCut = Tok.motion_npIn !== NP_TURN;
  e.npHome = k === MoveKind.T8 && toHome;
  e.pxU = sp;
  return e;
}

/** Horizontal home bands, split around the pivot strip box `pk`. */
export function homeBands(s: Scale, pk: Edges | null): Edges[] {
  const h = s.heightPx;
  const hy = Math.min(px(s.board.pivotTop, s.stdPpu), h);
  const cuts: number[] = [0, hy, pk?.y0 ?? 0, pk?.y1 ?? 0, h].sort((a: number, b: number): number => a - b);
  const out: Edges[] = [];
  for (let i = 0; i < cuts.length - 1; i++) {
    const y0 = Math.min(Math.max(cuts[i], 0), h);
    const y1 = Math.min(Math.max(cuts[i + 1], 0), h);
    if (y1 <= y0) {
      continue;
    }
    const beside = pk !== null && y0 >= pk.y0 && y1 <= pk.y1;
    out.push(new Edges(beside && pk !== null ? pk.x1 : 0, y0, s.widthPx, y1));
  }
  return out;
}

/** Under-page bands for a NP leave, per row of the leaving page. */
export function underBands(to: PageSide, p: number): EdgePart[] {
  const s = to.scale;
  const h = s.heightPx;
  const hy = Math.min(px(s.board.pivotTop, p), h);
  const pp = to.paint;
  const y = pp.kind() === PageKind.Grid ? null : bandsOrRest(pp).y;
  const n = (y?.length ?? 1) - 1;
  const top = n > 0 && y !== null ? Math.min(Math.max(y[0], hy), h) : h;
  const out: EdgePart[] = [];

  const band = (y0: number, y1: number, part: Part): void => {
    if (y1 > y0) {
      out.push(new EdgePart(new Edges(0, y0, s.widthPx, y1), part));
    }
  };

  band(-s.headerDrop, hy, Part.NpUHeader);
  let head = hy;
  if (pp.npArtTop() >= 0) {
    const art = Math.min(Math.max(pp.npArtTop(), hy), top);
    const mid = Math.min(Math.max(
      (px(Tok.npTextTop, p) + px(Tok.npAlbumBaseline, p)) / 2, hy), art);
    band(hy, mid, Part.NpUArtist);
    band(mid, art, Part.NpUHeader);
    head = art;
  }
  band(head, top, Part.NpUnder);
  const rows: Part[] = [Part.NpURow0, Part.NpURow1, Part.NpURow2, Part.NpURow3, Part.NpURows];
  for (let i = 0; i < n; i++) {
    const y0 = Math.max(y !== null ? y[i] : top, top);
    const y1 = i + 1 === n ? h : Math.max(y !== null ? y[i + 1] : y0, y0);
    band(y0, y1, rows[Math.min(i, rows.length - 1)]);
  }
  return out;
}

/** Camera matrix for a NP page, or null when the page has turned away. */
export function npCam(r: number, slide: number, hinge: number, d: number, eye: number, cx: number): M3 | null {
  if (!facing(r, hinge, d, cx - slide)) {
    return null;
  }
  return M3.translate(slide, 0).times(camTurn(r, hinge, eye, d, cx - slide));
}

/** Everything carryOf needs to work out where a carried element sits. */
export class CarryAt {
  readonly kind: MoveKind;
  readonly toHome: boolean;
  readonly rows: boolean;
  readonly bar: number;
  readonly contentTop: number;
  readonly bandTop: number;
  readonly pivotTop: number;
  readonly pivotBottom: number;
  readonly xa: number;
  readonly ya: number;
  readonly ox: number;
  readonly oy: number;
  readonly ca: number;
  readonly cs: number;
  readonly cx: number;
  readonly pa: number;
  readonly px: number;
  readonly py: number;
  readonly under: M3 | null;

  constructor(kind: MoveKind, toHome: boolean, rows: boolean, bar: number, contentTop: number = 0,
    bandTop: number = 0, pivotTop: number = 0, pivotBottom: number = 0, xa: number = 0, ya: number = 0,
    ox: number = 0, oy: number = 0, ca: number = 0, cs: number = 1, cx: number = 0, pa: number = 0,
    px: number = 0, py: number = 0, under: M3 | null = null) {
    this.kind = kind;
    this.toHome = toHome;
    this.rows = rows;
    this.bar = bar;
    this.contentTop = contentTop;
    this.bandTop = bandTop;
    this.pivotTop = pivotTop;
    this.pivotBottom = pivotBottom;
    this.xa = xa;
    this.ya = ya;
    this.ox = ox;
    this.oy = oy;
    this.ca = ca;
    this.cs = cs;
    this.cx = cx;
    this.pa = pa;
    this.px = px;
    this.py = py;
    this.under = under;
  }
}

/** Carry transform for an element at (x, y), or null when it does not ride. */
export function carryOf(x: number, y: number, c: CarryAt): M3 | null {
  if (y >= c.bar || c.kind === MoveKind.T7) {
    return null;
  }
  if (c.kind === MoveKind.T8) {
    if (c.under === null) {
      return null;
    }
    const inv = inverse(c.under);
    const w = inv.g * x + inv.h * y + inv.i;
    if (!(w > 0)) {
      return null;
    }
    const u = (inv.a * x + inv.b * y + inv.c) / w;
    const v = (inv.d * x + inv.e * y + inv.f) / w;
    return M3.translate(u - x, v - y);
  }
  if (c.toHome) {
    return null;
  }
  const content = c.ca > 0 && y >= c.contentTop;
  const pivots = c.pa > 0 && y >= c.pivotTop && y < c.pivotBottom;
  if (content && c.rows) {
    if (y >= c.ya + c.cs * (c.bandTop - c.ya)) {
      return carryPart(Math.max(c.cs, 1), c.xa, c.ya, Math.round(c.cx), 0);
    }
    return null;
  }
  if (content) {
    return carryPart(Math.max(c.cs, 1), c.ox, c.oy, 0, 0);
  }
  if (pivots) {
    return M3.translate(-Math.round(c.px), -Math.round(c.py));
  }
  return null;
}

/** Scale-about-origin carry matrix: scale s, keep (ox, oy) anchored. */
function carryPart(s: number, ox: number, oy: number, dx: number, dy: number): M3 {
  return new M3(
    1 / s, 0, ox - (dx + ox) / s,
    0, 1 / s, oy - (dy + oy) / s,
    0, 0, 1,
  );
}

/** Camera matrix for the front (quickplay) under-page. */
export function npFrontUnder(r: number, x: number, hinge: number, d: number, eye: number, cx: number): M3 | null {
  if (!facing(r, hinge, d, cx)) {
    return null;
  }
  return M3.translate(Math.round(x), 0).times(camTurn(r, hinge, eye, d, cx));
}

/** The T8 peek eye height: where the home menu's first item sits under t6. */
export function t8PeekEye(h: HomeSide, rect: Edges): number {
  const hs = h.scale;
  const sp = hs.stdPpu;
  const w = h.paint.itemWord(0);
  if (w === null) {
    return (rect.y0 + rect.y1) / 2;
  }
  const m = t6(1, sp, hs.widthPx);
  const y = px(h.paint.baseline(0) - h.off - Tok.capHeight * Roles.homeItem.size, sp);
  const x0 = px(Tok.homeTextX, sp);
  const a = Math.round(m.mapY(x0, y));
  const b = Math.round(m.mapY(x0 + penPx(pen64Px(w.width)), y));
  return (a + b) / MID + px(Tok.motion_t8PeekEye, sp);
}

/** Peek rectangle for the front pane, clipped to the menu and source band. */
export function npPeekRect(menu: Edges, pane: Edges, src: Edges): Edges {
  return new Edges(Math.max(Math.max(menu.x0, pane.x1), src.x1), menu.y0, menu.x1, menu.y1);
}

/** Intersection of two edges, or null when they do not overlap. */
export function meet(a: Edges, b: Edges): Edges | null {
  const g = a.and(b);
  return g.w > 0 && g.h > 0 ? g : null;
}

/** Build the NP camera eye from tokens, in pixels. */
export function npEye(stdPpu: number, heightPx: number, hinge: number, eye: number): NpEye {
  return new NpEye(
    Math.max(1, whole(Tok.motion_perspective, stdPpu)),
    whole(hinge, stdPpu),
    Math.round(eye * heightPx),
  );
}

/** Turn about (x, y) through the given camera eye. */
export function quad(deg: number, e: NpEye, x: number, y: number): M3 {
  return M3.translate(Math.round(x), Math.round(y)).times(turn(deg, e.hinge, e.eye, e.d));
}

/** The page's scrollbar right edge, clamped to the page width. */
function barOf(s: Scale): number {
  return Math.min(Math.max(px(s.w - Tok.scrollbar_width, s.ppu), 0), s.widthPx);
}

/** Do two sides share the same header word? */
function sameHeader(a: PageSide, b: PageSide): boolean {
  const x = a.paint.header();
  const y = b.paint.header();
  return x !== null && y !== null && x.text === y.text;
}

/** The album/header word flying between hub and album, with its MoveEnds. */
class AlbumWord {
  readonly e: MoveEnds;
  readonly word: Word | null;
  readonly look: number;

  constructor(e: MoveEnds, word: Word | null, look: number) {
    this.e = e;
    this.word = word;
    this.look = look;
  }
}

/** Geometry for the header word that morphs between hub and album. */
function albumWord(e: MoveEnds, hub: PageSide, album: PageSide, grow: boolean, pivot: number): AlbumWord {
  const hs = hub.scale;
  const ss = album.scale;
  const ch = hub.paint.chrome();
  const px0 = ch !== null ? ch.pivotX(pivot) : 0;
  const py0 = px(hs.board.page_pivotBaseline, hs.ppu) + hs.headerDrop;
  const sp = rolePx(Roles.pivotActive, hs, hs.ppu) / Math.max(1, rolePx(Roles.albumHeader, ss, ss.stdPpu));
  const ax = album.paint.chrome()?.headerRestX() ?? Tok.page_albumHeaderX * ss.stdPpu;
  const ay = headerBase(ss);
  const look = album.paint.chrome()?.headerAlpha ?? Roles.albumHeader.alpha;

  const e2 = e.copy();
  e2.word = true;
  e2.wordS0 = grow ? sp : 1;
  e2.wordS1 = grow ? 1 : sp;
  e2.wordX0 = grow ? px0 : ax;
  e2.wordX1 = grow ? ax : px0;
  e2.wordY0 = grow ? py0 : ay;
  e2.wordY1 = grow ? ay : py0;
  return new AlbumWord(e2, album.paint.header(), look);
}

/** Tile size/position ends for an album tile flying between two sides. */
function tileEnds(e: MoveEnds, a: Edges, b: Edges): MoveEnds {
  const e2 = e.copy();
  e2.tileS0 = a.x1 - a.x0;
  e2.tileX0 = (a.x0 + a.x1) / 2;
  e2.tileY0 = (a.y0 + a.y1) / 2;
  e2.tileS1 = b.x1 - b.x0;
  e2.tileX1 = (b.x0 + b.x1) / 2;
  e2.tileY1 = (b.y0 + b.y1) / 2;
  return e2;
}

/** Leave-band parts that belong to the header/album strip. */
const NP_HEAD_PARTS: Set<Part> = new Set([Part.NpLHead, Part.NpLPivot, Part.NpLName]);

/** Leaving bands for a detail NP page, split to under-page parts. */
function artistBands(to: PageSide): EdgePart[] {
  const nb = to.paint.npLeaveBands();
  if (nb === null) {
    return [];
  }
  if (nb.form !== NpLeave.Detail) {
    return [];
  }
  const s = to.scale;
  const out: EdgePart[] = [];
  let end = 0;
  for (const ep of nb.bands) {
    const overlap = nb.bands.some((o: EdgePart): boolean => {
      const g = o.box.and(ep.box);
      return g.w > 0 && g.h > 0;
    });
    if (overlap) {
      continue;
    }
    const part = NP_HEAD_PARTS.has(ep.part) ? Part.NpUnder : Part.NpURows;
    out.push(new EdgePart(ep.box, part));
    end = Math.max(end, ep.box.y1);
  }
  if (end < s.heightPx) {
    out.push(new EdgePart(new Edges(0, end, s.widthPx, s.heightPx), Part.NpURows));
  }
  return out.length <= NP_LEAVE_BANDS ? out : [];
}

/**
 * Build the MoveCtx for a turn: gather the side words, morph, leave bands,
 * tile and chrome geometry the painter reads while the legs run.
 */
export function moveCtx(t: Turn<PageSide | HomeSide>, home: HomeSide | null, from: PageSide | null,
  to: PageSide | null, forms: MoveForms, npForm: NpForm = NpForm.Page): MoveCtx {
  const k = t.kind;

  if (k === MoveKind.T7 || k === MoveKind.T8) {
    const ne = npEnds(k, k === MoveKind.T7 ? to : from, home, npForm, k === MoveKind.T8 && to === null);
    let nb: NpBands | null = null;
    if (k === MoveKind.T7 && npForm === NpForm.Page && from !== null) {
      nb = from.paint.npLeaveBands();
    }
    const leaves = nb !== null && nb.form !== NpLeave.Pane && nb.bands.length > 0 &&
      nb.bands.length <= NP_LEAVE_BANDS;
    if (leaves && nb !== null) {
      ne.npLeave = nb.form;
    }
    const artist = k === MoveKind.T8 && to !== null ? artistBands(to) : [];
    if (artist.length > 0) {
      ne.npArtist = true;
    }
    const bands = leaves && nb !== null ? nb.bands : artist;
    return new MoveCtx(ne, k, home, from, to, false, 0, null, 0, -1,
      null, 0, 0, 0, null, 0,
      null, null, [], 0, 0, null, null, null, 0,
      0, 0, 0, 0,
      null, -1, null, Number.MAX_VALUE, Number.MAX_VALUE,
      null, [], null, null, -1, -1, bands);
  }

  const side = to ?? from;
  if (side === null) {
    return MoveCtx.None;
  }
  const s = side.scale;
  const leaveG = from?.paint.grounded() === true;
  const arriveG = to?.paint.grounded() === true;
  const toChrome: Chrome | null = to === null ? null : to.paint.chrome();
  let e: MoveEnds = new MoveEnds();
  e.pivotX = Tok.motion_pivotInX * s.ppu;
  e.pivotY = Tok.motion_pivotInY * s.ppu;
  e.grounds = leaveG !== arriveG;
  e.pivots = (side.paint.chrome()?.count ?? 0) > 0;
  e.zoom = to !== null && to.paint.header() !== null;
  e.rowsDx = Tok.motion_rowsDx * s.stdPpu;
  e.sub = Roles.homeSubtitle.alpha;
  e.npQueue = from !== null && to !== null && from.paint.nowPlaying() && to.paint.queue();
  e.pxU = s.ppu;
  e.sw = s.widthPx;
  e.sh = s.heightPx;
  e.zoomX = Tok.motion_headerZoomX * s.ppu;
  e.zoomY = Tok.motion_headerZoomY * s.ppu + s.headerDrop;
  e.zoomBase = to !== null ? headerBase(to.scale) : 0;

  const lit = from?.paint.chrome()?.lit(Chrome.HEADER, t.at) === true;
  let word: Word | null = null;
  let face: Word | null = null;
  let look = 0;
  let item = -1;
  const p = k === MoveKind.T2 ? to : k === MoveKind.T4h ? from : null;

  if (p !== null && home !== null) {
    const t2 = k === MoveKind.T2;
    const hs = home.scale;
    const c = p.paint.chrome();
    item = c !== null && p.paint.header() !== null ? p.paint.item() : -1;
    if (item >= 0 && c !== null) {
      const ps = p.scale;
      const hw = p.paint.header();
      face = home.paint.itemWord(item);
      const fw = face !== null ? face.inkRight - face.inkLeft : 0;
      const ww = hw !== null ? hw.inkRight - hw.inkLeft : 0;
      const sm = fw > 0 && ww > 0
        ? fw / ww
        : rolePx(Roles.homeItem, hs, hs.stdPpu) / rolePx(Roles.pageHeader, ps, ps.stdPpu);
      const hx = c.headerRestX();
      const hy = headerBase(ps);
      const ix = t2 ? penPx(pen64(Tok.homeTextX, hs.stdPpu)) : Tok.homeTextX * hs.stdPpu;
      const iy = Math.round((home.paint.baseline(item) - home.off) * hs.stdPpu);
      look = lit && !t2 ? Tok.alpha_full : c.headerAlpha;

      const e2 = e.copy();
      e2.word = true;
      e2.wordS0 = t2 ? sm : 1;
      e2.wordS1 = t2 ? 1 : sm;
      e2.wordX0 = t2 ? ix : hx;
      e2.wordX1 = t2 ? hx : ix;
      e2.wordY0 = t2 ? iy : hy;
      e2.wordY1 = t2 ? hy : iy;
      e2.look = t2 ? e2.look : look;
      word = hw;
      e = e2;
    }
    if (t2) {
      e.zoom = false;
    }
  }

  if (home !== null && (k === MoveKind.T2 || k === MoveKind.T2n || k === MoveKind.T2w)) {
    e.peek0 = home.paint.peekAlpha(t.at);
  }
  if (k === MoveKind.T2w) {
    e.zoom = false;
    e.slideX = (SLIDE_X / SLIDE_W) * s.widthPx;
  }
  if (home !== null && (k === MoveKind.T4h || k === MoveKind.T4n)) {
    e.peek1 = home.paint.quickplay() ? Tok.qpPeekAlpha : 0;
  }

  let turnEye: TurnEye | null = null;
  if (k === MoveKind.T4n && t.morph && !t.retarget && to === null && from !== null &&
    from.paint.item() < 0 && home !== null) {
    const hs = home.scale;
    const hp = hs.stdPpu;
    e.turn = true;
    e.homeU = hp;
    turnEye = new TurnEye(
      npEye(hp, hs.heightPx, Tok.motion_t8OutHinge, Tok.motion_t8OutEye),
      Math.max(1, whole(Tok.motion_t7Persp, hp)),
      Math.round(Moves.kT4nInEye * hs.heightPx),
      Math.round(Tok.motion_t7EyeX * hs.widthPx),
    );
  }

  let album = t.album;
  let tileSide: PageSide | null = null;
  let colHold = false;
  if (from !== null && to !== null && (k === MoveKind.T3m || k === MoveKind.T3c || k === MoveKind.T4m)) {
    const pop = k === MoveKind.T4m;
    const hub = pop ? to : from;
    const aw = albumWord(e, hub, pop ? from : to, !pop, hub.paint.chrome()?.active ?? 0);
    e = aw.e;
    word = aw.word;
    look = aw.look;
    if (pop) {
      e.colBack = from.paint.albumCol();
    }
    if (!pop) {
      e.zoom = false;
      const a = from.paint.tileRect(album);
      const b = to.paint.tileRect(album);
      if (k === MoveKind.T3m && a !== null && b !== null) {
        e = tileEnds(e, a, b);
        tileSide = to;
      }
    }
  }

  if (from !== null && to !== null && (k === MoveKind.T3a || k === MoveKind.T4a)) {
    const a = from.paint.tileRect(album);
    const b = to.paint.tileRect(album);
    if (a !== null && b !== null) {
      e = tileEnds(e, a, b);
      tileSide = to;
    }
    colHold = sameHeader(from, to);
    e.colHold = colHold;
    e.tileBack = k === MoveKind.T4a && a !== null && b !== null;
    if (k === MoveKind.T3a || colHold) {
      e.zoom = false;
    }
    if (!colHold) {
      const aw = k === MoveKind.T3a
        ? albumWord(e, from, to, true, 0)
        : albumWord(e, to, from, false, 0);
      e = aw.e;
      word = aw.word;
      look = aw.look;
    }
  }

  let morph: Morph | null = null;
  let morphLook = 0;
  let leaveWord: LeaveWord | null = null;
  let pivotPush = false;
  let rowHide: PageSide | null = null;
  let hideRow = -1;
  let rowBottom = -1;

  if ((k === MoveKind.T3 || k === MoveKind.T4) && forms.wordMorph && from !== null && to !== null) {
    const push = k === MoveKind.T3;
    const rp = push ? from : to;
    const hp = push ? to : from;
    const rsRaw = t.row >= 0 ? rp.paint.rowSide(t.row) : null;
    let rs: WordSide | null = null;
    if (rsRaw !== null && (push || rsRaw.text === t.rowWord)) {
      rs = rsRaw.at(rp.scale.headerDrop);
    }
    if (push) {
      e.rowWord = rs !== null ? rs.text : null;
    }
    let hs: WordSide | null = null;
    if (rs !== null) {
      const hw = hp.paint.wordSide(false);
      if (hw !== null) {
        hs = hw.at(hp.scale.headerDrop);
      }
    }
    const byRow = rs !== null && hs !== null && hs.header &&
      foldWord(rs.text) === foldWord(hs.text);
    let a: WordSide | null = null;
    let b: WordSide | null = null;
    if (byRow) {
      a = push ? rs : hs;
      b = push ? hs : rs;
    } else {
      const aw = from.paint.wordSide(push);
      if (aw !== null) {
        a = aw.at(from.scale.headerDrop);
      }
      const bw = to.paint.wordSide(!push);
      if (bw !== null) {
        b = bw.at(to.scale.headerDrop);
      }
    }
    if (a !== null && b !== null &&
      (byRow || !(a.text === b.text && a.header === b.header)) && (a.header || b.header)) {
      const m = new Morph(a, b, push);
      morph = m;
      morphLook = !push && !byRow && lit && a.header ? Tok.alpha_full : m.word.look;
      if (byRow && rs !== null) {
        rowHide = rp;
        hideRow = t.row;
        rowBottom = Math.round(rs.y) + Math.max(1,
          Metrics.descent(Math.round(rs.s * rolePx(Roles.pageHeader, hp.scale, hp.scale.stdPpu))));
      }
      const e3 = e.copy();
      e3.morph = true;
      e3.morphKind = byRow ? MorphKind.Row : MorphKind.Pivot;
      e3.morphS0 = a.s;
      e3.morphS1 = b.s;
      e3.morphX0 = a.x;
      e3.morphX1 = b.x;
      e3.morphY0 = a.y;
      e3.morphY1 = b.y;
      e3.morphHeaderOut = a.header;
      e3.morphHeaderIn = b.header;
      e3.zoom = e.zoom && !(push && b.header);
      e = e3;

      if (push) {
        pivotPush = !byRow;
        const fc = from.paint.chrome();
        const hw = from.paint.header();
        if (fc !== null && hw !== null && (byRow || (!a.header && hw.text !== m.word.text))) {
          const base = headerBase(from.scale);
          leaveWord = new LeaveWord(hw, fc.headerRestX(), base, lit ? Tok.alpha_full : fc.headerAlpha);
          e.lhead = true;
          e.lheadBase = base;
        }
        if (!byRow) {
          const fp = from.paint;
          let tapY = s.heightPx / 2;
          if (fp.tapsRow() && t.row >= 0 && t.row < fp.count()) {
            tapY = rowTop(fp, t.row) + (fp.rowY(t.row + 1) - fp.rowY(t.row)) / 2;
          }
          e.tapX = s.widthPx / 2;
          e.tapY = tapY;
          const th = t.row >= 0 ? fp.thumbRect(t.row) : null;
          const tr = th !== null ? to.paint.tileRect(album) : null;
          if (th !== null && tr !== null) {
            const e4 = tileEnds(e, th, tr);
            e4.thumb = true;
            e = e4;
            tileSide = to;
          }
        }
      }
    }
  }

  const ts: Scale | null = to === null ? null : to.scale;
  const rows = to !== null && to.paint.kind() !== PageKind.Grid &&
    formOf(to.paint.kind(), forms) !== ContentForm.Rest &&
    (k === MoveKind.T2 || k === MoveKind.T2n || k === MoveKind.T3) && !pivotPush;
  const ya = ts === null ? 0 : ts.heightPx - stdPx(Tok.motion_rowsYa, ts);
  const xa = stdPx(Tok.hubEdge, s);
  if (ts !== null) {
    e.rowsDx = stdPx(Tok.motion_rowsDx, ts);
  }
  const cut = rows && ts !== null && ts.navOn ? px(ts.stdContentBottom, ts.stdPpu) : null;
  const zoom = e.zoom && toChrome !== null ? toChrome.header : null;
  const bandsOut = ((k === MoveKind.T4h || k === MoveKind.T4n) && to === null) ||
    (k === MoveKind.T4 && e.morph && e.morphKind === MorphKind.Row);
  const leaving = bandsOut && from !== null && from.paint.kind() !== PageKind.Grid ? from : null;
  const leaveBands = leaving !== null ? bandsOrRest(leaving.paint) : null;
  const anchor = leaving === null ? 0 :
    PageMove.popAnchor(k, leaving.paint.top(), leaving.scale.heightPx, leaving.scale.stdPpu);
  const leaveAt = leaving !== null ? new Place(1, 0, 0, xa, anchor) : null;
  const leaveCut = leaving !== null && leaving.scale.navOn
    ? px(leaving.scale.stdContentBottom, leaving.scale.stdPpu) : null;
  if (leaving !== null) {
    e.leaveRows = true;
  }
  if (album < 0) {
    album = -1;
  }
  const hides = tileSide !== null && from !== null && to !== null ? [from, to] : [];

  return new MoveCtx(
    e, k, home, from, to, rows, ya, word, look, item,
    zoom, toChrome?.headerRestX() ?? 0, to !== null ? headerBase(to.scale) : 0,
    toChrome?.headerAlpha ?? 0,
    morph, morphLook, leaveBands, leaveWord, [], 0, xa, cut, leaveAt, leaveCut, anchor,
    t.at, from === null ? 0 : from.paint.thumbFade(t.at), to !== null ? 1 : 0,
    0, face, album, tileSide,
    ts !== null ? barOf(ts) : Number.MAX_VALUE,
    leaving !== null ? barOf(leaving.scale) : Number.MAX_VALUE,
    to === null ? null : to.paint.pivotRow(), hides, turnEye, rowHide, hideRow, rowBottom,
  );
}

// Re-declared here (see header): timers read by MovePaint.ets.
const SLIDE_X = 200;
const SLIDE_W = 480;

// Local pen helpers (Layout.ets), kept inline to match the original call sites.
function pen64(u: number, ppu: number): number {
  return Math.round(u * ppu * 64);
}

function pen64Px(px: number): number {
  return Math.round(px * 64);
}

function penPx(x64: number): number {
  return x64 / 64;
}

/**
 * menuPeek (Quickplay.kt 682): the mapped corners of the home menu under t6,
 * clamped to the quickplay panel and the page. Ported locally; the quickplay
 * module has no equivalent on this side yet.
 */
export function menuPeek(s: Scale, panelPx: number): Edges {
  const m = t6(1, s.stdPpu, s.widthPx);
  const corners: number[][] = [
    [0, 0], [s.widthPx, 0], [0, s.heightPx], [s.widthPx, s.heightPx],
  ];
  let minX = Number.MAX_VALUE;
  let maxX = -Number.MAX_VALUE;
  let minY = Number.MAX_VALUE;
  let maxY = -Number.MAX_VALUE;
  for (const c of corners) {
    const mx = m.mapX(c[0], c[1]);
    const my = m.mapY(c[0], c[1]);
    minX = Math.min(minX, mx);
    maxX = Math.max(maxX, mx);
    minY = Math.min(minY, my);
    maxY = Math.max(maxY, my);
  }
  const x0 = Math.max(panelPx, Math.floor(minX) - 1);
  const x1 = Math.min(s.widthPx, Math.ceil(maxX) + 1);
  const y0 = Math.max(0, Math.floor(minY) - 1);
  const y1 = Math.min(s.heightPx, Math.ceil(maxY) + 1);
  return new Edges(x0, y0, x1, y1);
}
