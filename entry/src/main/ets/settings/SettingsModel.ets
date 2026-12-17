// Ported 1:1 from ui/src/main/kotlin/net/seilent/funeplayer/ui/settings/SettingsModel.kt
// and ui/src/main/kotlin/net/seilent/funeplayer/ui/settings/AppOffers.kt
// (GPL-3.0-or-later) — slices 1-6: the `output`, `system`, `library`, `display`,
// `screens` and `power` pivots.
//
// What this file is. The app-side settings catalog: the words, the step lists and
// the row table the settings page shows. The kit side (`kit/screens/music/settings/
// SettingsModel.ets`) owns the row type and the page; this file owns which rows a
// pivot has, and the app state each row reads.
//
// What is ported here, and what is not. `settingRows` builds eight lists; this
// file ports seven of them — `output` (SettingsModel.kt:559-569), `effects`
// (SettingsModel.kt:570-582), `system` (SettingsModel.kt:623-631), `library`
// (SettingsModel.kt:583-589), `display` (SettingsModel.kt:591-597), `screens`
// (SettingsModel.kt:598-615) and `power` (SettingsModel.kt:616-621) — together with
// everything they read: the step lists, `choice`, the row builders and the
// `SettingsInfo` fields they touch. The last list — `connect` — is not ported yet,
// so the map they live in has seven entries and the
// original's own `takeIf { it.isNotEmpty() }` drops the pivots that have no rows.
// That is the original's behaviour for a pivot that has no rows, not a shortcut.
// The host hands `output` and `effects` a default `sound` block (see below), so
// both pivots carry their `sound` rows on this build.
//
//   * `info.sound` is the engine's playback preference block (`Sound`). This port's
//     player has no such block — it drives one `AVPlayer` and the platform stream
//     volume — so the host owns the block: it starts from the original's own default
//     (`pages/Index.ets`'s `SOUND_DEFAULTS`) and the rows that read `sound` show it.
//     A pick and `rows.set` write it back in-process through `soundWithPick` /
//     `soundWithBalance` (the original's `Sound.withPick`, SettingsModel.kt:658-669,
//     and `st.sound.value.copy(balance = b)`, SettingsActs.kt:824-828); the engine
//     update `st.update(then)` is not ported, so nothing is persisted and nothing
//     reaches the player.
//     The `Sound` / `Outputs` types themselves are ported in `kit/api/Engine.ets`.
//   * `info.eq` / `info.correction` are the engine's EQ and headphone-correction
//     profile names. This port has no EQ, so the host passes what the original
//     passes when there is no source — `eqValue(EqView())` (SettingsActs.kt:241-242
//     with `noEq`), which is `eqProfileText` of the default `EqView`, i.e. its key
//     `EQ_OFF` = `off` (EqView.kt:30-31, ui/eq/EngineEq.kt:56). Both rows are
//     `SettingKind.Info` rows, so tapping them only logs here.
//   * `info.usbAsk` is the host's USB permission offer; there is none here.
//   * `outputs.dop` is what the DAC reported about DoP; `Outputs()` has null.
//   * `info.scrobble` is the scrobbling view (`ScrobbleView`, ported in
//     `kit/api/Library.ets`). This port has no `Scrobbling` store, so the host
//     passes what the original passes when there is no source — `noView`
//     (SettingsActs.kt:187): every flag false, no user, no note. `sc.appKey` is
//     therefore false and the `last.fm` row is not built; `listenbrainz` is built
//     unconditionally and reads `off`.
//   * `info.lyrics` is whether the online lyrics fetch is on. This port has no
//     lyric fetch, so the host owns the flag: it starts false — the original's own
//     `noFetch` (SettingsActs.kt:188, read at :244) — the `lyrics online` row reads
//     it and a pick writes it back in-process (`l.setFetch(i == 1)`,
//     SettingsActs.kt:781). Nothing persists it and no fetcher reads it.
//   * `info.version` is the app's own version name (`BuildConfig.VERSION_NAME` in
//     the original); the host reads it from the bundle.
//   * `info.sources`, `info.madeUp`, `info.homeHeld` and `info.homeOffered` are the
//     lyric-source list, the made-up-library mode and the home-role facts. The port
//     has none of them, so they stay at the original's own defaults: no sources
//     (`noSources`, SettingsActs.kt:189), no `madeUp`, and both home facts false,
//     which is what leaves the `default home` row out.
//   * `info.scanning` / `info.notRead` are the library's scan progress
//     (`ScanProgress`, ported in `kit/api/Library.ets`). This port's library has no
//     automatic scan — `LocalLibrary.scan()` is permanently idle — so the host reads
//     `false` / `0` from that flow.
//   * `info.songs` is the library's song count. The original reads
//     `l.view(gen).page(Listing.Songs, 0, 0).total` inside an effect that returns
//     early while `gen <= 0` (SettingsActs.kt:254-266), so before the library's
//     first generation the row reads empty. This port has no such gate — `viewAt`
//     never throws, and `hubState.songs` / `QueueModel.loaded` read the same fact
//     without it — so the host passes the real total.
//   * `info.modes` is the player's play-through / resume preference block
//     (`PlayPrefs`). This port's player has no modes store, so the host owns the
//     block: it starts from the original's own default (`PlayPrefs()` — `through`
//     `Off`, no list, `resume` `Position`) and the two rows read it. A pick writes
//     it back in-process through `pickedThrough` / `pickedResume` (the original's
//     `pick` arms, SettingsActs.kt:790-799, which call `m.set(prefs.copy(…))`);
//     the host persists it through `PlayStore` and the player reads it
//     (`setPrefs` / `throughFn`). `PlayThrough.Playlist` opens `throughSheet`
//     (the original's `lists(m)` chooser) and plays through favourites or a
//     playlist.
//     The `PlayPrefs` / `PlayThrough` / `ResumeMode` types themselves are ported in
//     `kit/api/Library.ets`.
//   * `info.folders` is the library's roots as the folders sheet shows them (the
//     host's `folders(roots)`, SettingsActs.kt:161). The `library folders` row has
//     an empty value and does not read it; `foldersSheet` does. This port's
//     library has no roots — `LocalLibrary.roots()` is always empty — so the list
//     is always empty here.
//   * `info.look` is the app's look block (`Look`, ported in `settings/Look.ets`).
//     The port has no settings store, so the host passes the original's own default
//     `Look()` — accent off, 24h clock, no battery percent, no status volume, black
//     background. `accentRow` then builds its row from that: the swatch is white
//     (`Accent.color(hue, off)`), and the row's `at` is 0.
//   * `info.photo` / `info.lockRow` / `info.dreamRow` / `info.navRow` /
//     `info.gestureRow` / `info.photoSources` / `info.blocked` / `info.cache` /
//     `info.picked` / `info.hidden` / `info.homeEntries` are the `screens` pivot's
//     guards. The port has no photo sources, no Android screen saver, no nav-bar or
//     gesture settings and no hidden-app / home-entry lists, so they stay at the
//     original's own defaults (false, empty, null, 0) — except `photo`, which the
//     host owns as a flag: it starts false — the original's own `noFetch`
//     (SettingsActs.kt:188, read at :245) — the `artist photo` row reads it and a
//     pick writes it back in-process (`p.setOn(i == 1)`, SettingsActs.kt:782).
//     With `photo` true, `photoRows` still builds nothing (`photoSources` is empty
//     and `picked` is 0) while the `takeIf { info.photo }` `clear cache` row
//     (SettingsModel.kt:608) is built, its value empty because `cache` is null.
//     The other three `takeIf` rows are not built either.
//   * `info.sleepLeft` / `info.sleep` / `info.dock` / `info.card` are the `power`
//     pivot's inputs. The host reads `sleepLeft` from the player's real state
//     (`sleepLeftMinutes(state.sleepAtNanos, now)`, SettingsActs.kt:196-211).
//     `sleep` is `player.caps.sleep == true` (SettingsActs.kt:302); this port's
//     player has no `caps`, but it does have the timer `caps.sleep` reports
//     (`Player.sleep(minutes)`), so the host passes true and the `sleep timer`
//     row is built; its sheet is `sleepSheet`. `dock` is the
//     platform fact that offers the `Dock` word (SettingsActs.kt:306,
//     `SDK_INT >= TIRAMISU`); this port has no dock, so it is false and
//     `chargeWords` filters `Dock` out. `card` is read by the about sheet only
//     (SettingsModel.kt:908) and stays null.
//   * `withheldRows` / `markedRows` (SettingsModel.kt:433-441) are ported, and
//     `settingRows` marks the rows they name (`:632-635`). The port has no
//     `AppOffers` store, so `offered` is always the default — everything offered —
//     and no row is ever marked on this build. `withheldOpen`
//     (SettingsActs.kt:807-815) is not ported: nothing here is ever withheld.
//
// Fidelity notes.
//   * `SettingKey` is a string enum whose values are the Kotlin constant names, so
//     `row.key` is exactly `key.name`. Only the keys the seven ported lists use are
//     ported.
//   * `choice` has two overloads in Kotlin; ArkTS has none, so the pairs form is
//     `choicePair`. `STYLES` / `NO_SYNCED` are the pairs form.
//   * `Pair<Output, String>` becomes a `[number, string]` tuple: `Output` is the
//     port's int enum and so is `Priority`. `List<Pair<String, Boolean>>` (the
//     lyric sources) becomes a `[string, boolean]` tuple list.
//   * `Ink.white` (`net.seilent.funekit.kit.Ink`) is the port's `Ink.WHITE` from
//     `kit/np/NpDraw.ets`: the same opaque white, under the port's name.
//   * `PlayThrough` / `ResumeMode` are the port's int enums in the Kotlin
//     declaration order, so `it.through.ordinal` is the value itself.
//   * `sizeText`'s `String.format(Locale.ROOT, "%.1f mb", …)` is
//     `toFixed(1) + " mb"`: both print one decimal with a `.` point and no
//     grouping, and both round a tie away from zero. `SettingsUse.bytes` (`Long`)
//     is a `number`.
//   * `Map<String, SettingKey>` (`PHOTO_KEYS`) is a `Map<string, SettingKey>`.
//   * `SleepLeft.minutes` (kit/core/SleepLeft.kt:6) is `sleepMinutes` here;
//     `nextDropMs` (:8) belongs to the host's ticker and is not ported.
//   * `sleepLeftMs(at, now)` builds a state with only `sleepAtNanos`, as the
//     original's `PlayerState(sleepAtNanos = at)` does, so the `sleepEnd` branch
//     of `PlayState.sleepLeftMs` is deliberately not taken.

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Format, Output, PlayState } from '../kit/play/Engine';
import { Crossfeed, Outputs, Priority, ReplayGain, Sound, Tube } from '../kit/api/Engine';
import {
  PlayPrefs, PlayThrough, ResumeMode, ScrobbleService, ScrobbleView,
} from '../kit/api/Library';
import { Accent } from '../kit/Accent';
import { Lang } from '../kit/text/Lang';
import { Ink } from '../kit/np/NpDraw';
import {
  RowPivot, SettingFlag, SettingKind, SettingRow, SettingSheet,
} from '../kit/screens/music/settings/SettingsModel';
import { MenuForm } from '../kit/Menu';
import { songsLabel } from '../kit/screens/music/hub/HubMap';
import { LyricsStyle, NoSynced } from '../kit/screens/music/nowplaying/LyricsForm';
import { KeepCharge, SaverMode } from '../kit/screens/saver/SaverGate';
import { Tok } from '../gen/Tok';
import {
  CLOCKS, Clock, KEEP_CHARGES, Look, SAVERS, clockWord, keepChargeWord, lyricsStyleWord,
  noSyncedWord, saverWord,
} from './Look';

