// Ported from kit/kit/.../Scale.kt: the scale() entry point (GPL-3.0-or-later).
//
// The Android build folds a physical-PPI probe into scale() (pagePpu /
// phonePanel / coast) so that a page can render at true pixel density on
// high-PPI panels. HarmonyOS exposes no equivalent per-window xdpi, so that
// branch is dropped and scale() always returns the fit scale; everything the
// player draws is driven by ppu, board and the canvas helpers, which are
// unchanged.

import { Tok } from '../gen/Tok';
import { Board, Boardv1 } from '../gen/TokBoard';
import { tokFit } from '../gen/TokFit';
import { Insets, Nav, Scale, Surface, Window, px, navMode, roundToInt } from './Fonts';

const HALF = 2;

/** `TokBoard.v1.canvasH`: Scale.kt divides the height by the board, not by a literal. */
const V1_CANVAS_H: number = new Boardv1().canvasH;

function build(w: Window, nav: Nav, surface: Surface, stdPpu: number, widthPx: number,
  left: number, board: Board): Scale {
  const stdH = w.heightPx / stdPpu;
  const navOn = nav === Nav.Buttons && w.navigationBars.bottom > 0
    && surface !== Surface.Home && surface !== Surface.Saver;
  return new Scale(
    stdPpu,
    stdPpu,
    widthPx / stdPpu,
    stdH,
    stdH,
    left,
    widthPx,
    w.heightPx,
    board,
    nav,
    navOn,
    navOn ? (w.heightPx - w.navigationBars.bottom) / stdPpu : stdH,
    nav !== Nav.Gesture,
    nav !== Nav.Gesture,
    surface === Surface.Home || surface === Surface.Page,
    Math.max(0, w.statusBars.top / stdPpu - (Tok.statusTop + Tok.statusHeight)),
    nav === Nav.Buttons && !navOn ? Math.max(0, w.navigationBars.bottom / stdPpu - Tok.navH) : 0,
    w.ime.bottom > 0 ? (w.heightPx - w.ime.bottom) / stdPpu : null,
    0);
}

/**
 * The scale for a window: ppu is the smaller of the width and height fits, the
 * canvas is centred when the window is wider than 240u, and the board comes
 * from TokFit so every board token matches the window height.
 */
export function scale(w: Window, nav: Nav, surface: Surface): Scale {
  const stdPpu = Math.min(w.widthPx / Tok.canvasW, w.heightPx / V1_CANVAS_H);
  const widthPx = Math.min(w.widthPx, px(Tok.canvasW, stdPpu));
  const sideL = Math.max(w.navigationBars.left, w.cutout.left);
  const sideR = Math.max(w.navigationBars.right, w.cutout.right);
  const left = widthPx < w.widthPx
    ? sideL + roundToInt((w.widthPx - sideL - sideR - widthPx) / HALF)
    : 0;
  return build(w, nav, surface, stdPpu, widthPx, left, tokFit(w.heightPx / stdPpu, stdPpu));
}

export function scaleFor(w: Window, surface: Surface): Scale {
  return scale(w, navMode(w), surface);
}

/** Scale.kept(): the same scale with the fit layer flattened away. */
export function kept(s: Scale): Scale {
  return new Scale(
    s.stdPpu, s.stdPpu, s.widthPx / s.stdPpu, s.heightPx / s.stdPpu, s.stdH,
    s.left, s.widthPx, s.heightPx, s.board, s.nav, s.navOn, s.stdContentBottom,
    s.edgeBack, s.bottomSwipe, s.statusBar, s.stdStatusOverlap, s.stdNavOverlap,
    s.stdImeTop, s.headerDrop);
}

/** Scale.dropped(d): the scale with the top d pixels removed. */
export function dropped(s: Scale, d: number): Scale {
  return new Scale(
    s.ppu, s.stdPpu, s.w, s.h - d / s.ppu, s.stdH - d / s.ppu,
    s.left, s.widthPx, s.heightPx - d, s.board, s.nav, s.navOn,
    s.stdContentBottom - d / s.stdPpu, s.edgeBack, s.bottomSwipe, s.statusBar,
    s.stdStatusOverlap, s.stdNavOverlap,
    s.stdImeTop !== null ? s.stdImeTop - d / s.stdPpu : null, d);
}

export function emptyInsets(): Insets {
  return new Insets(0, 0, 0, 0);
}
