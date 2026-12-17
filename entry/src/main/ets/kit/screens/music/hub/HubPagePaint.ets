// Minimal PagePaint for the hub page, driving the hub -> page transition
// through MovePaint without throwing.
//
// This is the M2 stand-in for the real HubPaint.kt. The full hub painter
// (tiles, round thumbs, pivot strip, ring lights, cover art) still lives in the
// hub draw half that has not been ported. What this class does instead:
//   * reuses the shared hub/home geometry: content top from `page_contentTop`,
//     content bottom from `stdContentBottom`, `above` from the shared Layout;
//   * reads the live pane's row count, scroll offset and row tops straight from
//     the HubModel, the same values HubPaint.kt binds;
//   * paints a placeholder row (a faint hairline) so a transition can see rows.
//
// The real row/tile/thumb painters land with the hub draw half; the tile/thumb
// defaults stay null for now. The page ground is the ported one: `ground` is
// `pageGround(bands, accent, leave, arrive)`, exactly as HubPaint.kt:364.

import { drawing } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Chrome } from '../../../Chrome';
import { Scale, px, px64, fx, roleFont, rolePx, Case, Roles, Role } from '../../../Fonts';
import { Layout, pen64, penPx } from '../../../Layout';
import { alpha255 } from '../../../Alpha';
import { Word, word, TextFace } from '../../../text/Words';
import { drawWord } from '../../../text/Draw';
import { Tok } from '../../../../gen/Tok';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, TileHide, WordSide, clipped, layered, shifted } from '../../../stack/MoveTypes';
import { HubModel } from './HubModel';
import { scanShown, scanSongs, QUERY_CELL } from './HubSet';
import { HubMap, HUB_FOLDERS, HUB_GENRES, HUB_PLAYLISTS, HUB_SONGS, hubCollection, hubGrid, letterOf } from './HubMap';
import { ArtKey } from '../../../art/Art';
import type { ArtImage } from '../../../art/Art';
import { HubGrid } from './HubGrid';
import { HubPane } from './HubPane';
import { Section } from '../../../Section';
import { Kind } from '../../../api/Library';
import { RowKind, RowModel, Rows } from '../../../Rows';
import { Tiles, boxInk } from '../../../Tiles';
import { Edges } from '../../../Edges';
import { rowInk, listRow, RowGlow, RowWord, listRowWord, rowModelKey } from '../../../RowsPaint';
import { Band, pageGround } from '../../../Ground';
import { trackThumbOf } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { TileGlowAt, paintTileGlow, tileGlowOf, letterGlowOf } from '../../../np/NpDraw';
import { RowRasterCache } from './RowRaster';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';

/**
 * How many switching frames the probe below reports, and how many it has seen.
 *
 * The switch layer is recreated with the painter on every frame, so the count
 * lives here rather than on the instance. It resets whenever a frame is drawn at
 * rest, which is what starts a new switch.
 */
const SWITCH_PROBE_FRAMES: number = 3;
let switchFrames: number = 0;
let switchEnterLogged: boolean = false;
let dragFrames: number = 0;
/** One-shot probe: the first thumb bar the painter computed. */
let thumbLogged: boolean = false;
/** How many visible thumb draws the probe reports, and how many it has seen. */
const THUMB_PROBE_FRAMES: number = 40;
let thumbLogs: number = 0;
/** One-shot probe: the first list rows drawn, with what the accent test saw. */
const LOOK_PROBE_ROWS: number = 10;
let lookProbe: number = 0;
/** One-shot probe: the page box the rest draw clips to, once something is on air. */
const REST_PROBE_FRAMES: number = 3;
let restProbe: number = 0;
/** The playing track the box probe last reported, so a track change reports again. */
let restProbeTrack: number | null = null;
/** One-shot probe: the first `tileRect` the painter answered. */
let tileRectLogged: boolean = false;
/**
 * The hub rows' raster cache (RowRaster.ets). Module-level because the
 * painter itself is rebuilt every frame (`sideOf`), while the rows it draws
 * are not.
 */
const rowRasters: RowRasterCache = new RowRasterCache();
/** How many rest passes the raster probe reports, and how many it has seen. */
const RASTER_PROBE_PASSES: number = 3000;
let rasterProbe: number = 0;
/** One rest pass's cache activity, reset by `rest` and reported by the probe. */
let rasterHits: number = 0;
let rasterMisses: number = 0;
let rasterMade: number = 0;

/**
 * The cache key for one row raster: every input `listRow` bakes into its
 * pixels. `rowModel` answers with a fresh `RowModel` on every call
 * (HubModel.ets:714), so identity is worthless as a key — the key folds the
 * fields themselves, and any change (the accent row moving with the track, a
 * focus cross-fade frame, a resize) misses instead of serving stale pixels.
 */
function rowRasterKey(r: RowModel, focused: boolean, alpha: number, accent: number,
  shown: boolean, w: number, ppu: number): string {
  return `${rowModelKey(r)}:${focused}:${alpha.toFixed(2)}:${accent}:${shown}:${w}:${ppu}`;
}

/**
 * `HubDraw.lines` (HubPaint.kt:206-209): the measured status words, by text. The
 * original drops the whole map once it holds `HUB_COUNT` entries and the text is
 * not one of them; the port does the same with a smaller cap, since the only
 * texts are the card / scan / "no …" lines.
 */
const LINE_COUNT: number = 16;
const lineWords: Map<string, Word> = new Map<string, Word>();

/** `faceOf(Roles.quickplayHint, s, s.stdPpu)` — HubLayer.kt:122 (`qs`). */
function hintFace(s: Scale): TextFace {
  const size = rolePx(Roles.quickplayHint, s, s.stdPpu);
  const file = roleFont(Roles.quickplayHint, s, s.stdPpu);
  // ListPane.ets:50 — the tracking is a float32 product, as the original's is.
  const f = (v: number): number => Math.fround(v);
  return new TextFace(file, size, f(f(Roles.quickplayHint.tracking) * f(s.stdPpu)) / size);
}

/** `faceOf(role, s, ppu)` — the same TextFace construction Chrome.ets uses. */
function faceOf(role: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(role, s, ppu);
  const file = roleFont(role, s, ppu);
  const track = Math.fround(Math.fround(role.tracking) * Math.fround(ppu)) / size;
  return new TextFace(file, size, track);
}

/**
 * `morphSide` — Morph.kt:25-44: a word measured at the page header's size, in
 * the role's own weight / case / alpha, with its tracking re-based onto that
 * size, plus the scale the morph has to grow by (`spx / hpx`).
 *
 * The original takes the measurer, the font resolver, the density and the
 * covers; the port's `word()` takes a TextFace pair and no covers, so those
 * four arguments are gone. `Ink.white` was the style's colour and never
 * reached the layout.
 */
export function morphSide(s: Scale, text: string, role: Role, header: boolean, look: number,
  x: number, y: number, pivot: number): WordSide {
  const hpx: number = rolePx(Roles.pageHeader, s, s.stdPpu);
  const spx: number = rolePx(role, s, header ? s.stdPpu : s.ppu);
  const at: Role = new Role(Roles.pageHeader.size, role.weight, role.cased, role.alpha,
    role.tracking * hpx / spx);
  const face: TextFace = faceOf(at, s, s.stdPpu);
  const w: Word = word(text, at.cased, face, face, null, s.board.fontHanMinPx);
  return new WordSide(text, spx / hpx, look, x, y, pivot, header, w);
}

