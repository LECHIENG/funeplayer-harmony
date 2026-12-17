// Ported 1:1 from kit/screens/.../music/lists/PlaylistsModel.kt and
// PlaylistsPaint.kt (GPL-3.0-or-later).
//
// The playlists page: the two reserved rows ("now playing", "favorites") plus
// the playlists the library holds, drawn with the same `ListPane` machinery the
// list view uses (`PlaylistsGeo` = ListGeo at `board.queueRowsTop`, collection
// pitch).
//
// Fidelity notes.
//   * `PlaylistsKey` compares what this read actually depends on: the row count
//     of both listings, the queue length and the generation. The original keys
//     on `rows.key(focus.row)` for scroll anchoring; the port has no saved state
//     to restore, so a reload keeps the focused row clamped instead.
//   * `suspend fun load` is an ordinary call — the library answers synchronously.
//   * `wordSide` returns `headerSide(chrome, s)` — the page header as a morph
//     source. `rowSide` (the row word side) is still not ported.
//   * `ground` is the ported `pageGround(bands, accent, leave, arrive)`, as
//     PlaylistsPaint.kt:74 has it.

import { drawing } from '@kit.ArkGraphics2D';
import { LibraryView, Listing, Row } from '../../../api/Library';
import { Chrome } from '../../../Chrome';
import { Scale } from '../../../Fonts';
import { Tok } from '../../../../gen/Tok';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, WordSide, clipped } from '../../../stack/MoveTypes';
import type { Word } from '../../../text/Words';
import { RowModel, Rows } from '../../../Rows';
import { RowInk, rowInk } from '../../../RowsPaint';
import { Band, pageGround } from '../../../Ground';
import { ThumbRect } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { MusicPage, PageModel } from '../MusicPage';
import { cardLine } from '../hub/HubSet';
import { hubScrollInto, headerSide } from '../hub/HubPagePaint';
import { HubAct } from '../hub/HubTypes';
import { SheetFrom, SheetTarget } from '../overlay/Sheets';
import { ListGeo, ListLook, ListPane, ListPaneDraw, listLines, listWords } from './ListPane';
import { PlaylistRows } from './PlaylistRows';

/** `PlaylistsGeo(s)`: ListGeo at the queue rows' top, collection pitch. */
export function playlistsGeo(s: Scale): ListGeo {
  return new ListGeo(s, s.board.queueRowsTop, Rows.pitch(s, true));
}

/** `PlaylistsKey`: what a loaded page was read from. */
export class PlaylistsKey {
  readonly lists: number;
  readonly favorites: number;
  readonly queue: number;
  readonly generation: number;

  constructor(lists: number, favorites: number, queue: number, generation: number) {
    this.lists = lists;
    this.favorites = favorites;
    this.queue = queue;
    this.generation = generation;
  }

  equals(o: PlaylistsKey | null): boolean {
    if (o === null) {
      return false;
    }
    return this.lists === o.lists && this.favorites === o.favorites
      && this.queue === o.queue && this.generation === o.generation;
  }
}

/** `PlaylistsModel` — PlaylistsModel.kt:26-119. */
export class PlaylistsModel extends PageModel {
  /** 列表超滚位移（px），歌单页按 -over 平移行实现回弹。 */
  over: number = 0;
  readonly pane: ListPane = new ListPane();
  private rows: PlaylistRows = new PlaylistRows();
  private loaded: PlaylistsKey | null = null;

  constructor(entry: number) {
    super(entry, MusicPage.playlists());
    this.pane.present = (i: number): boolean => i < this.rows.size;
  }

  /** `status()`: the card notice, or null while the library is readable. */
  status(): string | null {
    const line = cardLine(this.card);
    return line.length === 0 ? null : line;
  }

  /** `size`: the rows the page shows, or 0 while a card notice is up. */
  get size(): number {
    return this.loaded === null || this.status() !== null ? 0 : this.rows.size;
  }

  /** `ready`: has anything been read, or is there a notice to show? */
  ready(): boolean {
    return this.loaded !== null || this.status() !== null;
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    this.pane.poke();
  }

  /** `rowModel(i)`. */
  rowModel(i: number): RowModel | null {
    return this.rows.model(i);
  }

  /** `act(row, from)`: what a tap on a row means (now playing / play / open). */
  act(row: number, from: SheetFrom): HubAct {
    return this.rows.act(row, from);
  }

  /** `target(row, from)`: the context sheet associated with a playlist row. */
  target(row: number, from: SheetFrom): SheetTarget | null {
    return this.rows.target(row, from);
  }

