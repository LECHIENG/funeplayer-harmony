// Ported 1:1 from kit/screens/.../settings/RowsPaint.kt (GPL-3.0-or-later) — the
// generic rows painter.
//
// What this file is. `RowsPaint<R, L>` (`RowsPaint.kt:20-59`) is the page
// painter every rows page hands to the transition painter: it reads the showing
// pivot and its row tops once at construction, exactly as the original does,
// and answers the base `PagePaint` questions from them — chrome, header, item,
// grounded, kind, top, bottom, count, scroll, rowY, ground, wordSide, row,
// thumbFade, thumb. The draw half it drives is `RowsDraw` (`RowsLayer.ets`).
// `SettingsPaint` (`SettingsPaint.ets`) is the port's settings-page version of
// it, specialised to `SettingRow` / `SettingLook` and folded into its own file;
// this is the generic base the EQ page's `EqPaint` stands on.
//
// Fidelity notes.
//   * `Color` is an ARGB `number`, as everywhere else in this port.
//   * `rec: DrawRecord?` and `name: String` are gone with the recorder, the way
//     `SettingsPaint.ets` drops them.
//   * `bands` and `accent` fed `pageGround(bands, accent, leave, arrive)` and
//     the recorder's `thumbParts`; the recorder is gone, and the ground is the
//     ported `pageGround`, exactly as `SettingsPaint` has it.
//   * `m.pane(p).px` is `m.paneOf(p).px`.
//   * `chrome.pivots.getOrNull(a)` is an index read that may answer undefined.
//   * The paint is built per frame by the host, so `p` and `tops` are read once
//     at construction, as in the original.
//   * The layer's own draw (`RowsLayer.kt:216-251`) has no layer body to live in
//     here, so it is `rest()`: the live column rides `dragX` and is not drawn
//     while a switch runs, and the switching side is drawn through the motion's
//     `dx` / `alpha`. `SettingsPaint.rest()` carries the same two halves for the
//     settings page.

import { drawing } from '@kit.ArkGraphics2D';
import { Chrome, PivotInk } from '../../../Chrome';
import { Roles, px } from '../../../Fonts';
import { Tok } from '../../../../gen/Tok';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, WordSide, layered, shifted } from '../../../stack/MoveTypes';
import type { Word } from '../../../text/Words';
import { ThumbRect } from '../../../Thumb';
import { Band, pageGround } from '../../../Ground';
import { drawThumb } from '../../../np/LyricsDraw';
import { headerSide } from '../hub/HubPagePaint';
import type { RowsDraw, PageSideOf } from './RowsLayer';
import type { RowsPage } from './RowsPage';

/** `RowsPaint<R, L>` (RowsPaint.kt:20-59): a rows page as a `PagePaint`. */
export class RowsPaint<R, L> extends PagePaint {
  private readonly d: RowsDraw<R, L>;
  private readonly chrome_: Chrome;
  private readonly item_: number;
  private readonly m: RowsPage<R>;
  /** `p` (RowsPaint.kt:28): the pivot this paint was built for. */
  protected readonly p: number;
  private readonly tops: number[];
  /** `bands` (RowsPaint.kt:24): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent` (RowsPaint.kt:25): the colour the page ground tints towards. */
  private readonly accent: number;
  private readonly brush: drawing.Brush;

  constructor(d: RowsDraw<R, L>, chrome: Chrome, item: number, bands: Band[], accent: number) {
    super();
    this.d = d;
    this.chrome_ = chrome;
    this.item_ = item;
    this.m = d.m;
    this.p = d.m.pivot;
    this.tops = d.m.tops(this.p);
    this.bands_ = bands;
    this.accent = accent;
    this.brush = new drawing.Brush();
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_.header;
  }

  item(): number {
    return this.item_;
  }

  grounded(): boolean {
    return true;
  }

  kind(): PageKind {
    return PageKind.Hub;
  }

  top(): number {
    return this.d.top;
  }

  bottom(): number {
    return this.d.bottom;
  }

  count(): number {
    return this.tops.length;
  }

  /** `scroll` (RowsPaint.kt:36): the showing pivot's pane offset. */
  scroll(): number {
    return this.m.paneOf(this.p).px;
  }

  /** `rowY(i)` (RowsPaint.kt:38): past the last row, the list's end. */
  rowY(i: number): number {
    return this.d.top + (i < this.tops.length ? this.tops[i] : this.m.content(this.p));
  }

  /** `ground(leave, arrive)` (RowsPaint.kt:40): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.d.s.widthPx, this.d.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /**
   * `wordSide(pivot)` (RowsPaint.kt:42-48): the active pivot label as a morph
   * source, or the header's own when there is no label or no `side`.
   */
  wordSide(pivot: boolean): WordSide | null {
    const a: number = this.chrome_.active;
    const w: PivotInk | undefined = pivot ? this.chrome_.pivots[a] : undefined;
    const side: PageSideOf | null | undefined = this.d.side;
    if (w === undefined || side === undefined || side === null) {
      return headerSide(this.chrome_, this.d.s);
    }
    return side(w.active.text, Roles.pivotActive, Roles.pivotActive.alpha, this.chrome_.pivotX(a),
      px(this.d.s.board.page_pivotBaseline, this.d.s.ppu), a);
  }

  /** `row(i, y, now)` (RowsPaint.kt:50-53). */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const rows: R[] = this.m.rows(this.p);
    if (i < 0 || i >= rows.length) {
      return;
    }
    const r: R = rows[i];
    const look: L = this.d.look(this.p, i, now);
    shifted(canvas, 0, y, (): void => {
      this.d.row(canvas, r, look);
    });
  }

  /**
   * `rest`: the page at rest, or the switching layer while a pivot switch runs.
   *
   * RowsLayer.kt:216-221 puts the live column at `alpha = 0` while switching and
   * lets it ride `dragX` otherwise; RowsLayer.kt:237-251 draws the side's own
   * content through the motion's `dx` and `alpha`, with the incoming side's look
   * clock starting at `at + motion_pivotOut`.
   */
  rest(canvas: drawing.Canvas, now: number): void {
    const m: RowsPage<R> = this.m;
    const at: number | null = m.switchAt;
    if (at === null || !m.switching(now)) {
      const drag: number = m.dragX(now, this.d.s.ppu);
      const ov: number = m.over;
      if (drag === 0 && ov === 0) {
        super.rest(canvas, now);
      } else {
        shifted(canvas, drag, -ov, (): void => {
          super.rest(canvas, now);
        });
      }
      return;
    }
    const side: number = m.side(now);
    const shownAt: number = side === m.pivot ? at + Tok.motion_pivotOut : at;
    const dx: number = m.motion.dx(now, this.d.s.ppu);
    const a: number = m.motion.alpha(now);
    layered(canvas, a, (): void => {
      shifted(canvas, dx, 0, (): void => {
        this.d.content(canvas, side, m.paneOf(side).px, (r: number): L => this.d.look(side, r, shownAt));
      });
    });
  }

  /** `thumbFade(at)` (RowsPaint.kt:55). */
  thumbFade(at: number): number {
    return this.m.fade.at(at);
  }

  /** `thumb(fade)` (RowsPaint.kt:57-60). */
  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.d.thumbAt(this.p, this.scroll());
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
