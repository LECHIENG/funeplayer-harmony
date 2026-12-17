// Debug gallery: every ported subsystem rendered on its own tab so it can be
// compared against the original Android app (tokens, curves, glyphs, fonts,
// text, words, shape, motion, NP page, page stack, layer, lyrics, adjust, art,
// feed, live player).
//
// This used to be the @Entry page. It is now a plain component the product
// shell mounts as a debug entry; nothing here was changed when it was moved.
import { Tok } from '../gen/Tok';
import { Boardv1, Boardr1, Boarda105 } from '../gen/TokBoard';
import { tokFit } from '../gen/TokFit';
import { Glyphs, Glyph } from '../gen/Glyphs';
import { Curves } from '../kit/motion/Curves';
import { PageStack, PageKind, Phase, Turn } from '../kit/stack/PageStack';
import { InputGate } from '../kit/stack/InputGate';
// The screens layer, imported for the compile check: kit/api is the type
// vocabulary the whole layer is written against, MusicPage is the `P` of
// `PageStack<P>`, Paging is the window over a listing, and the host files are
// the first leaf logic ported out of `kit/screens/host`. Nothing here is
// wired to the UI yet.
import { Kind, Listing, Page as ApiPage, Row as ApiRow } from '../kit/api/Library';
import { Output as ApiOutput } from '../kit/api/Engine';
import {
  MusicPage, PageModel, PageModels, PushFrom, Anchor as PageAnchor,
} from '../kit/screens/music/MusicPage';
import { Paging } from '../kit/screens/music/Paging';
import { accentShown, deleteExits } from '../kit/screens/host/DeleteExits';
import { npKeyWords } from '../kit/screens/host/NpKeys';
// The kit public pieces the screens are built on. Imported only so the ArkTS
// compiler checks them; nothing here is instantiated yet.
import { LitRow, PressSlot, PressSlots } from '../kit/PressSlots';
import { Layout, RowLines, StatusBox, StatusLine, npStatus, pageStatus, pen64, pen64Px,
  penCeil, penFloor, penPx, statusLine } from '../kit/Layout';
import { RingSpot, RowKind, RowModel, Rows } from '../kit/Rows';
import { fitPrefix, wrapAt } from '../kit/Wrap';
import { busyDots } from '../kit/BusyDots';
import { Accent } from '../kit/Accent';
import { lookOf } from '../kit/Look';
import { Tiles } from '../kit/Tiles';
import { thumbOf, thumbProps } from '../kit/Thumb';
import { Chrome } from '../kit/Chrome';
import { Toast, toastPlace, toastOver, toastSurface, expOut6Inverse } from '../kit/Toast';
import { navBand } from '../kit/Ground';
import { Play as StatusPlay, StatusState, StatusText, StatusInk, StatusPainter, timeStyle,
  statusRow, drawStatus, outline as statusOutline } from '../kit/Status';
import { SettingMeasure, settingMeasure, splits as settingSplits, valueLines, wideLine,
  titleLines, SettingSize, size as settingSize } from '../kit/SettingRows';
import { dialogPivot, SwipeClose } from '../kit/MenuLayer';
import { Jump, JumpCells, JumpGrid, JumpScroll, jumpScroll, jumpThumb } from '../kit/JumpGrid';
import { Section } from '../kit/Section';
import { FocusTrack, focusAfterScrollFlat, focusAfterScrollTrack, scrollInto } from '../kit/Focus';
import { Menu, MenuForm } from '../kit/Menu';
import { MenuInk, MenuPlan, MenuRow, MenuSlot } from '../kit/MenuInk';
import {
  M3, rad, turn, inverse, camTurn, facing, t6, qpProjection,
  platePose, tiltMatrix, tiltPoint, TiltPose,
} from '../kit/proj/Proj';
import { FONT_FILES, Role, Roles, Weight, Case, cased, textPx } from '../kit/Fonts';
import { Grapheme } from '../kit/text/Grapheme';
import {
  Bidi,
  DIRECTION_DEFAULT_LEFT_TO_RIGHT,
  DIRECTION_LEFT_TO_RIGHT,
  DIRECTION_RIGHT_TO_LEFT
} from '../kit/text/Bidi';
import { word, textWidth, glyphInks, TextFace, Cover, Word } from '../kit/text/Words';
import { GlyphRun, charCount } from '../kit/text/GlyphRun';
import { Metrics } from '../gen/Metrics';
import { Board, BOARDS } from '../gen/TokBoard';
import {
  Leg,
  Overlay,
  OverKind,
  PivotMotion,
  Press,
  Tw,
  jumpIn,
  jumpInMs,
  jumpOut,
  jumpOutMs,
  lerp,
  panelIn,
  panelInMs,
  panelOut,
  panelOutMs,
  pivotAt,
  sheetIn,
  sheetInMs,
  sheetOut,
  sheetOutMs,
} from '../kit/motion/Motion';
import {
  MoveEnds,
  MoveForms,
  MoveKind,
  PageMove,
  Part,
  Prop,
  npInk,
  NpLeave,
  NpForm,
  MorphKind,
} from '../kit/motion/PageMove';
import { VariantMotion, Dir } from '../kit/motion/VariantMotion';
import { NpLayout, NpRect, NpRingPlace, NP_RINGS, NP_HEART, ringHalo } from '../kit/np/NpLayout';
import { Scale, Nav } from '../kit/Fonts';
import {
  Anchor, LibraryState, NpQueueRead, NpReadKey, NpShown, PhoneRepeat, PhoneTrack, PlayerState,
  Repeat, Row as TrackRow,
} from '../kit/np/Track';
import { NowPlayingModel } from '../kit/np/NowPlayingModel';
import { npFrame, npTimes } from '../kit/np/NpPaint';
import { Inks, Ink, NpInks, NpMeasure, npPage } from '../kit/np/NpDraw';
import { NpBackdrop, NpPicture, npBackdropDraw } from '../kit/np/NpBackdrop';
import { NpTouch, NpOnAct, NpOnSeek, NoArtHold } from '../kit/np/NpLayer';
import { Arbiter, Swipes, Tap, Pan } from '../kit/touch/Arbiter';
import { Swipe } from '../kit/touch/Gesture';
import { NpHalf, npFlat, npHalf } from '../kit/np/NpSplit';
import { NP_ACT_NAMES } from '../kit/np/NowPlayingModel';
import { LyricRows, LyricTable } from '../kit/np/LyricTable';
import {
  LyricsInk, lyricAt, lyricPlain, lyricPlainBar, npLyricColumn, npLyricPlain,
} from '../kit/np/LyricsDraw';
import {
  LYRIC_VIEW_BLANK, LYRIC_VIEW_COLUMN, LYRIC_VIEW_PLAIN, LyricView,
} from '../kit/np/LyricsModel';
// `fx` is already a local string-formatting helper in this file, so the fixed-
// point one is imported under a different name.
import { fx as fxOf } from '../kit/Fonts';
import {
  AdjustHud, AdjustInk, OffsetSheet, adjustHud,
} from '../kit/np/AdjustHud';
import { OffsetEdit } from '../kit/np/OffsetEdit';
import { bottomBandFor } from '../kit/np/NpInput';
import { decodeArt, sampleOf } from '../kit/art/Art';
import {
  FeedFavorites, FeedPlayer, FeedSource, FeedToast, NpFeedView, PhoneSession, Play, QueueSource,
  QueueView, SheetResult, playOf, queueRows, npAct, npQueueRead, npSkip, nextRepeat, nextPhoneRepeat,
} from '../kit/np/NpFeed';
import { LivePlayer } from '../kit/play/Live';
import { measureHomeInk, drawHomeMenu } from '../kit/home/HomeDraw';
import { HomeGeo, HomeMenu, HomeRest, HomeItemRest, HomeEntry } from '../kit/home/Home';
import { Scroll as ScrollPhysics, Velocity as ScrollVelocity, Kind as ScrollKind, Edge as ScrollEdge } from '../kit/touch/Scroll';
import type { Track as ScrollTrack } from '../kit/touch/Scroll';
import { savedMusic, musicSaved, MusicEntry as SavedEntry } from '../kit/screens/host/MusicModels';
import { HubMap as HubIndex, hubMap as buildHubMap, letterOf as hubLetterOf } from '../kit/screens/music/hub/HubMap';
import { MusicSet, SearchSet, hubLineOf, hubPick as hubPickOf } from '../kit/screens/music/hub/HubSet';
import { HubState } from '../kit/screens/music/hub/HubState';
import { HubModel } from '../kit/screens/music/hub/HubModel';
import { fitPath as hubFitPath, labelPath as hubLabelPath } from '../kit/screens/music/hub/Folders';
import { common2D, drawing } from '@kit.ArkGraphics2D';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { LocalLibrary } from '../kit/library/LocalLibrary';

const V1 = new Boardv1();
const R1 = new Boardr1();
const A105 = new Boarda105();
const PPU = 3;
// Reference design space: the a105 reference device the probes lay out their
// reference figures against. The real window is read from AppStorage (winW /
// winH); these remain only as the design-space the fit formula divides by, and
// as the fallback when the window geometry has not been published yet.
const REF_W = 1080;
const REF_H = 2160;

// Home probe: the rows measured from real text and drawn through HomeDraw.
// The press glow is intentionally idle (rest.glow = null), which is the
// original's no-glow branch; the glow raster is exercised by HomeTextGlow.
const HOME_KEYS: string[][] = [
  ['Music', 'Library'],
  ['Albums', 'Browse by album'],
  ['Artists', 'Browse by artist'],
  ['Playlists', 'Your mixes'],
  ['History', 'Recently played'],
  ['Queue', 'Up next'],
  ['Settings', 'Preferences'],
  ['About', 'funeplayer'],
];
const HOME_NOTES = 'homeInk (TextMeasurer shaper) + homeMenu (DrawScope) ported 1:1. glow raster ready, idle at rest.';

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

class ProbeTrack implements ScrollTrack {
  readonly canMove: boolean = true;

  by(delta: number): number {
    return delta;
  }

  atEnd(_forward: boolean): boolean {
    return false;
  }
}

class Spec {
  readonly name: string;
  readonly role: Role;

  constructor(name: string, role: Role) {
    this.name = name;
    this.role = role;
  }
}

const SPECS: Spec[] = [
  new Spec('hubHeader', Roles.hubHeader),
  new Spec('pageHeader', Roles.pageHeader),
  new Spec('albumHeader', Roles.albumHeader),
  new Spec('homeItem', Roles.homeItem),
  new Spec('pivotActive', Roles.pivotActive),
  new Spec('pivotInactive', Roles.pivotInactive),
  new Spec('listPrimary', Roles.listPrimary),
  new Spec('listSecondary', Roles.listSecondary),
  new Spec('listSong', Roles.listSong),
  new Spec('npTitle', Roles.npTitle),
  new Spec('npArtist', Roles.npArtist),
  new Spec('time', Roles.time),
];

class CurveRow {
  readonly name: string;
  readonly pts: number[];

  constructor(name: string, at: (t: number) => number) {
    this.name = name;
    this.pts = [];
    for (let i = 0; i <= 64; i++) {
      this.pts.push(at(i / 64));
    }
  }
}

const CURVES: CurveRow[] = [
  new CurveRow('linear', (t: number): number => Curves.linear.at(t)),
  new CurveRow('expOut6', (t: number): number => Curves.expOut6.at(t)),
  new CurveRow('expIn6', (t: number): number => Curves.expIn6.at(t)),
  new CurveRow('expIn1', (t: number): number => Curves.expIn1.at(t)),
  new CurveRow('expOut1', (t: number): number => Curves.expOut1.at(t)),
  new CurveRow('expIn15', (t: number): number => Curves.expIn15.at(t)),
  new CurveRow('decel', (t: number): number => Curves.decel.at(t)),
  new CurveRow('strip', (t: number): number => Curves.strip.at(t)),
  new CurveRow('sine', (t: number): number => Curves.sine.at(t)),
  new CurveRow('pop', (t: number): number => Curves.pop.at(t)),
  new CurveRow('bezierPop', (t: number): number => Curves.bezierPop.at(t)),
  new CurveRow('easeIn', (t: number): number => Curves.easeIn.at(t)),
  new CurveRow('easeOut', (t: number): number => Curves.easeOut.at(t)),
  new CurveRow('powOut17', (t: number): number => Curves.powOut17.at(t)),
  new CurveRow('cubicOut', (t: number): number => Curves.cubicOut.at(t)),
  new CurveRow('smoothStep', (t: number): number => Curves.smoothStep.at(t)),
  new CurveRow('powOut15', (t: number): number => Curves.powOut15.at(t)),
  new CurveRow('quartOut', (t: number): number => Curves.quartOut.at(t)),
  new CurveRow('powIn15', (t: number): number => Curves.powIn15.at(t)),
];

const BASE_NAMES: string[] = ['default-LTR', 'LTR', 'RTL'];
const BASE_DIRS: number[] = [
  DIRECTION_DEFAULT_LEFT_TO_RIGHT,
  DIRECTION_LEFT_TO_RIGHT,
  DIRECTION_RIGHT_TO_LEFT
];

/** Samples mirroring tools/gen/BidiRef.java, so the page can be eyeballed. */
const TEXT_SAMPLES: string[] = [
  'abc',
  'abc \u05D0\u05D1\u05D2',
  '\u05D0 123 \u05D1',
  'a\u202Eb\u202C',
  '(\u05D0\u05D1)',
  '1\u0660\u0661',
  '\uD83D\uDE00\u05D0'
];

class TextRow {
  readonly text: string;
  readonly hex: string;
  readonly clusters: string;
  readonly lines: string[];

