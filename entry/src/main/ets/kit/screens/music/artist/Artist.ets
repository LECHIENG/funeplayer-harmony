// Ported 1:1 from kit/screens/.../music/artist/ArtistModel.kt, ArtistPaint.kt
// and ArtistLayer.kt (GPL-3.0-or-later).
//
// The artist page: the artist's name, the three detail rings and the "in
// collection" label above a list that is either the artist's albums (a cover,
// a play ring and the album's title/year) or the artist's songs, read a window
// at a time through `Paging`.
//
// Fidelity notes.
//   * `suspend fun` is an ordinary call — the library answers synchronously.
//     The host reads once per frame with the same AHEAD_ROWS window the original
//     layer asks for.
//   * `keptU(u, s)` (Scale.kt:251-256) is ported whole: `fx(u)` then the same
//     `ppu == std ? v : fxDiv(fxInt(px64(v, std)), ppu)` branch.
//   * `RowSpec.of64(pitch64, s, view, top64)` is built from the ported
//     `RowSpec` constructor with the same fields, in the same order.
//   * `RowTrack.resize` / `count` / `rescale` are `resizeSpec` / `countTo` /
//     `rescaleSpec` — ArkTS cannot overload, and the port's RowTrack already
//     carries those names.
//   * `boxed(ref, side)` and `boxed(head)` cannot both be `boxed` for the same
//     reason, so the two-argument one is `boxedRef`.
//   * `press.look(now)` / `rings.stale(now)` are `lookAll` / `staleAny` for the
//     same reason.
//   * `DrawScope` receivers become an explicit `canvas`, and `rec` / `name`
//     (the transition recorder) are dropped, as everywhere else in this port.
//     `shifted(rec, 0, y) { row(...) }` becomes `row(canvas, y, ...)` because the
//     port's row painters take the row's absolute top instead of a translated
//     scope.
//   * `ArtistGeo.ringCx` / `ringCy` / `rowRingAt` divide two Ints (`ring / 2`),
//     so the port truncates; the `Tok` divisions in `ringAt` are Float and are
//     not truncated.
//   * `artTile(t, img, box, role, 0, s)` (Tiles.kt:81-88) has no ArkGraphics2D
//     counterpart for `drawImage(img, dstOffset, dstSize)`, so a cover is drawn
//     when its decoded side equals the rect's side, the caption box when the
//     cover is known to be missing, and the tile colour otherwise — the same
//     rule the hub's tile already uses.
//   * `pressGlow` (the album row's press glow) is not ported: `RowsPaint`'s
//     `pressGlow` is private and takes the home glow texts.
//   * `albumGlowsAt` / `restGlows` are ported as `ArtistLights` over the shared
//     `tileGlowOf` / `paintTileGlow` (the same pair the hub's `tileLights`
//     uses).
//   * `sides` / `headerSide` are built in `wordSide` instead of in `artistDraw`
//     (ArtistPaint.kt:365-367): the draw half carries no sides, and only the
//     active pivot's is ever read back, so the active one is measured there.
//   * `target` (the row targets), `state` / `restoreState` / `restoreAt` (saved
//     scroll) and `leaveBands` (the NP leave split) are not ported: row sheets,
//     saved state and the NP leave bands are not wired here yet. `ringTarget` is.
//     The layer's `lists` (the per-pane `ListTouch`) is the host's: it builds
//     them and hands the array to `setLists`, which is what `haltList` reads.

