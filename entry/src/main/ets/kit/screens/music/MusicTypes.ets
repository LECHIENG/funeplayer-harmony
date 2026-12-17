// Ported 1:1 from kit/screens/.../host/MusicPages.kt (GPL-3.0-or-later).
//
// The page-type registry: every page kind knows how to recognise its own model,
// which chrome/side/thumb it exposes, and the draw cache it keeps per model.
// `MusicTypes` owns the ordered list of registered types and answers the host's
// lookups (`of`, `musicOf`, `chrome`, `side`, `thumb`, `pivot`, `back`,
// `enter`, `retain`).
//
// Fidelity notes.
//   * No Compose state: the Android `mutableStateOf` chrome/pane maps are plain
//     fields here; the port redraws from one frame pump.
//   * `pm as? XxxModel` becomes an `instanceof` guard. Models whose class has
//     not been ported yet (M2) own nothing for now: their `of` returns null, so
//     a lookup degrades safely instead of throwing.
//   * The @Composable `Layer`/`LayerOf` methods are the draw half and belong to
//     the hub/list/settings draw ports; they are not part of this registry.
//   * Draw/paint objects (`HubDraw`, `QueuePaint`, ...) are the M1-B draw half.
//     The registry's `draw`/`side`/`thumb` methods keep the Android signatures
//     and degrade to safe defaults until that half lands.

import { Row } from '../../api/Library';
import { Chrome } from '../../Chrome';
import { Scale } from '../../Fonts';
import { Band } from '../../Ground';
import { Arbiter } from '../../touch/Arbiter';
import { NpForm } from '../../motion/PageMove';
import { PagePaint } from '../../stack/MoveTypes';
import { ThumbFade } from '../../np/ThumbFade';
import { MusicEntry, PageModel, PageModels } from './MusicPage';
import { PivotPage } from './PivotPage';
import { HubModel } from './hub/HubModel';
import { SearchSet } from './hub/HubSet';
import { SheetTarget } from './overlay/Sheets';
import { QueueModel } from './queue/QueueModel';
import { QueuePaint, queueGeo } from './queue/QueuePaint';

/**
 * `MusicEnv`: the shared context the types draw against.
 *
 * Platform seams that have no Harmony port yet (text measurer, font resolver,
 * density, cover cache) are held as `Object`; the host supplies the real
 * objects once those ports land. `box` defaults to `page`, as in the original.
 */
export class MusicEnv {
  readonly page: Scale;
  readonly np: Scale;
  measurer: Object;
  fonts: Object;
  density: Object;
  covers: Object | null;
  bands: Band[];
  accent: number;
  accentOff: boolean;
  readonly a: Arbiter;
  readonly now: () => number;
  readonly poke: () => void;
  readonly grid: Scale;
  readonly box: Scale;

  constructor(page: Scale, np: Scale, measurer: Object, fonts: Object, density: Object,
    covers: Object | null, bands: Band[], accent: number, accentOff: boolean, a: Arbiter,
    now: () => number, poke: () => void, grid: Scale, box: Scale = page) {
    this.page = page;
    this.np = np;
    this.measurer = measurer;
    this.fonts = fonts;
    this.density = density;
    this.covers = covers;
    this.bands = bands;
    this.accent = accent;
    this.accentOff = accentOff;
    this.a = a;
    this.now = now;
    this.poke = poke;
    this.grid = grid;
    this.box = box;
  }
}

/**
 * `PageThumb`: the scrollbar thumb a page exposes to the transition painter —
 * its fade level, whether it has anything to thumb, and the wake callback.
 */
export class PageThumb {
  readonly fade: ThumbFade;
  readonly on: boolean;
  readonly poke: () => void;

  constructor(fade: ThumbFade, on: boolean, poke: () => void) {
    this.fade = fade;
    this.on = on;
    this.poke = poke;
  }
}

