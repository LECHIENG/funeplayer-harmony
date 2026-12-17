// Ported 1:1 from kit/screens/.../music/album/AlbumModel.kt, AlbumPaint.kt and
// AlbumLayer.kt (GPL-3.0-or-later).
//
// The album page: the docked cover block, the artist/album lines beside it, and
// the album's tracks below, read a window at a time through `Paging`.
//
// Fidelity notes.
//   * `suspend fun` is an ordinary call — the library answers synchronously.
//     The host reads once per frame with the same AHEAD_ROWS window the original
//     layer asks for.
//   * `AlbumGeo.keptU(u, s)` is `kept(fx(u))`: Scale.kt:252-257 builds `fx(u)` and
//     then runs the same `ppu == std ? v : fxDiv(fxInt(px64(v, std)), ppu)` branch
//     `kept` runs, so the port keeps one helper.
//   * `kept` / `ringCy` / `ringAt` use `ArtistGeo.RING_HALF` (= 2, ArtistModel.kt:125);
//     the artist page is not ported, so the constant is local.
//   * `RowTrack.resize` / `count` / `rescale` are `resizeSpec` / `countTo` /
//     `rescaleSpec` — ArkTS cannot overload, and the port's RowTrack already
//     carries those names.
//   * `press.look(now)` / `rings.stale(now)` are `lookAll` / `staleAny` for the
//     same reason.
//   * `DrawScope` receivers become an explicit `canvas`, and `rec` / `name`
//     (the transition recorder) are dropped, as everywhere else in this port.
//     `shifted(rec, 0, y) { row(...) }` becomes `row(canvas, y, ...)` because the
//     port's `listRow` takes the row's absolute top instead of a translated scope.
//   * `AlbumDraw.rings` draws the three detail rings through `detailRing`
//     (`artist/Rings.ets`, the shared half of ArtistPaint.kt:93-113); the page's
//     own `RingLook` list comes from `AlbumModel.ringLooks`. The rings' glyphs
//     are `ALBUM_RING_GLYPHS` (play / plus / shuffle), as in AlbumPaint.kt:102.
//   * `drawImage(img, dstOffset, dstSize)` has no ArkGraphics2D counterpart (the
//     port's canvas takes `(pixelMap, x, y)` only), so a cover is drawn when its
//     decoded side equals the rect's side and the tile colour otherwise — the same
//     rule the hub's `artTile` already uses.
//   * `tileArt` reads this model's cover map instead of the `Art` cache; the
//     original asks the cache for `large` then `grid`, and the map holds exactly
//     those two keys.
//   * `target` (the row targets), `state` / `restoreState` / `restoreAt` (saved
//     scroll) and `leaveBands` (the NP leave split) are not ported: row sheets,
//     saved state and the NP leave bands are not wired here yet. `albumTarget`
//     is.