import { drawing } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ArtRef, Kind, Listing, Row, TrackIds } from '../../../api/Library';
import type { LibraryView } from '../../../api/Library';
import { Accent } from '../../../Accent';
import { ArtImage, ArtKey } from '../../../art/Art';
import { alpha255 } from '../../../Alpha';
import { Chrome, PivotInk } from '../../../Chrome';
import { Edges } from '../../../Edges';
import { FocusTrack, focusAfterScrollTrack } from '../../../Focus';
import { Glow, GlowPair } from '../../../Glow';
import {
  Metrics, Role, Roles, Scale, fx, fxDiv, fxInt, px, px64, roleFont, rolePx,
} from '../../../Fonts';
import { pen64Px } from '../../../Layout';
import { PressSlots } from '../../../PressSlots';
import { RowKind, RowModel } from '../../../Rows';
import { RowGlow, RowInk, listRow, rowInk } from '../../../RowsPaint';
import { TextFace, Word, word as wordMeasure, textWidth } from '../../../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../../../text/Bidi';
import { drawWord } from '../../../text/Draw';
import { BoxInk, Tiles, boxInk } from '../../../Tiles';
import { ThumbRect, trackThumbOf } from '../../../Thumb';
import { wrapRanges, nextCluster } from '../../../Wrap';
import { drawThumb } from '../../../np/LyricsDraw';
import { Ink, Inks, ringPress, TileGlowAt, paintTileGlow, tileGlowOf } from '../../../np/NpDraw';
import { drawGlyph, drawRing } from '../../../GlyphDraw';
import { PivotMotion } from '../../../motion/Motion';
import { RowSpec, RowTrack, ThumbFade } from '../../../np/ThumbFade';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, TileHide, WordSide, clipped, layered, shifted } from '../../../stack/MoveTypes';
import type { ListTouch } from '../../../touch/Arbiter';
import { Glyph, Glyphs } from '../../../../gen/Glyphs';
import { Tok } from '../../../../gen/Tok';
import { SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';
import { HUB_ARTISTS } from '../hub/HubMap';
import { morphSide } from '../hub/HubPagePaint';
import { MusicPage, pivotsOf } from '../MusicPage';
import { Paging } from '../Paging';
import { PivotPage, pivotSwitchEnd } from '../PivotPage';
import { albumTile } from '../album/Album';
import { RingLook, RING_HALF, detailRing } from './Rings';

/** `ARTIST_ALBUMS` / `ARTIST_SONGS`: which pane the pivot shows. */
export const ARTIST_ALBUMS: number = 0;
export const ARTIST_SONGS: number = 1;

/** `RING_PLAY` / `RING_ADD` / `RING_SHUFFLE`: which ring owns focus. */
export const RING_PLAY: number = 0;
export const RING_ADD: number = 1;
export const RING_SHUFFLE: number = 2;

/** `RINGS`: how many detail rings the block draws. */
export const RINGS: number = 3;

/** `IN_COLLECTION`: the label under the rings. */
const IN_COLLECTION: string = 'in collection';

/** `RING_GLYPHS` — ArtistPaint.kt:104. */
const RING_GLYPHS: Glyph[] = [Glyphs.play, Glyphs.plus, Glyphs.shuffle];

/** How many `wordSide` answers the probe below reports, and how many it has seen. */
const WORD_SIDE_PROBE_FRAMES: number = 40;
let wordSideProbe: number = 0;

function f(v: number): number {
  return Math.fround(v);
}

/** `faceOf(role, s, ppu)` — the same TextFace construction Chrome.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  return new TextFace(file, size, f(f(role.tracking) * f(ppu)) / size);
}

/** `keptU(u, s)` — Scale.kt:251-256: a design unit re-based onto this scale. */
function keptU(u: number, s: Scale): number {
  const v = fx(u);
  const ppu = fx(s.ppu);
  const std = fx(s.stdPpu);
  return ppu === std ? v : fxDiv(fxInt(px64(v, std)), ppu);
}

/** `detailLabel()` — ArtistPaint.kt:106: the label's own role. */
function detailLabel(): Role {
  return new Role(Tok.type_detailLabel_size, Roles.detailTitle.weight, Roles.detailTitle.cased,
    Tok.type_detailLabel_alpha, Roles.detailTitle.tracking);
}

/** `artistHeader()` — ArtistPaint.kt:108: the header in the pivot's weight. */
function artistHeader(): Role {
  return new Role(Roles.pageHeader.size, Roles.pivotActive.weight, Roles.pivotActive.cased,
    Roles.pageHeader.alpha, Roles.pageHeader.tracking);
}

/** One pivot label in one of the four inks the strip needs (Chrome.ets:566). */
function pivotWord(text: string, role: Role, s: Scale, ppu: number): Word {
  const face = faceOf(role, s, ppu);
  return wordMeasure(text, role.cased, face, face, null, s.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
}

/**
 * `artistChrome` — ArtistPaint.kt:110-116: the page's own header.
 *
 * "artists" in `artistHeader()` at `stdPpu`, with the artist page's own pivots
 * (albums / songs) in the four inks `chromeOf` builds.
 */
export function artistChrome(s: Scale): Chrome {
  const sp: number = s.stdPpu;
  const role: Role = artistHeader();
  const face = faceOf(role, s, sp);
  const head = wordMeasure(pivotsOf(MusicPage.hub())[HUB_ARTISTS], role.cased, face, face, null,
    s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const names: string[] = pivotsOf(MusicPage.artist(0));
  const inks: PivotInk[] = [];
  for (let i = 0; i < names.length; i++) {
    inks.push(new PivotInk(
      pivotWord(names[i], Roles.pivotInactive, s, s.ppu),
      pivotWord(names[i], Roles.pivotActive, s, s.ppu),
      pivotWord(names[i], Roles.pivotInactive, s, sp),
      pivotWord(names[i], Roles.pivotActive, s, sp)));
  }
  return new Chrome(s, head, inks);
}

/**
 * `artistSide(m, now)` — ArtistLayer.kt:88-91: which pane the page draws right now.
 *
 * At rest it is the showing pivot. While a switch runs it is the outgoing pane
 * (`switchFrom`) until `motion.entering` flips at `motion_pivotOut`, then the
 * incoming one — that is what makes the rows cross over instead of popping.
 */
export function artistSide(m: ArtistModel, now: number): number {
  if (m.switchAt === null || !m.switching(now)) {
    return m.pivot;
  }
  return m.motion.entering(now) ? m.pivot : m.switchFrom;
}

/** `ArtistGeo` — ArtistModel.kt:75-140: where the block, the rings and the rows sit. */
export class ArtistGeo {
  readonly s: Scale;
  private readonly sp: number;
  readonly ppu64: number;
  readonly top64: number;
  readonly boxTop: number;
  readonly clipTop: number;
  readonly bottom: number;
  readonly view: number;
  readonly albumPitch: number;
  readonly ring: number;
  readonly ringTop: number;
  readonly nameBase: number;
  readonly nameX: number;
  readonly labelBase: number;
  readonly labelX: number;
  readonly side: number;
  readonly artX: number;
  readonly rowRing: number;
  readonly rowInset: number;
  private readonly rowRingR: number;
  readonly textX: number;
  readonly right: number;
  readonly pivotTop: number;
  readonly contentTop: number;

  constructor(s: Scale) {
    this.s = s;
    const sp: number = s.stdPpu;
    this.sp = sp;
    this.ppu64 = fx(s.ppu);
    this.top64 = keptU(s.board.detailRowsTop, s);
    this.boxTop = px64(this.top64, this.ppu64);
    this.clipTop = px(s.board.detailRowsTop, sp);
    this.bottom = px(s.stdContentBottom, sp);
    this.view = this.bottom - this.boxTop;
    this.albumPitch = px64(keptU(Tok.detailRow, s), this.ppu64);
    this.ring = px(Tok.detailBlockRing, sp);
    this.ringTop = px(s.board.detailRingTop, sp);
    this.nameBase = px(s.board.detailNameBaseline, s.ppu);
    this.nameX = px(Tok.hubEdge, s.ppu);
    this.labelBase = px(s.board.detailLabelBaseline, sp);
    this.labelX = px(Tok.hubEdge, sp);
    this.side = px(Tok.tileL, sp);
    this.artX = px(Tok.hubEdge, sp);
    this.rowRing = px(Tok.detailRing, sp);
    this.rowInset = px(Tok.detailRingInset, sp);
    this.rowRingR = Math.trunc(this.rowRing / RING_HALF)
      + px((Tok.rowPlayRing - Tok.rowRing) / RING_HALF, sp);
    this.textX = px(Tok.detailTextX, sp);
    this.right = s.widthPx - px(Tok.hubEdge, sp);
    this.pivotTop = px(s.board.pivotTop, sp);
    this.contentTop = px(s.board.page_contentTop, sp);
  }

  /** `ringX(i)`: ring `i`'s centre x, in design units. */
  ringX(i: number): number {
    if (i === RING_PLAY) {
      return Tok.detailRingX0;
    }
    return i === RING_ADD ? Tok.detailRingX1 : Tok.detailRingX2;
  }

  /** `ringCx(i)`: ring `i`'s centre x, in px. */
  ringCx(i: number): number {
    return px(this.ringX(i), this.sp) + Math.trunc(this.ring / RING_HALF);
  }

  /** `ringCy`: the rings' centre y. */
  get ringCy(): number {
    return this.ringTop + Math.trunc(this.ring / RING_HALF);
  }

  /** `spec(p)`: the rows' track spec — the songs pane runs at the song pitch. */
  spec(p: number): RowSpec {
    if (p === ARTIST_SONGS) {
      const pitch64: number = fx(Tok.rowSong);
      return new RowSpec(px64(pitch64, this.ppu64) + 1, this.view, 0, pitch64, this.ppu64, false,
        this.top64);
    }
    return new RowSpec(this.albumPitch, this.view);
  }

  /** `ringAt(x, y)`: which ring a press landed on, or -1. */
  ringAt(x: number, y: number): number {
    const half: number = (Tok.detailBlockRing + Tok.detailRingGap) / RING_HALF;
    const cy: number = this.s.board.detailRingTop + Tok.detailBlockRing / RING_HALF;
    const sx: number = x / this.sp;
    const sy: number = y / this.sp;
    for (let i = 0; i < RINGS; i++) {
      const cx: number = this.ringX(i) + Tok.detailBlockRing / RING_HALF;
      if (sx >= cx - half && sx < cx + half && sy >= cy - half && sy < cy + half) {
        return i;
      }
    }
    return -1;
  }

  /** `rowTop(t, r)`: row `r`'s top, in px. */
  rowTop(t: RowTrack, r: number): number {
    return this.boxTop + t.topOf(r) - t.q;
  }

  /** `rowRingAt(x, y)`: is the press on an album row's play ring? */
  rowRingAt(x: number, y: number): boolean {
    const dx: number = x - (this.artX + this.side - this.rowInset - Math.trunc(this.rowRing / RING_HALF));
    const dy: number = y - (this.rowInset + Math.trunc(this.rowRing / RING_HALF));
    return dx * dx + dy * dy <= this.rowRingR * this.rowRingR;
  }

  /** `thumb(t)`: the scrollbar, or null while the list is shorter than its band. */
  thumb(t: RowTrack): ThumbRect | null {
    return trackThumbOf(this.s, this.boxTop, this.bottom, t);
  }

  /** `openRect()`: the cover a morph starts from before the first read. */
  openRect(): Edges {
    return new Edges(this.artX, this.boxTop, this.artX + this.side, this.boxTop + this.side);
  }
}

/** `ArtistPane` — ArtistModel.kt:142-171: one pivot's listing and its list state. */
export class ArtistPane {
  readonly pivot: number;
  readonly listing: Listing;
  private paging_: Paging;
  private total_: number = -1;
  /** `track`: the list's scroll offset. */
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
  /** `ringRow`: the album row whose play ring is held, or -1. */
  ringRow: number = -1;
  private aim_: number = -1;
  private aims_: number = 0;
  /** `aimed`: the aim cursor the host has caught up with. */
  aimed: number = 0;

  constructor(pivot: number, listing: Listing) {
    this.pivot = pivot;
    this.listing = listing;
    this.paging_ = new Paging(listing);
    this.focus.attach();
  }

  /** `paging`: the window over this pane's listing. */
  get paging(): Paging {
    return this.paging_;
  }

  /** `total`: how many rows the listing holds, or -1 before the first read. */
  get total(): number {
    return this.total_;
  }

  set total(v: number) {
    this.total_ = v;
  }

  /** `count`: the rows the pane shows. */
  get count(): number {
    return Math.max(0, this.total_);
  }

  /** `aim`: the offset the list is being aimed at, or -1. */
  get aim(): number {
    return this.aim_;
  }

  /** `aims`: bumped on every `aimTo`. */
  get aims(): number {
    return this.aims_;
  }

  /** `clear()`: throw the window away. */
  clear(): void {
    this.paging_ = new Paging(this.listing);
  }

  /** `aimTo(q)`: aim the list at an offset. */
  aimTo(q: number): void {
    this.aim_ = q;
    this.aims_ = this.aims_ + 1;
  }

  /** `row(i)`: the row at an absolute index, from the current window. */
  row(i: number): Row | null {
    const w = this.paging_.window();
    return w === null ? null : w.row(i);
  }
}

/** `ArtistLook` — ArtistModel.kt:173: what one row needs from the model. */
export class ArtistLook {
  readonly alpha: number;
  readonly focused: boolean;
  readonly glow: number | null;
  readonly lit: number;
  readonly ring: number;
  readonly back: boolean;
  readonly ringLit: number;

  constructor(alpha: number, focused: boolean, glow: number | null, lit: number, ring: number,
    back: boolean = false, ringLit: number = 0) {
    this.alpha = alpha;
    this.focused = focused;
    this.glow = glow;
    this.lit = lit;
    this.ring = ring;
    this.back = back;
    this.ringLit = ringLit;
  }
}

/** `ArtistModel` — ArtistModel.kt:177-420. */
export class ArtistModel extends PivotPage {
  readonly id: number;
  readonly panes: ArtistPane[];
  /** 列表超滚位移（px），来自当前 pane 的 artistLists[pivot].over。 */
  over: number = 0;
  /** `name`: the artist's name, once the first read has answered. */
  name: string | null = null;
  private gone_: boolean = false;
  private gen_: number = -1;
  private loads_: number = 0;
  /** `onRings`: do the rings own focus (rows dim) or does a row? */
  onRings: boolean = true;
  /** `ring`: which ring is focused. */
  ring: number = RING_PLAY;
  private wasOnRings: boolean = true;
  private wasRing: number = -1;
  /** `rings`: the rings' own press slots. */
  readonly rings: PressSlots = new PressSlots();
  /** `fade`: the scrollbar's hold-then-fade alpha. */
  readonly fade: ThumbFade = new ThumbFade();
  /** `switchFade`: the scrollbar's alpha when the pivot switch started. */
  switchFade: number = 1;
  /** `art`: the covers this page has read, by `ArtKey.Cover(ref, side)`. */
  readonly art: Map<string, ArtImage | null> = new Map<string, ArtImage | null>();
  /** `playing`: the track on air's ids, so its album keeps the accent. */
  playing: TrackIds | null = null;
  /** `track`: the track on air, so its song row keeps the accent. */
  track: number | null = null;
  /** `hiddenAlbum`: the cover a transition is morphing, so do not draw it. */
  hiddenAlbum: number = -1;
  /** `hiddenRing`: does the hidden cover's row ring go too? */
  hiddenRing: boolean = false;
  private switchAt_: number | null = null;
  private switchFrom_: number = 0;
  /** `motion`: the pivot switch's own animation. */
  readonly motion: PivotMotion = new PivotMotion();
  private drags_: number = 0;
  /** `geo`: the geometry of the last layout. */
  geo: ArtistGeo | null = null;
  /**
   * `lists`: the host's arbiter lists, one per pane (ArtistLayer.kt:129).
   *
   * The host builds them when a finger first reaches the list band and hands the
   * array over; until then `haltList` has nothing to halt.
   */
  private listTouches: ListTouch[] = [];
  /** `wakes`: the original's conflated channel, a counter here. */
  wakes: number = 0;

  constructor(entry: number, id: number) {
    super(entry, MusicPage.artist(id));
    this.id = id;
    this.panes = [
      new ArtistPane(ARTIST_ALBUMS, Listing.artistAlbums(id)),
      new ArtistPane(ARTIST_SONGS, Listing.artistTracks(id)),
    ];
  }

  /** `pane`: the pane the pivot shows. */
  get pane(): ArtistPane {
    return this.panes[this.pivot];
  }

  /** `gone`: the artist is no longer in the library. */
  get gone(): boolean {
    return this.gone_;
  }

  /** `gen`: the library generation the page was read from. */
  get gen(): number {
    return this.gen_;
  }

  /** `loads`: how many times the page has been read. */
  get loads(): number {
    return this.loads_;
  }

  /** `switchAt`: when the pivot switch started, or null. */
  get switchAt(): number | null {
    return this.switchAt_;
  }

  /** `switchFrom`: the pivot the switch came from. */
  get switchFrom(): number {
    return this.switchFrom_;
  }

  /** `drags`: how many drag / release steps the pivot has seen. */
  get drags(): number {
    return this.drags_;
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    this.wakes = this.wakes + 1;
  }

  ready(): boolean {
    const p = this.pane;
    return this.gone_ || (p.total >= 0
      && (p.total === 0 || p.row(p.track.drawFirst) !== null));
  }

  /** `geometry(g)`: adopt a new layout. */
  geometry(g: ArtistGeo): void {
    this.geo = g;
    for (let i = 0; i < this.panes.length; i++) {
      this.panes[i].track.resizeSpec(g.spec(this.panes[i].pivot));
    }
  }

  /** `load(v)`: the first read — the name and both panes' counts. */
  load(v: LibraryView): void {
    const at = v.indexOf(Listing.artists(), Kind.Artist, this.id);
    if (at === null) {
      this.empty();
    } else {
      this.gone_ = false;
      const rows: Row[] = v.page(Listing.artists(), at, 1).rows;
      if (rows.length > 0) {
        this.name = rows[0].title;
      }
      for (let i = 0; i < this.panes.length; i++) {
        this.panes[i].total = v.page(this.panes[i].listing, 0, 0).total;
      }
    }
    this.gen_ = v.generation();
    if (this.pane.count === 0) {
      this.onRings = true;
    }
    this.loads_ = this.loads_ + 1;
  }

  /**
   * `target(p, i)` (ArtistModel.kt:305-312): the row's sheet target — what a long
   * press opens. Null while the row is not in the pane's paging window. The
   * albums pane opens an album, the songs pane a song of the artist's listing;
   * the song target carries the row index as `start`, like the album page's.
   */
  target(p: number, i: number): SheetTarget | null {
    const r = this.panes[p].row(i);
    if (r === null) {
      return null;
    }
    if (p === ARTIST_ALBUMS) {
      return new SheetTarget(SheetKind.Album, r.title, Listing.albumTracks(r.id), this.gen,
        0, null, Kind.Album, r.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Artist);
    }
    return new SheetTarget(SheetKind.Song, r.title, Listing.artistTracks(this.id), this.gen,
      i, r.id, Kind.Song, r.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Artist);
  }

  /**
   * `ringTarget(i)` (ArtistModel.kt:314-318): the artist's own sheet target —
   * what the add ring enqueues and what a long press would open. Null while the
   * page has no name, and null for ring indices outside the three-ring band.
   */
  ringTarget(i: number): SheetTarget | null {
    const n = this.name;
    if (n === null || i < 0 || i >= RINGS) {
      return null;
    }
    return new SheetTarget(SheetKind.Artist, n, Listing.artistTracks(this.id), this.gen,
      0, null, Kind.Artist, this.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Artist);
  }

  /** `empty()`: the artist is gone, so both panes hold nothing. */
  private empty(): void {
    this.gone_ = true;
    for (let i = 0; i < this.panes.length; i++) {
      this.panes[i].total = 0;
      this.panes[i].clear();
    }
    this.onRings = true;
  }

  /** `migrate(v, now)`: the library moved — re-read, keeping each pane's row. */
  migrate(v: LibraryView, now: number): void {
    const keys: (number | null)[] = [];
    for (let i = 0; i < this.panes.length; i++) {
      const r = this.panes[i].row(this.panes[i].focus.row);
      keys.push(r === null ? null : r.id);
    }
    this.load(v);
    for (let i = 0; i < this.panes.length; i++) {
      const p = this.panes[i];
      p.press.reset();
      p.glow.off();
      if (p.count === 0) {
        continue;
      }
      const key = keys[i];
      let r: number = p.focus.row;
      if (key !== null) {
        const at = v.indexOf(p.listing, p.pivot === ARTIST_ALBUMS ? Kind.Album : Kind.Song, key);
        if (at !== null) {
          r = at;
        }
      }
      r = Math.min(Math.max(r, 0), p.count - 1);
      p.paging.show(v, r, r);
      p.focus.set(r, p.count, now, false);
    }
    if (this.pane.count === 0) {
      this.onRings = true;
    }
  }

  /** `pageView(v)`: the view this page reads from. */
  pageView(v: LibraryView): LibraryView {
    return v;
  }

  /** `show(v, p, first, last)`: make sure pane `p`'s window covers these rows. */
  show(v: LibraryView, p: number, first: number, last: number): void {
    const pn = this.panes[p];
    if (pn.count === 0) {
      return;
    }
    pn.paging.show(v, Math.max(0, first), last);
  }

  /**
   * `loadArt(v, cache, ref, px)`: read one cover into `art`, unless it is already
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
        return false;
      }
    }
    try {
      const b: ArtImage | null = await load(ref, side);
      this.art.set(k, b);
      return false;
    } catch (e) {
      return true;
    }
  }

  /** `keepArt(keys)`: drop every cover whose key is not in `keys`. */
  keepArt(keys: Set<string>): void {
    const drop: string[] = [];
    this.art.forEach((_v: ArtImage | null, k: string): void => {
      if (!keys.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.art.delete(drop[i]);
    }
  }

  /** `songModel(i)`: the drawing half of song row `i`. */
  songModel(i: number): RowModel | null {
    const r = this.panes[ARTIST_SONGS].row(i);
    if (r === null) {
      return null;
    }
    return new RowModel(RowKind.Item, r.title, r.sub, r.album === null ? '' : r.album, '', '',
      false, this.track === r.id, false, false, false, false, false, false, false, true);
  }

  /** `litAlbum(id)`: is this the album that is on air? */
  litAlbum(id: number): boolean {
    return this.playing !== null && this.playing.album === id;
  }

  /** `look(p, i, now, hideFocus)`: alpha, focus, glow and the two ring levels. */
  look(p: number, i: number, now: number, hideFocus: boolean): ArtistLook {
    const pn = this.panes[p];
    const on: number = p === ARTIST_ALBUMS ? Tok.alpha_full : Tok.type_listPrimary_alpha;
    const off: number = p === ARTIST_ALBUMS ? Tok.alpha_high : Tok.type_listPrimary_alphaDim;
    const alpha: number = this.onRings ? off : pn.focus.rowAlpha(i, now, on, off);
    const focused: boolean = !this.onRings && !hideFocus && i === pn.focus.row;
    const back: boolean = pn.glow.glow.key !== i && pn.glow.back.key === i;
    const lit: number = pn.press.lit(i, now);
    const ring: boolean = p === ARTIST_ALBUMS && i === pn.ringRow;
    const glow: number | null = (pn.glow.glow.key === i || back) ? lit : null;
    if (ring) {
      return new ArtistLook(alpha, focused, glow, 0, 0, back, pn.press.look(i, now));
    }
    return new ArtistLook(alpha, focused, glow, lit, pn.press.ring(i, now), back);
  }

  /** `ringLook(i, now, hideFocus)`: ring `i`'s focus and press level. */
  ringLook(i: number, now: number, hideFocus: boolean): RingLook {
    return new RingLook(this.onRings && this.ring === i && !hideFocus, this.rings.lit(i, now));
  }

  /** `ringDown(i, now)`: a finger landed on ring `i`. */
  ringDown(i: number, now: number): void {
    this.keepRings();
    this.onRings = true;
    this.ring = i;
    this.rings.down(i, now);
  }

  /** `listDown()`: a finger landed on a row, so the rows own focus. */
  listDown(): void {
    this.keepRings();
    this.onRings = false;
  }

  /** `keepRings()`: remember the ring state a press is about to change. */
  private keepRings(): void {
    this.wasOnRings = this.onRings;
    this.wasRing = this.ring;
  }

  /** `albumRow(album)`: the album row's absolute index, or -1. */
  albumRow(album: number): number {
    const pn = this.panes[ARTIST_ALBUMS];
    const w = pn.paging.window();
    if (w === null) {
      return -1;
    }
    for (let i = 0; i < w.rows.length; i++) {
      if (w.rows[i].id === album) {
        return i + w.offset;
      }
    }
    return -1;
  }

  /** `rectOf(album, at)`: the album's cover square, for a tile morph. */
  rectOf(album: number, at: ArtistGeo | null): Edges | null {
    if (at === null) {
      return null;
    }
    if (this.pivot !== ARTIST_ALBUMS) {
      return null;
    }
    const pn = this.panes[ARTIST_ALBUMS];
    if (pn.paging.window() === null) {
      return at.openRect();
    }
    const r = this.albumRow(album);
    if (r < 0) {
      return null;
    }
    const top = at.rowTop(pn.track, r);
    return new Edges(at.artX, top, at.artX + at.side, top + at.side);
  }

  /** `cell(album)`: does the pivot draw this album as a grid cell? */
  cell(album: number): boolean {
    const g = this.geo;
    if (g === null) {
      return false;
    }
    if (this.pivot !== ARTIST_ALBUMS || this.panes[ARTIST_ALBUMS].paging.window() === null) {
      return false;
    }
    const e = this.rectOf(album, g);
    if (e === null) {
      return false;
    }
    return e.y0 >= g.clipTop && e.y1 <= g.bottom;
  }

  /** `boxed(ref, side)`: is this cover known to be missing? */
  boxedRef(ref: ArtRef | null, side: number): boolean | null {
    if (ref === null) {
      return true;
    }
    const k: string = ArtKey.cover(ref.toString(), side);
    if (!this.art.has(k)) {
      return null;
    }
    return this.art.get(k) === null;
  }

  /** `boxed(head)`: does this page draw the row's cover inside a box? */
  boxed(head: Row): boolean | null {
    const g = this.geo;
    if (g === null) {
      return super.boxed(head);
    }
    return this.boxedRef(head.art, g.side);
  }

  animating(now: number): boolean {
    const pn = this.pane;
    return this.switching(now) || this.motion.active(now) || pn.focus.animating(now)
      || pn.press.staleIn(pn.track.drawFirst, pn.track.rowAt(pn.track.q + pn.track.view - 1), 1, now)
      || this.rings.staleAny(now) || pn.glow.glow.moving(now) || pn.glow.back.moving(now)
      || this.fade.fading(now);
  }

  wakeAt(now: number): number | null {
    const a = this.pane.press.due(now);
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
    const pn = this.pane;
    const gs: Glow[] = [pn.glow.glow, pn.glow.back];
    for (let i = 0; i < gs.length; i++) {
      const k = gs[i].key;
      if (k === null) {
        continue;
      }
      if (!pn.press.framed(k, now) && pn.press.lit(k, now) === 0) {
        gs[i].clear();
      }
    }
  }

  /** `switching(now)`: is a pivot switch still running? */
  switching(now: number): boolean {
    return this.switchAt_ !== null && now - this.switchAt_ < pivotSwitchEnd();
  }

  /** `thumbAlpha(now)`: the scrollbar's alpha, across a pivot switch. */
  thumbAlpha(now: number): number {
    if (this.switchAt_ === null || !this.switching(now)) {
      return this.fade.at(now);
    }
    return (this.motion.thumbIn(now) ? this.fade.at(now) : this.switchFade)
      * this.motion.thumbAlpha(now);
  }

  canSwitch(d: number): boolean {
    const n: number = pivotsOf(this.page).length;
    return this.pivot + d >= 0 && this.pivot + d < n;
  }

  motionActive(now: number): boolean {
    return this.motion.active(now);
  }

  /** `haltList()`: stop the showing pivot's list (ArtistModel.kt:401-403). */
  haltList(): void {
    const t = this.listTouches.length > this.pivot ? this.listTouches[this.pivot] : null;
    if (t !== null && t !== undefined) {
      t.halt();
    }
  }

  /** `m.lists = touches` (ArtistLayer.kt:129): the host's arbiter lists, one per pane. */
  setLists(lists: ListTouch[]): void {
    this.listTouches = lists;
  }

  switchTo(p: number, now: number): boolean {
    const to: number = Math.min(Math.max(p, 0), pivotsOf(this.page).length - 1);
    if (to === this.pivot) {
      return false;
    }
    const from: number = this.motion.dragging ? this.motion.offset : 0;
    this.pane.press.reset();
    this.pane.glow.off();
    this.switchFrom_ = this.pivot;
    this.switchDir = to > this.pivot ? 1 : -1;
    this.pivot = to;
    this.switchFade = this.fade.at(now);
    this.fade.show(now);
    this.switchAt_ = now;
    this.motion.begin(now, this.switchDir, from);
    if (this.pane.count === 0) {
      this.onRings = true;
    }
    return true;
  }

  toTop(now: number): boolean {
    const pn = this.pane;
    if (pn.count === 0 || (pn.focus.row === 0 && pn.track.q === 0)) {
      return false;
    }
    this.haltList();
    pn.focus.set(0, pn.count, now, false);
    pn.aimTo(0);
    return true;
  }

  land(): void {
    this.switchAt_ = null;
    this.motion.end();
  }

  drag(dxU: number, now: number): void {
    if (!this.motion.dragging && this.motion.active(now)) {
      this.land();
    }
    this.motion.drag(dxU);
    this.drags_ = this.drags_ + 1;
  }

  release(now: number): void {
    if (!this.motion.dragging) {
      return;
    }
    this.motion.release(now);
    this.drags_ = this.drags_ + 1;
  }

  unpress(now: number): void {
    if (this.wasRing >= 0) {
      this.onRings = this.wasOnRings;
      this.ring = this.wasRing;
      this.wasRing = -1;
    }
    this.pane.focus.unpress(this.pane.count, now);
  }

  dropUnpress(): void {
    this.wasRing = -1;
    for (let i = 0; i < this.panes.length; i++) {
      this.panes[i].focus.dropUnpress();
    }
  }

  dragX(now: number, ppu: number): number {
    return this.switching(now) ? 0 : this.motion.dx(now, ppu);
  }

  /** `afterScroll(now)`: pull focus back into the band. */
  afterScroll(now: number): void {
    const pn = this.pane;
    pn.focus.dropUnpress();
    if (pn.count === 0) {
      return;
    }
    const r: number = focusAfterScrollTrack(pn.focus.row, pn.track);
    if (r !== pn.focus.row) {
      pn.focus.set(r, pn.count, now, false);
    }
  }

  /** `reopen(now)`: a page opened again starts on the play ring. */
  reopen(now: number): void {
    this.ring = RING_PLAY;
    for (let i = 0; i < this.panes.length; i++) {
      const p = this.panes[i];
      if (i === this.pivot || p.count === 0) {
        continue;
      }
      p.track.at(0);
      p.focus.set(0, p.count, now, false);
    }
  }

  drop(): void {
    this.art.clear();
  }
}

/** `AlbumInk` — ArtistPaint.kt:106: an album row's title lines, year and box. */
export class AlbumInk {
  readonly title: Word[];
  readonly year: Word;
  readonly box: BoxInk | null;

  constructor(title: Word[], year: Word, box: BoxInk | null) {
    this.title = title;
    this.year = year;
    this.box = box;
  }
}

/** `ArtistDraw` — ArtistPaint.kt:118-300: the measured half of the page. */
/** `TileLights` (HubPaint.kt:428-439) as the artist page's album pane uses it. */
export class ArtistLights {
  readonly glows: TileGlowAt[] = [];
  readonly tops: number[] = [];
  readonly holes: Edges[] = [];
}

export class ArtistDraw {
  readonly m: ArtistModel;
  readonly geo: ArtistGeo;
  private readonly nameOf: (n: string) => Word;
  readonly label: Word;
  private readonly albumOf: (r: Row, lit: boolean) => AlbumInk;
  private readonly songOf: (r: RowModel) => RowInk;
  readonly accent: number;
  readonly accentOff: boolean;
  private readonly albums: Map<Row, AlbumInk> = new Map<Row, AlbumInk>();
  private readonly albumsLit: Map<Row, AlbumInk> = new Map<Row, AlbumInk>();
  private readonly songs: Map<RowModel, RowInk> = new Map<RowModel, RowInk>();
  private nameText: string = '';
  private name_: Word | null = null;
  private readonly brush: drawing.Brush = new drawing.Brush();
  private readonly artBrush: drawing.Brush = new drawing.Brush();
  private readonly tileBrush: drawing.Brush = new drawing.Brush();
  private readonly lineBrush: drawing.Brush = new drawing.Brush();
  /** The rings' ink pair (white), as `detailRing` / `ringPress` want it. */
  private readonly ringInks: Inks = new Inks();

  constructor(m: ArtistModel, geo: ArtistGeo, nameOf: (n: string) => Word, label: Word,
    albumOf: (r: Row, lit: boolean) => AlbumInk, songOf: (r: RowModel) => RowInk,
    accent: number, accentOff: boolean) {
    this.m = m;
    this.geo = geo;
    this.nameOf = nameOf;
    this.label = label;
    this.albumOf = albumOf;
    this.songOf = songOf;
    this.accent = accent;
    this.accentOff = accentOff;
    this.brush.setAntiAlias(true);
    this.artBrush.setAntiAlias(true);
    this.tileBrush.setAntiAlias(true);
    this.tileBrush.setColor(Ink.TILE);
    this.lineBrush.setAntiAlias(true);
    this.lineBrush.setColor(Ink.WHITE);
    this.lineBrush.setAlpha(alpha255(Tok.boxLineAlpha));
  }

  /** `s`: the scale the geometry was built from. */
  get s(): Scale {
    return this.geo.s;
  }

  /** `nameWord()`: the artist's name, cached against the string. */
  nameWord(): Word {
    const n: string = this.m.name === null ? '' : this.m.name;
    const have = this.name_;
    if (have !== null && this.nameText === n) {
      return have;
    }
    const made: Word = this.nameOf(n);
    this.nameText = n;
    this.name_ = made;
    return made;
  }

  /** `albumInk(r, lit)`: the measured album row, cached by row and accent. */
  albumInk(r: Row, lit: boolean): AlbumInk {
    const map: Map<Row, AlbumInk> = lit ? this.albumsLit : this.albums;
    const have = map.get(r);
    if (have !== undefined) {
      return have;
    }
    const k: AlbumInk = this.albumOf(r, lit);
    map.set(r, k);
    return k;
  }

  /** `songInk(r)`: the measured song row, cached by RowModel identity. */
  songInk(r: RowModel): RowInk {
    const have = this.songs.get(r);
    if (have !== undefined) {
      return have;
    }
    const k: RowInk = this.songOf(r);
    this.songs.set(r, k);
    return k;
  }

  /** `keep(rows, models)`: drop every ink that is no longer drawn. */
  keep(rows: Set<Row>, models: Set<RowModel>): void {
    const dropA: Row[] = [];
    this.albums.forEach((_v: AlbumInk, k: Row): void => {
      if (!rows.has(k)) {
        dropA.push(k);
      }
    });
    for (let i = 0; i < dropA.length; i++) {
      this.albums.delete(dropA[i]);
    }
    const dropB: Row[] = [];
    this.albumsLit.forEach((_v: AlbumInk, k: Row): void => {
      if (!rows.has(k)) {
        dropB.push(k);
      }
    });
    for (let i = 0; i < dropB.length; i++) {
      this.albumsLit.delete(dropB[i]);
    }
    const dropS: RowModel[] = [];
    this.songs.forEach((_v: RowInk, k: RowModel): void => {
      if (!models.has(k)) {
        dropS.push(k);
      }
    });
    for (let i = 0; i < dropS.length; i++) {
      this.songs.delete(dropS[i]);
    }
  }

  /** `name`: the artist's name at its own pen. */
  name(canvas: drawing.Canvas): void {
    const w: Word = this.nameWord();
    clipped(canvas, this.geo.nameX, 0, canvas.getWidth(), canvas.getHeight(), (): void => {
      this.brush.setColor(Ink.WHITE);
      this.brush.setAlpha(alpha255(Roles.detailName.alpha));
      drawWord(canvas, this.brush, w, this.geo.nameX, this.geo.nameBase);
    });
  }

  /** `rings(looks)`: the three detail rings. */
  rings(canvas: drawing.Canvas, looks: RingLook[]): void {
    for (let i = 0; i < RINGS; i++) {
      detailRing(canvas, this.ringInks, RING_GLYPHS[i], this.geo.ringCx(i), this.geo.ringCy,
        this.geo.ring, looks[i], this.s);
    }
  }

  /** `label`: "in collection" under the rings. */
  labelAt(canvas: drawing.Canvas): void {
    this.brush.setColor(Ink.WHITE);
    this.brush.setAlpha(alpha255(detailLabel().alpha));
    drawWord(canvas, this.brush, this.label, this.geo.labelX, this.geo.labelBase);
  }

  /** `block(looks)`: the name, the rings and the label. */
  block(canvas: drawing.Canvas, looks: RingLook[]): void {
    this.name(canvas);
    this.rings(canvas, looks);
    this.labelAt(canvas);
  }

  /** `titleAt(i)`: album title line `i`'s baseline, in row-local px. */
  private titleAt(i: number): number {
    return px64(fx(Tok.detailTitleDrop) + fx(Tok.detailTitlePitch) * i, fx(this.s.stdPpu));
  }

  /** `yearAt(n)`: the year's baseline under `n` title lines, in row-local px. */
  private yearAt(n: number): number {
    return px64(fx(Tok.detailTitleDrop) + fx(Tok.detailTitlePitch) * (Math.max(1, n) - 1)
      + fx(Tok.detailSubPitch), fx(this.s.stdPpu));
  }

  /**
   * `albumRow(r, look)` — ArtistPaint.kt:150-224: the cover (or its box), the
   * row's play ring, then the title lines and the year.
   */
  albumRow(canvas: drawing.Canvas, r: number, look: ArtistLook, rowTopPx: number): void {
    const a = this.m.panes[ARTIST_ALBUMS].row(r);
    if (a === null) {
      return;
    }
    const lit: boolean = this.m.litAlbum(a.id);
    const k: AlbumInk = this.albumInk(a, lit);
    const side: number = this.geo.side;
    const t: Edges = new Edges(this.geo.artX, rowTopPx, this.geo.artX + side, rowTopPx + side);
    const hidden: boolean = a.id === this.m.hiddenAlbum;
    const key: string | null = a.art === null ? null : ArtKey.cover(a.art.toString(), side);
    const read: ArtImage | null | undefined = key === null ? null : this.m.art.get(key);
    const img: ArtImage | null = read === undefined ? null : read;
    const boxed: boolean = this.m.boxedRef(a.art, side) === true;
    if (!hidden) {
      const cover = img === null ? null : img.pixelMap();
      if (cover !== null && img !== null && img.width === side) {
        canvas.attachBrush(this.artBrush);
        canvas.drawImage(cover, t.x0, t.y0);
        canvas.detachBrush();
      } else if (img === null && boxed) {
        // `boxTile` (Tiles.kt:70-79): the inset ring and the name, no tile fill.
        const bars: Edges[] = Tiles.line(t, this.s.stdPpu);
        for (let b = 0; b < bars.length; b++) {
          canvas.attachBrush(this.lineBrush);
          canvas.drawRect({
            left: bars[b].x0, top: bars[b].y0, right: bars[b].x1, bottom: bars[b].y1,
          });
          canvas.detachBrush();
        }
        const box = k.box;
        if (box !== null && box.lines.length > 0) {
          const inner: Edges = Tiles.inner(t, this.s.stdPpu);
          clipped(canvas, inner.x0, inner.y0, inner.x1, inner.y1, (): void => {
            this.brush.setColor(Ink.WHITE);
            this.brush.setAlpha(alpha255(Roles.boxCaptionLib.alpha));
            for (let i = 0; i < box.lines.length; i++) {
              const bw: Word = box.lines[i];
              drawWord(canvas, this.brush, bw, box.x(bw),
                Tiles.base64(t, i, box.lines.length, box.pitch, box.ppu));
            }
          });
        }
      } else {
        canvas.attachBrush(this.tileBrush);
        canvas.drawRect({ left: t.x0, top: t.y0, right: t.x1, bottom: t.y1 });
        canvas.detachBrush();
      }
    }
    if (!hidden || this.m.hiddenRing) {
      const d: number = this.geo.rowRing;
      const cx: number = this.geo.artX + side - this.geo.rowInset - Math.trunc(d / RING_HALF);
      const cy: number = rowTopPx + this.geo.rowInset + Math.trunc(d / RING_HALF);
      const stroke: number = px(look.focused ? Tok.ringStrokeFocused : Tok.ringStrokeIdle,
        this.s.stdPpu);
      const ra: number = look.focused ? Tok.alpha_full : Tok.alpha_mid;
      ringPress(canvas, this.ringInks, d, stroke, cx, cy, look.ringLit);
      drawRing(canvas, this.ringInks.pen, cx, cy, d, stroke, ra);
      drawGlyph(canvas, this.ringInks.brush, this.ringInks.pen, Glyphs.play, cx, cy,
        Math.trunc(d / RING_HALF), ra);
    }
    const clipBottom: number = px(Tok.detailRow, this.s.stdPpu);
    const al: number = this.m.onRings ? Tok.alpha_high : look.alpha;
    clipped(canvas, this.geo.textX, rowTopPx, this.geo.right, rowTopPx + clipBottom, (): void => {
      for (let i = 0; i < k.title.length; i++) {
        this.brush.setColor(lit ? this.accent : Ink.WHITE);
        this.brush.setAlpha(alpha255(lit ? 1 : al));
        drawWord(canvas, this.brush, k.title[i], this.geo.textX, rowTopPx + this.titleAt(i));
      }
      if (a.year !== null && a.year > 0) {
        this.brush.setColor(Ink.WHITE);
        this.brush.setAlpha(alpha255(Roles.detailSub.alpha));
        drawWord(canvas, this.brush, k.year, this.geo.textX,
          rowTopPx + this.yearAt(k.title.length));
      }
    });
  }

  /** `songRow(look, k, focusShown)`: one song row, through `listRow`. */
  songRow(canvas: drawing.Canvas, look: ArtistLook, k: RowInk | null, rowTopPx: number,
    focusShown: boolean): void {
    if (k === null) {
      return;
    }
    const pn = this.m.panes[ARTIST_SONGS];
    const glow: RowGlow | null = look.glow === null ? null
      : new RowGlow(look.back ? pn.glow.back : pn.glow.glow, look.glow);
    listRow(canvas, k, this.s, rowTopPx, false, null, focusShown, 1, look.alpha, this.accent,
      glow, this.accentOff);
  }

  /** `row(p, r, look, focusShown)`: the row the pane `p` holds at index `r`. */
  row(canvas: drawing.Canvas, p: number, r: number, look: ArtistLook, rowTopPx: number,
    focusShown: boolean): void {
    if (p === ARTIST_ALBUMS) {
      this.albumRow(canvas, r, look, rowTopPx);
      return;
    }
    const model = this.m.songModel(r);
    this.songRow(canvas, look, model === null ? null : this.songInk(model), rowTopPx, focusShown);
  }

  /**
   * `albumGlowsAt` (ArtistPaint.kt:279-300): the albums pane's press glow. It
   * exists only while the pane's press is lit, and walks the same rows the row
   * layer just drew, reading the same art/box decisions.
   */
  albumGlowsAt(off: number, now: number, hideFocus: boolean): ArtistLights | null {
    const pn = this.m.panes[ARTIST_ALBUMS];
    if (pn.count === 0 || !pn.press.glowing(now)) {
      return null;
    }
    const t = pn.track;
    const side = this.geo.side;
    const l = new ArtistLights();
    const last = Math.min(pn.count - 1, t.rowAt(off + this.geo.view - 1));
    for (let r = t.rowAt(off); r <= last; r++) {
      const a = pn.row(r);
      if (a === null || a.id === this.m.hiddenAlbum) {
        continue;
      }
      const y = this.geo.boxTop + t.topOf(r) - off;
      const tile = new Edges(this.geo.artX, y, this.geo.artX + side, y + side);
      const key = a.art === null ? null : ArtKey.cover(a.art.toString(), side);
      const img: ArtImage | null | undefined = key === null ? null : this.m.art.get(key);
      if (img !== null && img !== undefined) {
        l.holes.push(tile);
      }
      const look = this.m.look(ARTIST_ALBUMS, r, now, hideFocus);
      if (look.ring > 0 && look.lit > 0) {
        l.glows.push(tileGlowOf(tile, this.m.boxedRef(a.art, side) === true, look.lit, this.geo.s));
        l.tops.push(this.geo.clipTop);
      }
    }
    return l.glows.length === 0 ? null : l;
  }

  /** `restGlows(now, hideFocus)`: the same layer at the pane's resting scroll. */
  restGlows(now: number, hideFocus: boolean): ArtistLights | null {
    return this.albumGlowsAt(this.m.panes[ARTIST_ALBUMS].track.q, now, hideFocus);
  }

  /** `tileLights(l, bottom, s)` (HubPaint.kt:445-463): the glow over the tiles. */
  private drawLights(canvas: drawing.Canvas, l: ArtistLights): void {
    const bottom = this.geo.bottom;
    const w = canvas.getWidth();
    for (let i = 0; i < l.glows.length; i++) {
      const g = l.glows[i];
      clipped(canvas, 0, l.tops[i], w, bottom, (): void => {
        paintTileGlow(canvas, g, l.holes, this.geo.s);
      });
    }
  }

  /**
   * `content(p, now, hideFocus, covered)` — ArtistPaint.kt:263-277: every row the
   * band shows, clipped to the rows' box.
   */
  content(canvas: drawing.Canvas, p: number, now: number, hideFocus: boolean,
    covered: boolean): void {
    const pn = this.m.panes[p];
    if (pn.count === 0) {
      return;
    }
    const t = pn.track;
    const first: number = t.rowAt(t.q);
    const last: number = Math.min(pn.count - 1, t.rowAt(t.q + this.geo.view - 1));
    const shown: boolean = !this.m.onRings && !hideFocus;
    clipped(canvas, 0, this.geo.clipTop, canvas.getWidth(), this.geo.bottom, (): void => {
      for (let r = first; r <= last; r++) {
        this.row(canvas, p, r, this.m.look(p, r, now, hideFocus),
          this.geo.rowTop(t, r) - this.m.over, shown && !covered);
      }
    });
    if (p === ARTIST_ALBUMS) {
      const l = this.albumGlowsAt(t.q, now, hideFocus);
      if (l !== null) {
        this.drawLights(canvas, l);
      }
    }
  }
}

/** `artistDraw` — ArtistPaint.kt:302-343: the draw half, built from the scale. */
export function artistDraw(m: ArtistModel, s: Scale, accent: number,
  accentOff: boolean): ArtistDraw {
  const geo = new ArtistGeo(s);
  const sp: number = s.stdPpu;
  const hanMin: number = s.board.fontHanMinPx;
  const nameFace: TextFace = faceOf(Roles.detailName, s, s.ppu);
  const lr: Role = detailLabel();
  const lrFace: TextFace = faceOf(lr, s, sp);
  const title: Role = Roles.detailTitle;
  const ts: TextFace = faceOf(title, s, sp);
  // `Accent.bold(ts, accentOff)`: the same face, bold only while accents are off.
  const us: TextFace = faceOf(new Role(title.size, Accent.boldWeight(title.weight, accentOff),
    title.cased, title.alpha, title.tracking), s, sp);
  const tw = textWidth(title.cased, ts, ts, null, hanMin, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const sub: Role = Roles.detailSub;
  const ss: TextFace = faceOf(sub, s, sp);
  const box: Role = Roles.boxCaptionLib;
  const bs: TextFace = faceOf(box, s, sp);
  const width64: number = pen64Px(geo.right - geo.textX);
  const album = (r: Row, lit: boolean): AlbumInk => {
    const t: string = r.title;
    const rows: number[][] = wrapRanges(t, width64, Math.trunc(Tok.detailTitleLines),
      (b: number, e: number): number => e > b ? pen64Px(tw(t.substring(b, e))) : 0,
      (p: number, e: number): number => nextCluster(t, p, e));
    const words: Word[] = [];
    for (let i = 0; i < rows.length; i++) {
      const face: TextFace = lit ? us : ts;
      words.push(wordMeasure(t.substring(rows[i][0], rows[i][1]), title.cased, face, face, null,
        hanMin, DIRECTION_DEFAULT_LEFT_TO_RIGHT));
    }
    const year: Word = wordMeasure((r.year === null ? 0 : r.year).toString(), sub.cased, ss, ss,
      null, hanMin, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    const ink: BoxInk = boxInk(t, box, bs, bs,
      new Edges(geo.artX, 0, geo.artX + geo.side, geo.side), Math.trunc(Tok.boxLines), sp, null,
      hanMin);
    return new AlbumInk(words, year, ink);
  };
  return new ArtistDraw(m, geo,
    (n: string): Word => wordMeasure(n, Roles.detailName.cased, nameFace, nameFace, null, hanMin,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT),
    wordMeasure(IN_COLLECTION, lr.cased, lrFace, lrFace, null, hanMin,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT),
    album,
    (r: RowModel): RowInk => rowInk(r, s, accentOff),
    accent, accentOff);
}

/** `ArtistPaint` — ArtistPaint.kt:345-410: what the page draws for the stack. */
export class ArtistPaint extends PagePaint {
  private readonly d: ArtistDraw;
  private readonly chrome_: Chrome;
  private readonly m: ArtistModel;
  private readonly geo: ArtistGeo;
  private readonly p: number;
  private readonly brush: drawing.Brush = new drawing.Brush();

  constructor(d: ArtistDraw, chrome: Chrome) {
    super();
    this.d = d;
    this.chrome_ = chrome;
    this.m = d.m;
    this.geo = d.geo;
    this.p = this.m.pivot;
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_.header;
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
    return this.geo.clipTop;
  }

  bottom(): number {
    return this.geo.bottom;
  }

  count(): number {
    return this.m.panes[this.p].count;
  }

  scroll(): number {
    return this.m.panes[this.p].track.q;
  }

  over(): number {
    return this.m.over;
  }

  rowY(i: number): number {
    return this.geo.boxTop + this.m.panes[this.p].track.topOf(i);
  }

  /** `ground`: the artist page paints no ground of its own. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    void canvas;
    void leave;
    void arrive;
  }

  /** `row(i, y, now)`: one row, through the model's press/glow state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    this.d.row(canvas, this.p, i, this.m.look(this.p, i, now, false), y, true);
  }

  /**
   * `rest`: the block, then every row the band shows.
   *
   * ArtistLayer.kt:346-349 puts the static list at `alpha = 0` while `switching`
   * and rides it by `m.dragX(frame, s.ppu)` otherwise, and :378-392 draws the
   * `artistSide` pane instead, translated by `motion.dx(frame, s.ppu)` and faded
   * by `motion.alpha(frame)`. The original's `shownAt` is `at + motion_pivotOut`
   * for the incoming side and `at` for the outgoing one, and that clock is what
   * `m.look` reads the focus cross-fade from.
   */
  rest(canvas: drawing.Canvas, now: number): void {
    const m = this.m;
    const looks: RingLook[] = [];
    for (let i = 0; i < RINGS; i++) {
      looks.push(m.ringLook(i, now, false));
    }
    this.d.block(canvas, looks);
    if (m.switchAt === null || !m.switching(now)) {
      const drag: number = m.dragX(now, this.geo.s.ppu);
      if (drag === 0) {
        this.d.content(canvas, this.p, now, false, false);
      } else {
        shifted(canvas, drag, 0, (): void => {
          this.d.content(canvas, this.p, now, false, false);
        });
      }
      return;
    }
    const side: number = artistSide(m, now);
    const at: number = m.switchAt === null ? now : m.switchAt;
    const shownAt: number = side === m.pivot ? at + Tok.motion_pivotOut : at;
    layered(canvas, m.motion.alpha(now), (): void => {
      shifted(canvas, m.motion.dx(now, this.geo.s.ppu), 0, (): void => {
        this.d.content(canvas, side, shownAt, false, false);
      });
    });
  }

  /** `pivotRow()`: the band the pivot strip owns. */
  pivotRow(): Edges | null {
    return new Edges(0, this.geo.pivotTop, this.geo.s.widthPx, this.geo.contentTop);
  }

  /** `lineBand()`: the band the header line owns. */
  lineBand(): Edges | null {
    return new Edges(0, this.geo.pivotTop, this.geo.s.widthPx, this.geo.nameBase
      + Math.max(1, Metrics.descent(rolePx(Roles.detailName, this.geo.s, this.geo.s.ppu))));
  }

  /** `pivotRowInk()`: the artist's name, drawn into the pivot row's band. */
  pivotRowInk(canvas: drawing.Canvas): void {
    this.d.name(canvas);
  }

  /** `tileRect(album)`: an album's cover square, for a tile morph. */
  tileRect(album: number): Edges | null {
    return this.m.rectOf(album, this.geo);
  }

  /** `tile(album, side, cx, cy, alpha)`: the cover a tile morph flies. */
  tile(canvas: drawing.Canvas, album: number, side: number, cx: number, cy: number,
    alpha: number): void {
    const w = this.m.panes[ARTIST_ALBUMS].paging.window();
    let img: ArtImage | null = null;
    if (w !== null) {
      for (let i = 0; i < w.rows.length; i++) {
        if (w.rows[i].id !== album) {
          continue;
        }
        const ref = w.rows[i].art;
        if (ref !== null) {
          const read = this.m.art.get(ArtKey.cover(ref.toString(), this.geo.side));
          img = read === undefined ? null : read;
        }
        break;
      }
    }
    albumTile(canvas, img, side, cx, cy, alpha);
  }

  /** `hide(h)`: the transition is morphing this cover, so do not draw it. */
  hide(h: TileHide | null): void {
    this.m.hiddenAlbum = h === null ? -1 : h.album;
    this.m.hiddenRing = h !== null && h.ring;
  }

  /**
   * `wordSide(pivot)` — ArtistPaint.kt:415-416.
   *
   * `pivot` answers the strip's active label at its current pen; otherwise the
   * page's own header does. The original reads `d.sides` / `d.headerSide`,
   * which `artistDraw` builds (ArtistPaint.kt:365-367); the port's draw half
   * carries neither, so the active one is measured here.
   */
  wordSide(pivot: boolean): WordSide | null {
    const c = this.chrome_;
    const s = this.geo.s;
    const a = c.active;
    let out: WordSide | null = null;
    if (pivot) {
      const names: string[] = pivotsOf(this.m.page);
      if (a >= 0 && a < names.length) {
        const base: number = px(s.board.page_pivotBaseline, s.ppu);
        const it: WordSide = morphSide(s, names[a], Roles.pivotActive, false,
          Roles.pivotActive.alpha, c.pivotX(a), base, a);
        out = new WordSide(it.text, it.s, it.look, c.pivotX(a), it.y, it.pivot, it.header,
          it.word);
      }
    } else {
      out = morphSide(s, c.header.text, artistHeader(), true, c.headerAlpha, c.headerRestX(),
        px(Tok.page_headerBaseline, s.stdPpu), -1);
    }
    if (wordSideProbe < WORD_SIDE_PROBE_FRAMES) {
      wordSideProbe = wordSideProbe + 1;
      hilog.info(0x0F0E, 'FuneShell', 'artist wordSide: pivot=%{public}s active=%{public}d '
        + 'text=%{public}s x=%{public}s y=%{public}s s=%{public}s header=%{public}s',
        String(pivot), a, out === null ? 'null' : out.text,
        out === null ? 'null' : out.x.toFixed(1), out === null ? 'null' : out.y.toFixed(1),
        out === null ? 'null' : out.s.toFixed(3), out === null ? 'null' : String(out.header));
    }
    return out;
  }

  thumbFade(at: number): number {
    return this.m.fade.at(at);
  }

  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.geo.thumb(this.m.panes[this.p].track);
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