/** The eight pivot names (SettingsModel.kt:42-55), in the order the strip lists them. */
export const OUTPUT: string = 'output';
export const EFFECTS: string = 'effects';
export const LIBRARY: string = 'library';
export const DISPLAY: string = 'display';
export const SCREENS: string = 'screens';
export const SYSTEM: string = 'system';
export const POWER: string = 'power';

const CONNECT: string = 'connect';
const NO_OUTPUT: string = 'no audio output';
const NONE: string = 'none';
const ON: string = 'on';
export const OFF: string = 'off';
const SIGN_IN: string = 'sign in';
const SIGN_OUT: string = 'sign out';
const SCANNING: string = 'scanning';
const NOT_READ: string = 'not read';
const PLAYLIST: string = 'playlist';
const ART_CREDITS: string = 'art credits';
const CLEAR_CACHE: string = 'clear cache';
const HIDDEN_APPS: string = 'hidden apps';
const HOME_ENTRIES: string = 'home entries';
const LYRICS_STYLE: string = 'lyrics style';
const BLOCKED: string = 'blocked';
const PICKED: string = 'picked';
const NO_KEY: string = 'no key';
const DOMAIN: number = 0x0F0F;
const TAG: string = 'FunePrefs';
/** How many `settingRows` builds report what the marking found, and how many have. */
const MARKED_PROBE_BUILDS: number = 6;
let markedProbe: number = 0;
const MB: number = 1000000;
/** `MIN` / `SLEEP` (SettingsModel.kt:105-106). */
const MIN: string = 'min';
const SLEEP: string = 'sleep timer';
/** `BITS16` / `BITS24` / `CARD` (SettingsModel.kt:111-113). */
const BITS16: number = 16;
const BITS24: number = 24;
const CARD: string = 'card';
/**
 * `MIB` / `MB_HALF` / `GB_MB` / `TENTH` / `TENTH_HALF` / `TENTHS`
 * (SettingsModel.kt:114-120): the storage card's size words.
 */
const MIB: number = 1048576;
const MB_HALF: number = 500000;
const GB_MB: number = 1000;
const TENTH: number = 100000000;
const TENTH_HALF: number = 50000000;
const TENTHS: number = 10;
/** `SleepLeft.MINUTE_MS` (kit/core/SleepLeft.kt:4). */
const MINUTE_MS: number = 60000;
const CENTER: string = 'center';
const LAST: string = 'last';
const MIC_OFF_NOTE: string = 'microphone off';
const MADE_OFF: string = 'off';
const MADE_MAIN: string = 'main';
const MADE_HUGE: string = 'huge';
/** `MOVE_UP` / `MOVE_DOWN` (SettingsModel.kt:151-152). */
export const MOVE_UP: string = 'move up';
export const MOVE_DOWN: string = 'move down';

const PIVOT_NAMES: string[] =
  [OUTPUT, EFFECTS, LIBRARY, DISPLAY, SCREENS, POWER, CONNECT, SYSTEM];

const OUTPUTS: Array<[number, string]> =
  [[Output.SYSTEM, 'android'], [Output.BIT_PERFECT, 'bit perfect'], [Output.USB, 'usb direct']];
const PRIORITIES: Array<[number, string]> =
  [[Priority.Newest, 'newest'], [Priority.Usb, 'usb dac'], [Priority.Bluetooth, 'bluetooth']];
const DOP_WORDS: string[] = ['dop', 'pcm'];
const MADE_UP: string[] = [MADE_OFF, MADE_MAIN, MADE_HUGE];
const FETCH_WORDS: string[] = [OFF, ON];
const THROUGH_WORDS: string[] = [OFF, 'folders', 'albums', PLAYLIST, 'library'];
const RESUME_WORDS: string[] = [OFF, 'track', 'position'];
/** `WIDTH_OFF` … `WIDTH_200` / `WIDTHS` (SettingsModel.kt:121-128). */
const WIDTH_OFF: number = 100;
const WIDTH_50: number = 50;
const WIDTH_75: number = 75;
const WIDTH_125: number = 125;
const WIDTH_150: number = 150;
const WIDTH_200: number = 200;
const WIDTHS: number[] = [WIDTH_OFF, WIDTH_50, WIDTH_75, WIDTH_125, WIDTH_150, WIDTH_200];
/** `CROSSFEEDS` / `TUBES` / `GAINS` (SettingsModel.kt:129-131). */
const CROSSFEEDS: Array<[number, string]> =
  [[Crossfeed.Off, OFF], [Crossfeed.Default, 'default'], [Crossfeed.ChuMoy, 'chu moy'],
    [Crossfeed.JanMeier, 'jan meier']];
const TUBES: Array<[number, string]> =
  [[Tube.Off, OFF], [Tube.Low, 'low'], [Tube.Mid, 'mid'], [Tube.High, 'high']];
const GAINS: Array<[number, string]> =
  [[ReplayGain.Off, OFF], [ReplayGain.Track, 'track'], [ReplayGain.Album, 'album']];
/** `SOURCE_SHOWS` (SettingsModel.kt:137). */
const SOURCE_SHOWS: string[] = [OFF, ON, NO_KEY];
/** `SAVER_WORDS` (SettingsModel.kt:138). */
const SAVER_WORDS: string[] = SAVERS.map((m: SaverMode): string => saverWord(m));
/** `STYLES` (SettingsModel.kt:142). */
const STYLES: Array<[number, string]> =
  [[LyricsStyle.Text, 'text'], [LyricsStyle.Mv, 'static mv']];
/** `NO_SYNCED` (SettingsModel.kt:143). */
const NO_SYNCED: Array<[number, string]> = [[NoSynced.Saver, 'saver'], [NoSynced.Text, 'text']];
/** `CLOCK_WORDS` (SettingsModel.kt:141). */
const CLOCK_WORDS: string[] = CLOCKS.map((c: Clock): string => clockWord(c));
/** Language row: English keeps the original labels; 中文 switches the UI. */
const LANGUAGE_WORDS: string[] = ['English', '中文'];
/** `accentHues` (SettingsModel.kt:145). */
export const accentHues: number[] = [];
for (let i = 0; i < Math.trunc(Tok.accent_hueCount); i++) {
  accentHues.push(i * Math.trunc(Tok.accent_hueStep));
}
/** `ACCENT_WORDS` (SettingsModel.kt:146). */
const ACCENT_WORDS: string[] = [OFF];
for (let i = 0; i < accentHues.length; i++) {
  ACCENT_WORDS.push(accentHues[i].toString());
}

/**
 * `SettingKey` (SettingsModel.kt:244-302), reduced to the keys the `output`,
 * `system`, `library`, `display` and `screens` lists build rows with. The values
 * are the Kotlin names, which is what `key.name` wrote into the row.
 */
export enum SettingKey {
  Output = 'Output',
  UsbDac = 'UsbDac',
  Priority = 'Priority',
  VolumeStep = 'VolumeStep',
  MaxVolume = 'MaxVolume',
  PowerOnVolume = 'PowerOnVolume',
  Balance = 'Balance',
  DsdOutput = 'DsdOutput',
  SampleRate = 'SampleRate',
  Correction = 'Correction',
  Eq = 'Eq',
  Crossfeed = 'Crossfeed',
  Tube = 'Tube',
  Width = 'Width',
  ReplayGain = 'ReplayGain',
  XFade = 'XFade',
  Folders = 'Folders',
  Rescan = 'Rescan',
  PlayThrough = 'PlayThrough',
  Resume = 'Resume',
  Background = 'Background',
  Accent = 'Accent',
  Clock = 'Clock',
  BatteryPercent = 'BatteryPercent',
  StatusVolume = 'StatusVolume',
  Language = 'Language',
  DefaultHome = 'DefaultHome',
  LastFm = 'LastFm',
  ListenBrainz = 'ListenBrainz',
  LyricsOnline = 'LyricsOnline',
  LyricsSource1 = 'LyricsSource1',
  LyricsSource2 = 'LyricsSource2',
  MadeUp = 'MadeUp',
  About = 'About',
  ArtistPhoto = 'ArtistPhoto',
  ArtCredits = 'ArtCredits',
  Quickplay = 'Quickplay',
  ScreenLock = 'ScreenLock',
  Saver = 'Saver',
  NavBar = 'NavBar',
  Gestures = 'Gestures',
  PhotoCommons = 'PhotoCommons',
  PhotoDeezer = 'PhotoDeezer',
  PhotoFanartTv = 'PhotoFanartTv',
  PhotoYouTube = 'PhotoYouTube',
  ArtBlocked = 'ArtBlocked',
  ClearCache = 'ClearCache',
  ArtPicked = 'ArtPicked',
  SaverBlur = 'SaverBlur',
  SaverLyricsScene = 'SaverLyricsScene',
  ScreenSaver = 'ScreenSaver',
  LyricsStyle = 'LyricsStyle',
  NoSynced = 'NoSynced',
  HiddenApps = 'HiddenApps',
  HomeEntries = 'HomeEntries',
  OnWhileCharging = 'OnWhileCharging',
  OnWhilePlaying = 'OnWhilePlaying',
  Sleep = 'Sleep',
}

/** `SOURCE_KEYS` (SettingsModel.kt:304): the key each lyric source row takes. */
export const SOURCE_KEYS: SettingKey[] = [SettingKey.LyricsSource1, SettingKey.LyricsSource2];

/** `sourceWords(at, size)` (SettingsModel.kt:306). */
export function sourceWords(at: number, size: number): string[] {
  const out: string[] = [OFF, ON];
  if (at > 0) {
    out.push(MOVE_UP);
  }
  if (at < size - 1) {
    out.push(MOVE_DOWN);
  }
  return out;
}

/** `unread(info)` (SettingsModel.kt:468). */
function unread(info: SettingsInfo): string {
  return `${info.notRead} ${NOT_READ}`;
}

/** `rescanValue(info)` (SettingsModel.kt:470-475). */
export function rescanValue(info: SettingsInfo): string {
  if (info.scanning) {
    return SCANNING;
  }
  if (info.notRead > 0) {
    return unread(info);
  }
  if (info.songs < 0) {
    return '';
  }
  return songsLabel(info.songs);
}

/**
 * `INSTANT_KEYS` (SettingsModel.kt:477): the keys whose sheet applies a pick at
 * once. All nine keys of the original's set are here.
 */
const INSTANT_KEYS: Set<SettingKey> = new Set<SettingKey>();
INSTANT_KEYS.add(SettingKey.Priority);
INSTANT_KEYS.add(SettingKey.MaxVolume);
INSTANT_KEYS.add(SettingKey.DsdOutput);
INSTANT_KEYS.add(SettingKey.Crossfeed);
INSTANT_KEYS.add(SettingKey.Tube);
INSTANT_KEYS.add(SettingKey.Width);
INSTANT_KEYS.add(SettingKey.ReplayGain);
INSTANT_KEYS.add(SettingKey.PlayThrough);
INSTANT_KEYS.add(SettingKey.Background);

/**
 * `Offered` (AppOffers.kt:8-13): what this build offers. The port has no
 * `AppOffers` store, so the host always passes the default.
 */
export class Offered {
  readonly saver: boolean;
  readonly mv: boolean;
  readonly fetch: boolean;
  readonly usb: boolean;

  constructor(saver: boolean = true, mv: boolean = true, fetch: boolean = true, usb: boolean = true) {
    this.saver = saver;
    this.mv = mv;
    this.fetch = fetch;
    this.usb = usb;
  }
}

/** `SettingsFolder` (SettingsModel.kt:184). */
export class SettingsFolder {
  readonly uri: string;
  readonly name: string;
  readonly available: boolean;

  constructor(uri: string, name: string, available: boolean) {
    this.uri = uri;
    this.name = name;
    this.available = available;
  }
}

/** `CardSpace` (SettingsModel.kt:188). */
export class CardSpace {
  readonly freeMib: number;
  readonly totalMib: number;