import { drawing } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ArtRef, Kind, Listing, Row } from '../../../api/Library';
import type { LibraryView } from '../../../api/Library';
import { ArtImage, ArtKey } from '../../../art/Art';
import { alpha255 } from '../../../Alpha';
import { Chrome } from '../../../Chrome';
import { Edges } from '../../../Edges';
import { FocusTrack, focusAfterScrollTrack, scrollInto } from '../../../Focus';
import { Glow, GlowPair } from '../../../Glow';
import {
  Metrics, Role, Roles, Scale, fx, fxDiv, fxInt, fxMul, fxU, px, px64, roleFont, rolePx,
} from '../../../Fonts';
import { pen64, penPx } from '../../../Layout';
import { PressSlots } from '../../../PressSlots';
import { RowKind, RowModel, Rows } from '../../../Rows';
import { RowGlow, RowInk, listRow, rowInk } from '../../../RowsPaint';
import { TextFace, Word, word as wordMeasure } from '../../../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../../../text/Bidi';
import { drawWord } from '../../../text/Draw';
import { ThumbRect, thumbOf } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { Ink, Inks, ringPress } from '../../../np/NpDraw';
import { Glyph, Glyphs } from '../../../../gen/Glyphs';
import { RingLook, detailRing } from '../artist/Rings';
import { RowSpec, RowTrack, ThumbFade, fxOfPx } from '../../../np/ThumbFade';
import { npTime } from '../../../np/Track';
import type { PlayerState } from '../../../np/Track';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, TileHide, WordSide, clipped, restRows } from '../../../stack/MoveTypes';
import { Tok } from '../../../../gen/Tok';
import { ALBUMS, MusicPage, PageModel } from '../MusicPage';
import { morphSide } from '../hub/HubPagePaint';
import { Paging } from '../Paging';
import { SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';

/** `ALBUM_PLAY` / `ALBUM_ADD` / `ALBUM_SHUFFLE`: which ring owns focus. */
export const ALBUM_PLAY: number = 0;
export const ALBUM_ADD: number = 1;
export const ALBUM_SHUFFLE: number = 2;

/** `A256`: the ring alpha's fixed-point scale. */
const A256: number = 256;

/** `ArtistGeo.RING_HALF`. */
const RING_HALF: number = 2;

/** `ALBUM_RING_X`: the three rings' centre x, in design units. */
const ALBUM_RING_X: number[] = [Tok.albumRingCx0, Tok.albumRingCx1, Tok.albumRingCx2];

/** `ALBUM_RING_GLYPHS` — AlbumPaint.kt:102. */
const ALBUM_RING_GLYPHS: Glyph[] = [Glyphs.play, Glyphs.plus, Glyphs.shuffle];

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';
/** One-shot probe: the first flying tile a turn drew, with its cover. */
let tileLogged: boolean = false;

function f(v: number): number {
  return Math.fround(v);
}

/** `faceOf(role, s, ppu)` — the same TextFace construction Chrome.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  return new TextFace(file, size, f(f(role.tracking) * f(ppu)) / size);
}

/**
 * `albumChrome` — AlbumPaint.kt:64-70: the page's own header.
 *
 * "albums" in `Roles.albumHeader` at `stdPpu`, no pivots, the title's pen at
 * `Tok.page_albumHeaderX` and the role's own alpha.
 */
export function albumChrome(s: Scale): Chrome {
  const sp: number = s.stdPpu;
  const role: Role = Roles.albumHeader;
  const face = faceOf(role, s, sp);
  const head = wordMeasure(ALBUMS, role.cased, face, face, null, s.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const chrome = new Chrome(s, head, []);
  chrome.headerPen = Tok.page_albumHeaderX;
  chrome.headerAlpha = role.alpha;
  return chrome;
}

/** `AlbumGeo` — AlbumModel.kt:75-160: where the block, the rings and the rows sit. */
export class AlbumGeo {
  readonly s: Scale;
  readonly rings: boolean;
  readonly ppu64: number;
  private readonly std64: number;
  private readonly shrink: number;
  private readonly docked: number;
  /** `band`: the ring band's height, kept even while the rings are faded out. */
  private readonly band: number;
  readonly lift64: number;
  readonly ringTop: number;
  readonly top: number;
  readonly pitch: number;
  readonly above: number;
  readonly bottom: number;
  readonly view: number;
  readonly ring: number;
  private readonly fade: number;
  private readonly fadeStart: number;
  readonly fadeEnd: number;
  readonly artX: number;
  readonly grid: number;
  readonly large: number;
  readonly edge: number;
  readonly clipRight: number;
  readonly artistBase: number;
  readonly albumBase: number;
  readonly pivotTop: number;
  private readonly linesTop: number;
  private readonly linesBottom: number;
  private readonly rise: number;

  constructor(s: Scale, rings: boolean = true) {
    this.s = s;
    this.rings = rings;
    this.ppu64 = fx(s.ppu);
    this.std64 = fx(s.stdPpu);
    this.shrink = this.kept(fx(Tok.tileL) - fx(Tok.tileS));
    const dockU: number = fx(Tok.albumArtTop) - fx(Tok.npTextTop)
      + fxMul(fx(Tok.capHeight), fx(Tok.type_npArtist_size));
    this.docked = this.kept(dockU);
    this.band = rings ? fx(Tok.detailBlockRing) + fx(Tok.albumRowsGap) : 0;
    this.lift64 = this.kept(fx(Tok.tileL) - fx(Tok.tileS) + dockU + this.band);
    this.ringTop = px64(this.kept(fx(Tok.albumRowsTop)), this.ppu64);
    this.top = px64(this.kept(fx(Tok.albumRowsTop) + this.band), this.ppu64);
    this.pitch = Rows.pitch(s, false);
    this.above = px64(this.lift64, this.ppu64);
    this.bottom = px(s.stdContentBottom, s.stdPpu);
    this.view = this.bottom - this.top;
    this.ring = px(Tok.detailBlockRing, s.stdPpu);
    this.fade = this.kept(fx(Tok.albumRingFade));
    this.fadeStart = Math.max(0, this.kept(fx(Tok.albumRowsTop) + fx(Tok.detailBlockRing))
      - fxDiv(fxInt(this.bottom), this.ppu64));
    this.fadeEnd = px64(this.fadeStart + this.fade, this.ppu64);
    this.artX = px(Tok.albumArtX, s.stdPpu);
    this.grid = px(Tok.gridTile, s.stdPpu);
    this.large = px(Tok.tileL, s.stdPpu);
    this.edge = px(Tok.edge, s.stdPpu);
    this.clipRight = s.widthPx - this.edge;
    this.artistBase = px(Tok.npTextTop, s.stdPpu);
    this.albumBase = px(Tok.npAlbumBaseline, s.stdPpu);
    this.pivotTop = Math.min(px(s.board.pivotTop, s.stdPpu), s.heightPx);
    this.linesTop = this.artistBase - Metrics.ascent(rolePx(Roles.npArtist, s, s.stdPpu));
    this.linesBottom = this.albumBase + Metrics.descent(rolePx(Roles.npAlbum, s, s.stdPpu));
    this.rise = Math.max(1, this.kept(fx(Tok.albumArtTop) - fx(Tok.npAlbumBaseline))
      - fxDiv(fxInt(Metrics.descent(rolePx(Roles.npAlbum, s, s.stdPpu))), this.ppu64));
  }

  /** `kept(v)`: a design-unit value re-based from `stdPpu` onto this scale. */
  private kept(v: number): number {
    if (this.ppu64 === this.std64) {
      return v;
    }
    return fxDiv(fxInt(px64(v, this.std64)), this.ppu64);
  }

  /** `spec()`: the rows' track spec — the ring band collapses as the list docks. */
  spec(): RowSpec {
    return new RowSpec(this.pitch, this.view, this.above, fxInt(this.pitch), fxInt(1), true);
  }

  /** `liftU(liftPx)`: a pixel lift in this scale's fixed point. */
  liftU(liftPx: number): number {
    return fxOfPx(liftPx, this.ppu64);
  }

  /** `dock(l)`: how far the cover has travelled towards its docked size. */
  dock(l: number): number {
    return Math.min(Math.max(l - this.shrink, 0), this.docked);
  }

  /** `side(l)`: the cover's side at lift `l`. */
  side(l: number): number {
    return this.kept(fx(Tok.tileL)) - Math.min(l, this.shrink);
  }

  /** `artTop(l)`: the cover's top at lift `l`. */
  artTop(l: number): number {
    return this.kept(fx(Tok.albumArtTop)) - this.dock(l);
  }

  /** `rowsTop(l)`: the first row's top at lift `l`. */
  rowsTop(l: number): number {
    return this.artTop(l) + this.side(l) + this.kept(fx(Tok.albumRowsGap));
  }

  /** `textX(l)`: the artist/album lines' pen, which slides in as the cover docks. */
  textX(l: number): number {
    const end: number = Math.max(1, this.rise);
    const span: number = this.kept(fx(Tok.albumArtX) + fx(Tok.tileS) + fx(Tok.tileLGutter)
      - fx(Tok.edge));
    return this.kept(fx(Tok.edge)) + Math.trunc((span * Math.min(this.dock(l), end)) / end);
  }

  /** `textX64(liftPx)`: the pen in 1/64 px, for `penPx`. */
  textX64(liftPx: number): number {
    return pen64(fxU(this.textX(this.liftU(liftPx))), this.s.ppu);
  }

  /** `textXPx(liftPx)`: the pen in px at this scale's ppu. */
  textXPx(liftPx: number): number {
    return px64(this.textX(this.liftU(liftPx)), fx(this.s.ppu));
  }

  /** `textClip(liftPx)`: where the lines' clip starts. */
  textClip(liftPx: number): number {
    return px64(this.textX(this.liftU(liftPx)), this.ppu64);
  }

  /** `artRect(liftPx)`: the cover's square. */
  artRect(liftPx: number): Edges {
    const l: number = this.liftU(liftPx);
    const y: number = px64(this.artTop(l), this.ppu64);
    const side: number = px64(this.artTop(l) + this.side(l), this.ppu64) - y;
    return new Edges(this.artX, y, this.artX + side, y + side);
  }

  /** `rowsTopPx(liftPx)`: the first row's top in px. */
  rowsTopPx(liftPx: number): number {
    return px64(this.rowsTop(this.liftU(liftPx)), this.ppu64);
  }

  /** `ringCx(i)`: ring `i`'s centre x. */
  ringCx(i: number): number {
    return px(ALBUM_RING_X[i], this.s.stdPpu);
  }

  /** `ringCy(q)`: the rings' centre y at scroll `q`. */
  ringCy(q: number): number {
    return this.ringTop - q + Math.trunc(this.ring / RING_HALF);
  }

  /** `pressTopPx(liftPx)`: where a ring press may start. */
  pressTopPx(liftPx: number): number {
    return px64(this.rowsTop(this.liftU(liftPx)) - this.kept(fx(Tok.albumRowsGap)), this.ppu64);
  }

  /** `band(liftPx)`: how much room is left between the block and the rows. */
  bandOf(liftPx: number): number {
    return Math.max(0, this.top - liftPx - this.rowsTopPx(liftPx));
  }

  /** `headBand`: the band the header block owns. */
  headBand(): Edges {
    return new Edges(0,
      Math.max(px(Tok.headerBand, this.s.stdPpu), Math.min(this.linesTop, this.artRect(this.above).y0)),
      this.s.widthPx, this.top);
  }

  /** `ringAlpha(liftPx)`: the rings' alpha, 0..256, as they scroll away. */
  ringAlpha(liftPx: number): number {
    if (!this.rings) {
      return 0;
    }
    const used: number = Math.min(Math.max(this.liftU(liftPx) - this.fadeStart, 0), this.fade);
    return Math.trunc((A256 * (this.fade - used)) / this.fade);
  }

  /** `ringAt(x, y, liftPx, q)`: which ring a press landed on, or -1. */
  ringAt(x: number, y: number, liftPx: number, q: number): number {
    if (this.ringAlpha(liftPx) <= 0 || y < this.rowsTopPx(liftPx)
      || y >= Math.min(this.top - q, this.bottom)) {
      return -1;
    }
    const half: number = (Tok.detailBlockRing + Tok.detailRingGap) / RING_HALF;
    const sx: number = x / this.s.stdPpu;
    for (let i = ALBUM_RING_X.length - 1; i >= 0; i--) {
      if (sx >= ALBUM_RING_X[i] - half && sx < ALBUM_RING_X[i] + half) {
        return i;
      }
    }
    return -1;
  }

  /** `artAt(x, y, liftPx)`: is the press on the cover? */
  artAt(x: number, y: number, liftPx: number): boolean {
    const a: Edges = this.artRect(liftPx);
    return x >= a.x0 && x < a.x1 && y >= a.y0 && y < a.y1;
  }

  /** `headAt(x, y, liftPx)`: is the press on the cover or the two lines? */
  headAt(x: number, y: number, liftPx: number): boolean {
    return this.artAt(x, y, liftPx) || (x >= this.textClip(liftPx) && x < this.clipRight
      && y >= this.linesTop && y < this.linesBottom);
  }

  /** `thumb(t)`: the scrollbar, or null while the list is shorter than its band. */
  thumb(t: RowTrack): ThumbRect | null {
    if (t.max <= this.above) {
      return null;
    }
    const lift: number = t.lift;
    const y: number = this.top - lift;
    return thumbOf(this.s, y, this.bottom, this.bottom - y, t.topOf(t.count), t.q - lift);
  }
}

/** `AlbumLook` — AlbumModel.kt:162: what one row needs from the model. */
export class AlbumLook {
  readonly alpha: number;
  readonly focused: boolean;
  readonly glow: number | null;
  readonly back: boolean;

  constructor(alpha: number, focused: boolean, glow: number | null, back: boolean = false) {
    this.alpha = alpha;
    this.focused = focused;
    this.glow = glow;
    this.back = back;
  }
}

/** `AlbumBlock` — AlbumModel.kt:164: the cover the block draws, and its side. */
export class AlbumBlock {
  readonly sideU: number;
  readonly art: ArtImage | null;
  readonly gone: boolean;

  constructor(sideU: number, art: ArtImage | null, gone: boolean) {
    this.sideU = sideU;
    this.art = art;
    this.gone = gone;
  }
}

/** `AlbumModel` — AlbumModel.kt:176-386. */
export class AlbumModel extends PageModel {
  readonly id: number;
  /** 列表超滚位移（px），来自 albumTouch.over。 */
  over: number = 0;
  /** `head`: the album row this page was opened from. */
  head: Row | null = null;
  private gone_: boolean = false;
  private paging_: Paging;
  private total_: number = -1;
  private loads_: number = 0;
  private gen_: number = -1;
  /** `track`: the list's scroll offset; the ring band collapses into it. */
  readonly track: RowTrack = new RowTrack(1, 0);
  /** `ppu`: the scale the track was last laid out at. */
  ppu: number = 0;
  /** `counted`: the row count the track last installed, or -1. */
  counted: number = -1;
  /** `focus`: the focused row plus the cross fade. */
  readonly focus: FocusTrack = new FocusTrack();
  /** `press`: the rows' press rings. */
  readonly press: PressSlots = new PressSlots();
  /** `glow`: the two glow slots behind the rows. */
  readonly glow: GlowPair = new GlowPair();
  /** `fade`: the scrollbar's hold-then-fade alpha. */
  readonly fade: ThumbFade = new ThumbFade();
  /** `onRings`: do the rings own focus (rows dim) or does a row? */
  onRings: boolean = true;
  /** `ring`: which ring is focused. */
  ring: number = ALBUM_PLAY;
  /** `rings`: the rings' own press slots. */
  readonly rings: PressSlots = new PressSlots();
  /** `playing`: the track on air, so its row keeps the accent. */
  playing: number | null = null;
  /** `hidden`: the cover is being morphed by a transition, so do not draw it. */
  hidden: boolean = false;
  /** `art`: the covers this page has read, by `ArtKey.Cover(ref, side)`. */
  readonly art: Map<string, ArtImage | null> = new Map<string, ArtImage | null>();
  private arts_: number = 0;
  private aim_: number = -1;
  private aims_: number = 0;
  /** `aimed`: the aim cursor the host has caught up with. */
  aimed: number = 0;
  /** `song`: a track to focus once the rows are read. */
  song: number | null = null;
  /** `geo`: the geometry of the last layout. */
  geo: AlbumGeo | null = null;
  /** `wake`: the original's conflated channel, a counter here. */
  wakes: number = 0;

  constructor(entry: number, id: number) {
    super(entry, MusicPage.album(id));
    this.id = id;
    this.paging_ = new Paging(Listing.albumTracks(id));
    this.focus.attach();
  }

  /** `gone`: the album is no longer in the library. */
  get gone(): boolean {
    return this.gone_;
  }

  /** `paging`: the window over the album's tracks. */
  get paging(): Paging {
    return this.paging_;
  }

  /** `total`: how many tracks the album holds, or -1 before the first read. */
  get total(): number {
    return this.total_;
  }

  /** `loads`: how many times the page has been read. */
  get loads(): number {
    return this.loads_;
  }

  /** `gen`: the library generation the page was read from. */
  get gen(): number {
    return this.gen_;
  }

  /** `arts`: how many covers have landed. */
  get arts(): number {
    return this.arts_;
  }

  /** `aim`: the offset the list is being aimed at, or -1. */
  get aim(): number {
    return this.aim_;
  }

  /** `aims`: bumped on every `aimTo`. */
  get aims(): number {
    return this.aims_;
  }

  /** `count`: the rows the page shows. */
  get count(): number {
    return this.gone_ ? 0 : Math.max(0, this.total_);
  }

  /** `scrollTarget`: where the list is going, or where it is. */
  get scrollTarget(): number {
    return this.aimed !== this.aims_ ? this.aim_ : this.track.q;
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    this.wakes = this.wakes + 1;
  }

  /** `row(i)`: the row at an absolute index, from the current window. */
  row(i: number): Row | null {
    const w = this.paging_.window();
    return w === null ? null : w.row(i);
  }

  ready(): boolean {
    return this.gone_ || (this.total_ >= 0
      && (this.total_ === 0 || this.row(this.track.drawFirst) !== null));
  }

  /** `geometry(g)`: adopt a new layout. */
  geometry(g: AlbumGeo): void {
    this.geo = g;
    this.track.resizeSpec(g.spec());
  }

  /** `rowModel(i)`: the drawing half of row `i`. */
  rowModel(i: number): RowModel | null {
    const r = this.row(i);
    if (r === null) {
      return null;
    }
    const no: number = r.no !== null && r.no > 0 ? r.no : i + 1;
    const trailing: string = r.durationMs !== null && r.durationMs > 0 ? npTime(r.durationMs) : '';
    return new RowModel(RowKind.Item, r.title, '', '', no.toString(), trailing, false,
      this.playing !== null && this.playing === r.id);
  }

  /** `look(i, now, focusShown)`: alpha, focus and glow. */
  look(i: number, now: number, focusShown: boolean): AlbumLook {
    const alpha: number = this.onRings ? Tok.type_listPrimary_alphaDim
      : this.focus.rowAlpha(i, now, Tok.type_listPrimary_alpha, Tok.type_listPrimary_alphaDim);
    const back: boolean = this.glow.glow.key !== i && this.glow.back.key === i;
    const lit: number | null = (this.glow.glow.key === i || back) ? this.press.lit(i, now) : null;
    return new AlbumLook(alpha, focusShown && !this.onRings && i === this.focus.row, lit, back);
  }

  /** `ringA(liftPx)`: the rings' alpha, 0..1. */
  ringA(liftPx: number): number {
    if (this.count === 0) {
      return 0;
    }
    const g = this.geo;
    return g === null ? 0 : g.ringAlpha(liftPx) / A256;
  }

  /** `ringAt(x, y)`: which ring a press landed on, or -1. */
  ringAt(x: number, y: number): number {
    if (this.count === 0) {
      return -1;
    }
    const g = this.geo;
    return g === null ? -1 : g.ringAt(x, y, this.track.lift, this.track.q);
  }

  /** `headAt(x, y)`: is the press on the cover or the two lines? */
  headAt(x: number, y: number): boolean {
    const g = this.geo;
    return g !== null && g.headAt(x, y, this.track.lift);
  }

  /**
   * `target(i)` (AlbumModel.kt:229-232): the row's sheet target — what a long
   * press opens. Null while the row is not in the paging window; the target
   * carries the row index as `start` and the track id twice (as `track` and
   * `id`), exactly as the original constructs it.
   */
  target(i: number): SheetTarget | null {
    const r = this.row(i);
    if (r === null) {
      return null;
    }
    return new SheetTarget(SheetKind.Song, r.title, Listing.albumTracks(this.id), this.gen,
      i, r.id, Kind.Song, r.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Album);
  }

  /**
   * `albumTarget()` (AlbumModel.kt:234-238): the page's own sheet target — what
   * the add ring enqueues and what a long press would open. Null while the page
   * has no head row, and null once the album is gone or was read from no
   * generation.
   */
  albumTarget(): SheetTarget | null {
    const h = this.head;
    if (h === null || this.gone || this.gen < 0) {
      return null;
    }
    return new SheetTarget(SheetKind.Album, h.title, Listing.albumTracks(this.id), this.gen,
      0, null, Kind.Album, this.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Album);
  }

  /** `artAt(x, y)`: is the press on the cover? */
  artAt(x: number, y: number): boolean {
    const g = this.geo;
    return g !== null && g.artAt(x, y, this.track.lift);
  }

  /** `artTap()`: a tap on the cover docks the block. */
  artTap(): void {
    const g = this.geo;
    if (g === null) {
      return;
    }
    const docked: number = Math.min(g.above, this.track.max);
    if (this.scrollTarget < docked) {
      this.aimTo(docked);
    }
  }

  /** `ringLooks(now, hideFocus)`: the three rings' focus and press level. */
  ringLooks(now: number, hideFocus: boolean): RingLook[] {
    const out: RingLook[] = [];
    for (let i = 0; i < 3; i++) {
      out.push(new RingLook(this.onRings && this.ring === i && !hideFocus, this.rings.lit(i, now)));
    }
    return out;
  }

  /** `ringDown(i, now)`: a finger landed on ring `i`. */
  ringDown(i: number, now: number): void {
    this.onRings = true;
    this.ring = i;
    this.rings.down(i, now);
  }

  /** `fadeFocus()`: once the rings have scrolled away, a row may own focus. */
  fadeFocus(): void {
    const g = this.geo;
    if (g === null) {
      return;
    }
    if (this.onRings && g.ringAlpha(this.track.lift) <= 0 && this.scrollTarget >= g.fadeEnd) {
      this.onRings = false;
    }
  }

  /** `image(side)`: the cover decoded at `side`, or null. */
  image(side: number): ArtImage | null {
    const h = this.head;
    if (h === null || h.art === null) {
      return null;
    }
    const v = this.art.get(ArtKey.cover(h.art.toString(), side));
    return v === undefined ? null : v;
  }

  /** `boxed(head)`: does this page draw the album's head row inside a box? */
  boxed(head: Row): boolean | null {
    const h: Row = this.head === null ? head : this.head;
    const ref: ArtRef | null = h.art;
    if (ref === null) {
      return true;
    }
    const g = this.geo;
    if (g === null) {
      return null;
    }
    const keys: string[] = [ArtKey.cover(ref.toString(), g.large), ArtKey.cover(ref.toString(), g.grid)];
    const got: string[] = [];
    for (let i = 0; i < keys.length; i++) {
      if (this.art.has(keys[i])) {
        got.push(keys[i]);
      }
    }
    if (got.length === 0) {
      return null;
    }
    for (let i = 0; i < got.length; i++) {
      const v = this.art.get(got[i]);
      if (v !== undefined && v !== null) {
        return false;
      }
    }
    return true;
  }

  /** `block(liftPx)`: the cover the block draws at this lift. */
  block(liftPx: number): AlbumBlock {
    const g = this.geo;
    if (g === null) {
      return new AlbumBlock(0, null, this.gone_);
    }
    const side: number = g.side(g.liftU(liftPx));
    const sidePx: number = g.artRect(liftPx).w;
    const img: ArtImage | null = sidePx <= g.grid
      ? (this.image(g.grid) !== null ? this.image(g.grid) : this.image(g.large))
      : (this.image(g.large) !== null ? this.image(g.large) : this.image(g.grid));
    return new AlbumBlock(side, this.hidden || this.gone_ ? null : img, this.gone_);
  }

  /** `source(liftPx)`: the side the block's cover was decoded at. */
  source(liftPx: number): number {
    const g = this.geo;
    if (g === null) {
      return 0;
    }
    if (g.artRect(liftPx).w <= g.grid && this.image(g.grid) !== null) {
      return g.grid;
    }
    return this.image(g.large) !== null ? g.large : g.grid;
  }

  /** `tileArt(side)`: the cover a tile morph flies, from this page's own reads. */
  tileArt(side: number): ArtImage | null {
    const g = this.geo;
    const h = this.head;
    if (g === null || h === null || h.art === null) {
      return null;
    }
    const l = this.art.get(ArtKey.cover(h.art.toString(), g.large));
    if (l !== undefined && l !== null && g.large > side) {
      return l;
    }
    const gr = this.art.get(ArtKey.cover(h.art.toString(), g.grid));
    return gr === undefined ? null : gr;
  }

  animating(now: number): boolean {
    return this.focus.animating(now)
      || this.press.staleIn(this.track.drawFirst, this.track.rowAt(this.track.q + this.track.view - 1), 1, now)
      || this.glow.glow.moving(now) || this.glow.back.moving(now) || this.fade.fading(now)
      || this.rings.staleAny(now);
  }

  wakeAt(now: number): number | null {
    const a = this.press.due(now);
    const b = this.rings.due(now);
    const c: number = this.fade.wakeAt(now);
    let best: number | null = null;
    if (a !== null) {
      best = a;
    }
    if (b !== null) {
      best = best === null ? b : Math.min(best, b);
    }
    if (c >= 0) {
      best = best === null ? c : Math.min(best, c);
    }
    return best;
  }

  /** `tick(now, thumb, moving)`: advance the fade and retire dead glows. */
  tick(now: number, thumb: boolean, moving: boolean): void {
    this.fade.track(thumb, moving, now);
    this.fadeFocus();
    const gs: Glow[] = [this.glow.glow, this.glow.back];
    for (let i = 0; i < gs.length; i++) {
      const k = gs[i].key;
      if (k === null) {
        continue;
      }
      if (!this.press.framed(k, now) && this.press.lit(k, now) === 0) {
        gs[i].clear();
      }
    }
  }

  /** `load(v)`: the first read — the count, and where the playing song sits. */
  load(v: LibraryView): void {
    const l: Listing = Listing.albumTracks(this.id);
    this.total_ = v.page(l, 0, 0).total;
    if (this.total_ === 0) {
      this.onRings = false;
    }
    const s = this.song;
    let at: number = -1;
    if (s !== null) {
      const rows: Row[] = v.page(l, 0, this.total_).rows;
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].id === s) {
          at = i;
          break;
        }
      }
    }
    if (at < 0) {
      this.song = null;
    } else {
      this.onRings = false;
      this.focus.set(at, this.total_, 0, false);
    }
    this.gen_ = v.generation();
    this.loads_ = this.loads_ + 1;
  }

  /** `pageView(src)`: the view this page reads from. */
  pageView(v: LibraryView): LibraryView {
    return v;
  }

  /** `show(v, first, last)`: make sure the window covers these rows. */
  show(v: LibraryView, first: number, last: number): void {
    if (this.gone_ || this.total_ <= 0) {
      return;
    }
    this.paging_.show(v, Math.max(0, first), last);
  }

  /**
   * `migrate(v, now)`: the library moved — re-read, keeping the focused row and
   * its offset when the row is still there.
   */
  migrate(v: LibraryView, now: number): boolean {
    const at = v.indexOf(Listing.albums(), Kind.Album, this.id);
    if (at === null) {
      this.gone_ = true;
      this.total_ = 0;
      this.gen_ = v.generation();
      this.paging_ = new Paging(Listing.albumTracks(this.id));
      this.focus.set(0, 0, now, false);
      this.press.reset();
      this.rings.reset();
      this.onRings = false;
      this.glow.off();
      this.loads_ = this.loads_ + 1;
      return false;
    }
    const heads: Row[] = v.page(Listing.albums(), at, 1).rows;
    if (heads.length > 0) {
      this.head = heads[0];
    }
    this.gone_ = false;
    const kept = this.row(this.focus.row);
    const key: number | null = kept === null ? null : kept.id;
    const off: number = this.track.topOf(this.focus.row) - this.track.q;
    const l: Listing = Listing.albumTracks(this.id);
    this.total_ = v.page(l, 0, 0).total;
    this.gen_ = v.generation();
    this.paging_ = new Paging(l);
    this.paging_.show(v, 0, Math.max(0, this.total_ - 1));
    const w = this.paging_.window();
    let r: number = this.focus.row;
    if (key !== null && w !== null) {
      for (let i = 0; i < w.rows.length; i++) {
        if (w.rows[i].id === key) {
          r = i + w.offset;
          break;
        }
      }
    }
    r = Math.min(Math.max(r, 0), Math.max(0, this.total_ - 1));
    this.press.reset();
    this.glow.off();
    if (this.total_ > 0) {
      this.focus.set(r, this.total_, now, false);
      this.track.countTo(this.total_, r);
      this.track.at(this.track.topOf(r) - off);
    }
    this.loads_ = this.loads_ + 1;
    return true;
  }

  /**
   * `loadArt(ref, side, load)`: read one cover into `art`, unless it is already
   * there. Answers true when the read was refused, as the original does.
   */
  async readArt(ref: ArtRef, side: number,
    load: (ref: ArtRef, side: number) => Promise<ArtImage | null>,
    peek?: (ref: ArtRef, side: number) => ArtImage | null): Promise<boolean> {
    const k: string = ArtKey.cover(ref.toString(), side);
    if (this.art.has(k)) {
      return false;
    }
    if (peek !== undefined) {
      const hit: ArtImage | null = peek(ref, side);
      if (hit !== null) {
        this.art.set(k, hit);
        this.arts_ = this.arts_ + 1;
        return false;
      }
    }
    try {
      const b: ArtImage | null = await load(ref, side);
      this.art.set(k, b);
      this.arts_ = this.arts_ + 1;
      return false;
    } catch (e) {
      return true;
    }
  }

  /** `play(state)`: the track on air, so its row keeps the accent. */
  play(state: PlayerState): void {
    this.playing = state.track;
  }

  /** `afterScroll(now)`: pull focus back into the band. */
  afterScroll(now: number): void {
    if (this.count === 0) {
      return;
    }
    const r: number = focusAfterScrollTrack(this.focus.row, this.track);
    if (r !== this.focus.row) {
      this.focus.set(r, this.count, now, false);
    }
  }

  /** `intoView(i)`: the offset that brings row `i` fully into view. */
  intoView(i: number): number {
    const g = this.geo;
    return scrollInto(this.track.topOf(i), this.track.topOf(i + 1) - this.track.topOf(i),
      this.track, -1, g === null ? true : g.rings);
  }

  /** `aimTo(q)`: aim the list at an offset. */
  aimTo(q: number): void {
    this.aim_ = q;
    this.aims_ = this.aims_ + 1;
  }

  /** `reopen()`: a page opened again starts on the play ring. */
  reopen(): void {
    this.ring = ALBUM_PLAY;
  }

  drop(): void {
    this.art.clear();
  }
}