/** How many `wordSide` answers the probe below reports, and how many it has seen. */
const WORD_SIDE_PROBE_FRAMES: number = 40;
let wordSideProbe: number = 0;

/** How many `rowSide` answers the probe below reports, and how many it has seen. */
const ROW_SIDE_PROBE_FRAMES: number = 40;
let rowSideProbe: number = 0;

/**
 * `rowWordSide` — Morph.kt:46-48: a row's title as a morph source, measured in
 * the row's own primary role, at the title's pen x and baseline.
 */
function rowWordSide(s: Scale, w: RowWord, r: RowModel): WordSide {
  return morphSide(s, w.text, Rows.primaryRole(r), false, w.look, penPx(w.x64), w.base, -1);
}

/**
 * `headerSide` — Morph.kt:54: the page header as a morph source.
 *
 * `WordSide(c.header.text, 1f, c.headerAlpha, c.headerRestX(),
 * px(Tok.page_headerBaseline, s.stdPpu), -1, true, c.header)` — the header
 * word at its own size ratio (`s = 1`), at the header's rest x and baseline,
 * marked as a header so the morph painter knows which end is the title.
 * Returns null when the header text is empty, matching the original.
 */
export function headerSide(c: Chrome, s: Scale): WordSide | null {
  if (c.header.text.length === 0) {
    return null;
  }
  return new WordSide(c.header.text, 1, c.headerAlpha, c.headerRestX(),
    px(Tok.page_headerBaseline, s.stdPpu), -1, true, c.header);
}

/** `draw.line(text)` (HubPaint.kt:206-209) over `lineOf` (HubLayer.kt:130). */
function lineWord(text: string, s: Scale): Word {
  const have = lineWords.get(text);
  if (have !== undefined) {
    return have;
  }
  if (lineWords.size >= LINE_COUNT) {
    lineWords.clear();
  }
  const face = hintFace(s);
  const w = word(text, Roles.quickplayHint.cased, face, face, null, s.board.fontHanMinPx);
  lineWords.set(text, w);
  return w;
}

/**
 * `hubPitch(role, s)`: the row pitch of a pivot — HubPaint.kt:67 (`HubGeo.pitch`).
 *
 * The grid pivot uses the tile pitch, a collection pivot (artists, genres,
 * playlists) the collection pitch, the songs pivot the song pitch, everything
 * else the plain row height. Both the painter and the host's hit test read it
 * from here so a row and the band a press lands in can never drift apart.
 */
export function hubPitch(role: number, s: Scale): number {
  if (hubGrid(role)) {
    // HubGrid.pitch: the tile row pitch, in stdPpu.
    return px(Tok.tileRowPitch, s.stdPpu);
  }
  return Rows.pitch(s, hubCollection(role), role === HUB_SONGS);
}

/**
 * `hubScrollInto(top, extent, off, view)`: the offset a row has to be brought to —
 * HubLayer.kt:246-250. A row above the viewport (or the very first row while the list
 * is scrolled) goes to the top edge; a row that runs past the bottom goes to the
 * bottom edge; anything else leaves the offset alone.
 */
export function hubScrollInto(top: number, extent: number, off: number, view: number): number {
  if (top < off || (top === 0 && off > 0)) {
    return top;
  }
  if (top + extent > off + view) {
    return top + extent - view;
  }
  return off;
}

/**
 * `hubSide(m, now)`: which pane the hub draws right now — HubLayer.kt:182-185.
 *
 * At rest it is the showing pivot. While a switch runs it is the outgoing pane
 * (`switchFrom`) until `motion.entering` flips at `motion_pivotOut`, then the
 * incoming one — that is what makes the rows cross over instead of popping.
 */
export function hubSide(m: HubModel, now: number): number {
  if (m.switchAt === null || !m.switching(now)) {
    return m.pivot;
  }
  return m.motion.entering(now) ? m.pivot : m.switchFrom;
}

/**
 * `HubLook`: what one list row needs from the model — HubPaint.kt:121-130.
 * `col`, `lit` and `rings` belong to the grid's press rings; `glow` / `back`
 * pick which of the pane's two glow slots this row wears.
 */
export class HubLook {
  readonly alpha: number;
  readonly focused: boolean;
  /** `col`: the focused column, or -1 — HubPaint.kt:125. */
  readonly col: number;
  /** `ringLit`: the press ring's halo progress on this row — HubPaint.kt:148. */
  readonly ringLit: number;
  /** `lit` / `rings`: per-cell press state, grid rows only — HubPaint.kt:127-145. */
  readonly lit: number[];
  readonly rings: number[];
  /** `glow`: the press glow's level on this row, or null — HubPaint.kt:125. */
  readonly glow: number | null;
  /** `back`: the glow lives on the retiring slot — HubPaint.kt:129. */
  readonly back: boolean;

  constructor(alpha: number, focused: boolean, col: number = -1, ringLit: number = 0,
    lit: number[] = [], rings: number[] = [], glow: number | null = null, back: boolean = false) {
    this.alpha = alpha;
    this.focused = focused;
    this.col = col;
    this.ringLit = ringLit;
    this.lit = lit;
    this.rings = rings;
    this.glow = glow;
    this.back = back;
  }
}

/** `bold(p, r)`: does row `r` of pivot `p` use the playlist alphas — HubPaint.kt:113-119. */
export function hubBold(m: HubModel, p: number, r: number): boolean {
  const k = m.role(p);
  if (k === HUB_PLAYLISTS || k === HUB_GENRES) {
    return true;
  }
  if (k !== HUB_FOLDERS) {
    return false;
  }
  const pn = m.panes()[p];
  const row = pn.row(pn.cell(r, 0));
  return row !== null && row.kind === Kind.Folder;
}

/**
/** How many ring-halo frames the probe below reports, and how many it has seen. */
const RING_PROBE_FRAMES: number = 8;
let ringProbe: number = 0;
/** How many row-glow frames the probe reports, and how many it has seen. */
const GLOW_ROWS_PROBE_FRAMES: number = 4;
let glowProbe: number = 0;
/** How many top-ring frames the probe reports, and how many it has seen. */
const TOP_RING_PROBE_FRAMES: number = 4;
let topRingProbe: number = 0;
/** How many glow-layer frames the probe reports, and how many it has seen. */
const LIGHTS_PROBE_FRAMES: number = 4;
let lightsProbe: number = 0;

/**
 * `look(p, r, now, focusShown)`: the list branch — HubPaint.kt:132-152.
 *
 * `alpha` is the focus cross-fade between the row that owns focus and every other
 * row; `focused` needs `focusShown` as well as the row. `ringLit` is the press
 * halo; the glow slots belong to the glow pipeline, which is not ported yet.
 */
