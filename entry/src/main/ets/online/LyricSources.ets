// Lyric sources: the two-source choice (`LyricSources` in the original),
// its on-disk prefs, and the NetEase lookup.

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { OnlineHttp } from './Http';
import { LyricQuery, OnlineLyric } from './Lrclib';
import { LyricCache } from './LyricCache';

export const SRC_LRCLIB = 'lrclib';
export const SRC_NETEASE = 'netease';
export const SRC_ORDER: string[] = [SRC_LRCLIB, SRC_NETEASE];

/** `LyricSources` (LyricSources.kt:3-34): lrclib defaults on, netease off. */
export class LyricSourcePrefs {
  readonly lrclib: boolean;
  readonly netease: boolean;
  readonly order: string[];

  constructor(lrclib: boolean = true, netease: boolean = false,
    order: string[] = SRC_ORDER.slice()) {
    this.lrclib = lrclib;
    this.netease = netease;
    this.order = order;
  }

  on(id: string): boolean {
    return id === SRC_LRCLIB ? this.lrclib : (id === SRC_NETEASE ? this.netease : false);
  }

  ordered(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.order.length; i++) {
      if (this.on(this.order[i])) {
        out.push(this.order[i]);
      }
    }
    return out;
  }

  /** `set(id, on)` (SecondLyrics.kt:24). */
  withSource(id: string, on: boolean): LyricSourcePrefs {
    if (id === SRC_LRCLIB) {
      return new LyricSourcePrefs(on, this.netease, this.order.slice());
    }
    if (id === SRC_NETEASE) {
      return new LyricSourcePrefs(this.lrclib, on, this.order.slice());
    }
    return this;
  }

  /** `moved(id, by)` (LyricSources.kt:17-22). */
  moved(id: string, by: number): LyricSourcePrefs {
    const i = this.order.indexOf(id);
    const j = i + by;
    if (i < 0 || j < 0 || j >= this.order.length) {
      return this;
    }
    const order = this.order.slice();
    order.splice(j, 0, order.splice(i, 1)[0]);
    return new LyricSourcePrefs(this.lrclib, this.netease, order);
  }

  /** `LyricSources.order(s)` (LyricSources.kt:29-32). */
  static parseOrder(text: string): string[] {
    const known: string[] = [];
    const parts = text.split(',');
    for (let i = 0; i < parts.length; i++) {
      const id = parts[i].trim();
      if (SRC_ORDER.indexOf(id) >= 0 && known.indexOf(id) < 0) {
        known.push(id);
      }
    }
    for (let i = 0; i < SRC_ORDER.length; i++) {
      if (known.indexOf(SRC_ORDER[i]) < 0) {
        known.push(SRC_ORDER[i]);
      }
    }
    return known;
  }

  /** The `[name, on]` pairs `SettingsInfo.sources` carries, in ORDER. */
  rows(): [string, boolean][] {
    const out: [string, boolean][] = [];
    for (let i = 0; i < SRC_ORDER.length; i++) {
      out.push([SRC_ORDER[i], this.on(SRC_ORDER[i])]);
    }
    return out;
  }
}

/** Persist the two booleans + order, as Engines.kt:96-97 does in prefs. */
export class LyricSourceStore {
  private path: string = '';

  open(ctx: common.Context): void {
    this.path = `${ctx.filesDir}/lyrics-sources.json`;
  }

  load(): LyricSourcePrefs {
    try {
      if (this.path.length === 0 || !fileIo.accessSync(this.path)) {
        return new LyricSourcePrefs();
      }
      const root = JSON.parse(fileIo.readTextSync(this.path)) as Record<string, Object>;
      const order: string[] = LyricSourcePrefs.parseOrder(String(root['order'] ?? ''));
      return new LyricSourcePrefs(root['lrclib'] !== false, root['netease'] === true, order);
    } catch (e) {
      return new LyricSourcePrefs();
    }
  }

  save(p: LyricSourcePrefs): void {
    if (this.path.length === 0) {
      return;
    }
    try {
      const temp = `${this.path}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify({
          lrclib: p.lrclib, netease: p.netease, order: p.order.join(','),
        }));
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, this.path);
    } catch (e) {
      // A failed write leaves the previous file in force.
    }
  }
}

/** NetEase lyric lookup (search by artist + title, then the lyric endpoint). */
export class Netease {
  private readonly http: OnlineHttp;
  readonly cache: LyricCache;

  constructor(http: OnlineHttp, filesDir: string = '') {
    this.http = http;
    this.cache = new LyricCache(filesDir.length > 0 ? filesDir : '/data/storage/el2/base/files', 'netease');
  }

  async get(q: LyricQuery): Promise<OnlineLyric | null> {
    const cached = this.cache.get(q);
    if (cached !== null) {
      return cached;
    }
    const headers: Map<string, string> = new Map<string, string>();
    headers.set('Accept', 'application/json');
    headers.set('Referer', 'https://music.163.com/');
    headers.set('User-Agent', 'Mozilla/5.0 (Linux; Android 13) funeplayer');
    const word = `${q.artist} ${q.track}`.trim();
    const searchUrl = 'https://music.163.com/api/search/get/web?type=1&offset=0&limit=5&s='
      + encodeURIComponent(word);
    const sr = await this.http.get(searchUrl, headers);
    if (sr.code !== 200) {
      return null;
    }
    const sroot = JSON.parse(sr.text) as Record<string, Object>;
    const result = sroot['result'] as Record<string, Object> | undefined;
    if (result === undefined) {
      return null;
    }
    const songs = result['songs'] as Record<string, Object>[] | undefined;
    if (songs === undefined || songs.length === 0) {
      return null;
    }
    let bestId = -1;
    for (let i = 0; i < songs.length; i++) {
      const s = songs[i];
      const name = String(s['name'] ?? '');
      if (name.toLowerCase() === q.track.toLowerCase()) {
        bestId = Number(s['id'] ?? -1);
        break;
      }
    }
    if (bestId < 0) {
      bestId = Number(songs[0]['id'] ?? -1);
    }
    if (bestId < 0) {
      return null;
    }
    const lyricUrl = `https://music.163.com/api/song/lyric?id=${bestId}&lv=1&kv=1&tv=-1`;
    const lr = await this.http.get(lyricUrl, headers);
    if (lr.code !== 200) {
      return null;
    }
    const lroot = JSON.parse(lr.text) as Record<string, Object>;
    const lrc = lroot['lrc'] as Record<string, Object> | undefined;
    const raw = lrc === undefined ? '' : String(lrc['lyric'] ?? '');
    const synced = raw.indexOf('[') >= 0 && raw.indexOf(']') > 0;
    const text = synced ? raw : '';
    if (text.trim().length === 0) {
      return null;
    }
    const found: OnlineLyric = { text: text, synced: true, source: SRC_NETEASE };
    this.cache.add(q, found);
    return found;
  }
}
