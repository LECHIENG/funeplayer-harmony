import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { OnlineHttp } from './Http';

/** `PhotoCredit` (wire), as the credits sheet shows it. */
export class ArtCredit {
  readonly name: string;
  readonly detail: string;
  readonly page: string;

  constructor(name: string, detail: string, page: string) {
    this.name = name;
    this.detail = detail;
    this.page = page;
  }
}

/** `ArtRow` BLOCK / REJECT (wrong artist), persisted in `artist-photo.json`. */
export class ArtBlock {
  readonly name: string;
  readonly key: string;
  readonly wrong: boolean;
  readonly at: number;

  constructor(name: string, key: string, wrong: boolean, at: number) {
    this.name = name;
    this.key = key;
    this.wrong = wrong;
    this.at = at;
  }
}

/** A picked (user-chosen) artist photo, persisted in `artist-photo.json`. */
export class ArtPick {
  readonly name: string;
  readonly key: string;
  readonly at: number;
  readonly failed: boolean;

  constructor(name: string, key: string, at: number, failed: boolean = false) {
    this.name = name;
    this.key = key;
    this.at = at;
    this.failed = failed;
  }
}

/** One photo source row (`ArtSource` / `SettingsSource`) in the settings page. */
export class ArtSource {
  readonly id: string;
  readonly label: string;
  readonly on: boolean;
  readonly key: boolean | null;

  constructor(id: string, label: string, on: boolean, key: boolean | null) {
    this.id = id;
    this.label = label;
    this.on = on;
    this.key = key;
  }
}

/** The photo now showing on Now Playing, as `artistPhoto.ref()` returns it. */
export class ArtPhotoRef {
  readonly name: string;
  readonly key: string;
  readonly source: string;
  readonly credit: string;
  readonly wrong: boolean;
  readonly picked: boolean;

  constructor(name: string, key: string, source: string, credit: string, wrong: boolean,
    picked: boolean) {
    this.name = name;
    this.key = key;
    this.source = source;
    this.credit = credit;
    this.wrong = wrong;
    this.picked = picked;
  }
}

export class ArtUsage {
  readonly photos: number;
  readonly bytes: number;

  constructor(photos: number, bytes: number) {
    this.photos = photos;
    this.bytes = bytes;
  }
}

class ArtMeta {
  readonly source: string;
  readonly credit: string;
  readonly page: string;

  constructor(source: string, credit: string, page: string) {
    this.source = source;
    this.credit = credit;
    this.page = page;
  }
}

class FetchedArt {
  readonly bytes: ArrayBuffer;
  readonly source: string;
  readonly credit: string;
  readonly page: string;

  constructor(bytes: ArrayBuffer, source: string, credit: string, page: string) {
    this.bytes = bytes;
    this.source = source;
    this.credit = credit;
    this.page = page;
  }
}

class YtChannel {
  readonly id: string;
  readonly title: string;
  readonly thumb: string;

  constructor(id: string, title: string, thumb: string) {
    this.id = id;
    this.title = title;
    this.thumb = thumb;
  }
}

export const ART_SRC_COMMONS: string = 'commons';
export const ART_SRC_DEEZER: string = 'deezer';
export const ART_SRC_FANART: string = 'fanarttv';
export const ART_SRC_YOUTUBE: string = 'youtube';

const LIST_FILE = 'artist-photo.json';
const IMG_MAX = 12 * 1024 * 1024;

/** `Sources.label` for the four photo sources this port offers. */
function sourceLabel(id: string): string {
  if (id === ART_SRC_FANART) {
    return 'fanart.tv';
  }
  return id;
}

/**
 * Artist photo source chain ported from `kit/artist` (ArtistArt / Wikimedia /
 * Deezer / FanartTv / YouTubeArt) plus `ArtBlocks` / `ArtPicks` and
 * `artistBackdrop`. The original asks the enabled sources in order and keeps
 * the first image that verifies; this port keeps the same source order,
 * attribution credit, block / wrong-artist marks and picked overrides.
 */
export class ArtistPhotoSource {
  private readonly http: OnlineHttp;
  private readonly cacheDir: string;
  private readonly pickedDir: string;
  private readonly listPath: string;
  private readonly ctx: common.Context;
  private blocked: ArtBlock[] = [];
  private picks: ArtPick[] = [];
  private sourceOrder: string[] = [];
  private sourceOn: Map<string, boolean> = new Map<string, boolean>();
  private fanartKey: string = '';
  private loaded: boolean = false;
  private current: ArtPhotoRef | null = null;