export function hubLook(m: HubModel, p: number, r: number, now: number,
  focusShown: boolean): HubLook {
  const pn = m.panes()[p];
  const bold = hubBold(m, p, r);
  // The rows pages flash the row a press landed on to full alpha until the focus
  // cross-fade ends (`LitRow`, RowsPage.kt:527); the hub's list rows do the same.
  const alpha = pn.lit.on(pn.item(r, 0), now) ? Tok.alpha_full : pn.focus.rowAlpha(r, now,
    bold ? Tok.type_listPlaylist_alpha : Tok.type_listPrimary_alpha,
    bold ? Tok.type_listPlaylist_alphaDim : Tok.type_listPrimary_alphaDim);
  const focused = focusShown && r === pn.focus.row;
  // HubPaint.kt:143-145: a grid row reports the press state of every cell, keyed
  // on the flat item index the host arms on a touch down.
  if (m.gridRow(p, r)) {
    const n = pn.map === null ? 0 : pn.map.cells(r);
    const lit: number[] = [];
    const rings: number[] = [];
    for (let k = 0; k < n; k++) {
      lit.push(pn.press.lit(pn.item(r, k), now));
      rings.push(pn.press.ring(pn.item(r, k), now));
    }
    return new HubLook(alpha, focused, focused ? pn.col : -1, 0, lit, rings);
  }
  // HubPaint.kt:147-151: a collection row's play ring wears the press halo only
  // when a long press is armed on it (`pn.ring`), and only while it is the row
  // the finger is on. The glow follows the pressed row on the live slot, or on
  // the retiring one while a press moves from row to row.
  const lit = pn.press.lit(pn.item(r, 0), now);
  const ringLit = pn.ring && r === pn.down ? lit : 0;
  const g = pn.glow;
  const back = g.glow.key !== r && g.back.key === r;
  const glow: number | null = (g.glow.key === r || back) ? lit : null;
  if (glow !== null && glowProbe < GLOW_ROWS_PROBE_FRAMES) {
    glowProbe = glowProbe + 1;
    hilog.info(DOMAIN, TAG, 'hub row glow: p=%{public}d r=%{public}d back=%{public}s '
      + 'level=%{public}s key=%{public}s backKey=%{public}s',
      p, r, String(back), glow.toFixed(3), String(g.glow.key), String(g.back.key));
  }
  if (pn.down >= 0 && ringProbe < RING_PROBE_FRAMES) {
    ringProbe = ringProbe + 1;
    hilog.info(DOMAIN, TAG, 'hub press look: p=%{public}d r=%{public}d lit=%{public}s '
      + 'ring=%{public}s down=%{public}d ringLit=%{public}s',
      p, r, lit.toFixed(3), String(pn.ring), pn.down, ringLit.toFixed(3));
  }
  return new HubLook(alpha, focused, -1, ringLit, [], [], glow, back);
}

/** `TileLights` (HubPaint.kt:428-439): the glow boxes, their clip tops and the art holes. */
class HubLights {
  readonly glows: TileGlowAt[] = [];
  readonly tops: number[] = [];
  readonly holes: Edges[] = [];
}

/**
 * `HubPagePaint`: the hub's transition painter stand-in.
 *
 * Geometry is derived from the scale and the live HubModel; nothing here
 * invents a pitch or an edge of its own.
 */
export class HubPagePaint extends PagePaint {
  private readonly s: Scale;
  private readonly m: HubModel;
  private readonly chrome_: Chrome | null;
  private readonly header_: Word | null;
  private readonly item_: number;
  private readonly lineBrush: drawing.Brush;
  /** The brush a row thumb is drawn with; a cover is opaque, so colour is all it needs. */
  private readonly thumbBrush: drawing.Brush;
  /** The grid pivot's geometry; every tile position below comes from it. */
  private readonly grid: HubGrid;
  /** `bands` (HubPaint.kt:347): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent`: the colour `HubDraw.accent` carries — HubPaint.kt:185. */
  private readonly accent: number;
  /** `focusShown`: `!hideFocus` — HubLayer.kt:315. Decides the row's `focused`. */
  private readonly focusShown: boolean;
  /** `titleShown`: `accentShown(hideFocus, pageCovered)` — HubLayer.kt:316. */
  private readonly titleShown: boolean;
  /** `sides` (HubLayer.kt:119): one morph source per pivot, built on first use. */
  private readonly sides_: WordSide[] = [];
  /** `header` (HubLayer.kt:120): the page's own header as a morph source. */
  private headerSide_: WordSide | null = null;
  private sidesBuilt: boolean = false;

  /**
   * Constructor.
   *
   * @param s      the resolved scale for the window
   * @param m      the live hub model; its current pane drives count/scroll/row tops
   * @param chrome optional Chrome, read back by `chrome()`
   * @param header optional header word; falls back to `chrome.header` when omitted
   * @param item   the focus item index, or -1 when none
   * @param bands  the window's level bands (`groundBands`), for the page ground
   * @param accent the accent colour a playing album's caption is tinted with
   * @param focusShown whether the focused cell is drawn as focused at all
   * @param titleShown whether an accent row keeps its accent ink (false under a sheet)
   */
  constructor(s: Scale, m: HubModel, chrome: Chrome | null = null,
    header: Word | null = null, item: number = -1, bands: Band[] = [],
    accent: number = Tok.color_pageHeader, focusShown: boolean = true,
    titleShown: boolean = true) {
    super();
    this.s = s;
    this.m = m;
    this.chrome_ = chrome;
    this.header_ = header;
    this.item_ = item;
    this.bands_ = bands;
    this.accent = accent;
    this.focusShown = focusShown;
    this.titleShown = titleShown;
    this.grid = new HubGrid(s);
    this.lineBrush = new drawing.Brush();
    this.lineBrush.setColor(Tok.color_border);
    this.lineBrush.setAntiAlias(true);
    this.thumbBrush = new drawing.Brush();
    this.thumbBrush.setColor(0xFFFFFFFF);
    this.thumbBrush.setAlpha(255);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    if (this.header_ !== null) {
      return this.header_;
    }
    return this.chrome_ === null ? null : this.chrome_.header;
  }

  item(): number {
    return this.item_;
  }

  grounded(): boolean {
    return true;
  }

  kind(): PageKind {
    // `override val kind: PageKind = m.kind` (HubPaint.kt:355): the kind follows
    // the pivot that is showing, so a grid pivot is a Grid and the rest are Hubs.
    return this.m.kindOf();
  }

  top(): number {
    return px(this.s.board.page_contentTop, this.s.ppu);
  }

  bottom(): number {
    return px(this.s.stdContentBottom, this.s.stdPpu);
  }

  above(): number {
    return Layout.above(this.s);
  }

  count(): number {
    return this.countOf(this.m.pivot);
  }

  /** `countOf(p)`: the rows pivot `p` draws — the card / scan notice hides them all. */
  private countOf(p: number): number {
    const m = this.m;
    if (m.carded() || scanShown(m.scanning, scanSongs(m.generation, m.songs()))) {
      return 0;
    }
    const map = m.panes()[p].map;
    return map === null ? 0 : map.count;
  }

  scroll(): number {
    return this.scrollOf(this.m.pivot);
  }

  /**
   * `scrollOf(p)`: pivot `p`'s scroll offset, in px.
   *
   * The original's contract is `HubPaint.scroll = m.panes[p].track.q` and
   * `rowY(i) = geo.top + track.topOf(i)`, which does not fold the scroll in —
   * `restRows`' `rowTop = rowY - scroll` then lands on the same y the host's hit
   * test uses. The pane's track now carries the original's px spec
   * (`HubGeo.spec`, applied by the host), so both read straight off it.
   *
   * `over` is folded in here because the original applies it to the whole list
   * box instead (`FuneList`'s `translationY = -touch.over`, FuneList.kt:35) and
   * this port draws the rows itself: `rowTop = rowY - q - over` is the same y.
   */
  private scrollOf(p: number): number {
    return this.m.panes()[p].track.q + this.m.overOf(p);
  }

  rowY(i: number): number {
    return this.rowYOf(this.m.pivot, i);
  }

  /** `rowYOf(p, i)`: row `i`'s top on pivot `p`, in page px, before scrolling. */
  private rowYOf(p: number, i: number): number {
    return this.top() + this.m.panes()[p].track.topOf(i);
  }

