// Ported 1:1 from kit/screens/.../music/albcol/AlbumColModel.kt and
// AlbumColPaint.kt (GPL-3.0-or-later).
//
// The album-column page: one letter's albums, each a cover with a play ring and
// its title / artist / first track names, with the letter headers of the whole
// album list still interleaved (the map is `hubMap(sections)` at one column, so
// the page can scroll past the letters above and below the one it was opened
// on). `AlbumColModel` owns the state, `AlbumColDraw` the measured half,
// `AlbumColPaint` what the page draws for the stack.
//
// Fidelity notes.
//   * `suspend fun` is an ordinary call — the library answers synchronously, and
//     the host reads once per frame with the same AHEAD_ROWS margin the layer
//     asks for.
//   * `keptExact(u, s)` (Scale.kt:259-264) is ported whole, including its ceiling
//     division: `keptU` rounds to nearest, this one rounds up, and the album
//     column's `top64` / `pitch64` are the only callers.
//   * `RowSpec.of64(pitch64, s, view, top64)` becomes the ported `RowSpec`
//     constructor with the same fields in the same order (`px64(pitch64, ppu64) + 1`
//     is the `pitch` it computes).
//   * `RowTrack.resize` / `count` are `resizeSpec` / `countTo` — the port's
//     `RowTrack` already carries those names.
//   * `lists` / `lists.firstOrNull()` are the host's: the port's `ListTouch` owns
//     no track, so `place` writes `track.toRow(at)` itself (the same substitution
//     `hubJumpScroll` documents) and `overOf()` reads the touch's overscroll.
//   * `jumpGrid` is the page's own alphabet grid (AlbumColModel.kt:125); the host
//     opens it over this page when a letter row is tapped. The layer's `edgeScrub`
//     band (AlbumColLayer.kt:285) is not ported: it needs `kit/scrub`, which this
//     port does not have.
//   * `target(r)` / the long-press sheet verbs are not ported: the host consumes
//     long presses, so no sheet is asked for here.
//   * `state()` / `restoreState(v)` / `restoreAt(now)` (saved scroll,
//     AlbumColModel.kt:354-371) are not ported: the original's only consumer is
//     the app layer's `StackSaver` (StackSaver.kt:59 / :73), and this port has no
//     page-state save/restore path at all — `PageModels.restore` has no caller, so
//     the three would be dead code here.
//   * `glowsAt` / `restGlows` / `tileLights` (the press glow layer) are not ported
//     for the same reason as on the artist page: `RowsPaint`'s `pressGlow` is
//     private and takes the home glow texts.
//   * `headerSide` / `wordSide` are not ported: the port has no `morphSide`.
//   * `DrawScope` receivers become an explicit `canvas`, and `rec` / `name` (the
//     transition recorder) are dropped, as everywhere else in this port.
//     `shifted(rec, 0, y) { row(...) }` becomes `row(canvas, y, ...)`, so every
//     row-local coordinate is offset by the row's absolute top.
//   * `artTile(t, img, box, role, 0, s)` (Tiles.kt:81-88) is drawn the way the
//     artist page draws it: the cover when its decoded side equals the rect's
//     side, the caption box when the cover is known to be missing, the tile
//     colour otherwise.
//   * `inks` is keyed by a `ColEntry` in Kotlin (a data class, so value equality
//     after `copy(art = null, boxed = false, hidden = false)`); the port builds
//     the same key as a string, because ArkTS objects have no value equality.
//   * `Metrics.descent(rolePx(...))` is only read when `board.albcolTrackTail`
//     is not zero, exactly as the original.

import { drawing } from '@kit.ArkGraphics2D';
import { ArtRef, Kind, Listing, Row } from '../../../api/Library';
import type { LibraryView } from '../../../api/Library';
import { Accent } from '../../../Accent';
import { ArtImage, ArtKey } from '../../../art/Art';
import { alpha255 } from '../../../Alpha';
import { Chrome } from '../../../Chrome';
import { Edges } from '../../../Edges';
import { FocusTrack, focusAfterScrollTrack } from '../../../Focus';
import { JumpGrid } from '../../../JumpGrid';
import {
  Metrics, Role, Roles, Scale, fx, fxMul, fxInt, px, px64, rolePx, roleFont,
} from '../../../Fonts';
import { pen64Px } from '../../../Layout';
import { PressSlots } from '../../../PressSlots';
import { Rows } from '../../../Rows';
import { TextFace, Word, word, textWidth } from '../../../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../../../text/Bidi';
import { drawWord } from '../../../text/Draw';
import { BoxInk, Tiles, boxInk } from '../../../Tiles';
import { ThumbRect, trackThumbOf } from '../../../Thumb';
import { wrapRanges, nextCluster } from '../../../Wrap';
import { drawThumb } from '../../../np/LyricsDraw';
import { Ink, Inks, ringPress } from '../../../np/NpDraw';
import { drawGlyph, drawRing } from '../../../GlyphDraw';
import { RowSpec, RowTrack, ThumbFade } from '../../../np/ThumbFade';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, TileHide, WordSide, clipped } from '../../../stack/MoveTypes';
import type { ListTouch } from '../../../touch/Arbiter';
import { Glyphs } from '../../../../gen/Glyphs';
import { Tok } from '../../../../gen/Tok';
import { Section } from '../../../Section';
import { ALBUMS, MusicPage, PageModel } from '../MusicPage';
import { Paging } from '../Paging';
import { HubMap, NO_CELL, hubMap, letterOf } from '../hub/HubMap';
import { albumTile } from '../album/Album';
import { morphSide } from '../hub/HubPagePaint';
import { RING_HALF } from '../artist/Rings';

