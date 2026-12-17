// Ported 1:1 from kit/kit/.../stack/MovePaint.kt (GPL-3.0-or-later), lines 867-1489:
// the transition painter. It reads the PageMove legs and the MoveCtx MoveCtx
// gathered by MoveCtx.ets, and draws the leaving/arriving pages, their words,
// tiles and chrome one frame at a time.
//
// Conventions (same split as MoveTypes.ets / MoveCtx.ets):
//   * `rec: DrawRecord?` and `name: String` are gone; the recorder fed nothing
//     this side reads back.
//   * `DrawScope` receivers become an explicit `canvas: drawing.Canvas` argument.
//   * android.graphics.Matrix is replaced by proj/Proj.ets' `M3`.
//   * The projective 3x3 canvas transform lands on ArkGraphics2D through
//     `drawing.Matrix.setMatrix` + `Canvas.concatMatrix` (both since API 12);
//     `quadAt` applies it inside the layer, before the inset and the clip.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import {
  bandsAt, bandsOrRest, Content, HomeMove, KeyTile,
  Place, spriteWord, TileHide, wordBottom,
  clipped, layered, placed, shifted,
} from './MoveTypes';
import {
  HomeSide, MoveCtx, PageSide, CarryAt, carryOf, homeBands, meet, moveCtx, npEye, npFrontUnder,
  npCam, npPeekRect, menuPeek, quad, t8PeekEye,
} from './MoveCtx';
import {
  MoveEnds, MoveForms, MoveKind, MorphKind, NpForm, PageMove, Part, Prop,
} from '../motion/PageMove';
import { Turn } from './PageStack';
import { M3, turn } from '../proj/Proj';
import { Edges } from '../Edges';
import { Chrome, ChromePart } from '../Chrome';
import { Roles, Scale, px } from '../Fonts';
import { Tok } from '../../gen/Tok';
import { Ink } from '../np/NpDraw';
import { lerp } from '../motion/Motion';
import { Word } from '../text/Words';
import { drawWord } from '../text/Draw';
import { alpha255 } from '../Alpha';
import { hilog } from '@kit.PerformanceAnalysisKit';

// ------------------------------------------------------------------ constants
const TAIL_STEP: number = 4;
const REACH_STEP: number = 16;
const REACH_PAD: number = 2;
const PANE_TILES: number = 2;

/** The NP parts the incoming now-playing page splits into. */
const NP_PARTS: Part[] = [
  Part.NpStatus, Part.NpArtist, Part.NpAlbum, Part.NpIn, Part.NpBar, Part.NpTimeL, Part.NpTimeR,
  Part.NpTitle, Part.NpNext, Part.NpShuffle, Part.NpRings,
];

/** Design-unit to pixels at a given ppu (same rounding as Fonts.px). */
function whole(u: number, ppu: number): number {
  return px(u, ppu);
}

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';

/** M4-m probe: how many camera matrices the rasteriser could not use. */
let badMatrices: number = 0;

/** M4-m probe: a matrix with a non-finite field or a zero `pers2`. */
function badMatrix(t: M3): boolean {
  const v: number[] = [t.a, t.b, t.c, t.d, t.e, t.f, t.g, t.h, t.i];
  for (let i = 0; i < v.length; i++) {
    if (!Number.isFinite(v[i])) {
      return true;
    }
  }
  return t.i === 0;
}

/**
 * The transition painter. One MovePaint runs per live turn; `ends` builds the
 * MoveEnds the stack hands back, and `drawMove` paints the current frame.
 */
