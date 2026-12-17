// Ported from kit/kit/.../Fonts.kt, Roles.kt and Scale.kt (GPL-3.0-or-later).
//
// Fidelity notes. The original resolves fonts through Compose's
// FontFamily.Resolver and lays out through Android Paint/TextMeasurer. Here only
// the platform-independent parts are ported: the stem-based weight choice, the
// role table, the scale maths and the canvas-unit helpers. Glyph shaping is
// delegated to the system text stack in a later stage.

import { Tok } from '../gen/Tok';
import { Board } from '../gen/TokBoard';
import { FontCover } from '../gen/FontCover';

const SEMI_LIGHT = 350;
const STEM_UPEM = 2048;
const STEM_LIGHT = 92;
const STEM_REGULAR = 164;
const STEM_BOLD = 316;
const STEM_SEMI = 128;

export const FX = 65536;
const FX_BITS = 16;

export enum Weight { Light, SemiLight, Regular, Bold }

export enum Case { Lower, Upper, Mixed }

/** Rawfile names of the seven bundled faces, in FontCover FILE_* order. */
export const FONT_FILES: string[] = [
  'fonts/selawkl.ttf', 'fonts/selawk.ttf', 'fonts/selawkb.ttf', 'fonts/selawksl.ttf',
  'fonts/notosanshans_demilight.otf', 'fonts/nanumgothic_bold.ttf', 'fonts/notoserifjp.otf',
];

export class Role {
  readonly size: number;
  readonly weight: Weight;
  readonly cased: Case;
  readonly alpha: number;
  readonly tracking: number;

  constructor(size: number, weight: Weight, cased: Case, alpha: number, tracking: number) {
    this.size = size;
    this.weight = weight;
    this.cased = cased;
    this.alpha = alpha;
    this.tracking = tracking;
  }
}

/** Kotlin's Long fixed-point helpers, kept exact in doubles (values stay < 2^53). */
export function fx(u: number): number {
  // BigDecimal(u) * 65536, HALF_UP. Math.round differs only at exact .5 of a
  // double that is not representable, which cannot occur for these inputs.
  return Math.round(u * FX);
}

export function fxU(v: number): number {
  return v / FX;
}

export function fxInt(v: number): number {
  return Math.floor(v) * FX;
}

export function fxDiv(a: number, b: number): number {
  return Math.floor((a * FX) / b);
}

export function fxMul(a: number, b: number): number {
  return Math.floor((a * b) / FX);
}

export function fxProgress(e: number, d: number): number {
  if (d <= 0) {
    return fxInt(1);
  }
  const v = fxDiv(e, d);
  return v < 0 ? 0 : (v > fxInt(1) ? fxInt(1) : v);
}

export class Fonts {
  private constructor() {}

  /** The Selawik face file index for a weight. */
  static file(w: Weight): number {
    switch (w) {
      case Weight.Light:
        return FontCover.FILE_SELAWKL;
      case Weight.SemiLight:
        return FontCover.FILE_SELAWKSL;
      case Weight.Regular:
        return FontCover.FILE_SELAWK;
      default:
        return FontCover.FILE_SELAWKB;
    }
  }

  static weight(w: Weight): number {
    switch (w) {
      case Weight.Light:
        return 300;
      case Weight.SemiLight:
        return SEMI_LIGHT;
      case Weight.Regular:
        return 400;
      default:
        return 700;
    }
  }

  /**
   * Steps a Light/SemiLight role up until its stem reaches minStem px.
   * Mirrors Fonts.stem: stemOf(x) * fxInt(px) / STEM_UPEM < minStem.
   */
  static stem(w: Weight, px: number, minStem: number): Weight {
    let x = w;
    while ((x === Weight.Light || x === Weight.SemiLight)
      && Math.floor(Fonts.stemOf(x) * fxInt(px) / STEM_UPEM) < minStem) {
      x = x === Weight.Light ? Weight.SemiLight : Weight.Regular;
    }
    return x;
  }

