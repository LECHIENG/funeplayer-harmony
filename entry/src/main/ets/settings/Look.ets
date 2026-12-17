// Ported 1:1 from ui/src/main/kotlin/net/seilent/funeplayer/ui/settings/Look.kt
// (GPL-3.0-or-later).
//
// What this file is. The app-side "look" block: the seventeen settings that decide
// how the app draws itself (accent hue, accent on/off, clock, battery percent,
// status volume, quickplay, screen lock, saver mode, saver lyrics scene, saver
// blur, keep-on while charging, keep-on while playing, nav bar, gestures,
// background, lyrics style, no-synced lyrics), the `Clock` enum, the key names
// those settings are stored under, the word each enum prints, and `of()`, which
// reads a map of stored words back into a `Look`.
//
// What is still missing, and why. Nothing in the port reads a `Look` yet: the
// settings store (`SettingsActs.kt`) is not ported, so `of()` has no caller, and
// the `display` / `screens` / `power` pivots — whose rows read `look` — are still
// not built. This slice lands the type so those three pivots can.
//
// Fidelity notes.
//   * `enum class Clock(val word: String)` is a plain int enum plus `clockWord(c)`
//     and `CLOCKS`: an ArkTS enum cannot carry a constructor property, and
//     `Clock.entries` is the declaration-order list `CLOCKS`. The same holds for
//     the four kit enums, whose `entries` are `SAVERS` / `KEEP_CHARGES` /
//     `LYRICS_STYLES` / `NO_SYNCEDS`.
//   * The four `word()` overloads (`m.name.lowercase()`) become four named
//     functions over name tables, because ArkTS has no function overloading. The
//     names are the Kotlin constant names lowercased, in declaration order.
//   * The companion object becomes `static` members on `Look`, so `Look.ACCENT_OFF`
//     and `Look.of(...)` read the same as in Kotlin. `private fun onOff` and the
//     word lookups are module-level functions.
//   * `String.toIntOrNull()` is `intOrNull`: an optional sign and digits only,
//     inside the Int range, or null — the same acceptance as Kotlin's, not
//     `parseInt`'s, which would also read a prefix.
//   * `copy(saver = ..., saverLyrics = ..., saverBlur = ...)` is a full
//     constructor call with those three fields replaced.

import { Accent } from '../kit/Accent';
import { LyricsStyle, NoSynced } from '../kit/screens/music/nowplaying/LyricsForm';
import { KeepCharge, SaverMode } from '../kit/screens/saver/SaverGate';
import { Offered } from './SettingsModel';

const ON: string = 'on';
const OFF: string = 'off';
const BLACK: string = 'black';
const GRAY: string = 'gray';

const CLOCK_WORD: string[] = ['24h', '12h', 'off'];
const SAVER_NAMES: string[] = ['off', 'on', 'charge'];
const KEEP_CHARGE_NAMES: string[] = ['off', 'any', 'ac', 'wireless', 'dock'];
const LYRICS_STYLE_NAMES: string[] = ['text', 'mv'];
const NO_SYNCED_NAMES: string[] = ['saver', 'text'];

/** `Clock`: how the status clock reads. */
export enum Clock {
  H24,
  H12,
  Off,
}

/** `Clock.entries`, in declaration order. */
export const CLOCKS: Clock[] = [Clock.H24, Clock.H12, Clock.Off];
/** `SaverMode.entries`, in declaration order. */
export const SAVERS: SaverMode[] = [SaverMode.Off, SaverMode.On, SaverMode.Charge];
/** `KeepCharge.entries`, in declaration order. */
export const KEEP_CHARGES: KeepCharge[] =
  [KeepCharge.Off, KeepCharge.Any, KeepCharge.Ac, KeepCharge.Wireless, KeepCharge.Dock];
/** `LyricsStyle.entries`, in declaration order. */
export const LYRICS_STYLES: LyricsStyle[] = [LyricsStyle.Text, LyricsStyle.Mv];
/** `NoSynced.entries`, in declaration order. */
export const NO_SYNCEDS: NoSynced[] = [NoSynced.Saver, NoSynced.Text];