  /** `ground(leave, arrive)` (HubPaint.kt:364): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.s.widthPx, this.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /**
   * `lineBase(s)` (StatusLine.kt:41): `page_contentTop` plus `qpHintDrop`, in
   * 1/64 units.
   */
  private lineBase(): number {
    const s = this.s;
    return px64(fx(s.board.page_contentTop) + fx(Tok.qpHintDrop), fx(s.ppu));
  }

  /**
   * `statusLine(s, w, rec, name, base)` (StatusLine.kt:43-51): one white word at
   * the left edge, at the quickplay hint's alpha, clipped to the content box.
   */
  private statusLine(canvas: drawing.Canvas, text: string, base: number): void {
    const s = this.s;
    const top = px(s.board.page_contentTop, s.ppu);
    const bottom = px(s.stdContentBottom, s.stdPpu);
    const x = penPx(pen64(Tok.hubEdge, s.ppu));
    const w = lineWord(text, s);
    clipped(canvas, 0, top, canvas.getWidth(), bottom, () => {
      const brush = new drawing.Brush();
      brush.setColor(0xFFFFFFFF);
      brush.setAlpha(alpha255(Roles.quickplayHint.alpha));
      drawWord(canvas, brush, w, x, base);
    });
  }

  /**
   * HubLayer.kt:711-715: the two status lines the rest layer draws over the rows —
   * `m.line(p)` at the line base and `m.found(p)` at `foundBase(m, p)`
   * (HubPaint.kt:340), the latter only when the page is not carded and not
   * showing the scan notice. Neither is drawn while a pivot switch runs, and
   * neither rides the drag, so both sit outside the shifted block.
   */
  private drawStatusLines(canvas: drawing.Canvas): void {
    const m = this.m;
    const p = m.pivot;
    const text = m.line(p);
    if (text.length > 0) {
      this.statusLine(canvas, text, this.lineBase());
    }
    const found = m.foundText(p);
    if (found.length > 0 && !m.carded() && !scanShown(m.scanning, scanSongs(m.generation, m.songs()))) {
      const pn = m.panes()[p];
      this.statusLine(canvas, found, this.lineBase() + pn.track.topOf(1) - pn.track.q);
    }
  }

  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    this.rowOf(canvas, this.m.pivot, i, y, now);
  }

  /**
   * `rest`: the page at rest, or the switching layer while a pivot switch runs.
   *
   * HubLayer.kt:657-658 puts the static list at `alpha = 0` while `switching`,
   * and HubLayer.kt:737-752 draws the `hubSide` pane instead, translated by
   * `motion.dx(frame, s.ppu)` and faded by `motion.alpha(frame)`. The original's
   * `shownAt` (`at + motion_pivotOut` for the incoming side) feeds
   * `m.look(k, r, shownAt, …)`, which this port threads through as the row's
   * animation clock (`rowAlpha`).
   */
  rest(canvas: drawing.Canvas, now: number): void {
    rowRasters.beginFrame();
    rasterHits = 0;
    rasterMisses = 0;
    rasterMade = 0;
    const restT0: number = Date.now();
    const m = this.m;
    if (m.switchAt === null || !m.switching(now)) {
      switchFrames = 0;
      switchEnterLogged = false;
      if (restProbe < REST_PROBE_FRAMES
        || (m.playing.track !== null && m.playing.track !== restProbeTrack)) {
        // Why do the rows below the fifth stop being drawn once now playing has
        // been opened? `restRows` clips to `top() - above() .. bottom()` and
        // `lastOf` keeps the rows whose top is above `bottom()`, so the box and
        // the scale it came from are what decide it — and `rowModel` answers
        // null when the pane's `whole` no longer holds the cell, which is why
        // its length is reported too. Reported for the first frames and again
        // on every track change.
        restProbe = restProbe + 1;
        restProbeTrack = m.playing.track;
        const pn = this.m.panes()[m.pivot];
        hilog.info(DOMAIN, TAG, 'hub rest box: top=%{public}s bottom=%{public}s above=%{public}s '
          + 'scroll=%{public}s count=%{public}d whole=%{public}d track=%{public}s ppu=%{public}s '
          + 'stdPpu=%{public}s widthPx=%{public}s heightPx=%{public}s stdContentBottom=%{public}s',
          String(this.top()), String(this.bottom()), String(this.above()), String(this.scroll()),
          this.countOf(m.pivot), pn.whole === null ? -1 : pn.whole.length,
          String(m.playing.track), String(this.s.ppu), String(this.s.stdPpu),
          String(this.s.widthPx), String(this.s.heightPx), String(this.s.stdContentBottom));
      }
      // HubLayer.kt:658: the static list rides the finger by `m.dragX(frame, s.ppu)`
      // — non-zero while a `pivotPan` drag is held and while it springs back.
      const drag = m.dragX(now, this.s.ppu);
      if (drag === 0) {
        dragFrames = 0;
        super.rest(canvas, now);
        this.drawStatusLines(canvas);
        this.drawTopRing(canvas, now);
        this.drawLights(canvas, now);
        this.drawThumbBar(canvas, m.pivot, now);
        this.logRasterPass(restT0);
        return;
      }
      dragFrames = dragFrames + 1;
      if (dragFrames <= SWITCH_PROBE_FRAMES) {
        hilog.info(DOMAIN, TAG, 'hub drag: frame=%{public}d dx=%{public}d dragging=%{public}s pivot=%{public}d',
          dragFrames, drag, String(m.motion.dragging), m.pivot);
      }
      shifted(canvas, drag, 0, () => {
        super.rest(canvas, now);
        this.drawLights(canvas, now);
      });
      this.drawStatusLines(canvas);
      this.drawTopRing(canvas, now);
      this.drawThumbBar(canvas, m.pivot, now);
      this.logRasterPass(restT0);
      return;
    }
    const side = hubSide(m, now);
    const dx = m.motion.dx(now, this.s.ppu);
    const a = m.motion.alpha(now);
    const clipTop = this.top() - this.above();
    const bottom = this.bottom();
    const pitch = hubPitch(m.role(side), this.s);
    const n = this.countOf(side);
    const scroll = this.scrollOf(side);
    switchFrames = switchFrames + 1;
    const entering = side === m.pivot;
    // HubLayer.kt:738: the incoming pane's focus clock starts when it becomes
    // visible (`at + motion_pivotOut`), not when the pan was released; the
    // outgoing pane keeps the live clock.
    const at = m.switchAt;
    const shownAt = entering && at !== null ? at + Tok.motion_pivotOut : now;
    if (switchFrames <= SWITCH_PROBE_FRAMES || (entering && !switchEnterLogged)) {
      // The switch lasts 308 ms, which is shorter than a screen readback, so the
      // layer's own numbers are the evidence that it ran. The first frame on the
      // incoming side is logged too: that is where `hubSide` flips.
      if (entering) {
        switchEnterLogged = true;
      }
      hilog.info(DOMAIN, TAG, 'hub switch layer: frame=%{public}d side=%{public}d pivot=%{public}d '
        + 'dx=%{public}d alpha=%{public}s rows=%{public}d shownAt=%{public}d',
        switchFrames, side, m.pivot, dx, a.toFixed(3), n, shownAt);
    }
    layered(canvas, a, () => {
      shifted(canvas, dx, 0, () => {
        clipped(canvas, 0, clipTop, canvas.getWidth(), bottom, () => {
          for (let i = 0; i < n; i++) {
            const y = this.rowYOf(side, i) - scroll;
            if (y + pitch <= clipTop || y >= bottom) {
              continue;
            }
            this.rowOf(canvas, side, i, y, shownAt);
          }
        });
      });
    });
    this.drawThumbBar(canvas, side, now);
  }

  /**
   * `hubTopRing` (HubLayer.kt:187-196) + its canvas (HubLayer.kt:693-701): while
   * the grid's focused cell sits on the first drawn row and that row's top is
   * still below the clip line (i.e. the list is pulled down past its start), a
   * white `focus_border`-thick hairline is drawn across the tile, `border` above
   * the row. It only exists at that overscrolled rest position, which is why it
   * is almost never visible.
   */
  private drawTopRing(canvas: drawing.Canvas, now: number): void {
    const m = this.m;
    if (!this.focusShown || !m.grid(m.pivot) || m.switching(now)) {
      return;
    }
    const pn = m.panes()[m.pivot];
    const v = pn.cell(pn.focus.row, pn.col);
    // `cellAt` answers null for a missing row and a letter header for a jump cell.
    if (letterOf(v) >= 0 || pn.row(v) === null) {
      return;
    }
    const y = this.top() + pn.track.topOf(pn.focus.row) - pn.track.q - Math.round(m.overOf(m.pivot));
    const clipTop = this.top() - this.above();
    if (pn.focus.row !== pn.track.first || y < clipTop) {
      return;
    }
    const g = this.grid;
    const w = g.border;
    const x = g.x(pn.col) - w;
    if (topRingProbe < TOP_RING_PROBE_FRAMES) {
      topRingProbe = topRingProbe + 1;
      hilog.info(DOMAIN, TAG, 'hub top ring: row=%{public}d col=%{public}d y=%{public}d clipTop=%{public}d '
        + 'over=%{public}d w=%{public}d x=%{public}d tile=%{public}d',
        pn.focus.row, pn.col, y, clipTop, Math.round(m.overOf(m.pivot)), w, x, g.tile);
    }
    const brush = new drawing.Brush();
    brush.setColor(0xFFFFFFFF);
    canvas.save();
    clipped(canvas, 0, clipTop - g.border, canvas.getWidth(), y, () => {
      canvas.attachBrush(brush);
      canvas.drawRect({ left: x, top: y - w, right: x + g.tile + w + w, bottom: y });
      canvas.detachBrush();
    });
    canvas.restore();
  }

  /**
   * `ThumbLayer` (HubLayer.kt:753-755) over `hubThumbAt` (HubLayer.kt:198-202) and
   * `switchThumb` (HubLayer.kt:760-763): the scrollbar of the pane being painted.
   *
   * `hubThumbAt` is `thumbOf(geo.s, geo.top, geo.bottom, geo.view, track.topOf(n), q)`,
   * which is `trackThumbOf` over this painter's box; the original passes the bar at
   * offset 0 for the size and the live one for the props, and those differ only in
   * y, so the live rect is drawn directly. `switchThumb` is the shared fade when no
   * switch is in flight and the incoming / outgoing blend while one is.
   */
  private drawThumbBar(canvas: drawing.Canvas, p: number, now: number): void {
    const m = this.m;
    const pn = m.panes()[p];
    const map = pn.map;
    const bar = map === null || map.count === 0
      ? null : trackThumbOf(this.s, this.top(), this.bottom(), pn.track);
    let fade = m.fade().at(now);
    if (m.switchAt !== null && m.switching(now)) {
      fade = (m.motion.thumbIn(now) ? fade : m.switchFade) * m.motion.thumbAlpha(now);
    }
    if (thumbLogs < THUMB_PROBE_FRAMES && bar !== null && fade > 0.5) {
      thumbLogs = thumbLogs + 1;
      hilog.info(DOMAIN, TAG, 'hub thumb: pane=%{public}d count=%{public}d bar=%{public}s '
        + 'fade=%{public}s on=%{public}s view=%{public}s content=%{public}s q=%{public}d',
        p, map === null ? -1 : map.count,
        `${bar.x0},${bar.y0},${bar.x1},${bar.y1}`, fade.toFixed(3),
        String(m.fade().at(now)), String(this.bottom() - this.top()),
        String(pn.track.topOf(pn.track.count)), pn.track.q);
    }
    if (bar === null || fade <= 0) {
      return;
    }
    drawThumb(canvas, new drawing.Brush(), bar, fade);
  }

  /** The raster probe: report the pass's rest cost and cache activity, capped. */
  private logRasterPass(restT0: number): void {
    if (rasterProbe < RASTER_PROBE_PASSES && (rasterHits + rasterMisses) > 0) {
      rasterProbe = rasterProbe + 1;
      hilog.info(DOMAIN, TAG, 'hub raster pass: rest=%{public}d hit=%{public}d miss=%{public}d '
        + 'made=%{public}d held=%{public}d',
        Date.now() - restT0, rasterHits, rasterMisses, rasterMade, rowRasters.size());
    }
  }

  /** `rowOf(p, i, y, now)`: row `i` of pivot `p`, with its top at `y`. */
  private rowOf(canvas: drawing.Canvas, p: number, i: number, y: number, now: number): void {
    if (i < 0 || i >= this.countOf(p)) {
      return;
    }
    const pn = this.m.panes()[p];
    const map = pn.map;
    if (map === null) {
      return;
    }
    // HubPaint.kt:251 — the grid path is `m.grid(p) && d.model == null && !d.label`,
    // which is exactly `gridRow(p, r)`: a lead row of a grid pivot (the query cell,
    // a folder label) still answers with a model and is drawn as a list row.
    if (this.m.gridRow(p, i)) {
      this.drawGridRow(canvas, map, pn, i, y, now);
      return;
    }
    // --- 1. the model decides what this cell is ------------------------
    const rm = this.m.rowModel(p, i);
    if (rm === null) {
      return;
    }

    // HubPaint.kt:264-267: the row rides `look.alpha`, is focused when it owns
    // focus, and `shown` (`titleShown`) only decides whether an accent row stays
    // opaque — HubLayer.kt:687 passes `titleShown`, not `focusShown`. `glow`
    // picks the slot the pressed row follows (`back` while it retires).
    const look = hubLook(this.m, p, i, now, this.focusShown);
    if (lookProbe < LOOK_PROBE_ROWS && p === this.m.pivot && this.m.playing.track !== null) {
      // Why does the row that is on air never light? `rowModel` answers accent
      // from `playing.song(row.id)`, so the three numbers that decide it are the
      // row's id, the playing track and the painter's accent colour. Only the
      // showing pivot is logged, and only once something is on air.
      lookProbe = lookProbe + 1;
      const row = pn.row(pn.cell(i, 0));
      hilog.info(DOMAIN, TAG, 'hub row look: p=%{public}d i=%{public}d id=%{public}s title=%{public}s '
        + 'accent=%{public}s track=%{public}s paint=%{public}s alpha=%{public}s focus=%{public}s',
        p, i, row === null ? 'null' : String(row.id), rm.primary, String(rm.accent),
        String(this.m.playing.track), String(this.accent), look.alpha.toFixed(2),
        String(look.focused));
    }
    // HubPaint.kt:265 — `shown = focusShown && !d.query`: the query row never
    // keeps its accent ink, so the field's own text is the only thing it shows.
    const query = pn.cell(i, 0) === QUERY_CELL;
    // --- 1b. the row raster cache ---------------------------------------
    // A scroll frame draws ~15 of these rows and the `page split rest` probe
    // measured 37–45 ms of it (31 words a frame). While nothing the row bakes
    // has changed — the steady case while a list scrolls — one blit replaces
    // the whole measure + clip + word-path chain. The press glow and the ring
    // halo keep the vector path they animate on, and the cover strip draws
    // after the blit exactly as after the vector row.
    if (look.glow === null && look.ringLit === 0) {
      const key = rowRasterKey(rm, look.focused, look.alpha, this.accent,
        this.titleShown && !query, canvas.getWidth(), this.s.ppu);
      const cached = rowRasters.get(key);
      if (cached !== null) {
        rasterHits = rasterHits + 1;
        canvas.drawImage(cached.pm, 0, y);
        if (cached.thumbs) {
          this.drawThumbs(canvas, pn, i, y);
        }
        return;
      }
      rasterMisses = rasterMisses + 1;
      if (rowRasters.claim()) {
        const bandH = Rows.pitch(this.s, rm.collection, rm.song);
        const target = rowRasters.target(canvas.getWidth(), bandH);
        if (target !== null) {
          const ink = rowInk(rm, this.s, false);
          const rc = new drawing.Canvas(target);
          rc.clear(0x00000000);
          listRow(rc, ink, this.s, 0, look.focused, null, this.titleShown && !query, 0,
            look.alpha, this.accent, null, false);
          const thumbs = rm.ring && rm.collection && rm.kind === RowKind.Item;
          rowRasters.put(key, target, bandH, thumbs);
          rasterMade = rasterMade + 1;
          canvas.drawImage(target, 0, y);
          if (thumbs) {
            this.drawThumbs(canvas, pn, i, y);
          }
          return;
        }
      }
    }
    // --- 2. the vector path: glow / halo rows and budget-exhausted misses.
    const ink = rowInk(rm, this.s, false);
    const glow = look.glow === null ? null
      : new RowGlow(look.back ? pn.glow.back : pn.glow.glow, look.glow);
    listRow(canvas, ink, this.s, y, look.focused, null, this.titleShown && !query, look.ringLit,
      look.alpha, this.accent, glow, false);
    // HubPaint.kt:234-240: only a ring + collection item row carries the strip of
    // album covers the pane read for it.
    if (rm.ring && rm.collection && rm.kind === RowKind.Item) {
      this.drawThumbs(canvas, pn, i, y);
    }
  }

  /**
   * `thumbs` (HubPaint.kt:271-284) over `thumbWalk` (HubPaint.kt:167-176): the
   * row's album covers, left to right from `Layout.thumbsX`, until one would
   * cross `thumbRight`. A cover that has not been read yet draws nothing — the
   * original's `HubThumb(null, …)` is a placeholder the strip keeps its slot for.
   */
  private drawThumbs(canvas: drawing.Canvas, pn: HubPane, rowIdx: number, y: number): void {
    const row = pn.row(pn.cell(rowIdx, 0));
    if (row === null) {
      return;
    }
    const refs = pn.thumbs.get(row.id);
    if (refs === undefined) {
      return;
    }
    const s = this.s;
    const side = px(Tok.rowThumb, s.stdPpu);
    const gap = px(Tok.rowThumbGap, s.stdPpu);
    const right = px(s.w - Tok.edge, s.ppu);
    const top = y + Layout.thumbsTop(s, 0);
    let x = Layout.thumbsX(s, true);
    for (let i = 0; i < refs.length; i++) {
      if (x + side > right) {
        break;
      }
      const ref = refs[i];
      if (ref !== null) {
        const read: ArtImage | null | undefined = this.m.art.get(ArtKey.cover(ref.toString(), side));
        const art: ArtImage | null = read === undefined ? null : read;
        const cover = art === null ? null : art.pixelMap();
        if (cover !== null && art !== null && art.width === side) {
          canvas.attachBrush(this.thumbBrush);
          canvas.drawImage(cover, x, top);
          canvas.detachBrush();
        }
      }
      x += side + gap;
    }
  }

  /**
   * `glowsAt` (HubPaint.kt:308-336): the grid's press glow. It exists only while
   * a press is armed and lit on a grid pivot, and it walks the same rows the row
   * layer just drew, reading the same cell/art decisions.
   */
  private tileLightsAt(p: number, now: number): HubLights | null {
    const m = this.m;
    const pn = m.panes()[p];
    const map = pn.map;
    if (map === null || map.count === 0 || !hubGrid(m.role(p)) || m.carded()
      || scanShown(m.scanning, scanSongs(m.generation, m.songs()))
      || !pn.press.glowing(now)) {
      return null;
    }
    const t = pn.track;
    const g = this.grid;
    const s = this.s;
    const clipTop = this.top() - this.above();
    const scroll = this.scrollOf(p);
    const last = Math.min(map.count - 1, t.rowAt(t.q + t.view - 1));
    const out = new HubLights();
    for (let r = t.first; r <= last; r++) {
      if (!m.gridRow(p, r)) {
        continue;
      }
      const lk = hubLook(m, p, r, now, this.focusShown);
      const y = this.rowYOf(p, r) - scroll;
      const top = y >= clipTop ? clipTop - this.above() : clipTop;
      const n = map.cells(r);
      for (let k = 0; k < n; k++) {
        const cell = map.at(r, k);
        const letter = letterOf(cell);
        const tile = g.tileAt(k, y);
        const level = k < lk.rings.length && lk.rings[k] > 0
          ? (k < lk.lit.length ? lk.lit[k] : 0) : 0;
        if (letter >= 0) {
          if (level > 0) {
            out.glows.push(letterGlowOf(tile, g.letterBorder(lk.col === k), level));
            out.tops.push(top);
          }
          continue;
        }
        const rm = pn.row(cell);
        if (rm === null) {
          continue;
        }
        const ref = rm.art;
        const key = ref === null ? '' : ArtKey.cover(ref.toString(), g.tile);
        const read: ArtImage | null | undefined = ref === null ? null : m.art.get(key);
        const art: ArtImage | null = read === undefined ? null : read;
        const boxed = ref === null || (m.art.has(key) && read === null);
        if (art !== null) {
          out.holes.push(tile);
        }
        if (level > 0) {
          out.glows.push(tileGlowOf(tile, boxed, level, s));
          out.tops.push(top);
        }
      }
    }
    return out.glows.length === 0 ? null : out;
  }

  /**
   * `tileLights` (HubPaint.kt:445-463): the glow layer that sits over the tiles.
   * It is drawn after the rows and before the thumb bar, exactly where HubLayer
   * puts its own canvas; each glow is clipped to its band.
   */
  private drawLights(canvas: drawing.Canvas, now: number): void {
    const m = this.m;
    if (!hubGrid(m.role(m.pivot))) {
      return;
    }
    const l = this.tileLightsAt(m.pivot, now);
    if (l === null) {
      return;
    }
    const bottom = this.bottom();
    const w = canvas.getWidth();
    for (let i = 0; i < l.glows.length; i++) {
      const g = l.glows[i];
      clipped(canvas, 0, l.tops[i], w, bottom, () => {
        paintTileGlow(canvas, g, l.holes, this.s);
      });
    }
    if (lightsProbe < LIGHTS_PROBE_FRAMES) {
      lightsProbe = lightsProbe + 1;
      const pn = m.panes()[m.pivot];
      hilog.info(DOMAIN, TAG, 'hub glow: pivot=%{public}d glows=%{public}d holes=%{public}d '
        + 'q=%{public}d over=%{public}s level=%{public}s', m.pivot, l.glows.length,
        l.holes.length, pn.track.q, String(m.overOf(m.pivot)),
        l.glows[0].level.toFixed(3));
    }
  }

  /** `drawGridRow`: paint a row of grid tiles (ALBUMS pivot, cols=2). */
  private drawGridRow(canvas: drawing.Canvas, map: HubMap, pn: HubPane,
    rowIdx: number, y: number, now: number): void {
    const g = this.grid;
    const s = this.s;
    // Every grid token is in stdPpu (HubGrid), and so is every face below.
    const sp = s.stdPpu;
    const hanMin = s.board.fontHanMinPx;
    const tileBrush = new drawing.Brush();
    tileBrush.setColor(Tok.color_tile);
    const textBrush = new drawing.Brush();
    textBrush.setColor(Tok.color_pageHeader);
    const lineBrush = new drawing.Brush();
    lineBrush.setColor(Tok.color_pageHeader);
    lineBrush.setAlpha(Math.round(255 * Tok.boxLineAlpha));
    const letterBrush = new drawing.Brush();
    letterBrush.setColor(Tok.color_pageHeader);
    letterBrush.setAlpha(alpha255(Tok.letterTileBorderAlpha));
    // The focus ring (Tiles.kt:87) and the caption words (Grid.kt:156-161) are
    // filled per cell, so each gets a brush of its own.
    const ringBrush = new drawing.Brush();
    ringBrush.setColor(Tok.color_pageHeader);
    const capBrush = new drawing.Brush();
    capBrush.setColor(Tok.color_pageHeader);
    // The cover is drawn at its own size, so the brush only has to be opaque.
    const artBrush = new drawing.Brush();
    artBrush.setColor(0xFFFFFFFF);
    artBrush.setAlpha(255);
    const captionFace = new TextFace(roleFont(Roles.gridCaption, s, sp), rolePx(Roles.gridCaption, s, sp), 0.0);
    const letterFace = new TextFace(roleFont(Roles.letterGlyph, s, sp), rolePx(Roles.letterGlyph, s, sp), 0.0);
    const boxFace = new TextFace(roleFont(Roles.boxCaptionLib, s, sp), rolePx(Roles.boxCaptionLib, s, sp), 0.0);
    // HubPaint.kt:142-145: a cell is focused when its row owns focus and the pane's
    // column is this one — and only while focus is shown at all.
    const focusRow = this.focusShown ? pn.focus.row : -1;
    const captionAlpha = Roles.gridCaption.alpha;
    for (let c = 0; c < map.cols; c++) {
      const cell = map.at(rowIdx, c);
      const letter = letterOf(cell);
      const t = g.tileAt(c, y);
      const focused = focusRow === rowIdx && pn.col === c;
      if (letter >= 0) {
        // Letter tile: the hairline border, then the glyph against its right edge
        // (Grid.kt:116-138). The border thickens and goes opaque when focused.
        const strips = Rows.letterBorder(t, g.letterBorder(focused));
        letterBrush.setAlpha(alpha255(focused ? Tok.alpha_full : Tok.letterTileBorderAlpha));
        for (let b = 0; b < strips.length; b++) {
          canvas.attachBrush(letterBrush);
          canvas.drawRect({
            left: strips[b].x0, top: strips[b].y0, right: strips[b].x1, bottom: strips[b].y1,
          });
          canvas.detachBrush();
        }
        const lw = word(Section.letter(letter), Case.Upper, letterFace, letterFace, null, hanMin);
        // Grid.kt:122-124: the glyph is clipped to its tile.
        clipped(canvas, t.x0, t.y0, t.x1, t.y1, () => {
          drawWord(canvas, textBrush, lw, g.letterRight(t) - lw.width, g.letterBaseline(t));
        });
        continue;
      }
      const row = pn.row(cell);
      if (row === null) {
        continue;
      }
      // Grid.kt:140-142 + Tiles.kt:81-88 (`artTile`): a cover fills the tile, the
      // caption box is drawn only once the cover is known to be missing, and
      // anything else is the plain tile fill. The focus ring rides on top of
      // whichever of the three it was.
      //
      // Grid.kt:142 (`if (!hidden) artTile(...)`): a cell whose album a transition
      // is morphing draws no tile at all — the flying cover stands in for it —
      // but keeps its caption words.
      const hidden: boolean = this.m.hidden >= 0 && row.id === this.m.hidden;
      if (!hidden) {
        const ref = row.art;
        const key = ref === null ? '' : ArtKey.cover(ref.toString(), g.tile);
        const read: ArtImage | null | undefined = ref === null ? null : this.m.art.get(key);
        const art: ArtImage | null = read === undefined ? null : read;
        const boxed = ref === null || (this.m.art.has(key) && read === null);
        const cover = art === null ? null : art.pixelMap();
        if (cover !== null && art !== null && art.width === g.tile) {
          canvas.attachBrush(artBrush);
          canvas.drawImage(cover, t.x0, t.y0);
          canvas.detachBrush();
        } else if (boxed) {
          // `boxTile` (Tiles.kt:70-79): the inset ring and the name — no tile fill
          // underneath, which is what the original draws.
          const bars = Tiles.line(t, sp);
          for (let b = 0; b < bars.length; b++) {
            canvas.attachBrush(lineBrush);
            canvas.drawRect({ left: bars[b].x0, top: bars[b].y0, right: bars[b].x1, bottom: bars[b].y1 });
            canvas.detachBrush();
          }
          if (row.title.length > 0) {
            // `boxInk` (Tiles.kt:51-65): the name is cased and wrapped to the box's
            // inner width, at most `Tok.boxLines` rows, bottoms anchored to the tile.
            const ink = boxInk(row.title, Roles.boxCaptionLib, boxFace, boxFace, t,
              Tok.boxLines, sp, null, hanMin);
            if (ink.lines.length > 0) {
              const inner = Tiles.inner(t, sp);
              textBrush.setAlpha(alpha255(Roles.boxCaptionLib.alpha));
              clipped(canvas, inner.x0, inner.y0, inner.x1, inner.y1, () => {
                for (let i = 0; i < ink.lines.length; i++) {
                  const bw = ink.lines[i];
                  drawWord(canvas, textBrush, bw, ink.x(bw),
                    Tiles.base64(t, i, ink.lines.length, ink.pitch, ink.ppu));
                }
              });
              textBrush.setAlpha(255);
            }
          }
        } else {
          canvas.attachBrush(tileBrush);
          canvas.drawRect({ left: t.x0, top: t.y0, right: t.x1, bottom: t.y1 });
          canvas.detachBrush();
        }
        // Grid.kt:141-142 + Tiles.kt:87: the focused tile wears a white ring outside
        // itself, one `focus_border` thick.
        if (focused) {
          const ring = Rows.ringRects(t, g.border);
          for (let b = 0; b < ring.length; b++) {
            canvas.attachBrush(ringBrush);
            canvas.drawRect({
              left: ring[b].x0, top: ring[b].y0, right: ring[b].x1, bottom: ring[b].y1,
            });
            canvas.detachBrush();
          }
        }
      }
      // Caption band under the tile: the title, then the artist (Grid.kt:155-161).
      // Both words are clipped to the band `Edges(t.x0, t.y1, t.x1, t.y1 + g.band)`,
      // so a long name is cut at the band's edge instead of running into the next
      // row.
      //
      // Grid.kt:156-157: the title is accent-coloured and opaque for the album that
      // is on air, opaque white for the focused cell, the role's alpha otherwise;
      // the sub line is always white at the role's alpha.
      const onAir = this.m.playing.album(row.id);
      // The rows pages flash the row a press landed on to full alpha until the
      // focus cross-fade ends (`LitRow`, RowsPage.kt:527); a tile's label does the
      // same while its own cell is the lit one.
      const lit = pn.lit.on(pn.item(rowIdx, c), now);
      const ta = onAir || focused || lit ? Tok.alpha_full : captionAlpha;
      const tc = onAir ? this.accent : Tok.color_pageHeader;
      const cap = new Edges(t.x0, t.y1, t.x1, t.y1 + g.band);
      clipped(canvas, cap.x0, cap.y0, cap.x1, cap.y1, () => {
        if (row.title.length > 0) {
          const tw = word(row.title, Case.Lower, captionFace, captionFace, null, hanMin);
          capBrush.setColor(tc);
          capBrush.setAlpha(alpha255(ta));
          drawWord(canvas, capBrush, tw, t.x0, t.y1 + g.drop);
        }
        if (row.sub.length > 0) {
          const sw = word(row.sub, Case.Lower, captionFace, captionFace, null, hanMin);
          capBrush.setColor(Tok.color_pageHeader);
          capBrush.setAlpha(alpha255(lit ? Tok.alpha_full : captionAlpha));
          drawWord(canvas, capBrush, sw, t.x0, t.y1 + g.sub);
        }
      });
    }
  }

  /**
   * `tileRect(album)` — HubPaint.kt:389-400: the grid tile an album sits in on the
   * showing pivot, or null when the pivot is not a grid, the album is not in the
   * window, or the tile is clipped away.
   */
  tileRect(album: number): Edges | null {
    const m = this.m;
    const p = m.pivot;
    if (!hubGrid(p)) {
      return null;
    }
    const pn = m.panes()[p];
    const map = pn.map;
    if (map === null) {
      return null;
    }
    // HubPaint.kt:393 reads the album's index out of `pn.paging.window`. This
    // port's pane answers `row(index)` from a whole read when the listing was
    // short enough (`whole`) and from the paging window otherwise, so the scan
    // goes through `pn.row` and covers both reads.
    const whole = pn.whole;
    const w = pn.paging.window();
    const total: number = whole !== null ? whole.length : (w === null ? -1 : w.total);
    if (total < 0) {
      return null;
    }
    let at = -1;
    for (let k = 0; k < total; k++) {
      const row = pn.row(k);
      if (row !== null && row.id === album) {
        at = k;
        break;
      }
    }
    if (at < 0) {
      return null;
    }
    const r = map.rowOfIndex(at);
    if (r < 0) {
      return null;
    }
    const e = this.grid.tileAt(map.colOfIndex(at), this.top() + pn.track.topOf(r) - pn.track.q);
    if (!tileRectLogged) {
      tileRectLogged = true;
      hilog.info(DOMAIN, TAG, 'hub tileRect: album=%{public}d row=%{public}d col=%{public}d '
        + 'x0=%{public}d y0=%{public}d x1=%{public}d y1=%{public}d clipTop=%{public}d',
        album, r, map.colOfIndex(at), e.x0, e.y0, e.x1, e.y1, this.top() - this.above());
    }
    return e.y0 < this.top() - this.above() ? null : e;
  }

  /** `hide(h)` — HubPaint.kt:413-415: the album a transition is morphing, or -1. */
  hide(h: TileHide | null): void {
    this.m.hidden = h === null ? -1 : h.album;
  }

  /**
   * `sides` / `header` (HubLayer.kt:118-120): the strip's labels and the page's
   * own title, each as a morph source.
   *
   * The original measures them in `hubDraw`; the port builds them on the first
   * `wordSide` call instead, because a paint lives one frame and only a turn
   * asks for a word side.
   */
  private buildSides(c: Chrome): void {
    this.sidesBuilt = true;
    const s = this.s;
    const base: number = px(s.board.page_pivotBaseline, s.ppu);
    const names: string[] = this.m.set().pivots();
    for (let i = 0; i < names.length; i++) {
      this.sides_.push(morphSide(s, names[i], Roles.pivotActive, false, Roles.pivotActive.alpha,
        c.pivotX(i), base, i));
    }
    this.headerSide_ = morphSide(s, c.header.text, Roles.pageHeader, true, c.headerAlpha,
      c.headerRestX(), px(Tok.page_headerBaseline, s.stdPpu), -1);
  }

  /**
   * `wordSide(pivot)` — HubPaint.kt:375-376.
   *
   * `pivot` asks for the strip's active label at its current pen (the word a
   * push flies into the next page's header); otherwise the page's own header
   * answers.
   */
  wordSide(pivot: boolean): WordSide | null {
    const c = this.chrome_;
    if (c === null) {
      return null;
    }
    if (!this.sidesBuilt) {
      this.buildSides(c);
    }
    let out: WordSide | null = this.headerSide_;
    const a = c.active;
    if (pivot) {
      out = a >= 0 && a < this.sides_.length
        ? new WordSide(this.sides_[a].text, this.sides_[a].s, this.sides_[a].look, c.pivotX(a),
          this.sides_[a].y, this.sides_[a].pivot, this.sides_[a].header, this.sides_[a].word)
        : null;
    }
    if (wordSideProbe < WORD_SIDE_PROBE_FRAMES) {
      wordSideProbe = wordSideProbe + 1;
      hilog.info(DOMAIN, TAG, 'hub wordSide: pivot=%{public}s active=%{public}d sides=%{public}d '
        + 'text=%{public}s x=%{public}s y=%{public}s s=%{public}s header=%{public}s',
        String(pivot), a, this.sides_.length, out === null ? 'null' : out.text,
        out === null ? 'null' : out.x.toFixed(1), out === null ? 'null' : out.y.toFixed(1),
        out === null ? 'null' : out.s.toFixed(3), out === null ? 'null' : String(out.header));
    }
    return out;
  }

  /**
   * `rowSide(row)` — HubPaint.kt:378-383.
   *
   * Only the playlists pivot answers: a playlists row is the one a push flies
   * into a list page's header. The original hands the row word to `d.rowSide`
   * (`rowWordSide`); the port measures it here, because its draw half carries
   * no row side.
   */
  rowSide(row: number): WordSide | null {
    const p = this.m.pivot;
    const role = this.m.role(p);
    if (role !== HUB_PLAYLISTS) {
      return null;
    }
    const model = this.m.rowModel(p, row);
    if (model === null) {
      return null;
    }
    const w = listRowWord(this.m.panes()[p].track, this.top(), this.bottom(), row, false, model,
      rowInk(model, this.s, false), this.s);
    const out: WordSide | null = w === null ? null : rowWordSide(this.s, w, model);
    if (rowSideProbe < ROW_SIDE_PROBE_FRAMES) {
      rowSideProbe = rowSideProbe + 1;
      hilog.info(DOMAIN, TAG, 'hub rowSide: row=%{public}d role=%{public}d text=%{public}s '
        + 'x=%{public}s y=%{public}s s=%{public}s', row, role,
        out === null ? 'null' : out.text, out === null ? 'null' : out.x.toFixed(1),
        out === null ? 'null' : out.y.toFixed(1), out === null ? 'null' : out.s.toFixed(3));
    }
    return out;
  }
}