  private static stemOf(w: Weight): number {
    switch (w) {
      case Weight.Light:
        return STEM_LIGHT;
      case Weight.SemiLight:
        return STEM_SEMI;
      case Weight.Regular:
        return STEM_REGULAR;
      default:
        return STEM_BOLD;
    }
  }
}

function weightOf(style: string): Weight {
  switch (style) {
    case 'Light':
      return Weight.Light;
    case 'Bold':
      return Weight.Bold;
    case 'SemiLight':
      return Weight.SemiLight;
    default:
      return Weight.Regular;
  }
}

function caseOf(c: string): Case {
  switch (c.charAt(0)) {
    case 'l':
      return Case.Lower;
    case 'u':
      return Case.Upper;
    default:
      return Case.Mixed;
  }
}

function role(size: number, style: string, letters: string, alpha: number,
  tracking: number = Tok.tracking): Role {
  return new Role(size, weightOf(style), caseOf(letters), alpha, tracking);
}

function mixed(size: number, style: string, alpha: number): Role {
  return new Role(size, weightOf(style), Case.Mixed, alpha, Tok.tracking);
}

/** Kotlin's cased(): ASCII-only lower/upper, identity for Mixed. */
export function cased(text: string, c: Case): string {
  if (c === Case.Mixed) {
    return text;
  }
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const ch = text.charAt(i);
    if (c === Case.Lower) {
      out += (ch >= 'A' && ch <= 'Z') ? ch.toLowerCase() : ch;
    } else {
      out += (ch >= 'a' && ch <= 'z') ? ch.toUpperCase() : ch;
    }
  }
  return out;
}

export class Roles {
  private constructor() {}