  constructor(freeMib: number, totalMib: number) {
    this.freeMib = freeMib;
    this.totalMib = totalMib;
  }
}

/** `SettingsUse` (SettingsModel.kt:190). */
export class SettingsUse {
  readonly photos: number;
  readonly bytes: number;

  constructor(photos: number, bytes: number) {
    this.photos = photos;
    this.bytes = bytes;
  }
}

/** `SettingsSource` (SettingsModel.kt:192). */
export class SettingsSource {
  readonly id: string;
  readonly label: string;
  readonly on: boolean;
  readonly key: boolean | null;
  readonly use: SettingsUse | null;

  constructor(id: string, label: string, on: boolean, key: boolean | null = null,
    use: SettingsUse | null = null) {
    this.id = id;
    this.label = label;
    this.on = on;
    this.key = key;
    this.use = use;
  }
}

/** `SettingsApp` (SettingsModel.kt:200). */
export class SettingsApp {
  readonly key: string;
  readonly name: string;

  constructor(key: string, name: string) {
    this.key = key;
    this.name = name;
  }
}

/** `SettingsHome` (SettingsModel.kt:202). */
export class SettingsHome {
  readonly key: string;
  readonly text: string;

  constructor(key: string, text: string) {
    this.key = key;
    this.text = text;
  }
}

/**
 * `SettingsInfo` (SettingsModel.kt:204-242), reduced to the fields the `output`,
 * `system`, `library`, `display`, `screens` and `power` lists read, in the
 * original's order: `folders`, `scanning`, `songs`, `version`, `homeHeld`,
 * `homeOffered`, `output`, `outputs`, `sound`, `usbAsk`, `micOff`, `scrobble`,
 * `lyrics`, `madeUp`, `notRead`, `photo`, `look`, `sleepLeft`, `sleep`, `modes`,
 * `lockRow`, `dock`, `navRow`, `sources`, `gestureRow`, `card`, `photoSources`,
 * `blocked`, `cache`, `picked`, `noOutput`, `dreamRow`, `hidden`, `homeEntries`,
 * `offered`. The other fields belong to the pivots this file does not port. No
 * row reads `folders` — `foldersSheet` does.
 *
 * `folders` defaults to the original's `emptyList()`, `outputs` to the original's
 * `Outputs()` — `offered = listOf(Output.System)`,
 * `scrobble` to the original's `ScrobbleView()` and `look` to its `Look()`.
 */
export class SettingsInfo {
  readonly folders: SettingsFolder[];
  readonly scanning: boolean;
  readonly songs: number;
  readonly version: string;
  readonly homeHeld: boolean;
  readonly homeOffered: boolean;
  readonly output: Format | null;
  readonly outputs: Outputs;
  readonly sound: Sound | null;
  readonly usbAsk: boolean;
  readonly micOff: boolean;
  readonly eq: string;
  readonly scrobble: ScrobbleView;
  readonly lyrics: boolean;
  readonly madeUp: string | null;
  readonly notRead: number;
  readonly photo: boolean;
  readonly look: Look;
  readonly sleepLeft: number;
  readonly sleep: boolean;
  readonly modes: PlayPrefs | null;
  readonly correction: string;
  readonly lockRow: boolean;
  readonly dock: boolean;
  readonly navRow: boolean;
  readonly sources: Array<[string, boolean]>;
  readonly gestureRow: boolean;
  readonly card: CardSpace | null;
  readonly photoSources: SettingsSource[];
  readonly blocked: number;
  readonly cache: SettingsUse | null;
  readonly picked: number;
  readonly noOutput: boolean;
  readonly dreamRow: boolean;
  readonly hidden: SettingsApp[];
  readonly homeEntries: SettingsHome[];
  readonly offered: Offered;

  constructor(folders: SettingsFolder[] = [], scanning: boolean = false, songs: number = -1,
    version: string = '',
    homeHeld: boolean = false, homeOffered: boolean = false, output: Format | null = null,
    outputs: Outputs = new Outputs([Output.SYSTEM]), sound: Sound | null = null,
    usbAsk: boolean = false, micOff: boolean = false, eq: string = OFF,
    scrobble: ScrobbleView = new ScrobbleView(), lyrics: boolean = false,
    madeUp: string | null = null, notRead: number = 0, photo: boolean = false,
    look: Look = new Look(), sleepLeft: number = 0, sleep: boolean = false,
    modes: PlayPrefs | null = null, correction: string = OFF, lockRow: boolean = false,
    dock: boolean = false,
    navRow: boolean = false, sources: Array<[string, boolean]> = [],
    gestureRow: boolean = false, card: CardSpace | null = null,
    photoSources: SettingsSource[] = [], blocked: number = 0,
    cache: SettingsUse | null = null, picked: number = 0, noOutput: boolean = false,
    dreamRow: boolean = false, hidden: SettingsApp[] = [], homeEntries: SettingsHome[] = [],
    offered: Offered = new Offered()) {
    this.folders = folders;
    this.scanning = scanning;
    this.songs = songs;
    this.version = version;
    this.homeHeld = homeHeld;
    this.homeOffered = homeOffered;
    this.output = output;
    this.outputs = outputs;
    this.sound = sound;
    this.usbAsk = usbAsk;
    this.micOff = micOff;
    this.eq = eq;
    this.scrobble = scrobble;
    this.lyrics = lyrics;
    this.madeUp = madeUp;
    this.notRead = notRead;
    this.photo = photo;
    this.look = look;
    this.sleepLeft = sleepLeft;
    this.sleep = sleep;
    this.modes = modes;
    this.correction = correction;
    this.lockRow = lockRow;
    this.dock = dock;
    this.navRow = navRow;
    this.sources = sources;
    this.gestureRow = gestureRow;
    this.card = card;
    this.photoSources = photoSources;
    this.blocked = blocked;
    this.cache = cache;
    this.picked = picked;
    this.noOutput = noOutput;
    this.dreamRow = dreamRow;
    this.hidden = hidden;
    this.homeEntries = homeEntries;
    this.offered = offered;
  }
}

/** `tokenSteps(list)` (SettingsModel.kt:155): the leading number of each comma part, or 0. */
export function tokenSteps(list: string): number[] {
  const out: number[] = [];
  const parts: string[] = list.split(',');
  for (let i = 0; i < parts.length; i++) {
    const p: string = parts[i].trim();
    let k: number = 0;
    while (k < p.length) {
      const c: number = p.charCodeAt(k);
      if (!((c >= 48 && c <= 57) || c === 45)) {
        break;
      }
      k++;
    }
    const n: number = parseInt(p.substring(0, k), 10);
    out.push(Number.isNaN(n) ? 0 : n);
  }
  return out;
}

/** `volumeSteps` (SettingsModel.kt:161). */
export function volumeSteps(): number[] {
  return tokenSteps(Tok.settings_volumeSteps);
}

/** `maxVolumeSteps` (SettingsModel.kt:163). */
export function maxVolumeSteps(): number[] {
  return tokenSteps(Tok.settings_maxVolumeSteps);
}

/** `powerOnSteps` (SettingsModel.kt:165). */
export function powerOnSteps(): number[] {
  return tokenSteps(Tok.settings_powerOnSteps);
}

/** `balanceLimit` (SettingsModel.kt:167). */
export function balanceLimit(): number {
  return Math.round(Tok.settings_balanceMax / Tok.settings_balanceStep);
}

/** `balanceText(b)` (SettingsModel.kt:169-174). */
export function balanceText(b: number): string {
  if (b === 0) {
    return CENTER;
  }
  const db: number = Math.abs(b) * Tok.settings_balanceStep;
  const whole: number = Math.trunc(db);
  const n: string = whole === db ? whole.toString() : db.toString();
  return (b < 0 ? 'l ' : 'r ') + n + ' db';
}

/** `offOr(v, unit)` (SettingsModel.kt:182). */
export function offOr(v: number, unit: string): string {
  return v <= 0 ? OFF : `${v} ${unit}`;
}

/** `sleepSteps` (SettingsModel.kt:159). */
export function sleepSteps(): number[] {
  return tokenSteps(Tok.settings_sleepSteps);
}

/** `crossfadeSteps` (SettingsModel.kt:157). */
export function crossfadeSteps(): number[] {
  return tokenSteps(Tok.settings_crossfadeSteps);
}

/** `sleepLeftWord(minutes)` (SettingsModel.kt:180). */
export function sleepLeftWord(minutes: number): string {
  return `${minutes} ${MIN} left`;
}

/** `SleepLeft.minutes(leftMs)` (kit/core/SleepLeft.kt:6). */
function sleepMinutes(leftMs: number): number {
  return Math.trunc((leftMs + MINUTE_MS - 1) / MINUTE_MS);
}

/**
 * `sleepLeftMs(at, nowNanos)` (SettingsModel.kt:176): a state with only
 * `sleepAtNanos` set, exactly as the original's `PlayerState(sleepAtNanos = at)`,
 * so the `sleepEnd` branch of `PlayState.sleepLeftMs` is not taken.
 */
export function sleepLeftMs(at: number | null, nowNanos: number): number {
  const s: PlayState = new PlayState();
  s.sleepAtNanos = at;
  return s.sleepLeftMs(nowNanos);
}

/** `sleepLeftMinutes(at, nowNanos)` (SettingsModel.kt:178). */
export function sleepLeftMinutes(at: number | null, nowNanos: number): number {
  return sleepMinutes(sleepLeftMs(at, nowNanos));
}

/** `chargeWords(dock)` (SettingsModel.kt:140). */
export function chargeWords(dock: boolean): string[] {
  const out: string[] = [];
  for (let i = 0; i < KEEP_CHARGES.length; i++) {
    const c: KeepCharge = KEEP_CHARGES[i];
    if (dock || c !== KeepCharge.Dock) {
      out.push(keepChargeWord(c));
    }
  }
  return out;
}

/** `sleepRow(info)` (SettingsModel.kt:548-551). */
export function sleepRow(info: SettingsInfo): SettingRow {
  const steps: number[] = sleepSteps();
  const words: string[] = [];
  for (let i = 0; i < steps.length; i++) {
    words.push(offOr(steps[i], MIN));
  }
  return new SettingRow(SettingKey.Sleep, SLEEP,
    info.sleepLeft > 0 ? sleepLeftWord(info.sleepLeft) : OFF, SettingKind.Draft, null, words,
    words);
}

/**
 * `sleepSheet(info, first)` (SettingsModel.kt:826-846): the steps count backwards,
 * a running timer leads with the minutes it still has, and `first` is what gives
 * the sheet its focus and mark — a rebuilt sheet (SettingsActs.kt:402-407) keeps
 * the rows the finger is on instead.
 *
 * The original's sheet is an `ActSheet` whose acts are `SettingsAct.Sleep(step)`;
 * the kit `SettingSheet` carries no acts, so `sleepActAt` answers what an item
 * arms.
 */
export function sleepSheet(info: SettingsInfo, first: boolean): SettingSheet {
  const steps: number[] = sleepSteps().slice().reverse();
  const left: number = info.sleepLeft;
  const lead: number = left > 0 ? 1 : 0;
  const items: string[] = [];
  if (lead > 0) {
    items.push(sleepLeftWord(left));
  }
  for (let i = 0; i < steps.length; i++) {
    items.push(offOr(steps[i], MIN));
  }
  // `steps.indices.minWith(compareBy<Int> { abs(steps[it] - left) }.thenBy { steps[it] })`
  let near: number = 0;
  for (let i = 1; i < steps.length; i++) {
    const d: number = Math.abs(steps[i] - left);
    const n: number = Math.abs(steps[near] - left);
    if (d < n || (d === n && steps[i] < steps[near])) {
      near = i;
    }
  }
  const exact: number = steps.indexOf(left);
  return new SettingSheet(MenuForm.Sheet, SLEEP, items, [], [], lead, false, -1,
    first ? lead + near : -1, first && exact >= 0 ? lead + exact : -1, true, true, false,
    SettingKey.Sleep);
}

