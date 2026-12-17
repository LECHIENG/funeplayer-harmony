// Ported 1:1 from kit/screens/.../music/lists/ListViewModel.kt and
// ListViewPaint.kt / ListViewLayer.kt (GPL-3.0-or-later).
//
// The generic listing page: the songs of a playlist or of favorites, read a
// window at a time through `Paging` and drawn with the same `ListPane` machinery
// the playlists page uses (`ListViewGeo` = ListGeo at `board.queueRowsTop`,
// song pitch).
//
// Fidelity notes.
//   * `suspend fun show` is an ordinary call — the library answers synchronously.
//     The host reads once per frame with the same AHEAD_ROWS window the original
//     layer asks for; `Paging.show` answers early when the window already covers.
//   * Listing mutations are detected by comparing the current page revision to
//     the paging window; a changed revision reloads the visible window and
//     clamps the current row. Writable row targets are exposed by `target`.
//   * `viewHeader()` (pageHeader's size and alpha, listCollection's weight and
//     case) is not built with its own role: the host makes the chrome with
//     `chromeOf`, which measures the title in `Roles.pageHeader`. The header's
//     text and position are the same; the weight/case difference is not.
//   * `wordSide` returns `headerSide(chrome, s)` — the page header as a morph
//     source, built on first use.
//   * `ground` is the ported `pageGround(bands, accent, leave, arrive)`, as
//     ListViewPaint.kt:87 has it.
//   * `QUEUE_EMPTY` is declared in queue/QueueModel.kt and imported from there,
//     as the original's `ListViewPaint` imports it.