  constructor(text: string) {
    this.text = text;
    const codes: string[] = [];
    for (let i = 0; i < text.length; i++) {
      codes.push(text.charCodeAt(i).toString(16).toUpperCase().padStart(4, '0'));
    }
    this.hex = codes.join(' ');
    this.clusters = `${new Grapheme(text).all().length - 1} cluster(s)`;
    this.lines = [];
    for (let b = 0; b < BASE_DIRS.length; b++) {
      const bidi = new Bidi(text, BASE_DIRS[b]);
      const levels: string[] = [];
      for (let i = 0; i < text.length; i++) {
        levels.push(bidi.getLevelAt(i).toString());
      }
      this.lines.push(`${BASE_NAMES[b]}: baseLTR=${bidi.baseIsLeftToRight()} runs=${bidi.getRunCount()} levels=[${levels.join(' ')}]`);
    }
  }
}

const TEXT_ROWS: TextRow[] = TEXT_SAMPLES.map((t: string): TextRow => new TextRow(t));

/** Samples mirroring tools/gen/WordsRef.java, so the engine output can be eyeballed. */
const WORD_SAMPLES: string[] = [
  'Fune Player', '0123', 'AVATAR', '中文测试',
  '한국어', 'a b', 'Mixed 中 text', 'אבג', 'To', 'x',
];

/** One word laid out by the text engine, flattened for display. */
class WordRow {
  readonly text: string;
  readonly summary: string;
  readonly runs: string[];
  readonly ink: string;

  constructor(text: string, style: TextFace, regular: TextFace, cover: Cover | null, hanMinPx: number) {
    this.text = text;
    const w: Word = word(text, Case.Mixed, style, regular, cover, hanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    const width = textWidth(Case.Mixed, style, regular, cover, hanMinPx)(text);
    this.summary = `width=${w.width.toFixed(3)} (textWidth=${width.toFixed(3)}) runs=${w.runs.length}`;
    this.runs = w.runs.map((r) =>
      `[${r.start},${r.end}] file=${r.file} size=${r.size.toFixed(1)} x=${r.x.toFixed(2)} dx=${r.dx.toFixed(2)} dy=${r.dy.toFixed(2)} rtl=${r.rtl} own=${r.own}`);
    this.ink = w.inked
      ? `ink L=${w.inkLeft.toFixed(2)} T=${w.inkTop.toFixed(2)} R=${w.inkRight.toFixed(2)} B=${w.inkBottom.toFixed(2)}`
      : 'ink: none';
  }
}

const WORD_REGULAR = new TextFace(1, 40, 0);
const WORD_BOLD = new TextFace(2, 40, 0.05);
const WORD_COVER: Cover = Cover.ofFile(2);
const WORD_ROWS: WordRow[] = WORD_SAMPLES.map((t: string): WordRow =>
  new WordRow(t, WORD_BOLD, WORD_REGULAR, WORD_COVER, 0));
const WORD_ROWS_NOCOVER: WordRow[] = WORD_SAMPLES.map((t: string): WordRow =>
  new WordRow(t, WORD_REGULAR, WORD_REGULAR, null, 0));

/** glyphInks is exercised here so it is type-checked and reachable at runtime. */
const WORD_INKS: string[] = WORD_SAMPLES.map((t: string): string =>
  `${t}: ${glyphInks(t, Case.Mixed, WORD_REGULAR, 0).length} inked cluster(s)`);

/**
 * Samples that exercise the parts of the shaper a per-code-point model gets
 * wrong: ligatures, the RTL visual order, combining marks and kerning.
 */
const SHAPE_SAMPLES: string[] = [
  'ff', 'fi', 'fl', 'ffi', 'ffl', 'affair', 'fifi', 'fifl', 'Office', 'Fifth',
  'AVATAR', 'To', 'か゚', 'ー゚', '——', 'coffee', 'waffle',
];

/** One shaped sample, showing what the engine does for both directions. */
class ShapeRow {
  readonly text: string;
  readonly lines: string[];

  constructor(text: string) {
    this.text = text;
    this.lines = [];
    // Size 1000 on a 1000-upem font makes the numbers read as font units.
    const run = new GlyphRun(Metrics.FILE_NOTOSANSHANS_DEMILIGHT, 1000, 0);
    const cps: number[] = [];
    for (let i = 0; i < text.length; i++) {
      cps.push(text.codePointAt(i) as number);
      if (charCount(text, i) === 2) {
        i++;
      }
    }
    for (let d = 0; d < 2; d++) {
      const rtl = d === 1;
      const clusters = run.clustersOf(cps, rtl);
      const parts: string[] = [];
      for (let i = 0; i < clusters.length; i++) {
        const c = clusters[i];
        const cp = c.kernCp;
        const name = cp > 0xF0000 ? `lig<${cp - 0xF0000}>` : `U+${cp.toString(16).toUpperCase()}`;
        const span = c.last > c.first ? `${c.first}-${c.last}` : `${c.first}`;
        parts.push(`${name}@${span}:${c.advance}`);
      }
      this.lines.push(`${rtl ? 'RTL' : 'LTR'} adv=${run.advance(text, 0, text.length, rtl).toFixed(1)}  ${parts.join('  ')}`);
    }
  }
}

const SHAPE_ROWS: ShapeRow[] = SHAPE_SAMPLES.map((t: string): ShapeRow => new ShapeRow(t));

// ------------------------------------------------------------------ motion

function fx(v: number): string {
  return Math.fround(v).toFixed(4);
}

/**
 * The parts and props a transition touches, as name tables. `Part[l.part]` would
 * work at runtime but reads a numeric enum member through a string index, which
 * ArkTS rejects; a parallel array keeps the lookup typed.
 */
const PART_NAMES: string[] = [
  'Leave', 'LeaveHeader', 'LeavePivots', 'LeaveGround', 'LeaveWord', 'Content', 'Header', 'Zoom', 'Pivots',
  'Ground', 'Word', 'Look', 'Home', 'Sub', 'Peek', 'Tile', 'NpIn', 'NpOut', 'NpLeave', 'NpEdge', 'NpPeek',
  'NpUnder', 'NpPhoto', 'NpRing', 'NpArtist', 'NpAlbum', 'NpTitle', 'NpRings', 'NpTimeR', 'NpTimeL', 'NpBar',
  'NpShuffle', 'NpNext', 'NpStatus', 'NpUHeader', 'NpURow0', 'NpURow1', 'NpURow2', 'NpURow3', 'NpURows',
  'NpUArtist', 'NpLArtist', 'NpLRow1', 'NpLRows', 'NpLHead', 'NpLPivot', 'NpLName', 'NpLRing0', 'NpLRing1',
  'NpLRing2', 'NpLLabel', 'NpLPress', 'Face', 'HomeTurn',
];

const PROP_NAMES: string[] = ['A', 'S', 'X', 'Y', 'R', 'PX', 'PY'];

/** The sheet / panel / jump looks, sampled across their durations. */
const SHEET_ROWS: string[] = (() => {
  const out: string[] = [];
  for (const e of [0, 60, 120, 200, 300]) {
    const i = sheetIn(e);
    out.push(`sheetIn(${e})  rise=${fx(i.rise)} alpha=${fx(i.alpha)} scrim=${fx(i.scrim)}`);
  }
  const mid = sheetIn(120);
  for (const e of [0, 40, 80, 160]) {
    const o = sheetOut(e, mid);
    out.push(`sheetOut(${e}, from 120)  rise=${fx(o.rise)} alpha=${fx(o.alpha)} scrim=${fx(o.scrim)}`);
  }
  for (const e of [0, 60, 120, 200]) {
    const p = panelIn(e);
    out.push(`panelIn(${e})  dyU=${fx(p.dyU)} alpha=${fx(p.alpha)}`);
  }
  for (const e of [0, 80, 160]) {
    const j = jumpIn(e);
    out.push(`jumpIn(${e})  dyU=${fx(j.dyU)} alpha=${fx(j.alpha)} page=${fx(j.page)}`);
  }
  const jf = jumpIn(120);
  for (const e of [0, 80, 160]) {
    const j = jumpOut(e, jf);
    out.push(`jumpOut(${e}, from 120)  dyU=${fx(j.dyU)} alpha=${fx(j.alpha)} page=${fx(j.page)}`);
  }
  out.push(`lerp(0, 10, 0.25)=${fx(lerp(0, 10, 0.25))}  lerp(-3, 7, 0.5)=${fx(lerp(-3, 7, 0.5))}`);
  for (const e of [0, 100, 200, 400]) {
    const p = pivotAt(e, 1);
    out.push(`pivotAt(${e}, +1)  stripDx=${fx(p.stripDx)} stripA=${fx(p.stripAlpha)} rowsDx=${fx(p.rowsDx)} rowsA=${fx(p.rowsAlpha)} in=${p.rowsIn}`);
  }
  return out;
})();

/** Press driven by a script, sampling the quantised factor the engine draws. */
const PRESS_ROWS: string[] = (() => {
  const out: string[] = [];
  const run = (label: string, script: (p: Press, at: (t: number) => void) => void): void => {
    const p = new Press();
    const lines: string[] = [];
    script(p, (t: number): void => {
      const l = p.at(t);
      lines.push(`t=${t}  factor=${fx(l.factor)} lit=${fx(l.lit)} ring=${fx(l.ring)} framed=${l.framed} held=${p.held} moving=${p.moving(t)} stale=${p.stale(t)}`);
    });
    out.push(label);
    for (const l of lines) {
      out.push('  ' + l);
    }
  };
  run('down@0 tap@80', (p, at): void => {
    p.down(0);
    at(0);
    at(40);
    p.tap(80);
    at(80);
    at(120);
    at(200);
    at(400);
  });
  run('down@0 keyUp@100', (p, at): void => {
    p.down(0);
    at(50);
    p.keyUp(100);
    at(100);
    at(150);
    at(300);
  });
  run('down@0 cancel@100', (p, at): void => {
    p.down(0);
    at(50);
    p.cancel(100);
    at(100);
    at(150);
    at(300);
  });
  run('down@0 hold@100 tap@200', (p, at): void => {
    p.down(0);
    p.hold(100);
    at(100);
    p.tap(200);
    at(200);
    at(320);
  });
  // Tw is the primitive Press drives its scale and glow with.
  const tw = new Tw();
  tw.run(0, 0, 1, 300, Curves.cubicOut);
  out.push(`Tw.run(0, 0, 1, 300, cubicOut)  at(0)=${fx(tw.at(0))} at(150)=${fx(tw.at(150))} at(300)=${fx(tw.at(300))} end=${fx(tw.end())} done(300)=${tw.done(300)}`);
  const leg = new Leg(0, 10, 50, 200, Curves.easeOut);
  out.push(`Leg(0, 10, 50, 200, easeOut)  end=${fx(leg.end)} at(50)=${fx(leg.at(50))} at(150)=${fx(leg.at(150))} at(250)=${fx(leg.at(250))}`);
  return out;
})();

/** PivotMotion in its three modes, at a ppu of 3.5. */
const PIVOT_ROWS: string[] = (() => {
  const out: string[] = [];
  const ppu = 3.5;
  const auto = new PivotMotion();
  auto.begin(1000, 1, 40);
  for (const t of [1016, 1100, 1200, 1400]) {
    out.push(`auto t=${t}  alpha=${fx(auto.alpha(t))} dx=${auto.dx(t, ppu)} active=${auto.active(t)} switching=${auto.switching(t)} entering=${auto.entering(t)} thumbIn=${auto.thumbIn(t)}`);
  }
  const drag = new PivotMotion();
  drag.begin(1000, -1, 20);
  drag.drag(120);
  out.push(`drag t=1066  alpha=${fx(drag.alpha(1066))} dx=${drag.dx(1066, ppu)} active=${drag.active(1066)} dragging=${drag.dragging}`);
  drag.release(1066);
  for (const t of [1082, 1120, 1300]) {
    out.push(`released t=${t}  alpha=${fx(drag.alpha(t))} dx=${drag.dx(t, ppu)} active=${drag.active(t)}`);
  }
  drag.prepare(77);
  out.push(`prepared(77)=${drag.prepared(77)}  prepared(78)=${drag.prepared(78)}`);
  return out;
})();

/** Overlay: open, sample, close, sample — one per OverKind. */
const OVERLAY_ROWS: string[] = (() => {
  const out: string[] = [];
  const kinds: OverKind[] = [OverKind.Sheet, OverKind.Dlg, OverKind.Jump, OverKind.Volume, OverKind.Adjust, OverKind.Keyboard];
  const names: string[] = ['Sheet', 'Dlg', 'Jump', 'Volume', 'Adjust', 'Keyboard'];
  for (let k = 0; k < kinds.length; k++) {
    const o = new Overlay(kinds[k]);
    o.open(0);
    out.push(`${names[k]} open@0  dur=${o.dur()} moving(100)=${o.moving(100)} closing=${o.closing} rev=${o.revision}`);
    const mid = 100;
    const s = o.sheet(mid);
    const m = o.dialog(mid);
    const j = o.jumpLook(mid);
    const p = o.panelLook(mid);
    out.push(`  @${mid}  sheet scrim=${fx(s.scrim)} dy=${fx(s.dy)} a=${fx(s.alpha)}  dlg scrim=${fx(m.scrim)} a=${fx(m.alpha)} s=${fx(m.scale)}  jump dy=${fx(j.dyU)} a=${fx(j.alpha)} page=${fx(j.page)}  panel dy=${fx(p.dyU)} a=${fx(p.alpha)}`);
    o.close(120);
    out.push(`  close@120  dur=${o.dur()} closing=${o.closing} done(120)=${o.done(120)} moving(200)=${o.moving(200)}`);
    const s2 = o.sheet(200);
    const m2 = o.dialog(200);
    const j2 = o.jumpLook(200);
    out.push(`  @200  sheet dy=${fx(s2.dy)} a=${fx(s2.alpha)}  dlg a=${fx(m2.alpha)} s=${fx(m2.scale)}  jump a=${fx(j2.alpha)} page=${fx(j2.page)}`);
    o.rise(400);
    out.push(`  rise@400  risen=${o.risen} riseEnd=${o.riseEnd} done(400)=${o.done(400)}`);
  }
  return out;
})();

/** VariantMotion: the now-playing page's two-step entrance and its reverse. */
const VARIANT_ROWS: string[] = (() => {
  const out: string[] = [];
  out.push(`total(In)=${VariantMotion.total(Dir.In)}  total(Out)=${VariantMotion.total(Dir.Out)}`);
  for (const e of [0, 60, 120, 200, 300, 500]) {
    const f = VariantMotion.frame(Dir.In, e);
    out.push(`In  e=${e}  from=${f.from} alpha=${fx(f.alpha)} scale=${fx(f.scale)} ox=${fx(f.ox)} oy=${fx(f.oy)}`);
  }
  for (const e of [0, 60, 120, 200, 300]) {
    const f = VariantMotion.frame(Dir.Out, e);
    out.push(`Out e=${e}  from=${f.from} alpha=${fx(f.alpha)} scale=${fx(f.scale)}`);
  }
  return out;
})();

/** One row per MoveKind: the legs it builds, and its sampled values. */
class MoveRow {
  readonly kind: string;
  readonly summary: string;
  readonly lines: string[];