  static readonly hubHeader: Role = role(Tok.type_hubHeader_size, Tok.type_hubHeader_style,
    Tok.type_hubHeader_case, Tok.type_hubHeader_alpha, Tok.trackingHeader);
  static readonly pageHeader: Role = role(Tok.type_pageHeader_size, Tok.type_pageHeader_style,
    Tok.type_pageHeader_case, Tok.type_pageHeader_alpha, Tok.trackingHeader);
  static readonly albumHeader: Role = role(Tok.type_albumHeader_size, Tok.type_albumHeader_style,
    Tok.type_albumHeader_case, Tok.type_albumHeader_alpha,
    Tok.tracking * Tok.type_albumHeader_size / Tok.type_pivotActive_size);
  static readonly homeItem: Role = role(Tok.type_homeItem_size, Tok.type_homeItem_style,
    Tok.type_homeItem_case, Tok.type_homeItem_alpha);
  static readonly homeSubtitle: Role = role(Tok.type_homeSubtitle_size, Tok.type_homeSubtitle_style,
    Tok.type_homeSubtitle_case, Tok.type_homeSubtitle_alpha);
  static readonly pivotActive: Role = role(Tok.type_pivotActive_size, Tok.type_pivotActive_style,
    Tok.type_pivotActive_case, Tok.type_pivotActive_alpha);
  static readonly pivotInactive: Role = role(Tok.type_pivotInactive_size, Tok.type_pivotInactive_style,
    Tok.type_pivotInactive_case, Tok.type_pivotInactive_alpha);
  static readonly watermark: Role = role(Tok.type_watermark_size, Tok.type_watermark_style,
    Tok.type_watermark_case, Tok.type_watermark_alpha);
  static readonly quickplayHeader: Role = role(Tok.type_quickplayHeader_size,
    Tok.type_quickplayHeader_style, Tok.type_quickplayHeader_case, Tok.type_quickplayHeader_alpha);
  static readonly quickplayHint: Role = role(Tok.type_quickplayHint_size,
    Tok.type_quickplayHint_style, Tok.type_quickplayHint_case, Tok.type_quickplayHint_alpha);
  static readonly qpHint: Role = role(Tok.type_qpHint_size, Tok.type_qpHint_style,
    Tok.type_qpHint_case, Tok.type_qpHint_alpha);
  static readonly sectionLabel: Role = role(Tok.type_sectionLabel_size, Tok.type_sectionLabel_style,
    Tok.type_sectionLabel_case, Tok.type_sectionLabel_alpha);
  static readonly settingsItem: Role = role(Tok.type_settingsItem_size, Tok.type_settingsItem_style,
    Tok.type_settingsItem_case, Tok.type_settingsItem_alpha);
  // The five roles below derive from another role in this class. ArkTS runs
  // static initializers in declaration order and a role may still be undefined
  // when a later field reads it, so each dependency is spelled out inline
  // instead of read back through Roles.<name>.
  static readonly pageRowTitle: Role = new Role(Tok.page_rowTitle,
    weightOf(Tok.type_settingsItem_style), caseOf(Tok.type_settingsItem_case),
    Tok.type_settingsItem_alpha, Tok.tracking);
  static readonly settingsValue: Role = role(Tok.type_settingsValue_size, Tok.type_settingsValue_style,
    Tok.type_settingsValue_case, Tok.type_settingsValue_alpha);
  static readonly settingsSub: Role = role(Tok.type_settingsSub_size, Tok.type_settingsSub_style,
    Tok.type_settingsSub_case, Tok.type_settingsSub_alpha);
  static readonly detailName: Role = role(Tok.type_detailName_size, Tok.type_detailName_style,
    Tok.type_detailName_case, Tok.type_detailName_alpha);
  static readonly detailTitle: Role = role(Tok.type_detailTitle_size, Tok.type_detailTitle_style,
    Tok.type_detailTitle_case, Tok.type_detailTitle_alpha);
  static readonly detailSub: Role = role(Tok.type_detailSub_size, Tok.type_detailSub_style,
    Tok.type_detailSub_case, Tok.type_detailSub_alpha);
  static readonly albcolTitle: Role = role(Tok.type_albcolTitle_size, Tok.type_albcolTitle_style,
    Tok.type_albcolTitle_case, Tok.type_albcolTitle_alpha);
  static readonly albcolArtist: Role = role(Tok.type_albcolArtist_size, Tok.type_albcolArtist_style,
    Tok.type_albcolArtist_case, Tok.type_albcolArtist_alpha);
  static readonly listPrimary: Role = role(Tok.type_listPrimary_size, Tok.type_listPrimary_style,
    Tok.type_listPrimary_case, Tok.type_listPrimary_alpha);
  static readonly listSecondary: Role = role(Tok.type_listSecondary_size, Tok.type_listSecondary_style,
    Tok.type_listSecondary_case, Tok.type_listSecondary_alpha);
  static readonly listCount: Role = role(Tok.type_listCount_size, Tok.type_listCount_style,
    Tok.type_listCount_case, Tok.type_listCount_alpha);
  static readonly listPlaylist: Role = role(Tok.type_listPlaylist_size, Tok.type_listPlaylist_style,
    Tok.type_listPlaylist_case, Tok.type_listPlaylist_alpha);
  static readonly listCollection: Role = role(Tok.type_listCollection_size, Tok.type_listCollection_style,
    Tok.type_listCollection_case, Tok.type_listCollection_alpha);
  static readonly listCollectionCount: Role = role(Tok.type_listCollectionCount_size,
    Tok.type_listCollectionCount_style, Tok.type_listCollectionCount_case,
    Tok.type_listCollectionCount_alpha);
  static readonly listSong: Role = role(Tok.type_listSong_size, Tok.type_listSong_style,
    Tok.type_listSong_case, Tok.type_listSong_alpha);
  static readonly listSongSub: Role = role(Tok.type_listSongSub_size, Tok.type_listSongSub_style,
    Tok.type_listSongSub_case, Tok.type_listSongSub_alpha);
  static readonly listLibSecondary: Role = role(Tok.type_listLibSecondary_size,
    Tok.type_listLibSecondary_style, Tok.type_listLibSecondary_case, Tok.type_listLibSecondary_alpha);
  static readonly letterGlyph: Role = role(Tok.type_letterGlyph_size, Tok.type_letterGlyph_style,
    Tok.type_letterGlyph_case, Tok.type_letterGlyph_alpha);
  static readonly boxCaption: Role = role(Tok.type_boxCaption_size, Tok.type_boxCaption_style,
    Tok.type_boxCaption_case, Tok.type_boxCaption_alpha);
  static readonly boxCaptionLib: Role = role(Tok.type_boxCaptionLib_size, Tok.type_boxCaptionLib_style,
    Tok.type_boxCaptionLib_case, Tok.type_boxCaptionLib_alpha);
  static readonly gridCaption: Role = role(Tok.type_gridCaption_size, Tok.type_gridCaption_style,
    Tok.type_gridCaption_case, Tok.type_gridCaption_alpha);
  static readonly dialogTitle: Role = role(Tok.type_dialogTitle_size, Tok.type_dialogTitle_style,
    Tok.type_dialogTitle_case, Tok.type_dialogTitle_alpha);
  static readonly dialogItem: Role = role(Tok.type_dialogItem_size, Tok.type_dialogItem_style,
    Tok.type_dialogItem_case, Tok.type_dialogItem_alpha);
  static readonly overlayLabel: Role = role(Tok.type_overlayLabel_size, Tok.type_overlayLabel_style,
    Tok.type_overlayLabel_case, Tok.type_overlayLabel_alpha);
  static readonly jumpExit: Role = role(Tok.type_jumpExit_size, Tok.type_jumpExit_style,
    Tok.type_jumpExit_case, Tok.type_jumpExit_alpha);
  static readonly jumpCell: Role = role(Tok.type_jumpCell_size, Tok.type_jumpCell_style,
    Tok.type_jumpCell_case, Tok.type_jumpCell_alpha);
  static readonly npArtist: Role = role(Tok.type_npArtist_size, Tok.type_npArtist_style,
    Tok.type_npArtist_case, Tok.type_npArtist_alpha);
  static readonly npAlbum: Role = role(Tok.type_npAlbum_size, Tok.type_npAlbum_style,
    Tok.type_npAlbum_case, Tok.type_npAlbum_alpha);
  static readonly npTitle: Role = role(Tok.type_npTitle_size, Tok.type_npTitle_style,
    Tok.type_npTitle_case, Tok.type_npTitle_alpha);
  static readonly npNext: Role = role(Tok.type_npNext_size, Tok.type_npNext_style,
    Tok.type_npNext_case, Tok.type_npNext_alpha);
  static readonly npCount: Role = role(Tok.type_npCount_size, Tok.type_npCount_style,
    Tok.type_npCount_case, Tok.type_npCount_alpha);
  static readonly npViewArtist: Role = role(Tok.type_npViewArtist_size, Tok.type_npViewArtist_style,
    Tok.type_npViewArtist_case, Tok.type_npViewArtist_alpha);
  static readonly npViewAlbum: Role = role(Tok.type_npViewAlbum_size, Tok.type_npViewAlbum_style,
    Tok.type_npViewAlbum_case, Tok.type_npViewAlbum_alpha);
  static readonly npViewTitle: Role = role(Tok.type_npViewTitle_size, Tok.type_npViewTitle_style,
    Tok.type_npViewTitle_case, Tok.type_npViewTitle_alpha);
  static readonly npViewTime: Role = role(Tok.type_npViewTime_size, Tok.type_npViewTime_style,
    Tok.type_npViewTime_case, Tok.type_npViewTime_alpha);
  static readonly time: Role = role(Tok.type_time_size, Tok.type_time_style,
    Tok.type_time_case, Tok.type_time_alpha);
  static readonly toastArtist: Role = role(Tok.type_toastArtist_size, Tok.type_toastArtist_style,
    Tok.type_toastArtist_case, Tok.type_toastArtist_alpha);
  static readonly toastTitle: Role = role(Tok.type_toastTitle_size, Tok.type_toastTitle_style,
    Tok.type_toastTitle_case, Tok.type_toastTitle_alpha);
  static readonly toastLine: Role = role(Tok.type_toastLine_size, Tok.type_toastLine_style,
    Tok.type_toastLine_case, Tok.type_toastLine_alpha);
  static readonly volArtist: Role = role(Tok.type_volArtist_size, Tok.type_volArtist_style,
    Tok.type_volArtist_case, Tok.type_volArtist_alpha);
  static readonly volTitle: Role = role(Tok.type_volTitle_size, Tok.type_volTitle_style,
    Tok.type_volTitle_case, Tok.type_volTitle_alpha);
  static readonly volSeek: Role = role(Tok.type_volSeek_size, Tok.type_volSeek_style,
    Tok.type_volSeek_case, Tok.type_volSeek_alpha);
  static readonly saverClock: Role = mixed(Tok.type_saverClock_size, Tok.type_saverClock_style,
    Tok.type_saverClock_alpha);
  static readonly lockTitle: Role = mixed(Tok.type_lockTitle_size, Tok.type_lockTitle_style,
    Tok.type_lockTitle_alpha);
  static readonly lockArtist: Role = mixed(Tok.type_lockArtist_size, Tok.type_lockArtist_style,
    Tok.type_lockArtist_alpha);
  static readonly lockAlbum: Role = mixed(Tok.type_lockAlbum_size, Tok.type_lockAlbum_style,
    Tok.type_lockAlbum_alpha);
  static readonly overlayNumber: Role = new Role(Tok.type_overlayNumber_size,
    weightOf(Tok.type_overlayNumber_style), Case.Mixed, Tok.overlayLit, Tok.tracking);
  static readonly volNumber: Role = new Role(Tok.vol_number,
    weightOf(Tok.type_overlayNumber_style), Case.Mixed, Tok.overlayLit, Tok.tracking);
  static readonly volLabel: Role = new Role(Tok.vol_label,
    weightOf(Tok.type_overlayLabel_style), caseOf(Tok.type_overlayLabel_case),
    Tok.type_overlayLabel_alpha, Tok.tracking);
  static readonly volExit: Role = new Role(Tok.vol_exit,
    weightOf(Tok.type_overlayLabel_style), caseOf(Tok.type_overlayLabel_case),
    Tok.type_overlayLabel_alpha, Tok.tracking);