/** `Clock.word`. */
export function clockWord(c: Clock): string {
  return CLOCK_WORD[c];
}

/** `Look.word(m: SaverMode)` (Look.kt:61). */
export function saverWord(m: SaverMode): string {
  return SAVER_NAMES[m];
}

/** `Look.word(c: KeepCharge)` (Look.kt:63). */
export function keepChargeWord(c: KeepCharge): string {
  return KEEP_CHARGE_NAMES[c];
}

/** `Look.word(s: LyricsStyle)` (Look.kt:65). */
export function lyricsStyleWord(s: LyricsStyle): string {
  return LYRICS_STYLE_NAMES[s];
}

/** `Look.word(n: NoSynced)` (Look.kt:67). */
export function noSyncedWord(n: NoSynced): string {
  return NO_SYNCED_NAMES[n];
}

/** `Look.onOff(word)` (Look.kt:96-100). */
function onOff(word: string | undefined): boolean | null {
  if (word === ON) {
    return true;
  }
  if (word === OFF) {
    return false;
  }
  return null;
}

/** `String.toIntOrNull()`. */
function intOrNull(s: string | undefined): number | null {
  if (s === undefined || s.length === 0) {
    return null;
  }
  let k: number = 0;
  const first: number = s.charCodeAt(0);
  if (first === 45 || first === 43) {
    k = 1;
  }
  if (k >= s.length) {
    return null;
  }
  for (let i = k; i < s.length; i++) {
    const c: number = s.charCodeAt(i);
    if (c < 48 || c > 57) {
      return null;
    }
  }
  const n: number = Number(s);
  if (n < -2147483648 || n > 2147483647) {
    return null;
  }
  return n;
}

/** `entries.firstOrNull { wordOf(it) == word } ?: fallback`. */
function byWord<T>(list: T[], wordOf: (v: T) => string, word: string | undefined,
  fallback: T): T {
  if (word !== undefined) {
    for (let i = 0; i < list.length; i++) {
      if (wordOf(list[i]) === word) {
        return list[i];
      }
    }
  }
  return fallback;
}

/** `Look`: the seventeen app-side look settings. */
export class Look {
  readonly accentHue: number;
  readonly accentOff: boolean;
  readonly clock: Clock;
  readonly percent: boolean;
  readonly volume: boolean;
  readonly quickplay: boolean;
  readonly lock: boolean;
  readonly saver: SaverMode;
  readonly saverLyrics: boolean;
  readonly saverBlur: boolean;
  readonly keepCharge: KeepCharge;
  readonly keepPlaying: boolean;
  readonly navBar: boolean;
  readonly gestures: boolean;
  readonly black: boolean;
  readonly lyricsStyle: LyricsStyle;
  readonly noSynced: NoSynced;

  constructor(accentHue: number = Accent.defaultHue, accentOff: boolean = true,
    clock: Clock = Clock.H24, percent: boolean = false, volume: boolean = false,
    quickplay: boolean = true, lock: boolean = false, saver: SaverMode = SaverMode.On,
    saverLyrics: boolean = false, saverBlur: boolean = false,
    keepCharge: KeepCharge = KeepCharge.Off, keepPlaying: boolean = false, navBar: boolean = true,
    gestures: boolean = false, black: boolean = true,
    lyricsStyle: LyricsStyle = LyricsStyle.Text, noSynced: NoSynced = NoSynced.Saver) {
    this.accentHue = accentHue;
    this.accentOff = accentOff;
    this.clock = clock;
    this.percent = percent;
    this.volume = volume;
    this.quickplay = quickplay;
    this.lock = lock;
    this.saver = saver;
    this.saverLyrics = saverLyrics;
    this.saverBlur = saverBlur;
    this.keepCharge = keepCharge;
    this.keepPlaying = keepPlaying;
    this.navBar = navBar;
    this.gestures = gestures;
    this.black = black;
    this.lyricsStyle = lyricsStyle;
    this.noSynced = noSynced;
  }

