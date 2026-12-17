// Ported 1:1 from kit/screens/.../music/hub/Grid.kt (geometry half) (GPL-3.0-or-later).
//
// The hub's grid pivot: how many tiles fit across the window, where each one
// sits, and where its letter glyph and caption band go. The drawing half
// (`gridCell`, `artTile`, `letterTile`) needs a text measurer and a DrawScope
// and lives in the painter, exactly as in the original.
//
// Fidelity notes.
//   * Everything is computed in `stdPpu`, not `ppu`: the original's `HubGrid`
//     takes `s.stdPpu` and converts the window width with it. The port's grid
//     used `ppu` and mixed a u width (`s.w`) with px insets, which is what left
//     the tiles a few pixels wide.
//   * `w` is `Tok.canvasW` when the window is exactly the standard canvas width,
//     otherwise `widthPx / stdPpu`. That branch is what keeps a 240u canvas on
//     the nose instead of a rounding artefact.
//   * `gridCols` grows `n` while another tile still fits between the two
//     `gridX` margins — the loop is the original's, not a division.

import { Scale, px } from '../../../Fonts';
import { Edges } from '../../../Edges';
import { Tok } from '../../../../gen/Tok';

/** `HALF`: divisor used to centre the tile block in the window. */
const HALF = 2;

/** `gridCols(w)`: how many tiles fit across a width in u — Grid.kt:36-40. */
export function gridCols(w: number): number {
  let n = 1;
  while (Tok.gridX + (n + 1) * Tok.gridTile + n * Tok.gridGap <= w - Tok.gridX) {
    n++;
  }
  return n;
}

/** `HubGrid`: the grid pivot's geometry — Grid.kt:42-68. */
export class HubGrid {
  readonly s: Scale;
  private readonly sp: number;
  private readonly w: number;
  /** How many tiles a row holds; the map is built with this count. */
  readonly cols: number;
  private readonly left: number;
  readonly tile: number;
  readonly pitch: number;
  readonly cellH: number;
  readonly drop: number;
  readonly sub: number;
  readonly band: number;
  readonly border: number;

  constructor(s: Scale) {
    this.s = s;
    this.sp = s.stdPpu;
    this.w = s.widthPx === px(Tok.canvasW, this.sp) ? Tok.canvasW : s.widthPx / this.sp;
    this.cols = gridCols(this.w);
    this.left = (this.w - this.cols * Tok.gridTile - (this.cols - 1) * Tok.gridGap) / HALF;
    this.tile = px(Tok.gridTile, this.sp);
    this.pitch = px(Tok.tileRowPitch, this.sp);
    this.cellH = px(Tok.tileCellH, this.sp);
    this.drop = px(Tok.tileCaptionDrop, this.sp);
    this.sub = px(Tok.tileCaptionDrop + s.board.tileCaptionPitch, this.sp);
    this.band = px(s.board.tileCaptionBand, this.sp);
    this.border = px(Tok.focus_border, this.sp);
  }

  /** `x(k)`: the left edge of column `k`, in px. */
  x(k: number): number {
    return px(this.left + k * (Tok.gridTile + Tok.gridGap), this.sp);
  }

  /** `tileAt(k, top)`: the square tile of column `k` at `top`. */
  tileAt(k: number, top: number): Edges {
    const x0 = this.x(k);
    return new Edges(x0, top, x0 + this.tile, top + this.tile);
  }

  /** `colAt(x)`: which column a px x falls in, or -1 between tiles. */
  colAt(x: number): number {
    for (let k = 0; k < this.cols; k++) {
      const x0 = this.x(k);
      if (x >= x0 && x < x0 + this.tile) {
        return k;
      }
    }
    return -1;
  }

  /** `letterBorder(focused)`: the letter tile's border width in px. */
  letterBorder(focused: boolean): number {
    return px(focused ? Tok.letterTileBorderFocused : Tok.letterTileBorder, this.sp);
  }

  /** `letterRight(t)`: where a letter glyph's right edge sits. */
  letterRight(t: Edges): number {
    return t.x1 - px(Tok.letterInsetX, this.sp);
  }

  /** `letterBaseline(t)`: the letter glyph's baseline. */
  letterBaseline(t: Edges): number {
    return t.y1 - px(Tok.letterInsetBaseline, this.sp);
  }
}