/**
 * The acts of `sleepSheet` (SettingsModel.kt:831) — `List(lead) { null } +
 * steps.map { SettingsAct.Sleep(it) }` — answered as the minutes an item arms.
 */
export function sleepActAt(sheet: SettingSheet, i: number): number | null {
  const steps: number[] = sleepSteps().slice().reverse();
  const k: number = i - sheet.lead;
  return k >= 0 && k < steps.length ? steps[k] : null;
}

/**
 * `scrobbleSheet(service, info)` (SettingsModel.kt:805-824): `off` / `on` and a
 * third word that signs in or out, with the signed-in user as that word's cell.
 * The acts are `Pick(key, 0)`, `Pick(key, 1)` and `SignIn` / `SignOut`, which all
 * go through the scrobbling store; the kit `SettingSheet` carries no acts, so the
 * host answers them.
 */
export function scrobbleSheet(service: ScrobbleService, info: SettingsInfo): SettingSheet {
  const v: ScrobbleView = info.scrobble;
  const lastFm: boolean = service === ScrobbleService.LastFm;
  const on: boolean = lastFm ? v.lastFm : v.listenBrainz;
  const user: string = lastFm ? v.lastFmUser : v.listenBrainzUser;
  const key: SettingKey = lastFm ? SettingKey.LastFm : SettingKey.ListenBrainz;
  const signed: boolean = user.length > 0;
  return new SettingSheet(MenuForm.Sheet, lastFm ? 'last.fm' : 'listenbrainz',
    [OFF, ON, signed ? SIGN_OUT : SIGN_IN], ['', '', user], [false, false, false], 0, false, -1,
    on ? 1 : 0, on ? 1 : 0, false, true, false, key);
}

/**
 * `throughSheet(lists, current)` (SettingsModel.kt:848-859): the `PlayThrough.Playlist`
 * chooser. `titles` is `favorites` followed by the playlist titles; the mark is
 * the current `PlayPrefs.list` (0 for favourites, 1.. for playlists).
 */
export function throughSheet(titles: string[], mark: number): SettingSheet {
  return new SettingSheet(MenuForm.Sheet, PLAYLIST, titles, [], [], 0, false, -1,
    Math.max(0, mark), mark, false, true, false, SettingKey.PlayThrough);
}

/**
 * `outputWord(f: Format)` (SettingsModel.kt:886-890): the sample format of the
 * about sheet's `output` line. ArkTS has no overloads and the port's
 * `outputWord` answers an `Output`'s word, so this one is `formatWord`.
 */
function formatWord(f: Format): string {
  return `${f.rate} ` + (f.bits <= BITS16 ? 'S16_LE' : (f.bits <= BITS24 ? 'S24_LE' : 'S32_LE'));
}

/** `cardSizeWord(mib)` (SettingsModel.kt:892-898). */
export function cardSizeWord(mib: number): string {
  const b: number = mib * MIB;
  const mb: number = Math.trunc((b + MB_HALF) / MB);
  if (mb < GB_MB) {
    return `${mb} mb`;
  }
  const tenths: number = Math.trunc((b + TENTH_HALF) / TENTH);
  return `${Math.trunc(tenths / TENTHS)}.${tenths % TENTHS} gb`;
}

/** `cardWord(c, fits)` (SettingsModel.kt:900-904). */
function cardWord(c: CardSpace, fits: (t: string, v: string) => boolean): string {
  const free: string = `${cardSizeWord(c.freeMib)} free`;
  const long: string = `${free} of ${cardSizeWord(c.totalMib)}`;
  return fits(CARD, long) ? long : free;
}

/**
 * `aboutSheet(info, fits)` (SettingsModel.kt:906-913): two lead lines, the
 * storage-card line and the `output` line when those facts are there, and
 * `donate` as the one item that acts.
 *
 * The original's acts are `lines.map { null } + SettingsAct.Donate`; the kit
 * `SettingSheet` carries no acts, so the host answers the pick. A lead row
 * cannot be picked at all: `Menu.press` (Menu.ets:268-274) only presses rows at
 * or below `lead`.
 */
export function aboutSheet(info: SettingsInfo, name: string,
  fits: (t: string, v: string) => boolean): SettingSheet {
  const out: Format | null = info.output;
  const space: CardSpace | null = info.card;
  const card: string | null = space !== null && space.totalMib > 0 ? cardWord(space, fits) : null;
  // The original's sheet prints the Android app's own identity (`funeplayer
  // <version>`, then the author) and ends with a `donate` line that opens a
  // browser. This port is its own HarmonyOS app: the sheet names this app and
  // its bundle version, and has no row that cannot answer here.
  const lines: string[] = [`${name} ${info.version}`];
  const values: string[] = [''];
  const mixed: boolean[] = [true];
  if (card !== null) {
    lines.push(CARD);
    values.push(card);
    mixed.push(false);
  }
  if (out !== null) {
    lines.push('output');
    values.push(formatWord(out));
    mixed.push(false);
  }
  // lines + 'donate', with lead = lines.size so only donate is pressable.
  const lead: number = lines.length;
  lines.push('donate');
  values.push('');
  mixed.push(false);
  return new SettingSheet(MenuForm.Sheet, 'about', lines, values, mixed, lead);
}

/** `folderName(f)` (SettingsModel.kt:884): a folder that is not there says so. */
function folderName(f: SettingsFolder): string {
  return f.available ? f.name : `${f.name} (not present)`;
}

/**
 * `foldersSheet(info)` (SettingsModel.kt:864-879): one line per folder, then
 * `select music` (the port's `add folder` replacement — the system picker picks
 * audio files, not a folder) and — only when there is a folder to remove —
 * `remove folder`. The lines are `mixed` and lead the sheet, so they cannot be
 * pressed at all (`Menu.press`, Menu.ets:268-274, presses rows at or below
 * `lead`).
 *
 * The original's acts are `lines.map { null } + rows.map { it.second }`; the kit
 * `SettingSheet` carries no acts, so the answer is the same pair `withheldSheet`
 * answers — the sheet, and the act each item carries. `AddFolder` and
 * `RemoveFolders` are objects in the original and carry nothing; the port's one
 * flat `SettingAct` also wants a key and an index, so the row's key stands in and
 * the index is -1.
 */
export function foldersSheet(info: SettingsInfo): WithheldSheet {
  const f: SettingsFolder[] = info.folders;
  // The sheet's action is `select music` (the system file picker imports the
  // chosen audio files; the folder rows are just where imported songs live),
  // because a HarmonyOS phone app cannot enumerate a public directory on its
  // own. The old note `folders starting with . are left out` described the
  // folder walk that no longer happens, so it is gone.
  const lines: string[] = f.map((x: SettingsFolder): string => folderName(x));
  const lead: number = lines.length;
  const items: string[] = lines.slice();
  const acts: (SettingAct | null)[] = [];
  const mixed: boolean[] = [];
  for (let i = 0; i < lead; i++) {
    acts.push(null);
    mixed.push(true);
  }
  items.push('select music');
  acts.push(new SettingAct(SettingActKind.AddFolder, SettingKey.Folders, -1));
  mixed.push(false);
  // `("remove folder" to SettingsAct.RemoveFolders).takeIf { f.isNotEmpty() }`
  if (f.length > 0) {
    items.push('remove folder');
    acts.push(new SettingAct(SettingActKind.RemoveFolders, SettingKey.Folders, -1));
    mixed.push(false);
  }
  return new WithheldSheet(new SettingSheet(MenuForm.Sheet, 'library folders', items, [], mixed,
    lead), acts);
}

/**
 * `removeFoldersSheet(info)` (SettingsModel.kt:881-882): one line per folder, each
 * carrying `SettingsAct.AskRemove(folder)` — the sheet `remove folder` opens. The
 * lines are `mixed` and the sheet has no lead, so every line can be pressed.
 *
 * The original's acts are `info.folders.map { SettingsAct.AskRemove(it) }`, and
 * `AskRemove` is a data class carrying the folder alone; the port's flat
 * `SettingAct` carries the folder itself, with the row's key and the folder's own
 * index.
 */
export function removeFoldersSheet(info: SettingsInfo): WithheldSheet {
  const f: SettingsFolder[] = info.folders;
  const items: string[] = [];
  const acts: (SettingAct | null)[] = [];
  const mixed: boolean[] = [];
  for (let i = 0; i < f.length; i++) {
    items.push(folderName(f[i]));
    acts.push(new SettingAct(SettingActKind.AskRemove, SettingKey.Folders, i, null, f[i]));
    mixed.push(true);
  }
  return new WithheldSheet(new SettingSheet(MenuForm.Sheet, 'remove folder', items, [], mixed, 0),
    acts);
}

/**
 * `rebuildSheet()` (SettingsModel.kt:1032-1033): the dialog a long press on the
 * `rescan library` row asks for — `rebuild` and `cancel`, `cancel` focused, and
 * `confirm` so a press that lands while the dialog is still rising does not count
 * (`OverlayGate.passes`, Motion.ets:988-990).
 *
 * The original's acts are `SettingsAct.Rebuild` and null; the kit `SettingSheet`
 * carries no acts, so the host answers the pick.
 */
export function rebuildSheet(): SettingSheet {
  return new SettingSheet(MenuForm.Dlg, 'read every file again?', ['rebuild', 'cancel'], [], [],
    0, false, -1, 1, -1, false, false, true);
}

/** `words.indexOf(word).takeIf { it >= 0 }`. */
function wordIndex(words: string[], word: string): number | null {
  const at: number = words.indexOf(word);
  return at >= 0 ? at : null;
}

/** `words.getOrNull(i)?.let { mapOf(key to it) }`. */
function lookWord(words: string[], i: number, key: string): Map<string, string> | null {
  if (i < 0 || i >= words.length) {
    return null;
  }
  const m: Map<string, string> = new Map<string, string>();
  m.set(key, words[i]);
  return m;
}

/** `pairs.indexOfFirst { it.second == word }`, or null when the word is not there. */
function pairIndex(pairs: Array<[number, string]>, word: string): number | null {
  for (let i = 0; i < pairs.length; i++) {
    if (pairs[i][1] === word) {
      return i;
    }
  }
  return null;
}

/**
 * `pickOf(key, word)` (SettingsModel.kt:677-700), for the nine `sound` keys, the
 * sixteen look keys, the two fetch keys and the two play-mode keys: the index of
 * the picked word in the table the row was built from — the index
 * `Sound.withPick` takes, which is why the three reversed step lists are reversed
 * again here. The other keys' branches read the tables of pivots this file does
 * not port, so they answer `null` here, which is what the original's `else -> -1`
 * ends in.
 */