/** `RING_SLOT`: the play glyph is the ring's diameter over this. */
const RING_SLOT = 2;

/** `FX_BITS`: the fixed-point shift `keptExact` multiplies by. */
const FX = 65536;

function f(v: number): number {
  return Math.fround(v);
}

/** `faceOf(role, s, ppu)` — the same TextFace construction Chrome.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  return new TextFace(file, size, f(f(role.tracking) * f(ppu)) / size);
}

/** `keptExact(u, s)` — Scale.kt:259-264: a design unit re-based, rounding up. */
function keptExact(u: number, s: Scale): number {
  const v = fx(u);
  const ppu = fx(s.ppu);
  const std = fx(s.stdPpu);
  if (ppu === std) {
    return v;
  }
  return Math.trunc(((fxMul(v, std) * FX) + ppu - 1) / ppu);
}

/** `AlbumColGeo` — AlbumColModel.kt:57-118: where the column's rows sit. */
export class AlbumColGeo {
  readonly s: Scale;
  private readonly sp: number;
  readonly ppu64: number;
  private readonly std64: number;
  readonly top64: number;
  readonly pitch64: number;
  readonly boxTop: number;
  readonly clipTop: number;
  readonly bottom: number;
  readonly view: number;
  readonly side: number;
  readonly ring: number;
  readonly ringX: number;
  readonly ringDrop: number;
  private readonly ringR: number;
  readonly textX: number;
  readonly right: number;
  readonly titleBase: number;
  readonly titleLines: number;
  readonly trackDrop: number;
  readonly trackPitch: number;
  readonly tail: number;
  readonly tile: number;

  constructor(s: Scale) {
    this.s = s;
    const sp: number = s.stdPpu;
    this.sp = sp;
    this.ppu64 = fx(s.ppu);
    this.std64 = fx(s.stdPpu);
    this.top64 = keptExact(Tok.albcolTop, s);
    this.pitch64 = keptExact(Tok.albcolPitch, s);
    this.boxTop = px64(this.top64, this.ppu64);
    this.clipTop = px(Tok.albcolTop, sp);
    this.bottom = px(s.stdContentBottom, sp);
    this.view = this.bottom - this.boxTop;
    this.side = px(Tok.tileL, sp);
    this.ring = px(Tok.albcolRing, sp);
    this.ringX = this.side - px(Tok.albcolRingInset, sp);
    this.ringDrop = px(Tok.albcolRingDrop, sp);
    this.ringR = Math.trunc(this.ring / RING_HALF)
      + px((Tok.rowPlayRing - Tok.rowRing) / RING_HALF, sp);
    this.textX = this.side + px(Tok.albcolTextGap, sp);
    this.right = s.widthPx - px(Tok.edge, sp);
    this.titleBase = px64(fx(Tok.albcolTitleTop)
      + fxMul(fx(Tok.capHeight), fx(Tok.type_albcolTitle_size)), this.std64);
    this.titleLines = Math.trunc(Tok.albcolTitleLines);
    this.trackDrop = px(s.board.albcolTrackDrop, sp);
    this.trackPitch = px(s.board.albcolTrackPitch, sp);
    this.tail = s.board.albcolTrackTail !== 0
      ? Metrics.descent(rolePx(Roles.sectionLabel, s, sp)) : 0;
    this.tile = px(Tok.albcolLetter, sp);
  }

  /** `spec()`: the rows' track spec — one column, the column's own top. */
  spec(): RowSpec {
    return new RowSpec(px64(this.pitch64, this.ppu64) + 1, this.view, 0, this.pitch64,
      this.ppu64, false, this.top64);
  }

  /** `titleAt(i)`: title line `i`'s baseline, in row-local px. */
  titleAt(i: number): number {
    return this.titleBase + px64(fx(Tok.albcolTitlePitch) * i, this.std64);
  }

  /** `artistAt(lines)`: the artist's baseline under `lines` title lines. */
  artistAt(lines: number): number {
    return this.titleBase + px64(fx(Tok.albcolTitlePitch) * (Math.max(1, lines) - 1)
      + fx(Tok.albcolArtistPitch), this.std64);
  }

  /** `tracksFit(lines)`: how many track names fit under the artist's line. */
  tracksFit(lines: number): number {
    let y: number = this.artistAt(lines) + this.trackDrop;
    let n: number = 0;
    while (y + this.tail <= this.side) {
      n++;
      y += this.trackPitch;
    }
    return n;
  }

  /** `letterTile()`: the letter header's square, in row-local px. */
  letterTile(): Edges {
    return new Edges(this.side - this.tile, this.side - this.tile, this.side, this.side);
  }

  /** `rowTop(t, r)`: row `r`'s top, in px. */
  rowTop(t: RowTrack, r: number): number {
    return this.boxTop + t.topOf(r) - t.q;
  }

