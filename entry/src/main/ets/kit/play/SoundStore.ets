// `Core::save_sound` / `Core::load_sound` (engine/android/core.cpp:3630-3745):
// the Sound block is written to its own store next to preferences and read back
// at startup so every field survives a restart. The original writes a sealed
// binary (`kSoundFile`); the fields and their clamping are the same here, kept
// as a small JSON document `${filesDir}/sound.json`.
//
// Not persisted (same as the original): `volume` / `volumePct` / `volumeStepPct`
// — the live stream level is owned by the volume router, not the store.

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Crossfeed, Priority, ReplayGain, Sound, Tube } from '../api/Engine';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneSound';

/** `kBalanceLimit` = `settings_balanceMax / settings_balanceStep` = 10 / 0.5. */
const BALANCE_LIMIT: number = 20;

interface SoundDoc {
  gapless: boolean;
  crossfadeMs: number;
  replayGain: number;
  preampDb: number;
  crossfeed: number;
  width: number;
  tube: number;
  output: number;
  priority: number;
  volumeStep: number;
  maxVolume: number;
  powerOnVolume: number;
  balance: number;
}

export class SoundStore {
  private path: string = '';
  private temp: string = '';
  private readFailed: boolean = false;

  open(ctx: common.Context): void {
    this.path = `${ctx.filesDir}/sound.json`;
    this.temp = `${ctx.filesDir}/sound.json.tmp`;
  }

  /** `load_sound`: `null` when there is no store or it does not parse. */
  load(): Sound | null {
    if (this.path.length === 0 || !fileIo.accessSync(this.path)) {
      return null;
    }
    try {
      const text: string = fileIo.readTextSync(this.path);
      const doc: SoundDoc = JSON.parse(text) as SoundDoc;
      if (doc === null || typeof doc !== 'object') {
        return null;
      }
      const gapless: boolean = doc.gapless === true;
      const crossfadeMs: number = Math.max(0, Math.trunc(Number(doc.crossfadeMs)));
      const rgN: number = Math.trunc(Number(doc.replayGain));
      const replayGain: ReplayGain = rgN === 1 ? ReplayGain.Track
        : (rgN === 2 ? ReplayGain.Album : ReplayGain.Off);
      const preampDb: number = Number(doc.preampDb);
      const xfN: number = Math.trunc(Number(doc.crossfeed));
      const crossfeed: Crossfeed = xfN === 1 ? Crossfeed.Default
        : (xfN === 2 ? Crossfeed.ChuMoy : (xfN === 3 ? Crossfeed.JanMeier : Crossfeed.Off));
      const width: number = Math.min(Math.max(Math.trunc(Number(doc.width)), 0), 200);
      const tbN: number = Math.trunc(Number(doc.tube));
      const tube: Tube = tbN === 1 ? Tube.Low : (tbN === 2 ? Tube.Mid : (tbN === 3 ? Tube.High : Tube.Off));
      const output: number = Math.trunc(Number(doc.output));
      const prN: number = Math.trunc(Number(doc.priority));
      const priority: Priority = prN === 0 ? Priority.Newest
        : (prN === 2 ? Priority.Bluetooth : Priority.Usb);
      const volumeStep: number = Math.min(Math.max(Math.trunc(Number(doc.volumeStep)), 1), 100);
      const maxVolume: number = Math.min(Math.max(Math.trunc(Number(doc.maxVolume)), 1), 100);
      let powerOnVolume: number = Math.min(Math.max(Math.trunc(Number(doc.powerOnVolume)), 0), 100);
      powerOnVolume = Math.min(powerOnVolume, maxVolume);
      const balance: number = Math.min(Math.max(Math.trunc(Number(doc.balance)), -BALANCE_LIMIT), BALANCE_LIMIT);
      if (Number.isNaN(preampDb) || Number.isNaN(output) || output < 0 || output > 2) {
        return null;
      }
      hilog.info(DOMAIN, TAG, 'sound read: ok');
      return new Sound(gapless, crossfadeMs, replayGain, preampDb, crossfeed, width, tube, output,
        null, null, null, priority, volumeStep, maxVolume, powerOnVolume, balance);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'sound read failed: %{public}s', JSON.stringify(e));
      return null;
    }
  }

  /** `save_sound`: the current Sound block, clamped as core.cpp does on update. */
  save(s: Sound): void {
    if (this.path.length === 0 || this.readFailed) {
      return;
    }
    const maxVolume: number = Math.min(Math.max(s.maxVolume, 1), 100);
    const doc: SoundDoc = {
      gapless: s.gapless,
      crossfadeMs: Math.max(0, s.crossfadeMs),
      replayGain: s.replayGain,
      preampDb: s.preampDb,
      crossfeed: s.crossfeed,
      width: Math.min(Math.max(s.width, 0), 200),
      tube: s.tube,
      output: s.output,
      priority: s.priority,
      volumeStep: Math.min(Math.max(s.volumeStep, 1), 100),
      maxVolume: maxVolume,
      powerOnVolume: Math.min(Math.max(s.powerOnVolume, 0), maxVolume),
      balance: Math.min(Math.max(s.balance, -BALANCE_LIMIT), BALANCE_LIMIT),
    };
    const text: string = JSON.stringify(doc);
    try {
      const f: fileIo.File = fileIo.openSync(this.temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(this.temp, this.path);
      hilog.info(DOMAIN, TAG, 'sound saved');
    } catch (e) {
      this.readFailed = true;
      hilog.warn(DOMAIN, TAG, 'sound save failed: %{public}s', JSON.stringify(e));
    }
  }
}