/** `AlbumLines`: the artist and album words, cached against the head row. */
class AlbumLines {
  readonly head: Row;
  readonly artist: Word;
  readonly album: Word;

  constructor(head: Row, artist: Word, album: Word) {
    this.head = head;
    this.artist = artist;
    this.album = album;
  }
}

/** `AlbumDraw` — AlbumPaint.kt:100-233: the measured half of the page. */
export class AlbumDraw {
  readonly m: AlbumModel;
  private readonly full: AlbumGeo;
  private readonly bare: AlbumGeo;
  private readonly inkOf: (r: RowModel) => RowInk;
  private readonly lineOf: (t: string, r: Role) => Word;
  readonly accent: number;
  readonly accentOff: boolean;
  private readonly inks: Map<RowModel, RowInk> = new Map<RowModel, RowInk>();
  private lines_: AlbumLines | null = null;
  private readonly brush: drawing.Brush = new drawing.Brush();
  private readonly artBrush: drawing.Brush = new drawing.Brush();
  private readonly tileBrush: drawing.Brush = new drawing.Brush();
  /** The rings' ink pair (white), as `detailRing` / `ringPress` want it. */
  private readonly ringInks: Inks = new Inks();

  constructor(m: AlbumModel, full: AlbumGeo,
    inkOf: (r: RowModel) => RowInk, lineOf: (t: string, r: Role) => Word,
    accent: number, accentOff: boolean) {
    this.m = m;
    this.full = full;
    this.bare = new AlbumGeo(full.s, false);
    this.inkOf = inkOf;
    this.lineOf = lineOf;
    this.accent = accent;
    this.accentOff = accentOff;
    this.brush.setAntiAlias(true);
    this.artBrush.setAntiAlias(true);
    this.tileBrush.setAntiAlias(true);
    this.tileBrush.setColor(Ink.TILE);
  }

