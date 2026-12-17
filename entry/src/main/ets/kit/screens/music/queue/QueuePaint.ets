// Ported 1:1 from kit/screens/.../music/queue/QueuePaint.kt (GPL-3.0-or-later).
//
// The queue page's painter: the same list machinery the playlists and list-view
// pages use, over the queue's own rows. The count line is the page's own
// "index of size" and the empty hint is `QueueModel.line()`, so this painter
// differs from `ListViewPaint` only in which model text it draws, which count
// it reports (`rowsShown`, not the window total) and `queue()` being true.
//
// Fidelity notes.
//   * `QueueDraw` (QueuePaint.kt:50-78) is folded into `ListPaneDraw`: its `ink`
//     / `keep` / `lines` halves are exactly that class, and its `row` half is
//     `ListPaneDraw.paneRow`. Same split as the port's `ListViewPaint`.
//   * `wordSide` returns `headerSide(chrome, geo.s)` — the page header as a
//     morph source.
//   * `ground` is the ported `pageGround(bands, accent, leave, arrive)`, as
//     QueuePaint.kt:89 has it.
//   * `QueuePaint.row` passes `focusShown = true` to both `look` and the row
//     painter, exactly as the original does (the layer's own `titleShown` is a
//     M8-d concern).
//   * `DrawRecord` / `name` arguments are dropped, as everywhere else in this
//     port.

import { drawing } from '@kit.ArkGraphics2D';
import { Chrome } from '../../../Chrome';
import { Scale } from '../../../Fonts';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, WordSide, clipped } from '../../../stack/MoveTypes';
import type { Word } from '../../../text/Words';
import { RowModel, Rows } from '../../../Rows';
import { RowInk, rowInk } from '../../../RowsPaint';
import { Band, pageGround } from '../../../Ground';
import { ThumbRect } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { ListGeo, ListPaneDraw, listLines, listWords } from '../lists/ListPane';
import { headerSide } from '../hub/HubPagePaint';
import { QueueModel } from './QueueModel';

/** `QueueGeo(s)`: ListGeo at the queue rows' top, song pitch. */
export function queueGeo(s: Scale): ListGeo {
  return new ListGeo(s, s.board.queueRowsTop, Rows.pitch(s, false));
}

/** `QueuePaint` — QueuePaint.kt:80-117. */
export class QueuePaint extends PagePaint {
  private readonly m: QueueModel;
  private readonly geo: ListGeo;
  private readonly d: ListPaneDraw;
  private readonly chrome_: Chrome | null;
  /** `bands` (QueuePaint.kt:72): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent` (QueuePaint.kt:73): the colour the page ground tints towards. */
  private readonly accent: number;
  private readonly brush: drawing.Brush;

  constructor(m: QueueModel, s: Scale, chrome: Chrome | null, bands: Band[], accent: number,
    accentOff: boolean) {
    super();
    this.m = m;
    this.geo = queueGeo(s);
    this.d = new ListPaneDraw(this.geo,
      (r: RowModel): RowInk => rowInk(r, s, accentOff), listWords(s), accent, accentOff);
    this.chrome_ = chrome;
    this.bands_ = bands;
    this.accent = accent;
    this.brush = new drawing.Brush();
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_ === null ? null : this.chrome_.header;
  }

  item(): number {
    return -1;
  }

  grounded(): boolean {
    return true;
  }

  kind(): PageKind {
    return PageKind.Plain;
  }

  top(): number {
    return this.geo.top;
  }

  bottom(): number {
    return this.geo.bottom;
  }

  count(): number {
    return this.m.rowsShown;
  }

  scroll(): number {
    return this.m.track.q;
  }

  /** `queue`: the transition painter may treat this page as the queue. */
  queue(): boolean {
    return true;
  }

  rowY(i: number): number {
    return this.geo.top + i * this.geo.pitch;
  }

  /** `ground(leave, arrive)` (QueuePaint.kt:89): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.d.s.widthPx, this.d.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /** `row(i, y, now)`: one row, through the pane's press/glow state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const model = this.m.rowModel(i);
    if (model === null) {
      return;
    }
    const look = this.m.look(i, now, true);
    this.d.paneRowCached(canvas, y, this.m.pane.glow, look, model, true);
  }

  /** `rest`: the count/empty lines, then every row the band shows. */
  rest(canvas: drawing.Canvas, now: number): void {
    this.d.beginRasterFrame();
    const restT0: number = Date.now();
    listLines(canvas, this.geo, this.d.words, this.m.countLine(), 1, this.m.line());
    if (this.m.rowsShown === 0) {
      return;
    }
    const off = this.m.track.q;
    const pitch = this.geo.pitch;
    const first = Math.max(0, Math.floor(off / pitch));
    const last = Math.min(this.m.rowsShown - 1,
      Math.floor((off + this.geo.view - 1) / pitch));
    const w = canvas.getWidth();
    for (let r = first; r <= last; r++) {
      const y = this.geo.top + r * pitch - off - this.m.over;
      clipped(canvas, 0, this.geo.top, w, this.geo.bottom, (): void => {
        this.row(canvas, r, y, now);
      });
    }
    this.d.logRasterPass(restT0);
  }

  /** `wordSide(pivot)` — QueuePaint.kt:91: the header as a morph source. */
  wordSide(_pivot: boolean): WordSide | null {
    return this.chrome_ === null ? null : headerSide(this.chrome_, this.geo.s);
  }

  thumbFade(at: number): number {
    return this.m.fade.at(at);
  }

  /** `thumb`: the scrollbar, when the queue is longer than the band. */
  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.geo.thumb(this.m.rowsShown, this.scroll());
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