  static npViewNext(b: Board): Role {
    return role(b.type_npViewNext_size, Tok.type_npViewNext_style,
      Tok.type_npViewNext_case, Tok.type_npViewNext_alpha);
  }

  static saverFourth(b: Board): Role {
    return role(b.type_saverFourth_size, Tok.type_saverFourth_style,
      Tok.type_saverFourth_case, Tok.type_saverFourth_alpha);
  }
}

export enum Nav { Buttons, Gesture, None }

export enum Surface { Home, Page, NowPlaying, Lyrics, Saver }

export class Insets {
  readonly left: number;
  readonly top: number;
  readonly right: number;
  readonly bottom: number;

  constructor(left: number, top: number, right: number, bottom: number) {
    this.left = left;
    this.top = top;
    this.right = right;
    this.bottom = bottom;
  }
}

export class Window {
  readonly widthPx: number;
  readonly heightPx: number;
  readonly statusBars: Insets;
  readonly navigationBars: Insets;
  readonly systemGestures: Insets;
  readonly cutout: Insets;
  readonly ime: Insets;

  constructor(widthPx: number, heightPx: number, statusBars: Insets, navigationBars: Insets,
    systemGestures: Insets, cutout: Insets, ime: Insets) {
    this.widthPx = widthPx;
    this.heightPx = heightPx;
    this.statusBars = statusBars;
    this.navigationBars = navigationBars;
    this.systemGestures = systemGestures;
    this.cutout = cutout;
    this.ime = ime;
  }
}