export function pickOf(key: SettingKey, word: string): number | null {
  switch (key) {
    case SettingKey.Crossfeed:
      return pairIndex(CROSSFEEDS, word);
    case SettingKey.Tube:
      return pairIndex(TUBES, word);
    case SettingKey.ReplayGain:
      return pairIndex(GAINS, word);
    case SettingKey.Width:
      return wordIndex(WIDTHS.map((w: number): string => widthWord(w)), word);
    case SettingKey.XFade:
      return wordIndex(crossfadeSteps().slice().reverse().map((n: number): string => offOr(n, 's')),
        word);
    case SettingKey.Priority:
      return pairIndex(PRIORITIES, word);
    case SettingKey.VolumeStep:
      return wordIndex(volumeSteps().slice().reverse().map((n: number): string => stepWord(n)),
        word);
    case SettingKey.MaxVolume:
      return wordIndex(maxVolumeSteps().map((n: number): string => n.toString()), word);
    case SettingKey.PowerOnVolume:
      return wordIndex(powerOnSteps().slice().reverse().map((n: number): string => powerWord(n)),
        word);
    case SettingKey.Accent:
      return wordIndex(ACCENT_WORDS, word);
    case SettingKey.Clock:
      return wordIndex(CLOCK_WORDS, word);
    case SettingKey.Language:
      return wordIndex(LANGUAGE_WORDS, word);
    case SettingKey.LyricsOnline:
    case SettingKey.ArtistPhoto:
    case SettingKey.BatteryPercent:
    case SettingKey.StatusVolume:
    case SettingKey.Quickplay:
    case SettingKey.ScreenLock:
    case SettingKey.SaverLyricsScene:
    case SettingKey.SaverBlur:
    case SettingKey.OnWhilePlaying:
    case SettingKey.NavBar:
    case SettingKey.Gestures:
      return wordIndex(FETCH_WORDS, word);
    case SettingKey.Saver:
      return wordIndex(SAVER_WORDS, word);
    case SettingKey.OnWhileCharging:
      return wordIndex(chargeWords(true), word);
    case SettingKey.Background:
      return wordIndex(Look.BACKGROUNDS, word);
    case SettingKey.PlayThrough:
      return wordIndex(THROUGH_WORDS, word);
    case SettingKey.Resume:
      return wordIndex(RESUME_WORDS, word);
    case SettingKey.LyricsStyle:
    case SettingKey.NoSynced: {
      const pairs: Array<[number, string]> = key === SettingKey.LyricsStyle ? STYLES : NO_SYNCED;
      for (let i = 0; i < pairs.length; i++) {
        if (pairs[i][1] === word) {
          return i;
        }
      }
      return null;
    }
    default:
      return null;
  }
}

/** `lookPick(key, i)` (SettingsModel.kt:702-720): the store keys a pick writes. */
export function lookPick(key: SettingKey, i: number): Map<string, string> | null {
  switch (key) {
    case SettingKey.Accent: {
      if (i === 0) {
        return lookWord([ON], 0, Look.ACCENT_OFF);
      }
      if (i < 1 || i > accentHues.length) {
        return null;
      }
      const m: Map<string, string> | null = lookWord([accentHues[i - 1].toString()], 0,
        Look.ACCENT_HUE);
      if (m === null) {
        return null;
      }
      m.set(Look.ACCENT_OFF, OFF);
      return m;
    }
    case SettingKey.Clock:
      return lookWord(CLOCK_WORDS, i, Look.CLOCK);
    case SettingKey.Language: {
      if (i !== 0 && i !== 1) {
        return null;
      }
      return new Map<string, string>([['language', i === 1 ? 'zh' : 'en']]);
    }
    case SettingKey.BatteryPercent:
      return lookWord(FETCH_WORDS, i, Look.BATTERY_PERCENT);
    case SettingKey.StatusVolume:
      return lookWord(FETCH_WORDS, i, Look.STATUS_VOLUME);
    case SettingKey.Quickplay:
      return lookWord(FETCH_WORDS, i, Look.QUICKPLAY);
    case SettingKey.ScreenLock:
      return lookWord(FETCH_WORDS, i, Look.SCREEN_LOCK);
    case SettingKey.Saver:
      return lookWord(SAVER_WORDS, i, Look.SAVER_MODE);
    case SettingKey.SaverLyricsScene:
      return lookWord(FETCH_WORDS, i, Look.SAVER_LYRICS_SCENE);
    case SettingKey.SaverBlur:
      return lookWord(FETCH_WORDS, i, Look.SAVER_BLUR);
    case SettingKey.OnWhileCharging:
      return lookWord(chargeWords(true), i, Look.ON_WHILE_CHARGING);
    case SettingKey.OnWhilePlaying:
      return lookWord(FETCH_WORDS, i, Look.ON_WHILE_PLAYING);
    case SettingKey.NavBar:
      return lookWord(FETCH_WORDS, i, Look.NAV_BAR);
    case SettingKey.Gestures:
      return lookWord(FETCH_WORDS, i, Look.GESTURES);
    case SettingKey.Background:
      return lookWord(Look.BACKGROUNDS, i, Look.BACKGROUND);
    case SettingKey.LyricsStyle: {
      if (i < 0 || i >= STYLES.length) {
        return null;
      }
      return lookWord([lyricsStyleWord(STYLES[i][0] as LyricsStyle)], 0, Look.LYRICS_STYLE);
    }
    case SettingKey.NoSynced: {
      if (i < 0 || i >= NO_SYNCED.length) {
        return null;
      }
      return lookWord([noSyncedWord(NO_SYNCED[i][0] as NoSynced)], 0, Look.NO_SYNCED);
    }
    default:
      return null;
  }
}

/**
 * `Sound.withPick(key, i)` (SettingsModel.kt:658-669): the block with the one
 * field the key names replaced by the `i`th entry of that key's table, or null
 * for a key the function does not answer or an index past its table. ArkTS has no
 * `copy`, so the block is rebuilt through the sixteen-argument constructor; the
 * three step lists are read the way `withPick` reads them — reversed.
 */
export function soundWithPick(s: Sound, key: SettingKey, i: number): Sound | null {
  let crossfeed: Crossfeed = s.crossfeed;
  let tube: Tube = s.tube;
  let replayGain: ReplayGain = s.replayGain;
  let width: number = s.width;
  let crossfadeMs: number = s.crossfadeMs;
  let priority: Priority = s.priority;
  let volumeStep: number = s.volumeStep;
  let maxVolume: number = s.maxVolume;
  let powerOnVolume: number = s.powerOnVolume;
  switch (key) {
    case SettingKey.Crossfeed:
      if (i < 0 || i >= CROSSFEEDS.length) {
        return null;
      }
      crossfeed = CROSSFEEDS[i][0] as Crossfeed;
      break;
    case SettingKey.Tube:
      if (i < 0 || i >= TUBES.length) {
        return null;
      }
      tube = TUBES[i][0] as Tube;
      break;
    case SettingKey.ReplayGain:
      if (i < 0 || i >= GAINS.length) {
        return null;
      }
      replayGain = GAINS[i][0] as ReplayGain;
      break;
    case SettingKey.Width:
      if (i < 0 || i >= WIDTHS.length) {
        return null;
      }
      width = WIDTHS[i];
      break;
    case SettingKey.XFade: {
      const steps: number[] = crossfadeSteps().slice().reverse();
      if (i < 0 || i >= steps.length) {
        return null;
      }
      crossfadeMs = steps[i] * 1000;
      break;
    }
    case SettingKey.Priority:
      if (i < 0 || i >= PRIORITIES.length) {
        return null;
      }
      priority = PRIORITIES[i][0] as Priority;
      break;
    case SettingKey.VolumeStep: {
      const steps: number[] = volumeSteps().slice().reverse();
      if (i < 0 || i >= steps.length) {
        return null;
      }
      volumeStep = steps[i];
      break;
    }
    case SettingKey.MaxVolume: {
      const steps: number[] = maxVolumeSteps();
      if (i < 0 || i >= steps.length) {
        return null;
      }
      maxVolume = steps[i];
      break;
    }
    case SettingKey.PowerOnVolume: {
      const steps: number[] = powerOnSteps().slice().reverse();
      if (i < 0 || i >= steps.length) {
        return null;
      }
      powerOnVolume = steps[i];
      break;
    }
    default:
      return null;
  }
  return new Sound(s.gapless, crossfadeMs, replayGain, s.preampDb, crossfeed, width, tube, s.output,
    s.volume, s.volumePct, s.volumeStepPct, priority, volumeStep, maxVolume, powerOnVolume,
    s.balance);
}

/**
 * `st.sound.value.copy(balance = b)` (SettingsActs.kt:826): the block with the
 * balance replaced. `balance` is the only field `SettingsRows.set` writes without
 * going through `withPick`.
 */
export function soundWithBalance(s: Sound, balance: number): Sound {
  return new Sound(s.gapless, s.crossfadeMs, s.replayGain, s.preampDb, s.crossfeed, s.width, s.tube,
    s.output, s.volume, s.volumePct, s.volumeStepPct, s.priority, s.volumeStep, s.maxVolume,
    s.powerOnVolume, balance);
}

/**
 * `pickedThrough(i)` (SettingsModel.kt:724): the `i`th `PlayThrough`, or null
 * past the end. The port's enum is the Kotlin declaration order, so an entry's
 * index is its value and the last entry bounds the list.
 */
export function pickedThrough(i: number): PlayThrough | null {
  if (i < 0 || i > PlayThrough.Library) {
    return null;
  }
  return i as PlayThrough;
}

/**
 * `pickedResume(i)` (SettingsModel.kt:726): the `i`th `ResumeMode`, or null past
 * the end.
 */
export function pickedResume(i: number): ResumeMode | null {
  if (i < 0 || i > ResumeMode.Position) {
    return null;
  }
  return i as ResumeMode;
}

/**
 * The `Look` value store: the original's `Prefs` (launcher/Prefs.kt:25-110).
 * `values` is the `Map<string, string>` whose keys are `Look`'s own key names;
 * `write` merges a change the way `Prefs.write` does (`edit(lines, key, value)`
 * per entry) and replaces the map, so a reader sees the new values.
 *
 * The file half is the original's: `open` is `Prefs.at(context)` — the file is
 * `filesDir/prefs` (Prefs.kt:95) — and `load` is `read()` plus `parse(lines)`
 * (:58-67, :99-100), where a missing file is simply empty and a read that throws
 * leaves the store empty and marks it unread, which is `readFailed` (:31) and
 * makes `write` drop its save (:50). `save` writes a temporary sibling and renames
 * it over the target (:69-90), deleting the temporary file when anything fails.
 *
 * Where this port differs: `save` runs on the caller's thread instead of the
 * original's IO coroutine (the file is a handful of lines), the temporary file
 * has a fixed name instead of `createTempFile`'s random one, and the lines are
 * written in the map's insertion order instead of keeping the file's original
 * line order. `lookPick` never writes a null, so the removal branch of `edit`
 * (:105) has no caller here.
 */
export class LookStore {
  private values: Map<string, string> = new Map<string, string>();
  private rev: number = 0;
  private path: string = '';
  private temp: string = '';
  private readFailed: boolean = false;

  /** `Prefs.at(context)` (Prefs.kt:95), followed by the constructor's `read()`. */
  open(ctx: common.Context): void {
    this.path = `${ctx.filesDir}/prefs`;
    this.temp = `${ctx.filesDir}/prefs.tmp`;
    this.load();
  }

  /** `read()` + `parse(lines)` (Prefs.kt:58-67, :99-100). */
  load(): void {
    const next: Map<string, string> = new Map<string, string>();
    try {
      if (fileIo.accessSync(this.path)) {
        const lines: string[] = fileIo.readTextSync(this.path).split('\n');
        for (let i = 0; i < lines.length; i++) {
          const at: number = lines[i].indexOf('=');
          if (at >= 0) {
            next.set(lines[i].substring(0, at), lines[i].substring(at + 1));
          }
        }
      }
      this.values = next;
      this.readFailed = false;
      hilog.info(DOMAIN, TAG, 'prefs read: %{public}d keys', next.size);
    } catch (e) {
      this.values = next;
      this.readFailed = true;
      hilog.warn(DOMAIN, TAG, 'prefs: %{public}s', JSON.stringify(e));
    }
  }

  /** `values.value` (Prefs.kt:36). */
  read(): Map<string, string> {
    return this.values;
  }

  /** Changes whenever `write` replaces the map; part of the host's sync signature. */
  revision(): number {
    return this.rev;
  }