  /** `ringAt(x, y)`: is the press on the row's play ring? Row-local `y`. */
  ringAt(x: number, y: number): boolean {
    const dx: number = x - this.ringX;
    const dy: number = y - this.ringDrop;
    return dx * dx + dy * dy <= this.ringR * this.ringR;
  }

  /** `thumb(t)`: the scrollbar, or null while the list is shorter than its band. */
  thumb(t: RowTrack): ThumbRect | null {
    return trackThumbOf(this.s, this.boxTop, this.bottom, t);
  }
}

/** `ColLook` — AlbumColModel.kt:120: what one row needs from the model. */
export class ColLook {
  readonly focused: boolean;
  readonly lit: number;
  readonly ring: number;
  readonly ringLit: number;

  constructor(focused: boolean, lit: number, ring: number, ringLit: number = 0) {
    this.focused = focused;
    this.lit = lit;
    this.ring = ring;
    this.ringLit = ringLit;
  }
}

/** `ColEntry` — AlbumColModel.kt:122: one row's data, as the draw half reads it. */
export class ColEntry {
  readonly letter: number;
  readonly row: Row | null;
  readonly tracks: string[];
  readonly accent: boolean;
  readonly art: ArtImage | null;
  readonly boxed: boolean;
  readonly hidden: boolean;

  constructor(letter: number, row: Row | null, tracks: string[], accent: boolean,
    art: ArtImage | null, boxed: boolean, hidden: boolean) {
    this.letter = letter;
    this.row = row;
    this.tracks = tracks;
    this.accent = accent;
    this.art = art;
    this.boxed = boxed;
    this.hidden = hidden;
  }
}

/** `AlbumColModel` — AlbumColModel.kt:124-372. */
export class AlbumColModel extends PageModel {
  /** `letter`: the section this column was opened on. */
  readonly letter: number;
  /** 列表超滚位移（px），来自 colTouch.over。 */
  over: number = 0;
  private sections_: number[] = [];
  private map_: HubMap | null = null;
  private paging_: Paging = new Paging(Listing.albums());
  private gen_: number = -1;
  /** `loads`: how many times the listing was read. */
  loads: number = 0;
  /** `track`: the list's scroll offset. */
  readonly track: RowTrack = new RowTrack(1, 0);
  /** `ppu`: the scale the track was last laid out at. */
  ppu: number = 0;
  /** `counted`: the map the track's count was installed from. */
  counted: HubMap | null = null;
  readonly focus: FocusTrack = new FocusTrack();
  readonly press: PressSlots = new PressSlots();
  /** `jumpGrid`: the page's own alphabet grid, opened by its letter rows. */
  readonly jumpGrid: JumpGrid = new JumpGrid();
  /** `ringRow`: the row whose play ring the press is on, or -1. */
  ringRow: number = -1;
  readonly fade: ThumbFade = new ThumbFade();
  readonly art: Map<string, ArtImage | null> = new Map<string, ArtImage | null>();
  readonly tracks: Map<number, string[]> = new Map<number, string[]>();
  /** `playing`: the album that is on air, or -1. */
  playing: number = -1;
  /** `hidden`: the album a transition is morphing, or -1. */
  hidden: number = -1;
  private opened_: boolean = false;
  geo: AlbumColGeo | null = null;
  private aim_: number = -1;
  private aims_: number = 0;
  /** `wakes`: bumped by `poke()`, which is how the model asks for a frame. */
  wakes: number = 0;
  private listTouches: ListTouch[] = [];

  constructor(entry: number, letter: number) {
    super(entry, MusicPage.albumCol(letter));
    this.letter = letter;
    this.focus.attach();
  }

  /** `map`: the grid index the rows are read through. */
  get map(): HubMap | null {
    return this.map_;
  }

  /** `gen`: the library generation the map was built from. */
  get gen(): number {
    return this.gen_;
  }

  /** `opened`: has the page placed itself yet? */
  get opened(): boolean {
    return this.opened_;
  }

  /** `aim`: the offset the list is being aimed at. */
  get aim(): number {
    return this.aim_;
  }

  /** `aims`: how many aims were asked for. */
  get aims(): number {
    return this.aims_;
  }

  /** `resetPresses()`: drop every press without animating. */
  resetPresses(): void {
    this.press.reset();
    this.poke();
  }

  /** `poke()`: something changed, so the host should redraw. */
  poke(): void {
    this.wakes++;
  }

  /** `count`: how many rows the column shows. */
  get count(): number {
    return this.map_ === null ? 0 : this.map_.count;
  }

  /** `index(r)`: the listing index at row `r`, or -1 for a header. */
  index(r: number): number {
    return this.map_ === null ? -1 : this.map_.indexAt(r);
  }

  /** `row(r)`: the album at row `r`, if the window holds it. */
  row(r: number): Row | null {
    const i: number = this.index(r);
    if (i < 0) {
      return null;
    }
    const w = this.paging_.window();
    return w === null ? null : w.row(i);
  }

  /** `letterAt(r)`: the section row `r` heads, or -1 for an album row. */
  letterAt(r: number): number {
    return letterOf(this.map_ === null ? NO_CELL : this.map_.at(r));
  }