  constructor(name: string, kind: MoveKind, e: MoveEnds) {
    this.kind = name;
    const pm = new PageMove();
    pm.start(kind, 0, e, MoveForms.board(BOARDS[2]));
    this.summary = `legs=${pm.legs.length} swapAt=${pm.swapAt} endAt=${pm.endAt} wordEnd=${pm.wordEnd} cut=${pm.cut} live=${pm.live}`;
    this.lines = [];
    // Every leg, so the timing table is visible.
    const groups: string[] = [];
    for (const l of pm.legs) {
      groups.push(`${PART_NAMES[l.part]}.${PROP_NAMES[l.prop]}[${l.delay},${l.delay + l.dur}]`);
    }
    this.lines.push(groups.join('  '));
    // Sample the properties the transition actually animates.
    const seenParts: Part[] = [];
    const seenProps: Prop[] = [];
    for (const l of pm.legs) {
      let dup = false;
      for (let i = 0; i < seenParts.length; i++) {
        if (seenParts[i] === l.part && seenProps[i] === l.prop) {
          dup = true;
        }
      }
      if (!dup) {
        seenParts.push(l.part);
        seenProps.push(l.prop);
      }
    }
    for (const t of [0, 100, 250, 500, 900]) {
      const vals: string[] = [];
      for (let i = 0; i < seenParts.length; i++) {
        vals.push(`${PART_NAMES[seenParts[i]]}.${PROP_NAMES[seenProps[i]]}=${fx(pm.at(seenParts[i], seenProps[i], t))}`);
      }
      this.lines.push(`t=${t}  ${vals.join('  ')}`);
    }
    const moving: string[] = [];
    for (let i = 0; i < seenParts.length; i++) {
      if (pm.moving(seenParts[i], 250)) {
        moving.push(`${PART_NAMES[seenParts[i]]}.${PROP_NAMES[seenProps[i]]}`);
      }
    }
    this.lines.push(`moving@250: ${moving.join(' ') || 'none'}`);
    const heldNames: string[] = [];
    const probes: Part[] = [Part.Content, Part.Header, Part.Pivots, Part.Ground, Part.Word, Part.Leave, Part.NpIn];
    for (const p of probes) {
      if (pm.isHeld(p)) {
        heldNames.push(PART_NAMES[p]);
      }
    }
    this.lines.push(`held: ${heldNames.join(' ') || 'none'}`);
  }
}

/** A MoveEnds with the fields a transition needs to be worth looking at. */
function ends(apply: (e: MoveEnds) => void): MoveEnds {
  const e = new MoveEnds();
  e.pxU = 1.5;
  e.sw = 1.5;
  e.sh = 1.5;
  e.homeU = 1.5;
  e.zoomBase = 0.0;
  e.lheadBase = 0.0;
  apply(e);
  return e;
}

const MOVE_ROWS: MoveRow[] = [
  new MoveRow('T3 push', MoveKind.T3, ends((e: MoveEnds): void => {
  })),
  new MoveRow('T4 pop', MoveKind.T4, ends((e: MoveEnds): void => {
  })),
  new MoveRow('T3 rows', MoveKind.T3, ends((e: MoveEnds): void => {
    e.rows = true;
    e.rowsDx = 40;
    e.grounds = true;
  })),
  new MoveRow('T3 row morph', MoveKind.T3, ends((e: MoveEnds): void => {
    e.morph = true;
    e.morphKind = MorphKind.Row;
    e.morphS0 = 1;
    e.morphS1 = 0.4;
    e.morphX0 = 0;
    e.morphX1 = 30;
    e.morphY0 = 0;
    e.morphY1 = -20;
    e.lhead = true;
    e.lheadBase = 40;
    e.rows = true;
    e.rowsDx = 40;
  })),
  new MoveRow('T3 pivot morph', MoveKind.T3, ends((e: MoveEnds): void => {
    e.morph = true;
    e.morphKind = MorphKind.Pivot;
    e.morphS0 = 1;
    e.morphS1 = 0.5;
    e.morphX0 = 0;
    e.morphX1 = 10;
    e.morphY0 = 0;
    e.morphY1 = -10;
    e.tapX = 20;
    e.tapY = 60;
    e.thumb = true;
    e.grounds = true;
    e.tileS0 = 1;
    e.tileS1 = 0.6;
    e.tileX1 = 5;
    e.tileY1 = 5;
  })),
  new MoveRow('T3 queue', MoveKind.T3, ends((e: MoveEnds): void => {
    e.npQueue = true;
    e.grounds = true;
  })),
  new MoveRow('T3c column', MoveKind.T3c, ends((e: MoveEnds): void => {
    e.grounds = true;
    e.word = true;
  })),
  new MoveRow('T3a art', MoveKind.T3a, ends((e: MoveEnds): void => {
    e.tileS0 = 0.5;
    e.tileS1 = 1;
    e.tileX0 = 10;
    e.tileY0 = 20;
    e.word = true;
  })),
  new MoveRow('T4a art back', MoveKind.T4a, ends((e: MoveEnds): void => {
    e.tileBack = true;
    e.tileS0 = 1;
    e.tileS1 = 0.6;
    e.tileX1 = 10;
    e.tileY1 = 20;
    e.word = true;
  })),
  new MoveRow('T3z zoom', MoveKind.T3z, ends((e: MoveEnds): void => {
    e.grounds = true;
  })),
  new MoveRow('T4z fade', MoveKind.T4z, ends((e: MoveEnds): void => {
    e.grounds = true;
  })),
  new MoveRow('T3m tile', MoveKind.T3m, ends((e: MoveEnds): void => {
    e.grounds = true;
    e.tileS0 = 0.4;
    e.tileS1 = 1;
    e.tileY0 = 30;
    e.word = true;
  })),
  new MoveRow('T4m shrink', MoveKind.T4m, ends((e: MoveEnds): void => {
    e.word = true;
    e.morphS0 = 1;
    e.morphS1 = 0.5;
  })),
  new MoveRow('T2 home open', MoveKind.T2, ends((e: MoveEnds): void => {
    e.word = true;
    e.wordS0 = 1;
    e.wordS1 = 0.5;
    e.wordY1 = 40;
    e.pivots = true;
  })),
  new MoveRow('T2n rows', MoveKind.T2n, ends((e: MoveEnds): void => {
    e.peek0 = 1;
    e.rows = true;
    e.rowsDx = 20;
  })),
  new MoveRow('T2w slide', MoveKind.T2w, ends((e: MoveEnds): void => {
    e.slideX = 240;
    e.peek0 = 0.5;
  })),
  new MoveRow('T4h home back', MoveKind.T4h, ends((e: MoveEnds): void => {
    e.word = true;
    e.wordS0 = 0.5;
    e.wordS1 = 1;
    e.wordY0 = 40;
    e.look = 0.5;
    e.sub = 0.6;
    e.peek1 = 0.4;
    e.pivotX = 30;
    e.leaveRows = true;
  })),
  new MoveRow('T4n', MoveKind.T4n, ends((e: MoveEnds): void => {
    e.peek1 = 0.4;
    e.pivotX = 30;
    e.leaveRows = true;
    e.sub = 0.6;
  })),
  new MoveRow('T4n turn', MoveKind.T4n, ends((e: MoveEnds): void => {
    e.turn = true;
    e.peek1 = 0.4;
  })),
  new MoveRow('T7 now playing', MoveKind.T7, ends((e: MoveEnds): void => {
  })),
  new MoveRow('T7 front', MoveKind.T7, ends((e: MoveEnds): void => {
    e.npForm = NpForm.Front;
  })),
  new MoveRow('T7 album leave', MoveKind.T7, ends((e: MoveEnds): void => {
    e.npLeave = NpLeave.Album;
  })),
  new MoveRow('T7 detail leave', MoveKind.T7, ends((e: MoveEnds): void => {
    e.npLeave = NpLeave.Detail;
  })),
  new MoveRow('T8 leave', MoveKind.T8, ends((e: MoveEnds): void => {
  })),
  new MoveRow('T8 home', MoveKind.T8, ends((e: MoveEnds): void => {
    e.npHome = true;
  })),
  new MoveRow('T8 artist', MoveKind.T8, ends((e: MoveEnds): void => {
    e.npArtist = true;
  })),
  new MoveRow('None', MoveKind.None, ends((e: MoveEnds): void => {
  })),
];

/** Reverse and release are exercised here so the mutation paths are reachable. */
const MOVE_OPS: string[] = (() => {
  const out: string[] = [];
  const rev = new PageMove();
  rev.start(MoveKind.T3, 0, ends((e: MoveEnds): void => {
  }), MoveForms.board(BOARDS[2]));
  const before = rev.legs.length;
  rev.reverse(250);
  out.push(`T3 reverse@250  legs ${before} -> ${rev.legs.length}  reversed=${rev.reversed} endAt=${rev.endAt}`);
  out.push(`  Content.A @250=${fx(rev.at(Part.Content, Prop.A, 250))} @400=${fx(rev.at(Part.Content, Prop.A, 400))}`);
  const rel = new PageMove();
  rel.start(MoveKind.T3, 0, ends((e: MoveEnds): void => {
  }), MoveForms.board(BOARDS[2]));
  const d = rel.release(Part.Content, 250);
  out.push(`T3 release(Content, 250)  shifted by ${d}  endAt=${rel.endAt} held(Content)=${rel.isHeld(Part.Content)}`);
  const words = new PageMove();
  words.start(MoveKind.T2, 0, ends((e: MoveEnds): void => {
    e.word = true;
    e.wordS0 = 1;
    e.wordS1 = 0.5;
  }), MoveForms.board(BOARDS[2]));
  const wd = words.releaseWords(250);
  out.push(`T2 releaseWords(250)  shifted by ${wd}  wordEnd=${words.wordEnd} endAt=${words.endAt}`);
  const np = new PageMove();
  np.start(MoveKind.T7, 0, ends((e: MoveEnds): void => {
  }), MoveForms.board(BOARDS[2]));
  const nd = np.npRelease(250);
  out.push(`T7 npRelease(250)  shifted by ${nd}  endAt=${np.endAt}`);
  out.push(`popAnchor T4=${PageMove.popAnchor(MoveKind.T4, 100, 480, 1.5)} T3=${PageMove.popAnchor(MoveKind.T3, 100, 480, 1.5)}`);
  return out;
})();

function boardLine(label: string, v: number, r: number, a: number): string {
  return `${label}  v1=${v}  r1=${r}  a105=${a}`;
}

/**
 * A `Scale` built the way `Scale.kt` builds one for a phone window: `stdPpu` is
 * the fit of the 240u canvas into the window, and `w`/`stdH` are the logical
 * extents that follow. The NpLayout figures below come from the port, so a
 * Float-handling regression shows up as a wrong number.
 */
function npScale(widthPx: number, heightPx: number, board: Board, nav: Nav, navBottom: number): Scale {
  const stdPpu = Math.min(widthPx / 240, heightPx / V1.canvasH);
  const wPx = Math.min(widthPx, Math.round(240 * stdPpu));
  const stdH = heightPx / stdPpu;
  const navOn = nav === Nav.Buttons && navBottom > 0;
  return new Scale(stdPpu, stdPpu, wPx / stdPpu, stdH, stdH, 0, wPx, heightPx, board, nav, navOn,
    navOn ? (heightPx - navBottom) / stdPpu : stdH, nav !== Nav.Gesture, nav !== Nav.Gesture,
    false, 0, 0, null);
}

function npRect(r: NpRect): string {
  return `R(${r.x0},${r.y0},${r.x1},${r.y1})`;
}

class NpRow {
  readonly name: string;
  readonly lines: string[];