/**
 * `PageAt`: the live flags a layer reads while a turn is running — whether the
 * page is live, visible, frozen, focus-hidden, the snap counter, whether an
 * overlay covers it, and the leaves-lit predicate.
 */
export class PageAt {
  readonly live: boolean;
  readonly visible: boolean;
  readonly frozen: boolean;
  readonly hideFocus: boolean;
  readonly snap: number;
  readonly covered: boolean;
  readonly leavesLit: () => boolean;

  constructor(live: boolean, visible: boolean, frozen: boolean, hideFocus: boolean,
    snap: number, covered: boolean, leavesLit: () => boolean) {
    this.live = live;
    this.visible = visible;
    this.frozen = frozen;
    this.hideFocus = hideFocus;
    this.snap = snap;
    this.covered = covered;
    this.leavesLit = leavesLit;
  }
}

/**
 * `MusicActs`: the verbs a layer calls back onto the host.
 *
 * The model arguments of `ring`/`albumAdd` and the source of `playOpen` are M2
 * seams; they are held as `Object` until the Artist/Album models and the
 * `MusicSource` port land.
 */
export interface MusicActs {
  back(): void;

  sheet(t: SheetTarget): boolean;

  nowPlaying(): boolean;

  playOpen(form: NpForm, keep: boolean, cut: boolean, refused: () => void,
    play: (source: Object) => boolean): boolean;

  album(row: Row, at: number, hubTile: boolean): void;

  artist(row: Row, at: number, thumb: number): void;

  ring(m: Object, i: number): boolean;

  albumAdd(m: Object): boolean;

  list(t: SheetTarget, at: number): void;

  jump(e: MusicEntry): void;

  commit(query: string): void;
}

/**
 * `PageType`: the registry entry for one page kind. Recognises its own model,
 * builds its draw, and exposes chrome/side/thumb/back/pivot; draws are cached
 * per model entry and dropped when the model leaves the stack.
 */
export abstract class PageType<D> {
  protected readonly types: MusicTypes;

  protected constructor(types: MusicTypes) {
    this.types = types;
  }

  protected get env(): MusicEnv {
    return this.types.env;
  }

  /** `of`: narrow the model to this kind, or null when it belongs to another. */
  protected abstract of(pm: PageModel | null): PageModel | null;

  /** `draw`: build the draw bag for the model (draw half pending). */
  protected abstract draw(m: PageModel): D | null;

  abstract chrome(m: PageModel): Chrome | null;

  abstract side(m: PageModel): PagePaint | null;

  abstract thumb(m: PageModel): PageThumb;

  /** `back`: the page handles its own back; false by default. */
  back(m: PageModel): boolean {
    void m;
    return false;
  }

  private readonly draws: Map<number, D | null> = new Map<number, D | null>();

  /** `drawOf`: the cached draw for the model, building it once. */
  drawOf(m: PageModel): D | null {
    const cached = this.draws.get(m.entry);
    if (cached !== undefined) {
      return cached;
    }
    const made = this.draw(m);
    this.draws.set(m.entry, made);
    return made;
  }

  /** `owns`: does this type recognise the model? */
  owns(pm: PageModel | null): boolean {
    return this.of(pm) !== null;
  }

  chromeOf(pm: PageModel | null): Chrome | null {
    const m = this.of(pm);
    return m === null ? null : this.chrome(m);
  }

  sideOf(pm: PageModel | null): PagePaint | null {
    const m = this.of(pm);
    return m === null ? null : this.side(m);
  }

  thumbOf(pm: PageModel | null): PageThumb | null {
    const m = this.of(pm);
    return m === null ? null : this.thumb(m);
  }

  backOf(pm: PageModel | null): boolean {
    const m = this.of(pm);
    return m === null ? false : this.back(m);
  }

  pivotOf(pm: PageModel | null): [PivotPage, Chrome | null] | null {
    const m = this.of(pm);
    if (m === null) {
      return null;
    }
    const pv = m instanceof PivotPage ? m : null;
    return pv === null ? null : [pv, this.chrome(m)];
  }