export class MovePaint {
  private readonly move: PageMove;
  private forms: MoveForms = new MoveForms();
  private readonly brush: drawing.Brush = new drawing.Brush();
  // 每帧转场会调用上百次 quadAt；复用 Matrix / Brush / Rect，避免逐帧堆分配拖慢高刷。
  private readonly mat: drawing.Matrix = new drawing.Matrix();
  private readonly layerBrush: drawing.Brush = new drawing.Brush();
  private readonly layerRect: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };

  ctx: MoveCtx = MoveCtx.None;
  npForm: NpForm = NpForm.Page;

  constructor(move: PageMove) {
    this.move = move;
  }

  /**
   * Build the MoveEnds for the turn. The stack's `ends` callback wires to this:
   * PageStack.start asks the stack's host for an `ends(t)`, and the host passes
   * the side wrappers in, so this method is the seam between the stack and the
   * painter.
   */
  ends(t: Turn<PageSide | HomeSide>, home: HomeSide | null, from: PageSide | null,
    to: PageSide | null, forms: MoveForms): MoveEnds {
    this.forms = forms;
    const c = moveCtx(t, home, from, to, forms, this.npForm);
    for (const h of this.ctx.hides) {
      h.paint.hide(null);
    }
    if (this.ctx.rowHide !== null) {
      this.ctx.rowHide.paint.hideRow(-1);
    }
    this.ctx = t.retarget ? c.carry(this.ctx, this.move, t.at) : c;
    const hide = new TileHide(this.ctx.album, this.ctx.ends.thumb);
    for (const h of this.ctx.hides) {
      h.paint.hide(hide);
    }
    if (this.ctx.rowHide !== null) {
      this.ctx.rowHide.paint.hideRow(this.ctx.hideRow);
    }
    return this.ctx.ends;
  }

  /** Clear the tile hides after the turn lands. */
  landed(): void {
    for (const h of this.ctx.hides) {
      h.paint.hide(null);
    }
    if (this.ctx.rowHide !== null) {
      this.ctx.rowHide.paint.hideRow(-1);
    }
  }

  /** How many extra rows the leaving band needs so the tail does not pop. */
  private tailNeed(v: PageMove, hb: number, anchor: number, s0: number, oy: number): number {
    let need = 0;
    let t = v.t0;
    while (t <= v.endAt) {
      const ls = v.at(Part.Leave, Prop.S, t);
      if (ls > 0 && s0 * ls < 1 && v.at(Part.Leave, Prop.A, t) > 0) {
        const y = ((hb - oy) / s0 - v.at(Part.Leave, Prop.Y, t) - (1 - ls) * anchor) / ls;
        need = Math.max(need, y - hb);
      }
      t += TAIL_STEP;
    }
    return Math.ceil(need);
  }

  /** Rows the arriving lifted band must keep below the band top. */
  private arriveTail(m: MoveCtx, forms: MoveForms): number {
    const to = m.to;
    if (to === null) {
      return 0;
    }
    const b = bandsAt(to.paint);
    if (b === null) {
      return 0;
    }
    const hb = b.y[b.y.length - 1];
    const lift = hb - m.ya;
    if (!m.rows || lift <= 0 || hb > to.scale.heightPx) {
      return 0;
    }
    const dy = Tok.motion_rowsDy;
    let need = Math.ceil(lift * (1 - dy) / dy);
    const back = this.move.kind !== MoveKind.T3
      ? MoveKind.T4h
      : (this.move.cut && m.from?.paint.nowPlaying() !== true ? MoveKind.T4 : MoveKind.None);
    if (back !== MoveKind.None) {
      const p = new PageMove();
      const e = new MoveEnds();
      e.leaveRows = true;
      e.morph = back === MoveKind.T4;
      e.morphKind = MorphKind.Row;
      e.pxU = to.scale.ppu;
      p.start(back, 0, e, forms);
      const anchor = PageMove.popAnchor(back, to.paint.top(), to.scale.heightPx, to.scale.stdPpu);
      need = Math.max(need, this.tailNeed(p, hb, anchor, dy, (1 - dy) * m.ya));
    }
    return need;
  }

  /** How far the pivot strip must reach to cover the sliding tabs. */
  private pivotReach(w: number): number {
    const v = this.move;
    const l = v.leg(Part.Pivots, Prop.S);
    let reach = w;
    if (l !== null) {
      let t = v.t0 + l.delay;
      const end = v.partEnd(Part.Pivots);
      while (t <= end) {
        const ox = v.at(Part.Pivots, Prop.PX, t);
        reach = Math.max(reach,
          ox + (w - v.at(Part.Pivots, Prop.X, t) - ox) / v.at(Part.Pivots, Prop.S, t));
        t += REACH_STEP;
      }
    }
    return Math.floor(reach) + REACH_PAD;
  }

  /** Rows the leaving band keeps below its top. */
  private leaveTail(m: MoveCtx): number {
    const b = m.leaveBands;
    if (b === null) {
      return 0;
    }
    const held = m.leaveAt;
    if (held === null) {
      return 0;
    }
    const from = m.from;
    if (from === null) {
      return 0;
    }
    const hb = b.y[b.y.length - 1];
    if (hb > from.scale.heightPx) {
      return 0;
    }
    const oy = held.dy + (1 - held.s) * held.ya;
    return this.tailNeed(this.move, hb, m.leaveAnchor, held.s, oy);
  }

  /** Draw a flying word scaled about its origin, clipped at `bottom`. */
  private spriteAt(canvas: drawing.Canvas, wd: Word, sc: number, x: number, y: number, a: number,
    bottom: number): void {
    spriteWord(canvas, this.brush, wd, sc, x, y, a, bottom);
  }

  /** Fill the chrome parts for one side, then clear them. */
  private chromeOf(canvas: drawing.Canvas, side: PageSide, leave: boolean, m: MoveCtx, now: number,
    morphing: boolean, drawn: boolean, pivrow: boolean): void {
    const c = side.paint.chrome();
    if (c === null) {
      return;
    }
    const v = this.move;
    const k = v.kind;
    let ha = v.at(leave ? Part.LeaveHeader : Part.Header, Prop.A, now);
    const start = leave && m.word !== null &&
      (k === MoveKind.T4h || k === MoveKind.T4m || k === MoveKind.T3m);
    if (start && k !== MoveKind.T3m) {
      ha = 0;
    }
    let hp = new ChromePart(0, 0, ha, ha <= 0);
    const pp = leave ? Part.LeavePivots : Part.Pivots;
    const pa = v.at(pp, Prop.A, now);
    const pv = new ChromePart(
      Math.round(v.at(pp, Prop.X, now)),
      Math.round(v.at(pp, Prop.Y, now)), pa, pa <= 0);
    const mo = m.morph;
    const sd = mo === null ? null : (leave ? mo.a : mo.b);
    const ma = v.at(Part.Word, Prop.A, now);
    if (morphing && sd !== null && sd.header && (leave || k !== MoveKind.T4)) {
      const a = drawn ? 0 : ma;
      hp = new ChromePart(0, 0, a, a <= 0);
    }
    c.headerPart = hp;
    for (let i = 0; i < c.count; i++) {
      let q = pv;
      if (k === MoveKind.T3m && leave) {
        q = new ChromePart(0, 0, 1, true);
      }
      if (k === MoveKind.T4m && !leave && i === c.active && ma > 0) {
        q = new ChromePart(q.dx, q.dy, q.alpha, true);
      }
      if (sd !== null && i === sd.pivot && (morphing || leave) && (leave || drawn || k !== MoveKind.T4)) {
        const a = morphing && !drawn ? ma : 0;
        q = new ChromePart(0, 0, a, a <= 0);
      }
      if (pivrow && !leave) {
        q = new ChromePart(q.dx, q.dy, q.alpha, true);
      }
      c.pivotParts[i] = q;
    }
    this.chromeDraw(canvas, c, now, 0);
    c.clearParts();
  }

  /** Draw a page at rest: ground, rest content, then chrome. */
  private restOf(canvas: drawing.Canvas, side: PageSide, now: number, fade: number): void {
    const p = side.paint;
    if (p.grounded()) {
      p.ground(canvas, 1, 0);
    }
    p.content(canvas, Content.rest(), now, fade);
    const c = p.chrome();
    if (c === null) {
      return;
    }
    this.chromeDraw(canvas, c, now, 0);
    c.clearParts();
  }

  /** Draw the home peek + home menu for a NP leave/entry. */
  private npHomeAt(canvas: drawing.Canvas, h: HomeSide, at: number, now: number): void {
    if (h.paint.quickplay()) {
      h.paint.peek(canvas, h.paint.peekAlpha(at), now);
    }
    h.paint.home(canvas, new HomeMove(1, -1, 0, Roles.homeSubtitle.alpha, h.off, false), now);
  }

  /** Camera matrix for a NP part, or null when it has turned away. */
  private cam(p: Part, d: number, eye: number, cx: number, at: number): M3 | null {
    const v = this.move;
    return npCam(
      v.at(p, Prop.R, at),
      Math.round(v.at(p, Prop.X, at)),
      Math.round(v.at(p, Prop.PX, at)),
      d, eye, cx);
  }

  /** Layer a turned band: fade by `a`, apply `t`, clip to `src`, run `block`. */
  private quadAt(canvas: drawing.Canvas, a: number, t: M3 | null, src: Edges | null, drop: number,
    block: () => void): void {
    if (a <= 0 || t === null) {
      return;
    }
    const d = drop;
    // 内联原 layered()：复用画刷和整屏矩形，省掉每次 alpha layer 的新对象分配。
    let layer = false;
    // 同 layered()：接近不透明的层直接原位画，避免 120Hz 转场里整屏离屏层开销。
    if (a < 0.996) {
      this.layerBrush.setAlpha(alpha255(a));
      this.layerRect.left = 0;
      this.layerRect.top = 0;
      this.layerRect.right = canvas.getWidth();
      this.layerRect.bottom = canvas.getHeight();
      canvas.saveLayer(this.layerRect, this.layerBrush);
      layer = true;
    }
    // Compose's `withTransform { transform(t.compose()); inset(0f, d, 0f, 0f) }`:
    // the projective matrix first, then the top inset, then the clip. The
    // clip therefore lands in the transformed space, so the order matters.
    if (badMatrix(t)) {
      badMatrices = badMatrices + 1;
      if (badMatrices <= 12) {
        hilog.error(DOMAIN, TAG, 'bad cam matrix #%{public}d: [%{public}s] a=%{public}s drop=%{public}s',
          badMatrices,
          [t.a, t.b, t.c, t.d, t.e, t.f, t.g, t.h, t.i].join(','),
          String(a), String(d));
      }
    }
    canvas.save();
    this.mat.setMatrix([t.a, t.b, t.c, t.d, t.e, t.f, t.g, t.h, t.i]);
    canvas.concatMatrix(this.mat);
    shifted(canvas, 0, d, () => {
      if (src === null) {
        block();
      } else {
        clipped(canvas, src.x0, src.y0, src.x1, src.y1, block);
      }
    });
    canvas.restore();
    if (layer) {
      canvas.restore();
    }
  }

  /** Offset the whole page by its header drop before running `block`. */
  private dropped(canvas: drawing.Canvas, side: PageSide, block: () => void): void {
    const y = side.scale.headerDrop;
    if (y === 0) {
      block();
      return;
    }
    shifted(canvas, 0, y, block);
  }

  /** The under-page camera matrix for the current turn. */
  private underXf(m: MoveCtx, now: number): M3 | null {
    const v = this.move;
    const from = m.from;
    if (from === null) {
      return null;
    }
    const s = from.scale;
    const p = s.stdPpu;
    const h = m.home;
    const d = Math.max(1, whole(Tok.motion_perspective, p));
    const inEye = Math.round(Tok.motion_t8InEye * s.heightPx);
    if (m.ends.npForm === NpForm.Front && h !== null && h.paint.frontPane() !== null) {
      const x1 = px(Tok.qpEdge, p);
      return npFrontUnder(
        v.at(Part.NpUnder, Prop.R, now),
        v.at(Part.NpUnder, Prop.X, now),
        x1 + whole(Tok.motion_t8QpHinge, p),
        Math.max(1, whole(Tok.motion_t8QpD, p)),
        Math.round(Tok.motion_t8QpEye * s.heightPx),
        x1 + whole(Tok.motion_t8QpCam, p),
      );
    }
    if (m.to !== null) {
      return M3.translate(Math.round(v.at(Part.NpUnder, Prop.X, now)), 0)
        .times(turn(v.at(Part.NpUnder, Prop.R, now), 0, inEye,
          Math.max(1, whole(Tok.motion_t8InD, p))));
    }
    const eye = Math.round(s.board.motion_t7EyeY * s.heightPx);
    return this.cam(Part.NpUnder, Math.max(1, whole(Tok.motion_t7Persp, p)), eye,
      Math.round(Tok.motion_t7EyeX * s.widthPx), now);
  }

  /**
   * Carry transform for an element at (x, y), so the input gate can map a
   * press back onto the page underneath.
   */
  carry(x: number, y: number, now: number): M3 | null {
    const m = this.ctx;
    const v = this.move;
    const k = v.kind;
    if (m === MoveCtx.None) {
      return null;
    }
    const to = m.to;
    const side: PageSide | null = to === null ? m.from : to;
    const s: Scale | null = side === null ? null : side.scale;
    if (s === null) {
      return null;
    }
    const d = s.headerDrop;
    const bar = s.navOn ? px(s.stdContentBottom, s.stdPpu) : Number.MAX_VALUE;
    let c: CarryAt;
    if (k === MoveKind.T8) {
      const under = v.at(Part.NpUnder, Prop.A, now) > 0 ? this.underXf(m, now) : null;
      c = new CarryAt(k, true, false, bar + d, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, under);
    } else if (to === null) {
      c = new CarryAt(k, true, false, bar);
    } else {
      const ts = to.scale;
      const top = px(ts.board.page_contentTop, ts.ppu);
      c = new CarryAt(
        k, false, m.rows, bar, top,
        bandsAt(to.paint) === null ? top : to.paint.top(),
        px(ts.board.pivotTop, ts.ppu), px(ts.board.pivotBottom, ts.ppu),
        m.xa, m.ya, Tok.motion_contentX * ts.widthPx, Tok.motion_contentY * ts.heightPx,
        v.at(Part.Content, Prop.A, now), v.at(Part.Content, Prop.S, now),
        v.at(Part.Content, Prop.X, now), v.at(Part.Pivots, Prop.A, now),
        v.at(Part.Pivots, Prop.X, now), v.at(Part.Pivots, Prop.Y, now),
      );
    }
    let t: M3 | null;
    if (k === MoveKind.T8) {
      t = carryOf(x, y, c);
    } else {
      const c0 = carryOf(x, y - d, c);
      if (c0 === null) {
        return null;
      }
      t = d === 0 ? c0 : M3.translate(0, d).times(c0).times(M3.translate(0, -d));
    }
    return t;
  }

  /** NP page (T7/T8) frame: leave, peek, under bands, home, incoming ring/parts. */
  private npMove(canvas: drawing.Canvas, m: MoveCtx, now: number): void {
    const v = this.move;
    const e = m.ends;
    const np = (v.kind === MoveKind.T8 ? m.from : m.to);
    if (np === null) {
      return;
    }
    const s = np.scale;
    const p = s.stdPpu;
    const h = m.home;
    const w = s.widthPx;
    const d = Math.max(1, whole(Tok.motion_perspective, p));
    const peye = Math.round(s.board.motion_t7EyeY * s.heightPx);
    const cx = Math.round(Tok.motion_t7EyeX * w);
    const x1 = px(Tok.qpEdge, p);
    const x2 = px(Tok.qpEdge + Tok.qpTile + Tok.qpGutter, p);
    const side = px(Tok.qpTile, p);
    let key: KeyTile | null = null;
    if (h !== null) {
      key = h.paint.keyTile();
    }
    const reach = key !== null ? key.reach : 0;
    const end = Math.max(x2 + side, x1 + px(PANE_TILES * Tok.qpTile + Tok.qpGutter, p));
    const src = new Edges(Math.max(0, x1 - reach), 0, Math.min(s.widthPx, end + reach), s.heightPx);
    let pane: Edges | null = null;
    if (h !== null) {
      pane = h.paint.frontPane();
    }
    const front = e.npForm === NpForm.Front && h !== null && pane !== null;
    let pk: Edges | null = null;
    if (v.kind === MoveKind.T8 && m.to === null && !front && h !== null) {
      pk = h.paint.peekRect();
    }
    const peekR = front && h !== null && pane !== null
      ? npPeekRect(menuPeek(h.scale, pane.x1), pane, src) : pk;
    const band = peekR !== null && pane !== null && src.x1 > pane.x1
      ? new Edges(pane.x1, 0, src.x1, s.heightPx) : null;
    const paneSrc = band !== null ? new Edges(src.x0, src.y0, band.x0, src.y1) : src;
    let g: Edges | null = null;
    if (key !== null && key.tile !== null) {
      const gt = key.tile;
      g = new Edges(gt.x0 - reach, gt.y0 - reach, gt.x1 + reach, gt.y1 + reach);
    }
    const reachR = band === null || g === null || g.x1 <= band.x0
      ? null : meet(band, new Edges(band.x0, g.y0, band.x1, g.y1));
    const cuts: (Edges | null)[] = [];
    if (band !== null && peekR !== null) {
      const y0 = reachR !== null
        ? Math.min(Math.max(reachR.y0, peekR.y0), peekR.y1) : peekR.y1;
      const y1 = reachR !== null
        ? Math.min(Math.max(reachR.y1, peekR.y0), peekR.y1) : peekR.y1;
      cuts.push(meet(band, new Edges(band.x0, peekR.y0, band.x1, y0)));
      cuts.push(meet(band, new Edges(band.x0, y1, band.x1, peekR.y1)));
    }

    const peek = (): void => {
      if (h === null || peekR === null) {
        return;
      }
      const r = v.at(Part.NpPeek, Prop.R, now);
      const sh = M3.translate(
        Math.round(v.at(Part.NpPeek, Prop.X, now)),
        Math.round(v.at(Part.NpPeek, Prop.Y, now)));
      let t: M3;
      if (r === 0) {
        t = sh;
      } else if (v.kind === MoveKind.T8 && front) {
        t = sh.times(turn(r, x1 + whole(Tok.motion_t8PeekHinge, p), t8PeekEye(h, peekR),
          Math.max(1, whole(Tok.motion_t8PeekD, p))));
      } else {
        t = sh.times(turn(r, peekR.x0, (peekR.y0 + peekR.y1) / 2, d));
      }
      const a = v.at(Part.NpPeek, Prop.A, now);
      if (pk !== null) {
        this.quadAt(canvas, a, t, pk, 0, () => {
          h.paint.peek(canvas, h.paint.peekAlpha(now), now);
        });
        return;
      }
      this.quadAt(canvas, a, t, peekR, 0, () => {
        h.paint.frontPeek(canvas, Tok.motion_quickplayAlpha, now);
      });
      for (let i = 0; i < cuts.length; i++) {
        const c = cuts[i];
        if (c !== null) {
          this.quadAt(canvas, a, t, c, 0, () => {
            h.paint.frontPeek(canvas, Tok.motion_quickplayAlpha, now);
          });
        }
      }
    };

    const backRing = (): void => {
      const ring = np.paint.npRing();
      if (ring === null) {
        return;
      }
      const rs = v.at(Part.NpRing, Prop.S, now) > 0 ? v.at(Part.NpRing, Prop.S, now) : 1;
      const rcx = (ring.x0 + ring.x1) / 2;
      const rcy = (ring.y0 + ring.y1) / 2;
      const t = M3.translate((1 - rs) * rcx + v.at(Part.NpRing, Prop.X, now),
        (1 - rs) * rcy + v.at(Part.NpRing, Prop.Y, now))
        .times(M3.scale(rs))
        .times(turn(v.at(Part.NpRing, Prop.R, now), rcx, rcy, d));
      this.quadAt(canvas, v.at(Part.NpRing, Prop.A, now), t, null, 0, () => {
        np.paint.npStillRing(canvas, now);
      });
    };

    if (v.kind === MoveKind.T8) {
      const out = npEye(p, s.heightPx, Tok.motion_t8OutHinge, Tok.motion_t8OutEye);
      this.quadAt(canvas, v.at(Part.NpOut, Prop.A, now),
        quad(v.at(Part.NpOut, Prop.R, now), out, 0, 0), null, 0, () => {
          np.paint.npPart(canvas, Part.NpOut, now);
        });
      backRing();
      const to = m.to;
      const ua = v.at(Part.NpUnder, Prop.A, now);
      if (front && h !== null) {
        peek();
        const t = this.underXf(m, now);
        this.quadAt(canvas, ua, t, paneSrc, 0, () => {
          h.paint.front(canvas, now);
        });
        if (reachR !== null) {
          this.quadAt(canvas, ua, t, reachR, 0, () => {
            h.paint.front(canvas, now);
          });
        }
      } else if (to !== null && e.npArtist) {
        const t = this.underXf(m, now);
        const flat = M3.translate(0, 0);
        for (let i = 0; i < m.npBands.length; i++) {
          const ep = m.npBands[i];
          this.quadAt(canvas, v.at(ep.part, Prop.A, now),
            ep.part === Part.NpURows ? flat : t, ep.box, to.scale.headerDrop, () => {
              this.restOf(canvas, to, now, 0);
            });
        }
      } else if (to !== null) {
        // T8 返回歌曲列表/专辑页：原版按行带逐条重绘整页（6~8 次 content+chrome），
        // 真机翻转最卡就在这里。整页只绘一次，用统一的 kT8Head 透明度配合翻转/缩放，
        // 视觉上仍是从暗到亮旋入，但每帧只画一遍目标页。
        const t = this.underXf(m, now);
        this.quadAt(canvas, ua, t, null, to.scale.headerDrop, () => {
          this.restOf(canvas, to, now, 0);
        });
      } else if (h !== null) {
        peek();
        const t = this.underXf(m, now);
        const bands = homeBands(h.scale, pk);
        for (let i = 0; i < bands.length; i++) {
          this.quadAt(canvas, ua, t, bands[i], 0, () => {
            h.paint.home(canvas, new HomeMove(1, -1, 0, 0, h.off), now);
          });
        }
        this.quadAt(canvas, v.at(Part.Sub, Prop.A, now), t, null, 0, () => {
          h.paint.home(canvas,
            new HomeMove(0, -1, 0, Roles.homeSubtitle.alpha, h.off, false), now);
        });
      }
      return;
    }

    const leave = (): void => {
      const lf = m.from;
      if (lf !== null && m.npBands.length > 0) {
        for (const ep of m.npBands) {
          const t = M3.translate(
            Math.round(v.at(ep.part, Prop.X, now)),
            Math.round(v.at(ep.part, Prop.Y, now)));
          this.quadAt(canvas, v.at(ep.part, Prop.A, now), t, ep.box, lf.scale.headerDrop, () => {
            this.restOf(canvas, lf, now, 0);
          });
        }
        return;
      }
      const la = v.at(Part.NpLeave, Prop.A, now);
      const t = this.cam(Part.NpLeave, Math.max(1, whole(Tok.motion_t7PaneD, p)), peye, cx, now);
      const from = m.from;
      if (front && h !== null) {
        this.quadAt(canvas, la, t, paneSrc, 0, () => {
          h.paint.front(canvas, now);
        });
        if (reachR !== null) {
          this.quadAt(canvas, la, t, reachR, 0, () => {
            h.paint.front(canvas, now);
          });
        }
      } else if (from !== null) {
        this.quadAt(canvas, la, t, null, from.scale.headerDrop, () => {
          this.restOf(canvas, from, now, 0);
        });
      } else if (h !== null) {
        this.quadAt(canvas, la, t, null, 0, () => {
          this.npHomeAt(canvas, h, v.t0, now);
        });
      }
      peek();
    };

    const opaque = e.npForm === NpForm.Page;
    if (opaque) {
      leave();
    }
    const camIn = this.cam(Part.NpIn, Math.max(1, whole(Tok.motion_t7Persp, p)), peye, cx, now);
    for (const part of NP_PARTS) {
      this.quadAt(canvas, v.at(part, Prop.A, now), camIn, null, 0, () => {
        np.paint.npPart(canvas, part, now);
      });
    }
    backRing();
    if (!opaque) {
      leave();
    }
  }

  /** T4n camera turn: leave page + home peek + home menu. */
  private turnOf(canvas: drawing.Canvas, m: MoveCtx, now: number): void {
    const v = this.move;
    const te = m.turnEye;
    if (te === null) {
      return;
    }
    const from = m.from;
    const h = m.home;
    if (from !== null) {
      const fp = from.paint;
      if (fp.grounded()) {
        this.dropped(canvas, from, () => {
          fp.ground(canvas, v.at(Part.LeaveGround, Prop.A, now), 0);
        });
      }
      this.quadAt(canvas, v.at(Part.Leave, Prop.A, now),
        quad(v.at(Part.Leave, Prop.R, now), te.out, 0, 0), null, from.scale.headerDrop, () => {
          fp.content(canvas, Content.rest(), now, m.leaveThumb);
          const c = fp.chrome();
          if (c !== null) {
            this.chromeDraw(canvas, c, now, 0);
            c.clearParts();
          }
        });
    }
    if (h === null) {
      return;
    }
    const pa = v.at(Part.Peek, Prop.A, now);
    if (pa > 0) {
      shifted(canvas, Math.round(v.at(Part.Peek, Prop.X, now)), 0, () => {
        h.paint.peek(canvas, pa, now);
      });
    }
    const sub = v.at(Part.Sub, Prop.A, now) * Roles.homeSubtitle.alpha;
    this.quadAt(canvas, v.at(Part.HomeTurn, Prop.A, now),
      this.cam(Part.HomeTurn, te.inD, te.inEye, te.cx, now), null, 0, () => {
        h.paint.home(canvas, new HomeMove(1, -1, 0, sub, h.off), now);
      });
  }

  /** Where a held leaving band sits this frame. */
  private leaveAt(held: Place, anchor: number, now: number): Place {
    const v = this.move;
    const ls = v.at(Part.Leave, Prop.S, now);
    const lx = Math.round(v.at(Part.Leave, Prop.X, now));
    const ly = v.at(Part.Leave, Prop.Y, now);
    if (ls === 1 && lx === 0 && ly === 0) {
      return held;
    }
    const ix = lx + (1 - ls) * held.xa;
    const iy = ly + (1 - ls) * anchor;
    const hs = held.s;
    return new Place(hs * ls,
      held.dx + (1 - hs) * held.xa + hs * ix,
      held.dy + (1 - hs) * held.ya + hs * iy, 0, 0);
  }

  /** T2w slide: home peek/menu then arriving rest rows. */
  private slide(canvas: drawing.Canvas, m: MoveCtx, now: number): void {
    const v = this.move;
    const h = m.home;
    const ha = v.at(Part.Home, Prop.A, now);
    if (h !== null && ha > 0) {
      layered(canvas, ha, () => {
        shifted(canvas, Math.round(v.at(Part.Home, Prop.X, now)), 0, () => {
          h.paint.peek(canvas, v.at(Part.Peek, Prop.A, now), now);
          h.paint.home(canvas, new HomeMove(1, -1, 0, m.ends.sub, h.off), now);
        });
      });
    }
    const to = m.to;
    const ca = v.at(Part.Content, Prop.A, now);
    if (to !== null && ca > 0) {
      layered(canvas, ca, () => {
        shifted(canvas, Math.round(v.at(Part.Content, Prop.X, now)), 0, () => {
          this.dropped(canvas, to, () => {
            this.restOf(canvas, to, now, m.arriveThumb);
          });
        });
      });
    }
  }

  /** Clip to the page then shift by `dx`, running `block`. */
  private leaving(canvas: drawing.Canvas, dx: number, block: () => void): void {
    if (dx === 0) {
      block();
      return;
    }
    clipped(canvas, 0, 0, canvas.getWidth(), canvas.getHeight(), () => {
      shifted(canvas, dx, 0, block);
    });
  }

  /** Draw the current transition frame. */
  drawMove(canvas: drawing.Canvas, now: number): void {
    const m = this.ctx;
    const v = this.move;
    const k = v.kind;
    if (k === MoveKind.T7 || k === MoveKind.T8) {
      this.npMove(canvas, m, now);
      return;
    }
    if (k === MoveKind.T4n && m.ends.turn) {
      this.turnOf(canvas, m, now);
      return;
    }
    const s = m.scale;
    if (s === null) {
      return;
    }
    if (k === MoveKind.T2w) {
      this.slide(canvas, m, now);
      return;
    }
    if (m.tail < 0) {
      m.tail = this.arriveTail(m, this.forms);
    }
    if (m.leaveTail < 0) {
      m.leaveTail = this.leaveTail(m);
    }
    const from = m.from;
    const to = m.to;
    const leaveG = from?.paint.grounded() === true;
    const arriveG = to?.paint.grounded() === true;
    let lg = leaveG ? v.at(Part.LeaveGround, Prop.A, now) : 0;
    const ag = (!arriveG || (leaveG && !v.has(Part.Ground, Prop.A)))
      ? 0 : v.at(Part.Ground, Prop.A, now);
    if (leaveG && arriveG && !v.has(Part.Ground, Prop.A)) {
      lg = 1;
    }
    const grounder = arriveG ? to : leaveG ? from : null;
    if (grounder !== null) {
      this.leaving(canvas, grounder === from ? m.leaveDx : 0, () => {
        this.dropped(canvas, grounder, () => {
          grounder.paint.ground(canvas, lg, ag);
        });
      });
    }
    const la = v.at(Part.Leave, Prop.A, now);
    const line: Edges | null = from === null ? null : from.paint.lineBand();
    const lineOn = line !== null && m.leaveAt === null && v.at(Part.Leave, Prop.S, now) === 1;
    if (from !== null && la > 0) {
      const lb = m.leaveBands;
      const held = m.leaveAt;
      const ls = v.at(Part.Leave, Prop.S, now);
      layered(canvas, la, () => {
        this.dropped(canvas, from, () => {
          let c: Content;
          if (held !== null) {
            c = Content.lift(lb, this.leaveAt(held, m.leaveAnchor, now), m.leaveCut, m.leaveTail, m.leaveBarX);
          } else {
            let pxv = v.at(Part.Leave, Prop.PX, now);
            let pyv = v.at(Part.Leave, Prop.PY, now);
            if (pxv === 0 && pyv === 0) {
              pxv = Tok.motion_contentX * canvas.getWidth();
              pyv = Tok.motion_contentY * canvas.getHeight();
            }
            c = Content.lift(null,
              new Place(ls, pxv - pxv * ls, pyv - pyv * ls + v.at(Part.Leave, Prop.Y, now), 0, 0),
              null, 0, Number.MAX_VALUE, lineOn && line !== null ? line.y1 : -1);
          }
          from.paint.content(canvas, c, now, m.leaveThumb);
        });
      });
    }
    const lpa = lineOn ? v.at(Part.LeavePivots, Prop.A, now) : 0;
    if (from !== null && line !== null && lpa > 0) {
      layered(canvas, lpa, () => {
        this.dropped(canvas, from, () => {
          shifted(canvas, Math.round(v.at(Part.LeavePivots, Prop.X, now)),
            Math.round(v.at(Part.LeavePivots, Prop.Y, now)), () => {
              clipped(canvas, line.x0, line.y0, line.x1, line.y1, () => {
                from.paint.rest(canvas, now);
              });
            });
        });
      });
    }
    const mo = m.morph;
    const morphing = mo !== null && now < v.t0 + v.wordEnd;
    const wa = mo !== null ? m.morphLook * v.at(Part.Word, Prop.A, now) : 0;
    const drawn = morphing && wa > 0;
    if (from !== null) {
      this.leaving(canvas, m.leaveDx, () => {
        this.dropped(canvas, from, () => {
          this.chromeOf(canvas, from, true, m, now, morphing, drawn, false);
        });
      });
    }
    const hs = m.home;
    if (hs !== null && (from === null || to === null)) {
      const look = new HomeMove(
        v.at(Part.Home, Prop.A, now),
        m.word !== null ? m.item : -1,
        to === null ? v.at(Part.Look, Prop.A, now) : 0,
        v.at(Part.Sub, Prop.A, now), hs.off);
      hs.paint.peek(canvas, v.at(Part.Peek, Prop.A, now), now);
      hs.paint.home(canvas, look, now);
    }
    const ca = v.at(Part.Content, Prop.A, now);
    const pr = m.pivotRow;
    const pivrow = to !== null && pr !== null && v.has(Part.Pivots, Prop.S);
    const pva = pivrow ? v.at(Part.Pivots, Prop.A, now) : 0;
    if (m.ends.thumb) {
      this.tileOf(canvas, m, now);
    }
    if (to !== null && ca > 0) {
      const cs = v.at(Part.Content, Prop.S, now);
      const cxv = Math.round(v.at(Part.Content, Prop.X, now));
      const image = k === MoveKind.T3z;
      layered(canvas, ca, () => {
        this.dropped(canvas, to, () => {
          let c: Content;
          if (m.rows) {
            c = Content.lift(bandsOrRest(to.paint),
              new Place(cs, cxv + (1 - cs) * m.xa, (1 - cs) * m.ya, 0, 0),
              m.cut, m.tail, m.barX);
          } else {
            const pxv = image ? v.at(Part.Content, Prop.PX, now) : Tok.motion_contentX * canvas.getWidth();
            const pyv = image ? v.at(Part.Content, Prop.PY, now) : Tok.motion_contentY * canvas.getHeight();
            const aline = to.paint.lineBand();
            const acut = pva > 0 && aline !== null && !image && cs === 1 &&
              v.at(Part.Content, Prop.Y, now) === 0;
            c = Content.lift(null,
              new Place(cs, pxv - pxv * cs, pyv - pyv * cs + v.at(Part.Content, Prop.Y, now), 0, 0),
              null, 0, Number.MAX_VALUE, acut && aline !== null ? aline.y1 : -1);
          }
          if (image) {
            placed(canvas, c.at, () => {
              const dd = to.scale.headerDrop;
              this.brush.setColor(Ink.BG);
              this.brush.setAlpha(255);
              canvas.attachBrush(this.brush);
              canvas.drawRect(0, -dd, canvas.getWidth(), canvas.getHeight() + dd);
              canvas.detachBrush();
              if (to.paint.grounded()) {
                to.paint.ground(canvas, 1, 0);
              }
            });
          }
          to.paint.content(canvas, c, now, m.arriveThumb);
        });
      });
    }
    if (!m.ends.thumb) {
      this.tileOf(canvas, m, now);
    }
    const tc: Chrome | null = to === null ? null : to.paint.chrome();
    if (pivrow && m.pivotReach < 0) {
      m.pivotReach = this.pivotReach(canvas.getWidth());
    }
    if (to !== null && pr !== null && tc !== null && pva > 0) {
      const rx = Math.max(pr.x1, m.pivotReach);
      const sc = v.at(Part.Pivots, Prop.S, now);
      const pxv = v.at(Part.Pivots, Prop.PX, now);
      const pyv = v.at(Part.Pivots, Prop.PY, now);
      layered(canvas, pva, () => {
        this.dropped(canvas, to, () => {
          placed(canvas, new Place(sc, pxv - pxv * sc + v.at(Part.Pivots, Prop.X, now), pyv - pyv * sc, 0, 0), () => {
            clipped(canvas, pr.x0, pr.y0, rx, pr.y1, () => {
              tc.headerPart = new ChromePart(0, 0, 1, true);
              this.chromeDraw(canvas, tc, now, rx);
              tc.clearParts();
              to.paint.pivotRowInk(canvas);
            });
          });
        });
      });
    }
    if (to !== null) {
      this.dropped(canvas, to, () => {
        this.chromeOf(canvas, to, false, m, now, morphing, drawn, pivrow);
      });
    }
    const hext = px(s.board.pivotTop, s.stdPpu) - px(Tok.page_headerBaseline, s.stdPpu);
    if (mo !== null && morphing && drawn) {
      const sc = v.at(Part.Word, Prop.S, now);
      const y = v.at(Part.Word, Prop.Y, now);
      const bottom = !mo.push && m.rowBottom >= 0
        ? m.rowBottom
        : wordBottom(s, y, sc, this.progress(Prop.S, sc), mo.b.header);
      this.spriteAt(canvas, mo.word.word, sc, v.at(Part.Word, Prop.X, now), y, wa, bottom);
    }
    if (to !== null && mo !== null && !mo.push && !morphing && m.ends.morphKind === MorphKind.Row) {
      const r = mo.b;
      const ra = r.look * ca;
      if (ra > 0) {
        this.spriteAt(canvas, r.word, r.s, r.x, r.y, ra, canvas.getHeight());
      }
    }
    const span = Math.max(1, Tok.motion_leave);
    const e = Math.min(Math.max(now - m.fadeAt, 0), span);
    for (let i = 0; i < m.fades.length; i++) {
      const f = m.fades[i];
      const a = f.a * (1 - e / span);
      if (a > 0) {
        this.spriteAt(canvas, f.word, f.s, f.x, f.y, a, Math.round(f.y + hext * f.s));
      }
    }
    const wd = m.word;
    if (mo === null && wd !== null && v.at(Part.Word, Prop.A, now) > 0) {
      this.wordOf(canvas, m, wd, s, now);
    }
    const lw = m.leaveWord;
    if (lw !== null && v.at(Part.LeaveWord, Prop.A, now) > 0) {
      const sc = v.at(Part.LeaveWord, Prop.S, now);
      let pxv = v.at(Part.LeaveWord, Prop.PX, now);
      let pyv = v.at(Part.LeaveWord, Prop.PY, now);
      if (pxv === 0 && pyv === 0) {
        pxv = m.ends.zoomX;
        pyv = m.ends.zoomY;
      }
      const x = pxv + (lw.pen - pxv) * sc + v.at(Part.LeaveWord, Prop.X, now);
      const y = pyv + (lw.base - pyv) * sc + v.at(Part.LeaveWord, Prop.Y, now);
      this.spriteAt(canvas, lw.word, sc, x, y,
        lw.alpha * v.at(Part.LeaveWord, Prop.A, now), Math.round(y + hext * sc));
    }
    const zw = m.zoom;
    if (zw !== null && v.at(Part.Zoom, Prop.A, now) > 0 && v.at(Part.Header, Prop.A, now) <= 0) {
      const sc = v.at(Part.Zoom, Prop.S, now);
      const pxv = v.at(Part.Zoom, Prop.PX, now);
      const pyv = v.at(Part.Zoom, Prop.PY, now);
      const y = pyv + (m.zoomBase - pyv) * sc;
      this.spriteAt(canvas, zw, sc, pxv + (m.zoomPen - pxv) * sc, y,
        m.zoomAlpha * v.at(Part.Zoom, Prop.A, now), Math.round(y + hext * sc));
    }
  }

  /** 0..1 progress of a leg from its first `from` to last `to`. */
  private progress(q: Prop, value: number): number {
    const l = this.move.span(Part.Word, q);
    if (l !== null && l[1] !== l[0]) {
      return Math.min(Math.max((value - l[0]) / (l[1] - l[0]), 0), 1);
    }
    return 1;
  }

  /** Draw the flying album tile. */
  private tileOf(canvas: drawing.Canvas, m: MoveCtx, now: number): void {
    const ts = m.tileSide;
    if (ts === null) {
      return;
    }
    const v = this.move;
    const a = v.at(Part.Tile, Prop.A, now);
    if (a > 0) {
      this.dropped(canvas, ts, () => {
        ts.paint.tile(canvas, m.album, v.at(Part.Tile, Prop.S, now),
          v.at(Part.Tile, Prop.X, now), v.at(Part.Tile, Prop.Y, now), a);
      });
    }
  }

  /** Draw the flying header/row word, including its home item face overlay. */
  private wordOf(canvas: drawing.Canvas, m: MoveCtx, wd: Word, s: Scale, now: number): void {
    const v = this.move;
    const k = v.kind;
    const sc = v.at(Part.Word, Prop.S, now);
    const y = v.at(Part.Word, Prop.Y, now);
    const wx = v.at(Part.Word, Prop.X, now);
    const p = Math.min(this.progress(Prop.S, sc), this.progress(Prop.Y, y));
    let look = m.wordLook;
    if (k === MoveKind.T3m || k === MoveKind.T3c || k === MoveKind.T4m) {
      look = lerp(Roles.pivotActive.alpha, look, k === MoveKind.T4m ? 1 - p : p);
    }
    const a = look * (1 - v.at(Part.Look, Prop.A, now));
    const bottom = wordBottom(s, y, sc, p, k === MoveKind.T2 || k === MoveKind.T3m);
    const fw = m.face;
    const faceA = fw !== null && v.has(Part.Word, Prop.S) ? v.at(Part.Face, Prop.A, now) : 0;
    const l = v.span(Part.Word, Prop.S);
    const itemS = l === null ? 0 : (k === MoveKind.T2 ? l[0] : l[1]);
    const fa = a * faceA;
    const faced = fw !== null && faceA > 0 && itemS > 0;
    if (faced && fw !== null) {
      this.spriteAt(canvas, fw, sc / itemS, wx, y, fa, bottom);
    }
    const wl = !faced ? a : (faceA >= 1 ? 0 : a * (1 - faceA) / (1 - fa));
    if (!faced || wl > 0) {
      this.spriteAt(canvas, wd, sc, wx, y, wl, bottom);
    }
  }

  /**
   * `chromeDraw`: the page header and its pivot strip, port of `Chrome.kt:204`.
   *
   * The original cached the header as a bitmap (`wordImage`) when nothing moved;
   * that is a performance cache, not a visual feature, so both the still and the
   * moving case draw the word here. The result is the same glyph run at the same
   * pen, with the header's own alpha and the pivot strip's four inks.
   */
  private chromeDraw(canvas: drawing.Canvas, c: Chrome, now: number, reach: number): void {
    const s: Scale = c.scale;
    const width: number = reach > 0 ? reach : canvas.getWidth();
    const hp: ChromePart = c.headerPart;
    this.brush.setAntiAlias(true);
    if (!hp.hidden) {
      const hy: number = hp.dy;
      const y0: number = hy - s.headerDrop;
      const y1: number = hy + px(s.board.pivotTop, s.stdPpu);
      clipped(canvas, 0, y0, width, y1, () => {
        const ha: number = (c.lit(Chrome.HEADER, now) ? Tok.alpha_full : c.headerAlpha) * hp.alpha;
        if (ha <= 0) {
          return;
        }
        this.brush.setColor(Ink.WHITE);
        this.brush.setAlpha(alpha255(ha));
        drawWord(canvas, this.brush, c.header, c.headerDrawX(now) + hp.dx,
          px(Tok.page_headerBaseline, s.stdPpu) + hp.dy);
      });
    }
    const row: number = c.row(now);
    clipped(canvas, 0, 0, width, s.heightPx, () => {
      for (let i = 0; i < c.count; i++) {
        const part: ChromePart = c.pivotParts[i];
        if (part.hidden) {
          continue;
        }
        const a: number = c.pivotAlpha(i, now) * part.alpha;
        if (a <= 0) {
          continue;
        }
        const w: Word = i === c.active ? c.pivots[i].active : c.pivots[i].rest;
        this.brush.setColor(Ink.WHITE);
        this.brush.setAlpha(alpha255(a));
        drawWord(canvas, this.brush, w, row + c.pivotOffset(i) + part.dx,
          px(s.board.page_pivotBaseline, s.ppu) + part.dy);
      }
    });
  }

  /** `paintRest`: draw a page's chrome when no turn is running. */
  paintRest(canvas: drawing.Canvas, c: Chrome | null, now: number): void {
    if (c !== null) {
      this.chromeDraw(canvas, c, now, canvas.getWidth());
    }
  }
}