  constructor(name: string, lines: string[]) {
    this.name = name;
    this.lines = lines;
  }
}

/** The wake bands and part rects, as the engine asks for them. */
function npRowsOf(L: NpLayout): string[] {
  const out: string[] = [];
  out.push(`p=${L.p}  backSize=${L.backSize}  backClip=${npRect(L.backClip)}  cx=${L.backCx} cy=${L.backCy}`);
  out.push(`  stroke=${L.backStroke} idle=${L.backStrokeIdle} glyph=${L.backGlyph}  ringHalo(d)=${ringHalo(L.ringD)}`);
  out.push(`text x64=${L.textX64} clip=${npRect(L.textClip)} artistY=${L.artistY} albumY=${L.albumY} fromY=${L.fromY}`);
  out.push(`art side=${L.artSide} x=${L.artX} y=${L.artY} btGlyph=${L.btGlyph} bar=${npRect(L.bar)}`);
  out.push(`  seekBand=${npRect(L.seekBand)}  timeBase=${L.timeBase} x64=${L.timeX64} right64=${L.timeRight64}`);
  out.push(`  wideRight64=${L.timeWideRight64} pair64=${L.timePair64} art64=${L.art64}`);
  out.push(`title y=${L.titleY} nextTracks=${L.nextTracks} nextX64=${L.nextX64} nextLines=${L.nextLines}`);
  out.push(`  titleTopU=${L.titleTopU} titleBottomU=${L.titleBottomU}  ringYU=${L.ringYU}`);
  out.push(`ring d=${L.ringD} cy=${L.ringCy} stroke=${L.ringStroke} focused=${L.ringStrokeFocused} repeatOne=${L.repeatOne}`);
  out.push(`  cxU=${L.ringCxU(0)}/${L.ringCxU(1)}/${L.ringCxU(2)}  cx=${L.ringCx(0)}/${L.ringCx(1)}/${L.ringCx(2)}/${L.ringCx(NP_HEART)}`);
  out.push(`mark x=${L.markX} y=${L.markY} statusClip=${L.statusClip} ringRect=${npRect(L.ringRect)}`);
  const names: string[] = ['Top', 'Text', 'Art', 'Times', 'Title', 'Next', 'Rings'];
  for (let i = 0; i < names.length; i++) {
    const r = L.wakeBands.get(i);
    out.push(`WAKE ${names[i]} ${r === undefined ? '-' : npRect(r)}`);
  }
  const parts: number[] = [
    Part.NpStatus, Part.NpArtist, Part.NpAlbum, Part.NpIn, Part.NpBar, Part.NpTimeL, Part.NpTimeR,
    Part.NpTitle, Part.NpNext, Part.NpShuffle, Part.NpRings,
  ];
  const pnames: string[] = [
    'Status', 'Artist', 'Album', 'In', 'Bar', 'TimeL', 'TimeR', 'Title', 'Next', 'Shuffle', 'Rings',
  ];
  for (let v = 0; v < 2; v++) {
    for (let l = 0; l < 2; l++) {
      const m = L.partRects(v === 1, l === 1);
      const row: string[] = [];
      for (let i = 0; i < parts.length; i++) {
        const r = m.get(parts[i]);
        row.push(`${pnames[i]}=${r === undefined ? '-' : npRect(r)}`);
      }
      out.push(`PART v=${v === 1} l=${l === 1}  ${row.join(' ')}`);
    }
  }
  return out;
}

/** Hit tests on a grid that straddles every band edge. */
function npHitsOf(L: NpLayout): string[] {
  const out: string[] = [];
  const xs: number[] = [0, 10, 31.9, 60, 100, 119.9, 150, 200, 207.4, 240];
  const ys: number[] = [0, 20, 60, 100, 140, 200, 240, 280, 300, 320];
  for (let i = 0; i < xs.length; i++) {
    const x = xs[i];
    const cells: string[] = [];
    for (let j = 0; j < ys.length; j++) {
      const y = ys[j];
      const hit = L.backHit(x, y) ? 'B' : (L.ringHit(x, y, NP_RINGS) >= 0 ? 'R'
        : (L.markHit(x, y) ? 'M' : (L.titleHit(x, y) ? 'T' : (L.artHit(x, y) ? 'A'
          : (L.seekHit(x, y) ? 'S' : '.')))));
      cells.push(hit);
    }
    out.push(`y:${cells.join('')}  x=${x}`);
  }
  out.push(`seekAt x=0/${L.seekAt(0, 200000)} x=half/${L.seekAt(120, 200000)} x=400/${L.seekAt(400, 200000)}`);
  return out;
}

const NP_ROWS: NpRow[] = [
  new NpRow('a105 1080x2160 gesture', npRowsOf(new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0)))),
  new NpRow('a105 1080x2160 buttons', npRowsOf(new NpLayout(npScale(1080, 2160, A105, Nav.Buttons, 126)))),
  new NpRow('v1 720x1280 gesture', npRowsOf(new NpLayout(npScale(720, 1280, V1, Nav.Gesture, 0)))),
  new NpRow('r1 1080x2340 buttons units', npRowsOf(new NpLayout(npScale(1080, 2340, R1, Nav.Buttons, 126), NpRingPlace.Units))),
];

const NP_HIT_ROWS: string[] = npHitsOf(new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0)));

// ------------------------------------------------------------- page probe

/** One state the page probe draws, as a name plus the model inputs behind it. */
class PageState {
  readonly name: string;
  readonly now: number;
  readonly state: PlayerState;
  readonly shown: NpShown;
  readonly phone: PhoneTrack | null;

  constructor(name: string, now: number, state: PlayerState, shown: NpShown,
    phone: PhoneTrack | null = null) {
    this.name = name;
    this.now = now;
    this.state = state;
    this.shown = shown;
    this.phone = phone;
  }
}

/**
 * The states the drawing layer has to get right.
 *
 * Long text exercises the line fitting, the ligature and kerning path in the
 * rasteriser, and CJK the Han rise; `idle` and `pressed` exercise the alpha
 * paths, and `phone` the variant layout.
 */
const PAGE_STATES: PageState[] = (() => {
  const mk = (track: number, dur: number, playing: boolean, noOut: boolean = false): PlayerState =>
    new PlayerState(3, 0, 0, track, playing, new Anchor(0, 1000, 0, playing, dur),
      false, Repeat.Off, null, noOut);
  const long = new NpShown(1, 240000,
    'The Artist With A Very Long Name Indeed',
    'An Album Whose Title Also Runs On And On',
    'A Song Title Long Enough To Need The Marquee',
    'Next Track Title', ['Later One', 'Later Two'], null, 'FROM', 2);
  const short = new NpShown(2, 185000, 'Daft Punk', 'Discovery', 'One More Time',
    'Aerodynamic', ['Veridis Quo'], null, '', 3);
  const cjk = new NpShown(3, 300000, '宇多田ヒカル', 'First Love', 'Automatic',
    'movin\' on without you', [], null, '', 4);
  const out = [
    new PageState('short', 0, mk(2, 185000, true), short),
    new PageState('long', 0, mk(1, 240000, true), long),
    new PageState('cjk', 0, mk(3, 300000, false), cjk),
    new PageState('idle', 20000, mk(2, 185000, true), short),
    new PageState('no output', 0, mk(2, 185000, true, true), short),
    new PageState('phone', 0, mk(2, 185000, true), short,
      new PhoneTrack('app', 'PT', 'PA', 'PB', true, false, 185000, 0, 0, 1, false,
        PhoneRepeat.Off, 2, 3)),
  ];
  return out;
})();

const PAGE_NOTES: string =
  'Reference layout 1080x2160, board a105, gesture nav. Text is rasterised glyph by glyph at the '
  + 'pen positions the verified shaper reports, so what measures and what draws are one layout.';

/** One model, reused across the states; each draw feeds it afresh. */
const PAGE_MODEL: NowPlayingModel = new NowPlayingModel();

// ------------------------------------------------------------ layer probe

/**
 * The layer probe's own model, touch handler and backdrop.
 *
 * Kept apart from PAGE_MODEL because this one is driven by real touch events
 * and so must keep its gesture state between frames, while the page probe
 * re-feeds its model from scratch on every draw.
 */
const LAYER_MODEL: NowPlayingModel = new NowPlayingModel();
const LAYER_BACKDROP: NpBackdrop = new NpBackdrop();
let LAYER_TOUCH: NpTouch | null = null;
let LAYER_HALF: NpHalf | null = null;

/** The last gesture result, shown under the canvas so a tap is visible. */
const LAYER_LOG: string[] = [];

/** Records the action each gesture resolved to. */
class LayerActs implements NpOnAct {
  act(a: number): void {
    LAYER_LOG.push('act ' + NP_ACT_NAMES[a]);
  }
}

/** Records the position each seek drag ended at. */
class LayerSeeks implements NpOnSeek {
  seek(ms: number): void {
    LAYER_LOG.push('seek ' + ms);
  }
}

/**
 * `npPan` over the live player: the artwork drag.
 *
 * The canvas is the whole page fitted to whatever size it got, so the finger's
 * px is divided back into page px before the model's hit tests see it. `begin`
 * is refused on a screen edge and when the page is not at rest — the same two
 * refusals upstream makes before it touches the model.
 */
class PlayerPan implements Pan {
  private readonly p: LivePlayer;
  private readonly k: () => number;
  private readonly edge: () => number;

  constructor(p: LivePlayer, k: () => number, edge: () => number) {
    this.p = p;
    this.k = k;
    this.edge = edge;
  }

  begin(x: number, origin: number, downX: number, downY: number): boolean {
    return this.p.input.panBegin(x, this.edge());
  }

  drag(x: number): void {
    this.p.input.panDrag(x);
  }

  end(s: number): void {
    this.p.input.panEnd(s);
  }

  cancel(): void {
    this.p.input.panCancel();
  }
}

/** `NpOnSeek` over the live player: the seek band's release. */
class PlayerSeeks implements NpOnSeek {
  private readonly p: LivePlayer;

  constructor(p: LivePlayer) {
    this.p = p;
  }

  seek(ms: number): void {
    this.p.seekTo(ms);
  }
}

const LAYER_NOTES: string =
  'The backdrop cross-fades between two covers, and the page responds to real touch: tap a ring, '
  + 'drag the seek band, long-press the title. The action each gesture resolved to is listed below.';

// ----------------------------------------------------------- lyrics probe

/** One state the lyrics probe draws, as a name plus the lyric inputs behind it. */
class LyricsCase {
  readonly name: string;
  /** LRC text, or null for the plain (unsynced) list. */
  readonly lrc: string | null;
  readonly pos: number;

  constructor(name: string, lrc: string | null, pos: number) {
    this.name = name;
    this.lrc = lrc;
    this.pos = pos;
  }
}

/**
 * The lyric states the drawing half has to get right.
 *
 * `synced` is mid-slide, so the column interpolates between two lines; `wrap`
 * forces a long line to break; `rtl` exercises the right-to-left alignment and
 * `plain` the unsynced list with its scrollbar.
 */
const LYRICS_CASES: LyricsCase[] = [
  new LyricsCase('synced', [
    '[00:00.00]One more time',
    '[00:08.00]We\'re going to fly',
    '[00:16.00]Celebrate, celebrate',
    '[00:24.00]Celebrate, don\'t dare to stop',
  ].join('\n'), 16000),
  new LyricsCase('wrap', [
    '[00:00.00]A very long lyric line that certainly has to wrap onto more than one row',
    '[00:10.00]Short',
  ].join('\n'), 10000),
  new LyricsCase('rtl', [
    '[00:00.00]שלום עולם',
    '[00:05.00]אני אוהב אותך',
  ].join('\n'), 6000),
  new LyricsCase('plain', null, 0),
];

/** The plain list the `plain` case shows when there is no LRC at all. */
const LYRICS_PLAIN: string[] = [
  'First plain line',
  'Second plain line, a little longer than the first',
  'Third plain line',
  'Fourth plain line',
  'Fifth plain line',
  'Sixth plain line',
  'Seventh plain line',
  'Eighth plain line',
];

const LYRICS_NOTES: string =
  'Synced lyrics draw as a column: the current line large, the ones after it small. `wrap` breaks a '
  + 'long line, `rtl` right-aligns, `plain` shows the unsynced list and its scrollbar.';

/** The lyrics probe's own model, kept apart so its slide state survives redraws. */
const LYRICS_MODEL: NowPlayingModel = new NowPlayingModel();

// --------------------------------------------------------------- feed probe

/**
 * A fixture library view for the feed probe: the queue listing is a fixed list
 * of rows, so `queueRows` can be driven exactly as the real one would be.
 */
class FeedView implements QueueView {
  private readonly rows: TrackRow[];
  private readonly boom: string;

  constructor(rows: TrackRow[], boom: string = '') {
    this.rows = rows;
    this.boom = boom;
  }

  page(offset: number, count: number): TrackRow[] {
    if (this.boom.length > 0) {
      throw new Error(this.boom);
    }
    const from = Math.min(Math.max(offset, 0), this.rows.length);
    const to = Math.min(Math.max(offset + count, from), this.rows.length);
    const out: TrackRow[] = [];
    for (let i = from; i < to; i++) {
      out.push(this.rows[i]);
    }
    return out;
  }
}

/** The probe's `MusicSource`: one view, and a player that records its calls. */
class FeedLib implements QueueSource, FeedSource {
  readonly player: FeedPlayer;
  readonly favorites: FeedFavorites;
  readonly view: FeedView;

  constructor(rows: TrackRow[], boom: string, player: FeedPlayer, favorites: FeedFavorites) {
    this.view = new FeedView(rows, boom);
    this.player = player;
    this.favorites = favorites;
  }

  viewed(block: (v: QueueView) => TrackRow[]): TrackRow[] {
    return block(this.view);
  }
}

/** A player whose state is fixed and whose calls are collected. */
class FeedPlay implements FeedPlayer {
  readonly calls: string[] = [];
  private readonly s: PlayerState;

  constructor(s: PlayerState) {
    this.s = s;
  }

  state(): PlayerState {
    return this.s;
  }

  toggle(): void {
    this.calls.push('toggle');
  }

  next(): void {
    this.calls.push('next');
  }

  prev(): void {
    this.calls.push('prev');
  }

  shuffle(on: boolean): void {
    this.calls.push(`shuffle=${on}`);
  }

  repeat(mode: Repeat): void {
    this.calls.push(`repeat=${mode}`);
  }
}