  /** `count()`: "n playlists". */
  count(): string {
    return this.rows.count();
  }

  /** `look(i, now, focusShown)`. */
  look(i: number, now: number, focusShown: boolean): ListLook {
    return this.pane.look(i, now, focusShown, Tok.type_listPlaylist_alpha,
      Tok.type_listPlaylist_alphaDim);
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
   * `load(v, queue, now)`: read the two listings and install the rows.
   *
   * Returns true when the page changed, so the host can ask for a frame.
   */
  load(v: LibraryView, queue: number, now: number): boolean {
    const total = v.page(Listing.playlists(), 0, 0).total;
    const lists: Row[] = v.page(Listing.playlists(), 0, total).rows;
    const favs = v.page(Listing.favorites(), 0, 0).total;
    const key = new PlaylistsKey(lists.length, favs, queue, v.generation());
    if (this.loaded !== null && this.loaded.equals(key)) {
      return false;
    }
    const first = this.loaded === null;
    this.rows = new PlaylistRows(queue, favs, lists, null, v.generation());
    this.loaded = key;
    const n = this.rows.size;
    if (first) {
      this.pane.focus.set(0, n, now, false);
      this.pane.go(n, 0);
    } else {
      const f = Math.min(Math.max(this.pane.focus.row, 0), Math.max(0, n - 1));
      this.pane.focus.set(f, n, now, false);
      this.pane.go(n, null,
        hubScrollInto(f * this.pane.pitch, this.pane.pitch, this.pane.track.q, this.pane.view));
    }
    this.pane.reset();
    this.poke();
    return true;
  }

  drop(): void {
    this.pane.present = (): boolean => false;
  }
}

/** `PlaylistsPaint` — PlaylistsPaint.kt:60-111. */
export class PlaylistsPaint extends PagePaint {
  private readonly m: PlaylistsModel;
  private readonly geo: ListGeo;
  private readonly d: ListPaneDraw;
  private readonly chrome_: Chrome | null;
  private readonly item_: number;
  private readonly hideFocus: boolean;
  /** `bands` (PlaylistsPaint.kt:57): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent` (PlaylistsPaint.kt:58): the colour the page ground tints towards. */
  private readonly accent: number;
  private readonly brush: drawing.Brush;

  constructor(m: PlaylistsModel, s: Scale, chrome: Chrome | null, bands: Band[], accent: number,
    accentOff: boolean, hideFocus: boolean = false, item: number = -1) {
    super();
    this.m = m;
    this.geo = playlistsGeo(s);
    this.d = new ListPaneDraw(this.geo,
      (r: RowModel): RowInk => rowInk(r, s, accentOff), listWords(s), accent, accentOff);
    this.chrome_ = chrome;
    this.item_ = item;
    this.hideFocus = hideFocus;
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
    return this.item_;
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
    return this.m.ready() ? this.m.size : 0;
  }

  scroll(): number {
    return this.m.pane.track.q;
  }

  rowY(i: number): number {
    return this.geo.top + i * this.geo.pitch;
  }

  /** `ground(leave, arrive)` (PlaylistsPaint.kt:74): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.d.s.widthPx, this.d.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /** `row(i, y, now)`: one row, through the pane's press/glow state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    if (!this.m.ready()) {
      return;
    }
    const model = this.m.rowModel(i);
    if (model === null) {
      return;
    }
    const look = this.m.look(i, now, !this.hideFocus);
    this.d.paneRowCached(canvas, y, this.m.pane.glow, look, model, !this.hideFocus);
  }

  /** `rest`: the count/status lines, then every row the band shows. */
  rest(canvas: drawing.Canvas, now: number): void {
    if (!this.m.ready()) {
      return;
    }
    this.d.beginRasterFrame();
    const restT0: number = Date.now();
    const status = this.m.status();
    listLines(canvas, this.geo, this.d.words, status === null ? this.m.count() : null, 1, status);
    const off = this.m.pane.track.q;
    const pitch = this.geo.pitch;
    const first = Math.max(0, Math.floor(off / pitch));
    const last = Math.min(this.m.size - 1, Math.floor((off + this.geo.view - 1) / pitch));
    const w = canvas.getWidth();
    for (let r = first; r <= last; r++) {
      const y = this.geo.top + r * pitch - off - this.m.over;
      clipped(canvas, 0, this.geo.top, w, this.geo.bottom, (): void => {
        this.row(canvas, r, y, now);
      });
    }
    this.d.logRasterPass(restT0);
  }

  /** `wordSide(pivot)` — PlaylistsPaint.kt:93: the header as a morph source. */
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