import { drawing } from '@kit.ArkGraphics2D';
import { Kind, LibraryView, Listing, Row } from '../../../api/Library';
import { Chrome } from '../../../Chrome';
import { Scale } from '../../../Fonts';
import { Tok } from '../../../../gen/Tok';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, WordSide, clipped } from '../../../stack/MoveTypes';
import type { Word } from '../../../text/Words';
import { RowModel, Rows } from '../../../Rows';
import { RowInk, rowInk } from '../../../RowsPaint';
import { Band, pageGround } from '../../../Ground';
import { RowTrack } from '../../../np/ThumbFade';
import { ThumbRect } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { MusicPage, PageModel } from '../MusicPage';
import { Paging } from '../Paging';
import { QUEUE_EMPTY } from '../queue/QueueModel';
import { songsLabel } from '../hub/HubMap';
import { headerSide } from '../hub/HubPagePaint';
import { SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';
import { ListGeo, ListLook, ListPane, ListPaneDraw, listLines, listWords } from './ListPane';

/** `ListViewGeo(s)`: ListGeo at the queue rows' top, song pitch. */
export function listViewGeo(s: Scale): ListGeo {
  return new ListGeo(s, s.board.queueRowsTop, Rows.pitch(s, false));
}

/** `ViewKey`: the revision and generation a window was read from. */
export class ViewKey {
  readonly revision: number;
  readonly generation: number;

  constructor(revision: number, generation: number) {
    this.revision = revision;
    this.generation = generation;
  }

  equals(o: ViewKey | null): boolean {
    if (o === null) {
      return false;
    }
    return this.revision === o.revision && this.generation === o.generation;
  }
}

/** `ListViewModel` — ListViewModel.kt:44-145. */
export class ListViewModel extends PageModel {
  readonly listing: Listing;
  readonly paging: Paging;
  readonly pane: ListPane;
  /** `head`: the playlist row this page was opened from, if any. */
  head: Row | null = null;
  /** `chrome`: the measured header, built once the first time it is drawn. */
  chrome: Chrome | null = null;
  /** `current`: the track on air, so its row keeps the accent. */
  current: number | null = null;
  /** 列表超滚位移（px，来自 ListTouch.over），列表页按 -over 平移行实现回弹。 */
  over: number = 0;
  private loaded_: boolean = false;
  private total_: number = 0;

  constructor(entry: number, listing: Listing) {
    super(entry, MusicPage.listView(listing));
    this.listing = listing;
    this.paging = new Paging(listing);
    this.pane = new ListPane();
    this.pane.paging = this.paging;
  }

  /** `track`: the pane's scroll offset. */
  get track(): RowTrack {
    return this.pane.track;
  }

  /** `total`: how many rows the listing holds, once read. */
  get total(): number {
    return this.total_;
  }

  /** `loaded`: has a window landed? */
  get loaded(): boolean {
    return this.loaded_;
  }

  /**
   * `title`: the header word. An opened playlist uses its row's title; the
   * favorites listing names itself, and a page pushed without a head is blank.
   */
  get title(): string {
    if (this.head !== null) {
      return this.head.title;
    }
    if (this.listing.equals(Listing.favorites())) {
      return 'favorites';
    }
    if (this.listing.kind === Listing.HISTORY) {
      return 'history';
    }
    return '';
  }

  /** `writable`: can the sheet edit this listing? */
  get writable(): boolean {
    return this.listing.equals(Listing.favorites()) || (this.head !== null && this.head.writable);
  }

  ready(): boolean {
    return this.loaded_ && (this.total_ === 0 || this.row(this.track.first) !== null);
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    this.pane.poke();
  }

  /** `row(i)`: the row at an absolute index, from the current window. */
  row(i: number): Row | null {
    return this.pane.row(i);
  }

  /** `target(i)`: the long-press menu for a playlist or favorites track row. */
  target(i: number): SheetTarget | null {
    const r = this.row(i);
    const w = this.paging.window();
    if (r === null || w === null || !this.writable) {
      return null;
    }
    return new SheetTarget(SheetKind.Entry, r.title, this.listing, w.generation, i, r.id,
      Kind.Song, r.id, 0, true, i, -1, this.total_, w.revision, true, null, SheetFrom.View);
  }

  /** `rowModel(i)`: the drawing half of row `i`. */
  rowModel(i: number): RowModel | null {
    const r = this.row(i);
    if (r === null) {
      return null;
    }
    return new RowModel(0, r.title, r.sub, '', (i + 1).toString(), '',
      false, this.current !== null && r.id === this.current, false,
      false, false, false, false, false, false, false, true);
  }

  /** `count()`: "n songs", or null before the first read / when empty. */
  count(): string | null {
    return !this.loaded_ || this.empty() ? null : songsLabel(this.total_);
  }

  /** `empty()`: a read listing with no rows. */
  empty(): boolean {
    return this.loaded_ && this.total_ === 0;
  }

  /** `look(i, now)`: alpha, focus (never shown on this page) and glow. */
  look(i: number, now: number): ListLook {
    return this.pane.look(i, now, false, Tok.type_listPrimary_alpha,
      Tok.type_listPrimary_alphaDim);
  }

  animating(now: number): boolean {
    return this.pane.animating(now);
  }

  wakeAt(now: number): number | null {
    return this.pane.wakeAt(now);
  }

  tick(now: number, thumb: boolean, moving: boolean): void {
    this.pane.tick(now, thumb, moving);
  }

  /**
   * `show(v, first, last)`: make sure the window covers these rows.
   *
   * Only the first read installs the count and puts focus on the top row; a
   * later read just widens the window, so a scrolled list keeps its place.
   * Returns true when the page changed, so the host can ask for a frame.
   */
  show(v: LibraryView, first: number, last: number): boolean {
    const before = this.paging.window();
    // `generation` describes the scanned library, while playlist and favorite
    // edits only advance the listing revision. Probe the cheap empty page so an
    // in-place edit cannot leave this page displaying its old row count/window.
    const current = v.page(this.listing, 0, 0);
    if (before !== null && before.revision !== current.revision) {
      this.paging.reload(v, false);
      const refreshed = this.paging.window();
      const n = refreshed === null ? 0 : refreshed.total;
      this.total_ = n;
      const firstVisible = Math.min(Math.max(0, this.track.first), Math.max(0, n - 1));
      this.pane.go(n, firstVisible);
      this.pane.focus.set(firstVisible, n, 0, false);
      this.poke();
      return true;
    }
    this.paging.show(v, Math.max(0, first), last);
    const w = this.paging.window();
    const n = w === null ? 0 : w.total;
    if (!this.loaded_) {
      this.loaded_ = true;
      this.total_ = n;
      this.pane.go(n, 0);
      if (n > 0) {
        this.pane.focus.set(0, n, 0, false);
      }
      this.poke();
      return true;
    }
    return false;
  }

  drop(): void {
    this.pane.present = (): boolean => false;
  }
}

/** `ListViewPaint` — ListViewPaint.kt:75-124. */
export class ListViewPaint extends PagePaint {
  private readonly m: ListViewModel;
  private readonly geo: ListGeo;
  private readonly d: ListPaneDraw;
  private readonly chrome_: Chrome | null;
  private readonly hideFocus: boolean;
  /** `bands` (ListViewPaint.kt:70): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent` (ListViewPaint.kt:71): the colour the page ground tints towards. */
  private readonly accent: number;
  private readonly brush: drawing.Brush;
  private readonly homeItem: number;

  constructor(m: ListViewModel, s: Scale, chrome: Chrome | null, bands: Band[], accent: number,
    hideFocus: boolean = false, homeItem: number = -1) {
    super();
    this.m = m;
    this.geo = listViewGeo(s);
    this.d = new ListPaneDraw(this.geo,
      (r: RowModel): RowInk => rowInk(r, s, false), listWords(s), accent, false);
    this.chrome_ = chrome;
    this.hideFocus = hideFocus;
    this.bands_ = bands;
    this.accent = accent;
    this.homeItem = homeItem;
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
    return this.homeItem;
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
    return this.m.total;
  }

  scroll(): number {
    return this.m.track.q;
  }

  rowY(i: number): number {
    return this.geo.top + i * this.geo.pitch;
  }

  /** `ground(leave, arrive)` (ListViewPaint.kt:87): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.d.s.widthPx, this.d.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /** `row(i, y, now)`: one row, through the pane's press/glow state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const model = this.m.rowModel(i);
    if (model === null) {
      return;
    }
    const look = this.m.look(i, now);
    this.d.paneRowCached(canvas, y, this.m.pane.glow, look, model, !this.hideFocus);
  }

  /** `rest`: the count/empty lines, then every row the band shows. */
  rest(canvas: drawing.Canvas, now: number): void {
    this.d.beginRasterFrame();
    const restT0: number = Date.now();
    listLines(canvas, this.geo, this.d.words, this.m.count(), 1,
      this.m.empty() ? QUEUE_EMPTY : null);
    if (this.m.total === 0) {
      return;
    }
    const off = this.m.track.q;
    const pitch = this.geo.pitch;
    const first = Math.max(0, Math.floor(off / pitch));
    const last = Math.min(this.m.total - 1, Math.floor((off + this.geo.view - 1) / pitch));
    const w = canvas.getWidth();
    for (let r = first; r <= last; r++) {
      // FuneList 的 translationY = -touch.over：整行列表跟着超滚位移。
      const y = this.geo.top + r * pitch - off - this.m.over;
      clipped(canvas, 0, this.geo.top, w, this.geo.bottom, (): void => {
        this.row(canvas, r, y, now);
      });
    }
    this.d.logRasterPass(restT0);
  }

  /** `wordSide(pivot)` — ListViewPaint.kt:106: the header as a morph source. */
  wordSide(_pivot: boolean): WordSide | null {
    return this.chrome_ === null ? null : headerSide(this.chrome_, this.geo.s);
  }

  thumbFade(at: number): number {
    return this.m.pane.fade.at(at);
  }

  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.geo.thumb(this.count(), this.scroll());
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