  constructor(ctx: common.Context, http: OnlineHttp) {
    this.ctx = ctx;
    this.http = http;
    // v2: the old folder holds images fetched by the removed name-search
    // YouTube path (channel banners with YouTube wordmarks); a fresh folder
    // makes existing devices pick up the MusicBrainz-relation source.
    this.cacheDir = `${ctx.filesDir}/artist-photos-v2`;
    this.pickedDir = `${ctx.filesDir}/artist-photos-picked`;
    this.listPath = `${ctx.filesDir}/${LIST_FILE}`;
    // `PlayerHost.ORDER` + the fdroid YouTube extension: fanart.tv, youtube,
    // commons, deezer. Defaults: commons + deezer on (PlayerHost.SOURCES), the
    // YouTube extension on, fanart.tv off until an API key is present.
    this.sourceOrder = [ART_SRC_FANART, ART_SRC_YOUTUBE, ART_SRC_COMMONS, ART_SRC_DEEZER];
    this.sourceOn.set(ART_SRC_FANART, false);
    this.sourceOn.set(ART_SRC_YOUTUBE, true);
    this.sourceOn.set(ART_SRC_COMMONS, true);
    this.sourceOn.set(ART_SRC_DEEZER, true);
  }

  private loadLists(): void {
    if (this.loaded) {
      return;
    }
    this.loaded = true;
    try {
      if (!fileIo.accessSync(this.listPath)) {
        return;
      }
      const text: string = fileIo.readTextSync(this.listPath);
      const root = JSON.parse(text) as Record<string, Object>;
      const bs = root['blocked'] as Object[] | undefined;
      if (bs !== undefined) {
        for (let i = 0; i < bs.length; i++) {
          const r = bs[i] as Record<string, Object>;
          this.blocked.push(new ArtBlock(String(r['name'] ?? ''), String(r['key'] ?? ''),
            r['wrong'] === true, Number(r['at'] ?? 0)));
        }
      }
      const ps = root['picks'] as Object[] | undefined;
      if (ps !== undefined) {
        for (let i = 0; i < ps.length; i++) {
          const r = ps[i] as Record<string, Object>;
          this.picks.push(new ArtPick(String(r['name'] ?? ''), String(r['key'] ?? ''),
            Number(r['at'] ?? 0), r['failed'] === true));
        }
      }
      const ord = root['order'] as Object[] | undefined;
      if (ord !== undefined && ord.length > 0) {
        const out: string[] = [];
        for (let i = 0; i < ord.length; i++) {
          const id = String(ord[i]);
          if (id.length > 0 && out.indexOf(id) < 0) {
            out.push(id);
          }
        }
        for (let i = 0; i < this.sourceOrder.length; i++) {
          const id = this.sourceOrder[i];
          if (out.indexOf(id) < 0) {
            out.push(id);
          }
        }
        this.sourceOrder = out;
      }
      const on = root['on'] as Object[] | undefined;
      if (on !== undefined) {
        for (let i = 0; i < this.sourceOrder.length; i++) {
          this.sourceOn.set(this.sourceOrder[i], false);
        }
        for (let i = 0; i < on.length; i++) {
          this.sourceOn.set(String(on[i]), true);
        }
      }
      const fk = root['fanartKey'];
      if (fk !== undefined && fk !== null) {
        this.fanartKey = String(fk).trim();
      }
    } catch (e) {
      this.blocked = [];
      this.picks = [];
    }
  }