  /** `write(change)` (Prefs.kt:44-51). */
  write(change: Map<string, string>): void {
    const next: Map<string, string> = new Map<string, string>();
    this.values.forEach((v: string, k: string): void => {
      next.set(k, v);
    });
    change.forEach((v: string, k: string): void => {
      next.set(k, v);
    });
    this.values = next;
    this.rev++;
    if (this.path.length > 0) {
      this.save();
    }
  }

  /** `save(text)` (Prefs.kt:69-90). */
  private save(): void {
    if (this.readFailed) {
      hilog.warn(DOMAIN, TAG, 'prefs: %{public}s not read, write dropped', this.path);
      return;
    }
    let text: string = '';
    this.values.forEach((v: string, k: string): void => {
      text += `${k}=${v}\n`;
    });
    try {
      const f: fileIo.File = fileIo.openSync(this.temp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(this.temp, this.path);
      hilog.info(DOMAIN, TAG, 'prefs saved: %{public}d keys', this.values.size);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'prefs: %{public}s', JSON.stringify(e));
      try {
        if (fileIo.accessSync(this.temp)) {
          fileIo.unlinkSync(this.temp);
        }
      } catch (ignored) {
        // Nothing to clean up.
      }
    }
  }
}

/** `stepWord(n)` (SettingsModel.kt:499). */
function stepWord(n: number): string {
  return `${n}%`;
}

/** `powerWord(n)` (SettingsModel.kt:501). */
function powerWord(n: number): string {
  return n <= 0 ? LAST : n.toString();
}

/**
 * `choice(key, title, words, at, value, sub)` (SettingsModel.kt:479-480). The
 * default `value = words.getOrElse(at) { "" }` is an optional argument here,
 * because an ArkTS default cannot read another parameter.
 */
function choice(key: SettingKey, title: string, words: string[], at: number, value?: string,
  sub: string | null = null): SettingRow {
  const v: string = value !== undefined ? value : (at >= 0 && at < words.length ? words[at] : '');
  return new SettingRow(key, title, v, SettingKind.Choice, sub, words, words, [], at,
    Math.max(0, at), true, 0, 0, 0, 0, new Set<SettingFlag>(), null, null, [], true, false,
    INSTANT_KEYS.has(key));
}

/** The pairs overload of `choice` (SettingsModel.kt:482-483). */
function choicePair(key: SettingKey, title: string, pairs: Array<[number, string]>, cur: number,
  sub: string | null = null): SettingRow {
  const words: string[] = [];
  let at: number = -1;
  for (let i = 0; i < pairs.length; i++) {
    words.push(pairs[i][1]);
    if (pairs[i][0] === cur) {
      at = i;
    }
  }
  return choice(key, title, words, at, undefined, sub);
}

/** `OUTPUTS.first { it.first == o }.second`. */
function outputWord(o: number): string {
  for (let i = 0; i < OUTPUTS.length; i++) {
    if (OUTPUTS[i][0] === o) {
      return OUTPUTS[i][1];
    }
  }
  return '';
}

/** `offeredOutputs(info)` (SettingsModel.kt:485). */
export function offeredOutputs(info: SettingsInfo): number[] {
  const out: number[] = [];
  for (let i = 0; i < OUTPUTS.length; i++) {
    const o: number = OUTPUTS[i][0];
    if (info.outputs.offered.includes(o) && (info.usbAsk || o !== Output.USB)
      && (info.offered.usb || o !== Output.USB)) {
      out.push(o);
    }
  }
  return out;
}

/** `outputRow(info, sound)` (SettingsModel.kt:487-492). */
export function outputRow(info: SettingsInfo, sound: Sound): SettingRow {
  const items: number[] = offeredOutputs(info);
  const words: string[] = [];
  for (let i = 0; i < items.length; i++) {
    words.push(outputWord(items[i]));
  }
  const at: number = items.indexOf(sound.output);
  return choice(SettingKey.Output, 'output', words, at, outputWord(sound.output));
}

/** `usbDacSub(info)` (SettingsModel.kt:494-497). */
export function usbDacSub(info: SettingsInfo): string | null {
  const notes: string[] = [];
  if (info.outputs.usbWhy !== null) {
    notes.push(info.outputs.usbWhy);
  }
  if (info.micOff) {
    notes.push(MIC_OFF_NOTE);
  }
  return notes.length > 0 ? notes.join(', ') : null;
}

/** `volumeStepRow(sound)` (SettingsModel.kt:503-507). */
export function volumeStepRow(sound: Sound): SettingRow {
  const steps: number[] = volumeSteps();
  const words: string[] = steps.map((n: number): string => stepWord(n));
  const i: number = steps.indexOf(sound.volumeStep);
  return new SettingRow(SettingKey.VolumeStep, 'volume step', stepWord(sound.volumeStep),
    SettingKind.Steps, null, words, words, [], i, Math.max(0, i));
}

/** `powerOnRow(sound)` (SettingsModel.kt:509-513). */
export function powerOnRow(sound: Sound): SettingRow {
  const steps: number[] = powerOnSteps();
  const words: string[] = steps.map((n: number): string => powerWord(n));
  const i: number = steps.indexOf(sound.powerOnVolume);
  return new SettingRow(SettingKey.PowerOnVolume, 'power on volume', powerWord(sound.powerOnVolume),
    SettingKind.Steps, null, words, words, [], i, Math.max(0, i));
}

/** `balanceRow(sound)` (SettingsModel.kt:515-518). */
export function balanceRow(sound: Sound): SettingRow {
  const lim: number = balanceLimit();
  return new SettingRow(SettingKey.Balance, 'balance', balanceText(sound.balance), SettingKind.Range,
    null, [], [], [], -1, 0, true, -lim, lim, 1, sound.balance);
}

/** `crossfadeRow(sound)` (SettingsModel.kt:520-528). */
export function crossfadeRow(sound: Sound): SettingRow {
  const steps: number[] = crossfadeSteps();
  const s: number = Math.trunc(sound.crossfadeMs / 1000);
  const exact: boolean = s * 1000 === sound.crossfadeMs;
  const words: string[] = steps.map((n: number): string => offOr(n, 's'));
  const found: number = steps.indexOf(s);
  const i: number = exact && found >= 0 ? found : -1;
  let near: number = 0;
  let best: number = Number.MAX_SAFE_INTEGER;
  for (let k = 0; k < steps.length; k++) {
    const d: number = Math.abs(steps[k] - s);
    if (d < best) {
      best = d;
      near = k;
    }
  }
  return new SettingRow(SettingKey.XFade, 'crossfade', offOr(s, 's'), SettingKind.Steps, null,
    words, words, [], i, i >= 0 ? i : near);
}

/** `widthWord(w)` (SettingsModel.kt:530). */
function widthWord(w: number): string {
  return w === WIDTH_OFF ? OFF : `${w}%`;
}

/** `widthRow(sound)` (SettingsModel.kt:546). */
export function widthRow(sound: Sound): SettingRow {
  const words: string[] = WIDTHS.map((w: number): string => widthWord(w));
  return choice(SettingKey.Width, 'stereo width', words, WIDTHS.indexOf(sound.width),
    widthWord(sound.width), 'widens or narrows stereo');
}

/** `accentRow(look)` (SettingsModel.kt:532-538). */
export function accentRow(look: Look): SettingRow {
  const at: number = look.accentOff ? 0 : 1 + accentHues.indexOf(Accent.onGrid(look.accentHue));
  const swatches: number[] = [Ink.WHITE];
  for (let i = 0; i < accentHues.length; i++) {
    swatches.push(Accent.forHue(accentHues[i]));
  }
  return new SettingRow(SettingKey.Accent, 'accent', '', SettingKind.Range, null, ACCENT_WORDS,
    ACCENT_WORDS, [], at, at, true, 0, 0, 0, 0, new Set<SettingFlag>(), null,
    Accent.color(look.accentHue, look.accentOff), swatches);
}

/** `sizeText(bytes)` (SettingsModel.kt:445). */
export function sizeText(bytes: number): string {
  return `${(bytes / MB).toFixed(1)} mb`;
}

/** `PHOTO_KEYS` (SettingsModel.kt:424-429). */
const PHOTO_KEYS: Map<string, SettingKey> = new Map<string, SettingKey>();
PHOTO_KEYS.set('commons', SettingKey.PhotoCommons);
PHOTO_KEYS.set('deezer', SettingKey.PhotoDeezer);
PHOTO_KEYS.set('fanarttv', SettingKey.PhotoFanartTv);
PHOTO_KEYS.set('youtube', SettingKey.PhotoYouTube);

/** `photoKey(id)` (SettingsModel.kt:443). */
export function photoKey(id: string): SettingKey | null {
  const k: SettingKey | undefined = PHOTO_KEYS.get(id);
  return k === undefined ? null : k;
}

/** `HELD` (SettingsModel.kt:98): the sub-line a row this build does not offer carries. */
const HELD: string = 'opens with the unlock';

/** `ON_HELD` (SettingsModel.kt:100): the same, for an online lyric source. */
const ON_HELD: string = 'on opens with the unlock';

/** `USB_HELD` (SettingsModel.kt:103): the same, for USB direct. */
const USB_HELD: string = 'usb direct opens with the unlock';

/** `SAVER_KEYS` (SettingsModel.kt:431): the rows a build without the saver never offers. */
const SAVER_KEYS: SettingKey[] = [
  SettingKey.Saver, SettingKey.SaverLyricsScene, SettingKey.SaverBlur, SettingKey.ScreenSaver,
];

/**
 * `withheldRows(info)` (SettingsModel.kt:433-436): the rows this build does not
 * offer — the saver rows without a saver, online lyrics without fetching, USB
 * direct without USB.
 *
 * The original answers a `Set<SettingKey>` and its callers compare
 * `SettingKey.valueOf(row.key)`; here `SettingRow.key` already is the enum's
 * name, so the port answers the names themselves.
 */
export function withheldRows(info: SettingsInfo): Set<string> {
  const o: Offered = info.offered;
  const out: Set<string> = new Set<string>();
  if (!o.saver) {
    for (let i = 0; i < SAVER_KEYS.length; i++) {
      out.add(SAVER_KEYS[i]);
    }
  }
  if (!o.fetch) {
    out.add(SettingKey.LyricsOnline);
  }
  if (!o.usb) {
    out.add(SettingKey.UsbDac);
  }
  return out;
}

/**
 * `markedRows(info)` (SettingsModel.kt:438-441): the withheld rows, plus the
 * lyric-source and photo rows when the build cannot fetch.
 */
export function markedRows(info: SettingsInfo): Set<string> {
  const rows: Set<string> = withheldRows(info);
  if (!info.offered.fetch) {
    for (let i = 0; i < SOURCE_KEYS.length; i++) {
      rows.add(SOURCE_KEYS[i]);
    }
    PHOTO_KEYS.forEach((v: SettingKey): void => {
      rows.add(v);
    });
  }
  return rows;
}

/** `MV_HELD` (SettingsModel.kt:99): the held entry a lyrics-style sheet carries. */
const MV_HELD: string = 'static mv opens with the unlock';

/**
 * What picking an item of a withheld sheet or the folders sheet does: the two
 * cases a withheld sheet carries and the two the folders sheet carries
 * (`SettingsAct`'s cases).
 */
export enum SettingActKind {
  Pick,
  Withheld,
  AddFolder,
  RemoveFolders,
  /** `SettingsAct.Word(key, word)`: a source sheet's item, with its word. */
  Word,
  /** `SettingsAct.AskRemove(folder)` (SettingsModel.kt:315): the folder a line removes. */
  AskRemove,
}

/**
 * `SettingsAct.Pick(key, i)` / `SettingsAct.Withheld` / `SettingsAct.AddFolder` /
 * `SettingsAct.RemoveFolders` / `SettingsAct.Word(key, word)` /
 * `SettingsAct.AskRemove(folder)` (SettingsModel.kt): the acts the sheets this
 * file builds carry. `Word` and `AskRemove` are appended to the enum so the cases
 * already ported keep their values; the original's `Word` carries only the key
 * and the word and its `AskRemove` only the folder, and `i` here is the item's
 * own index.
 */