export class Scale {
  readonly ppu: number;
  readonly stdPpu: number;
  readonly w: number;
  readonly h: number;
  readonly stdH: number;
  readonly left: number;
  readonly widthPx: number;
  readonly heightPx: number;
  readonly board: Board;
  readonly nav: Nav;
  readonly navOn: boolean;
  readonly stdContentBottom: number;
  readonly edgeBack: boolean;
  readonly bottomSwipe: boolean;
  readonly statusBar: boolean;
  readonly stdStatusOverlap: number;
  readonly stdNavOverlap: number;
  readonly stdImeTop: number | null;
  readonly headerDrop: number;
  readonly minStem: number;

  constructor(ppu: number, stdPpu: number, w: number, h: number, stdH: number, left: number,
    widthPx: number, heightPx: number, board: Board, nav: Nav, navOn: boolean,
    stdContentBottom: number, edgeBack: boolean, bottomSwipe: boolean, statusBar: boolean,
    stdStatusOverlap: number, stdNavOverlap: number, stdImeTop: number | null,
    headerDrop: number = 0) {
    this.ppu = ppu;
    this.stdPpu = stdPpu;
    this.w = w;
    this.h = h;
    this.stdH = stdH;
    this.left = left;
    this.widthPx = widthPx;
    this.heightPx = heightPx;
    this.board = board;
    this.nav = nav;
    this.navOn = navOn;
    this.stdContentBottom = stdContentBottom;
    this.edgeBack = edgeBack;
    this.bottomSwipe = bottomSwipe;
    this.statusBar = statusBar;
    this.stdStatusOverlap = stdStatusOverlap;
    this.stdNavOverlap = stdNavOverlap;
    this.stdImeTop = stdImeTop;
    this.headerDrop = headerDrop;
    this.minStem = fx(board.minStemPx);
  }
}