  private saveLists(): void {
    this.loadLists();
    try {
      const on: string[] = [];
      for (let i = 0; i < this.sourceOrder.length; i++) {
        const id = this.sourceOrder[i];
        if (this.sourceOn.get(id) === true) {
          on.push(id);
        }
      }
      const text = JSON.stringify({
        blocked: this.blocked, picks: this.picks, order: this.sourceOrder, on: on,
        fanartKey: this.fanartKey,
      });
      const temp = `${this.listPath}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, this.listPath);
    } catch (e) {
      // A failed list write leaves the previous lists in force.
    }
  }

  /** `state().rows` + `photoSources`: the four source rows in stored order. */
  sources(): ArtSource[] {
    this.loadLists();
    const out: ArtSource[] = [];
    for (let i = 0; i < this.sourceOrder.length; i++) {
      const id = this.sourceOrder[i];
      let key: boolean | null = null;
      if (id === ART_SRC_FANART) {
        key = this.fanartKey.length > 0;
      }
      out.push(new ArtSource(id, sourceLabel(id), this.sourceOn.get(id) === true, key));
    }
    return out;
  }

  /** `setSources(order, on)` for one source toggle. */
  setSourceOn(id: string, on: boolean): void {
    this.loadLists();
    if (this.sourceOrder.indexOf(id) < 0) {
      return;
    }
    this.sourceOn.set(id, on);
    this.saveLists();
  }

  /** `moveSource(id, by)`. */
  moveSource(id: string, by: number): void {
    this.loadLists();
    const i = this.sourceOrder.indexOf(id);
    const j = i + by;
    if (i < 0 || j < 0 || j >= this.sourceOrder.length) {
      return;
    }
    const out: string[] = this.sourceOrder.slice();
    out.splice(i, 1);
    out.splice(j, 0, id);
    this.sourceOrder = out;
    this.saveLists();
  }

  setFanartKey(key: string): void {
    this.loadLists();
    this.fanartKey = key.trim();
    this.saveLists();
  }

  /** `clear(source)`: drop one source's cached images. */
  clearSource(id: string): void {
    const dir = `${this.cacheDir}/${id}`;
    this.clearAny(dir);
    if (this.current !== null && this.current.source === id) {
      this.current = null;
    }
  }

  /** `ref()`: the photo now on Now Playing. */
  ref(): ArtPhotoRef | null {
    return this.current;
  }

  /** `credits()`: attribution rows for every source this build offers. */
  credits(): ArtCredit[] {
    return [
      new ArtCredit('commons', 'Wikipedia / Wikimedia Commons, CC BY-SA 4.0', 'https://commons.wikimedia.org/'),
      new ArtCredit('deezer', 'Deezer artist images', 'https://www.deezer.com/'),
      new ArtCredit('fanart.tv', 'Fanart.tv artist artwork', 'https://www.fanart.tv/'),
      new ArtCredit('youtube', 'YouTube channel images', 'https://www.youtube.com/'),
    ];
  }

  /** `usage()`: photos and bytes held in the on-disk cache. */
  usage(): ArtUsage {
    const u = this.usageOf(this.cacheDir);
    return u;
  }

  private usageOf(dir: string): ArtUsage {
    let photos = 0;
    let bytes = 0;
    try {
      if (!fileIo.accessSync(dir)) {
        return new ArtUsage(0, 0);
      }
      const names = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const path = `${dir}/${names[i]}`;
        try {
          if (fileIo.statSync(path).isDirectory()) {
            const sub = this.usageOf(path);
            photos += sub.photos;
            bytes += sub.bytes;
            continue;
          }
          if (names[i].endsWith('.img')) {
            photos++;
            bytes += fileIo.statSync(path).size;
          }
        } catch (e) {
          // A file that vanished between list and stat is not counted.
        }
      }
    } catch (e) {
      return new ArtUsage(0, 0);
    }
    return new ArtUsage(photos, bytes);
  }

  /** `clear(null)`: drop every cached artist photo. */
  clear(): void {
    this.clearAny(this.cacheDir);
    this.current = null;
  }

  private clearAny(dir: string): void {
    try {
      if (!fileIo.accessSync(dir)) {
        return;
      }
      const names = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const path = `${dir}/${names[i]}`;
        try {
          if (fileIo.statSync(path).isDirectory()) {
            this.clearAny(path);
          } else if (names[i].endsWith('.img') || names[i].endsWith('.tmp')
            || names[i].endsWith('.json')) {
            fileIo.unlinkSync(path);
          }
        } catch (e) {
          // A file that cannot be removed stays in the cache.
        }
      }
    } catch (e) {
      // No cache directory: nothing to clear.
    }
  }

  /** `block(ref, wrong)`: stop showing this photo / this artist's photos. */
  blockCurrent(wrong: boolean): ArtBlock | null {
    this.loadLists();
    const r = this.current;
    if (r === null) {
      return null;
    }
    for (let i = 0; i < this.blocked.length; i++) {
      const b = this.blocked[i];
      if (b.key === r.key && b.wrong === wrong) {
        return b;
      }
    }
    const b = new ArtBlock(r.name, r.key, wrong, Date.now());
    this.blocked.push(b);
    this.saveLists();
    this.current = null;
    return b;
  }

  blockedList(): ArtBlock[] {
    this.loadLists();
    return this.blocked.slice();
  }

  picksList(): ArtPick[] {
    this.loadLists();
    return this.picks.slice();
  }

  blockedCount(): number {
    this.loadLists();
    return this.blocked.length;
  }

  pickedCount(): number {
    this.loadLists();
    return this.picks.length;
  }

  /** `p.unblock(...)`: remove one blocked / rejected row. */
  unblock(key: string, wrong: boolean): void {
    this.loadLists();
    const out: ArtBlock[] = [];
    for (let i = 0; i < this.blocked.length; i++) {
      const b = this.blocked[i];
      if (!(b.key === key && b.wrong === wrong)) {
        out.push(b);
      }
    }
    this.blocked = out;
    this.saveLists();
    if (this.current !== null && this.current.key === key) {
      this.current = null;
    }
  }

  /** `p.undoPick(row)`: drop a picked image and its override file. */
  undoPick(key: string): void {
    this.loadLists();
    const out: ArtPick[] = [];
    for (let i = 0; i < this.picks.length; i++) {
      if (this.picks[i].key !== key) {
        out.push(this.picks[i]);
      }
    }
    this.picks = out;
    this.saveLists();
    try {
      const path = `${this.pickedDir}/${key}.img`;
      if (fileIo.accessSync(path)) {
        fileIo.unlinkSync(path);
      }
    } catch (e) {
      // The override file was already gone.
    }
    if (this.current !== null && this.current.key === key) {
      this.current = null;
    }
  }

  /** `p.tryAgain(row)`: retry a failed pick's lookup. */
  tryAgain(key: string): void {
    this.loadLists();
    for (let i = 0; i < this.picks.length; i++) {
      const p = this.picks[i];
      if (p.key === key) {
        this.picks[i] = new ArtPick(p.name, p.key, p.at, false);
      }
    }
    this.saveLists();
  }

  /** `p.pick(...)`: store the user's chosen image for this artist. */
  setPicked(artist: string, data: ArrayBuffer): boolean {
    this.loadLists();
    const name = artist.trim();
    if (name.length === 0 || data.byteLength < 256 || data.byteLength > IMG_MAX) {
      return false;
    }
    const key = this.key(name);
    try {
      try {
        fileIo.mkdirSync(this.pickedDir);
      } catch (e) {
        // The directory already exists.
      }
      const temp = `${this.pickedDir}/${key}.img.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, data);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, `${this.pickedDir}/${key}.img`);
    } catch (e) {
      return false;
    }
    let found = false;
    for (let i = 0; i < this.picks.length; i++) {
      if (this.picks[i].key === key) {
        this.picks[i] = new ArtPick(name, key, Date.now(), false);
        found = true;
      }
    }
    if (!found) {
      this.picks.push(new ArtPick(name, key, Date.now(), false));
    }
    const out: ArtBlock[] = [];
    for (let i = 0; i < this.blocked.length; i++) {
      if (this.blocked[i].key !== key) {
        out.push(this.blocked[i]);
      }
    }
    this.blocked = out;
    this.saveLists();
    return true;
  }

  private isBlocked(key: string): boolean {
    for (let i = 0; i < this.blocked.length; i++) {
      if (this.blocked[i].key === key) {
        return true;
      }
    }
    return false;
  }

  private pickOf(key: string): ArtPick | null {
    for (let i = 0; i < this.picks.length; i++) {
      if (this.picks[i].key === key) {
        return this.picks[i];
      }
    }
    return null;
  }

  /** `Photos.bytes(ref)` with the source chain: picked, cached, then fetch. */
  async bytes(artist: string): Promise<ArrayBuffer | null> {
    this.loadLists();
    const name = artist.trim();
    if (name.length === 0) {
      return null;
    }
    const key = this.key(name);
    const pick = this.pickOf(key);
    if (pick !== null && !pick.failed) {
      const picked = this.read(`${this.pickedDir}/${key}.img`);
      if (picked !== null) {
        this.current = new ArtPhotoRef(name, key, 'pick', 'picked image', false, true);
        return picked;
      }
    }
    if (this.isBlocked(key)) {
      this.current = null;
      return null;
    }
    const cached = this.cachedOf(name, key);
    if (cached !== null) {
      return cached.bytes;
    }
    let order: string[] = [];
    for (let i = 0; i < this.sourceOrder.length; i++) {
      const id = this.sourceOrder[i];
      if (this.sourceOn.get(id) === true) {
        order.push(id);
      }
    }
    for (let i = 0; i < order.length; i++) {
      const id = order[i];
      let got: FetchedArt | null = null;
      try {
        got = await this.fetchFrom(id, name);
      } catch (e) {
        got = null;
      }
      if (got !== null) {
        this.write(`${this.cacheDir}/${id}/${key}.img`, got.bytes);
        this.writeMeta(`${this.cacheDir}/${id}/${key}.json`,
          new ArtMeta(got.source, got.credit, got.page));
        this.current = new ArtPhotoRef(name, key, got.source, got.credit, false, false);
        return got.bytes;
      }
    }
    this.current = null;
    return null;
  }

  private cachedOf(name: string, key: string): FetchedArt | null {
    for (let i = 0; i < this.sourceOrder.length; i++) {
      const id = this.sourceOrder[i];
      if (this.sourceOn.get(id) !== true) {
        continue;
      }
      const img = this.read(`${this.cacheDir}/${id}/${key}.img`);
      if (img === null) {
        continue;
      }
      const meta = this.readMeta(`${this.cacheDir}/${id}/${key}.json`, id);
      this.current = new ArtPhotoRef(name, key, meta.source, meta.credit, false, false);
      return new FetchedArt(img, meta.source, meta.credit, meta.page);
    }
    const legacy = this.read(`${this.cacheDir}/${key}.img`);
    if (legacy !== null) {
      this.current = new ArtPhotoRef(name, key, ART_SRC_COMMONS, 'Wikimedia Commons', false, false);
      return new FetchedArt(legacy, ART_SRC_COMMONS, 'Wikimedia Commons', 'https://commons.wikimedia.org/');
    }
    return null;
  }

  private readMeta(path: string, id: string): ArtMeta {
    try {
      if (fileIo.accessSync(path)) {
        const r = JSON.parse(fileIo.readTextSync(path)) as Record<string, Object>;
        return new ArtMeta(id, String(r['credit'] ?? sourceLabel(id)), String(r['page'] ?? ''));
      }
    } catch (e) {
      // Fall back to the source label.
    }
    return new ArtMeta(id, sourceLabel(id), '');
  }

  private writeMeta(path: string, meta: ArtMeta): void {
    try {
      const dir = path.substring(0, path.lastIndexOf('/'));
      try {
        fileIo.mkdirSync(dir);
      } catch (e) {
        // Directory exists.
      }
      const f = fileIo.openSync(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify({ source: meta.source, credit: meta.credit,
          page: meta.page }));
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      // Metadata is optional for drawing.
    }
  }

  private async fetchFrom(id: string, name: string): Promise<FetchedArt | null> {
    if (id === ART_SRC_COMMONS) {
      return this.fetchCommons(name);
    }
    if (id === ART_SRC_DEEZER) {
      return this.fetchDeezer(name);
    }
    if (id === ART_SRC_FANART) {
      return this.fetchFanart(name);
    }
    if (id === ART_SRC_YOUTUBE) {
      return this.fetchYoutube(name);
    }
    return null;
  }

  /** Wikimedia / Wikipedia page image (the commons candidate chain). */
  private async fetchCommons(name: string): Promise<FetchedArt | null> {
    const url = 'https://en.wikipedia.org/w/api.php?action=query&format=json&prop=pageimages'
      + '&piprop=thumbnail&pithumbsize=1000&redirects=1&titles=' + encodeURIComponent(name);
    const h = new Map<string, string>();
    h.set('Accept', 'application/json');
    const response = await this.http.get(url, h);
    if (response.code !== 200) {
      return null;
    }
    const root = JSON.parse(response.text) as Record<string, Object>;
    const query = root['query'] as Record<string, Object>;
    const pages = query['pages'] as Record<string, Object>;
    const ids = Object.keys(pages);
    if (ids.length === 0) {
      return null;
    }
    const page = pages[ids[0]] as Record<string, Object>;
    if (page['missing'] !== undefined) {
      return null;
    }
    const thumbnail = page['thumbnail'] as Record<string, Object> | undefined;
    if (thumbnail === undefined) {
      return null;
    }
    const imageUrl = String(thumbnail['source'] ?? '');
    if (!imageUrl.startsWith('https://')) {
      return null;
    }
    const bytes = await this.download(imageUrl, new Map<string, string>());
    if (bytes === null) {
      return null;
    }
    return new FetchedArt(bytes, ART_SRC_COMMONS, 'Wikipedia, CC BY-SA 4.0',
      'https://en.wikipedia.org/wiki/' + encodeURIComponent(name.replace(/ /g, '_')));
  }

  /** `Deezer.candidates(name)`: exact folded match, most fans first, picture_xl. */
  private async fetchDeezer(name: string): Promise<FetchedArt | null> {
    const url = 'https://api.deezer.com/search/artist?q=' + encodeURIComponent(name);
    const response = await this.http.get(url);
    if (response.code !== 200) {
      return null;
    }
    const root = JSON.parse(response.text) as Record<string, Object>;
    const data = root['data'] as Object[] | undefined;
    if (data === undefined) {
      return null;
    }
    let bestId = '';
    let bestUrl = '';
    let bestFans = -1;
    const want = fold(name);
    for (let i = 0; i < data.length; i++) {
      const a = data[i] as Record<string, Object>;
      const an = String(a['name'] ?? '');
      if (fold(an) !== want) {
        continue;
      }
      const fans = Number(a['nb_fan'] ?? 0);
      const pic = String(a['picture_xl'] ?? '');
      if (pic.startsWith('http') && !pic.includes('/artist//') && fans > bestFans) {
        bestFans = fans;
        bestId = String(a['id'] ?? '');
        bestUrl = pic;
      }
    }
    if (bestUrl.length === 0) {
      return null;
    }
    const bytes = await this.download(bestUrl, new Map<string, string>());
    if (bytes === null) {
      return null;
    }
    return new FetchedArt(bytes, ART_SRC_DEEZER, 'Deezer',
      bestId.length > 0 ? `https://www.deezer.com/artist/${bestId}` : 'https://www.deezer.com/');
  }

  /** `FanartTv.candidates(mbid)`: requires the API key and a MusicBrainz id. */
  private async fetchFanart(name: string): Promise<FetchedArt | null> {
    if (this.fanartKey.length === 0) {
      return null;
    }
    const mb = await this.http.get('https://musicbrainz.org/ws/2/artist/?query=artist%3A'
      + encodeURIComponent(name) + '&fmt=json&limit=1');
    if (mb.code !== 200) {
      return null;
    }
    const mr = JSON.parse(mb.text) as Record<string, Object>;
    const artists = mr['artists'] as Object[] | undefined;
    if (artists === undefined || artists.length === 0) {
      return null;
    }
    const mbid = String((artists[0] as Record<string, Object>)['id'] ?? '');
    if (mbid.length === 0) {
      return null;
    }
    const fr = await this.http.get(`https://webservice.fanart.tv/v3/music/${mbid}?api_key=`
      + encodeURIComponent(this.fanartKey));
    if (fr.code !== 200) {
      return null;
    }
    const root = JSON.parse(fr.text) as Record<string, Object>;
    const kinds: string[] = ['artistthumb', 'artistbackground'];
    for (let k = 0; k < kinds.length; k++) {
      const list = root[kinds[k]] as Object[] | undefined;
      if (list === undefined || list.length === 0) {
        continue;
      }
      const first = list[0] as Record<string, Object>;
      const img = String(first['url'] ?? '');
      if (!img.startsWith('http')) {
        continue;
      }
      const bytes = await this.download(img, new Map<string, string>());
      if (bytes !== null) {
        return new FetchedArt(bytes, ART_SRC_FANART, 'Fanart.tv',
          `https://www.fanart.tv/music/${mbid}`);
      }
    }
    return null;
  }

  /**
   * `YouTubeArt` extension (original): only an official channel linked from the
   * artist's MusicBrainz url-rels is used, then its page `og:image` is taken.
   * Searching YouTube by name (what this port used to do) picked up unrelated
   * channel avatars/banners carrying YouTube wordmarks; the original never does
   * that on the automatic path (search is only used by the manual picker).
   */
  private async fetchYoutube(name: string): Promise<FetchedArt | null> {
    const mb = await this.http.get('https://musicbrainz.org/ws/2/artist/?query=artist%3A'
      + encodeURIComponent(name) + '&fmt=json&limit=1');
    if (mb.code !== 200) {
      return null;
    }
    const mbr = JSON.parse(mb.text) as Record<string, Object>;
    const artists = mbr['artists'] as Object[] | undefined;
    if (artists === undefined || artists.length === 0) {
      return null;
    }
    const mbid = String((artists[0] as Record<string, Object>)['id'] ?? '');
    if (mbid.length === 0) {
      return null;
    }
    const rel = await this.http.get(`https://musicbrainz.org/ws/2/artist/${mbid}?inc=url-rels&fmt=json`);
    if (rel.code !== 200) {
      return null;
    }
    const rr = JSON.parse(rel.text) as Record<string, Object>;
    const rels = rr['relations'] as Object[] | undefined;
    if (rels === undefined) {
      return null;
    }
    const urls: string[] = [];
    for (let i = 0; i < rels.length; i++) {
      const r = rels[i] as Record<string, Object>;
      if (String(r['type'] ?? '') !== 'youtube') {
        continue;
      }
      const res = r['url'] as Record<string, Object> | undefined;
      const u = res === undefined ? '' : String(res['resource'] ?? '');
      if ((u.includes('/channel/') || u.includes('/@') || u.includes('/c/') || u.includes('/user/'))
        && (u.includes('youtube.com') || u.includes('youtu.be'))) {
        urls.push(u);
      }
    }
    urls.sort((a: string, b: string): number => (a.includes('/channel/') ? 0 : 1) - (b.includes('/channel/') ? 0 : 1));
    const h = new Map<string, string>();
    h.set('Accept-Language', 'en-US,en;q=0.9');
    for (let i = 0; i < urls.length; i++) {
      const page = await this.http.get(urls[i], h);
      if (page.code !== 200) {
        continue;
      }
      const html = page.text;
      const ogAt = html.indexOf('property="og:image"');
      if (ogAt < 0) {
        continue;
      }
      const contentAt = html.indexOf('content="', ogAt);
      if (contentAt < 0) {
        continue;
      }
      const start = contentAt + 9;
      const end = html.indexOf('"', start);
      if (end <= start) {
        continue;
      }
      const img = html.substring(start, end).replace(/&amp;/g, '&');
      const bytes = await this.download(img, new Map<string, string>());
      if (bytes !== null) {
        return new FetchedArt(bytes, ART_SRC_YOUTUBE, 'YouTube', urls[i]);
      }
    }
    return null;
  }

  private async download(url: string, headers: Map<string, string>): Promise<ArrayBuffer | null> {
    const r = await this.http.getBytes(url, headers);
    if (r.code !== 200 || r.bytes.byteLength < 256 || r.bytes.byteLength > IMG_MAX) {
      return null;
    }
    return r.bytes;
  }

  private key(name: string): string {
    const normalized = name.normalize('NFKC').trim().toLocaleLowerCase();
    let hash = 0x811C9DC5;
    for (let i = 0; i < normalized.length; i++) {
      hash = Math.imul(hash ^ normalized.charCodeAt(i), 0x01000193) >>> 0;
    }
    return hash.toString(16);
  }

  private read(path: string): ArrayBuffer | null {
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const size = fileIo.statSync(path).size;
      if (size < 256 || size > IMG_MAX) {
        return null;
      }
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
      try {
        const data = new ArrayBuffer(size);
        fileIo.readSync(f.fd, data);
        return data;
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      return null;
    }
  }

  private write(path: string, data: ArrayBuffer): void {
    try {
      const dir = path.substring(0, path.lastIndexOf('/'));
      try {
        fileIo.mkdirSync(dir);
      } catch (e) {
        // The directory already exists.
      }
      const temp = `${path}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, data);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, path);
    } catch (e) {
      // A failed cache write does not invalidate the downloaded image.
    }
  }
}

function fold(s: string): string {
  return s.normalize('NFKC').trim().toLocaleLowerCase().replace(/\s+/g, ' ');
}