  /** `ready`: is there anything to draw yet? */
  ready(): boolean {
    const m = this.map_;
    if (m === null) {
      return false;
    }
    for (let r = this.track.first; r < m.count; r++) {
      if (this.letterAt(r) >= 0) {
        continue;
      }
      return this.row(r) !== null;
    }
    return true;
  }

  /** `geometry(g)`: adopt the page geometry. */
  geometry(g: AlbumColGeo): void {
    this.geo = g;
    this.track.resizeSpec(g.spec());
  }

  /** `load(v)`: read the album sections and build the map. */
  load(v: LibraryView): void {
    const s: Uint8Array = v.sections(Listing.albums());
    const arr: number[] = [];
    for (let i = 0; i < s.length; i++) {
      arr.push(s[i]);
    }
    this.sections_ = arr;
    this.map_ = hubMap(arr);
    this.gen_ = v.generation();
    this.loads++;
  }

  /** `place(r, now)`: put row `r` at the top, with focus on it. */
  place(r: number, now: number): void {
    const n: number = this.count;
    if (n === 0) {
      return;
    }
    const at: number = Math.min(Math.max(r, 0), n - 1);
    this.focus.set(at, n, now, false);
    this.track.countTo(n, this.track.first);
    // `lists.firstOrNull()?.toRow(at) ?: track.toRow(at)`: the port's touch owns
    // no track, so both branches are the track's own `toRow`.
    this.track.toRow(at);
    this.counted = this.map_;
  }

  /** `jump(section, now)`: place the column on a section's row. */
  jump(section: number, now: number): boolean {
    const r: number = this.map_ === null ? -1 : this.map_.rowOf(section);
    if (r < 0) {
      return false;
    }
    this.place(r, now);
    this.poke();
    return true;
  }

  /** `open(now)`: the first placement — this column's letter, else row 0. */
  open(now: number): boolean {
    if (this.opened_ || this.map_ === null) {
      return false;
    }
    this.opened_ = true;
    const n: number = this.count;
    if (n > 0) {
      this.focus.set(0, n, now, false);
    }
    if (!this.jump(this.letter, now) && n > 0) {
      this.place(0, now);
    }
    return true;
  }

  /** `show(v, firstRow, lastRow)`: read the window these rows need. */
  show(v: LibraryView, firstRow: number, lastRow: number): void {
    const m = this.map_;
    if (m === null) {
      return;
    }
    const r: number[] | null = m.indices(Math.max(0, firstRow), Math.min(m.count - 1, lastRow));
    if (r === null) {
      return;
    }
    this.paging_.show(v, r[0], r[1]);
  }

  /** `readTracks(v, firstRow, lastRow)`: the first track names each row shows. */
  readTracks(v: LibraryView, firstRow: number, lastRow: number): void {
    const g = this.geo;
    if (g === null) {
      return;
    }
    const most: number = g.tracksFit(1);
    if (most <= 0) {
      return;
    }
    for (let r = Math.max(0, firstRow); r <= Math.min(this.count - 1, lastRow); r++) {
      const a = this.row(r);
      if (a === null) {
        continue;
      }
      if (this.tracks.has(a.id)) {
        continue;
      }
      const rows: Row[] = v.page(Listing.albumTracks(a.id), 0, most).rows;
      const titles: string[] = [];
      for (let i = 0; i < rows.length; i++) {
        titles.push(rows[i].title);
      }
      this.tracks.set(a.id, titles);
    }
  }

  /**
   * `loadArt(v, cache, ref, px)` — the port's `readArt`: one cover into `art`,
   * unless it is already there. Answers true when the read was refused.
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

  /** `keepArt(first, last, side)`: drop every cover and track list off the band. */
  keepArt(first: number, last: number, side: number): void {
    const keys: Set<string> = new Set<string>();
    const ids: Set<number> = new Set<number>();
    for (let r = Math.max(0, first); r <= Math.min(this.count - 1, last); r++) {
      const a = this.row(r);
      if (a === null) {
        continue;
      }
      if (a.art !== null) {
        keys.add(ArtKey.cover(a.art.toString(), side));
      }
      ids.add(a.id);
    }
    const dropK: string[] = [];
    this.art.forEach((_v: ArtImage | null, k: string): void => {
      if (!keys.has(k)) {
        dropK.push(k);
      }
    });
    for (let i = 0; i < dropK.length; i++) {
      this.art.delete(dropK[i]);
    }
    const dropT: number[] = [];
    this.tracks.forEach((_v: string[], k: number): void => {
      if (!ids.has(k)) {
        dropT.push(k);
      }
    });
    for (let i = 0; i < dropT.length; i++) {
      this.tracks.delete(dropT[i]);
    }
  }

