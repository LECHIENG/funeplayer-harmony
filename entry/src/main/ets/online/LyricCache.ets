// M21-4: on-disk lyric cache for online sources — add / read / remove / clear.
// Each source keeps its own directory under filesDir (`lyric-cache/<source>`)
// with one JSON file per query key, mirroring the engine's lyricPut/lyricDel
// store while remaining inspectable and clearable from the settings side.

import { fileIo } from '@kit.CoreFileKit';
import { LyricQuery, OnlineLyric } from './Lrclib';

interface CacheDoc {
  text: string;
  synced: boolean;
  source: string;
  at: number;
}

function hashKey(s: string): string {
  let h = 5381;
  for (let i = 0; i < s.length; i++) {
    h = (((h << 5) + h) ^ s.charCodeAt(i)) | 0;
  }
  return (h >>> 0).toString(16);
}

export function lyricCacheKey(q: LyricQuery): string {
  return hashKey(`${q.track.toLowerCase()}|${q.artist.toLowerCase()}|${q.album.toLowerCase()}|${Math.round(q.durationMs)}`);
}

export class LyricCache {
  readonly dir: string;
  private readonly source: string;
  hits: number = 0;
  writes: number = 0;
  deletes: number = 0;

  constructor(filesDir: string, source: string) {
    this.source = source;
    this.dir = `${filesDir}/lyric-cache/${source}`;
  }

  private ensureDir(): void {
    // mkdirSync is single-level here, so create each missing ancestor.
    const parts = this.dir.split('/');
    let cur = '';
    for (let i = 0; i < parts.length; i++) {
      if (parts[i].length === 0) {
        if (i === 0) {
          cur = '/';
        }
        continue;
      }
      cur = cur.length <= 1 ? cur + parts[i] : cur + '/' + parts[i];
      try {
        if (!fileIo.accessSync(cur)) {
          fileIo.mkdirSync(cur);
        }
      } catch (e) {
        // exists or not creatable; add() will report failure by not writing
      }
    }
  }

  pathFor(q: LyricQuery): string {
    return `${this.dir}/${lyricCacheKey(q)}.json`;
  }

  /** `add`: store a found lyric (replaces an existing entry for the query). */
  add(q: LyricQuery, lyric: OnlineLyric): void {
    this.ensureDir();
    const doc: CacheDoc = { text: lyric.text, synced: lyric.synced, source: lyric.source, at: Date.now() };
    const path = this.pathFor(q);
    const tmp = `${path}.tmp`;
    try {
      const f = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, JSON.stringify(doc));
      fileIo.closeSync(f);
      fileIo.renameSync(tmp, path);
      this.writes++;
    } catch (e) {
      try {
        fileIo.unlinkSync(tmp);
      } catch (ignored) {
        // nothing to clean
      }
    }
  }

  get(q: LyricQuery): OnlineLyric | null {
    const path = this.pathFor(q);
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const doc = JSON.parse(fileIo.readTextSync(path)) as CacheDoc;
      if (typeof doc.text !== 'string' || doc.text.length === 0) {
        return null;
      }
      this.hits++;
      return { text: doc.text, synced: doc.synced === true, source: doc.source || this.source };
    } catch (e) {
      return null;
    }
  }

  /** `del`: drop one cached lyric, true if a file was removed. */
  remove(q: LyricQuery): boolean {
    const path = this.pathFor(q);
    try {
      if (!fileIo.accessSync(path)) {
        return false;
      }
      fileIo.unlinkSync(path);
      this.deletes++;
      return true;
    } catch (e) {
      return false;
    }
  }

  /** `clear`: delete every entry of this source; returns how many were removed. */
  clear(): number {
    let n = 0;
    try {
      if (!fileIo.accessSync(this.dir)) {
        return 0;
      }
      const names = fileIo.listFileSync(this.dir);
      for (let i = 0; i < names.length; i++) {
        if (!names[i].endsWith('.json')) {
          continue;
        }
        try {
          fileIo.unlinkSync(`${this.dir}/${names[i]}`);
          n++;
        } catch (ignored) {
          // locked file: skip
        }
      }
    } catch (e) {
      return n;
    }
    this.deletes += n;
    return n;
  }

  count(): number {
    try {
      if (!fileIo.accessSync(this.dir)) {
        return 0;
      }
      const names = fileIo.listFileSync(this.dir);
      let n = 0;
      for (let i = 0; i < names.length; i++) {
        if (names[i].endsWith('.json')) {
          n++;
        }
      }
      return n;
    } catch (e) {
      return 0;
    }
  }
}

/** `lyricCacheSelfCheck`: add -> get -> remove -> clear round trip. */
export function lyricCacheSelfCheck(filesDir: string): string {
  const cache = new LyricCache(filesDir + '/lyric_probe', 'probe');
  cache.clear();
  const q: LyricQuery = { track: 'Probe Song', artist: 'Probe Artist', album: 'Probe Album', durationMs: 123000 };
  cache.add(q, { text: '[00:01.00]cache line', synced: true, source: 'probe' });
  const got = cache.get(q);
  const added = cache.count();
  const removed = cache.remove(q);
  const afterDel = cache.count();
  cache.add(q, { text: 'second', synced: false, source: 'probe' });
  const cleared = cache.clear();
  const ok = got !== null && got.text === '[00:01.00]cache line' && got.synced && added === 1
    && removed && afterDel === 0 && cleared === 1 && cache.count() === 0;
  return `${ok ? 'PASS' : 'FAIL'} add=${added} get=${got === null ? 0 : 1} del=${removed ? 1 : 0} clear=${cleared}`;
}