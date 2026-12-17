// Ported 1:1 from kit/screens/.../saver/SaverGate.kt (GPL-3.0-or-later).
//
// What this file is. The saver's decision half: the settings enums (`SaverMode`,
// `KeepCharge`), the two state holders (`KeepOn`, `SaverGate`) and the five
// predicates the host asks — does a charge mode match what is plugged in
// (`charges`), is the screen kept on (`keeps`), does the saver arm (`gateArms`),
// is the screen due to turn off (`offRefuses`) and when is the saver due
// (`saverDue`).
//
// What is still missing, and why. Nothing in the port calls any of this: the
// saver host half in `MusicHost.kt` (:3439, :3443, :3687-3689, :3741) is not
// ported, and nothing in the port reads the battery. This slice lands the types
// because `Look` — the settings page's `display` / `screens` / `power` pivots —
// has a `saver` and a `keepCharge` field of these types.
//
// Platform difference, in `charges`. Android's `EXTRA_PLUGGED` is a bit set
// (`BATTERY_PLUGGED_AC = 1`, `USB = 2`, `WIRELESS = 4`, `DOCK = 8`) and the
// original asks `plugged and MASK != 0`. HarmonyOS's
// `batteryInfo.BatteryPluggedType` is one plugged type at a time (`NONE = 0`,
// `AC = 1`, `USB = 2`, `WIRELESS = 3`) and has no dock type at all. So the port
// compares the value instead of masking it:
//   * `Any` keeps the original's `plugged != 0`.
//   * `Ac` / `Wireless` compare against the platform's own enum members.
//   * `Dock` has no platform member, so it is always false. That is recorded as
//     not ported, not invented: nothing on HarmonyOS reports a dock.
//
// Fidelity notes.
//   * `Long` (`offAfterMs`, the `saverDue` arguments) is a `number` here, like
//     every other millisecond value in the port.
//   * `internal val START_MS` is exported: ArkTS has no module-internal visibility.
//   * The two `data class`es are classes with `readonly` fields and defaulted
//     constructor arguments; the port does not add `equals` / `copy`, which
//     nothing here calls.

import { batteryInfo } from '@kit.BasicServicesKit';
import { Tok } from '../../../gen/Tok';

const MS_PER_S: number = 1000;

/** `START_MS`: how long the screen sits before the saver is due. */
export const START_MS: number = Math.trunc(Tok.settings_saverStart * MS_PER_S);

/** `SaverMode`: when the saver may start. */
export enum SaverMode {
  Off,
  On,
  Charge,
}

/** `KeepCharge`: which charger keeps the screen on. */
export enum KeepCharge {
  Off,
  Any,
  Ac,
  Wireless,
  Dock,
}

/** `KeepOn`: the two "keep the screen on" settings. */
export class KeepOn {
  readonly charging: KeepCharge;
  readonly playing: boolean;

  constructor(charging: KeepCharge = KeepCharge.Off, playing: boolean = false) {
    this.charging = charging;
    this.playing = playing;
  }
}

/** `SaverGate`: the saver's settings and what the host last saw. */
export class SaverGate {
  readonly mode: SaverMode;
  readonly plugged: number;
  readonly offAfterMs: number;
  readonly keepOn: KeepOn;
  readonly blur: boolean;
  readonly lyricsScene: boolean;

  constructor(mode: SaverMode = SaverMode.On, plugged: number = 0, offAfterMs: number = 0,
    keepOn: KeepOn = new KeepOn(), blur: boolean = false, lyricsScene: boolean = false) {
    this.mode = mode;
    this.plugged = plugged;
    this.offAfterMs = offAfterMs;
    this.keepOn = keepOn;
    this.blur = blur;
    this.lyricsScene = lyricsScene;
  }
}

/** `charges(c, plugged)` (SaverGate.kt:25-31). */
export function charges(c: KeepCharge, plugged: number): boolean {
  switch (c) {
    case KeepCharge.Off:
      return false;
    case KeepCharge.Any:
      return plugged !== 0;
    case KeepCharge.Ac:
      return plugged === batteryInfo.BatteryPluggedType.AC;
    case KeepCharge.Wireless:
      return plugged === batteryInfo.BatteryPluggedType.WIRELESS;
    case KeepCharge.Dock:
      return false;
    default:
      return false;
  }
}

/** `keeps(g, playing, npTop)` (SaverGate.kt:33-34). */
export function keeps(g: SaverGate, playing: boolean, npTop: boolean): boolean {
  return charges(g.keepOn.charging, g.plugged) || (g.keepOn.playing && playing && npTop);
}

/** `gateArms(g)` (SaverGate.kt:36-40). */
export function gateArms(g: SaverGate): boolean {
  switch (g.mode) {
    case SaverMode.Off:
      return false;
    case SaverMode.On:
      return true;
    case SaverMode.Charge:
      return g.plugged !== 0;
    default:
      return false;
  }
}

/** `offRefuses(g, last, due, kept)` (SaverGate.kt:42-43). */
export function offRefuses(g: SaverGate, last: number, due: number, kept: boolean): boolean {
  return !kept && g.offAfterMs !== 0 && last + g.offAfterMs <= due;
}

/** `saverDue(last, returned, playStart, landedAt)` (SaverGate.kt:45-46). */
export function saverDue(last: number, returned: number, playStart: number,
  landedAt: number): number {
  return Math.max(Math.max(last, returned), Math.max(playStart, landedAt)) + START_MS;
}
