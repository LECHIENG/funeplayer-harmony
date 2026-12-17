// PlayPrefs (through / resume) and the saved queue state, on disk.
//
// The original keeps these in the engine's files directory: `play` is the
// SetPlay block (core.cpp save_play) and the queue state is the `kStateFile` /
// `kQueueFile` pair restored on boot by `Core::restore`.

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Listing, PlayPrefs, PlayThrough, ResumeMode } from '../api/Library';

/** The persisted queue state: ids, slot, shuffle / repeat flags, position. */
export class SavedPlayState {
  readonly ids: number[];
  readonly index: number;
  readonly shuffle: boolean;
  readonly repeat: number;
  readonly posMs: number;

  constructor(ids: number[], index: number, shuffle: boolean, repeat: number, posMs: number) {
    this.ids = ids;
    this.index = index;
    this.shuffle = shuffle;
    this.repeat = repeat;
    this.posMs = posMs;
  }
}

export class PlayStore {
  private prefsPath: string = '';
  private statePath: string = '';

  open(ctx: common.Context): void {
    this.prefsPath = `${ctx.filesDir}/play.json`;
    this.statePath = `${ctx.filesDir}/playstate.json`;
  }

  loadPrefs(): PlayPrefs | null {
    try {
      if (this.prefsPath.length === 0 || !fileIo.accessSync(this.prefsPath)) {
        return null;
      }
      const root = JSON.parse(fileIo.readTextSync(this.prefsPath)) as Record<string, Object>;
      const th = Number(root['through'] ?? PlayThrough.Off);
      const re = Number(root['resume'] ?? ResumeMode.Position);
      const through: PlayThrough = th >= 0 && th <= PlayThrough.Library
        ? th as PlayThrough : PlayThrough.Off;
      const resume: ResumeMode = re >= 0 && re <= ResumeMode.Position
        ? re as ResumeMode : ResumeMode.Position;
      const lk = Number(root['listKind'] ?? -1);
      const li = Number(root['listId'] ?? 0);
      let list: Listing | null = null;
      if (lk === Listing.FAVORITES) {
        list = Listing.favorites();
      } else if (lk === Listing.PLAYLIST_TRACKS) {
        list = Listing.playlistTracks(li);
      }
      return new PlayPrefs(through, list, resume);
    } catch (e) {
      return null;
    }
  }

  savePrefs(p: PlayPrefs): void {
    this.writeAtomic(this.prefsPath,
      JSON.stringify({ through: p.through, resume: p.resume,
        listKind: p.list === null ? -1 : p.list.kind, listId: p.list === null ? 0 : p.list.id }));
  }

  loadState(): SavedPlayState | null {
    try {
      if (this.statePath.length === 0 || !fileIo.accessSync(this.statePath)) {
        return null;
      }
      const root = JSON.parse(fileIo.readTextSync(this.statePath)) as Record<string, Object>;
      const rawIds = root['ids'] as Object[] | undefined;
      if (rawIds === undefined || rawIds.length === 0) {
        return null;
      }
      const ids: number[] = [];
      for (let i = 0; i < rawIds.length; i++) {
        ids.push(Number(rawIds[i]));
      }
      return new SavedPlayState(ids, Number(root['index'] ?? 0), root['shuffle'] === true,
        Number(root['repeat'] ?? 0), Number(root['posMs'] ?? 0));
    } catch (e) {
      return null;
    }
  }

  saveState(st: SavedPlayState): void {
    this.writeAtomic(this.statePath, JSON.stringify({
      ids: st.ids,
      index: st.index,
      shuffle: st.shuffle,
      repeat: st.repeat,
      posMs: st.posMs,
    }));
  }

  clearState(): void {
    try {
      if (this.statePath.length > 0 && fileIo.accessSync(this.statePath)) {
        fileIo.unlinkSync(this.statePath);
      }
    } catch (e) {
      // Nothing to clear.
    }
  }

  private writeAtomic(path: string, text: string): void {
    if (path.length === 0) {
      return;
    }
    try {
      const temp = `${path}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, path);
    } catch (e) {
      // A failed write leaves the previous file in force.
    }
  }
}