  /** `retain`: drop cached draws whose model is no longer in the stack. */
  retain(models: PageModels): void {
    const gone: number[] = [];
    this.draws.forEach((_d: D | null, entry: number): void => {
      const live = models.get(entry);
      if (live === null) {
        gone.push(entry);
      }
    });
    for (const e of gone) {
      this.draws.delete(e);
    }
  }
}

/**
 * `MusicPageType`: a registry entry that lives in the music stack and has an
 * entry hook (`enter`) run when the model enters.
 */
export abstract class MusicPageType<D> extends PageType<D> {
  /** `enter`: the entry hook; no-op by default. */
  protected enter(m: PageModel, e: MusicEntry): void {
    void m;
    void e;
  }

  enterOf(pm: PageModel | null, e: MusicEntry): void {
    const m = this.of(pm);
    if (m !== null) {
      this.enter(m, e);
    }
  }
}

/** `HubType`: the hub and search page. Model ported; draw/side pending. */
export class HubType extends MusicPageType<Object> {
  private readonly hubChrome: Chrome;
  private readonly searchChrome: Chrome;

  constructor(types: MusicTypes, hub: Chrome, search: Chrome) {
    super(types);
    this.hubChrome = hub;
    this.searchChrome = search;
  }

  protected of(pm: PageModel | null): PageModel | null {
    return pm instanceof HubModel ? pm : null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    const h = m instanceof HubModel ? m : null;
    return h !== null && h.set() instanceof SearchSet ? this.searchChrome : this.hubChrome;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    const h = m instanceof HubModel ? m : null;
    if (h === null) {
      return new PageThumb(new ThumbFade(), false, (): void => {
      });
    }
    return new PageThumb(h.fade(), false, (): void => h.poke());
  }

  back(m: PageModel): boolean {
    return m instanceof HubModel && m.up();
  }
}

/** `QueueType`: the queue page. QueueModel and QueuePaint are ported; the layer is pending. */
export class QueueType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    return pm instanceof QueueModel ? pm : null;
  }

  protected draw(m: PageModel): Object | null {
    // `QueueDraw` is folded into `QueuePaint` (ListPaneDraw), the way
    // `ListViewPaint` folds `ListViewDraw`; this registry has nothing to cache.
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    const q = m instanceof QueueModel ? m : null;
    if (q === null) {
      return null;
    }
    return new QueuePaint(q, this.env.page, this.chrome_, this.env.bands, this.env.accent,
      this.env.accentOff);
  }

  thumb(m: PageModel): PageThumb {
    const q = m instanceof QueueModel ? m : null;
    if (q === null) {
      return new PageThumb(new ThumbFade(), false, (): void => {
      });
    }
    // `PageThumb(d.m.fade, d.geo.thumb(d.m.size, d.m.track.q) != null, d.m::poke)`;
    // the geo is `QueueGeo(env.page)`, which does not depend on the paint.
    const geo = queueGeo(this.env.page);
    return new PageThumb(q.fade, geo.thumb(q.rowsShown, q.track.q) !== null,
      (): void => q.poke());
  }
}

/** `AlbumType`: the album page. AlbumModel is an M2 port; owns nothing yet. */
export class AlbumType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }

  protected enter(m: PageModel, e: MusicEntry): void {
    // M2: `if (m.head == null) m.head = e.head`, once AlbumModel carries `head`.
    void m;
    void e;
  }
}

/** `AlbumColType`: the album column page. AlbumColModel is an M2 port. */
export class AlbumColType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `ArtistType`: the artist page. ArtistModel is an M2 port. */
export class ArtistType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `PlaylistsType`: the playlists page. PlaylistsModel is an M2 port. */
export class PlaylistsType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `ListViewType`: the generic listing page. ListViewModel is an M2 port. */
export class ListViewType extends MusicPageType<Object> {
  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M1-B: the ListView draw exposes its own chrome; draw half pending.
    void m;
    return null;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }

  protected enter(m: PageModel, e: MusicEntry): void {
    // M2: `if (m.head == null) m.head = e.head`, once ListViewModel carries `head`.
    void m;
    void e;
  }
}