  /** `offered(o)` (Look.kt:39): a build without the saver never arms it. */
  offered(o: Offered): Look {
    if (o.saver) {
      return this;
    }
    return new Look(this.accentHue, this.accentOff, this.clock, this.percent, this.volume,
      this.quickplay, this.lock, SaverMode.Off, false, false, this.keepCharge, this.keepPlaying,
      this.navBar, this.gestures, this.black, this.lyricsStyle, this.noSynced);
  }

  static readonly ACCENT_OFF: string = 'accentOff';
  static readonly ACCENT_HUE: string = 'accentHue';
  static readonly CLOCK: string = 'clock';
  static readonly BATTERY_PERCENT: string = 'batteryPercent';
  static readonly STATUS_VOLUME: string = 'statusVolume';
  static readonly QUICKPLAY: string = 'quickplay';
  static readonly SCREEN_LOCK: string = 'screenLock';
  static readonly SAVER_MODE: string = 'saverMode';
  static readonly SAVER_LYRICS_SCENE: string = 'saverLyricsScene';
  static readonly SAVER_BLUR: string = 'saverBlur';
  static readonly ON_WHILE_CHARGING: string = 'onWhileCharging';
  static readonly ON_WHILE_PLAYING: string = 'onWhilePlaying';
  static readonly NAV_BAR: string = 'navBar';
  static readonly GESTURES: string = 'gestures';
  static readonly BACKGROUND: string = 'background';
  static readonly LYRICS_STYLE: string = 'lyricsStyle';
  static readonly NO_SYNCED: string = 'noSyncedLyrics';
  static readonly BACKGROUNDS: string[] = [GRAY, BLACK];

  /** `Look.of(values, saver)` (Look.kt:69-94). */
  static of(values: Map<string, string>, saver: SaverMode = SaverMode.On): Look {
    const d: Look = new Look();
    const hue: number | null = intOrNull(values.get(Look.ACCENT_HUE));
    const accentOff: boolean | null = onOff(values.get(Look.ACCENT_OFF));
    const percent: boolean | null = onOff(values.get(Look.BATTERY_PERCENT));
    const volume: boolean | null = onOff(values.get(Look.STATUS_VOLUME));
    const quickplay: boolean | null = onOff(values.get(Look.QUICKPLAY));
    const lock: boolean | null = onOff(values.get(Look.SCREEN_LOCK));
    const saverLyrics: boolean | null = onOff(values.get(Look.SAVER_LYRICS_SCENE));
    const saverBlur: boolean | null = onOff(values.get(Look.SAVER_BLUR));
    const keepPlaying: boolean | null = onOff(values.get(Look.ON_WHILE_PLAYING));
    const navBar: boolean | null = onOff(values.get(Look.NAV_BAR));
    const gestures: boolean | null = onOff(values.get(Look.GESTURES));
    const background: string | undefined = values.get(Look.BACKGROUND);
    return new Look(
      hue === null ? d.accentHue : Accent.onGrid(hue),
      accentOff === null ? d.accentOff : accentOff,
      byWord(CLOCKS, (c: Clock): string => clockWord(c), values.get(Look.CLOCK), d.clock),
      percent === null ? d.percent : percent,
      volume === null ? d.volume : volume,
      quickplay === null ? d.quickplay : quickplay,
      lock === null ? d.lock : lock,
      byWord(SAVERS, (m: SaverMode): string => saverWord(m), values.get(Look.SAVER_MODE), saver),
      saverLyrics === null ? d.saverLyrics : saverLyrics,
      saverBlur === null ? d.saverBlur : saverBlur,
      byWord(KEEP_CHARGES, (c: KeepCharge): string => keepChargeWord(c),
        values.get(Look.ON_WHILE_CHARGING), d.keepCharge),
      keepPlaying === null ? d.keepPlaying : keepPlaying,
      navBar === null ? d.navBar : navBar,
      gestures === null ? d.gestures : gestures,
      background === BLACK ? true : (background === GRAY ? false : d.black),
      byWord(LYRICS_STYLES, (s: LyricsStyle): string => lyricsStyleWord(s),
        values.get(Look.LYRICS_STYLE), d.lyricsStyle),
      byWord(NO_SYNCEDS, (n: NoSynced): string => noSyncedWord(n), values.get(Look.NO_SYNCED),
        d.noSynced));
  }
}