/** A favorites store that answers with `has` and toggles to `to`. */
class FeedFav implements FeedFavorites {
  readonly calls: string[] = [];
  private on: boolean;

  constructor(has: boolean) {
    this.on = has;
  }

  has(track: number): boolean {
    this.calls.push(`has=${track}`);
    return this.on;
  }

  toggle(track: number): boolean {
    this.calls.push(`toggle=${track}`);
    this.on = !this.on;
    return this.on;
  }
}

/** Collects toast lines instead of showing them. */
class FeedToasts implements FeedToast {
  readonly lines: string[] = [];

  show(now: number, line: string, title: string): void {
    this.lines.push(`${line}|${title}`);
  }
}

/** A phone session that records what the variant path asks for. */
class FeedPhone implements PhoneSession {
  readonly calls: string[] = [];
  private readonly t: PhoneTrack;

  constructor(t: PhoneTrack) {
    this.t = t;
  }

  track(): PhoneTrack {
    return this.t;
  }

  toggle(): void {
    this.calls.push('toggle');
  }

  skip(d: number): void {
    this.calls.push(`skip=${d}`);
  }

  shuffle(on: boolean): void {
    this.calls.push(`shuffle=${on}`);
  }

  repeat(mode: PhoneRepeat): void {
    this.calls.push(`repeat=${mode}`);
  }
}

/** One feed scenario: the player state, the queue and the action to run. */
class FeedCase {
  readonly name: string;
  readonly index: number;
  readonly next: number;
  readonly repeat: Repeat;
  readonly size: number;
  readonly act: number;
  readonly variant: boolean;

  constructor(name: string, index: number, next: number, repeat: Repeat, size: number,
    act: number, variant: boolean) {
    this.name = name;
    this.index = index;
    this.next = next;
    this.repeat = repeat;
    this.size = size;
    this.act = act;
    this.variant = variant;
  }
}

const FEED_ROWS: TrackRow[] = [];

const FEED_CASES: FeedCase[] = [
  new FeedCase('head next2', 0, 2, Repeat.Off, 8, -1, false),
  new FeedCase('mid next2', 3, 2, Repeat.Off, 8, -1, false),
  new FeedCase('tail wrap', 7, 2, Repeat.All, 8, -1, false),
  new FeedCase('no next', 2, 0, Repeat.Off, 8, -1, false),
  new FeedCase('empty', -1, 2, Repeat.Off, 8, -1, false),
  new FeedCase('shuffle', 1, 2, Repeat.One, 8, 7, false),
  new FeedCase('repeat', 1, 2, Repeat.Off, 8, 8, false),
  new FeedCase('favorite', 1, 2, Repeat.Off, 8, 3, false),
  new FeedCase('phone toggle', 1, 2, Repeat.Off, 8, 9, true),
  new FeedCase('phone repeat', 1, 2, Repeat.Off, 8, 8, true),
];

const FEED_NOTES: string =
  'The queue read pipeline, run for real: `queueRows` pages the fixture listing (with the Repeat.All '
  + 'wrap at the tail), `npQueueRead` lands the result in the model and records how the read ended, '
  + 'then the selected action runs through `npAct`. The line below is the model state afterwards.';

// ------------------------------------------------------------- adjust probe

/** One state the adjust-overlay probe draws. */
class AdjustCase {
  readonly name: string;
  /** The offset the editor shows, in ms. */
  readonly ms: number;
  /** How far into the open / hide animation the frame is, in ms. */
  readonly dt: number;
  readonly hiding: boolean;

  constructor(name: string, ms: number, dt: number, hiding: boolean) {
    this.name = name;
    this.ms = ms;
    this.dt = dt;
    this.hiding = hiding;
  }
}

const ADJUST_CASES: AdjustCase[] = [
  new AdjustCase('open 0', 250, 0, false),
  new AdjustCase('open 60', 250, 60, false),
  new AdjustCase('open 160', 250, 160, false),
  new AdjustCase('settled', 250, 400, false),
  new AdjustCase('limit', 60000, 400, false),
  new AdjustCase('hiding', 250, 40, true),
];

const ADJUST_NOTES: string =
  'The offset editor\'s adjust overlay: a scrim, an exit label, plus/minus icons, the number and '
  + 'the two title lines. `limit` is at the range edge, so both arrows dim; `hiding` is mid-close.';

/** One cover-decode case: a raw file and the side the pipeline is asked for. */
class ArtCase {
  readonly name: string;
  readonly file: string;
  readonly px: number;

  constructor(name: string, file: string, px: number) {
    this.name = name;
    this.file = file;
    this.px = px;
  }
}

const ART_CASES: ArtCase[] = [
  new ArtCase('png 180', 'arttest.png', 180),
  new ArtCase('png 400', 'arttest.png', 400),
  new ArtCase('png 96', 'arttest.png', 96),
  new ArtCase('jpg 180', 'arttest.jpg', 180),
];

const ART_NOTES: string =
  'The cover decode pipeline: the raw bytes are sampled by `sampleOf`, decoded, centre-cropped to a '
  + 'square and scaled to the requested side. The two source files are 640x400, so the square crop '
  + 'takes the middle 400x400 — the white diagonals should cross at the centre of the result.';

/** The probe's own sheet, so its hud survives a tab switch. */
class ProbeEdit implements OffsetEdit {
  shown: number;
  editing: boolean = false;

  constructor(start: number) {
    this.shown = start;
  }

  get shownMs(): number {
    return this.shown;
  }

  get hasEntry(): boolean {
    return true;
  }

  begin(): void {
    this.editing = true;
  }

  step(d: number): void {
    this.shown = Math.min(Math.max(this.shown + d, -OffsetSheet.MAX_MS), OffsetSheet.MAX_MS);
  }

  coarse(d: number): void {
    this.step(d);
  }

  keep(): void {
  }

  restore(): void {
  }

  entry(adjust: boolean): void {
  }

  end(): void {
    this.editing = false;
  }
}

// ----------------------------------------------------------- player probe

/** The transport row: each label maps to a command in `playerCmd`. */
const PLAYER_BUTTONS: string[] = ['play/pause', 'prev', 'next', '-10s', '+10s', 'shuffle',
  'repeat', 'stop'];

/** The repaint period, in ms. 60 Hz is wasteful for a page that mostly idles. */
const PLAYER_FRAME_MS = 100;

const PLAYER_NOTES: string =
  'The whole chain, live: the ported state machine publishes a state, the decoder is driven from it, '
  + 'and the now-playing page is fed the same value — so the clock above is the anchor the page draws '
  + 'and the sound you hear is that file. The status line is the machine\'s own state dump.';

function weightFile(r: Role): number {
  switch (r.weight) {
    case Weight.Light:
      return 0;
    case Weight.SemiLight:
      return 3;
    case Weight.Regular:
      return 1;
    default:
      return 2;
  }
}

@Component
export struct Gallery {
  @State tab: number = 0;
  @State pageCase: number = 0;
  @State layerCase: number = 0;
  @State layerLog: string = '';
  @State lyricsCase: number = 0;
  @State adjustCase: number = 0;
  @State artCase: number = 0;
  @State artInfo: string = '';
  @State feedCase: number = 0;
  @State feedInfo: string = '';
  @State playerInfo: string = '';
  @State playerPos: number = 0;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  // The page probe draws with the `drawing` API, which is what the port's
  // drawing layer takes, so it needs a DrawingRenderingContext rather than the
  // Canvas2D one above.
  private pageCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private layerCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private lyricsCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private adjustCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private artCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private playerCtx: DrawingRenderingContext = new DrawingRenderingContext();
  private homeCtx: DrawingRenderingContext = new DrawingRenderingContext();
  // The live player is created on first show, not in the field initialiser: it
  // needs the ability context, which only exists once the page is attached.
  private live: LivePlayer | null = null;
  private liveTimer: number = -1;
  // The gesture machine, built once per player: `Arbiter` sequences one finger
  // and `NpTouch` turns it into model calls, exactly as NowPlayingLayer.kt does.
  private arbiter: Arbiter | null = null;
  private touch: NpTouch | null = null;
  private swipeActs: Swipes | null = null;
  private playerTapSlot: Tap | null = null;
  private touchX: number = -1;
  private touchY: number = -1;
  // Window geometry published by EntryAbility (px). Bound through AppStorage so
  // a resize / inset refresh re-renders the page; 0 means the value has not been
  // published yet and the draw code falls back to the canvas / measured size.
  @StorageProp('safeTop') safeTop: number = 0;
  @StorageProp('safeBottom') safeBottom: number = 0;
  @StorageProp('winW') winW: number = 0;
  @StorageProp('winH') winH: number = 0;