/** `HistoryType`: the history page. HistoryModel is an M2 port. */
export class HistoryType extends MusicPageType<Object> {
  private readonly chrome_: Chrome;

  constructor(types: MusicTypes, chrome: Chrome) {
    super(types);
    this.chrome_ = chrome;
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome {
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `SettingsType`: the settings page. SettingsModel/SettingsId are M2 ports. */
export class SettingsType extends PageType<Object> {
  /** Per-page chrome, by settings id. Plain field: one frame pump redraws. */
  chromes: Map<number, Chrome> = new Map<number, Chrome>();

  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M2: `chromes.getValue(m.id)`, once SettingsModel/SettingsId land.
    void m;
    return null;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }

  pivotOf(pm: PageModel | null): [PivotPage, Chrome | null] | null {
    const p = super.pivotOf(pm);
    if (p === null) {
      return null;
    }
    return p[1] !== null && p[1].count > 0 ? p : null;
  }
}

/** `EqType`: the equalizer page. EqModel/EqId/EqPane are M2 ports. */
export class EqType extends PageType<Object> {
  /** Per-page chrome, by eq id. */
  chromes: Map<number, Chrome> = new Map<number, Chrome>();
  /** Per-pane eq state, by eq id. */
  panes: Map<number, Object> = new Map<number, Object>();

  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M2: `chromes.getValue(m.id)`, once EqModel/EqId land.
    void m;
    return null;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `RescanType`: the rescan page. RescanModel is an M2 port. */
export class RescanType extends PageType<Object> {
  /** The rescan chrome, or null before the host supplies it. */
  chrome_: Chrome | null = null;

  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M2/M1-B: the host supplies the rescan chrome before the page shows; draw
    // half pending, so this degrades to null rather than throwing.
    void m;
    return this.chrome_;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `ArtBrowseType`: the artwork browse page. ArtBrowseModel is an M2 port. */
export class ArtBrowseType extends PageType<Object> {
  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M1-B: the ArtBrowse draw exposes its own chrome; draw half pending.
    void m;
    return null;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/** `ArtPickType`: the artwork pick page. ArtPickModel is an M2 port. */
export class ArtPickType extends PageType<Object> {
  constructor(types: MusicTypes) {
    super(types);
  }

  protected of(pm: PageModel | null): PageModel | null {
    void pm;
    return null;
  }

  protected draw(m: PageModel): Object | null {
    void m;
    return null;
  }

  chrome(m: PageModel): Chrome | null {
    // M1-B: the ArtPick none chrome; draw half pending.
    void m;
    return null;
  }

  side(m: PageModel): PagePaint | null {
    void m;
    return null;
  }

  thumb(m: PageModel): PageThumb {
    void m;
    return new PageThumb(new ThumbFade(), false, (): void => {
    });
  }
}

/**
 * `MusicChromes`: the fixed chrome per page kind.
 *
 * The Android factory built these from `rememberChrome`/`rememberAlbumChrome`/
 * `rememberArtistChrome`; those builders are not ported yet, so the host hands
 * the chromes in here.
 */
export class MusicChromes {
  readonly hub: Chrome;
  readonly search: Chrome;
  readonly queue: Chrome;
  readonly album: Chrome;
  readonly artist: Chrome;
  readonly playlists: Chrome;
  readonly history: Chrome;

  constructor(hub: Chrome, search: Chrome, queue: Chrome, album: Chrome, artist: Chrome,
    playlists: Chrome, history: Chrome) {
    this.hub = hub;
    this.search = search;
    this.queue = queue;
    this.album = album;
    this.artist = artist;
    this.playlists = playlists;
    this.history = history;
  }
}

/**
 * `MusicTypes`: the registry owner. `music` lists the in-stack music page types;
 * `all` adds the settings/eq/rescan/art pages. Lookups walk the lists in order
 * and return the first type that owns the model.
 */
export class MusicTypes {
  env: MusicEnv;
  homeItem: (word: string) => number;
  readonly chromes: MusicChromes;

  readonly hub: HubType;
  readonly playlists: PlaylistsType;
  readonly music: MusicPageType<Object>[];
  readonly settings: SettingsType;
  readonly eq: EqType;
  readonly rescan: RescanType;
  readonly artBrowse: ArtBrowseType;
  readonly artPick: ArtPickType;
  readonly all: PageType<Object>[];

  constructor(env: MusicEnv, homeItem: (word: string) => number, chromes: MusicChromes) {
    this.env = env;
    this.homeItem = homeItem;
    this.chromes = chromes;
    this.hub = new HubType(this, chromes.hub, chromes.search);
    this.playlists = new PlaylistsType(this, chromes.playlists);
    const queue = new QueueType(this, chromes.queue);
    const album = new AlbumType(this, chromes.album);
    const albumCol = new AlbumColType(this, chromes.album);
    const artist = new ArtistType(this, chromes.artist);
    const listView = new ListViewType(this);
    const history = new HistoryType(this, chromes.history);
    this.music = [this.hub, queue, album, albumCol, artist, this.playlists, listView, history];
    this.settings = new SettingsType(this);
    this.eq = new EqType(this);
    this.rescan = new RescanType(this);
    this.artBrowse = new ArtBrowseType(this);
    this.artPick = new ArtPickType(this);
    this.all = this.music.slice();
    this.all.push(this.settings, this.eq, this.rescan, this.artBrowse, this.artPick);
  }

  /** `of`: the first type owning the model, or null. */
  of(pm: PageModel | null): PageType<Object> | null {
    for (const t of this.all) {
      if (t.owns(pm)) {
        return t;
      }
    }
    return null;
  }

  /** `musicOf`: the first in-stack music type owning the model, or null. */
  musicOf(pm: PageModel | null): MusicPageType<Object> | null {
    for (const t of this.music) {
      if (t.owns(pm)) {
        return t;
      }
    }
    return null;
  }

  chrome(pm: PageModel | null): Chrome | null {
    const t = this.of(pm);
    return t === null ? null : t.chromeOf(pm);
  }

  side(pm: PageModel | null): PagePaint | null {
    const t = this.of(pm);
    return t === null ? null : t.sideOf(pm);
  }

  thumb(pm: PageModel | null): PageThumb | null {
    const t = this.of(pm);
    return t === null ? null : t.thumbOf(pm);
  }

  pivot(pm: PageModel | null): [PivotPage, Chrome | null] | null {
    const t = this.of(pm);
    return t === null ? null : t.pivotOf(pm);
  }

  back(pm: PageModel | null): boolean {
    const t = this.of(pm);
    return t !== null && t.backOf(pm);
  }

  /** `enter`: run the in-stack entry hook for the model. */
  enter(pm: PageModel | null, e: MusicEntry): void {
    const t = this.musicOf(pm);
    if (t !== null) {
      t.enterOf(pm, e);
    }
  }

  /** `retain`: tell every type to drop draws for models that left the stack. */
  retain(models: PageModels): void {
    for (const t of this.all) {
      t.retain(models);
    }
  }
}

/**
 * `musicTypes`: the plain factory corresponding to Android's
 * `rememberMusicTypes`. The Compose remember/state wrapper is gone; the host
 * calls this once per environment change. Chrome builders are not ported yet,
 * so the chromes are supplied by the caller.
 */
export function musicTypes(env: MusicEnv, homeItem: (word: string) => number,
  chromes: MusicChromes): MusicTypes {
  return new MusicTypes(env, homeItem, chromes);
}
