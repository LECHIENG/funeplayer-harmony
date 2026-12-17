// The product shell: the home menu, the page stack and the transition painter,
// driven by one frame pump and one input gate.
//
// This is the port of `Launcher.kt`'s `LauncherPages` (the app shell, not a kit
// file), reduced to what M1 has: home -> hub -> now playing -> back. What is
// wired here is exactly the seam the kit layers were ported for:
//
//   * one window geometry -> `kit/Geo.ets` -> one `Scale` per surface. Nothing
//     in this file fits a reference board into a canvas: the Scale already
//     carries `ppu`, `left`, `widthPx` and the folded-in safe areas, and the
//     canvas is the window, so a draw is `translate(scale.left, 0)` and a touch
//     is `x - scale.left`.
//   * `PageStack<MusicEntry>` with all nineteen constructor arguments, the
//     `ends` callback routed into `MovePaint.ends`.
//   * `stack.frame(now)` from a frame pump that sleeps while nothing moves.
//   * `InputGate.touch` / `InputGate.key` as the only input entry points.
//
// What M1 does not have yet, and this file does not pretend otherwise:
//   * `MusicTypes` / `MusicChromes` are not wired: the chrome builders need the
//     measurer / shaper, and `MovePaint.chromeDraw` is a stub, so a page's
//     chrome is null and nothing draws a header. `kindOf`, `pageBack` and
//     `enter` read the model directly instead of going through the registry.
//   * The hub page is the `HubPagePaint` stand-in (hairline rows), and its
//     model is seeded with a small fake hub map: there is no library until M2.
//   * Opening now playing from the hub is a tap anywhere on the page, standing
//     in for "tap a song" until the library and the `PlayOpen` arming chain land.
//   * Overlays, toasts, quickplay, seek-hold, the saver and the volume HUD are
//     not wired; `stack.open` is never called.

import { window, display, LengthMetricsUnit, FrameCallback } from '@kit.ArkUI';
import { Action as InputKeyAction, inputConsumer, KeyCode, KeyEvent as InputKeyEvent } from '@kit.InputKit';
import { common, bundleManager, appRecovery } from '@kit.AbilityKit';
import { batteryInfo } from '@kit.BasicServicesKit';
import {
  SavedStack, StackKeep, restoreStack, restoredSearch, savedStack, stackFrom, stackSaved,
} from '../stack/StackSaver';
import { common2D, drawing, displaySync } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { uri } from '@kit.ArkTS';
import { Tok } from '../gen/Tok';
import { Lrclib, LyricQuery, OnlineLyric } from '../online/Lrclib';
import { LyricSourcePrefs, LyricSourceStore, Netease, SRC_LRCLIB, SRC_NETEASE, SRC_ORDER } from '../online/LyricSources';
import { OnlineHttp } from '../online/Http';
import { OnlineScrobbler } from '../online/Scrobble';
import { ArtistPhotoSource, ArtBlock, ArtCredit, ArtPick, ArtPhotoRef, ArtSource, ArtUsage } from '../online/ArtistPhoto';
import { NpBackdrop, NpPicture } from '../kit/np/NpBackdrop';
import { Accent } from '../kit/Accent';
import { Scale, Surface, Window, px, Role, Roles, roleFont, rolePx, Case } from '../kit/Fonts';
import { Edges } from '../kit/Edges';
import { Layout, pen64Px } from '../kit/Layout';
import { RowSpec } from '../kit/np/ThumbFade';
import { TextFace, Word, textWidth, word, wordShapes, resetWordShapes } from '../kit/text/Words';
import { Lang } from '../kit/text/Lang';
import { image } from '@kit.ImageKit';
import { GlyphFaces, drawWord } from '../kit/text/Draw';
import { geoScale, windowOf, windowOfAppStorage } from '../kit/Geo';
import { WindowBars } from '../kit/WindowBars';
import { Band, groundBands } from '../kit/Ground';
import { PageStack, PageKind, Phase, Turn } from '../kit/stack/PageStack';
import { MovePaint } from '../kit/stack/MovePaint';
import { HomeSide, PageSide } from '../kit/stack/MoveCtx';
import { KeyTile, PagePaint, clipped, layered, layersDrawn, resetLayers } from '../kit/stack/MoveTypes';
import { PlainPagePaint } from '../kit/stack/PlainPagePaint';
import { PlayOpen, PlayOpenState } from '../kit/stack/PlayOpen';
import {
  InputGate, KeyEvent as GateKey, PointerSample, TouchEvent as GateTouch,
  ACTION_CANCEL, ACTION_DOWN, ACTION_MOVE, ACTION_UP, KEY_ACTION_DOWN, KEY_ACTION_UP, KEYCODE_BACK,
} from '../kit/stack/InputGate';
import { MoveEnds, MoveForms, MoveKind, NpForm, PageMove } from '../kit/motion/PageMove';
import { Overlay, OverKind, OverlayGate, lerp } from '../kit/motion/Motion';
import { OverlayFrame } from '../kit/motion/OverlayFrame';
import { VolumeAct, VolumeHud, VolumePos } from '../kit/overlay/Volume';
import {
  VolumeMeasure, VolumeParts, volumeFrame, volumeLayer,
} from '../kit/overlay/VolumeLayer';
import { Glow } from '../kit/Glow';
import { audio } from '@kit.AudioKit';
import audioprobe, { AudioProbeResult } from 'libaudioprobe.so';
import { PcmFormat, RendererSink, RendererSinkObserver } from '../kit/play/RendererSink';
import { Curves } from '../kit/motion/Curves';
import { MusicEntry } from '../kit/screens/host/MusicModels';
import { Hold, Refuse, SeekHold, SeekPlayer } from '../kit/screens/host/SeekHold';
import { EdgeScrub } from '../kit/scrub/EdgeScrub';
import { MusicPage, PageModel, PageModels, headerWord, pivotsOf } from '../kit/screens/music/MusicPage';
import { GalleryPanel, GalleryPanelCtrl } from './PhotoGallery';
import {
  albumPushKind, colFire, colPushKind, musicEntry, isNp, musicPopKind, npCloseForm, npOpenForm,
} from '../kit/screens/music/MusicEntry';
import { HubModel, hubPickAtDrop, hubPicked } from '../kit/screens/music/hub/HubModel';
import { HubPane } from '../kit/screens/music/hub/HubPane';
import { HubState } from '../kit/screens/music/hub/HubState';
import { MusicSet, SearchSet, QUERY_CELL, scanShown, scanSongs } from '../kit/screens/music/hub/HubSet';
import { MAX_BYTES, searchBytes, searchWord } from '../kit/screens/music/search/SearchQuery';
import { HubPagePaint, hubPitch, hubScrollInto } from '../kit/screens/music/hub/HubPagePaint';
import { HubGrid } from '../kit/screens/music/hub/HubGrid';
import { HubMap, letterOf, hubThumbs, hubCollection } from '../kit/screens/music/hub/HubMap';
import { accentShown } from '../kit/screens/host/DeleteExits';
import { ShellHomePanel, LauncherHomePaint, projectedBounds } from '../kit/screens/host/HomeHostPaint';
import { HomeEntry, HomeGeo, HomeInk, HomeLook, HomeMenu, homeRingRect } from '../kit/home/Home';
import { M3, qpProjection, t6 } from '../kit/proj/Proj';
import { drawHomeMenu, measureHomeInk, warmHomeGlow } from '../kit/home/HomeDraw';
import { NpLayout } from '../kit/np/NpLayout';
import { AdjustHit, AdjustHud, AdjustInk, adjustHud, FieldPress, FieldSheet, OffsetSheet } from '../kit/np/AdjustHud';
import { LyricsOffset } from '../lyrics/LyricsOffset';


import { LocalLibrary } from '../kit/library/LocalLibrary';
import { QueueView } from '../kit/library/QueueView';
import { PlaylistRec, SongRec } from '../kit/library/Store';
import { MAX_SELECT, pickFiles } from '../kit/library/Picker';
import { scanFolder, folderScanSelfCheck, dirPathOf } from '../kit/library/FolderScan';
import { m3uSelfCheck } from '../kit/library/M3u';
import { localLyrics, localLyricsSelfCheck } from '../kit/library/LocalLyrics';
import { lyricCacheSelfCheck } from '../online/LyricCache';
import { LyricsOffsetStore, lyricOffsetSelfCheck } from '../lyrics/LyricsOffsetStore';
import { Player, PlayerLibrary, PlayerStore, PlayRequest } from '../kit/play/Player';
import { Codec, EngineEvent, Format, Output, PlayState, Track } from '../kit/play/Engine';
import { Crossfeed, EqCurve, EqView, Outputs, ReplayGain, Root, Sound, Tube } from '../kit/api/Engine';
import {
  DateClock, SinkEvents, SinkLog, SourceResolver, TrackSource,
} from '../kit/play/Audio';
import { PcmSink } from '../kit/play/PcmSink';
import { MediaSession, SessionLog, SessionRow, SessionSink } from '../kit/play/Session';
import { SoundOut } from '../kit/play/SoundOut';
import { SoundStore } from '../kit/play/SoundStore';
import { PlayStore, SavedPlayState } from '../kit/play/PlayStore';
import { StatusCanvasPainter, clockText, npStatus, statusInkOf } from '../kit/StatusBar';
import { Play as StatusPlay, StatusState, statusRow } from '../kit/Status';
import { npStatusAlpha } from '../kit/np/NpPaint';
import { KeepOn, SaverGate, charges, gateArms } from '../kit/screens/saver/SaverGate';
import { SystemTimer } from '../kit/play/Live';
import {
  QP_PLAYING, QpBoxes, QpInk, QpLayout, QpPan, QpTile, QpTiles, QpTrack, QuickplayPress,
  QuickplayScroll, drawQuickplayPanel, measureQpInk, menuPeek, peekHit, qpAlpha, qpBoxes,
  qpMenuLook,
} from '../kit/quickplay/Quickplay';
import { QpData, QpItem, QpKind, qpKindOf, qpResumes, qpTiles } from '../kit/quickplay/QpItem';
import { NpHalf, npFlat } from '../kit/np/NpSplit';
import { NpHalfInk, NpPagePaint } from '../kit/np/NpPagePaint';
import { Ink, Inks, NpInks, NpMeasure, Scheme } from '../kit/np/NpDraw';
import { NowPlayingModel, NpAct, NP_ACT_NAMES } from '../kit/np/NowPlayingModel';
import { LyricsForm, LyricsStyle } from '../kit/np/LyricsModel';
import { FAV_ADDED, FAV_REMOVED, LIST_CARD_GONE, npInfoTrack } from '../kit/np/NpFeed';
import {
  Anchor, NpShown, PlayerState, Repeat, Row as NpRow, ArtRef as NpArtRef,
  artCover, artEmbedded, artTrack,
} from '../kit/np/Track';
import {
  ArtRef, Card, Eq, Kind, Listing, PlayPrefs, PlayThrough, Quickplay, ResumeMode, Row, ScanProgress,
  ScrobbleService, ScrobbleView, StateCell, libraryView, setLibraryView,
} from '../kit/api/Library';
import { NoArtHold, NpOnAct, NpOnSeek, NpTouch } from '../kit/np/NpLayer';
import { Arbiter, ListTouch, Pan, Swipes, Tap } from '../kit/touch/Arbiter';
import { GestureEdge, Slop, Swipe } from '../kit/touch/Gesture';
import { SwipeClose } from '../kit/MenuLayer';
import { Kind as ScrollKind, Track as ScrollTrack } from '../kit/touch/Scroll';
import { ThumbProps, ThumbRect, thumbProps, trackThumbOf } from '../kit/Thumb';
import { drawThumb } from '../kit/np/LyricsDraw';
import { RowKind } from '../kit/Rows';
import { pivotBy, pivotPan, PivotPage } from '../kit/screens/music/PivotPage';
import { PlaylistsModel, PlaylistsPaint, playlistsGeo } from '../kit/screens/music/lists/Playlists';
import { ListViewPaint, ListViewModel, listViewGeo } from '../kit/screens/music/lists/ListView';
import { ListPane } from '../kit/screens/music/lists/ListPane';
import { QueueModel } from '../kit/screens/music/queue/QueueModel';
import { QueuePaint, queueGeo } from '../kit/screens/music/queue/QueuePaint';
import {
  ALBUM_ADD, ALBUM_SHUFFLE, AlbumGeo, AlbumModel, AlbumPaint, albumChrome, albumDraw,
} from '../kit/screens/music/album/Album';
import {
  ARTIST_ALBUMS, ARTIST_SONGS, ArtistGeo, ArtistModel, ArtistPane, ArtistPaint, RING_ADD,
  RING_SHUFFLE, artistChrome, artistDraw, artistSide,
} from '../kit/screens/music/artist/Artist';
import { RING_HALF } from '../kit/screens/music/artist/Rings';
import {
  AimKind, HeaderLook, RowPivot, RowsPane, SETTINGS, SettingKind, SettingLook, SettingRow, SettingSheet,
  SettingsModel, pivotNames, settingRowAt, valueSheet,
} from '../kit/screens/music/settings/SettingsModel';
import {
  SettingsDraw, SettingsPaint, settingsChrome, settingsDraw,
} from '../kit/screens/music/settings/SettingsPaint';
import { RowsDraw, RowsLayer, switchThumb as rowsSwitchThumb } from '../kit/screens/music/settings/RowsLayer';
import { EqDraw, eqDraw } from '../kit/screens/eq/EqDraw';
import { EqActs, EqId, EqLine, EqLook, EqPane, EqRowAdjust } from '../kit/screens/eq/EqPage';
import { EqRowsPane } from '../kit/screens/eq/EqRowsPane';
import { EqModel } from '../kit/screens/eq/EqModel';
import { EqPaint } from '../kit/screens/eq/EqPaint';
import { eqLayer } from '../kit/screens/eq/EqLayer';
import { CORRECTION_HEADER, EQ_HEADER, EngineEq, eqProfileText } from '../eq/EngineEq';
import { LocalEq, eqValueText } from '../eq/EqEngine';
import { TypedAsk, TypedRun, editorForm } from '../kit/screens/host/TypedEntry';
import { EntryInk, entryField, entryInk, entryPanel } from '../kit/screens/host/TypedEntryPaint';
import { kept } from '../kit/Scale';
import {
  LookStore, OFF, Offered, SettingActKind, SettingKey, SettingsBlock, SettingsCredit, SettingsFolder,
  SettingsInfo, SettingsPick, SettingsSource, SettingsUse, WithheldSheet,
  aboutSheet, blockedSheet, clearSheet, creditsSheet, foldersSheet, lookPick, pickOf, pickedResume,
  pickedRowSheet, pickedSheet, pickedThrough, rebuildSheet, removeFoldersSheet, scrobbleSheet,
  settingRows, sleepActAt, sleepLeftMinutes, sleepSheet, soundWithBalance, soundWithPick,
  throughSheet, unblockSheet, withheldRows, withheldSheet,
} from '../settings/SettingsModel';
import { Look } from '../settings/Look';
import { SaverMode } from '../kit/screens/saver/SaverGate';
import { Saver } from '../kit/saver/Saver';
import { SaverWordsFeed } from '../kit/saver/SaverWords';
import { SaverSlotFeed } from '../kit/saver/SaverLay';
import { MV_STAGE } from '../kit/saver/mv/MvStage';
import { motionParity } from '../kit/motion/MotionParity';
import { siteParity } from '../kit/SiteAudit';
import { RangeAdjust, RangeRows, SettingAdjust, adjustOf } from '../settings/RangeAdjust';
import {
  AlbumColDraw, AlbumColGeo, AlbumColModel, AlbumColPaint, albumColDraw,
} from '../kit/screens/music/albcol/AlbumCol';
import { scrollInto } from '../kit/Focus';
import { HubActKind } from '../kit/screens/music/hub/HubTypes';
import {
  ADD, ADD_TO_PLAYLIST, ADD_TOAST, DELETE, DELETE_ASK, DELETE_PLAYLIST, GO_TO_ALBUM, GO_TO_ARTIST, INFO,
  KEEP_PLAYLIST, MOVE_DOWN, MOVE_UP, OPEN_ALBUM, OPEN_PLAYLIST, PIN, PLAY, PLAY_NEXT, REMOVE,
  RENAME_PLAYLIST,
  PLAY_NEXT_TOAST, SHUFFLE, SheetKind, SheetFrom, SheetTarget, UNPIN, UNPIN_QP, sheetItems, sheetWords,
} from '../kit/screens/music/overlay/Sheets';
import { infoLines, infoMax64 } from '../kit/screens/music/overlay/TrackInfo';
import { Toast, ToastInk, toastPlace, toastSurface } from '../kit/Toast';
import { drawToast, toastInk } from '../kit/ToastDraw';
import { Gallery } from './Gallery';
import type { ArtImage } from '../kit/art/Art';
import { ArtKey, decodePixelArt, picOf } from '../kit/art/Art';
import { NpWarm } from '../kit/np/NpArt';
import { Chrome, chromeOf } from '../kit/Chrome';
import { Jump, JumpCells, JumpGrid, JumpInk, JumpScroll, jumpGridDraw, jumpInk } from '../kit/JumpGrid';
import { Menu, MenuForm } from '../kit/Menu';
import { FAV_ADD, FAV_REMOVE, INFO as KEY_INFO, KEY_QUEUE, KEY_REPEAT, KEY_SHUFFLE, LYRICS_OFFSET, NpKeyVerb, npKeyWords } from '../kit/screens/host/NpKeys';
import { NOW_PLAYING } from '../kit/screens/music/hub/HubTitles';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import { fileIo, picker } from '@kit.CoreFileKit';
import { MenuInk, MenuPlan } from '../kit/MenuInk';
import { menuInk, menuLayer } from '../kit/MenuDraw';

/** `PIN_TOAST` / `UNPIN_TOAST` (SheetActs.kt:18-19): what the pin words answer with. */
const PIN_TOAST: string = 'Pinned to Quickplay.';
const UNPIN_TOAST: string = 'Unpinned from Quickplay.';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';

/** `CUT_GROW` (HomeHost.kt:133): how far the ring's rect grows before the panel is cut out of it. */
const CUT_GROW: number = 2;

/** One frame, in ms, as the pair below counts it. The pump itself ticks on VSync. */
const FRAME_MS: number = 16;

/**
 * `sheetPush`'s two frames, in ms: how long the cut push has to start a turn.
 * The original asks for two frames; the port keeps the ms approximation the
 * timer pump needed.
 */
const PAIR_FRAMES_MS: number = 2 * FRAME_MS;

/** HarmonyOS can deliver one back press as both a key event and `onBackPress`. */
const BACK_GUARD_MS: number = 200;

/** How many frames the search field's focus request is retried before it is given up. */
const SEARCH_FOCUS_TRIES: number = 30;

/** How many rows one play request reads; the picker caps an import at 500 files. */
const MAX_QUEUE: number = 500;

/** How many unbalanced save-stack frames the probe in `draw` reports. */
const SAVE_PROBE_MAX: number = 24;

/** How many frames after a turn lands the probe in `draw` reports. */
const LAND_PROBE_FRAMES: number = 4;

/** How many frames of a turn the probe in `draw` reports. */
const TURN_PROBE_FRAMES: number = 3;

/** How many frames of a pivot switch the probe in `pump` reports. */
const SWITCH_PROBE_FRAMES: number = 3;

/** How many pump ticks the clock probe reports. */
const PUMP_PROBE_FRAMES: number = 24;

/**
 * The `side build` probe: a `sideOf` build (the branch's factory + paint
 * construction, what the branch pays every frame it is drawn) at or over
 * `SIDE_BUILD_PROBE_MS` is reported with its branch, cost, and how many words
 * the build shaped, up to `SIDE_BUILD_PROBE_LINES` times.
 */
const SIDE_BUILD_PROBE_MS: number = 1;
const SIDE_BUILD_PROBE_LINES: number = 240;

/** The `side build` probe's branch id: which sideOf branch built this paint. */
function sideKindOf(paint: PagePaint): number {
  if (paint instanceof HubPagePaint) {
    return 1;
  }
  if (paint instanceof PlaylistsPaint) {
    return 2;
  }
  if (paint instanceof ListViewPaint) {
    return 3;
  }
  if (paint instanceof QueuePaint) {
    return 4;
  }
  if (paint instanceof AlbumPaint) {
    return 5;
  }
  if (paint instanceof ArtistPaint) {
    return 6;
  }
  if (paint instanceof AlbumColPaint) {
    return 7;
  }
  if (paint instanceof SettingsPaint) {
    return 8;
  }
  if (paint instanceof EqPaint) {
    return 9;
  }
  if (paint instanceof NpPagePaint) {
    return 10;
  }
  return 0;
}

/**
 * The jank probe: a frame whose VSync gap is over 17 ms (a 90 Hz panel's 11 ms
 * budget plus a missed frame's slack) is reported, with what the frame was
 * doing, up to `JANK_PROBE_FRAMES` times. Used to find the transitions and
 * panels that actually drop frames on the device instead of guessing.
 */
const JANK_MS: number = 17;
const JANK_PROBE_FRAMES: number = 240;
/** Diagnostic: read the canvas save count / matrix / clip every frame (measured ~0 ms). */
const FRAME_GEOM_PROBE: boolean = true;

/**
 * `QP_ART_ASKS_PER_FRAME`: how many quickplay cover decodes one frame may start.
 * A cold start wants the whole panel (seven covers); asking for all of them in
 * one frame made the answers land in a burst after a second of reading.
 */
const QP_ART_ASKS_PER_FRAME: number = 2;

/** `AHEAD_ROWS`: how many rows past the window covers are read — HubLayer.kt:114. */
const AHEAD_ROWS: number = 2;

/** `f32`: round to float32, so tracking math matches the kit's Float口径. */
function f32(v: number): number {
  return Math.fround(v);
}

/** `LEAD_MS` (MusicHost.kt:324): the overlay lead when there is no refresh rate to read. */
const LEAD_MS: number = 17;

/** `MS_PER_S` (MusicHost.kt:325). */
const MS_PER_S: number = 1000;

/**
 * `displayLead(hz)` — MusicHost.kt:329: the overlay's lead in ms, from the
 * display's refresh rate; 17 ms when there is no rate to read.
 *
 * `Math.round(Float)` is `floor(x + 0.5f)` in Float, so both the division and
 * the add are rounded to float32 here.
 */
function displayLead(hz: number | null): number {
  if (hz === null || hz <= 0) {
    return LEAD_MS;
  }
  return Math.floor(f32(f32(f32(MS_PER_S) / f32(hz)) + 0.5));
}

/**
 * The home menu's rows.
 *
 * Sourced from `app/.../launcher/ui/Home.kt:26` (`HomeKey`), then minus the rows
 * this port deliberately does not ship:
 *   * `apps` — listing installed apps is out of scope for this port (decided, not
 *     deferred). The Android sub line would also need `bundleManager`, so there
 *     is nothing to fall back to.
 *   * `retry` — belongs to the Android "safe home" recovery flow, not ported.
 *
 * The subtitles are the enum's own `sub` strings, lower case as written; the
 * draw layer upper-cases them. Albums, artists, songs and genres are the *sub*
 * line of music; queue lives under playlists and about under settings.
 *
 * Do not add rows here without checking that the row is actually in scope.
 */
const HOME_KEYS: string[][] = [
  ['Music', 'albums artists playlists songs genres'],
  ['Playlists', 'now playing saved'],
  ['History', 'recent new'],
  ['Pictures', 'gallery camera'],
  ['Settings', 'output library display power'],
];

/** `HomeEntry` over a `HOME_KEYS` row. */
class HomeRow implements HomeEntry {
  word: string;
  sub: string;
  ring: boolean;

  constructor(word: string, sub: string) {
    this.word = word;
    this.sub = sub;
    this.ring = false;
  }
}

/** `NpOnAct` over the shell: the back ring pops, the transport acts drive the machine. */
class ShellActs implements NpOnAct {
  private readonly shell: Index;

  constructor(shell: Index) {
    this.shell = shell;
  }

  act(a: number): void {
    if (a === NpAct.Back) {
      this.shell.backFromPage();
      return;
    }
    if (a === NpAct.Favorite) {
      this.shell.toggleFavoriteNowPlaying();
      return;
    }
    const tr = this.shell.transportOf();
    if (tr === null) {
      hilog.info(DOMAIN, TAG, 'np act %{public}s (no transport)', NP_ACT_NAMES[a]);
      return;
    }
    if (a === NpAct.Toggle) {
      tr.toggle();
    } else if (a === NpAct.Shuffle) {
      tr.shuffle(!tr.state().shuffle);
    } else if (a === NpAct.Repeat) {
      tr.cycleRepeat();
    } else if (a === NpAct.Queue) {
      // `NpAct.Queue -> host.openQueue()` (NowPlayingHost.kt): the queue page is
      // pushed over now playing.
      if (!this.shell.openQueue()) {
        hilog.info(DOMAIN, TAG, 'np act queue refused (not at rest over np)');
      }
      return;
    } else if (a === NpAct.Lyrics) {
      // `NpAct.Lyrics -> lyricsOpen(false)` (NpInput.ets:145-148 / MusicHost.kt:2942):
      // the mark tap opens the synced lyric page.
      this.shell.npLyricsOpen(false);
      return;
    } else if (a === NpAct.LyricsOther) {
      // `NpAct.LyricsOther -> m.cancelTouch(); lyricsOpen(true)` (NpInput.ets:149-153):
      // the MV mark hold asks for the MV lyric style.
      this.shell.npLyricsOpen(true);
      return;
    } else if (a === NpAct.LyricsSheet) {
      // `NpAct.LyricsSheet -> openOffset()` (MusicHost.kt:2968): the lyric-offset
      // sheet opens over now playing; `offsetOpen` holds the original's gate.
      this.shell.openOffset();
      return;
    } else if (a === NpAct.Controls) {
      // `NpAct.Controls -> host.controls()` (NowPlayingHost.kt): a tap on the
      // artwork opens the volume HUD, which carries pause and prev / next.
      this.shell.openControls();
      return;
    } else {
      // Info / lyrics are pages this build does not have.
      hilog.info(DOMAIN, TAG, 'np act %{public}s (no page in this build)', NP_ACT_NAMES[a]);
    }
    this.shell.redraw();
  }
}

/**
 * `PaneActs` (MusicHost.kt:2500-2550): what an EQ page's pane may ask the shell
 * to do, one per page.
 *
 * What lands, and what does not. `now`, `sheet`, `fields`, `adjust`, `focus`,
 * `toast`, `close`, `handOff` and `launch` run the shell's own answers;
 * `fields` opens the host's own field run (`openFields`, MusicHost.kt:3030-3037),
 * whose menu, pick and choice swap are ported, while the half that shows the
 * sheet's own adjust HUD over the sheet (`fieldTap` / `fieldBack` /
 * `fieldNumber` / `fieldHold`, MusicHost.kt:3164-3219) is not. The original's
 * `sheet` also files an `EqSheet` in `eqSheets`, so that the host can call
 * `closed` when the sheet goes away unpicked (MusicHost.kt:2188-2202) and
 * `cardOver` can tell a card sheet (`keep`, MusicHost.kt:1948-1951). `closed`
 * is delivered now; `card` is filed but has no reader, because `cardOver` /
 * `cardEnd` (MusicHost.kt:1948-1958) are not ported. `close` / `handOff` read
 * the field run's overlay first and `own` otherwise (MusicHost.kt:2538, :2543).
 */
class PaneActs implements EqActs {
  private readonly shell: Index;
  private readonly m: EqModel;
  /** `own` (MusicHost.kt:2501): the overlay the last `sheet` opened. */
  private own: Overlay | null = null;
  /** `run` (MusicHost.kt:2502): the field run the last `fields` opened. */
  private run: FieldRun | null = null;

  constructor(shell: Index, m: EqModel) {
    this.shell = shell;
    this.m = m;
  }

  now(): number {
    return Date.now();
  }

  sheet(sheet: SettingSheet, pick: (i: number) => boolean, closed: () => void, keep: boolean): boolean {
    if (!this.shell.eqLive(this.m)) {
      return false;
    }
    // `EqSheet(closed, sheet.form == MenuForm.Sheet && !keep)` (MusicHost.kt:2508)
    // and the pick wrapper that remembers `picked` (:2509).
    const e: EqSheet = new EqSheet(closed, sheet.form === MenuForm.Sheet && !keep);
    e.over = this.shell.openSettingSheet(sheet, (i: number): boolean => {
      const took: boolean = pick(i);
      if (took) {
        e.picked = true;
      }
      return took;
    });
    if (e.over === null) {
      return false;
    }
    this.shell.eqSheets.push(e);
    this.own = e.over;
    return true;
  }

  fields(sheet: FieldSheet): boolean {
    if (!this.shell.eqLive(this.m) || !this.shell.openFields(sheet)) {
      return false;
    }
    this.run = this.shell.fieldRun;
    this.own = null;
    return true;
  }

  adjust(make: (hud: AdjustHud, done: (ok: boolean) => void) => EqRowAdjust): boolean {
    return this.shell.openEqAdjust(this.m, make);
  }

  focus(key: string): void {
    this.m.focusKey(key);
    this.m.poke();
  }

  toast(line1: string, line2: string): void {
    this.shell.showToast(line1, line2, false);
  }

  /** `run?.takeIf { it === fieldRun }?.over ?: own` (MusicHost.kt:2538, :2543). */
  private ownOrRun(): Overlay | null {
    const r = this.run;
    if (r !== null && r === this.shell.fieldRun && r.over !== null) {
      return r.over;
    }
    return this.own;
  }
  close(): void {
    const o: Overlay | null = this.ownOrRun();
    const stack = this.shell.stack;
    if (o !== null && stack !== null && o === stack.overlay) {
      stack.close();
    }
  }

  handOff(): void {
    const o: Overlay | null = this.ownOrRun();
    const stack = this.shell.stack;
    if (o !== null && stack !== null && o === stack.overlay) {
      stack.cutOverlay(o, false);
    }
  }

  launch(block: () => void): void {
    block();
  }
}

/**
 * `EqSheet` (MusicHost.kt:3957-3961): one EQ sheet the host filed, so that
 * `closed` runs when its overlay goes away unpicked. `card` says the sheet is a
 * full sheet that does not keep the page (`MenuForm.Sheet && !keep`); the port
 * files it, but `cardOver` / `cardEnd` (MusicHost.kt:1948-1958) are not ported,
 * so nothing reads it.
 */
class EqSheet {
  readonly closed: () => void;
  readonly card: boolean;
  /** `over` (MusicHost.kt:3958): the overlay `sheet` opened. */
  over: Overlay | null = null;
  /** `seen` (MusicHost.kt:3959): the overlay was the stack's on some emission. */
  seen: boolean = false;
  /** `picked` (MusicHost.kt:3960): a pick answered true, so `closed` is not owed. */
  picked: boolean = false;

  constructor(closed: () => void, card: boolean) {
    this.closed = closed;
    this.card = card;
  }
}



/**
 * `FieldRun` (MusicHost.kt:3942-3955): one open field sheet and what the host
 * remembers about it.
 *
 * `track` is the lyric-offset run's own (`openOffset`, MusicHost.kt:3022-3028),
 * which `offsetSync` reads. `hold` belongs to `menuHost.hold`, which this port's
 * sheet has no long-press for, and the entry / reopen / gen fields' only reader
 * (`fieldReturn`, MusicHost.kt:3221-3244) is not ported either — they stay at
 * their original defaults.
 */
class FieldRun {
  readonly sheet: FieldSheet;
  readonly owner: MusicEntry | null;
  readonly reopens: () => boolean;
  readonly ends: () => boolean;
  /** `over` (MusicHost.kt:3943): the overlay the field sheet is on. */
  over: Overlay | null = null;
  /** `entry` (MusicHost.kt:3944): the sheet is away for a typed entry. */
  entry: boolean = false;
  /** `reopen` (MusicHost.kt:3945). */
  reopen: boolean = false;
  /** `gen` (MusicHost.kt:3946). */
  gen: number = 0;
  /** `held` (MusicHost.kt:3947). */
  held: number = 0;
  /** `at` (MusicHost.kt:3948): the row whose choice is open. */
  at: number = 0;
  /** `want` (MusicHost.kt:3949): the sheet asked for its adjust HUD. */
  want: boolean = false;
  /** `live` (MusicHost.kt:3950): a field is being edited. */
  live: boolean = false;
  /** `choice` (MusicHost.kt:3951): the sheet swapped in for a row's choice. */
  choice: SettingSheet | null = null;
  /** `act` (MusicHost.kt:3952): the menu's pick while the choice is open. */
  act: ((i: number) => boolean) | null = null;
  /** `scrim` (MusicHost.kt:3954): the menu's scrim while the choice is open. */
  scrim: (() => boolean) | null = null;

  readonly track: number | null;

  constructor(sheet: FieldSheet, owner: MusicEntry | null, reopens: () => boolean,
    track: number | null, ends: () => boolean) {
    this.sheet = sheet;
    this.owner = owner;
    this.reopens = reopens;
    this.track = track;
    this.ends = ends;
  }
}

/**
 * `swipes.pan` for a pivot page: the host's adapter around `pivotPan`.
 *
 * The original rebuilds `Swipes` per composition with the top page's model in
 * hand (`Launcher.kt:1343`); this port builds `swipes` once per geometry, so the
 * model and the chrome are looked up when the pan begins. Everything else is the
 * ported `pivotPan`, including its `ok()` predicate.
 */
class HostPan implements Pan {
  private readonly make: () => Pan | null;
  private inner: Pan | null = null;

  constructor(make: () => Pan | null) {
    this.make = make;
  }

  begin(x: number, origin: number, downX: number, downY: number): boolean {
    const p = this.make();
    this.inner = p;
    return p === null ? false : p.begin(x, origin, downX, downY);
  }

  drag(x: number): void {
    const p = this.inner;
    if (p !== null) {
      p.drag(x);
    }
  }

  end(s: number): void {
    const p = this.inner;
    this.inner = null;
    if (p !== null) {
      p.end(s);
    }
  }

  cancel(): void {
    const p = this.inner;
    this.inner = null;
    if (p !== null) {
      p.cancel();
    }
  }
}

/**
 * `homePan` (HomeHost.kt:452-475): the quickplay panel's own drag, as the
 * arbiter's `Pan`.
 *
 * A finger that moves right carries the peeked panel out; one that starts inside
 * the peek box while the panel is in front and moves left carries it back. The
 * lift decides which end it runs to. The three answers are closures, because the
 * shell's own state (`qpPan`, `qpLayout`, `homeScale`) belongs to the struct.
 */
class HomePan implements Pan {
  private readonly onBegin: (x: number, origin: number, downX: number, downY: number) => boolean;
  private readonly onDrag: (x: number) => void;
  private readonly onEnd: (s: number) => void;

  constructor(onBegin: (x: number, origin: number, downX: number, downY: number) => boolean,
    onDrag: (x: number) => void, onEnd: (s: number) => void) {
    this.onBegin = onBegin;
    this.onDrag = onDrag;
    this.onEnd = onEnd;
  }

  begin(x: number, origin: number, downX: number, downY: number): boolean {
    return this.onBegin(x, origin, downX, downY);
  }

  drag(x: number): void {
    this.onDrag(x);
  }

  end(s: number): void {
    this.onEnd(s);
  }

  cancel(): void {
    this.onEnd(Swipe.None);
  }
}

/** `npNanosAt(now)` under the port's single `Date.now()` clock (NpPagePaint.ets:44-50). */
const NP_NANOS_PER_MS: number = 1000000;

/**
 * `musicHost.npPan` (MusicHost.kt:947-976): the now-playing page's own drag, as
 * the arbiter's `Pan` — what `Launcher.kt:1340-1341` hands the arbiter in place
 * of a pivot pan when a now-playing page is on top.
 *
 * A drag that finds a running seek continues it and its release commits the
 * position (:950, :961-964); any other horizontal drag locks the artwork slide
 * (:951-953) and the release either skips to the neighbour the slide ran to or
 * springs back — `slideUp` decides (:965-973). The answers are closures,
 * because the model, the halves and the transport all belong to the struct.
 */
class NpPan implements Pan {
  private readonly onBegin: (x: number, downX: number) => boolean;
  private readonly onDrag: (x: number) => void;
  private readonly onEnd: (s: number) => void;
  private readonly onCancel: () => void;

  constructor(onBegin: (x: number, downX: number) => boolean, onDrag: (x: number) => void,
    onEnd: (s: number) => void, onCancel: () => void) {
    this.onBegin = onBegin;
    this.onDrag = onDrag;
    this.onEnd = onEnd;
    this.onCancel = onCancel;
  }

  // 平移起点用按下点，而不是越过阈值时的当前点：slideLock 记下按下点后，
  // Arbiter 同一事件里的 drag(x) 立刻把这段位移补回，封面从第一帧就贴着手指走。
  begin(x: number, _origin: number, downX: number, _downY: number): boolean {
    return this.onBegin(x, downX);
  }

  drag(x: number): void {
    this.onDrag(x);
  }

  end(s: number): void {
    this.onEnd(s);
  }

  cancel(): void {
    this.onCancel();
  }
}

/**
 * `ListTouch`'s `Track` over one pane's `RowTrack` — the object `ListTouch` builds
 * for `rows` (Arbiter.kt:68-80), without the `cross` that re-seats a lazy list
 * this port does not have.
 *
 * `canMove` and `atEnd` are RowTrack.kt:93-95; `by` is the track's own, which is
 * what clamps to `max` and answers how much of the delta it used.
 */
class PaneTrack implements ScrollTrack {
  private readonly pane: HubPane;

  constructor(pane: HubPane) {
    this.pane = pane;
  }

  get canMove(): boolean {
    return this.pane.track.max > 0;
  }

  by(delta: number): number {
    return this.pane.track.by(delta);
  }

  atEnd(forward: boolean): boolean {
    const t = this.pane.track;
    return forward ? t.q >= t.max : t.q <= 0;
  }
}

/** `ColPageTrack`: the album column's `AlbumColModel.track` as a `ScrollTrack`. */
class ColPageTrack implements ScrollTrack {
  private readonly m: AlbumColModel;

  constructor(m: AlbumColModel) {
    this.m = m;
  }

  get canMove(): boolean {
    return this.m.track.max > 0;
  }

  by(delta: number): number {
    return this.m.track.by(delta);
  }

  atEnd(forward: boolean): boolean {
    const t = this.m.track;
    return forward ? t.q >= t.max : t.q <= 0;
  }
}

/**
 * `JumpTrack`: the jump grid's own offset as a `ScrollTrack`, the object
 * `rememberListTouch(Kind.Grid, s)` (JumpGrid.kt:418-420) builds for its
 * `FuneList`.
 *
 * The original's lazy list reports `offset()` in design units
 * (`(tops[i - 1] + firstVisibleItemScrollOffset) / sp`, JumpGrid.kt:432-458), so
 * `by` converts the finger's px delta at `stdPpu` and clamps to `limit()` — the
 * same clamp the lazy list's own scroll range gives it.
 */
class JumpTrack implements ScrollTrack {
  private readonly g: JumpGrid;
  private readonly sp: number;

  constructor(g: JumpGrid, sp: number) {
    this.g = g;
    this.sp = sp;
  }

  get canMove(): boolean {
    return this.g.limit() > 0;
  }

  by(delta: number): number {
    const before: number = this.g.offset;
    const want: number = before + delta / this.sp;
    const to: number = Math.min(Math.max(want, 0), this.g.limit());
    this.g.offset = to;
    return (to - before) * this.sp;
  }

  atEnd(forward: boolean): boolean {
    return forward ? this.g.offset >= this.g.limit() : this.g.offset <= 0;
  }
}

/** `ListPageTrack`: the list page's `ListPane.track` as a `ScrollTrack`. */
class ListPageTrack implements ScrollTrack {
  private readonly pane: ListPane;

  constructor(pane: ListPane) {
    this.pane = pane;
  }

  get canMove(): boolean {
    return this.pane.track.max > 0;
  }

  by(delta: number): number {
    return this.pane.track.by(delta);
  }

  atEnd(forward: boolean): boolean {
    const t = this.pane.track;
    return forward ? t.q >= t.max : t.q <= 0;
  }
}

/**
 * `AlbumPageTrack`: the album page's `AlbumModel.track` as a `ScrollTrack`.
 *
 * `RowTrack` has no `atEnd`, so the wrapper answers it from `q` and `max`, as
 * `ListPane.track`'s own adapter does.
 */
class AlbumPageTrack implements ScrollTrack {
  private readonly m: AlbumModel;

  constructor(m: AlbumModel) {
    this.m = m;
  }

  get canMove(): boolean {
    return this.m.track.max > 0;
  }

  by(delta: number): number {
    return this.m.track.by(delta);
  }

  atEnd(forward: boolean): boolean {
    const t = this.m.track;
    return forward ? t.q >= t.max : t.q <= 0;
  }
}

/**
 * `ArtistPaneTrack`: one artist pane's `RowTrack` as a `ScrollTrack`, the object
 * `artistTouch` (ArtistLayer.kt:71-84) builds for its `ListTouch`.
 */
class ArtistPaneTrack implements ScrollTrack {
  private readonly pane: ArtistPane;

  constructor(pane: ArtistPane) {
    this.pane = pane;
  }

  get canMove(): boolean {
    return this.pane.track.max > 0;
  }

  by(delta: number): number {
    return this.pane.track.by(delta);
  }

  atEnd(forward: boolean): boolean {
    const t = this.pane.track;
    return forward ? t.q >= t.max : t.q <= 0;
  }
}

/**
 * `SettingsPaneTrack`: the settings page's showing pane as a `ScrollTrack` — the
 * seam `RowsLayer` builds its `ListTouch` over, which the original reaches through
 * `LazyListState.dispatchRawDelta`. The port has no list state, so the pane's `px`
 * is the list's scroll, clamped to the model's own `limit`; `t.onScroll` is what
 * hands the new offset to `m.afterScroll` (RowsLayer.kt:116-119, :137-143).
 */
class SettingsPaneTrack implements ScrollTrack {
  private readonly m: SettingsModel;

  constructor(m: SettingsModel) {
    this.m = m;
  }

  get canMove(): boolean {
    return this.m.limit(this.m.pivot) > 0;
  }

  by(delta: number): number {
    const pn: RowsPane = this.m.pane;
    const before: number = pn.px;
    const to: number = Math.min(Math.max(before + delta, 0), this.m.limit(this.m.pivot));
    pn.px = to;
    return to - before;
  }

  atEnd(forward: boolean): boolean {
    const pn: RowsPane = this.m.pane;
    return forward ? pn.px >= this.m.limit(this.m.pivot) : pn.px <= 0;
  }
}

/**
 * `EqPaneTrack`: the EQ page's showing pane as a `ScrollTrack` — the seam
 * `eqLayer` builds its `ListTouch` over, the same one `SettingsPaneTrack` is for
 * the settings page (`RowsLayer.kt:108`, which the original reaches through
 * `LazyListState.dispatchRawDelta`). The pane's `px` is the list's scroll, clamped
 * to the model's own `limit`; `t.onScroll` is what hands the new offset to
 * `m.afterScroll` (RowsLayer.kt:116-119, :137-143).
 */
class EqPaneTrack implements ScrollTrack {
  private readonly m: EqModel;

  constructor(m: EqModel) {
    this.m = m;
  }

  get canMove(): boolean {
    return this.m.limit(this.m.pivot) > 0;
  }

  by(delta: number): number {
    const pn: RowsPane = this.m.pane;
    const before: number = pn.px;
    const to: number = Math.min(Math.max(before + delta, 0), this.m.limit(this.m.pivot));
    pn.px = to;
    return to - before;
  }

  atEnd(forward: boolean): boolean {
    const pn: RowsPane = this.m.pane;
    return forward ? pn.px >= this.m.limit(this.m.pivot) : pn.px <= 0;
  }
}

/**
 * `RowsDraw<SettingRow, SettingLook>` over the settings page's own draw half.
 *
 * The port's `SettingsDraw` folds `RowsDraw` in without declaring it, and its `row`
 * is the original's ink overload (`SettingsPaint.kt:66-71`); the layer's member is
 * the `(r, look)` one (`SettingsPaint.kt:64`), which the original answers by calling
 * the other. Everything else is the same draw half the painter draws from.
 */
class SettingsLayerDraw implements RowsDraw<SettingRow, SettingLook> {
  readonly m: SettingsModel;
  readonly s: Scale;
  readonly top: number;
  readonly bottom: number;
  readonly view: number;
  readonly accent: number;
  private readonly d: SettingsDraw;

  constructor(d: SettingsDraw) {
    this.d = d;
    this.m = d.m;
    this.s = d.s;
    this.top = d.top;
    this.bottom = d.bottom;
    this.view = d.view;
    this.accent = d.accent;
  }

  look(p: number, i: number, now: number): SettingLook {
    return this.d.look(p, i, now);
  }

  row(canvas: drawing.Canvas, r: SettingRow, look: SettingLook): void {
    this.d.row(canvas, this.d.ink(r, look.edit), look, r.swatch);
  }

  content(canvas: drawing.Canvas, p: number, off: number, look: (i: number) => SettingLook): void {
    this.d.content(canvas, p, off, look);
  }

  thumbAt(p: number, off: number): ThumbRect | null {
    return this.d.thumbAt(p, off);
  }

  keep(): void {
    this.d.keep();
  }
}

/** `NpOnSeek` over the transport: a seek drag ends at a position the machine takes. */
class ShellSeeks implements NpOnSeek {
  private readonly shell: Index;

  constructor(shell: Index) {
    this.shell = shell;
  }

  seek(ms: number): void {
    const tr = this.shell.transportOf();
    if (tr === null) {
      hilog.info(DOMAIN, TAG, 'np seek %{public}d (no transport)', ms);
      return;
    }
    tr.seekTo(ms);
    this.shell.redraw();
  }
}

/**
 * The imported index, as the machine's library and as the sink's resolver.
 *
 * The record is swapped in place (`lib`), so a reload after an import does not
 * leave the transport reading a snapshot the page has already replaced.
 */
class ShellLib implements PlayerLibrary, SourceResolver {
  lib: LocalLibrary | null = null;
  /** `PlayPrefs.list`: the favourites / playlist listing `PlayThrough.Playlist` walks. */
  throughList: Listing | null = null;

  present(): void {
    // The index is the app's own sandbox file, so it is always readable.
  }

  track(id: number): Track | null {
    const s = this.song(id);
    if (s === null || s.durationMs <= 0) {
      // A zero duration arms the machine's end-of-track timer at once, so such
      // a file is refused the way the machine refuses a missing one.
      return null;
    }
    return new Track(s.id, s.title, s.uri, s.durationMs, new Format(44100, 16, 2), Codec.MP3);
  }

  idsOfListing(listing: string, generation: number): number[] {
    // The shell always plays explicit ids (`playRows`); no listing is played by name.
    return [];
  }

  service(id: number): boolean {
    return false;
  }

  source(id: number): TrackSource | null {
    const s = this.song(id);
    return s === null ? null : new TrackSource(id, '', s.uri);
  }

  private song(id: number): SongRec | null {
    const lib = this.lib;
    return lib === null ? null : lib.song(id);
  }

  /** `Core::play_through` (core.cpp:3738): the next folder / album / library ids. */
  throughIds(through: number, current: number | null, queued: number[]): number[] {
    const lib = this.lib;
    if (lib === null || current === null || through === PlayThrough.Off) {
      return [];
    }
    const cur = lib.song(current);
    if (cur === null) {
      return [];
    }
    const seen = new Set<number>();
    for (let i = 0; i < queued.length; i++) {
      seen.add(queued[i]);
    }
    let out: number[] = [];
    if (through === PlayThrough.Playlist) {
      // `Core::play_through`: the chosen favourites / playlist listing, in its order.
      const list = this.throughList;
      if (list === null || (list.kind !== Listing.PLAYLIST_TRACKS && list.kind !== Listing.FAVORITES)) {
        return [];
      }
      const rows = lib.view().page(list, 0, MAX_QUEUE).rows;
      for (let i = 0; i < rows.length; i++) {
        out.push(rows[i].id);
      }
    } else if (through === PlayThrough.Library) {
      const all = lib.view().page(Listing.songs(), 0, Math.max(0, lib.songCount)).rows;
      for (let i = 0; i < all.length; i++) {
        out.push(all[i].id);
      }
    } else if (through === PlayThrough.Albums) {
      const albums = lib.view().page(Listing.albums(), 0, MAX_QUEUE).rows;
      let at = -1;
      for (let i = 0; i < albums.length; i++) {
        if (albums[i].title === cur.album) {
          at = i;
          break;
        }
      }
      if (at >= 0 && at + 1 < albums.length) {
        const rows = lib.view().page(Listing.albumTracks(albums[at + 1].id), 0,
          MAX_QUEUE).rows;
        for (let i = 0; i < rows.length; i++) {
          out.push(rows[i].id);
        }
      }
    } else if (through === PlayThrough.Folders) {
      const songs = lib.view().page(Listing.songs(), 0, Math.max(0, lib.songCount)).rows;
      const folders: string[] = [];
      for (let i = 0; i < songs.length; i++) {
        const s = lib.song(songs[i].id);
        if (s !== null && folders.indexOf(s.folder) < 0) {
          folders.push(s.folder);
        }
      }
      const at = folders.indexOf(cur.folder);
      if (at >= 0 && at + 1 < folders.length) {
        const nextFolder = folders[at + 1];
        for (let i = 0; i < songs.length; i++) {
          const s = lib.song(songs[i].id);
          if (s !== null && s.folder === nextFolder) {
            out.push(songs[i].id);
          }
        }
      }
    }
    const fresh: number[] = [];
    for (let i = 0; i < out.length; i++) {
      if (!seen.has(out[i])) {
        fresh.push(out[i]);
      }
    }
    return fresh;
  }

  /** Rows for a list of track ids, in that order (restore / through echo). */
  rowsForIds(ids: number[]): Row[] {
    const lib = this.lib;
    if (lib === null) {
      return [];
    }
    const all = lib.view().page(Listing.songs(), 0, Math.max(0, lib.songCount)).rows;
    const byId: Map<number, Row> = new Map<number, Row>();
    for (let i = 0; i < all.length; i++) {
      byId.set(all[i].id, all[i]);
    }
    const out: Row[] = [];
    for (let i = 0; i < ids.length; i++) {
      const r = byId.get(ids[i]);
      if (r !== undefined) {
        out.push(r);
      }
    }
    return out;
  }
}

/** The queue echo the machine writes back to. */
class ShellStore implements PlayerStore {
  private rev: number = 0;
  private ids: number[] = [];

  queueRevision(): number {
    return this.rev;
  }

  queued(list: number[], revision: number): void {
    this.ids = list;
    this.rev = revision;
  }

  played(id: number): void {
  }
}

/**
 * The transport the shell owns: the ported state machine, the `AVPlayer` sink
 * and the system session, all reading the imported library.
 *
 * This is the seam `Live.ets` wires for the bundled tracks, with the library
 * and the page's own model left to the shell: what the page draws and what the
 * speaker plays come from the one published `PlayState`.
 */
/** The two calls `SeekHold` makes on the player, over the shell's transport. */
class ShellSeekPlayer implements SeekPlayer {
  private readonly next0: () => void;
  private readonly seek0: (ms: number) => void;

  constructor(next0: () => void, seek0: (ms: number) => void) {
    this.next0 = next0;
    this.seek0 = seek0;
  }

  next(): void {
    this.next0();
  }

  seek(ms: number): void {
    this.seek0(ms);
  }
}

// WS2-0 spike (temporary, not product code): the audio pipeline probe pair.
// Fired once, 2.5 s after the first `playRows` — first a native AVCodec
// decode probe over the played file, then an ArkTS AudioRenderer probe
// (writeData cadence + a two-biquad-per-channel DSP stand-in). Evidence
// goes out through `log` as `ap dec:` / `ap rend:` lines.
/** Push an EQ view change into the PCM renderer stage right away. */
class AudioSpike implements RendererSinkObserver {
  setEq(curve: EqCurve | null): void {
    this.renderer.setEq(curve);
  }
  private ran: boolean = false;
  private renderer: RendererSink = new RendererSink(this);
  private rendererLog: SinkLog | null = null;
  private phase: number = 0;
  private fills: number = 0;
  private fillMin: number = 1000000;
  private fillMax: number = 0;
  private fillSum: number = 0;
  private maxGap: number = 0;
  private lastAt: number = 0;
  private frames: number = 0;
  private readonly biquadState: Float32Array = new Float32Array(16);

  go(ids: number[], index: number, resolver: SourceResolver, log: SinkLog): void {
    // Shuffle playback is requested with index -1, which means "pick an
    // initial row" in Player.play(). Probe the first source in that case so
    // the diagnostic still runs on the ordinary home play-ring path.
    const probeIndex: number = index < 0 ? 0 : index;
    if (this.ran || probeIndex >= ids.length) {
      return;
    }
    this.ran = true;
    const id: number = ids[probeIndex];
    setTimeout(() => {
      this.decodeProbe(id, resolver, log);
    }, 2500);
  }

  private async decodeProbe(id: number, resolver: SourceResolver, log: SinkLog): Promise<void> {
    const src: TrackSource | null = resolver.source(id);
    if (src === null || src.uri.length === 0) {
      log.log('ap dec: no uri for this row, skipping');
      this.renderProbe(log, new Uint8Array(0));
      return;
    }
    try {
      const f: fileIo.File = fileIo.openSync(src.uri, fileIo.OpenMode.READ_ONLY);
      const size: number = fileIo.statSync(f.fd).size;
      const t0: number = Date.now();
      // Keep the synchronous diagnostic bounded on the UI thread. This is a
      // short capability probe; production decoding must run off-thread.
      const decoded: AudioProbeResult = await audioprobe.probeAsync(f.fd, 0, size, 1000);
      const pcm: Uint8Array = decoded.pcm;
      log.log(`ap dec: ${decoded.stats} bridgeMs=${Date.now() - t0} returnedPcmBytes=${pcm.length}`);
      fileIo.closeSync(f);
      this.renderProbe(log, pcm);
      return;
    } catch (e) {
      log.log('ap dec: open/probe failed');
    }
    this.renderProbe(log, new Uint8Array(0));
  }

  private renderProbe(log: SinkLog, pcm: Uint8Array): void {
    const SR = 44100;
    const RUN_MS = pcm.length > 0 ? Math.ceil(pcm.length / (SR * 4) * 1000) + 700 : 5000;
    this.rendererLog = log;
    this.fills = 0;
    this.fillMin = 1000000;
    this.fillMax = 0;
    this.fillSum = 0;
    this.maxGap = 0;
    this.lastAt = Date.now();
    const format: PcmFormat = {
      rate: SR,
      channels: 2,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
    };
    this.renderer.configure(format).then(() => this.renderer.start()).then(() => {
      log.log('ap rend: RendererSink started');
      let pcmOffset: number = 0;
      const feed = setInterval(() => {
        if (pcmOffset >= pcm.length) {
          clearInterval(feed);
          return;
        }
        const end: number = Math.min(pcm.length, pcmOffset + 16384);
        const chunk: Uint8Array = pcm.slice(pcmOffset, end);
        const buffer: ArrayBuffer = new ArrayBuffer(chunk.byteLength);
        new Uint8Array(buffer).set(chunk);
        if (this.renderer.write(buffer, pcmOffset / (SR * 4) * 1000)) {
          pcmOffset = end;
        }
      }, 60);
      setTimeout(() => {
        clearInterval(feed);
        this.renderer.audioTime().then((at: number) => {
          log.log(`ap rend: RendererSink audioTimeRaw=${at} wallMs=${RUN_MS} pcmQueued=${pcmOffset}/${pcm.length} positionMs=${this.renderer.positionMs()}`);
          this.renderer.stop().then(() => this.renderer.release()).then(() => {
            log.log(`ap rend: RendererSink fills=${this.fills} frames=${this.frames} fillMinMs=${this.fillMin} fillAvgMs=${(this.fillSum / Math.max(this.fills, 1)).toFixed(2)} fillMaxMs=${this.fillMax} maxGapMs=${this.maxGap} released`);
          });
        });
      }, RUN_MS);
    }).catch((e: BusinessError) => {
      log.log(`ap rend: RendererSink failed ${e.code} ${e.message}`);
    });
  }

  onError(stage: string, error: BusinessError): void {
    const log: SinkLog | null = this.rendererLog;
    if (log !== null) {
      log.log(`ap rend: RendererSink ${stage} ${error.code} ${error.message}`);
    }
  }

  onWrite(data: ArrayBuffer): void {
    const log: SinkLog | null = this.rendererLog;
    if (log === null) {
      return;
    }
    const sr: number = 44100;
    const w0: number = 2 * Math.PI * 2000 / sr;
    const alpha: number = Math.sin(w0) / (2 * 0.707);
    const a0: number = 1 + alpha;
    const b0: number = (1 - Math.cos(w0)) / 2 / a0;
    const b1: number = (1 - Math.cos(w0)) / a0;
    const a1: number = -2 * Math.cos(w0) / a0;
    const a2: number = (1 - alpha) / a0;
    const out: Int16Array = new Int16Array(data);
    const count: number = Math.floor(out.length / 2);
    const f0: number = Date.now();
    for (let i = 0; i < count; i++) {
      this.phase += 2 * Math.PI * 440 / sr;
      if (this.phase > 2 * Math.PI) {
        this.phase -= 2 * Math.PI;
      }
      const x: number = Math.sin(this.phase) * 0.2;
      for (let c = 0; c < 2; c++) {
        let y: number = x;
        for (let k = 0; k < 2; k++) {
          const o: number = (k * 2 + c) * 4;
          const x1: number = this.biquadState[o];
          const x2: number = this.biquadState[o + 1];
          const y1: number = this.biquadState[o + 2];
          const y2: number = this.biquadState[o + 3];
          y = b0 * x + b1 * x1 + b0 * x2 - a1 * y1 - a2 * y2;
          this.biquadState[o] = x;
          this.biquadState[o + 1] = x1;
          this.biquadState[o + 2] = y;
          this.biquadState[o + 3] = y1;
        }
        out[i * 2 + c] = Math.round(Math.max(-1, Math.min(1, y)) * 32767);
      }
    }
    const end: number = Date.now();
    const cost: number = end - f0;
    const gap: number = f0 - this.lastAt;
    this.lastAt = f0;
    this.fills++;
    this.frames = count;
    this.fillSum += cost;
    this.fillMin = Math.min(this.fillMin, cost);
    this.fillMax = Math.max(this.fillMax, cost);
    this.maxGap = Math.max(this.maxGap, gap);
  }
}


class ShellTransport implements SessionSink, SinkLog, SessionLog, SinkEvents {
  readonly player: Player;
  private readonly sink: PcmSink;
  private readonly session: MediaSession;
  private readonly libRef: ShellLib;
  private rows: Row[] = [];
  /** The rows a `requestRows` is holding, until it is committed or vetoed. */
  private heldRows: Row[] | null = null;
  private interrupted: boolean = false;
  /** The decoder's own position, as last reported by `timeUpdate`. */
  private decoderMs: number = 0;
  /** The `PlayPrefs` block (through / resume), mirrored to the player. */
  private prefs: PlayPrefs = new PlayPrefs();
  private playStore: PlayStore | null = null;
  private savedSig: string = '';

  constructor(ctx: common.UIAbilityContext, lib: ShellLib, onEvent: (e: EngineEvent) => void) {
    this.libRef = lib;
    this.sink = new PcmSink(lib, this, new DateClock(), (ms: number): void => {
      this.decoderMs = ms;
    }, this);
    this.player = new Player(() => Date.now() * 1000000, new SystemTimer(), lib,
      new ShellStore(), (e: EngineEvent): void => {
        if (e.kind === EngineEvent.FAILED) {
          this.log(`engine: failed ${e.track} ${e.message}`);
        }
        onEvent(e);
      });
    this.session = new MediaSession(ctx, this, this);
    this.player.setPrefs(this.prefs);
    this.player.setThroughFn((through: number, current: number | null,
      queued: number[]): number[] => this.libRef.throughIds(through, current, queued));
    this.player.subscribe((s: PlayState): void => {
      this.sink.sync(s);
      this.session.sync(s, this.row(s.track), Date.now() * 1000000);
      this.refreshEcho();
      this.savePlayState(s);
    });
  }

  /** M23: the media card / live island shows the playing track's album cover. */
  setArtwork(track: number, pm: image.PixelMap | null): void {
    this.session.setArtwork(track, pm);
  }

  /** `Core::play_through` echoed into `rows` when the queue grew under playback. */
  private refreshEcho(): void {
    const ids: number[] = this.player.ids();
    let same = ids.length === this.rows.length;
    if (same) {
      // 长度相同不代表顺序相同：随机播放开关会重排队列，顺序变了必须重建
      // rows，否则 Now Playing 的下一首预览和左右滑动切歌目标会对不上。
      for (let i = 0; i < ids.length; i++) {
        if (this.rows[i].id !== ids[i]) {
          same = false;
          break;
        }
      }
    }
    if (same) {
      return;
    }
    const known: Map<number, Row> = new Map<number, Row>();
    for (let i = 0; i < this.rows.length; i++) {
      known.set(this.rows[i].id, this.rows[i]);
    }
    const fresh = this.libRef.rowsForIds(ids);
    const out: Row[] = [];
    for (let i = 0; i < ids.length; i++) {
      const r = known.get(ids[i]);
      if (r !== undefined) {
        out.push(r);
      } else {
        for (let k = 0; k < fresh.length; k++) {
          if (fresh[k].id === ids[i]) {
            out.push(fresh[k]);
            break;
          }
        }
      }
    }
    this.rows = out;
  }

  /** `set_play` (core.cpp:3832): hand new prefs to the player and save them. */
  applyPrefs(p: PlayPrefs, store: PlayStore | null): void {
    this.prefs = p;
    this.playStore = store;
    this.player.setPrefs(p);
    this.libRef.throughList = p.list;
    if (store !== null) {
      store.savePrefs(p);
      if (p.resume === ResumeMode.Off) {
        store.clearState();
      }
    }
  }

  /** `Core::restore` (core.cpp:3500): put the saved queue back, paused. */
  restorePlay(store: PlayStore, prefs: PlayPrefs): boolean {
    this.prefs = prefs;
    this.playStore = store;
    this.player.setPrefs(prefs);
    this.libRef.throughList = prefs.list;
    if (prefs.resume === ResumeMode.Off) {
      store.clearState();
      return false;
    }
    const st: SavedPlayState | null = store.loadState();
    if (st === null || st.ids.length === 0) {
      return false;
    }
    const valid: number[] = [];
    for (let i = 0; i < st.ids.length; i++) {
      if (this.libRef.track(st.ids[i]) !== null) {
        valid.push(st.ids[i]);
      }
    }
    if (valid.length === 0) {
      return false;
    }
    const rows = this.libRef.rowsForIds(valid);
    const index = Math.min(Math.max(st.index, 0), rows.length - 1);
    const pos: number = prefs.resume === ResumeMode.Position ? st.posMs : 0;
    this.rows = rows;
    this.player.restore(valid, index, pos, st.shuffle, st.repeat as Repeat);
    hilog.info(DOMAIN, TAG, 'playstate restored: tracks=%{public}d at=%{public}d pos=%{public}d '
      + 'mode=%{public}d', valid.length, index, pos, prefs.resume);
    return true;
  }

  /** Persist the queue / slot / flags / position on every state change. */
  private savePlayState(s: PlayState): void {
    const store = this.playStore;
    if (store === null || this.prefs.resume === ResumeMode.Off) {
      return;
    }
    const sig = `${s.queueRevision}|${s.index}|${s.track}|${s.playing ? 1 : 0}|`
      + `${s.shuffle ? 1 : 0}|${s.repeat}`;
    const ids: number[] = this.player.ids();
    if (ids.length === 0) {
      return;
    }
    let pos = 0;
    try {
      pos = Math.max(0, Math.trunc(s.anchor.ms(Date.now() * 1000000)));
    } catch (e) {
      pos = 0;
    }
    if (sig === this.savedSig && !s.playing) {
      return;
    }
    this.savedSig = sig;
    store.saveState(new SavedPlayState(ids, s.index, s.shuffle, s.repeat, pos));
  }

  /** `Sound` block handed to the PCM sink: gain/balance/width/crossfeed/tube + crossfade. */
  applySound(s: Sound): void {
    this.sink.setSound(s);
  }

  /** `set_eq` for the PCM renderer (M17-2): null when EQ or correction is off. */
  applyEq(correction: boolean, v: EqView): void {
    if (correction) {
      return;
    }
    this.sink.setEq(v.on ? v.shown : null);
  }

  /** `playRows`: these rows become the queue, starting at `index`. */
  playRows(rows: Row[], index: number, shuffle: boolean = false): void {
    const ids: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      ids.push(rows[i].id);
    }
    this.player.play(ids, index, 0, shuffle);
    if (!shuffle) {
      this.rows = rows;
      return;
    }
    // With shuffle on, the queue's order is the machine's and not the rows'
    // (`writeQueue` rebuilds the echo the same way).
    const known: Map<number, Row> = new Map<number, Row>();
    for (let i = 0; i < rows.length; i++) {
      known.set(rows[i].id, rows[i]);
    }
    const queued = this.player.ids();
    const out: Row[] = [];
    for (let i = 0; i < queued.length; i++) {
      const r = known.get(queued[i]);
      if (r !== undefined) {
        out.push(r);
      }
    }
    this.rows = out;
  }

  /**
   * `requestRows`: `Player.request(tracks, index)` (Player.kt:43) over rows —
   * the machine holds these ids until they are committed or vetoed.
   *
   * The shell plays explicit ids, so the rows are what the request stands for
   * and the machine's `from` stays null. They are kept for `commitRequest`,
   * which is what makes the queue echo the now-playing page and the session
   * read (`this.rows`) the committed rows and not the previous queue's.
   */
  requestRows(rows: Row[], index: number): PlayRequest | null {
    const ids: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      ids.push(rows[i].id);
    }
    const r: PlayRequest | null = this.player.request(ids, index, false, null);
    this.heldRows = r === null ? null : rows;
    return r;
  }

  /** `commitRequest`: `Player.commit(request)` (Player.kt:44) — the held rows play. */
  commitRequest(id: number): boolean {
    const rows: Row[] | null = this.heldRows;
    this.heldRows = null;
    const ok: boolean = this.player.commit(id);
    if (ok && rows !== null) {
      this.rows = rows;
    }
    return ok;
  }

  /** `vetoRequest`: `Player.veto(request)` (Player.kt:45) — the held request is dropped. */
  vetoRequest(id: number): void {
    this.heldRows = null;
    this.player.veto(id);
  }

  /**
   * `playNext(rows)` / `enqueue(rows)` — `runSheet`'s two write-queue arms
   * (SheetActs.kt:173-174), taken as rows because the shell plays explicit ids.
   *
   * The shell keeps its own queue echo (`rows`), which is what the now-playing
   * page's next lines and the session's row read, so it is rebuilt from the
   * machine's own order afterwards — with shuffle on that order is the queue's,
   * not the rows'.
   */
  playNext(rows: Row[]): number {
    return this.writeQueue(rows, (ids: number[]): number => this.player.playNext(ids));
  }

  enqueue(rows: Row[]): number {
    return this.writeQueue(rows, (ids: number[]): number => this.player.enqueue(ids));
  }

  /** How many rows the machine's queue holds. */
  queueSize(): number {
    return this.player.queueSize;
  }

  /**
   * The queue's rows, in the machine's order: what `Listing.Queue` lists.
   *
   * `writeQueue` keeps this echo for the now-playing page's next lines; the
   * queue page reads the same rows through `QueueView`.
   */
  queueRows(): Row[] {
    return this.rows;
  }

  /** 左右滑动切歌的真实上一首/下一首（按 player 当前队列顺序，随机播放也一致）。 */
  npNextId(): number | null {
    return this.player.nextTrackId();
  }

  npPrevId(): number | null {
    return this.player.prevTrackId();
  }

  prevTrack(): void {
    this.player.previousTrack();
  }

  private writeQueue(rows: Row[], write: (ids: number[]) => number): number {
    const ids: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      ids.push(rows[i].id);
    }
    const n = write(ids);
    if (n <= 0) {
      return n;
    }
    const known: Map<number, Row> = new Map<number, Row>();
    for (let i = 0; i < this.rows.length; i++) {
      known.set(this.rows[i].id, this.rows[i]);
    }
    for (let i = 0; i < rows.length; i++) {
      known.set(rows[i].id, rows[i]);
    }
    const queued = this.player.ids();
    const out: Row[] = [];
    for (let i = 0; i < queued.length; i++) {
      const r = known.get(queued[i]);
      if (r !== undefined) {
        out.push(r);
      }
    }
    this.rows = out;
    return n;
  }

  /** The state the now-playing page draws. */
  state(): PlayerState {
    return this.player.current.view();
  }

  playing(): boolean {
    return this.player.current.playing;
  }

  /** The decoder's last reported position, for the log line. */
  decoderPositionMs(): number {
    return this.decoderMs;
  }

  /** The machine's current track id, or null when nothing is loaded. */
  currentTrack(): number | null {
    return this.player.current.track;
  }

  /** The `NpShown` for the machine's current track, or null when nothing is loaded. */
  shown(): NpShown | null {
    const id = this.player.current.track;
    if (id === null) {
      return null;
    }
    let at = -1;
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].id === id) {
        at = i;
        break;
      }
    }
    if (at < 0) {
      return null;
    }
    const tail: NpRow[] = [];
    for (let i = at; i < this.rows.length && tail.length < 8; i++) {
      const r = this.rows[i];
      // `art` is null: kit/api's ArtRef and kit/np's ArtRef are separate classes
      // and the page takes its cover from the shell's own cache either way.
      tail.push(new NpRow(r.id, r.title, r.sub, null, r.durationMs, r.album));
    }
    return NpShown.ofRows(tail);
  }

  /** The row the session names: title, artist, album, duration. */
  private row(id: number | null): SessionRow | null {
    if (id === null) {
      return null;
    }
    for (let i = 0; i < this.rows.length; i++) {
      const r = this.rows[i];
      if (r.id === id) {
        return new SessionRow(r.id, r.title, r.sub, r.album === null ? '' : r.album,
          r.durationMs === null ? 0 : r.durationMs);
      }
    }
    return null;
  }

  toggle(): void {
    this.player.toggle();
  }

  play(): void {
    if (!this.player.current.playing) {
      this.player.resume();
    }
  }

  pause(): void {
    if (this.player.current.playing) {
      this.player.pause();
    }
  }

  next(): void {
    this.player.next();
  }

  prev(): void {
    this.player.prev();
  }

  seekTo(ms: number): void {
    this.player.seek(ms);
  }

  stop(): void {
    this.player.stop();
  }

  repeat(mode: Repeat): void {
    this.player.setRepeat(mode);
  }

  shuffle(on: boolean): void {
    this.player.shuffle(on);
  }

  /** Off -> All -> One -> Off, the order the repeat ring cycles in. */
  cycleRepeat(): void {
    const r = this.player.current.repeat;
    this.player.setRepeat(r === Repeat.Off ? Repeat.All : (r === Repeat.All ? Repeat.One : Repeat.Off));
  }

  focus(begin: boolean): void {
    if (begin) {
      if (this.player.current.playing) {
        this.interrupted = true;
        this.player.pause();
      }
      return;
    }
    if (this.interrupted) {
      this.interrupted = false;
      this.player.resume();
    }
  }

  deviceLost(): void {
    this.interrupted = false;
    if (this.player.current.playing) {
      this.player.pause();
    }
  }

  log(line: string): void {
    hilog.info(DOMAIN, TAG, '%{public}s', line);
  }

  shutdown(): void {
    this.session.release();
    this.sink.release();
  }
}

/**
 * `QpAsk` (HomeHost.kt:353): the tile a press asked for, the source that holds
 * the request, and the request itself.
 *
 * The original's `request` is a `Deferred<PlayRequest?>` the ask's coroutine
 * awaits; this port's machine answers synchronously, so the request is already
 * there when the ask is made and `veto` / `onPlay` read it directly.
 */
class QpAsk {
  readonly tile: QpTile;
  readonly source: ShellTransport;
  readonly request: PlayRequest | null;

  constructor(tile: QpTile, source: ShellTransport, request: PlayRequest | null) {
    this.tile = tile;
    this.source = source;
    this.request = request;
  }
}

/** `PlayDone` (MusicHost.kt:353): what a play block answered, or what it threw. */
class PlayDone {
  readonly sent: boolean;
  readonly refused: boolean;
  readonly word: string | null;

  constructor(sent: boolean, refused: boolean = false, word: string | null = null) {
    this.sent = sent;
    this.refused = refused;
    this.word = word;
  }
}

/**
 * `played { play(s) }` (MusicHost.kt:355-369): the block's answer, or the refusal
 * it threw — `NoCard` / `Busy` become the card line, a `Refused` carries its own
 * text, and `Disconnected` / `Stale` / `Expired` are a plain miss. Anything else
 * is the `FailFast` scope's, so it is rethrown.
 *
 * The port's `Refused` keeps its text in `message`, with `'refused'` standing in
 * for an empty one, so the blank test reads the message.
 */
function playedOf(block: () => boolean): PlayDone {
  try {
    return new PlayDone(block());
  } catch (e) {
    const err = e as Error;
    if (err.name === 'NoCard' || err.name === 'Busy') {
      return new PlayDone(false, true, LIST_CARD_GONE);
    }
    if (err.name === 'Refused') {
      const text: string = err.message === 'refused' ? '' : err.message;
      return new PlayDone(false, true, text.trim().length === 0 ? null : text);
    }
    if (err.name === 'Disconnected' || err.name === 'Stale' || err.name === 'Expired') {
      return new PlayDone(false);
    }
    throw err;
  }
}

/**
 * `Pump`: the host's frame loop, driven by VSync.
 *
 * The original's frame loops ask Compose for the next frame (`withFrameMillis`);
 * ArkUI answers the same question with `UIContext.postFrameCallback`, which runs
 * on the next VSync. A free-running timer beats against the display instead — on
 * the real device a 16 ms `setInterval` ticked 9 to 22 ms apart — so the chain
 * posts itself again from inside the callback and the host's `tick` runs once
 * per VSync.
 */
class Pump extends FrameCallback {
  private readonly tick: (frameTimeInNano: number) => void;
  private readonly post: (cb: FrameCallback) => void;
  /** The host clears it when the page goes away, so the chain stops. */
  on: boolean = true;

  constructor(tick: (frameTimeInNano: number) => void, post: (cb: FrameCallback) => void) {
    super();
    this.tick = tick;
    this.post = post;
  }

  onFrame(frameTimeInNano: number): void {
    // The next frame is posted before the tick runs, so a tick that throws
    // cannot break the chain — the timer this replaced kept firing either way.
    if (this.on) {
      this.post(this);
    }
    this.tick(frameTimeInNano);
  }
}

@Entry
@Component
struct Index {
  @State debug: boolean = false;
  /** 相册页内容（ArkUI 覆层）是否已经盖在 Canvas 的 pictures 页上。 */
  @State picturesOpen: boolean = false;
  private picturesTimer: number = -1;
  private galleryCtrl: GalleryPanelCtrl = new GalleryPanelCtrl();
  /** The invisible search field can take focus only while the model's field is open. */
  @State searchOpen: boolean = false;
  /** What the invisible search field holds — `SearchField`'s `state.text`. */
  @State searchText: string = '';
  /** `entry` (MusicHost.kt:517): the typed entry that is up, and the field the IME types into. */
  private entry: TypedRun | null = null;
  @State entryText: string = '';
  @State entryOpen: boolean = false;
  @State entrySelAll: boolean = false;
  @State entryCaret: number = 0;
  /** The hidden field's input type — `editorForm(ask)` when an ask takes the entry. */
  @State entryType: InputType = InputType.Normal;
  private entryFocusWant: boolean = false;
  private entryFocusTries: number = 0;
  private entryFresh: boolean = false;
  private entryShowsSeen: number = -1;
  private entryHidesSeen: number = -1;
  private entryInkNow: EntryInk | null = null;
  private entryInkRun: TypedRun | null = null;
  private entryInkText: string = '';
  private entryInkScale: Scale | null = null;
  private entryGridOf: Scale | null = null;
  private entryGridKept: Scale | null = null;
  private entryDlgInk: MenuInk | null = null;
  private entryDlgPlan: MenuPlan | null = null;
  private entryDlgContent: number = -1;
  private entryDlgVersion: number = -1;
  private entryDlgScale: Scale | null = null;
  private readonly entryGate: OverlayGate = new OverlayGate();
  private entryRow: number = -1;
  private entryScrim: boolean = false;
  private entryOwns: boolean = false;
  private entryInField: boolean = false;
  /** `fieldReturn`'s own wait (MusicHost.kt:3229-3230): the run that comes back. */
  private fieldReturnWant: FieldRun | null = null;
  private fieldReturnGen: number = 0;
  private fieldReturnAdjust: boolean = false;
  // `DrawingRenderingContext` is the only context whose `canvas` is a
  // `drawing.Canvas` (`CanvasRenderingContext2D.canvas` is a `FrameNode`), and it
  // needs an explicit `invalidate()` when the drawing happens outside the render
  // pass — the frame pump draws from the VSync frame callback.
  // The unit is fixed at construction and cannot be changed later: the whole kit
  // is in px (windowRect, Scale, every hit rect), so vp would put every draw off
  // screen.
  private ctx: DrawingRenderingContext = new DrawingRenderingContext(LengthMetricsUnit.PX);
  private canvasReady: boolean = false;
  /** The VSync chain `start()` posts; `pump` is the method, so the field carries the underscore. */
  private pump_: Pump | null = null;
  /** 鸿蒙高刷帧同步器：按屏幕最高刷新率取帧（postFrameCallback 会被系统降频到 30/60Hz）。 */
  private sync_: displaySync.DisplaySync | null = null;
  /** 动态刷新率：静止时降到 60Hz 省电，触摸/动画期间立刻回到 120Hz。 */
  private frameRateNow: number = 120;
  private frameRateDynOk: boolean = true;
  private idleTicks: number = 0;
  private dirty: boolean = true;
  private debugTaps: number = 0;
  private debugAt: number = 0;
  // Geometry: one window, one Scale per surface.
  private win: window.Window | null = null;
  private geo: Window | null = null;
  private homeScale: Scale | null = null;
  private pageScale: Scale | null = null;
  private npScale: Scale | null = null;
  private saverScale: Scale | null = null;
  // The kit objects the shell owns for the life of the page.
  private move: PageMove = new PageMove();
  private paint: MovePaint = new MovePaint(this.move);
  private gate: InputGate = new InputGate();
  private forms: MoveForms | null = null;
  private models: PageModels | null = null;
  /**
   * `val keep = rememberSaveable(saver = StackSaver) { StackKeep(null) }`（Launcher.kt:777）：
   * 栈的保存态。原文由 Compose 的 rememberSaveable 存进实例状态 Bundle，端口没有
   * `@Entry` 页的保存通道（见 `saveStack` 与 `EntryAbility.onSaveState`），`restored`
   * 由 `buildStack` 启动时从 appRecovery 回灌的 `want.parameters` 填。
   */
  private keep: StackKeep = new StackKeep(null);
  stack: PageStack<MusicEntry> | null = null;
  /** The look revision `inkBlack` was read at, and the background it asks for. */
  private inkRev: number = -1;
  private inkBlack: boolean = true;
  /**
   * `jump`: the letter-grid overlay (MusicHost.kt:441 `private val jump: Overlay`).
   * One instance for the life of the shell, as the original has.
   */
  private readonly jump: Overlay = new Overlay(OverKind.Jump);
  /** `OverlayGate`: the overlay's own press gate (JumpGrid.kt:199). */
  private readonly jumpGate: OverlayGate = new OverlayGate();
  /** `jumpOwner`: the page whose grid the overlay is showing (MusicHost.kt:482). */
  private jumpOwner: MusicEntry | null = null;
  /** The grid's two inks and cells, measured once per page geometry. */
  private jumpInk: JumpInk | null = null;
  private jumpCells: JumpCells | null = null;
  private jumpInkScale: Scale | null = null;
  /** The jump item the press landed on, or `Jump.NONE`. */
  private pressedJump: number = Jump.NONE;
  /** The overlay's `movedSeq` the arbiter was last told about. */
  private jumpMoves: number = 0;
  /** How many frames of an open jump overlay the probe reports. */
  private jumpProbe: number = 0;
  /** `menuHost.menu` (MenuHost.kt:9): the one menu every sheet and dialog draws. */
  private readonly menu: Menu = new Menu();
  /** The sheet overlay (`Overlay(OverKind.Sheet)`, MusicHost.kt:1001). */
  private readonly sheet: Overlay = new Overlay(OverKind.Sheet);
  /** `OverlayGate`: the sheet's own press gate (MenuLayer.kt:122). */
  private readonly sheetGate: OverlayGate = new OverlayGate();
  /** The target the open sheet acts on — `openMusic`'s `t` (MusicHost.kt:2000). */
  private sheetTarget: SheetTarget | null = null;
  /** The sheet's ink, re-measured when the menu's content or the scale changes. */
  private sheetInk: MenuInk | null = null;
  private sheetInkContent: number = -1;
  private sheetInkScale: Scale | null = null;
  /** The laid-out plan, recomputed when the menu's version changes (MenuLayer.kt:118). */
  private sheetPlan: MenuPlan | null = null;
  private sheetPlanVersion: number = -1;
  /** The sheet row the press landed on, or -1. */
  private pressedMenuRow: number = -1;
  /** The press landed outside the panel, so lifting it closes the sheet. */
  private pressedScrim: boolean = false;
  /**
   * `sheetDrag`'s live gesture (MenuLayer.kt:168-190), armed per press and fed
   * from the gate's own samples; null when no sheet drag is in flight.
   */
  private sheetDrag: SwipeClose | null = null;
  /** `first0`: the window's top row when the drag began (MenuLayer.kt:176). */
  private sheetFirst0: number = 0;
  /**
   * `rememberOverlayFrame` (MenuLayer.kt:128): the panel's own frame loop. It
   * exists only while the sheet is the overlay, as the composable does upstream.
   */
  private sheetFrame: OverlayFrame | null = null;
  /** `moves` (MenuLayer.kt:127): the overlay's `movedSeq` the arbiter was told about. */
  private sheetMoves: number = 0;
  /** Probe: the tick's scrollbar / held state, logged when either changes. */
  private sheetThumb: boolean = false;
  private sheetHeld: boolean = false;
  /**
   * `menuHost.act` for a swapped sheet (MenuHost.kt:10): what a row of the second
   * sheet does. Null is the plain sheet, whose pick goes through `pickSheet`.
   */
  private sheetAct: ((i: number) => boolean) | null = null;
  /**
   * `instantOver` (MusicHost.kt:527): the value sheet of an `instant` row, whose
   * pick cuts the overlay instead of closing it (`:1232`, `:2685-2688`). The
   * original allocates one `Overlay` per open, so a stale value can never match
   * again; this port reuses one sheet overlay, so it is set on every open and
   * cleared after the cut. `instantPick` (`:528`) and the `closing(o)` drop
   * (`:1192-1198`) are not ported: this port has no lift model.
   */
  private instantOver: Overlay | null = null;
  /** `instantPick` (MusicHost.kt:528): the overlay an instant row's sheet was cut from. */
  private instantPick: Overlay | null = null;

  /** `sheetPush`'s two-frame check: the sheet it cut, and when to ask. */
  private sheetPushOver: Overlay | null = null;
  private sheetPushCheckAt: number = -1;
  /**
   * `rangeHud` / `range` / `rangeSource` (MusicHost.kt:531-545): the adjust HUD a
   * range row shows on, and the `RowAdjust` driving it. The original builds one
   * `Overlay` per open; this port keeps one, as it does for the volume HUD.
   */
  private readonly rangeHud: AdjustHud = new AdjustHud();
  private readonly rangeOver: Overlay = new Overlay(OverKind.Adjust, this.rangeHud, (): void => {
    this.rangeLeft();
  });
  private range: RangeAdjust | EqRowAdjust | null = null;
  /** `edit` (MusicHost.kt:525): the page whose row is being edited. */
  private rangeEdit: SettingsModel | EqModel | null = null;
  /** The HUD's layer owns the touch in flight. */
  private rangeOwns: boolean = false;
  /**
   * `hud` (MusicHost.kt:500) and `volumeOverlay` (:503): the volume HUD and the
   * overlay it reports through. One pair for the life of the shell, as the
   * original has; `rebuild` re-seats the HUD's board and geometry.
   */
  private readonly volHud: VolumeHud = new VolumeHud();
  private readonly volOverlay: Overlay = new Overlay(OverKind.Volume, this.volHud, (): void => {
    if (this.volHud.pendingSeek() !== null) {
      this.volSeek();
    }
  });
  /** `volDue` (MusicHost.kt:490): the open is owed until the stack is at rest. */
  private volDue: boolean = false;
  /** `volSets` (MusicHost.kt:519): the percentages a set is in flight for. */
  private readonly volSets: number[] = [];
  /** The plate's geometry, its ink and the exit glow's state. */
  private volParts: VolumeParts | null = null;
  private volMeasure: VolumeMeasure | null = null;
  private volPartsScale: Scale | null = null;
  private readonly volGlow: Glow = new Glow();
  private readonly volInks: Inks = new Inks(Ink.WHITE);
  /** The HUD's layer owns the touch in flight (VolumeHost.kt:3352-3393). */
  private volOwns: boolean = false;
  /** `VolumeHost`'s loop broke once; `stack.touch()` is asked for once. */
  private volBroke: boolean = false;
  /** The system media volume the HUD reads and writes (`VolumeSource`). */
  private volManager: audio.AudioManager | null = null;
  private volGroup: audio.AudioVolumeGroupManager | null = null;
  private powerOnDone: boolean = false;
  /**
   * `VolumeKeys` (VolumeHost.kt:5-17): the two volume keys, taken before the
   * system's own answer, and what a press does (`Launcher.kt:1197`).
   */
  private volKeysOn: boolean = false;
  private readonly volKeyUp = (ev: InputKeyEvent): void => {
    this.volKey(ev, 1);
  };
  private readonly volKeyDown = (ev: InputKeyEvent): void => {
    this.volKey(ev, -1);
  };

  /**
   * `PlayKeys` (PlayKeys.kt:6-36): the media play key's own state machine, with
   * `playKeys?.held = musicHost::openNpKeys` (Launcher.kt:1201) as its hook. An
   * intercepted key has no framework long-press callback, so the deadline is the
   * shell's own and the pump asks it.
   */
  private playKeysOn: boolean = false;
  private playDown: boolean = false;
  private playTracked: boolean = false;
  private playLonged: boolean = false;
  private playDownAt: number = 0;
  private readonly playKey = (ev: InputKeyEvent): void => {
    this.playKeyEvent(ev);
  };
  /** The acts the np page's own rings run, which a key sheet's verb runs too. */
  private readonly npActs: ShellActs = new ShellActs(this);
  /** The seek observer the layer's tap and the layer's pan both commit through. */
  private readonly npSeeks: ShellSeeks = new ShellSeeks(this);
  /**
   * `seekHold` (MusicHost.kt:501): the glyph / key seek hold, which drives
   * `SeekRamp` and the HUD's seek readout, and reports the position to the
   * now-playing page through `np.keySeek`.
   */
  private readonly seekHold: SeekHold = new SeekHold(this.volHud,
    (line: string): void => {
      hilog.info(DOMAIN, TAG, '%{public}s', line);
    },
    (): number => Date.now(),
    (dir: number, pos: number, dur: number): void => {
      this.npModel.keySeek(dir, pos, dur);
    });
  /** `s.player` in `seekStart`: the two calls the hold makes. */
  private readonly seekPlayer: SeekPlayer = new ShellSeekPlayer(
    (): void => {
      const tr = this.transport;
      if (tr !== null) {
        tr.next();
      }
    },
    (ms: number): void => {
      const tr = this.transport;
      if (tr !== null) {
        tr.seekTo(ms);
      }
    });
  /**
   * `infoRole` (MusicHost.kt:547): the info sheet's rows are drawn in the dialog
   * item's size, weight, alpha and tracking, but never cased.
   */
  private readonly infoRole: Role = new Role(Roles.dialogItem.size, Roles.dialogItem.weight,
    Case.Mixed, Roles.dialogItem.alpha, Roles.dialogItem.tracking);
  /** `toast` (MusicHost.kt:1001): the one toast band the shell owns. */
  private readonly toast: Toast = new Toast();
  /**
   * The `snapshotFlow { np.shown.track }` collector's own state
   * (MusicHost.kt:2233-2242): the last track id the shell observed, and whether
   * it has ever seen one. The first track the shell loads is silent; a track
   * that starts after that, with no now-playing page on screen, raises the toast.
   */
  private trackWas: number | null = null;
  private trackSeen: boolean = false;
  /**
   * The `snapshotFlow { stack.overlay }` collector's last value
   * (MusicHost.kt:2152-2154): the collector only fires when the overlay object
   * itself changes, and an overlay that opens re-places the toast.
   */
  private overWas: Overlay | null = null;
  /** The toast's ink, re-measured when its words or the scale change. */
  private toastInks: ToastInk | null = null;
  private toastInkKey: string = '';
  private toastInkScale: Scale | null = null;
  // M2: the real library. Empty until the user imports files; the index persists
  // in the sandbox, so it survives a relaunch.
  private lib: LocalLibrary | null = null;
  /** M2-b: the transport over that library — machine, decoder and session. */
  private shellLib: ShellLib = new ShellLib();
  private transport: ShellTransport | null = null;
  /** The last time the position line was logged, so it stays readable. */
  private posLogAt: number = 0;
  /** The ability context the picker needs, captured once in `aboutToAppear`. */
  private appCtx: common.UIAbilityContext | null = null;
  private onlineHttp: OnlineHttp | null = null;
  private lrclib: Lrclib | null = null;
  private netease: Netease | null = null;
  private lyricPrefs: LyricSourcePrefs = new LyricSourcePrefs();
  private colGeoScale: Scale | null = null;
  private colGeoCache: AlbumColGeo | null = null;
  private colDrawCache: AlbumColDraw | null = null;
  private colDrawModel: AlbumColModel | null = null;
  private colDrawKey: string = '';
  private prewarmStarted: boolean = false;
  private readonly lyricSourceStore: LyricSourceStore = new LyricSourceStore();
  private onlineScrobbler: OnlineScrobbler | null = null;
  private artistPhotoSource: ArtistPhotoSource | null = null;
  private lyricAskedTrack: number = -1;
  /** The app's own version name, read once from the bundle (`settingsInfo.version`). */
  private appVersion: string = '';
  /** The app's own label, read once from the bundle resources (the `about` sheet). */
  private appName: string = 'Zune Player';
  /** The `Look` values the settings page writes (`Prefs` in the original). */
  private lookStore: LookStore = new LookStore();
  /**
   * The parts of `Look` this port honours, applied by `applyLook()`: the accent
   * every page side is built with, whether the quickplay panel is offered, and
   * whether the screen stays on while music plays.
   */
  private accentHue: number = Accent.defaultHue;
  private accentOff: boolean = false;
  /**
   * `bands` (Launcher.kt:750): the page backdrop's level bands, cut again only
   * when the window height or the accent setting changes — the two values the
   * original's `remember` keys on.
   */
  private bands: Band[] = [];
  private bandsHeight: number = -1;
  private bandsOff: boolean = false;
  private quickplayOn: boolean = true;
  private keepPlaying: boolean = false;
  /** The keep-screen-on flag the window currently holds. */
  private keepOn: boolean = false;
  /**
   * The playback preference block the settings page reads and writes
   * (`st.sound`, SettingsActs.kt:239). This port has no engine to own it, so the
   * block lives here for the life of the process: it starts from the original's
   * own defaults, and a pick / `rows.set` replaces it (`soundWithPick` /
   * `soundWithBalance`). Nothing persists it and nothing hands it to the player.
   */
  private sound: Sound = SOUND_DEFAULTS;
  private soundStore: SoundStore = new SoundStore();
  private playStore: PlayStore = new PlayStore();
  private readonly statusBrush: drawing.Brush = new drawing.Brush();
  private readonly statusPen: drawing.Pen = new drawing.Pen();
  /**
   * The play-through / resume preference block the settings page reads and writes
   * (`source.modes.prefs`, SettingsActs.kt:250 / :303). This port has no modes
   * store, so the block lives here for the life of the process: it starts from the
   * original's own default (`PlayPrefs()` — `through` `Off`, no list, `resume`
   * `Position`), and a pick replaces it (`pickedThrough` / `pickedResume`, the
   * `pick` arms at SettingsActs.kt:790-799). Nothing persists it and the player
   * never reads it.
   */
  private modes: PlayPrefs = new PlayPrefs();
  /**
   * Whether the online lyrics fetch is on (`source.lyrics.fetch`, read at
   * SettingsActs.kt:244). The port has no lyric fetch engine, so the flag lives
   * here for the life of the process: it starts at the original's own
   * `FETCH_DEFAULT` — `prefs.getBoolean(FETCH, FETCH_DEFAULT)` with
   * `FETCH_DEFAULT = true` (Engines.kt:32, :93) — and a pick replaces it
   * (`l.setFetch(i == 1)`, SettingsActs.kt:781). `aboutToAppear` reads the stored
   * value and falls back to `true` when the key was never written.
   */
  private lyricsOnline: boolean = true;
  /**
   * `Prefs.lyricsMode` (Prefs.kt:22, Launcher.kt:967): whether the lyrics page
   * was on last run. It is read back in `aboutToAppear` and seeded into the
   * lyric model in `rebuild`, and `lyricsModeChanged` persists a toggle.
   */
  private lyricsMode: boolean = false;
  /**
   * Whether the artist photo is on (`photos.on`, read at SettingsActs.kt:245).
   * As with `lyricsOnline` the port has no photo source, so the host owns the
   * flag from the original's own default and a pick replaces it
   * (`p.setOn(i == 1)`, SettingsActs.kt:782). Nothing persists it and no photo is
   * ever fetched.
   */
  private artistPhoto: boolean = false;
  /** An import is in flight, so a second tap must not open a second picker. */
  private importing: boolean = false;
  /** The press landed on the empty-library invitation's button. */
  private pressedGuide: boolean = false;
  /** Hub data row hit during press, or -1 when the press hit no row. */
  private pressedCell: number = -1;
  /** The track row the press landed in — `rowTap(r)`'s `r` (HubLayer.kt:555). */
  private pressedRow: number = -1;
  /** The list-view row the press landed in, or -1 (ListPaneLayer's `listRowTap`). */
  private pressedListRow: number = -1;
  /** The playlists-page row the press landed in, or -1. */
  private pressedPlayRow: number = -1;
  /** The queue page's row the press landed in, or -1 (`QueueLayer`'s `onDown`). */
  private pressedQueueRow: number = -1;
  // M15: the Quickplay panel that sits under the home menu. It starts at the
  // original's `QpData.EMPTY` (`qpTiles(QpData.EMPTY)`: nothing playing, no pins)
  // and `syncQp` replaces it with what `ApiQuickplay.load` finds.
  private qpTiles: QpTiles = qpTiles(QpData.EMPTY);
  private qpInk: QpInk | null = null;
  private qpLayout: QpLayout | null = null;
  /** The home scale the panel was measured on, so `syncQp` can re-lay it out. */
  private qpScale: Scale | null = null;
  /** The `ApiQuickplay.changes` key the loaded tiles belong to. */
  private qpSeen: boolean = false;
  private qpGenSeen: number = -1;
  private qpRevSeen: number = -1;
  private qpTrackSeen: number | null = -2;
  private qpIndexSeen: number = -1;
  private qpPlayingSeen: boolean = false;
  /** `state.asked` (HomeHost.kt:392): the ask a tile press is holding, or null. */
  private qpAsked: QpAsk | null = null;
  private readonly qpBrush: drawing.Brush = new drawing.Brush();
  /** `cutPaint` (HomeHost.kt:136-138): the panel, flattened to the bg, inside the ring's rect. */
  private readonly qpCut: drawing.Brush = new drawing.Brush();
  /** `Ink.bg` for the tile rects `qpRingCut` fills (HomeHost.kt:279). */
  private readonly qpBg: drawing.Brush = new drawing.Brush();
  /** The last `qp cut` line, so a pan logs one every 200 ms at most. */
  private qpCutAt: number = -1000;
  /** `opens` (MusicHost.kt:495) as `playOpen` counts it; a word toast is guarded by it. */
  private qpOpens: number = 0;
  /** `d.word` (MusicHost.kt:1603-1606) waiting for the stack to come to rest. */
  private qpWord: string | null = null;
  private qpWordSeq: number = -1;
  private hubState: HubState = new HubState(new MusicSet());
  /** The hub's header + pivot strip, measured once per page geometry. */
  private hubChrome: Chrome | null = null;
  /** The search page's header + pivot strip (`HubType`'s `search` chrome). */
  private searchChrome: Chrome | null = null;
  /** One `ListTouch` per search pane — `m.lists` for a search page. */
  private searchLists: ListTouch[] = [];
  /** `searchAt` (MusicHost.kt:484): the entry the search tile opened, or -1. */
  private searchAt: number = -1;
  /** `music.searchQuery` (MusicModels.kt:35): the query the host last committed. */
  private searchQuery: string = '';
  /** When the field's result word is owed, or -1 when nothing is pending. */
  private searchSettleAt: number = -1;
  /** The text the pending settle was asked about. */
  private searchSettleText: string = '';
  /** The field was opened and still has to take focus on the next frame. */
  private searchFocusWant: boolean = false;
  /** How many frames the focus request has been refused for. */
  private searchFocusTries: number = 0;
  /** The field was blurred and still has to give up its focus on the next frame. */
  private searchBlurWant: boolean = false;
  /** The page geometry the input was last built with; an unchanged one keeps it. */
  private inputGeo: string = '';
  /** `ime.target()` (SearchField.kt:45): the keyboard's bottom inset in px. */
  private imeBottom: number = 0;
  /** The inset the search page's specs were last applied with. */
  private imeSeen: number = 0;
  /** `q.armed` (SearchQuery): the keyboard was up while the field was open. */
  private searchArmed: boolean = false;
  /** The playlists page's header (no pivots), measured once per page geometry. */
  private playlistsChrome: Chrome | null = null;
  /** The queue page's header ("queue", no pivots), measured once per geometry. */
  private queueChrome: Chrome | null = null;
  /** 相册页的标题 "pictures"（无 pivot），走与其余主菜单项相同的 T2/T4h 标题形变。 */
  private picturesChrome: Chrome | null = null;
  /** The album page's own header ("albums", no pivots), measured once per geometry. */
  private albumChrome: Chrome | null = null;
  /** The artist page's own header ("artists" + albums/songs), measured once per geometry. */
  private artistChrome: Chrome | null = null;
  /** How many times the artist page asked for a frame (`ArtistModel.wakes`). */
  private artistWakes: number = 0;
  /** The artist page's first sync, logged once so a probe can read its state. */
  private artistLogged: boolean = false;
  /** The settings page's header ("settings" + the pivots the catalog lists). */
  private settingsChrome: Chrome | null = null;
  /** The pivot words `settingsChrome` was measured with, so a change rebuilds it. */
  private settingsChromeNames: string[] = [];
  private settingsChromeLang: number = -1;
  private langAppliedRev: number = -1;
  /** The player facts the row catalog was last built from, so a change re-sets the pivots. */
  private settingsSig: string = '';
  /** How many times the settings page asked for a frame (`SettingsModel.wakes`). */
  private settingsWakes: number = 0;
  /** The settings page's first sync, logged once so a probe can read its state. */
  private settingsLogged: boolean = false;
  /** The pivot the settings page was last seen on, so a switch can be logged once. */
  private settingsPivot: number = -1;
  /** Was the settings page's pivot switch moving on the previous tick? */
  private settingsWasMoving: boolean = false;
  /** The open sheet is the sleep sheet (`live = o to Live.Sleep`, SettingsActs.kt:395). */
  private sleepLive: boolean = false;
  /** The minutes the sleep timer had on the previous tick, so a drop is seen once. */
  private sleepLeftWas: number = 0;
  /** The draw half `sideOf` built for the settings page it answered this frame. */
  private settingsDrawOf: SettingsDraw | null = null;
  /** The page `Scale` the cached settings draw was built for; a rebuild swaps it. */
  private settingsDrawScale: Scale | null = null;
  /**
   * The EQ page: its header ("eq" + the pivots its pane lists), the pane the
   * model reads its pivots from (`EqRowsPane(EQ_HEADER, rows)`, Launcher.kt:845),
   * and how many times the page asked for a frame.
   */
  private eqChrome: Chrome | null = null;
  private eqChromeNames: string[] = [];
  private eqPane: EqRowsPane | null = null;
  private eqWakes: number = 0;
  private eqWaking: boolean = false;
  private eqLogged: boolean = false;
  /** The pivot table the EQ model was last given, so a change re-sets it. */
  private eqSig: string = '';
  private eqSigAt: number = -1000000;
  /** The draw half `sideOf` built for the EQ page it answered this frame. */
  private eqDrawOf: EqDraw | null = null;
  /** The EQ pane the cached `eqDrawOf` was built against. */
  private eqDrawPane: EqRowsPane | null = null;
  /** The EQ page's `RowsLayer` (`eqLayer`), kept for as long as its model is. */
  private eqLayer: RowsLayer<EqLine, EqLook> | null = null;
  private eqLayerModel: EqModel | null = null;
  /** The engine's own EQ view, which this port has no source for. */
  private readonly eqView: StateCell<EqView> = new StateCell<EqView>(new EqView());
  private eqEngine: LocalEq | null = null;
  private correctionEngine: LocalEq | null = null;
  /**
   * `ThumbHold` (Thumb.kt:124-127) for the settings page's scrollbar, and the
   * `key(m.entry) { key(side, m.content(side)) }` that re-creates it
   * (RowsLayer.kt:254).
   */
  private settingsThumbKey: string = '';
  private settingsThumbProps: ThumbProps | null = null;
  private settingsThumbSnap: number = 0;
  /** How many frames of the settings scrollbar the probe has reported. */
  private settingsThumbProbe: number = 0;
  /** The same `ThumbHold` for the EQ page's scrollbar (RowsLayer.kt:252-255). */
  private eqThumbKey: string = '';
  private eqThumbProps: ThumbProps | null = null;
  private eqThumbSnap: number = 0;
  /** How many frames of the EQ scrollbar the probe has reported. */
  private eqThumbProbe: number = 0;
  /**
   * `sideOf` 单槽缓存：同一页静止时每帧重建 PageSide + Paint 纯属浪费；
   * 键=页码/Scale/模型/配色/bands/焦点或遮挡状态/条目/chrome/draw/枢轴/lift 等，
   * 任一变化即重建，避免持有过期快照（如 AlbumPaint 的 lift、SettingsPaint 的 tops）。
   */
  private sideSide: PageSide | null = null;
  private sideKind: number = 0;
  private sidePage: Scale | null = null;
  private sideModel: Object | null = null;
  private sideAccent: number = -1;
  private sideBands: Band[] | null = null;
  private sideFlags: number = -1;
  private sideItem: number = -2;
  private sideChrome: Object | null = null;
  private sideDraw: Object | null = null;
  private sidePivot: number = -2;
  private sideLift: number = -999999;
  private sideExtra: Object | null = null;
  private sideEqPane: EqRowsPane | null = null;
  private sideNum: number = -1;
  private sideNum2: number = -1;
  /** Look 按 lookStore.revision 缓存：每帧 Look.of 会做十几次 Map 查询 + 闭包数组解析。 */
  private lookRevCache: number = -1;
  private lookObjCache: Look | null = null;
  /** SaverGate / KeepOn 只在 Look 或充电状态变化时重建。 */
  private saverGateLook: Look | null = null;
  private saverGatePlug: number = -1;
  private saverGate: SaverGate | null = null;
  private saverPlugSample: number = 0;
  private saverPlugAt: number = -1000000;
  /** settingsInfoSig 降频缓存：设置页静止时没必要时每帧拼一整串签名。 */
  private settingsSigVal: string = '';
  private settingsSigAt: number = -1000000;
  private settingsSigForce: boolean = false;

  /** `liftOver` / `liftModel` (MusicHost.kt:530, :546): the overlay that lifted a rows page, and the page. */
  private liftOver: Overlay | null = null;
  private liftModel: SettingsModel | EqModel | null = null;
  private hadTurn: boolean = false;
  /**
   * Was the hub moving on the previous tick?
   *
   * The pump draws after `hubTick` / `hubAim`, so the tick that ends a motion
   * already holds the final offset — but `hub.animating` is false by then, and
   * without this flag that last state would never be painted: the screen would
   * keep the frame from one tick earlier, a few pixels short of the target.
   */
  private hubWasMoving: boolean = false;
  // Home.
  private homeKeys: HomeEntry[] = [];
  private homeInk: HomeInk | null = null;
  private homeGeo: HomeGeo | null = null;
  private homeMenu: HomeMenu | null = null;
  private homePaint: LauncherHomePaint | null = null;
  private homeInks: Inks = new Inks(Ink.WHITE);
  private pressedItem: number = -1;
  private pressedRing: boolean = false;
  // Now playing: a synthetic track, because there is no transport until M4.
  // Its metadata matches the real "Daft Punk — One More Time" (320 s) so the
  // online-lyrics fetch can verify against LRCLIB's duration gate.
  private npModel: NowPlayingModel = new NowPlayingModel();
  /** Last track id written to play history, so one play records once. */
  private historyRecorded: number = -1;
  private npShown: NpShown = new NpShown(2, 320000, 'Daft Punk', 'Discovery', 'One More Time',
    'Aerodynamic', ['Veridis Quo'], null, '', 3);
  private npState: PlayerState = new PlayerState(3, 0, 0, 2, true,
    new Anchor(0, 1000, 0, true, 320000), false, Repeat.Off, null, false);
  private npGeo: NpLayout | null = null;
  private npHalves: NpHalf[] = [];
  private npInks: NpHalfInk[] = [];
  private npPaint: NpPagePaint | null = null;
  private npTouch: NpTouch | null = null;
  /** `opened` (MusicHost.kt:493): the play open the host is holding, or null. */
  private npOpened: PlayOpen | null = null;
  /** `npPrimed` (MusicHost.kt:481): the track the half inks were last primed for. */
  private npPrimed: number | null = null;
  /** The last `np.revision` the collector saw (MusicHost.kt:2145-2151). */
  private npRevWas: number = -1;
  /** The last `stack.armed` the collector saw (MusicHost.kt:2144). */
  private armedWas: boolean = false;
  private accent: drawing.Brush = new drawing.Brush();
  // Input.
  private arbiter: Arbiter | null = null;
  /** The page-level `Swipes`; `turn` is re-armed per press in `deliver`. */
  private swipes: Swipes | null = null;
  // The aim animation of HubLayer.kt:514-543: `LaunchedEffect(m.aimAt)` eases the
  // showing list from its offset to `m.aim` over `Tok.motion_scroll`.
  private aimSeen: number = 0;
  private aimList: ListTouch | null = null;
  private aimFrom: number = 0;
  private aimTo: number = 0;
  private aimT0: number = -1;
  private aimE: number = 0;
  private aimCuts: number = 0;
  /** `m.aimJump` / `m.aimU`: the section scrub in flight (HubLayer.kt:520-521). */
  private aimJump: JumpScroll | null = null;
  private aimJumpU: number = 0;
  /** The pivot whose strip boxes have been logged; -1 before the first one. */
  private boxesPivot: number = -1;
  private tap: Tap = new Tap();
  /** `ToastStrip`'s own `Tap` (Toast.kt:355-376), at `layer = OVER`. */
  private toastTap: Tap = new Tap();
  private touchX: number = 0;
  /** 触摸事件复用池：每个 move 事件不再新建 PointerSample[] / GateTouch / 回调闭包。 */
  private touchPtrPool: PointerSample[] = [new PointerSample()];
  private readonly touchNoHistory: PointerSample[][] = [];
  private shellTouchEv: GateTouch = new GateTouch();
  private readonly passShellEvent = (k: GateTouch): boolean => this.deliver(k);
  private touchY: number = 0;
  private downAt: number = 0;
  private lastBackAt: number = 0;
  /** vp → px: `TouchEvent.touches` is in vp, the canvas and every Scale in px. */
  private density: number = 1;
  private errCount: number = 0;
  /** When the press that is being handled went down, and when the stack last moved. */
  private pressAt: number = 0;
  private navAt: number = 0;
  /** The quickplay section tile a press landed on, or -1 when none did. */
  private pressedTile: number = -1;
  /** The panel's own press state — `st.press` / `st.focus` (Quickplay.kt:513-568). */
  private qpPress: QuickplayPress = new QuickplayPress();
  /** `qp`'s scroll half — the rested / asked answer and the aim (Quickplay.kt:462-558). */
  private qpScroll: QuickplayScroll = new QuickplayScroll(this.qpPress);
  /** The panel's own `FuneList` (Quickplay.kt:779) as a track, and the touch over it. */
  private qpTrack: QpTrack = new QpTrack();
  private qpTouch: ListTouch | null = null;
  /** The ppu the panel's list was laid out at, for `onRescale` (Arbiter.kt:244-249). */
  private qpTrackPpu: number = 0;
  /** Was the panel's list moving on the previous tick? */
  private qpListMoved: boolean = false;
  /** One-shot probe: the panel's list was dragged off zero. */
  private qpDragLogged: boolean = false;
  /** The aim the pump is easing, and what it has already seen (`st.aims`). */
  private qpAimLive: boolean = false;
  private qpAimSeen: number = 0;
  private qpAimFrom: number = 0;
  private qpAimTo: number = 0;
  private qpAimT0: number = -1;
  private qpAimE: number = 0;
  /** `qp.pan` (Quickplay.kt:275-367): the panel's peek / front clock. */
  private qpPan: QpPan = new QpPan();
  /**
   * `homes`（MainActivity.kt:45 `private var homes by mutableIntStateOf(0)`）在页面层已读到的值。
   *
   * 原版靠 `LaunchedEffect(homes)`（Launcher.kt:599）在这个计数变化时跑一次 `WarmHome`；端口的
   * EntryAbility 把计数写进 AppStorage（`onNewWant`），帧泵每帧读一次，读到变化才跑。
   */
  private homesSeen: number = 0;
  /** `peekDown` (HomeHost.kt:506): this press started inside the peek box. */
  private peekDown: boolean = false;
  /** The press landed on the peeked panel's strip, which opens it (HomeHost.kt:822). */
  private pressedPeek: boolean = false;
  /** The press landed on the opened menu's box, which closes the panel. */
  private pressedBack: boolean = false;
  /**
   * Was the panel moving on the previous tick?
   *
   * `pan.settle` marks the panel still on the tick its run ends, and that tick
   * has to be painted — the frame before it still shows the run's last value,
   * and the frame after it would already be a resting one that never asks for a
   * redraw. Same landing tick as `hubWasMoving` (M4-z).
   */
  private qpWasMoving: boolean = false;
  /** Hub pivot hit during press (index, or -1 when none). */
  private pressedPivot: number = -1;
  /** One-shot probe: dump what the now-playing page is actually given. */
  private npLogged: boolean = false;
  /** The track the hub was last told about, so `trackIds` is read once per change. */
  private playedTrack: number | null = null;
  /** One-shot probe: the track `syncPlaying` last reported skipping. */
  private playSkipLogged: number | null = null;
  /** One-shot probe: how many resting hub frames were reported after playback began. */
  private restProbe: number = 0;
  /** One-shot probe: the first time the hub read covers for a row. */
  private thumbsLogged: boolean = false;
  /** M4-m probe: the save-stack depth the first frame saw, and how many frames broke it. */
  private saveBase: number = -1;
  private saveProbe: number = 0;
  /** M4-m probe: the first frame's matrix and clip bounds, and the landed-frame countdown. */
  private baseMat: number[] = [];
  private baseClip: number[] = [];
  private landProbe: number = 0;
  /** M4-m probe: how many frames of the current turn are still to be reported. */
  private turnProbe: number = 0;
  /** `side build` probe: how many of its lines the session already printed. */
  private sideBuildProbe: number = 0;
  /** `HubModel.wakeSends` as last seen, so a `poke()` becomes a redraw. */
  private hubWakes: number = 0;
  /** How many frames of the current pivot switch the probe has reported. */
  private switchProbe: number = 0;
  /** How many pump ticks the clock probe has reported. */
  private pumpProbe: number = 0;
  /** The jank probe: the last VSync tick (ms) and how many long gaps it has reported. */
  private lastVsyncMs: number = -1;
  // Animation clock: VSync timestamps are monotonic and evenly spaced; the wall
  // clock (Date.now) ticks in whole milliseconds at an arbitrary phase, so at
  // 120 Hz it hands the saver alternating 8/9 ms steps and can even step back
  // when the system clock is corrected. Keep one epoch-aligned monotonic clock
  // for every frame tick.
  private frameClockWall: number = -1;
  private frameClockVsync: number = -1;
  private frameClockLast: number = -1;
  private jankProbe: number = 0;
  /** Probe: how many `home split` lines have been printed. */
  private homeSplitLogs: number = 0;
  /** Probe: how many `page split` lines have been printed. */
  private pageSplitLogs: number = 0;
  /** Probe: milliseconds the frame's `canvas.clear` took. */
  private clearMs: number = 0;
  /** Probe: `paintFrame` vs the overlay hooks inside one `draw`. */
  private paintMs: number = 0;
  private overMs: number = 0;
  /** Probe: milliseconds `ctx.canvas` took to hand over. */
  private canvasMs: number = 0;
  /** Probe: milliseconds `ctx.invalidate()` blocked — the raster, surfacing. */
  private invMs: number = 0;
  /** Probe: milliseconds the idle-frame glow warm-up took. */
  private warmMs: number = 0;
  /** One-off probe: how many slow ticks the push split has reported. */
  private splitProbe: number = 0;
  private dbgQp: number = 0;
  private dbgKeep: number = 0;
  private dbgIdle: number = 0;
  private slowSyncLogs: number = 0;
  /**
   * M13-track probe: one gesture, counted at both ends of the pipe. `moves` is
   * what the platform delivered, `frames` what the pump painted while the finger
   * was down, `moveGap` the longest silence between two samples and `drawLag` the
   * longest wait from a sample to the next painted frame. A gesture that follows
   * the finger has as many frames as moves and a lag of one VSync.
   */
  private gAt: number = 0;
  private gMoves: number = 0;
  private gFrames: number = 0;
  private gLastMoveAt: number = 0;
  private gMoveGap: number = 0;
  private gDrawLag: number = 0;
  private gDownX: number = 0;
  private gDownY: number = 0;
  /** M13-track: the page offset the last mid-drag probe read (px). */
  private gPage: number = -99999;
  /** The cover currently loaded for the now-playing art slot, and what it is for. */
  private npArtImg: ArtImage | null = null;
  private npArtTrack: number = -1;
  private npArtSide: number = 0;
  /** NP 滑动用的邻页封面缓存（按 track 存，已按 artSide 解码），最多保留 8 张。 */
  private readonly npArtCache: Map<number, ArtImage> = new Map<number, ArtImage>();
  private readonly npArtLoading: Set<number> = new Set<number>();
  /** 播放进度等时间型重绘的上次刻度（ms / motion_progress）；静止页面不再逐帧重绘。 */
  private playTickSeen: number = -1;
  /** M22-2: the artist backdrop drawn behind Now Playing, separate from the cover. */
  private readonly npBackdrop: NpBackdrop = new NpBackdrop();
  private npSwipeBackdrop: boolean = false;
  private npPhotoImg: ArtImage | null = null;
  private npPhotoRef: ArtPhotoRef | null = null;
  private npPhotoTrack: number = -1;
  private npPhotoName: string = '';
  /** `models.np.warm` (HomeHost.kt:796): the cover a pressed tile decoded ahead of the page. */
  private npWarm: NpWarm | null = null;
  /** The cover for quickplay's playing tile; its side differs from NP's. */
  private qpArtImg: ArtImage | null = null;
  private qpArtTrack: number = -1;
  private qpArtSide: number = 0;
  /** Idle saver over Now Playing (SaverScreen.kt): activity clock and scene state. */
  private saverActivityAt: number = 0;
  private saverStartedAt: number = 0;
  private saverTrack: number = -1;
  private saverScene: number = -1;
  private saverVisible: boolean = false;
  private saverWakeTouch: boolean = false;
  private saverMainWord: Word | null = null;
  private saverLabelWord: Word | null = null;
  /** The scene engine (SaverScenes.kt); built lazily, once a Scale is in hand. */
  private saver: Saver | null = null;
  /** SaverWordsFeed: lyric lines handed to the saver only when the key changes. */
  private readonly saverWords: SaverWordsFeed = new SaverWordsFeed();
  /** M18: the artist page's own feed for the shared MV stage. */
  private readonly artistWords: SaverWordsFeed = new SaverWordsFeed();
  private readonly npMvWords: SaverWordsFeed = new SaverWordsFeed();
  /** SaverSlotFeed: cover slot pixels decoded once per track/art. */
  private readonly saverSlots: SaverSlotFeed = new SaverSlotFeed();
  private saverPendingShow: boolean = false;
  /** Key of the baked saver backdrop (photo revision + blur switch + look revision). */
  private saverBgKey: string = '';
  /**
   * IdleClock (MusicHost.kt:1514-1566): after `Tok.settings_npReturn` seconds
   * without touch or key on any page other than Now Playing, the shell returns
   * to Now Playing. `idleSpent` keeps it to one jump per input burst.
   */
  private idleLast: number = 0;
  private idleSpent: boolean = false;
  private readonly idleKeys: Set<number> = new Set<number>();
  private idleReturnedAt: number = -1;
  private idleFinger: boolean = false;
  /** M23: media card / live island click asks the app to open Now Playing. */
  private openNpAskSeen: number = 0;
  private openNpAskAt: number = 0;
  /** The frame clock the saver's position callback reads. */
  private saverNow: number = 0;
  /** Dev probe: paints the saver over whatever page is up, for screenshots. */
  private readonly saverProbe: boolean = false;
  private saverInk: Inks = new Inks(Ink.WHITE);
  /** Every panel item's art ref, by `kind:id` — what the tiles ask their cover for. */
  private qpRefs: Map<string, ArtRef> = new Map<string, ArtRef>();
  /** The section tiles' covers by `kind:id:side`, and the asks still in flight. */
  private qpArts: Map<string, ArtImage> = new Map<string, ArtImage>();
  private qpArtPending: Set<string> = new Set<string>();
  /** The covers that were asked for and refused — the original's `failed` set. */
  private qpArtFailed: Set<string> = new Set<string>();
  /** The playing item's art ref, and whether its cover was refused. */
  private qpPlayingRef: ArtRef | null = null;
  private qpArtLost: boolean = false;
  /** The caption box of every tile, rebuilt with the layout (`remember(qpLayout)`). */
  private qpBoxes: QpBoxes | null = null;
  /** The grid covers whose read is still in flight, so a frame does not re-ask. */
  private artPending: Set<string> = new Set<string>();
  /** How many times the album page asked for a frame (`AlbumModel.wakes`). */
  private albumWakes: number = 0;
  /** The album page's first sync, logged once so a probe can read its state. */
  private albumLogged: boolean = false;
  /** One-shot probe: the first grid cover that landed. */
  private artLogged: boolean = false;
  /** One-shot probe: the first pane whose track got the px spec. */
  private trackLogged: boolean = false;
  /** One `ListTouch` per pane, in pivot order — `m.lists` in the original. */
  private hubLists: ListTouch[] = [];
  /** `Modifier.edgeScrub` on the hub's list box: the press's own scrub, or null. */
  private scrub: EdgeScrub<number> | null = null;
  /** The list box's top in canvas px, so a later event is measured like the down. */
  private scrubTop: number = 0;
  /** The list page's `ListTouch`, rebuilt when the page entry changes. */
  private listTouch: ListTouch | null = null;
  private listTouchEntry: number = -1;
  /** The queue page's `ListTouch`, rebuilt when the page entry changes. */
  private queueTouch: ListTouch | null = null;
  private queueTouchEntry: number = -1;
  /** The album page's list touch, and the entry it was built for. */
  private albumTouch: ListTouch | null = null;
  private albumTouchEntry: number = -1;
  /** The album row a press landed on, or -1. */
  private pressedAlbumRow: number = -1;
  /** `headTap`'s state: the ring a press landed on, and whether it hit the head / cover. */
  private pressedAlbumRing: number = -1;
  private pressedAlbumHead: boolean = false;
  private pressedAlbumArt: boolean = false;
  /** The album page's aim animation (AlbumLayer.kt:212-236). */
  private albumAimList: ListTouch | null = null;
  private albumAimSeen: number = 0;
  private albumAimFrom: number = 0;
  private albumAimTo: number = 0;
  private albumAimT0: number = -1;
  private albumAimE: number = 0;
  private albumAimCuts: number = 0;
  /** The album-column page's list (`colTouch`, AlbumColLayer.kt:64-79). */
  private colTouch: ListTouch | null = null;
  private colTouchEntry: number = -1;
  private colAimList: ListTouch | null = null;
  private colAimSeen: number = 0;
  private colAimFrom: number = 0;
  private colAimTo: number = 0;
  private colAimT0: number = -1;
  private colAimE: number = 0;
  private colAimCuts: number = 0;
  private colWakes: number = -1;
  private colLogged: boolean = false;
  /** `colRow` / `colRing`: what the column's press landed on. */
  private colRow: number = -1;
  private colRing: boolean = false;
  private colStarted: boolean = false;
  /** `colFireAt`: the hub page whose held letter column is released one frame later. */
  private colFireAt: MusicEntry | null = null;
  /** The jump overlay's own list (`FuneList` inside `JumpGridOverlay`). */
  private jumpTouch: ListTouch | null = null;
  private jumpTouchGrid: JumpGrid | null = null;
  private jumpX0: number = 0;
  private jumpY0: number = 0;
  private jumpLow: number = 0;
  private jumpAtTop: boolean = false;
  private jumpSeq: number = 0;
  /** The playlists page's `ListTouch`, rebuilt when the page entry changes. */
  private playlistsTouch: ListTouch | null = null;
  private playlistsTouchEntry: number = -1;
  /** One `ListTouch` per artist pane (`m.lists`), rebuilt when the entry changes. */
  private artistLists: ListTouch[] = [];
  private artistListsEntry: number = -1;
  /** The artist ring a press landed on, and the artist row it landed on (-1 = none). */
  private pressedArtistRing: number = -1;
  private pressedArtistRow: number = -1;
  /** Artist pivot hit during press (index, or -1 when none). */
  private pressedArtistPivot: number = -1;
  /** Settings pivot hit during press (index, or -1 when none). */
  private pressedSettingsPivot: number = -1;
  /** The settings page's `RowsLayer`, kept for as long as its model is. */
  private settingsLayer: RowsLayer<SettingRow, SettingLook> | null = null;
  private settingsLayerModel: SettingsModel | null = null;
  /** The row's tap target for the press in flight. */
  private settingsRowTap: Tap | null = null;
  /** The EQ row's tap target for the press in flight. */
  private eqRowTap: Tap | null = null;
  /** The EQ strip's pivot box the press landed on, or -1. */
  private pressedEqPivot: number = -1;
  /** `eqActs` (MusicHost.kt:523): the `EqActs` of each EQ page, one per model. */
  private readonly eqActs: Map<EqModel, EqActs> = new Map<EqModel, EqActs>();
  /** `eqSheets` (MusicHost.kt:523): the EQ sheets still open, each with its `closed`. */
  readonly eqSheets: EqSheet[] = [];
  /** The `(overlay, top)` pair `eqSheets` was last read against (MusicHost.kt:2189). */
  private eqSheetOver: Overlay | null = null;
  private eqSheetTop: MusicEntry | null = null;
  /**
   * `fieldRun` (MusicHost.kt:515): the open field sheet and what the host
   * remembers about it, or null. An EQ pane reaches it through `fields`.
   */
  fieldRun: FieldRun | null = null;
  /**
   * `menuHost.scrim` (MenuHost.kt:11) for the open sheet: what a press outside
   * the panel answers, true when the sheet stays (MenuLayer.kt:143). Null is the
   * plain sheet's own `{ false }`, which closes.
   */
  private sheetScrim: (() => boolean) | null = null;
  /**
   * The values collector's `seen` and the last `(values, field)` it read
   * (MusicHost.kt:2176-2186).
   */
  private fieldSeen: FieldRun | null = null;
  private fieldValues: string = '';
  private fieldField: number = -2;
  /**
   * `AdjustDown` (MusicHost.kt:3963-3967) for the field run's HUD: the hit and
   * the number box the press landed on, and whether the press is the HUD's.
   */
  private fieldDownHit: number = AdjustHit.None;
  /** The HUD press's own deadline: the number, held (MusicHost.kt:2832). */
  private fieldDownAt: number = 0;
  private fieldHoldFired: boolean = false;
  private fieldDownNumber: number = -1;
  private fieldOwns: boolean = false;


  /** Was the stack still when this press began, before its own `touchDown` ask? */
  private pressStill: boolean = false;
  /** Did the settings model's `wakeAt` ask for a frame on the previous tick? */
  private settingsWaking: boolean = false;
  /** The press landed on the page title (`Chrome.HEADER`), which pops the page. */
  private pressedHeader: boolean = false;
  /** Has the artist page armed its press? See `at`. */
  private artistStarted: boolean = false;
  /** Has the now-playing layer armed its press? See `at`. */
  private npStarted: boolean = false;
  /** Did the now-playing pan take this press's gesture? The cut keeps its seek. */
  private npPanTook: boolean = false;
  /** 切歌拖拽的最近一次采样（设计单位/ms），用于松手弹簧初速。 */
  private npDragX: number = 0;
  private npDragT: number = 0;
  private npDragVx: number = 0;
  /** 静态 MV 接管时已消费当前手势，松手前不再传给下层页面。 */
  private npMvEat: boolean = false;
  /** Was the artist page moving on the previous tick? See `hubWasMoving`. */
  private artistWasMoving: boolean = false;
  /** How many frames of the current artist pivot switch the probe has reported. */
  private artistSwitchProbe: number = 0;
  /** The showing artist pane's aim animation (AimRunner, ListPaneLayer.kt:84-108). */
  private artistAimList: ListTouch | null = null;
  private artistAimPane: number = -1;
  private artistAimSeen: number = 0;
  private artistAimFrom: number = 0;
  private artistAimTo: number = 0;
  private artistAimT0: number = -1;
  private artistAimE: number = 0;
  private artistAimCuts: number = 0;
  /** One-shot probe: the first frame a hub list was dragged off its top. */
  private dragLogged: boolean = false;
  /** The list that was moving last frame, so its settle is reported once. */
  private hubMoved: number = -1;
  /** One-shot probe: the first frame a hub list was dragged past its end. */
  private overLogged: boolean = false;
  /** One-shot probe: the first hub frame tick. */
  private thumbTickLogged: boolean = false;

  aboutToAppear(): void {
    this.saverActivityAt = Date.now();
    this.idleLast = this.saverActivityAt;
    this.idleSpent = false;
    // M19: one deterministic pass over curves, overlays, pivot drag/spring,
    // page transitions, press and list inertia; logs `motion parity: n/n`.
    const parity = motionParity();
    hilog.info(DOMAIN, TAG, 'motion parity: %{public}s', parity[1]);
    const site = siteParity();
    hilog.info(DOMAIN, TAG, 'site parity: %{public}s', site[1]);
    // `DisposableEffect(host, np) { val held = host::heldOffset; np.lyrics.held = held;
    // onDispose { if (np.lyrics.held === held) np.lyrics.held = { null } } }`
    // (MusicHost.kt:3933-3937). The port's `npModel` is one instance for the
    // page's whole life, so the hook is set once and there is no dispose to
    // restore `{ null }` on.
    this.npModel.lyrics.held = (t: number): number | null => this.heldOffset(t);
    this.accent.setColor(Accent.color(this.accentHue, this.accentOff));
    this.accent.setAntiAlias(true);
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.appCtx = ctx;
    folderScanSelfCheck(ctx.filesDir).then((r: string): void => {
      hilog.info(DOMAIN, TAG, 'folder scan selfcheck: %{public}s', r);
    });
    hilog.info(DOMAIN, TAG, 'm3u selfcheck: %{public}s', m3uSelfCheck());
    hilog.info(DOMAIN, TAG, 'local lyrics selfcheck: %{public}s', localLyricsSelfCheck(ctx.filesDir));
    hilog.info(DOMAIN, TAG, 'lyric cache selfcheck: %{public}s', lyricCacheSelfCheck(ctx.filesDir));
    hilog.info(DOMAIN, TAG, 'lyric offset selfcheck: %{public}s', lyricOffsetSelfCheck(ctx.filesDir));
    this.lyricOffsets = new LyricsOffsetStore(ctx.filesDir);
    // `Prefs.of(context)` (Prefs.kt:93): the `Look` values the settings page wrote
    // in an earlier run are read back before anything builds a settings row.
    this.lookStore.open(ctx);
    // `Core::load_sound` (core.cpp:3660): the engine's persisted Sound block.
    this.soundStore.open(ctx);
    const savedSound: Sound | null = this.soundStore.load();
    if (savedSound !== null) {
      this.sound = savedSound;
    }
    // `Core::load_play` (core.cpp): through / resume from an earlier run.
    this.playStore.open(ctx);
    const savedPrefs: PlayPrefs | null = this.playStore.loadPrefs();
    if (savedPrefs !== null) {
      this.modes = savedPrefs;
    }
    // `prefs.getBoolean(FETCH, FETCH_DEFAULT)` (Engines.kt:93): the online lyrics
    // switch defaults to on — only an explicit `off` from a prior run turns it off.
    this.lyricsOnline = this.lookStore.read().get('lyricsOnline') !== 'off';
    this.artistPhoto = this.lookStore.read().get('artistPhoto') === 'on';
    this.lyricsMode = this.lookStore.read().get('lyricsMode') === 'on';
    // `BuildConfig.VERSION_NAME` is what the original hands `SettingsInfo.version`;
    // here the same fact is the bundle's own version name. A failed read leaves the
    // original's empty default, which is what the `about` row prints then.
    try {
      this.appVersion =
        bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT)
          .versionName;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'app version: %{public}s', JSON.stringify(e));
    }
    this.onlineHttp = new OnlineHttp(`FunePlayer-HarmonyOS/${this.appVersion || '1.0'}`);
    this.lrclib = new Lrclib(ctx, this.onlineHttp);
    this.lrclibNetworkSelfCheck();
    this.netease = new Netease(this.onlineHttp, ctx.filesDir);
    this.lyricSourceStore.open(ctx);
    this.lyricPrefs = this.lyricSourceStore.load();
    // `MusicSource.eq` / `MusicSource.correction`: the two persistent EQ slots.
    this.eqEngine = new LocalEq(ctx, 'eq');
    this.correctionEngine = new LocalEq(ctx, 'correction');
    this.eqEngine.view().watch((v: EqView): void => {
      this.eqChanged(false, v);
    });
    this.correctionEngine.view().watch((v: EqView): void => {
      this.eqChanged(true, v);
    });
    this.onlineScrobbler = new OnlineScrobbler(ctx, this.onlineHttp);
    this.artistPhotoSource = new ArtistPhotoSource(ctx, this.onlineHttp);
    this.artistPhotoSelfCheck(ctx.filesDir);
    // The `about` sheet names this app, not the Android original: the label the
    // launcher shows is the same fact the sheet prints.
    try {
      this.appName = ctx.resourceManager.getStringSync($r('app.string.app_name'));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'app name: %{public}s', JSON.stringify(e));
    }
    // The `Look` values an earlier run wrote are applied before the first frame.
    this.applyLook();
    // M2: open the on-disk index before the first frame, so a relaunch draws
    // the real library instead of an empty one. A corrupt or missing file
    // yields an empty index, not a crash.
    this.lib = new LocalLibrary(ctx);
    this.shellLib.lib = this.lib;
    this.transport = new ShellTransport(ctx, this.shellLib, (e: EngineEvent): void => {
      this.seekHold.edge(e);
    });
    this.transport.applySound(this.sound);
    this.transport.applyPrefs(this.modes, this.playStore);
    this.transport.restorePlay(this.playStore, this.modes);
    // The view goes in even when the index is empty: every pane reads through
    // `libraryView()`, so an empty index answers empty rows and the invitation
    // below stays reachable. `QueueView` adds the one listing the index cannot
    // answer — `Listing.Queue`, which lives on the transport's own echo.
    setLibraryView(new QueueView(this.lib.view(), (): Row[] => {
      const tr = this.transport;
      return tr === null ? [] : tr.queueRows();
    }, (): number => {
      const tr = this.transport;
      return tr === null ? 0 : tr.state().queueRevision;
    }));
    hilog.info(DOMAIN, TAG, 'library ready: %{public}d songs, empty=%{public}s',
      this.lib.songCount, this.lib.isEmpty() ? 'true' : 'false');
    this.applyLibrary();
    // `VolumeSource` (VolumeSource.kt:16-70) reads and writes the system media
    // stream; `this.volManager` / `this.volGroup` are that stream.
    try {
      const am = audio.getAudioManager();
      const vm = am.getVolumeManager();
      this.volManager = am;
      this.volGroup = vm.getVolumeGroupManagerSync(audio.DEFAULT_VOLUME_GROUP_ID);
      hilog.info(DOMAIN, TAG, 'volume source: index=%{public}d max=%{public}d',
        this.volGroup.getVolumeSync(audio.AudioVolumeType.MEDIA),
        this.volGroup.getMaxVolumeSync(audio.AudioVolumeType.MEDIA));
      this.applyPowerOnVolume();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'volume source failed: %{public}s', JSON.stringify(e));
    }
    // `VolumeKeys` (VolumeHost.kt:5-17) with `DisposableEffect(volumeKeys)`
    // (Launcher.kt:1196-1198): the activity's `onKeyDown` / `onKeyUp` take the
    // volume keys before anything else and consume both, so the system never
    // changes the volume. Here the platform's own interception takes that role:
    // `inputConsumer.on('keyPressed')` stops the system's answer and reports
    // press and release, and the press is answered by `fieldKey` first and
    // `volPress` second (`Launcher.kt:1197`).
    try {
      inputConsumer.on('keyPressed', { key: KeyCode.KEYCODE_VOLUME_UP, action: 2, isRepeat: true },
        this.volKeyUp);
      inputConsumer.on('keyPressed', { key: KeyCode.KEYCODE_VOLUME_DOWN, action: 2, isRepeat: true },
        this.volKeyDown);
      this.volKeysOn = true;
      hilog.info(DOMAIN, TAG, 'volume keys: intercepted up=%{public}d down=%{public}d',
        KeyCode.KEYCODE_VOLUME_UP, KeyCode.KEYCODE_VOLUME_DOWN);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'volume keys failed: %{public}s', JSON.stringify(e));
    }

    // `PlayKeys` (PlayKeys.kt:6-36): the activity's `onKeyDown` / `onKeyUp` take
    // the media play key before anything else, and only while it is tracked. The
    // same interception as the volume keys stands in for them.
    try {
      inputConsumer.on('keyPressed', { key: KeyCode.KEYCODE_MEDIA_PLAY_PAUSE, action: 2, isRepeat: true },
        this.playKey);
      this.playKeysOn = true;
      hilog.info(DOMAIN, TAG, 'play key: intercepted code=%{public}d',
        KeyCode.KEYCODE_MEDIA_PLAY_PAUSE);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'play key failed: %{public}s', JSON.stringify(e));
    }
    window.getLastWindow(ctx).then((win: window.Window) => {
      this.win = win;
      this.rebuild();
      try {
        win.on('windowSizeChange', (size: window.Size) => {
          // M7-ai probe: the shift defect would show up as a size the shell
          // never asked for. Log the trigger payload before the rebuild.
          hilog.info(DOMAIN, TAG, 'rebuild src=windowSizeChange %{public}dx%{public}d',
            size.width, size.height);
          this.rebuild();
        });
        win.on('avoidAreaChange', (area: window.AvoidAreaOptions) => {
          // M7-ai probe: which avoid area moved, and by how much — a bad
          // `windowOf` read after one of these is the shift defect's suspect.
          const r = area.area;
          hilog.info(DOMAIN, TAG, 'rebuild src=avoidAreaChange type=%{public}d top=%{public}s '
            + 'bottom=%{public}s left=%{public}s right=%{public}s', area.type,
            JSON.stringify(r.topRect), JSON.stringify(r.bottomRect),
            JSON.stringify(r.leftRect), JSON.stringify(r.rightRect));
          this.rebuild();
        });
        // `ime.target()` (SearchField.kt:45): the keyboard's inset in px, which the
        // search page's viewport and the field's own close both read.
        win.on('keyboardHeightChange', (height: number) => {
          this.imeBottom = height;
        });
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'window subscribe failed: %{public}s', JSON.stringify(e));
      }
    }).catch((e: Error) => {
      // No window handle: fall back to the geometry EntryAbility published.
      hilog.warn(DOMAIN, TAG, 'getLastWindow failed: %{public}s', JSON.stringify(e));
      this.rebuild();
    });
  }

  aboutToDisappear(): void {
    if (this.pump_ !== null) {
      this.pump_.on = false;
      this.pump_ = null;
    }
    if (this.volKeysOn) {
      try {
        inputConsumer.off('keyPressed', this.volKeyUp);
        inputConsumer.off('keyPressed', this.volKeyDown);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'volume keys off failed: %{public}s', JSON.stringify(e));
      }
      this.volKeysOn = false;
    }
    if (this.playKeysOn) {
      try {
        inputConsumer.off('keyPressed', this.playKey);
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'play key off failed: %{public}s', JSON.stringify(e));
      }
      this.playKeysOn = false;
    }
    this.volManager = null;
    this.volGroup = null;
    const tr = this.transport;
    if (tr !== null) {
      this.transport = null;
      tr.shutdown();
    }
    this.gate.dispose();
  }

  /** The transport, for the input sinks declared in this file. */
  transportOf(): ShellTransport | null {
    return this.transport;
  }

  /** Ask for one more frame, for the input sinks declared in this file. */
  redraw(): void {
    this.dirty = true;
  }

  /**
   * `applyLibrary`: point the now-playing model at the real library.
   *
   * Until now `npShown` and `npState` were fixed literals (Daft Punk / Discovery),
   * which meant the page drew a track that did not exist and the queue lines
   * below the title were fiction. Both are built here from the first page of the
   * SONGS listing, through the same `NpShown.ofRows` the Android host calls, so
   * the title, artist, album, next line and later lines all come from the same
   * source as the rest of the library.
   *
   * Covers are not wired: `Row.art` is carried through, but nothing decodes it
   * into an `ArtImage` yet, so the page draws its no-art path for now.
   */
  private applyLibrary(): void {
    if (this.lib === null || this.lib.isEmpty()) {
      return;
    }
    try {
      const page = this.lib.view().page(Listing.songs(), 0, 8);
      if (page.rows.length === 0) {
        return;
      }
      const rows: NpRow[] = [];
      for (let i = 0; i < page.rows.length; i++) {
        const r = page.rows[i];
        // `art` is null: kit/api's ArtRef and kit/np's ArtRef are separate
        // classes, and ArkTS rejects the structural conversion between them.
        // Nothing decodes art into an ArtImage yet, so the page takes its
        // no-art path either way.
        rows.push(new NpRow(r.id, r.title, r.sub, null, r.durationMs, r.album));
      }
      const shown = NpShown.ofRows(rows);
      this.npShown = shown;
      this.npState = new PlayerState(rows.length, 0, 0, rows[0].id, true,
        new Anchor(0, 1000, 0, true, shown.durationMs), false, Repeat.Off, null, false);
      hilog.info(DOMAIN, TAG, 'np from library: %{public}s / %{public}s / %{public}s, next=%{public}s',
        shown.title, shown.artist, shown.album, shown.next);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'np from library failed: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * `importAudio`: the invitation's button — add the music that is on the device.
   *
   * The picker is the system file browser filtered to audio, which is the only
   * door a third-party app has to the user's files (there is no readable media
   * provider, and a picked folder cannot be walked — see `Picker.ets`). The
   * folder a song came from becomes a library folder in the settings page.
   *
   * A cancelled picker answers nothing, which is not an error: the invitation
   * simply stays. Nothing here throws into the frame pump.
   */
  private async importAudio(): Promise<void> {
    const ctx = this.appCtx;
    const lib = this.lib;
    if (ctx === null || lib === null || this.importing) {
      return;
    }
    this.importing = true;
    this.dirty = true;
    try {
      const uris: string[] = await pickFiles(ctx, MAX_SELECT);
      const audioUris: string[] = [];
      const playlistUris: string[] = [];
      for (let i = 0; i < uris.length; i++) {
        const low = uris[i].toLowerCase();
        if (low.endsWith('.m3u') || low.endsWith('.m3u8')) {
          playlistUris.push(uris[i]);
        } else {
          audioUris.push(uris[i]);
        }
      }
      const added: number = audioUris.length === 0 ? 0 : await lib.importUris(audioUris);
      let lists = 0;
      for (let i = 0; i < playlistUris.length; i++) {
        const pr = await lib.importPlaylist(dirPathOf(playlistUris[i]));
        if (pr.playlistId !== null) {
          lists++;
        }
      }
      if (audioUris.length > 0 || playlistUris.length > 0) {
        hilog.info(DOMAIN, TAG, 'imported %{public}d audio of %{public}d picked, playlists=%{public}d, library now %{public}d',
          added, audioUris.length, lists, lib.songCount);
        this.refreshLibrary();
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'import failed: %{public}s', JSON.stringify(e));
    }
    this.importing = false;
    this.dirty = true;
  }

  private async importFolder(): Promise<void> {
    const ctx = this.appCtx;
    const lib = this.lib;
    if (ctx === null || lib === null || this.importing) {
      return;
    }
    this.importing = true;
    this.dirty = true;
    try {
      const res = await scanFolder(ctx);
      if (res.cancelled) {
        hilog.info(DOMAIN, TAG, 'folder pick cancelled');
      } else if (res.files.length === 0) {
        hilog.warn(DOMAIN, TAG, 'folder scan found no audio: %{public}s dirs=%{public}d errors=%{public}d',
          res.name, res.dirs, res.errors.length);
        this.showToast('no audio files', res.name, false);
      } else {
        const added: number = await lib.importUris(res.files);
        let lists = 0;
        for (let i = 0; i < res.playlists.length; i++) {
          const pr = await lib.importPlaylist(res.playlists[i]);
          if (pr.playlistId !== null) {
            lists++;
          }
        }
        hilog.info(DOMAIN, TAG, 'folder imported %{public}d of %{public}d under %{public}s, playlists=%{public}d, library now %{public}d',
          added, res.files.length, res.name, lists, lib.songCount);
        this.refreshLibrary();
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'folder import failed: %{public}s', JSON.stringify(e));
    }
    this.importing = false;
    this.dirty = true;
  }

  /**
   * `refreshLibrary`: hand the panes the new view and rebuild them.
   *
   * A pane reads the installed view in its constructor and on `rebuild()`, so a
   * library change only becomes visible after `rebuild()`; `seedHub` is the same
   * call the stack makes when it builds the hub model.
   */
  private refreshLibrary(): void {
    const lib = this.lib;
    if (lib === null) {
      return;
    }
    setLibraryView(lib.view());
    this.playedTrack = null;
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm !== null) {
      this.seedHub(hm);
    } else {
      const chrome = this.hubChrome;
      const cols = chrome === null ? 2 : new HubGrid(chrome.scale).cols;
      const panes = this.hubState.panes;
      for (let i = 0; i < panes.length; i++) {
        panes[i].rebuild(cols);
      }
      this.seedSongs();
      this.applyHubSpecs();
    }
    this.applyLibrary();
    this.dirty = true;
  }

  /** `reloadLibrary`: re-open the on-disk index and rebuild the panes. */
  private reloadLibrary(): void {
    const ctx = this.appCtx;
    if (ctx === null) {
      return;
    }
    this.lib = new LocalLibrary(ctx);
    this.shellLib.lib = this.lib;
    this.refreshLibrary();
  }

  /** `guideFace`: one role's TextFace at the page's ppu, tracking in em. */
  private guideFace(r: Role, s: Scale): TextFace {
    const size: number = rolePx(r, s, s.ppu);
    return new TextFace(roleFont(r, s, s.ppu), size, f32(f32(r.tracking) * f32(s.ppu)) / size);
  }

  /**
   * `guideButton`: the invitation's button, in page px.
   *
   * There is no invitation in the original — Android reads MediaStore, so its
   * library is never empty — so this geometry comes from the hub's own tokens:
   * `page_contentTop` for the top and `rowHeight` for the vertical rhythm.
   */
  private guideButton(s: Scale): Edges {
    const top: number = px(s.board.page_contentTop, s.ppu);
    const pitch: number = px(Tok.rowHeight, s.ppu);
    const w: number = Math.round(px(Tok.canvasW * 0.5, s.ppu));
    const h: number = Math.round(pitch * 1.5);
    const x0: number = Math.round((s.widthPx - w) / 2);
    const y0: number = Math.round(top + pitch * 3.6);
    return new Edges(x0, y0, x0 + w, y0 + h);
  }

  /**
   * `drawGuide`: the empty-library invitation, drawn over the hub's empty body.
   *
   * Two lines of text and one button. The button is the only interactive part;
   * everything else on this page is inert while the library is empty.
   */
  private drawGuide(canvas: drawing.Canvas, s: Scale): void {
    const top: number = px(s.board.page_contentTop, s.ppu);
    const pitch: number = px(Tok.rowHeight, s.ppu);
    const left: number = px(Tok.hubEdge, s.ppu);
    const box: Edges = this.guideButton(s);
    const ink: drawing.Brush = new drawing.Brush();
    ink.setAntiAlias(true);
    ink.setColor(Tok.color_pageHeader);

    const titleFace: TextFace = this.guideFace(Roles.dialogTitle, s);
    const title: Word = word('no music yet', Roles.dialogTitle.cased, titleFace, titleFace, null,
      s.board.fontHanMinPx);
    ink.setAlpha(Math.round(255 * Roles.dialogTitle.alpha));
    drawWord(canvas, ink, title, left, Math.round(top + pitch * 1.6));

    const subFace: TextFace = this.guideFace(Roles.listSecondary, s);
    const sub: Word = word('pick audio files and they show up here', Roles.listSecondary.cased,
      subFace, subFace, null, s.board.fontHanMinPx);
    ink.setAlpha(Math.round(255 * Roles.listSecondary.alpha));
    drawWord(canvas, ink, sub, left, Math.round(top + pitch * 2.6));

    const fill: drawing.Brush = new drawing.Brush();
    fill.setColor(this.pressedGuide ? Tok.color_tilePressed : Tok.color_tile);
    canvas.attachBrush(fill);
    canvas.drawRect({ left: box.x0, top: box.y0, right: box.x1, bottom: box.y1 });
    canvas.detachBrush();

    const line: drawing.Brush = new drawing.Brush();
    line.setColor(Tok.color_pageHeader);
    line.setAlpha(Math.round(255 * Tok.alpha_mid));
    const t: number = Math.max(2, Math.round(s.ppu * 0.4));
    canvas.attachBrush(line);
    canvas.drawRect({ left: box.x0, top: box.y0, right: box.x1, bottom: box.y0 + t });
    canvas.drawRect({ left: box.x0, top: box.y1 - t, right: box.x1, bottom: box.y1 });
    canvas.drawRect({ left: box.x0, top: box.y0, right: box.x0 + t, bottom: box.y1 });
    canvas.drawRect({ left: box.x1 - t, top: box.y0, right: box.x1, bottom: box.y1 });
    canvas.detachBrush();

    const labelFace: TextFace = this.guideFace(Roles.dialogItem, s);
    const label: Word = word(this.importing ? 'importing' : 'select music', Roles.dialogItem.cased,
      labelFace, labelFace, null, s.board.fontHanMinPx);
    ink.setAlpha(Math.round(255 * Roles.dialogItem.alpha));
    drawWord(canvas, ink, label, Math.round((box.x0 + box.x1 - label.width) / 2),
      Math.round(box.y0 + (box.y1 - box.y0) * 0.62));
  }

  /**
   * `ensureCover`: load a track's cover at one side for one surface.
   *
   * The original's art effects decode off the main thread; the device build
   * draws its placeholder until the decode lands and then redraws. Requests are
   * keyed by surface, track and side, so a frame loop asks for each cover once.
   */
  /**
   * `src.quickplay` (SheetActs.kt:185): this build's pin store, or null before
   * the library exists.
   *
   * A method, not an accessor: this class is an ArkUI `struct`, and a `get`
   * member inside one read as `undefined` on the instance — `openSheet` died on
   * `Cannot read property available of undefined` with the accessor in place,
   * while `syncQp`'s direct `lib.quickplay()` on the same object answered every
   * frame.
   */
  private quickplayOf(): Quickplay | null {
    const lib = this.lib;
    return lib === null ? null : lib.quickplay();
  }

  /**
   * `ApiQuickplay.load(tiles)` (QuickplaySource.kt:76-87): what the panel shows.
   *
   * The original reloads on `changes` — the library generation, the quickplay
   * revision and the player's `(track, index, playing)`; all three are in the key
   * here.
   *
   * `ready` (`library.generation > 0`) is not ported as a gate: this port's
   * `LocalLibrary` loads its store in the constructor and only bumps the
   * generation cell when a song is added or removed, so on a cold start with a
   * full library the generation is still 0 and the gate would never open. The
   * generation stays in the key, so a bump reloads the panel exactly as the
   * original's `changes` does.
   */
  private syncQp(): void {
    const lib = this.lib;
    const tr = this.transport;
    if (lib === null || tr === null) {
      return;
    }
    const v = libraryView();
    if (v === null) {
      return;
    }
    const st = tr.state();
    const gen = v.generation();
    const rev = lib.quickplay().revision().get();
    if (this.qpSeen && gen === this.qpGenSeen && rev === this.qpRevSeen &&
      st.track === this.qpTrackSeen && st.index === this.qpIndexSeen && st.playing === this.qpPlayingSeen) {
      return;
    }
    this.qpSeen = true;
    this.qpGenSeen = gen;
    this.qpRevSeen = rev;
    this.qpTrackSeen = st.track;
    this.qpIndexSeen = st.index;
    this.qpPlayingSeen = st.playing;
    const tiles: number = Math.trunc(Tok.quickplay_tiles);
    const pins: QpItem[] = this.qpItems(v.page(Listing.pins(), 0, 2147483647).rows);
    const history: QpItem[] = this.qpItems(v.page(Listing.history(), 0, tiles).rows);
    const newest: QpItem[] = this.qpItems(v.page(Listing.newAlbums(), 0, tiles).rows);
    const track: number | null = st.track;
    let playing: QpItem | null = null;
    if (track !== null) {
      const q = v.page(Listing.queue(), st.index, 1);
      const title: string = q.rows.length > 0 ? q.rows[0].title : '';
      playing = new QpItem(QpKind.Song, track, title, v.artRef(track));
    }
    const data: QpData = new QpData(playing, pins, history, newest, v.generation(),
      playing !== null && !st.playing);
    this.qpTiles = qpTiles(data);
    this.qpRefs = this.qpRefMap(data);
    this.qpPlayingRef = playing === null ? null : playing.art;
    const ink = this.qpInk;
    const scale = this.qpScale;
    if (ink !== null && scale !== null) {
      this.qpLayout = new QpLayout(scale, this.qpTiles, ink.hint.length);
      this.qpBoxes = qpBoxes(this.qpLayout);
      this.prewarmQpCovers(lib, this.qpLayout);
      // `qp.keep(qpLayout)` (HomeHost.kt:645): the tiles were rebuilt, so the
      // covers of the ones that left go with them.
      this.qpKeepArts(this.qpLayout);
      // HomeHost.kt:633-638: the tiles were rebuilt, so the list stops, and the
      // position the playing slot's arrival / departure moved the panel to is
      // asked for — the answer is held until the list itself lands on it.
      const next: QpLayout = this.qpLayout;
      this.qpTrack.layout = next;
      const touch = this.qpTouch;
      if (touch !== null) {
        touch.halt();
        const moved: number | null = this.qpScroll.build(next, this.qpPosOf(next));
        if (moved !== null) {
          this.qpScroll.ask(moved, next.pxOf(moved));
          this.qpTrack.scrollTo(next.pxOf(moved));
          hilog.info(DOMAIN, TAG, 'qp build: pos=%{public}s to=%{public}s px=%{public}d '
            + 'playing=%{public}s limit=%{public}s', this.qpPosOf(next).toFixed(2),
            moved.toFixed(2), next.pxOf(moved), String(next.playing), next.limit.toFixed(2));
        }
      }
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'qp data: gen=%{public}d pins=%{public}d history=%{public}d '
      + 'newest=%{public}d playing=%{public}s paused=%{public}s counts=%{public}s '
      + 'total=%{public}d hasPlaying=%{public}s',
      v.generation(), pins.length, history.length, newest.length,
      playing === null ? 'none' : `${playing.id}/${playing.title}`, String(data.paused),
      this.qpTiles.counts.join('/'), this.qpTiles.total, String(this.qpTiles.hasPlaying));
  }

  /** `item(r)` (QuickplaySource.kt:74): a row becomes a panel item; a service row has none. */
  private qpItems(rows: Row[]): QpItem[] {
    const out: QpItem[] = [];
    for (let i = 0; i < rows.length; i++) {
      const r: Row = rows[i];
      if (r.kind === Kind.Service) {
        continue;
      }
      out.push(new QpItem(qpKindOf(r.kind), r.id, r.title, r.art));
    }
    return out;
  }

  /**
   * `qpRefMap`: every section item's art ref, by `kind:id`.
   *
   * The painter asks for a cover by the tile's kind and id, because a `QpTile`
   * carries primitives only; the playing item is left out, it has its own slot
   * and its own side.
   */
  private qpRefMap(d: QpData): Map<string, ArtRef> {
    const out: Map<string, ArtRef> = new Map<string, ArtRef>();
    const lists: QpItem[][] = [d.pins, d.history, d.newest];
    for (let k = 0; k < lists.length; k++) {
      const items: QpItem[] = lists[k];
      for (let i = 0; i < items.length; i++) {
        const it: QpItem = items[i];
        if (it.art !== null) {
          out.set(`${it.kind}:${it.id}`, it.art);
        }
      }
    }
    return out;
  }

  /**
   * `artWalk` (HomeHost.kt:666-691): the cover of every drawn tile.
   *
   * The original asks once per `ArtKey.Cover(ref, side)` and remembers the
   * refusals in a `failed` set, so `tried` (Quickplay.kt:425) is "answered or
   * refused"; here the key is `kind:id:side` and a frame must not ask twice while
   * one is in flight, which is all `qpArtPending` adds.
   */
  /**
   * Pre-decode every quickplay tile cover off the frame path. The panel's
   * sections (history / new) are mostly below the fold at first; warming them
   * with the library's master-cover cache means scrolling a section in hits
   * `peekCover` synchronously instead of flashing grey placeholders.
   */
  private prewarmQpCovers(lib: LocalLibrary, l: QpLayout): void {
    if (!this.qpGate()) {
      return;
    }
    for (let i = 0; i < l.tiles.tiles.length; i++) {
      const t: QpTile = l.tiles.tiles[i];
      if (t.section === QP_PLAYING) {
        continue;
      }
      const ref: ArtRef | undefined = this.qpRefs.get(`${t.kind}:${t.id}`);
      if (ref === undefined) {
        continue;
      }
      const side: number = l.rect(i, 0).w;
      const key: string = `${t.kind}:${t.id}:${side}`;
      if (this.qpArts.has(key) || lib.peekCover(ref.track, side) !== null) {
        continue;
      }
      lib.cover(ref.track, side).then((img: ArtImage | null): void => {
        if (img !== null) {
          this.dirty = true;
        }
      }).catch((_e: Error): void => {
      });
    }
  }

  private syncQpArts(): void {
    const l: QpLayout | null = this.qpLayout;
    const lib = this.lib;
    if (l === null || lib === null) {
      return;
    }
    // `if (!quickplay) return@LaunchedEffect qp.keepArt(emptySet())` (HomeHost.kt:644).
    if (!this.qpGate()) {
      this.qpKeepDrawn(new Set<string>());
      return;
    }
    // `snapshotFlow` (HomeHost.kt:646-663): the tiles the panel draws. The rects
    // are taken at offset 0 and compared against a window that starts at the
    // list's own offset — which is in u while `b` / `h` / the rects are px, so in
    // practice only tiles whose bottom is above `off - b` are dropped.
    // `off` is in u while the tile rects and the window height are in pixels;
    // convert it before comparing, or the bottom rows are treated as off-screen
    // forever and their covers are never requested (the grey "new" tiles).
    const off: number = l.pxOf(this.qpOffOf(l));
    const b: number = px(f32(Tok.focus_border), l.s.stdPpu);
    const h: number = l.s.heightPx;
    const lo: number = off - b;
    const hi: number = off + h + b;
    const drawn: Set<string> = new Set<string>();
    let asked: number = 0;
    for (let i = 0; i < l.tiles.tiles.length; i++) {
      const t = l.tiles.tiles[i];
      if (t.section === QP_PLAYING) {
        continue;
      }
      const r: Edges = l.rect(i, 0);
      if (r.y1 + b < lo || r.y0 > hi) {
        continue;
      }
      const ref: ArtRef | undefined = this.qpRefs.get(`${t.kind}:${t.id}`);
      if (ref === undefined) {
        continue;
      }
      const key: string = `${t.kind}:${t.id}:${r.w}`;
      drawn.add(key);
      if (this.qpArts.has(key) || this.qpArtFailed.has(key) || this.qpArtPending.has(key)) {
        continue;
      }
      // 内存缓存同步命中：直接画出来，不再先灰一帧等 Promise。
      const hot: ArtImage | null = lib.peekCover(ref.track, r.w);
      if (hot !== null) {
        this.qpArts.set(key, hot);
        this.dirty = true;
        continue;
      }
      // One or two decodes a frame, not seven in the same one: a cold start asks
      // for the whole panel at once, and each answer used to land in the frame
      // after it (`qp art` was 100–400 ms apart). Staggered, the home stays lit
      // while the covers fill in, and the disk cache makes the next run free.
      if (asked >= QP_ART_ASKS_PER_FRAME) {
        continue;
      }
      asked = asked + 1;
      this.qpArtPending.add(key);
      const want: number = ref.track;
      // Asked, not answered: the completion order of `lib.cover` is the decoder's
      // timing, so a tile-order proof has to be logged here.
      hilog.info(DOMAIN, TAG, 'qp art ask: i=%{public}d section=%{public}d kind=%{public}d '
        + 'id=%{public}d track=%{public}d side=%{public}d', i, t.section, t.kind, t.id, want, r.w);
      lib.cover(want, r.w).then((img: ArtImage | null) => {
        this.qpArtPending.delete(key);
        if (img !== null) {
          this.qpArts.set(key, img);
        } else {
          // `putArt(ref, side, null)`: the refusal is remembered, which is what
          // makes the tile wear its caption box from the next frame on.
          this.qpArtFailed.add(key);
        }
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'qp art: kind=%{public}d id=%{public}d track=%{public}d '
          + 'side=%{public}d got=%{public}s', t.kind, t.id, want, r.w,
          img === null ? 'none' : `w${img.width}`);
      }).catch((e: Error) => {
        this.qpArtPending.delete(key);
        hilog.warn(DOMAIN, TAG, 'qp art failed: %{public}s', JSON.stringify(e));
      });
    }
    // `qp.keepArt(drawn …)` (HomeHost.kt:665).
    this.qpKeepDrawn(drawn);
  }

  /**
   * `keep(l)` (Quickplay.kt:440-445): the covers the panel's tiles still want.
   * The key is the original's `ArtKey.Cover(item.art, l.rect(i, 0L).w)`.
   */
  private qpKeepArts(l: QpLayout): void {
    const want: Set<string> = new Set<string>();
    for (let i = 0; i < l.tiles.tiles.length; i++) {
      const t = l.tiles.tiles[i];
      if (t.section === QP_PLAYING || !this.qpRefs.has(`${t.kind}:${t.id}`)) {
        continue;
      }
      want.add(`${t.kind}:${t.id}:${l.rect(i, 0).w}`);
    }
    const keys: string[] = [];
    this.qpArts.forEach((_v: ArtImage, k: string) => {
      keys.push(k);
    });
    const bad: string[] = [];
    this.qpArtFailed.forEach((k: string) => {
      bad.push(k);
    });
    let dropped: number = 0;
    for (let i = 0; i < keys.length; i++) {
      if (!want.has(keys[i])) {
        this.qpArts.delete(keys[i]);
        dropped++;
        hilog.info(DOMAIN, TAG, 'qp art drop: key=%{public}s where=keep', keys[i]);
      }
    }
    for (let i = 0; i < bad.length; i++) {
      if (!want.has(bad[i])) {
        this.qpArtFailed.delete(bad[i]);
        dropped++;
        hilog.info(DOMAIN, TAG, 'qp art drop: key=%{public}s where=keep-failed', bad[i]);
      }
    }
    hilog.info(DOMAIN, TAG, 'qp art keep: art=%{public}d failed=%{public}d want=%{public}d '
      + 'dropped=%{public}d', this.qpArts.size, this.qpArtFailed.size, want.size, dropped);
  }

  /**
   * `keepArt(drawn)` (Quickplay.kt:447-460): only the covers of the tiles the
   * panel draws stay. The original also refreshes each entry from its LRU cache
   * (and drops the ones the cache let go); this port has no such layer — `qpArts`
   * is the cache — so the refresh half has nothing to do.
   */
  private qpKeepDrawn(drawn: Set<string>): void {
    const keys: string[] = [];
    this.qpArts.forEach((_v: ArtImage, k: string) => {
      keys.push(k);
    });
    let dropped: number = 0;
    for (let i = 0; i < keys.length; i++) {
      if (!drawn.has(keys[i])) {
        this.qpArts.delete(keys[i]);
        dropped++;
        hilog.info(DOMAIN, TAG, 'qp art drop: key=%{public}s where=drawn', keys[i]);
      }
    }
    if (dropped > 0) {
      hilog.info(DOMAIN, TAG, 'qp art keep: art=%{public}d failed=%{public}d drawn=%{public}d '
        + 'dropped=%{public}d', this.qpArts.size, this.qpArtFailed.size, drawn.size, dropped);
    }
  }

  /**
   * The two surfaces use different sides — now playing's art slot is wider than
   * quickplay's playing tile — and each keeps its own image.
   */
  private ensureCover(track: number | null, side: number, qp: boolean): void {
    if (track === null || side <= 0 || this.lib === null) {
      return;
    }
    const known: boolean = qp
      ? track === this.qpArtTrack && side === this.qpArtSide
      : track === this.npArtTrack && side === this.npArtSide;
    if (known) {
      return;
    }
    if (!qp) {
      // NowPlayingFeed.kt:187-194: `np.warm?.takeIf { it.track == track && it.ref == ref &&
      // it.side == g.artSide }` — the page takes the cover a pressed tile decoded
      // ahead of it and the slot empties. This path keys on the track alone: the
      // device build's `ensureCover` never carried an `ArtRef` (only the
      // differential test's `npArtEffect` does).
      const warm: NpWarm | null = this.npWarm;
      if (warm !== null && warm.track === track && warm.side === side) {
        this.npWarm = null;
        this.npArtTrack = track;
        this.npArtSide = side;
        this.npArtImg = warm.image;
        this.rememberNpArt(track, warm.image);
        this.transport?.setArtwork(track, warm.image.pixelMap());
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'cover: warm track=%{public}d side=%{public}d got=w%{public}d',
          track, side, warm.image.width);
        return;
      }
    }
    if (qp) {
      this.qpArtTrack = track;
      this.qpArtSide = side;
      this.qpArtImg = null;
      this.qpArtLost = false;
    } else {
      this.npArtTrack = track;
      this.npArtSide = side;
      this.npArtImg = null;
    }
    const hot: ArtImage | null = this.lib.peekCover(track, side);
    if (hot !== null) {
      if (qp) {
        this.qpArtImg = hot;
        this.qpArtLost = false;
      } else {
        this.npArtImg = hot;
        this.rememberNpArt(track, hot);
        this.transport?.setArtwork(track, hot.pixelMap());
      }
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'cover: hot qp=%{public}s track=%{public}d side=%{public}d got=w%{public}d',
        qp ? 'true' : 'false', track, side, hot.width);
      return;
    }
    const want: number = track;
    this.lib.cover(track, side).then((img: ArtImage | null) => {
      const fresh: boolean = qp
        ? want === this.qpArtTrack && side === this.qpArtSide
        : want === this.npArtTrack && side === this.npArtSide;
      if (!fresh) {
        return;
      }
      if (qp) {
        this.qpArtImg = img;
        this.qpArtLost = img === null;
      } else {
        this.npArtImg = img;
        if (img !== null) {
          this.rememberNpArt(want, img);
        }
        this.transport?.setArtwork(want, img === null ? null : img.pixelMap());
      }
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'cover: qp=%{public}s track=%{public}d side=%{public}d got=%{public}s',
        qp ? 'true' : 'false', want, side, img === null ? 'none' : `w${img.width}`);
    }).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'cover failed: %{public}s', JSON.stringify(e));
    });
  }

  /** 把一张 NP 封面放进小缓存（最多 8 张），供左右滑动时邻页直接绘制。 */
  private rememberNpArt(track: number, img: ArtImage): void {
    if (track < 0 || img === null) {
      return;
    }
    this.npArtCache.delete(track);
    this.npArtCache.set(track, img);
    if (this.npArtCache.size > 8) {
      const keys: number[] = [];
      this.npArtCache.forEach((_v: ArtImage, k: number): void => {
        keys.push(k);
      });
      for (let i = 0; i < keys.length - 8; i++) {
        this.npArtCache.delete(keys[i]);
      }
    }
  }

  private npArtFor(track: number | null): ArtImage | null {
    if (track === null) {
      return null;
    }
    if (track === this.npArtTrack && this.npArtImg !== null) {
      return this.npArtImg;
    }
    const hit = this.npArtCache.get(track);
    return hit === undefined ? null : hit;
  }

  /** 预解码当前曲目的上/下一首封面：Now Playing 左右滑切歌时邻页不再是灰块。 */
  private warmNpNeighbors(side: number): void {
    const lib = this.lib;
    if (lib === null || side <= 0) {
      return;
    }
    const m = this.npModel;
    const ids: (number | null)[] = [m.slide.next, m.slide.prev, m.nextId, m.prevId, m.shown.nextId];
    for (let i = 0; i < ids.length; i++) {
      const id = ids[i];
      if (id === null || id === this.npArtTrack || this.npArtCache.has(id) || this.npArtLoading.has(id)) {
        continue;
      }
      const hot = lib.peekCover(id, side);
      if (hot !== null) {
        this.rememberNpArt(id, hot);
        continue;
      }
      this.npArtLoading.add(id);
      const want = id;
      lib.cover(want, side).then((img: ArtImage | null): void => {
        this.npArtLoading.delete(want);
        if (img !== null) {
          this.rememberNpArt(want, img);
          if (this.npArtSide === side) {
            this.dirty = true;
          }
        }
      }).catch((_e: Error): void => {
        this.npArtLoading.delete(want);
      });
    }
  }

  // ------------------------------------------------------------------ geometry

  /**
   * `rebuild`: resolve the geometry and everything that depends on it. Called
   * on appear and on every window / avoid-area change; the stack is built once
   * and kept, so a rotation does not lose the navigation state.
   */
  private rebuild(): void {
    const w = this.win !== null ? windowOf(this.win) : windowOfAppStorage();
    this.geo = w;
    try {
      this.density = display.getDefaultDisplaySync().densityPixels;
    } catch (e) {
      this.density = 1;
    }
    const home = geoScale(w, Surface.Home);
    const page = geoScale(w, Surface.Page);
    const np = geoScale(w, Surface.NowPlaying);
    // Scale.kt: `scale(w, nav, surface)` — Surface.Saver takes no nav bar
    // reservation (`navOn` false, `statusBar` false): full-height board.
    const saver = geoScale(w, Surface.Saver);
    // M7-ai probe: the geometry every draw reads. A persistent 2D shift has to
    // show up here (or not at all, which is itself the answer).
    hilog.info(DOMAIN, TAG, 'rebuild geo: win=%{public}dx%{public}d status=%{public}d/%{public}d '
      + 'bars=%{public}d/%{public}d page.left=%{public}d page.ppu=%{public}s', w.widthPx, w.heightPx,
      w.statusBars.top, w.statusBars.bottom, w.navigationBars.top, w.navigationBars.bottom,
      Math.round(page.left), String(page.ppu));
    this.homeScale = home;
    this.pageScale = page;
    this.npScale = np;
    this.saverScale = saver;
    // `VolumeHud(env.np.board, env.np.w, env.np.h)` (MusicHost.kt:500): the HUD
    // belongs to the np surface, so a new geometry re-seats its board and box.
    this.volHud.board = np.board;
    this.volHud.w = np.w;
    this.volHud.h = np.h;
    this.volParts = null;
    // The hub's chrome: `MusicPage.Hub.headerWord` is "music", and its pivots
    // are the music set's own (albums artists playlists songs genres folders).
    this.hubChrome = chromeOf(page, 'music', this.hubState.set.pivots());
    // The search page's chrome — `MusicPage.Search.headerWord` is "search" and its
    // pivots are `SEARCH_PIVOTS` (MusicPages.kt:620).
    this.searchChrome = chromeOf(page, 'search', pivotsOf(MusicPage.search('')));
    // `MusicPage.Playlists.headerWord` is "playlists"; the page has no pivots.
    this.playlistsChrome = chromeOf(page, 'playlists', []);
    // `MusicPage.Queue.headerWord` is "queue"; the page has no pivots either.
    this.queueChrome = chromeOf(page, 'queue', []);
    this.picturesChrome = chromeOf(page, 'pictures', []);
    this.galleryCtrl.titleRect = (): number[] => {
      const c = this.picturesChrome;
      if (c === null) {
        return [];
      }
      const b = c.headerBox();
      return [b.x0, b.y0, b.x1, b.y1];
    };
    this.galleryCtrl.onTitlePress = (down: boolean): void => {
      const c = this.picturesChrome;
      if (c === null) {
        return;
      }
      if (down) {
        c.press(Chrome.HEADER);
      } else {
        c.lift();
        c.settle();
        c.tick(Date.now(), false);
      }
      this.dirty = true;
    };
    // `albumChrome` (AlbumPaint.kt:64-70): "albums" in the album header role.
    this.albumChrome = albumChrome(page);
    // `artistChrome` (ArtistPaint.kt:110-116): "artists" in the artist header role.
    this.artistChrome = artistChrome(page);
    // `rememberSettingsChrome` (SettingsLayer.kt:29-33) over `settingsChrome`
    // (SettingsPaint.kt:106-121): the title in the settings header pen and alpha,
    // over `pivotNames(m.groups)` — the pivots the catalog gives rows to.
    this.rebuildSettingsChrome(page, pivotNames(settingRows(this.settingsInfo())));
    this.applyHubSpecs();

    const keys: HomeEntry[] = [];
    for (let i = 0; i < HOME_KEYS.length; i++) {
      keys.push(new HomeRow(HOME_KEYS[i][0], HOME_KEYS[i][1]));
    }
    this.homeKeys = keys;
    this.homeInk = measureHomeInk(home, keys);
    this.homeGeo = new HomeGeo(home, keys.length);
    // M15: measure the panel on the same geometry as the menu.
    this.qpInk = measureQpInk(home, '');
    this.qpScale = home;
    this.qpLayout = new QpLayout(home, this.qpTiles, this.qpInk.hint.length);
    this.qpBoxes = qpBoxes(this.qpLayout);
    this.qpBrush.setAntiAlias(true);
    this.qpCut.setColorFilter(drawing.ColorFilter.createBlendModeColorFilter(Tok.color_bg,
      drawing.BlendMode.SRC_IN));
    this.qpBg.setColor(Tok.color_bg);
    // `rememberListTouch(Kind.Quickplay, scale, qp::forget)` (HomeHost.kt:603): the
    // panel's own list, over the whole window while the panel is in front.
    this.qpTrack.layout = this.qpLayout;
    if (this.qpTouch === null) {
      const touch = new ListTouch(ScrollKind.Quickplay, home.ppu, home.stdPpu, home.ppu,
        this.qpTrack);
      touch.onScroll = (at: number): void => {
        this.dirty = true;
      };
      this.qpTouch = touch;
    }
    // `onRescale` (Arbiter.kt:244-249) then `qp::forget`: a new ppu rescales the
    // list's px offset, and the rested answer is dropped so the panel reads the
    // new offset instead of the one it was holding.
    if (this.qpTrackPpu > 0 && this.qpTrackPpu !== home.ppu) {
      this.qpTrack.offset = Math.round(this.qpTrack.offset / this.qpTrackPpu * home.ppu);
      this.qpScroll.forget();
    }
    this.qpTrackPpu = home.ppu;
    if (this.homeMenu === null) {
      this.homeMenu = new HomeMenu(keys.length);
    }
    // `HomePanel`: the panel members `LauncherHomePaint` forwards while a turn
    // is running (HomeHostPaint.kt:53 / :69 / :77).
    const homePanel: ShellHomePanel = new ShellHomePanel(
      (): number => {
        const l: QpLayout | null = this.qpLayout;
        return l === null ? 0 : l.panelPx;
      },
      // `qpPanel(l, …, t = 0f, aq = alpha, active = false, …)` (Quickplay.kt:638):
      // the peeked panel, drawn under the page that is coming or going.
      (canvas: drawing.Canvas, alpha: number, now: number): void => {
        const l: QpLayout | null = this.qpLayout;
        const qpInk: QpInk | null = this.qpInk;
        if (l !== null && qpInk !== null) {
          this.drawQpPanel(canvas, l, qpInk, now, 0.0, alpha, false);
        }
      },
      // `qpFront(...)` (Quickplay.kt:692): the panel in front — no transform,
      // no layer; `active` is the pan's own flag, as in the shell's rest draw.
      (canvas: drawing.Canvas, now: number): void => {
        const l: QpLayout | null = this.qpLayout;
        const qpInk: QpInk | null = this.qpInk;
        if (l !== null && qpInk !== null) {
          this.drawQpPanel(canvas, l, qpInk, now, 1.0, 1.0, this.qpPan.active);
        }
      },
      // `keyTile()` (HomeHostPaint.kt:63-67): `if (!qp.keyFocus) return null`;
      // the tile is the focused one at the offset the panel draws at, or null
      // when the focus is out of range; the reach is `focus_border`.
      (): KeyTile | null => {
        const l: QpLayout | null = this.qpLayout;
        if (l === null || !this.qpPress.keyFocus) {
          return null;
        }
        const focus: number = this.qpPress.focus;
        const tile: Edges | null = focus >= 0 && focus < l.tiles.tiles.length
          ? l.rect(focus, this.qpOffOf(l)) : null;
        return new KeyTile(px(Tok.focus_border, l.s.stdPpu), tile);
      });
    this.homePaint = new LauncherHomePaint(this.homeGeo, this.homeInk, this.homeMenu,
      (): boolean => false, homePanel);

    this.npGeo = new NpLayout(np);
    const half = npFlat(this.npGeo);
    this.npHalves = [half];
    this.npInks = [new NpHalfInk(half, new NpInks(new NpMeasure(this.npGeo), this.npModel))];
    this.npPaint = new NpPagePaint(this.npGeo, this.npModel, this.npInks,
      (): ArtImage | null => this.npArtImg,
      this.accent, (): boolean => this.stack === null ? false : this.stack.hideFocus,
      (): null => null, false,
      (track: number | null): ArtImage | null => this.npArtFor(track));

    // `np.lyricsView = app.lyricsView` (MusicHost.kt:3886, Launcher.kt:965) and
    // `remember(np) { np.lyrics.seed(app.lyricsMode) }` (MusicHost.kt:3922): this
    // build shows lyrics, seeded from the persisted mode once (`seed` is idempotent).
    this.npModel.lyricsView = true;
    this.npModel.lyrics.seed(this.lyricsMode);

    if (this.stack === null) {
      this.buildStack(page);
    }
    this.buildInput(page);
    this.dirty = true;
  }

  /**
   * 页面退到后台时存一次栈 —— `rememberSaveable` 的实例状态在 activity 停止时写盘的对应物。
   *
   * 端口的平台事实（2026-12-13 真机实测）：API 26 的 `@Entry` 页没有 `onSaveState(state)`
   * （SDK 只给 `NavDestination` 声明了它，页面结构体上声明同名方法不会被调用），能用的只有
   * UIAbility 的 `onSaveState(reason, wantParam)` —— 它只在 `appRecovery.saveAppState()` 时
   * 触发，`enableAppRecovery(…, SAVE_WHEN_BACKGROUND)` 也不会在退后台时自动触发；存下的
   * `wantParam` 只会随恢复重启（`ohos.ability.params.abilityRecoveryRestart=true`）回到
   * `onCreate` 的 `want.parameters`，普通冷启动带不回来。所以这里只在 `onPageHide` 主动存。
   */
  onPageHide(): void {
    // 相册等子页盖在上面时停掉帧泵，不在后台空转占 CPU。
    if (this.pump_ !== null) {
      this.pump_.on = false;
    }
    if (this.sync_ !== null) {
      this.sync_.stop();
    }
    this.pageWasHidden = true;
    this.saveStack();
  }

  onPageShow(): void {
    if (this.pageWasHidden) {
      this.pageWasHidden = false;
      if (this.sync_ !== null) {
        this.sync_.start();
      } else if (this.pump_ !== null && !this.pump_.on) {
        this.pump_.on = true;
        this.getUIContext().postFrameCallback(this.pump_);
      }
    }
    // 回前台时若相册还开着，立即和系统图库对账（删掉/新增的照片同步过来）。
    if (this.picturesOpen) {
      this.galleryCtrl.onResume();
    }
  }

  private pageWasHidden: boolean = false;

  /** `SideEffect { keep.save = { savedStack(stack, models) } }`（Launcher.kt:1057）加存盘。 */
  private saveStack(): void {
    const stack = this.stack;
    const models = this.models;
    const ctx = this.appCtx;
    if (stack === null || models === null || ctx === null) {
      return;
    }
    this.keep.save = (): SavedStack => savedStack(stack, models);
    const text = JSON.stringify(stackSaved(this.keep));
    AppStorage.setOrCreate<string>('stackCodec', text);
    let asked = false;
    try {
      asked = appRecovery.saveAppState(ctx);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'stack save failed: %{public}s', JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, 'stack saved: entries=%{public}d pages=%{public}d asked=%{public}s '
      + 'codec=%{public}s', stack.entries, stack.pages.length, String(asked), text);
  }

  /** `buildStack`: the nineteen-argument `PageStack`, once. */
  private buildStack(page: Scale): void {
    const models = new PageModels((entry: number, p: MusicPage): PageModel => {
      if (p.kind === MusicPage.PLAYLISTS) {
        return new PlaylistsModel(entry);
      }
      if (p.kind === MusicPage.LIST_VIEW && p.listing !== null) {
        return new ListViewModel(entry, p.listing);
      }
      if (p.kind === MusicPage.QUEUE) {
        return new QueueModel(entry);
      }
      if (p.kind === MusicPage.ALBUM) {
        return new AlbumModel(entry, p.id);
      }
      if (p.kind === MusicPage.ARTIST) {
        return new ArtistModel(entry, p.id);
      }
      if (p.kind === MusicPage.ALBUM_COL) {
        // `MusicPage.albumCol(letter)` carries the letter index in `id`.
        return new AlbumColModel(entry, p.id);
      }
      if (p.kind === MusicPage.SETTINGS) {
        // The settings page's own model, over the app-side row catalog
        // (`ui/settings/SettingsModel.kt`). `MusicHost.kt:616` sets the pivots from
        // what the settings store lists; the port builds them from the player facts
        // the catalog reads, and `syncSettings` re-sets them when those change.
        const sm = new SettingsModel(entry, p);
        const info: SettingsInfo = this.settingsInfo();
        sm.setPivots(settingRows(info));
        this.settingsSig = this.settingsInfoSig();
        const ps = this.pageScale;
        if (ps !== null) {
          this.rebuildSettingsChrome(ps, sm.names());
        }
        return sm;
      }
      if (p.kind === MusicPage.EQ) {
        // `enterEq(s)` (MusicHost.kt:757-768): the model takes the pane's pivots
        // right away, `wire(m)` hands the model the pane's `left` / `moving`, and
        // the pane is told the page opened. `EngineEq` is built the way
        // Launcher.kt:840-853 builds the two of them — the EQ page over
        // `EQ_HEADER` and `musicSource?.eq`, the correction page over
        // `CORRECTION_HEADER` and `musicSource?.correction`; this port has
        // neither source, so `eq()` answers null and `pivots()` answers none.
        const header = p.correction ? CORRECTION_HEADER : EQ_HEADER;
        const engine: LocalEq | null = p.correction ? this.correctionEngine : this.eqEngine;
        const em = new EqModel(entry, new EqId(header), p);
        const pane = new EqRowsPane(header, new EngineEq(p.correction,
          (): Eq | null => engine, engine === null ? this.eqView : engine.view(),
          (fn: () => void): void => {
            fn();
          }, (): void => {
            hilog.info(DOMAIN, TAG, 'eq pick file (no file picker in this port)');
          }, (name: string, text: string): void => {
            hilog.info(DOMAIN, TAG, 'eq save file: name=%{public}s len=%{public}d', name, text.length);
          }, (word: string, extra: string): void => {
            hilog.info(DOMAIN, TAG, 'eq toast: %{public}s %{public}s', word, extra);
          }, (line: string): void => {
            hilog.info(DOMAIN, TAG, 'eq log: %{public}s', line);
          }, (ask: TypedAsk): boolean => this.typed(ask) !== null));
        em.setPivots(pane.pivots());
        em.left = (from: string): void => {
          pane.left(from);
        };
        em.moving = (now: number): boolean => pane.moving(now);
        pane.opened();
        this.eqPane = pane;
        this.eqSig = '';
        this.eqLogged = false;
        const ps = this.pageScale;
        if (ps !== null) {
          this.rebuildEqChrome(ps, header, em.names());
        }
        return em;
      }
      if (p.kind === MusicPage.SEARCH) {
        // MusicPages.kt's `HubType` covers the search page too: a `HubModel` over
        // a `HubSet.Search`, on its own `HubState` so the hub's panes stay put.
        const st = new HubState(new SearchSet(p.query));
        const sm = new HubModel(entry, p, st);
        this.seedSearch(sm);
        return sm;
      }
      if (p.kind !== MusicPage.HUB) {
        return new PageModel(entry, p);
      }
      const hm = new HubModel(entry, p, this.hubState);
      this.seedHub(hm);
      return hm;
    });
    this.models = models;
    this.forms = MoveForms.board(page.board);
    this.stack = new PageStack<MusicEntry>(
      this.forms,
      (p: MusicEntry): PageKind => {
        const m = models.get(p.entry);
        return m === null ? PageKind.Plain : m.kindOf();
      },
      (p: MusicEntry, now: number): boolean => this.pageBack(p, now),
      (p: MusicEntry): boolean => !isNp(p),
      this.move,
      (p: MusicEntry): void => {
        const t0 = Date.now();
        const made = models.enter(p.entry, p.page);
        const t1 = Date.now();
        if (t1 - t0 > 8) {
          hilog.info(DOMAIN, TAG, 'enter page: kind=%{public}d entry=%{public}d model=%{public}d '
            + 'shapes=%{public}d', p.page.kind, p.entry, t1 - t0, wordShapes());
        }
        // ListViewType.enter (MusicPages.kt:439-441): the pushed row is the
        // page's head, and it stays the first one it got.
        if (made instanceof ListViewModel && made.head === null) {
          made.head = p.head;
        }
        // AlbumType.enter (MusicPages.kt:285-287): the pushed album row is the
        // page's head, and it stays the first one it got.
        if (made instanceof AlbumModel && made.head === null) {
          made.head = p.head;
        }
        this.dirty = true;
      },
      (p: MusicEntry): void => {
        // `PageChrome`'s `DisposableEffect(c) { onDispose { loop[0]?.cancel(); c.clear() } }`
        // (Chrome.kt:309-311): the chrome drops its press when its page leaves the
        // stack, so a title left lit by `leavesLit` does not outlive the page.
        if (this.settingsModelOf(p) !== null && this.settingsChrome !== null) {
          this.settingsChrome.clear();
        }
        if (this.eqModelOf(p) !== null && this.eqChrome !== null) {
          this.eqChrome.clear();
        }
        models.drop(p.entry);
      },
      (t: Turn<MusicEntry>): void => {
        // `toastAtTurn(t, toast)` — MusicHost.kt:331-333, called from `started`
        // (MusicHost.kt:849): any turn but T8 drops the toast at once.
        const before = this.toast.visible(Date.now());
        if (t.kind !== MoveKind.T8) {
          this.toast.hide();
        }
        hilog.info(DOMAIN, TAG, 'toast at turn: kind=%{public}d before=%{public}s after=%{public}s',
          t.kind, String(before), String(this.toast.visible(Date.now())));
        // `if (listOfNotNull(t.from, t.to).any(::isNp)) npPrimed = np.shown.track`
        // (MusicHost.kt:851).
        if ((t.from !== null && isNp(t.from)) || (t.to !== null && isNp(t.to))) {
          this.npPrimed = this.npModel.shown.track;
        }
        this.dirty = true;
      },
      (t: Turn<MusicEntry>): void => {
        this.cancelHomePress();
        this.dirty = true;
      },
      (p: MusicEntry, now: number): void => {
        this.dirty = true;
      },
      (o: Overlay, now: number): void => {
        // `closing(o)` (MusicHost.kt:1192-1199): an instant row's sheet was cut,
        // so the list it lifted drops at once; any other overlay drops it over
        // its own duration, capped at `motion_scroll`.
        const picked = o === this.instantPick;
        if (picked) {
          this.instantPick = null;
        }
        if (o === this.rangeOver) {
          const left: boolean = this.rangeLeft();
          hilog.info(DOMAIN, TAG, 'range closing: left=%{public}s', String(left));
        }
        this.dirty = true;
        if (o !== this.liftOver) {
          return;
        }
        const m = this.liftModel;
        if (m !== null) {
          const ms = picked ? 0 : Math.min(o.dur(), Tok.motion_scroll);
          m.drop(ms);
          m.poke();
          hilog.info(DOMAIN, TAG, 'lift closing: picked=%{public}s dur=%{public}d ms=%{public}d '
            + 'reach=%{public}d aim=%{public}d kind=%{public}s', String(picked), o.dur(), ms,
            m.pane.reach, m.aim, String(m.aimKind));
        }
      },
      // `dropped(s, at)` — MusicHost.kt:866-870: a page dropped with a held letter
      // scrolls the hub to that section (`dropOverlay(show)` calls this when a jump
      // overlay lands, PageStack.kt:597-600). A held letter *column* is not fired
      // here: it is parked in `colFireAt` and released one frame later, by the
      // pump (`LaunchedEffect(colFireAt)`, MusicHost.kt:2306-2313).
      (p: MusicEntry, now: number): void => {
        this.dirty = true;
        const hm = this.hubModelOf(p);
        if (hm === null) {
          hilog.info(DOMAIN, TAG, 'dropped: no hub model');
        } else {
          const pn = hm.pane();
          const mp = pn.map;
          hilog.info(DOMAIN, TAG, 'dropped: pivot=%{public}d jumpPick=%{public}d colPick=%{public}d '
            + 'ppu=%{public}s max=%{public}d q=%{public}d rowOf=%{public}d',
            hm.pivot, hm.jumpPick, hm.colPick, pn.ppu.toFixed(3), pn.track.max, pn.track.q,
            mp === null ? -9 : mp.rowOf(hm.jumpPick));
        }
        hubPickAtDrop(hm, now);
        if (hm !== null && hm.colPick >= 0) {
          this.colFireAt = p;
          hilog.info(DOMAIN, TAG, 'col fire hold: entry=%{public}d colPick=%{public}d',
            p.entry, hm.colPick);
        }
      },
      (t: Turn<MusicEntry>): void => {
      },
      (p: MusicEntry): boolean => this.ready(p),
      (p: MusicEntry): boolean => isNp(p),
      this.gate,
      (p: MusicEntry): number => p.page.kind === MusicPage.ALBUM ? p.page.id : -1,
      (p: MusicEntry): boolean => true,
      (t: Turn<MusicEntry>): MoveEnds => this.ends(t));
    // `restoreStack(it, keep.restored, models) { … }`（Launcher.kt:1051）与
    // `if (holder.music.searchQuery.isEmpty()) restoredSearch(it, models)?.let { q -> holder.music.searchQuery = q }`
    // （Launcher.kt:1052）：栈建好就把存下的栈接回去，查询词空时才用存下的那个。
    const st = this.stack;
    const md = this.models;
    if (st !== null && md !== null) {
      const savedText = AppStorage.get<string>('savedStack');
      if (savedText !== undefined && savedText.length > 0) {
        let parsed: Object | null = null;
        try {
          parsed = JSON.parse(savedText) as Object | null;
        } catch (e) {
          parsed = null;
        }
        if (parsed !== null && Array.isArray(parsed)) {
          const back = stackFrom(parsed as Object[]);
          if (back !== null) {
            this.keep = back;
          }
        }
      }
      restoreStack(st, this.keep.restored, md);
      if (this.searchQuery.length === 0) {
        const q = restoredSearch(st, md);
        if (q !== null) {
          this.searchQuery = q;
        }
      }
      hilog.info(DOMAIN, TAG, 'stack restored: pages=%{public}d entries=%{public}d '
        + 'topNp=%{public}s models=%{public}d search=%{public}s', st.pages.length, st.entries,
        String(st.top !== null && isNp(st.top)), md.entries().size, this.searchQuery);
    }
  }

  /**
   * `seedHub`: a small fake hub map, so the hub page has rows to lay out. The
   * real pane comes from the library in M2; the shape here is the one the
   * gallery probe uses.
   */
  private seedHub(hm: HubModel): void {
    // The library view is live by the time the stack is built: `setLibraryView`
    // runs in `aboutToAppear` before the first `rebuild()` → `buildStack()`, so
    // every pane can be re-read from the real library here. The old body
    // overwrote the ALBUMS pane with fake sections `[0, 0, 1]` and an empty
    // `whole`, which made the grid branch draw nothing (every `pn.row(cell)`
    // answered null against an empty `whole`).
    //
    // The column count comes from `HubGrid`, which is what decides it in the
    // original: three tiles fit this window, not the two the port hard-coded.
    const chrome = this.hubChrome;
    const cols = chrome === null ? 2 : new HubGrid(chrome.scale).cols;
    hm.cols = cols;
    // `m.lists = touches` (HubLayer.kt:327): the arbiter's lists, one per pane.
    // The array is the shell's and is refilled in place on every geometry
    // change, so a model keeps reading the current lists.
    hm.setLists(this.hubLists);
    const panes = this.hubState.panes;
    for (let i = 0; i < panes.length; i++) {
      panes[i].rebuild(cols);
    }
    this.seedSongs();
    this.applyHubSpecs();
  }

  /**
   * `m.songs = v.page(Listing.Songs, 0, 0).total` (HubLayer.kt:433): the pane-load
   * effect's song count, which is what `hubLine` reads before it answers "no
   * albums" / "no genres" (`songs < 0` answers nothing).
   */
  private seedSongs(): void {
    const v = libraryView();
    this.hubState.songs = v === null ? -1 : v.page(Listing.songs(), 0, 0).total;
  }

  /**
   * `seedSearch`: the search page's own panes and lists.
   *
   * `HubState(new SearchSet(query))` already hands every pane its
   * `Listing.search(query, kind)`, so this only has to give the model its column
   * count, its own list array and the row specs its geometry asks for.
   */
  private seedSearch(hm: HubModel): void {
    const chrome = this.searchChrome;
    const cols = chrome === null ? 2 : new HubGrid(chrome.scale).cols;
    hm.cols = cols;
    hm.setLists(this.searchLists);
    const panes = hm.panes();
    for (let i = 0; i < panes.length; i++) {
      panes[i].rebuild(cols);
    }
    this.applySearchSpecs(hm);
  }

  /** `applyHubSpecs` for the search page's own model and lists. */
  private applySearchSpecs(hm: HubModel): void {
    const chrome = this.searchChrome;
    if (chrome === null) {
      return;
    }
    const s = chrome.scale;
    const top = px(s.board.page_contentTop, s.ppu);
    const bottom = px(s.stdContentBottom, s.stdPpu);
    // `searchView(geo, height, imeBottom)` (SearchField.kt:48): the list's viewport
    // stops above the keyboard — `max(0, min(geo.bottom, height - imeBottom) - geo.top)`.
    const view = Math.max(0, Math.min(bottom, s.heightPx - this.imeBottom) - top);
    const above = Layout.above(s);
    const set = hm.set();
    hilog.info(DOMAIN, TAG, 'search specs: top=%{public}d bottom=%{public}d ime=%{public}d view=%{public}d',
      top, bottom, this.imeBottom, view);
    const panes = hm.panes();
    const lists = this.searchLists;
    lists.length = 0;
    for (let i = 0; i < panes.length; i++) {
      const pn = panes[i];
      const pitch = hubPitch(set.role(i), s);
      const count = pn.map === null ? 0 : pn.map.count;
      pn.ppu = s.ppu;
      pn.applySpec(new RowSpec(pitch, view, above), count);
      const touch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu, new PaneTrack(pn));
      touch.onScroll = (at: number): void => {
        pn.afterScroll(at);
        this.dirty = true;
      };
      lists.push(touch);
    }
  }

  /** The lists a hub model routes a finger to: the hub's, or the search page's. */
  private listsOf(hm: HubModel): ListTouch[] {
    return hm.set() instanceof SearchSet ? this.searchLists : this.hubLists;
  }

  /** `types.chrome(m)`: a search page draws the search chrome, a hub the hub's. */
  private chromeOfHub(m: HubModel): Chrome | null {
    const c = m.set() instanceof SearchSet ? this.searchChrome : this.hubChrome;
    if (c !== null && m.pivot >= 0 && m.pivot < c.count && c.active !== m.pivot) {
      // A rebuilt chrome starts on pivot 0, and `Chrome.active` is what positions
      // the whole strip (`rest(std)` subtracts `pos(active, std)`), so a page that
      // is on another pivot is put back on it — `select` is the no-animation form,
      // and a switch sets both sides at once, so an animation in flight is untouched.
      c.select(m.pivot);
    }
    return c;
  }

  /**
   * `HubGeo.spec(role)` (HubPaint.kt:69) on every pane's track: the hub's rows
   * scroll in px, with `view` = the content height and `above` = the focus band
   * above the clip. The original's host hands this spec to `rememberRowTouch`,
   * which owns the track; the port's panes own theirs, so the host applies it.
   *
   * The songs pivot keeps the port's rounded px pitch (`hubPitch`) instead of
   * `RowSpec.of(Tok.rowSong, s, h, above)`'s fixed-point one: `rowYOf` reads
   * `track.topOf`, so rows and hit band stay on the same geometry either way, and
   * the fixed-point form needs `fx` on this side.
   */
  private applyHubSpecs(): void {
    const chrome = this.hubChrome;
    if (chrome === null) {
      return;
    }
    const s = chrome.scale;
    const top = px(s.board.page_contentTop, s.ppu);
    const bottom = px(s.stdContentBottom, s.stdPpu);
    const view = bottom - top;
    const above = Layout.above(s);
    const panes = this.hubState.panes;
    // `paneTouch` (HubLayer.kt:253-266) rebuilds the list whenever the geometry
    // does, and `m.lists = touches` hands the same array to the model, so the
    // array identity has to survive a rebuild.
    const lists = this.hubLists;
    lists.length = 0;
    for (let i = 0; i < panes.length; i++) {
      const pn = panes[i];
      const pitch = hubPitch(this.hubState.set.role(i), s);
      const count = pn.map === null ? 0 : pn.map.count;
      // HubLayer.kt:260-261: the pane records the density its track was laid out
      // at. `applySpec` subsumes the original's `rescale` + `resize`, but the
      // recorded `ppu` is what `hubJumpScroll` reads (`m.pane.ppu`).
      pn.ppu = s.ppu;
      pn.applySpec(new RowSpec(pitch, view, above), count);
      // `ListTouch(Kind.List, state, s, …)` takes `scale.touchPpu`; this port's
      // `Scale` has no separate touch density, so it is `ppu` — the same
      // substitution `buildInput` makes for the arbiter's slop.
      const touch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu, new PaneTrack(pn));
      // HubLayer.kt:332-335: a list that moved keeps its pane's focus in the band
      // that is on screen, and asks for a frame.
      touch.onScroll = (at: number): void => {
        pn.afterScroll(at);
        this.dirty = true;
      };
      lists.push(touch);
      if (!this.trackLogged && count > 0) {
        this.trackLogged = true;
        hilog.info(DOMAIN, TAG, 'hub track: pivot=%{public}d pitch=%{public}d view=%{public}d '
          + 'above=%{public}d count=%{public}d max=%{public}d q=%{public}d',
          i, pn.track.pitch, pn.track.view, pn.track.above, pn.track.count, pn.track.max, pn.track.q);
      }
    }
  }

  /**
   * `buildInput`: the arbiter and the tap target, rebuilt with the geometry.
   *
   * A rebuild that leaves the page geometry where it was keeps the input: the
   * arbiter owns the press that is still down, and the keyboard's avoid area
   * fires `rebuild()` in the middle of one (a press that blurs the field starts
   * the keyboard hiding). Only a geometry that really moved builds it again.
   */
  private buildInput(page: Scale): void {
    const geo = `${page.left}|${page.widthPx}x${page.heightPx}@${page.ppu}`;
    if (this.arbiter !== null && geo === this.inputGeo) {
      return;
    }
    this.inputGeo = geo;
    const swipes = new Swipes();
    // `edges = page.edgeBack && look.gestures` (Launcher.kt:1223).
    swipes.edges = Look.of(this.lookStore.read()).gestures;
    swipes.bottom = false;
    // `turn = pivotTop != null || npOn` (Launcher.kt:1334) is per page, and the
    // arbiter arms the gesture inside `down`, so `deliver` re-arms it per press.
    swipes.turn = false;
    swipes.acts = (s: number): boolean => {
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      if (top === null) {
        // `HomeState.acts(s)` (HomeHost.kt:450): the home's own swipes. The
        // drawer half of Launcher.kt:1322 (`!front && s == Swipe.Left`) needs
        // `openDrawer`, which is not ported.
        return this.qpPan.front
          ? (this.peekDown && s === Swipe.Left)
          : (this.qpGate() && s === Swipe.Right);
      }
      // Launcher.kt:1335-1339: on a pivot page only a sideways swipe acts, and
      // only when there is a pivot that way. The `edge != None` branch needs
      // `edges`, which this port keeps false; `npUp` belongs to now playing,
      // which has its own `NpTouch`.
      if (s !== Swipe.Left && s !== Swipe.Right) {
        return false;
      }
      const pm = this.pivotModelOf(top);
      return pm !== null && pm.canSwitch(pivotBy(s));
    };
    swipes.onSwipe = (s: number, _edge: number): void => {
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      if (top === null) {
        // Launcher.kt:1323: the home's only swipe opens the drawer, which is not
        // ported. The panel is carried by `homePan`, not by a swipe.
        return;
      }
      // Launcher.kt:1345-1348: an edge swipe pops the page.
      if ((_edge === GestureEdge.Left && s === Swipe.Right)
        || (_edge === GestureEdge.Right && s === Swipe.Left)) {
        this.backFromPage();
        return;
      }
      // Launcher.kt:1345-1353: an edge swipe pops (unreachable while `edges` is
      // false); otherwise a sideways swipe at rest switches the pivot.
      const pm = this.pivotModelOf(top);
      if (stack === null || pm === null || stack.phase !== Phase.Rest) {
        return;
      }
      const d = pivotBy(s);
      if (d === 0 || !pm.canSwitch(d)) {
        return;
      }
      this.pivotSwitch(pm, this.pivotChromeOf(pm), pm.pivot + d, Date.now());
    };
    // `pivotPan` (PivotPage.kt:74-96): a horizontal drag slides the page sideways,
    // and the lift either switches pivot or springs back. `ok()` is the original's
    // predicate (`Launcher.kt:1343`): at rest, no overlay, not from a screen edge.
    swipes.pan = new HostPan((): Pan | null => {
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      if (top === null) {
        return this.homePan();
      }
      // `pan = if (npOn) musicHost.npPan` (Launcher.kt:1340-1341): the
      // now-playing page's own drag comes ahead of the pivot branch, which has
      // no pivot to slide for it.
      if (isNp(top)) {
        return this.npPan();
      }
      const pm = this.pivotModelOf(top);
      if (pm === null) {
        return null;
      }
      const chrome = this.pivotChromeOf(pm);
      if (chrome === null) {
        return null;
      }
      return pivotPan(pm, chrome, (): number => page.ppu, (): number => Date.now(), (): boolean => {
        const s = this.stack;
        const a = this.arbiter;
        return s !== null && s.phase === Phase.Rest && s.overlay === null
          && (a === null || a.gesture.edge === GestureEdge.None);
      });
    });
    const tap = new Tap();
    tap.onPress = (): void => {
      const stack = this.stack;
      if (stack !== null) {
        // `watchHeld` (Held.kt:44-52) runs after the row's own tap in the original,
        // so a press is dispatched before `touchDown()` queues its ask. This port's
        // gate calls `touchDown()` first, and that ask alone makes `stack.moving`
        // true; `pressStill` remembers whether the stack was still before it.
        this.pressStill = !stack.moving;
        stack.touchDown();
      }
      // `ringTap` / `rowTap`'s `onPress = { started = false }` (ArtistLayer.kt:231,
      // :275): the artist page arms once per press.
      this.artistStarted = false;
      // `NpTouch.press()` (NowPlayingLayer.kt) arms the next `at` as the gesture's
      // start, so it runs once per press, not once per move.
      this.npStarted = false;
      this.npPanTook = false;
      // `pivotWatch` (PivotPage.kt:98-103): the first down on a pivot page lands a
      // switch that is still moving. It has to be the press and not the pump —
      // asked every frame, `pivotLand` would land the switch the moment it starts.
      const top = stack === null ? null : stack.top;
      const pm = top === null ? null : this.pivotModelOf(top);
      if (pm !== null) {
        this.pivotLand(pm, this.pivotChromeOf(pm), Date.now());
      }
    };
    tap.onAt = (x: number, y: number): void => {
      this.at(x, y, Date.now());
    };
    tap.onTap = (): void => {
      // The press is over: focus snaps back to where it was (Hub.kt:617).
      this.hubUnpress(Date.now());
      this.tapNow(Date.now());
    };
    tap.onCancel = (): void => {
      // The now-playing layer's own cancel: a gesture the arbiter abandons must
      // not leave the model pressed. A running seek stays armed instead — the
      // arbiter drops the tap as soon as the finger leaves the tap radius
      // (Arbiter.kt:598), and the lift commits that seek (see `npLift`).
      const nst = this.stack;
      const nt = this.npTouch;
      if (nt !== null && nst !== null && nst.top !== null && isNp(nst.top) && !this.npModel.seeking) {
        nt.cancel(Date.now());
        this.npStarted = false;
      }
      this.cancelHomePress();
      this.cancelRowPress(Date.now());
      this.cancelArtistPress(Date.now());
      this.clearArtistPivot();
      this.clearSettingsPivot();
      this.cancelSettingsRow();
      this.clearEqPivot();
      this.cancelEqRow();
      this.clearHeaderPress();
      if (this.stack !== null && this.stack.overlay === this.jump) {
        this.cancelJumpPress(Date.now());
      }
      // A sheet row's `onCancel` (MenuLayer.kt:158) only lifts the press.
      if (this.stack !== null && this.stack.overlay === this.sheet) {
        this.menu.press(-1, Date.now());
        this.pressedMenuRow = -1;
        this.pressedScrim = false;
        this.dirty = true;
      }
    };
    // `rowTap`'s `onCut` (AlbumLayer.kt:252-256): a drag takes the press, so the
    // row's ring and glow are dropped. Other pages have no row press to cut.
    tap.onCut = (): void => {
      const stack = this.stack;
      if (stack === null || stack.top === null) {
        // The home's own taps carry `onCut = cut` (HomeHost.kt:199, :219): the
        // panel's drag takes the press, so the menu's ring, row presses, lit row
        // and glow all go at once.
        this.cutHomePress();
      }
      this.cutRowPress();
      this.cutArtistPress();
      this.clearArtistPivot();
      this.clearSettingsPivot();
      this.cutSettingsRow();
      this.clearEqPivot();
      this.cutEqRow();
      this.clearHeaderPress();
      // A cut means another gesture took the press, so the now-playing layer's
      // press goes with it — the original's own cut path is the layer's
      // `onCancel` (NowPlayingLayer.kt wires no `onCut`; `drop(cut)` falls back
      // to it, Arbiter.kt:522-534). The seek is another matter: the layer's own
      // pan takes a running seek as-is (`npPan.begin`, MusicHost.kt:950) and
      // carries it to the lift, so the seek is only cancelled when the cut came
      // from some other gesture.
      if (this.npStarted) {
        this.npStarted = false;
        const ct = this.npTouch;
        if (ct !== null) {
          ct.cancel(Date.now());
        }
        if (!this.npPanTook) {
          this.npModel.seekCancel();
        }
      }
      if (stack !== null && stack.overlay === this.jump) {
        this.cutJumpPress();
      }
    };
    // NowPlayingLayer.kt:267-277: now playing answers the long press itself —
    // `onLong = { touch.hold() }`. A ring press is not a hold, so the answer is
    // false, the tap stays armed and the press stays lit until the finger lifts.
    // The other pages have no long-press action, so theirs is consumed.
    tap.onLong = (): boolean => {
      // The sheet's own rows answer a hold, and the layers below it do not
      // see the press at all (`BlockBelow(env.a, layer)`, MenuLayer.kt:121).
      if (this.stack !== null && this.stack.overlay === this.sheet) {
        return this.holdSheet();
      }
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      const t = this.npTouch;
      if (top !== null && isNp(top) && t !== null) {
        return t.hold();
      }
      // Quickplay.kt:762-771: a long press on a tile opens the tile's sheet and
      // takes the tap away; anything else on the home has no long press at all.
      if (top === null && (stack === null || stack.overlay === null)) {
        const i = this.pressedTile;
        const l = this.qpLayout;
        if (i >= 0 && l !== null && i < l.tiles.tiles.length && this.qpHold(l.tiles.tiles[i])) {
          this.qpPress.resetPresses();
          // Quickplay.kt:765: `st.resetPresses(); onVeto(); poke()` — the sheet
          // took the tile, so the ask it was holding goes with it.
          this.vetoQp();
          this.pressedTile = -1;
          this.dirty = true;
          return true;
        }
      }
      // JumpGrid.kt:441-456 and HomeHost.kt:185-221: the overlay's per-tile `Tap`
      // and the home menu's `itemTap` / `ringTap` have no `onLong` at all, so the
      // arbiter never arms a long press there and a held row stays lit until the
      // finger lifts.
      if (stack !== null && (stack.overlay === this.jump || top === null)) {
        return false;
      }
      // A sheet's rows have no `onLong` either (MenuLayer.kt:160 is null for a
      // music sheet), so a held sheet row stays lit until the finger lifts.
      if (stack !== null && stack.overlay !== null) {
        return false;
      }
      // `rowTap`'s `onLong` (HubLayer.kt:592-602): a hub row answers the long press
      // with its sheet target, and a row with no target — a letter tile, the query
      // row, a label — is not a long press at all, so the tap stays armed.
      // The queue page answers first: `onLong = { r -> m.target(r)?.let(onSheet) == true }`
      // (QueueLayer.kt:74).
      const qm = top === null ? null : this.queueModelOf(top);
      if (qm !== null) {
        const row = this.pressedQueueRow;
        if (row < 0) {
          return false;
        }
        const target = qm.target(row);
        if (target !== null && this.openSheet(target)) {
          qm.pane.press.reset();
          qm.pane.glow.off();
          qm.poke();
          this.pressedQueueRow = -1;
          this.dirty = true;
          return true;
        }
        return false;
      }
      const hm = top === null ? null : this.hubModelOf(top);
      if (hm !== null) {
        const row = this.pressedRow;
        if (row < 0) {
          return false;
        }
        const pn = hm.pane();
        const target = hm.target(hm.pivot, row, pn.downCol);
        if (target !== null && this.openSheet(target)) {
          pn.press.reset();
          pn.glow.off();
          this.dirty = true;
          return true;
        }
        return false;
      }
      // `rowTap`'s `onLong` (AlbumLayer.kt:271-282): an album page row answers
      // with its own target; the row has to be the one the press landed on.
      const am = top === null ? null : this.albumModelOf(top);
      if (am !== null) {
        const row = this.pressedAlbumRow;
        if (row < 0) {
          return false;
        }
        const target = am.target(row);
        if (target !== null && this.openSheet(target)) {
          am.press.reset();
          am.glow.off();
          am.poke();
          this.pressedAlbumRow = -1;
          this.dirty = true;
          return true;
        }
        return false;
      }
      // `rowTap`'s `onLong` (ArtistLayer.kt:304-315): an artist page row answers
      // with its pane's target — an album on the albums pane, a song on songs.
      const ar = top === null ? null : this.artistModelOf(top);
      if (ar !== null) {
        const row = this.pressedArtistRow;
        if (row < 0) {
          return false;
        }
        const p = ar.pivot;
        const pn = ar.panes[p];
        const target = ar.target(p, row);
        if (target !== null && this.openSheet(target)) {
          pn.press.reset();
          pn.glow.off();
          ar.poke();
          this.pressedArtistRow = -1;
          this.dirty = true;
          return true;
        }
        return false;
      }
      // PlaylistsLayer rows expose their target for rename/delete just like the
      // original PlaylistRows onLong callback.
      const pl = top === null ? null : this.playlistsModelOf(top);
      if (pl !== null) {
        const row = this.pressedPlayRow;
        if (row < 0) {
          return false;
        }
        const target = pl.target(row, SheetFrom.Playlists);
        if (target !== null && target.kind === SheetKind.Playlist && this.openSheet(target)) {
          pl.pane.press.reset();
          pl.pane.glow.off();
          pl.poke();
          this.pressedPlayRow = -1;
          this.dirty = true;
          return true;
        }
        return false;
      }
      const lv = top === null ? null : this.listViewModelOf(top);
      if (lv !== null) {
        const row = this.pressedListRow;
        if (row < 0) {
          return false;
        }
        const target = lv.target(row);
        if (target !== null && this.openSheet(target)) {
          lv.pane.press.reset();
          lv.pane.glow.off();
          lv.poke();
          this.pressedListRow = -1;
          this.dirty = true;
          return true;
        }
        return false;
      }
      // `rowTap`'s `onLong` (RowsLayer.kt:193): `live && rows.getOrNull(r)?.let(onHold)
      // == true` — the settings page's `onHold` (MusicHost.kt:2366) answers
      // `settingsHold` and drops the row's glow when it did.
      const sm = top === null ? null : this.settingsModelOf(top);
      if (sm !== null) {
        const tap: Tap | null = this.settingsRowTap;
        const layer: RowsLayer<SettingRow, SettingLook> | null = this.settingsLayer;
        if (tap === null || layer === null) {
          return false;
        }
        const long: (() => boolean) | null = tap.onLong;
        if (long === null) {
          return false;
        }
        layer.live = this.settingsLive(sm);
        return long();
      }
      // The EQ page's rows answer the same way (`rowTap`'s `onLong`, RowsLayer.kt:193,
      // over the host's `onHold`, MusicHost.kt:2385).
      const em = top === null ? null : this.eqModelOf(top);
      if (em !== null) {
        const tap: Tap | null = this.eqRowTap;
        const layer: RowsLayer<EqLine, EqLook> | null = this.eqLayer;
        if (tap === null || layer === null) {
          return false;
        }
        const long: (() => boolean) | null = tap.onLong;
        if (long === null) {
          return false;
        }
        layer.live = this.eqLive(em);
        return long();
      }
      return true;
    };
    this.tap = tap;
    // `ToastStrip`'s `Tap` (Toast.kt:355-376): the press lights the band, a
    // release inside the hold window taps it, and a drag that takes the finger
    // resets it. It has no `onLong`, so a held press never becomes a long press,
    // and no `onAt`, so a move inside the slop never re-asks the page.
    const toastTap = new Tap();
    toastTap.onPress = (): void => {
      const now = Date.now();
      this.pressAt = now;
      this.toast.down(now);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'toast press: vis=%{public}s', String(this.toast.visible(now)));
    };
    toastTap.onCancel = (): void => {
      const now = Date.now();
      this.toast.cancel(now);
      this.dirty = true;
    };
    toastTap.onTap = (): void => {
      const now = Date.now();
      const a = this.arbiter;
      if (a !== null && a.upAt - a.downAt < Tok.input_keyHoldMs) {
        const go = this.toast.tap(now);
        hilog.info(DOMAIN, TAG, 'toast tap: held=%{public}d target=%{public}s',
          a === null ? -1 : a.upAt - a.downAt, String(go));
        if (go) {
          this.goNp();
        }
      } else {
        this.toast.cancel(now);
      }
      this.dirty = true;
    };
    toastTap.onCut = (): void => {
      this.toast.reset();
      this.dirty = true;
    };
    this.toastTap = toastTap;
    this.swipes = swipes;
    this.arbiter = new Arbiter(swipes, page.widthPx, page.heightPx, page.ppu);
    this.npTouch = new NpTouch(this.npModel, this.npHalves, this.npActs,
      this.npSeeks, new NoArtHold());
  }

  // ------------------------------------------------------------- stack answers

  private pageBack(p: MusicEntry, now: number): boolean {
    void now;
    if (isNp(p)) {
      // `npBack()` needs the transport; M1 has none, so the page never owns back.
      return false;
    }
    const m = this.models === null ? null : this.models.get(p.entry);
    return m instanceof HubModel && m.up();
  }

  /**
   * `ready(s)` (MusicHost.kt:726-729): a now-playing page is ready when
   * `npReady()` says so, every other page when its own model says so.
   *
   * The original's first line also answers for the screens that are not music
   * entries (`entryOf(s) ?: return pageEntry(s)?.let { models[it]?.ready ?: true }`);
   * this port's stack only ever holds `MusicEntry`, so that arm has no reader.
   */
  private ready(p: MusicEntry): boolean {
    if (isNp(p)) {
      return this.npReady();
    }
    const m = this.models === null ? null : this.models.get(p.entry);
    return m === null ? true : m.ready();
  }

  /**
   * `npReady()` (MusicHost.kt:711-715): while a play open is released, the page
   * is ready only once it shows the track the machine is playing and the half
   * inks were primed for that track.
   */
  private npReady(): boolean {
    const h = this.npOpened;
    if (h === null || h.state !== PlayOpenState.Released) {
      return true;
    }
    const tr = this.transport;
    const cur: number | null = tr === null ? null : tr.state().track;
    if (cur === null) {
      return false;
    }
    return this.npModel.shown.track === cur && this.npPrimed === cur;
  }

  /**
   * `NowPlayingFeed`'s first two effects (NowPlayingFeed.kt:139-160): the machine
   * feeds the model, whatever page is up.
   *
   * The original's first effect follows the player state (`np.feed(feed.state)`)
   * and its second reads the queue and answers `if (np.shown.track == null)
   * np.sync(n, now()) else np.changed(n, now())`; neither waits for a now-playing
   * page, so `np.shown` is current while one is still on its way. This port reads
   * the rows synchronously out of the shell's own cache, so the read key,
   * `readStarts` / `readEnds` / `noRead` and the `NpQueueRead` results have no
    * counterpart, and the `NpFeed.Phone` arm and `null -> np.clear()` (the variant
    * and the "nothing loaded" arms) are not wired here. Of the queue read's
    * landing only `np.prevId = win.prev` is ported, straight off the shell's
    * queue echo inside the state branch below.
    */
  private feedNp(now: number): void {
    const tr = this.transport;
    if (tr === null) {
      return;
    }
    const st = tr.state();
    if (st.track !== null) {
      if (st.playing && this.lib !== null && st.track !== this.historyRecorded) {
        this.historyRecorded = st.track;
        this.lib.recordPlay(st.track);
      } else if (!st.playing) {
        this.historyRecorded = -1;
      }
      this.npState = st;
      const shown = tr.shown();
      if (shown !== null) {
        this.npShown = shown;
      }
      // `npQueueRead`'s landing (`np.prevId = win.prev`, NpFeed.ets:232): the
      // queue row before `index`, null at the head — `queueRows`'s `prev`
      // (NpFeed.ets:152) is the same rule. `slideLock` reads it for the slide's
      // prev arm (`this.slide.prev = this.prevId`), which `npPan` commits on a
      // rightward fling.
      this.npModel.prevId = tr.npPrevId();
      this.npModel.nextId = tr.npNextId();
    }
    this.npModel.feedState(this.npState);
    if (this.npModel.shown.track === null) {
      this.npModel.sync(this.npShown, now);
    } else {
      this.npModel.changed(this.npShown, now);
    }
    const favoriteTrack = this.npModel.shown.track;
    this.npModel.favorite = favoriteTrack !== null && this.lib !== null
      ? this.lib.hasFavorite(favoriteTrack) : false;
    // `np.mark = quietly { npMark(np, source.lyrics, track) } == true`
    // (NowPlayingFeed.kt:178). `npMark` (NowPlayingFeed.kt:118-122) asks the
    // lyric source — with `lyricsView` off it reads the engine's local
    // `l.lyrics(track)`, with it on it reads into `np.lyrics` and answers
    // `has(track)`. This port has no engine lyric store: the only lyric fact is
    // `LyricsModel`, filled by `requestOnlineLyrics` above, so both arms collapse
    // to `np.lyrics.has(track)`.
    this.npModel.mark = favoriteTrack !== null && this.lib !== null
      && this.npModel.lyrics.has(favoriteTrack);
    this.requestOnlineLyrics();
    const scrobbler = this.onlineScrobbler;
    if (scrobbler !== null) {
      const state = this.npState;
      scrobbler.observe(this.npModel.shown.track, this.npModel.shown.title,
        this.npModel.shown.artist, this.npModel.shown.album, this.npModel.shown.durationMs,
        state.anchor.ms(Date.now() * 1000000), state.playing);
    }
  }

  /** M22-1: real-network LRCLIB round trip, logged as `bytes>0` when a lyric returns. */
  private lrclibNetworkSelfCheck(): void {
    if (this.lrclib === null) {
      return;
    }
    const q: LyricQuery = { track: 'Shape of You', artist: 'Ed Sheeran', album: '', durationMs: 234000 };
    this.lrclib.get(q).then((found: OnlineLyric | null): void => {
      hilog.info(DOMAIN, TAG, 'lrclib network selfcheck: source=%{public}s synced=%{public}s bytes=%{public}d',
        found === null ? 'none' : found.source, found === null ? 'false' : String(found.synced),
        found === null ? 0 : found.text.length);
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'lrclib network selfcheck failed: %{public}s', e.message);
    });
  }

  /** M22-2: one-time real-network probe of the artist photo chain (four sources,
 *  credit and a decoded image), recorded by `artist-photo-probe`. */
  private artistPhotoSelfCheck(filesDir: string): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const marker = `${filesDir}/artist-photo-probe`;
    try {
      if (fileIo.accessSync(marker)) {
        return;
      }
    } catch (e) {
      // First run after install: no marker yet.
    }
    const rows: ArtSource[] = src.sources();
    let onCount = 0;
    let desc = '';
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].on) {
        onCount++;
      }
      desc += `${i === 0 ? '' : ','}${rows[i].id}:${rows[i].on ? 'on' : 'off'}`;
    }
    hilog.info(DOMAIN, TAG, 'artist photo sources: rows=%{public}d on=%{public}d list=%{public}s credits=%{public}d',
      rows.length, onCount, desc, src.credits().length);
    void src.bytes('Ed Sheeran').then((bytes: ArrayBuffer | null): void => {
      const ref: ArtPhotoRef | null = src.ref();
      if (bytes === null || ref === null) {
        hilog.warn(DOMAIN, TAG, 'artist photo selfcheck: none');
        return;
      }
      hilog.info(DOMAIN, TAG, 'artist photo selfcheck: source=%{public}s credit=%{public}s bytes=%{public}d',
        ref.source, ref.credit, bytes.byteLength);
      try {
        const f = fileIo.openSync(marker, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
          | fileIo.OpenMode.TRUNC);
        try {
          fileIo.writeSync(f.fd, `${ref.source} ${bytes.byteLength}`);
        } finally {
          fileIo.closeSync(f);
        }
      } catch (e) {
        // The probe simply runs again next time.
      }
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'artist photo selfcheck failed: %{public}s', e.message);
    });
  }

  /** Fetch a track's lyrics off the frame loop; reject stale track results. */
  private requestOnlineLyrics(): void {
    const shown = this.npModel.shown;
    const track = shown.track;
    if (track === null || track === this.lyricAskedTrack) {
      return;
    }
    this.lyricAskedTrack = track;
    this.npModel.lyrics.begin(track);
    const savedOffset = this.lyricOffsets === null ? 0 : this.lyricOffsets.get(track);
    // M21-3: local lyric source first — same-name .lrc, then embedded lyrics.
    const localSong = this.lib === null ? null : this.lib.song(track);
    if (localSong !== null) {
      const local = localLyrics(localSong.uri);
      if (local !== null) {
        this.npModel.lyrics.load(track, local.text, savedOffset, false);
        hilog.info(DOMAIN, TAG, 'lyrics local: track=%{public}d source=%{public}s chars=%{public}d offset=%{public}d',
          track, local.source, local.text.length, savedOffset);
        return;
      }
    }
    const order: string[] = this.lyricPrefs.ordered();
    if (!this.lyricsOnline || order.length === 0) {
      this.npModel.lyrics.load(track, null, savedOffset, false);
      return;
    }
    const query: LyricQuery = { track: shown.title, artist: shown.artist, album: shown.album,
      durationMs: shown.durationMs };
    this.fetchOrderedLyrics(order, 0, query).then((found): void => {
      if (this.npModel.shown.track !== track || this.lyricAskedTrack !== track) {
        return;
      }
      this.npModel.lyrics.load(track, found === null ? null : found.text, savedOffset, false);
      hilog.info(DOMAIN, TAG, 'lyrics online: track=%{public}d source=%{public}s synced=%{public}s bytes=%{public}d',
        track, found === null ? 'none' : found.source, found === null ? 'false' : String(found.synced),
        found === null ? 0 : found.text.length);
    }).catch((e: Error): void => {
      if (this.npModel.shown.track === track && this.lyricAskedTrack === track) {
        this.npModel.lyrics.load(track, null, savedOffset, false);
      }
      hilog.warn(DOMAIN, TAG, 'lyrics online request failed: %{public}s', e.message);
    });
  }

  /** `LyricChain`: ask the enabled sources in order and take the first hit. */
  private async fetchOrderedLyrics(order: string[], at: number,
    q: LyricQuery): Promise<OnlineLyric | null> {
    if (at >= order.length) {
      return null;
    }
    const id: string = order[at];
    let found: OnlineLyric | null = null;
    try {
      if (id === SRC_LRCLIB && this.lrclib !== null) {
        found = await this.lrclib.get(q);
      } else if (id === SRC_NETEASE && this.netease !== null) {
        found = await this.netease.get(q);
      }
    } catch (e) {
      found = null;
    }
    if (found !== null) {
      return found;
    }
    return this.fetchOrderedLyrics(order, at + 1, q);
  }

  /**
   * `ends`: the stack asks for the two ends of a turn; `MovePaint` computes
   * them. The stack keys pages by `MusicEntry`, the painter by sides, so the
   * turn is rebuilt with the sides in place — every other field is carried over.
   */
  private ends(t: Turn<MusicEntry>): MoveEnds {
    const from = t.from === null ? null : this.sideOf(t.from);
    const to = t.to === null ? null : this.sideOf(t.to);
    const keep = t.keep === null ? null : this.sideOf(t.keep);
    const turn = new Turn<PageSide | HomeSide>(t.kind, from, to, t.popping, t.retarget, t.at,
      t.row, t.album, t.morph, keep, t.rowWord);
    const home = this.homeSide();
    const forms = this.forms;
    if (forms === null) {
      return new MoveEnds();
    }
    return this.paint.ends(turn, home, from, to, forms);
  }

  private homeSide(): HomeSide | null {
    const s = this.homeScale;
    const p = this.homePaint;
    return s === null || p === null ? null : new HomeSide(s, p, 0);
  }

  /**
   * `groundBands(page.heightPx, accentOff)` (Launcher.kt:750), remembered on the
   * two values the original keys it on.
   */
  private bandsOf(page: Scale): Band[] {
    if (this.bandsHeight !== page.heightPx || this.bandsOff !== this.accentOff) {
      this.bandsHeight = page.heightPx;
      this.bandsOff = this.accentOff;
      this.bands = groundBands(page.heightPx, this.accentOff);
    }
    return this.bands;
  }

  private sideOf(p: MusicEntry): PageSide | null {
    // `side build` probe: the branch attribution for a side build — which
    // branch, what it cost, and whether it shaped words. A build under
    // SIDE_BUILD_PROBE_MS still counts if it shaped words: re-shaping per
    // frame is the memo-death signal even when the build itself is fast.
    // The timing pair is only taken while the probe has budget, so a spent
    // probe costs nothing.
    if (this.sideBuildProbe >= SIDE_BUILD_PROBE_LINES) {
      return this.sideBuildOf(p);
    }
    const t0 = Date.now();
    const sh0 = wordShapes();
    const side = this.sideBuildOf(p);
    const ms = Date.now() - t0;
    const shapes = wordShapes() - sh0;
    if (ms >= SIDE_BUILD_PROBE_MS || shapes > 0) {
      this.sideBuildProbe = this.sideBuildProbe + 1;
      hilog.info(DOMAIN, TAG, 'side build: kind=%{public}d ms=%{public}d shapes=%{public}d entry=%{public}d',
        side === null ? -1 : sideKindOf(side.paint), ms, shapes, p.entry);
    }
    return side;
  }

  private sideBuildOf(p: MusicEntry): PageSide | null {
    const page = this.pageScale;
    if (page === null) {
      return null;
    }
    if (isNp(p)) {
      const np = this.npScale;
      const paint = this.npPaint;
      if (np === null || paint === null) {
        return null;
      }
      if (this.sideKind === 1 && this.sideSide !== null && this.sidePage === page &&
        this.sideExtra === np && this.sideDraw === paint) {
        return this.sideSide;
      }
      const side = new PageSide(np, paint);
      this.sideKind = 1;
      this.sideSide = side;
      this.sidePage = page;
      this.sideExtra = np;
      this.sideDraw = paint;
      return side;
    }
    const m = this.models === null ? null : this.models.get(p.entry);
    const bands = this.bandsOf(page);
    if (m instanceof HubModel) {
      // `hubDraw(..., accent, accentOff)` (HubLayer.kt:116): the painter needs it
      // to tint the caption of the album that is on air. `focusShown = !hideFocus`
      // (HubLayer.kt:315) decides the focused row; `titleShown = accentShown(...)`
      // (HubLayer.kt:316) decides whether an accent row keeps its ink while a
      // sheet covers the page.
      const stack = this.stack;
      // `HubType.side` (MusicPages.kt:212-213): the home row the page morphs from
      // is `types.homeItem(MusicPage.Hub.headerWord)`, and a search hub has none.
      const item = m.set() instanceof SearchSet
        ? -1 : this.homeItemOf(headerWord(MusicPage.hub()) ?? '');
      const chrome = this.chromeOfHub(m);
      const accent = Accent.color(this.accentHue, this.accentOff);
      const hideFocus = stack === null ? true : !stack.hideFocus;
      const titleShown = stack === null ? true : accentShown(stack.hideFocus, stack.covered);
      const flags = (hideFocus ? 1 : 0) | (titleShown ? 2 : 0);
      if (this.sideKind === 2 && this.sideSide !== null && this.sidePage === page &&
        this.sideModel === m && this.sideChrome === chrome && this.sideItem === item &&
        this.sideAccent === accent && this.sideBands === bands && this.sideFlags === flags) {
        return this.sideSide;
      }
      const side = new PageSide(page, new HubPagePaint(page, m, chrome, null, item, bands,
        accent, hideFocus, titleShown));
      this.sideKind = 2;
      this.sideSide = side;
      this.sidePage = page;
      this.sideModel = m;
      this.sideChrome = chrome;
      this.sideItem = item;
      this.sideAccent = accent;
      this.sideBands = bands;
      this.sideFlags = flags;
      return side;
    }
    if (m instanceof PlaylistsModel) {
      const stack = this.stack;
      // `PlaylistsType.side` (MusicPages.kt:402): `item = types.homeItem(...)`.
      const item = this.homeItemOf(headerWord(MusicPage.playlists()) ?? '');
      const chrome = this.playlistsChrome;
      const accent = Accent.color(this.accentHue, this.accentOff);
      const hideFocus = stack === null ? true : !stack.hideFocus;
      if (this.sideKind === 3 && this.sideSide !== null && this.sidePage === page &&
        this.sideModel === m && this.sideChrome === chrome && this.sideItem === item &&
        this.sideAccent === accent && this.sideBands === bands && this.sideFlags === (hideFocus ? 1 : 0)) {
        return this.sideSide;
      }
      const side = new PageSide(page, new PlaylistsPaint(m, page, chrome, bands, accent, false,
        hideFocus, item));
      this.sideKind = 3;
      this.sideSide = side;
      this.sidePage = page;
      this.sideModel = m;
      this.sideChrome = chrome;
      this.sideItem = item;
      this.sideAccent = accent;
      this.sideBands = bands;
      this.sideFlags = hideFocus ? 1 : 0;
      return side;
    }
    if (m instanceof ListViewModel) {
      // `ListViewType.side` builds its own chrome from the model's title, the
      // way `listViewDraw` measures it; the measured words are kept on the
      // model so a frame does not re-shape the header.
      let chrome = m.chrome;
      if (chrome === null) {
        chrome = chromeOf(page, m.title, []);
        m.chrome = chrome;
      }
      // History is drawn with the generic ListViewModel in the port, but it is
      // still the History home row in the original (MusicPage.History), so it
      // keeps the home item for the T2/T4 morph.
      const item = m.listing.kind === Listing.HISTORY ? this.homeItemOf('history') : -1;
      const accent = Accent.color(this.accentHue, this.accentOff);
      if (this.sideKind === 4 && this.sideSide !== null && this.sidePage === page &&
        this.sideModel === m && this.sideChrome === chrome && this.sideItem === item &&
        this.sideAccent === accent && this.sideBands === bands) {
        return this.sideSide;
      }
      const side = new PageSide(page, new ListViewPaint(m, page, chrome, bands, accent, false, item));
      this.sideKind = 4;
      this.sideSide = side;
      this.sidePage = page;
      this.sideModel = m;
      this.sideChrome = chrome;
      this.sideItem = item;
      this.sideAccent = accent;
      this.sideBands = bands;
      return side;
    }
    if (m instanceof QueueModel) {
      // `QueueType.side` (MusicPages.kt:256) builds `QueuePaint` from the queue's
      // own model; the chrome is the queue header measured in `rebuild`.
      const chrome = this.queueChrome;
      if (chrome !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        if (this.sideKind === 5 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
          this.sideBands === bands) {
          return this.sideSide;
        }
        const side = new PageSide(page, new QueuePaint(m, page, chrome, bands, accent, false));
        this.sideKind = 5;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        this.sideAccent = accent;
        this.sideBands = bands;
        return side;
      }
    }
    if (m instanceof AlbumModel) {
      // `AlbumType.side` (MusicPages.kt:281) builds the painter from the page's
      // own draw half; the chrome is the album header measured in `rebuild`.
      const chrome = this.albumChrome;
      if (chrome !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        const lift = m.track.lift;
        if (this.sideKind === 6 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
          this.sideLift === lift) {
          return this.sideSide;
        }
        const side = new PageSide(page, new AlbumPaint(albumDraw(m, page, accent, false), chrome));
        this.sideKind = 6;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        this.sideAccent = accent;
        this.sideLift = lift;
        return side;
      }
    }
    if (m instanceof ArtistModel) {
      // `ArtistType.side` builds the painter from the page's own draw half; the
      // chrome is the artist header measured in `rebuild`.
      const chrome = this.artistChrome;
      if (chrome !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        const pivot = m.pivot;
        if (this.sideKind === 7 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
          this.sidePivot === pivot) {
          return this.sideSide;
        }
        const side = new PageSide(page, new ArtistPaint(artistDraw(m, page, accent, false), chrome));
        this.sideKind = 7;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        this.sideAccent = accent;
        this.sidePivot = pivot;
        return side;
      }
    }
    if (m instanceof AlbumColModel) {
      // `AlbumColType.side` (MusicPages.kt:328) builds the painter from the page's
      // own draw half; the chrome is the album header measured in `rebuild`
      // (`AlbumColType(this, chromes.album)`, MusicPages.kt:578).
      const chrome = this.albumChrome;
      if (chrome !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        // Reuse the draw half: albumColDraw shapes every visible row's title/
        // artist/track names and builds a new ink map, so rebuilding it each
        // frame re-shaped all visible words (~20 ms/frame on the emulator).
        const key = page.widthPx + ':' + page.heightPx + ':' + accent;
        if (this.colDrawCache === null || this.colDrawModel !== m || this.colDrawKey !== key) {
          this.colDrawCache = albumColDraw(m, page, accent, false);
          this.colDrawModel = m;
          this.colDrawKey = key;
        }
        const draw = this.colDrawCache;
        if (this.sideKind === 8 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
          this.sideDraw === draw) {
          return this.sideSide;
        }
        const side = new PageSide(page, new AlbumColPaint(draw, chrome));
        this.sideKind = 8;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        this.sideAccent = accent;
        this.sideDraw = draw;
        return side;
      }
    }
    if (m instanceof SettingsModel) {
      // `SettingsType.side` (MusicPages.kt:509): `SettingsPaint` over the page's
      // own draw half, the chrome measured in `rebuild`, and the home row the
      // page morphs from (`types.homeItem(m.id.header)`).
      const chrome = this.settingsChrome;
      if (chrome !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        // 原来这里每帧把 settingsDrawOf 置 null 后无条件重建 draw，inks
        // memo 每帧作废；现在走 settingsDrawNow 的键控缓存，同一
        // model/Scale/accent 的帧复用同一个 draw half——layer 的滚动条
        // （RowsLayer.kt:252-255）与 paint 画的是同一个。
        const draw = this.settingsDrawNow(m);
        if (draw !== null) {
          const pivot = m.pivot;
          const item = this.homeItemOf(SETTINGS);
          const n = m.rows(pivot).length;
          const cont = m.content(pivot);
          if (this.sideKind === 9 && this.sideSide !== null && this.sidePage === page &&
            this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
            this.sideDraw === draw && this.sideItem === item && this.sidePivot === pivot &&
            this.sideNum === cont && this.sideNum2 === n) {
            return this.sideSide;
          }
          const side = new PageSide(page, new SettingsPaint(draw, chrome, item, bands, accent));
          this.sideKind = 9;
          this.sideSide = side;
          this.sidePage = page;
          this.sideModel = m;
          this.sideChrome = chrome;
          this.sideAccent = accent;
          this.sideDraw = draw;
          this.sideItem = item;
          this.sidePivot = pivot;
          this.sideNum = cont;
          this.sideNum2 = n;
          return side;
        }
      }
    }
    if (m instanceof EqModel) {
      // `EqPages` (MusicHost.kt:2373-2390) draws an EQ page through `EqLayer`;
      // the port's painter is `EqPaint` over `eqDraw`, with the chrome the
      // factory measured (`types.eq.chromes`, MusicHost.kt:3907-3917).
      const chrome = this.eqChrome;
      const pane = this.eqPane;
      if (chrome !== null && pane !== null) {
        const accent = Accent.color(this.accentHue, this.accentOff);
        const pivot = m.pivot;
        let draw = this.eqDrawOf;
        if (draw === null || draw.m !== m || draw.s !== page || draw.accent !== accent ||
          this.eqDrawPane !== pane) {
          draw = eqDraw(m, page, accent, false, (): EqPane => pane);
          this.eqDrawOf = draw;
          this.eqDrawPane = pane;
        }
        if (this.sideKind === 10 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome && this.sideAccent === accent &&
          this.sideDraw === draw && this.sidePivot === pivot && this.sideEqPane === pane) {
          return this.sideSide;
        }
        const side = new PageSide(page, new EqPaint(draw, chrome, -1, bands, accent));
        this.sideKind = 10;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        this.sideAccent = accent;
        this.sideDraw = draw;
        this.sidePivot = pivot;
        this.sideEqPane = pane;
        return side;
      }
    }
    if (m !== null && m.page.kind === MusicPage.PICTURES) {
      const chrome = this.picturesChrome;
      if (chrome !== null) {
        if (this.sideKind === 11 && this.sideSide !== null && this.sidePage === page &&
          this.sideModel === m && this.sideChrome === chrome) {
          return this.sideSide;
        }
        // 空内容、自绘黑底、标题词 pictures、来源 home 行 3：T2/T4h 只负责把标题从主菜单行放大到顶栏（返回缩回原位）。
        const side = new PageSide(page, new PlainPagePaint(page, PageKind.Plain,
          px(page.board.page_contentTop, page.ppu), px(page.stdContentBottom, page.stdPpu), 0,
          px(Tok.rowHeight, page.ppu), this.homeItemOf('pictures'), true, chrome, chrome.header));
        this.sideKind = 11;
        this.sideSide = side;
        this.sidePage = page;
        this.sideModel = m;
        this.sideChrome = chrome;
        return side;
      }
    }
    if (this.sideKind === 12 && this.sideSide !== null && this.sidePage === page &&
      this.sideModel === m) {
      return this.sideSide;
    }
    const fallback = new PageSide(page, new PlainPagePaint(page, m === null ? PageKind.Plain : m.kindOf(),
      px(page.board.page_contentTop, page.ppu), px(page.stdContentBottom, page.stdPpu), 0,
      px(Tok.rowHeight, page.ppu), -1, false));
    this.sideKind = 12;
    this.sideSide = fallback;
    this.sidePage = page;
    this.sideModel = m;
    return fallback;
  }

  /**
   * `popKind`: the morph kind a pop lands on, from the ported routing helpers.
   *
   * 原文是 MusicHost.kt:548 的 `val popKind = { t -> pop(t) ?: appPop(t) }`。`pop(t)`（`:719-722`）
   * 先看 `t.from` 是不是 app 页（settings / eq / rescan / artBrowse / artPick），是就按 `id.header`
   * 答 `t.to != null → T4` / `homeHas(header) → T4h` / `T4n`；否则才走 `musicPopKind`，其中 T8 再过
   * `npClose`（接在下面）。原文要这一支，是因为那里这几页是 `Screen.Settings` / `Screen.Eq`，
   * `app::music` 对它们答 null，`musicPopKind` 会答 null。
   *
   * 端口把 settings / eq 折进了同一个栈的 `MusicPage.SETTINGS` / `MusicPage.EQ`，`music` 是恒等，
   * `musicPopKind` 自己就答出同样的 kind：`under !== null → musicPop`（settings / eq 不是专辑页，
   * 落到 `else → T4`）对原文的 `t.to != null → T4`；`to === null` 时 `headerWord` 给 settings
   * `SETTINGS`、给 eq 什么都不给，再过 `homeHas` 答 `T4h` / `T4n`。rescan / artBrowse / artPick
   * 端口没有对应的页，不给它们造分支。
   *
   * `appPop(t)` 兜底同理：原文它只在 `pop(t)` 答 null（`t.from` 为 null 或 Drawer 页）时被走到，
   * Launcher 给的是 `popKindOf(t, fromItem, keysNow, models)`（Launcher.kt:320-321），而 `fromItem`
   * 只由未移植的 `openDrawer(item)` 置真（Launcher.kt:1180），端口恒 false，所以这里恒答 `T4n`。
   */
  private popKind = (t: Turn<MusicEntry>): MoveKind => {
    const models = this.models;
    if (models === null) {
      return MoveKind.T4n;
    }
    const k = musicPopKind<MusicEntry>(t, (s: MusicEntry): MusicEntry | null => s, models,
      (word: string): boolean => this.homeHas(word));
    if (k === MoveKind.T8) {
      // `musicPopKind(t, …)?.let { if (it == MoveKind.T8) npClose(t) else it }`（MusicHost.kt:721）：
      // 弹出 now playing 时把形态写进画笔，`was` 是没接这一支时画笔里留着的那个。
      const was: NpForm = this.paint.npForm;
      const kind: MoveKind = this.npClose(t);
      hilog.info(DOMAIN, TAG, 'pop np: kind=%{public}d npForm=%{public}d->%{public}d to=%{public}s',
        kind, was, this.paint.npForm, String(t.to === null));
      return kind;
    }
    const kind: MoveKind = k === null ? MoveKind.T4n : k;
    hilog.info(DOMAIN, TAG, 'pop: kind=%{public}d from=%{public}d to=%{public}d', kind,
      t.from === null ? -1 : t.from.page.kind, t.to === null ? -1 : t.to.page.kind);
    return kind;
  };

  private homeHas(word: string): boolean {
    const w = word.toLowerCase();
    for (let i = 0; i < HOME_KEYS.length; i++) {
      if (HOME_KEYS[i][0].toLowerCase() === w) {
        return true;
      }
    }
    return false;
  }

  /** `HomeState.item(word)` (HomeHost.kt:431): the home row a word names, or -1. */
  private homeItemOf(word: string): number {
    const w = word.toLowerCase();
    for (let i = 0; i < HOME_KEYS.length; i++) {
      if (HOME_KEYS[i][0].toLowerCase() === w) {
        return i;
      }
    }
    return -1;
  }

  // ---------------------------------------------------------------- navigation

  /** `openPage`: push a page from the home menu. */
  private openPage(page: MusicPage, kind: MoveKind): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    const entry = musicEntry(stack.entry(), page, kind, stack.top, models);
    stack.push(entry, kind);
    if (page.kind === MusicPage.ALBUM) {
      const made = models.enter(entry.entry, page);
      if (made instanceof AlbumModel) {
        this.primeAlbumArt(made);
      }
    }
    this.navAt = Date.now();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push page kind=%{public}d entry=%{public}d top=%{public}d',
      page.kind, entry.entry, stack.pages.length);
  }

  /**
   * `openQueue` — MusicHost.kt:1044-1050: now playing's queue ring pushes the
   * queue page (`T3`) when the stack is at rest with no overlay and now playing
   * is on top. Returns false when it refused, so the act can say so.
   */
  openQueue(): boolean {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return false;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return false;
    }
    const top = stack.top;
    if (top === null || !isNp(top)) {
      return false;
    }
    this.dirty = true;
    this.openPage(MusicPage.queue(), MoveKind.T3);
    return true;
  }

  /**
   * `openNp`: the `T7` push `openNp` makes once a track is on screen.
   *
   * `front` is the original's second argument to `npOpenForm(home, front)`
   * (MusicHost.kt:1315 `movePaint.npForm = form`): the quickplay panel's tiles
   * ask for `npOpenForm(true, true)` (HomeHost.kt:845, :860), every other caller
   * for `npOpenForm(top, false)`.
   */
  private openNp(front: boolean = false, fromIdle: boolean = false): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    // Nothing to play: an empty library shows the invitation instead of a page
    // full of fiction, so no press anywhere may push now playing.
    if (this.lib !== null && this.lib.isEmpty()) {
      return;
    }
    // With a transport on, a page may only open over a track the machine has
    // loaded; otherwise the home ring would open a page for nothing playing.
    const tr = this.transport;
    if (tr !== null && tr.state().track === null) {
      hilog.info(DOMAIN, TAG, 'np refused: nothing loaded');
      return;
    }
    // Only a press that started after the last navigation may open now-playing:
    // a tap that was already down when the stack moved belongs to the page it
    // was aimed at, not to the one that just arrived.
    if (!fromIdle && this.pressAt <= this.navAt) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    const pages = stack.pages;
    for (let i = 0; i < pages.length; i++) {
      if (isNp(pages[i])) {
        return;
      }
    }
    this.paint.npForm = npOpenForm(stack.top === null, front);
    const entry = musicEntry(stack.entry(), MusicPage.nowPlaying(), MoveKind.T7, stack.top,
      models);
    stack.push(entry, MoveKind.T7);
    this.navAt = Date.now();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push np entry=%{public}d pages=%{public}d form=%{public}d',
      entry.entry, stack.pages.length, this.paint.npForm);
  }

  /** `backFromPage`: the now-playing back ring, and the gate's `pass` for BACK. */
  backFromPage(): boolean {
    const stack = this.stack;
    if (stack === null) {
      return false;
    }
    const now = Date.now();
    // 静态 MV 接管时，返回键先退回 Now Playing，而不是直接把专辑页弹掉。
    if (this.npExitTakeover()) {
      return true;
    }
    if (now - this.lastBackAt < BACK_GUARD_MS) {
      // The only silent swallow in the app's back chain: a second delivery of
      // the same press within the guard window. Logged so a back that appears
      // dead can be told apart — guard-eaten (this line, no `back pages=`)
      // from never-delivered (neither line).
      hilog.info(DOMAIN, TAG, 'back guard hit: dt=%{public}d', now - this.lastBackAt);
      return true;
    }
    this.lastBackAt = now;
    // The entry's overlay sits above the page stack, so its back answers
    // first — the home has no page to pop, and the press must not leave the app.
    if (this.entryBackKey()) {
      return true;
    }
    if (stack.top === null) {
      return false;
    }
    if (this.fieldBackKey()) {
      return true;
    }
    stack.backOf(true, this.popKind);
    this.navAt = Date.now();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'back pages=%{public}d', stack.pages.length);
    return true;
  }

  pageTransition() {
    // 相册以 ArkUI 页面打开时，主菜单画布保持原位不动，让相册页单独做向上放大/缩回。
    PageTransitionEnter({ type: RouteType.Pop, duration: 0 }).opacity(1)
    PageTransitionExit({ type: RouteType.Push, duration: 0 }).opacity(1)
  }

  onBackPress(): boolean {
    if (this.debug) {
      this.debug = false;
      // The gallery's fixture may have imported tracks while it was open, so
      // re-read the index instead of keeping the snapshot this page holds.
      this.reloadLibrary();
      return true;
    }
    if (this.picturesOpen) {
      if (this.galleryCtrl.onSystemBack()) {
        return true;
      }
      this.closePictures();
      return true;
    }
    if (this.saverVisible) {
      // `BackHandler(enabled = r.up && ...)` (MusicHost.kt:3756): back wakes the
      // saver, and `r.wake` is what actually takes it off the screen — flipping
      // `saverVisible` alone leaves the engine `live`, so Index.ets:17130 kept
      // painting the saver (verified on the emulator: still up after Back).
      this.wakeSaver(Date.now());
      this.lastBackAt = Date.now();
      return true;
    }
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (top !== null && isNp(top) && this.npExitTakeover()) {
      return true;
    }
    if (top !== null && isNp(top) && this.npModel.lyricsShown()) {
      this.npLyricsOpen(false);
      this.lastBackAt = Date.now();
      this.dirty = true;
      return true;
    }
    if (this.closeSearchField()) {
      return true;
    }
    return this.backFromPage();
  }

  // ---------------------------------------------------------------------- input

  private onShellTouch(e: TouchEvent): void {
    const page = this.pageScale;
    if (page === null || this.arbiter === null || e.touches.length === 0) {
      return;
    }
    const now = Date.now();
    // 任何触摸都立刻回到 120Hz，别让刚降频的静止页拖慢起手跟手。
    this.idleTicks = 0;
    this.setFrameRate(120);
    // IdleClock.touch: any contact stamps the clock and resets `spent`; the
    // finger being down holds the idle return until it lifts.
    this.idleLast = now;
    this.idleSpent = false;
    if (e.type === TouchType.Down) {
      this.idleFinger = true;
    } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
      this.idleFinger = false;
    }
    if (this.saverWakeTouch) {
      if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
        this.saverWakeTouch = false;
      }
      return;
    }
    this.saverActivityAt = now;
    if (e.type === TouchType.Down && this.saverVisible) {
      // The first tap wakes the saver; it is not also delivered to the player
      // controls underneath it, matching SaverInput's wake gesture.
      this.saverWakeTouch = true;
      this.wakeSaver(now);
      return;
    }
    let action: number = ACTION_MOVE;
    if (e.type === TouchType.Down) {
      action = ACTION_DOWN;
      this.downAt = now;
    } else if (e.type === TouchType.Up) {
      action = ACTION_UP;
    } else if (e.type === TouchType.Cancel) {
      action = ACTION_CANCEL;
    }
    const pointers = this.touchPtrPool;
    const nTouches = e.touches.length;
    for (let i = 0; i < nTouches; i++) {
      if (i >= pointers.length) {
        pointers.push(new PointerSample());
      }
      const t = e.touches[i];
      const ps = pointers[i];
      // Page px: the board is centred by `scale.left`, the finger is window vp.
      ps.x = t.x * this.density - page.left;
      ps.y = t.y * this.density;
      ps.id = t.id;
    }
    pointers.length = nTouches;
    // 静态 MV 接管时，点一下屏幕（任意位置）退出回 Now Playing，
    // 整个手势都被这一层吃掉，不再传给下层的 Now Playing 控件。
    if (this.npMvEat && action !== ACTION_DOWN) {
      if (action === ACTION_UP || action === ACTION_CANCEL) {
        this.npMvEat = false;
      }
      this.idleFinger = action !== ACTION_UP && action !== ACTION_CANCEL;
      this.dirty = true;
      return;
    }
    if (action === ACTION_DOWN) {
      // 上一次手势没收到抬起（失焦等），新手势按正常流程走。
      this.npMvEat = false;
      if (this.npMvDue(now)) {
        this.npMvEat = true;
        this.npExitTakeover();
        this.idleFinger = true;
        this.dirty = true;
        return;
      }
    }
    // M13-track probe: a gesture is bracketed here, so the log at the lift says
    // how many samples the platform gave, how many frames the pump painted, and
    // how long a sample ever waited for one.
    if (action === ACTION_DOWN) {
      this.gAt = now;
      this.gMoves = 0;
      this.gFrames = 0;
      this.gLastMoveAt = now;
      this.gMoveGap = 0;
      this.gDrawLag = 0;
      this.gDownX = pointers[0].x;
      this.gDownY = pointers[0].y;
      this.gPage = -99999;
    } else if (action === ACTION_MOVE && this.gAt !== 0) {
      this.gMoves = this.gMoves + 1;
      const mg = now - this.gLastMoveAt;
      if (mg > this.gMoveGap) {
        this.gMoveGap = mg;
      }
      this.gLastMoveAt = now;
      if (this.gMoves % 25 === 0) {
        // M13-track probe: the finger and the page, mid-drag.
        const st = this.stack;
        const tp = st === null ? null : st.top;
        const sg = this.pageScale;
        let pg = -99999;
        if (tp !== null && sg !== null) {
          const pm = this.pivotModelOf(tp);
          if (pm !== null) {
            pg = Math.round(pm.dragX(now, sg.ppu));
          }
        }
        hilog.info(DOMAIN, TAG, 'track drag: move=%{public}d dx=%{public}d page=%{public}d',
          this.gMoves, Math.round(pointers[0].x - this.gDownX), pg);
        this.gPage = pg;
      }
    }
    const ev = this.shellTouchEv;
    ev.action = action;
    ev.downTime = this.downAt;
    ev.eventTime = now;
    ev.pointers = pointers;
    ev.history = this.touchNoHistory;
    this.gate.touch(ev, this.passShellEvent);
    if (action === ACTION_UP || action === ACTION_CANCEL) {
      this.trackEnd(now, pointers[0].x, pointers[0].y, action);
    }
  }

  /**
   * M13-track probe: the lift's summary. `page` is the pivot's own offset at the
   * moment of the lift, so `dx` (the finger) and `page` (what the page was told
   * to move by) can be compared — a page that moves less than the finger is a
   * `ppu` / sign bug, a page that moves as far but late is a frame problem.
   */
  private trackEnd(now: number, x: number, y: number, action: number): void {
    const span = now - this.gAt;
    if (this.gAt === 0 || span > 4000) {
      this.gAt = 0;
      return;
    }
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const ps = this.pageScale;
    let page = -99999;
    let pivot = -1;
    if (top !== null && ps !== null) {
      const pm = this.pivotModelOf(top);
      if (pm !== null) {
        pivot = pm.pivot;
        page = Math.round(pm.dragX(now, ps.ppu));
      }
    }
    hilog.info(DOMAIN, TAG, 'track: moves=%{public}d frames=%{public}d span=%{public}d '
      + 'moveGap=%{public}d drawLag=%{public}d dx=%{public}d dy=%{public}d page=%{public}d '
      + 'pageMid=%{public}d pivot=%{public}d end=%{public}d ppu=%{public}d',
      this.gMoves, this.gFrames, span, this.gMoveGap, this.gDrawLag,
      Math.round(x - this.gDownX), Math.round(y - this.gDownY), page, this.gPage, pivot, action,
      ps === null ? -1 : ps.ppu);
    this.gAt = 0;
  }

  /**
   * HubLayer.kt:346-352: the hub's own frame loop. `m.tick` advances the scrollbar
   * fade (`thumb` says whether a bar exists at all, `moving` whether the showing
   * list is moving or being dragged), and it runs once per frame whether or not
   * anything redraws. This port has one pump, so the tick happens here.
   */
  /**
   * `hubAim(now)`: HubLayer.kt:514-543 — `LaunchedEffect(m.aimAt)` eases the
   * showing list from its offset to `m.aim` over `Tok.motion_scroll`, and is cut
   * by a drag, a fling, a new `cuts` or a new aim. `ListTouch.toPx` (Arbiter.kt:131-135)
   * is `RowTrack.at` (RowTrack.kt:115-117), which this host writes into the pane's
   * own track.
   */
  private hubAim(now: number): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm === null) {
      this.aimList = null;
      return;
    }
    if (hm.aimAt !== this.aimSeen) {
      this.aimSeen = hm.aimAt;
      const l = hm.pivot < this.listsOf(hm).length ? this.listsOf(hm)[hm.pivot] : null;
      if (l === null) {
        return;
      }
      const tr = hm.pane().track;
      this.aimList = l;
      // `if (jump != null) tt.toPx(Math.round(jump.from * u))` (HubLayer.kt:522): a
      // section scrub starts from the scrubber's own start, not from wherever the
      // list happens to be.
      const jump = hm.aimJump;
      this.aimJump = jump;
      this.aimJumpU = hm.aimU;
      if (jump !== null) {
        tr.q = Math.min(Math.max(Math.round(jump.from * hm.aimU), 0), tr.max);
      }
      this.aimFrom = tr.q;
      this.aimTo = hm.aim;
      this.aimT0 = -1;
      this.aimE = 0;
      this.aimCuts = l.cuts;
      l.aim = this.aimTo;
      hilog.info(DOMAIN, TAG, 'hub aim: pivot=%{public}d from=%{public}d to=%{public}d max=%{public}d '
        + 'jump=%{public}s u=%{public}s',
        hm.pivot, this.aimFrom, this.aimTo, tr.max, String(jump !== null), hm.aimU.toFixed(3));
    }
    const l = this.aimList;
    if (l === null) {
      return;
    }
    const jump = this.aimJump;
    const d = Tok.motion_scroll;
    // `while (if (jump != null) !jump.done(e) else e < d)`: the frame that pushes
    // `e` past the end still runs, so the last offset written is exactly `to`.
    if ((jump !== null ? jump.done(this.aimE) : this.aimE >= d) || l.scroll.dragging || l.moving
      || l.cuts !== this.aimCuts || l.aim !== this.aimTo) {
      if (l.aim === this.aimTo) {
        l.aim = null;
      }
      this.aimList = null;
      this.aimJump = null;
      return;
    }
    if (this.aimT0 < 0) {
      this.aimT0 = now;
    }
    this.aimE = now - this.aimT0;
    const tr = hm.pane().track;
    const q = jump !== null
      ? Math.round(jump.at(this.aimE) * this.aimJumpU)
      : Math.round(lerp(this.aimFrom, this.aimTo,
        Curves.easeIn.at(Math.min(Math.max(this.aimE / d, 0), 1))));
    tr.q = Math.min(Math.max(q, 0), tr.max);
    this.dirty = true;
    if (jump !== null ? jump.done(this.aimE) : this.aimE >= d) {
      hilog.info(DOMAIN, TAG, 'hub aim done: pivot=%{public}d q=%{public}d jump=%{public}s',
        hm.pivot, tr.q, String(jump !== null));
    }
  }

  private hubTick(now: number): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    const chrome = this.hubChrome;
    if (hm === null || chrome === null) {
      return;
    }
    const s = chrome.scale;
    const pn = hm.pane();
    const thumb = pn.map !== null
      && trackThumbOf(s, px(s.board.page_contentTop, s.ppu), px(s.stdContentBottom, s.stdPpu),
        pn.track) !== null;
    const l = hm.pivot < this.hubLists.length ? this.hubLists[hm.pivot] : null;
    const moving = l !== null && (l.moving || l.scroll.dragging);
    // HubLayer.kt:348-352: every pane's press animations advance on the frame
    // loop, whether or not the pane is showing.
    const panes = hm.panes();
    for (let i = 0; i < panes.length; i++) {
      panes[i].press.lookAll(now);
    }
    if (!this.thumbTickLogged && thumb) {
      this.thumbTickLogged = true;
      hilog.info(DOMAIN, TAG, 'hub tick: pivot=%{public}d thumb=%{public}s moving=%{public}s '
        + 'count=%{public}d q=%{public}d',
        hm.pivot, String(thumb), String(moving), pn.track.count, pn.track.q);
    }
    hm.tick(now, thumb, moving);
  }

  /**
   * `a.listAt(down.position)`: the list a press landed in — the showing pivot's,
   * when the top page is a hub and the press is inside the list box, which is
   * `FuneList`'s `pxSize(s.widthPx, view)` under `geo.top` (HubLayer.kt:661-665).
   */
  private listAt(y: number): ListTouch | null {
    const stack = this.stack;
    // `JumpGridOverlay`'s own `FuneList` (JumpGrid.kt:432): the overlay sits over
    // the page, so its list is the one a press drags, whatever is under it.
    if (stack !== null && stack.overlay === this.jump) {
      const g = this.jumpGridOf();
      const s = this.pageScale;
      if (g === null || s === null) {
        return null;
      }
      if (this.jumpTouch === null || this.jumpTouchGrid !== g) {
        const touch = new ListTouch(ScrollKind.Grid, s.ppu, s.stdPpu, s.ppu,
          new JumpTrack(g, s.stdPpu));
        touch.onScroll = (at: number): void => {
          this.dirty = true;
        };
        this.jumpTouch = touch;
        this.jumpTouchGrid = g;
      }
      return this.jumpTouch;
    }
    const top = stack === null ? null : stack.top;
    if (top === null) {
      // `QuickplayFront`'s `FuneList` (Quickplay.kt:779) is the whole window, and
      // it is live only while the home is at rest with the panel in front. An
      // overlay blocks it (`BlockBelow(a, layer)`, MenuLayer.kt:121), which this
      // port's arbiter has no layers for — the host answers it here, the same
      // way the tap path answers `atSheet` / `atJump`.
      if (stack !== null && stack.phase === Phase.Rest && stack.overlay === null
        && this.qpPan.front) {
        return this.qpTouch;
      }
      return null;
    }
    // A list page has one list, its own pane; the same `FuneList` box applies
    // (`geo.top`..`geo.bottom`), so a press in the chrome starts no drag.
    const lv = this.listViewModelOf(top);
    if (lv !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const lgeo = listViewGeo(s);
      if (y < lgeo.top || y >= lgeo.bottom) {
        return null;
      }
      if (this.listTouch === null || this.listTouchEntry !== top.entry) {
        this.listTouch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
          new ListPageTrack(lv.pane));
        // `ListPaneLayer`'s rows: every scroll pulls the focused row back into
        // the band and asks for a frame (the list page's own `onScroll`).
        this.listTouch.onScroll = (at: number): void => {
          lv.pane.afterScroll(lv.track.q, lv.total, at);
          this.dirty = true;
        };
        this.listTouchEntry = top.entry;
      }
      return this.listTouch;
    }
    // The queue page has one list too; its box is `queueGeo`'s (`QueueLayer`'s
    // `FuneList` over the same rows band).
    const qv = this.queueModelOf(top);
    if (qv !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const qgeo = queueGeo(s);
      if (y < qgeo.top || y >= qgeo.bottom) {
        return null;
      }
      if (this.queueTouch === null || this.queueTouchEntry !== top.entry) {
        this.queueTouch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
          new ListPageTrack(qv.pane));
        // `ListPaneLayer`'s rows: every scroll pulls focus back into the band
        // (QueueModel.afterScroll) and asks for a frame.
        this.queueTouch.onScroll = (at: number): void => {
          qv.afterScroll(qv.track.q, at);
          this.dirty = true;
        };
        this.queueTouchEntry = top.entry;
      }
      return this.queueTouch;
    }
    // A playlists page has one list too (`PlaylistsLayer`'s touch).
    const pl = this.playlistsModelOf(top);
    if (pl !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const pgeo = playlistsGeo(s);
      if (y < pgeo.top || y >= pgeo.bottom) {
        return null;
      }
      if (this.playlistsTouch === null || this.playlistsTouchEntry !== top.entry) {
        this.playlistsTouch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
          new ListPageTrack(pl.pane));
        this.playlistsTouchEntry = top.entry;
      }
      return this.playlistsTouch;
    }
    // An album page has one list too (`albumTouch`'s `FuneList` box is
    // `geo.top`..`geo.bottom`, AlbumLayer.kt:396-397).
    const al = this.albumModelOf(top);
    if (al !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const ageo = new AlbumGeo(s);
      if (y < ageo.top || y >= ageo.bottom) {
        return null;
      }
      if (this.albumTouch === null || this.albumTouchEntry !== top.entry) {
        const touch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
          new AlbumPageTrack(al));
        // AlbumLayer.kt:126-131: every scroll pulls focus back into the band and
        // re-asks the ring fade. (The port's `ListTouch` has no `band` field: the
        // host answers the hit test itself.)
        touch.onScroll = (at: number): void => {
          al.afterScroll(at);
          al.fadeFocus();
          al.poke();
        };
        this.albumTouch = touch;
        this.albumTouchEntry = top.entry;
      }
      return this.albumTouch;
    }
    // An artist page has one list per pane (`artistTouch`, ArtistLayer.kt:71-84);
    // its `FuneList` box is `geo.boxTop`..`geo.bottom` (ArtistLayer.kt:351-353).
    const ar = this.artistModelOf(top);
    if (ar !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const ageo = new ArtistGeo(s);
      if (y < ageo.boxTop || y >= ageo.bottom) {
        return null;
      }
      if (this.artistListsEntry !== top.entry) {
        const lists: ListTouch[] = [];
        for (let k = 0; k < ar.panes.length; k++) {
          const touch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
            new ArtistPaneTrack(ar.panes[k]));
          // ArtistLayer.kt:132-135: every scroll pulls the showing pane's focus
          // back into the band and asks for a frame.
          touch.onScroll = (at: number): void => {
            if (k === ar.pivot) {
              ar.afterScroll(at);
            }
            ar.poke();
            this.dirty = true;
          };
          lists.push(touch);
        }
        this.artistLists = lists;
        this.artistListsEntry = top.entry;
        // ArtistLayer.kt:129: the model owns the lists, so `haltList` can stop
        // the showing pane's list when a switch starts.
        ar.setLists(lists);
      }
      return ar.pivot < this.artistLists.length ? this.artistLists[ar.pivot] : null;
    }
    // An album-column page has one list too (`colTouch`'s `FuneList` is `geo.view`
    // tall under a `geo.boxTop` spacer, AlbumColLayer.kt:283-286).
    const cm = this.colModelOf(top);
    if (cm !== null) {
      const s = this.pageScale;
      if (s === null) {
        return null;
      }
      const cgeo = this.colGeoOf(s);
      if (y < cgeo.boxTop || y >= cgeo.bottom) {
        return null;
      }
      if (this.colTouch === null || this.colTouchEntry !== top.entry) {
        const touch = new ListTouch(ScrollKind.List, s.ppu, s.stdPpu, s.ppu,
          new ColPageTrack(cm));
        // AlbumColLayer.kt:110-113: every scroll pulls focus back into the band
        // and asks for a frame.
        touch.onScroll = (at: number): void => {
          cm.afterScroll(at);
          cm.poke();
          this.dirty = true;
        };
        this.colTouch = touch;
        this.colTouchEntry = top.entry;
        // AlbumColLayer.kt:109: the model owns the list, so `drop` can release it.
        cm.setLists([touch]);
      }
      return this.colTouch;
    }
    // The settings page has one list too: the layer's own `t`, over the rows'
    // band (`FuneList(a, t, ...)` under `draw.top`, clipped to `draw.view`,
    // RowsLayer.kt:222-225). The list is the showing pivot's, whatever the press
    // landed on inside the band.
    const se = this.settingsModelOf(top);
    if (se !== null) {
      const layer = this.settingsLayerFor(se);
      if (layer === null) {
        return null;
      }
      const band = layer.draw;
      if (y < band.top || y >= band.bottom) {
        return null;
      }
      return layer.t;
    }
    // The EQ page has one list too: the layer's own `t`, over the same rows' band
    // (`FuneList(a, t, ...)` under `draw.top`, clipped to `draw.view`,
    // RowsLayer.kt:222-225).
    const eq = this.eqModelOf(top);
    if (eq !== null) {
      const layer = this.eqLayerFor(eq);
      if (layer === null) {
        return null;
      }
      const band = layer.draw;
      if (y < band.top || y >= band.bottom) {
        return null;
      }
      return layer.t;
    }
    const hm = this.hubModelOf(top);
    const chrome = hm === null ? null : this.chromeOfHub(hm);
    if (hm === null || chrome === null) {
      return null;
    }
    const s = chrome.scale;
    const topPx = px(s.board.page_contentTop, s.ppu);
    const bottomPx = px(s.stdContentBottom, s.stdPpu);
    if (y < topPx || y >= bottomPx) {
      return null;
    }
    const lists = this.listsOf(hm);
    return hm.pivot < lists.length ? lists[hm.pivot] : null;
  }

  /**
   * `rowsLand()` (MusicHost.kt:908-910) and Arbiter.kt:486: a pending aim lands
   * at once. The list answers the offset; the host owns the track, so it writes
   * it (see `hubAim`).
   */
  private landAimOf(list: ListTouch | null): void {
    if (list === null) {
      return;
    }
    const to = list.landAim();
    if (to === null) {
      return;
    }
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const lv = top === null ? null : this.listViewModelOf(top);
    const qv = lv === null && top !== null ? this.queueModelOf(top) : null;
    const pl = lv === null && qv === null && top !== null ? this.playlistsModelOf(top) : null;
    const al = lv === null && qv === null && pl === null && top !== null ? this.albumModelOf(top) : null;
    const ar = lv === null && qv === null && pl === null && al === null && top !== null
      ? this.artistModelOf(top) : null;
    const hm = lv === null && qv === null && pl === null && al === null && ar === null && top !== null
      ? this.hubModelOf(top) : null;
    if (lv !== null) {
      const tr = lv.track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    } else if (qv !== null) {
      const tr = qv.track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    } else if (pl !== null) {
      const tr = pl.pane.track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    } else if (al !== null) {
      const tr = al.track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    } else if (ar !== null) {
      const tr = ar.pane.track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    } else if (hm !== null) {
      const tr = hm.pane().track;
      tr.q = Math.min(Math.max(Math.round(to), 0), tr.max);
      this.dirty = true;
    }
  }

  /**
   * Arm one `EdgeScrub` for a list box — `pxSize(s.widthPx, view)` whose top is
   * `boxTop` in canvas px, so the press is measured from there.
   *
   * `buckets = (0 until Section.count).filter { map?.has(it) == true }` is
   * `HubMap.avail()` here, and `contentTop` is the spec's `topOf(count)`: the list
   * has to be taller than its viewport for the scrub to exist at all.
   */
  private armScrub(x: number, y: number, s: Scale, boxTop: number, view: number,
    map: HubMap | null, contentTop: number, label: string,
    onBucket: (b: number) => void): boolean {
    const avail = map === null ? null : map.avail();
    const buckets: number[] = [];
    if (avail !== null) {
      for (let i = 0; i < avail.length; i++) {
        if (avail[i]) {
          buckets.push(i);
        }
      }
    }
    if (buckets.length === 0 || contentTop <= view) {
      return false;
    }
    const bandPx = px(Tok.gesture_edgeRight, s.ppu);
    const slopPx = px(Tok.touchSlop, s.ppu);
    // `(scale.heightPx + scale.headerDrop) / HALF` (EdgeScrub.kt:29).
    const reachPx = (s.heightPx + s.headerDrop) / 2;
    const scrub = new EdgeScrub<number>(bandPx, slopPx, reachPx, buckets, onBucket,
      // `covered() = arbiter != null && arbiter.modal > layer`: the port's arbiter
      // has no modal, so the stack's overlay answers it.
      (): boolean => this.stack !== null && this.stack.overlay !== null);
    if (!scrub.down(x, y - boxTop, s.widthPx, view)) {
      return false;
    }
    this.scrub = scrub;
    this.scrubTop = boxTop;
    hilog.info(DOMAIN, TAG, '%{public}s x=%{public}d y=%{public}d band=%{public}d '
      + 'slop=%{public}d reach=%{public}s buckets=%{public}d view=%{public}d',
      label, x, y, bandPx, slopPx, reachPx.toFixed(1), buckets.length, view);
    return true;
  }

  /**
   * `Modifier.edgeScrub` on a list Box: the hub's (HubLayer.kt:663) or the album
   * column's (AlbumColLayer.kt:285). The scrub reads every event at
   * `PointerEventPass.Initial`, so it is fed before the arbiter, and answers whether
   * it consumed this one (`c.consume()`).
   *
   * The band is the Box's own geometry — `pxSize(s.widthPx, view)` under the box's
   * top — so the press is measured from there, the same `local` `at()` and `listAt`
   * use. This port's page surface applies no header drop, so `s.headerDrop` is not
   * subtracted here; it does enter `reachPx`, which the original computes from the
   * scale.
   */
  private scrubTouch(action: number, x: number, y: number): boolean {
    if (action === ACTION_DOWN) {
      this.scrub = null;
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      // `live = rest && stack.top == sc` (MusicHost.kt:2363): a page that is turning
      // or that an overlay covers is not the one a finger scrubs.
      if (stack === null || stack.phase !== Phase.Rest || stack.overlay !== null
        || top === null) {
        return false;
      }
      const cm = this.colModelOf(top);
      if (cm !== null) {
        const cs = this.pageScale;
        if (cs === null) {
          return false;
        }
        const cgeo = this.colGeoOf(cs);
        // `scrubs = live && buckets.isNotEmpty() && geo.spec().topOf(m.count) > geo.view`
        // (AlbumColLayer.kt:280): the column's own spec, over the Box that is
        // `pxSize(s.widthPx, geo.view)` tall under `geo.boxTop`.
        this.armScrub(x, y, cs, cgeo.boxTop, cgeo.view, cm.map, cgeo.spec().topOf(cm.count),
          'scrub arm (col):', (b: number): void => this.colJumpOf(cm, b, Date.now()));
        return false;
      }
      const hm = this.hubModelOf(top);
      const chrome = hm === null ? null : this.chromeOfHub(hm);
      if (hm === null || chrome === null) {
        return false;
      }
      const s = chrome.scale;
      const topPx = px(s.board.page_contentTop, s.ppu);
      const bottomPx = px(s.stdContentBottom, s.stdPpu);
      // The search page's viewport stops above the keyboard (`searchView`,
      // SearchField.kt:48), exactly as `applySearchSpecs` lays it out.
      const view = hm.set() instanceof SearchSet
        ? Math.max(0, Math.min(bottomPx, s.heightPx - this.imeBottom) - topPx)
        : bottomPx - topPx;
      const pn = hm.pane();
      const map = pn.map;
      // HubLayer.kt:635: a carded or scanning hub has no rows to scrub to.
      const count = hm.carded() || scanShown(hm.scanning, scanSongs(hm.generation, hm.songs()))
        ? 0 : (map === null ? 0 : map.count);
      // `geo.spec(m.role(p), view).topOf(count) > view` (HubLayer.kt:639).
      const spec = new RowSpec(hubPitch(hm.role(hm.pivot), s), view, Layout.above(s));
      this.armScrub(x, y, s, topPx, view, map, spec.topOf(count), 'scrub arm:',
        (b: number): void => this.hubJumpOf(hm, b, Date.now()));
      // `awaitFirstDown` is never consumed: the arbiter still sees the press.
      return false;
    }
    const scrub = this.scrub;
    if (scrub === null) {
      return false;
    }
    if (action === ACTION_MOVE) {
      const took = scrub.move(x, y - this.scrubTop);
      if (!scrub.live) {
        this.scrub = null;
      }
      return took;
    }
    if (action === ACTION_UP) {
      this.scrub = null;
      return scrub.up();
    }
    // A cancelled gesture is the original's `?: break`: no consume, `s?.up()`.
    this.scrub = null;
    scrub.cancel();
    return false;
  }

  /**
   * `hubJump(m, section, now)` (HubLayer.kt:204-208): a scrub bucket lands on the
   * section's row at once. `m.lists.getOrNull(m.pivot)?.toRow(row)` is
   * `m.pane().track.toRow(row)` here — the same substitution `hubJumpScroll` makes.
   */
  private hubJumpOf(hm: HubModel, section: number, now: number): void {
    const row = hm.jumpTo(section, now);
    if (row === null) {
      return;
    }
    const tr = hm.pane().track;
    tr.toRow(row);
    hm.poke();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'scrub jump: section=%{public}d row=%{public}d q=%{public}d max=%{public}d',
      section, row, tr.q, tr.max);
  }

  /** `rowTap`'s `onCut` on the hub (HubLayer.kt:569-573): a drag took the press. */
  private cutHubPress(): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm === null) {
      return;
    }
    const pn = hm.pane();
    pn.press.drop();
    pn.glow.off();
    hm.poke();
    this.dirty = true;
  }

  /**
   * `m.jump(it, now())` (AlbumColLayer.kt:285): a scrub bucket lands on the
   * column's row for that section.
   */
  private colJumpOf(cm: AlbumColModel, section: number, now: number): void {
    const ok = cm.jump(section, now);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'scrub jump (col): section=%{public}d ok=%{public}s q=%{public}d '
      + 'max=%{public}d', section, String(ok), cm.track.q, cm.track.max);
  }

  /**
   * One move sample for the now-playing layer, while its press is armed. The
   * arbiter stops feeding `onAt` once the finger leaves the tap radius
   * (Arbiter.kt:598), which would freeze a seek drag at that radius.
   */
  private npFeed(x: number, y: number, t: number): void {
    if (!this.npStarted) {
      return;
    }
    const stack = this.stack;
    const nt = this.npTouch;
    if (nt === null || stack === null || stack.top === null || !isNp(stack.top)) {
      return;
    }
    nt.at(x, y, t);
  }

  /**
   * The lift of the now-playing layer's own gesture: `NpTouch.tap` ends a running
   * seek with `seekUp` + `seek` (NowPlayingLayer.kt:105), anything else is the
   * layer's cancel.
   */
  private npLift(now: number): void {
    if (!this.npStarted) {
      return;
    }
    this.npStarted = false;
    const stack = this.stack;
    const nt = this.npTouch;
    if (nt === null || stack === null || stack.top === null || !isNp(stack.top)) {
      return;
    }
    if (this.npModel.seeking) {
      nt.tap(now);
    } else {
      nt.cancel(now);
    }
  }

  /**
   * `musicHost.npPan` (MusicHost.kt:947-976): the now-playing page's own drag,
   * as the shell's `Pan` for the arbiter.
   *
   * `begin` refuses the drag unless the page is at rest and the press did not
   * come from a screen edge (:949); a running seek is taken as-is (:950), so
   * the drag goes on moving it and the release commits; anything else locks
   * the artwork slide (:951-953), and `slideUp` decides at the lift whether
   * the slide skips or springs back (:965-973). The port's single flat half
   * (`npFlat`) is both `npArtHalf` and `npSeekHalf`, so one half serves the
   * slide and the seek alike.
   */
  private npPan(): Pan {
    return new NpPan(
      (x: number, downX: number): boolean => {
        const stack = this.stack;
        const arb = this.arbiter;
        const halves = this.npHalves;
        if (stack === null || stack.phase !== Phase.Rest
          || arb === null || arb.gesture.edge !== GestureEdge.None
          || halves.length === 0) {
          return false;
        }
        const m = this.npModel;
        if (m.seeking) {
          this.npPanTook = true;
          hilog.info(DOMAIN, TAG, 'np pan: took seek x=%{public}d', Math.round(x));
          return true;
        }
        // lock 记按下点（而不是越阈值时的 x），同一事件里的 drag(x) 会把前段补回来。
        const startU = halves[0].ux(downX);
        const ok = m.slideLock(startU);
        if (ok) {
          this.npPanTook = true;
          this.npDragX = startU;
          this.npDragT = Date.now();
          this.npDragVx = 0;
          hilog.info(DOMAIN, TAG, 'np pan: took slide x=%{public}d down=%{public}d', Math.round(x),
            Math.round(downX));
          this.redraw();
        }
        return ok;
      },
      (x: number): void => {
        const halves = this.npHalves;
        const m = this.npModel;
        if (halves.length === 0) {
          return;
        }
        const ux = halves[0].ux(x);
        if (m.seeking) {
          m.seekMove(halves[0].g, ux);
        } else {
          const now = Date.now();
          const dt = now - this.npDragT;
          if (dt > 0) {
            const inst = (ux - this.npDragX) / dt;
            this.npDragVx = this.npDragVx * 0.35 + inst * 0.65;
            this.npDragX = ux;
            this.npDragT = now;
          }
          m.slideDrag(ux, halves[0].g.s.w);
        }
      },
      (s: number): void => {
        const halves = this.npHalves;
        const m = this.npModel;
        this.npPanTook = false;
        if (halves.length === 0) {
          return;
        }
        if (m.seeking) {
          const ms = m.seekUp(halves[0].g, m.seekX);
          if (ms !== null) {
            const stack = this.stack;
            if (stack !== null && stack.phase === Phase.Rest
              && stack.top !== null && isNp(stack.top)) {
              this.npSeeks.seek(ms);
            }
          }
          return;
        }
        const d = s === Swipe.Left ? 1 : (s === Swipe.Right ? -1 : 0);
        const t = Date.now();
        // 手指停住后再抬：不把陈旧速度带进弹簧，避免松手猛地窜一下。
        const vx = (t - this.npDragT > 70) ? 0 : this.npDragVx;
        if (m.slideUpSmooth(t, d, halves[0].g.s.w, t * NP_NANOS_PER_MS, vx)) {
          const tr = this.transportOf();
          hilog.info(DOMAIN, TAG, 'np pan: skip d=%{public}d v=%{public}d', d, Math.round(vx * 1000));
          if (d > 0) {
            tr?.next();
          } else {
            tr?.prevTrack();
          }
        }
      },
      (): void => {
        this.npPanTook = false;
        this.npModel.cancelTouch();
      });
  }

  /** `deliver`: the gate's `pass` — the arbiter, exactly as `Modifier.arbiter` is fed. */
  private deliver(k: GateTouch): boolean {
    const a = this.arbiter;
    if (a === null || k.pointers.length === 0) {
      return false;
    }
    const p = k.pointers[0];
    const x = p.x;
    const y = p.y;
    const t = k.eventTime;
    // The volume HUD's layer answers the press before the arbiter does
    // (VolumeHost.kt:3352-3393): it takes the whole gesture unless `down`
    // passes, and while the HUD is up the bottom band's solo box swallows the
    // press that passes.
    const sv = this.stack;
    // The adjust overlay answers the press before the arbiter does, the way the
    // volume HUD does: it takes the whole gesture and its release is the HUD hit.
    // The field sheet's own HUD answers the press the same way the adjust overlay
    // does, and while it is up the sheet's own targets are gone (MusicHost.kt:2661).
    if (sv !== null && this.entryUp() && this.entryTouch(k.action, x, y)) {
      this.dirty = true;
      return true;
    }
    if (sv !== null && this.fieldHudUp() && this.fieldTouch(k.action, x, y)) {
      this.dirty = true;
      return true;
    }
    if (sv !== null && sv.overlay === this.rangeOver && this.rangeTouch(k.action, x, y)) {
      this.dirty = true;
      return true;
    }
    if (sv !== null && sv.overlay === this.volOverlay && this.volTouch(k.action, x, y)) {
      this.dirty = true;
      return true;
    }
    // `Modifier.edgeScrub` sits on a list Box at `PointerEventPass.Initial`, so it
    // reads every event before the arbiter does, and the arbiter only sees the
    // events the scrub did not consume.
    if (this.scrubTouch(k.action, x, y)) {
      // Arbiter.kt:657-665: a consumed change makes the arbiter `take(true)` — the
      // tap is cut, the list lets go — cancel its gesture and cancel the pan. The
      // port's one public way to end a live gesture is `cancel()`, which answers the
      // tap with `onCancel` where the original answers `onCut`; each page's own cut
      // runs first, so the row's ring and glow go at once.
      this.cutHubPress();
      this.cutRowPress();
      a.cancel();
      this.dirty = true;
      return true;
    }
    if (k.action === ACTION_DOWN) {
      this.touchX = x;
      this.touchY = y;
      // `swipeDownClose`'s own bookkeeping (MenuLayer.kt:180-190): where the press
      // started and how far above it the finger ever went. `colStarted` is the
      // column's `started` (AlbumColLayer.kt:221-222), reset by `onPress`.
      this.jumpX0 = x;
      this.jumpY0 = y;
      this.jumpLow = y;
      // `swipeDownClose` reads `top()` once, when the press lands (MenuLayer.kt:184),
      // and `scrolled()` again when it lifts.
      const jg0 = this.jumpGridOf();
      this.jumpAtTop = jg0 !== null && jg0.offset === 0;
      this.jumpSeq = this.jump.movedSeq;
      this.colStarted = false;
      // `sheetDrag` arms on every press that lands while a sheet is up: the
      // original's `pointerInput` covers the whole surface, panel and scrim alike
      // (MenuLayer.kt:141).
      const sd0 = this.stack;
      if (sd0 !== null && sd0.overlay === this.sheet) {
        this.sheetDrag = this.sheetDragOf(a.slop);
        this.sheetDrag.begin(x, y);
      }
      // `Launcher.kt:1334`: `turn = pivotTop != null || npOn`. The arbiter arms
      // the gesture inside `down`, so the flag is set here, per press. The home's
      // own Swipes has `turn = true` (Launcher.kt:1321).
      const sw = this.swipes;
      if (sw !== null) {
        const stack = this.stack;
        const top = stack === null ? null : stack.top;
        sw.turn = top === null || this.pivotModelOf(top) !== null
          || (top !== null && isNp(top));
      }
      // Arbiter.kt:486: a press lands a pending aim at once. The list answers the
      // offset; the host owns the track, so it writes it (see `hubAim`).
      const list = this.listAt(y);
      this.landAimOf(list);
      // `homeState.downAfter(d.position)` (Launcher.kt:1364, HomeHost.kt:499-507).
      this.qpDownAfter(x, y);
      a.down(x, y, t, this.toastAt(x, y, t) ? this.toastTap : this.tap, list);
    } else if (k.action === ACTION_MOVE) {
      this.touchX = x;
      this.touchY = y;
      if (y < this.jumpLow) {
        this.jumpLow = y;
      }
      // `swipeDownClose` walks every sample of every event (MenuLayer.kt:216-220);
      // this port has one sample per event, the event's own `y`.
      const sdm = this.sheetDrag;
      if (sdm !== null) {
        sdm.sample([y], x, y, true);
      }
      // The now-playing layer keeps reading the gesture after the arbiter drops
      // the tap (Arbiter.kt:598: `drop()` once the finger leaves the tap radius),
      // so a seek drag follows the finger all the way to the lift instead of
      // freezing at the radius.
      this.npFeed(x, y, t);
      a.move(x, y, t);
    } else if (k.action === ACTION_UP) {
      a.up(x, y, t, x === this.touchX && y === this.touchY);
      // The arbiter answers a drag's lift with nothing (its tap was dropped), so
      // the now-playing layer ends its own gesture here: a running seek commits
      // at the finger's last position, anything else is a plain cancel.
      this.npLift(Date.now());
      // The release sample goes through `onY` like any other, then the close test
      // runs, then `end` (MenuLayer.kt:221-229).
      const sdu = this.sheetDrag;
      if (sdu !== null) {
        sdu.sample([y], x, y, false);
        sdu.finish();
        this.sheetDrag = null;
      }
      // `swipeDownClose` (MenuLayer.kt:170-200) as `JumpGridOverlay` wires it
      // (JumpGrid.kt:418-429): a downward swipe that never scrolled the grid and
      // never went above where it started closes the overlay.
      const stack = this.stack;
      if (stack !== null && stack.overlay === this.jump) {
        const g = this.jumpGridOf();
        if (g !== null && this.jumpAtTop && g.offset === 0
          && this.jump.movedSeq <= this.jumpSeq
          && this.jumpY0 - this.jumpLow <= a.slop.slop
          && a.slop.swipeDownOf(x - this.jumpX0, y - this.jumpY0) === Swipe.Down) {
          const jt = this.jumpTouch;
          if (jt !== null) {
            jt.halt();
          }
          stack.close();
          hilog.info(DOMAIN, TAG, 'jump swipe close: dx=%{public}d dy=%{public}d',
            x - this.jumpX0, y - this.jumpY0);
        }
      }
    } else if (k.action === ACTION_CANCEL) {
      a.cancel();
      // A cancelled gesture ends the now-playing layer's press, a running seek
      // with it: no lift will come, so the seek must not stay armed.
      if (this.npStarted) {
        this.npStarted = false;
        const nt = this.npTouch;
        if (nt !== null) {
          nt.cancel(t);
        }
        this.npModel.seekCancel();
      }
      // A cancelled gesture is the original's early break: no close test, but the
      // `finally` still runs `end` (MenuLayer.kt:227-229).
      const sdc = this.sheetDrag;
      if (sdc !== null) {
        sdc.finish();
        this.sheetDrag = null;
      }
    }
    this.dirty = true;
    return true;
  }

  private onKey(e: KeyEvent): void {
    const action = e.type === KeyType.Down ? KEY_ACTION_DOWN : KEY_ACTION_UP;
    const now = Date.now();
    this.saverActivityAt = now;
    // IdleClock.key: a key stamps the clock and resets `spent`; a held key
    // keeps the idle return held until it goes up.
    this.idleLast = now;
    this.idleSpent = false;
    if (action === KEY_ACTION_DOWN) {
      this.idleKeys.add(e.keyCode);
    } else {
      this.idleKeys.delete(e.keyCode);
    }
    if (action === KEY_ACTION_DOWN && this.saverVisible) {
      this.wakeSaver(now);
      return;
    }
    const k = new GateKey(action, e.keyCode, now, 0);
    this.gate.key(k, (ev: GateKey): boolean => {
      if (ev.keyCode === KEYCODE_BACK) {
        if (ev.action !== KEY_ACTION_DOWN) {
          return true;
        }
        // `BackHandler(enabled = q.open)` (SearchField.kt:93) comes before the
        // page's own back: an open field spends the press.
        return this.closeSearchField() ? true : this.backFromPage();
      }
      // Media / volume keys need a session; M1 has none, so they are not consumed.
      return false;
    });
  }

  /** `at`: the press landed; decide what it is on. */
  private at(x: number, y: number, now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    this.pressAt = now;
    // The jump overlay sits above the page (`BlockBelow(a, layer)`, JumpGrid.kt:200),
    // so it answers the press and nothing under it does.
    if (stack.overlay === this.jump) {
      this.atJump(x, y, now);
      return;
    }
    // A sheet is above the page the same way (MenuLayer.kt:121 `BlockBelow`).
    if (stack.overlay === this.sheet) {
      this.atSheet(x, y, now);
      return;
    }
    // The artist page's taps arm once per press — `started` (ArtistLayer.kt:228,
    // :272, reset by `onPress`). The arbiter asks `onAt` again for every move
    // inside the slop, and a second `listDown` would overwrite the rings'
    // `wasOnRings` with the pressed state, so the rings never come back.
    if (stack.top !== null && this.artistModelOf(stack.top) !== null) {
      if (this.artistStarted) {
        return;
      }
      this.artistStarted = true;
    }
    // The track row is re-derived by this press; a press that answers no row must
    // not leave the last one's `r` behind for `tapNow`.
    this.pressedRow = -1;
    this.pressedListRow = -1;
    this.pressedPlayRow = -1;
    this.pressedQueueRow = -1;
    this.pressedAlbumRow = -1;
    this.pressedArtistRing = -1;
    this.pressedArtistRow = -1;
    this.pressedArtistPivot = -1;
    this.pressedSettingsPivot = -1;
    this.settingsRowTap = null;
    this.eqRowTap = null;
    this.pressedEqPivot = -1;
    this.pressedHeader = false;
    const top = stack.top;
    if (top === null) {
      this.atHome(x, y, now);
      return;
    }
    if (isNp(top)) {
      const t = this.npTouch;
      if (t !== null) {
        // The arbiter asks `onAt` again for every move inside the slop, and
        // `NpTouch.press()` arms the next `at` as a fresh `down`: asked per move,
        // a seek drag would re-press at every sample instead of moving the seek
        // position, and the page would look stuck until the finger lifted.
        if (!this.npStarted) {
          this.npStarted = true;
          t.press();
        }
        t.at(x, y, now);
      }
      return;
    }
    // `watch` (HubLayer.kt:641-651): a search page whose field is open shuts it on
    // any press that is not on the query row — the title band, the pivot strip and
    // the blank under the list all count, and the row hit test further down never
    // sees those. The press itself still goes on to do what it landed on.
    const shm = this.searchHubOf();
    const ps = this.pageScale;
    if (shm !== null && ps !== null) {
      const sq = shm.search();
      if (sq !== null && sq.open && !this.onQueryRow(shm, px(ps.board.page_contentTop, ps.ppu), y)) {
        this.blurSearchField(shm);
        hilog.info(DOMAIN, TAG, 'search blur (watch): y=%{public}d', Math.round(y));
      }
    }
    // `PageChrome`'s title box (Chrome.kt:305): `headerWins` is false, so the title
    // answers the press before the pivot strip, the rings and the list under it.
    // The original composes that box only while the layer is live: `onHeader` is
    // `if (live) onBack else null` (RowsLayer.kt:256, HubLayer.kt:654,
    // ArtistLayer.kt:395, AlbumLayer.kt:417, ListPaneLayer.kt:247) and the box is
    // `if (onHeader != null && !headerWins) Box(... tapTarget ...)` (Chrome.kt:305-307),
    // so a press that lands while the page is not live has no title target at all.
    const head = this.chromeOfTop(top);
    if (head !== null) {
      const box = head.headerBox();
      const inTitle = x >= box.x0 && x <= box.x1 && y >= box.y0 && y <= box.y1;
      if (inTitle && this.pageLive(top)) {
        this.pressedHeader = true;
        // `PageChrome`'s `onPress` (Chrome.kt:296): the title lights under the
        // finger until it lifts.
        head.press(Chrome.HEADER);
        this.dirty = true;
        return;
      }
    }
    // Settings page: `PageChrome`'s pivot boxes (Chrome.kt:306) answer the press
    // before the rows do; under the strip the press lands on a row.
    const se = this.settingsModelOf(top);
    if (se !== null) {
      const chrome = this.settingsChrome;
      if (chrome !== null) {
        for (let i = 0; i < chrome.count; i++) {
          const box = chrome.pivotBox(i);
          if (x >= box.x0 && x <= box.x1 && y >= box.y0 && y <= box.y1) {
            this.pressedSettingsPivot = i;
            // `PageChrome`'s `onPress` (Chrome.kt:296): the label lights under
            // the finger until it lifts.
            chrome.press(i);
            this.dirty = true;
            return;
          }
        }
      }
      // `rowTap`'s `onAt` (RowsLayer.kt:194-204): the row under the finger takes
      // focus and its press lights, and a running aim is cut. The host's own hit
      // test still decides which row's target the press reaches: the layer's
      // `rowAt` has no band, so a press outside the rows would fall back to `i`.
      const r = this.settingsRowAt(se, y);
      if (r >= 0 && this.settingsLive(se)) {
        const layer = this.settingsLayerFor(se);
        if (layer !== null) {
          const tap: Tap = layer.rowTap(r);
          this.settingsRowTap = tap;
          // `tapTarget` hands the row's target to the arbiter, which presses before
          // it asks where the finger is (RowsLayer.kt:229).
          tap.onPress();
          const where: ((x: number, y: number) => void) | null = tap.onAt;
          if (where !== null) {
            where(x, y);
          }
          this.dirty = true;
          const rows: SettingRow[] = se.rows(se.pivot);
          hilog.info(DOMAIN, TAG, 'settings press: row=%{public}d key=%{public}s', r,
            r < rows.length ? rows[r].key : 'none');
        }
      }
      return;
    }
    // EQ page: `PageChrome`'s pivot boxes (Chrome.kt:306) answer the press before the
    // rows do; under the strip the press lands on a row.
    const eq = this.eqModelOf(top);
    if (eq !== null) {
      const chrome = this.eqChrome;
      if (chrome !== null) {
        for (let i = 0; i < chrome.count; i++) {
          const box = chrome.pivotBox(i);
          if (x >= box.x0 && x <= box.x1 && y >= box.y0 && y <= box.y1) {
            this.pressedEqPivot = i;
            // `PageChrome`'s `onPress` (Chrome.kt:296): the label lights under
            // the finger until it lifts.
            chrome.press(i);
            this.dirty = true;
            return;
          }
        }
      }
      // `rowTap`'s `onAt` (RowsLayer.kt:194-204), the same press the settings page's
      // rows answer — the row under the finger takes focus and its press lights, and
      // a running aim is cut. The hit test is logged whether or not it found a row.
      const r = this.eqRowAt(eq, y);
      hilog.info(DOMAIN, TAG, 'eq press: y=%{public}d row=%{public}d', Math.round(y), r);
      if (r >= 0 && this.eqLive(eq)) {
        const layer = this.eqLayerFor(eq);
        if (layer !== null) {
          const tap: Tap = layer.rowTap(r);
          this.eqRowTap = tap;
          // `tapTarget` hands the row's target to the arbiter, which presses before
          // it asks where the finger is (RowsLayer.kt:229).
          tap.onPress();
          const where: ((x: number, y: number) => void) | null = tap.onAt;
          if (where !== null) {
            where(x, y);
          }
          this.dirty = true;
        }
      }
      return;
    }
    // Playlists page: its rows answer the same press/down fix-up as the hub
    // (`PlaylistsLayer` hands `PlaylistRows`' pane to the same list touch).
    const pl = this.playlistsModelOf(top);
    if (pl !== null) {
      this.atPlaylists(pl, y, now);
      return;
    }
    // List page: `listRowTap`'s `onAt` (ListPaneLayer.kt:190-206): the row under
    // the finger takes focus and arms its ring; a press in the margin starts
    // nothing.
    const lv = this.listViewModelOf(top);
    if (lv !== null) {
      this.atListView(lv, y, now);
      return;
    }
    // Queue page: `QueueLayer`'s `onTap`/`onDown` ride `ListPaneLayer`, so the row
    // under the finger takes focus and arms its ring exactly as a list page's do.
    const qv = this.queueModelOf(top);
    if (qv !== null) {
      this.atQueue(qv, y, now);
      return;
    }
    // Album page: `rowTap`'s `onAt` (AlbumLayer.kt:282-295) — the row under the
    // finger takes focus, the rings give it up, and its ring and glow arm.
    const al = this.albumModelOf(top);
    if (al !== null) {
      this.atAlbum(al, x, y, now);
      return;
    }
    // Artist page: `PageChrome`'s pivot boxes (Chrome.kt:306) sit over the page,
    // so the strip answers the press before `ringTap`'s band and the list do.
    const ar = this.artistModelOf(top);
    if (ar !== null) {
      const chrome = this.artistChrome;
      if (chrome !== null) {
        for (let i = 0; i < chrome.count; i++) {
          const box = chrome.pivotBox(i);
          if (x >= box.x0 && x <= box.x1 && y >= box.y0 && y <= box.y1) {
            this.pressedArtistPivot = i;
            // `PageChrome`'s `onPress` (Chrome.kt:296): the label lights under
            // the finger until it lifts.
            chrome.press(i);
            this.dirty = true;
            return;
          }
        }
      }
      this.atArtist(ar, x, y, now);
      return;
    }
    // Album-column page: `rowTap`'s `onAt` (AlbumColLayer.kt:261-273) — the
    // press arms once, the row under the finger takes focus, its ring and press
    // arm.
    const cm = this.colModelOf(top);
    if (cm !== null) {
      this.atCol(cm, x, y, now);
      return;
    }
    // Hub page with nothing in the library: the invitation owns every press.
    if (this.lib !== null && this.lib.isEmpty()) {
      const s = this.pageScale;
      const box = s === null ? null : this.guideButton(s);
      this.pressedGuide = box !== null && x >= box.x0 && x <= box.x1
        && y >= box.y0 && y <= box.y1;
      this.pressedPivot = -1;
      this.pressedCell = -1;
      this.pressedItem = -1;
      return;
    }
    // Hub page: pivot strip → row hit test.
    const hm = this.hubModelOf(top);
    // `types.chrome(m)` (MusicPages.kt:208): a search page answers its own strip,
    // so its three pivots are the ones a press can select.
    const hubChrome = hm === null ? this.hubChrome : this.chromeOfHub(hm);
    if (hubChrome !== null) {
      const pivotCount = hm === null ? this.hubState.panes.length : hm.panes().length;
      for (let i = 0; i < pivotCount; i++) {
        const box = hubChrome.pivotBox(i);
        if (x >= box.x0 && x <= box.x1 && y >= box.y0 && y <= box.y1) {
          this.pressedPivot = i;
          this.pressedCell = -1;
          this.pressedItem = -1;
          // `PageChrome`'s `onPress` (Chrome.kt:296): the label lights under the
          // finger until it lifts.
          hubChrome.press(i);
          return;
        }
      }
      // row hit test: `rowTapAt` (Arbiter.kt:414-420) over the showing pane's
      // track — the row is the one whose band holds `y - top + q`, which is the
      // same geometry `restRows` paints with.
      if (hm !== null) {
        const pn = hm.pane();
        const map = pn.map;
        if (map !== null) {
          const s = hubChrome.scale;
          const ppu = s.ppu;
          const topPx = px(s.board.page_contentTop, ppu);
          const bottomPx = px(s.stdContentBottom, s.stdPpu);
          const local = y - topPx;
          if (local >= 0 && local < bottomPx - topPx) {
            // `rowTapAt` adds the list's overscroll: the rows on screen sit at
            // `rowY - q - over`, so the band a press lands in moves with it.
            const over = hm.overOf(hm.pivot);
            const r = pn.track.rowAt(Math.floor(local + over) + pn.track.q);
            if (r >= 0 && r < map.count) {
              // HubLayer.kt:608: a press on any row but the query row closes the
              // field — the rows are what the finger came for.
              const sq = hm.search();
              if (sq !== null && sq.open && pn.cell(r, 0) !== QUERY_CELL) {
                this.blurSearchField(hm);
              }
              const rowY = topPx + pn.track.topOf(r) - pn.track.q - over;
              // HubLayer.kt:612-613: only a grid row has columns. A lead row — the
              // query cell, a letter header — is one full-width cell, so its column
              // is 0 whatever `map.cols` says; reading the grid there would put the
              // press in a column the row does not have.
              const gridRow = hm.gridRow(hm.pivot, r);
              // The column is the inverse of the layout `drawGridRow` paints, so it
              // reads the same `HubGrid` the painter does instead of its own formula.
              const grid = new HubGrid(s);
              let col = 0;
              if (gridRow) {
                col = grid.colAt(x);
                if (col < 0) {
                  // In the gap between two tiles: nothing to press.
                  this.pressedPivot = -1;
                  this.pressedCell = -1;
                  this.pressedItem = -1;
                  return;
                }
              }
              // HubLayer.kt:614-615: the cell has to exist, a grid row only answers
              // inside its cell height (tile + caption band, `tileCellH` = 89u of the
              // 101u pitch — the 12u between two rows presses nothing), and a folder
              // label row never answers at all.
              const inside = col < map.cells(r)
                && (!gridRow || y - rowY < grid.cellH)
                && !hm.onLabel(hm.pivot, r);
              // `indexAt` answers the data row, or -1 for a letter header, a lead
              // cell and an empty cell alike — all of which are not rows to play.
              this.pressedPivot = -1;
              this.pressedCell = inside ? map.indexAt(r, col) : -1;
              this.pressedRow = inside ? r : -1;
              this.pressedItem = -1;
              // HubLayer.kt:615-617: a press inside a real cell takes focus with
              // it, so the tile under the finger wears the focus ring until the
              // press ends.
              if (inside) {
                pn.focusDown(r, col, now);
                // HubLayer.kt:618-626: a press inside a real cell arms the press
                // ring. A collection row's play ring is armed only when the finger
                // landed near it (`d + d <= rowPlayRing`); every other item row
                // starts the glow instead. Grid rows always take the ring slot.
                const model = gridRow ? null : hm.rowModel(hm.pivot, r);
                const d = Math.abs(x / s.ppu - Tok.rowPlayRingX);
                pn.ring = hubCollection(hm.role(hm.pivot)) && model !== null && model.ring
                  && d + d <= Tok.rowPlayRing;
                if (gridRow || (model !== null && model.kind === RowKind.Item)) {
                  pn.press.down(pn.item(r, col), now);
                  if (model !== null && model.kind === RowKind.Item && !pn.ring) {
                    pn.glow.arm(r, now);
                  }
                }
                pn.down = r;
                pn.downCol = col;
                hilog.info(DOMAIN, TAG, 'hub press: r=%{public}d col=%{public}d ring=%{public}s '
                  + 'd=%{public}s item=%{public}d kind=%{public}d',
                  r, col, String(pn.ring), d.toFixed(1), pn.item(r, col),
                  model === null ? -1 : model.kind);
              }
              return;
            }
          }
        }
      }
    }
    this.pressedPivot = -1;
    this.pressedCell = -1;
    this.pressedItem = -1;
  }

  private atHome(x: number, y: number, now: number): void {
    const geo = this.homeGeo;
    const menu = this.homeMenu;
    if (geo === null || menu === null) {
      return;
    }
    const l: QpLayout | null = this.qpLayout;
    const stack = this.stack;
    const rest: boolean = stack !== null && stack.phase === Phase.Rest;
    // The press is re-derived on every `onAt`, so a box this press no longer
    // lands on must not leave the last one's flag behind for `tapNow`.
    this.pressedPeek = false;
    this.pressedBack = false;
    this.pressedItem = -1;
    this.pressedRing = false;
    // `homeLive = atHome && rest && !pan.front` (HomeHost.kt:754) and
    // `frontLive = atHome && rest && pan.front` (:755). In front the menu is dead
    // and the panel answers with its own boxes: one tap box per tile
    // (Quickplay.kt:782) and the `back` box under them (Quickplay.kt:786).
    if (this.qpPan.front) {
      const was: number = this.pressedTile;
      this.pressedTile = -1;
      if (l !== null && rest && !this.qpWaiting()) {
        // The boxes are `pxAt(l.rect(i, 0L))` (Quickplay.kt:782) inside the
        // scrolling item, so they ride the list's own offset; the panel in front
        // is drawn at the identity (t = 1), which makes that offset `qpOff`.
        // Quickplay.kt:782: `if (live && !st.waiting)` — a panel that is still
        // waiting for its data mounts no tap box at all.
        const off: number = this.qpOffOf(l);
        for (let i = 0; i < l.tiles.tiles.length; i++) {
          const r: Edges = l.rect(i, off);
          if (x >= r.x0 && x <= r.x1 && y >= r.y0 && y <= r.y1) {
            this.pressedTile = i;
            // A move that stays on the same tile does not press it again; the
            // original's tap box answers one press per finger.
            if (i !== was) {
              this.qpPress.down(i, now);
              // Quickplay.kt:743-747: `onPress = { st.down(i, now()); onPress(l.tiles[i]); poke() }`
              // — the press asks the source to hold the tile's tracks at once.
              this.askQpTile(l.tiles.tiles[i]);
              this.dirty = true;
            }
            return;
          }
        }
      }
      // Quickplay.kt:748-752: a press that leaves its tile's tap box is vetoed and
      // the ring goes out. The port re-asks `atHome` for every move inside the
      // slop, so the veto is the press landing somewhere that is not a tile.
      if (was >= 0) {
        this.qpPress.cancel(now);
        this.vetoQp();
        this.dirty = true;
      }
      if (l !== null && rest) {
        const b: Edges = menuPeek(geo.s, l.panelPx);
        if (x >= b.x0 && x <= b.x1 && y >= b.y0 && y <= b.y1) {
          this.pressedBack = true;
        }
      }
      return;
    }
    const ring = geo.ringHit();
    if (x >= ring.x0 && x <= ring.x1 && y >= ring.y0 && y <= ring.y1) {
      this.pressedRing = true;
      menu.ringDown(now);
      return;
    }
    for (let i = 0; i < this.homeKeys.length; i++) {
      const r = geo.itemHit(i);
      if (x >= r.x0 && x <= r.x1 && y >= r.y0 && y <= r.y1) {
        this.pressedItem = i;
        menu.down(i, now);
        return;
      }
    }
    // HomeHost.kt:822: the peeked panel is one strip at layer PEEK — under the
    // menu, so it is tested last — and its only answer is `state.show(true)`.
    if (l !== null && rest) {
      const p: Edges = peekHit(geo.s);
      if (x >= p.x0 && x <= p.x1 && y >= p.y0 && y <= p.y1) {
        this.pressedPeek = true;
      }
    }
  }

  private tapNow(now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    if (stack.overlay === this.jump) {
      this.tapJump(now);
      return;
    }
    if (stack.overlay === this.sheet) {
      this.tapSheet(now);
      return;
    }
    stack.touch();
    const top = stack.top;
    if (top === null) {
      const menu = this.homeMenu;
      const item = this.pressedItem;
      const ring = this.pressedRing;
      const peek = this.pressedPeek;
      const back = this.pressedBack;
      const tile = this.pressedTile;
      this.pressedItem = -1;
      this.pressedRing = false;
      this.pressedPeek = false;
      this.pressedBack = false;
      this.pressedTile = -1;
      // The menu's taps are mounted only while the menu is live (`homeLive`), so
      // a panel in front never flashes a row or the ring.
      if (menu !== null && !this.qpPan.front) {
        menu.tap(now);
      }
      if (back) {
        this.qpShow(false);
        return;
      }
      if (peek) {
        this.qpShow(true);
        return;
      }
      if (ring) {
        // `onRing` (HomeHost.kt:730): `host.playOpen(npOpenForm(true, false))
        // { shuffleLibrary(it) }` — the page opens first, then the library
        // shuffles, so the ring works over a machine with nothing loaded.
        this.playOpen(npOpenForm(true, false), (): void => {}, (): boolean => this.shuffleLibrary());
        return;
      }
      if (item >= 0) {
        this.openHomeItem(item);
        return;
      }
      // Quickplay.kt:753-760: the tap has to be the tile that is still pressed,
      // and a tile that is not fully on screen aims the list at it.
      if (tile >= 0 && this.qpPress.tap(tile, now)) {
        const l: QpLayout | null = this.qpLayout;
        if (l !== null) {
          this.qpScroll.into(l, this.qpPosOf(l));
        }
        this.tapQpTile(tile);
      } else if (tile >= 0) {
        // Quickplay.kt:758: `else { onVeto() }` — the tile the tap landed on is
        // not the one that is pressed, so the ask goes.
        this.vetoQp();
      }
      return;
    }
    if (isNp(top)) {
      const t = this.npTouch;
      if (t !== null) {
        t.tap(now);
      }
      this.dirty = true;
      return;
    }
    // `PageChrome`'s title tap (Chrome.kt:296-304): lift, act, settle, tick. Every
    // page layer passes `onHeader = if (live) onBack else null` (HubLayer.kt:654,
    // ArtistLayer.kt:395, AlbumLayer.kt:417, ListPaneLayer.kt:247), and `onBack`
    // is `stack.back(popKind)` (MusicHost.kt:2096-2098).
    if (this.pressedHeader) {
      this.pressedHeader = false;
      const head = this.chromeOfTop(top);
      if (head !== null) {
        head.lift();
        if (this.pageLive(top)) {
          this.backFromPage();
        }
        head.settle();
        // `leavesLit`: the settings layer passes the host's `{ stack.moving }`
        // (MusicHost.kt:2367) and so does the EQ layer (MusicHost.kt:2386); every
        // other layer keeps `PageChrome`'s default `{ false }` (Chrome.kt:299).
        head.tick(now, (this.settingsModelOf(top) !== null || this.eqModelOf(top) !== null)
          && stack.moving);
      }
      this.dirty = true;
      return;
    }
    // Settings page: `PageChrome`'s pivot tap (Chrome.kt:296-304) switches the
    // pivot through `settingsSwitch` (SettingsLayer.kt:26) while the page is live
    // (RowsLayer.kt:256: `onPivot = { if (live) settingsSwitch(m, chrome, it, now()) }`);
    // a tap that landed on a row goes to `rowTap`'s `onTap` (RowsLayer.kt:189-192).
    const se = this.settingsModelOf(top);
    if (se !== null) {
      if (this.pressedSettingsPivot >= 0) {
        const to = this.pressedSettingsPivot;
        this.pressedSettingsPivot = -1;
        const chrome = this.settingsChrome;
        if (chrome !== null) {
          // Lift, act, settle, tick: the strip slide and the model's own switch
          // start inside `pivotSwitch`, so `settle` captures the transition the
          // label stays lit through.
          chrome.lift();
          if (this.settingsLive(se)) {
            this.pivotSwitch(se, chrome, to, now);
          }
          chrome.settle();
          chrome.tick(now, false);
        }
        this.dirty = true;
      } else if (this.settingsRowTap !== null) {
        // `rowTap`'s `onTap` (RowsLayer.kt:189-192): the model answers the row the
        // press landed on, and the host's `onTap` (MusicHost.kt:2365) runs
        // `settingsTap` and drops the glow when it acted.
        const tap: Tap = this.settingsRowTap;
        const layer: RowsLayer<SettingRow, SettingLook> | null = this.settingsLayer;
        this.settingsRowTap = null;
        if (layer !== null) {
          // `live` is the layer's own field, which the original re-reads the way a
          // recomposition re-reads the parameter (RowsLayer.kt:91).
          layer.live = this.settingsLive(se);
        }
        tap.onTap();
        this.dirty = true;
      }
      return;
    }
    // EQ page: `PageChrome`'s pivot tap (Chrome.kt:296-304) switches the pivot
    // through `settingsSwitch` (SettingsLayer.kt:26) while the page is live
    // (RowsLayer.kt:256: `onPivot = { if (live) settingsSwitch(m, chrome, it, now()) }`);
    // a tap that landed on a row goes to `rowTap`'s `onTap` (RowsLayer.kt:189-192).
    const eq = this.eqModelOf(top);
    if (eq !== null) {
      if (this.pressedEqPivot >= 0) {
        const to = this.pressedEqPivot;
        this.pressedEqPivot = -1;
        const chrome = this.eqChrome;
        if (chrome !== null) {
          // Lift, act, settle, tick: the strip slide and the model's own switch
          // start inside `pivotSwitch`, so `settle` captures the transition the
          // label stays lit through.
          chrome.lift();
          if (this.eqLive(eq)) {
            this.pivotSwitch(eq, chrome, to, now);
          }
          chrome.settle();
          chrome.tick(now, false);
        }
        this.dirty = true;
      } else if (this.eqRowTap !== null) {
        // `rowTap`'s `onTap` (RowsLayer.kt:189-192): the model answers the row the
        // press landed on, and the host's `onTap` (MusicHost.kt:2384) runs `eqTap`
        // and drops the glow when it acted.
        const tap: Tap = this.eqRowTap;
        const layer: RowsLayer<EqLine, EqLook> | null = this.eqLayer;
        this.eqRowTap = null;
        if (layer !== null) {
          // `live` is the layer's own field, which the original re-reads the way a
          // recomposition re-reads the parameter (RowsLayer.kt:91).
          layer.live = this.eqLive(eq);
        }
        tap.onTap();
        this.dirty = true;
      }
      return;
    }
    // List page: `listRowTap`'s `onTap` (ListPaneLayer.kt:166-171).
    const lv = this.listViewModelOf(top);
    if (lv !== null) {
      this.tapListView(lv, now);
      return;
    }
    // Queue page: `QueueLayer`'s `onTap` — now playing is pushed and its block
    // plays the queue slot the tap named.
    const qv = this.queueModelOf(top);
    if (qv !== null) {
      this.tapQueue(qv, now);
      return;
    }
    // Playlists page: `PlaylistRows.act` decides between now playing, play and
    // opening the empty collection's list page.
    const pl = this.playlistsModelOf(top);
    if (pl !== null) {
      this.tapPlaylists(pl, now);
      return;
    }
    // Album page: `rowTap`'s `onTap` (AlbumLayer.kt:257-270) — the ring flashes,
    // the list aims at the row and the tap plays it from there.
    const al = this.albumModelOf(top);
    if (al !== null) {
      this.tapAlbum(al, now);
      return;
    }
    // Artist page: `PageChrome`'s tap (Chrome.kt:296-304) switches the pivot;
    // otherwise `ringTap`'s `onTap` (ArtistLayer.kt:240-246) and `rowTap`'s
    // `onTap` (ArtistLayer.kt:287-303) — a ring flashes and acts, a row flashes,
    // aims and opens an album / plays a song; a refused tap takes the light back.
    const ar = this.artistModelOf(top);
    if (ar !== null) {
      if (this.pressedArtistPivot >= 0) {
        const to = this.pressedArtistPivot;
        this.pressedArtistPivot = -1;
        const chrome = this.artistChrome;
        if (chrome !== null) {
          // Lift, act, settle, tick: the strip slide and the model's own switch
          // start inside `pivotSwitch`, so `settle` captures the transition the
          // label stays lit through.
          chrome.lift();
          this.pivotSwitch(ar, chrome, to, now);
          chrome.settle();
          chrome.tick(now, false);
        }
        this.dirty = true;
        return;
      }
      this.tapArtist(ar, now);
      return;
    }
    // Album-column page: `rowTap`'s `onTap` (AlbumColLayer.kt:235-250).
    const cm = this.colModelOf(top);
    if (cm !== null) {
      this.tapCol(cm, now);
      return;
    }
    // Hub page with an empty library: only the invitation's button acts.
    if (this.lib !== null && this.lib.isEmpty()) {
      const go: boolean = this.pressedGuide;
      this.pressedGuide = false;
      this.pressedPivot = -1;
      this.pressedCell = -1;
      this.pressedItem = -1;
      if (go) {
        this.importAudio();
      }
      this.dirty = true;
      return;
    }
    // Hub page: pivot → switch; row → play that row's tracks.
    if (this.pressedPivot >= 0) {
      const to = this.pressedPivot;
      this.pressedPivot = -1;
      this.pressedCell = -1;
      this.pressedItem = -1;
      const hm = this.hubModelOf(top);
      const chrome = hm === null ? this.hubChrome : this.chromeOfHub(hm);
      if (hm !== null) {
        // `PageChrome`'s tap (Chrome.kt:296-304): lift, act, settle, tick. The
        // strip slide and the model's own switch start inside `pivotSwitch`, so
        // `settle` captures the transition the label stays lit through.
        if (chrome !== null) {
          chrome.lift();
        }
        this.pivotSwitch(hm, chrome, to, now);
        if (chrome !== null) {
          chrome.settle();
          chrome.tick(now, false);
        }
        this.dirty = true;
      }
      return;
    }
    const cell = this.pressedCell;
    const trackRow = this.pressedRow;
    this.pressedPivot = -1;
    this.pressedCell = -1;
    this.pressedRow = -1;
    this.pressedItem = -1;
    if (trackRow >= 0) {
      // HubLayer.kt:577: a tapped row is brought fully into view before it acts. The
      // original asks from `rowTap(r)`'s `onTap`, which every row that answers a
      // press has — the port's `inside` is that test, so the aim does not wait for a
      // data row to come back.
      const hm = this.hubModelOf(top);
      if (hm !== null) {
        // HubLayer.kt:576: the ring the finger held flashes once it is activated.
        hm.pane().press.tap(now);
        const tr = hm.pane().track;
        // `t.rowHeight(r)` is `RowTrack.rowHeight` = `topOf(i + 1) - topOf(i)`
        // (Arbiter.kt:117), so a grid row aims with its row band and not with the
        // tile's own `cellH`.
        const extent = tr.topOf(trackRow + 1) - tr.topOf(trackRow);
        hm.aimTo(hubScrollInto(tr.topOf(trackRow), extent, tr.q, tr.view));
      }
    }
    if (trackRow >= 0) {
      const hm = this.hubModelOf(top);
      if (hm !== null) {
        // HubLayer.kt:577-586: the tap resolves through the pivot's own `act`,
        // so a sentinel row (now playing, an empty favorites or playlist) opens
        // its page instead of trying to play a listing that has no rows.
        const pn = hm.pane();
        const act = hm.act(hm.pivot, trackRow, pn.downCol, pn.ring);
        if (act.kind === HubActKind.OpenList && act.target !== null) {
          this.pushList(act.target, trackRow);
        } else if (act.kind === HubActKind.NowPlaying) {
          this.openNp();
        } else if (act.kind === HubActKind.Jump) {
          // A letter tile opens the jump grid on that letter (MusicPages.kt:226-231).
          this.openJump(hm, act.letter);
        } else if (act.kind === HubActKind.Query) {
          // HubLayer.kt:582 — `HubAct.Query -> m.openField()`; the host's invisible
          // field takes the focus the model only records.
          this.openSearchField(hm);
        } else if (act.kind === HubActKind.Play && act.listing !== null) {
          // HubLayer.kt:580 + Hub.kt:1048 — `play(act)` plays the listing the act
          // names, from the row's own index (`-1` is "from the top"): a search
          // page's song row plays the search listing, not the whole library. A
          // refused play takes the activation back (HubLayer.kt:548).
          const pr = pn.row(pn.cell(trackRow, pn.downCol));
          const ok = this.playListingAt(act.listing, act.index < 0 ? 0 : act.index,
            pr === null ? 'listing' : pr.title);
          if (!ok) {
            pn.press.untap(now);
          }
        } else if (act.kind === HubActKind.Album && cell >= 0) {
          // HubLayer.kt:583: an album cell opens the album page, not playback.
          const row = pn.row(cell);
          if (row !== null) {
            this.pushAlbum(row, trackRow, true);
          }
        } else if (act.kind === HubActKind.Artist) {
          // HubLayer.kt:584: an artist row opens the artist page, and the hub's
          // own cover for that row — its first album — is the thumb the push
          // morphs.
          const row = pn.row(pn.cell(trackRow, 0));
          if (row !== null) {
            const thumb = pn.firsts.get(row.id);
            this.pushArtist(row, trackRow, thumb === undefined ? -1 : thumb);
          }
        } else if (cell >= 0) {
          // Every other kind keeps the M2 route: the row plays what it names.
          const row = pn.row(cell);
          if (row !== null) {
            this.routeHubRow(row);
          }
        }
      }
    }
    this.dirty = true;
  }

  // ------------------------------------------------------------- sheet overlay

  /**
   * `openMusic(t)` — MusicHost.kt:2000-2030, reduced to what this port has.
   *
   * The host asks for three things before it opens: the page is at rest, no
   * overlay is up, and the target has at least one word. Then it computes the
   * pinned bit, the delete offer and the two "go to" bits. This port has no app
   * delete offer (`delete` is false); writable playlist rows offer rename;
   * the pinned bit and the two "go to" bits are read from the library the same way
   * the original reads them.
   */
  private openSheet(t: SheetTarget): boolean {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return false;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null || sheetItems(t, false).length === 0) {
      return false;
    }
    const lib = this.lib;
    const view = lib === null ? null : lib.viewAt(t.generation);
    // `val pinned = t.pin?.let { s.library.viewAt(t.generation).pinned(it, t.id) } == true`
    // (MusicHost.kt:2011): the view answers, not the target's own `pinned` field.
    const pinKind = t.pin;
    const pinned: boolean = view !== null && pinKind !== null && view.pinned(pinKind, t.id);
    let goArtist = false;
    let goAlbum = true;
    const track = t.track;
    if (view !== null && track !== null
      && (t.kind === SheetKind.Song || t.kind === SheetKind.Entry)) {
      // `goes` (MusicHost.kt:2021-2023): the track's album, and whether any of its
      // artists is a row the artists listing can show (`artistRows`, SheetActs.kt:196).
      const ids = view.trackIds(track);
      goAlbum = ids !== null && ids.album !== null;
      if (ids !== null) {
        for (let i = 0; i < ids.artists.length; i++) {
          const at = view.indexOf(Listing.artists(), Kind.Artist, ids.artists[i]);
          if (at !== null && view.page(Listing.artists(), at, 1).rows.length > 0) {
            goArtist = true;
            break;
          }
        }
      }
    }
    // `val pins = s.quickplay.available.value` (MusicHost.kt:2003): the pin word is
    // only offered while a quickplay store answers.
    const qp = this.quickplayOf();
    const pins: boolean = qp !== null && qp.available().get();
    const words = sheetWords(t, pinned, false, [], pins, true, goArtist, goAlbum);
    const now = Date.now();
    this.menu.open(MenuForm.Sheet, t.title, words, now, false, -1, true, 0, false);
    // `frameMenu` (MenuHost.kt:15-17): the box the panel plans itself into.
    this.menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
    this.sheetTarget = t;
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    this.sheetAct = null;
    this.sheetScrim = null;
    this.sheet.back = null;
    stack.open(this.sheet, false, true, (n: number): void => {
      this.sheetOpened(n);
    });
    hilog.info(DOMAIN, TAG, 'sheet open: kind=%{public}d title=%{public}s words=%{public}d '
      + 'goArtist=%{public}s goAlbum=%{public}s', t.kind, t.title, words.length,
      String(goArtist), String(goAlbum));
    return true;
  }

  /** `opened(true)` for a sheet (MusicHost.kt:1384-1393): the page's presses are dropped. */
  private sheetOpened(now: number): void {
    void now;
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm !== null) {
      hm.resetPresses();
    }
    this.dirty = true;
  }

  /**
   * `sheetDrag` (MenuLayer.kt:168-190): the panel's own drag, as the ported
   * `SwipeClose` (MenuLayer.kt:192-231).
   *
   * `onY` is the scroll branch: the window follows the finger by whole rows from
   * where it was when the press landed, and a sample that moved it takes `held`
   * and makes the gesture permanently non-closing. A `scrollTo` that answers
   * false — the whole list fits, or the row is already at the clamp — leaves the
   * gesture closing. `scrolled` is false for a sheet: the gesture's own `moved`
   * is what suppresses the close.
   */
  private sheetDragOf(slop: Slop): SwipeClose {
    const menu = this.menu;
    return new SwipeClose(this.sheet, (): Slop => slop, (): number => Date.now(),
      (): void => {
        this.sheetFirst0 = menu.first;
      },
      (): boolean => menu.atTop,
      (): boolean => false,
      (): void => {
        const stack = this.stack;
        if (stack !== null) {
          stack.close();
        }
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'sheet swipe close');
      },
      (): void => {
        menu.lift(Date.now());
        hilog.info(DOMAIN, TAG, 'sheet drag end: first=%{public}d shown=%{public}d items=%{public}d',
          menu.first, menu.shown, menu.items.length);
      },
      (y0: number, y: number): boolean => {
        const plan = this.sheetPlan;
        const p = plan === null ? 0 : plan.pitch;
        if (p <= 0) {
          return false;
        }
        const to = this.sheetFirst0 + Math.trunc((y0 - y) / p);
        const moved = menu.scrollTo(to, Date.now());
        if (moved) {
          menu.held = true;
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'sheet scroll: first=%{public}d to=%{public}d', menu.first, to);
        }
        return moved;
      });
  }

  /**
   * `atSheet`: the press landed while a sheet is up.
   *
   * `MenuOverlay` (MenuLayer.kt:141-163) stacks three tap targets: the whole
   * surface outside the panel closes on lift, the panel itself only arms the
   * gate, and each row presses itself. A row below `lead` is a note, not a verb,
   * so it does not press either.
   */
  private atSheet(x: number, y: number, now: number): void {
    void x;
    const menu = this.menu;
    const plan = this.sheetPlan;
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    if (plan === null) {
      return;
    }
    if (!this.sheetGate.down(this.sheet, now)) {
      return;
    }
    let row = -1;
    for (let k = 0; k < plan.rows.length; k++) {
      const slot = plan.rows[k];
      if (y >= slot.top && y < slot.top + slot.h) {
        row = slot.i;
        break;
      }
    }
    if (row >= menu.lead && !menu.readOnly) {
      this.pressedMenuRow = row;
      menu.press(row, now);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'sheet press: row=%{public}d word=%{public}s', row, menu.items[row]);
      return;
    }
    if (y >= menu.bottomPx - plan.panelH && y < menu.bottomPx) {
      return;
    }
    this.pressedScrim = true;
  }

  /**
   * `tapSheet`: the press lifted while a sheet is up.
   *
   * A row that passes the gate is picked; a pick that does not pass only lifts
   * the press (MenuLayer.kt:159).
   */
  private tapSheet(now: number): void {
    const stack = this.stack;
    const menu = this.menu;
    const row = this.pressedMenuRow;
    const scrim = this.pressedScrim;
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    if (stack === null) {
      return;
    }
    if (!this.sheetGate.passes(this.sheet, menu.confirm)) {
      menu.press(-1, now);
      this.dirty = true;
      return;
    }
    if (row >= 0) {
      const act = this.sheetAct;
      if (act !== null) {
        // A swapped sheet answers its own pick (MusicHost.kt:2682-2693): a true
        // answer accepts the overlay, a false one leaves it to the swap.
        menu.press(-1, now);
        this.dirty = true;
        if (act(row)) {
          // `if (over === instantOver) { instantPick = over; stack.cutOverlay(over) }`
          // (MusicHost.kt:2685-2688): an instant row's sheet is cut, not closed.
          const over: Overlay | null = stack.overlay;
          if (over !== null && over === this.instantOver) {
            this.instantPick = over;
            this.instantOver = null;
            stack.cutOverlay(over);
          } else {
            stack.accept();
          }
          this.dirty = true;
        }
        return;
      }
      this.pickSheet(row, now);
      return;
    }
    if (scrim) {
      // `if (gate.passes(overlay, false) && !onScrim()) onClose()` (MenuLayer.kt:143):
      // a scrim that answers true keeps the sheet up.
      const took: boolean = this.sheetScrim !== null && this.sheetScrim();
      hilog.info(DOMAIN, TAG, 'sheet scrim: taken=%{public}s', String(took));
      if (!took) {
        stack.close();
      }
      this.dirty = true;
    }
  }

  /**
   * `pickMusic(t, words, i, …)` (MusicHost.kt:1735-1845) for the words this port
   * has wired.
   *
   * `PLAY` and `SHUFFLE` start the target and open the player
   * (MusicHost.kt:1831-1837); `PLAY_NEXT` and `ADD` write the queue and end on a
   * typed toast (MusicHost.kt:1838-1844); `GO_TO_ALBUM` / `OPEN_ALBUM` /
   * `GO_TO_ARTIST` cut the sheet and push the page (MusicHost.kt:1766-1778).
   * Every other word — add to playlist, open playlist, info, delete, rename, the
   * pin words and the entry / queue verbs — is not wired yet, so a pick on one of
   * them logs its word and closes the sheet, which is the `SheetDone.Close` ending
   * `runSheet` returns when the source cannot act.
   */
  private pickSheet(i: number, now: number): void {
    const stack = this.stack;
    const menu = this.menu;
    const t = this.sheetTarget;
    const word = i >= 0 && i < menu.items.length ? menu.items[i] : '';
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    if (stack === null) {
      return;
    }
    menu.press(-1, now);
    this.dirty = true;
    if (t !== null && (word === PLAY || word === SHUFFLE)) {
      // MusicHost.kt:1831-1837: the page opens over the cut sheet and the play
      // block is the sheet's own `runSheet` arm, whose answer is the target's
      // listing (or, for `PLAY`, its one track). The pick answers true, which is
      // `stack.accept()` — a no-op once the cut arm has dropped the overlay, and
      // the sheet's close when the open had no page to push.
      this.playOpen(npOpenForm(stack.top === null, this.qpPan.front), (): void => {},
        (): boolean => {
          this.sheetPlay(t, word === SHUFFLE);
          return t.listing !== null || (word === PLAY && t.track !== null);
        }, true);
      stack.accept();
      return;
    }
    if (t !== null && t.kind === SheetKind.Queue && word !== INFO) {
      // `if (t.kind == SheetKind.Queue && word != INFO)` (MusicHost.kt:1798-1803):
      // the queue's own model edits the machine's queue, then the pick closes.
      this.sheetQueueVerb(t, word, now);
      stack.close();
      return;
    }
    if (t !== null && (word === PLAY_NEXT || word === ADD) && this.sheetQueue(t, word === PLAY_NEXT)) {
      stack.close();
      return;
    }
    if (t !== null && word === ADD_TO_PLAYLIST) {
      this.sheetAddToPlaylist(t, now);
      return;
    }
    if (t !== null && t.kind === SheetKind.Entry
      && (word === REMOVE || word === MOVE_UP || word === MOVE_DOWN)) {
      const lib = this.lib;
      const listing = t.listing;
      if (lib !== null && listing !== null && t.track !== null) {
        let changed = false;
        if (listing.kind === Listing.PLAYLIST_TRACKS) {
          if (word === REMOVE) {
            changed = lib.removeFromPlaylist(listing.id, t.track);
          } else {
            const to = word === MOVE_UP ? t.slot - 1 : t.slot + 1;
            changed = lib.movePlaylistTrack(listing.id, t.slot, to);
          }
        } else if (listing.equals(Listing.favorites())) {
          if (word === REMOVE) {
            changed = lib.removeFavorite(t.track);
          } else {
            const to = word === MOVE_UP ? t.slot - 1 : t.slot + 1;
            changed = lib.moveFavorite(t.slot, to);
          }
        }
        if (changed) {
          this.refreshLibrary();
          this.showToast(word === REMOVE ? 'removed from list' : 'list order changed', t.title, false);
        }
      }
      stack.close();
      return;
    }
    if (t !== null && word === INFO) {
      // `INFO` (MusicHost.kt:1826-1830): a target with no track closes, otherwise
      // the sheet is swapped for the read-only info sheet and the pick itself
      // closes nothing.
      if (t.track === null) {
        stack.close();
        return;
      }
      this.sheetInfo(t);
      return;
    }
    if (t !== null && word === OPEN_PLAYLIST) {
      // `OPEN_PLAYLIST` (MusicHost.kt:1752-1764): a target with no listing closes,
      // otherwise the list page is pushed over the cut sheet.
      if (t.listing === null) {
        stack.close();
        return;
      }
      this.sheetOpenPlaylist(t);
      return;
    }
    if (t !== null && word === RENAME_PLAYLIST && t.kind === SheetKind.Playlist && t.writable) {
      const lib = this.lib;
      if (lib === null) {
        stack.close();
        return;
      }
      const lists = lib.playlists();
      this.typed(new TypedAsk(RENAME_PLAYLIST, t.title, true, '', '', 0, 1, 80,
        (value: string): string | null => {
          const clean = value.trim().normalize('NFKC').toLocaleLowerCase();
          if (clean.length === 0) {
            return 'name required';
          }
          return lists.some((p: PlaylistRec): boolean => p.id !== t.id
            && p.name.normalize('NFKC').trim().toLocaleLowerCase() === clean)
            ? 'playlist already exists' : null;
        }, (value: string): void => {
          if (lib.renamePlaylist(t.id, value)) {
            this.refreshLibrary();
            this.showToast(`renamed to ${value.trim()}`, '', true);
          } else {
            this.showToast('playlist could not be renamed', t.title, false);
          }
        }));
      return;
    }
    if (t !== null && word === DELETE_PLAYLIST && t.kind === SheetKind.Playlist && t.writable) {
      const over = stack.overlay;
      const lib = this.lib;
      if (over === null || lib === null) {
        stack.close();
        return;
      }
      stack.swapMenu(over, false, (at: number): void => {
        const choices: string[] = [DELETE, KEEP_PLAYLIST];
        this.menu.open(MenuForm.Dlg, DELETE_ASK, choices, at, false, -1, true, 0, false);
        this.sheetAct = (i: number): boolean => {
          this.sheetAct = null;
          if (choices[i] === DELETE) {
            if (lib.deletePlaylist(t.id)) {
              this.refreshLibrary();
              this.showToast('deleted playlist', t.title, false);
            }
          }
          return true;
        };
      });
      return;
    }
    if (t !== null && (word === GO_TO_ALBUM || word === OPEN_ALBUM || word === GO_TO_ARTIST)) {
      // The three route verbs answer `false` — the pick closes nothing, `sheetPush`
      // cuts the sheet — except when the target cannot name what to open, which is
      // `true` and just closes.
      if (this.sheetRoute(word, t)) {
        stack.close();
      }
      return;
    }
    if (t !== null && (word === PIN || word === UNPIN_QP || word === UNPIN)) {
      // `PIN, UNPIN_QP, UNPIN` (SheetActs.kt:183-189): a target with no pin kind, or
      // a quickplay that cannot answer, closes; otherwise the pin flips and the pick
      // answers with a typed toast.
      const qp = this.quickplayOf();
      const k = t.pin;
      if (qp === null || k === null || !qp.available().get()) {
        stack.close();
        return;
      }
      const on: boolean = word === PIN;
      if (on) {
        qp.pin(k, t.id);
      } else {
        qp.unpin(k, t.id);
      }
      hilog.info(DOMAIN, TAG, 'sheet pin: kind=%{public}d id=%{public}d on=%{public}s '
        + 'rev=%{public}d', k, t.id, String(on), qp.revision().get());
      this.showToast(on ? PIN_TOAST : UNPIN_TOAST, '', true);
      stack.close();
      return;
    }
    hilog.info(DOMAIN, TAG, 'sheet pick: row=%{public}d word=%{public}s wired=%{public}s', i, word,
      String(t !== null && (word === PLAY || word === SHUFFLE || word === PLAY_NEXT || word === ADD
        || word === GO_TO_ALBUM || word === OPEN_ALBUM || word === GO_TO_ARTIST
        || word === PIN || word === UNPIN_QP || word === UNPIN)));
    stack.close();
  }

  /**
   * `pickMusic`'s three route verbs (MusicHost.kt:1766-1778): true when the pick
   * itself closes the sheet, false when `sheetPush` cuts it.
   */
  private sheetRoute(word: string, t: SheetTarget): boolean {
    if (word === GO_TO_ALBUM) {
      if (t.track === null) {
        return true;
      }
      this.sheetGoAlbum(t, true);
      return false;
    }
    if (word === OPEN_ALBUM) {
      this.sheetGoAlbum(t, false);
      return false;
    }
    this.sheetGoArtist(t);
    return false;
  }

  /** Replace the subject sheet with a playlist chooser and add its track set. */
  private sheetAddToPlaylist(t: SheetTarget, now: number): void {
    const stack = this.stack;
    const lib = this.lib;
    const over = stack === null ? null : stack.overlay;
    if (stack === null || lib === null || over === null) {
      return;
    }
    const tracks = this.tracksForSheet(t);
    if (tracks.length === 0) {
      stack.close();
      return;
    }
    const lists = lib.playlists();
    const items: string[] = lists.map((p: PlaylistRec): string => p.name);
    items.push('create new playlist');
    stack.swapMenu(over, false, (at: number): void => {
      this.menu.open(MenuForm.Sheet, 'add to playlist', items, at, false, -1, true, 0, false);
      this.sheetAct = (i: number): boolean => {
        if (i < 0 || i >= items.length) {
          return true;
        }
        if (i === lists.length) {
          this.typed(new TypedAsk('new playlist', '', true, '', '', 0, 1, 80,
            (value: string): string | null => value.trim().length > 0 ? null : 'name required',
            (value: string): void => {
              const id = lib.createPlaylist(value, tracks);
              if (id === null) {
                this.showToast('playlist already exists', '', true);
                return;
              }
              this.refreshLibrary();
              const saved = lib.playlists().find((p: PlaylistRec): boolean => p.id === id);
              this.showToast(`added to ${saved === undefined ? value : saved.name}`, '', true);
              hilog.info(DOMAIN, TAG, 'playlist created: id=%{public}d tracks=%{public}d', id, tracks.length);
            }));
          return false;
        }
        const added = lib.addToPlaylist(lists[i].id, tracks);
        if (added > 0) {
          this.refreshLibrary();
          this.showToast(`added ${added} songs to ${lists[i].name}`, '', true);
        } else {
          this.showToast('songs already in playlist', lists[i].name, false);
        }
        hilog.info(DOMAIN, TAG, 'playlist add: id=%{public}d input=%{public}d added=%{public}d',
          lists[i].id, tracks.length, added);
        return true;
      };
    });
    hilog.info(DOMAIN, TAG, 'playlist chooser: tracks=%{public}d choices=%{public}d', tracks.length,
      lists.length);
    this.dirty = true;
  }

  /** Read all song ids named by a long-press target, preserving listing order. */
  private tracksForSheet(t: SheetTarget): number[] {
    if (t.track !== null) {
      return [t.track];
    }
    const lib = this.lib;
    if (lib === null || t.listing === null) {
      return [];
    }
    const view = lib.viewAt(t.generation);
    const ids: number[] = [];
    let offset = 0;
    let total = 0;
    do {
      const page = view.page(t.listing, offset, 128);
      total = page.total;
      if (page.rows.length === 0) {
        break;
      }
      for (let i = 0; i < page.rows.length; i++) {
        const row = page.rows[i];
        if (row.kind === Kind.Song && ids.indexOf(row.id) < 0) {
          ids.push(row.id);
        }
      }
      offset += page.rows.length;
    } while (offset < total && offset < 10000);
    return ids;
  }

  /**
   * `goAlbum` (MusicHost.kt:1701-1714): the album row the target names, then the
   * album page pushed over the cut sheet.
   *
   * `GO_TO_ALBUM` reads the track's own album (`v.trackIds(track)?.album`) and
   * `OPEN_ALBUM` reads the target's id. A row the library cannot name is
   * `refuse(over)`: the sheet is accepted and nothing is pushed.
   *
   * The original also records `albumSong` (the entry and the song the album page
   * should focus); the port's album page has no such field, so it is not carried.
   */
  private sheetGoAlbum(t: SheetTarget, byTrack: boolean): void {
    const stack = this.stack;
    const lib = this.lib;
    const models = this.models;
    if (stack === null || lib === null || models === null) {
      return;
    }
    const over = stack.overlay;
    const v = lib.viewAt(t.generation);
    let a: number | null = null;
    if (byTrack) {
      const track = t.track;
      const ids = track === null ? null : v.trackIds(track);
      a = ids === null ? null : ids.album;
    } else {
      a = t.id;
    }
    const at = a === null ? null : v.indexOf(Listing.albums(), Kind.Album, a);
    const rows = at === null ? [] : v.page(Listing.albums(), at, 1).rows;
    if (rows.length === 0) {
      hilog.info(DOMAIN, TAG, 'sheet go album: none byTrack=%{public}s', String(byTrack));
      this.sheetRefuse(over);
      return;
    }
    const row = rows[0];
    this.sheetPush(MusicPage.album(row.id), albumPushKind(stack.top, models, row, false), -1,
      row.id, row, over);
  }

  /**
   * `goArtist` (MusicHost.kt:1716-1733): the track's artists, minus the artist
   * page already showing.
   *
   * One artist pushes the page; several swap the sheet for a list of names whose
   * pick pushes the chosen one; none is `refuse(over)`.
   */
  private sheetGoArtist(t: SheetTarget): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const over = stack.overlay;
    const rows = this.sheetArtistRows(t, this.pageArtist());
    if (rows.length === 0) {
      hilog.info(DOMAIN, TAG, 'sheet go artist: none');
      this.sheetRefuse(over);
      return;
    }
    if (rows.length === 1) {
      this.sheetPush(MusicPage.artist(rows[0].id), MoveKind.T3, -1, -1, null, over);
      return;
    }
    const names: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      names.push(rows[i].title);
    }
    stack.swapMenu(over, false, (at: number): void => {
      this.menu.open(MenuForm.Sheet, t.title, names, at, false, -1, true, 0, false);
      this.sheetAct = (k: number): boolean => {
        this.sheetAct = null;
        const r = k >= 0 && k < rows.length ? rows[k] : null;
        if (r !== null) {
          this.sheetPush(MusicPage.artist(r.id), MoveKind.T3, -1, -1, null, over);
        }
        return false;
      };
    });
    hilog.info(DOMAIN, TAG, 'sheet go artist: names=%{public}d', names.length);
  }

  /** `artistRows(t, src, leave)` (SheetActs.kt:196-201). */
  private sheetArtistRows(t: SheetTarget, leave: number | null): Row[] {
    const lib = this.lib;
    const track = t.track;
    const out: Row[] = [];
    if (lib === null || track === null) {
      return out;
    }
    const v = lib.viewAt(t.generation);
    const ids = v.trackIds(track);
    if (ids === null) {
      return out;
    }
    for (let i = 0; i < ids.artists.length; i++) {
      const id = ids.artists[i];
      if (id === leave) {
        continue;
      }
      const at = v.indexOf(Listing.artists(), Kind.Artist, id);
      if (at === null) {
        continue;
      }
      const rows = v.page(Listing.artists(), at, 1).rows;
      if (rows.length > 0) {
        out.push(rows[0]);
      }
    }
    return out;
  }

  /** `pageArtist()` (MusicHost.kt:659): the artist page showing under the sheet. */
  private pageArtist(): number | null {
    const stack = this.stack;
    const models = this.models;
    const top = stack === null ? null : stack.top;
    if (top === null || models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof ArtistModel ? m.id : null;
  }

  /**
   * `sheetPush` (MusicHost.kt:1661-1670): build the entry, cut the sheet and push
   * in one frame, then refuse the sheet if the turn never started.
   *
   * The original asks that question after two `withFrameMillis` waits; the port's
   * pump is the same beat, so `pump` asks it two frames later.
   */
  private sheetPush(page: MusicPage, kind: MoveKind, row: number, album: number,
    head: Row | null, over: Overlay | null): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    const to = musicEntry(stack.entry(), page, kind, stack.top, models, row, head);
    stack.cutPush(to, kind, row, album);
    this.sheetPushOver = over;
    this.sheetPushCheckAt = Date.now();
    this.navAt = Date.now();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'sheet push: entry=%{public}d kind=%{public}d album=%{public}d '
      + 'pages=%{public}d', to.entry, kind, album, stack.pages.length);
  }

  /** `refuse(over)` (MusicHost.kt:1657-1659): the sheet is still ours, so accept it. */
  private sheetRefuse(over: Overlay | null): void {
    const stack = this.stack;
    if (stack !== null && over !== null && stack.overlay === over) {
      stack.accept();
      this.dirty = true;
    }
  }

  /**
   * `OPEN_PLAYLIST` (MusicHost.kt:1752-1764): the listing a playlist or favorites
   * target stands for, pushed over the cut sheet.
   *
   * A playlist's tracks listing names its playlist, and a playlist that is no
   * longer in the library refuses the sheet; a favorites listing names none, so it
   * can never be gone. `sourceRow(t)` (MusicHost.kt:1672-1676) — the row a pop
   * morphs back to — is not ported, so `row` is -1 here.
   */
  private sheetOpenPlaylist(t: SheetTarget): void {
    const stack = this.stack;
    const lib = this.lib;
    const models = this.models;
    const l = t.listing;
    if (stack === null || lib === null || models === null || l === null) {
      return;
    }
    const over = stack.overlay;
    const id = l.kind === Listing.PLAYLIST_TRACKS ? l.id : null;
    const gone = id !== null
      && lib.viewAt(t.generation).indexOf(Listing.playlists(), Kind.Playlist, id) === null;
    const o = stack.overlay;
    if (o === null || o !== over || o.closing) {
      return;
    }
    if (gone) {
      hilog.info(DOMAIN, TAG, 'sheet open playlist: gone id=%{public}d', id);
      this.sheetRefuse(over);
      return;
    }
    // `listHead` (MusicHost.kt:2039): the row a list page was opened from.
    const head = new Row(t.id, Kind.Playlist, t.title, '', null, null, null, null, null, null,
      null, t.writable || t.kind === SheetKind.Favorites);
    this.sheetPush(MusicPage.listView(l), MoveKind.T3, -1, -1, head, over);
  }

  /**
   * `openInfo(title, d, swap = true)` (MusicHost.kt:1639-1655): the track's own
   * lines, swapped in as a read-only sheet whose pick only accepts it.
   *
   * `infoOf` (SheetActs.kt:206-207) reads the live queue's view for a queue
   * target and the target's generation otherwise; the port has no live view to
   * read, so a queue target reads its generation too. A track the library cannot
   * describe leaves the sheet as it was — the original's `?: return@launch`.
   */
  private sheetInfo(t: SheetTarget): void {
    const stack = this.stack;
    const lib = this.lib;
    const s = this.pageScale;
    const track = t.track;
    if (stack === null || lib === null || s === null || track === null) {
      return;
    }
    const over = stack.overlay;
    const info = lib.viewAt(t.generation).trackInfo(track);
    if (info === null) {
      return;
    }
    const lines = infoLines(info, infoMax64(s), this.infoWidth(s));
    const o = stack.overlay;
    if (o === null || o !== over || o.closing) {
      return;
    }
    stack.swapMenu(over, false, (at: number): void => {
      this.menu.open(MenuForm.Sheet, t.title, lines.lines, at, true, lines.pathRow, true, 0, false);
      this.sheetAct = (): boolean => true;
    });
    hilog.info(DOMAIN, TAG, 'sheet info: lines=%{public}d pathRow=%{public}d',
      lines.lines.length, lines.pathRow);
  }

  /**
   * `infoWidth()` (MusicHost.kt:1634-1637): one line's width, in pen units.
   *
   * The style is the info role's own face, built the way `MenuDraw.faceOf` builds
   * one; the styled and regular faces are the same file, so no cover is needed.
   */
  private infoWidth(s: Scale): (t: string) => number {
    const r = this.infoRole;
    const size = rolePx(r, s, s.ppu);
    const face = new TextFace(roleFont(r, s, s.ppu), size,
      f32(f32(r.tracking) * f32(s.ppu)) / size);
    const w = textWidth(r.cased, face, face, null, s.board.fontHanMinPx);
    return (t: string): number => pen64Px(w(t));
  }

  /**
   * `if (t.kind == SheetKind.Queue && word != INFO)` (MusicHost.kt:1798-1803).
   *
   * The queue sheet's four verbs run on the queue page's own model, which
   * re-reads its window from the player's state and moves focus to the row's
   * new home. A queue page that is not on top, or no machine at all, writes
   * nothing — the original's `queueOf(stack.top) ?: return true`.
   */
  private sheetQueueVerb(t: SheetTarget, word: string, now: number): void {
    const stack = this.stack;
    const tr = this.transport;
    if (stack === null || tr === null) {
      return;
    }
    const top = stack.top;
    const q = top === null ? null : this.queueModelOf(top);
    if (q === null) {
      return;
    }
    q.verb(word, t.slot, t.revision, tr.player, (): PlayerState => tr.state(), now);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'queue verb: %{public}s slot=%{public}d rev=%{public}d index=%{public}d size=%{public}d',
      word, t.slot, t.revision, q.index, q.size);
  }

  /**
   * `runSheet`'s `PLAY_NEXT` / `ADD` arms (SheetActs.kt:168-182).
   *
   * A song, an entry or a song tile acts on its one track; anything else acts on
   * the target's listing, read at the target's own generation. A target with
   * neither, and a write that added nothing (`n <= 0`), are both
   * `SheetDone.Close`: the sheet closes without a word. Otherwise the sheet
   * closes and a typed toast says what happened.
   *
   * The one track is looked up in the songs listing because the shell writes rows
   * — the original hands the player a bare id, which the shell's echo could not
   * name. A track no listing can name therefore closes, as a refused write does.
   */
  private sheetQueue(t: SheetTarget, next: boolean): boolean {
    const tr = this.transport;
    const lib = this.lib;
    if (tr === null || lib === null) {
      return false;
    }
    const view = lib.viewAt(t.generation);
    const track = t.track;
    const one = t.kind === SheetKind.Song || t.kind === SheetKind.Entry
      || (t.kind === SheetKind.Tile && t.pin === Kind.Song);
    let rows: Row[] = [];
    if (one && track !== null) {
      const at = view.indexOf(Listing.songs(), Kind.Song, track);
      rows = at === null ? [] : view.page(Listing.songs(), at, 1).rows;
    } else if (t.listing !== null) {
      rows = view.page(t.listing, 0, MAX_QUEUE).rows;
    }
    if (rows.length === 0) {
      return false;
    }
    const n = next ? tr.playNext(rows) : tr.enqueue(rows);
    if (n <= 0) {
      return false;
    }
    hilog.info(DOMAIN, TAG, 'sheet queue: word=%{public}s title=%{public}s tracks=%{public}d '
      + 'added=%{public}d queued=%{public}d', next ? PLAY_NEXT : ADD, t.title, rows.length, n,
      tr.queueSize());
    this.showToast(next ? PLAY_NEXT_TOAST : ADD_TOAST, '', true);
    return true;
  }

  /**
   * `toast.show(now(), d.line, d.title, typed = d.typed)` — MusicHost.kt:1840.
   * A sheet's own outcome is never a track toast, so `track` stays false.
   */
  showToast(line: string, title: string, typed: boolean): void {
    this.toast.show(Date.now(), line, title, false, typed);
    this.dirty = true;
  }

  /** Persist the now-playing heart in the local library and reflect it immediately. */
  toggleFavoriteNowPlaying(): void {
    const track = this.npModel.shown.track;
    const lib = this.lib;
    if (track === null || lib === null) {
      return;
    }
    const on = lib.toggleFavorite(track);
    this.npModel.favorite = on;
    this.showToast(on ? FAV_ADDED : FAV_REMOVED, this.npModel.shown.title, false);
    hilog.info(DOMAIN, TAG, 'favorite: track=%{public}d on=%{public}s', track, String(on));
  }

  /**
   * `trackToast()` — MusicHost.kt:1616-1618: a track has started, so the band
   * rises with "Artist — Title", and a tap on it opens the queue.
   *
   * `leadOf(np)` (NowPlayingFeed.kt:58) is the artist, or the `from` line in the
   * phone variant. `typed` stays false: this is the two-line toast.
   */
  private trackToast(shown: NpShown, now: number): void {
    const lead = this.npModel.variant ? shown.from : shown.artist;
    this.toast.show(now, lead, shown.title, true, false);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'track toast: id=%{public}d lead=%{public}s title=%{public}s '
      + 'isTrack=%{public}s', shown.track === null ? -1 : shown.track, lead, shown.title,
      String(this.toast.isTrack));
  }

  /**
   * `ToastStrip`'s own draw (Toast.kt:349-352), above every other layer.
   *
   * The ink is measured once per words / typed / scale, which is what
   * `remember(t.artist, t.title, t.typed, s, …)` does upstream.
   */
  private drawToast(canvas: drawing.Canvas, now: number): void {
    const s = this.pageScale;
    const t = this.toast;
    if (s === null || !t.visible(now)) {
      return;
    }
    const key = `${t.artist}|${t.title}|${t.typed ? 1 : 0}`;
    if (this.toastInks === null || this.toastInkKey !== key || this.toastInkScale !== s) {
      this.toastInks = toastInk(t, s);
      this.toastInkKey = key;
      this.toastInkScale = s;
    }
    canvas.save();
    canvas.translate(s.left, 0);
    drawToast(canvas, t, this.toastInks, s, now);
    canvas.restore();
  }

  /**
   * `ToastHost`'s tap target (MusicHost.kt:3275-3277, Toast.kt:353-378): the band
   * answers the press when no overlay is up (`a = if (hidden || stack.overlay !=
   * null) null else env.a`; the volume HUD is not ported, so `hidden` is false),
   * the toast is a track toast that has begun to rise (`hitRect`), and the press
   * lands inside the box — outside the back ring's hole, which the ring keeps
   * (`box.around(hole)` splits the box around it).
   */
  private toastAt(x: number, y: number, now: number): boolean {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null || stack.overlay !== null) {
      return false;
    }
    const box = this.toast.hitRect(s, now);
    if (box === null) {
      return false;
    }
    if (x < box.x0 || x >= box.x1 || y < box.y0 || y >= box.y1) {
      return false;
    }
    const top = stack.top;
    // `ring` (MusicHost.kt:3269): a page that shows the back ring. The rescan and
    // settings rows pages are not ported, so their two terms are always null.
    const ring = top !== null && !isNp(top) && stack.phase === Phase.Rest;
    if (!ring) {
      return true;
    }
    const hole = new Edges(0, 0, px(Tok.backRingX + Tok.backRing, s.stdPpu),
      s.headerDrop + px(Tok.backRingY + Tok.backRing, s.stdPpu));
    const c = hole.and(box);
    return !(c.w > 0 && c.h > 0 && x >= c.x0 && x < c.x1 && y >= c.y0 && y < c.y1);
  }

  /**
   * `goNp` (MusicHost.kt:1514-1532): open now playing, or pop back to the one the
   * stack already holds. The toast's tap is its caller here (`onTap = { goNp() }`,
   * MusicHost.kt:3278), as is the idle return upstream.
   *
   * `npHasTrack(np)` reads the transport, which is this port's live `np.shown`;
   * `opens` and `resumeFrom` have no reader in the port, so they are not kept.
   */
  private goNp(fromIdle: boolean = false): void {
    const stack = this.stack;
    const tr = this.transport;
    if (stack === null || tr === null || tr.state().track === null) {
      return;
    }
    const top = stack.top;
    if (stack.phase !== Phase.Rest || stack.overlay !== null || (top !== null && isNp(top))) {
      return;
    }
    const form = npOpenForm(top === null, false);
    const pages = stack.pages;
    let kept: MusicEntry | null = null;
    for (let i = pages.length - 1; i >= 0; i--) {
      if (isNp(pages[i])) {
        kept = pages[i];
        break;
      }
    }
    if (kept === null) {
      this.openNp(false, fromIdle);
      return;
    }
    const t = Date.now();
    this.paint.npForm = form;
    this.npModel.resetFocus(t);
    this.npModel.lyrics.open(this.npShown.track, this.npModel.variant, !tr.state().playing);
    this.dirty = true;
    const h = stack.popToNp(kept, t, NowPlayingModel.HOLD_CAP);
    this.npOpened = h;
    h.done();
  }

  /**
   * `runSheet`'s `PLAY` and `SHUFFLE` arms (SheetActs.kt:162-167).
   *
   * `PLAY` plays the target's listing from `t.start` when the target is a song or
   * an entry, and from the top otherwise; with no listing it plays the track
   * alone. `SHUFFLE` plays the listing with index -1 and shuffle on, so the queue
   * picks its own random start (`p.play(listing, t.generation, -1, 0L, shuffle =
   * true)`), and does nothing without a listing. This port's transport takes rows,
   * so the listing is read at the target's own generation, and the one track is
   * read out of the songs listing, as `sheetQueue` does.
   */
  private sheetPlay(t: SheetTarget, shuffle: boolean): boolean {
    const tr = this.transport;
    const lib = this.lib;
    if (tr === null || lib === null) {
      return false;
    }
    const listing = t.listing;
    const view = lib.viewAt(t.generation);
    let rows: Row[] = [];
    let index = 0;
    if (listing !== null) {
      rows = view.page(listing, 0, MAX_QUEUE).rows;
      const start = (t.kind === SheetKind.Song || t.kind === SheetKind.Entry) ? t.start : -1;
      index = shuffle ? -1 : (start < 0 ? 0 : start);
    } else if (!shuffle && t.track !== null) {
      const at = view.indexOf(Listing.songs(), Kind.Song, t.track);
      rows = at === null ? [] : view.page(Listing.songs(), at, 1).rows;
    }
    if (rows.length === 0 || index >= rows.length) {
      hilog.info(DOMAIN, TAG, 'sheet play: no rows word=%{public}s title=%{public}s',
        shuffle ? SHUFFLE : PLAY, t.title);
      return false;
    }
    if (shuffle) {
      tr.playRows(rows, -1, true);
    } else {
      tr.playRows(rows, index);
    }
    hilog.info(DOMAIN, TAG, 'sheet play: word=%{public}s title=%{public}s tracks=%{public}d '
      + 'from=%{public}d shuffle=%{public}s', shuffle ? SHUFFLE : PLAY, t.title, rows.length,
      index, String(shuffle));
    return true;
  }

  /**
   * `MenuOverlay`'s ink and plan (MenuLayer.kt:116-119): the ink once per content
   * / scale, the plan once per version, adopted through `settle` as the
   * `SideEffect` does. The frame loop and the draw both read the pair.
   */
  private syncSheet(): void {
    const s = this.pageScale;
    const menu = this.menu;
    if (s === null) {
      return;
    }
    if (this.sheetInk === null || this.sheetInkContent !== menu.content || this.sheetInkScale !== s) {
      this.sheetInk = menuInk(menu, s, true);
      this.sheetInkContent = menu.content;
      this.sheetInkScale = s;
      this.sheetPlanVersion = -1;
    }
    if (this.sheetPlan === null || this.sheetPlanVersion !== menu.version) {
      const plan = menu.plan(this.sheetInk);
      menu.settle(plan);
      this.sheetPlan = plan;
      this.sheetPlanVersion = menu.version;
    }
  }

  /**
   * `MenuOverlay`'s frame lambda (MenuLayer.kt:128-135): the panel ticks its
   * scrollbar fade against the current plan, and an overlay that moved under the
   * finger cancels the arbiter's gesture and lifts the menu.
   */
  /**
   * The lift collector (MusicHost.kt:2326-2351), one frame: a sheet that rises
   * over a rows page lifts the list so the focused row stays above the panel,
   * and the overlay going away drops it back. The original collects a snapshot
   * of `(stack.overlay, menu.panelTop, stack.top)`; here the pump asks every
   * frame and the `o !== liftOver` guard keeps it to the one change the
   * collector would have seen.
   */
  private syncLift(now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const o: Overlay | null = stack.overlay;
    const top = stack.top;
    // `rowsOf(top)` (MusicHost.kt:2326-2351): the top page's rows page — the
    // settings page or the EQ page; any other page lifts nothing.
    const sm: SettingsModel | EqModel | null = top === null ? null
      : (this.settingsModelOf(top) !== null ? this.settingsModelOf(top) : this.eqModelOf(top));
    const panel: number = this.menu.panelTop;
    if (o === null) {
      if (this.liftOver !== null) {
        const m = this.liftModel;
        if (m !== null) {
          m.drop(Tok.motion_scroll);
          m.endEdit();
          m.poke();
          hilog.info(DOMAIN, TAG, 'lift drop: reach=%{public}d aim=%{public}d kind=%{public}s',
            m.pane.reach, m.aim, String(m.aimKind));
        }
        this.liftOver = null;
        this.liftModel = null;
      }
      return;
    }
    if (o.kind === OverKind.Keyboard) {
      if (this.liftOver !== null && this.liftOver !== o) {
        this.liftOver = o;
        o.landed = (): void => {
          this.liftLanded(o);
        };
      }
      return;
    }
    if (sm !== null && o !== this.liftOver && panel >= 0 && o.moving(now)) {
      this.liftOver = o;
      this.liftModel = sm;
      o.landed = (): void => {
        this.liftLanded(o);
      };
      const pg = this.pageScale;
      let lifted = false;
      if (pg !== null) {
        lifted = sm.lift(px(pg.board.page_contentTop, pg.ppu),
          panel - pg.headerDrop - px(Tok.gutter, pg.ppu));
      }
      hilog.info(DOMAIN, TAG, 'lift: kind=%{public}s panel=%{public}d lifted=%{public}s reach=%{public}d '
        + 'aim=%{public}d kind=%{public}s closing=%{public}s', String(o.kind), panel, String(lifted),
        sm.pane.reach, sm.aim, String(sm.aimKind), String(o.closing));
      if (lifted && !o.closing) {
        o.open(now + Tok.motion_scroll);
      }
      sm.poke();
    }
  }

  /** `liftLanded(o)` (MusicHost.kt:1201-1206): the overlay it lifted has landed. */
  private liftLanded(o: Overlay): void {
    const m = this.liftModel;
    if (m === null || o !== this.liftOver) {
      return;
    }
    if (o.closing) {
      m.drop(0);
    } else if (m.aimKind === AimKind.Lift) {
      m.stopAim();
    }
    m.poke();
    hilog.info(DOMAIN, TAG, 'lift landed: closing=%{public}s reach=%{public}d aim=%{public}d kind=%{public}s',
      String(o.closing), m.pane.reach, m.aim, String(m.aimKind));
  }

  private sheetStep(t: number): void {
    const menu = this.menu;
    const ink = this.sheetInk;
    const plan = this.sheetPlan;
    const s = this.pageScale;
    if (ink === null || plan === null || s === null) {
      return;
    }
    menu.tick(t, ink, plan, s);
    const thumb = menu.thumbBar(ink, plan, s) !== null;
    if (thumb !== this.sheetThumb || menu.held !== this.sheetHeld) {
      this.sheetThumb = thumb;
      this.sheetHeld = menu.held;
      hilog.info(DOMAIN, TAG, 'sheet tick: thumb=%{public}s held=%{public}s first=%{public}d '
        + 'drawn=%{public}d maxFirst=%{public}d pin=%{public}d', String(thumb), String(menu.held),
        plan.first, menu.drawnFirst, plan.maxFirst, plan.pin);
    }
    if (this.sheet.movedSeq !== this.sheetMoves) {
      this.sheetMoves = this.sheet.movedSeq;
      const a = this.arbiter;
      const held = menu.held;
      if (a !== null) {
        a.cancel();
      }
      menu.lift(t);
      hilog.info(DOMAIN, TAG, 'sheet frame: moved seq=%{public}d arbiter=%{public}s held=%{public}s',
        this.sheetMoves, String(a !== null), String(held));
    }
  }

  /**
   * `MenuOverlay`'s draw — MenuLayer.kt:136-139: the scrim and the panel through
   * the overlay's own alpha and rise.
   *
   * The draw reads the frame loop's own clock and does not tick (`tick = false`),
   * so a loop that is asleep paints the frame it last stepped.
   */
  private drawSheet(canvas: drawing.Canvas, now: number): void {
    const s = this.pageScale;
    const menu = this.menu;
    if (s === null) {
      return;
    }
    this.syncSheet();
    const ink = this.sheetInk;
    const plan = this.sheetPlan;
    if (ink === null || plan === null) {
      return;
    }
    const fr = this.sheetFrame;
    const t = fr === null ? now : fr.frame;
    canvas.save();
    canvas.translate(s.left, 0);
    menuLayer(canvas, menu, ink, plan, this.sheet, s, t, Ink.WHITE, true, false);
    canvas.restore();
  }

  /** `jumpHubOf()`: the hub whose grid the overlay is showing (MusicHost.kt:2615). */
  private jumpHubOf(): HubModel | null {
    const owner = this.jumpOwner;
    return owner === null ? null : this.hubModelOf(owner);
  }

  /** `jumpCol = colOf(owner)` (MusicHost.kt:2616): the album column under the overlay. */
  private jumpColOf(): AlbumColModel | null {
    const owner = this.jumpOwner;
    return owner === null ? null : this.colModelOf(owner);
  }

  /** `g = jumpHub?.jump ?: jumpCol?.jumpGrid ?: owner?.let(grid)` (MusicHost.kt:2617). */
  private jumpGridOf(): JumpGrid | null {
    const hm = this.jumpHubOf();
    if (hm !== null) {
      return hm.jump;
    }
    const cm = this.jumpColOf();
    return cm === null ? null : cm.jumpGrid;
  }

  /**
   * `openJump(owner)` — MusicHost.kt:1302-1306, with MusicPages.kt:226-231's
   * `onJump` in front of it: the hub's own picks are cleared, the grid is opened
   * on this library's sections with the tapped letter focused, and the overlay is
   * asked for.
   *
   * `jump.lead = displayLead(view.display?.refreshRate)` (MusicHost.kt:1304): the
   * port reads the default display's rate instead of the window's own display.
   */
  private openJump(hm: HubModel, letter: number): void {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return;
    }
    hm.jumpPick = -1;
    hm.colPick = -1;
    hm.jump.open(hm.avail(), letter, s.stdContentBottom);
    this.jumpOwner = stack.top;
    this.jump.lead = displayLead(display.getDefaultDisplaySync().refreshRate);
    this.jumpProbe = 0;
    // `stack.open(jump, onOpen = { opened(true) })`: a jump overlay neither hides
    // focus nor covers the page, which is what its kind's defaults answer.
    stack.open(this.jump, false, false, (now: number): void => {
      this.jumpOpened(now);
    });
    hilog.info(DOMAIN, TAG, 'jump open: letter=%{public}d focus=%{public}d off=%{public}s',
      letter, hm.jump.focus, hm.jump.offset.toFixed(2));
  }

  /**
   * `openJump(owner)` for an album column — MusicHost.kt:1302-1306 with
   * MusicPages.kt:339-342's `onJump` in front of it: the page's own grid opens on
   * this library's sections with the tapped letter focused, then the overlay is
   * asked for over the page.
   */
  private openJumpCol(cm: AlbumColModel, letter: number): void {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return;
    }
    cm.jumpGrid.open(cm.avail(), letter, s.stdContentBottom);
    this.jumpOwner = stack.top;
    this.jump.lead = displayLead(display.getDefaultDisplaySync().refreshRate);
    this.jumpProbe = 0;
    stack.open(this.jump, false, false, (now: number): void => {
      this.jumpOpened(now);
    });
    hilog.info(DOMAIN, TAG, 'jump open (col): letter=%{public}d focus=%{public}d off=%{public}s',
      letter, cm.jumpGrid.focus, cm.jumpGrid.offset.toFixed(2));
  }

  /**
   * `opened(true)` — MusicHost.kt:1384-1393, reduced to what this port has: the
   * hub's presses are dropped. `env.a.take()`, `np.cancelTouch()` and
   * `app.cancel(top)` have no counterpart here.
   */
  private jumpOpened(now: number): void {
    void now;
    const hm = this.jumpHubOf();
    if (hm !== null) {
      hm.resetPresses();
    }
    this.dirty = true;
  }

  /** `atJump`: the press landed while the jump overlay is up. */
  private atJump(x: number, y: number, now: number): void {
    const g = this.jumpGridOf();
    const s = this.pageScale;
    this.pressedJump = Jump.NONE;
    if (g === null || s === null) {
      return;
    }
    // `hit` works in design units, and the overlay's box starts at `s.left`.
    const i = g.hit((x - s.left) / s.stdPpu, y / s.stdPpu, g.offset);
    if (i === Jump.NONE) {
      return;
    }
    // `onPress = { if (gate.down(overlay, now())) g.down(i, now()) }` (JumpGrid.kt:228).
    if (!this.jumpGate.down(this.jump, now)) {
      return;
    }
    this.pressedJump = i;
    g.down(i, now);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'jump press: item=%{public}d focus=%{public}d off=%{public}s',
      i, g.focus, g.offset.toFixed(2));
  }

  /** `tapJump`: the press lifted while the jump overlay is up. */
  private tapJump(now: number): void {
    const g = this.jumpGridOf();
    const i = this.pressedJump;
    this.pressedJump = Jump.NONE;
    if (g === null || i === Jump.NONE) {
      return;
    }
    // `onTap = { if (gate.passes(overlay, false)) { … } }` (JumpGrid.kt:231-240).
    if (!this.jumpGate.passes(this.jump, false)) {
      return;
    }
    g.press.tap(now);
    const stack = this.stack;
    if (i === Jump.EXIT) {
      if (stack !== null) {
        // 性能阶段：退出直接收层，不再走一段黑底淡出动画。
        stack.cut();
        if (stack.overlay === this.jump) {
          stack.close();
        }
      }
    } else if (i === Jump.SEARCH) {
      this.openSearch();
    } else {
      const hm = this.jumpHubOf();
      const cm = this.jumpColOf();
      if (hm !== null) {
        hubPicked(hm, i, now);
        hilog.info(DOMAIN, TAG, 'jump pick: letter=%{public}d jumpPick=%{public}d colPick=%{public}d',
          i, hm.jumpPick, hm.colPick);
      } else if (cm !== null) {
        // `jumpCol.jump(l, now()); jumpCol.poke()` (MusicHost.kt:2624-2626): the
        // column places itself on that section's row.
        cm.jump(i, now);
        cm.poke();
        hilog.info(DOMAIN, TAG, 'jump pick (col): letter=%{public}d q=%{public}d row=%{public}d',
          i, cm.track.q, cm.track.first);
      }
      if (stack !== null) {
        // 选中字母后立即收层并把 pick 交回给下层（hub 滚到该字母 / 专辑列落位）：
        // 原来的淡出会把字母叠影留在歌单上，然后才露出列表，观感像“卡住→黑屏”。
        stack.cutPick();
        if (stack.overlay === this.jump) {
          stack.close();
        }
      }
    }
    this.dirty = true;
  }

  /**
   * `openSearch` — MusicHost.kt:2062-2075: the overlay's search tile.
   *
   * The owner has to be the top page and a hub / search / album-col page, or the
   * overlay just closes; a top that is already a search page closes the overlay
   * and remembers where it was, and anything else pushes a `MusicPage.Search` in
   * `T3` with the query the host last committed (`music.searchQuery`).
   */
  private openSearch(): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    const top = stack.top;
    const m = top === null ? null : models.get(top.entry);
    const hub = m instanceof HubModel ? m : null;
    const col = m instanceof AlbumColModel ? m : null;
    if (top === null || (hub === null && col === null)) {
      stack.cut();
      this.dirty = true;
      return;
    }
    if (hub !== null && hub.set() instanceof SearchSet) {
      this.searchAt = top.entry;
      stack.cut();
      this.dirty = true;
      return;
    }
    this.navAt = Date.now();
    const entry = musicEntry(stack.entry(), MusicPage.search(this.searchQuery), MoveKind.T3, top, models);
    stack.cutPush(entry, MoveKind.T3);
    this.searchAt = entry.entry;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push search entry=%{public}d pages=%{public}d', entry.entry,
      stack.pages.length);
  }

  /**
   * `LaunchedEffect(searchAt)` (MusicHost.kt:2297-2305): once the stack has
   * settled, the page the search tile opened opens its field by itself —
   * `while (stack.moving) withFrameMillis {}`, then
   * `if (stack.top == sc && stack.overlay == null) hubOf(sc)?.openField()`.
   * The tile is spent either way.
   */
  private tickSearchAt(): void {
    const at = this.searchAt;
    if (at < 0) {
      return;
    }
    const stack = this.stack;
    if (stack === null || stack.moving) {
      return;
    }
    const top = stack.top;
    this.searchAt = -1;
    if (top === null || top.entry !== at || stack.overlay !== null) {
      return;
    }
    const hm = this.hubModelOf(top);
    if (hm !== null && hm.search() !== null) {
      this.openSearchField(hm);
    }
  }

  /** The top page's hub model when that page is a search page, or null. */
  private searchHubOf(): HubModel | null {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    return hm !== null && hm.search() !== null ? hm : null;
  }

  /**
   * `SearchField`'s focus (SearchField.kt:66-77): `q.open` requests it, `!q.open`
   * clears it. The request has to wait for the frame that makes the field
   * focusable — `focusable(q.open)` is applied on the render after the tap — so
   * the host asks from the pump and retries until the field answers. False when
   * the controller refused.
   */
  private focusSearchField(want: boolean): boolean {
    try {
      const fc = this.getUIContext().getFocusController();
      if (want) {
        fc.requestFocus('searchField');
      } else {
        fc.clearFocus();
      }
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'search focus %{public}s threw: %{public}s',
        want ? 'on' : 'off', (e as Error).message);
      return false;
    }
  }

  /** `HubAct.Query -> m.openField()` (HubLayer.kt:582) on the host's side. */
  private openSearchField(hm: HubModel): void {
    const q = hm.search();
    if (q === null) {
      return;
    }
    hm.openField();
    this.searchText = q.text;
    this.searchOpen = true;
    // `openField` leaves `fresh` true, so the first settle does not wait
    // (SearchQuery.kt:64).
    this.searchSettleAt = Date.now();
    this.searchSettleText = q.text;
    this.searchFocusWant = true;
    this.searchFocusTries = 0;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'search open: text=%{public}s', q.text);
  }

  /** `typed = { m.typed(it) }` (HubLayer.kt:733) plus `SearchCap` (SearchField.kt:50-54). */
  private typedSearchField(v: string): void {
    const hm = this.searchHubOf();
    if (hm === null) {
      return;
    }
    const q = hm.search();
    if (q === null || !q.open) {
      return;
    }
    if (searchBytes(v) > MAX_BYTES) {
      // `revertAllChanges()`: the field goes back to what the model holds. Writing
      // `q.text` alone would not reach the field when the state already holds it —
      // `v` is longer than what was accepted, and an unchanged state is not pushed —
      // so the typed text is written first and the revert is the change the field
      // sees. The model never saw `v`, so nothing else moves.
      this.searchText = v;
      this.searchText = q.text;
      hilog.info(DOMAIN, TAG, 'search cap: bytes=%{public}d text=%{public}d',
        searchBytes(v), searchBytes(q.text));
      return;
    }
    this.searchText = v;
    if (v === q.text) {
      return;
    }
    hm.typed(v);
    this.searchSettleAt = Date.now() + Tok.input_searchDebounceMs;
    this.searchSettleText = v;
    this.dirty = true;
  }

  /**
   * `q.settle(q.text, q.fresh)` (HubLayer.kt:379-384 + SearchQuery.kt:63-68): the
   * word under the field, counted by the library for the text that was typed.
   */
  private settleSearch(now: number): void {
    if (this.searchSettleAt < 0 || now < this.searchSettleAt) {
      return;
    }
    const text = this.searchSettleText;
    this.searchSettleAt = -1;
    const hm = this.searchHubOf();
    const q = hm === null ? null : hm.search();
    if (q === null || !q.open || q.text !== text) {
      return;
    }
    let word = '';
    if (text.length > 0) {
      const v = libraryView();
      if (v === null) {
        return;
      }
      word = searchWord(v.page(Listing.search(text, Kind.Song), 0, 0).total);
    }
    q.word = word;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'search settle: text=%{public}s word=%{public}s', text, word);
  }

  /** `done = { q.ended(); m.done(); onCommit(m.committed()) }` (HubLayer.kt:719-727). */
  private submitSearchField(): void {
    const hm = this.searchHubOf();
    if (hm === null) {
      return;
    }
    const q = hm.search();
    if (q === null) {
      return;
    }
    q.ended();
    const ok = hm.done();
    this.searchOpen = false;
    this.searchSettleAt = -1;
    this.searchFocusWant = false;
    this.focusSearchField(false);
    if (ok) {
      this.reloadSearch(hm);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'search done: ok=%{public}s query=%{public}s', String(ok),
      hm.committed());
  }

  /**
   * The re-read `m.done()` leaves to the host: `swap` handed every pane a new
   * listing and dropped its map, so the panes are read again and the landing
   * (`LaunchedEffect(m, source, q.commits)`, HubLayer.kt:368-378) picks the first
   * pivot that matched.
   */
  private reloadSearch(hm: HubModel): void {
    this.searchQuery = hm.committed();
    const chrome = this.searchChrome;
    const cols = chrome === null ? 2 : new HubGrid(chrome.scale).cols;
    const panes = hm.panes();
    for (let i = 0; i < panes.length; i++) {
      panes[i].rebuild(cols);
    }
    this.applySearchSpecs(hm);
    hm.landSearch(Date.now());
  }

  /**
   * `close = { q.ended(); if (m.closeField()) onBack(); m.poke() }`
   * (HubLayer.kt:728-732), which is what `BackHandler(enabled = q.open)`
   * (SearchField.kt:93) runs. True when a field was open, so the press is spent.
   */
  private closeSearchField(): boolean {
    const hm = this.searchHubOf();
    if (hm === null) {
      return false;
    }
    const q = hm.search();
    if (q === null || !q.open) {
      return false;
    }
    q.ended();
    const empty = hm.closeField();
    this.searchOpen = false;
    this.searchSettleAt = -1;
    this.searchFocusWant = false;
    this.searchText = hm.committed();
    this.focusSearchField(false);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'search close: empty=%{public}s', String(empty));
    if (empty) {
      this.backFromPage();
    } else {
      // One back press reaches `onKey` and `onBackPress`; stamp the guard so the
      // second one does not pop the page the field was closed over.
      this.lastBackAt = Date.now();
    }
    return true;
  }

  /**
   * `m.blur()` (HubLayer.kt:608 / :645): a press off the query row shuts the field.
   *
   * Only the model's state changes here. The field's own teardown — it stops being
   * focusable and gives up the focus — is the next frame's, because the original
   * does it from `LaunchedEffect(q, q.open, q.opens)` (SearchField.kt:66-77), after
   * the press that blurred it has gone on to do what it landed on.
   */
  private blurSearchField(hm: HubModel): void {
    hm.blur();
    this.searchFocusWant = false;
    this.searchBlurWant = true;
    this.dirty = true;
  }

  /** The frame after a blur: the field stops being focusable and gives up focus. */
  private settleSearchBlur(): void {
    if (!this.searchBlurWant) {
      return;
    }
    this.searchBlurWant = false;
    const hm = this.searchHubOf();
    if (hm === null) {
      return;
    }
    const q = hm.search();
    if (q === null || q.open) {
      // Re-opened in the same frame; the field keeps its focus.
      return;
    }
    this.searchOpen = false;
    this.searchSettleAt = -1;
    this.searchText = hm.committed();
    this.focusSearchField(false);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'search blur: text=%{public}s', this.searchText);
  }

  /**
   * `onQueryRow(m, top, y)` (HubLayer.kt:237-242): is this press inside the query
   * row's band? `t.px` is the list's own `q` (Arbiter.kt:109), so `v` is the row
   * space the pane is scrolled to, and the band is row 0 — whose cell has to be
   * the query cell for the page to have one at all.
   */
  private onQueryRow(hm: HubModel, topPx: number, y: number): boolean {
    const pn = hm.pane();
    const v = y - topPx + hm.overOf(hm.pivot) + pn.track.q;
    return y >= topPx && pn.cell(0, 0) === QUERY_CELL && v >= 0 && v < pn.track.topOf(1);
  }

  /**
   * `snapshotFlow { insets.target() }` (HubLayer.kt:361-367) and
   * `snapshotFlow { q.open to ime.target() }` (SearchField.kt:80-90): the keyboard's
   * inset both resizes the search page's list viewport and closes a field the
   * keyboard was dismissed from. The port reads the animated height HarmonyOS
   * reports, where the original reads the animation's target.
   */
  private imeChanged(): void {
    const hm = this.searchHubOf();
    if (hm === null) {
      return;
    }
    const q = hm.search();
    if (q !== null && q.open) {
      if (this.imeBottom > 0) {
        this.searchArmed = true;
      } else if (this.searchArmed) {
        this.searchArmed = false;
        this.closeSearchField();
      }
    }
    // `snapshotFlow { m.lists.any { it.pressed } }.first { !it }` (HubLayer.kt:363):
    // the viewport only moves once no list is held.
    const lists = this.searchLists;
    for (let i = 0; i < lists.length; i++) {
      if (lists[i].pressed) {
        return;
      }
    }
    const now = this.searchHubOf();
    if (now !== null) {
      this.applySearchSpecs(now);
      this.dirty = true;
    }
    hilog.info(DOMAIN, TAG, 'ime bottom=%{public}d armed=%{public}s', this.imeBottom,
      String(this.searchArmed));
  }

  /** `onCancel = { g.press.cancel(now()) }` (JumpGrid.kt:229). */
  private cancelJumpPress(now: number): void {
    const g = this.jumpGridOf();
    if (g !== null) {
      g.press.cancel(now);
    }
    this.pressedJump = Jump.NONE;
  }

  /** `onCut = { g.press.drop() }` (JumpGrid.kt:230). */
  private cutJumpPress(): void {
    const g = this.jumpGridOf();
    if (g !== null) {
      g.press.drop();
    }
    this.pressedJump = Jump.NONE;
  }

  /**
   * `JumpGridOverlay`'s `draw` — JumpGrid.kt:181-197: the page-coloured ground,
   * then the grid at the overlay's own alpha and rise.
   */
  private drawJump(canvas: drawing.Canvas, now: number): void {
    const g = this.jumpGridOf();
    const s = this.pageScale;
    if (g === null || s === null) {
      return;
    }
    if (this.jumpInk === null || this.jumpCells === null || this.jumpInkScale !== s) {
      this.jumpInk = jumpInk(s);
      this.jumpCells = new JumpCells(s);
      this.jumpInkScale = s;
    }
    const ink = this.jumpInk;
    const cells = this.jumpCells;
    const look = this.jump.jumpLook(now);
    const v = look.alpha;
    const dy = Math.round(look.dyU * s.stdPpu);
    canvas.save();
    canvas.translate(s.left, 0);
    // 字母索引层从第一帧起就铺不透明底色：原版在开合动画期间不画底，会把
    // 下面的歌单/专辑网格透出来形成双重曝光（用户反馈的“幽灵字母叠影”）。
    // 优化阶段直接常铺黑底，下面的页面也可以整页跳过，动画更稳更快。
    const ground = new drawing.Brush();
    ground.setColor(Ink.BG);
    ground.setAlpha(255);
    const rect: common2D.Rect = { left: 0, top: 0, right: s.widthPx, bottom: s.heightPx };
    canvas.attachBrush(ground);
    canvas.drawRect(rect);
    canvas.detachBrush();
    layered(canvas, v, (): void => {
      canvas.save();
      canvas.translate(0, dy);
      jumpGridDraw(canvas, g, ink, cells, s, g.offset, now);
      canvas.restore();
    });
    canvas.restore();
  }

  // ------------------------------------------------------------ volume HUD

  /**
   * `homeBusy(t)` (MusicHost.kt:694) is `stack.top == null && app.homeBusy(t)`,
   * and `app.homeBusy` is the home's own pan (`homeState.panning`,
   * Launcher.kt:909) — the quickplay panel being carried or still running.
   */
  private homeBusy(t: number): boolean {
    const stack = this.stack;
    return stack !== null && stack.top === null && this.qpPan.moving(t);
  }

  /** `npFading(t)` (MusicHost.kt:1348): now playing is fading a lyric or the variant. */
  private npFading(t: number): boolean {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    return stack !== null && stack.overlay === null && top !== null && isNp(top)
      && (this.npModel.lyrics.fading(t) || this.npModel.variantFading(t));
  }

  /**
   * `NpAct.Controls -> host.controls()` (NowPlayingHost.kt): a tap on the artwork
   * asks for the volume HUD, the same request a volume key makes.
   */
  openControls(): void {
    this.openVolume(Date.now());
  }

  /**
   * `openVolume(t)` — MusicHost.kt:1350-1377: the first request opens the HUD,
   * the next one re-shows it, and a request that cannot be answered now is owed
   * (`volDue`).
   */
  private openVolume(t: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const k = stack.turn === null ? null : stack.turn.kind;
    if ((stack.phase !== Phase.Rest && (k === MoveKind.T7 || k === MoveKind.T8))
      || this.homeBusy(t) || this.npFading(t)) {
      this.volDue = true;
      return;
    }
    if (stack.phase !== Phase.Rest) {
      stack.touch();
      this.volDue = true;
      return;
    }
    const o = stack.overlay;
    if (o !== null && o !== this.volOverlay) {
      if (o.hudOf === null && (o.closing || o.moving(t))) {
        stack.touch();
        if (o.closing) {
          this.volDue = true;
        }
      }
      return;
    }
    if (o === null) {
      stack.open(this.volOverlay, false, false, (at: number): void => {
        this.openedVolume();
        this.volShow(at);
      });
      return;
    }
    this.volShow(t);
  }

  /** `opened(false)` — MusicHost.kt:1384-1393. */
  private openedVolume(): void {
    this.volDue = false;
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (top !== null && isNp(top)) {
      this.npModel.cancelTouch();
    }
    // `env.a.take()`: the shell's one arbiter is not asked here — the HUD's own
    // layer takes the gesture instead. `app.cancel(top)` for a home top is the
    // home's own press, which the port drops the same way.
    if (top === null) {
      this.cancelHomePress();
    }
    this.dirty = true;
  }

  /** `volShow(at)` — MusicHost.kt:1379-1382. */
  private volShow(at: number): void {
    const tr = this.transport;
    const shown = this.npShown;
    const lead = this.npModel.variant ? shown.from : shown.artist;
    this.volHud.show(at, this.volPercent(), tr !== null && tr.playing(), lead, shown.title);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'volume show: pct=%{public}d playing=%{public}s lead=%{public}s',
      this.volHud.percent, String(tr !== null && tr.playing()), lead);
  }

  /**
   * `VolumeKeys.key(e)` (VolumeHost.kt:8-17): a volume key is answered on the
   * press only; the release is consumed and nothing else.
   */
  private volKey(ev: InputKeyEvent, d: number): void {
    if (ev.action !== InputKeyAction.DOWN) {
      return;
    }
    // `volumeKeys?.press = { d -> if (!musicHost.fieldKey(d)) musicHost.volPress(d) }`
    // (Launcher.kt:1197).
    const answered: boolean = this.fieldKey(d);
    hilog.info(DOMAIN, TAG, 'volume key: d=%{public}d field=%{public}s', d, String(answered));
    if (!answered) {
      this.volPress(d);
    }
  }

  /** `volPress(d)` (MusicHost.kt:1395-1405). */
  private volPress(d: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const o = stack.overlay;
    if (o !== null && o !== this.volOverlay && (o.hudOf !== null || !o.closing)) {
      this.openVolume(Date.now());
      return;
    }
    // `holding()` (MusicHost.kt:1051) is `stack.overlay == null && stack.taken`.
    if (stack.overlay === null && stack.taken && !stack.holds(this.volOverlay)) {
      return;
    }
    const t = Date.now();
    const top = stack.top;
    if (stack.phase === Phase.Rest && top !== null && isNp(top)) {
      this.npModel.keyed(t);
    }
    this.volStep(d);
  }


  /**
   * `PlayKeys.down` / `up` (PlayKeys.kt:11-18, :27-35) over the intercepted key:
   * a repeat answers `tracked` and nothing else, the first press tracks only on
   * now playing over a d-pad device, and a tracked release that was not held
   * hands the key on as a media key.
   */
  private playKeyEvent(ev: InputKeyEvent): void {
    if (ev.key.code !== KeyCode.KEYCODE_MEDIA_PLAY_PAUSE) {
      return;
    }
    if (ev.action === InputKeyAction.DOWN) {
      if (this.playDown) {
        return;
      }
      this.playDown = true;
      const stack = this.stack;
      const top = stack === null ? null : stack.top;
      this.playTracked = top !== null && isNp(top) && this.navDpad();
      this.playLonged = false;
      this.playDownAt = this.playTracked ? Date.now() : 0;
      hilog.info(DOMAIN, TAG, 'play key: down tracked=%{public}s', String(this.playTracked));
      return;
    }
    if (ev.action === InputKeyAction.UP) {
      const tracked: boolean = this.playTracked;
      this.playDown = false;
      this.playTracked = false;
      this.playDownAt = 0;
      if (!tracked || this.playLonged) {
        return;
      }
      this.playMedia();
    }
  }

  /**
   * `resources.configuration.navigation == Configuration.NAVIGATION_DPAD`
   * (PlayKeys.kt:14): the play key is tracked only on a device whose navigation
   * is a d-pad. HarmonyOS has no navigation mode to read; the closest platform
   * fact is the device type, so a TV is taken as the d-pad device and a phone is
   * not — which is what the original does on a phone.
   */
  private navDpad(): boolean {
    return deviceInfo.deviceType === 'tv';
  }

  /**
   * The release of a tracked play key that was not held (PlayKeys.kt:30-33): the
   * original hands the key's own press and release to the audio manager, which
   * lets the session decide play or pause. This port's session is the idempotent
   * `play` / `pause` of `SessionSink` (kit/play/Session.ets:56-61), so the
   * shell's own toggle is that decision.
   */
  private playMedia(): void {
    const tr = this.transport;
    if (tr === null) {
      return;
    }
    tr.toggle();
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'play key: media');
  }


  /** `volStep(d)` — MusicHost.kt:1407-1412. */
  private volStep(d: number): void {
    this.openVolume(Date.now());
    const stack = this.stack;
    this.volStepIndex(d, (): void => {
      if (stack !== null && stack.overlay === this.volOverlay) {
        this.volShow(Date.now());
      }
    });
  }

  /** `volAct(a)` — MusicHost.kt:1474-1505. */
  private volAct(a: VolumeAct): void {
    const tr = this.transport;
    switch (a) {
      case VolumeAct.Plus:
        this.volStep(1);
        return;
      case VolumeAct.Minus:
        this.volStep(-1);
        return;
      case VolumeAct.Prev:
        if (tr !== null) {
          tr.prev();
        }
        return;
      case VolumeAct.Next:
        if (tr !== null) {
          tr.next();
        }
        return;
      case VolumeAct.Ring:
        if (tr !== null) {
          tr.toggle();
        }
        return;
      case VolumeAct.Volume: {
        const cap = this.volMaxPct();
        const n = cap === null ? this.volHud.number() : Math.min(this.volHud.number(), cap);
        this.volSets.push(n);
        const drop = (): void => {
          const at = this.volSets.indexOf(n);
          if (at >= 0) {
            this.volSets.splice(at, 1);
          }
        };
        this.volSetPct(n, (): void => {
          drop();
          const p = this.volPercent();
          this.volHud.took(p);
          const stack = this.stack;
          if (p !== this.volHud.percent && stack !== null && stack.overlay === this.volOverlay) {
            this.volShow(Date.now());
          }
        }, drop);
        return;
      }
      case VolumeAct.Seek:
        this.volSeek();
        return;
      case VolumeAct.SeekEnd:
        // `seekHold.endHold(Hold.Glyph, now())` (MusicHost.kt:1502).
        this.seekHold.endHold(Hold.Glyph, Date.now());
        return;
      default:
        return;
    }
  }

  /** `volPos()` — MusicHost.kt:1507-1512. */
  private volPos(): VolumePos {
    const tr = this.transport;
    if (tr === null) {
      return new VolumePos();
    }
    const st = tr.state();
    const track = st.track;
    if (track === null) {
      return new VolumePos();
    }
    const dur = st.anchor.durationMs;
    return new VolumePos(!this.npModel.variant && dur > 0, st.anchor.ms(Date.now() * 1000000),
      dur, track);
  }

  /** `posOf(st)` (MusicHost.kt:3344): the playing track's position in ms. */
  private volPosMs(now: number): number {
    const tr = this.transport;
    if (tr === null) {
      return 0;
    }
    const st = tr.state();
    if (st.track === null) {
      return 0;
    }
    return st.anchor.ms(now * 1000000);
  }

  /** `volSeek()` — MusicHost.kt:1418-1423. */
  private volSeek(): void {
    const tr = this.transport;
    if (tr === null) {
      return;
    }
    if (!this.volHud.seekMoved() || tr.state().track !== this.volHud.seekTrack()) {
      return;
    }
    tr.seekTo(this.volHud.seekTo);
    this.dirty = true;
  }

  /** `plateTouched()` — MusicHost.kt:1414-1416. */
  private plateTouched(): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (stack !== null && stack.phase === Phase.Rest && top !== null && isNp(top)) {
      this.npModel.touched(Date.now());
    }
  }

  /**
   * `VolumeHost`'s `pointerInput` (MusicHost.kt:3352-3393) over one gesture:
   * `down` takes the press unless it passes, and then every move and the lift
   * are the HUD's. True when the layer consumed the event.
   */
  private volTouch(action: number, x: number, y: number): boolean {
    const s = this.npScale;
    const hud = this.volHud;
    const stack = this.stack;
    if (s === null || stack === null) {
      return false;
    }
    // `u(o) = o.x / scale.ppu to o.y / scale.ppu`: the box is the np surface's.
    const ux = (x - s.left) / s.ppu;
    const uy = y / s.ppu;
    if (action === ACTION_DOWN) {
      hud.touch();
      hud.setStep(this.volStepPct());
      hud.bottomBand = this.npModel.bottomBand;
      const now = Date.now();
      if (hud.down(now, ux, uy) === VolumeAct.Pass) {
        this.landAimOf(this.listAt(y));
        stack.cut();
        this.volOwns = false;
        // The solo box below the gesture band swallows the press while the HUD
        // is up (`blocks`), so the page under it never sees it.
        return hud.visible(now) && !hud.closing(now);
      }
      this.plateTouched();
      this.volOwns = true;
      return true;
    }
    if (!this.volOwns) {
      return false;
    }
    if (action === ACTION_MOVE) {
      hud.setStep(this.volStepPct());
      this.plateTouched();
      const p = this.volPercent();
      if (this.volSets.indexOf(p) >= 0) {
        hud.took(p);
      }
      this.volAct(hud.move(Date.now(), ux, uy, p, this.volPos()));
      return true;
    }
    this.volOwns = false;
    if (action === ACTION_UP) {
      this.volAct(hud.up(Date.now(), ux, uy));
      return true;
    }
    hud.cancel(Date.now());
    return true;
  }

  // ---- the seek hold, as `SeekHold` / `seekTick` / `seekStart` / `glyphHold` drive it

  /** `s.library.state.value.card` in `seekStart`: the library's card. */
  private cardOf(): Card {
    const lib = this.lib;
    return lib === null ? Card.Present : lib.state().get().card;
  }

  /** `seekTick(t)` — MusicHost.kt:1427-1435. */
  private seekTick(t: number): void {
    const tr = this.transport;
    if (tr === null) {
      this.seekHold.end(false, t);
      return;
    }
    const st = tr.state();
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (top !== null && isNp(top)) {
      this.npModel.touched(t);
    }
    const plate = stack !== null && stack.overlay === this.volOverlay && this.volHud.visible(t);
    this.seekHold.tick(t, st, this.volPosMs(t), this.npModel.variant, plate);
  }

  /** `seekStart(dir, h, t, held, open)` — MusicHost.kt:1437-1451. */
  private seekStart(dir: number, h: Hold, t: number, held: () => boolean,
    open: () => boolean): void {
    const tr = this.transport;
    if (tr === null) {
      return;
    }
    const st = tr.state();
    const ok = this.seekHold.start(dir, h, t, this.seekPlayer, st, this.volPosMs(t),
      new Refuse(this.npModel.variant, this.cardOf()), held, open);
    hilog.info(DOMAIN, TAG, 'seek start: dir=%{public}d hold=%{public}d ok=%{public}s',
      dir, h, String(ok));
    if (!ok) {
      return;
    }
    // The original starts `seekLoop` here; the shell's frame pump ticks the
    // hold every frame while `seekHold.on`, so the first tick is all it needs.
    this.seekTick(t);
  }

  /** `glyphHold(d, t)` — MusicHost.kt:1453-1456. */
  private glyphHold(d: number, t: number): boolean {
    this.seekStart(d, Hold.Glyph, t, (): boolean => false, (): boolean => false);
    return this.seekHold.holdsOf(Hold.Glyph) || this.npModel.variant;
  }

  // ---- the stream, as `VolumeSource` (VolumeSource.kt) reads and writes it

  private volMax(): number {
    const vg = this.volGroup;
    return vg === null ? 0 : vg.getMaxVolumeSync(audio.AudioVolumeType.MEDIA);
  }

  private volIndex(): number {
    const vg = this.volGroup;
    return vg === null ? 0 : vg.getVolumeSync(audio.AudioVolumeType.MEDIA);
  }

  /** `indexes(max)`: one detent, in stream steps (`sound.volumeStep` percent). */
  private volIndexes(max: number): number {
    return Math.max(1, Math.round(Math.fround(Math.fround(this.sound.volumeStep) * max) / 100));
  }

  /** `cap(max)`: `sound.maxVolume` percent of the stream's own maximum. */
  private volCap(max: number): number {
    const pct = Math.min(Math.max(this.sound.maxVolume, 1), 100);
    return Math.trunc(max * pct / 100);
  }

  /** `powerOnVolume` (core.cpp: apply_level): the stream level on startup. */
  private applyPowerOnVolume(): void {
    if (this.powerOnDone) {
      return;
    }
    this.powerOnDone = true;
    const vg = this.volGroup;
    if (vg === null) {
      return;
    }
    const max = vg.getMaxVolumeSync(audio.AudioVolumeType.MEDIA);
    if (max <= 0) {
      return;
    }
    const pct = Math.min(Math.max(this.sound.powerOnVolume, 0), 100);
    if (pct <= 0) {
      // core.cpp:1390 — `power_on_volume > 0` only.
      return;
    }
    const to = Math.min(Math.round(Math.fround(Math.fround(pct * max) / 100)), this.volCap(max));
    if (vg.getVolumeSync(audio.AudioVolumeType.MEDIA) !== to) {
      this.volWrite(to, (): void => {
      }, (): void => {
      });
    }
  }

  private volPercent(): number {
    const max = this.volMax();
    if (max <= 0) {
      return 0;
    }
    const at = Math.min(Math.max(this.volIndex(), 0), max);
    return Math.round(Math.fround(Math.fround(100 * at) / max));
  }

  private volStepPct(): number {
    const max = this.volMax();
    if (max <= 0) {
      return 100;
    }
    return Math.trunc((100 * this.volIndexes(max) + max - 1) / max);
  }

  private volMaxPct(): number | null {
    const max = this.volMax();
    if (max <= 0) {
      return null;
    }
    return Math.round(Math.fround(Math.fround(100 * this.volCap(max)) / max));
  }

  /** `VolumeSource.step(detents)`. */
  private volStepIndex(d: number, done: () => void): void {
    const max = this.volMax();
    if (max <= 0) {
      return;
    }
    const at = this.volIndex();
    const to = Math.min(Math.max(at + d * this.volIndexes(max), 0), Math.max(at, this.volCap(max)));
    this.volWrite(to, done, (): void => {
    });
  }

  /** `VolumeSource.set(pct)`. */
  private volSetPct(pct: number, done: () => void, fail: () => void): void {
    const max = this.volMax();
    if (max <= 0) {
      return;
    }
    const p = Math.min(Math.max(pct, 0), 100);
    const to = Math.min(Math.round(Math.fround(Math.fround(p * max) / 100)), this.volCap(max));
    this.volWrite(to, done, fail);
  }

  private volWrite(index: number, done: () => void, fail: () => void): void {
    const am = this.volManager;
    if (am === null) {
      return;
    }
    am.setVolume(audio.AudioVolumeType.MEDIA, index).then((): void => {
      hilog.info(DOMAIN, TAG, 'volume set: index=%{public}d pct=%{public}d', index,
        this.volPercent());
      done();
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'volume set refused: index=%{public}d %{public}s', index,
        JSON.stringify(e));
      fail();
    });
  }

  /** `VolumeLayer(hud, s)` (MusicHost.kt:3395) over the np surface. */
  private drawVolume(canvas: drawing.Canvas, now: number): void {
    const s = this.npScale;
    if (s === null) {
      return;
    }
    if (this.volParts === null || this.volPartsScale !== s || this.volMeasure === null) {
      this.volParts = new VolumeParts(s.board, s.ppu, s.w);
      this.volMeasure = new VolumeMeasure(s);
      this.volPartsScale = s;
    }
    const v = this.volParts;
    const m = this.volMeasure;
    if (v === null || m === null) {
      return;
    }
    canvas.save();
    canvas.translate(s.left, 0);
    volumeLayer(canvas, this.volInks.brush, this.volInks.pen, this.volHud, s, v, m,
      this.volGlow, now);
    canvas.restore();
  }

  /**
   * `routeHubRow`: a hub row was tapped — play what the row points at.
   *
   * The rows a pivot shows are not all songs: an album, an artist, a genre or a
   * folder row stands for a set of tracks, so the queue is that set's listing
   * and playback starts at its first track. A song row starts the SONGS listing
   * at that song. M5 / M6 give these rows their own pages; until then the row
   * plays, which is what M2's acceptance asks for.
   */
  private routeHubRow(row: Row): void {
    const tr = this.transport;
    const lib = this.lib;
    if (tr === null || lib === null) {
      return;
    }
    const listing = this.listingOf(row);
    if (listing === null) {
      hilog.info(DOMAIN, TAG, 'row %{public}s kind=%{public}d has no tracks in this library',
        row.title, row.kind);
      return;
    }
    const page = lib.view().page(listing, 0, MAX_QUEUE);
    if (page.rows.length === 0) {
      hilog.info(DOMAIN, TAG, 'row %{public}s has no tracks to play', row.title);
      return;
    }
    let index = 0;
    if (row.kind === Kind.Song) {
      for (let i = 0; i < page.rows.length; i++) {
        if (page.rows[i].id === row.id) {
          index = i;
          break;
        }
      }
    }
    this.playOpen(NpForm.Page, (): void => {}, (): boolean => {
      tr.playRows(page.rows, index);
      hilog.info(DOMAIN, TAG, 'play row %{public}s: %{public}d tracks from %{public}d',
        row.title, page.rows.length, index);
      return true;
    });
  }

  /**
   * `pushList` — MusicHost.kt:2041-2046: open the listing a hub row stands for.
   *
   * The pushed entry carries the row as its `head` so the page can print the
   * playlist's own title, and `at` so a pop can morph back to that row.
   */
  private pushList(t: SheetTarget, at: number): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null || t.listing === null) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    // `listHead` (MusicHost.kt:2039): the row a list page was opened from.
    const head = new Row(t.id, Kind.Playlist, t.title, '', null,
      null, null, null, null, null, null, t.writable || t.kind === SheetKind.Favorites);
    this.navAt = Date.now();
    const entry = musicEntry(stack.entry(), MusicPage.listView(t.listing), MoveKind.T3,
      stack.top, models, at, head);
    stack.push(entry, MoveKind.T3, at, -1);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push list %{public}s rows=%{public}d entry=%{public}d',
      t.title, t.songs, entry.entry);
  }

  /**
   * `pushAlbum` — MusicHost.kt:2032-2037: open the album a row stands for.
   *
   * The pushed entry carries the album row as its `head` (the page prints its
   * title and reads its cover from it) and `at` so a pop can morph back to the
   * cell. `hubTile` is true now that the hub painter answers `tileRect`
   * (M6-ae), so an albums-grid cell morphs as a tile (`T3m`); an artist page
   * passes `at = -1` and `hubTile = false` (`acts.album(row, -1, false)`,
   * MusicPages.kt:375), which leaves `T3z` / `T3a` / `T3` to `albumPushKind`.
   */
  private pushAlbum(row: Row, at: number, hubTile: boolean): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    const k = albumPushKind(stack.top, models, row, hubTile);
    this.navAt = Date.now();
    const entry = musicEntry(stack.entry(), MusicPage.album(row.id), k, stack.top, models, at, row);
    stack.push(entry, k, at, row.id);
    const made = models.enter(entry.entry, entry.page);
    if (made instanceof AlbumModel) {
      this.primeAlbumArt(made);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push album %{public}s id=%{public}d entry=%{public}d kind=%{public}d',
      row.title, row.id, entry.entry, k);
  }

  /**
   * `pushEq` — `onEq = { stack.push(Screen.Eq(stack.entry()), MoveKind.T3) }`
   * (Launcher.kt:1112): the settings page's EQ row opens the EQ page, whose
   * header is `EQ_HEADER` and whose pivot is the first one.
   */
  private pushEq(): void {
    this.pushEqPage(false);
  }

  /**
   * `pushCorrection` — `onCorrection = { stack.push(Screen.Eq(stack.entry(),
   * EqId(CORRECTION_HEADER), null), MoveKind.T3) }` (Launcher.kt:1113).
   */
  private pushCorrection(): void {
    this.pushEqPage(true);
  }

  private pushEqPage(correction: boolean): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    this.navAt = Date.now();
    const page = correction ? MusicPage.correctionEq() : MusicPage.eq();
    const entry = musicEntry(stack.entry(), page, MoveKind.T3, stack.top, models, -1, null);
    stack.push(entry, MoveKind.T3, -1, -1);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push eq correction=%{public}s entry=%{public}d', correction,
      entry.entry);
  }

  /**
   * `pushArtist` — MusicHost.kt:2048-2052: open the artist a hub row stands for.
   *
   * The push is the plain `T3`; `thumb` is the hub's own cover for that row (its
   * first album), which the artist page's `tileRect` / `hide` morph.
   */
  private pushArtist(row: Row, at: number, thumb: number): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    this.navAt = Date.now();
    const entry = musicEntry(stack.entry(), MusicPage.artist(row.id), MoveKind.T3, stack.top,
      models, at);
    stack.push(entry, MoveKind.T3, at, thumb);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push artist %{public}s id=%{public}d entry=%{public}d thumb=%{public}d',
      row.title, row.id, entry.entry, thumb);
  }

  /** `listingOf`: the listing whose tracks a hub row stands for. */
  private listingOf(row: Row): Listing | null {
    if (row.kind === Kind.Song) {
      return Listing.songs();
    }
    if (row.kind === Kind.Album) {
      return Listing.albumTracks(row.id);
    }
    if (row.kind === Kind.Artist) {
      return Listing.artistTracks(row.id);
    }
    if (row.kind === Kind.Genre) {
      return Listing.genreTracks(row.id);
    }
    if (row.kind === Kind.Folder) {
      return Listing.folderTracks(row.id);
    }
    return null;
  }

  /** Read the HubModel out of the entry-indexed model map for this page top. */
  private hubModelOf(top: MusicEntry): HubModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    if (m instanceof HubModel) {
      return m;
    }
    return null;
  }

  /**
   * `musicHost.pivot(stack.top)` (MusicHost.kt:877 → MusicPages.kt:182): the top
   * page's pivot model, or null when the page has no pivots to swipe between.
   */
  private pivotModelOf(top: MusicEntry): PivotPage | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof PivotPage ? m : null;
  }

  /** `types.chrome(m)`: the chrome a pivot model draws its strip with. */
  private pivotChromeOf(m: PivotPage): Chrome | null {
    if (m instanceof HubModel) {
      return this.chromeOfHub(m);
    }
    if (m instanceof ArtistModel) {
      return this.artistChrome;
    }
    if (m instanceof SettingsModel) {
      return this.settingsChrome;
    }
    if (m instanceof EqModel) {
      // `chrome(m: EqModel)` (MusicPages.kt:522): the strip `chromeOfTop` gives it.
      return this.eqChrome;
    }
    return null;
  }

  /**
   * `types.chrome(modelOf(top))`: the chrome the top page draws its title with,
   * or null for a page that has none (now playing).
   */
  private chromeOfTop(top: MusicEntry): Chrome | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    if (m instanceof HubModel) {
      return this.chromeOfHub(m);
    }
    if (m instanceof ArtistModel) {
      return this.artistChrome;
    }
    if (m instanceof AlbumModel) {
      return this.albumChrome;
    }
    if (m instanceof PlaylistsModel) {
      return this.playlistsChrome;
    }
    if (m instanceof ListViewModel) {
      return m.chrome;
    }
    if (m instanceof QueueModel) {
      return this.queueChrome;
    }
    if (m instanceof SettingsModel) {
      return this.settingsChrome;
    }
    if (m instanceof EqModel) {
      return this.eqChrome;
    }
    if (m !== null && m.page.kind === MusicPage.PICTURES) {
      return this.picturesChrome;
    }
    return null;
  }

  /** The settings model for this page top, or null. */
  private settingsModelOf(top: MusicEntry): SettingsModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof SettingsModel ? m : null;
  }

  /**
   * `syncSettings`: the shell's per-frame read of a settings page. `RowsLayer`
   * ticks the model once a frame (`RowsLayer.kt:124-136`), keeps the strip
   * following it, and wakes again at the moment the page asks for.
   */
  private syncSettings(m: SettingsModel, now: number): void {
    const chrome = this.settingsChrome;
    // `m.pivots = settingsRead.listed(m.id)` (MusicHost.kt:616): the catalog is
    // rebuilt whenever the player facts it reads change, and the strip is measured
    // again when the pivots it lists change.
    if (this.settingsSigForce || now - this.settingsSigAt >= 100) {
      this.settingsSigForce = false;
      this.settingsSigAt = now;
      this.settingsSigVal = this.settingsInfoSig();
    }
    const sig = this.settingsSigVal;
    if (sig !== this.settingsSig) {
      this.settingsSig = sig;
      m.setPivots(settingRows(this.settingsInfo()));
      // `applied()`'s `rangeLanded()` (MusicHost.kt:631): the rows this page was
      // just given are the ones an open adjust re-reads.
      this.rangeLanded();
      this.dirty = true;
      const names = m.names();
      hilog.info(DOMAIN, TAG, 'settings rows: sig=%{public}s pivots=%{public}d rows=%{public}d',
        sig, m.groups.length, m.rows(m.pivot).length);
      if (!this.sameWords(names, this.settingsChromeNames) || this.settingsChromeLang !== Lang.rev()) {
        this.settingsChromeLang = Lang.rev();
        const ps = this.pageScale;
        if (ps !== null) {
          this.rebuildSettingsChrome(ps, names);
        }
      }
    }
    // `LaunchedEffect(built, info.sleepLeft) { built.sleepChanged() }`
    // (SettingsActs.kt:1073): the timer dropping a minute rebuilds the sleep sheet
    // that is still open.
    const left: number = this.sleepLeftNow();
    if (left !== this.sleepLeftWas) {
      this.sleepLeftWas = left;
      this.sleepChanged();
    }
    // MusicHost.kt:1966-1969: the overlay that was editing is gone, so the model
    // ends its edit.
    const stack = this.stack;
    if (m.editing !== null && (stack === null || stack.overlay !== this.sheet)) {
      m.endEdit();
      this.dirty = true;
    }
    // `RowsLayer.frame(at)` (RowsLayer.kt:124-136) ticks the page and answers
    // whether the loop goes on; `side()` (RowsLayer.kt:113-121) trims the ink,
    // hands the list's scroll to the model and brings the strip back to the
    // model's pivot. The frame a settings page still has no chrome for ticks the
    // host's own way (RowsLayer.kt:129: the scrollbar is on when the list is
    // longer than the band).
    const layer = this.settingsLayerFor(m);
    if (layer !== null) {
      layer.frame(now);
      layer.side();
      m.over = layer.t.over;
    } else {
      m.over = 0;
      m.tick(now, m.base(m.pivot) > 0, m.aimKind !== AimKind.None);
      if (chrome !== null && !m.switching(now) && chrome.active !== m.pivot) {
        chrome.select(m.pivot);
      }
    }
    if (chrome !== null && chrome.pressed !== null && chrome.lifted) {
      // `PageChrome`'s loop (Chrome.kt:302): keep ticking until the light goes out;
      // `leavesLit` is the host's `{ stack.moving }` (MusicHost.kt:2367).
      chrome.tick(now, stack !== null && stack.moving);
      this.dirty = true;
    }
    if (m.wakes !== this.settingsWakes) {
      this.settingsWakes = m.wakes;
      this.dirty = true;
    }
    // RowsLayer.kt:133-134: a lit row, a fading glow or a fading scrollbar asks
    // for one more frame at the moment it ends. The original's loop
    // (RowsLayer.kt:124-135) always runs the frame after that moment and draws
    // it — the frame in which the glow is gone and the lit row is back to its
    // own alpha. This pump draws only when a frame asks, so the frame in which
    // `wakeAt` turns null asks once.
    const wake: number | null = layer !== null ? layer.wakeAt() : m.wakeAt(now);
    if (wake !== null) {
      this.dirty = true;
      this.settingsWaking = true;
    } else if (this.settingsWaking) {
      this.settingsWaking = false;
      this.dirty = true;
    }
    if (m.pivot !== this.settingsPivot) {
      this.settingsPivot = m.pivot;
      const names = m.names();
      hilog.info(DOMAIN, TAG, 'settings pivot: pivot=%{public}d name=%{public}s', m.pivot,
        m.pivot < names.length ? names[m.pivot] : 'none');
    }
    if (!this.settingsLogged) {
      this.settingsLogged = true;
      const names = m.names();
      hilog.info(DOMAIN, TAG, 'settings sync: pivot=%{public}d name=%{public}s pivots=%{public}d '
        + 'rows=%{public}d', m.pivot, m.pivot < names.length ? names[m.pivot] : 'none',
        m.groups.length, m.rows(m.pivot).length);
    }
  }

  /** The EQ model for this page top, or null. */
  private eqModelOf(top: MusicEntry): EqModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof EqModel ? m : null;
  }

  /**
   * `syncEq`: the shell's per-frame read of an EQ page — `applied()`'s EQ half
   * (MusicHost.kt:620-628: the pane's pivots go to the model, the strip follows
   * the model's pivot, the model leaves a pivot it no longer shows) and one turn
   * of the layer's frame loop (RowsLayer.kt:126-134).
   */
  private syncEq(m: EqModel, now: number): void {
    const pane = this.eqPane;
    if (pane === null) {
      return;
    }
    // `m.pivots = eqRead.listed(m.id)` (MusicHost.kt:623): the pane's pivots,
    // which change when the engine's view does. The port's `pivots()` builds a
    // fresh table every call，所以降频到 100ms 检查一次，静止页面不再每帧重建整张表。
    if (now - this.eqSigAt >= 100) {
      this.eqSigAt = now;
      const pivots: RowPivot<EqLine>[] = pane.pivots();
      let sig = '';
      for (let i = 0; i < pivots.length; i++) {
        sig += pivots[i].name + '#' + pivots[i].rows.length + ',';
      }
      if (sig !== this.eqSig) {
        this.eqSig = sig;
        m.setPivots(pivots);
        // `applied()`'s `rangeLanded()` (MusicHost.kt:631): the rows this page was
        // just given are the ones an open adjust re-reads.
        this.rangeLanded();
        const names = m.names();
        const ps = this.pageScale;
        if (ps !== null && !this.sameWords(names, this.eqChromeNames)) {
          this.rebuildEqChrome(ps, m.id.header, names);
        }
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'eq rows: pivots=%{public}d rows=%{public}d', pivots.length,
          m.rows(m.pivot).length);
      }
    }
    const chrome = this.eqChrome;
    if (chrome !== null && chrome.active !== m.pivot && !chrome.moving(now)) {
      chrome.select(m.pivot);
    }
    m.leave();
    // `RowsLayer.frame(at)` (RowsLayer.kt:124-136) ticks the page and answers
    // whether the loop goes on; `side()` (RowsLayer.kt:113-121) trims the ink,
    // hands the list's scroll to the model and brings the strip back to the
    // model's pivot. The frame an EQ page still has no chrome for ticks the host's
    // own way (RowsLayer.kt:129: the scrollbar is on when the list is longer than
    // the band).
    const layer = this.eqLayerFor(m);
    if (layer !== null) {
      layer.frame(now);
      layer.side();
    } else {
      m.tick(now, m.base(m.pivot) > 0, m.aimKind !== AimKind.None);
    }
    if (chrome !== null && chrome.pressed !== null && chrome.lifted) {
      // `PageChrome`'s loop (Chrome.kt:302): keep ticking until the light goes out;
      // `leavesLit` is the host's `{ stack.moving }` (MusicHost.kt:2386).
      chrome.tick(now, this.stack !== null && this.stack.moving);
      this.dirty = true;
    }
    if (m.wakes !== this.eqWakes) {
      this.eqWakes = m.wakes;
      this.dirty = true;
    }
    const wake = layer !== null ? layer.wakeAt() : m.wakeAt(now);
    if (wake !== null) {
      this.dirty = true;
      this.eqWaking = true;
    } else if (this.eqWaking) {
      this.eqWaking = false;
      this.dirty = true;
    }
    if (!this.eqLogged) {
      this.eqLogged = true;
      const names = m.names();
      hilog.info(DOMAIN, TAG, 'eq sync: header=%{public}s pivot=%{public}d name=%{public}s '
        + 'pivots=%{public}d rows=%{public}d', m.id.header, m.pivot,
        m.pivot < names.length ? names[m.pivot] : 'none', names.length, m.rows(m.pivot).length);
    }


  }

  /**
   * `eqLive(m)` (MusicHost.kt:2498): the page is the top of the stack, at rest,
   * with no overlay and no running move — the only state in which a row press or
   * tap is delivered. The original's last clause (`fieldRun?.entry != true`) is
   * ported as the field run's own entry state.
   */
  eqLive(m: EqModel): boolean {
    const stack = this.stack;
    if (stack === null || stack.top === null) {
      return false;
    }
    return this.eqModelOf(stack.top) === m && stack.phase === Phase.Rest
      && stack.overlay === null && (this.pressStill || !stack.moving)
      && !(this.fieldRun !== null && this.fieldRun.entry);
  }

  /** `eqTap(m, line)` (MusicHost.kt:2494): the showing pivot's pane answers the line. */
  private eqTap(m: EqModel, line: EqLine): boolean {
    const pane = this.eqPane;
    const names: string[] = m.names();
    if (pane === null || m.pivot >= names.length) {
      return false;
    }
    const taken: boolean = pane.tap(names[m.pivot], line, this.actsOf(m));
    hilog.info(DOMAIN, TAG, 'eq tap: key=%{public}s taken=%{public}s', line.key, String(taken));
    return taken;
  }

  /** The `onHold` half of MusicHost.kt:2385: the showing pivot's pane answers the hold. */
  private eqHold(m: EqModel, line: EqLine): boolean {
    const pane = this.eqPane;
    const names: string[] = m.names();
    if (pane === null || m.pivot >= names.length) {
      return false;
    }
    const taken: boolean = pane.hold(names[m.pivot], line, this.actsOf(m));
    hilog.info(DOMAIN, TAG, 'eq hold: key=%{public}s taken=%{public}s', line.key, String(taken));
    return taken;
  }

  /** `actsOf(m)` (MusicHost.kt:2496): the page's own `EqActs`, made once. */
  private actsOf(m: EqModel): EqActs {
    let a: EqActs | undefined = this.eqActs.get(m);
    if (a === undefined) {
      a = new PaneActs(this, m);
      this.eqActs.set(m, a);
    }
    return a;
  }

  /**
   * The EQ page's layer (`EqLayer.kt:10-25` over `RowsLayer.kt:83-210`), kept for
   * as long as its model is: the layer owns the aim's own state and the list touch
   * it builds, so a frame must not rebuild it. `rebind` hands it the draw half the
   * paint draws from and the chrome this frame has, the way a recomposition
   * re-reads the parameters (RowsLayer.kt:83-91); `side()` runs once here, so the
   * first aim frame already has the scroll callback its dispatch lands on.
   *
   * `onTap` / `onHold` (MusicHost.kt:2384-2385) both go through `actsOf(m)`, the
   * host's `EqActs`.
   */
  private eqLayerFor(m: EqModel): RowsLayer<EqLine, EqLook> | null {
    const chrome = this.eqChrome;
    const ps = this.pageScale;
    if (chrome === null || ps === null) {
      return null;
    }
    const d = this.eqDrawNow(m);
    if (d === null) {
      return null;
    }
    const cached = this.eqLayer;
    if (cached !== null && this.eqLayerModel === m) {
      cached.rebind(d, chrome);
      cached.live = this.eqLive(m);
      return cached;
    }
    const layer = eqLayer(m, d, chrome, new EqPaneTrack(m), (): number => m.pane.px,
      (): number => Date.now(), this.eqLive(m), (line: EqLine): void => {
        // `onTap = { line -> if (eqTap(m, line)) m.glow.clear() }` (MusicHost.kt:2384).
        if (this.eqTap(m, line)) {
          m.glow.clear();
        }
      }, (line: EqLine): boolean => {
        // `onHold` (MusicHost.kt:2385): the pane's `hold`, and the glow goes when
        // it took the press.
        const held: boolean = this.eqHold(m, line);
        if (held) {
          m.glow.clear();
          this.dirty = true;
        }
        return held;
      });
    layer.side();
    this.eqLayer = layer;
    this.eqLayerModel = m;
    return layer;
  }

  /**
   * The draw half the EQ page's painter draws from, built the same way when
   * `sideOf` has not answered this model yet.
   */
  private eqDrawNow(m: EqModel): EqDraw | null {
    const d: EqDraw | null = this.eqDrawOf;
    if (d !== null && d.m === m) {
      return d;
    }
    const pane = this.eqPane;
    const ps = this.pageScale;
    if (pane === null || ps === null) {
      return null;
    }
    const built: EqDraw = eqDraw(m, ps, Accent.color(this.accentHue, this.accentOff), false,
      (): EqPane => pane);
    this.eqDrawOf = built;
    return built;
  }

  /**
   * `switchThumb(m, now)` (RowsLayer.kt:78-81): the scrollbar's fade — the page's
   * own, or the one the switch began with, riding the pivot motion's alpha.
   */
  private switchThumb(m: SettingsModel, now: number): number {
    if (m.switchAt === null || !m.switching(now)) {
      return m.fade.at(now);
    }
    return (m.motion.thumbIn(now) ? m.fade.at(now) : m.switchFade) * m.motion.thumbAlpha(now);
  }

  /**
   * The settings page's scrollbar (RowsLayer.kt:252-255): `ThumbLayer` over the
   * side that is showing, held while a sheet covers the page and following the
   * list only while it drops back or is carried into a sheet.
   */
  private drawSettingsThumb(canvas: drawing.Canvas, m: SettingsModel, d: SettingsDraw,
    entry: number, now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const side = m.side(now);
    // The top page's `frozen` at rest (Launcher.kt:307-309): the page is hidden
    // or a modal overlay is over it.
    const over = stack.overlay;
    const modal = over !== null && (over.kind === OverKind.Sheet || over.kind === OverKind.Dlg
      || over.kind === OverKind.Keyboard);
    const covered = (stack.jumpSettled || modal) && m.aimKind !== AimKind.Lift;
    const follow = m.aimKind === AimKind.Drop || m.aimKind === AimKind.Into;
    const bar = d.thumbAt(side, 0);
    if (this.settingsThumbProbe < 40) {
      this.settingsThumbProbe++;
      hilog.info(DOMAIN, TAG, 'settings thumb: side=%{public}d bar=%{public}s content=%{public}d '
        + 'view=%{public}d base=%{public}d alpha=%{public}s covered=%{public}s snap=%{public}d',
        side, bar === null ? 'none' : `${bar.y0}-${bar.y1}`, m.content(side), m.view, m.base(side),
        this.switchThumb(m, now).toFixed(3), String(covered), stack.snap);
    }
    if (bar === null) {
      return;
    }
    // `key(side, m.content(side))` (RowsLayer.kt:254): another side or another
    // list height is a new layer, so the hold starts over.
    const key = `${entry}:${side}:${m.content(side)}`;
    if (key !== this.settingsThumbKey) {
      this.settingsThumbKey = key;
      this.settingsThumbProps = null;
    }
    const props = (): ThumbProps =>
      thumbProps(d.thumbAt(side, m.paneOf(side).px), this.switchThumb(m, now));
    // Thumb.kt:134-142: while the page is covered the last props stand, unless
    // the stack snapped; `follow` lets the bar's y move with the list.
    const held = this.settingsThumbProps;
    let p: ThumbProps;
    if (!covered || held === null || this.settingsThumbSnap !== stack.snap) {
      p = props();
    } else if (follow) {
      p = new ThumbProps(props().y, held.alpha);
    } else {
      p = held;
    }
    this.settingsThumbProps = p;
    this.settingsThumbSnap = stack.snap;
    // The layer is a box at `Edges(rest.x0, 0, rest.x1, rest.y1 - rest.y0)`, moved
    // down by `p.y` and drawn at `p.alpha` (Thumb.kt:132-146).
    drawThumb(canvas, new drawing.Brush(),
      new ThumbRect(bar.x0, p.y, bar.x1, p.y + (bar.y1 - bar.y0)), p.alpha);
  }

  /**
   * The EQ page's scrollbar (RowsLayer.kt:252-255, reached through `EqLayer.kt`):
   * the same `ThumbLayer` the settings page gets — over the side that is showing,
   * held while a sheet covers the page, following the list only while it drops
   * back or is carried into a sheet. `rowsSwitchThumb` is the generic
   * `switchThumb(m, now)` of `RowsLayer.ets` (RowsLayer.kt:78-81), the same
   * function `drawSettingsThumb` runs for the settings page.
   */
  private drawEqThumb(canvas: drawing.Canvas, m: EqModel, d: EqDraw, entry: number, now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const side = m.side(now);
    // The top page's `frozen` at rest (Launcher.kt:307-309): the page is hidden
    // or a modal overlay is over it.
    const over = stack.overlay;
    const modal = over !== null && (over.kind === OverKind.Sheet || over.kind === OverKind.Dlg
      || over.kind === OverKind.Keyboard);
    const covered = (stack.jumpSettled || modal) && m.aimKind !== AimKind.Lift;
    const follow = m.aimKind === AimKind.Drop || m.aimKind === AimKind.Into;
    const bar = d.thumbAt(side, 0);
    if (this.eqThumbProbe < 40) {
      this.eqThumbProbe++;
      hilog.info(DOMAIN, TAG, 'eq thumb: side=%{public}d bar=%{public}s content=%{public}d '
        + 'view=%{public}d base=%{public}d alpha=%{public}s covered=%{public}s snap=%{public}d',
        side, bar === null ? 'none' : `${bar.y0}-${bar.y1}`, m.content(side), m.view, m.base(side),
        rowsSwitchThumb(m, now).toFixed(3), String(covered), stack.snap);
    }
    if (bar === null) {
      return;
    }
    // `key(side, m.content(side))` (RowsLayer.kt:254): another side or another
    // list height is a new layer, so the hold starts over.
    const key = `${entry}:${side}:${m.content(side)}`;
    if (key !== this.eqThumbKey) {
      this.eqThumbKey = key;
      this.eqThumbProps = null;
    }
    const props = (): ThumbProps =>
      thumbProps(d.thumbAt(side, m.paneOf(side).px), rowsSwitchThumb(m, now));
    // Thumb.kt:134-142: while the page is covered the last props stand, unless
    // the stack snapped; `follow` lets the bar's y move with the list.
    const held = this.eqThumbProps;
    let p: ThumbProps;
    if (!covered || held === null || this.eqThumbSnap !== stack.snap) {
      p = props();
    } else if (follow) {
      p = new ThumbProps(props().y, held.alpha);
    } else {
      p = held;
    }
    this.eqThumbProps = p;
    this.eqThumbSnap = stack.snap;
    // The layer is a box at `Edges(rest.x0, 0, rest.x1, rest.y1 - rest.y0)`, moved
    // down by `p.y` and drawn at `p.alpha` (Thumb.kt:132-146).
    drawThumb(canvas, new drawing.Brush(),
      new ThumbRect(bar.x0, p.y, bar.x1, p.y + (bar.y1 - bar.y0)), p.alpha);
  }

  /**
   * `settingsInfo`: what `rememberSettingsInfo` (SettingsActs.kt:232-246, :251,
   * :286-297) reads for the `output`, `system` and `library` pivots — the output
   * format only while playing, `noOutput` straight from the state, the engine's
   * `sound` block and its `outputs`. The port has no engine sound state, so
   * `sound` is the host's own block (`this.sound`, which starts from
   * `SOUND_DEFAULTS` — the original's own default preference block) while there is
   * a library, and null without one (the original's `st?.sound ?: noSound`,
   * SettingsActs.kt:239). The original additionally asks
   * `sound.takeIf { gen > 0L }` (:291): this port's generation only moves on a
   * mutation, so a cold start over a persisted library would keep every `sound`
   * row hidden for the life of the process — the same gate the port already drops
   * for `songs` below — so the library's presence stands in for it. The value
   * sheets' picks and `HostRangeRows.set` write the block back in-process
   * (`soundWithPick` / `soundWithBalance`); the original's `st.update(then)` has
   * no port, so nothing is persisted and nothing reaches the player.
   * `outputs` is the original's `Outputs()`. `eq` and `correction` are the
   * original's own no-source values, `eqValue(EqView())` = `off` (SettingsActs.kt:241-242,
   * EqView.kt:30-31, ui/eq/EngineEq.kt:56): this port has no EQ. There is no USB
   * permission offer, so `usbAsk` is false, and no `AppOffers` store, so `offered`
   * is the default. The `system` pivot's facts include the host's live ListenBrainz
   * connection state and online lyric / artist-photo toggles. Last.fm remains
   * unavailable without the private API pair from the original build. There is no
   * made-up mode or home-role offer; `version` is the
   * bundle's own version name, and `lyrics` is the host's own flag
   * (`this.lyricsOnline`, which starts at the original's own `FETCH_DEFAULT`
   * (Engines.kt:32) and is written by a pick). The `library` pivot's facts
   * come from the port's own library: `folders` from `roots()` (`lib?.roots ?:
   * noRoots`, SettingsActs.kt:232 — always empty here, so the folders sheet has
   * only its note line and `add folder`), `scanning` / `notRead` from `scan()`,
   * and `songs` from the Songs listing's total — the original reads that total only
   * once the library's generation is above zero (SettingsActs.kt:254-266), a gate
   * this port does not have anywhere else. `modes` is the host's own block
   * (`this.modes`, which starts from the original's own default `PlayPrefs()`);
   * the original reads `play.takeIf { source?.modes != null }` (SettingsActs.kt:303)
   * and this port's host always has the block, so the two rows are always built.
   * `look` reads the port's `LookStore` (`Look.of(values)` — the original reads
   * `Look.of(prefs.values.value, …)`, SettingsActs.kt:204), and the
   * `screens` pivot's guards (`lockRow`, `navRow`, `gestureRow`,
   * `photoSources`, `blocked`, `cache`, `picked`, `dreamRow`, `hidden`,
   * `homeEntries`) are the original's own defaults: this port has no photo
   * sources, no Android screen saver, no nav-bar or gesture settings and no
   * hidden-app / home-entry lists; `photo` is the host's own flag
   * (`this.artistPhoto`, which starts at the original's own `noFetch` and is
   * written by a pick, so the `clear cache` row follows it). The `power` pivot's facts: `sleepLeft` is read
   * from the player's own state on the player's clock (`sleepLeftMinutes`), `sleep`
   * is true because this port's player has the timer `caps.sleep` reports
   * (`Player.sleep(minutes)`), `dock` is false because the port has no dock to keep
   * the screen on for, and `card` is null.
   */
  /**
   * The `Look` values the settings page wrote, applied to what this port draws.
   *
   * The original reads `Look` straight from `Prefs` wherever it is needed; here
   * the values that reach the frame are taken once per write: the accent every
   * page side is built with, the quickplay panel, and the screen staying on
   * while music plays.
   */
  private applyLook(): void {
    const store: Map<string, string> = this.lookStore.read();
    const look: Look = Look.of(store);
    Lang.setZh(store.get('language') === 'zh');
    const lrev: number = Lang.rev();
    if (this.langAppliedRev < 0) {
      this.langAppliedRev = lrev;
    } else if (lrev !== this.langAppliedRev) {
      this.langAppliedRev = lrev;
      // Home ink, hub/settings chrome and page headers bake Word shapes from
      // the strings; a language change re-measures them (geometry rebuild).
      if (this.pageScale !== null) {
        this.rebuild();
      }
    }
    this.accentHue = look.accentHue;
    this.accentOff = look.accentOff;
    this.quickplayOn = look.quickplay;
    this.keepPlaying = look.keepPlaying;
    this.accent.setColor(Accent.color(this.accentHue, this.accentOff));
    // `edges = page.edgeBack && look.gestures` (Launcher.kt:1223): the arbiter reads
    // `swipes.edges` per press, so the live object is updated here rather than
    // waiting for a geometry rebuild to re-read it.
    if (this.swipes !== null) {
      this.swipes.edges = look.gestures;
    }
    // `snapshotFlow { Triple(lyricsStyle, noSynced, mvOffered) }` (MusicHost.kt:3523-3526)
    // mirrors the settings' lyric look into the lyric model; this port reads the
    // store on every write, so the same two values land here once per change.
    this.npModel.lyrics.style = look.lyricsStyle as number;
    this.npModel.lyrics.noSynced = look.noSynced as number;
    this.syncKeepScreen();
    this.dirty = true;
  }

  /**
   * `LaunchedEffect(look.black, still, musicHost.saverShown) { if (still &&
   * !musicHost.saverShown) Ink.scheme = if (look.black) Scheme.Black else Scheme.Dark }`
   * (Launcher.kt:1218), with `still = rest && stack.overlay == null &&
   * !stack.moving` (Launcher.kt:1216). The port has no Compose effect, so the
   * pump applies it on every frame it runs; the scheme only moves when the look
   * does, and only while the stack is still — a sheet or a running turn leaves
   * the old scheme up, as in the original.
   *
   * The saver half of the condition has no counterpart: this host never shows the
   * saver (`StackSaver.ets` has no `shown`), so it is read as false. The start-up
   * half (`FuneApp.kt:36`, the scheme from the persisted `Look`) is the same read
   * on the first still frame.
   */
  private syncInk(stack: PageStack<MusicEntry>): void {
    const still: boolean = stack.phase === Phase.Rest && stack.overlay === null && !stack.moving;
    if (!still) {
      return;
    }
    const rev: number = this.lookStore.revision();
    if (rev !== this.inkRev) {
      this.inkRev = rev;
      this.inkBlack = this.lookNow().black;
    }
    const scheme: Scheme = this.inkBlack ? Scheme.Black : Scheme.Dark;
    if (Ink.scheme !== scheme) {
      Ink.scheme = scheme;
      this.dirty = true;
    }
  }

  /** `on while playing` (Look.ON_WHILE_PLAYING): the window keeps the screen on. */
  private syncKeepScreen(): void {
    const win = this.win;
    if (win === null) {
      return;
    }
    const on: boolean = this.keepPlaying && this.settingsState().playing;
    if (on === this.keepOn) {
      return;
    }
    this.keepOn = on;
    try {
      win.setWindowKeepScreenOn(on);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'keep screen on: %{public}s', JSON.stringify(e));
    }
  }

  private settingsInfo(): SettingsInfo {
    const st: PlayState = this.settingsState();
    const lib: LocalLibrary | null = this.lib;
    const scan: ScanProgress | null = lib === null ? null : lib.scan().get();
    // The argument order is `SettingsInfo`'s, which is the original's field order:
    // folders, scanning, songs, version, homeHeld, homeOffered, output, outputs,
    // sound, usbAsk, micOff, eq, scrobble, lyrics, madeUp, notRead, photo, look,
    // sleepLeft, sleep, modes, correction, lockRow, dock, navRow, sources,
    // gestureRow, card, photoSources, blocked, cache, picked, noOutput, dreamRow,
    // hidden, homeEntries, offered.
    return new SettingsInfo(lib === null ? [] : folders(lib.roots().get()),
      scan === null ? false : scan.running,
      lib === null ? -1 : lib.view().page(Listing.songs(), 0, 0).total, this.appVersion, false,
      false, st.playing ? st.output : null, new Outputs([Output.SYSTEM]),
      lib === null ? null : this.sound, false, false,
      this.eqEngine === null ? OFF : eqValueText(this.eqEngine.view().get()),
      this.onlineScrobbler === null ? new ScrobbleView() : this.onlineScrobbler.view(),
      this.lyricsOnline, null, scan === null ? 0 : scan.notRead, this.artistPhoto,
      this.lookNow(),
      this.sleepLeftNow(), true, this.modes,
      this.correctionEngine === null ? OFF : eqValueText(this.correctionEngine.view().get()),
      false, false, true,
      this.lyricPrefs.rows(), true, null, this.artPhotoSources(),
      this.artistPhotoSource === null ? 0 : this.artistPhotoSource.blockedCount(),
      this.artCacheUse(),
      this.artistPhotoSource === null ? 0 : this.artistPhotoSource.pickedCount(),
      st.noOutput, false, [], [], new Offered());
  }

  /**
   * Now Playing's 静态 MV takeover: while the Mv lyric style is active and the
   * page is at rest, draw the shared cover-wall MV over the page (the same
   * stage the artist page and saver use), with its big lyric line.
   */
  /** 静态 MV 接管 Now Playing 的判定（绘制、返回键、触摸退出共用同一口径）。 */
  private npMvDue(now: number): boolean {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const m = this.npModel;
    const l = m.lyrics;
    if (stack === null || top === null || !isNp(top) || stack.phase !== Phase.Rest
      || stack.taken || stack.overlay !== null || this.saverVisible || this.entry !== null) {
      return false;
    }
    const shown = m.shownAt(now);
    const f = l.form(shown.track, false);
    return !m.variant && !m.variantFading(now) && !l.fading(now)
      && (f === LyricsForm.Mv || f === LyricsForm.Zune);
  }

  /** 退出静态 MV 接管回到 Now Playing（原版点一下屏幕 / 按返回都会走这里）。 */
  private npExitTakeover(): boolean {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (top === null || !isNp(top)) {
      return false;
    }
    const now = Date.now();
    if (this.npMvDue(now)) {
      this.npLyricsToggle(0);
      this.lastBackAt = now;
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'np mv: exit to now playing');
      return true;
    }
    return false;
  }

  private drawNowPlayingMv(canvas: drawing.Canvas, now: number, s: Scale): boolean {
    const stack = this.stack;
    const m = this.npModel;
    const l = m.lyrics;
    const shown = m.shownAt(now);
    const f = l.form(shown.track, false);
    const due = this.npMvDue(now);
    if (!due) {
      MV_STAGE.leave('np');
      return false;
    }
    if (this.saver === null && this.saverScale !== null) {
      this.saver = new Saver(this.saverScale);
      this.saver.setPosition((): number => this.volPosMs(this.saverNow));
    }
    if (this.saver === null) {
      return false;
    }
    const words = this.npMvWords.of(l, shown.track, m.variant, f === LyricsForm.Mv,
      shown.durationMs);
    const w0 = words === undefined ? MV_STAGE.mv.words : words;
    const mv = MV_STAGE.activate('np', now, (): number => this.volPosMs(now), w0);
    if (words !== undefined) {
      mv.setWords(words);
    }
    mv.step(now);
    const artPm = this.npArtImg === null ? null : this.npArtImg.pixelMap();
    this.saver.drawMvOverlay(canvas, now, artPm);
    return true;
  }

  /** M18: paint the shared MV cover wall behind the artist page; true while active. */
  private drawArtistMv(canvas: drawing.Canvas, now: number, s: Scale): boolean {
    const lyr = this.npModel.lyrics;
    const shown = this.npModel.shownAt(now);
    const mvDue = lyr.styleNow() === LyricsStyle.Mv && lyr.lyricsOn() && !this.npModel.variant
      && lyr.timed(shown.track, false);
    if (!mvDue) {
      MV_STAGE.leave('artist');
      return false;
    }
    const words = this.artistWords.of(lyr, shown.track, this.npModel.variant, true, shown.durationMs);
    const w0 = words === undefined ? MV_STAGE.mv.words : words;
    const mv = MV_STAGE.activate('artist', now, (): number => this.volPosMs(now), w0);
    if (words !== undefined) {
      mv.setWords(words);
    }
    mv.step(now);
    const artPm = this.npArtImg === null ? null : this.npArtImg.pixelMap();
    const lookNow = this.lookNow();
    mv.drawShared(canvas, now, artPm, canvas.getWidth(), canvas.getHeight(), this.statusBrush,
      lookNow.saverBlur ? 0.45 : 0.78);
    return true;
  }

  /** `Lyrics.setOffset`: per-track lyric offsets persisted across restarts (M21-5). */
  private lyricOffsets: LyricsOffsetStore | null = null;

  /** An EQ edit reaches the renderer's PCM stage on the very next buffer. */
  private eqChanged(correction: boolean, v: EqView): void {
    const curve: EqCurve | null = v.on ? v.shown : null;
    if (this.transport !== null) {
      this.transport.applyEq(correction, v);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'eq changed: slot=%{public}s on=%{public}s key=%{public}s bands=%{public}d',
      correction ? 'correction' : 'eq', String(v.on), v.key, curve === null ? 0 : curve.filters.length);
  }

  /** `art.sources`: the four photo sources in stored order (commons/deezer/fanart.tv/youtube). */
  private artPhotoSources(): SettingsSource[] {
    const src = this.artistPhotoSource;
    if (!this.artistPhoto || src === null) {
      return [];
    }
    const rows: ArtSource[] = src.sources();
    const out: SettingsSource[] = [];
    for (let i = 0; i < rows.length; i++) {
      const s = rows[i];
      out.push(new SettingsSource(s.id, s.label, s.on, s.key, null));
    }
    return out;
  }

  /** Maps a settings row's key to the photo source id, or null. */
  private photoSourceIdOf(key: SettingKey): string | null {
    if (key === SettingKey.PhotoCommons) {
      return 'commons';
    }
    if (key === SettingKey.PhotoDeezer) {
      return 'deezer';
    }
    if (key === SettingKey.PhotoFanartTv) {
      return 'fanarttv';
    }
    if (key === SettingKey.PhotoYouTube) {
      return 'youtube';
    }
    return null;
  }

  /** `usage().total` with the field names `SettingsUse` carries. */
  private artCacheUse(): SettingsUse | null {
    const src = this.artistPhotoSource;
    if (src === null) {
      return null;
    }
    const u: ArtUsage = src.usage();
    return new SettingsUse(u.photos, u.bytes);
  }

  /**
   * The player, library, `Look`-store and `sound` facts `settingsInfo` is built
   * from, as one comparable word. The other `system` and `display` pivots' facts
   * do not enter it: this port has no store behind them, so they are the same for
   * the life of the process. `sleepLeft` does: a running timer drops a minute at a
   * time and the `sleep timer` row's value is the minutes it still has. So do the
   * nine fields of the `sound` block a pick or `rows.set` writes
   * (`soundWithPick` / `soundWithBalance`): without them the rows a write rebuilt
   * would not reach the page. The block's other fields have no writer in this
   * port, so they stay out. And so do the two fields of the `modes` block a pick
   * writes (`pickedThrough` / `pickedResume`); its `list` has no writer here, so
   * it stays out too. The two host flags a pick writes enter it as well
   * (`lyricsOnline` / `artistPhoto`): `artist photo` also builds the
   * `clear cache` row, so the rows a write rebuilt would not reach the page
   * without them.
   */
  private settingsInfoSig(): string {
    const st: PlayState = this.settingsState();
    const out: Format | null = st.playing ? st.output : null;
    const lib: LocalLibrary | null = this.lib;
    const scan: ScanProgress | null = lib === null ? null : lib.scan().get();
    const songs: number = lib === null ? -1 : lib.view().page(Listing.songs(), 0, 0).total;
    const s: Sound = this.sound;
    const m: PlayPrefs = this.modes;
    const scrobbler = this.onlineScrobbler === null ? null : this.onlineScrobbler.view();
    const scrobSig = scrobbler === null ? '-'
      : `${scrobbler.listenBrainz ? 1 : 0}:${scrobbler.listenBrainzUser}:${scrobbler.queued}`;
    return `${st.playing ? 1 : 0}|${out === null ? '-' : out.toString()}|${st.noOutput ? 1 : 0}|` +
      `${scan === null ? '-' : (scan.running ? 1 : 0)}|${scan === null ? 0 : scan.notRead}|${songs}|` +
      `${this.lookStore.revision()}|${Lang.rev()}|${this.sleepLeftNow()}|` +
      `${scrobSig}|` +
      `${s.crossfeed}|${s.tube}|` +
      `${s.replayGain}|${s.width}|${s.crossfadeMs}|${s.priority}|${s.volumeStep}|${s.maxVolume}|` +
      `${s.powerOnVolume}|${s.balance}|${m.through}|${m.resume}|` +
      `${this.lyricsOnline ? 1 : 0}|${this.artistPhoto ? 1 : 0}|${this.artCacheSig()}|` +
      `${this.lyricPrefs.lrclib ? 1 : 0}${this.lyricPrefs.netease ? 1 : 0}${this.lyricPrefs.order.join(',')}|` +
      `${this.eqEngine === null ? '-' : eqValueText(this.eqEngine.view().get())}|` +
      `${this.correctionEngine === null ? '-' : eqValueText(this.correctionEngine.view().get())}`;
  }

  /** The cache / blocked / picked counts the art rows show. */
  private artCacheSig(): string {
    const src = this.artistPhotoSource;
    if (src === null) {
      return '-';
    }
    const u: ArtUsage = src.usage();
    return `${u.photos}:${u.bytes}:${src.blockedCount()}:${src.pickedCount()}`;
  }

  /** The whole published `PlayState` (`ShellTransport.state()` is the page's narrowed view). */
  private settingsState(): PlayState {
    const tr = this.transport;
    return tr === null ? PlayState.NONE : tr.player.current;
  }

  /** `rememberSettingsChrome` (SettingsLayer.kt:29-33): the strip follows `m.names()`. */
  private rebuildSettingsChrome(page: Scale, names: string[]): void {
    this.settingsChrome = settingsChrome(chromeOf(page, SETTINGS, names), HeaderLook.Settings);
    this.settingsChromeNames = names;
  }

  /**
   * `types.eq.chromes` (MusicHost.kt:3907-3917): an EQ page's header is the
   * pane's slot word, and its strip lists the pane's pivots.
   */
  private rebuildEqChrome(page: Scale, header: string, names: string[]): void {
    this.eqChrome = settingsChrome(chromeOf(page, header, names), HeaderLook.Page);
    this.eqChromeNames = names;
  }

  /** Are these two word lists the same strip? */
  private sameWords(a: string[], b: string[]): boolean {
    if (a.length !== b.length) {
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }

  /**
   * The `live` every page layer hands to its `PageChrome` (HubLayer.kt:654,
   * ArtistLayer.kt:395, AlbumLayer.kt:417, ListPaneLayer.kt:247): the page is the
   * top of the stack, at rest, with no overlay and no running move — the only
   * state in which `onHeader` is `onBack` instead of null. Same four clauses as
   * `settingsLive` / `eqLive`, keyed on the entry itself.
   */
  private pageLive(top: MusicEntry): boolean {
    const stack = this.stack;
    if (stack === null) {
      return false;
    }
    return stack.top === top && stack.phase === Phase.Rest
      && stack.overlay === null && (this.pressStill || !stack.moving);
  }

  /**
   * `settingsLive(m)` (MusicHost.kt:1210): the page is the top of the stack, at
   * rest, with no overlay and no running move — the only state in which a row
   * press or tap is delivered. `stack.moving` counts the asks the stack has queued
   * and not yet run, and this port's gate queues `touchDown()`'s ask before it
   * dispatches the press (see `pressStill`), so the press's own ask does not make
   * the page dead.
   */
  private settingsLive(m: SettingsModel): boolean {
    const stack = this.stack;
    if (stack === null || stack.top === null) {
      return false;
    }
    return this.settingsModelOf(stack.top) === m && stack.phase === Phase.Rest
      && stack.overlay === null && (this.pressStill || !stack.moving);
  }

  /**
   * `settingsHold(m, row)` (MusicHost.kt:1208): `settingsLive(m) &&
   * settingsPage(m.id).rows.hold(row)` — `PlayerRows.hold` (PlayerRows.kt:37-40)
   * answers true for the `Rescan` key alone, and then asks for the rebuild dialog.
   */
  private settingsHold(m: SettingsModel, row: SettingRow): boolean {
    if (!this.settingsLive(m) || (row.key as SettingKey) !== SettingKey.Rescan) {
      return false;
    }
    this.rebuildAsk();
    return true;
  }

  /**
   * `rowAt(y, i)` (RowsLayer.kt:173-178) for the host's one press handler: the row
   * whose box holds the finger. The original adds the list's own scroll
   * (`scrollOf(state, tops)`); the port has no `LazyListState`, so the pane's `px`
   * is the scroll. A press outside the band, or below the content, hits no row.
   */
  private settingsRowAt(m: SettingsModel, y: number): number {
    const s = this.pageScale;
    if (s === null) {
      return -1;
    }
    const top = px(s.board.page_contentTop, s.ppu);
    const bottom = px(s.stdContentBottom, s.stdPpu);
    if (y < top || y >= bottom) {
      return -1;
    }
    const c = Math.trunc(y - top) + m.pane.px;
    return settingRowAt(m.tops(m.pivot), m.content(m.pivot), c);
  }

  /**
   * The EQ page's `rowAt(y, i)` (RowsLayer.kt:173-178) for the host's one press
   * handler, the same hit test the settings page uses: the row whose box holds the
   * finger, inside the band the painter draws (`EqDraw.top` / `bottom`).
   */
  private eqRowAt(m: EqModel, y: number): number {
    const s = this.pageScale;
    if (s === null) {
      return -1;
    }
    const top = px(s.board.page_contentTop, s.ppu);
    const bottom = px(s.stdContentBottom, s.stdPpu);
    if (y < top || y >= bottom) {
      return -1;
    }
    const c = Math.trunc(y - top) + m.pane.px;
    return settingRowAt(m.tops(m.pivot), m.content(m.pivot), c);
  }

  /**
   * The settings page's `RowsLayer` (RowsLayer.kt:83-210), kept for as long as its
   * model is: the layer owns the aim's own state and the list touch it builds, so a
   * frame must not rebuild it. `rebind` hands it the draw half the paint draws from
   * and the chrome this frame has, the way a recomposition re-reads the parameters
   * (RowsLayer.kt:83-91); `side()` runs once here, so the first aim frame already
   * has the scroll callback its dispatch lands on.
   */
  private settingsLayerFor(se: SettingsModel): RowsLayer<SettingRow, SettingLook> | null {
    const chrome = this.settingsChrome;
    const ps = this.pageScale;
    if (chrome === null || ps === null) {
      return null;
    }
    const d = this.settingsDrawNow(se);
    if (d === null) {
      return null;
    }
    const cached = this.settingsLayer;
    if (cached !== null && this.settingsLayerModel === se) {
      cached.rebind(new SettingsLayerDraw(d), chrome);
      cached.live = this.settingsLive(se);
      return cached;
    }
    const layer = new RowsLayer<SettingRow, SettingLook>(se, new SettingsLayerDraw(d), chrome,
      new SettingsPaneTrack(se), (): number => se.pane.px, (): number => Date.now(),
      this.settingsLive(se), (row: SettingRow): void => {
        if (this.settingsTap(se, row)) {
          // `onTap = { r -> if (settingsTap(m, r)) m.glow.clear() }` (MusicHost.kt:2365).
          se.glow.clear();
        }
      }, (row: SettingRow): boolean => {
        // `onHold = { r -> settingsHold(m, r).also { if (it) m.glow.clear() } }`
        // (MusicHost.kt:2366).
        const held: boolean = this.settingsHold(se, row);
        if (held) {
          se.glow.clear();
          this.dirty = true;
        }
        return held;
      });
    layer.side();
    this.settingsLayer = layer;
    this.settingsLayerModel = se;
    return layer;
  }

  /**
   * The draw half the settings page's painter draws from, built the same way when
   * `sideOf` has not answered this model yet.
   */
  private settingsDrawNow(se: SettingsModel): SettingsDraw | null {
    const ps = this.pageScale;
    if (ps === null) {
      return null;
    }
    const accent = Accent.color(this.accentHue, this.accentOff);
    const d: SettingsDraw | null = this.settingsDrawOf;
    // 复用键：同一 model、同一页面 Scale（只在 rebuild 换窗/避让区时重建）、
    // 同一 accent。draw 的 inks memo 只活在 draw 实例上，原来 sideOf 每帧把
    // settingsDrawOf 置 null 后重建，memo 每帧作废，静止帧也要把可见枢轴的
    // 每一行重 ink 一遍；键住这三样后 memo 跨帧存活，换 accent 或转屏时
    // 自动失效重建。
    if (d !== null && d.m === se && this.settingsDrawScale === ps && d.accent === accent) {
      return d;
    }
    const built: SettingsDraw = settingsDraw(se, ps, accent, false);
    this.settingsDrawOf = built;
    this.settingsDrawScale = ps;
    return built;
  }

  /**
   * `settingsTap(m, row)` (MusicHost.kt:1212-1236).
   *
   * `stack.fromRow(...) { rows.open(row) }` — the morph that leaves the row — is
   * `openSettingsRow` here: the settings painter's `rowSide` answers null
   * (`pageSideOf` / `headerSide` are not ported) and a settings sheet is an
   * overlay, not a `T3` push, so the original passes -1 and the armed row is
   * never read. `rows.action(row.key)` runs the row's `SettingsAct`: `Rescan` is
   * `rescan()`, `ArtCredits` / `ClearCache` stop at the original's own
   * `photos() ?: return`, and the other Action keys' acts go through the app-side
   * settings store, which is not ported, so their tap is logged and does nothing
   * else.
   * A Range row without swatches opens `RangeAdjust` on the host's adjust overlay
   * (`openAdjust` / `rangeEnd` / `rangeLeft`), whose `rows` are the host's own
   * `HostRangeRows`: live pivots and a `set` that writes the `sound` block.
   */
  private settingsTap(m: SettingsModel, row: SettingRow): boolean {
    this.settingsSigForce = true;
    if (this.openSettingsRow(row)) {
      return true;
    }
    if (row.kind === SettingKind.Action) {
      // `rows.action(row.key)` (PlayerRows.kt:42-44) finds the row by key and runs
      // `actOf(row)` (SettingsModel.kt:638-656) through `act` (SettingsActs.kt:544-...).
      const key: SettingKey = row.key as SettingKey;
      if (key === SettingKey.Rescan) {
        this.rescan();
      } else if (key === SettingKey.ArtCredits) {
        this.actArtCredits();
      } else if (key === SettingKey.ClearCache) {
        this.actClearCache();
      } else if (key === SettingKey.ArtBlocked) {
        this.actBlockedList();
      } else if (key === SettingKey.ArtPicked) {
        this.actPickedList();
      } else {
        hilog.info(DOMAIN, TAG, 'settings tap: key=%{public}s action (store not ported)', row.key);
      }
      return true;
    }
    if (!row.editable) {
      hilog.info(DOMAIN, TAG, 'settings tap: key=%{public}s kind=%{public}d not editable', row.key,
        row.kind);
      return false;
    }
    if (row.kind === SettingKind.Range && row.swatches.length === 0) {
      // `openAdjust(m, RangeAdjust(row, rows, m, rangeHud, row.level, ::rangeEnd, scope))`
      // (MusicHost.kt:1221). The original's `rows` is the app's settings store,
      // whose `pivots` is a `State` the model reads at every call — that is what
      // lets `tap` adopt the level its own write produced — so the host hands it
      // live rows and its own `set`.
      return this.openAdjust(m, new RangeAdjust(row,
        new HostRangeRows((): RowPivot<SettingRow>[] => settingRows(this.settingsInfo()),
          (key: string, value: string): void => this.rangeSet(key, value)),
        m, this.rangeHud, row.level, (typed: boolean): void => this.rangeEnd(typed)));
    }
    if (row.kind === SettingKind.Draft) {
      // `rows.open(row)` -> `actOf(row)` -> `SettingsAct.Value(SettingKey.Sleep)` ->
      // `show(sleepSheet(i, true), Live.Sleep)` (PlayerRows.kt:27-33,
      // SettingsModel.kt:654, SettingsActs.kt:763). The sheet the host itself
      // would build for a `Draft` row (`valueSheet`) never opens: the app's
      // `open` answers true for the key, so MusicHost.kt:1228's `rows.draft` —
      // which `PlayerRows` does not override — has no caller in the original
      // either.
      const sh: SettingSheet = sleepSheet(this.settingsInfo(), true);
      const o = this.openSettingSheet(sh, (i: number): boolean => this.pickedSleep(sh, i));
      this.sleepLive = o !== null;
      return o !== null;
    }
    if (row.words.length === 0) {
      return false;
    }
    const o = this.openSettingSheet(valueSheet(row), (i: number): boolean => {
      const n: number = row.values.length;
      const k: number = row.kind === SettingKind.Steps ? n - 1 - i : i;
      const v: string | null = k >= 0 && k < n ? row.values[k] : null;
      if (v === null) {
        return true;
      }
      if (!m.holds(row.key)) {
        return true;
      }
      // `rows.set(row.key, v)` (MusicHost.kt:1228) -> `pick(key, pickOf(key, v) ?:
      // return false)` (SettingsActs.kt:820) -> `lookPick(key, i)?.let(look)`
      // (:786-789): the look keys are written into the store. The two fetch keys
      // (:781-782) and the two play-mode keys have arms of their own (:790-799),
      // and the keys `pick` answers with
      // `Sound.withPick` fall into its last branch (:800-803),
      // `st.sound.value.withPick(key, i)?.let { then -> offer("sound") { st.update(then) } }`,
      // which the port answers in-process — the engine update is not ported. Every
      // other key is logged and does nothing. The original's `set` is a suspend
      // function whose answer is whether the sheet stays open; closing it is the
      // `menuOpens == opens` answer it gives when nothing else opened while it wrote.
      const key: SettingKey = row.key as SettingKey;
      // `set`: `if (key in SOURCE_KEYS) return source(key, word)` (SettingsActs.kt:816, :825-838).
      if (key === SettingKey.LyricsSource1 || key === SettingKey.LyricsSource2) {
        const at = key === SettingKey.LyricsSource1 ? 0 : 1;
        const id: string = SRC_ORDER[at];
        if (v === 'move up') {
          this.lyricPrefs = this.lyricPrefs.moved(id, -1);
        } else if (v === 'move down') {
          this.lyricPrefs = this.lyricPrefs.moved(id, 1);
        } else {
          this.lyricPrefs = this.lyricPrefs.withSource(id, v === 'on');
        }
        this.lyricSourceStore.save(this.lyricPrefs);
        this.lyricAskedTrack = -1;
        this.requestOnlineLyrics();
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s word=%{public}s '
          + '-> lrclib=%{public}s netease=%{public}s order=%{public}s', row.key, v,
          String(this.lyricPrefs.lrclib), String(this.lyricPrefs.netease),
          this.lyricPrefs.order.join(','));
        return true;
      }
      const at: number | null = pickOf(key, v);
      const change: Map<string, string> | null = at === null ? null : lookPick(key, at);
      if (change !== null) {
        this.lookStore.write(change);
        this.applyLook();
        hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d value=%{public}s '
          + '-> look store', row.key, i, v);
        return true;
      }
      // `SettingKey.LyricsOnline -> lyrics()?.let { l -> feature("lyrics online") { l.setFetch(i == 1) } }`
      // and `SettingKey.ArtistPhoto -> photos()?.let { p -> feature("artist photo") { p.setOn(i == 1) } }`
      // (SettingsActs.kt:781-782). The port has neither source, so the host's own
      // flag takes the write; `feature` only logs a store this port does not have.
      if (at !== null && key === SettingKey.LyricsOnline) {
        this.lyricsOnline = at === 1;
        this.lookStore.write(new Map<string, string>([['lyricsOnline', this.lyricsOnline ? 'on' : 'off']]));
        if (!this.lyricsOnline) {
          this.lyricAskedTrack = -1;
        } else {
          this.lyricAskedTrack = -1;
          this.requestOnlineLyrics();
        }
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d value=%{public}s '
          + '-> lyrics block', row.key, i, v);
        return true;
      }
      if (at !== null && key === SettingKey.ArtistPhoto) {
        this.artistPhoto = at === 1;
        this.lookStore.write(new Map<string, string>([['artistPhoto', this.artistPhoto ? 'on' : 'off']]));
        if (!this.artistPhoto) {
          this.npPhotoTrack = -1;
          this.npPhotoImg = null;
          this.npPhotoRef = null;
          this.npBackdrop.set(null, Date.now());
        }
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d value=%{public}s '
          + '-> photo block', row.key, i, v);
        return true;
      }
      if (at !== null && key === SettingKey.PlayThrough) {
        return this.pickThrough(at, v);
      }
      if (at !== null && key === SettingKey.Resume) {
        return this.pickResume(at, v);
      }
      const next: Sound | null = at === null ? null : soundWithPick(this.sound, key, at);
      if (next === null) {
        hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d value=%{public}s '
          + '(acts not ported)', row.key, i, v);
        return true;
      }
      this.sound = next;
      this.dirty = true;
      this.soundStore.save(this.sound);
      if (this.transport !== null) {
        this.transport.applySound(this.sound);
      }
      if (key === SettingKey.MaxVolume) {
        // core.cpp:2981 — `gate_.cap_all(sound_.max_volume)` on change.
        const mx = this.volMax();
        const cap = this.volCap(mx);
        if (mx > 0 && this.volIndex() > cap) {
          this.volWrite(cap, (): void => {
          }, (): void => {
          });
        }
      }
      hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d value=%{public}s '
        + '-> sound block', row.key, i, v);
      return true;
    });
    // `instantOver = o.takeIf { row.instant }` (MusicHost.kt:1232).
    this.instantOver = o !== null && row.instant ? o : null;
    return o !== null;
  }

  /**
   * `rescan()` (SettingsActs.kt:486-493): `val s = scans() ?: return log("rescan: no
   * player")`. This port's scan source is the library's own files
   * (`LocalLibrary.rescanAll`), which re-reads every tag and drops the files that
   * are gone; with no library there is no scan source, and the answer is the
   * original's log line.
   */
  private rescan(): void {
    const lib = this.lib;
    if (lib === null) {
      hilog.info(DOMAIN, TAG, 'rescan: no player');
      return;
    }
    this.importing = true;
    lib.rescanAll().then((n: number) => {
      hilog.info(DOMAIN, TAG, 'rescan: %{public}d readable', n);
      this.importing = false;
      this.refreshLibrary();
    }).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'rescan failed: %{public}s', JSON.stringify(e));
      this.importing = false;
    });
  }

  /**
   * `rebuildAsk()` (SettingsActs.kt:495-497): the dialog opens unless a folder is
   * not present. `show` (:392-396) leaves `live` null, so nothing rebuilds the
   * dialog while it is open.
   */
  private rebuildAsk(): void {
    if (this.folderOut(this.settingsInfo().folders)) {
      return;
    }
    const sh: SettingSheet = rebuildSheet();
    this.openSettingSheet(sh, (i: number): boolean => this.pickedRebuild(sh, i));
  }

  /**
   * `rebuild()` (SettingsActs.kt:499-512): `folderOut` first, then the same
   * `scans() ?: return log("rebuild: no player")` as `rescan`. The host's own
   * `rebuild` is the geometry rebuild, so this one carries the settings prefix;
   * the library's own `rebuild` drops the index and re-reads the files it named.
   */
  private settingsRebuild(): void {
    if (this.folderOut(this.settingsInfo().folders)) {
      return;
    }
    const lib = this.lib;
    if (lib === null) {
      hilog.info(DOMAIN, TAG, 'rebuild: no player');
      return;
    }
    this.importing = true;
    lib.rebuild().then((added: number) => {
      hilog.info(DOMAIN, TAG, 'rebuild: %{public}d songs after re-reading the files', added);
      this.importing = false;
      this.refreshLibrary();
    }).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'rebuild failed: %{public}s', JSON.stringify(e));
      this.importing = false;
    });
  }

  /**
   * `folderOut(folders)` (SettingsActs.kt:514-518): a folder that is not there
   * says so and stops the ask. The port's roots are always reported present
   * (`LocalLibrary.rootsOf`), so a revoked grant shows up as a folder that lists
   * nothing rather than as this toast.
   */
  private folderOut(folders: SettingsFolder[]): boolean {
    for (let i = 0; i < folders.length; i++) {
      if (!folders[i].available) {
        // `toast(NOT_PRESENT, out.name)` — `NOT_PRESENT` is SettingsActs.kt:175.
        this.showToast('folder not present', folders[i].name, false);
        return true;
      }
    }
    return false;
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for `rebuildSheet`: the acts are
   * `SettingsAct.Rebuild` and null, so `rebuild` runs `rebuild()` and `cancel`
   * does nothing. Nothing else is shown, so the dialog closes either way.
   */
  private pickedRebuild(sh: SettingSheet, i: number): boolean {
    const word: string = i >= 0 && i < sh.items.length ? sh.items[i] : '';
    if (word === 'rebuild') {
      this.settingsRebuild();
    }
    hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s',
      sh.title, i, word);
    return true;
  }

  /**
   * `pick`'s `PlayThrough` arm (SettingsActs.kt:790-794): `pickedThrough(i)`,
   * then `lists(m)` for `Playlist` — the playlists chooser is not ported, so it
   * only logs — and otherwise `through { it.copy(through = t) }` (:475-478),
   * which is `m.set(prefs(m.prefs.value))`. The host owns the block, so the write
   * is a new `PlayPrefs` carrying the picked `through`; the `feature("play
   * through")` wrapper only logs a `Disconnected` / `Refused` from a store this
   * port does not have.
   */
  private pickThrough(i: number, word: string): boolean {
    const t: PlayThrough | null = pickedThrough(i);
    if (t === null) {
      return true;
    }
    if (t === PlayThrough.Playlist) {
      // `lists(m)` (SettingsActs.kt:409-425): the playlist chooser over favourites
      // and the user's playlists; a pick writes `through = Playlist, list = chosen`.
      // The chooser swaps onto the open sheet, so the value sheet stays up when the
      // swap succeeded (folders -> remove folder does the same).
      return !this.openPlaylistThrough();
    }
    this.modes = new PlayPrefs(t, this.modes.list, this.modes.resume);
    this.playStore.savePrefs(this.modes);
    if (this.transport !== null) {
      this.transport.applyPrefs(this.modes, this.playStore);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'settings pick: key=PlayThrough i=%{public}d value=%{public}s '
      + '-> modes block', i, word);
    return true;
  }

  /** `throughSheet(playlists(l), list)` (SettingsModel.kt:848): favourites + playlists. */
  private openPlaylistThrough(): boolean {
    const lib: LocalLibrary | null = this.lib;
    const lists: PlaylistRec[] = lib === null ? [] : lib.playlists();
    const titles: string[] = ['favorites'];
    for (let i = 0; i < lists.length; i++) {
      titles.push(lists[i].name);
    }
    const cur: Listing | null = this.modes.list;
    let mark: number = -1;
    if (cur !== null) {
      if (cur.kind === Listing.FAVORITES) {
        mark = 0;
      } else if (cur.kind === Listing.PLAYLIST_TRACKS) {
        for (let i = 0; i < lists.length; i++) {
          if (lists[i].id === cur.id) {
            mark = i + 1;
            break;
          }
        }
      }
    }
    const sh: SettingSheet = throughSheet(titles, mark);
    const ok: boolean = this.reopenSettingSheet(this.sheet, sh,
      (i: number): boolean => this.pickedThroughList(sh, i, lists));
    if (!ok) {
      hilog.warn(DOMAIN, TAG, 'playlist through: chooser could not open');
    }
    return ok;
  }

  /** A playlist picked in `throughSheet`: `through = Playlist, list = Listing`. */
  private pickedThroughList(sh: SettingSheet, i: number, lists: PlaylistRec[]): boolean {
    if (i < 0 || i >= sh.items.length) {
      return true;
    }
    const listing: Listing = i === 0
      ? Listing.favorites() : Listing.playlistTracks(lists[i - 1].id);
    this.modes = new PlayPrefs(PlayThrough.Playlist, listing, this.modes.resume);
    this.playStore.savePrefs(this.modes);
    if (this.transport !== null) {
      this.transport.applyPrefs(this.modes, this.playStore);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'settings pick: key=PlayThrough i=%{public}d value=%{public}s '
      + '-> playlist through kind=%{public}d id=%{public}d', i, sh.items[i], listing.kind, listing.id);
    return true;
  }

  /**
   * `pick`'s `Resume` arm (SettingsActs.kt:795-799): `pickedResume(i)` and
   * `feature("resume") { m.set(m.prefs.value.copy(resume = r)) }`. As with
   * `pickThrough`, the host's own block is replaced.
   */
  private pickResume(i: number, word: string): boolean {
    const r: ResumeMode | null = pickedResume(i);
    if (r === null) {
      return true;
    }
    this.modes = new PlayPrefs(this.modes.through, this.modes.list, r);
    this.playStore.savePrefs(this.modes);
    if (this.transport !== null) {
      this.transport.applyPrefs(this.modes, this.playStore);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'settings pick: key=Resume i=%{public}d value=%{public}s '
      + '-> modes block', i, word);
    return true;
  }

  /**
   * `openAdjust(m, src)` (MusicHost.kt:1257-1267): the row adjust shows on the
   * host's HUD. `require(src.hud === rangeHud)` holds by construction here — the
   * source is built with `this.rangeHud`. The original takes `RowsPage<*>` and
   * `RowAdjust`; the settings page's source is a `RangeAdjust` and an EQ row's is
   * the kit's `EqRowAdjust`.
   */
  private openAdjust(m: SettingsModel | EqModel, src: RangeAdjust | EqRowAdjust): boolean {
    const stack = this.stack;
    if (stack === null || stack.taken) {
      return false;
    }
    if (!src.open(Date.now())) {
      return false;
    }
    stack.open(this.rangeOver, false, false, (): void => {
      this.dirty = true;
    });
    m.edit(src.key, false);
    this.range = src;
    this.rangeEdit = m;
    this.rangeOwns = false;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'range adjust open: key=%{public}s', src.key);
    return true;
  }

  /**
   * `PaneActs.adjust(make)` (MusicHost.kt:2523-2526): an EQ row's adjust shows on
   * the host's HUD, and the source it builds ends through the host's own
   * `rangeEnd`.
   */
  openEqAdjust(m: EqModel, make: (hud: AdjustHud, done: (ok: boolean) => void) => EqRowAdjust): boolean {
    if (!this.eqLive(m)) {
      return false;
    }
    return this.openAdjust(m, make(this.rangeHud, (typed: boolean): void => {
      this.rangeEnd(typed);
    }));
  }




  /** `openNpKeys()` (MusicHost.kt:2978-2987): the play key's own sheet over now playing. */
  openNpKeys(): boolean {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    if (stack === null || stack.phase !== Phase.Rest || stack.overlay !== null || top === null
      || !isNp(top) || (this.transport === null && this.npModel.phone === null)) {
      return false;
    }
    const local: boolean = !this.npModel.variant && npInfoTrack(this.npModel) !== null;
    const word: boolean = !local && (this.npModel.variant || this.npShown.title.length === 0);
    // `app.npKeyArt()` -> `sheetActs[0]?.keyArt(artistPhoto.ref())` (Launcher.kt:963):
    // the photo's own verbs, the same words `photoVerbs` builds.
    const art: NpKeyVerb[] = [];
    const photos = this.artistPhotoSource;
    const ref: ArtPhotoRef | null = photos === null ? null : photos.ref();
    if (photos !== null && ref !== null) {
      art.push(new NpKeyVerb('block image', (): void => {
        photos.blockCurrent(false);
        this.artAfterChange();
      }));
      art.push(new NpKeyVerb('wrong artist', (): void => {
        photos.blockCurrent(true);
        this.artAfterChange();
      }));
      art.push(new NpKeyVerb('pick image', (): void => {
        this.pickArtistPhoto();
      }));
      if (ref.picked) {
        art.push(new NpKeyVerb('undo pick', (): void => {
          photos.undoPick(ref.key);
          this.artAfterChange();
        }));
      }
      art.push(new NpKeyVerb('art credits', (): void => {
        setTimeout((): void => {
          this.actArtCredits();
        }, 0);
      }));
    }
    const words: string[] = npKeyWords(this.npModel, local, this.offsetShown(),
      art.map((v: NpKeyVerb): string => v.word));
    this.npModel.cancelTouch();
    const title: string = word ? NOW_PLAYING : this.npShown.title;
    const o = this.openSettingSheet(new SettingSheet(MenuForm.Sheet, title, words, [], [], 0, false,
      -1, -1, -1, false, false, false, null, [], false, !word), (i: number): boolean => {
      return this.npKeyPick(i >= 0 && i < words.length ? words[i] : null, art);
    });
    this.dirty = true;
    return o !== null;
  }

  /** `npKeyPick(w, art)` (MusicHost.kt:2989-3014): one word of the play key's sheet. */
  private npKeyPick(w: string | null, art: NpKeyVerb[]): boolean {
    if (w === null) {
      return true;
    }
    hilog.info(DOMAIN, TAG, 'np key pick: w=%{public}s', w);
    let a: number = -1;
    if (w.startsWith(KEY_REPEAT)) {
      a = NpAct.Repeat;
    } else if (w.startsWith(KEY_SHUFFLE)) {
      a = NpAct.Shuffle;
    } else if (w === FAV_ADD || w === FAV_REMOVE) {
      a = NpAct.Favorite;
    }
    if (a >= 0) {
      // `act("now playing", HEART) { npAct(a, np, src, phone, toast, env.now) }`: the
      // same acts the page's own rings run.
      this.npActs.act(a);
      return true;
    }
    for (let i = 0; i < art.length; i++) {
      if (art[i].word === w) {
        art[i].act();
        return true;
      }
    }
    const stack = this.stack;
    if (stack === null) {
      return true;
    }
    const over = stack.overlay;
    if (over === null) {
      return true;
    }
    const word: string = w;
    stack.cutOverlay(over, true, (): void => {
      if (word === KEY_QUEUE) {
        this.openQueue();
      } else if (word === KEY_INFO) {
        this.npInfo();
      } else if (word === LYRICS_OFFSET) {
        this.openOffset();
      }
    });
    return false;
  }

  /** `npInfo()` (MusicHost.kt:2970): the track's info sheet, a page this build lacks. */
  private npInfo(): void {
    const lib = this.lib;
    const s = this.pageScale;
    const track = this.npShown.track;
    if (lib === null || s === null || track === null) {
      hilog.info(DOMAIN, TAG, 'np info: no track');
      return;
    }
    const info = lib.view().trackInfo(track);
    if (info === null) {
      hilog.info(DOMAIN, TAG, 'np info: track %{public}d not in library', track);
      return;
    }
    const lines = infoLines(info, infoMax64(s), this.infoWidth(s));
    const sheet = new SettingSheet(MenuForm.Sheet, this.npShown.title, lines.lines, [], [],
      lines.pathRow, true, -1, -1, -1, false, false, false, null, [], false, false);
    this.openSettingSheet(sheet, (i: number): boolean => true);
    hilog.info(DOMAIN, TAG, 'np info: lines=%{public}d pathRow=%{public}d',
      lines.lines.length, lines.pathRow);
  }

  /** `offsetShown()` (MusicHost.kt:3016-3020): does this track's lyric offset have a sheet. */
  private offsetShown(): boolean {
    const track = this.npShown.track;
    if (track === null) {
      return false;
    }
    const l = this.npModel.lyrics;
    return this.npModel.lyricsShown() && l.track === track && l.lines.length > 0;
  }

  /**
   * `lyricsOpen(other)` (NpInput.ets:177-196 / MusicHost.kt:2883-2896): the mark
   * tap (`other=false`) opens the synced lyric page; the MV mark hold
   * (`other=true`) asks for the MV lyric style first.
   */
  npLyricsOpen(other: boolean): void {
    const m = this.npModel;
    if (other) {
      // `NpAct.LyricsOther -> m.cancelTouch()` (NpInput.ets:150-151).
      m.cancelTouch();
    }
    const l = m.lyrics;
    if (m.variant || l.mode) {
      this.npLyricsToggle(-1);
      return;
    }
    if (!l.any(m.shown.track, false)) {
      return;
    }
    const was = l.other;
    // `this.host.mvOffered()` is `offered.mv`, true on this build (`Offered()`).
    l.other = other && true;
    if (l.styleNow() === LyricsStyle.Mv && l.lyricsOn()) {
      l.other = was;
      return;
    }
    this.npLyricsToggle(-1);
    if (!l.lyricsOn()) {
      l.other = false;
    }
  }

  /**
   * `lyricsToggle(to)` (NpInput.ets:205-251 / MusicHost.kt:2898-2928): `to` is
   * `boolean | null` upstream; `-1` is the null here.
   */
  private npLyricsToggle(to: number): void {
    const m = this.npModel;
    const l = m.lyrics;
    const t = Date.now();
    m.keyed(t);
    if (m.variant && l.phoneLyrics) {
      if (l.fading(t)) {
        l.reverse(t, true);
      } else {
        l.toggle(t, true);
      }
      this.npSyncLyricsMode(l.want);
      return;
    }
    const shown = m.shown.track;
    if (l.fading(t) && !l.mode && !l.has(shown)) {
      l.land();
    }
    if (l.styleNow() === LyricsStyle.Mv && !l.mode && !l.fading(t) && !m.variantFading(t)) {
      const was = l.form(shown, false);
      const on = to === -1 ? !l.lyricsOn() : to === 1;
      this.npSyncLyricsMode(on);
      if (was === LyricsForm.Normal && l.form(shown, false) === LyricsForm.Normal) {
        this.showToast(on ? 'lyrics mode on' : 'lyrics mode off', '', false);
      }
      return;
    }
    let want = to === -1 ? !l.want : to === 1;
    if (l.fading(t)) {
      l.reverse(t, false);
      want = l.mode;
      if (want) {
        l.hand = l.timed(shown, false) ? null : l.track;
      }
    } else if (l.mode) {
      l.toggle(t, false);
      l.hand = null;
      want = false;
    } else if (l.has(shown)) {
      l.toggle(t, false);
      l.hand = l.timed(shown, false) ? null : l.track;
      want = true;
    } else {
      this.showToast(want ? 'lyrics mode on' : 'lyrics mode off', '', false);
    }
    this.npSyncLyricsMode(want);
  }

  /**
   * `syncMode(want)` (NpInput.ets:254-263 / MusicHost.kt:2870-2881): persist the
   * mode when it changed. The phone arm has no session on this build.
   */
  private npSyncLyricsMode(want: boolean): void {
    if (this.npModel.lyrics.wanted(want)) {
      this.lyricsModeChanged(want);
    }
  }

  /** `app.lyricsModeChanged(on)` (Launcher.kt:969-970): persist the lyric mode. */
  private lyricsModeChanged(on: boolean): void {
    this.lyricsMode = on;
    this.lookStore.write(new Map<string, string>([['lyricsMode', on ? 'on' : 'off']]));
  }











  /**
   * `openOffset()` (MusicHost.kt:3022-3028): the lyric-offset sheet opens over
   * now playing, for the track `offsetOpen` answers.
   *
   * The original's variant arm (`app.phoneLyrics?.offset(p)`) has no counterpart
   * here — this port has no phone session — and the store the edit is handed
   * drains into `Lyrics.setOffset` upstream (Launcher.kt:980-989), which no
   * implementation of `Lyrics` answers in this port; the offset the page shows is
   * `offsetSync`'s `retime`.
   */
  openOffset(): void {
    const track = this.offsetOpen();
    if (track === null) {
      return;
    }
    this.fieldEnd();
    const edit = new LyricsOffset(track, this.lyricOffsets === null ? this.npModel.lyrics.offsetMs
      : this.lyricOffsets.get(track),
      (t: number, ms: number): void => {
        if (this.lyricOffsets !== null) {
          this.lyricOffsets.set(t, ms);
        }
        this.npModel.lyrics.retime(t, ms);
        this.lyricAskedTrack = t;
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'offset store: track=%{public}d ms=%{public}d', t, ms);
      },
      (ask: TypedAsk): boolean => this.typed(ask) !== null);
    this.fieldOpen(new FieldRun(new OffsetSheet(edit), null,
      (): boolean => this.offsetOpen() === track, track,
      (): boolean => this.offsetGone(track)));
  }


  /**
   * `heldOffset(track)` (MusicHost.kt:3080-3084): the offset the open lyric-offset
   * sheet shows for `track`, or null when no such sheet is open for it.
   */
  private heldOffset(track: number): number | null {
    const r = this.fieldRun;
    if (r === null || r.track !== track) {
      return null;
    }
    const sheet = r.sheet;
    if (!(sheet instanceof OffsetSheet)) {
      return null;
    }
    return sheet.edit.shownMs;
  }


  /**
   * `openFields(sheet)` (MusicHost.kt:3030-3037): a field sheet opens on the
   * stack's sheet overlay and the host remembers the run.
   *
   * The original asks for a page at rest, no taken page and no field run that
   * is already up, then ends whatever run there was. The pivot the page shows
   * is read through `shownPivot`, which answers null for a page that is not a
   * rows page.
   */
  openFields(sheet: FieldSheet): boolean {
    const stack = this.stack;
    if (stack === null || stack.phase !== Phase.Rest || stack.taken || this.fieldUp()) {
      return false;
    }
    this.fieldEnd();
    const top: MusicEntry | null = stack.top;
    const pivot: string | null = this.shownPivot(top);
    this.fieldOpen(new FieldRun(sheet, top,
      (): boolean => stack.top === top && !sheet.gone(), null,
      (): boolean => sheet.gone() || this.shownPivot(top) !== pivot));
    return true;
  }

  /**
   * `shownPivot(s)` (MusicHost.kt:3039): the name of the pivot the page shows,
   * over `rowsOf(s)` = `settingsOf(s) ?: eqOf(s)` (MusicHost.kt:676).
   */
  private shownPivot(s: MusicEntry | null): string | null {
    if (s === null) {
      return null;
    }
    const se = this.settingsModelOf(s);
    if (se !== null) {
      const names: string[] = se.names();
      return se.pivot >= 0 && se.pivot < names.length ? names[se.pivot] : null;
    }
    const eq = this.eqModelOf(s);
    if (eq !== null) {
      const names: string[] = eq.names();
      return eq.pivot >= 0 && eq.pivot < names.length ? names[eq.pivot] : null;
    }
    return null;
  }

  /** `fieldUp()` (MusicHost.kt:3041): a run is up unless it is only away for an entry. */
  private fieldUp(): boolean {
    const r = this.fieldRun;
    return r !== null && (!r.entry || r.reopen);
  }

  /**
   * `offsetOpen()` (MusicHost.kt:3043-3051): the track the offset sheet may open
   * for, or null. A fading lyric view lands first, so the sheet never opens over
   * a half-faded view.
   */
  private offsetOpen(): number | null {
    const np = this.npModel;
    const stack = this.stack;
    if (stack === null || !np.lyricsView) {
      return null;
    }
    const top = stack.top;
    if (top === null || !isNp(top) || stack.taken || stack.phase !== Phase.Rest) {
      return null;
    }
    if (this.fieldUp()) {
      return null;
    }
    const l = np.lyrics;
    const t = Date.now();
    if (l.fading(t)) {
      l.land(np.variant);
    }
    const track = np.shown.track;
    if (track === null) {
      return null;
    }
    return (!l.shown(np.variant) || l.track !== track || l.lines.length === 0) ? null : track;
  }

  /** `offsetGone(track)` (MusicHost.kt:3053-3056). */
  private offsetGone(track: number): boolean {
    const np = this.npModel;
    const l = np.lyrics;
    return !np.lyricsView || !l.shown(np.variant) || np.shown.track !== track
      || l.track !== track || !(l.pending || l.lines.length > 0);
  }

  /** `fieldOpen(r)` (MusicHost.kt:3058-3061). */
  private fieldOpen(r: FieldRun): void {
    this.fieldRun = r;
    this.fieldMenu(r, -1);
  }

  /** `fieldCells(r, m)` (MusicHost.kt:3063-3065): the values, mixed bits and live field. */
  private fieldCells(r: FieldRun, m: Menu | null = null): void {
    const menu: Menu = m === null ? this.menu : m;
    menu.cells(r.sheet.values(), r.sheet.mixed(), r.sheet.field());
  }

  /**
   * `fieldSync(r)` (MusicHost.kt:3067-3072), `offsetSync` included.
   */
  private fieldSync(r: FieldRun): void {
    r.live = r.sheet.field() >= 0;
    if (!r.live) {
      r.want = false;
    }
    if (r.choice === null && !r.entry) {
      this.fieldCells(r);
    }
    this.offsetSync(r);
  }

  /**
   * `offsetSync(r)` (MusicHost.kt:3074-3078): a run that carries a track retimes
   * the lyrics with the sheet's own edit.
   */
  private offsetSync(r: FieldRun): void {
    const t = r.track;
    if (t === null) {
      return;
    }
    const sheet = r.sheet;
    if (!(sheet instanceof OffsetSheet)) {
      return;
    }
    this.npModel.lyrics.retime(t, sheet.edit.shownMs);
  }

  /**
   * `fieldMenu(r, at)` (MusicHost.kt:3086-3102) over `openMenu`
   * (MusicHost.kt:978-1007): the field sheet's own menu goes on the stack's sheet
   * overlay, with the run's pick and scrim.
   *
   * `menuHost.hold` has no counterpart — this port's sheet has no long-press —
   * so `fieldHold` (MusicHost.kt:3208-3213) is not ported and nothing reads
   * `want`. `openMenu`'s `holding()` and its treatment of an overlay that is
   * already up are answered by the callers: `fields` needs the page live, which
   * already means no overlay and no taken page.
   */
  private fieldMenu(r: FieldRun, at: number): void {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null || stack.overlay !== null) {
      return;
    }
    const sheet = r.sheet;
    const menu = this.menu;
    const now = Date.now();
    menu.open(MenuForm.Sheet, sheet.title(), sheet.items(), now, false, -1, false, 0, false);
    this.fieldCells(r, menu);
    r.live = sheet.field() >= 0;
    if (at >= 0) {
      menu.focus.set(at, sheet.items().length, now, false);
    }
    this.offsetSync(r);
    // `frameMenu` (MenuHost.kt:15-17): the box the panel plans itself into.
    menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
    this.sheetTarget = null;
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    this.instantOver = null;
    this.sheetAct = (i: number): boolean => this.fieldPick(r, i);
    this.sheetScrim = (): boolean => {
      const took: boolean = sheet.scrim();
      this.fieldSync(r);
      return took;
    };
    r.over = this.sheet;
    this.sheet.back = (): boolean => this.fieldEdge(r);
    stack.open(this.sheet, false, true, (n: number): void => {
      this.sheetOpened(n);
    });
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field open: title=%{public}s items=%{public}d live=%{public}s '
      + 'values=%{public}d', sheet.title(), sheet.items().length, String(r.live),
      sheet.values().length);
  }

  /** `fieldPick(r, i)` (MusicHost.kt:3104-3117): a row of the field sheet was picked. */
  private fieldPick(r: FieldRun, i: number): boolean {
    const menu = this.menu;
    menu.focus.set(i, r.sheet.items().length, Date.now(), false);
    if (r.live) {
      r.sheet.pickLive(i);
    } else {
      const p: FieldPress = r.sheet.press(i);
      if (p.kind === FieldPress.FIELD) {
        r.want = true;
      } else if (p.kind === FieldPress.CHOICE && p.sheet !== null) {
        this.fieldChoice(r, p.sheet, i);
      }
    }
    this.fieldSync(r);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field pick: i=%{public}d live=%{public}s want=%{public}s '
      + 'choice=%{public}s', i, String(r.live), String(r.want), String(r.choice !== null));
    return false;
  }

  /**
   * `fieldChoice(r, c, i)` (MusicHost.kt:3119-3142): the row opens a sheet of its
   * own, swapped into the same overlay. The run keeps the menu's pick and scrim
   * so `choiceEnd` can hand them back; `menuHost.hold` is not ported.
   */
  private fieldChoice(r: FieldRun, c: SettingSheet, i: number): void {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return;
    }
    r.choice = c;
    r.at = i;
    r.act = this.sheetAct;
    r.scrim = this.sheetScrim;
    stack.swapMenu(r.over, false, (t: number): void => {
      const menu = this.menu;
      menu.open(MenuForm.Sheet, c.title, c.items, t);
      menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
      if (c.focus >= 0) {
        menu.value(c.focus, c.mark, c.wrap, t);
      }
      this.sheetAct = (k: number): boolean => {
        r.sheet.choose(k);
        this.choiceEnd(r);
        return false;
      };
      this.sheetScrim = (): boolean => {
        this.choiceBack(r);
        return true;
      };
    });
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field choice: at=%{public}d title=%{public}s items=%{public}d',
      i, c.title, c.items.length);
  }

  /** `choiceBack(r)` (MusicHost.kt:3144-3147). */
  private choiceBack(r: FieldRun): void {
    r.sheet.back();
    this.choiceEnd(r);
  }

  /** `choiceEnd(r)` (MusicHost.kt:3149-3162): the field sheet's own menu comes back. */
  private choiceEnd(r: FieldRun): void {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return;
    }
    this.fieldSync(r);
    stack.swapMenu(r.over, false, (t: number): void => {
      const menu = this.menu;
      r.choice = null;
      menu.open(MenuForm.Sheet, r.sheet.title(), r.sheet.items(), t);
      menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
      this.fieldCells(r, menu);
      menu.focus.set(r.at, r.sheet.items().length, t, false);
      this.sheetAct = r.act;
      this.sheetScrim = r.scrim;
    });
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field choice end: at=%{public}d', r.at);
  }

  /**
   * `fieldEdge(r)` (MusicHost.kt:3178-3186): the overlay's own back. The first
   * arm reads the sheet's HUD, which this port never shows over the sheet, so it
   * is false; the other two are the original's.
   */
  private fieldEdge(r: FieldRun): boolean {
    if (r.sheet.hud.shown) {
      return true;
    }
    if (r.choice !== null) {
      this.choiceBack(r);
      return true;
    }
    if (r.live) {
      const kept: boolean = r.sheet.back();
      this.fieldSync(r);
      return kept;
    }
    return false;
  }

  /**
   * `fieldDrop(r)` (MusicHost.kt:3188-3192): the back key while a field is live
   * and no choice is open (`BackHandler(f.live && f.choice == null)`,
   * MusicHost.kt:2674). A sheet that kept the press only counts the back; one
   * that did not pops the page.
   */
  private fieldDrop(r: FieldRun): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const kept: boolean = r.sheet.back();
    this.fieldSync(r);
    if (kept) {
      stack.backed();
    } else {
      stack.backOf(true, this.popKind);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field drop: kept=%{public}s live=%{public}s', String(kept),
      String(r.live));
  }

  /**
   * The two `BackHandler`s a field run installs over the stack's own back
   * (MusicHost.kt:2674-2678): an open choice goes back to the field sheet, and a
   * live field drops the sheet's own back first.
   */
  private fieldBackKey(): boolean {
    const r = this.fieldRun;
    const stack = this.stack;
    if (r === null || stack === null || stack.overlay !== r.over) {
      return false;
    }
    if (r.sheet.hud.shown) {
      // `BackHandler { stack.backed(); if (!src.hud.hiding) src.back() }`
      // (MusicHost.kt:2822-2825): the HUD host's own back. The original returns
      // before the field's two handlers below, so they never see this press.
      stack.backed();
      if (!r.sheet.hud.hiding) {
        this.fieldBack(r);
      }
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'field back: hud');
      return true;
    }
    if (r.choice !== null) {
      stack.backed();
      this.choiceBack(r);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'field back: choice');
      return true;
    }
    if (r.live) {
      this.fieldDrop(r);
      return true;
    }
    return false;
  }

  /**
   * `fieldEnd()` (MusicHost.kt:3254-3261), `offsetSync` included. This port
   * reuses one sheet overlay, so the overlay's own back is dropped with the run.
   */
  private fieldEnd(): void {
    const r = this.fieldRun;
    const stack = this.stack;
    if (r === null || stack === null) {
      return;
    }
    this.fieldRun = null;
    const over: Overlay | null = r.over;
    r.sheet.dismiss();
    this.offsetSync(r);
    if (over !== null && over === this.sheet) {
      this.sheet.back = null;
    }
    const up: boolean = over !== null && stack.overlay === over;
    if (up) {
      stack.close();
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field end: closing=%{public}s', String(up));
  }


  /**
   * `MenuOverlayHost` (MusicHost.kt:2648-2664): while the field sheet's own HUD
   * is shown the host composes `AdjustOverlayHost(src)` alone — the menu is not
   * drawn and its tap targets are gone.
   */
  private fieldHudUp(): boolean {
    const r = this.fieldRun;
    const stack = this.stack;
    return r !== null && stack !== null && stack.overlay === r.over && r.sheet.hud.shown;
  }

  /**
   * `AdjustOverlayHost`'s tap target (MusicHost.kt:2826-2842) over the field
   * sheet's HUD: the hit is read once, on the press (`onAt`'s `fresh`), and the
   * release feeds it to `fieldTap`. `onLong`'s `src.number` has no counterpart —
   * this port's HUD has no long-press — so `fieldNumber` stays unported.
   */
  private fieldTouch(action: number, x: number, y: number): boolean {
    const s = this.pageScale;
    const r = this.fieldRun;
    if (s === null || r === null || !r.sheet.hud.shown) {
      return false;
    }
    const hud = r.sheet.hud;
    if (action === ACTION_DOWN) {
      this.fieldOwns = true;
      this.fieldDownAt = Date.now();
      this.fieldHoldFired = false;
      this.fieldDownHit = hud.hit(x - s.left, y, s);
      this.fieldDownNumber = this.fieldDownHit === AdjustHit.None
        ? hud.numberAt(x - s.left, y) : -1;
      return true;
    }
    if (!this.fieldOwns) {
      return false;
    }
    if (action === ACTION_UP) {
      this.fieldOwns = false;
      // A press the hold has already spent does not tap (Arbiter.kt:237-238).
      if (!hud.hiding && !this.fieldHoldFired) {
        this.fieldTap(r, this.fieldDownHit);
      }
      this.dirty = true;
      return true;
    }
    if (action === ACTION_CANCEL) {
      // `onCancel = { at.hit = AdjustHit.None }` (MusicHost.kt:2830).
      this.fieldOwns = false;
      this.fieldDownHit = AdjustHit.None;
      this.fieldDownNumber = -1;
      return true;
    }
    return true;
  }

  /** `fieldTap(r, h)` (MusicHost.kt:3169-3172). */
  private fieldTap(r: FieldRun, h: number): void {
    r.sheet.tap(h);
    if (h === AdjustHit.Exit) {
      this.fieldRaise(r);
    } else {
      this.fieldSync(r);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field tap: h=%{public}d live=%{public}s hud=%{public}s', h,
      String(r.live), String(r.sheet.hud.shown));
  }

  /** `fieldRaise(r)` (MusicHost.kt:3164-3167): the sheet comes back up over the HUD. */
  private fieldRaise(r: FieldRun): void {
    const stack = this.stack;
    this.fieldSync(r);
    if (stack === null) {
      return;
    }
    stack.swapMenu(r.over, true, (): void => {
      this.fieldCells(r);
    });
    this.dirty = true;
  }

  /** `fieldBack(r)` (MusicHost.kt:3174-3176). */
  private fieldBack(r: FieldRun): void {
    if (r.sheet.back()) {
      this.fieldRaise(r);
    } else {
      this.fieldSync(r);
    }
    this.dirty = true;
  }

  /** `AdjustLayer(src.hud, …)` (MusicHost.kt:2827) for the field sheet's own HUD. */
  /**
   * `typed(ask)` (MusicHost.kt:1053-1069): the host takes the ask — whatever
   * overlay is up goes first (the volume HUD is cut, anything else accepted),
   * the keyboard's own overlay opens and the run is remembered.
   *
   * `endTyped` and `leaveEntry` (MusicHost.kt:1071-1095) are ported below. The
   * original calls `leaveEntry` from the home's own gesture (Launcher.kt:1224)
   * and from its np-ask path (Launcher.kt:1239), and nothing calls `endTyped` at
   * all. This port has no CoverLaunch, so the np-ask path has no caller, but the
   * home gesture does: `warmHome` below (Launcher.kt:1224's `WarmHome`) calls
   * `leaveEntry`. `endTyped` is still ported without a caller, exactly as in the
   * original.
   */
  typed(ask: TypedAsk): Overlay | null {
    const stack = this.stack;
    if (stack === null) {
      return null;
    }
    const up: Overlay | null = stack.overlay;
    if (up !== null) {
      if (up === this.volOverlay) {
        stack.cutOverlay(up);
      } else {
        stack.accept();
      }
    }
    const o = new Overlay(OverKind.Keyboard);
    const r = new TypedRun(ask, o);
    o.back = (): boolean => {
      this.entryBack(r);
      return true;
    };
    const opens = stack.open(o, true, true, (n: number): void => {
      // `opened(true)` (MusicHost.kt:1384-1393): the page's presses are dropped.
      this.sheetOpened(n);
      r.up = true;
      this.dirty = true;
    });
    if (!opens) {
      return null;
    }
    const was = this.entry;
    if (was !== null) {
      this.entryGone(was);
    }
    this.entry = r;
    this.entryType = editorForm(ask);
    this.entryShowsSeen = -1;
    this.entryHidesSeen = -1;
    this.entryFresh = true;
    this.entryRow = -1;
    this.entryScrim = false;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry open: title=%{public}s shown=%{public}s text=%{public}s '
      + 'reopen=%{public}s adjust=%{public}s', ask.title, ask.shown, String(ask.text),
      String(ask.reopen), String(ask.adjust));
    return o;
  }

  /** `EntryHost`'s own guard (MusicHost.kt:2707-2709): the run is the stack's overlay. */
  private entryUp(): boolean {
    const r = this.entry;
    const stack = this.stack;
    return r !== null && stack !== null && stack.overlay === r.over;
  }

  /** The grid the panel is laid out in: `env.grid` = `page.kept()` (Launcher.kt:752). */
  private entryGrid(s: Scale): Scale {
    if (this.entryGridOf !== s) {
      this.entryGridOf = s;
      this.entryGridKept = kept(s);
    }
    return this.entryGridKept as Scale;
  }

  /** `entryInk` once per run / text / scale, as `remember(r, text, k, …)` does upstream. */
  private entryInkOf(r: TypedRun, k: Scale): EntryInk {
    if (this.entryInkNow === null || this.entryInkRun !== r || this.entryInkText !== r.text
      || this.entryInkScale !== k) {
      this.entryInkNow = entryInk(r.ask, r.text, k);
      this.entryInkRun = r;
      this.entryInkText = r.text;
      this.entryInkScale = k;
    }
    return this.entryInkNow;
  }

  /** `MenuOverlay`'s ink and plan for the run's own dialog (MenuLayer.kt:116-119). */
  private syncEntryDlg(): void {
    const r = this.entry;
    const s = this.pageScale;
    if (r === null || s === null) {
      return;
    }
    const menu = r.menu;
    if (this.entryDlgInk === null || this.entryDlgContent !== menu.content || this.entryDlgScale !== s) {
      this.entryDlgInk = menuInk(menu, s, this.accentOff);
      this.entryDlgContent = menu.content;
      this.entryDlgScale = s;
      this.entryDlgVersion = -1;
    }
    if (this.entryDlgPlan === null || this.entryDlgVersion !== menu.version) {
      const plan = menu.plan(this.entryDlgInk);
      menu.settle(plan);
      this.entryDlgPlan = plan;
      this.entryDlgVersion = menu.version;
    }
  }

  /** `EntryHost`'s canvas (MusicHost.kt:2780-2783) and the dialog over it (2796-2813). */
  private drawEntry(canvas: drawing.Canvas, now: number): void {
    const r = this.entry;
    const s = this.pageScale;
    if (r === null || s === null) {
      return;
    }
    const k = this.entryGrid(s);
    const ink = this.entryInkOf(r, k);
    const accent = Accent.color(this.accentHue, this.accentOff);
    canvas.save();
    canvas.translate(s.left, 0);
    entryPanel(canvas, ink, k, k.left - s.left, r.over.panelLook(now), accent,
      r.asking || this.toast.visible(now), s);
    if (r.asking) {
      this.syncEntryDlg();
      const di = this.entryDlgInk;
      const dp = this.entryDlgPlan;
      if (di !== null && dp !== null) {
        menuLayer(canvas, r.menu, di, dp, r.dlg, s, now, accent, this.accentOff, false);
      }
    }
    canvas.restore();
  }

  /**
   * `EntryHost`'s own targets (MusicHost.kt:2784-2813): the field box re-shows
   * the keyboard (`Tap({}, {}, { if (r.live) r.shows++ })`), and while the
   * discard dialog is up its rows pick and its scrim dismisses.
   */
  private entryTouch(action: number, x: number, y: number): boolean {
    const r = this.entry;
    const s = this.pageScale;
    if (r === null || s === null) {
      return false;
    }
    const now = Date.now();
    if (r.asking) {
      if (action === ACTION_DOWN) {
        this.entryRow = -1;
        this.entryScrim = false;
        this.syncEntryDlg();
        const plan = this.entryDlgPlan;
        if (plan === null || !this.entryGate.down(r.dlg, now)) {
          return true;
        }
        let row = -1;
        for (let k = 0; k < plan.rows.length; k++) {
          const slot = plan.rows[k];
          if (y >= slot.top && y < slot.top + slot.h) {
            row = slot.i;
            break;
          }
        }
        if (row >= r.menu.lead && !r.menu.readOnly) {
          this.entryRow = row;
          r.menu.press(row, now);
        } else {
          // A dialog's `none` box is its title (MenuLayer.kt:148).
          const t = plan.titleRect;
          const onTitle = t !== null && x >= t.x0 && x < t.x1 && y >= t.y0 && y < t.y1;
          this.entryScrim = !onTitle;
        }
        this.dirty = true;
        return true;
      }
      if (action === ACTION_UP) {
        const row = this.entryRow;
        const scrim = this.entryScrim;
        this.entryRow = -1;
        this.entryScrim = false;
        if (row >= 0) {
          // `onTap = { if (!gate.passes(overlay, menu.confirm) || !onPick(i)) menu.press(-1, now()) }`
          // (MenuLayer.kt:159), and `onPick` answers true (MusicHost.kt:2799-2802).
          if (this.entryGate.passes(r.dlg, r.menu.confirm)) {
            this.entryPick(row);
          } else {
            r.menu.press(-1, now);
          }
        } else if (scrim && this.entryGate.passes(r.dlg, false)) {
          // `onScrim = { entryDismiss(r); true }` (MusicHost.kt:2808-2811).
          this.entryDismiss(r);
        }
        this.dirty = true;
        return true;
      }
      if (action === ACTION_CANCEL) {
        this.entryRow = -1;
        this.entryScrim = false;
        r.menu.press(-1, now);
        return true;
      }
      return true;
    }
    if (action === ACTION_DOWN) {
      this.entryOwns = true;
      const k = this.entryGrid(s);
      const f = entryField(k, k.left - s.left);
      const lx = x - s.left;
      this.entryInField = lx >= f.x0 && lx < f.x1 && y >= f.y0 && y < f.y1;
      return true;
    }
    if (!this.entryOwns) {
      return false;
    }
    if (action === ACTION_UP) {
      this.entryOwns = false;
      if (this.entryInField && r.live) {
        r.shows++;
      }
      this.dirty = true;
      return true;
    }
    if (action === ACTION_CANCEL) {
      this.entryOwns = false;
      return true;
    }
    return true;
  }

  /**
   * The hidden field's `onChange`: `TypedCap` over what the IME typed
   * (MusicHost.kt:2786-2794), then the caret to the end. The original's
   * `snapshotFlow { r.text }.drop(1).collect { entryStamp() }` has no counterpart
   * — this port has no `idle` clock to stamp.
   */
  private typedEntryField(v: string): void {
    const r = this.entry;
    if (r === null || !r.live) {
      return;
    }
    // The field reports the text it was just given as well; that echo is
    // not an edit, and taking it for one would drop the selection the
    // entry opens with.
    if (v === r.text) {
      return;
    }
    const t = r.cap(v);
    this.entryText = t;
    this.entrySelAll = false;
    this.entryCaret = t.length;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry typed: text=%{public}s kept=%{public}s edited=%{public}s', t,
      String(t === v), String(r.edited));
  }

  /** The field's `onKeyboardAction` (MusicHost.kt:2792). */
  private submitEntryField(): void {
    const r = this.entry;
    if (r !== null) {
      this.entryDone(r);
    }
  }

  /** The keyboard's focus (MusicHost.kt:2719-2726): the frame after `shows` / `hides` move. */
  private focusEntryField(want: boolean): boolean {
    try {
      const fc = this.getUIContext().getFocusController();
      if (want) {
        fc.requestFocus('entryField');
      } else {
        fc.clearFocus();
      }
      return true;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'entry focus %{public}s threw: %{public}s',
        want ? 'on' : 'off', (e as Error).message);
      return false;
    }
  }

  /**
   * `EntryHost`'s two keyboard effects, one frame: `shows` asks for the focus
   * while the run is live, `hides` gives it up. The field's own text and
   * selection are written with it.
   */
  private syncEntryField(): void {
    const r = this.entry;
    if (r === null || !this.entryUp()) {
      if (this.entryOpen) {
        this.entryOpen = false;
        this.entryFocusWant = false;
        this.focusEntryField(false);
      }
      return;
    }
    if (r.shows !== this.entryShowsSeen || r.hides !== this.entryHidesSeen) {
      hilog.info(DOMAIN, TAG, 'entry keys: shows=%{public}d hides=%{public}d live=%{public}s',
        r.shows, r.hides, String(r.live));
    }
    if (r.shows !== this.entryShowsSeen) {
      this.entryShowsSeen = r.shows;
      if (r.live) {
        if (!this.entryOpen) {
          // `TextRange(ask.shown.length)`: the whole text is selected when
          // the entry opens, so the first thing typed replaces it
          // (TypedEntry.kt:82). A later ask for the keyboard — a tap on the
          // field, or the dialog closing — keeps the text as it is.
          this.entryText = r.text;
          if (this.entryFresh) {
            this.entryFresh = false;
            this.entrySelAll = true;
          }
          this.entryCaret = r.text.length;
          this.entryOpen = true;
        }
        this.entryFocusWant = true;
        this.entryFocusTries = 0;
      }
    }
    if (r.hides !== this.entryHidesSeen) {
      this.entryHidesSeen = r.hides;
      if (r.hides > 0) {
        this.entryOpen = false;
        this.entryFocusWant = false;
        this.focusEntryField(false);
      }
    }
  }

  /** `entryDone(r)` (MusicHost.kt:1101-1114): the field's own done. */
  private entryDone(r: TypedRun): void {
    const stack = this.stack;
    if (stack === null || !r.live || stack.overlay !== r.over) {
      return;
    }
    const t = r.text;
    if (searchBytes(t) < r.ask.min) {
      return;
    }
    const no = r.ask.refusal(t);
    if (no !== null) {
      this.toast.show(Date.now(), r.ask.title, no);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'entry refused: text=%{public}s no=%{public}s', t, no);
      return;
    }
    const edited = r.ask.edited(t);
    this.entryClose(r);
    if (r.ask.text || edited) {
      r.ask.done(t);
    }
    hilog.info(DOMAIN, TAG, 'entry done: text=%{public}s edited=%{public}s', t, String(edited));
  }

  /** `endTyped(o)` (MusicHost.kt:1071-1073): the overlay's own end, asked for by the host. */
  endTyped(o: Overlay): void {
    const r = this.entry;
    if (r !== null && r.over === o) {
      this.entryBack(r);
    }
  }

  /**
   * `leaveEntry(then, kept)` (MusicHost.kt:1075-1095): something else wants the
   * screen while a typed entry is up — `then` runs at once when there is no live
   * run, the asking run swaps its callbacks and answers the old `kept`, an
   * edited run that is up asks first, anything else is cut and `then` runs.
   */
  leaveEntry(then: () => void, kept: () => void = (): void => {}): void {
    const stack = this.stack;
    const e = this.entry;
    const r: TypedRun | null = e !== null && !e.ended
      && (!e.up || (stack !== null && stack.overlay === e.over)) ? e : null;
    if (r === null) {
      then();
      hilog.info(DOMAIN, TAG, 'leave entry: none');
      return;
    }
    if (r.asking) {
      const was = r.kept;
      r.leave = then;
      r.kept = kept;
      if (was !== null) {
        was();
      }
      hilog.info(DOMAIN, TAG, 'leave entry: asking swap');
      return;
    }
    if (r.up && r.edited) {
      r.leave = then;
      r.kept = kept;
      this.entryAsk(r);
      hilog.info(DOMAIN, TAG, 'leave entry: ask');
      return;
    }
    this.entryCut(r);
    then();
    hilog.info(DOMAIN, TAG, 'leave entry: cut');
  }

  /**
   * `WarmHome`（Launcher.kt:598-607）与它的回调（Launcher.kt:1224-1228）：桌面 home 意图再来一次
   * （EntryAbility 的 `onNewWant` 把 `homes` 加一），就让正在输入的条目先离场，然后回首页。
   */
  private warmHome(): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    this.leaveEntry((): void => {
      this.hostHome();
      // `fromItem = false`（Launcher.kt:1226）：端口的 `popKind` 没有 fromItem 状态，音乐页以外的
      // 弹出恒走 T4n，这一行在端口里已经是常量。
      if (stack.top === null) {
        this.homeLeave();
      } else {
        this.homeCut();
      }
      stack.homeOf(this.homeKind);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'warm home: pages=%{public}d entries=%{public}d',
        stack.pages.length, stack.entries);
    });
  }

  /**
   * `home()`（MusicHost.kt:895-898）：`warm()` 清掉栈顶 hub 的两个拾取，栈顶有页时让 hub 下次
   * 打开回到根目录（`HubState.home`，Hub.kt:341 / HubState.open()）。
   */
  private hostHome(): void {
    const stack = this.stack;
    const top: MusicEntry | null = stack === null ? null : stack.top;
    const hm: HubModel | null = top === null ? null : this.hubModelOf(top);
    if (hm !== null) {
      hm.jumpPick = -1;
      hm.colPick = -1;
    }
    if (top !== null) {
      this.hubState.home = true;
    }
  }

  /** `homeKind`（MusicHost.kt:549）：从 now playing 回来走 npClose，其余一律 T4n。 */
  private homeKind = (t: Turn<MusicEntry>): MoveKind => {
    const from: MusicEntry | null = t.from;
    return from !== null && isNp(from) ? this.npClose(t) : MoveKind.T4n;
  };

  /**
   * `npClose(t)`（MusicHost.kt:721-724）：T8，并把 `npCloseForm` 写进画笔。
   *
   * 两个调用者与原文一致：`homeKind`（MusicHost.kt:549）与 `popKind` 的 T8 一支（MusicHost.kt:721）。
   */
  private npClose(t: Turn<MusicEntry>): MoveKind {
    this.paint.npForm = npCloseForm(t.to === null, this.qpPan.front);
    return MoveKind.T8;
  }

  /** `HomeState.leave()`（HomeHost.kt:413-423）：面板被拖着就放手，否则落定并在前面时收回去。 */
  private homeLeave(): void {
    const p = this.qpPan;
    const t = Date.now();
    if (p.dragged) {
      p.leave(t);
    } else {
      p.land(t);
      if (p.front) {
        this.qpShow(false);
      }
    }
    this.dirty = true;
  }

  /** `HomeState.cut()`（HomeHost.kt:435-441）：面板直接收回并落定。 */
  private homeCut(): void {
    const p = this.qpPan;
    const t = Date.now();
    p.show(false, t);
    p.land(t);
    this.dirty = true;
  }


  /** `entryBack(r)` (MusicHost.kt:1116-1124): the overlay's own back. */
  private entryBack(r: TypedRun): void {
    const stack = this.stack;
    if (r.ended || stack === null || stack.overlay !== r.over) {
      return;
    }
    if (r.asking) {
      this.entryDismiss(r);
    } else if (r.edited) {
      this.entryAsk(r);
    } else {
      this.entryClose(r);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry back: asking=%{public}s edited=%{public}s', String(r.asking),
      String(r.edited));
  }

  /** `entryAsk(r)` (MusicHost.kt:1126-1134): the discard dialog goes up. */
  private entryAsk(r: TypedRun): void {
    const t = Date.now();
    r.asking = true;
    r.hides++;
    r.menu.open(MenuForm.Dlg, DISCARD_ASK, [DISCARD, KEEP_TEXT], t, false, -1, false, 0, true);
    r.menu.value(1, -1, false, t);
    const s = this.pageScale;
    if (s !== null) {
      // `frameMenu(r.menu, env.box)` (MusicHost.kt:1132).
      r.menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
    }
    r.dlg.open(t);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry ask: text=%{public}s', r.text);
  }

  /** `entryKeep(r)` (MusicHost.kt:1136-1145): the dialog is done and the text stays. */
  private entryKeep(r: TypedRun): void {
    if (!r.asking || r.ended) {
      return;
    }
    const k = r.kept;
    r.asking = false;
    r.leave = null;
    r.kept = null;
    r.shows++;
    if (k !== null) {
      k();
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry keep: text=%{public}s', r.text);
  }

  /** `entryDismiss(r)` (MusicHost.kt:1147-1151): the dialog closes, the text stays. */
  private entryDismiss(r: TypedRun): void {
    if (!r.asking || r.ended || r.dlg.closing) {
      return;
    }
    r.dlg.close(Date.now());
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry dismiss');
  }

  /** `entryGone(r)` (MusicHost.kt:1153-1160): another ask took the host's entry. */
  private entryGone(r: TypedRun): void {
    r.ended = true;
    if (this.entry === r) {
      this.entry = null;
    }
    const k = r.kept;
    if (k === null) {
      return;
    }
    r.leave = null;
    r.kept = null;
    k();
  }

  /** `entryPick(i)` (MusicHost.kt:1162-1165): a row of the discard dialog. */
  private entryPick(i: number): void {
    const stack = this.stack;
    const r = this.entry;
    if (r === null || stack === null || stack.overlay !== r.over) {
      return;
    }
    if (i === 0) {
      this.entryDiscard(r);
    } else {
      this.entryKeep(r);
    }
  }

  /** `entryDiscard(r)` (MusicHost.kt:1167-1173). */
  private entryDiscard(r: TypedRun): void {
    if (!r.asking || r.ended) {
      return;
    }
    const then = r.leave;
    r.asking = false;
    this.entryCut(r);
    if (then !== null) {
      then();
    }
    hilog.info(DOMAIN, TAG, 'entry discard');
  }

  /** `entryCut(r)` (MusicHost.kt:1175-1183): the overlay is cut, not closed. */
  private entryCut(r: TypedRun): void {
    const stack = this.stack;
    r.ended = true;
    r.leave = null;
    r.kept = null;
    r.hides++;
    if (stack !== null) {
      stack.cutOverlay(r.over);
    }
    if (r.ask.reopen) {
      this.fieldReturn(r.ask.adjust);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry cut: reopen=%{public}s', String(r.ask.reopen));
  }

  /** `entryClose(r)` (MusicHost.kt:1185-1190). */
  private entryClose(r: TypedRun): void {
    const stack = this.stack;
    r.ended = true;
    r.hides++;
    if (stack !== null) {
      stack.close();
    }
    if (r.ask.reopen) {
      this.fieldReturn(r.ask.adjust);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'entry close: reopen=%{public}s', String(r.ask.reopen));
  }

  /** `BackHandler(enabled = !r.ended) { stack.backed(); entryBack(r) }` (MusicHost.kt:2715-2718). */
  private entryBackKey(): boolean {
    const r = this.entry;
    const stack = this.stack;
    if (r === null || r.ended || stack === null || stack.overlay !== r.over) {
      return false;
    }
    stack.backed();
    this.entryBack(r);
    return true;
  }

  /**
   * `snapshotFlow { Triple(r.live, idle?.away == true, ime.target()) }`
   * (MusicHost.kt:2730-2747): the entry's keyboard arming. The port reads
   * `imeBottom`, the animated inset HarmonyOS reports, where the original reads
   * the animation's target — the search field's own arming reads it the same
   * way (`imeChanged`).
   *
   * `away` has no counterpart: this port has no `idle` clock, so
   * `idle?.away == true` is always false, the `away -> fell` arm and the
   * `fell -> shows++` effect that follows it (MusicHost.kt:2748-2755) can never
   * fire, and the machine reduces to three arms: not live -> disarm, keyboard
   * up -> arm, keyboard down while armed -> back. `entryStamp()`
   * (MusicHost.kt:1097-1099, `idle?.stamp(now())`) has nothing to stamp for the
   * same reason, so its five call sites are not ported.
   */
  private entryIme(): void {
    const r = this.entry;
    const stack = this.stack;
    if (r === null || stack === null || stack.overlay !== r.over) {
      return;
    }
    if (!r.live) {
      if (r.armed) {
        r.armed = false;
        hilog.info(DOMAIN, TAG, 'entry ime: disarmed live=false');
      }
    } else if (this.imeBottom > 0) {
      if (!r.armed) {
        r.armed = true;
        hilog.info(DOMAIN, TAG, 'entry ime: armed bottom=%{public}d', this.imeBottom);
      }
    } else if (r.armed) {
      r.armed = false;
      hilog.info(DOMAIN, TAG, 'entry ime: keyboard fell bottom=%{public}d -> back',
        this.imeBottom);
      stack.backed();
      this.entryBack(r);
    }
  }

  /**
   * `fieldReturn(adjust)` (MusicHost.kt:3221-3244): the field sheet that went
   * away for a typed entry comes back, once the stack has no overlay and is not
   * moving. The original waits in a coroutine; here the pump asks.
   */
  /** `fieldEntry(r, i)` (MusicHost.kt:3194-3198): the sheet goes away for a typed entry. */
  private fieldEntry(r: FieldRun, i: number): void {
    r.held = i;
    r.entry = true;
    r.gen++;
  }

  /** `fieldNumber(r)` (MusicHost.kt:3200-3206): the adjust HUD's number, held. */
  private fieldNumber(r: FieldRun): boolean {
    const stack = this.stack;
    const i = r.sheet.field();
    if (stack === null || !r.sheet.typed(i)) {
      return false;
    }
    this.fieldEntry(r, i);
    stack.cut();
    return this.fieldHeld(r, r.sheet.holdNumber());
  }

  /** `fieldHold(r, i)` (MusicHost.kt:3208-3213): a field sheet's row, held. */
  private fieldHold(r: FieldRun, i: number): boolean {
    const stack = this.stack;
    if (stack === null || !r.sheet.typed(i)) {
      return false;
    }
    this.fieldEntry(r, i);
    stack.cut();
    return this.fieldHeld(r, r.sheet.hold(i));
  }

  /** `fieldHeld(r, held)` (MusicHost.kt:3215-3219). */
  private fieldHeld(r: FieldRun, held: boolean): boolean {
    this.fieldSync(r);
    if (!held) {
      this.fieldEnd();
    }
    return held;
  }

  /**
   * `menuHost.hold = { i -> fieldHold(r, i) }` (MusicHost.kt:3098): the row a
   * field sheet's press has been holding. Any other sheet has no `hold`, so the
   * press is not consumed and the tap stays armed until the finger lifts
   * (Arbiter.kt:637-645).
   */
  private holdSheet(): boolean {
    const r = this.fieldRun;
    const stack = this.stack;
    const row = this.pressedMenuRow;
    if (r === null || stack === null || stack.overlay !== r.over || row < 0) {
      return false;
    }
    return this.fieldHold(r, row);
  }
  fieldReturn(adjust: boolean): void {
    const r = this.fieldRun;
    const stack = this.stack;
    if (r === null || stack === null) {
      return;
    }
    if (!r.entry) {
      return;
    }
    if (stack.overlay === r.over) {
      r.entry = false;
      return;
    }
    this.fieldReturnWant = r;
    this.fieldReturnGen = r.gen;
    this.fieldReturnAdjust = adjust;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field return: want adjust=%{public}s gen=%{public}d', String(adjust),
      r.gen);
  }

  /** `fieldKey(d)` (MusicHost.kt:3246-3252): an open adjust or field sheet's key. */
  private fieldKey(d: number): boolean {
    const src = this.range;
    if (src !== null && src.keyPress(d)) {
      return true;
    }
    const r = this.fieldRun;
    if (r === null) {
      return false;
    }
    if (!r.sheet.key(d)) {
      return false;
    }
    this.fieldSync(r);
    return true;
  }


  /** One frame of `fieldReturn`'s wait (MusicHost.kt:3229-3243). */
  private settleFieldReturn(now: number): boolean {
    const r = this.fieldReturnWant;
    if (r === null) {
      return false;
    }
    const stack = this.stack;
    if (stack === null) {
      this.fieldReturnWant = null;
      return false;
    }
    if (stack.overlay !== null || stack.moving) {
      return true;
    }
    this.fieldReturnWant = null;
    if (this.fieldRun !== r || r.gen !== this.fieldReturnGen) {
      return false;
    }
    if (!r.reopens()) {
      this.fieldEnd();
      return false;
    }
    r.reopen = true;
    const adjust = this.fieldReturnAdjust;
    if (adjust) {
      r.sheet.press(r.held);
    }
    this.fieldMenu(r, r.held);
    if (adjust) {
      this.fieldSync(r);
      r.sheet.adjust(now);
    }
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'field returned: adjust=%{public}s held=%{public}d', String(adjust),
      r.held);
    return false;
  }
  private drawFieldAdjust(canvas: drawing.Canvas, now: number): void {
    const s = this.pageScale;
    const r = this.fieldRun;
    if (s === null || r === null) {
      return;
    }
    const g = new NpLayout(s);
    const brush = new drawing.Brush();
    brush.setAntiAlias(true);
    const pen = new drawing.Pen();
    pen.setAntiAlias(true);
    pen.setColor(Ink.WHITE);
    canvas.save();
    canvas.translate(s.left, 0);
    adjustHud(canvas, brush, pen, r.sheet.hud, g, new AdjustInk(g), now);
    canvas.restore();
  }


  /** `rangeEnd(typed)` (MusicHost.kt:1269-1282). */
  private rangeEnd(typed: boolean): void {
    const src = this.range;
    const stack = this.stack;
    if (src === null || stack === null) {
      return;
    }
    src.finish();
    const m = this.rangeEdit;
    if (m !== null) {
      m.endEdit();
      this.rangeEdit = null;
    }
    if (typed) {
      this.range = null;
      stack.cut();
    } else {
      stack.close();
    }
    this.dirty = true;
  }

  /** `rangeLeft()` (MusicHost.kt:1284-1293): the page under the adjust is leaving. */
  private rangeLeft(): boolean {
    const src = this.range;
    const m = this.rangeEdit;
    if (src === null || m === null) {
      return false;
    }
    src.revert();
    src.finish();
    m.endEdit();
    this.rangeEdit = null;
    return true;
  }

  /**
   * `rangeLanded()` (MusicHost.kt:1295-1300). `applied()` calls it (:631) right
   * after the settings rows have been read again, so an open adjust re-reads the
   * row it edits from the model's current table (`RangeAdjust.landed()`,
   * RangeAdjust.kt:80-86). The original's `range` is the `(overlay, source)` pair
   * and `edit` the `(overlay, model)` one, and it answers nothing unless the two
   * are the same overlay; the port has one adjust overlay, so "the overlay being
   * edited is the one on the stack" asks the same thing. The port's
   * `Overlay.landed` is not this hook — `PageStack.landOverlay` only calls it for
   * an overlay without a HUD.
   */
  private rangeLanded(): void {
    const src = this.range;
    const stack = this.stack;
    if (src === null || this.rangeEdit === null || stack === null
      || stack.overlay !== this.rangeOver) {
      return;
    }
    src.landed();
    hilog.info(DOMAIN, TAG, 'range landed: key=%{public}s', src.key);
  }

  /**
   * `SettingsRows.set(key, word)` (SettingsActs.kt:817-822) for the one key a
   * range row has: `balance` answers `st.update(st.sound.value.copy(balance = b))`
   * (:824-828), where `b` is `word.toIntOrNull()` — a word that is not a number
   * writes nothing. `RangeAdjust` only ever passes `Int.toString()`, so the port's
   * `parseInt` reads the same number. The engine update is not ported: the host's
   * own block is replaced, which is what `settingsInfo` reads next.
   */
  private rangeSet(key: string, value: string): void {
    if (key !== SettingKey.Balance) {
      hilog.info(DOMAIN, TAG, 'range adjust set: key=%{public}s value=%{public}s (store not ported)',
        key, value);
      return;
    }
    const b: number = parseInt(value, 10);
    if (Number.isNaN(b)) {
      hilog.info(DOMAIN, TAG, 'range adjust set: key=%{public}s value=%{public}s not a number',
        key, value);
      return;
    }
    this.sound = soundWithBalance(this.sound, b);
    this.dirty = true;
    this.soundStore.save(this.sound);
    if (this.transport !== null) {
      this.transport.applySound(this.sound);
    }
    hilog.info(DOMAIN, TAG, 'range adjust set: key=%{public}s value=%{public}d -> sound block',
      key, b);
  }

  /**
   * The adjust overlay's touch: a press takes the gesture and its release is the
   * HUD's hit (`AdjustHud.hit`), which is what `rangeSource.tap` (MusicHost.kt:
   * 536-538) feeds the source. The keyboard's `number(side)` has no caller here.
   */
  private rangeTouch(action: number, x: number, y: number): boolean {
    const s = this.pageScale;
    const src = this.range;
    if (s === null || src === null) {
      return false;
    }
    if (action === ACTION_DOWN) {
      this.rangeOwns = true;
      return true;
    }
    if (!this.rangeOwns) {
      return false;
    }
    if (action === ACTION_UP) {
      this.rangeOwns = false;
      src.tap(this.rangeHud.hit(x - s.left, y, s));
      this.dirty = true;
    }
    return true;
  }

  /** The adjust HUD's own layer, above the page and the toast. */
  private drawAdjust(canvas: drawing.Canvas, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const g = new NpLayout(s);
    const brush = new drawing.Brush();
    brush.setAntiAlias(true);
    const pen = new drawing.Pen();
    pen.setAntiAlias(true);
    // `adjustHud` paints the scrim and the words with the brush it turns white
    // itself; the plus / minus icons are stroked glyphs, so they take the pen's
    // colour — a default pen is black on the black scrim, which is what kept the
    // two columns' icons off the screen until this overlay first opened.
    pen.setColor(Ink.WHITE);
    canvas.save();
    canvas.translate(s.left, 0);
    adjustHud(canvas, brush, pen, this.rangeHud, g, new AdjustInk(g), now);
    canvas.restore();
  }

  /**
   * `openSheet(sheet, pick)` (MusicHost.kt:1009-1020) over `openMenu`
   * (MusicHost.kt:978-1007): the menu is opened, turned into a value picker when
   * the sheet names a focus row, given its cells / swatches / wrapped lead, framed
   * into the host's box, and put on the stack as the sheet overlay. The page model
   * is told which row is being edited.
   */
  openSettingSheet(sheet: SettingSheet, pick: (i: number) => boolean): Overlay | null {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null) {
      return null;
    }
    // `holding()` (MusicHost.kt:1051) plus this port's own rule that a sheet only
    // opens over a page at rest with nothing above it.
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return null;
    }
    const now = Date.now();
    const menu = this.menu;
    menu.open(sheet.form, sheet.title, sheet.items, now, sheet.readOnly, sheet.mixedRow,
      sheet.mixedTitle, sheet.lead, sheet.confirm);
    if (sheet.focus >= 0) {
      menu.value(sheet.focus, sheet.mark, sheet.wrap, now);
    }
    if (sheet.values.length > 0 || sheet.mixed.length > 0) {
      menu.cells(sheet.values, sheet.mixed, -1);
    }
    if (sheet.swatches.length > 0) {
      menu.setSwatches(sheet.swatches);
    }
    if (sheet.wrapLead) {
      menu.wrapLead();
    }
    // `frameMenu` (MenuHost.kt:15-17): the box the panel plans itself into.
    menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
    this.sheetTarget = null;
    this.pressedMenuRow = -1;
    this.pressedScrim = false;
    // Every open is a new overlay for the original's identity check; this port
    // reuses one, so the previous sheet's `instantOver` must not survive.
    this.instantOver = null;
    this.sheetScrim = null;
    this.sheet.back = null;
    this.sheetAct = pick;
    stack.open(this.sheet, false, true, (n: number): void => {
      this.sheetOpened(n);
    });
    const top = stack.top;
    const m = top === null ? null : this.settingsModelOf(top);
    if (m !== null) {
      m.edit(sheet.edit !== null && sheet.focus >= 0 ? sheet.edit : null, sheet.lift);
    }
    hilog.info(DOMAIN, TAG, 'settings sheet: title=%{public}s items=%{public}d focus=%{public}d '
      + 'mark=%{public}d', sheet.title, sheet.items.length, sheet.focus, sheet.mark);
    return this.sheet;
  }

  /**
   * `PlayerRows.open(row)` (PlayerRows.kt:27-33): a key in `OPENED` opens an
   * app-side sheet and answers true, so the host's own `valueSheet` never runs
   * for it. The port has four of those sheets — `foldersSheet` for the
   * `library folders` row, `aboutSheet` for the about row, `scrobbleSheet` for
   * the scrobble rows; the sleep row's `Value(Sleep)` is the `Draft` branch of
   * `settingsTap`. `Correction` and `Eq` are `OPENED` keys as well, and their
   * acts push an EQ page this port does not have, so they answer true and only
   * log. The other `OPENED` keys' rows are not built by this port's catalog,
   * and `withheldOpen` has no `AppOffers` store behind it.
   */
  /**
   * `withheldOpen(key)` (SettingsActs.kt:807-815): a row this build does not offer
   * says so and does nothing else; a row with a withheld sheet opens it.
   *
   * `withheld()` is the app's callback (`AppOffers.onWithheld`, SettingsActs.kt:
   * 1070), and this port registers none — so it logs, which is what the original
   * does when no host is registered.
   */
  private withheldOpen(key: SettingKey): boolean {
    const i: SettingsInfo = this.settingsInfo();
    if (withheldRows(i).has(key)) {
      hilog.info(DOMAIN, TAG, 'withheld: no host (key=%{public}s)', key);
      return true;
    }
    const w = withheldSheet(key, i);
    if (w === null) {
      return false;
    }
    this.openSettingSheet(w.sheet, (at: number): boolean => {
      // `picked(sheet, i)` (SettingsActs.kt:877-883): the sheet closes unless the
      // act opened another one; a null act closes it and does nothing.
      const a = at >= 0 && at < w.acts.length ? w.acts[at] : null;
      if (a === null) {
        return true;
      }
      if (a.kind === SettingActKind.Withheld) {
        hilog.info(DOMAIN, TAG, 'withheld: no host (key=%{public}s)', a.key);
        return true;
      }
      return this.settingsPick(a.key, a.i);
    });
    return true;
  }

  /** `pick(key, i)` (SettingsActs.kt:558) for the acts a withheld sheet carries. */
  private settingsPick(key: SettingKey, i: number): boolean {
    const change: Map<string, string> | null = lookPick(key, i);
    if (change === null) {
      hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d (acts not ported)',
        key, i);
      return true;
    }
    this.lookStore.write(change);
    this.applyLook();
    hilog.info(DOMAIN, TAG, 'settings pick: key=%{public}s i=%{public}d -> look store', key, i);
    return true;
  }

  private openSettingsRow(row: SettingRow): boolean {
    const key: SettingKey = row.key as SettingKey;
    // `PhotoCommons/PhotoDeezer/PhotoFanartTv/PhotoYouTube -> SettingsAct.Source(id)`:
    // the source sheet toggles, reorders or clears one source's cached photos.
    const photoId: string | null = this.photoSourceIdOf(key);
    if (photoId !== null && this.artistPhotoSource !== null) {
      this.openPhotoSource(photoId);
      return true;
    }
    // `if (acts()?.withheldOpen(key) == true) return true` (PlayerRows.kt:29).
    if (this.withheldOpen(key)) {
      return true;
    }
    if (key === SettingKey.Folders) {
      // `actOf(row)` -> `SettingsAct.Folders` (SettingsModel.kt:639) ->
      // `show(foldersSheet(info()))` (SettingsActs.kt:546). `show` (SettingsActs.kt:
      // 392-396) opens the sheet and leaves `live` null, so nothing rebuilds it
      // while it is open.
      const w: WithheldSheet = foldersSheet(this.settingsInfo());
      this.openSettingSheet(w.sheet, (i: number): boolean => this.pickedFolders(w, i));
      return true;
    }
    if (key === SettingKey.About) {
      // `actOf(row)` -> `SettingsAct.About` (SettingsModel.kt:643) -> `about()`
      // (SettingsActs.kt:452-468) -> `show(aboutSheet(info().copy(card = space),
      // fits), Live.About)`. The port has no storage-card fact: `card()` is
      // always null, so the `CARD_MS` loop has nothing to rebuild, and
      // `cardFits` (Launcher.kt:1096-1104) is not ported — `fits` is read by
      // `cardWord` alone, so the host passes the original's own default.
      const sh: SettingSheet = aboutSheet(this.settingsInfo(), this.appName,
        (t: string, v: string): boolean => true);
      this.openSettingSheet(sh, (i: number): boolean => this.pickedAbout(sh, i));
      return true;
    }
    if (key === SettingKey.Eq || key === SettingKey.Correction) {
      // `actOf(row)` -> `SettingsAct.OpenEq` / `SettingsAct.OpenCorrection`
      // (SettingsModel.kt:645-646) -> `pushEq()` / `pushCorrection()` (SettingsActs.kt:
      // 560-561), whose own defaults are `{}` (:354-355): the host wires them to
      // `stack.push(Screen.Eq(...))` (Launcher.kt:1112-1113). `PlayerRows.open` answers
      // true for every `OPENED` key (PlayerRows.kt:30-32), so `settingsTap` answers true
      // at MusicHost.kt:1215 and the row's glow is cleared.
      if (key === SettingKey.Eq) {
        this.pushEq();
      } else {
        this.pushCorrection();
      }
      return true;
    }
    if (key !== SettingKey.LastFm && key !== SettingKey.ListenBrainz) {
      return false;
    }
    const sh: SettingSheet = scrobbleSheet(
      key === SettingKey.LastFm ? ScrobbleService.LastFm : ScrobbleService.ListenBrainz,
      this.settingsInfo());
    this.openSettingSheet(sh, (i: number): boolean => this.pickedScrobble(sh, i));
    return true;
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for `foldersSheet`: the lead
   * lines carry no act, `add folder` is `SettingsAct.AddFolder` -> `tree()`
   * (SettingsActs.kt:548) — the system picker, which this port opens as an audio
   * file selection, the only door to the user's files (a picked folder cannot be
   * walked, see `Picker.ets`) — and `remove folder` is
   * `SettingsAct.RemoveFolders` -> `show(removeFoldersSheet(info()))`
   * (SettingsActs.kt:550), which swaps this sheet for the remove list over the
   * same overlay.
   */
  private pickedFolders(w: WithheldSheet, i: number): boolean {
    const a = i >= 0 && i < w.acts.length ? w.acts[i] : null;
    const word: string = i >= 0 && i < w.sheet.items.length ? w.sheet.items[i] : '';
    if (a === null) {
      return true;
    }
    if (a.kind === SettingActKind.AddFolder) {
      // HarmonyOS sandbox forbids raw directory traversal; route to file picker.
      hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s '
        + '(select music)', w.sheet.title, i, word);
      this.importAudio();
      return true;
    }
    if (a.kind === SettingActKind.RemoveFolders) {
      const r: WithheldSheet = removeFoldersSheet(this.settingsInfo());
      this.reopenSettingSheet(this.sheet, r.sheet,
        (at: number): boolean => this.pickedRemoveFolder(r, at));
      return false;
    }
    hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s',
      w.sheet.title, i, word);
    return false;
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for `removeFoldersSheet`: each
   * line carries `SettingsAct.AskRemove(folder)`, which drops that folder, the
   * songs it indexed and its persistence grant. Everything else closes the
   * sheet.
   */
  private pickedRemoveFolder(w: WithheldSheet, i: number): boolean {
    const a = i >= 0 && i < w.acts.length ? w.acts[i] : null;
    const word: string = i >= 0 && i < w.sheet.items.length ? w.sheet.items[i] : '';
    if (a !== null && a.kind === SettingActKind.AskRemove && a.folder !== null) {
      const lib = this.lib;
      if (lib !== null) {
        lib.removeRoot(a.folder.uri);
        this.refreshLibrary();
      }
      hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s '
        + '(folder removed)', w.sheet.title, i, word);
      return true;
    }
    hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s',
      w.sheet.title, i, word);
    return true;
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for the about sheet: the one
   * act is `SettingsAct.Donate`, which opens the ko-fi page in a browser
   * (`context.donate()`, app/src/fdroid/kotlin/net/seilent/funeplayer/Donate.kt:7).
   * The port opens no browser, so the pick is logged. Nothing else is shown,
   * so the sheet closes.
   */
  private pickedAbout(sh: SettingSheet, i: number): boolean {
    const word: string = i >= 0 && i < sh.items.length ? sh.items[i] : '';
    hilog.info(DOMAIN, TAG, 'settings pick: title=%{public}s i=%{public}d word=%{public}s',
      sh.title, i, word);
    if (word === 'donate') {
      // Original aboutSheet's donate row opens https://ko-fi.com/seilent.
      if (this.appCtx !== null) {
        this.appCtx.openLink('https://ko-fi.com/seilent').catch((e: Error): void => {
          hilog.warn(DOMAIN, TAG, 'donate open failed: %{public}s', e.message);
        });
      }
      return true;
    }
    return true;
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for `scrobbleSheet`: toggles a
   * service, accepts a ListenBrainz token, or clears its account. Last.fm keeps
   * its original private-key requirement and cannot sign in in this workspace.
   */
  private pickedScrobble(sh: SettingSheet, i: number): boolean {
    const service: ScrobbleService = sh.title === 'last.fm'
      ? ScrobbleService.LastFm : ScrobbleService.ListenBrainz;
    const scrobbler = this.onlineScrobbler;
    if (scrobbler === null) {
      return true;
    }
    if (i === 0 || i === 1) {
      scrobbler.enable(service, i === 1);
      this.dirty = true;
      return true;
    }
    const current = scrobbler.view();
    const signed = service === ScrobbleService.ListenBrainz
      ? current.listenBrainzUser.length > 0 : current.lastFmUser.length > 0;
    if (signed) {
      scrobbler.signOut(service);
      this.dirty = true;
      return true;
    }
    if (service === ScrobbleService.ListenBrainz) {
      this.typed(new TypedAsk('listenbrainz token', '', true, '', '', 0, 1, 2048,
        (value: string): string | null => value.trim().length >= 8 ? null : 'invalid token',
        (value: string): void => {
          void scrobbler.listenBrainzToken(value).then((ok: boolean): void => {
            hilog.info(DOMAIN, TAG, 'listenbrainz sign-in: valid=%{public}s', String(ok));
            this.showToast(ok ? 'listenbrainz signed in' : 'invalid listenbrainz token', '', !ok);
            this.dirty = true;
          }).catch((e: Error): void => {
            hilog.warn(DOMAIN, TAG, 'listenbrainz sign-in failed: %{public}s', e.message);
            this.showToast('listenbrainz sign-in failed', '', false);
            this.dirty = true;
          });
        }));
    } else {
      hilog.warn(DOMAIN, TAG, 'Last.fm sign-in requires an app key and secret; none configured');
    }
    return true;
  }

  /**
   * `reopenSheet(o, sheet, pick)` (MusicHost.kt:1022-1049): the overlay's own menu
   * is opened again over the same overlay, keeping the scroll window and moving
   * the focus / mark rows by however much the lead grew or shrank. This port has
   * one sheet overlay, so "is one of the host's menu overlays" is `this.sheet`.
   */
  private reopenSettingSheet(o: Overlay, sheet: SettingSheet, pick: (i: number) => boolean): boolean {
    const stack = this.stack;
    const s = this.pageScale;
    if (stack === null || s === null || stack.overlay !== o || o.closing || this.sheet !== o) {
      return false;
    }
    const menu = this.menu;
    const lead: number = menu.lead;
    const focus: number = menu.focus.row;
    const mark: number = menu.mark;
    const value: boolean = menu.valueSheet;
    const first: number = menu.first;
    const free: boolean = menu.freeView;
    const t: number = Date.now();
    const a = this.arbiter;
    if (a !== null) {
      a.cancel();
    }
    menu.open(sheet.form, sheet.title, sheet.items, t, sheet.readOnly, sheet.mixedRow,
      sheet.mixedTitle, sheet.lead, sheet.confirm);
    const f: number = sheet.focus >= 0 ? sheet.focus : menu.lead + focus - lead;
    const k: number = sheet.mark >= 0 ? sheet.mark : (mark >= 0 ? menu.lead + mark - lead : -1);
    if (value || sheet.focus >= 0) {
      menu.value(f, k, sheet.wrap, t);
    } else {
      menu.focus.set(Math.min(Math.max(f, menu.lead), Math.max(menu.lead, sheet.items.length - 1)),
        sheet.items.length, t, false);
      if (k >= 0 && k < sheet.items.length) {
        menu.markAt(k);
      }
    }
    if (sheet.values.length > 0 || sheet.mixed.length > 0) {
      menu.cells(sheet.values, sheet.mixed, -1);
    }
    if (sheet.swatches.length > 0) {
      menu.setSwatches(sheet.swatches);
    }
    if (sheet.wrapLead) {
      menu.wrapLead();
    }
    menu.frame(px(Tok.statusTop + Tok.statusHeight, s.ppu), px(s.stdContentBottom, s.stdPpu));
    if (free) {
      menu.freeAt(first);
    }
    this.sheetAct = pick;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'settings sheet reopened: title=%{public}s items=%{public}d '
      + 'focus=%{public}d mark=%{public}d', sheet.title, sheet.items.length, f, k);
    return true;
  }

  /**
   * `sleepChanged()` (SettingsActs.kt:402-407): a timer's minute drop rebuilds the
   * sleep sheet that is still open, and a sheet that is no longer the host's
   * overlay stops being live.
   */
  private sleepChanged(): void {
    if (!this.sleepLive) {
      return;
    }
    const o: Overlay = this.sheet;
    const sh: SettingSheet = sleepSheet(this.settingsInfo(), false);
    if (!this.reopenSettingSheet(o, sh, (i: number): boolean => this.pickedSleep(sh, i))) {
      this.sleepLive = false;
    }
  }

  /**
   * `picked(sheet, i)` (SettingsActs.kt:877-883) for the sleep sheet: the item's
   * act is `SettingsAct.Sleep(minutes)` or nothing, and nothing else is shown, so
   * the sheet closes.
   */
  /** After a photo block / pick / cache change, reload Now Playing's artist photo. */
  private artAfterChange(): void {
    this.npArtTrack = -1;
    this.npArtImg = null;
    this.npPhotoTrack = -1;
    this.npPhotoImg = null;
    this.npPhotoRef = null;
    this.npBackdrop.swap(null);
    this.dirty = true;
  }

  /** `artistBackdrop` (ArtistBackdrop.kt): the NP backdrop is the artist photo,
   *  fetched separately from the cover while `artist photo` is on. */
  private ensureArtistPhoto(track: number | null, artist: string, now: number): void {
    const src = this.artistPhotoSource;
    if (!this.artistPhoto || src === null || track === null || artist.trim().length === 0) {
      if (this.npPhotoTrack !== -1 || this.npPhotoRef !== null) {
        this.npPhotoTrack = -1;
        this.npPhotoImg = null;
        this.npPhotoRef = null;
        this.npBackdrop.set(null, now);
        this.dirty = true;
      }
      return;
    }
    if (this.npPhotoTrack === track && this.npPhotoName === artist) {
      return;
    }
    this.npPhotoTrack = track;
    this.npPhotoName = artist;
    this.npPhotoImg = null;
    this.npPhotoRef = null;
    const want = track;
    const side = this.npGeo === null ? 512 : this.npGeo.artSide;
    void src.bytes(artist).then((bytes: ArrayBuffer | null): Promise<ArtImage | null> => {
      return bytes === null ? Promise.resolve(null) : decodePixelArt(bytes, side);
    }).then((photo: ArtImage | null): void => {
      if (want !== this.npPhotoTrack || artist !== this.npPhotoName || !this.artistPhoto) {
        return;
      }
      const gotRef: ArtPhotoRef | null = src.ref();
      if (photo === null || gotRef === null) {
        this.npPhotoImg = null;
        this.npPhotoRef = null;
        this.npBackdrop.set(null, Date.now());
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'artist photo: track=%{public}d artist=%{public}s none', want, artist);
        return;
      }
      this.npPhotoImg = photo;
      this.npPhotoRef = gotRef;
      this.npBackdrop.set(new NpPicture(photo.pixelMap()), now);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'artist photo: track=%{public}d source=%{public}s credit=%{public}s side=%{public}d',
        want, gotRef.source, gotRef.credit, side);
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'artist photo request failed: %{public}s', e.message);
    });
  }

  /** `sourceSheet(s)` (SettingsModel.kt:935): one photo source's own sheet. */
  private openPhotoSource(id: string): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const rows: ArtSource[] = src.sources();
    let target: ArtSource | null = null;
    let at = -1;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id) {
        target = rows[i];
        at = i;
        break;
      }
    }
    if (target === null || at < 0) {
      return;
    }
    const s = target;
    const items: string[] = ['off', 'on'];
    if (at > 0) {
      items.push('move up');
    }
    if (at < rows.length - 1) {
      items.push('move down');
    }
    items.push('clear photos');
    const sh = new SettingSheet(MenuForm.Sheet, s.label, items, [], [], s.on ? 1 : 0, false);
    this.openSettingSheet(sh, (i: number): boolean => {
      const w: string = i >= 0 && i < items.length ? items[i] : '';
      if (w === 'on' || w === 'off') {
        src.setSourceOn(s.id, w === 'on');
        this.npPhotoTrack = -1;
        this.npPhotoImg = null;
        this.npPhotoRef = null;
        this.npBackdrop.swap(null);
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'photo source: id=%{public}s on=%{public}s', s.id, w === 'on' ? 'true' : 'false');
      } else if (w === 'move up' || w === 'move down') {
        src.moveSource(s.id, w === 'move up' ? -1 : 1);
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'photo source move: id=%{public}s by=%{public}d', s.id, w === 'move up' ? -1 : 1);
      } else if (w === 'clear photos') {
        src.clearSource(s.id);
        this.artAfterChange();
        hilog.info(DOMAIN, TAG, 'photo source clear: id=%{public}s', s.id);
      }
      return true;
    });
  }

  /**
   * `SettingsAct.Credits -> show(creditsSheet(p.credits().map(::creditOf)))`
   * (SettingsActs.kt:568). Each row carries a page URL; tapping it asks the
   * system browser to open the attribution page.
   */
  private actArtCredits(): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const credits: SettingsCredit[] = src.credits().map((c: ArtCredit): SettingsCredit => {
      return new SettingsCredit(c.name, c.detail, c.page);
    });
    const sh: SettingSheet = creditsSheet(credits);
    const o = this.openSettingSheet(sh, (i: number): boolean => {
      const c: SettingsCredit | null = i >= 0 && i < credits.length ? credits[i] : null;
      if (c !== null && c.page.startsWith('https://') && this.appCtx !== null) {
        this.appCtx.openLink(c.page).catch((e: Error): void => {
          hilog.warn(DOMAIN, TAG, 'art credits link failed: %{public}s', e.message);
        });
      }
      return true;
    });
    hilog.info(DOMAIN, TAG, 'art credits: rows=%{public}d opened=%{public}s',
      credits.length, String(o !== null));
  }

  /** `SettingsAct.ClearAsk(null) -> clearAsk(null)` (SettingsActs.kt:579,749-756). */
  private actClearCache(): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const u: ArtUsage = src.usage();
    const sh: SettingSheet = clearSheet(null, new SettingsUse(u.photos, u.bytes));
    this.openSettingSheet(sh, (i: number): boolean => {
      const word: string = i >= 0 && i < sh.items.length ? sh.items[i] : '';
      if (word === 'clear cache') {
        src.clear();
        this.artAfterChange();
        hilog.info(DOMAIN, TAG, 'clear cache: photos=%{public}d bytes=%{public}d', u.photos, u.bytes);
      }
      return true;
    });
  }

  /** `SettingsAct.Blocked -> blockedSheet(p.lists().blocked.map(::blockOf))` (SettingsActs.kt:581). */
  private actBlockedList(): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const rows: SettingsBlock[] = src.blockedList().map((b: ArtBlock): SettingsBlock => {
      return new SettingsBlock(b.name, b.wrong ? 'wrong artist' : 'blocked', b.key, b.at, b.wrong);
    });
    const sh: SettingSheet = blockedSheet(rows);
    const o = this.openSettingSheet(sh, (i: number): boolean => {
      const b: SettingsBlock | null = i >= 0 && i < rows.length ? rows[i] : null;
      if (b === null) {
        return true;
      }
      const us: SettingSheet = unblockSheet(b);
      this.reopenSettingSheet(this.sheet, us, (j: number): boolean => {
        if (j === 0) {
          src.unblock(b.key, b.wrong);
          this.artAfterChange();
        }
        return true;
      });
      return false;
    });
    hilog.info(DOMAIN, TAG, 'blocked sheet: rows=%{public}d opened=%{public}s',
      rows.length, String(o !== null));
  }

  /** `SettingsAct.Picked -> pickedSheet(p.lists().picked.map(::pickRowOf))` (SettingsActs.kt:602). */
  private actPickedList(): void {
    const src = this.artistPhotoSource;
    if (src === null) {
      return;
    }
    const rows: SettingsPick[] = src.picksList().map((p: ArtPick): SettingsPick => {
      return new SettingsPick(p.name, p.failed ? 'failed' : 'picked', p.key, p.at, 'pick', p.failed);
    });
    const sh: SettingSheet = pickedSheet(rows);
    const o = this.openSettingSheet(sh, (i: number): boolean => {
      const p: SettingsPick | null = i >= 0 && i < rows.length ? rows[i] : null;
      if (p === null) {
        return true;
      }
      const rowSheet: SettingSheet = pickedRowSheet(p, !this.settingsInfo().offered.fetch);
      this.reopenSettingSheet(this.sheet, rowSheet, (j: number): boolean => {
        const word: string = j >= 0 && j < rowSheet.items.length ? rowSheet.items[j] : '';
        if (word === 'undo pick') {
          src.undoPick(p.key);
          this.artAfterChange();
        } else if (word === 'try again') {
          src.tryAgain(p.key);
          this.artAfterChange();
        }
        return true;
      });
      return false;
    });
    hilog.info(DOMAIN, TAG, 'picked sheet: rows=%{public}d opened=%{public}s',
      rows.length, String(o !== null));
  }

  /** `pickImage()` (SettingsActs.kt:667-682) via the system document picker. */
  private pickArtistPhoto(): void {
    const src = this.artistPhotoSource;
    const lib = this.lib;
    const track: number | null = this.npShown.track;
    const ctx = this.appCtx;
    if (src === null || lib === null || track === null || ctx === null) {
      return;
    }
    const song = lib.song(track);
    if (song === null) {
      return;
    }
    const artist: string = song.albumArtist.length > 0 ? song.albumArtist : song.artist;
    if (artist.trim().length === 0) {
      return;
    }
    const opts = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.fileSuffixFilters = ['.png', '.jpg', '.jpeg', '.webp'];
    const p = new picker.DocumentViewPicker(ctx);
    p.select(opts).then((uris: string[]): void => {
      if (uris.length === 0) {
        return;
      }
      let buf: ArrayBuffer;
      try {
        const f = fileIo.openSync(uris[0], fileIo.OpenMode.READ_ONLY);
        try {
          const size: number = fileIo.statSync(uris[0]).size;
          buf = new ArrayBuffer(size);
          fileIo.readSync(f.fd, buf);
        } finally {
          fileIo.closeSync(f);
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'pick image read failed: %{public}s', JSON.stringify(e));
        return;
      }
      if (src.setPicked(artist, buf)) {
        this.artAfterChange();
        hilog.info(DOMAIN, TAG, 'pick image: artist=%{public}s bytes=%{public}d',
          artist, buf.byteLength);
      }
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'pick image cancelled: %{public}s', e.message);
    });
  }

  private pickedSleep(sh: SettingSheet, i: number): boolean {
    const minutes: number | null = sleepActAt(sh, i);
    if (minutes !== null) {
      this.sleepTimer(minutes);
    }
    return true;
  }

  /** `sleep(minutes)` (SettingsActs.kt:480-484) — `feature` only logs a refusal. */
  private sleepTimer(minutes: number): void {
    const tr = this.transport;
    if (tr === null) {
      return;
    }
    if (minutes === 0 && this.sleepLeftNow() <= 0) {
      return;
    }
    try {
      tr.player.sleep(minutes);
      hilog.info(DOMAIN, TAG, 'sleep timer: minutes=%{public}d left=%{public}d', minutes,
        this.sleepLeftNow());
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'sleep timer: %{public}s', (e as Error).message);
    }
  }

  /** `sleepLeft(player)` (SettingsActs.kt:196-211): the minutes the timer still has. */
  private sleepLeftNow(): number {
    const st: PlayState = this.settingsState();
    return sleepLeftMinutes(st.sleepAtNanos, Date.now() * 1000000);
  }

  /**
   * `rowTap`'s `onCancel` (RowsLayer.kt:185-188): the press never became a tap.
   *
   * The row's tap stays: `drop(false)` answers the tap with `onCancel` and keeps
   * it as `g.faded`, and `swipeTake()` then answers that same target with `onCut`
   * (Arbiter.ets:575-607), so a drag that takes the press runs both on the row.
   * `at()` re-derives the field on the next press.
   */
  private cancelSettingsRow(): void {
    const tap: Tap | null = this.settingsRowTap;
    if (tap === null) {
      return;
    }
    tap.onCancel();
    this.dirty = true;
  }

  /** `rowTap`'s `onCut` (RowsLayer.kt:205-208): a drag took the press. */
  private cutSettingsRow(): void {
    const tap: Tap | null = this.settingsRowTap;
    if (tap === null) {
      return;
    }
    this.settingsRowTap = null;
    const cut: (() => void) | null = tap.onCut;
    if (cut !== null) {
      cut();
    }
    this.dirty = true;
  }

  /**
   * The EQ row's `onCancel` (RowsLayer.kt:185-188): the press never became a tap.
   *
   * The row's tap stays for the same reason as the settings row's: a drag that
   * takes the press answers the row with `onCut` after `onCancel`.
   */
  private cancelEqRow(): void {
    const tap: Tap | null = this.eqRowTap;
    if (tap === null) {
      return;
    }
    tap.onCancel();
    this.dirty = true;
  }

  /** The EQ row's `onCut` (RowsLayer.kt:205-208): a drag took the press. */
  private cutEqRow(): void {
    const tap: Tap | null = this.eqRowTap;
    if (tap === null) {
      return;
    }
    this.eqRowTap = null;
    const cut: (() => void) | null = tap.onCut;
    if (cut !== null) {
      cut();
    }
    this.dirty = true;
  }

  /**
   * The EQ strip's `onCancel` (Chrome.kt:296): a pivot press that never became a
   * tap goes out, whether the gesture was cancelled or a drag took it.
   */
  private clearEqPivot(): void {
    if (this.pressedEqPivot < 0) {
      return;
    }
    this.pressedEqPivot = -1;
    const chrome = this.eqChrome;
    if (chrome !== null) {
      chrome.clear();
    }
    this.dirty = true;
  }

  /** The playlists model for this page top, or null. */
  private playlistsModelOf(top: MusicEntry): PlaylistsModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof PlaylistsModel ? m : null;
  }

  /**
   * `syncPlaylists`: adopt the page geometry, read the listings once and tick
   * the pane. `load` answers false when nothing changed, so a still page costs
   * one comparison per frame and no redraw.
   */
  private syncPlaylists(m: PlaylistsModel, now: number): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    const geo = playlistsGeo(s);
    m.pane.scaleTo(s.ppu, new RowSpec(geo.pitch, geo.view));
    const tr = this.transport;
    const q = tr === null ? 0 : tr.state().queueSize;
    if (m.load(lib.view(), q, now)) {
      this.dirty = true;
    }
    // The scrollbar lives while the list has somewhere to go.
    const pt = this.playlistsTouch;
    m.over = pt === null ? 0 : pt.over;
    m.tick(now, m.pane.track.max > 0, pt !== null && (pt.moving || pt.scroll.dragging));
  }

  /** The list-view model for this page top, or null. */
  private listViewModelOf(top: MusicEntry): ListViewModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof ListViewModel ? m : null;
  }

  /**
   * `syncListView`: adopt the page geometry, read the rows the band shows (plus
   * the `AHEAD_ROWS` margin the original layer keeps) and tick the pane.
   * `show` answers true only for the first window, so a still page costs one
   * comparison per frame and no redraw.
   */
  private syncListView(m: ListViewModel, now: number): void {
    const s = this.pageScale;
    // The listing answers through the shell's `libraryView()` (`QueueView`), not
    // the raw library: `Listing.PLAYLIST` / favorites live on the same wrapper.
    const v = libraryView();
    if (v === null || s === null) {
      return;
    }
    const geo = listViewGeo(s);
    m.pane.scaleTo(s.ppu, new RowSpec(geo.pitch, geo.view));
    const q = m.track.q;
    const first = Math.floor(q / geo.pitch) - AHEAD_ROWS;
    const last = Math.floor((q + geo.view - 1) / geo.pitch) + AHEAD_ROWS;
    if (m.show(v, first - AHEAD_ROWS, last + AHEAD_ROWS)) {
      this.dirty = true;
    }
    // The scrollbar lives while the list has somewhere to go (`m.thumb`), and
    // it rises only while the finger (or a fling) is moving the list.
    const lt = this.listTouch;
    m.over = lt === null ? 0 : lt.over;
    m.tick(now, m.track.max > 0, lt !== null && (lt.moving || lt.scroll.dragging));
  }

  /** The queue model for this page top, or null. */
  private queueModelOf(top: MusicEntry): QueueModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof QueueModel ? m : null;
  }

  /**
   * `syncQueue`: QueueLayer.kt:82-105 as a synchronous read.
   *
   * The original collects `library.generation` into `loaded` and `player.state`
   * into `state` / `show` / `open` / `changed` / `sync`; this port answers both
   * from the shell each frame. The window the layer asks for is the band it
   * draws plus `AHEAD_ROWS` on either side.
   */
  private syncQueue(m: QueueModel, now: number): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    const geo = queueGeo(s);
    m.pane.scaleTo(s.ppu, new RowSpec(geo.pitch, geo.view));
    // The queue rows live on the shell's `QueueView`, which is the process-wide
    // `libraryView()` (M8-a); the raw `lib.view()` cannot answer `Listing.Queue`.
    const v = libraryView();
    if (v === null) {
      return;
    }
    // `library.generation.collect { m.loaded = it > 0 }` (QueueLayer.kt:85-90):
    // this port's LocalLibrary keeps `gen` at 0, so a read index with songs is
    // the same answer to "has the catalogue landed".
    m.loaded = v.generation() > 0 || !lib.isEmpty();
    const tr = this.transport;
    if (tr !== null) {
      const st = tr.state();
      if (!m.opened) {
        m.setState(st);
        m.show(v, st.index - AHEAD_ROWS, st.index + AHEAD_ROWS);
        if (m.open(st, now)) {
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'queue open: index=%{public}d size=%{public}d',
            st.index, st.queueSize);
        }
      } else if (m.changed(st)) {
        m.sync(v, st, now);
        this.dirty = true;
      }
    }
    const q = m.track.q;
    const first = Math.floor(q / geo.pitch) - AHEAD_ROWS;
    const last = Math.floor((q + geo.view - 1) / geo.pitch) + AHEAD_ROWS;
    m.show(v, first, last);
    // The scrollbar lives while the queue has somewhere to go, and it rises
    // only while the finger (or a fling) is moving the list.
    const qt = this.queueTouch;
    m.over = qt === null ? 0 : qt.over;
    m.tick(now, m.track.max > 0, qt !== null && (qt.moving || qt.scroll.dragging));
  }

  /** The album model for this page top, or null. */
  private albumModelOf(top: MusicEntry): AlbumModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof AlbumModel ? m : null;
  }

  /**
   * `syncAlbum`: adopt the page geometry, read the album once per generation,
   * read the rows the band shows (plus the `AHEAD_ROWS` margin the original
   * layer keeps) and tick the page.
   *
   * AlbumLayer.kt:87-92 adopts the geometry (rescaling the track when the window
   * changed), :132-140 installs the count, :164-191 reads the head and the
   * listing once per generation, :185-191 reads the window, :144-156 ticks.
   */
  private syncAlbum(m: AlbumModel, now: number): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    const geo = new AlbumGeo(s);
    if (m.ppu > 0 && m.ppu !== s.ppu) {
      m.track.rescaleSpec(m.ppu, s.ppu, geo.spec());
    }
    m.ppu = s.ppu;
    m.geometry(geo);
    const v = lib.view();
    const gen = v.generation();
    // AlbumLayer.kt:164-184 reads once per generation. The original's `gen <= 0`
    // guard means "the library is not ready yet"; this port's LocalLibrary
    // answers with generation 0 from the first frame, so the read is keyed on
    // `m.gen != gen` alone.
    if (m.gen !== gen) {
      if (m.total >= 0) {
        m.migrate(v, now);
      } else {
        if (m.head === null) {
          const at = v.indexOf(Listing.albums(), Kind.Album, m.id);
          if (at !== null) {
            const rows = v.page(Listing.albums(), at, 1).rows;
            if (rows.length > 0) {
              m.head = rows[0];
            }
          }
        }
        m.load(v);
      }
      this.dirty = true;
    }
    if (m.counted !== m.count) {
      m.track.countTo(m.count, m.track.first);
      m.counted = m.count;
      if (m.song !== null && m.count > 0) {
        m.song = null;
        m.aimTo(m.intoView(m.focus.row));
      }
    }
    const first = m.track.drawFirst;
    const last = m.track.rowAt(m.track.q + geo.view - 1);
    m.show(v, first - AHEAD_ROWS, last + AHEAD_ROWS);
    this.syncAlbumArt(m, geo);
    const tr = this.transport;
    if (tr !== null) {
      m.play(tr.state());
    }
    const touch = this.albumTouch;
    const moving = touch !== null && (touch.moving || touch.scroll.dragging);
    m.tick(now, geo.thumb(m.track) !== null, moving);
    if (m.wakes !== this.albumWakes) {
      this.albumWakes = m.wakes;
      this.dirty = true;
    }
    if (!this.albumLogged) {
      this.albumLogged = true;
      hilog.info(DOMAIN, TAG, 'album sync: gen=%{public}d mgen=%{public}d total=%{public}d '
        + 'count=%{public}d loads=%{public}d head=%{public}s art=%{public}s q=%{public}d '
        + 'view=%{public}d rows=%{public}s', gen, m.gen, m.total, m.count, m.loads,
        m.head === null ? 'none' : m.head.title,
        m.head !== null && m.head.art !== null ? 'yes' : 'none', m.track.q, geo.view,
        m.row(m.track.drawFirst) === null ? 'null' : 'ok');
    }
  }

  /** 进专辑页第一帧前就从内存缓存塞入已有封面，避免 T2 飞行磁块先闪灰块。 */
  private primeAlbumArt(m: AlbumModel): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    if (m.head === null) {
      const v = lib.view();
      const at = v.indexOf(Listing.albums(), Kind.Album, m.id);
      if (at !== null) {
        const rows = v.page(Listing.albums(), at, 1).rows;
        if (rows.length > 0) {
          m.head = rows[0];
        }
      }
    }
    const h = m.head;
    const ref: ArtRef | null = h === null ? null : h.art;
    if (ref === null) {
      return;
    }
    const geo = new AlbumGeo(s);
    if (m.geo === null) {
      m.geo = geo;
    }
    const gk = ArtKey.cover(ref.toString(), geo.grid);
    const grid = lib.peekCover(ref.track, geo.grid);
    if (grid !== null && !m.art.has(gk)) {
      m.art.set(gk, grid);
    }
    const lk = ArtKey.cover(ref.toString(), geo.large);
    const large = lib.peekCover(ref.track, geo.large);
    if (large !== null && !m.art.has(lk)) {
      m.art.set(lk, large);
    }
  }

  /** `loadArt` (AlbumLayer.kt:193-207): the head's cover at `large`, then `grid`. */
  private syncAlbumArt(m: AlbumModel, geo: AlbumGeo): void {
    if (m.loads === 0) {
      return;
    }
    const h = m.head;
    const ref: ArtRef | null = h === null ? null : h.art;
    if (ref === null) {
      return;
    }
    this.askAlbumArt(m, ref, geo.large);
    this.askAlbumArt(m, ref, geo.grid);
  }

  /** One cover read into `m.art`, unless it is already there or still in flight. */
  private askAlbumArt(m: AlbumModel, ref: ArtRef, side: number): void {
    const lib = this.lib;
    const key = ArtKey.cover(ref.toString(), side);
    if (lib === null || m.art.has(key) || this.artPending.has(key)) {
      return;
    }
    this.artPending.add(key);
    m.readArt(ref, side,
      (rf: ArtRef, sd: number): Promise<ArtImage | null> => lib.cover(rf.track, sd),
      (rf: ArtRef, sd: number): ArtImage | null => lib.peekCover(rf.track, sd))
      .then((refused: boolean): void => {
        this.artPending.delete(key);
        if (!refused) {
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'album art: side=%{public}d keys=%{public}d arts=%{public}d',
            side, m.art.size, m.arts);
        }
      })
      .catch((e: Error): void => {
        this.artPending.delete(key);
        hilog.warn(DOMAIN, TAG, 'album art failed: %{public}s', JSON.stringify(e));
      });
  }

  /** The artist model for this page top, or null. */
  private artistModelOf(top: MusicEntry): ArtistModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof ArtistModel ? m : null;
  }

  /**
   * `syncArtist`: adopt the page geometry, read the artist once per generation,
   * read the rows the showing pane's band shows (plus the `AHEAD_ROWS` margin
   * the original layer keeps), read the albums pane's covers and tick the page.
   *
   * ArtistLayer.kt:87-92 adopts the geometry (rescaling each pane's track when
   * the window changed), :132-140 installs the counts, :164-184 reads the artist
   * once per generation, :185-191 reads the window, :193-231 reads the covers,
   * :144-156 ticks.
   */
  private syncArtist(m: ArtistModel, now: number): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    const geo = new ArtistGeo(s);
    for (let i = 0; i < m.panes.length; i++) {
      const pane = m.panes[i];
      if (pane.ppu > 0 && pane.ppu !== s.ppu) {
        pane.track.rescaleSpec(pane.ppu, s.ppu, geo.spec(pane.pivot));
      }
      pane.ppu = s.ppu;
    }
    m.geometry(geo);
    const v = lib.view();
    const gen = v.generation();
    if (m.gen !== gen) {
      if (m.loads > 0) {
        m.migrate(v, now);
      } else {
        m.load(v);
      }
      this.dirty = true;
    }
    const p = m.pivot;
    const pn = m.panes[p];
    // ArtistLayer.kt:136-140 installs the counts on every pane's list, not only
    // the showing one, so a switch never meets a track that has no rows.
    for (let k = 0; k < m.panes.length; k++) {
      const pk = m.panes[k];
      if (pk.counted !== pk.count) {
        pk.track.countTo(pk.count, pk.track.first);
        pk.counted = pk.count;
      }
    }
    const first = pn.track.drawFirst;
    const last = pn.track.rowAt(pn.track.q + geo.view - 1);
    m.show(v, p, first - AHEAD_ROWS, last + AHEAD_ROWS);
    this.syncArtistArt(m, geo);
    const tr = this.transport;
    if (tr !== null) {
      // ArtistLayer.kt:234-242: the track on air tints its song row, and its
      // album's row keeps the accent.
      const st = tr.state();
      m.track = st.track;
      m.playing = st.track === null ? null : v.trackIds(st.track);
    }
    // ArtistLayer.kt:95: the strip follows the model once a switch has landed.
    const chrome = this.artistChrome;
    if (chrome !== null && !m.switching(now) && chrome.active !== m.pivot) {
      chrome.select(m.pivot);
    }
    // ArtistLayer.kt:153: the fade is asked whether the showing pane's list is
    // moving or being dragged.
    const touch: ListTouch | null = p < this.artistLists.length ? this.artistLists[p] : null;
    const moving = touch !== null && (touch.moving || touch.scroll.dragging);
    m.tick(now, geo.thumb(pn.track) !== null, moving);
    if (m.wakes !== this.artistWakes) {
      this.artistWakes = m.wakes;
      this.dirty = true;
    }
    if (!this.artistLogged) {
      this.artistLogged = true;
      hilog.info(DOMAIN, TAG, 'artist sync: gen=%{public}d mgen=%{public}d pivot=%{public}d '
        + 'name=%{public}s albums=%{public}d songs=%{public}d loads=%{public}d q=%{public}d '
        + 'view=%{public}d rows=%{public}s', gen, m.gen, m.pivot,
        m.name === null ? 'none' : m.name, m.panes[ARTIST_ALBUMS].total,
        m.panes[ARTIST_SONGS].total, m.loads, pn.track.q, geo.view,
        pn.row(pn.track.drawFirst) === null ? 'null' : 'ok');
    }
  }

  /**
   * `loadArt` (ArtistLayer.kt:193-231): the albums pane's covers at `geo.side`,
   * then every key that is no longer asked for is dropped.
   */
  private syncArtistArt(m: ArtistModel, geo: ArtistGeo): void {
    if (m.loads === 0) {
      return;
    }
    const albums = m.panes[ARTIST_ALBUMS];
    const t = albums.track;
    const lo = Math.max(0, t.drawFirst - AHEAD_ROWS);
    const hi = Math.min(albums.count - 1, t.rowAt(t.q + geo.view - 1) + AHEAD_ROWS);
    const keys: Set<string> = new Set<string>();
    for (let r = lo; r <= hi; r++) {
      const row = albums.row(r);
      const ref: ArtRef | null = row === null ? null : row.art;
      if (ref === null) {
        continue;
      }
      keys.add(ArtKey.cover(ref.toString(), geo.side));
      this.askArtistArt(m, ref, geo.side);
    }
    if (keys.size > 0) {
      m.keepArt(keys);
    }
  }

  /** One cover read into `m.art`, unless it is already there or still in flight. */
  private askArtistArt(m: ArtistModel, ref: ArtRef, side: number): void {
    const lib = this.lib;
    const key = ArtKey.cover(ref.toString(), side);
    if (lib === null || m.art.has(key) || this.artPending.has(key)) {
      return;
    }
    this.artPending.add(key);
    m.readArt(ref, side,
      (rf: ArtRef, sd: number): Promise<ArtImage | null> => lib.cover(rf.track, sd),
      (rf: ArtRef, sd: number): ArtImage | null => lib.peekCover(rf.track, sd))
      .then((refused: boolean): void => {
        this.artPending.delete(key);
        if (!refused) {
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'artist art: side=%{public}d keys=%{public}d', side,
            m.art.size);
        }
      })
      .catch((e: Error): void => {
        this.artPending.delete(key);
        hilog.warn(DOMAIN, TAG, 'artist art failed: %{public}s', JSON.stringify(e));
      });
  }

  /**
   * `pivotSwitch`: PivotPage.kt:58-66 — the model and the chrome switch together.
   *
   * `haltList` stops the showing pivot's list first, then the model's `switchTo`
   * answers whether it moved, and only then does the strip slide the same way
   * (`chrome.switchTo(m.pivot, now, m.switchDir)`). Asking for the pivot that is
   * already showing is `toTop`, not a switch.
   */
  private pivotSwitch(hm: PivotPage, chrome: Chrome | null, to: number, now: number): void {
    if (to === hm.pivot) {
      if (hm.toTop(now)) {
        hm.poke();
      }
      return;
    }
    hm.haltList();
    if (hm.switchTo(to, now) && chrome !== null) {
      chrome.switchTo(hm.pivot, now, hm.switchDir);
    }
    hm.poke();
  }

  /**
   * `pivotLand`: PivotPage.kt:51-56 — a switch that is still moving lands now.
   *
   * The original asks this from `pivotWatch` on the next first-down, so a press
   * that arrives mid-switch finishes it instead of starting on top of it. The
   * port asks from `tap.onPress`, the same first-down.
   */
  private pivotLand(hm: PivotPage, chrome: Chrome | null, now: number): void {
    if (!hm.motionActive(now)) {
      return;
    }
    hm.land();
    if (chrome !== null) {
      chrome.select(hm.pivot);
    }
    hm.poke();
  }

  /**
   * `syncPlaying`: tell the hub what is on air — Hub.kt:1050-1053.
   *
   * `HubModel.play` reads `trackIds` for the current track, so this runs once
   * per track change instead of every frame; `refreshLibrary` forgets the track
   * so the ids are read again after an import.
   */
  private syncPlaying(hm: HubModel): void {
    const tr = this.transport;
    const lib = this.lib;
    if (tr === null || lib === null) {
      return;
    }
    const st = tr.state();
    if (st.track === this.playedTrack) {
      if (this.playSkipLogged !== st.track) {
        this.playSkipLogged = st.track;
        hilog.info(DOMAIN, TAG, 'hub play skipped: track=%{public}s', String(st.track));
      }
      return;
    }
    this.playedTrack = st.track;
    hm.play(lib.view(), st);
    hilog.info(DOMAIN, TAG, 'hub play: track=%{public}s playing=%{public}s',
      String(st.track), String(hm.playing.track));
  }

  /**
   * `syncThumbs`: read the covers behind the artist / genre rows on screen —
   * Hub.kt:1026-1040, which the host calls for the visible window.
   *
   * The pane memoises per row id (`firsts`), so calling this every frame only
   * does work when a row scrolls into the window for the first time. Drawing
   * the thumbs is the hub's drawing half and lands with M4.
   */
  private syncThumbs(hm: HubModel): void {
    const lib = this.lib;
    if (lib === null) {
      return;
    }
    const pn = hm.pane();
    const m = pn.map;
    if (m === null) {
      return;
    }
    // The window is the track's own: `first = rowAt(q)`, `last = rowAt(q + view - 1)`
    // (HubLayer.kt:105-112), now that the pane's track carries the px spec.
    const first = pn.track.first;
    const last = pn.track.rowAt(pn.track.q + pn.track.view - 1);
    const before = pn.thumbsRead;
    hm.thumbs(lib.view(), hm.pivot, first, last, 4);
    if (pn.thumbsRead !== before && !this.thumbsLogged) {
      this.thumbsLogged = true;
      hilog.info(DOMAIN, TAG, 'hub thumbs: pivot=%{public}d rows=%{public}d read=%{public}d',
        hm.pivot, m.count, pn.thumbsRead);
    }
  }

  /**
   * `syncArt`: the covers behind the grid tiles and the artist / genre thumbs —
   * `loadArt` (HubLayer.kt:765-788) plus the key half of `keepShown`
   * (HubLayer.kt:146-178).
   *
   * The key window is the shown rows plus `AHEAD_ROWS` on both sides, and every
   * key outside it is dropped so the map cannot grow with the library; the thumbs
   * branch only *loads* the shown rows, exactly as `loadArt` does. The original
   * asks from an effect that runs once per window; the port asks from the frame,
   * so a key whose read is still in flight is remembered in `artPending` —
   * otherwise the same decode would be started again on every tick.
   */
  private syncArt(hm: HubModel): void {
    const chrome = this.hubChrome;
    if (this.lib === null || chrome === null) {
      return;
    }
    const s = chrome.scale;
    const grid = new HubGrid(s);
    const side = px(Tok.rowThumb, s.stdPpu);
    const gap = px(Tok.rowThumbGap, s.stdPpu);
    const right = px(s.w - Tok.edge, s.ppu);
    const thumbX = Layout.thumbsX(s, true);
    const keys = new Set<string>();
    const panes = hm.panes();
    for (let p = 0; p < panes.length; p++) {
      const pn = panes[p];
      const m = pn.map;
      if (m === null || m.count === 0) {
        continue;
      }
      // `hubShown` (HubLayer.kt:105-112): `first = rowAt(q)`, `last = rowAt(q + view - 1)`,
      // then ± AHEAD_ROWS.
      const first = pn.track.first;
      const last = pn.track.rowAt(pn.track.q + pn.track.view - 1);
      const from = Math.max(0, first - AHEAD_ROWS);
      const to = Math.min(m.count - 1, last + AHEAD_ROWS);
      const loading = p === hm.pivot;
      if (hm.grid(p)) {
        // HubLayer.kt:770-774: one cover per cell, window ± AHEAD_ROWS.
        for (let r = from; r <= to; r++) {
          for (let k = 0; k < m.cells(r); k++) {
            const v = pn.cell(r, k);
            if (letterOf(v) >= 0) {
              continue;
            }
            const row = pn.row(v);
            const ref: ArtRef | null = row === null ? null : row.art;
            if (ref === null) {
              continue;
            }
            const key = ArtKey.cover(ref.toString(), grid.tile);
            keys.add(key);
            if (loading) {
              this.askArt(hm, ref, grid.tile, key);
            }
          }
        }
        continue;
      }
      if (!hubThumbs(hm.role(p))) {
        continue;
      }
      // HubLayer.kt:776-788: the strip behind a row, as far as `thumbRight`.
      for (let r = from; r <= to; r++) {
        const row = pn.row(pn.cell(r, 0));
        if (row === null) {
          continue;
        }
        const refs = pn.thumbs.get(row.id);
        if (refs === undefined) {
          continue;
        }
        let x = thumbX;
        for (let i = 0; i < refs.length; i++) {
          if (x + side > right) {
            break;
          }
          const ref = refs[i];
          if (ref !== null) {
            const key = ArtKey.cover(ref.toString(), side);
            keys.add(key);
            if (loading && r >= first && r <= last) {
              this.askArt(hm, ref, side, key);
            }
          }
          x += side + gap;
        }
      }
    }
    hm.keepArt(keys);
  }

  /** One cover read into `hm.art`, unless it is already there or still in flight. */
  private askArt(hm: HubModel, ref: ArtRef, side: number, key: string): void {
    const lib = this.lib;
    if (lib === null || hm.art.has(key) || this.artPending.has(key)) {
      return;
    }
    this.artPending.add(key);
    hm.readArt(ref, side,
      (rf: ArtRef, sd: number): Promise<ArtImage | null> => lib.cover(rf.track, sd),
      (rf: ArtRef, sd: number): ArtImage | null => lib.peekCover(rf.track, sd))
      .then((refused: boolean): void => {
        this.artPending.delete(key);
        if (!refused) {
          this.dirty = true;
          if (!this.artLogged) {
            this.artLogged = true;
            const got: ArtImage | null | undefined = hm.art.get(key);
            hilog.info(DOMAIN, TAG, 'hub art: side=%{public}d keys=%{public}d got=%{public}s',
              side, hm.art.size, got === undefined || got === null ? 'none' : `w${got.width}`);
          }
        }
      })
      .catch((e: Error): void => {
        this.artPending.delete(key);
        hilog.warn(DOMAIN, TAG, 'hub art failed: %{public}s', JSON.stringify(e));
      });
  }

  /**
   * `hubUnpress(now)`: the hub's press ended, so focus snaps back to the row it
   * was on before the finger landed — Hub.kt:617 (`pane.unpress`).
   */
  private hubUnpress(now: number): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm !== null) {
      hm.unpress(now);
      this.dirty = true;
    }
  }

  /**
   * `cut` (HomeHost.kt:178-184): a gesture took the home's press — the panel's
   * drag does, and so does a swipe. The ring, the row presses, the lit row and
   * the glow all go at once; the panel's own press is not part of it (the
   * original's quickplay taps carry no `onCut`).
   */
  private cutHomePress(): void {
    const menu = this.homeMenu;
    if (menu === null) {
      return;
    }
    menu.ring.drop();
    menu.items.drop();
    menu.lit.up();
    menu.glow.clear();
    this.pressedItem = -1;
    this.pressedRing = false;
    this.pressedPeek = false;
    this.pressedBack = false;
    this.dirty = true;
  }

  private cancelHomePress(): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const hm = top === null ? null : this.hubModelOf(top);
    if (hm !== null) {
      // HubLayer.kt:563-568: a press that never became a tap lets the ring go.
      hm.pane().press.cancel(Date.now());
    }
    this.hubUnpress(Date.now());
    const menu = this.homeMenu;
    if (menu !== null) {
      menu.cancel(Date.now());
    }
    // Quickplay.kt:521-525: the panel's own press goes with it, and so does the
    // ask it was holding — the tap's `onCancel` is `st.cancel(now()); onVeto()`.
    this.qpPress.cancel(Date.now());
    this.vetoQp();
    this.pressedItem = -1;
    this.pressedRing = false;
    this.pressedPeek = false;
    this.pressedBack = false;
    this.pressedTile = -1;
    this.pressedGuide = false;
    this.pressedPivot = -1;
    this.pressedCell = -1;
    // `PageChrome`'s `onCancel` (Chrome.kt:296): a press that never became a tap
    // leaves no label lit.
    const chrome = this.hubChrome;
    if (chrome !== null) {
      chrome.clear();
    }
    const t = this.npTouch;
    if (t !== null) {
      t.cancel(Date.now());
    }
  }

  /** `atPlaylists`: a press inside the playlists page's row band. */
  private atPlaylists(m: PlaylistsModel, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const geo = playlistsGeo(s);
    const n = m.size;
    if (n <= 0 || y < geo.top || y >= geo.bottom) {
      return;
    }
    const r = Math.floor((y - geo.top + m.pane.track.q) / geo.pitch);
    if (r < 0 || r >= n || m.rowModel(r) === null) {
      return;
    }
    m.pane.down(r, n, now);
    this.pressedPlayRow = r;
    this.dirty = true;
  }

  /**
   * `cutRowPress`: `rowTap`'s `onCut` (AlbumLayer.kt:252-256) — a drag took the
   * press, so the row's ring and glow go.
   */
  private cutRowPress(): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    // `rowTap`'s `onCut` on the album column (AlbumColLayer.kt:231-234).
    const cm = top === null ? null : this.colModelOf(top);
    if (cm !== null) {
      cm.press.drop();
      cm.poke();
      this.colRow = -1;
      this.colRing = false;
      this.dirty = true;
      return;
    }
    const al = top === null ? null : this.albumModelOf(top);
    if (al === null) {
      return;
    }
    al.press.drop();
    al.glow.off();
    // `headTap`'s `onCut` (AlbumLayer.kt:311-314): the rings' press goes too.
    al.rings.drop();
    al.poke();
    this.pressedAlbumRow = -1;
    this.pressedAlbumRing = -1;
    this.pressedAlbumHead = false;
    this.pressedAlbumArt = false;
    this.dirty = true;
  }

  /**
   * `cancelRowPress`: `rowTap`'s `onCancel` (AlbumLayer.kt:247-251) — the press
   * was cancelled, so the row's ring cancels and the page asks for a frame.
   */
  private cancelRowPress(now: number): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    // `rowTap`'s `onCancel` on the album column (AlbumColLayer.kt:225-230): a
    // press that armed a row cancels it.
    const cm = top === null ? null : this.colModelOf(top);
    if (cm !== null) {
      if (this.colRow >= 0) {
        cm.press.cancel(now);
        cm.poke();
      }
      this.colRow = -1;
      this.colRing = false;
      this.dirty = true;
      return;
    }
    const al = top === null ? null : this.albumModelOf(top);
    if (al === null) {
      return;
    }
    // `headTap`'s `onCancel` (AlbumLayer.kt:307-310): a ring's press cancels.
    if (this.pressedAlbumRing >= 0) {
      al.rings.cancel(now);
      al.poke();
      this.pressedAlbumRing = -1;
      this.pressedAlbumHead = false;
      this.pressedAlbumArt = false;
      this.dirty = true;
      return;
    }
    if (this.pressedAlbumRow < 0) {
      return;
    }
    al.press.cancel(now);
    al.poke();
    this.pressedAlbumRow = -1;
    this.dirty = true;
  }

  /**
   * `atAlbum`: `rowTap`'s `onAt` (AlbumLayer.kt:282-295) and `headTap`'s `onAt`
   * (AlbumLayer.kt:333-343) — a press in the header band asks which ring it hit
   * (and arms it), a press in the row band gives the row focus.
   *
   * The original's `o.y - s.headerDrop` is the layer's own drop; this port draws
   * the page at its own coordinates, so the press arrives already page-local.
   */
  private atAlbum(m: AlbumModel, x: number, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const geo = new AlbumGeo(s);
    // `headTap`'s box (AlbumLayer.kt:411): the header band, above the rows.
    const band = geo.headBand();
    if (y >= band.y0 && y < band.y1 && x >= band.x0 && x < band.x1) {
      const i: number = m.ringAt(x, y);
      const head: boolean = i < 0 && m.headAt(x, y);
      const art: boolean = head && m.artAt(x, y);
      if (i >= 0) {
        m.ringDown(i, now);
      }
      m.poke();
      this.pressedAlbumRing = i;
      this.pressedAlbumHead = head;
      this.pressedAlbumArt = art;
      this.dirty = true;
      return;
    }
    const n = m.count;
    if (n <= 0 || y < geo.top || y >= geo.bottom) {
      return;
    }
    const r = m.track.rowAt(y - geo.top + m.track.q);
    if (r < 0 || r >= n || m.row(r) === null) {
      return;
    }
    m.focus.set(r, n, now, true);
    m.onRings = false;
    m.press.down(r, now);
    m.glow.arm(r, now);
    m.poke();
    this.pressedAlbumRow = r;
    this.dirty = true;
  }

  /**
   * `tapAlbum`: `rowTap`'s `onTap` (AlbumLayer.kt:257-270) and `headTap`'s
   * `onTap` (AlbumLayer.kt:315-322) — a ring flashes and acts, the cover docks,
   * a row flashes, aims and plays; a refused tap takes the light back.
   */
  private tapAlbum(m: AlbumModel, now: number): void {
    const ring: number = this.pressedAlbumRing;
    const art: boolean = this.pressedAlbumArt;
    this.pressedAlbumRing = -1;
    this.pressedAlbumHead = false;
    this.pressedAlbumArt = false;
    if (ring >= 0) {
      m.rings.tap(now);
      if (!this.albumRing(m, ring)) {
        m.rings.untap(now);
      }
    }
    if (art) {
      m.artTap();
    }
    const r = this.pressedAlbumRow;
    this.pressedAlbumRow = -1;
    if (r >= 0) {
      m.press.tap(now);
      m.aimTo(m.intoView(r));
      if (!this.playListingAt(Listing.albumTracks(m.id), r,
        m.head === null ? '' : m.head.title)) {
        m.press.untap(now);
      }
    }
    m.poke();
    this.dirty = true;
  }

  /**
   * `albumRing`: `onRing` (MusicPages.kt:305-314) — the add ring enqueues the
   * album's tracks at once (`acts.albumAdd(m)` → `ringAdd("album add",
   * m.albumTarget())`, MusicHost.kt:2114-2126: `runSheet(ADD, t, s)` plus the
   * typed toast, and the ring answers true as long as the page still has a
   * target and a library to read); play and shuffle open the player over
   * `s.player.play(Listing.AlbumTracks(m.id), m.gen, -1, 0L, i == ALBUM_SHUFFLE)`,
   * so the queue picks the slot itself and only the shuffle ring shuffles.
   */
  private albumRing(m: AlbumModel, i: number): boolean {
    if (m.gen < 0) {
      return false;
    }
    if (i === ALBUM_ADD) {
      const t = m.albumTarget();
      if (t === null || this.transport === null || this.lib === null) {
        return false;
      }
      this.sheetQueue(t, false);
      return true;
    }
    return this.playListingAt(Listing.albumTracks(m.id), -1,
      m.head === null ? '' : m.head.title, true, i === ALBUM_SHUFFLE);
  }

  /**
   * `albumAim(now)`: AlbumLayer.kt:212-236 — `LaunchedEffect(m.aims)` eases the
   * list from its offset to `m.aim` over `Tok.motion_scroll`, and is cut by a
   * drag, a fling, a new `cuts` or a new aim.
   */
  private albumAim(m: AlbumModel, now: number): void {
    const l = this.albumTouch;
    if (l === null || l.aim !== null || m.aims === 0) {
      this.albumAimList = null;
      return;
    }
    if (m.aims !== this.albumAimSeen) {
      this.albumAimSeen = m.aims;
      const tr = m.track;
      this.albumAimList = l;
      this.albumAimFrom = tr.q;
      this.albumAimTo = Math.min(Math.max(m.aim, 0), tr.max);
      this.albumAimT0 = -1;
      this.albumAimE = 0;
      this.albumAimCuts = l.cuts;
      l.aim = this.albumAimTo;
      hilog.info(DOMAIN, TAG, 'album aim: from=%{public}d to=%{public}d max=%{public}d',
        this.albumAimFrom, this.albumAimTo, tr.max);
    }
    const list = this.albumAimList;
    if (list === null) {
      return;
    }
    const d = Tok.motion_scroll;
    if (this.albumAimE >= d || list.scroll.dragging || list.moving
      || list.cuts !== this.albumAimCuts || list.aim !== this.albumAimTo) {
      if (list.aim === this.albumAimTo) {
        list.aim = null;
      }
      this.albumAimList = null;
      m.aimed = Math.max(m.aimed, this.albumAimSeen);
      return;
    }
    if (this.albumAimT0 < 0) {
      this.albumAimT0 = now;
    }
    this.albumAimE = now - this.albumAimT0;
    const t = Math.min(Math.max(this.albumAimE / d, 0), 1);
    const tr = m.track;
    tr.q = Math.min(Math.max(Math.round(lerp(this.albumAimFrom, this.albumAimTo,
      Curves.easeIn.at(t))), 0), tr.max);
    this.dirty = true;
    if (this.albumAimE >= d) {
      this.albumAimList = null;
      m.aimed = Math.max(m.aimed, this.albumAimSeen);
      hilog.info(DOMAIN, TAG, 'album aim done: q=%{public}d', tr.q);
    }
  }

  /** The album-column model for this page top, or null. */
  private colModelOf(top: MusicEntry): AlbumColModel | null {
    const models = this.models;
    if (models === null) {
      return null;
    }
    const m = models.get(top.entry);
    return m instanceof AlbumColModel ? m : null;
  }

  /**
   * `syncCol`: adopt the page geometry, read the album sections once per
   * generation, read the rows and covers the band shows (plus the `AHEAD_ROWS`
   * margin the layer keeps) and tick the page — AlbumColLayer.kt:64-198, read
   * from the host's frame pump.
   */
  private colGeoOf(s: Scale): AlbumColGeo {
    if (this.colGeoCache === null || this.colGeoScale !== s) {
      this.colGeoScale = s;
      this.colGeoCache = new AlbumColGeo(s);
    }
    return this.colGeoCache;
  }

  /**
   * HarmonyOS background warm-up: decode album covers once while the app rests
   * at home so entering a hub/album list draws covers on the first frame.
   */
  private async prewarmCovers(): Promise<void> {
    const lib = this.lib;
    if (lib === null) {
      return;
    }
    try {
      await lib.warmRecentCovers(64);
      const v = lib.view();
      const pg = v.page(Listing.albums(), 0, 32);
      for (let i = 0; i < pg.rows.length; i++) {
        const ref: ArtRef | null = pg.rows[i].art;
        if (ref === null || ref === undefined) {
          continue;
        }
        await lib.cover(ref.track, 347);
        await new Promise<void>((r: () => void): void => {
          setTimeout((): void => r(), 16);
        });
        if (i < 16) {
          await lib.cover(ref.track, 619);
          await new Promise<void>((r: () => void): void => {
            setTimeout((): void => r(), 16);
          });
        }
      }
      hilog.info(DOMAIN, TAG, 'prewarm covers: albums=%{public}d', pg.rows.length);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'prewarm covers failed: %{public}s', (e as Error).message);
    }
  }

  private syncCol(m: AlbumColModel, now: number): void {
    const lib = this.lib;
    const s = this.pageScale;
    if (lib === null || s === null) {
      return;
    }
    const geo = this.colGeoOf(s);
    // `colTouch`'s `SideEffect` (AlbumColLayer.kt:72-77): a scale change rescales
    // the track, then the geometry is adopted.
    if (m.ppu > 0 && m.ppu !== s.ppu) {
      m.track.rescaleSpec(m.ppu, s.ppu, geo.spec());
    }
    m.ppu = s.ppu;
    m.geometry(geo);
    const v = lib.view();
    const gen = v.generation();
    // AlbumColLayer.kt:141-159 reads once per generation: the first read opens the
    // column on its letter, a later one migrates it.
    if (m.gen !== gen) {
      const before = m.map;
      if (before !== null) {
        m.migrate(v, now);
      } else {
        m.load(v);
        const map = m.map;
        if (map !== null) {
          m.track.countTo(map.count, 0);
          m.counted = map;
          m.open(now);
        }
      }
      this.dirty = true;
    }
    // AlbumColLayer.kt:114-118: the list's count follows the map. `t.first` is the
    // lazy list's first visible index, which the port's touch does not carry: the
    // host owns the track, so the track's own `first` is that index.
    const m2 = m.map;
    if (m2 !== null && m.counted !== m2) {
      m.track.countTo(m2.count, m.track.first);
      m.counted = m2;
    }
    // AlbumColLayer.kt:160-171: the window and the track names follow the band.
    const first = m.track.drawFirst;
    const last = m.track.rowAt(m.track.q + geo.view - 1);
    m.show(v, first - AHEAD_ROWS, last + AHEAD_ROWS);
    m.readTracks(v, first, last);
    this.syncColArt(m, geo, first, last);
    // AlbumColLayer.kt:192-198: the album that is on air.
    const tr = this.transport;
    if (tr !== null) {
      const st = tr.state();
      const t = st.track;
      const ids = t === null ? null : v.trackIds(t);
      m.playing = ids === null || ids.album === null ? -1 : ids.album;
    }
    // AlbumColLayer.kt:123-134: the frame loop — the presses advance and the
    // scrollbar's fade follows the list.
    const touch = this.colTouch;
    const moving = touch !== null && (touch.moving || touch.scroll.dragging);
    m.press.lookAll(now);
    m.tick(now, geo.thumb(m.track) !== null, moving);
    if (m.wakes !== this.colWakes) {
      this.colWakes = m.wakes;
      this.dirty = true;
    }
    if (m.animating(now) || moving) {
      this.dirty = true;
    }
    if (!this.colLogged) {
      this.colLogged = true;
      hilog.info(DOMAIN, TAG, 'col sync: letter=%{public}d gen=%{public}d mgen=%{public}d '
        + 'count=%{public}d loads=%{public}d q=%{public}d max=%{public}d view=%{public}d '
        + 'first=%{public}d art=%{public}d', m.letter, gen, m.gen, m.count, m.loads,
        m.track.q, m.track.max, geo.view, first, m.art.size);
    }
  }

  /**
   * The covers of the band (AlbumColLayer.kt:172-191), then the prune. `draw.keep`
   * has no host counterpart here: the draw half lives inside the painter.
   */
  private syncColArt(m: AlbumColModel, geo: AlbumColGeo, first: number, last: number): void {
    if (m.loads === 0) {
      return;
    }
    const lo = Math.max(0, first - AHEAD_ROWS);
    const hi = Math.min(m.count - 1, last + AHEAD_ROWS);
    for (let r = lo; r <= hi; r++) {
      const a = m.row(r);
      const ref: ArtRef | null = a === null ? null : a.art;
      if (ref !== null) {
        this.askColArt(m, ref, geo.side);
      }
    }
    m.keepArt(first - AHEAD_ROWS, last + AHEAD_ROWS, geo.side);
  }

  /** One cover read into `m.art`, unless it is already there or still in flight. */
  private askColArt(m: AlbumColModel, ref: ArtRef, side: number): void {
    const lib = this.lib;
    const key = ArtKey.cover(ref.toString(), side);
    if (lib === null || m.art.has(key) || this.artPending.has(key)) {
      return;
    }
    this.artPending.add(key);
    m.readArt(ref, side,
      (rf: ArtRef, sd: number): Promise<ArtImage | null> => lib.cover(rf.track, sd),
      (rf: ArtRef, sd: number): ArtImage | null => lib.peekCover(rf.track, sd))
      .then((refused: boolean): void => {
        this.artPending.delete(key);
        if (!refused) {
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'col art: side=%{public}d keys=%{public}d', side, m.art.size);
        }
      })
      .catch((e: Error): void => {
        this.artPending.delete(key);
        hilog.warn(DOMAIN, TAG, 'col art failed: %{public}s', JSON.stringify(e));
      });
  }

  /**
   * `atCol`: `rowTap`'s `onAt` (AlbumColLayer.kt:261-273) — the press arms once,
   * the row under the finger takes focus, and its ring and press arm.
   *
   * The original's `o.y - s.headerDrop` is the layer's own drop; this port draws
   * the page at its own coordinates, so the press arrives already page-local.
   */
  private atCol(m: AlbumColModel, x: number, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    if (this.colStarted) {
      return;
    }
    this.colStarted = true;
    const geo = this.colGeoOf(s);
    const n = m.count;
    this.colRow = -1;
    this.colRing = false;
    if (n <= 0 || y < geo.boxTop || y >= geo.bottom) {
      return;
    }
    const touch = this.colTouch;
    const over = touch === null ? 0 : touch.over;
    // `t.px` is the list's scroll offset in px, which the host owns here: it is
    // the track's own `q`.
    const at = m.track.q;
    const r = m.track.rowAt(y - geo.boxTop + over + at);
    if (r < 0 || r >= n) {
      return;
    }
    if (m.letterAt(r) < 0 && m.row(r) === null) {
      return;
    }
    m.focus.set(r, n, now, true);
    const onRing = m.letterAt(r) < 0
      && geo.ringAt(x, y - geo.boxTop + over + at - m.track.topOf(r));
    m.ringRow = onRing ? r : -1;
    m.press.down(r, now);
    m.poke();
    this.colRow = r;
    this.colRing = onRing;
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'col press: r=%{public}d ring=%{public}s letter=%{public}d q=%{public}d',
      r, String(onRing), m.letterAt(r), m.track.q);
  }

  /**
   * `tapCol`: `rowTap`'s `onTap` (AlbumColLayer.kt:235-250) — the row flashes and
   * the list aims at it; a letter row asks for the page's own jump grid, a ring
   * plays the album, any other row opens the album page.
   */
  private tapCol(m: AlbumColModel, now: number): void {
    const r = this.colRow;
    this.colRow = -1;
    this.colRing = false;
    if (r < 0) {
      return;
    }
    m.press.tap(now);
    m.aimTo(scrollInto(m.track.topOf(r), m.track.topOf(r + 1) - m.track.topOf(r), m.track));
    const l = m.letterAt(r);
    const row = m.row(r);
    if (l >= 0) {
      // `onJump(l)` (MusicPages.kt:339-342): the page's own grid opens on the
      // tapped letter and the overlay is asked for over the column.
      this.openJumpCol(m, l);
    } else if (row !== null && r === m.ringRow) {
      if (!this.colRingPlay(m, row)) {
        m.press.untap(now);
      }
    } else if (row !== null) {
      this.pushAlbum(row, -1, false);
    }
    m.poke();
    this.dirty = true;
  }

  /**
   * `colRingPlay`: `onAlbumRing` (MusicPages.kt:346-351) plays the album and opens
   * the player. The original starts at index -1 (the whole album); the port's
   * `playListingAt` takes the index, so it starts at 0.
   */
  private colRingPlay(m: AlbumColModel, row: Row): boolean {
    if (m.gen < 0) {
      return false;
    }
    return this.playListingAt(Listing.albumTracks(row.id), 0, row.title);
  }

  /**
   * `colAim`: AlbumColLayer.kt:199-215 — `LaunchedEffect(m, m.aims)` eases the
   * list from its offset to `m.aim` over `Tok.motion_scroll`, and is cut by a
   * drag, a fling or a new `cuts`.
   */
  private colAim(m: AlbumColModel, now: number): void {
    const l = this.colTouch;
    if (l === null || l.aim !== null || m.aims === 0) {
      this.colAimList = null;
      return;
    }
    if (m.aims !== this.colAimSeen) {
      this.colAimSeen = m.aims;
      const tr = m.track;
      this.colAimList = l;
      this.colAimFrom = tr.q;
      this.colAimTo = Math.min(Math.max(m.aim, 0), tr.max);
      this.colAimT0 = -1;
      this.colAimE = 0;
      this.colAimCuts = l.cuts;
      l.aim = this.colAimTo;
      hilog.info(DOMAIN, TAG, 'col aim: from=%{public}d to=%{public}d max=%{public}d',
        this.colAimFrom, this.colAimTo, tr.max);
    }
    const list = this.colAimList;
    if (list === null) {
      return;
    }
    const d = Tok.motion_scroll;
    if (this.colAimE >= d || list.scroll.dragging || list.moving
      || list.cuts !== this.colAimCuts || list.aim !== this.colAimTo) {
      if (list.aim === this.colAimTo) {
        list.aim = null;
      }
      this.colAimList = null;
      return;
    }
    if (this.colAimT0 < 0) {
      this.colAimT0 = now;
    }
    this.colAimE = now - this.colAimT0;
    const t = Math.min(Math.max(this.colAimE / d, 0), 1);
    const tr = m.track;
    tr.q = Math.min(Math.max(Math.round(lerp(this.colAimFrom, this.colAimTo,
      Curves.easeIn.at(t))), 0), tr.max);
    this.dirty = true;
    if (this.colAimE >= d) {
      this.colAimList = null;
      hilog.info(DOMAIN, TAG, 'col aim done: q=%{public}d', tr.q);
    }
  }

  /**
   * `pushCol` — MusicHost.kt:2073-2076: open the album column for a letter, pushed
   * from the hub the jump overlay was opened over.
   */
  private pushCol(letter: number, pick: boolean): void {
    const stack = this.stack;
    const models = this.models;
    if (stack === null || models === null) {
      return;
    }
    if (stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    const k = colPushKind(pick);
    this.navAt = Date.now();
    const entry = musicEntry(stack.entry(), MusicPage.albumCol(letter), k, stack.top, models);
    // 先把专辑列的模型、地图和行窗口同步好再开始转场：否则转场第一帧页面
    // 只有水印、整页是黑的，等转场结束才填行，观感就是“点字母后变黑屏”。
    const cm = models.enter(entry.entry, entry.page);
    if (cm instanceof AlbumColModel) {
      this.colLogged = false;
      this.syncCol(cm, Date.now());
    }
    stack.push(entry, k);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'push col letter=%{public}d entry=%{public}d kind=%{public}d',
      letter, entry.entry, k);
  }

  /**
   * `atArtist`: `ringTap`'s `onAt` (ArtistLayer.kt:257-264) and `rowTap`'s `onAt`
   * (ArtistLayer.kt:315-331) — a press in the ring band asks which ring it hit
   * (and arms it), a press in the list band gives the row focus, its play ring
   * and its glow.
   *
   * The original's `o.y - s.headerDrop` is the layer's own drop; this port draws
   * the page at its own coordinates, so the press arrives already page-local.
   */
  private atArtist(m: ArtistModel, x: number, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const geo = new ArtistGeo(s);
    // `ringTap`'s box (ArtistLayer.kt:337-344): the band the three rings sit in.
    const half: number = px((Tok.detailBlockRing + Tok.detailRingGap) / RING_HALF, s.stdPpu);
    const cy: number = geo.ringCy;
    if (x >= 0 && x < s.widthPx && y >= cy - half && y < cy + half) {
      const i: number = geo.ringAt(x, y);
      if (i >= 0) {
        m.ringDown(i, now);
      }
      m.poke();
      this.pressedArtistRing = i;
      this.dirty = true;
      return;
    }
    const p: number = m.pivot;
    const pn: ArtistPane = m.panes[p];
    const n: number = pn.count;
    if (n <= 0 || y < geo.boxTop || y >= geo.bottom) {
      return;
    }
    const r = pn.track.rowAt(y - geo.boxTop + pn.track.q);
    if (r < 0 || r >= n || pn.row(r) === null) {
      return;
    }
    m.listDown();
    const was: number = pn.focus.row;
    pn.focus.set(r, n, now, true);
    pn.focus.setUnpress(was);
    // ArtistLayer.kt:325: the album row's own play ring takes the press when the
    // finger landed inside it; the row-local y is the one the painter draws with.
    pn.ringRow = (p === ARTIST_ALBUMS && geo.rowRingAt(x, y - geo.rowTop(pn.track, r))) ? r : -1;
    pn.press.down(r, now);
    if (pn.ringRow !== r) {
      pn.glow.arm(r, now);
    }
    m.poke();
    this.pressedArtistRow = r;
    this.dirty = true;
  }

  /**
   * `tapArtist`: `ringTap`'s `onTap` (ArtistLayer.kt:240-246) and `rowTap`'s
   * `onTap` (ArtistLayer.kt:287-303) — a ring flashes and acts, a row flashes,
   * aims and then opens an album or plays a song; a refused tap takes the light
   * back.
   */
  private tapArtist(m: ArtistModel, now: number): void {
    const ring: number = this.pressedArtistRing;
    this.pressedArtistRing = -1;
    if (ring >= 0) {
      m.rings.tap(now);
      if (!this.artistRing(m, ring)) {
        m.rings.untap(now);
      }
    }
    const r: number = this.pressedArtistRow;
    this.pressedArtistRow = -1;
    if (r >= 0) {
      const p: number = m.pivot;
      const pn: ArtistPane = m.panes[p];
      const tr = pn.track;
      pn.press.tap(now);
      pn.aimTo(scrollInto(tr.topOf(r), tr.topOf(r + 1) - tr.topOf(r), tr));
      const row = pn.row(r);
      if (p === ARTIST_ALBUMS) {
        if (row !== null && r === pn.ringRow) {
          if (!this.artistAlbumRing(m, row)) {
            pn.press.untap(now);
          }
        } else if (row !== null) {
          this.pushAlbum(row, -1, false);
        }
      } else if (!this.artistPlay(m, r)) {
        pn.press.untap(now);
      }
    }
    m.poke();
    this.dirty = true;
  }

  /**
   * `artistRing`: `onRing` (MusicPages.kt:374) → `artistRing` (MusicHost.kt:2054-2060)
   * — the add ring enqueues the artist's tracks at once (`acts.artistAdd(am)` →
   * `ringAdd("artist add", am.ringTarget(i))`, MusicHost.kt:2108-2126: `runSheet(ADD, t, s)`
   * plus the typed toast, and the ring answers true as long as the page still has
   * a target and a library to read); play and shuffle open the player over
   * `artistPlay` (ArtistModel.kt:60): `p.play(Listing.ArtistTracks(am.id), am.gen,
   * -1, 0L, ring == RING_SHUFFLE)`.
   */
  private artistRing(m: ArtistModel, i: number): boolean {
    if (m.gen < 0) {
      return false;
    }
    if (i === RING_ADD) {
      const t = m.ringTarget(i);
      if (t === null || this.transport === null || this.lib === null) {
        return false;
      }
      this.sheetQueue(t, false);
      return true;
    }
    return this.playListingAt(Listing.artistTracks(m.id), -1,
      m.name === null ? '' : m.name, true, i === RING_SHUFFLE);
  }

  /** `onAlbumRing` (MusicPages.kt:385-390): an album row's play ring plays that album. */
  private artistAlbumRing(m: ArtistModel, row: Row): boolean {
    if (m.gen < 0) {
      return false;
    }
    return this.playListingAt(Listing.albumTracks(row.id), 0, row.title);
  }

  /** `onPlay` (MusicPages.kt:376-381): a song row plays the artist's tracks from `r`. */
  private artistPlay(m: ArtistModel, r: number): boolean {
    if (m.gen < 0) {
      return false;
    }
    return this.playListingAt(Listing.artistTracks(m.id), r, m.name === null ? '' : m.name);
  }

  /**
   * `clearArtistPivot`: `PageChrome`'s `onCancel` (Chrome.kt:296) — a pivot press
   * that never became a tap goes out, whether the gesture was cancelled or a
   * drag took it.
   */
  private clearArtistPivot(): void {
    if (this.pressedArtistPivot < 0) {
      return;
    }
    this.pressedArtistPivot = -1;
    const chrome = this.artistChrome;
    if (chrome !== null) {
      chrome.clear();
    }
    this.dirty = true;
  }

  /**
   * `clearSettingsPivot`: `PageChrome`'s `onCancel` (Chrome.kt:296) — a pivot
   * press that never became a tap goes out, whether the gesture was cancelled or
   * a drag took it.
   */
  private clearSettingsPivot(): void {
    if (this.pressedSettingsPivot < 0) {
      return;
    }
    this.pressedSettingsPivot = -1;
    const chrome = this.settingsChrome;
    if (chrome !== null) {
      chrome.clear();
    }
    this.dirty = true;
  }

  /**
   * `clearHeaderPress`: `PageChrome`'s `onCancel` (Chrome.kt:296) — a title press
   * that never became a tap goes out, whether the gesture was cancelled or a
   * drag took it.
   */
  private clearHeaderPress(): void {
    if (!this.pressedHeader) {
      return;
    }
    this.pressedHeader = false;
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const head = top === null ? null : this.chromeOfTop(top);
    if (head !== null) {
      head.clear();
    }
    this.dirty = true;
  }

  /**
   * `cancelArtistPress`: `ringTap`'s `onCancel` (ArtistLayer.kt:232-235) and
   * `rowTap`'s `onCancel` (ArtistLayer.kt:276-281) — the press was cancelled, so
   * the ring's or the row's press cancels and the page asks for a frame.
   */
  private cancelArtistPress(now: number): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const ar = top === null ? null : this.artistModelOf(top);
    if (ar === null) {
      return;
    }
    if (this.pressedArtistRing >= 0) {
      ar.rings.cancel(now);
      ar.poke();
      this.pressedArtistRing = -1;
      this.dirty = true;
      return;
    }
    if (this.pressedArtistRow < 0) {
      return;
    }
    ar.pane.press.cancel(now);
    ar.poke();
    this.pressedArtistRow = -1;
    this.dirty = true;
  }

  /**
   * `cutArtistPress`: `ringTap`'s `onCut` (ArtistLayer.kt:236-239) and `rowTap`'s
   * `onCut` (ArtistLayer.kt:282-286) — a drag took the press, so the rings' press
   * or the row's ring and glow go.
   */
  private cutArtistPress(): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const ar = top === null ? null : this.artistModelOf(top);
    if (ar === null) {
      return;
    }
    if (this.pressedArtistRing >= 0) {
      ar.rings.drop();
    } else {
      const pn = ar.pane;
      pn.press.drop();
      pn.glow.off();
    }
    ar.poke();
    this.pressedArtistRing = -1;
    this.pressedArtistRow = -1;
    this.dirty = true;
  }

  /**
   * `artistAim(now)`: `AimRunner` (ListPaneLayer.kt:84-108) as ArtistLayer.kt:124
   * runs it — a new `pn.aims` eases the showing pane's list from its offset to
   * `pn.aim` over `Tok.motion_scroll`, and is cut by a drag, a fling, a press, a
   * new `cuts` or another aim taking the list.
   */
  private artistAim(m: ArtistModel, now: number): void {
    const l: ListTouch | null = m.pivot < this.artistLists.length
      ? this.artistLists[m.pivot] : null;
    const pn: ArtistPane = m.panes[m.pivot];
    if (m.pivot !== this.artistAimPane) {
      this.artistAimPane = m.pivot;
      this.artistAimSeen = 0;
      this.artistAimList = null;
    }
    if (l === null || pn.aims <= pn.aimed) {
      this.artistAimList = null;
      return;
    }
    if (pn.aims !== this.artistAimSeen || this.artistAimList !== l) {
      this.artistAimSeen = pn.aims;
      const tr = pn.track;
      this.artistAimList = l;
      this.artistAimFrom = tr.q;
      this.artistAimTo = Math.min(Math.max(pn.aim, 0), tr.max);
      this.artistAimT0 = -1;
      this.artistAimE = 0;
      this.artistAimCuts = l.cuts;
      l.aim = this.artistAimTo;
      hilog.info(DOMAIN, TAG, 'artist aim: from=%{public}d to=%{public}d max=%{public}d',
        this.artistAimFrom, this.artistAimTo, tr.max);
    }
    const d = Tok.motion_scroll;
    if (this.artistAimE >= d || l.scroll.dragging || l.moving || l.pressed
      || l.cuts !== this.artistAimCuts || l.aim !== this.artistAimTo) {
      if (l.aim === this.artistAimTo) {
        l.aim = null;
      }
      this.artistAimList = null;
      pn.aimed = Math.max(pn.aimed, this.artistAimSeen);
      return;
    }
    if (this.artistAimT0 < 0) {
      this.artistAimT0 = now;
    }
    this.artistAimE = now - this.artistAimT0;
    const t = Math.min(Math.max(this.artistAimE / d, 0), 1);
    const tr = pn.track;
    tr.q = Math.min(Math.max(Math.round(lerp(this.artistAimFrom, this.artistAimTo,
      Curves.easeIn.at(t))), 0), tr.max);
    this.dirty = true;
    if (this.artistAimE >= d) {
      if (l.aim === this.artistAimTo) {
        l.aim = null;
      }
      this.artistAimList = null;
      pn.aimed = Math.max(pn.aimed, this.artistAimSeen);
      hilog.info(DOMAIN, TAG, 'artist aim done: q=%{public}d', tr.q);
    }
  }

  /** `atListView`: the press landed inside the list page's row band. */
  private atListView(m: ListViewModel, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const geo = listViewGeo(s);
    const n = m.total;
    if (n <= 0 || y < geo.top || y >= geo.bottom) {
      return;
    }
    const r = Math.floor((y - geo.top + m.track.q) / geo.pitch);
    if (r < 0 || r >= n || m.row(r) === null) {
      return;
    }
    // ListPaneLayer.kt:199-204: `p.down(r, n, at)` then a frame.
    m.pane.down(r, n, now);
    this.pressedListRow = r;
    this.dirty = true;
  }

  /** `atQueue`: the press landed inside the queue page's row band. */
  private atQueue(m: QueueModel, y: number, now: number): void {
    const s = this.pageScale;
    if (s === null) {
      return;
    }
    const geo = queueGeo(s);
    const n = m.size;
    if (n <= 0 || y < geo.top || y >= geo.bottom) {
      return;
    }
    const r = Math.floor((y - geo.top + m.track.q) / geo.pitch);
    if (r < 0 || r >= n || m.row(r) === null) {
      return;
    }
    m.pane.down(r, n, now);
    this.pressedQueueRow = r;
    this.dirty = true;
  }

  /**
   * `tapListView`: `listRowTap`'s `onTap` — the ring flashes, the list aims at
   * the row, and the tap plays it; a refused tap takes the light back.
   */
  private tapListView(m: ListViewModel, now: number): void {
    const r = this.pressedListRow;
    this.pressedListRow = -1;
    if (r >= 0) {
      m.pane.press.tap(now);
      m.pane.into(r);
      if (!this.playListRow(m, r)) {
        m.pane.press.untap(now);
      }
      m.poke();
    }
    this.dirty = true;
  }

  /**
   * `tapQueue`: `QueueLayer`'s `onTap` — `playOpen(NpForm.Page, keep = true)`
   * pushes now playing, and the block plays the queue slot the tap named
   * (`m.tap(r, src)` = `src.player.playAt(r, revision)`). A stale read refuses,
   * and then the light goes back (`onTap` answers false to `ListPaneLayer`).
   */
  private tapQueue(m: QueueModel, now: number): void {
    const r = this.pressedQueueRow;
    this.pressedQueueRow = -1;
    if (r >= 0) {
      m.pane.press.tap(now);
      m.pane.into(r);
      const rev = m.revision;
      const row = m.row(r);
      const play = (): boolean => {
        const tr = this.transport;
        if (tr === null) {
          return false;
        }
        if (!m.tap(r, tr.player)) {
          hilog.info(DOMAIN, TAG, 'queue play stale: slot=%{public}d rev=%{public}d',
            r, rev);
          return false;
        }
        hilog.info(DOMAIN, TAG, 'queue play: slot=%{public}d rev=%{public}d title=%{public}s',
          r, rev, row === null ? '' : row.title);
        return true;
      };
      if (!this.playOpen(NpForm.Page, (): void => {
      }, play)) {
        m.pane.press.untap(now);
      }
      m.poke();
    }
    this.dirty = true;
  }

  /**
   * `tapPlaylists`: a tap on the playlists page — now playing opens the player,
   * an empty collection opens its list page, a filled one starts playing.
   */
  private tapPlaylists(m: PlaylistsModel, now: number): void {
    const r = this.pressedPlayRow;
    this.pressedPlayRow = -1;
    if (r >= 0) {
      m.pane.press.tap(now);
      m.pane.into(r);
      const act = m.act(r, SheetFrom.Playlists);
      if (act.kind === HubActKind.NowPlaying) {
        this.openNp();
      } else if (act.kind === HubActKind.OpenList && act.target !== null) {
        this.pushList(act.target, r);
      } else if (act.kind === HubActKind.Play && act.listing !== null) {
        const row = m.rowModel(r);
        this.playListingAt(act.listing, act.index < 0 ? 0 : act.index,
          row === null ? '' : row.primary);
      } else {
        m.pane.press.untap(now);
      }
      m.poke();
    }
    this.dirty = true;
  }

  /**
   * `playListingAt`: `HubAct.Play(listing, i)` — the page opens first and the
   * rows go to the transport inside the play block (`acts.playOpen(NpForm.Page)
   * { s.player.play(listing, gen, i, 0L); true }`, MusicPages.kt:299-302, and
   * the same shape at :309 / :347 / :377 / :386 / :418 / :455).
   *
   * The transport takes the rows it is handed, so the queue is read from the
   * start of the listing up to `MAX_QUEUE`; a row past that cap would need a
   * second read (the same limit `routeHubRow` has).
   *
   * `i` below zero is the original's "the queue's own start": `p.play(listing,
   * gen, -1, 0L, shuffle)` (MusicPages.kt:310, ArtistModel.kt:60) lets the queue
   * pick the slot, which is the first row unless `shuffle` is on.
   *
   * `push` is false for the quickplay panel's own path, where the page is pushed
   * once by `playOpen` — with the panel's form — before the play block.
   */
  private playListingAt(listing: Listing, i: number, title: string, push: boolean = true,
    shuffle: boolean = false): boolean {
    const tr = this.transport;
    const lib = this.lib;
    if (tr === null || lib === null) {
      return false;
    }
    const page = lib.view().page(listing, 0, MAX_QUEUE);
    if (page.rows.length === 0 || i >= page.rows.length) {
      return false;
    }
    const play = (): boolean => {
      tr.playRows(page.rows, i, shuffle);
      hilog.info(DOMAIN, TAG, 'list play %{public}s: %{public}d tracks from %{public}d '
        + 'shuffle=%{public}s', title, page.rows.length, i, String(shuffle));
      return true;
    };
    if (!push) {
      return play();
    }
    return this.playOpen(NpForm.Page, (): void => {}, play);
  }

  /**
   * `playQpTile`: `QpSource.play(item)` (QuickplaySource.kt:96-110) for the tile
   * a tap landed on.
   *
   * A song plays alone (`player.play(listOf(item.id), 0, 0)`), an album or an
   * artist plays its tracks from the top, and any other kind has nothing to
   * play. The transport takes rows, so a song's one row is read with
   * `indexOf` + `page(…, 1)`; the original's `page(listing, 0, 0).total == 0`
   * refusal is `playListingAt`'s empty page.
   *
   * This is the play half of `onPlay` only: it does not push a page. The original
   * runs it inside `host.playOpen(npOpenForm(true, true), …)`, which pushes the
   * page itself; `playOpen` does the same here, with the panel's form.
   * `QpSource.request` / `commit` / `veto` — the ask chain that holds the tracks
   * while the tile is pressed — is `requestQpTile` / `tapQpTile`, and `qpResumes`
   * sits one level up, in `tapQpTile`.
   */
  private playQpTile(i: number): boolean {
    const l = this.qpLayout;
    const tr = this.transport;
    const lib = this.lib;
    if (l === null || tr === null || lib === null || i < 0 || i >= l.tiles.tiles.length) {
      return false;
    }
    const t = l.tiles.tiles[i];
    let played: boolean = false;
    if (t.kind === QpKind.Song) {
      const at: number | null = lib.view().indexOf(Listing.songs(), Kind.Song, t.id);
      const rows: Row[] = at === null ? [] : lib.view().page(Listing.songs(), at, 1).rows;
      if (rows.length > 0) {
        tr.playRows(rows, 0);
        played = true;
      }
    } else if (t.kind === QpKind.Album) {
      played = this.playListingAt(Listing.albumTracks(t.id), 0, t.title, false);
    } else if (t.kind === QpKind.Artist) {
      played = this.playListingAt(Listing.artistTracks(t.id), 0, t.title, false);
    }
    hilog.info(DOMAIN, TAG, 'qp tap: i=%{public}d section=%{public}d kind=%{public}d '
      + 'id=%{public}d played=%{public}s', i, t.section, t.kind, t.id, String(played));
    return played;
  }

  /** `gate` (HomeHost.kt:527-531): is the quickplay store available? */
  private qpGate(): boolean {
    const qp = this.quickplayOf();
    // `Look.quickplay` is the setting's own switch: the panel is not offered
    // when the user turned it off.
    return this.quickplayOn && qp !== null && qp.available().get();
  }

  /** `held()` (Quickplay.kt:632): the list is coasting, or a finger owns it. */
  private qpHeld(): boolean {
    const touch = this.qpTouch;
    return touch !== null && (touch.moving || touch.scroll.dragging);
  }

  /** `qpPos(touch, st, l)` (Quickplay.kt:634): the list's own offset, in u. */
  private qpPosOf(l: QpLayout): number {
    const touch = this.qpTouch;
    return this.qpScroll.pos(this.qpTrack.offset, 0, this.qpHeld(), l);
  }

  /** `qpOff(touch, st, l)` (Quickplay.kt:636): the offset the panel draws at, in u. */
  private qpOffOf(l: QpLayout): number {
    const touch = this.qpTouch;
    return this.qpScroll.pos(this.qpTrack.offset, touch === null ? 0 : touch.over,
      this.qpHeld(), l);
  }

  /**
   * `qpLandAim(qp, touch, l)` (QpPanStart.kt:9-14): a press lands the pending
   * aim at once — the list moves there and the new offset becomes the rested one.
   */
  private qpLandAimNow(l: QpLayout): void {
    const to: number | null = this.qpScroll.landAim();
    if (to === null) {
      return;
    }
    const delta: number = Math.fround(Math.fround(to - this.qpPosOf(l)) * l.s.stdPpu);
    this.qpTrack.by(delta);
    this.qpScroll.rest(to, this.qpTrack.offset);
    this.dirty = true;
  }

  /**
   * `QuickplayFront`'s aim loop (Quickplay.kt:724-741): `LaunchedEffect(st, st.aims)`
   * eases the list from where it is to `st.aim` over `Tok.motion_scroll`, one
   * `dispatchRawDelta` per frame, and rests at the end.
   */
  private qpAim(now: number): void {
    const st: QuickplayScroll = this.qpScroll;
    const l: QpLayout | null = this.qpLayout;
    if (l === null || this.qpTouch === null) {
      this.qpAimLive = false;
      return;
    }
    if (st.aims !== this.qpAimSeen) {
      this.qpAimSeen = st.aims;
      this.qpAimFrom = this.qpPosOf(l);
      this.qpAimTo = st.aim;
      this.qpAimT0 = -1;
      this.qpAimE = 0;
      this.qpAimLive = st.aiming;
      hilog.info(DOMAIN, TAG, 'qp aim: from=%{public}s to=%{public}s', this.qpAimFrom.toFixed(2),
        this.qpAimTo.toFixed(2));
    }
    if (!this.qpAimLive) {
      return;
    }
    const d: number = Tok.motion_scroll;
    // `while (e < d && st.aiming)`: the test reads the previous frame's `e`, so
    // the frame that pushes `e` past the end still dispatches — the last offset
    // written is exactly `to`.
    if (this.qpAimE >= d || !st.aiming) {
      if (st.aiming) {
        st.rest(this.qpAimTo, this.qpTrack.offset);
      }
      st.stopAim();
      this.qpAimLive = false;
      return;
    }
    if (this.qpAimT0 < 0) {
      this.qpAimT0 = now;
    }
    this.qpAimE = Math.fround(now - this.qpAimT0);
    const want: number = this.qpAimFrom + Math.round((this.qpAimTo - this.qpAimFrom)
      * Curves.easeIn.at(Math.min(Math.max(this.qpAimE / d, 0), 1)));
    this.qpTrack.by(Math.fround(Math.fround(want - this.qpPosOf(l)) * l.s.stdPpu));
    this.dirty = true;
  }

  /**
   * `panLayers(front)` (HomeHost.kt:527-531): the gate, plus `qpPanStart`
   * (QpPanStart.kt:23-39) — the toast goes away, and the half that works on the
   * panel's own list: the overscroll return stops, a pending aim lands, and
   * opening in front asks for the offset that shows the focused tile. The home
   * list's own half (`homeTouch.halt`, `homeLandAim`) has no list to work on
   * here, and `pan.snap` is what `qpRingCut` cuts.
   */
  private qpPanLayers(front: boolean): boolean {
    if (front && !this.qpGate()) {
      return false;
    }
    this.toast.hide();
    const l: QpLayout | null = this.qpLayout;
    const touch = this.qpTouch;
    if (l !== null && touch !== null) {
      touch.land();
      this.qpLandAimNow(l);
      let off: number = this.qpPosOf(l);
      if (front) {
        const vis: number = l.visible(this.qpPress.focus, this.qpPosOf(l), l.headerAsc());
        this.qpScroll.ask(vis, l.pxOf(vis));
        this.qpTrack.scrollTo(l.pxOf(vis));
        off = vis;
        hilog.info(DOMAIN, TAG, 'qp ask: focus=%{public}d vis=%{public}s px=%{public}d '
          + 'limit=%{public}s', this.qpPress.focus, vis.toFixed(2), l.pxOf(vis),
          l.limit.toFixed(2));
      }
      // `qp.pan.snap(l, off, qp.waiting)` (QpPanStart.kt:38): the tiles the cut
      // fills, at the offset the pan starts from.
      this.qpPan.snap(l, off, this.qpWaiting());
      this.qpCutAt = -1000;
    }
    return true;
  }

  /** `HomeState.show(front)` (HomeHost.kt:443-448): the panel runs to the front or back. */
  private qpShow(front: boolean): void {
    const now = Date.now();
    if (!this.qpPanLayers(front)) {
      return;
    }
    this.qpPress.press.drop();
    this.qpPan.show(front, now);
    this.dirty = true;
    hilog.info(DOMAIN, TAG, 'qp show: front=%{public}s t=%{public}s', String(front),
      this.qpPan.at(now).toFixed(3));
  }

  /**
   * `inPeek(o)` (HomeHost.kt:525): is the press inside `peekBox`?
   *
   * `peekBox` is `menuPeek(scale, qpLayout.panelPx)` (HomeHost.kt:604) — where
   * the menu lands once the panel is in front, not the peeked panel's own strip.
   */
  private inPeek(x: number, y: number): boolean {
    const s = this.homeScale;
    const l = this.qpLayout;
    if (s === null || l === null) {
      return false;
    }
    const b: Edges = menuPeek(s, l.panelPx);
    return x >= b.x0 && x < b.x1 && y >= b.y0 && y < b.y1;
  }

  /**
   * `HomeState.downAfter(at)` (HomeHost.kt:499-507): a press lands a run that is
   * still moving, a pending aim lands at once, and the press remembers whether
   * it started inside the peek box — the `acts` gate of the left swipe that
   * closes the panel.
   */
  private qpDownAfter(x: number, y: number): void {
    const pan = this.qpPan;
    const now = Date.now();
    if (pan.moving(now) && !pan.dragged) {
      pan.land(now);
      this.dirty = true;
    }
    const l: QpLayout | null = this.qpLayout;
    if (l !== null) {
      this.qpLandAimNow(l);
    }
    this.peekDown = pan.front && this.inPeek(x, y);
  }

  /**
   * `homePan` (HomeHost.kt:452-475): the panel's own drag.
   *
   * A finger that moves right carries the peeked panel out; one that starts
   * inside the peek box while the panel is in front and moves left carries it
   * back. The lift decides which end it runs to.
   */
  private homePan(): Pan {
    const shell = this;
    return new HomePan(
      (x: number, origin: number, downX: number, downY: number): boolean => {
        const stack = shell.stack;
        const p = shell.qpPan;
        if (stack === null || stack.top !== null || stack.phase !== Phase.Rest
          || p.moving(Date.now())) {
          return false;
        }
        const front = p.front;
        if (front && !shell.inPeek(downX, downY)) {
          return false;
        }
        if (front ? x >= origin : x <= origin) {
          return false;
        }
        if (!shell.qpPanLayers(!front)) {
          return false;
        }
        p.begin(x);
        shell.dirty = true;
        return true;
      },
      (x: number): void => {
        const s = shell.homeScale;
        if (s !== null) {
          shell.qpPan.drag(x, s.stdPpu);
        }
        shell.dirty = true;
      },
      (s: number): void => {
        const p = shell.qpPan;
        p.end(s !== Swipe.None && (s === Swipe.Right) !== p.front, Date.now());
        shell.dirty = true;
      },
    );
  }

  /**
   * `tapQpTile`: `onPlay(l.tiles[i])` (HomeHost.kt:832-863).
   *
   * The ask the press made is what plays: its request is committed, and a tile
   * with no ask — or an ask whose request is gone — falls back to
   * `QpSource.play`. A tile that resumes only opens now playing and resumes the
   * player, and the ask that was not its own goes with `veto`.
   */
  private tapQpTile(i: number): void {
    const l = this.qpLayout;
    if (l === null || i < 0 || i >= l.tiles.tiles.length) {
      return;
    }
    const t: QpTile = l.tiles.tiles[i];
    // `state.asked?.takeIf { it.tile === t }`: the ask has to be this tile's own.
    const k: QpAsk | null = this.qpAsked !== null && this.qpAsked.tile === t ? this.qpAsked : null;
    if (k === null) {
      this.vetoQp();
    }
    this.qpAsked = null;
    const q: ShellTransport | null = this.transport;
    const now: number = Date.now();
    if (!qpResumes(t, q === null ? null : q.state().track, this.npModel.variant)) {
      // `untap` (HomeHost.kt:838-842): the activation is taken back — the press
      // stops flashing — and the cover the ask warmed goes with it.
      const untap = (): void => {
        this.qpPress.press.untap(now);
        this.npWarm = null;
        this.dirty = true;
      };
      const asked: boolean = q !== null && this.playOpen(npOpenForm(true, true), untap, (): boolean => {
        const r: PlayRequest | null = k === null ? null : k.request;
        if (k === null || r === null) {
          return this.playQpTile(i);
        }
        if (k.source.commitRequest(r.id)) {
          hilog.info(DOMAIN, TAG, 'qp commit: i=%{public}d req=%{public}d track=%{public}d',
            i, r.id, r.track);
          return true;
        }
        hilog.info(DOMAIN, TAG, 'quickplay: nothing to play');
        untap();
        return false;
      });
      if (!asked) {
        untap();
        if (k !== null) {
          this.vetoQpOf(k);
        }
      }
      return;
    }
    // HomeHost.kt:859-862: `if (k != null) veto(k); host.openNp(npOpenForm(true, true)) { source?.resume() }`
    // — the page opens first, then the player resumes if it was paused. The
    // transport's `play()` is `ApiQuickplay.resume` (QuickplaySource.kt:89-92):
    // resume, never replay.
    if (k !== null) {
      this.vetoQpOf(k);
    }
    this.openNp(true);
    if (q !== null) {
      q.play();
    }
    hilog.info(DOMAIN, TAG, 'qp resume: i=%{public}d section=%{public}d kind=%{public}d '
      + 'id=%{public}d', i, t.section, t.kind, t.id);
  }

  /**
   * `ask(t)` (HomeHost.kt:798-809): the press asks the source to hold the tile's
   * tracks, so the commit on release has something to commit, and warms the
   * cover the now-playing page will ask for.
   *
   * A tile that resumes is not asked for at all — it has nothing to play. The
   * original's `scope.async { prev?.join(); acted { q.request(t.item) } }` has no
   * port: the machine answers synchronously, so the previous ask is already
   * vetoed by `vetoQp`.
   */
  private askQpTile(t: QpTile): void {
    this.vetoQp();
    const q: ShellTransport | null = this.transport;
    if (q === null) {
      return;
    }
    if (qpResumes(t, q.state().track, this.npModel.variant)) {
      return;
    }
    const k: QpAsk = new QpAsk(t, q, this.requestQpTile(q, t));
    this.qpAsked = k;
    hilog.info(DOMAIN, TAG, 'qp ask: section=%{public}d kind=%{public}d id=%{public}d '
      + 'req=%{public}s', t.section, t.kind, t.id,
      k.request === null ? 'none' : `${k.request.id}/${k.request.track}`);
    this.warmQpTile(k);
  }

  /**
   * `warm(k)` (HomeHost.kt:786-797): while the tile is still pressed, decode the
   * cover the now-playing page will ask for and hold it in `npWarm`.
   *
   * The gates are the original's, in order: no request or no library → nothing;
   * the ask has to still be this one, the art slot has to have a side, and the
   * tile has to still be framed (the press is what the warm is for); no art ref →
   * nothing; the page already showing this track's cover → nothing to warm.
   * The decode is `lib.cover(track, side)` — this port's `largeArt` — and it
   * lands only if the ask is still `k` when it comes back.
   *
   * `pic` is `picOf` over the decoded image, computed here on the main thread
   * where the original computes it on `Dispatchers.IO`; `ref` is the same ref
   * the page would have asked for.
   */
  private warmQpTile(k: QpAsk): void {
    const r: PlayRequest | null = k.request;
    const lib = this.lib;
    if (r === null || lib === null) {
      return;
    }
    const g: NpLayout | null = this.npGeo;
    const side: number = g === null ? 0 : g.artSide;
    const l: QpLayout | null = this.qpLayout;
    if (this.qpAsked !== k || side <= 0 || l === null
      || !this.qpPress.press.framed(l.tiles.tiles.indexOf(k.tile), Date.now())) {
      return;
    }
    const ref: ArtRef | null = lib.view().artRef(r.track);
    if (ref === null) {
      return;
    }
    if (this.npShown.track === r.track && this.npArtTrack === r.track && this.npArtImg !== null) {
      return;
    }
    // `NpWarm.ref` is kit/np's own `ArtRef` — a second class over the same
    // fields — so the api ref is mapped by variant, exactly as its three
    // constructors build it.
    const nref: NpArtRef = ref.kind === ArtRef.EMBEDDED
      ? artEmbedded(ref.track, ref.a, ref.len)
      : (ref.kind === ArtRef.COVER ? artCover(ref.track, ref.b) : artTrack(ref.track, ref.a));
    const want: number = r.track;
    lib.cover(want, side).then((img: ArtImage | null): void => {
      if (img === null || this.qpAsked !== k) {
        return;
      }
      this.npWarm = new NpWarm(want, nref, side, img, null);
      this.dirty = true;
      hilog.info(DOMAIN, TAG, 'qp warm: track=%{public}d side=%{public}d got=w%{public}d',
        want, side, img.width);
    }).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'qp warm failed: %{public}s', JSON.stringify(e));
    });
  }

  /**
   * `ApiQuickplay.request(item)` (QuickplaySource.kt:112-122): the rows a tile
   * stands for, handed to the machine to hold.
   *
   * A song is one row (`TrackSet.Ids(listOf(item.id))`, index 0); an album or an
   * artist is its listing from the top (`TrackSet.Listed(listing, g)`, index -1)
   * and an empty listing has nothing to request; every other kind has none. The
   * original's `acted(log, "quickplay request", ENQUEUE) { … }` catches what the
   * library throws, which here is the machine's own `present()` — a refusal
   * answers null, exactly as an empty listing does.
   */
  private requestQpTile(q: ShellTransport, t: QpTile): PlayRequest | null {
    const lib = this.lib;
    if (lib === null) {
      return null;
    }
    try {
      if (t.kind === QpKind.Song) {
        const at: number | null = lib.view().indexOf(Listing.songs(), Kind.Song, t.id);
        const rows: Row[] = at === null ? [] : lib.view().page(Listing.songs(), at, 1).rows;
        return q.requestRows(rows, 0);
      }
      const listing: Listing | null = t.kind === QpKind.Album ? Listing.albumTracks(t.id)
        : (t.kind === QpKind.Artist ? Listing.artistTracks(t.id) : null);
      if (listing === null) {
        return null;
      }
      // `page(listing, 0, 0).total == 0` is the rows of the first page; the read
      // is capped at `MAX_QUEUE`, as `playListingAt` is.
      const rows: Row[] = lib.view().page(listing, 0, MAX_QUEUE).rows;
      if (rows.length === 0) {
        return null;
      }
      return q.requestRows(rows, -1);
    } catch (e) {
      hilog.info(DOMAIN, TAG, 'qp request refused: %{public}s', (e as Error).message);
      return null;
    }
  }

  /** `veto()` (HomeHost.kt:780-785): the ask the press is holding goes. */
  private vetoQp(): void {
    this.vetoQpOf(this.qpAsked);
  }

  /**
   * `veto(k)` (HomeHost.kt:780-785): `k` stops being the ask, the request it
   * holds is vetoed at the source, and the cover it warmed (`models.np.warm = null`)
   * goes with it.
   */
  private vetoQpOf(k: QpAsk | null): void {
    if (k === null) {
      return;
    }
    if (this.qpAsked === k) {
      this.qpAsked = null;
    }
    if (this.npWarm !== null) {
      this.npWarm = null;
      hilog.info(DOMAIN, TAG, 'qp warm dropped');
    }
    const r: PlayRequest | null = k.request;
    if (r !== null) {
      k.source.vetoRequest(r.id);
      hilog.info(DOMAIN, TAG, 'qp veto: req=%{public}d track=%{public}d', r.id, r.track);
    }
  }

  /**
   * `host.playOpen(form, refused, play)` (MusicHost.kt:1574-1609) over this
   * shell. Its callers are the home ring (`npOpenForm(true, false)`,
   * HomeHost.kt:730), the quickplay panel's tiles (`npOpenForm(true, true)`,
   * HomeHost.kt:843) and the pages' play paths (`NpForm.Page`, MusicPages.kt:235
   * / :299 / :309 / :347 / :377 / :386 / :418 / :455 / :486, MusicHost.kt:2056).
   *
   * The original answers false only when there is no source or the library has
   * no generation yet; it pushes the page first and runs the play block after
   * it, in a coroutine, and the block's answer then releases the open
   * (`h?.done()`) or refuses it (`h?.fail()`). This port's `openNp` cannot be
   * used here — it refuses a page over a machine with nothing loaded — so the
   * page goes through the stack's own `pushOpen`, which is the handle the
   * original holds, and the block runs at once on this thread. The handle is
   * still `Pending` when the block answers, so `done` / `fail` latch onto the arm
   * the stack makes on its next frame.
   *
   * `keep` is false at every call site this port has, so `kept` is null and the
   * `popToNp` arm is unreachable from here — `goNp` is what uses it, and
   * MusicPages.kt:269's `keep = true` is not ported. `cut` is true at one call
   * site, the sheet's `PLAY` / `SHUFFLE` words (MusicHost.kt:1832); every other
   * arm cuts only while the volume HUD is the stack's overlay. `refused` keeps
   * this port's own condition, a block that answered false, on top of the
   * original's `if (d.refused) refused()`.
   */
  private playOpen(form: NpForm, refused: () => void, play: () => boolean,
    cut: boolean = false): boolean {
    const stack = this.stack;
    const models = this.models;
    const tr = this.transport;
    const lib = this.lib;
    if (stack === null || models === null || tr === null || lib === null || lib.isEmpty()) {
      return false;
    }
    const t = Date.now();
    const seq = ++this.qpOpens;
    const pages = stack.pages;
    let anyNp = false;
    for (let i = 0; i < pages.length; i++) {
      if (isNp(pages[i])) {
        anyNp = true;
        break;
      }
    }
    let h: PlayOpen | null = null;
    if (!this.homeBusy(t) && !anyNp) {
      this.paint.npForm = form;
      this.npModel.resetFocus(t);
      this.dirty = true;
      const entry = musicEntry(stack.entry(), MusicPage.nowPlaying(), MoveKind.T7, stack.top,
        models);
      h = cut || stack.overlay === this.volOverlay
        ? stack.cutThenPush(entry, t, NowPlayingModel.HOLD_CAP)
        : stack.pushOpen(entry, t, NowPlayingModel.HOLD_CAP);
      this.navAt = t;
      hilog.info(DOMAIN, TAG, 'push np open entry=%{public}d pages=%{public}d form=%{public}d',
        entry.entry, pages.length, this.paint.npForm);
    }
    if (h !== null) {
      this.npOpened = h;
    }
    const d = playedOf(play);
    const st = tr.state();
    if (d.sent && (st.track !== null || st.service !== null)) {
      if (h !== null) {
        h.done();
        this.npModel.lyrics.open(st.track, this.npModel.variant);
      }
    } else if (h !== null) {
      h.fail();
    }
    if (d.refused || !d.sent) {
      refused();
    }
    if (d.word !== null) {
      this.qpWord = d.word;
      this.qpWordSeq = seq;
    }
    return true;
  }

  /**
   * `shuffleLibrary(s)` (HomeHost.kt:335-340): the whole song listing, shuffled.
   * An empty library answers false and plays nothing.
   *
   * The original plays the listing by name (`s.player.play(Listing.Songs, g, -1,
   * 0L, shuffle = true)`); this shell always plays explicit ids, so the rows come
   * from the same capped page every other play path reads, and `index = -1` with
   * shuffle on is the queue's own random start (`FakeQueue.set`).
   */
  private shuffleLibrary(): boolean {
    const lib = this.lib;
    const tr = this.transport;
    if (lib === null || tr === null) {
      return false;
    }
    const v = lib.view();
    if (v.page(Listing.songs(), 0, 0).total === 0) {
      return false;
    }
    const rows = v.page(Listing.songs(), 0, MAX_QUEUE).rows;
    tr.playRows(rows, -1, true);
    hilog.info(DOMAIN, TAG, 'shuffle library: %{public}d tracks', rows.length);
    return true;
  }

  /**
   * `st.waiting` (Quickplay.kt:404-410): the panel has no data yet, so it draws
   * its headers alone and mounts no tap box.
   *
   * The original's answer is `qp.data.generation == 0L` plus the source's `ready`
   * flow (HomeHost.kt:614-626). This port's library loads its store in the
   * constructor and its generation stays 0 on a cold start with a full library —
   * `syncQp` says why `ready` is not ported as a gate — so the gate here is the
   * source itself: until `syncQp` has a library and a transport to load from,
   * the panel is waiting.
   */
  private qpWaiting(): boolean {
    return this.lib === null || this.transport === null;
  }

  /**
   * `qpHold(tile)` (HomeHost.kt:765-778): a long press on a tile opens the tile's
   * sheet. The playing tile has none, and neither does any tile while the
   * quickplay store is unavailable.
   */
  private qpHold(tile: QpTile): boolean {
    if (tile.section === QP_PLAYING) {
      return false;
    }
    const qp = this.quickplayOf();
    if (qp === null || !qp.available().get()) {
      return false;
    }
    const lib = this.lib;
    const g: number = lib === null ? 0 : lib.view().generation();
    const listing: Listing | null = tile.kind === QpKind.Album ? Listing.albumTracks(tile.id)
      : (tile.kind === QpKind.Artist ? Listing.artistTracks(tile.id) : null);
    const track: number | null = tile.kind === QpKind.Song ? tile.id : null;
    // `pinned` stays null: `openSheet` reads that bit from the library view, the
    // same way the original reads it (`MusicHost.kt:2011`).
    return this.openSheet(new SheetTarget(SheetKind.Tile, tile.title, listing, g, 0, track,
      this.qpApiKind(tile.kind), tile.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Tile));
  }

  /** `QpKind.api()` (QuickplaySource.kt:139-146): the library kind a tile stands for. */
  private qpApiKind(k: number): Kind | null {
    if (k === QpKind.Artist) {
      return Kind.Artist;
    }
    if (k === QpKind.Album) {
      return Kind.Album;
    }
    if (k === QpKind.Song) {
      return Kind.Song;
    }
    if (k === QpKind.Genre) {
      return Kind.Genre;
    }
    if (k === QpKind.Folder) {
      return Kind.Folder;
    }
    if (k === QpKind.Playlist) {
      return Kind.Playlist;
    }
    return null;
  }

  /**
   * `playListRow`: `ListViewModel.act(i)` → `HubAct.Play(listing, i)`.
   */
  private playListRow(m: ListViewModel, i: number): boolean {
    const row = m.row(i);
    if (row === null) {
      return false;
    }
    if (m.listing.kind === Listing.HISTORY) {
      // HistoryModel.act: a recent row plays that one song, not the listing.
      const tr = this.transport;
      if (tr === null) {
        return false;
      }
      return this.playOpen(NpForm.Page, (): void => {}, (): boolean => {
        tr.playRows([row], 0, false);
        hilog.info(DOMAIN, TAG, 'list play history: %{public}s id=%{public}d', row.title, row.id);
        return true;
      });
    }
    return this.playListingAt(m.listing, i, m.title);
  }

  /** `openHomeItem`: the home rows that have a page in this build. */
  private openHomeItem(i: number): void {
    const word = HOME_KEYS[i][0];
    if (word.toLowerCase() === 'music') {
      this.openPage(MusicPage.hub(), MoveKind.T2);
      return;
    }
    if (word.toLowerCase() === 'playlists') {
      this.openPage(MusicPage.playlists(), MoveKind.T2);
      return;
    }
    if (word.toLowerCase() === 'history') {
      this.openPage(MusicPage.listView(Listing.history()), MoveKind.T2);
      return;
    }
    if (word.toLowerCase() === 'pictures') {
      this.openPictures();
      return;
    }
    if (word.toLowerCase() === 'settings') {
      // `openSettings()` (Launcher.kt): the home's settings row pushes the
      // settings page with the same `T2` morph the music row uses.
      this.openPage(MusicPage.settings(), MoveKind.T2);
      return;
    }
  }

  /**
   * 主菜单「相册」：走与 Music/Playlists/History/Settings 完全相同的 Canvas T2
   * 标题字 morph（标题词从主菜单行放大半截停靠顶栏），约 380ms 后把透明
   * GalleryPanel 盖在 Canvas 上显示内容；返回走 T4h 把标题缩回主菜单。
   */
  private openPictures(): void {
    const stack = this.stack;
    if (stack === null || stack.phase !== Phase.Rest || stack.top !== null) {
      return;
    }
    this.openPage(MusicPage.pictures(), MoveKind.T2);
    if (this.picturesTimer >= 0) {
      clearTimeout(this.picturesTimer);
    }
    this.picturesTimer = setTimeout((): void => {
      this.picturesTimer = -1;
      const st = this.stack;
      const top = st === null ? null : st.top;
      if (top !== null && top.page.kind === MusicPage.PICTURES) {
        this.picturesOpen = true;
        this.dirty = true;
      }
    }, 380);
  }

  private closePictures(): void {
    if (this.picturesTimer >= 0) {
      clearTimeout(this.picturesTimer);
      this.picturesTimer = -1;
    }
    if (!this.picturesOpen) {
      return;
    }
    this.picturesOpen = false;
    this.dirty = true;
    const stack = this.stack;
    if (stack === null || stack.top === null || stack.top.page.kind !== MusicPage.PICTURES
      || stack.overlay !== null) {
      return;
    }
    this.lastBackAt = Date.now();
    stack.backOf(true, this.popKind);
    this.navAt = Date.now();
    hilog.info(DOMAIN, TAG, 'back pictures pages=%{public}d', stack.pages.length);
  }

  // ----------------------------------------------------------------- frame pump

  private start(): void {
    if (this.pump_ !== null || this.sync_ !== null) {
      return;
    }
    // 鸿蒙专属高刷：用 displaySync 明确请求 60~120Hz 的期望帧率，画布逐帧
    // 跟随屏幕刷新（真机 120Hz 滑屏/转场 120 帧，60Hz 机器自动落在 60）。
    try {
      // 静态页只在内容变化时重绘（播放进度按 250ms 刻度重绘，见 pump），
      // 120Hz 的 vsync 预算全部留给手势、滚动和转场；帧耗时超预算时系统会
      // 在 60~120 之间平滑回退，不再像固定 60Hz 那样把高刷屏锁死。
      const hz: number = 120;
      const range: ExpectedFrameRateRange = { expected: hz, min: 60, max: hz };
    const ds = displaySync.create();
    ds.setExpectedFrameRateRange(range);
    this.frameRateNow = hz;
      ds.on('frame', (info: displaySync.IntervalInfo): void => {
        if (this.pageWasHidden) {
          return;
        }
        this.pump(info.timestamp);
      });
      ds.start();
      this.sync_ = ds;
      hilog.info(DOMAIN, TAG, 'frame sync: displaySync hz=%{public}d', hz);
      return;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'displaySync failed, fallback postFrameCallback: %{public}s',
        (e as Error).message);
      this.sync_ = null;
    }
    const ui = this.getUIContext();
    this.pump_ = new Pump((t: number): void => {
      this.pump(t);
    }, (cb: FrameCallback): void => {
      ui.postFrameCallback(cb);
    });
    ui.postFrameCallback(this.pump_);
  }

  // Animation clock: VSync timestamps give evenly spaced fractional
  // milliseconds, avoiding the 8/9 ms steps of integer Date.now() at 120 Hz.
  // The wall clock can still be corrected by the system (or drift away from
  // monotonic time), so rebase whenever it differs by more than one frame:
  // touch and gesture timestamps come from Date.now(), and a persistent offset
  // would make every tap look like a 400 ms hold and finish animations early.
  private vsyncNow(frameTimeInNano: number): number {
    const wall = Date.now();
    if (!(frameTimeInNano > 0)) {
      return wall;
    }
    const v = frameTimeInNano / 1000000;
    if (this.frameClockVsync < 0) {
      this.frameClockVsync = v;
      this.frameClockWall = wall;
    }
    let t = this.frameClockWall + (v - this.frameClockVsync);
    if (Math.abs(t - wall) > 16) {
      this.frameClockVsync = v;
      this.frameClockWall = wall;
      t = wall;
    }
    this.frameClockLast = t;
    return t;
  }

  /** 切换 displaySync 期望帧率：120 用于手势/动画，60 用于静止页面。 */
  private setFrameRate(hz: number): void {
    if (!this.frameRateDynOk || this.sync_ === null || this.frameRateNow === hz) {
      return;
    }
    try {
      const range: ExpectedFrameRateRange = hz >= 120
        ? { expected: 120, min: 60, max: 120 }
        : { expected: hz, min: hz, max: hz };
      this.sync_.setExpectedFrameRateRange(range);
      this.frameRateNow = hz;
      hilog.info(DOMAIN, TAG, 'frame sync: rate=%{public}d', hz);
    } catch (e) {
      this.frameRateDynOk = false;
      hilog.warn(DOMAIN, TAG, 'frame sync: dynamic rate failed: %{public}s', (e as Error).message);
    }
  }

  private pump(frameTimeInNano: number): void {
    const stack = this.stack;
    const menu = this.homeMenu;
    if (stack === null || !this.canvasReady || this.debug) {
      return;
    }
    const now = this.vsyncNow(frameTimeInNano);
    // The jank probe's clock: the gap between two VSync ticks is what the panel
    // actually showed, so a gap over the budget is a dropped frame whatever the
    // CPU cost of the tick was.
    const vsync = Math.round(frameTimeInNano / 1000000);
    const gap = this.lastVsyncMs < 0 ? 0 : vsync - this.lastVsyncMs;
    this.lastVsyncMs = vsync;
    // The push probe: a tick that builds a page costs hundreds of ms on device,
    // and these three stamps say which part of the tick it went into — the stack
    // frame (which builds the target page's model and paint), the syncs, or the
    // draw.
    let afterFrame = now;
    // `stack split` companion stamps: the `frame` span is feedNp + stack.frame,
    // and the two need telling apart when a push tick runs long.
    let feedEnd = now;
    try {
      // `WarmHome(homes, …)`（Launcher.kt:598-607）：homes 变了且大于 0，就让正在输入的条目先离场、
      // 然后回首页。端口没有 Compose 的 LaunchedEffect，EntryAbility 把计数写进 AppStorage，这里每帧读一次。
      const homes: number = AppStorage.get<number>('homes') ?? 0;
      if (homes !== this.homesSeen) {
        this.homesSeen = homes;
        if (homes > 0) {
          this.warmHome();
        }
      }
      // `NowPlayingFeed.kt:139-160`: the machine feeds the model before the stack
      // asks whether a page is ready (`ready(to)` reads `npReady()`).
      this.feedNp(now);
      resetWordShapes();
      stack.frame(now);
    } catch (e) {
      this.errCount++;
      if (this.errCount <= 3) {
        hilog.error(DOMAIN, TAG, 'DBG frame threw: %{public}s', (e as Error).message);
      }
    }
    // `ApiQuickplay.changes` (QuickplaySource.kt:54-58): the quickplay panel reloads
    // when the library generation or the player's (track, index, playing) change.
    this.syncQp();
    // `on while playing`: the screen follows the player's own playing flag.
    this.syncKeepScreen();
    // Launcher.kt:1216-1218: the ink scheme follows the look's background while
    // the stack is still.
    this.syncInk(stack);
    // HomeHost.kt:829: `if (atHome && pan.front) { DisposableEffect(state) { onDispose { veto() } } }`
    // — the front panel's taps are disposed with it, and the ask one of them
    // holds goes with them.
    if (this.qpAsked !== null
      && (stack.top !== null || stack.overlay !== null || !this.qpPan.front)) {
      this.vetoQp();
    }
    if (menu !== null) {
      menu.tick(now);
    }
    // `qp.pan.settle(t)` (HomeHost.kt:490): the tick that ends a run. It runs
    // before `animating` is asked, like the hub's own tick.
    this.qpPan.settle(now);
    const qpMoving = this.qpPan.moving(now);
    if (qpMoving) {
      hilog.info(DOMAIN, TAG, 'qp pan: t=%{public}s front=%{public}s active=%{public}s',
        this.qpPan.at(now).toFixed(3), String(this.qpPan.front), String(this.qpPan.active));
    }
    // The tick that lands a run has to paint: the frame before it still shows
    // the run's last value, and the frame after it is a resting one that never
    // asks for a redraw.
    const qpLanded = !qpMoving && this.qpWasMoving;
    this.qpWasMoving = qpMoving;
    if (qpLanded) {
      hilog.info(DOMAIN, TAG, 'qp pan: landed front=%{public}s still=%{public}s shown=%{public}s',
        String(this.qpPan.front), String(this.qpPan.still), String(this.qpPan.shown));
    }
    // `Launcher.kt:1065` and `HomeHost.kt:756`: both land when the turn is over.
    const turning = stack.turn !== null;
    if (!this.prewarmStarted && !turning && stack.top === null && this.lib !== null
      && !this.lib.isEmpty()) {
      this.prewarmStarted = true;
      this.prewarmCovers();
    }
    if (turning && this.turnProbe === 0) {
      this.turnProbe = TURN_PROBE_FRAMES;
    }
    if (this.hadTurn && !turning) {
      this.paint.landed();
      if (menu !== null) {
        menu.land();
      }
      this.dirty = true;
      this.landProbe = LAND_PROBE_FRAMES;
    }
    this.hadTurn = turning;
    const a = this.arbiter;
    if (a !== null && a.longDue(now)) {
      a.long(now);
      this.dirty = true;
    }
    // `ListTouch.sync()` starts the original's frame clock for as long as the
    // list moves (Arbiter.kt:152); this port has one pump, so it ticks the lists
    // that are moving here.
    const lists = this.hubLists;
    for (let i = 0; i < lists.length; i++) {
      const l = lists[i];
      const pn = this.hubState.panes[i];
      if (!this.dragLogged && l.dragging && pn.track.q > 0) {
        this.dragLogged = true;
        hilog.info(DOMAIN, TAG, 'hub drag: pivot=%{public}d q=%{public}d over=%{public}s '
          + 'max=%{public}d pitch=%{public}d',
          i, pn.track.q, String(l.over), pn.track.max, pn.track.pitch);
      }
      if (!this.overLogged && l.over !== 0) {
        this.overLogged = true;
        hilog.info(DOMAIN, TAG, 'hub over: pivot=%{public}d over=%{public}s q=%{public}d '
          + 'dragging=%{public}s returning=%{public}s',
          i, String(l.over), pn.track.q, String(l.dragging), String(l.scroll.returning));
      }
      if (l.moving) {
        l.frame(now);
        this.dirty = true;
        this.hubMoved = i;
      } else if (this.hubMoved === i) {
        this.hubMoved = -1;
        hilog.info(DOMAIN, TAG, 'hub settle: pivot=%{public}d q=%{public}d over=%{public}s '
          + 'max=%{public}d first=%{public}d',
          i, pn.track.q, String(l.over), pn.track.max, pn.track.first);
      }
    }
    // The search page's own lists tick the same way; they have no probe logging.
    const sLists = this.searchLists;
    for (let i = 0; i < sLists.length; i++) {
      if (sLists[i].moving) {
        sLists[i].frame(now);
        this.dirty = true;
      }
    }
    // The panel's own list: `ListTouch.sync()` starts the original's clock for as
    // long as it moves, and every scroll pulls the focus back onto the screen
    // (HomeHost.kt:695-698).
    const qpt = this.qpTouch;
    const qpl = this.qpLayout;
    let qpListMoving = false;
    if (qpt !== null) {
      if (qpt.moving) {
        qpt.frame(now);
        this.dirty = true;
      }
      qpListMoving = qpt.moving || qpt.scroll.dragging;
      if (!this.qpDragLogged && qpt.scroll.dragging && this.qpTrack.offset > 0) {
        this.qpDragLogged = true;
        hilog.info(DOMAIN, TAG, 'qp drag: off=%{public}s over=%{public}s limitPx=%{public}d',
          this.qpTrack.offset.toFixed(1), String(qpt.over),
          qpl === null ? 0 : qpl.contentPx - qpl.s.heightPx);
      }
      if (qpListMoving && qpl !== null) {
        this.qpPress.focus = qpl.clamp(this.qpPress.focus, qpl.ofPx(this.qpTrack.offset));
      }
      if (qpListMoving) {
        this.qpListMoved = true;
      } else if (this.qpListMoved) {
        this.qpListMoved = false;
        hilog.info(DOMAIN, TAG, 'qp settle: off=%{public}s over=%{public}s focus=%{public}d',
          this.qpTrack.offset.toFixed(1), String(qpt.over), this.qpPress.focus);
      }
    }
    // The panel's aim (`st.into`) runs on the same loop.
    this.qpAim(now);
    // The search field's own clock: the word it is owed, and the focus it was
    // opened with (the field only becomes focusable on the frame after the tap).
    this.settleSearch(now);
    // The frame after a blur: the field gives up its focus (SearchField.kt:66-77).
    this.settleSearchBlur();
    // The search tile's own page opens its field once the stack has settled.
    this.tickSearchAt();
    // The entry's own clock: the keyboard focus it was opened with, and the
    // field sheet that comes back when it closes.
    this.syncEntryField();
    this.entryIme();
    if (this.entryFocusWant) {
      this.entryFocusTries = this.entryFocusTries + 1;
      if (this.focusEntryField(true) || this.entryFocusTries > SEARCH_FOCUS_TRIES) {
        this.entryFocusWant = false;
      }
    }
    if (this.settleFieldReturn(now)) {
      this.dirty = true;
    }
    if (this.searchFocusWant) {
      this.searchFocusTries = this.searchFocusTries + 1;
      if (this.focusSearchField(true) || this.searchFocusTries > SEARCH_FOCUS_TRIES) {
        this.searchFocusWant = false;
      }
    }
    // The keyboard's inset: the field's close and the list viewport (HubLayer.kt:361).
    if (this.imeBottom !== this.imeSeen) {
      this.imeSeen = this.imeBottom;
      this.imeChanged();
    }
    // The hub's own motion: a pivot switch slides the strip and the rows, and a
    // `poke()` is the model's way of saying something changed.
    const hubTop = stack.top;
    const hub = hubTop === null ? null : this.hubModelOf(hubTop);
    const chrome = this.hubChrome;
    if (hub !== null) {
      const at = hub.switchAt;
      if (at !== null && hub.switching(now)) {
        if (this.switchProbe < SWITCH_PROBE_FRAMES) {
          this.switchProbe = this.switchProbe + 1;
          hilog.info(DOMAIN, TAG, 'hub switch: frame=%{public}d pivot=%{public}d since=%{public}d',
            this.switchProbe, hub.pivot, now - at);
        }
      } else {
        this.switchProbe = 0;
      }
      if (chrome !== null && chrome.pressed !== null && chrome.lifted) {
        // `PageChrome`'s loop (Chrome.kt:302): keep ticking until the light goes out.
        chrome.tick(now, false);
      }
      if (hub.wakeSends !== this.hubWakes) {
        this.hubWakes = hub.wakeSends;
        this.dirty = true;
      }
    }
    // HubLayer.kt:514-543: the aim animation runs on the frame loop, before
    // `animating` is asked.
    this.hubAim(now);
    // 转场期间 paintFrame 只画 MoveCanvas，不会走静态页的 sync；这里把首页的
    // 封面/缩略图同步提前跑起来，页面滑入时封面已经就位，不会滑完才一片灰块。
    if (hub !== null && stack.turn !== null) {
      this.syncPlaying(hub);
      this.syncThumbs(hub);
      this.syncArt(hub);
    }
    if (hub !== null && chrome !== null && !hub.animating(now) && this.boxesPivot !== hub.pivot) {
      // The strip's touch boxes move with the selected pivot; they are logged once
      // per pivot so a tap can be aimed at a real box.
      this.boxesPivot = hub.pivot;
      const parts: string[] = [];
      for (let i = 0; i < this.hubState.panes.length; i++) {
        const b = chrome.pivotBox(i);
        parts.push(`${i}:${b.x0}-${b.x1}@${b.y0}-${b.y1}`);
      }
      hilog.info(DOMAIN, TAG, 'hub pivot boxes: pivot=%{public}d %{public}s', hub.pivot, parts.join(' '));
    }
    // HubLayer.kt:346-352: the hub's frame loop ticks whether or not this frame
    // redraws, so it has to run before `animating` is asked.
    this.hubTick(now);
    // The playlists page reads its listings once per generation / queue change
    // and ticks its pane on the same loop.
    const plTop = stack.top;
    const pl = plTop === null ? null : this.playlistsModelOf(plTop);
    if (pl !== null && plTop !== null) {
      const pt = this.playlistsTouch;
      if (pt !== null && this.playlistsTouchEntry === plTop.entry && pt.moving) {
        pt.frame(now);
        this.dirty = true;
      }
      this.syncPlaylists(pl, now);
    }
    // The list view reads its window on the same loop; a scroll or a revision
    // moves it, and the first read installs the count.
    const lvTop = stack.top;
    const lv = lvTop === null ? null : this.listViewModelOf(lvTop);
    if (lv !== null && lvTop !== null) {
      const lt = this.listTouch;
      if (lt !== null && this.listTouchEntry === lvTop.entry && lt.moving) {
        lt.frame(now);
        this.dirty = true;
      }
      this.syncListView(lv, now);
    }
    // The queue page follows the machine and reads its window on the same loop
    // (QueueLayer.kt:82-105).
    const qvTop = stack.top;
    const qv = qvTop === null ? null : this.queueModelOf(qvTop);
    if (qv !== null && qvTop !== null) {
      const qt = this.queueTouch;
      if (qt !== null && this.queueTouchEntry === qvTop.entry && qt.moving) {
        qt.frame(now);
        this.dirty = true;
      }
      this.syncQueue(qv, now);
    }
    // The album page reads its head, its count and its window on the same loop.
    const alTop = stack.top;
    const al = alTop === null ? null : this.albumModelOf(alTop);
    if (al !== null) {
      // The list's own clock (`ListTouch.sync` starts it) and the aim animation
      // both run before `animating` is asked, as the hub's do.
      const atouch = this.albumTouch;
      if (atouch !== null && atouch.moving) {
        atouch.frame(now);
        this.dirty = true;
      }
      al.over = atouch === null ? 0 : atouch.over;
      this.albumAim(al, now);
      this.syncAlbum(al, now);
    }
    // The album-column page reads its map, its window and its covers on the same
    // loop (AlbumColLayer.kt:123-198).
    const cmTop = stack.top;
    const cm = cmTop === null ? null : this.colModelOf(cmTop);
    if (cm !== null) {
      const ctouch = this.colTouch;
      if (ctouch !== null && ctouch.moving) {
        ctouch.frame(now);
        this.dirty = true;
      }
      cm.over = ctouch === null ? 0 : ctouch.over;
      this.colAim(cm, now);
      this.syncCol(cm, now);
    }
    // `LaunchedEffect(colFireAt)` (MusicHost.kt:2306-2313): the held letter column
    // waits one frame, then releases the hub's pick and pushes the column page.
    const fire = this.colFireAt;
    if (fire !== null) {
      this.colFireAt = null;
      const hm = this.hubModelOf(fire);
      if (hm !== null) {
        const l = colFire(hm, stack.top === fire, stack.phase === Phase.Rest,
          stack.overlay !== null);
        hilog.info(DOMAIN, TAG, 'col fire: entry=%{public}d letter=%{public}d top=%{public}s '
          + 'rest=%{public}s overlay=%{public}s', fire.entry, l, String(stack.top === fire),
          String(stack.phase === Phase.Rest), String(stack.overlay !== null));
        if (l >= 0) {
          this.pushCol(l, true);
        }
      }
      this.dirty = true;
    }
    // The artist page reads its name, both panes' counts and its window on the
    // same loop.
    const arTop = stack.top;
    const ar = arTop === null ? null : this.artistModelOf(arTop);
    if (ar !== null) {
      // The list's own clock (`ListTouch.sync` starts it) and the aim animation
      // both run before `animating` is asked, as the hub's and the album's do.
      const rtouch = ar.pivot < this.artistLists.length ? this.artistLists[ar.pivot] : null;
      if (rtouch !== null && rtouch.moving) {
        rtouch.frame(now);
        this.dirty = true;
      }
      ar.over = rtouch === null ? 0 : rtouch.over;
      const swAt = ar.switchAt;
      if (swAt !== null && ar.switching(now)) {
        if (this.artistSwitchProbe < SWITCH_PROBE_FRAMES) {
          this.artistSwitchProbe = this.artistSwitchProbe + 1;
          const side = artistSide(ar, now);
          const ps = this.pageScale;
          hilog.info(DOMAIN, TAG, 'artist switch: frame=%{public}d pivot=%{public}d since=%{public}d '
            + 'side=%{public}d dx=%{public}d alpha=%{public}s',
            this.artistSwitchProbe, ar.pivot, now - swAt, side,
            ar.motion.dx(now, ps === null ? 1 : ps.ppu), ar.motion.alpha(now).toFixed(3));
        }
      } else {
        this.artistSwitchProbe = 0;
      }
      this.artistAim(ar, now);
      this.syncArtist(ar, now);
      const achrome = this.artistChrome;
      if (achrome !== null && achrome.pressed !== null && achrome.lifted) {
        // `PageChrome`'s loop (Chrome.kt:302): keep ticking until the light goes out.
        achrome.tick(now, false);
        this.dirty = true;
      }
    }
    // The settings page keeps its strip on the same loop.
    const seTop = stack.top;
    const se = seTop === null ? null : this.settingsModelOf(seTop);
    if (se !== null) {
      // The list's own clock (`ListTouch.sync` starts it) and the aim animation
      // both run before `animating` is asked, as the hub's do.
      const seLayer = this.settingsLayerFor(se);
      if (seLayer !== null) {
        if (seLayer.t.moving) {
          seLayer.t.frame(now);
          this.dirty = true;
        }
        // `RowsLayer.aim(at)` (RowsLayer.kt:144-171): the landing loop, one frame.
        seLayer.aim(now);
      }
      this.syncSettings(se, now);
    }
    // `applied()`'s `eqActs.keys.retainAll { models[it.entry] === it }` (MusicHost.kt:619):
    // the map is keyed by the model, and a model leaves `models` without the acts
    // hearing about it — `PageModels.drop` deletes it, and `PageModels.enter`
    // replaces it in place when the same entry comes back with another page.
    const actsModels = this.models;
    if (actsModels !== null && this.eqActs.size > 0) {
      const gone: EqModel[] = [];
      this.eqActs.forEach((_a: EqActs, m: EqModel): void => {
        if (actsModels.get(m.entry) !== m) {
          gone.push(m);
        }
      });
      for (let i = 0; i < gone.length; i++) {
        this.eqActs.delete(gone[i]);
      }
    }
    // So does the EQ page.
    const eqTop = stack.top;
    const eq = eqTop === null ? null : this.eqModelOf(eqTop);
    if (eq !== null) {
      // The list's own clock (`ListTouch.sync` starts it) and the aim animation
      // both run before `animating` is asked, as the settings page's do.
      const eqLayerNow = this.eqLayerFor(eq);
      if (eqLayerNow !== null) {
        if (eqLayerNow.t.moving) {
          eqLayerNow.t.frame(now);
          this.dirty = true;
        }
        // `RowsLayer.aim(at)` (RowsLayer.kt:144-171): the landing loop, one frame.
        eqLayerNow.aim(now);
        eq.over = eqLayerNow.t.over;
      } else {
        eq.over = 0;
      }
      this.syncEq(eq, now);
    }
    // `LaunchedEffect(stack) { snapshotFlow { stack.overlay to stack.top.takeIf { stack.overlay == null && fieldRun == null } } }`
    // (MusicHost.kt:2188-2202): an EQ sheet's `closed` is delivered when its overlay
    // goes away unpicked, and the EQ page's pane rests when the page is top with no
    // overlay. The pair is `(overlay, overlay === null && fieldRun === null ? top : null)`.
    const eqOver: Overlay | null = stack.overlay;
    const eqTopNow: MusicEntry | null = eqOver === null && this.fieldRun === null ? stack.top : null;
    if (eqOver !== this.eqSheetOver || eqTopNow !== this.eqSheetTop) {
      this.eqSheetOver = eqOver;
      this.eqSheetTop = eqTopNow;
      const filed: EqSheet[] = this.eqSheets.slice();
      for (let i = 0; i < filed.length; i++) {
        const e: EqSheet = filed[i];
        if (e.over === eqOver) {
          e.seen = true;
        } else if (e.seen || eqOver !== null) {
          const at: number = this.eqSheets.indexOf(e);
          if (at >= 0) {
            this.eqSheets.splice(at, 1);
          }
          if (!e.picked) {
            e.closed();
          }
        }
      }
      const em: EqModel | null = eqTopNow === null ? null : this.eqModelOf(eqTopNow);
      if (em !== null && this.eqPane !== null) {
        this.eqPane.rest(now);
        em.poke();
      }
    }
    // `JumpGridOverlay`'s frame (JumpGrid.kt:379-394): the grid's presses advance,
    // its offset follows the list under it, its scrollbar fade follows, and the
    // arbiter below is cancelled when the overlay itself moved. The port's list
    // writes `g.offset` itself (`JumpTrack`), so `g.offset = offset()` is already
    // true here.
    if (stack.overlay === this.jump) {
      const jg = this.jumpGridOf();
      const js = this.pageScale;
      if (jg !== null && js !== null) {
        const jt = this.jumpTouch;
        if (jt !== null && jt.moving) {
          jt.frame(now);
          this.dirty = true;
        }
        const jmoving = jt !== null && (jt.moving || jt.scroll.dragging);
        jg.press.lookAll(now);
        jg.dragging = jt !== null && jt.scroll.dragging;
        if (jmoving || jg.moved) {
          jg.follow(jg.offset);
          jg.focusAfterScroll(jg.offset, now);
        }
        jg.moved = jmoving;
        jg.fade.track(jg.thumbOn(js), jmoving, now);
        if (this.jump.movedSeq !== this.jumpMoves) {
          this.jumpMoves = this.jump.movedSeq;
          if (this.arbiter !== null) {
            this.arbiter.cancel();
          }
        }
        if (jg.animating(now) || jmoving) {
          this.dirty = true;
        }
        if (this.jumpProbe < SWITCH_PROBE_FRAMES) {
          this.jumpProbe = this.jumpProbe + 1;
          const lk = this.jump.jumpLook(now);
          hilog.info(DOMAIN, TAG, 'jump frame: n=%{public}d alpha=%{public}s dy=%{public}s '
            + 'focus=%{public}d off=%{public}s',
            this.jumpProbe, lk.alpha.toFixed(3), lk.dyU.toFixed(2), jg.focus, jg.offset.toFixed(2));
        }
      }
    }
    // `MenuOverlay`'s frame loop (MenuLayer.kt:128-135 + OverlayFrame.kt:16-45):
    // the panel's own clock. It ticks the scrollbar fade, cancels the arbiter when
    // the overlay moved under the finger and lifts the menu; the draw reads its
    // frame and does not tick.
    if (stack.overlay === this.sheet) {
      this.syncSheet();
      let fr = this.sheetFrame;
      if (fr === null) {
        fr = new OverlayFrame(this.sheet, (n: number): boolean => this.menu.animating(n),
          (n: number): number | null => this.menu.wakeAt(n), (): number => this.menu.version,
          (t: number): void => {
            this.sheetStep(t);
          });
        fr.arm(now);
        this.sheetFrame = fr;
        this.sheetMoves = 0;
        this.sheetThumb = false;
        this.sheetHeld = false;
        hilog.info(DOMAIN, TAG, 'sheet frame: arm start=%{public}d risen=%{public}d frame=%{public}d',
          this.sheet.start, this.sheet.risen, fr.frame);
      }
      const wasAwake = fr.awake;
      if (fr.frameAt(now)) {
        this.dirty = true;
        if (!wasAwake) {
          hilog.info(DOMAIN, TAG, 'sheet frame: wake');
        } else if (!fr.awake) {
          hilog.info(DOMAIN, TAG, 'sheet frame: sleep due=%{public}s', String(fr.due));
        }
      }
    } else if (this.sheetFrame !== null) {
      this.sheetFrame = null;
    }
    // The rows page's lift (MusicHost.kt:2326-2351): the sheet that rose over it
    // lifts the list, and the overlay going away drops it back.
    this.syncLift(now);
    const listMoving = (pl !== null && pl.animating(now))
      || (lv !== null && lv.animating(now))
      || (al !== null && al.animating(now))
      || (ar !== null && ar.animating(now));
    // The artist page's switch ends inside `syncArtist`, which is where the strip
    // follows the model (`chrome.select`); the tick that lands it has to paint.
    const arMoving = ar !== null && ar.animating(now);
    const arLanded = !arMoving && this.artistWasMoving;
    this.artistWasMoving = arMoving;
    // The settings page's switch ends inside `syncSettings`, which is where the
    // strip follows the model (`chrome.select`); the tick that lands it has to paint.
    const seMoving = se !== null && se.animating(now);
    const seLanded = !seMoving && this.settingsWasMoving;
    this.settingsWasMoving = seMoving;
    const hubMoving = hub !== null && hub.animating(now);
    // `LaunchedEffect(m.aimAt)` / the Compose recomposition upstream always paints
    // the tick that lands a motion; this pump stops asking once `animating` is
    // false, so the landing tick has to ask for one draw of its own.
    const hubLanded = !hubMoving && this.hubWasMoving;
    this.hubWasMoving = hubMoving;
    // A running track moves the progress bar every frame, so playing is a
    // reason to redraw on its own.
    const tr = this.transport;
    const playing = tr !== null && tr.playing();
    // `MusicHost.update` (MusicHost.kt:593-596): the volume HUD's play/pause
    // glyph follows the player every frame — not only on a track change — so it
    // flips the instant the transport toggles. `saver.playing` is the same
    // per-frame fact, read by `syncIdleSaver(now, playing)` below; the
    // `lyricsStyle`/`noSynced` pair is the `applyLook` snapshotFlow
    // (MusicHost.kt:3523-3526), already synced there.
    const hs = this.npModel.shown;
    this.volHud.setTrack(playing, this.npModel.variant ? hs.from : hs.artist, hs.title, now);
    this.syncIdleSaver(now, playing);
    this.syncNpReturn(now);
    this.syncOpenNpAsk(now);
    if (this.saverVisible) {
      this.dirty = true;
    }
    if (playing && now - this.posLogAt >= 2000) {
      this.posLogAt = now;
      const st = tr.state();
      hilog.info(DOMAIN, TAG, 'play track=%{public}d pos=%{public}d dur=%{public}d decoder=%{public}d',
        st.track === null ? -1 : st.track, st.anchor.ms(now * 1000000), st.anchor.durationMs,
        tr.decoderPositionMs());
    }
    // `VolumeHost`'s loop (MusicHost.kt:3332-3349) and `VolumeLayer`'s own
    // (VolumeLayer.kt:584-597): the model's two per-frame steps, the glyph
    // hold, the lingering seek readout, and `stack.touch()` once the HUD is
    // gone.
    if (stack.overlay === this.volOverlay) {
      const hud = this.volHud;
      volumeFrame(hud, now);
      if (hud.visible(now) && !hud.closing(now)) {
        this.volBroke = false;
        // `seekHold.holds(Hold.Glyph) && !hud.holding` (MusicHost.kt:3335): the
        // glyph was lifted while the HUD was not holding it any more.
        if (this.seekHold.holdsOf(Hold.Glyph) && !hud.holding) {
          this.seekHold.endHold(Hold.Glyph, now);
        }
        const d = hud.holdDue(now);
        if (d !== 0 && !this.glyphHold(d, now)) {
          hud.holdRefuse();
        }
        if (tr !== null && hud.lingering(now)) {
          hud.seekCount(this.volPosMs(now));
        }
        if (hud.moving(now)) {
          this.dirty = true;
        }
      } else if (!this.volBroke) {
        this.volBroke = true;
        // The overlay is about to be dropped, so the frame after it has to
        // repaint the page without the scrim.
        this.dirty = true;
        stack.touch();
      }
    }
    // `LaunchedEffect(volDue, stack.phase)` (MusicHost.kt:2203-2211): the owed
    // open waits for the stack to be at rest and for nothing else to be running.
    const va = this.arbiter;
    if (this.volDue && stack.phase === Phase.Rest && !this.homeBusy(now) && !this.npFading(now)
      && !stack.replaying && !(va !== null && va.finger)) {
      this.volDue = false;
      if (stack.overlay === null) {
        this.openVolume(now);
      }
    }
    // `snapshotFlow { stack.phase == Phase.Rest && !stack.armed }.first { it }` and
    // then `if (seq == opens) toast.show(now(), d.word, "")` (MusicHost.kt:1603-1606):
    // a play open's word waits for the stack to come to rest, and only the word
    // of the last open is shown.
    if (this.qpWord !== null && stack.phase === Phase.Rest && !stack.armed) {
      const w = this.qpWord;
      const s = this.qpWordSeq;
      this.qpWord = null;
      if (s === this.qpOpens) {
        this.toast.show(now, w, '');
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'qp word toast: %{public}s', w);
      }
    }
    // `LaunchedEffect(stack) { snapshotFlow { stack.armed }.collect { if (!it) opened = null } }`
    // (MusicHost.kt:2144): the host's handle goes when the stack stops being armed.
    if (this.armedWas !== stack.armed) {
      this.armedWas = stack.armed;
      const oh = this.npOpened;
      hilog.info(DOMAIN, TAG, 'np open armed=%{public}s ready=%{public}s held=%{public}d '
        + 'shown=%{public}d primed=%{public}d', String(stack.armed), String(this.npReady()),
        oh === null ? -1 : now - oh.doneAt, this.npModel.shown.track,
        this.npPrimed === null ? -1 : this.npPrimed);
    }
    // An open that arms and releases inside one frame never trips the edge above
    // (`armed` is false again by the time the pump looks), so a handle the stack has
    // already released is cleared here. A `Pending` one stays: the original keeps it
    // until `armed` changes, and `npReady()` answers true for it either way.
    if (!stack.armed && this.npOpened !== null
      && this.npOpened.state === PlayOpenState.Released) {
      const oh = this.npOpened;
      hilog.info(DOMAIN, TAG, 'np open released ready=%{public}s held=%{public}d shown=%{public}d '
        + 'primed=%{public}d', String(this.npReady()), now - oh.doneAt, this.npModel.shown.track,
        this.npPrimed === null ? -1 : this.npPrimed);
      this.npOpened = null;
    }
    // `LaunchedEffect(npHalfInks, stack) { snapshotFlow { np.revision }.collect { … } }`
    // (MusicHost.kt:2145-2151): a model revision primes the half inks and marks the
    // shown track as primed. The port's `NpHalfInk` holds no ink / time cache, so
    // the `it.prime(now())` half has no counterpart; the `npPrimed` write is ported.
    const npRev = this.npModel.revision;
    if (npRev !== this.npRevWas) {
      this.npRevWas = npRev;
      if (!(stack.moving && !stack.armed)) {
        this.npPrimed = this.npModel.shown.track;
      }
    }
    // `seekLoop` (MusicHost.kt:1441-1449): the hold ticks every frame while it
    // is on, and only then.
    if (this.seekHold.on) {
      this.seekTick(now);
      this.dirty = true;
    }
    // `sheetPush`'s two `withFrameMillis` (MusicHost.kt:1665-1669): if the cut push
    // never started a turn, the sheet it cut is refused.
    if (this.sheetPushCheckAt >= 0 && now - this.sheetPushCheckAt >= PAIR_FRAMES_MS) {
      const over = this.sheetPushOver;
      this.sheetPushCheckAt = -1;
      this.sheetPushOver = null;
      if (stack.turn === null) {
        hilog.info(DOMAIN, TAG, 'sheet push: no turn, refusing the sheet');
        this.sheetRefuse(over);
      }
    }
    // `LaunchedEffect(np, stack)`'s `snapshotFlow { np.shown.track }`
    // (MusicHost.kt:2233-2242): a track that starts while no now-playing page is
    // on screen — or on its way — raises the track toast. The first track the
    // shell ever sees is silent, and a change to "nothing loaded" raises nothing.
    const trackId = tr === null ? null : tr.currentTrack();
    if (trackId !== this.trackWas) {
      this.trackWas = trackId;
      // `LaunchedEffect(np.shown.track) { hud.setTrack(playing, artist, title) }`
      // (MusicHost.kt:505): the volume HUD's model follows the track.
      const hs = this.npShown;
      this.volHud.setTrack(tr !== null && tr.playing(),
        this.npModel.variant ? hs.from : hs.artist, hs.title);
      if (trackId !== null) {
        const first = !this.trackSeen;
        this.trackSeen = true;
        const to = stack.turn === null ? null : stack.turn.to;
        const onNp = (stack.top !== null && isNp(stack.top)) || (to !== null && isNp(to));
        hilog.info(DOMAIN, TAG, 'track change: id=%{public}d first=%{public}s onNp=%{public}s',
          trackId, String(first), String(onNp));
        if (!first && !onNp) {
          const shown = tr === null ? null : tr.shown();
          if (shown !== null) {
            this.trackToast(shown, now);
          }
        }
      }
    }
    // `LaunchedEffect(stack) { snapshotFlow { stack.overlay }.collect { … } }`
    // (MusicHost.kt:2152-2154): an overlay that opens re-places the toast — a
    // sheet pushes it to the top edge. The collector fires on the overlay object
    // changing, so the port compares it with the last one it saw.
    const overNow = stack.overlay;
    if (overNow !== this.overWas) {
      this.overWas = overNow;
      // `LaunchedEffect(stack) { snapshotFlow { stack.overlay }.collect { … } }`
      // (MusicHost.kt:2158-2171): a field run ends when its overlay is no longer
      // the stack's, unless it is only away for an entry — and nothing reopens
      // such a run here, because `fieldReturn` (MusicHost.kt:3221-3244) is not
      // ported.
      const fr = this.fieldRun;
      if (fr !== null) {
        if (overNow === fr.over) {
          fr.entry = false;
          fr.reopen = false;
        } else if (!fr.entry) {
          this.fieldRun = null;
          fr.sheet.dismiss();
          this.offsetSync(fr);
          if (fr.over === this.sheet) {
            this.sheet.back = null;
          }
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'field gone: over=%{public}s',
            String(overNow === null ? 'none' : String(overNow.kind)));
        }
      }
      this.dirty = true;
      if (overNow !== null) {
        const tTop = stack.top;
        const visBefore = this.toast.visible(now);
        const bottomBefore = this.toast.bottom;
        this.toast.opened(overNow.kind, tTop !== null && isNp(tTop), now);
        hilog.info(DOMAIN, TAG, 'toast opened: kind=%{public}d nowPlaying=%{public}s '
          + 'vis=%{public}s bottom=%{public}s>%{public}s', overNow.kind,
          String(tTop !== null && isNp(tTop)), String(visBefore), String(bottomBefore),
          String(this.toast.bottom));
      }
    }
    // `LaunchedEffect(stack) { snapshotFlow { np.lyrics.revision to (fieldRun?.ends?.invoke() == true) }.collect { (_, gone) -> if (gone) fieldEnd() } }`
    // (MusicHost.kt:2172-2174): the run's own `ends` ends it.
    // `LaunchedEffect(over, f, want)` (MusicHost.kt:2666-2673): the sheet asked
    // for its own adjust HUD, and the host opens it once the overlay has landed.
    // `long(e)` (PlayKeys.kt:20-25): the play key has been down for the
    // long-press timeout while tracked, so the held hook runs once and the
    // release no longer hands a media key on.
    if (this.playDownAt !== 0 && now - this.playDownAt >= Tok.input_keyHoldMs) {
      this.playDownAt = 0;
      this.playLonged = true;
      this.openNpKeys();
    }
    const fw = this.fieldRun;
    if (fw !== null && fw.want && fw.over !== null && stack.overlay === fw.over) {
      if (!fw.over.closing && !fw.over.moving(now)) {
        fw.want = false;
        this.sheetOpened(now);
        const opened: boolean = fw.sheet.adjust(now);
        this.dirty = true;
        hilog.info(DOMAIN, TAG, 'field adjust: opened=%{public}s hud=%{public}s',
          String(opened), String(fw.sheet.hud.shown));
      }
    }
    const fe = this.fieldRun;
    if (fe !== null && fe.ends()) {
      this.fieldEnd();
    }
    // `LaunchedEffect(stack) { var seen: FieldRun? = null; snapshotFlow { fieldRun?.let { Triple(it, it.sheet.values(), it.sheet.field()) } }.collect { … } }`
    // (MusicHost.kt:2175-2187): the sheet's values or its live field changed
    // under the same run, so the cells are read again and a HUD the sheet no
    // longer edits is dismissed.
    const fv = this.fieldRun;
    if (fv === null) {
      this.fieldSeen = null;
      this.fieldValues = '';
      this.fieldField = -2;
    } else {
      const vals: string = fv.sheet.values().join('\u0001');
      const fld: number = fv.sheet.field();
      if (fv !== this.fieldSeen) {
        this.fieldSeen = fv;
        this.fieldValues = vals;
        this.fieldField = fld;
      } else if (vals !== this.fieldValues || fld !== this.fieldField) {
        this.fieldValues = vals;
        this.fieldField = fld;
        if (stack.overlay === fv.over) {
          if (fld < 0 && fv.sheet.hud.shown) {
            fv.sheet.hud.dismiss();
          }
          this.fieldSync(fv);
          this.dirty = true;
          hilog.info(DOMAIN, TAG, 'field sync: field=%{public}d live=%{public}s', fld,
            String(fv.live));
        }
      }
    }
    // `ToastStrip`'s frame loop (Toast.kt:333-347): the toast adopts its surface
    // on every frame it is visible, and a moving toast asks for a redraw of its
    // own — the hold is still, so it does not. The fourth argument is the port's
    // top base: the system status bar stays visible over this window (the
    // original hides it), so a top toast rests under it instead of on y=0.
    const box = this.pageScale;
    const toast = this.toast;
    if (box !== null && toast.visible(now)) {
      const tTop = stack.top;
      const over = stack.overlay;
      toast.frame(toastPlace(over === null ? null : over.kind, over !== null && over.closing,
        tTop !== null && isNp(tTop)), toastSurface(box, box.navOn), now,
        this.geo === null ? 0 : this.geo.statusBars.top);
      if (toast.moving(now)) {
        this.dirty = true;
      }
    }
    // `onLong = { at.number >= 0 && !src.hud.hiding && src.number(at.number) }`
    // (MusicHost.kt:2832): the HUD takes the press before the arbiter does, so
    // the host keeps the deadline itself.
    const fr = this.fieldRun;
    if (this.fieldOwns && !this.fieldHoldFired && this.fieldDownNumber >= 0 && fr !== null
      && fr.sheet.hud.shown && !fr.sheet.hud.hiding
      && now - this.fieldDownAt >= Tok.input_keyHoldMs) {
      this.fieldHoldFired = true;
      this.fieldNumber(fr);
      this.dirty = true;
    }
    const en = this.entry;
    let entryMoving = false;
    if (en !== null && stack.overlay === en.over) {
      if (en.asking) {
        // The dialog's own frame lambda (MusicHost.kt:2769-2774).
        en.dlg.rise(now);
        if (en.dlg.done(now)) {
          this.entryKeep(en);
        }
      }
      entryMoving = en.over.moving(now) || (en.asking && (en.dlg.moving(now) || en.menu.animating(now)))
        || this.toast.moving(now);
    }
    const fh = this.fieldRun;
    const fieldHudMoving: boolean = fh !== null && stack.overlay === this.sheet
      && fh.over === this.sheet && fh.sheet.hud.moving(now);
    const afterSync = now;
    if (afterSync - afterFrame > 80 && this.slowSyncLogs < 20) {
      this.slowSyncLogs++;
      hilog.info(DOMAIN, TAG, 'sync slow: total=%{public}d qp=%{public}d keep=%{public}d idle=%{public}d',
        afterSync - afterFrame, this.dbgQp, this.dbgKeep, this.dbgIdle);
    }
    // 播放中只有「会随时间变化」的画面才需要重绘：Now Playing（进度条/时间/歌词）、
// 首页的 Quickplay 进度、以及屏保。原版 NpPaint 的时间本来按 motion_progress
// (250ms) 刻度取值，所以按同一刻度重绘即可——原来 playing 让所有页面每帧整屏
// 重绘（120Hz 下每秒白画 120 次设置页/歌单/列表），既耗电又抢走手势与转场的帧预算。
    let playFrame = false;
    if (playing) {
      const tick = Math.floor(now / Math.max(1, Tok.motion_progress));
      const timerPage = stack.top === null || (stack.top !== null && isNp(stack.top))
        || this.saverVisible || (this.saver !== null && this.saver.active(now));
      if (timerPage && tick !== this.playTickSeen) {
        this.playTickSeen = tick;
        playFrame = true;
      }
    } else {
      this.playTickSeen = -1;
    }
    const saverShownNow = this.saverVisible || (this.saver !== null && this.saver.active(now));
    // Now Playing 自己的动画（切歌弹簧落位、按压光晕、歌词/封面淡入）必须逐帧
    // 重绘：松手后没有触摸事件再置 dirty，之前只升到 120Hz 却不画，弹簧只画了
    // 第一帧就直接跳到落位，看起来就是硬切。
    const npAnim = stack.top !== null && isNp(stack.top) && this.npModel.animating(now);
    const wantsDraw = this.dirty || stack.moving || playFrame || hubMoving || hubLanded || listMoving
      || arLanded || seMoving || seLanded || npAnim
      || (menu !== null && menu.animating(now))
      || this.qpPress.animating(now) || qpMoving || qpLanded || qpListMoving
      || (stack.overlay === this.sheet && this.menu.animating(now))
      || (stack.overlay === this.rangeOver && this.rangeHud.wakeAt(now) !== null)
      || fieldHudMoving || entryMoving;
    const motionActive = stack.moving || hubMoving || listMoving || seMoving || arMoving
      || (menu !== null && menu.animating(now))
      || this.qpPress.animating(now) || qpMoving || qpListMoving
      || (stack.overlay === this.sheet && this.menu.animating(now))
      || fieldHudMoving || entryMoving || this.gAt !== 0 || saverShownNow || npAnim
      || (stack.top !== null && isNp(stack.top) && this.npModel.slideBusy());
    if (motionActive) {
      this.idleTicks = 0;
      this.setFrameRate(120);
    } else if (this.idleTicks < 1000) {
      this.idleTicks = this.idleTicks + 1;
      // 200ms 宽限（120Hz 下约 24 帧）后降到 60Hz；触摸/新动画立刻升回 120。
      if (this.idleTicks === 24) {
        this.setFrameRate(60);
      }
    }
    if (wantsDraw) {
      this.dirty = false;
      try {
        this.draw(now);
        // The pump draws outside the render pass, so the component has to be told.
        this.ctx.invalidate();
      } catch (e) {
        this.errCount++;
        if (this.errCount <= 3) {
          hilog.error(DOMAIN, TAG, 'DBG draw threw: %{public}s', (e as Error).message);
        }
      }
    } else if (stack.top === null && stack.overlay === null && !stack.moving
      && (menu === null || !menu.animating(now))) {
      // Idle at home with nothing to paint: build at most one missing rest glow
      // mask, so the frame that first lights a row does not pay for it.
      const ink = this.homeInk;
      const geo = this.homeGeo;
      if (ink !== null && geo !== null && menu !== null) {
        warmHomeGlow(ink, menu, geo);
      }
    }
    const total = Date.now() - now;
    // M13-track probe: a frame that painted while a finger was down, and how
    // long the newest sample had been waiting for it.
    if (this.gAt !== 0) {
      this.gFrames = this.gFrames + 1;
      const lag = Date.now() - this.gLastMoveAt;
      if (lag > this.gDrawLag) {
        this.gDrawLag = lag;
      }
    }
    if (total > 20 && this.splitProbe < 40) {
      this.splitProbe = this.splitProbe + 1;
      const top = stack.top;
      hilog.info(DOMAIN, TAG, 'pump split: total=%{public}d frame=%{public}d sync=%{public}d '
        + 'draw=%{public}d glyph=%{public}d paths=%{public}d words=%{public}d shapes=%{public}d '
        + 'fontMs=%{public}d outMs=%{public}d clear=%{public}d paintMs=%{public}d overMs=%{public}d '
        + 'canvasMs=%{public}d invMs=%{public}d warmMs=%{public}d turn=%{public}s top=%{public}d '
        + 'feed=%{public}d stack=%{public}d', total,
        afterFrame - now, afterSync - afterFrame, Date.now() - afterSync, GlyphFaces.built(),
        GlyphFaces.glyphDraws(), GlyphFaces.wordDraws(), wordShapes(),
        GlyphFaces.fontBuildMs(), GlyphFaces.outlineBuildMs(), this.clearMs,
        this.paintMs, this.overMs, this.canvasMs, this.invMs, this.warmMs,
        String(stack.turn !== null), top === null ? -1 : top.entry,
        feedEnd - now, afterFrame - feedEnd);
    }
    if (this.pumpProbe < PUMP_PROBE_FRAMES) {
      this.pumpProbe = this.pumpProbe + 1;
      // `frame` is the VSync timestamp the callback was handed, a monotonic clock
      // that is not the wall clock: the two differ by the constant boot offset.
      hilog.info(DOMAIN, TAG, 'pump: n=%{public}d frame=%{public}d wall=%{public}d cost=%{public}d',
        this.pumpProbe, Math.round(frameTimeInNano / 1000000), now, Date.now() - now);
    }
    if (gap > JANK_MS && this.jankProbe < JANK_PROBE_FRAMES) {
      this.jankProbe = this.jankProbe + 1;
      const top = stack.top;
      hilog.info(DOMAIN, TAG, 'jank: n=%{public}d gap=%{public}d cost=%{public}d turn=%{public}s '
        + 'phase=%{public}s overl=%{public}s vol=%{public}s np=%{public}s entry=%{public}d',
        this.jankProbe, gap, Date.now() - now, String(stack.turn !== null),
        String(stack.phase), String(stack.overlay !== null),
        String(stack.overlay === this.volOverlay), String(top !== null && isNp(top)),
        top === null ? -1 : top.entry);
    }
  }

  /**
   * `draw`: one layer at a time, as the Compose tree does it. The home layer
   * and every page layer are drawn only when they are the top at rest, and a
   * turn is painted by `MoveCanvas` alone — the painter draws both sides itself,
   * so nothing static goes underneath it.
   */
  /**
   * Wake the idle saver (SaverRun.wake, SaverRun.kt:118-151): it must leave the
   * screen, not just lose its flag. `saver.hide` fades the engine out over
   * `Tok.motion_saverFade`; without it `saver.active(now)` stays true (live) and
   * the draw loop keeps painting the saver.
   */
  private wakeSaver(now: number): void {
    this.saverVisible = false;
    this.saverActivityAt = now;
    this.idleLast = now;
    this.idleSpent = false;
    this.saverMainWord = null;
    if (this.saver !== null) {
      this.saver.hide(now);
    }
    this.dirty = true;
  }

  /**
   * `npReturn` (MusicHost.kt:1537-1566) + `returnArmed` (:1534-1539): when
   * `Tok.settings_npReturn` seconds pass with no touch/key on a resting page
   * other than Now Playing (and no search field, sheet, field run, or stack
   * gesture in the way), open Now Playing; the next input re-arms it.
   */
  private syncNpReturn(now: number): void {
    const stack = this.stack;
    const tr = this.transport;
    if (stack === null || tr === null || this.idleSpent || this.idleFinger || this.idleKeys.size > 0) {
      return;
    }
    const top = stack.top;
    if (top !== null && isNp(top)) {
      return;
    }
    if (tr.state().track === null || stack.phase !== Phase.Rest || stack.backing || stack.armed
      || stack.taken || stack.overlay !== null || this.fieldRun !== null) {
      return;
    }
    if (top !== null) {
      if (top.page.kind === MusicPage.SEARCH) {
        return;
      }
      if (top.page.kind === MusicPage.PICTURES) {
        // 相册是鸿蒙专属的沉浸浏览页，不跟着音乐页一起空闲跳回正在播放。
        return;
      }
      const hub = this.hubModelOf(top);
      if (hub !== null) {
        const sq = hub.search();
        if (sq !== null && sq.open) {
          return;
        }
      }
    }
    if (this.homeBusy(now)) {
      return;
    }
    const ms = Math.max(1000, Tok.settings_npReturn * 1000);
    if (now - this.idleLast < ms) {
      return;
    }
    this.idleSpent = true;
    this.idleReturnedAt = now;
    hilog.info(DOMAIN, TAG, 'idle return: go np idle=%{public}d top=%{public}d',
      now - this.idleLast, top === null ? -1 : top.entry);
    this.goNp(true);
  }

  /**
   * M23: a click on the media card / live island arrives as a want with
   * `openNp=1`; jump from wherever the app restored to Now Playing.
   */
  private syncOpenNpAsk(now: number): void {
    const ask: number = AppStorage.get<number>('openNpAsk') ?? 0;
    if (ask !== this.openNpAskSeen) {
      this.openNpAskSeen = ask;
      this.openNpAskAt = now;
    }
    if (this.openNpAskAt <= 0) {
      return;
    }
    if (now - this.openNpAskAt > 2500) {
      this.openNpAskAt = 0;
      return;
    }
    const stack = this.stack;
    const tr = this.transport;
    if (stack === null || tr === null) {
      return;
    }
    const top = stack.top;
    if (top !== null && top.page.kind === MusicPage.PICTURES) {
      this.openNpAskAt = 0;
      return;
    }
    if (top !== null && isNp(top)) {
      this.openNpAskAt = 0;
      return;
    }
    if (tr.state().track === null || stack.phase !== Phase.Rest || stack.overlay !== null) {
      return;
    }
    this.openNpAskAt = 0;
    hilog.info(DOMAIN, TAG, 'open np ask: go np top=%{public}d', top === null ? -1 : top.entry);
    this.goNp(true);
  }

  /**
   * The phone saver is hosted over Now Playing, not as an OS-level screensaver.
   * Mirror MusicHost.saverArm: it only starts for a playing, settled NP page
   * after the configured idle interval; leaving that state drops it at once.
   */
  /** Look 单例缓存：只有设置 store 的 revision 变了才重新解析。 */
  private lookNow(): Look {
    const rev = this.lookStore.revision();
    if (this.lookObjCache === null || this.lookRevCache !== rev) {
      this.lookRevCache = rev;
      this.lookObjCache = Look.of(this.lookStore.read());
    }
    return this.lookObjCache;
  }

  /** 充电状态低频采样（500ms）；插拔充电器最多延迟半秒反映到屏保判定。 */
  private pluggedNow(now: number): number {
    if (now - this.saverPlugAt >= 500 || this.saverPlugAt < 0) {
      this.saverPlugAt = now;
      this.saverPlugSample = batteryInfo.pluggedType;
    }
    return this.saverPlugSample;
  }

  private syncIdleSaver(now: number, playing: boolean): void {
    const stack = this.stack;
    const top = stack === null ? null : stack.top;
    const isNowPlaying = top !== null && isNp(top);
    const look = this.lookNow();
    const plugged = this.pluggedNow(now);
    // Launcher.kt:1221 + WindowBars.kt: `Bars(row = look.navBar, scene =
    // saverShown)` — the nav bar goes away while the saver is up; status bar
    // stays hidden always (`Platform.systemBars`).
    WindowBars.apply(look.navBar,
      this.saverVisible || (this.saver !== null && this.saver.active(now)));
    let gate = this.saverGate;
    if (gate === null || this.saverGateLook !== look || this.saverGatePlug !== plugged) {
      this.saverGateLook = look;
      this.saverGatePlug = plugged;
      gate = new SaverGate(look.saver, plugged, 0,
        new KeepOn(look.keepCharge, look.keepPlaying), look.saverBlur, look.saverLyrics);
      this.saverGate = gate;
    }
    // SaverGate.kt: gateArms + keeps(keepOn.charging, keepOn.playing && playing && npTop).
    const kept = charges(look.keepCharge, plugged)
      || (look.keepPlaying && playing && isNowPlaying);
    const allowed = gateArms(gate) && !kept;
    const eligible = isNowPlaying && playing && allowed && stack !== null
      && stack.phase === Phase.Rest && !stack.taken && stack.overlay === null
      && !this.npModel.lyricsShown() && this.seekHold.dir === 0;
    if (!eligible) {
      if (this.saverVisible) {
        this.saverVisible = false;
        this.saverMainWord = null;
        this.saverPendingShow = false;
        if (this.saver !== null) {
          this.saver.hide(now);
        }
        this.dirty = true;
      }
      this.saverTrack = -1;
      return;
    }
    const track = this.npModel.shown.track;
    if (track === null) {
      return;
    }
    if (track !== this.saverTrack) {
      this.saverTrack = track;
      this.saverActivityAt = now;
      this.saverVisible = false;
      this.saverMainWord = null;
    }
    const waitMs = Math.max(1000, Tok.settings_saverStart * 1000);
    if (!this.saverVisible && now - this.saverActivityAt >= waitMs) {
      this.saverVisible = true;
      this.saverStartedAt = now;
      this.saverScene = -1;
      this.saverPendingShow = true;
      hilog.info(DOMAIN, TAG, 'idle saver: shown track=%{public}d idle=%{public}d', track,
        now - this.saverActivityAt);
      this.dirty = true;
    }
    if (this.saverVisible) {
      this.updateSaverScene(now, look.saverLyrics);
    }
  }

  /** Advance the scene engine (SaverScenes.kt's `step`) while it owns the screen. */
  private updateSaverScene(now: number, lyrics: boolean): void {
    if (this.saver === null) {
      // SaverScreen.kt feeds words before the first scene is picked, so the
      // engine is built here (on demand) rather than only inside the draw.
      if (this.saverScale === null) {
        return;
      }
      this.saver = new Saver(this.saverScale);
      this.saver.setPosition(() => this.volPosMs(this.saverNow));
    }
    this.saverNow = now;
    const shown = this.npModel.shownAt(now);
    this.saver.setTrack(shown.title, shown.artist, shown.album);
    const lyr = this.npModel.lyrics;
    const mvDue = lyr.styleNow() === LyricsStyle.Mv && lyr.lyricsOn() && !this.npModel.variant
      && lyr.timed(shown.track, false);
    this.saver.setMv(mvDue, true, now);
    const words = this.saverWords.of(this.npModel.lyrics, shown.track, this.npModel.variant,
      lyrics || mvDue, shown.durationMs);
    if (words !== undefined) {
      this.saver.setWords(words);
    }
    const artPm = this.npArtImg === null ? null : this.npArtImg.pixelMap();
    const artRef = shown.art;
    const artKey = artRef === null ? '' : `${artRef.kind}:${artRef.track}:${artRef.a}:${artRef.b}`;
    const saver = this.saver;
    this.saverSlots.feed(true, shown.track, this.npModel.variant, artKey, 0, artPm,
      saver.slotSide, (s, failed) => {
        if (this.saver !== null) {
          this.saver.setSlot(s, failed);
        }
      });
    this.saver.step(now);
    if (this.saver.active(now)) {
      this.dirty = true;
    }
  }

  /**
   * The idle saver (SaverScreen.kt), opaque over everything the page drew.
   * The engine paints black plus the scene's lanes; nothing of Now Playing
   * shows through, which is what the original's full-screen takeover does.
   */
  private drawNpStatus(canvas: drawing.Canvas, now: number, look: Look): void {
    const s = this.npScale;
    if (s === null) {
      return;
    }
    const tr = this.transport;
    const play: StatusPlay = tr !== null && tr.playing() ? StatusPlay.Playing : StatusPlay.Paused;
    const vol = look.volume === true ? this.volPercent() : -1;
    const state = new StatusState(clockText(now, look.clock), -1, look.percent, play, false, -1, vol);
    const box = npStatus(s);
    const ink = statusInkOf(state, s, box);
    if (ink === null) {
      return;
    }
    const painter = new StatusCanvasPainter(canvas, this.statusBrush, this.statusPen);
    const alpha = npStatusAlpha(this.npModel, now);
    const accent = Accent.color(this.accentHue, this.accentOff);
    statusRow(painter, ink, 0xFFFFFFFF, accent, this.accentOff, alpha);
  }

  private drawIdleSaver(canvas: drawing.Canvas, now: number, s: Scale): void {
    this.saverNow = now;
    if (this.saver === null) {
      this.saver = new Saver(s);
      this.saver.setPosition(() => this.volPosMs(this.saverNow));
    }
    const shown = this.npModel.shownAt(now);
    this.saver.setTrack(shown.title, shown.artist, shown.album);
    this.saver.art = this.npArtImg === null ? null : this.npArtImg.pixelMap();
    if (this.saverPendingShow) {
      this.saverPendingShow = false;
      this.saver.show(now, (shown.track === null ? 7 : shown.track) + 11);
    }
    this.syncSaverBackdrop();
    this.saver.step(now);
    this.saver.draw(canvas, now);
  }

  /** Bakes the saver's blurred artist-photo ground when the photo or blur switch changes. */
  private syncSaverBackdrop(): void {
    const sav = this.saver;
    if (sav === null) {
      return;
    }
    const shown = this.npBackdrop.shown;
    const src: image.PixelMap | null = shown === null ? null : shown.image;
    const look: Look = this.lookNow();
    const key = src === null ? `none|${this.lookStore.revision()}`
      : `${this.npBackdrop.revision}|${look.saverBlur ? 1 : 0}|${this.lookStore.revision()}`;
    if (key === this.saverBgKey) {
      return;
    }
    this.saverBgKey = key;
    sav.rebuildBackdrop(src, look.saverBlur);
  }

  private draw(now: number): void {
    const g0 = Date.now();
    const canvas = this.ctx.canvas;
    this.canvasMs = Date.now() - g0;
    const stack = this.stack;
    if (canvas === undefined || stack === null) {
      return;
    }
    // M4-m probe: the canvas object outlives the frame, so a state the frame
    // mutates without a save — or an unmatched save/restore — would carry its
    // matrix and clip into the next frame, and `clear` honours that clip, so
    // the pixels outside it would keep the previous picture.
    const saveIn = FRAME_GEOM_PROBE ? canvas.getSaveCount() : 0;
    const mat: number[] = FRAME_GEOM_PROBE ? canvas.getTotalMatrix().getAll() : [];
    const clip: number[] = [];
    if (FRAME_GEOM_PROBE) {
      const cb = canvas.getLocalClipBounds();
      clip.push(cb.left, cb.top, cb.right, cb.bottom);
    }
    resetLayers();
    GlyphFaces.resetBuilt();
    try {
      const p0 = Date.now();
      this.paintFrame(canvas, now);
      this.paintMs = Date.now() - p0;
      // `musicHost.EntryHost()` sits under `musicHost.ToastHost(…)`
      // (Launcher.kt:1439-1441), so the refusal toast goes over the entry's
      // own ground, not under it.
      if (this.entryUp()) {
        this.drawEntry(canvas, now);
      }
      // The toast is a layer of its own above everything else (MusicHost.kt:3270).
      // The volume HUD's box (MusicHost.kt:3395) is drawn after it, because
      // `toastOver(Volume)` is false — the toast goes under the HUD — and
      // because the HUD can be up over the home, where `paintFrame` returns
      // before the page's own overlay hooks.
      this.drawToast(canvas, now);
      if (stack.overlay === this.volOverlay) {
        this.drawVolume(canvas, now);
      }
      if (stack.overlay === this.rangeOver) {
        this.drawAdjust(canvas, now);
      }
      if (this.fieldHudUp()) {
        this.drawFieldAdjust(canvas, now);
      }
      this.overMs = Date.now() - p0 - this.paintMs;
      // Dev probe: the painter probe paints the saver over the home page so the
      // scene engine can be photographed without a queue.
      if (this.saverProbe && this.homeScale !== null) {
        if (this.saver === null) {
          this.saver = new Saver(this.homeScale);
          this.saver.setPosition(() => 46000);
          this.saver.setTrack('MIDNIGHT DRIVE WITH A LONG TITLE', 'MIKA ARDEN', 'A THOUSAND ROOMS');
          this.saver.show(now - 2000, 3);
        }
        this.saver.step(now);
        this.saver.draw(canvas, now);
        this.dirty = true;
      }
    } finally {
      if (FRAME_GEOM_PROBE) {
        this.probeFrame(saveIn, canvas.getSaveCount(), mat, clip);
      }
    }
  }

  /** One frame's worth of painting; `draw` wraps it with the save-stack probe. */
  private paintFrame(canvas: drawing.Canvas, now: number): void {
    const stack = this.stack;
    if (stack === null) {
      return;
    }
    const clear0 = Date.now();
    canvas.clear(Ink.BG);
    this.clearMs = Date.now() - clear0;
    const turning = stack.turn !== null && stack.phase !== Phase.Rest;
    if (turning) {
      const box = this.pageScale;
      if (box !== null) {
        canvas.save();
        canvas.translate(box.left, 0);
        clipped(canvas, 0, 0, box.widthPx, box.heightPx, () => {
          this.paint.drawMove(canvas, stack.clock);
        });
        canvas.restore();
      }
      return;
    }
    // 字母索引层是不透明的一层，铺满整屏：不再每帧在其下面重画歌单/专辑页
    // 和封面，直接只画 overlay，减少一帧里的重复工作，转场更跟手。
    if (stack.overlay === this.jump && this.pageScale !== null && this.jumpGridOf() !== null) {
      this.drawJump(canvas, now);
      return;
    }
    const top = stack.top;
    if (top === null) {
      this.drawHome(canvas, now);
      // The overlay is a layer of its own above the page (MusicHost.kt:2612-2637),
      // and the home is a page like any other: a sheet opened from a quickplay
      // tile has to draw over it. Until this slice nothing could open an overlay
      // on the home, so this return used to be the end of the frame.
      if (stack.overlay === this.jump) {
        this.drawJump(canvas, now);
      }
      if (stack.overlay === this.sheet && !this.fieldHudUp()) {
        this.drawSheet(canvas, now);
      }
      return;
    }
    if (isNp(top)) {
      // The transport owns what the page shows, and the pump feeds it into the
      // model (`feedNp`); the page only ticks the model, like the original's
      // layer does (`NowPlayingLayer.kt:157` `m.stepTo(at)`).
      this.npModel.stepTo(now);
      const artGeo = this.npGeo;
      if (artGeo !== null) {
        this.ensureCover(this.npShown.track, artGeo.artSide, false);
        this.warmNpNeighbors(artGeo.artSide);
      }
      // M22-2: the artist photo is Now Playing's backdrop, separate from the cover.
      const npTrack: number | null = this.npShown.track;
      if (npTrack !== null) {
        let npArtist: string = this.npShown.artist;
        if (this.lib !== null) {
          const song = this.lib.song(npTrack);
          if (song !== null) {
            const a: string = song.albumArtist.length > 0 ? song.albumArtist : song.artist;
            if (a.trim().length > 0) {
              npArtist = a;
            }
          }
        }
        this.ensureArtistPhoto(npTrack, npArtist, now);
      }
      if (!this.npLogged) {
        this.npLogged = true;
        const g = this.npGeo;
        hilog.info(DOMAIN, TAG, 'np dbg: shown=[%{public}s|%{public}s|%{public}s] model=[%{public}s|%{public}s] '
          + 'geometry titleY=%{public}d artistY=%{public}d albumY=%{public}d artY=%{public}d side=%{public}d',
          this.npShown.title, this.npShown.artist, this.npShown.album,
          this.npModel.shown.title, this.npModel.shown.artist,
          g === null ? -1 : g.titleY, g === null ? -1 : g.artistY,
          g === null ? -1 : g.albumY, g === null ? -1 : g.artY, g === null ? -1 : g.artSide);
        const ns = this.npScale;
        hilog.info(DOMAIN, TAG, 'np dbg scale: ppu=%{public}d stdPpu=%{public}d w=%{public}d h=%{public}d '
          + 'left=%{public}d widthPx=%{public}d moving=%{public}s',
          ns === null ? -1 : ns.ppu, ns === null ? -1 : ns.stdPpu,
          ns === null ? -1 : ns.w, ns === null ? -1 : ns.h,
          ns === null ? -1 : ns.left, ns === null ? -1 : ns.widthPx,
          String(this.stack !== null && this.stack.moving));
        if (g !== null) {
          const tc = g.textClip;
          hilog.info(DOMAIN, TAG, 'np dbg clip: x0=%{public}d y0=%{public}d x1=%{public}d y1=%{public}d '
            + 'textX64=%{public}d screenH=%{public}d',
            tc.x0, tc.y0, tc.x1, tc.y1, g.textX64, ns === null ? -1 : ns.heightPx);
        }
      }
    }
    const hub = this.hubModelOf(top);
    if (hub !== null) {
      this.syncPlaying(hub);
      this.syncThumbs(hub);
      this.syncArt(hub);
      if (this.restProbe < 3 || (hub.playing.track !== null && this.restProbe < 6)) {
        // Why do horizontal swipes stop switching pivots once now playing has
        // been opened? `HostPan.ok()` needs the stack at rest, no overlay and no
        // gesture edge, so those three are what the probe reports.
        this.restProbe = this.restProbe + 1;
        const st = this.stack;
        const arb = this.arbiter;
        hilog.info(DOMAIN, TAG, 'hub rest state: phase=%{public}s noOverlay=%{public}s edge=%{public}s',
          String(st === null ? -1 : st.phase), String(st === null ? false : st.overlay === null),
          String(arb === null ? -1 : arb.gesture.edge));
      }
    }
    const side = this.sideOf(top);
    if (side === null) {
      return;
    }
    const r0 = Date.now();
    canvas.save();
    canvas.translate(side.scale.left, 0);
    // The layer's own ground canvas (HubLayer.kt:653 and the other layers'):
    // `pageGround(bands, accent)`, which is `ground(1, 0)` — the same pair
    // `restOf` draws for a page at rest inside a turn.
    if (side.paint.grounded()) {
      side.paint.ground(canvas, 1, 0);
    }
    // M18: the artist page borrows the same cover-pixel MV stage as the saver
    // (MusicHost's cover host shares SaverMv/MvPaint): while the Mv lyric style
    // is on and timed lyrics exist, the wall paints as this page's ground.
    if (this.artistModelOf(top) !== null && this.drawArtistMv(canvas, now, side.scale)) {
      this.dirty = true;
    }
    // M22-2: `NpBackdropLayer` — the artist photo (or cover) behind Now Playing.
    if (isNp(top) && this.artistPhoto) {
      const gNp = this.npGeo;
      const swiping = gNp !== null && this.npModel.slideBusy() && !this.npModel.lyricsShown();
      if (swiping && gNp !== null) {
        // C 方案统一切歌转场：背景与卡片共用同一份弹簧位移做交叉淡化和轻微视差。
        const sl = this.npModel.slide;
        const o = this.npModel.slideOffset(now);
        const w = Math.max(1, gNp.s.w);
        let mix = 1;
        if (sl.target !== null) {
          const q = sl.dir > 0 ? o / w : -o / w;
          mix = Math.min(1, Math.max(0, 1 - q));
        }
        const t = Math.min(1, Math.abs(o / w));
        this.npBackdrop.drawSwipe(canvas, now, 0, mix, -o * gNp.p * 0.05, 1.03 + 0.02 * t);
        this.npSwipeBackdrop = true;
      } else {
        if (this.npSwipeBackdrop) {
          this.npBackdrop.snap();
          this.npSwipeBackdrop = false;
        }
        this.npBackdrop.stepTo(now);
        this.npBackdrop.draw(canvas, now, 0);
      }
    }
    side.paint.rest(canvas, now);
    if (isNp(top) && this.drawNowPlayingMv(canvas, now, side.scale)) {
      this.dirty = true;
    }
    // Original Now Playing draws no photo credit line over the backdrop; the
    // source attribution lives only in the Art credits sheet. Showing
    // "source, credit" here was the stray "YouTube" text at the screen bottom.
    const r1 = Date.now();
    const se = this.settingsModelOf(top);
    // sideOf 不再每帧置 null 重建 settingsDrawOf，这里显式确认缓存里的
    // draw 属于当前顶部的 settings model（原来靠每帧重建隐式保证一致）。
    const seDraw = this.settingsDrawOf !== null && this.settingsDrawOf.m === se
      ? this.settingsDrawOf : null;
    const eq = this.eqModelOf(top);
    const eqDrawNow = eq === null ? null : this.eqDrawNow(eq);
    if (se !== null && seDraw !== null) {
      // RowsLayer.kt:252-255: a settings page's bar is the layer's own, which
      // holds while a sheet covers the page.
      this.drawSettingsThumb(canvas, se, seDraw, top.entry, now);
    } else if (eq !== null && eqDrawNow !== null) {
      // So is an EQ page's (EqLayer.kt over RowsLayer.kt:252-255).
      this.drawEqThumb(canvas, eq, eqDrawNow, top.entry, now);
    } else {
      // The bar rides on the page's content (`contentRows`'s `bar()`), but the rest
      // path calls `rest` directly, so it is drawn here while its fade is up.
      const barFade = side.paint.thumbFade(now);
      if (barFade > 0) {
        side.paint.thumb(canvas, barFade);
      }
    }
    this.paint.paintRest(canvas, side.paint.chrome(), now);
    const lookNow = this.lookNow();
    if (isNp(top) && !(this.saverVisible || (this.saver !== null && this.saver.active(now)))) {
      this.drawNpStatus(canvas, now, lookNow);
    }
    if (isNp(top) && this.saver !== null && (this.saverVisible || this.saver.active(now))) {
      // `look.saverBlur`: the saver sits over a blurred page; the canvas has no
      // backdrop blur, so the same page is dimmed under the saver instead.
      if (lookNow.saverBlur) {
        this.statusBrush.setColor({ alpha: 140, red: 0, green: 0, blue: 0 });
        canvas.save();
        canvas.attachBrush(this.statusBrush);
        canvas.drawRect({ left: 0, top: 0, right: canvas.getWidth(), bottom: canvas.getHeight() });
        canvas.detachBrush();
        canvas.restore();
      }
      this.drawIdleSaver(canvas, now, this.saverScale !== null ? this.saverScale : side.scale);
    }
    // The invitation is a hub-body drawing: it belongs on the pages the home
    // menu reaches with an empty library (music hub, playlists, history) — the
    // settings/EQ/artist/album pages must never carry it. Drawing it on every
    // non-NP page painted "select music" over the settings rows and a dead
    // button over them (the press path answers settings first), which read as
    // "the settings page is blocked by a SELECT MUSIC overlay".
    const gkind = top.page.kind;
    if (!isNp(top) && this.lib !== null && this.lib.isEmpty()
      && (gkind === MusicPage.HUB || gkind === MusicPage.PLAYLISTS
        || gkind === MusicPage.HISTORY)) {
      this.drawGuide(canvas, side.scale);
    }
    const r2 = Date.now();
    if (r2 - r0 > 20 && this.pageSplitLogs < 8) {
      this.pageSplitLogs = this.pageSplitLogs + 1;
      hilog.info(DOMAIN, TAG, 'page split: rest=%{public}d chrome=%{public}d paths=%{public}d words=%{public}d',
        r1 - r0, r2 - r1, GlyphFaces.glyphDraws(), GlyphFaces.wordDraws());
    }
    canvas.restore();
    // The overlay is a layer of its own above the page (MusicHost.kt:2612-2637).
    if (stack.overlay === this.jump) {
      this.drawJump(canvas, now);
    }
    if (stack.overlay === this.sheet && !this.fieldHudUp()) {
      this.drawSheet(canvas, now);
    }
  }

  /**
   * M4-m one-shot probe: what the canvas looked like when the frame started and
   * whether the frame left the save stack balanced.
   *
   * The first frame's matrix / clip / depth are the baseline. A frame that
   * starts anywhere else — or that ends deeper or shallower than it started —
   * is a leak, and it reports the first `SAVE_PROBE_MAX` of them. The frames
   * right after a turn lands are reported whether they deviate or not, because
   * that is where the frozen picture is supposed to be replaced.
   */
  private probeFrame(saveIn: number, saveOut: number, mat: number[], clip: number[]): void {
    const st = this.stack;
    const turning = st !== null && st.turn !== null && st.phase !== Phase.Rest;
    const top = st === null || st.top === null ? 'none' : (isNp(st.top) ? 'np' : 'page');
    if (this.saveBase < 0) {
      this.saveBase = saveIn;
      this.baseMat = mat;
      this.baseClip = clip;
      hilog.info(DOMAIN, TAG, 'frame probe base: in=%{public}d out=%{public}d mat=%{public}s clip=%{public}s',
        saveIn, saveOut, mat.join(','), clip.join(','));
      return;
    }
    let bad = saveIn !== this.saveBase || saveOut !== saveIn;
    for (let i = 0; i < mat.length && i < this.baseMat.length; i++) {
      if (mat[i] !== this.baseMat[i]) {
        bad = true;
      }
    }
    for (let i = 0; i < clip.length && i < this.baseClip.length; i++) {
      if (clip[i] !== this.baseClip[i]) {
        bad = true;
      }
    }
    const landed = this.landProbe > 0;
    if (landed) {
      this.landProbe = this.landProbe - 1;
    }
    const watch = this.turnProbe > 0;
    if (watch) {
      this.turnProbe = this.turnProbe - 1;
    }
    if (!bad && !landed && !watch) {
      return;
    }
    if (this.saveProbe >= SAVE_PROBE_MAX) {
      return;
    }
    this.saveProbe = this.saveProbe + 1;
    hilog.info(DOMAIN, TAG, 'frame probe: in=%{public}d out=%{public}d base=%{public}d '
      + 'mat=%{public}s clip=%{public}s turn=%{public}s hasTurn=%{public}s phase=%{public}s '
      + 'moving=%{public}s clock=%{public}d top=%{public}s landed=%{public}s watch=%{public}s '
      + 'layers=%{public}d',
      saveIn, saveOut, this.saveBase, mat.join(','), clip.join(','), String(turning),
      String(st !== null && st.turn !== null), String(st === null ? -1 : st.phase),
      String(st !== null && st.moving), st === null ? -1 : st.clock, top,
      String(landed), String(watch), layersDrawn());
  }

  /**
   * `drawHome`: the peeked panel under `HomeLayer`, or `panFrame`
   * (HomeHost.kt:283-293) while the panel is running.
   */
  private drawHome(canvas: drawing.Canvas, now: number): void {
    const s = this.homeScale;
    const ink = this.homeInk;
    const geo = this.homeGeo;
    const menu = this.homeMenu;
    if (s === null || ink === null || geo === null || menu === null) {
      return;
    }
    canvas.save();
    canvas.translate(s.left, 0);
    const l: QpLayout | null = this.qpLayout;
    const qpInk: QpInk | null = this.qpInk;
    const pan: QpPan = this.qpPan;
    if (l === null || qpInk === null) {
      drawHomeMenu(canvas, this.homeInks, ink, menu, geo, menu.restAt(now, false), null, 0);
      canvas.restore();
      return;
    }
    if (!pan.shown) {
      // HomeHost.kt:810-821: the peeked panel is drawn first and the menu goes on
      // top of it.
      const t0 = Date.now();
      this.drawQpPanel(canvas, l, qpInk, now, 0.0, qpAlpha(0.0, menu.peek(now)), false);
      const t1 = Date.now();
      drawHomeMenu(canvas, this.homeInks, ink, menu, geo, menu.restAt(now, false), null, 0);
      const t2 = Date.now();
      if (t2 - t0 > 20 && this.homeSplitLogs < 8) {
        this.homeSplitLogs = this.homeSplitLogs + 1;
        hilog.info(DOMAIN, TAG, 'home split: panel=%{public}d menu=%{public}d paths=%{public}d '
          + 'wordMs=%{public}d', t1 - t0, t2 - t1, GlyphFaces.glyphDraws(), GlyphFaces.drawnMs());
      }
      canvas.restore();
      return;
    }
    // `panFrame` (HomeHost.kt:283-295): the menu, then — while the panel is still
    // under the ring — the ring and the cut that keeps it from showing through.
    const p: number = pan.at(now);
    const under: boolean = pan.active || !pan.moved(now);
    const qm: HomeLook = qpMenuLook(p);
    this.drawHomeT6(canvas, p, now, new HomeLook(qm.items, qm.sel, qm.selAlpha, qm.sub, 0.0, qm.mark));
    const ring: HomeLook = new HomeLook(0.0, -1, 0.0, 0.0, menu.peek(now), 0.0);
    if (under) {
      this.drawHomeT6(canvas, p, now, ring);
      this.qpRingCut(canvas, l, qpInk, now, p, pan.active, pan.tiles);
    }
    if (pan.front && pan.still) {
      // `qpFront` (Quickplay.kt:692): the panel in front — no transform, no layer.
      this.drawQpPanel(canvas, l, qpInk, now, 1.0, 1.0, pan.active);
    } else {
      this.drawQpPanel(canvas, l, qpInk, now, p, qpAlpha(p, menu.peek(now)), pan.active);
    }
    if (!under) {
      this.drawHomeT6(canvas, p, now, ring);
    }
    canvas.restore();
  }

  /** `homeRingAt(s, homeOff, t, grow)` (HomeHost.kt:264). */
  private homeRingAt(s: Scale, homeOff: number, t: number, grow: number): Edges {
    return projectedBounds(homeRingRect(s, homeOff, false), t6(t, s.stdPpu, s.widthPx), grow);
  }

  /**
   * `qpRingCut` (HomeHost.kt:266-281): inside the ring's own rect the panel is
   * drawn once more, flattened to the bg, so the ring never shows through it;
   * then every tile the window shows is filled with the bg where it meets the
   * ring.
   */
  private qpRingCut(canvas: drawing.Canvas, l: QpLayout, qpInk: QpInk, now: number, t: number,
    active: boolean, tiles: Edges[]): void {
    const s: Scale | null = this.homeScale;
    if (s === null) {
      return;
    }
    const rb: Edges = this.homeRingAt(s, 0, t, CUT_GROW).and(new Edges(0, 0, s.widthPx, s.heightPx));
    if (rb.w <= 0 || rb.h <= 0) {
      return;
    }
    const r: common2D.Rect = drawing.RectUtils.makeLtrb(rb.x0, rb.y0, rb.x1, rb.y1);
    canvas.save();
    canvas.clipRect(r);
    canvas.saveLayer(r, this.qpCut);
    this.drawQpPanel(canvas, l, qpInk, now, t, 1.0, active);
    canvas.restore();
    canvas.restore();
    const pq: M3 = qpProjection(t, l.s.stdPpu);
    let filled: number = 0;
    canvas.attachBrush(this.qpBg);
    for (let i = 0; i < tiles.length; i++) {
      const d: Edges = projectedBounds(tiles[i], pq, 0).and(rb);
      if (d.w > 0 && d.h > 0) {
        canvas.drawRect(drawing.RectUtils.makeLtrb(d.x0, d.y0, d.x1, d.y1));
        filled++;
      }
    }
    canvas.detachBrush();
    if (filled > 0 && now - this.qpCutAt >= 200) {
      this.qpCutAt = now;
      hilog.info(DOMAIN, TAG, 'qp cut: rb=%{public}d,%{public}d,%{public}d,%{public}d filled=%{public}d '
        + 'tiles=%{public}d t=%{public}s', rb.x0, rb.y0, rb.x1, rb.y1, filled, tiles.length,
        t.toFixed(3));
    }
  }

  /** `qpPanel` (Quickplay.kt:638-646) with this shell's art and box answers. */
  private drawQpPanel(canvas: drawing.Canvas, l: QpLayout, qpInk: QpInk, now: number, t: number,
    aq: number, active: boolean): void {
    this.ensureCover(this.npShown.track, l.playSlotSide, true);
    this.syncQpArts();
    const boxes: QpBoxes = this.qpBoxes !== null ? this.qpBoxes : qpBoxes(l);
    drawQuickplayPanel(canvas, l, qpInk, this.qpBrush, this.qpArtImg,
      (kind: number, id: number, side: number): ArtImage | null => {
        const hit: ArtImage | undefined = this.qpArts.get(`${kind}:${id}:${side}`);
        return hit === undefined ? null : hit;
      },
      this.qpPress.look(l.tiles.tiles.length, now), active, boxes,
      // `st.boxed(t.item.art, r.w)` (Quickplay.kt:432): no art ref at all, or a
      // cover that was asked for and refused. A cover still in flight is neither,
      // so the tile keeps its plain fill until the answer lands.
      (i: number, side: number): boolean => {
        const tile: QpTile = l.tiles.tiles[i];
        if (tile.section === QP_PLAYING) {
          return this.qpPlayingRef === null || this.qpArtLost;
        }
        return !this.qpRefs.has(`${tile.kind}:${tile.id}`)
          || this.qpArtFailed.has(`${tile.kind}:${tile.id}:${side}`);
      }, t, aq, this.qpOffOf(l), this.qpWaiting());
  }

  /**
   * `DrawScope.homeT6` (HomeHost.kt:238-245): the menu under the panel's `t6`
   * transform, clipped to the window in the transformed space.
   */
  private drawHomeT6(canvas: drawing.Canvas, t: number, now: number, look: HomeLook): void {
    const s = this.homeScale;
    const ink = this.homeInk;
    const geo = this.homeGeo;
    const menu = this.homeMenu;
    if (s === null || ink === null || geo === null || menu === null) {
      return;
    }
    const m: M3 = t6(t, s.stdPpu, s.widthPx);
    canvas.save();
    const mat: drawing.Matrix = new drawing.Matrix();
    mat.setMatrix([m.a, m.b, m.c, m.d, m.e, m.f, m.g, m.h, m.i]);
    canvas.concatMatrix(mat);
    canvas.clipRect(drawing.RectUtils.makeLtrb(0, 0, s.widthPx, s.heightPx));
    drawHomeMenu(canvas, this.homeInks, ink, menu, geo, menu.restAt(now, false), look, 0);
    canvas.restore();
  }

  // ----------------------------------------------------------------------- ui

  private tapDebug(): void {
    const now = Date.now();
    this.debugTaps = now - this.debugAt > 1200 ? 1 : this.debugTaps + 1;
    this.debugAt = now;
    if (this.debugTaps >= 3) {
      this.debugTaps = 0;
      this.debug = true;
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.debug) {
        Gallery()
      } else {
        Canvas(this.ctx)
          .width('100%')
          .height('100%')
          .backgroundColor('#FF000000')
          .onAreaChange((_o: Area, n: Area) => {
            // M7-ai probe: if the canvas box itself moves, the shift is in the
            // ArkUI layout, not in the kit geometry.
            hilog.info(DOMAIN, TAG, 'canvas area: %{public}s %{public}dx%{public}d',
              JSON.stringify(n.position), Number(n.width), Number(n.height));
          })
          .onReady(() => {
            this.canvasReady = true;
            this.start();
          })
          .onTouch((e: TouchEvent) => {
            this.onShellTouch(e);
          })
        // The gallery's debug entry: three taps in the top-left corner. It used to be
        // 120x120 vp, which on this device is x 0..420 / y 137..420 px — wide enough to
        // swallow the left half of the showing pivot's touch box (`3:106-539@336-493`),
        // so "tap the showing pivot to scroll home" could only be reached on its right
        // half. The column is laid out from the window top, so the status bar (y 0..137)
        // eats the top of its hit rect: 120 vp left 283 px usable, 40 vp only 3 px. 40x80
        // vp leaves x 0..140 / y 137..285 — inside the header band, clear of the pivot strip.
        Column()
          .width(40)
          .height(80)
          .onClick(() => {
            this.tapDebug();
          })
        // `SearchField` (SearchField.kt:94-101): a 1x1, alpha-0 single-line field the
        // IME types into. It can take focus only while the model's field is open
        // (`focusProperties { canFocus = q.open }`), and the host asks for that focus
        // on the frame after the tap, once this attribute has been applied.
        TextInput({ text: this.searchText })
          .id('searchField')
          .width(1)
          .height(1)
          .opacity(0)
          .focusable(this.searchOpen)
          .enterKeyType(EnterKeyType.Done)
          .onChange((v: string) => {
            this.typedSearchField(v);
          })
          .onSubmit((enterKey: EnterKeyType) => {
            this.submitSearchField();
          })
        // `EntryHost`'s `BasicTextField` (MusicHost.kt:2786-2794): a 1x1, alpha-0
        // single-line field the IME types into, live while the run is.
        TextInput({ text: this.entryText })
          .id('entryField')
          .width(1)
          .height(1)
          .opacity(0)
          .focusable(this.entryOpen)
          .type(this.entryType)
          .enterKeyType(EnterKeyType.Done)
          .selectAll(this.entrySelAll)
          .caretPosition(this.entryCaret)
          .onChange((v: string) => {
            this.typedEntryField(v);
          })
          .onSubmit((enterKey: EnterKeyType) => {
            this.submitEntryField();
          })
        if (this.picturesOpen) {
          Stack() {
            GalleryPanel({
              ctrl: this.galleryCtrl,
              swipeBack: Look.of(this.lookStore.read()).gestures,
              onBack: (): void => {
                this.closePictures();
              },
            })
          }
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
          .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.EaseOut }))
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#FF000000')
    .focusable(true)
    .defaultFocus(true)
    .onKeyEvent((e: KeyEvent) => {
      this.onKey(e);
    })
  }
}

/**
 * The engine's playback preference block as the original publishes it before any
 * preference has been written: `Sound`'s own defaults for the last five fields
 * (Sound.kt:23-27 — `Priority.Usb`, `volumeStep` 5, `maxVolume` 100,
 * `powerOnVolume` 0, `balance` 0) over the eleven arguments both
 * `FakeSettings` (kit/fake/.../FakeSettings.kt:23-37) and `FuneClient`
 * (client/.../FuneClient.kt:161) build it with — gapless on, no crossfade, every
 * effect off, `WIDTH_OFF` (100, FakeSettings.kt:102), the system output and no
 * hardware volume.
 *
 * The port has no engine sound state: the host's own block starts from this one
 * (`this.sound`), `settingsInfo()` hands the current block to the catalog so the
 * rows that read `sound` are built, and a pick / `HostRangeRows.set` replaces it
 * in-process — nothing persists it and nothing hands it to the player.
 */
/** `DISCARD_ASK` / `DISCARD` / `KEEP_TEXT` (MusicHost.kt:319-321). */
const DISCARD_ASK: string = 'discard text?';
const DISCARD: string = 'discard';
const KEEP_TEXT: string = 'keep';

const SOUND_DEFAULTS: Sound = new Sound(true, 0, ReplayGain.Off, 0, Crossfeed.Off, 100, Tube.Off,
  Output.SYSTEM, null, null, null);

/**
 * `rows` for `RangeAdjust` (MusicHost.kt:1221): the columns are the ported ones,
 * `pivots()` rebuilds the host's current rows at every call — the original's
 * `SettingsRows.pivots` is a `State`, which is what lets `tap` adopt the level its
 * own write produced — and `set` is the host's write into the `sound` block. The
 * app's settings store (`SettingsRows`) is not ported, so nothing is persisted.
 */
class HostRangeRows implements RangeRows {
  private readonly rows: () => RowPivot<SettingRow>[];
  private readonly write: (key: string, value: string) => void;

  constructor(rows: () => RowPivot<SettingRow>[], write: (key: string, value: string) => void) {
    this.rows = rows;
    this.write = write;
  }

  adjust(row: SettingRow, level: number): SettingAdjust | null {
    return adjustOf(row, level);
  }

  set(key: string, value: string): void {
    this.write(key, value);
  }

  hasEntry(row: SettingRow): boolean {
    return false;
  }

  entry(row: SettingRow, side: number): void {
    hilog.info(DOMAIN, TAG, 'range adjust entry: key=%{public}s side=%{public}d', row.key, side);
  }

  pivots(): RowPivot<SettingRow>[] {
    return this.rows();
  }
}

/**
 * `folderName(uri)` (SettingsActs.kt:159): the uri's last path segment after its
 * last colon, or the whole uri when that is empty. The original reads the
 * segment through Android's `Uri.parse`; `uri.URI.getLastSegment()` answers the
 * same thing — the last decoded segment, null when the path is empty. It is
 * `folderNameOf` here because the catalog's own `folderName` (SettingsModel.kt:
 * 884) names a `SettingsFolder`, not a uri.
 */
function folderNameOf(u: string): string {
  const seg: string | null = new uri.URI(u).getLastSegment();
  if (seg === null) {
    return u;
  }
  const at: number = seg.lastIndexOf(':');
  const name: string = at >= 0 ? seg.substring(at + 1) : seg;
  return name.length > 0 ? name : u;
}

/**
 * `folders(roots)` (SettingsActs.kt:161): the library's roots as the settings
 * page shows them. The display name is the folder's own last path segment; the
 * port's roots are the directories its imported files live in, read back out of
 * the index, so a folder is listed exactly while it still holds a song.
 */
function folders(roots: Root[]): SettingsFolder[] {
  const out: SettingsFolder[] = [];
  for (let i = 0; i < roots.length; i++) {
    out.push(new SettingsFolder(roots[i].uri, folderNameOf(roots[i].uri), roots[i].available));
  }
  return out;
}



