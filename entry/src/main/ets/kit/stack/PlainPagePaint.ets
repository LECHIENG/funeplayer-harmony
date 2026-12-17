// Generic placeholder PagePaint for the pages that have not been ported yet
// (album / artist / albcol / lists / history / settings / eq / rescan / art).
//
// It implements the `PagePaint` contract in kit/stack/MoveTypes.ets directly.
// Every number the page needs is handed in by the caller, so this class invents
// no page geometry: the top, bottom, count, row pitch, focus item and grounded
// flag are all explicit constructor arguments, and the optional Chrome, header
// word, per-row text/word and tile rectangle are what the transition painter
// may read back.
//
// M2 scope: the goal here is only that a hub -> plain-page transition can be
// driven through MovePaint without throwing. A row draws an honest minimal
// amount: its text word (when one was supplied) plus a faint hairline under the
// row. The real row painters (rings, art slots, secondary lines, tiles) land
// with the pages themselves, not here.
//
// Fidelity notes.
//   * Alpha goes through kit/Alpha.ets `alpha255()` (0-255 integer), per the
//     drawing SDK's Brush/Pen.setAlpha.
//   * Words are built the same way NpMeasure.homeInk / HomeDraw do it: role
//     rolePx + roleFont, a TextFace pair, cached per-file coverage, the board's
//     `fontHanMinPx` and the default Bidi direction.
//   * ArkTS: no extension functions, no destructuring, no tuples, no `for..in`,
//     no function expressions passed around, no `any`; every type is explicit.

import { drawing } from '@kit.ArkGraphics2D';
import { Chrome } from '../Chrome';
import { Edges } from '../Edges';
import { Metrics, Role, Roles, Scale, px, roleFont, rolePx } from '../Fonts';
import { Layout } from '../Layout';
import { alpha255 } from '../Alpha';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, word } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import { Tok } from '../../gen/Tok';
import { Ink } from '../np/NpDraw';
import { PageKind } from './PageStack';
import { PagePaint } from './MoveTypes';

function f(v: number): number {
  return Math.fround(v);
}

/**
 * `PlainPagePaint`: a minimal, non-throwing PagePaint for an unported page.
 *
 * The caller owns the real geometry; this paint only turns those numbers into
 * the values MovePaint asks for, and paints a placeholder row.
 */
export class PlainPagePaint extends PagePaint {
  private readonly s: Scale;
  private readonly kind_: PageKind;
  private readonly top_: number;
  private readonly bottom_: number;
  private readonly count_: number;
  private readonly rowHeight_: number;
  private readonly item_: number;
  private readonly grounded_: boolean;
  private readonly chrome_: Chrome | null;
  private readonly header_: Word | null;
  private readonly rows_: (Word | string)[];
  private readonly tile_: Edges | null;
  private readonly covers = new Map<number, Cover>();
  private readonly textBrush: drawing.Brush;
  private readonly lineBrush: drawing.Brush;

  /**
   * Constructor.
   *
   * @param s         the resolved scale for the window
   * @param kind      the page kind the stack treats this as
   * @param top       content top edge, in pixels
   * @param bottom    content bottom edge, in pixels
   * @param count     how many rows the page has
   * @param rowHeight row pitch in pixels
   * @param item      the focus item index, or -1 when none
   * @param grounded  whether the page owns its own ground backdrop
   * @param chrome    optional Chrome, read back by `chrome()`
   * @param header    optional header word; `header()` returns it when present
   * @param rows      per-row text or pre-shaped word; missing rows draw hairline only
   * @param tile      optional explicit tile rectangle, read back by `tileRect()`
   */
  constructor(s: Scale, kind: PageKind, top: number, bottom: number, count: number,
    rowHeight: number, item: number, grounded: boolean,
    chrome: Chrome | null = null, header: Word | null = null,
    rows: (Word | string)[] = [], tile: Edges | null = null) {
    super();
    this.s = s;
    this.kind_ = kind;
    this.top_ = top;
    this.bottom_ = bottom;
    this.count_ = count;
    this.rowHeight_ = rowHeight;
    this.item_ = item;
    this.grounded_ = grounded;
    this.chrome_ = chrome;
    this.header_ = header;
    this.rows_ = rows;
    this.tile_ = tile;
    this.textBrush = new drawing.Brush();
    this.textBrush.setColor(Ink.WHITE);
    this.textBrush.setAntiAlias(true);
    this.lineBrush = new drawing.Brush();
    this.lineBrush.setColor(Tok.color_border);
    this.lineBrush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.header_;
  }

  item(): number {
    return this.item_;
  }

  grounded(): boolean {
    return this.grounded_;
  }

  kind(): PageKind {
    return this.kind_;
  }

  top(): number {
    return this.top_;
  }

  bottom(): number {
    return this.bottom_;
  }

  count(): number {
    return this.count_;
  }

  /** `above`: content sitting above the clip line, reused from the shared layout. */
  above(): number {
    return Layout.above(this.s);
  }

  rowY(i: number): number {
    return this.top_ + i * this.rowHeight_;
  }

  /**
   * `ground`: a placeholder has no ported backdrop bands or accent, so this is
   * an empty body. The real page ground lands with that page's painter.
   */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
  }

  tileRect(album: number): Edges | null {
    return this.tile_;
  }

  /** Build a row word in the plain list-primary role. */
  private makeWord(text: string, role: Role): Word {
    const s = this.s;
    const size = rolePx(role, s, s.ppu);
    const file = roleFont(role, s, s.ppu);
    const style = new TextFace(file, size, f(role.tracking * s.ppu) / size);
    const regular = new TextFace(file, size, style.track);
    let cover = this.covers.get(file);
    if (cover === undefined) {
      cover = Cover.ofFile(file);
      this.covers.set(file, cover);
    }
    return word(text, role.cased, style, regular, cover, s.board.fontHanMinPx,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  }

  /** Resolve row `i`'s word, or null when the row has no text. */
  private rowWord(i: number): Word | null {
    if (i < 0 || i >= this.rows_.length) {
      return null;
    }
    const v = this.rows_[i];
    if (typeof v === 'string') {
      if (v.length === 0) {
        return null;
      }
      return this.makeWord(v, Roles.listPrimary);
    }
    return v;
  }

  /** Faint hairline under a row, kept inside the content edges. */
  private hairline(canvas: drawing.Canvas, y: number): void {
    const left = px(Tok.hubEdge, this.s.ppu);
    const right = px(this.s.w - Tok.hubEdge, this.s.ppu);
    const y0 = y + this.rowHeight_ - 1;
    this.lineBrush.setAlpha(alpha255(0.35));
    canvas.save();
    canvas.attachBrush(this.lineBrush);
    canvas.drawRect(left, y0, right, y0 + 1);
    canvas.detachBrush();
    canvas.restore();
  }

  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    if (i < 0 || i >= this.count_) {
      return;
    }
    const w = this.rowWord(i);
    if (w !== null) {
      const role = Roles.listPrimary;
      const size = rolePx(role, this.s, this.s.ppu);
      const baseline = Metrics.centered(y, this.rowHeight_, size);
      const x = px(Tok.hubEdge, this.s.ppu);
      this.textBrush.setAlpha(alpha255(role.alpha));
      canvas.attachBrush(this.textBrush);
      drawWord(canvas, this.textBrush, w, x, baseline);
      canvas.detachBrush();
    }
    this.hairline(canvas, y);
  }
}