  /**
   * `entry(r)`: everything the draw half needs for row `r`.
   *
   * Renamed `entryAt`: `PageModel` already carries `entry` (the page's entry id),
   * and ArkTS will not let a subclass turn a property into a method.
   */
  entryAt(r: number): ColEntry {
    const l: number = this.letterAt(r);
    if (l >= 0) {
      return new ColEntry(l, null, [], false, null, false, false);
    }
    const a = this.row(r);
    if (a === null) {
      return new ColEntry(-1, null, [], false, null, false, false);
    }
    const side: number = this.geo === null ? 0 : this.geo.side;
    const key: string | null = a.art === null ? null : ArtKey.cover(a.art.toString(), side);
    const has: boolean = key !== null && this.art.has(key);
    let img: ArtImage | null = null;
    if (key !== null) {
      const read: ArtImage | null | undefined = this.art.get(key);
      img = read === undefined ? null : read;
    }
    const boxed: boolean = key === null || (has && img === null);
    const names: string[] | undefined = this.tracks.get(a.id);
    const tracks: string[] = names === undefined ? [] : names;
    return new ColEntry(-1, a, tracks, a.id === this.playing, img, boxed, a.id === this.hidden);
  }

  /** `look(r, now, focusShown)`: focus, the press level and the ring levels. */
  look(r: number, now: number, focusShown: boolean): ColLook {
    if (r === this.ringRow) {
      return new ColLook(focusShown && r === this.focus.row, 0, 0, this.press.look(r, now));
    }
    return new ColLook(focusShown && r === this.focus.row, this.press.lit(r, now),
      this.press.ring(r, now));
  }

  /** `rectOf(album)`: an album's cover square on screen, for a tile morph. */
  rectOf(album: number): Edges | null {
    const g = this.geo;
    if (g === null) {
      return null;
    }
    const n: number = this.count;
    if (n === 0) {
      return null;
    }
    const last: number = Math.min(n - 1, this.track.rowAt(this.track.q + g.view - 1));
    for (let r = this.track.first; r <= last; r++) {
      const a = this.row(r);
      if (a === null || a.id !== album) {
        continue;
      }
      const top: number = g.rowTop(this.track, r);
      return new Edges(0, top, g.side, top + g.side);
    }
    return null;
  }

  /** `cell(album)`: is this album's cover fully inside the column's band? */
  cell(album: number): boolean {
    const g = this.geo;
    if (g === null) {
      return false;
    }
    const e = this.rectOf(album);
    if (e === null) {
      return false;
    }
    return e.y0 >= g.clipTop && e.y1 <= g.bottom;
  }

  /** `migrate(v, now)`: the library moved; keep the row that was on top. */
  migrate(v: LibraryView, now: number): void {
    const first: number = this.track.first;
    const m0 = this.map_;
    const onLetter: boolean = m0 !== null && m0.indexAt(first) < 0;
    let topKey: number | null = null;
    if (!onLetter) {
      for (let it = first; it < this.count; it++) {
        const rw = this.row(it);
        if (rw !== null) {
          topKey = rw.id;
          break;
        }
      }
    }
    const topSection: number = m0 === null ? -1 : m0.sectionAt(first, 0, this.sections_);
    this.paging_ = new Paging(Listing.albums());
    this.tracks.clear();
    this.load(v);
    const m = this.map_;
    if (m === null) {
      return;
    }
    this.press.reset();
    if (m.count === 0) {
      return;
    }
    const at: number | null = topKey === null
      ? null : v.indexOf(Listing.albums(), Kind.Album, topKey);
    if (at !== null) {
      this.place(m.rowOfIndex(at), now);
      return;
    }
    if (topSection >= 0) {
      for (let d = 0; d < Section.count; d++) {
        const back: number = topSection - d;
        const ahead: number = topSection + d;
        if (m.has(back)) {
          this.place(m.rowOf(back), now);
          return;
        }
        if (m.has(ahead)) {
          this.place(m.rowOf(ahead), now);
          return;
        }
      }
    }
    this.place(0, now);
  }

  /** `animating(now)`: does anything need a frame? */
  animating(now: number): boolean {
    return this.focus.animating(now)
      || this.press.staleIn(this.track.drawFirst,
        this.track.rowAt(this.track.q + this.track.view - 1), 1, now)
      || this.fade.fading(now);
  }

  /** `wakeAt(now)`: the next moment a frame is needed, or null. */
  wakeAt(now: number): number | null {
    const a: number | null = this.press.due(now);
    const b: number = this.fade.wakeAt(now);
    let best: number | null = a;
    if (b >= 0) {
      best = best === null ? b : Math.min(best, b);
    }
    return best;
  }

  /** `tick(now, thumb, moving)`: advance the scrollbar's fade. */
  tick(now: number, thumb: boolean, moving: boolean): void {
    this.fade.track(thumb, moving, now);
  }

  /** `afterScroll(now)`: pull focus back into the band. */
  afterScroll(now: number): void {
    const n: number = this.count;
    if (n === 0) {
      return;
    }
    const r: number = focusAfterScrollTrack(this.focus.row, this.track);
    if (r !== this.focus.row) {
      this.focus.set(r, n, now, false);
    }
  }

  /** `avail()`: which sections the column's map holds. */
  avail(): boolean[] {
    const m = this.map_;
    if (m === null) {
      const none: boolean[] = [];
      for (let i = 0; i < Section.count; i++) {
        none.push(false);
      }
      return none;
    }
    return m.avail();
  }

  /** `aimTo(q)`: ease the list to this offset. */
  aimTo(q: number): void {
    this.aim_ = q;
    this.aims_++;
  }