  build() {
    Column() {
      // The row scrolls sideways: seventeen tabs do not fit a 1280 px window,
      // and the player tab — the one that used to play the bundled stand-in
      // library — sits at the far end.
      Scroll() {
        Row() {
          ForEach(['home', 'tokens', 'curves', 'glyphs', 'fonts', 'text', 'words', 'shape', 'motion', 'np', 'page', 'layer', 'lyrics', 'adjust', 'art', 'feed', 'player'],
            (name: string, i: number) => {
            Text(name)
              .fontSize(13)
              .fontColor(this.tab === i ? Color.White : '#66FFFFFF')
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .onClick(() => {
                this.tab = i;
              })
          }, (name: string) => name)
        }
        .backgroundColor('#FF101010')
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      Scroll() {
        Column() {
          if (this.tab === 0) {
            this.HomeTab()
          } else if (this.tab === 1) {
            this.TokensTab()
          } else if (this.tab === 2) {
            this.CurvesTab()
          } else if (this.tab === 3) {
            this.GlyphsTab()
          } else if (this.tab === 4) {
            this.FontsTab()
          } else if (this.tab === 5) {
            this.TextTab()
          } else if (this.tab === 6) {
            this.WordsTab()
          } else if (this.tab === 7) {
            this.ShapeTab()
          } else if (this.tab === 8) {
            this.MotionTab()
          } else if (this.tab === 9) {
            this.NpTab()
          } else if (this.tab === 10) {
            this.PageTab()
          } else if (this.tab === 11) {
            this.LayerTab()
          } else if (this.tab === 12) {
            this.LyricsTab()
          } else if (this.tab === 13) {
            this.AdjustTab()
          } else if (this.tab === 14) {
            this.ArtTab()
          } else if (this.tab === 15) {
            this.FeedTab()
          } else {
            this.PlayerTab()
          }
        }
        .width('100%')
        .padding(12)
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#FF000000')
    // Consume the window safe area: the tab row and every header / content start
    // below the status bar / island, and the last row clears the gesture bar.
    .padding({ top: this.safeTop, bottom: this.safeBottom })
  }

  /** Real window px from AppStorage, falling back to the canvas / measured size. */
  private surfaceW(measured: number): number {
    return this.winW > 0 ? this.winW : measured;
  }

  private surfaceH(measured: number): number {
    return this.winH > 0 ? this.winH : measured;
  }

  /**
   * Fit the reference design space (REF_W x REF_H) into the real surface,
   * preserving the aspect ratio. The reference board the probes lay out against
   * is unchanged; only the surface it is fitted into comes from the real window.
   */
  private fitK(measuredW: number, measuredH: number): number {
    return Math.min(this.surfaceW(measuredW) / REF_W, this.surfaceH(measuredH) / REF_H);
  }

  /**
   * Probe-canvas ratio for the real window; falls back to the reference design
   * ratio when the window geometry has not been published yet.
   */
  private fitRatio(): number {
    if (this.winW > 0 && this.winH > 0) {
      return this.winW / this.winH;
    }
    return REF_W / REF_H;
  }

  @Builder
  HomeTab() {
    Column({ space: 10 }) {
      Text('Home: measured rows + ring, drawn through HomeDraw').fontSize(15).fontColor(Color.White)
      Canvas(this.homeCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawHome();
        })
      Text(HOME_NOTES).fontSize(10).fontColor('#FFB0B0B0')
      Text(this.scrollProbe()).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Keeps the ported Scroll physics type-checked and reachable at runtime. */
  private scrollProbe(): string {
    const track = new ProbeTrack();
    const s = new ScrollPhysics(ScrollKind.List, 3, 3, 3, track, ScrollEdge.Follow);
    s.begin(100);
    s.drag(60, -200);
    s.release(1000, -600);
    s.step(1016);
    const vel = new ScrollVelocity(100);
    vel.add(0, 0);
    vel.add(16, 10);
    const saved = savedMusic(new SavedEntry(1, MusicPage.hub()), 0, null, []);
    const back = musicSaved(saved);
    const hub: HubIndex = buildHubMap([0, 0, 1, 1, 2], 2, []);
    const hubInfo = ` hub=${hub.count}r${hub.cols}c lead=${hub.lead} l1=${hubLetterOf(hub.at(1, 0))}`;
    const set = new MusicSet();
    const line = hubLineOf(new SearchSet('q'), 0, false, 0, 3, 0, 1);
    const pick = hubPickOf(set, 0);
    const setInfo = ` pivots=${set.pivots().length} grid=${set.grid()} pick=${pick} line="${line}"`;
    const crumb = hubFitPath(hubLabelPath(['a', 'b', 'c']), 6000, '...', (t: string) => t.length * 1000);
    const hs = new HubState(set);
    const hm = new HubModel(1, MusicPage.hub(), hs);
    hm.cols = 2;
    const pn0 = hs.panes[0];
    pn0.sections = [0, 0, 1];
    pn0.whole = [];
    pn0.map = buildHubMap([0, 0, 1], 2, hm.set().lead(0, hm.atRoot()));
    const act = hm.act(0, 0, 0, false);
    const tg = hm.target(0, 0, 0);
    const hmMap = hm.pane().map;
    const hmInfo = ` hm=${hmMap === null ? -1 : hmMap.count} act=${act.kind}`
      + ` tg=${tg === null ? '-' : tg.title} line="${hm.line(0)}"`;
    return `scroll travel(16)=${s.travel(16).toFixed(5)} keep(16)=${s.keep(16).toFixed(5)} vel=${vel.perS().toFixed(1)} saved=${back === null ? 0 : back.entry.entry}${hubInfo}${setInfo} crumb="${crumb}"${hmInfo}`;
  }

  /** Draws the home menu at rest: every row lit, no press glow. */
  private drawHome(): void {
    const canvas = this.homeCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const s = npScale(w, h, A105, Nav.Gesture, 0);
    const keys: HomeEntry[] = [];
    for (let i = 0; i < HOME_KEYS.length; i++) {
      keys.push(new HomeRow(HOME_KEYS[i][0], HOME_KEYS[i][1]));
    }
    const ink = measureHomeInk(s, keys);
    const geo = new HomeGeo(s, keys.length);
    const menu = new HomeMenu(keys.length);
    const items: HomeItemRest[] = keys.map(() => new HomeItemRest(1, 1, 1, 1, 1, null));
    const rest = new HomeRest(items, 1, 0);
    const pageInks = new Inks(Ink.WHITE);
    const k = this.fitK(w, h);
    canvas.save();
    canvas.scale(k, k);
    drawHomeMenu(canvas, pageInks, ink, menu, geo, rest, null, 0);
    canvas.restore();
  }

  @Builder
  TokensTab() {
    Column({ space: 4 }) {
      Text('Tok (shared, ap80 reference)').fontSize(15).fontColor(Color.White)
      Text(`canvasW=${Tok.canvasW}u  tracking=${Tok.tracking}u  trackingHeader=${Tok.trackingHeader}u`)
        .fontSize(11).fontColor('#FFB0B0B0')
      Text(`capHeight=${Tok.capHeight}em  xHeight=${Tok.xHeight}em  fontHanEm=${Tok.fontHanEm}  fontHanRise=${Tok.fontHanRise}em`)
        .fontSize(11).fontColor('#FFB0B0B0')
      Text(`decel=(${Tok.motion_decel_x1},${Tok.motion_decel_y1},${Tok.motion_decel_x2},${Tok.motion_decel_y2})  strip=(${Tok.motion_strip_x1},${Tok.motion_strip_y1},${Tok.motion_strip_x2},${Tok.motion_strip_y2})`)
        .fontSize(11).fontColor('#FFB0B0B0')
      Text(`touchSlop=${Tok.touchSlop}u  keyHoldMs=${Tok.input_keyHoldMs}ms  statusTop=${Tok.statusTop}  statusHeight=${Tok.statusHeight}  navH=${Tok.navH}`)
        .fontSize(11).fontColor('#FFB0B0B0')

      Text('Boards').fontSize(15).fontColor(Color.White).margin({ top: 12 })
      Text(boardLine('u', V1.u, R1.u, A105.u)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('canvasH', V1.canvasH, R1.canvasH, A105.canvasH)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('minTextPx', V1.minTextPx, R1.minTextPx, A105.minTextPx)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('minStemPx', V1.minStemPx, R1.minStemPx, A105.minStemPx)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('textCoverGamma', V1.textCoverGamma, R1.textCoverGamma, A105.textCoverGamma)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('pivotTop', V1.pivotTop, R1.pivotTop, A105.pivotTop)).fontSize(11).fontColor('#FFB0B0B0')
      Text(boardLine('npRingY', V1.npRingY, R1.npRingY, A105.npRingY)).fontSize(11).fontColor('#FFB0B0B0')
      Text(`mipPan v1=${V1.mipPan} r1=${R1.mipPan} a105=${A105.mipPan}  backdropRows v1=${V1.backdropRows} r1=${R1.backdropRows} a105=${A105.backdropRows}`)
        .fontSize(11).fontColor('#FFB0B0B0')

      Text('TokFit.at(h, ppu)').fontSize(15).fontColor(Color.White).margin({ top: 12 })
      ForEach([320, 360, 400, 426.66669, 480], (h: number) => {
        Text(this.fitLine(h)).fontSize(11).fontColor('#FFB0B0B0')
      }, (h: number) => h.toString())
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private fitLine(h: number): string {
    const b = tokFit(h, PPU);
    return `h=${h} ppu=${PPU} -> canvasH=${b.canvasH.toFixed(4)} pivotTop=${b.pivotTop.toFixed(4)} minTextPx=${b.minTextPx.toFixed(3)}`;
  }

  @Builder
  CurvesTab() {
    Column({ space: 10 }) {
      ForEach(CURVES, (c: CurveRow) => {
        Column({ space: 2 }) {
          Text(`${c.name}  at(0.5)=${c.pts[32].toFixed(6)}  at(1)=${c.pts[64].toFixed(6)}`)
            .fontSize(11).fontColor('#FFB0B0B0')
          Canvas(this.ctx)
            .width('100%')
            .height(56)
            .backgroundColor('#FF181818')
            .onReady(() => {
              this.drawCurve(c);
            })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (c: CurveRow) => c.name)
    }
    .width('100%')
  }

  private drawCurve(c: CurveRow): void {
    const w = this.ctx.width;
    const h = this.ctx.height;
    const pad = 4;
    this.ctx.clearRect(0, 0, w, h);
    this.ctx.strokeStyle = '#FF333333';
    this.ctx.lineWidth = 1;
    this.ctx.beginPath();
    this.ctx.moveTo(pad, h - pad);
    this.ctx.lineTo(w - pad, h - pad);
    this.ctx.lineTo(w - pad, pad);
    this.ctx.stroke();
    this.ctx.strokeStyle = '#FFFFFFFF';
    this.ctx.lineWidth = 1.5;
    this.ctx.beginPath();
    for (let i = 0; i < c.pts.length; i++) {
      const x = pad + (w - pad * 2) * (i / (c.pts.length - 1));
      const y = h - pad - (h - pad * 2) * c.pts[i];
      if (i === 0) {
        this.ctx.moveTo(x, y);
      } else {
        this.ctx.lineTo(x, y);
      }
    }
    this.ctx.stroke();
  }

  @Builder
  GlyphsTab() {
    Column({ space: 6 }) {
      Text(`box=${Glyphs.box}  stroke=${Glyphs.stroke}  count=${Glyphs.all.length}`)
        .fontSize(13).fontColor(Color.White)
      ForEach(Glyphs.all, (g: Glyph) => {
        Text(`${g.name}  fill=${g.fill}  ${g.path}`)
          .fontSize(10).fontColor('#FFB0B0B0')
      }, (g: Glyph) => g.name)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  FontsTab() {
    Column({ space: 10 }) {
      Text('Font files').fontSize(15).fontColor(Color.White)
      ForEach(FONT_FILES, (f: string) => {
        Text(f).fontSize(11).fontColor('#FFB0B0B0')
      }, (f: string) => f)

      Text(`Role specimens (ppu=${PPU}, v1 board)`).fontSize(15).fontColor(Color.White).margin({ top: 10 })
      ForEach(SPECS, (s: Spec) => {
        Column({ space: 2 }) {
          Text(`${s.name}  size=${s.role.size}u  weight=${Weight[s.role.weight]}  px=${textPx(s.role.size, PPU, V1.minTextPx)}  file=${FONT_FILES[weightFile(s.role)]}`)
            .fontSize(10).fontColor('#FF808080')
          Text(cased('Fune Player 0123', s.role.cased))
            .fontSize(Math.max(8, textPx(s.role.size, PPU, V1.minTextPx) / PPU))
            .fontColor(Color.White)
            .opacity(s.role.alpha)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (s: Spec) => s.name)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  TextTab() {
    Column({ space: 10 }) {
      Text('Grapheme clusters and Bidi levels').fontSize(15).fontColor(Color.White)
      ForEach(TEXT_ROWS, (r: TextRow) => {
        Column({ space: 2 }) {
          Text(`${r.text}   ${r.hex}   ${r.clusters}`)
            .fontSize(11).fontColor(Color.White)
          ForEach(r.lines, (line: string) => {
            Text(line).fontSize(10).fontColor('#FFB0B0B0')
          }, (line: string) => line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (r: TextRow) => r.hex)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  WordsTab() {
    Column({ space: 10 }) {
      Text('Words engine: bold 40px, tracking 0.05em, cover fallback').fontSize(15).fontColor(Color.White)
      ForEach(WORD_ROWS, (r: WordRow) => {
        Column({ space: 2 }) {
          Text(`${r.text}   ${r.summary}`).fontSize(11).fontColor(Color.White)
          Text(r.ink).fontSize(10).fontColor('#FFB0B0B0')
          ForEach(r.runs, (line: string) => {
            Text(line).fontSize(10).fontColor('#FF909090')
          }, (line: string) => line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (r: WordRow) => r.text + r.summary)

      Text('Words engine: regular 40px, no fallback').fontSize(15).fontColor(Color.White)
      ForEach(WORD_ROWS_NOCOVER, (r: WordRow) => {
        Text(`${r.text}   ${r.summary}`).fontSize(11).fontColor(Color.White)
      }, (r: WordRow) => r.text + r.summary)

      Text('glyphInks').fontSize(15).fontColor(Color.White)
      ForEach(WORD_INKS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Shows what the shaper does beyond a per-code-point model: ligatures merge
   * sequences into one glyph, an RTL run reverses by grapheme cluster so a mark
   * stays behind its base, and pair kerning splits differently per table.
   */
  @Builder
  ShapeTab() {
    Column({ space: 10 }) {
      Text('Shaping: Noto Sans Hans at 1000px (1px = 1 font unit)').fontSize(15).fontColor(Color.White)
      ForEach(SHAPE_ROWS, (r: ShapeRow) => {
        Column({ space: 2 }) {
          Text(r.text).fontSize(12).fontColor(Color.White)
          ForEach(r.lines, (line: string) => {
            Text(line).fontSize(10).fontColor('#FFB0B0B0')
          }, (line: string) => line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (r: ShapeRow) => r.text)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * The motion engine. Every figure below is computed live from the port, so a
   * regression in Float handling, leg timing or state shows up as a wrong number
   * rather than only as a subtly different animation.
   */
  @Builder
  MotionTab() {
    Column({ space: 10 }) {
      Text('Sheet / panel / jump looks').fontSize(15).fontColor(Color.White)
      Text(`sheetInMs=${sheetInMs()}  sheetOutMs(from mid)=${sheetOutMs(sheetIn(120))}  panelInMs=${panelInMs()}  panelOutMs=${panelOutMs()}`)
        .fontSize(11).fontColor('#FFB0B0B0')
      Text(`jumpInMs=${jumpInMs()}  jumpOutMs=${jumpOutMs()}  npInk pane=${npInk(NpLeave.Pane)} album=${npInk(NpLeave.Album)} detail=${npInk(NpLeave.Detail)}`)
        .fontSize(11).fontColor('#FFB0B0B0')
      ForEach(SHEET_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)

      Text('Press: scripted down / tap / keyUp').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(PRESS_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)

      Text('PivotMotion: begin, auto, drag, release').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(PIVOT_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)

      Text('Overlay: dialog / sheet / jump').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(OVERLAY_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)

      Text('VariantMotion: now-playing in / out').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(VARIANT_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)

      Text('PageMove: one transition per MoveKind').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(MOVE_ROWS, (r: MoveRow) => {
        Column({ space: 2 }) {
          Text(`${r.kind}   ${r.summary}`).fontSize(11).fontColor(Color.White)
          ForEach(r.lines, (line: string) => {
            Text(line).fontSize(10).fontColor('#FFB0B0B0')
          }, (line: string) => line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (r: MoveRow) => r.kind)

      Text('PageMove: reverse / release / npRelease').fontSize(15).fontColor(Color.White).margin({ top: 8 })
      ForEach(MOVE_OPS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * The Now Playing layout. Every figure comes from the port, and the whole
   * module is checked bit-for-bit against the original Kotlin sources compiled
   * unchanged (tools/gen/verify_np.mjs), so the numbers here are the reference
   * values, not an eyeball check.
   */
  @Builder
  NpTab() {
    Column({ space: 10 }) {
      Text('NpLayout: derived geometry').fontSize(15).fontColor(Color.White)
      ForEach(NP_ROWS, (r: NpRow) => {
        Column({ space: 2 }) {
          Text(r.name).fontSize(11).fontColor(Color.White)
          ForEach(r.lines, (line: string) => {
            Text(line).fontSize(9).fontColor('#FFB0B0B0')
          }, (line: string) => line)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }, (r: NpRow) => r.name)

      Text('Hit tests (B back, R ring, M mark, T title, A art, S seek)').fontSize(15)
        .fontColor(Color.White).margin({ top: 8 })
      ForEach(NP_HIT_ROWS, (line: string) => {
        Text(line).fontSize(10).fontColor('#FFB0B0B0')
      }, (line: string) => line)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * The Now Playing page drawn by the port's drawing layer.
   *
   * This is the on-device check for the half of NpPaint.kt that cannot be
   * differentially verified: the look functions feed it numbers that are, and
   * what it does with them is only visible when it is rendered.
   */
  @Builder
  PageTab() {
    Column({ space: 10 }) {
      Text('Now Playing, drawn by the port').fontSize(15).fontColor(Color.White)
      Canvas(this.pageCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawPage();
        })

      Row({ space: 8 }) {
        ForEach(PAGE_STATES, (s: PageState, i: number) => {
          Text(s.name)
            .fontSize(12)
            .fontColor(this.pageCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.pageCase = i;
              this.drawPage();
            })
        }, (s: PageState) => s.name)
      }
      .width('100%')

      Text(PAGE_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Draws the selected page state at the reference 1080x2160 scale. */
  private drawPage(): void {
    const canvas = this.pageCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const s = PAGE_STATES[this.pageCase];
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    const now = s.now;
    const m = PAGE_MODEL;
    m.feedState(s.state);
    m.sync(s.shown, now);
    if (s.phone !== null) {
      m.feedPhone(s.phone);
    }
    const measure = new NpMeasure(g);
    const inks = new NpInks(measure, m);
    const frame = npFrame(m, g, now, false);
    const time = inks.time(now, 0);
    const pageInks = new Inks(Ink.WHITE);
    const accent = new drawing.Brush();
    accent.setColor(0xFF2E9BE6);
    accent.setAntiAlias(true);
    // The reference layout is 1080x2160; fit it into whatever the canvas got.
    const k = this.fitK(w, h);
    canvas.save();
    canvas.scale(k, k);
    npPage(canvas, pageInks, accent, g, frame, inks.shownInk(now), time, null, m.variant);
    canvas.restore();
  }

  /**
   * The layer probe: the backdrop behind the page, and the page itself driven by
   * real touch events through `NpTouch`.
   *
   * This is the on-device check for the two halves of NowPlayingLayer.kt that
   * cannot be differentially verified: how the blurred cover and its cross-fade
   * look, and whether a finger does what the gesture machine says it should.
   */
  @Builder
  LayerTab() {
    Column({ space: 10 }) {
      Text('Backdrop + touch, driven live').fontSize(15).fontColor(Color.White)
      Canvas(this.layerCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawLayer();
        })
        .onTouch((e: TouchEvent) => {
          this.onLayerTouch(e);
        })

      Row({ space: 8 }) {
        ForEach(['cover A', 'cover B', 'cut'], (name: string, i: number) => {
          Text(name)
            .fontSize(12)
            .fontColor(this.layerCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.layerCase = i;
              this.startLayerFade(i);
            })
        }, (name: string) => name)
      }
      .width('100%')

      Text(this.layerLog).fontSize(11).fontColor('#FF9BE6A0')
      Text(LAYER_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Builds the cover the layer probe blurs, as a striped test image. */
  private layerCover(seed: number, w: number, h: number): image.PixelMap {
    const px = new Int32Array(w * h);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const r = (x * 7 + seed * 13) & 0xFF;
        const g = (y * 5 + seed * 29) & 0xFF;
        const b = ((x + y) * 3 + seed * 7) & 0xFF;
        px[y * w + x] = (0xFF << 24) | (r << 16) | (g << 8) | b;
      }
    }
    const buf = new ArrayBuffer(px.length * 4);
    new Int32Array(buf).set(px);
    const size: image.Size = { width: w, height: h };
    const opts: image.InitializationOptions = {
      editable: true,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: size,
      alphaType: image.AlphaType.UNPREMUL,
    };
    return image.createPixelMapSync(buf, opts);
  }

  /** Feeds the layer model and starts the backdrop fade the button asked for. */
  private startLayerFade(which: number): void {
    const now = Date.now();
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    LAYER_MODEL.feedState(new PlayerState(3, 0, 0, 2, true,
      new Anchor(0, 1000, 0, true, 185000), false, Repeat.Off, null, false));
    LAYER_MODEL.sync(new NpShown(2, 185000, 'Daft Punk', 'Discovery', 'One More Time',
      'Aerodynamic', ['Veridis Quo'], null, '', 3), now);
    LAYER_HALF = npFlat(g);
    LAYER_TOUCH = new NpTouch(LAYER_MODEL, [LAYER_HALF], new LayerActs(), new LayerSeeks());
    const p = new NpPicture(this.layerCover(which === 1 ? 7 : 3, 96, 96));
    // `cut` skips the cross-fade; the other two buttons fade from whatever is
    // on screen, which is the path `freeze` exists for.
    LAYER_BACKDROP.set(p, now, which === 2);
    this.drawLayer();
  }

  /** Routes a touch event into `NpTouch`, as the layer's tap target does. */
  private onLayerTouch(e: TouchEvent): void {
    const t = LAYER_TOUCH;
    if (t === null) {
      return;
    }
    const canvas = this.layerCtx.canvas;
    if (canvas === undefined || e.touches.length === 0) {
      return;
    }
    // The canvas shows a 1080x2160 page fitted into whatever size it got, so the
    // event's px has to be scaled back into page px before the hit tests see it.
    const k = this.fitK(canvas.getWidth(), canvas.getHeight());
    const p = e.touches[0];
    const x = p.x / k;
    const y = p.y / k;
    const now = Date.now();
    if (e.type === TouchType.Down) {
      t.press();
      t.at(x, y, now);
    } else if (e.type === TouchType.Move) {
      t.at(x, y, now);
    } else if (e.type === TouchType.Up) {
      t.tap(now);
      while (LAYER_LOG.length > 6) {
        LAYER_LOG.shift();
      }
      this.layerLog = LAYER_LOG.join('  ');
    } else if (e.type === TouchType.Cancel) {
      t.cancel(now);
    }
    this.drawLayer();
  }

  /** Draws the backdrop behind the page, then the page itself. */
  private drawLayer(): void {
    const canvas = this.layerCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    const now = Date.now();
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    const k = this.fitK(w, h);
    canvas.clear(Ink.BG);
    canvas.save();
    canvas.scale(k, k);

    LAYER_BACKDROP.size(1080, 2160);
    LAYER_BACKDROP.stepTo(now);
    npBackdropDraw(canvas, LAYER_BACKDROP.layers(now), 0);

    const m = LAYER_MODEL;
    const measure = new NpMeasure(g);
    const inks = new NpInks(measure, m);
    const frame = npFrame(m, g, now, false);
    const time = inks.time(now, 0);
    const pageInks = new Inks(Ink.WHITE);
    const accent = new drawing.Brush();
    accent.setColor(0xFF2E9BE6);
    accent.setAntiAlias(true);
    npPage(canvas, pageInks, accent, g, frame, inks.shownInk(now), time, null, m.variant);
    canvas.restore();
  }

  /**
   * The lyrics probe: the lyric view the model reports, drawn by the port's
   * lyrics layer.
   *
   * This is the on-device check for the half of LyricsPaint.kt that cannot be
   * differentially verified: how the wrapped rows, the column slide and the
   * plain list's scrollbar actually look.
   */
  @Builder
  LyricsTab() {
    Column({ space: 10 }) {
      Text('Lyrics, drawn by the port').fontSize(15).fontColor(Color.White)
      Canvas(this.lyricsCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawLyrics();
        })

      Row({ space: 8 }) {
        ForEach(LYRICS_CASES, (c: LyricsCase, i: number) => {
          Text(c.name)
            .fontSize(12)
            .fontColor(this.lyricsCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.lyricsCase = i;
              this.drawLyrics();
            })
        }, (c: LyricsCase) => c.name)
      }
      .width('100%')

      Text(LYRICS_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Draws the selected lyric case at the reference 1080x2160 scale. */
  private drawLyrics(): void {
    const canvas = this.lyricsCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const c = LYRICS_CASES[this.lyricsCase];
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    const now = 100000;
    const m = LYRICS_MODEL;
    // Feed the model the same way the layer does: a state, a shown track, then
    // the lyrics, and finally a frame clock that steps the view forward.
    m.feedState(new PlayerState(3, 0, 0, 2, true,
      new Anchor(c.pos * 1000000, 1000, 0, true, 185000), false, Repeat.Off, null, false));
    m.sync(new NpShown(2, 185000, 'Daft Punk', 'Discovery', 'One More Time',
      'Aerodynamic', ['Veridis Quo'], null, '', 3), now);
    const lm = m.lyrics;
    lm.begin(2);
    if (c.lrc !== null) {
      lm.load(2, c.lrc, 0);
    } else {
      // No synced lines: the plain list is what the model falls back to.
      lm.plain = LYRICS_PLAIN;
      lm.pending = false;
    }
    lm.seed(true);
    lm.want = true;
    lm.turn(true, false);
    lm.land(false);

    const t = LyricTable.of(g.s);
    const ink = new LyricsInk(t, g, lm.lines.map((l) => l.text), 'One More Time', 'Aerodynamic',
      lm.plain);
    const plain = lyricPlain(g, t);
    // Step the model a few frames so a slide can be caught mid-flight.
    let frame = now;
    let view = new LyricView(LYRIC_VIEW_BLANK);
    for (let k = 0; k < 4; k++) {
      frame = now + k * 16;
      view = lm.view(frame, lyricAt(m, frame, frame * 1000000));
      if (view.kind === LYRIC_VIEW_PLAIN) {
        lm.plainRows(plain.spec, ink.plain.length);
        lm.plainFade.track(lyricPlainBar(g, plain, lm) !== null, false, frame);
      }
    }

    const k = this.fitK(w, h);
    const brush = new drawing.Brush();
    brush.setColor(Ink.WHITE);
    brush.setAntiAlias(true);
    canvas.save();
    canvas.scale(k, k);
    npHalf(canvas, npFlat(g), () => {
      if (view.kind === LYRIC_VIEW_PLAIN) {
        npLyricPlain(canvas, brush, g, lm, ink, frame, 1);
      } else if (view.kind === LYRIC_VIEW_COLUMN) {
        npLyricColumn(canvas, brush, g,
          LyricRows.column(t, view.from, view.to, view.p, fxOf(g.p), ink.lines, ink.next, ink),
          ink, 1);
      }
    });
    canvas.restore();
  }

  // ------------------------------------------------------------ adjust probe

  @Builder
  AdjustTab() {
    Column({ space: 10 }) {
      Text('Adjust overlay, drawn by the port').fontSize(15).fontColor(Color.White)
      Canvas(this.adjustCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawAdjust();
        })

      Row({ space: 8 }) {
        ForEach(ADJUST_CASES, (c: AdjustCase, i: number) => {
          Text(c.name)
            .fontSize(12)
            .fontColor(this.adjustCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.adjustCase = i;
              this.drawAdjust();
            })
        }, (c: AdjustCase) => c.name)
      }
      .width('100%')

      Text(ADJUST_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** Draws the selected adjust-overlay state at the reference 1080x2160 scale. */
  private drawAdjust(): void {
    const canvas = this.adjustCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const c = ADJUST_CASES[this.adjustCase];
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    // Drive the sheet the way the host does: press the field so the editor
    // opens, then adjust() so the overlay appears.
    const edit = new ProbeEdit(c.ms);
    const sheet = new OffsetSheet(edit);
    sheet.press(0);
    const opened = 100000;
    sheet.adjust(opened);
    if (c.hiding) {
      sheet.hud.hide(opened + 400);
    }
    const now = opened + (c.hiding ? 400 : 0) + c.dt;

    const k = this.fitK(w, h);
    const brush = new drawing.Brush();
    brush.setAntiAlias(true);
    const pen = new drawing.Pen();
    pen.setAntiAlias(true);
    canvas.save();
    canvas.scale(k, k);
    adjustHud(canvas, brush, pen, sheet.hud, g, new AdjustInk(g), now);
    canvas.restore();
  }

  // --------------------------------------------------------------- art probe

  @Builder
  ArtTab() {
    Column({ space: 10 }) {
      Text('Cover decode, drawn by the port').fontSize(15).fontColor(Color.White)
      Canvas(this.artCtx)
        .width('100%')
        .aspectRatio(1)
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.drawArt();
        })

      Row({ space: 8 }) {
        ForEach(ART_CASES, (c: ArtCase, i: number) => {
          Text(c.name)
            .fontSize(12)
            .fontColor(this.artCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.artCase = i;
              this.drawArt();
            })
        }, (c: ArtCase) => c.name)
      }
      .width('100%')

      Text(this.artInfo).fontSize(11).fontColor('#FF9AD0FF')
      Text(ART_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Decodes the selected raw file through the port's pipeline and draws it.
   *
   * The bytes come from `rawfile`, which is where a real cover would come from
   * too (an embedded picture in the audio file's metadata), so this exercises
   * the same `decodeArt` -> `squareArt` path the player uses.
   */
  private drawArt(): void {
    const canvas = this.artCtx.canvas;
    if (canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const c = ART_CASES[this.artCase];
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    ctx.resourceManager.getRawFileContent(c.file).then((data: Uint8Array) => {
      const buf = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
      return decodeArt(buf, c.px);
    }).then((pm: image.PixelMap | null) => {
      if (pm === null) {
        this.artInfo = `${c.file}: decode returned null`;
        return;
      }
      const info = pm.getImageInfoSync();
      this.artInfo = `${c.file} px=${c.px} -> ${info.size.width}x${info.size.height}`;
      const k = Math.min(w / info.size.width, h / info.size.height);
      const dw = info.size.width * k;
      const dh = info.size.height * k;
      const dst: common2D.Rect = {
        left: (w - dw) / 2, top: (h - dh) / 2, right: (w + dw) / 2, bottom: (h + dh) / 2,
      };
      canvas.drawImageRectWithSrc(pm, {
        left: 0, top: 0, right: info.size.width, bottom: info.size.height,
      }, dst, new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
    }).catch((e: Error) => {
      this.artInfo = `${c.file}: ${e.message}`;
    });
  }
  /**
   * The live player: the real state machine, the real decoder, the real page.
   *
   * This is the whole chain end to end — `Player` publishes a state, `AudioSink`
   * drives an `AVPlayer` from it, and `NowPlayingModel` is fed the same value so
   * the page above draws exactly what is sounding. The transport row is the
   * real one: each button calls the machine, and the machine's own answer comes
   * back through the published state, not from a local toggle.
   */
  @Builder
  PlayerTab() {
    Column({ space: 10 }) {
      Text('Live player: state machine -> decoder -> page').fontSize(15).fontColor(Color.White)
      Canvas(this.playerCtx)
        .width('100%')
        .aspectRatio(this.fitRatio())
        .backgroundColor('#FF000000')
        .onReady(() => {
          this.buildTouch();
          this.drawPlayer();
        })
        .onTouch((e: TouchEvent) => {
          this.onPlayerTouch(e);
        })

      Row({ space: 8 }) {
        ForEach(PLAYER_BUTTONS, (name: string, i: number) => {
          Text(name)
            .fontSize(12)
            .fontColor(Color.White)
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .backgroundColor('#FF202020')
            .onClick(() => {
              this.playerCmd(i);
            })
        }, (name: string) => name)
      }
      .width('100%')

      Text(this.playerInfo).fontSize(11).fontColor('#FF9AD0FF')
      Text(PLAYER_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAppear(() => {
      this.startPlayer();
    })
    .onDisAppear(() => {
      this.stopPlayer();
    })
  }

  /** Builds the player on first show and starts its frame timer. */
  private startPlayer(): void {
    if (this.live === null) {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      // The scale is passed in so the player's hit rects (`halves`) live in the
      // same 1080x2160 space this tab draws and arbitrates in; left to itself
      // the player would lay out against the real window and the taps would miss.
      // The library is the imported one: this tab used to play four bundled
      // tones, and the player no longer ships a stand-in library at all.
      this.live = new LivePlayer(ctx, (): number => Date.now(),
        npScale(1080, 2160, A105, Nav.Gesture, 0), new LocalLibrary(ctx));
      this.live.start();
    }
    if (this.liveTimer < 0) {
      this.liveTimer = setInterval(() => {
        this.tickPlayer();
      }, PLAYER_FRAME_MS);
    }
    this.buildTouch();
    this.drawPlayer();
  }

  /**
   * Builds the touch chain for the player page.
   *
   * The order is the original's: `Arbiter` owns the finger and the swipe
   * machine, `NpTouch` decides which half the press landed on and reports an
   * `NpAct`, and `NpInput` (through the host) decides what that act does. The
   * artwork pan is `npPan`: a drag locks the slide, and the release commits the
   * skip only when the library is present.
   */
  private buildTouch(): void {
    const p = this.live;
    const canvas = this.playerCtx.canvas;
    if (p === null || canvas === undefined || this.touch !== null) {
      return;
    }
    const k = this.fitK(canvas.getWidth(), canvas.getHeight());
    // The four flags and the two callbacks are `Launcher.kt`'s music branch,
    // evaluated for this build: no fold (`pivotTop == null`), now playing on
    // top (`npOn`), no arm band on a gesture-nav phone (`reveal == false`), and
    // `look.gestures == false` because this build has no settings page yet, so
    // `npUp == false` as well.
    //
    //   edges  = page.edgeBack && look.gestures      -> false (nav is Gesture)
    //   bottom = reveal || npUp                      -> false
    //   turn   = pivotTop != null || npOn            -> true
    //   acts   = Up when npUp, Left/Right when no pivot -> Left/Right only
    //
    // With `turn` on, a sideways drag turns the machine into a horizontal
    // gesture and `npPan` takes the finger; a flick that resolves without a pan
    // reaches `onSwipe`, which is `musicHost.skip`.
    const swipes = new Swipes();
    swipes.turn = true;
    swipes.edges = false;
    swipes.bottom = false;
    swipes.acts = (s: number): boolean => s === Swipe.Left || s === Swipe.Right;
    swipes.onSwipe = (s: number, e: number): void => {
      p.swipe(s);
      this.drawPlayer();
    };
    swipes.pan = new PlayerPan(p, () => k, (): number => this.arbiterEdge());
    // The arbiter works in PAGE px, not canvas px: the page is laid out at a
    // fixed 1080x2160 and only scaled to fit, so every hit test and every slop
    // distance in the original is in that space. The touch handler divides the
    // finger position by the same factor before anything sees it.
    const arbiter = new Arbiter(swipes, 1080, 2160, 1080 / 240);
    const seeks = new PlayerSeeks(p);
    this.arbiter = arbiter;
    this.swipeActs = swipes;
    this.touch = new NpTouch(p.model, p.halvesOf(), p.actOf(), seeks, new NoArtHold());
  }

  /**
   * Routes a touch event into the chain, the way `Modifier.arbiter` does.
   *
   * Down arms the finger and reports the position (which is what makes a press
   * land on a ring); Move feeds the samples; Up resolves the tap or the pan;
   * Cancel abandons both. A press that never leaves the slop radius and never
   * lifts before `input_keyHoldMs` is a long press, which the frame timer asks
   * `Arbiter.longDue` about.
   */
  private onPlayerTouch(e: TouchEvent): void {
    const a = this.arbiter;
    const canvas = this.playerCtx.canvas;
    if (a === null || canvas === undefined || e.touches.length === 0) {
      return;
    }
    const p = e.touches[0];
    const k = this.fitK(canvas.getWidth(), canvas.getHeight());
    const x = p.x / k;
    const y = p.y / k;
    const now = Date.now();
    if (e.type === TouchType.Down) {
      this.touchX = x;
      this.touchY = y;
      // `MusicHost.down()` starts with `np.bottomBand = app.bottomBand`, and the
      // launcher's value is `(armBand && bottomBar) || look.gestures`. On this
      // build the page scales to `Nav.Gesture` and the raw nav is the same, so
      // `armBand` is false; `look.gestures` defaults to false. That makes the
      // band false, which is what the ring test and the slide arming read.
      const live = this.live;
      if (live !== null) {
        live.model.bottomBand = bottomBandFor(Nav.Gesture, false);
      }
      a.down(x, y, now, this.playerTap());
      this.drawPlayer();
    } else if (e.type === TouchType.Move) {
      this.touchX = x;
      this.touchY = y;
      a.move(x, y, now);
      this.drawPlayer();
    } else if (e.type === TouchType.Up) {
      // `bare` is Compose's `!positionChanged()`: the release moved nothing
      // since the previous event. It decides whether the machine interpolates a
      // lift point and whether a bare lift can still commit a swipe.
      const bare = x === this.touchX && y === this.touchY;
      a.up(x, y, now, bare);
      this.drawPlayer();
    } else if (e.type === TouchType.Cancel) {
      a.cancel();
      this.drawPlayer();
    }
  }

  /**
   * The tap target for a press on the player canvas.
   *
   * Built once and reused, so `Arbiter` sees the same object every time and the
   * long-press deadline can be re-armed by `down`. The callbacks reach the page
   * through `this`, so they always see the current player.
   */
  private playerTap(): Tap {
    if (this.playerTapSlot === null) {
      const tap = new Tap();
      tap.onPress = (): void => {
        const t = this.touch;
        if (t !== null) {
          t.press();
        }
      };
      tap.onAt = (x: number, y: number): void => {
        const t = this.touch;
        if (t !== null) {
          t.at(x, y, Date.now());
        }
      };
      tap.onTap = (): void => {
        const t = this.touch;
        if (t !== null) {
          t.tap(Date.now());
        }
        this.drawPlayer();
      };
      tap.onLong = (): boolean => {
        const t = this.touch;
        const held = t === null ? false : t.hold();
        this.drawPlayer();
        return held;
      };
      tap.onCancel = (): void => {
        const t = this.touch;
        if (t !== null) {
          t.cancel(Date.now());
        }
        this.drawPlayer();
      };
      this.playerTapSlot = tap;
    }
    return this.playerTapSlot;
  }

  /** The screen edge the current press started on, which `npPan.begin` reads. */
  private arbiterEdge(): number {
    return this.arbiter === null ? 0 : this.arbiter.gesture.edge;
  }

  /** Releases the decoder when the tab goes away, so no stream leaks. */
  private stopPlayer(): void {
    if (this.liveTimer >= 0) {
      clearInterval(this.liveTimer);
      this.liveTimer = -1;
    }
    if (this.live !== null) {
      this.live.shutdown();
      this.live = null;
    }
  }

  /** One frame: step the model, repaint, refresh the status line. */
  private tickPlayer(): void {
    const p = this.live;
    if (p === null) {
      return;
    }
    p.tick();
    // The original's long press is `withTimeoutOrNull(keyHoldMs)` inside the
    // gesture loop; with an event-driven onTouch the same rule is a deadline the
    // frame timer asks about, so a still finger still becomes a long press.
    const a = this.arbiter;
    if (a !== null && a.longDue(Date.now())) {
      a.long(Date.now());
    }
    this.drawPlayer();
    const toast = p.toastText();
    const missing = p.missingText();
    this.playerInfo = `${p.title()}  ${Math.trunc(p.positionMs() / 1000)}s /`
      + ` ${Math.trunc(p.durationMs() / 1000)}s  ${p.playing() ? 'playing' : 'paused'}`
      + `  ${p.player.current.toString()}`
      + (toast.length > 0 ? `  toast=${toast}` : '')
      + (missing.length > 0 ? `  missing=${missing}` : '')
      + (p.logText().length > 0 ? `  [${p.logText()}]` : '');
  }

  /** Runs the transport button at `i`. */
  private playerCmd(i: number): void {
    const p = this.live;
    if (p === null) {
      return;
    }
    switch (i) {
      case 0:
        p.toggle();
        break;
      case 1:
        p.prev();
        break;
      case 2:
        p.next();
        break;
      case 3:
        p.seekTo(Math.max(p.positionMs() - 10000, 0));
        break;
      case 4:
        p.seekTo(p.positionMs() + 10000);
        break;
      case 5:
        p.shuffle();
        break;
      case 6:
        p.cycleRepeat();
        break;
      default:
        p.player.stop();
        break;
    }
    this.tickPlayer();
  }

  /** Draws the now-playing page from the live state. */
  private drawPlayer(): void {
    const p = this.live;
    const canvas = this.playerCtx.canvas;
    if (p === null || canvas === undefined) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.clear(Ink.BG);
    const now = Date.now();
    const g = new NpLayout(npScale(1080, 2160, A105, Nav.Gesture, 0));
    const m = p.model;
    const measure = new NpMeasure(g);
    const inks = new NpInks(measure, m);
    const frame = npFrame(m, g, now, false);
    const time = inks.time(now, 0);
    const pageInks = new Inks(Ink.WHITE);
    const accent = new drawing.Brush();
    accent.setColor(0xFF2E9BE6);
    accent.setAntiAlias(true);
    const k = this.fitK(w, h);
    canvas.save();
    canvas.scale(k, k);
    // The cover comes from the model, which is where the art effect wrote it.
    npPage(canvas, pageInks, accent, g, frame, inks.shownInk(now), time, m.shownArt, m.variant);
    canvas.restore();
  }

  /**
   * The feed probe: the queue read pipeline and the actions, run for real.
   *
   * Nothing is drawn — the pipeline is data, not paint — so the result is the
   * model state as text. That is what the differential test checks too, and it
   * is the only way to see, on a device, that a real library view and a real
   * player produce the rows and calls the port expects.
   */
  @Builder
  FeedTab() {
    Column({ space: 10 }) {
      Text('Queue read + actions, run for real').fontSize(15).fontColor(Color.White)

      Row({ space: 8 }) {
        ForEach(FEED_CASES, (c: FeedCase, i: number) => {
          Text(c.name)
            .fontSize(12)
            .fontColor(this.feedCase === i ? Color.White : '#66FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .onClick(() => {
              this.feedCase = i;
              this.drawFeed();
            })
        }, (c: FeedCase) => c.name)
      }
      .width('100%')

      Text(this.feedInfo).fontSize(11).fontColor('#FF9AD0FF')
      Text(FEED_NOTES).fontSize(10).fontColor('#FFB0B0B0')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onAppear(() => {
      this.drawFeed();
    })
  }

  /**
   * Runs the selected case through `queueRows` -> `npQueueRead` -> `npAct` and
   * prints what the model and the collaborators ended up with.
   */
  private drawFeed(): void {
    const c = FEED_CASES[this.feedCase];
    const rows: TrackRow[] = [];
    for (let i = 1; i <= 8; i++) {
      rows.push(new TrackRow(i, `t${i}`, `a${i}`, null, 1000 * i, `al${i}`));
    }
    const player = new FeedPlay(new PlayerState(c.size, 0, c.index, null, true,
      Anchor.NONE, false, c.repeat));
    const fav = new FeedFav(false);
    const lib = new FeedLib(rows, '', player, fav);
    const toasts = new FeedToasts();
    const np = new NowPlayingModel();
    const now = () => Date.now();
    let out = '';

    if (c.variant) {
      const t = new PhoneTrack('app', 'title', 'artist', 'album', true, false, 1000, 0, 0, 1,
        false, PhoneRepeat.One, 1, 3);
      const sess = new FeedPhone(t);
      np.feedPhone(t);
      npAct(c.act, np, null, sess, toasts, now);
      out = `phone=${sess.calls.join(',')}`;
      if (c.act === 9) {
        out += ` play=${Play.nameOf(playOf(new NpFeedView(null, t)))}`;
      }
    } else {
      const key = new NpReadKey(1, null, c.index, 0, c.size, c.repeat, 0, new LibraryState(), c.next);
      npQueueRead(np, lib, player.state(), key, (line: string) => {
        out += `log=${line}; `;
      }, now);
      out += `shown=${np.shown.track} next=${np.shown.nextId} prev=${np.prevId}`
        + ` read=${np.queueRead === null ? 'null' : np.queueRead.kind}`
        + ` title=[${np.shown.title}]`;
      if (c.act >= 0) {
        npAct(c.act, np, lib, null, toasts, now);
        out += ` calls=${player.calls.join(',')} fav=${np.favorite}`;
      }
      if (toasts.lines.length > 0) {
        out += ` toast=${toasts.lines.join('|')}`;
      }
      out += ` play=${Play.nameOf(playOf(new NpFeedView(player.state(), null)))}`;
    }
    this.feedInfo = out;
  }
}