  /** `geo`: an empty album drops the ring band. */
  get geo(): AlbumGeo {
    return this.m.total === 0 ? this.bare : this.full;
  }

  /** `s`: the scale the geometry was built from. */
  get s(): Scale {
    return this.full.s;
  }

  /** `ink(r)`: the measured row, cached by RowModel identity. */
  ink(r: RowModel): RowInk {
    const have = this.inks.get(r);
    if (have !== undefined) {
      return have;
    }
    const k: RowInk = this.inkOf(r);
    this.inks.set(r, k);
    return k;
  }

  /** `keep(models)`: drop every ink whose model is no longer drawn. */
  keep(models: Set<RowModel>): void {
    const drop: RowModel[] = [];
    this.inks.forEach((_v: RowInk, k: RowModel): void => {
      if (!models.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.inks.delete(drop[i]);
    }
  }

  /** `lines()`: the artist / album words, or null while there is no head. */
  lines(): AlbumLines | null {
    if (this.m.gone) {
      return null;
    }
    const h = this.m.head;
    if (h === null) {
      return null;
    }
    const l = this.lines_;
    if (l !== null && l.head === h) {
      return l;
    }
    const made = new AlbumLines(h, this.lineOf(h.sub, Roles.npArtist),
      this.lineOf(h.title, Roles.npAlbum));
    this.lines_ = made;
    return made;
  }

  /** `row(rowTopPx, look, k, focusShown)`: one row, at its absolute top. */
  row(canvas: drawing.Canvas, rowTopPx: number, look: AlbumLook, k: RowInk | null,
    focusShown: boolean): void {
    if (k === null) {
      return;
    }
    const glow: RowGlow | null = look.glow === null ? null
      : new RowGlow(look.back ? this.m.glow.back : this.m.glow.glow, look.glow);
    listRow(canvas, k, this.s, rowTopPx, false, null, focusShown, 0, look.alpha,
      this.accent, glow, this.accentOff);
  }

  /** `art(liftPx)`: the cover, or the tile colour while it is not read yet. */
  art(canvas: drawing.Canvas, liftPx: number): void {
    const b: AlbumBlock = this.m.block(liftPx);
    if (this.m.hidden && !b.gone) {
      return;
    }
    const e: Edges = this.geo.artRect(liftPx);
    const img: ArtImage | null = b.art;
    const cover = img === null ? null : img.pixelMap();
    if (cover !== null && img !== null) {
      canvas.attachBrush(this.artBrush);
      if (img.width === e.w) {
        canvas.drawImage(cover, e.x0, e.y0);
      } else {
        // 先用已缓存的小尺寸封面铺满封面框，避免等大图解码时出现灰色方块。
        canvas.drawImageRect(cover, { left: e.x0, top: e.y0, right: e.x1, bottom: e.y1 });
      }
      canvas.detachBrush();
    } else {
      canvas.attachBrush(this.tileBrush);
      canvas.drawRect({ left: e.x0, top: e.y0, right: e.x1, bottom: e.y1 });
      canvas.detachBrush();
    }
  }

  /** `textLines(liftPx)`: the artist and album lines beside the cover. */
  textLines(canvas: drawing.Canvas, liftPx: number): void {
    const l = this.lines();
    if (l === null) {
      return;
    }
    const x: number = penPx(this.geo.textX64(liftPx));
    const clip: number = this.geo.textClip(liftPx);
    clipped(canvas, clip, 0, this.geo.clipRight, canvas.getHeight(), (): void => {
      this.brush.setColor(Ink.WHITE);
      this.brush.setAlpha(alpha255(Roles.npArtist.alpha));
      drawWord(canvas, this.brush, l.artist, x, this.geo.artistBase);
      this.brush.setAlpha(alpha255(Roles.npAlbum.alpha));
      drawWord(canvas, this.brush, l.album, x, this.geo.albumBase);
    });
  }

  /** `block(liftPx)`: the cover and the two lines. */
  block(canvas: drawing.Canvas, liftPx: number): void {
    this.art(canvas, liftPx);
    this.textLines(canvas, liftPx);
  }

  /**
   * `rings(looks, liftPx, q)` — AlbumPaint.kt:174-186: the press halos while the
   * rings are fully visible, then the rings themselves, clipped to the rows' top.
   */
  rings(canvas: drawing.Canvas, looks: RingLook[], liftPx: number, q: number): void {
    const a: number = this.m.ringA(liftPx);
    if (a <= 0) {
      return;
    }
    const d: number = this.geo.ring;
    const cy: number = this.geo.ringCy(q);
    const bottom: number = this.geo.bottom;
    const w: number = canvas.getWidth();
    if (a === 1) {
      clipped(canvas, 0, this.geo.pressTopPx(liftPx), w, bottom, (): void => {
        for (let i = 0; i < looks.length; i++) {
          const stroke: number = px(this.m.onRings && this.m.ring === i
            ? Tok.ringStrokeFocused : Tok.ringStrokeIdle, this.s.stdPpu);
          ringPress(canvas, this.ringInks, d, stroke, this.geo.ringCx(i), cy, looks[i].lit);
        }
      });
    }
    clipped(canvas, 0, this.geo.rowsTopPx(liftPx), w, bottom, (): void => {
      for (let i = 0; i < looks.length; i++) {
        detailRing(canvas, this.ringInks, ALBUM_RING_GLYPHS[i], this.geo.ringCx(i), cy, d,
          looks[i].withLit(0), this.s, a);
      }
    });
  }
}

/** `albumDraw` — AlbumPaint.kt:235-247: the draw half, built from the scale. */
export function albumDraw(m: AlbumModel, s: Scale, accent: number, accentOff: boolean): AlbumDraw {
  const geo = new AlbumGeo(s);
  return new AlbumDraw(m, geo,
    (r: RowModel): RowInk => rowInk(r, s, accentOff),
    (t: string, r: Role): Word => {
      const face = faceOf(r, s, s.stdPpu);
      return wordMeasure(t, r.cased, face, face, null, s.board.fontHanMinPx,
        DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    },
    accent, accentOff);
}

/**
 * `albumTile` — AlbumPaint.kt:78-92: the cover a tile morph flies.
 *
 * The port draws the decoded cover only when its side matches the tile's, as the
 * hub's `artTile` does, and the plain tile colour otherwise.
 */
export function albumTile(canvas: drawing.Canvas, img: ArtImage | null, side: number,
  cx: number, cy: number, alpha: number): void {
  const h: number = side / 2;
  const x0: number = Math.round(cx - h);
  const y0: number = Math.round(cy - h);
  const sz: number = Math.round(side);
  const cover = img === null ? null : img.pixelMap();
  if (cover !== null && img !== null) {
    const brush = new drawing.Brush();
    brush.setAntiAlias(true);
    brush.setAlpha(alpha255(alpha));
    canvas.attachBrush(brush);
    if (img.width === sz) {
      canvas.drawImage(cover, x0, y0);
    } else {
      // 过渡途中方块边长逐帧变化，用已缓存封面缩放铺满，避免等对应尺寸时闪灰色方块。
      canvas.drawImageRect(cover, { left: x0, top: y0, right: x0 + sz, bottom: y0 + sz });
    }
    canvas.detachBrush();
    return;
  }
  const brush = new drawing.Brush();
  brush.setAntiAlias(true);
  brush.setColor(Ink.TILE);
  brush.setAlpha(alpha255(alpha));
  canvas.attachBrush(brush);
  canvas.drawRect({ left: x0, top: y0, right: x0 + sz, bottom: y0 + sz });
  canvas.detachBrush();
}

/** `AlbumPaint` — AlbumPaint.kt:249-306: what the page draws for the stack. */
export class AlbumPaint extends PagePaint {
  private readonly d: AlbumDraw;
  private readonly chrome_: Chrome;
  private readonly m: AlbumModel;
  private readonly geo: AlbumGeo;
  private readonly lift: number;
  private readonly brush: drawing.Brush = new drawing.Brush();

  constructor(d: AlbumDraw, chrome: Chrome) {
    super();
    this.d = d;
    this.chrome_ = chrome;
    this.m = d.m;
    this.geo = d.geo;
    this.lift = this.m.track.lift;
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_.header;
  }

  /**
   * `wordSide(pivot)` — AlbumPaint.kt:263: `d.headerSide`, which `albumDraw`
   * builds through `albumHeaderSide` (AlbumPaint.kt:81-82) — the `ALBUMS` header
   * measured in the album header's role. The port's `albumDraw` takes no header
   * side, so it is measured here.
   */
  wordSide(_pivot: boolean): WordSide | null {
    const c = this.chrome_;
    const s = this.d.s;
    return morphSide(s, ALBUMS, Roles.albumHeader, true, c.headerAlpha, c.headerRestX(),
      px(Tok.page_headerBaseline, s.stdPpu), -1);
  }

  item(): number {
    return -1;
  }

  grounded(): boolean {
    return false;
  }

  kind(): PageKind {
    return PageKind.Plain;
  }

  top(): number {
    return this.geo.rowsTopPx(this.lift);
  }

  bottom(): number {
    return this.geo.bottom;
  }

  count(): number {
    return this.m.count;
  }

  scroll(): number {
    return this.m.track.q;
  }

  over(): number {
    return this.m.over;
  }

  rowY(i: number): number {
    return this.geo.top + this.m.track.topOf(i);
  }

  /** `ground`: the album page paints no ground of its own. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    void canvas;
    void leave;
    void arrive;
  }

  /** `row(i, y, now)`: one row, through the model's press/glow state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const model = this.m.rowModel(i);
    if (model === null) {
      return;
    }
    const look: AlbumLook = this.m.look(i, now, true);
    this.d.row(canvas, y, look, this.d.ink(model), true);
  }

  /** `rest`: the block, every row the band shows, then the rings. */
  rest(canvas: drawing.Canvas, now: number): void {
    this.d.block(canvas, this.lift);
    if (!this.m.gone) {
      restRows(canvas, this, now);
    }
    this.d.rings(canvas, this.m.ringLooks(now, false), this.lift, this.m.track.q);
  }

  /** `tileRect(album)`: this page's cover, for a tile morph. */
  tileRect(album: number): Edges | null {
    return album === this.m.id ? this.geo.artRect(this.lift) : null;
  }

  /** `tile(album, side, cx, cy, alpha)`: the cover a tile morph flies. */
  tile(canvas: drawing.Canvas, album: number, side: number, cx: number, cy: number,
    alpha: number): void {
    const img: ArtImage | null = album === this.m.id ? this.m.tileArt(Math.round(side)) : null;
    if (!tileLogged) {
      tileLogged = true;
      hilog.info(DOMAIN, TAG, 'album tile: id=%{public}d side=%{public}d cx=%{public}d '
        + 'cy=%{public}d alpha=%{public}s art=%{public}s', album, Math.round(side),
        Math.round(cx), Math.round(cy), alpha.toFixed(3),
        img === null ? 'none' : img.width.toString());
    }
    albumTile(canvas, img, side, cx, cy, alpha);
  }

  /** `hide(h)`: the transition is morphing this cover, so do not draw it. */
  hide(h: TileHide | null): void {
    this.m.hidden = h !== null && h.album === this.m.id;
  }

  /** `npArtTop`: where now playing's cover lands on this page. */
  npArtTop(): number {
    return this.geo.artRect(this.lift).y0;
  }

  thumbFade(at: number): number {
    return this.m.fade.at(at);
  }

  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.geo.thumb(this.m.track);
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
