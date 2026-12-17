import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { OnlineHttp } from './Http';

export interface LyricQuery {
  track: string;
  artist: string;
  album: string;
  durationMs: number;
}

export interface OnlineLyric {
  text: string;
  synced: boolean;
  source: string;
}

interface CacheEntry {
  at: number;
  lyric: OnlineLyric | null;
}

/** LRCLIB /api/get with metadata verification and a seven-day disk cache. */
export class Lrclib {
  private static readonly BASE: string = 'https://lrclib.net/api/get';
  private static readonly NEGATIVE_TTL_MS: number = 7 * 24 * 60 * 60 * 1000;
  private static readonly MATCH_SECONDS: number = 2;
  private readonly http: OnlineHttp;
  private readonly cacheDir: string;
  private readonly inflight: Map<string, Promise<OnlineLyric | null>> = new Map<string, Promise<OnlineLyric | null>>();

  constructor(ctx: common.Context, http: OnlineHttp) {
    this.http = http;
    this.cacheDir = `${ctx.filesDir}/online-lyrics`;
  }

  async get(q: LyricQuery): Promise<OnlineLyric | null> {
    if (q.track.trim().length === 0 || q.artist.trim().length === 0) {
      return null;
    }
    const key = this.key(q);
    const cached = this.readCache(key);
    if (cached !== undefined) {
      return cached;
    }
    const prior = this.inflight.get(key);
    if (prior !== undefined) {
      return prior;
    }
    const job = this.fetch(q).then((v: OnlineLyric | null): OnlineLyric | null => {
      this.writeCache(key, { at: Date.now(), lyric: v });
      return v;
    }).finally(() => {
      this.inflight.delete(key);
    });
    this.inflight.set(key, job);
    return job;
  }

  private async fetch(q: LyricQuery): Promise<OnlineLyric | null> {
    const params: string[] = [
      `track_name=${encodeURIComponent(q.track.trim())}`,
      `artist_name=${encodeURIComponent(q.artist.trim())}`,
    ];
    if (q.album.trim().length > 0) {
      params.push(`album_name=${encodeURIComponent(q.album.trim())}`);
    }
    if (q.durationMs > 0) {
      params.push(`duration=${Math.round(q.durationMs / 1000)}`);
    }
    const headers = new Map<string, string>();
    headers.set('Accept', 'application/json');
    headers.set('X-User-Agent', 'FunePlayer-HarmonyOS/1.0');
    const r = await this.http.get(`${Lrclib.BASE}?${params.join('&')}`, headers);
    if (r.code === 404) {
      return null;
    }
    if (r.code < 200 || r.code >= 300) {
      throw new Error(`LRCLIB HTTP ${r.code}`);
    }
    const j = JSON.parse(r.text) as Record<string, Object>;
    const title = String(j['trackName'] ?? j['name'] ?? '');
    const artist = String(j['artistName'] ?? '');
    const duration = Number(j['duration'] ?? 0);
    if (fold(title) !== fold(q.track) || fold(artist) !== fold(q.artist) || (q.durationMs > 0 && duration > 0
      && Math.abs(duration - q.durationMs / 1000) > Lrclib.MATCH_SECONDS)) {
      return null;
    }
    if (j['instrumental'] === true) {
      return null;
    }
    const synced = typeof j['syncedLyrics'] === 'string' ? j['syncedLyrics'].trim() : '';
    if (synced.length > 0) {
      return { text: synced, synced: true, source: 'lrclib' };
    }
    const plain = typeof j['plainLyrics'] === 'string' ? j['plainLyrics'].trim() : '';
    return plain.length > 0 ? { text: plain, synced: false, source: 'lrclib' } : null;
  }

  private key(q: LyricQuery): string {
    const value = `${fold(q.track)}\n${fold(q.artist)}\n${fold(q.album)}\n${Math.round(q.durationMs / 1000)}`;
    let h = 0x811C9DC5;
    for (let i = 0; i < value.length; i++) {
      h = Math.imul(h ^ value.charCodeAt(i), 0x01000193) >>> 0;
    }
    return h.toString(16);
  }

  private readCache(key: string): OnlineLyric | null | undefined {
    try {
      const path = `${this.cacheDir}/${key}.json`;
      if (!fileIo.accessSync(path)) {
        return undefined;
      }
      const entry = JSON.parse(fileIo.readTextSync(path)) as CacheEntry;
      if (Date.now() - entry.at > Lrclib.NEGATIVE_TTL_MS) {
        return undefined;
      }
      return entry.lyric;
    } catch (e) {
      return undefined;
    }
  }

  private writeCache(key: string, entry: CacheEntry): void {
    try {
      fileIo.mkdirSync(this.cacheDir);
    } catch (e) {
      // The directory already exists.
    }
    try {
      const path = `${this.cacheDir}/${key}.json`;
      const temp = `${path}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(entry));
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, path);
    } catch (e) {
      // Online lyrics remain usable if the optional cache cannot be written.
    }
  }
}

function fold(s: string): string {
  return s.normalize('NFKC').trim().toLocaleLowerCase().replace(/\s+/g, ' ');
}