/**
 * Kotlin's `Float.roundToInt()`: ties round toward +Infinity, so -0.5 -> 0 and
 * -1.5 -> -1. `Math.round` is floor(v + 0.5), which is the same rule; the earlier
 * "half away from zero" comment was wrong and disagreed for negative ties.
 */
export function roundToInt(v: number): number {
  return Math.round(v);
}

export function px(u: number, ppu: number): number {
  return roundToInt(u * ppu);
}

export function textPx(size: number, ppu: number, minTextPx: number): number {
  return roundToInt(Math.max(minTextPx, size * ppu));
}

export function px64(u: number, ppu: number): number {
  return Math.floor((Math.floor((u * ppu) / FX) + (1 << (FX_BITS - 1))) / FX);
}

export function navMode(w: Window): Nav {
  const g = w.systemGestures;
  const n = w.navigationBars;
  if (g.left > n.left || g.right > n.right) {
    return Nav.Gesture;
  }
  if (n.left > 0 || n.top > 0 || n.right > 0 || n.bottom > 0) {
    return Nav.Buttons;
  }
  return Nav.None;
}

/** The pixel size a role renders at on a given scale. */
export function rolePx(role: Role, s: Scale, ppu: number = s.ppu): number {
  return textPx(role.size, ppu, s.board.minTextPx);
}

/** The font file a role resolves to once the stem rule is applied. */
export function roleFont(role: Role, s: Scale, ppu: number = s.ppu): number {
  return Fonts.file(Fonts.stem(role.weight, rolePx(role, s, ppu), s.minStem));
}

const ASCENT = 2027;
const DESCENT = 431;
const EM = 2048;

/** Selawik metrics, ported from kit/kit/.../kit/Text.kt. */
export class Metrics {
  private constructor() {}

  static ascent(px: number): number {
    return Math.ceil(ASCENT * px / EM);
  }

  static lineAscent(px: number): number {
    return Math.ceil(ASCENT * px / EM - 0.5);
  }

  static descent(px: number): number {
    return Math.ceil(DESCENT * px / EM);
  }

  static capTop(baseline: number, px: number): number {
    return baseline - Math.round(Tok.capHeight * px);
  }

  static centered(top: number, height: number, px: number): number {
    // Kotlin Int `/` truncates toward zero (not floor) for a negative slack.
    return top + Math.trunc((height - Metrics.ascent(px) - Metrics.descent(px)) / 2) + Metrics.ascent(px);
  }
}
