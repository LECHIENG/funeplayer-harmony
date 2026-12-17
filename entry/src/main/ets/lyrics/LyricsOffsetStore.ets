// M21-5: per-track lyric offset persistence.
// The original's `Lyrics.setOffset(track, ms)` writes the offset into the
// engine lyric store; this port keeps the same mapping in
// `${filesDir}/lyric-offsets.json` so an adjustment survives switching tracks
// and a full restart, and is served back when that track's lyrics load.

import { fileIo } from '@kit.CoreFileKit';

export class LyricsOffsetStore {
  private readonly path: string;
  private map: Map<number, number> = new Map<number, number>();
  private dirty: boolean = false;

  constructor(filesDir: string) {
    this.path = `${filesDir}/lyric-offsets.json`;
    this.load();
  }

  private load(): void {
    try {
      if (!fileIo.accessSync(this.path)) {
        return;
      }
      const root = JSON.parse(fileIo.readTextSync(this.path)) as Record<string, Object>;
      const keys = Object.keys(root);
      for (let i = 0; i < keys.length; i++) {
        const t = Number.parseInt(keys[i], 10);
        const v = Number(root[keys[i]]);
        if (!Number.isNaN(t) && !Number.isNaN(v)) {
          this.map.set(t, Math.round(v));
        }
      }
    } catch (e) {
      this.map.clear();
    }
  }

  /** `offsetMs(track)`: the stored offset for a track, 0 when never adjusted. */
  get(track: number): number {
    const v = this.map.get(track);
    return v === undefined ? 0 : v;
  }

  has(track: number): boolean {
    return this.map.has(track);
  }

  count(): number {
    return this.map.size;
  }

  /** `setOffset(track, ms)`: store and write through to disk. */
  set(track: number, ms: number): void {
    const clean = Math.round(ms);
    if (clean === 0) {
      this.map.delete(track);
    } else {
      this.map.set(track, clean);
    }
    this.dirty = true;
    this.save();
  }

  clearTrack(track: number): boolean {
    if (!this.map.has(track)) {
      return false;
    }
    this.map.delete(track);
    this.save();
    return true;
  }

  save(): void {
    if (!this.dirty) {
      return;
    }
    const root: Record<string, number> = {};
    this.map.forEach((v: number, k: number): void => {
      root[`${k}`] = v;
    });
    try {
      const tmp = `${this.path}.tmp`;
      const f = fileIo.openSync(tmp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, JSON.stringify(root));
      fileIo.closeSync(f);
      fileIo.renameSync(tmp, this.path);
      this.dirty = false;
    } catch (e) {
      // keep in memory even if the write fails
    }
  }
}

/** `offsetSelfCheck`: set -> save -> fresh instance reads back -> zero deletes. */
export function lyricOffsetSelfCheck(filesDir: string): string {
  try {
    const dir = filesDir + '/offset_probe';
    try {
      fileIo.mkdirSync(dir);
    } catch (e) {
      // exists
    }
    const a = new LyricsOffsetStore(dir);
    a.set(101, 250);
    a.set(202, -400);
    const b = new LyricsOffsetStore(dir);
    const readBack = b.get(101) === 250 && b.get(202) === -400 && b.get(303) === 0;
    b.set(101, 0);
    const c = new LyricsOffsetStore(dir);
    const ok = readBack && c.get(101) === 0 && c.get(202) === -400;
    return `${ok ? 'PASS' : 'FAIL'} 101=${b.get(101)} 202=${b.get(202)} afterClear=${c.get(101)}`;
  } catch (e) {
    return `SETUP_FAIL ${JSON.stringify(e)}`;
  }
}