  /** `setLists(lists)`: the host's list, which owns the finger. */
  setLists(lists: ListTouch[]): void {
    this.listTouches = lists;
  }

  /** `overOf()`: the list's overscroll offset in px. */
  overOf(): number {
    const t: ListTouch | null = this.listTouches.length > 0 ? this.listTouches[0] : null;
    return t === null ? 0 : t.over;
  }

  /** `drop()`: the page is gone; release whatever it held. */
  drop(): void {
    this.listTouches = [];
    this.art.clear();
    this.tracks.clear();
  }
}

/** `ColInk` — AlbumColPaint.kt:64: one row's measured words. */
export class ColInk {
  readonly title: Word[];
  readonly artist: Word;
  readonly tracks: Word[];
  readonly box: BoxInk | null;

  constructor(title: Word[], artist: Word, tracks: Word[], box: BoxInk | null) {
    this.title = title;
    this.artist = artist;
    this.tracks = tracks;
    this.box = box;
  }
}

/** `inkKey(e)`: the value key the original's `ColEntry` data class gives `inks`. */
function inkKey(e: ColEntry): string {
  return `${e.letter}|${e.row === null ? -1 : e.row.id}|${e.accent ? 1 : 0}|${e.tracks.join('\u0001')}`;
}

/** `AlbumColDraw` — AlbumColPaint.kt:66-176: the measured half of the page. */
export class AlbumColDraw {
  readonly m: AlbumColModel;
  readonly geo: AlbumColGeo;
  private readonly inkOf: (e: ColEntry) => ColInk;
  private readonly letterOf: (l: number) => Word;
  readonly accent: number;
  readonly accentOff: boolean;
  private readonly inks: Map<string, ColInk> = new Map<string, ColInk>();
  private readonly letters: Map<number, Word> = new Map<number, Word>();
  private readonly brush: drawing.Brush = new drawing.Brush();
  private readonly artBrush: drawing.Brush = new drawing.Brush();
  private readonly tileBrush: drawing.Brush = new drawing.Brush();
  private readonly lineBrush: drawing.Brush = new drawing.Brush();
  private readonly letterBrush: drawing.Brush = new drawing.Brush();
  /** The ring's ink pair (white), as `ringPress` / `drawRing` want it. */
  private readonly ringInks: Inks = new Inks();

  constructor(m: AlbumColModel, geo: AlbumColGeo, inkOf: (e: ColEntry) => ColInk,
    letterOf: (l: number) => Word, accent: number, accentOff: boolean) {
    this.m = m;
    this.geo = geo;
    this.inkOf = inkOf;
    this.letterOf = letterOf;
    this.accent = accent;
    this.accentOff = accentOff;
    this.brush.setAntiAlias(true);
    this.artBrush.setAntiAlias(true);
    this.tileBrush.setAntiAlias(true);
    this.tileBrush.setColor(Ink.TILE);
    this.lineBrush.setAntiAlias(true);
    this.lineBrush.setColor(Ink.WHITE);
    this.lineBrush.setAlpha(alpha255(Tok.boxLineAlpha));
    this.letterBrush.setAntiAlias(true);
    this.letterBrush.setColor(Ink.WHITE);
  }

  /** `s`: the scale the geometry was built from. */
  get s(): Scale {
    return this.geo.s;
  }

  /** `ink(e)`: the measured row, cached by its value key. */
  ink(e: ColEntry): ColInk {
    const k: string = inkKey(e);
    const have: ColInk | undefined = this.inks.get(k);
    if (have !== undefined) {
      return have;
    }
    const made: ColInk = this.inkOf(e);
    this.inks.set(k, made);
    return made;
  }

  /** `letter(l)`: a section's glyph, cached. */
  letter(l: number): Word {
    const have: Word | undefined = this.letters.get(l);
    if (have !== undefined) {
      return have;
    }
    const made: Word = this.letterOf(l);
    this.letters.set(l, made);
    return made;
  }