export class SettingAct {
  readonly kind: SettingActKind;
  readonly key: SettingKey;
  readonly i: number;
  /** `SettingsAct.Word`'s word; null for every other act. */
  readonly word: string | null;
  /** `SettingsAct.AskRemove`'s folder; null for every other act. */
  readonly folder: SettingsFolder | null;

  constructor(kind: SettingActKind, key: SettingKey, i: number, word: string | null = null,
    folder: SettingsFolder | null = null) {
    this.kind = kind;
    this.key = key;
    this.i = i;
    this.word = word;
    this.folder = folder;
  }
}

/**
 * The answer of the two sheets that carry acts — `withheldSheet(key, info)` and
 * `foldersSheet(info)`: the sheet the host opens and the act each item carries
 * (`ActSheet`'s two lists).
 */
export class WithheldSheet {
  readonly sheet: SettingSheet;
  readonly acts: (SettingAct | null)[];

  constructor(sheet: SettingSheet, acts: (SettingAct | null)[]) {
    this.sheet = sheet;
    this.acts = acts;
  }
}

/**
 * `withheldSheet(key, info)` (SettingsModel.kt:748-767): the sheet a withheld
 * row opens, with the act each item carries.
 *
 * All three branches are ported. On this build the last two still answer null —
 * `info.sources` is empty, `info.outputs.dac` is null and `info.sound` is null —
 * so neither has runtime evidence here; they answer null in the original as well.
 */
export function withheldSheet(key: SettingKey, info: SettingsInfo): WithheldSheet | null {
  if (key === SettingKey.LyricsStyle && !info.offered.mv) {
    const text: number = 1 + STYLES.findIndex((p: [number, string]): boolean => {
      return p[0] === LyricsStyle.Text;
    });
    const items: string[] = [MV_HELD];
    const acts: (SettingAct | null)[] = [null];
    for (let i = 0; i < STYLES.length; i++) {
      items.push(STYLES[i][1]);
      acts.push(STYLES[i][0] === LyricsStyle.Mv
        ? new SettingAct(SettingActKind.Withheld, key, i)
        : new SettingAct(SettingActKind.Pick, key, i));
    }
    return new WithheldSheet(new SettingSheet(MenuForm.Sheet, LYRICS_STYLE, items, [], [], 1,
      false, -1, text, text, true, true, false, key, []), acts);
  }
  if (SOURCE_KEYS.includes(key) && !info.offered.fetch) {
    return lyricSourceSheet(key, info);
  }
  if (key === SettingKey.Output && !info.offered.usb && info.usbAsk
    && info.outputs.dac !== null) {
    const sound: Sound | null = info.sound;
    return sound === null ? null : outputSheet(info, sound);
  }
  return null;
}

/**
 * `outputSheet(info, sound)` (SettingsModel.kt:769-784): the output row's sheet
 * for a build without USB direct. The USB word is the withheld entry at the end;
 * the original's `Withheld` act carries nothing, so the port's `key` / `i` on it
 * are the row's key and -1.
 */
function outputSheet(info: SettingsInfo, sound: Sound): WithheldSheet {
  const offered: number[] = offeredOutputs(info);
  const at: number = offered.indexOf(sound.output);
  const items: string[] = [USB_HELD];
  const acts: (SettingAct | null)[] = [null];
  for (let i = 0; i < offered.length; i++) {
    for (let j = 0; j < OUTPUTS.length; j++) {
      if (OUTPUTS[j][0] === offered[i]) {
        items.push(OUTPUTS[j][1]);
      }
    }
    acts.push(new SettingAct(SettingActKind.Pick, SettingKey.Output, i));
  }
  let usb: string = '';
  for (let j = 0; j < OUTPUTS.length; j++) {
    if (OUTPUTS[j][0] === Output.USB) {
      usb = OUTPUTS[j][1];
    }
  }
  items.push(usb);
  acts.push(new SettingAct(SettingActKind.Withheld, SettingKey.Output, -1));
  return new WithheldSheet(new SettingSheet(MenuForm.Sheet, 'output', items, [], [], 1, false, -1,
    1 + Math.max(0, at), at >= 0 ? 1 + at : -1, true, true, false, SettingKey.Output, []), acts);
}

/**
 * `lyricSourceSheet(key, info)` (SettingsModel.kt:786-803): a lyric source row's
 * sheet for a build without fetching — `on` is the withheld entry, every other
 * word carries `Word(key, word)`.
 */
function lyricSourceSheet(key: SettingKey, info: SettingsInfo): WithheldSheet | null {
  const at: number = SOURCE_KEYS.indexOf(key);
  if (at < 0 || at >= info.sources.length) {
    return null;
  }
  const s: [string, boolean] = info.sources[at];
  const words: string[] = sourceWords(at, info.sources.length);
  const i: number = s[1] ? 1 : 0;
  const items: string[] = [ON_HELD];
  const acts: (SettingAct | null)[] = [null];
  for (let j = 0; j < words.length; j++) {
    items.push(words[j]);
    acts.push(words[j] === ON
      ? new SettingAct(SettingActKind.Withheld, key, j)
      : new SettingAct(SettingActKind.Word, key, j, words[j]));
  }
  return new WithheldSheet(new SettingSheet(MenuForm.Sheet, s[0].toLowerCase(), items, [], [], 1,
    false, -1, 1, 1 + i, true, true, false, key, []), acts);
}

/** `sourceValue(s)` (SettingsModel.kt:449-453). */
function sourceValue(s: SettingsSource): string {
  if (!s.on) {
    return OFF;
  }
  if (s.key === false) {
    return NO_KEY;
  }
  return ON;
}

/** `photoRows(info)` (SettingsModel.kt:455-462). */
function photoRows(info: SettingsInfo): SettingRow[] {
  if (!info.photo) {
    return [];
  }
  const out: SettingRow[] = [];
  for (let i = 0; i < info.photoSources.length; i++) {
    const s: SettingsSource = info.photoSources[i];
    const k: SettingKey | null = photoKey(s.id);
    if (k !== null) {
      out.push(new SettingRow(k, s.label, sourceValue(s), SettingKind.Choice, null, [], [],
        SOURCE_SHOWS));
    }
  }
  if (info.picked > 0) {
    out.push(new SettingRow(SettingKey.ArtPicked, PICKED, info.picked.toString(),
      SettingKind.Action));
  }
  if (info.blocked > 0) {
    out.push(new SettingRow(SettingKey.ArtBlocked, BLOCKED, info.blocked.toString(),
      SettingKind.Action));
  }
  return out;
}

/** `toggle(on)` (SettingsModel.kt:464). */
function toggle(on: boolean): string {
  return on ? ON : OFF;
}

/**
 * `sourceRows(info)` (SettingsModel.kt:540-544). `zip` stops at the shorter of
 * the two lists, so a source list longer than `SOURCE_KEYS` builds two rows.
 */
function sourceRows(info: SettingsInfo): SettingRow[] {
  const out: SettingRow[] = [];
  const n: number = Math.min(info.sources.length, SOURCE_KEYS.length);
  for (let at = 0; at < n; at++) {
    const s: [string, boolean] = info.sources[at];
    const key: SettingKey = SOURCE_KEYS[at];
    const words: string[] = sourceWords(at, info.sources.length);
    const i: number = s[1] ? 1 : 0;
    out.push(new SettingRow(key, s[0], toggle(s[1]), SettingKind.Choice, null, words, words, [],
      i, i));
  }
  return out;
}

/** `scrobbleRow(key, title, on, user, note)` (SettingsModel.kt:553-554). */
function scrobbleRow(key: SettingKey, title: string, on: boolean, user: string,
  note: string): SettingRow {
  return new SettingRow(key, title, !on ? OFF : (user.length > 0 ? user : SIGN_IN),
    SettingKind.Choice, note.length > 0 ? note : null, [], [], [OFF, SIGN_IN]);
}

/**
 * `settingRows(info)` (SettingsModel.kt:556-636), with the `output`, `effects`,
 * `library`, `display`, `screens`, `power` and `system` lists ported and
 * `connect` left out of the map until its slice lands.
 */
