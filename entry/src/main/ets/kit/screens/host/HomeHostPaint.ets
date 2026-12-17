// Ported from kit/screens/.../host/HomeHostPaint.kt (GPL-3.0-or-later), the
// `LauncherHomePaint` that implements the transition painter's `HomePaint`.
//
// Fidelity notes.
//   * The quickplay panel is drawn by the host (it owns the layout, the ink, the
//     art cache and the press state), so this paint takes a `HomePanel` and
//     forwards the three panel members to it: `peek`, `front` and the panel's
//     width for `frontPane`. Without a panel — `quickplay = false` — the members
//     answer exactly what the original answers for `quickplay = false`:
//     `peekAlpha` is 0, `frontPane` stays null, and `peek` / `front` draw nothing.
//   * `frontPeek` is the original's own body (HomeHostPaint.kt:71-75): the menu
//     clipped to the right of the panel, under the panel's `t6(1)` transform, in
//     a layer at `alpha / Tok.motion_quickplayAlpha`.
//   * `peekRect` and `keyTile` are ported (HomeHostPaint.kt:55-61 / :63-67):
//     `peekRect` is the T8 close-to-peek strip — the panel's `frontPane` through
//     `qpProjection(0f)` grown by `PEEK_GROW` and cut at `homeTextX` — and
//     `keyTile` forwards to the host, which owns the press state and the offset.
//   * `home()` is the original's single line: `homeMenu(ink, menu, geo,
//     menu.restAt(now, ringLit), HomeLook(look.items, look.sel, look.selAlpha,
//     look.sub, mark = if (look.watermark) look.items else 0f), look.off, rec)`.
//     `rec` is gone in this port (no recorder), and `HomeLook`'s `ring` keeps
//     its default of `items`.
//   * `ringLit` is a getter upstream (`private val ringLit: Boolean`); it is a
//     callback here so the host can keep it live without rebuilding the paint.

import { drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../../gen/Tok';
import { Edges } from '../../Edges';
import { px } from '../../Fonts';
import { HomePaint, HomeMove, KeyTile, clipped, layered } from '../../stack/MoveTypes';
import { HomeGeo, HomeInk, HomeLook, HomeMenu } from '../../home/Home';
import { drawHomeMenu } from '../../home/HomeDraw';
import { Inks, Ink } from '../../np/NpDraw';
import { Word } from '../../text/Words';
import { M3, qpProjection, t6 } from '../../proj/Proj';
import { qpMenuLook } from '../../quickplay/Quickplay';

/** `PEEK_GROW` (HomeHostPaint.kt:32): how far `peekRect` grows its projected bounds. */
const PEEK_GROW: number = 2;

/**
 * `projectedBounds(r, m, grow)` (HomeHost.kt:247-262): the four corners of `r`
 * through `m`, floored, then grown. Top level in the original's host package,
 * so both `HomeHost` and `HomeHostPaint` call it.
 */
export function projectedBounds(r: Edges, m: M3, grow: number): Edges {
  let x0: number = 2147483647;
  let y0: number = 2147483647;
  let x1: number = -2147483648;
  let y1: number = -2147483648;
  const xs: number[] = [r.x0, r.x1];
  const ys: number[] = [r.y0, r.y1];
  for (let a = 0; a < xs.length; a++) {
    for (let b = 0; b < ys.length; b++) {
      const ix: number = Math.floor(m.mapX(xs[a], ys[b]));
      const iy: number = Math.floor(m.mapY(xs[a], ys[b]));
      x0 = Math.min(x0, ix);
      y0 = Math.min(y0, iy);
      x1 = Math.max(x1, ix);
      y1 = Math.max(y1, iy);
    }
  }
  return new Edges(x0 - grow, y0 - grow, x1 + grow, y1 + grow);
}

/**
 * `HomePanel`: what this paint needs from the host to draw the quickplay panel
 * while a turn is running. The host owns the layout, the ink, the art and the
 * press state, so the four members are its.
 */
export interface HomePanel {
  /** `qpLayout.panelPx` (HomeHostPaint.kt:53): how wide the panel is; 0 without a layout. */
  panelPx(): number;

  /** `qpPanel(l, …, t = 0f, aq = alpha, active = false, …)` (Quickplay.kt:638): the peeked panel. */
  peek(canvas: drawing.Canvas, alpha: number, now: number): void;

  /** `qpFront(...)` (Quickplay.kt:692): the panel in front — no transform, no layer. */
  front(canvas: drawing.Canvas, now: number): void;

  /** `keyTile()` (HomeHostPaint.kt:63-67): the key-focused tile and its reach, or null. */
  keyTile(): KeyTile | null;
}

/**
 * `ShellHomePanel`: the host's `HomePanel`, built from four callbacks.
 *
 * ArkTS does not take an object literal for an interface with methods (the same
 * rule that keeps `Pan` an object and not a literal), so the host hands the
 * paint this instead.
 */
export class ShellHomePanel implements HomePanel {
  private readonly panelPxOf: () => number;
  private readonly peekOf: (canvas: drawing.Canvas, alpha: number, now: number) => void;
  private readonly frontOf: (canvas: drawing.Canvas, now: number) => void;
  private readonly keyTileOf: () => KeyTile | null;

  constructor(panelPxOf: () => number,
    peekOf: (canvas: drawing.Canvas, alpha: number, now: number) => void,
    frontOf: (canvas: drawing.Canvas, now: number) => void,
    keyTileOf: () => KeyTile | null) {
    this.panelPxOf = panelPxOf;
    this.peekOf = peekOf;
    this.frontOf = frontOf;
    this.keyTileOf = keyTileOf;
  }

  panelPx(): number {
    return this.panelPxOf();
  }

  peek(canvas: drawing.Canvas, alpha: number, now: number): void {
    this.peekOf(canvas, alpha, now);
  }

  front(canvas: drawing.Canvas, now: number): void {
    this.frontOf(canvas, now);
  }

  keyTile(): KeyTile | null {
    return this.keyTileOf();
  }
}

/** `LauncherHomePaint`: the home menu as the transition painter sees it. */
export class LauncherHomePaint extends HomePaint {
  private readonly geo: HomeGeo;
  private readonly ink: HomeInk;
  private readonly menu: HomeMenu;
  private readonly ringLit: () => boolean;
  private readonly pageInks: Inks;
  private readonly panel: HomePanel | null;

  constructor(geo: HomeGeo, ink: HomeInk, menu: HomeMenu, ringLit: () => boolean,
    panel: HomePanel | null = null) {
    super();
    this.geo = geo;
    this.ink = ink;
    this.menu = menu;
    this.ringLit = ringLit;
    this.pageInks = new Inks(Ink.WHITE);
    this.panel = panel;
  }

  quickplay(): boolean {
    return this.panel !== null;
  }

  peekAlpha(at: number): number {
    return this.panel === null ? 0 : Tok.qpPeekAlpha * this.menu.peek(at);
  }

  baseline(item: number): number {
    return this.geo.baseline(item);
  }

  itemWord(item: number): Word | null {
    return item >= 0 && item < this.ink.names.length ? this.ink.names[item] : null;
  }

  /** `frontPane()` (HomeHostPaint.kt:53): the panel's rect — the whole window's height. */
  frontPane(): Edges | null {
    const w: number = this.panel === null ? 0 : this.panel.panelPx();
    return w > 0 ? new Edges(0, 0, w, this.geo.s.heightPx) : null;
  }

  /**
   * `peekRect()` (HomeHostPaint.kt:55-61): the strip the panel is left in when
   * now playing closes back to a peeked home — the front pane projected at
   * `t = 0`, grown, clipped to the window and cut at `homeTextX`.
   *
   * `frontPane()` is non-null in the original (`quickplay = false` is the only
   * null answer), so the null check here is this port's own guard for a layout
   * that is not built yet.
   */
  peekRect(): Edges | null {
    if (this.panel === null) {
      return null;
    }
    const fp: Edges | null = this.frontPane();
    if (fp === null) {
      return null;
    }
    const s = this.geo.s;
    const b: Edges = projectedBounds(fp, qpProjection(0, s.stdPpu), PEEK_GROW)
      .and(new Edges(0, 0, s.widthPx, s.heightPx));
    const pk: Edges = new Edges(0, b.y0, Math.min(b.x1, px(Tok.homeTextX, s.stdPpu)), b.y1);
    return pk.x1 <= pk.x0 || pk.y1 <= pk.y0 ? null : pk;
  }

  /** `keyTile()` (HomeHostPaint.kt:63-67): the key-focused tile, answered by the host. */
  keyTile(): KeyTile | null {
    return this.panel === null ? null : this.panel.keyTile();
  }

  peek(canvas: drawing.Canvas, alpha: number, now: number): void {
    this.panel?.peek(canvas, alpha, now);
  }

  front(canvas: drawing.Canvas, now: number): void {
    this.panel?.front(canvas, now);
  }

  /**
   * `frontPeek` (HomeHostPaint.kt:71-75): `clipRect(qpLayout.panelPx, 0, width,
   * height) { layered(alpha / Tok.motion_quickplayAlpha) { qpMenu(ink, menu,
   * geo, 1f, ringLit, now, homeOff()) } }` — the menu to the right of the panel,
   * at the panel's own front transform.
   */
  frontPeek(canvas: drawing.Canvas, alpha: number, now: number): void {
    const w: number = this.panel === null ? 0 : this.panel.panelPx();
    if (w <= 0) {
      return;
    }
    const s = this.geo.s;
    clipped(canvas, w, 0, s.widthPx, s.heightPx, () => {
      layered(canvas, alpha / Tok.motion_quickplayAlpha, () => {
        const m: M3 = t6(1, s.stdPpu, s.widthPx);
        canvas.save();
        const mat: drawing.Matrix = new drawing.Matrix();
        mat.setMatrix([m.a, m.b, m.c, m.d, m.e, m.f, m.g, m.h, m.i]);
        canvas.concatMatrix(mat);
        canvas.clipRect(drawing.RectUtils.makeLtrb(0, 0, s.widthPx, s.heightPx));
        drawHomeMenu(canvas, this.pageInks, this.ink, this.menu, this.geo,
          this.menu.restAt(now, this.ringLit()), qpMenuLook(1), 0);
        canvas.restore();
      });
    });
  }

  home(canvas: drawing.Canvas, look: HomeMove, now: number): void {
    drawHomeMenu(canvas, this.pageInks, this.ink, this.menu, this.geo,
      this.menu.restAt(now, this.ringLit()),
      new HomeLook(look.items, look.sel, look.selAlpha, look.sub, look.items,
        look.watermark ? look.items : 0),
      look.off);
  }
}