  /** `keep(entries)`: drop every ink that is no longer drawn. */
  keep(entries: ColEntry[]): void {
    const keys: Set<string> = new Set<string>();
    for (let i = 0; i < entries.length; i++) {
      keys.add(inkKey(entries[i]));
    }
    const drop: string[] = [];
    this.inks.forEach((_v: ColInk, k: string): void => {
      if (!keys.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.inks.delete(drop[i]);
    }
  }

  /** `letterTile(t, bw, ba)` — Rows.kt:165-168: the ground, then the border. */
  private letterTile(canvas: drawing.Canvas, t: Edges, bw: number, ba: number): void {
    this.tileBrush.setColor(Tok.color_bg);
    this.tileBrush.setAlpha(255);
    canvas.attachBrush(this.tileBrush);
    canvas.drawRect({ left: t.x0, top: t.y0, right: t.x1, bottom: t.y1 });
    canvas.detachBrush();
    this.tileBrush.setColor(Ink.TILE);
    const strips: Edges[] = Rows.letterBorder(t, bw);
    this.letterBrush.setAlpha(alpha255(ba));
    for (let i = 0; i < strips.length; i++) {
      canvas.attachBrush(this.letterBrush);
      canvas.drawRect({
        left: strips[i].x0, top: strips[i].y0, right: strips[i].x1, bottom: strips[i].y1,
      });
      canvas.detachBrush();
    }
  }

  /**
   * `row(e, look, k)` — AlbumColPaint.kt:82-135, at the row's absolute top `y`:
   * a letter header, or the cover (or its box), the play ring, then the title
   * lines, the artist and the track names.
   */
  row(canvas: drawing.Canvas, e: ColEntry, look: ColLook, k: ColInk | null, y: number): void {
    const sp: number = this.geo.s.stdPpu;
    if (e.letter >= 0) {
      const lt: Edges = this.geo.letterTile();
      const t: Edges = new Edges(lt.x0, lt.y0 + y, lt.x1, lt.y1 + y);
      const bw: number = px(look.focused ? Tok.letterTileBorderFocused : Tok.letterTileBorder, sp);
      const ba: number = look.focused ? Tok.alpha_full : Tok.letterTileBorderAlpha;
      this.letterTile(canvas, t, bw, ba);
      const w: Word = this.letter(e.letter);
      const x: number = (t.x1 - px(Tok.letterInsetX, sp)) - w.width;
      const base: number = t.y1 - px(Tok.letterInsetBaseline, sp);
      clipped(canvas, t.x0, t.y0, t.x1, t.y1, (): void => {
        this.brush.setColor(Ink.WHITE);
        this.brush.setAlpha(alpha255(Roles.letterGlyph.alpha));
        drawWord(canvas, this.brush, w, x, base);
      });
      return;
    }
    if (e.row === null) {
      return;
    }
    const side: number = this.geo.side;
    const t: Edges = new Edges(0, y, side, y + side);
    if (!e.hidden) {
      // `artTile(t, e.art, if (e.art == null && e.boxed) k?.box else null, …)`
      // (Tiles.kt:81-88): the cover fills the tile, the caption box is drawn only
      // once the cover is known to be missing, anything else is the tile fill.
      const cover = e.art === null ? null : e.art.pixelMap();
      if (cover !== null && e.art !== null && e.art.width === side) {
        canvas.attachBrush(this.artBrush);
        canvas.drawImage(cover, t.x0, t.y0);
        canvas.detachBrush();
      } else if (e.art === null && e.boxed) {
        const bars: Edges[] = Tiles.line(t, sp);
        for (let b = 0; b < bars.length; b++) {
          canvas.attachBrush(this.lineBrush);
          canvas.drawRect({
            left: bars[b].x0, top: bars[b].y0, right: bars[b].x1, bottom: bars[b].y1,
          });
          canvas.detachBrush();
        }
        const box: BoxInk | null = k === null ? null : k.box;
        if (box !== null && box.lines.length > 0) {
          const inner: Edges = Tiles.inner(t, sp);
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
      const cx: number = this.geo.ringX;
      const cy: number = y + this.geo.ringDrop;
      const stroke: number = px(look.focused ? Tok.ringStrokeFocused : Tok.ringStrokeIdle, sp);
      const ra: number = look.focused ? Tok.alpha_full : Tok.alpha_mid;
      ringPress(canvas, this.ringInks, this.geo.ring, stroke, cx, cy, look.ringLit);
      drawRing(canvas, this.ringInks.pen, cx, cy, this.geo.ring, stroke, ra);
      drawGlyph(canvas, this.ringInks.brush, this.ringInks.pen, Glyphs.play, cx, cy,
        this.geo.ring / RING_SLOT, ra);
    }
    if (k === null) {
      return;
    }
    clipped(canvas, this.geo.textX, y, this.geo.right, y + side, (): void => {
      const tc: number = e.accent ? this.accent : Ink.WHITE;
      for (let i = 0; i < k.title.length; i++) {
        this.brush.setColor(tc);
        this.brush.setAlpha(alpha255(Roles.albcolTitle.alpha));
        drawWord(canvas, this.brush, k.title[i], this.geo.textX, y + this.geo.titleAt(i));
      }
      const line: number = y + this.geo.artistAt(k.title.length);
      this.brush.setColor(Ink.WHITE);
      this.brush.setAlpha(alpha255(Roles.albcolArtist.alpha));
      drawWord(canvas, this.brush, k.artist, this.geo.textX, line);
      let ty: number = line + this.geo.trackDrop;
      for (let i = 0; i < k.tracks.length; i++) {
        if (ty + this.geo.tail > y + side) {
          break;
        }
        this.brush.setAlpha(alpha255(Roles.sectionLabel.alpha));
        drawWord(canvas, this.brush, k.tracks[i], this.geo.textX, ty);
        ty += this.geo.trackPitch;
      }
    });
  }

  /** `tileArt(album)`: the cover a tile morph flies, if the window holds it. */
  tileArt(album: number): ArtImage | null {
    const n: number = this.m.count;
    for (let r = 0; r < n; r++) {
      const a = this.m.row(r);
      if (a === null || a.id !== album) {
        continue;
      }
      const ref: ArtRef | null = a.art;
      if (ref === null) {
        return null;
      }
      const read: ArtImage | null | undefined = this.m.art.get(ArtKey.cover(ref.toString(),
        this.geo.side));
      return read === undefined ? null : read;
    }
    return null;
  }
}

/** `albumColDraw(m, s, …)` — AlbumColPaint.kt:178-214: the draw half, from the scale. */
export function albumColDraw(m: AlbumColModel, s: Scale, accent: number,
  accentOff: boolean): AlbumColDraw {
  const geo = new AlbumColGeo(s);
  const sp: number = s.stdPpu;
  const hanMin: number = s.board.fontHanMinPx;
  const title: Role = Roles.albcolTitle;
  const ts: TextFace = faceOf(title, s, sp);
  const tw = textWidth(title.cased, ts, ts, null, hanMin, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  // `Accent.bold(ts, accentOff)`: the same face, bold only while accents are off.
  const us: TextFace = faceOf(new Role(title.size, Accent.boldWeight(title.weight, accentOff),
    title.cased, title.alpha, title.tracking), s, sp);
  const artist: Role = Roles.albcolArtist;
  const asStyle: TextFace = faceOf(artist, s, sp);
  const label: Role = Roles.sectionLabel;
  const ks: TextFace = faceOf(label, s, sp);
  const box: Role = Roles.boxCaptionLib;
  const bs: TextFace = faceOf(box, s, sp);
  const glyph: Role = Roles.letterGlyph;
  const ls: TextFace = faceOf(glyph, s, sp);
  const width64: number = pen64Px(geo.right - geo.textX);
  const ink = (e: ColEntry): ColInk => {
    const a: Row | null = e.row;
    if (a === null) {
      return new ColInk([], Word.none, [], null);
    }
    const t: string = a.title;
    const rows: number[][] = wrapRanges(t, width64, geo.titleLines,
      (b: number, en: number): number => en > b ? pen64Px(tw(t.substring(b, en))) : 0,
      (p: number, en: number): number => nextCluster(t, p, en));
    const lines: Word[] = [];
    for (let i = 0; i < rows.length; i++) {
      const face: TextFace = e.accent ? us : ts;
      lines.push(word(t.substring(rows[i][0], rows[i][1]), title.cased, face, face, null, hanMin,
        DIRECTION_DEFAULT_LEFT_TO_RIGHT));
    }
    const names: Word[] = [];
    for (let i = 0; i < e.tracks.length; i++) {
      names.push(word(e.tracks[i], label.cased, ks, ks, null, hanMin,
        DIRECTION_DEFAULT_LEFT_TO_RIGHT));
    }
    return new ColInk(lines,
      word(a.sub, artist.cased, asStyle, asStyle, null, hanMin, DIRECTION_DEFAULT_LEFT_TO_RIGHT),
      names,
      boxInk(t, box, bs, bs, new Edges(0, 0, geo.side, geo.side), Math.trunc(Tok.boxLines), sp,
        null, hanMin));
  };
  return new AlbumColDraw(m, geo, ink,
    (l: number): Word => word(Section.letter(l), glyph.cased, ls, ls, null, hanMin,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT),
    accent, accentOff);
}

/** `AlbumColPaint` — AlbumColPaint.kt:216-272: what the page draws for the stack. */
export class AlbumColPaint extends PagePaint {
  private readonly d: AlbumColDraw;
  private readonly chrome_: Chrome;
  private readonly m: AlbumColModel;
  private readonly geo: AlbumColGeo;
  private readonly brush: drawing.Brush = new drawing.Brush();

  constructor(d: AlbumColDraw, chrome: Chrome) {
    super();
    this.d = d;
    this.chrome_ = chrome;
    this.m = d.m;
    this.geo = d.geo;
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_.header;
  }

  /**
   * `wordSide(pivot)` — AlbumColPaint.kt:237: `d.headerSide`, which the host
   * builds with `albumHeaderSide` (MusicPages.kt:320) — the `ALBUMS` header in
   * the album header's role. The port's `albumColDraw` takes no header side, so
   * it is measured here.
   */
  wordSide(_pivot: boolean): WordSide | null {
    const c = this.chrome_;
    const s = this.geo.s;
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

  /** `albumCol`: the album-column page, which is what a column push morphs from. */
  albumCol(): boolean {
    return true;
  }

  top(): number {
    return this.geo.clipTop;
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
    return this.geo.boxTop + this.m.track.topOf(i);
  }

  /** `ground`: the column paints no ground of its own. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    void canvas;
    void leave;
    void arrive;
  }

  /** `row(i, y, now)`: one row, through the model's press state. */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const e: ColEntry = this.m.entryAt(i);
    const look: ColLook = this.m.look(i, now, true);
    this.d.row(canvas, e, look, this.d.ink(e), y);
  }

  /** `tileRect(album)`: an album's cover square, for a tile morph. */
  tileRect(album: number): Edges | null {
    return this.m.rectOf(album);
  }

  /** `tile(album, side, cx, cy, alpha)`: the cover a tile morph flies. */
  tile(canvas: drawing.Canvas, album: number, side: number, cx: number, cy: number,
    alpha: number): void {
    albumTile(canvas, this.d.tileArt(album), side, cx, cy, alpha);
  }

  /** `hide(h)`: the transition is morphing this cover, so do not draw it. */
  hide(h: TileHide | null): void {
    this.m.hidden = h === null ? -1 : h.album;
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