export function settingRows(info: SettingsInfo): RowPivot<SettingRow>[] {
  const sound: Sound | null = info.sound;
  const outputs: Outputs = info.outputs;
  const output: SettingRow[] = [];
  // The original's `output` row picks the audio device to route to. HarmonyOS
  // routes audio itself and has no app-side device choice, so the row is not
  // built here; `outputRow` stays for the port's own callers.
  if (info.usbAsk) {
    output.push(new SettingRow(SettingKey.UsbDac, 'usb dac', outputs.dac === null ? NONE : outputs.dac,
      SettingKind.Action, usbDacSub(info)));
  }
  if (sound !== null && info.usbAsk && info.offered.usb) {
    output.push(choicePair(SettingKey.Priority, 'priority', PRIORITIES, sound.priority,
      'usb dac or bluetooth when both connect'));
  }
  if (sound !== null) {
    output.push(volumeStepRow(sound));
  }
  if (sound !== null) {
    const steps: number[] = maxVolumeSteps();
    output.push(choice(SettingKey.MaxVolume, 'max volume',
      steps.map((s: number): string => s.toString()), steps.indexOf(sound.maxVolume),
      sound.maxVolume.toString()));
  }
  if (sound !== null) {
    output.push(powerOnRow(sound));
  }
  if (sound !== null) {
    output.push(balanceRow(sound));
  }
  if (outputs.dop !== null) {
    output.push(choice(SettingKey.DsdOutput, 'dsd output', DOP_WORDS, outputs.dop ? 0 : 1, undefined,
      'DoP skips EQ, crossfeed, tube, width'));
  }
  output.push(new SettingRow(SettingKey.SampleRate, 'sample rate',
    info.noOutput ? NO_OUTPUT : (info.output !== null ? `auto ${info.output.rate}` : 'auto')));

  const effects: SettingRow[] = [];
  if (sound !== null) {
    effects.push(new SettingRow(SettingKey.Correction, 'correction eq', info.correction,
      SettingKind.Info, 'headphone correction before EQ', [], [], [], -1, 0, true, 0, 0, 0, 0,
      new Set<SettingFlag>(), null, null, [], true, true, false));
    effects.push(new SettingRow(SettingKey.Eq, 'eq', info.eq));
    effects.push(choicePair(SettingKey.Crossfeed, 'crossfeed', CROSSFEEDS, sound.crossfeed,
      'blends left and right'));
    effects.push(choicePair(SettingKey.Tube, 'tube', TUBES, sound.tube, 'adds tube harmonics'));
    effects.push(widthRow(sound));
    effects.push(choicePair(SettingKey.ReplayGain, 'replaygain', GAINS, sound.replayGain,
      'plays at the ReplayGain tag level'));
    effects.push(crossfadeRow(sound));
  }

  const modes: PlayPrefs | null = info.modes;
  const library: SettingRow[] = [];
  library.push(new SettingRow(SettingKey.Folders, 'library folders', ''));
  const shows: string[] = [SCANNING];
  if (info.notRead > 0) {
    shows.push(unread(info));
  }
  library.push(new SettingRow(SettingKey.Rescan, 'rescan library', rescanValue(info),
    SettingKind.Action, null, [], [], shows));
  if (modes !== null) {
    library.push(choice(SettingKey.PlayThrough, 'play through', THROUGH_WORDS, modes.through,
      undefined, 'what plays when the queue ends'));
  }
  if (modes !== null) {
    library.push(choice(SettingKey.Resume, 'resume', RESUME_WORDS, modes.resume,
      undefined, 'restores the queue at power on'));
  }

  const look: Look = info.look;
  const display: SettingRow[] = [];
  // M-language: language switch is the first row of Display.
  display.push(choice(SettingKey.Language, 'language', LANGUAGE_WORDS, Lang.isZh() ? 1 : 0));
  display.push(choice(SettingKey.Background, 'background', Look.BACKGROUNDS, look.black ? 1 : 0));
  display.push(accentRow(look));
  display.push(choice(SettingKey.Clock, 'clock', CLOCK_WORDS, look.clock));
  display.push(choice(SettingKey.BatteryPercent, 'battery percent', FETCH_WORDS,
    look.percent ? 1 : 0));
  display.push(choice(SettingKey.StatusVolume, 'status volume', FETCH_WORDS, look.volume ? 1 : 0));

  const screens: SettingRow[] = [];
  screens.push(choice(SettingKey.Saver, 'saver', SAVER_WORDS, look.saver, undefined,
    'CHARGE shows it on external power'));
  if (info.lockRow) {
    screens.push(choice(SettingKey.ScreenLock, 'lockscreen', FETCH_WORDS, look.lock ? 1 : 0));
  }
  screens.push(choice(SettingKey.SaverLyricsScene, 'lyrics scene', FETCH_WORDS,
    look.saverLyrics ? 1 : 0, undefined, 'lyrics as the saver text'));
  screens.push(choice(SettingKey.SaverBlur, 'saver blur', FETCH_WORDS, look.saverBlur ? 1 : 0,
    undefined, 'blurs the photo behind the saver'));
  if (info.dreamRow) {
    screens.push(new SettingRow(SettingKey.ScreenSaver, 'android screen saver', '',
      SettingKind.Action, 'shows the saver while charging and playing'));
  }
  screens.push(choice(SettingKey.Quickplay, 'quickplay', FETCH_WORDS, look.quickplay ? 1 : 0,
    undefined, 'the tile panel left of home'));
  screens.push(choice(SettingKey.ArtistPhoto, 'artist photo', FETCH_WORDS, info.photo ? 1 : 0,
    undefined, 'drawn behind now playing'));
  const photos: SettingRow[] = photoRows(info);
  for (let i = 0; i < photos.length; i++) {
    screens.push(photos[i]);
  }
  screens.push(new SettingRow(SettingKey.ArtCredits, ART_CREDITS, '', SettingKind.Action));
  if (info.photo) {
    screens.push(new SettingRow(SettingKey.ClearCache, CLEAR_CACHE,
      info.cache === null ? '' : sizeText(info.cache.bytes), SettingKind.Action));
  }
  if (info.navRow) {
    screens.push(choice(SettingKey.NavBar, 'nav bar', FETCH_WORDS, look.navBar ? 1 : 0));
  }
  if (info.gestureRow) {
    screens.push(choice(SettingKey.Gestures, 'gestures', FETCH_WORDS, look.gestures ? 1 : 0));
  }
  screens.push(choicePair(SettingKey.LyricsStyle, LYRICS_STYLE, STYLES,
    info.offered.mv ? look.lyricsStyle : LyricsStyle.Text, 'the look of lyrics mode'));
  if (info.offered.mv && look.lyricsStyle === LyricsStyle.Mv) {
    screens.push(choicePair(SettingKey.NoSynced, 'no synced lyrics', NO_SYNCED, look.noSynced,
      'lyrics mode with no synced lyrics'));
  }
  if (info.homeEntries.length > 0) {
    screens.push(new SettingRow(SettingKey.HomeEntries, HOME_ENTRIES,
      info.homeEntries.length.toString(), SettingKind.Action));
  }
  if (info.hidden.length > 0) {
    screens.push(new SettingRow(SettingKey.HiddenApps, HIDDEN_APPS, info.hidden.length.toString(),
      SettingKind.Action));
  }

  const charging: string[] = chargeWords(info.dock);
  const power: SettingRow[] = [];
  if (info.sleep) {
    power.push(sleepRow(info));
  }
  power.push(choice(SettingKey.OnWhileCharging, 'on while charging', charging,
    Math.max(charging.indexOf(keepChargeWord(look.keepCharge)), 0), undefined,
    'keeps the screen on while plugged in'));
  power.push(choice(SettingKey.OnWhilePlaying, 'on while playing', FETCH_WORDS,
    look.keepPlaying ? 1 : 0, undefined, 'keeps now playing and lyrics on while music plays'));

  const sc: ScrobbleView = info.scrobble;
  const system: SettingRow[] = [];
  if (info.homeOffered) {
    system.push(new SettingRow(SettingKey.DefaultHome, 'default home', toggle(info.homeHeld),
      SettingKind.Action, 'opens on the home button', [], [], [ON, OFF]));
  }
  if (sc.appKey) {
    system.push(scrobbleRow(SettingKey.LastFm, 'last.fm', sc.lastFm, sc.lastFmUser, sc.lastFmNote));
  }
  system.push(scrobbleRow(SettingKey.ListenBrainz, 'listenbrainz', sc.listenBrainz,
    sc.listenBrainzUser, sc.listenBrainzNote));
  system.push(choice(SettingKey.LyricsOnline, 'lyrics online', FETCH_WORDS, info.lyrics ? 1 : 0));
  const sources: SettingRow[] = sourceRows(info);
  for (let i = 0; i < sources.length; i++) {
    system.push(sources[i]);
  }
  if (info.madeUp !== null) {
    system.push(choice(SettingKey.MadeUp, 'made up library', MADE_UP, MADE_UP.indexOf(info.madeUp)));
  }
  system.push(new SettingRow(SettingKey.About, 'about', info.version));

  const all: Map<string, SettingRow[]> = new Map<string, SettingRow[]>();
  all.set(OUTPUT, output);
  all.set(EFFECTS, effects);
  all.set(LIBRARY, library);
  all.set(DISPLAY, display);
  all.set(SCREENS, screens);
  all.set(POWER, power);
  all.set(SYSTEM, system);
  const marked: Set<string> = markedRows(info);
  if (markedProbe < MARKED_PROBE_BUILDS) {
    markedProbe = markedProbe + 1;
    hilog.info(DOMAIN, TAG, 'settings rows: withheld=%{public}d marked=%{public}d '
      + 'offered saver=%{public}s fetch=%{public}s usb=%{public}s',
      withheldRows(info).size, marked.size, info.offered.saver ? 'y' : 'n',
      info.offered.fetch ? 'y' : 'n', info.offered.usb ? 'y' : 'n');
  }
  const pivots: RowPivot<SettingRow>[] = [];
  for (let i = 0; i < PIVOT_NAMES.length; i++) {
    const list: SettingRow[] | undefined = all.get(PIVOT_NAMES[i]);
    if (list !== undefined && list.length > 0) {
      pivots.push(new RowPivot<SettingRow>(PIVOT_NAMES[i],
        marked.size === 0 ? list : list.map((r: SettingRow): SettingRow => {
          if (!marked.has(r.key)) {
            return r;
          }
          return r.withSub(r.sub ?? (r.key === SettingKey.UsbDac ? USB_HELD : HELD));
        })));
    }
  }
  return pivots;
}

/** `SettingsCredit` (SettingsModel.kt:176). */
export class SettingsCredit {
  readonly name: string;
  readonly value: string;
  readonly page: string;

  constructor(name: string, value: string, page: string) {
    this.name = name;
    this.value = value;
    this.page = page;
  }
}

/** `SettingsBlock` (SettingsModel.kt:196). */
export class SettingsBlock {
  readonly name: string;
  readonly line: string;
  readonly key: string;
  readonly at: number;
  readonly wrong: boolean;

  constructor(name: string, line: string, key: string, at: number, wrong: boolean) {
    this.name = name;
    this.line = line;
    this.key = key;
    this.at = at;
    this.wrong = wrong;
  }
}

/** `SettingsPick` (SettingsModel.kt:198). */
export class SettingsPick {
  readonly name: string;
  readonly line: string;
  readonly key: string;
  readonly at: number;
  readonly kind: string;
  readonly broken: boolean;

  constructor(name: string, line: string, key: string, at: number, kind: string,
    broken: boolean = false) {
    this.name = name;
    this.line = line;
    this.key = key;
    this.at = at;
    this.kind = kind;
    this.broken = broken;
  }
}

/** `photosText(u)` (SettingsModel.kt:478-479). */
export function photosText(u: SettingsUse): string {
  return `${u.photos} ${u.photos === 1 ? 'photo' : 'photos'}, ${sizeText(u.bytes)}`;
}

/** `clearSheet(source, use)` (SettingsModel.kt:960-967). */
export function clearSheet(source: SettingsSource | null, use: SettingsUse | null): SettingSheet {
  const title: string = `${source === null ? 'clear cache' : `clear ${source.label}`}?`;
  const keep: string = source === null ? 'keep cache' : 'keep photos';
  const u: SettingsUse | null = use === null ? null
    : (source === null ? (use.bytes > 0 ? use : null) : (use.photos > 0 ? use : null));
  if (u === null) {
    return new SettingSheet(MenuForm.Dlg, title, ['no photos', keep], [], [], 1, false, 0, -1, -1,
      false, false, false, null, [], false, false);
  }
  const items: string[] = [photosText(u), source === null ? 'clear cache' : 'clear photos', keep];
  return new SettingSheet(MenuForm.Dlg, title, items, [], [], 1, false, 0, items.length - 1, -1,
    false, false, true, null, [], false, false);
}

/** `blockedSheet(rows)` (SettingsModel.kt:969-972). */
export function blockedSheet(rows: SettingsBlock[]): SettingSheet {
  if (rows.length === 0) {
    return new SettingSheet(MenuForm.Sheet, 'blocked', ['no blocked images'], [], [], 0, true);
  }
  return new SettingSheet(MenuForm.Sheet, 'blocked',
    rows.map((r: SettingsBlock): string => r.name), [], [], 0, false, -1, -1, -1, false, false,
    false, null, [], false, false);
}

/** `unblockSheet(b)` (SettingsModel.kt:974). */
export function unblockSheet(b: SettingsBlock): SettingSheet {
  return new SettingSheet(MenuForm.Sheet, b.name, ['unblock'], [], [], 0);
}

/** `pickedSheet(rows)` (SettingsModel.kt:998-1001). */
export function pickedSheet(rows: SettingsPick[]): SettingSheet {
  if (rows.length === 0) {
    return new SettingSheet(MenuForm.Sheet, 'picked', ['no picked images'], [], [], 0, true);
  }
  return new SettingSheet(MenuForm.Sheet, 'picked',
    rows.map((r: SettingsPick): string => r.name), [], [], 0, false, -1, -1, -1, false, false,
    false, null, [], false, false);
}

/** `pickedRowSheet(p, withheld)` (SettingsModel.kt:1003-1018). */
export function pickedRowSheet(p: SettingsPick, withheld: boolean = false): SettingSheet {
  if (withheld && p.broken) {
    const items: string[] = ['try again opens with the unlock', 'undo pick', 'try again'];
    return new SettingSheet(MenuForm.Sheet, p.name, items, [], [], 1, false, -1, 1, -1, false, false,
      false, null, [], true, false);
  }
  const items: string[] = ['undo pick'];
  if (p.broken) {
    items.push('try again');
  }
  return new SettingSheet(MenuForm.Sheet, p.name, items, [], [], 0);
}

/** `creditsSheet(credits)` (SettingsModel.kt:1020-1030). */
export function creditsSheet(credits: SettingsCredit[]): SettingSheet {
  if (credits.length === 0) {
    return new SettingSheet(MenuForm.Sheet, 'art credits', ['no credits'], [], [], 0, true);
  }
  return new SettingSheet(MenuForm.Sheet, 'art credits',
    credits.map((c: SettingsCredit): string => c.name), [], [],
    0, false, -1, -1, -1, false, false, false, null, [], false, false);
}
