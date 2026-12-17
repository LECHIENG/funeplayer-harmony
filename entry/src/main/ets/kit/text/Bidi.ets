// Ported from java.text.Bidi -> jdk.internal.icu.text.BidiBase / BidiLine.
//
// Words.kt, Tiles.kt, SaverText.kt and LockPaint.kt all call java.text.Bidi,
// so the port follows BidiBase's own structure rather than a textbook UAX #9
// pass: the property/level state tables, the bracket stack with its N0c
// fix-ups, the isolate sequences, the trailing-WS run and BidiLine's run
// reordering are all reproduced as they are in the JDK.
//
// Only the surface the app touches is provided:
//   Bidi.requiresBidi(text)
//   new Bidi(text, base) -> baseIsLeftToRight(), isLeftToRight(),
//                           isRightToLeft(), isMixed(), getRunCount(),
//                           getRunStart(r), getRunLimit(r), getRunLevel(r),
//                           getLevelAt(i)
//   Bidi.reorderVisually(levels, levelStart, count): number[]
//
// Verified against a JDK reference dump (tools/gen/BidiRef.java) over 77 samples
// in three base directions; see tools/gen/verify_bidi.mjs.

import { Ucd } from '../../gen/Ucd';

// java.text.Bidi's public direction constants.
export const DIRECTION_LEFT_TO_RIGHT = 0;
export const DIRECTION_RIGHT_TO_LEFT = 1;
export const DIRECTION_DEFAULT_RIGHT_TO_LEFT = -1;
export const DIRECTION_DEFAULT_LEFT_TO_RIGHT = -2;

// BidiBase pseudo-levels and limits.
const LEVEL_DEFAULT_LTR = 0x7e;
const LEVEL_DEFAULT_RTL = 0x7f;
const MAX_EXPLICIT_LEVEL = 125;
const LEVEL_OVERRIDE = 0x80;
const ISOLATE = 0x0100;
const SIMPLE_PARAS_COUNT = 10;

// BidiBase's Bidi_Class values. These are ICU's numbering, not Ucd's: L and R
// must be 0 and 1 because GetLRFromLevel() and DirFromStrong() rely on it.
const L = 0;
const R = 1;
const EN = 2;
const ES = 3;
const ET = 4;
const AN = 5;
const CS = 6;
const B = 7;
const S = 8;
const WS = 9;
const ON = 10;
const LRE = 11;
const LRO = 12;
const AL = 13;
const RLE = 14;
const RLO = 15;
const PDF = 16;
const NSM = 17;
const BN = 18;
const FSI = 19;
const LRI = 20;
const RLI = 21;
const PDI = 22;
const ENL = PDI + 1;
const ENR = ENL + 1;

// BidiBase's resolved direction of a paragraph.
const DIR_LTR = 0;
const DIR_RTL = 1;
const DIR_MIXED = 2;

// getDirProps()'s paragraph-level search states.
const NOT_SEEKING_STRONG = 0;
const SEEKING_STRONG_FOR_PARA = 1;
const SEEKING_STRONG_FOR_FSI = 2;
const LOOKING_FOR_PDI = 3;

// Reduced properties used by the state tables.
const _L = 0;
const _R = 1;
const _EN = 2;
const _AN = 3;
const _ON = 4;
const _S = 5;
const _B = 6;

function dirPropFlag(dir: number): number {
  return 1 << dir;
}

const DIRPROP_FLAG_LR: number[] = [dirPropFlag(L), dirPropFlag(R)];
const DIRPROP_FLAG_E: number[] = [dirPropFlag(LRE), dirPropFlag(RLE)];
const DIRPROP_FLAG_O: number[] = [dirPropFlag(LRO), dirPropFlag(RLO)];
const DIRPROP_FLAG_MULTI_RUNS = dirPropFlag(31);

function dirPropFlagLR(level: number): number {
  return DIRPROP_FLAG_LR[level & 1];
}

function dirPropFlagE(level: number): number {
  return DIRPROP_FLAG_E[level & 1];
}

function dirPropFlagO(level: number): number {
  return DIRPROP_FLAG_O[level & 1];
}

function dirFromStrong(strong: number): number {
  return strong === L ? L : R;
}

function noOverride(level: number): number {
  return level & ~LEVEL_OVERRIDE;
}

function getLRFromLevel(level: number): number {
  return level & 1;
}

function isDefaultLevel(level: number): boolean {
  return (level & LEVEL_DEFAULT_LTR) === LEVEL_DEFAULT_LTR;
}

const MASK_LTR = dirPropFlag(L) | dirPropFlag(EN) | dirPropFlag(ENL) | dirPropFlag(ENR)
  | dirPropFlag(AN) | dirPropFlag(LRE) | dirPropFlag(LRO) | dirPropFlag(LRI);
const MASK_RTL = dirPropFlag(R) | dirPropFlag(AL) | dirPropFlag(RLE) | dirPropFlag(RLO)
  | dirPropFlag(RLI);
const MASK_R_AL = dirPropFlag(R) | dirPropFlag(AL);
const MASK_EXPLICIT = dirPropFlag(LRE) | dirPropFlag(LRO) | dirPropFlag(RLE)
  | dirPropFlag(RLO) | dirPropFlag(PDF);
const MASK_BN_EXPLICIT = dirPropFlag(BN) | MASK_EXPLICIT;
const MASK_ISO = dirPropFlag(LRI) | dirPropFlag(RLI) | dirPropFlag(FSI) | dirPropFlag(PDI);
const MASK_B_S = dirPropFlag(B) | dirPropFlag(S);
const MASK_WS = MASK_B_S | dirPropFlag(WS) | MASK_BN_EXPLICIT | MASK_ISO;
const MASK_POSSIBLE_N = dirPropFlag(ON) | dirPropFlag(CS) | dirPropFlag(ES)
  | dirPropFlag(ET) | MASK_WS;
const MASK_EMBEDDING = dirPropFlag(NSM) | MASK_POSSIBLE_N;

const FOUND_L = dirPropFlag(L);
const FOUND_R = dirPropFlag(R);

// UCharacterDirection -> BidiBase's own numbering.
const UCD_TO_ICU: number[] = [
  L, // BIDI_L
  R, // BIDI_R
  AL, // BIDI_AL
  EN, // BIDI_EN
  ES, // BIDI_ES
  ET, // BIDI_ET
  AN, // BIDI_AN
  CS, // BIDI_CS
  NSM, // BIDI_NSM
  BN, // BIDI_BN
  B, // BIDI_B
  S, // BIDI_S
  WS, // BIDI_WS
  ON, // BIDI_ON
  LRE, // BIDI_LRE
  LRO, // BIDI_LRO
  RLE, // BIDI_RLE
  RLO, // BIDI_RLO
  PDF, // BIDI_PDF
  LRI, // BIDI_LRI
  RLI, // BIDI_RLI
  FSI, // BIDI_FSI
  PDI, // BIDI_PDI
];

/** Bidi_Class of a code point in BidiBase's numbering. */
function icuClass(cp: number): number {
  const c = Ucd.bidiOf(cp);
  return c >= 0 && c < UCD_TO_ICU.length ? UCD_TO_ICU[c] : ON;
}

function isBidiControlChar(c: number): boolean {
  return ((c & 0xfffffffc) === 0x200c) || (c >= 0x202a && c <= 0x202e)
    || (c >= 0x2066 && c <= 0x2069);
}

// ---------------------------------------------------------------------------
// Property state table (impTabProps)
// ---------------------------------------------------------------------------

const IMPTABPROPS_COLUMNS = 16;
const IMPTABPROPS_RES = IMPTABPROPS_COLUMNS - 1;

function getStateProps(cell: number): number {
  return cell & 0x1f;
}

function getActionProps(cell: number): number {
  return cell >> 5;
}

/** dirProp regrouped, indexed by BidiBase's class value. */
const GROUP_PROP: number[] = [
  /* L   R   EN  ES  ET  AN  CS  B   S   WS  ON  LRE LRO AL  RLE RLO PDF NSM BN  FSI LRI RLI PDI ENL ENR */
  0, 1, 2, 7, 8, 3, 9, 6, 5, 4, 4, 10, 10, 12, 10, 10, 10, 11, 10, 4, 4, 4, 4, 13, 14
];

const IMP_TAB_PROPS: number[][] = [
  /*                        L,     R,    EN,    AN,    ON,     S,     B,    ES,    ET,    CS,    BN,   NSM,    AL,   ENL,   ENR,   Res */
  /* 0 Init        */ [1, 2, 4, 5, 7, 15, 17, 7, 9, 7, 0, 7, 3, 18, 21, _ON],
  /* 1 L           */ [1, 32 + 2, 32 + 4, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 32 + 9, 32 + 7, 1, 1, 32 + 3, 32 + 18, 32 + 21, _L],
  /* 2 R           */ [32 + 1, 2, 32 + 4, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 32 + 9, 32 + 7, 2, 2, 32 + 3, 32 + 18, 32 + 21, _R],
  /* 3 AL          */ [32 + 1, 32 + 2, 32 + 6, 32 + 6, 32 + 8, 32 + 16, 32 + 17, 32 + 8, 32 + 8, 32 + 8, 3, 3, 3, 32 + 18, 32 + 21, _R],
  /* 4 EN          */ [32 + 1, 32 + 2, 4, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 64 + 10, 11, 64 + 10, 4, 4, 32 + 3, 18, 21, _EN],
  /* 5 AN          */ [32 + 1, 32 + 2, 32 + 4, 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 32 + 9, 64 + 12, 5, 5, 32 + 3, 32 + 18, 32 + 21, _AN],
  /* 6 AL:EN/AN    */ [32 + 1, 32 + 2, 6, 6, 32 + 8, 32 + 16, 32 + 17, 32 + 8, 32 + 8, 64 + 13, 6, 6, 32 + 3, 18, 21, _AN],
  /* 7 ON          */ [32 + 1, 32 + 2, 32 + 4, 32 + 5, 7, 32 + 15, 32 + 17, 7, 64 + 14, 7, 7, 7, 32 + 3, 32 + 18, 32 + 21, _ON],
  /* 8 AL:ON       */ [32 + 1, 32 + 2, 32 + 6, 32 + 6, 8, 32 + 16, 32 + 17, 8, 8, 8, 8, 8, 32 + 3, 32 + 18, 32 + 21, _ON],
  /* 9 ET          */ [32 + 1, 32 + 2, 4, 32 + 5, 7, 32 + 15, 32 + 17, 7, 9, 7, 9, 9, 32 + 3, 18, 21, _ON],
  /*10 EN+ES/CS    */ [96 + 1, 96 + 2, 4, 96 + 5, 128 + 7, 96 + 15, 96 + 17, 128 + 7, 128 + 14, 128 + 7, 10, 128 + 7, 96 + 3, 18, 21, _EN],
  /*11 EN+ET       */ [32 + 1, 32 + 2, 4, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 11, 32 + 7, 11, 11, 32 + 3, 18, 21, _EN],
  /*12 AN+CS       */ [96 + 1, 96 + 2, 96 + 4, 5, 128 + 7, 96 + 15, 96 + 17, 128 + 7, 128 + 14, 128 + 7, 12, 128 + 7, 96 + 3, 96 + 18, 96 + 21, _AN],
  /*13 AL:EN/AN+CS */ [96 + 1, 96 + 2, 6, 6, 128 + 8, 96 + 16, 96 + 17, 128 + 8, 128 + 8, 128 + 8, 13, 128 + 8, 96 + 3, 18, 21, _AN],
  /*14 ON+ET       */ [32 + 1, 32 + 2, 128 + 4, 32 + 5, 7, 32 + 15, 32 + 17, 7, 14, 7, 14, 14, 32 + 3, 128 + 18, 128 + 21, _ON],
  /*15 S           */ [32 + 1, 32 + 2, 32 + 4, 32 + 5, 32 + 7, 15, 32 + 17, 32 + 7, 32 + 9, 32 + 7, 15, 32 + 7, 32 + 3, 32 + 18, 32 + 21, _S],
  /*16 AL:S        */ [32 + 1, 32 + 2, 32 + 6, 32 + 6, 32 + 8, 16, 32 + 17, 32 + 8, 32 + 8, 32 + 8, 16, 32 + 8, 32 + 3, 32 + 18, 32 + 21, _S],
  /*17 B           */ [32 + 1, 32 + 2, 32 + 4, 32 + 5, 32 + 7, 32 + 15, 17, 32 + 7, 32 + 9, 32 + 7, 17, 32 + 7, 32 + 3, 32 + 18, 32 + 21, _B],
  /*18 ENL         */ [32 + 1, 32 + 2, 18, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 64 + 19, 20, 64 + 19, 18, 18, 32 + 3, 18, 21, _L],
  /*19 ENL+ES/CS   */ [96 + 1, 96 + 2, 18, 96 + 5, 128 + 7, 96 + 15, 96 + 17, 128 + 7, 128 + 14, 128 + 7, 19, 128 + 7, 96 + 3, 18, 21, _L],
  /*20 ENL+ET      */ [32 + 1, 32 + 2, 18, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 20, 32 + 7, 20, 20, 32 + 3, 18, 21, _L],
  /*21 ENR         */ [32 + 1, 32 + 2, 21, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 64 + 22, 23, 64 + 22, 21, 21, 32 + 3, 18, 21, _AN],
  /*22 ENR+ES/CS   */ [96 + 1, 96 + 2, 21, 96 + 5, 128 + 7, 96 + 15, 96 + 17, 128 + 7, 128 + 14, 128 + 7, 22, 128 + 7, 96 + 3, 18, 21, _AN],
  /*23 ENR+ET      */ [32 + 1, 32 + 2, 21, 32 + 5, 32 + 7, 32 + 15, 32 + 17, 32 + 7, 23, 32 + 7, 23, 23, 32 + 3, 18, 21, _AN]
];

// ---------------------------------------------------------------------------
// Level state tables (impTabL/impTabR for REORDER_DEFAULT)
// ---------------------------------------------------------------------------

const IMPTABLEVELS_COLUMNS = _B + 2;
const IMPTABLEVELS_RES = IMPTABLEVELS_COLUMNS - 1;

function getState(cell: number): number {
  return cell & 0x0f;
}

function getAction(cell: number): number {
  return cell >> 4;
}

/** Even paragraph level. */
const IMP_TAB_L_DEFAULT: number[][] = [
  /*                         L,     R,    EN,    AN,    ON,     S,     B, Res */
  /* 0 : init       */ [0, 1, 0, 2, 0, 0, 0, 0],
  /* 1 : R          */ [0, 1, 3, 3, 0x14, 0x14, 0, 1],
  /* 2 : AN         */ [0, 1, 0, 2, 0x15, 0x15, 0, 2],
  /* 3 : R+EN/AN    */ [0, 1, 3, 3, 0x14, 0x14, 0, 2],
  /* 4 : R+ON       */ [0, 0x21, 0x33, 0x33, 4, 4, 0, 0],
  /* 5 : AN+ON      */ [0, 0x21, 0, 0x32, 5, 5, 0, 0]
];

/** Odd paragraph level. */
const IMP_TAB_R_DEFAULT: number[][] = [
  /*                         L,     R,    EN,    AN,    ON,     S,     B, Res */
  /* 0 : init       */ [1, 0, 2, 2, 0, 0, 0, 0],
  /* 1 : L          */ [1, 0, 1, 3, 0x14, 0x14, 0, 1],
  /* 2 : EN/AN      */ [1, 0, 2, 2, 0, 0, 0, 1],
  /* 3 : L+AN       */ [1, 0, 1, 3, 5, 5, 0, 1],
  /* 4 : L+ON       */ [0x21, 0, 0x21, 3, 4, 4, 0, 0],
  /* 5 : L+AN+ON    */ [1, 0, 1, 3, 5, 5, 0, 0]
];

const IMP_ACT0: number[] = [0, 1, 2, 3, 4];

/** One level run, as BidiRun. */
class BidiRun {
  start: number = 0;
  limit: number = 0;
  insertRemove: number = 0;
  level: number = 0;

  constructor(start: number, limit: number, level: number) {
    this.start = start;
    this.limit = limit;
    this.level = level;
  }
}

/** An opening bracket still looking for its partner. */
class Opening {
  position: number = 0;
  match: number = 0;
  contextPos: number = 0;
  flags: number = 0;
  contextDir: number = 0;
}

/** One isolate sequence's bracket bookkeeping. */
class IsoRun {
  contextPos: number = 0;
  start: number = 0;
  limit: number = 0;
  level: number = 0;
  lastStrong: number = 0;
  lastBase: number = 0;
  contextDir: number = 0;
}

class BracketData {
  openings: Opening[] = [];
  isoRunLast: number = 0;
  isoRuns: IsoRun[] = [];
  isNumbersSpecial: boolean = false;
}

class Isolate {
  startON: number = 0;
  start1: number = 0;
  stateImp: number = 0;
  state: number = 0;
}

/** processPropertySeq()'s working state (BidiBase.LevState). */
class LevState {
  impTab: number[][] = IMP_TAB_L_DEFAULT;
  impAct: number[] = IMP_ACT0;
  startON: number = -1;
  startL2EN: number = -1;
  lastStrongRTL: number = -1;
  runStart: number = 0;
  state: number = 0;
  runLevel: number = 0;
}

export class Bidi {
  private text: number[] = [];
  private length: number = 0;
  private originalLength: number = 0;
  private paraLevel: number = 0;
  private defaultParaLevel: number = 0;
  private direction: number = DIR_LTR;
  private flags: number = 0;
  private paraCount: number = 1;
  private parasLimit: number[] = [];
  private parasLevel: number[] = [];
  private dirProps: number[] = [];
  private levels: number[] = [];
  private isolates: Isolate[] = [];
  private isolateCount: number = 0;
  /** The deepest valid isolate count seen in resolveExplicitLevels(). */
  private isolateCountMax: number = 0;
  private runs: BidiRun[] = [];
  private runCount: number = -1;
  private trailingWSStart: number = 0;
  private orderParagraphsLTR: boolean = false;
  private lastArabicPos: number = -1;
  private logicalToVisualRunsMap: number[] = [];
  private isGoodLogicalToVisualRunsMap: boolean = false;

  constructor(text: string, flags: number) {
    let paraLvl = DIR_LTR;
    if (flags === DIRECTION_RIGHT_TO_LEFT) {
      paraLvl = DIR_RTL;
    } else if (flags === DIRECTION_DEFAULT_LEFT_TO_RIGHT) {
      paraLvl = LEVEL_DEFAULT_LTR;
    } else if (flags === DIRECTION_DEFAULT_RIGHT_TO_LEFT) {
      paraLvl = LEVEL_DEFAULT_RTL;
    }
    const chars: number[] = [];
    for (let i = 0; i < text.length; i++) {
      chars.push(text.charCodeAt(i));
    }
    this.setPara(chars, paraLvl);
  }

  /**
   * Bidi.requiresBidi: true when any code unit can influence the direction.
   * The RTL mask deliberately excludes EN, so plain digits do not count.
   */
  static requiresBidi(text: string): boolean {
    const rtlMask = (1 << R) | (1 << AL) | (1 << RLE) | (1 << RLO) | (1 << AN);
    for (let i = 0; i < text.length; i++) {
      const unit = text.charCodeAt(i);
      if (isHighSurrogate(unit) && i < text.length - 1 && isLowSurrogate(text.charCodeAt(i + 1))) {
        const cp = codePointAt(text, i);
        if (((1 << icuClass(cp)) & rtlMask) !== 0) {
          return true;
        }
      } else if (((1 << icuClass(unit)) & rtlMask) !== 0) {
        return true;
      }
    }
    return false;
  }

  baseIsLeftToRight(): boolean {
    return this.getParaLevel() === DIR_LTR;
  }

  isLeftToRight(): boolean {
    return this.getDirection() === DIR_LTR && (this.paraLevel & 1) === 0;
  }

  isRightToLeft(): boolean {
    return this.getDirection() === DIR_RTL && (this.paraLevel & 1) === 1;
  }

  isMixed(): boolean {
    return !this.isLeftToRight() && !this.isRightToLeft();
  }

  getRunCount(): number {
    this.getRuns();
    return this.runCount;
  }

  getRunLevel(run: number): number {
    this.getRuns();
    if (run < 0 || run >= this.runCount) {
      return this.getParaLevel();
    }
    this.getLogicalToVisualRunsMap();
    return this.runs[this.logicalToVisualRunsMap[run]].level;
  }

  getRunStart(run: number): number {
    this.getRuns();
    if (this.runCount === 1) {
      return 0;
    } else if (run === this.runCount) {
      return this.length;
    }
    this.getLogicalToVisualRunsMap();
    return this.runs[this.logicalToVisualRunsMap[run]].start;
  }

  getRunLimit(run: number): number {
    this.getRuns();
    if (this.runCount === 1) {
      return this.length;
    }
    this.getLogicalToVisualRunsMap();
    const idx = this.logicalToVisualRunsMap[run];
    const len = idx === 0 ? this.runs[idx].limit : this.runs[idx].limit - this.runs[idx - 1].limit;
    return this.runs[idx].start + len;
  }

  getLevelAt(i: number): number {
    if (this.direction !== DIR_MIXED || i >= this.trailingWSStart) {
      return this.getParaLevelAt(i);
    }
    return this.levels[i];
  }

  /**
   * Bidi.reorderVisually: returns the visual order of `count` objects whose
   * levels are `levels[levelStart..]`. ArkTS cannot write through the caller's
   * Object[], so the permutation is returned instead.
   */
  static reorderVisually(levels: number[], levelStart: number, count: number): number[] {
    const reorderLevels: number[] = [];
    for (let i = 0; i < count; i++) {
      reorderLevels.push(levels[levelStart + i]);
    }
    const indexMap = Bidi.reorderVisual(reorderLevels);
    if (indexMap === null) {
      const identity: number[] = [];
      for (let i = 0; i < count; i++) {
        identity.push(i);
      }
      return identity;
    }
    return indexMap;
  }

  /** BidiLine.reorderVisual. */
  private static reorderVisual(levels: number[]): number[] | null {
    if (levels.length <= 0) {
      return null;
    }
    let minLevel = MAX_EXPLICIT_LEVEL + 1;
    let maxLevel = 0;
    for (let start = levels.length; start > 0; ) {
      const level = levels[--start];
      if (level < 0 || level > MAX_EXPLICIT_LEVEL + 1) {
        return null;
      }
      if (level < minLevel) {
        minLevel = level;
      }
      if (level > maxLevel) {
        maxLevel = level;
      }
    }
    const indexMap: number[] = [];
    for (let start = levels.length; start > 0; ) {
      --start;
      indexMap[start] = start;
    }

    if (minLevel === maxLevel && (minLevel & 1) === 0) {
      return indexMap;
    }

    // Reorder only down to the lowest odd level.
    minLevel |= 1;

    do {
      let start = 0;
      for (; ; ) {
        while (start < levels.length && levels[start] < maxLevel) {
          ++start;
        }
        if (start >= levels.length) {
          break;
        }
        let limit = start;
        while (++limit < levels.length && levels[limit] >= maxLevel) {
          // find the limit of the sequence
        }
        let end = limit - 1;
        while (start < end) {
          const temp = indexMap[start];
          indexMap[start] = indexMap[end];
          indexMap[end] = temp;
          ++start;
          --end;
        }
        if (limit === levels.length) {
          break;
        } else {
          start = limit + 1;
        }
      }
    } while (--maxLevel >= minLevel);

    return indexMap;
  }

  // ---------------------------------------------------------------------
  // setPara
  // ---------------------------------------------------------------------

  private setPara(chars: number[], paraLevel: number): void {
    this.text = chars;
    this.length = chars.length;
    this.originalLength = chars.length;
    this.paraLevel = paraLevel;
    this.direction = paraLevel & 1;
    this.paraCount = 1;
    this.isGoodLogicalToVisualRunsMap = false;
    this.defaultParaLevel = isDefaultLevel(paraLevel) ? paraLevel : 0;

    if (this.length === 0) {
      if (isDefaultLevel(paraLevel)) {
        this.paraLevel &= 1;
        this.defaultParaLevel = 0;
      }
      this.flags = dirPropFlagLR(paraLevel);
      this.runCount = 0;
      this.paraCount = 0;
      return;
    }

    this.runCount = -1;

    this.dirProps = new Array<number>(this.length).fill(0);
    this.getDirProps();
    this.trailingWSStart = this.length;

    this.levels = new Array<number>(this.length).fill(0);
    this.direction = this.resolveExplicitLevels();

    // allocate isolate memory
    if (this.isolateCountMax > 0) {
      this.isolates = [];
      for (let i = 0; i < this.isolateCountMax + 3; i++) {
        this.isolates.push(new Isolate());
      }
    }
    this.isolateCount = -1;

    switch (this.direction) {
      case DIR_LTR:
      case DIR_RTL:
        this.trailingWSStart = 0;
        break;
      default:
        if (this.paraCount <= 1 && (this.flags & DIRPROP_FLAG_MULTI_RUNS) === 0) {
          this.resolveImplicitLevels(0, this.length, getLRFromLevel(this.getParaLevelAt(0)),
            getLRFromLevel(this.getParaLevelAt(this.length - 1)));
        } else {
          // sor/eor: start and end types of each same-level run.
          let limit = 0;
          let level = this.getParaLevelAt(0);
          let nextLevel = this.levels[0];
          let eor: number;
          let sor: number;
          if (level < nextLevel) {
            eor = getLRFromLevel(nextLevel);
          } else {
            eor = getLRFromLevel(level);
          }
          do {
            const start = limit;
            level = nextLevel;
            if (start > 0 && this.dirProps[start - 1] === B) {
              sor = getLRFromLevel(this.getParaLevelAt(start));
            } else {
              sor = eor;
            }
            while ((++limit < this.length)
              && (this.levels[limit] === level
                || (dirPropFlag(this.dirProps[limit]) & MASK_BN_EXPLICIT) !== 0)) {
              // find the limit of this run
            }
            if (limit < this.length) {
              nextLevel = this.levels[limit];
            } else {
              nextLevel = this.getParaLevelAt(this.length - 1);
            }
            if (noOverride(level) < noOverride(nextLevel)) {
              eor = getLRFromLevel(nextLevel);
            } else {
              eor = getLRFromLevel(level);
            }
            if ((level & LEVEL_OVERRIDE) === 0) {
              this.resolveImplicitLevels(start, limit, sor, eor);
            } else {
              let k = start;
              do {
                this.levels[k++] &= ~LEVEL_OVERRIDE;
              } while (k < limit);
            }
          } while (limit < this.length);
        }
        this.adjustWSLevels();
        break;
    }
  }

  private getParaLevel(): number {
    return this.paraLevel;
  }

  private getDirection(): number {
    return this.direction;
  }

  /** The paragraph level at position index. */
  private getParaLevelAt(pindex: number): number {
    if (this.defaultParaLevel === 0 || pindex < this.parasLimit[0]) {
      return this.paraLevel;
    }
    let i = 1;
    for (; i < this.paraCount; i++) {
      if (pindex < this.parasLimit[i]) {
        break;
      }
    }
    if (i >= this.paraCount) {
      i = this.paraCount - 1;
    }
    return this.parasLevel[i];
  }

  // ---------------------------------------------------------------------
  // getDirProps: properties, flags and the paragraph level (P2..P3)
  // ---------------------------------------------------------------------

  private getDirProps(): void {
    let i = 0;
    let i0 = 0;
    let i1 = 0;
    this.flags = 0;
    const isDefault = isDefaultLevel(this.paraLevel);
    this.lastArabicPos = -1;
    const defaultParaLevel = this.paraLevel & 1;

    const isolateStartStack: number[] = new Array<number>(MAX_EXPLICIT_LEVEL + 1).fill(0);
    const previousStateStack: number[] = new Array<number>(MAX_EXPLICIT_LEVEL + 1).fill(0);
    let stackLast = -1;

    let state: number;
    let lastStrong = ON;
    if (isDefault) {
      this.parasLevel = [defaultParaLevel];
      lastStrong = defaultParaLevel;
      state = SEEKING_STRONG_FOR_PARA;
    } else {
      this.parasLevel = [this.paraLevel];
      state = NOT_SEEKING_STRONG;
    }
    this.parasLimit = [0];

    for (i = 0; i < this.originalLength; ) {
      i0 = i;
      const uchar = codePointAtUnits(this.text, i);
      i += uchar > 0xffff ? 2 : 1;
      i1 = i - 1;

      let dirProp = icuClass(uchar);
      this.flags |= dirPropFlag(dirProp);
      this.dirProps[i1] = dirProp;
      if (i1 > i0) {
        // A supplementary character: the leading code unit is BN.
        this.flags |= dirPropFlag(BN);
        do {
          this.dirProps[--i1] = BN;
        } while (i1 > i0);
      }

      if (dirProp === L) {
        if (state === SEEKING_STRONG_FOR_PARA) {
          this.parasLevel[this.paraCount - 1] = 0;
          state = NOT_SEEKING_STRONG;
        } else if (state === SEEKING_STRONG_FOR_FSI) {
          if (stackLast <= MAX_EXPLICIT_LEVEL) {
            this.flags |= dirPropFlag(LRI);
          }
          state = LOOKING_FOR_PDI;
        }
        lastStrong = L;
        continue;
      }
      if (dirProp === R || dirProp === AL) {
        if (state === SEEKING_STRONG_FOR_PARA) {
          this.parasLevel[this.paraCount - 1] = 1;
          state = NOT_SEEKING_STRONG;
        } else if (state === SEEKING_STRONG_FOR_FSI) {
          if (stackLast <= MAX_EXPLICIT_LEVEL) {
            this.dirProps[isolateStartStack[stackLast]] = RLI;
            this.flags |= dirPropFlag(RLI);
          }
          state = LOOKING_FOR_PDI;
        }
        lastStrong = R;
        if (dirProp === AL) {
          this.lastArabicPos = i - 1;
        }
        continue;
      }
      if (dirProp >= FSI && dirProp <= RLI) {
        stackLast++;
        if (stackLast <= MAX_EXPLICIT_LEVEL) {
          isolateStartStack[stackLast] = i - 1;
          previousStateStack[stackLast] = state;
        }
        if (dirProp === FSI) {
          this.dirProps[i - 1] = LRI;
          state = SEEKING_STRONG_FOR_FSI;
        } else {
          state = LOOKING_FOR_PDI;
        }
        continue;
      }
      if (dirProp === PDI) {
        if (state === SEEKING_STRONG_FOR_FSI) {
          if (stackLast <= MAX_EXPLICIT_LEVEL) {
            this.flags |= dirPropFlag(LRI);
          }
        }
        if (stackLast >= 0) {
          if (stackLast <= MAX_EXPLICIT_LEVEL) {
            state = previousStateStack[stackLast];
          }
          stackLast--;
        }
        continue;
      }
      if (dirProp === B) {
        // A CR LF pair is one separator; the CR is skipped.
        if (i < this.originalLength && uchar === 0x0d && this.text[i] === 0x0a) {
          continue;
        }
        this.parasLimit[this.paraCount - 1] = i;
        if (i < this.originalLength) {
          this.paraCount++;
          if (isDefault) {
            this.parasLevel[this.paraCount - 1] = defaultParaLevel;
            state = SEEKING_STRONG_FOR_PARA;
            lastStrong = defaultParaLevel;
          } else {
            this.parasLevel[this.paraCount - 1] = this.paraLevel;
            state = NOT_SEEKING_STRONG;
          }
          stackLast = -1;
        }
        continue;
      }
    }

    if (stackLast > MAX_EXPLICIT_LEVEL) {
      stackLast = MAX_EXPLICIT_LEVEL;
      state = SEEKING_STRONG_FOR_FSI;
    }
    while (stackLast >= 0) {
      if (state === SEEKING_STRONG_FOR_FSI) {
        this.flags |= dirPropFlag(LRI);
        break;
      }
      state = previousStateStack[stackLast];
      stackLast--;
    }
    this.parasLimit[this.paraCount - 1] = this.originalLength;
    void lastStrong;

    if (isDefault) {
      this.paraLevel = this.parasLevel[0];
    }
    for (i = 0; i < this.paraCount; i++) {
      this.flags |= dirPropFlagLR(this.parasLevel[i]);
    }
    if (this.orderParagraphsLTR && (this.flags & dirPropFlag(B)) !== 0) {
      this.flags |= dirPropFlag(L);
    }
  }

  // ---------------------------------------------------------------------
  // Paired brackets (N0)
  // ---------------------------------------------------------------------

  private bracketInit(bd: BracketData): void {
    bd.isoRunLast = 0;
    const run = new IsoRun();
    run.start = 0;
    run.limit = 0;
    run.level = this.getParaLevelAt(0);
    run.lastStrong = run.lastBase = run.contextDir = this.getParaLevelAt(0) & 1;
    run.contextPos = 0;
    bd.isoRuns = [run];
    bd.openings = [];
    bd.isNumbersSpecial = false;
  }

  private bracketProcessB(bd: BracketData, level: number): void {
    bd.isoRunLast = 0;
    const run = bd.isoRuns[0];
    run.limit = 0;
    run.level = level;
    run.lastStrong = run.lastBase = run.contextDir = level & 1;
    run.contextPos = 0;
  }

  private bracketProcessBoundary(bd: BracketData, lastCcPos: number, contextLevel: number,
    embeddingLevel: number): void {
    const run = bd.isoRuns[bd.isoRunLast];
    if ((dirPropFlag(this.dirProps[lastCcPos]) & MASK_ISO) !== 0) {
      return;
    }
    if (noOverride(embeddingLevel) > noOverride(contextLevel)) {
      contextLevel = embeddingLevel;
    }
    run.limit = run.start;
    run.level = embeddingLevel;
    run.lastStrong = run.lastBase = run.contextDir = contextLevel & 1;
    run.contextPos = lastCcPos;
  }

  private bracketProcessLRI_RLI(bd: BracketData, level: number): void {
    let run = bd.isoRuns[bd.isoRunLast];
    run.lastBase = ON;
    const lastLimit = run.limit;
    bd.isoRunLast++;
    run = bd.isoRuns[bd.isoRunLast];
    if (run === undefined) {
      run = new IsoRun();
      bd.isoRuns[bd.isoRunLast] = run;
    }
    run.start = run.limit = lastLimit;
    run.level = level;
    run.lastStrong = run.lastBase = run.contextDir = level & 1;
    run.contextPos = 0;
  }

  private bracketProcessPDI(bd: BracketData): void {
    bd.isoRunLast--;
    const run = bd.isoRuns[bd.isoRunLast];
    run.lastBase = ON;
  }

  private bracketAddOpening(bd: BracketData, match: number, position: number): void {
    const run = bd.isoRuns[bd.isoRunLast];
    const opening = new Opening();
    opening.position = position;
    opening.match = match;
    opening.contextDir = run.contextDir;
    opening.contextPos = run.contextPos;
    opening.flags = 0;
    bd.openings[run.limit] = opening;
    run.limit++;
  }

  /** Change N0c1 to N0c2 when a preceding bracket takes the embedding level. */
  private fixN0c(bd: BracketData, openingIndex: number, newPropPosition: number,
    newProp: number): void {
    const run = bd.isoRuns[bd.isoRunLast];
    for (let k = openingIndex + 1; k < run.limit; k++) {
      const qOpening = bd.openings[k];
      if (qOpening.match >= 0) {
        continue;
      }
      if (newPropPosition < qOpening.contextPos) {
        break;
      }
      if (newPropPosition >= qOpening.position) {
        continue;
      }
      if (newProp === qOpening.contextDir) {
        break;
      }
      const openingPosition = qOpening.position;
      this.dirProps[openingPosition] = newProp;
      const closingPosition = -qOpening.match;
      this.dirProps[closingPosition] = newProp;
      qOpening.match = 0;
      this.fixN0c(bd, k, openingPosition, newProp);
      this.fixN0c(bd, k, closingPosition, newProp);
    }
  }

  /** Process a closing bracket; returns L or R for N0b/N0c, ON for N0d. */
  private bracketProcessClosing(bd: BracketData, openIdx: number, position: number): number {
    const run = bd.isoRuns[bd.isoRunLast];
    const pOpening = bd.openings[openIdx];
    const direction = run.level & 1;
    let stable = true;
    let newProp: number;

    if ((direction === 0 && (pOpening.flags & FOUND_L) > 0)
      || (direction === 1 && (pOpening.flags & FOUND_R) > 0)) {
      // N0b
      newProp = direction;
    } else if ((pOpening.flags & (FOUND_L | FOUND_R)) !== 0) {
      // N0c
      stable = openIdx === run.start;
      if (direction !== pOpening.contextDir) {
        newProp = pOpening.contextDir;
      } else {
        newProp = direction;
      }
    } else {
      // N0d: forget this pair and anything nested inside it.
      run.limit = openIdx;
      return ON;
    }
    this.dirProps[pOpening.position] = newProp;
    this.dirProps[position] = newProp;
    this.fixN0c(bd, openIdx, pOpening.position, newProp);
    if (stable) {
      run.limit = openIdx;
      while (run.limit > run.start && bd.openings[run.limit - 1].position === pOpening.position) {
        run.limit--;
      }
    } else {
      pOpening.match = -position;
      let k = openIdx - 1;
      while (k >= run.start && bd.openings[k].position === pOpening.position) {
        bd.openings[k--].match = 0;
      }
      for (k = openIdx + 1; k < run.limit; k++) {
        const qOpening = bd.openings[k];
        if (qOpening.position >= position) {
          break;
        }
        if (qOpening.match > 0) {
          qOpening.match = 0;
        }
      }
    }
    return newProp;
  }

  /** Strong characters, digits and candidates for closing brackets. */
  private bracketProcessChar(bd: BracketData, position: number): void {
    const run = bd.isoRuns[bd.isoRunLast];
    let dirProp = this.dirProps[position];
    let newProp: number;

    if (dirProp === ON) {
      let c: number = this.text[position];
      let idx = run.limit - 1;
      for (; idx >= run.start; idx--) {
        if (bd.openings[idx].match !== c) {
          continue;
        }
        newProp = this.bracketProcessClosing(bd, idx, position);
        if (newProp === ON) {
          c = 0;
          break;
        }
        run.lastBase = ON;
        run.contextDir = newProp;
        run.contextPos = position;
        const level = this.levels[position];
        if ((level & LEVEL_OVERRIDE) !== 0) {
          newProp = level & 1;
          run.lastStrong = newProp;
          const flag = dirPropFlag(newProp);
          for (let i = run.start; i < idx; i++) {
            bd.openings[i].flags |= flag;
          }
          // Matching brackets are not overridden by LRO/RLO.
          this.levels[position] &= ~LEVEL_OVERRIDE;
        }
        this.levels[bd.openings[idx].position] &= ~LEVEL_OVERRIDE;
        return;
      }
      // Not a matching closing bracket, or an N0d case: try an opening.
      let match = 0;
      if (c !== 0) {
        match = Ucd.bracketOf(c);
      }
      if (match >= 0 && match !== c && Ucd.bracketIsOpen(c)) {
        // Synonyms: the two angle brackets stand in for each other.
        if (match === 0x232a) {
          this.bracketAddOpening(bd, 0x3009, position);
        } else if (match === 0x3009) {
          this.bracketAddOpening(bd, 0x232a, position);
        }
        this.bracketAddOpening(bd, match, position);
      }
    }

    const level = this.levels[position];
    if ((level & LEVEL_OVERRIDE) !== 0) {
      newProp = level & 1;
      if (dirProp !== S && dirProp !== WS && dirProp !== ON) {
        this.dirProps[position] = newProp;
      }
      run.lastBase = newProp;
      run.lastStrong = newProp;
      run.contextDir = newProp;
      run.contextPos = position;
    } else if (dirProp <= R || dirProp === AL) {
      newProp = dirFromStrong(dirProp);
      run.lastBase = dirProp;
      run.lastStrong = dirProp;
      run.contextDir = newProp;
      run.contextPos = position;
    } else if (dirProp === EN) {
      run.lastBase = EN;
      if (run.lastStrong === L) {
        newProp = L; // W7
        this.dirProps[position] = ENL;
        run.contextDir = L;
        run.contextPos = position;
      } else {
        newProp = R; // N0
        if (run.lastStrong === AL) {
          this.dirProps[position] = AN; // W2
        } else {
          this.dirProps[position] = ENR;
        }
        run.contextDir = R;
        run.contextPos = position;
      }
    } else if (dirProp === AN) {
      newProp = R; // N0
      run.lastBase = AN;
      run.contextDir = R;
      run.contextPos = position;
    } else if (dirProp === NSM) {
      // Keep an NSM after ON as ON even if that ON turns out to be a bracket.
      newProp = run.lastBase;
      if (newProp === ON) {
        this.dirProps[position] = newProp;
      }
    } else {
      newProp = dirProp;
      run.lastBase = dirProp;
    }

    if (newProp <= R || newProp === AL) {
      const flag = dirPropFlag(dirFromStrong(newProp));
      for (let i = run.start; i < run.limit; i++) {
        if (position > bd.openings[i].position) {
          bd.openings[i].flags |= flag;
        }
      }
    }
  }

  // ---------------------------------------------------------------------
  // resolveExplicitLevels: X1..X9
  // ---------------------------------------------------------------------

  private directionFromFlags(): number {
    // AN plus neutrals can make some neutrals RTL.
    if (!((this.flags & MASK_RTL) !== 0
      || ((this.flags & dirPropFlag(AN)) !== 0 && (this.flags & MASK_POSSIBLE_N) !== 0))) {
      return DIR_LTR;
    } else if ((this.flags & MASK_LTR) === 0) {
      return DIR_RTL;
    } else {
      return DIR_MIXED;
    }
  }

  private resolveExplicitLevels(): number {
    let dirProp: number;
    let dirct = this.directionFromFlags();

    if (dirct !== DIR_MIXED) {
      // Not mixed: the levels do not matter.
      return dirct;
    }

    if ((this.flags & (MASK_EXPLICIT | MASK_ISO)) === 0) {
      // No embeddings: every level is the paragraph level, but brackets still
      // have to be matched.
      const bracketData = new BracketData();
      this.bracketInit(bracketData);
      for (let paraIndex = 0; paraIndex < this.paraCount; paraIndex++) {
        const start = paraIndex === 0 ? 0 : this.parasLimit[paraIndex - 1];
        const limit = this.parasLimit[paraIndex];
        const level = this.parasLevel[paraIndex];
        for (let i = start; i < limit; i++) {
          this.levels[i] = level;
          dirProp = this.dirProps[i];
          if (dirProp === BN) {
            continue;
          }
          if (dirProp === B) {
            if (i + 1 < this.length) {
              if (this.text[i] === 0x0d && this.text[i + 1] === 0x0a) {
                continue;
              }
              this.bracketProcessB(bracketData, level);
            }
            continue;
          }
          this.bracketProcessChar(bracketData, i);
        }
      }
      return dirct;
    }

    // X1..X8 with the directional status stack.
    let level = this.getParaLevelAt(0);
    let embeddingLevel = level;
    let newLevel: number;
    let previousLevel = level;
    let lastCcPos = 0;
    const stack: number[] = new Array<number>(MAX_EXPLICIT_LEVEL + 2).fill(0);
    let stackLast = 0;
    let overflowIsolateCount = 0;
    let overflowEmbeddingCount = 0;
    let validIsolateCount = 0;
    const bracketData = new BracketData();
    this.bracketInit(bracketData);
    stack[0] = level;

    this.flags = 0;

    for (let i = 0; i < this.length; i++) {
      dirProp = this.dirProps[i];
      switch (dirProp) {
        case LRE:
        case RLE:
        case LRO:
        case RLO: {
          // X2-X5
          this.flags |= dirPropFlag(BN);
          this.levels[i] = previousLevel;
          if (dirProp === LRE || dirProp === LRO) {
            newLevel = (embeddingLevel + 2) & ~(LEVEL_OVERRIDE | 1);
          } else {
            newLevel = (noOverride(embeddingLevel) + 1) | 1;
          }
          if (newLevel <= MAX_EXPLICIT_LEVEL && overflowIsolateCount === 0
            && overflowEmbeddingCount === 0) {
            lastCcPos = i;
            embeddingLevel = newLevel;
            if (dirProp === LRO || dirProp === RLO) {
              embeddingLevel |= LEVEL_OVERRIDE;
            }
            stackLast++;
            stack[stackLast] = embeddingLevel;
          } else {
            if (overflowIsolateCount === 0) {
              overflowEmbeddingCount++;
            }
          }
          break;
        }
        case PDF: {
          // X7
          this.flags |= dirPropFlag(BN);
          this.levels[i] = previousLevel;
          if (overflowIsolateCount > 0) {
            break;
          }
          if (overflowEmbeddingCount > 0) {
            overflowEmbeddingCount--;
            break;
          }
          if (stackLast > 0 && stack[stackLast] < ISOLATE) {
            lastCcPos = i;
            stackLast--;
            embeddingLevel = stack[stackLast];
          }
          break;
        }
        case LRI:
        case RLI: {
          this.flags |= dirPropFlag(ON) | dirPropFlagLR(embeddingLevel);
          this.levels[i] = noOverride(embeddingLevel);
          if (noOverride(embeddingLevel) !== noOverride(previousLevel)) {
            this.bracketProcessBoundary(bracketData, lastCcPos, previousLevel, embeddingLevel);
            this.flags |= DIRPROP_FLAG_MULTI_RUNS;
          }
          previousLevel = embeddingLevel;
          // X5a, X5b
          if (dirProp === LRI) {
            newLevel = (embeddingLevel + 2) & ~(LEVEL_OVERRIDE | 1);
          } else {
            newLevel = (noOverride(embeddingLevel) + 1) | 1;
          }
          if (newLevel <= MAX_EXPLICIT_LEVEL && overflowIsolateCount === 0
            && overflowEmbeddingCount === 0) {
            this.flags |= dirPropFlag(dirProp);
            lastCcPos = i;
            validIsolateCount++;
            if (validIsolateCount > this.isolateCountMax) {
              this.isolateCountMax = validIsolateCount;
            }
            embeddingLevel = newLevel;
            stackLast++;
            stack[stackLast] = embeddingLevel + ISOLATE;
            this.bracketProcessLRI_RLI(bracketData, embeddingLevel);
          } else {
            // Treated as WS by adjustWSLevels().
            this.dirProps[i] = WS;
            overflowIsolateCount++;
          }
          break;
        }
        case PDI: {
          if (noOverride(embeddingLevel) !== noOverride(previousLevel)) {
            this.bracketProcessBoundary(bracketData, lastCcPos, previousLevel, embeddingLevel);
            this.flags |= DIRPROP_FLAG_MULTI_RUNS;
          }
          // X6a
          if (overflowIsolateCount > 0) {
            overflowIsolateCount--;
            this.dirProps[i] = WS;
          } else if (validIsolateCount > 0) {
            this.flags |= dirPropFlag(PDI);
            lastCcPos = i;
            overflowEmbeddingCount = 0;
            while (stack[stackLast] < ISOLATE) {
              stackLast--;
            }
            stackLast--;
            validIsolateCount--;
            this.bracketProcessPDI(bracketData);
          } else {
            this.dirProps[i] = WS;
          }
          embeddingLevel = stack[stackLast] & ~ISOLATE;
          this.flags |= dirPropFlag(ON) | dirPropFlagLR(embeddingLevel);
          previousLevel = embeddingLevel;
          this.levels[i] = noOverride(embeddingLevel);
          break;
        }
        case B: {
          this.flags |= dirPropFlag(B);
          this.levels[i] = this.getParaLevelAt(i);
          if (i + 1 < this.length) {
            if (this.text[i] === 0x0d && this.text[i + 1] === 0x0a) {
              break;
            }
            overflowEmbeddingCount = overflowIsolateCount = 0;
            validIsolateCount = 0;
            stackLast = 0;
            previousLevel = embeddingLevel = this.getParaLevelAt(i + 1);
            stack[0] = embeddingLevel;
            this.bracketProcessB(bracketData, embeddingLevel);
          }
          break;
        }
        case BN: {
          // BN, LRE, RLE and PDF are removed by X9; adjustWSLevels() fixes them.
          this.levels[i] = previousLevel;
          this.flags |= dirPropFlag(BN);
          break;
        }
        default: {
          if (noOverride(embeddingLevel) !== noOverride(previousLevel)) {
            this.bracketProcessBoundary(bracketData, lastCcPos, previousLevel, embeddingLevel);
            this.flags |= DIRPROP_FLAG_MULTI_RUNS;
            if ((embeddingLevel & LEVEL_OVERRIDE) !== 0) {
              this.flags |= dirPropFlagO(embeddingLevel);
            } else {
              this.flags |= dirPropFlagE(embeddingLevel);
            }
          }
          previousLevel = embeddingLevel;
          this.levels[i] = embeddingLevel;
          this.bracketProcessChar(bracketData, i);
          // bracketProcessChar() may have changed the property.
          this.flags |= dirPropFlag(this.dirProps[i]);
          break;
        }
      }
    }
    if ((this.flags & MASK_EMBEDDING) !== 0) {
      this.flags |= dirPropFlagLR(this.paraLevel);
    }
    if (this.orderParagraphsLTR && (this.flags & dirPropFlag(B)) !== 0) {
      this.flags |= dirPropFlag(L);
    }
    dirct = this.directionFromFlags();
    return dirct;
  }

  private setLevelsOutsideIsolates(start: number, limit: number, level: number): void {
    let isolateCount = 0;
    for (let k = start; k < limit; k++) {
      const dirProp = this.dirProps[k];
      if (dirProp === PDI) {
        isolateCount--;
      }
      if (isolateCount === 0) {
        this.levels[k] = level;
      }
      if (dirProp === LRI || dirProp === RLI) {
        isolateCount++;
      }
    }
  }

  // ---------------------------------------------------------------------
  // Wn, Nn and In, in one pass per run
  // ---------------------------------------------------------------------

  private processPropertySeq(levState: LevState, prop: number, start: number, limit: number): void {
    const impTab = levState.impTab;
    const impAct = levState.impAct;
    const start0 = start;
    const oldStateSeq = levState.state;
    const cell = impTab[oldStateSeq][prop];
    levState.state = getState(cell);
    const actionSeq = impAct[getAction(cell)];
    const addLevel = impTab[levState.state][IMPTABLEVELS_RES];
    let level: number;
    let k: number;

    if (actionSeq !== 0) {
      switch (actionSeq) {
        case 1:
          levState.startON = start0;
          break;
        case 2:
          start = levState.startON;
          break;
        case 3:
          level = levState.runLevel + 1;
          this.setLevelsOutsideIsolates(levState.startON, start0, level);
          break;
        case 4:
          level = levState.runLevel + 2;
          this.setLevelsOutsideIsolates(levState.startON, start0, level);
          break;
        case 5:
          levState.startL2EN = -1;
          levState.lastStrongRTL = -1;
          level = impTab[oldStateSeq][IMPTABLEVELS_RES];
          if ((level & 1) !== 0 && levState.startON > 0) {
            start = levState.startON;
          }
          break;
        case 6:
          levState.startON = -1;
          levState.startL2EN = -1;
          levState.lastStrongRTL = limit - 1;
          break;
        case 7:
          if (prop === _AN && this.dirProps[start0] === AN) {
            if (levState.startL2EN === -1) {
              levState.lastStrongRTL = limit - 1;
              break;
            }
            if (levState.startL2EN >= 0) {
              levState.startL2EN = -2;
            }
            break;
          }
          if (levState.startL2EN === -1) {
            levState.startL2EN = start0;
          }
          break;
        case 8:
          levState.lastStrongRTL = limit - 1;
          levState.startON = -1;
          break;
        case 9:
          levState.startON = start0;
          break;
        case 10:
          break;
        case 11:
          break;
        case 12: {
          level = levState.runLevel + addLevel;
          for (k = levState.startON; k < start0; k++) {
            if (this.levels[k] < level) {
              this.levels[k] = level;
            }
          }
          levState.startON = start0;
          break;
        }
        case 13: {
          level = levState.runLevel;
          for (k = start0 - 1; k >= levState.startON; k--) {
            if (this.levels[k] === level + 3) {
              while (this.levels[k] === level + 3) {
                this.levels[k--] -= 2;
              }
              while (this.levels[k] === level) {
                k--;
              }
            }
            if (this.levels[k] === level + 2) {
              this.levels[k] = level;
              continue;
            }
            this.levels[k] = level + 1;
          }
          break;
        }
        case 14: {
          level = levState.runLevel + 1;
          for (k = start0 - 1; k >= levState.startON; k--) {
            if (this.levels[k] > level) {
              this.levels[k] -= 2;
            }
          }
          break;
        }
        default:
          throw new Error('Internal ICU error in processPropertySeq');
      }
    }
    if (addLevel !== 0 || start < start0) {
      level = levState.runLevel + addLevel;
      if (start >= levState.runStart) {
        for (k = start; k < limit; k++) {
          this.levels[k] = level;
        }
      } else {
        this.setLevelsOutsideIsolates(start, limit, level);
      }
    }
  }

  private resolveImplicitLevels(start: number, limit: number, sor: number, eor: number): void {
    let dirProp: number;
    const levState = new LevState();
    let start1: number;
    let start2: number;
    let oldStateImp: number;
    let stateImp: number;
    let actionImp: number;
    let gprop: number;
    let resProp: number;
    let cell: number;

    levState.startL2EN = -1;
    levState.lastStrongRTL = -1;
    levState.runStart = start;
    levState.runLevel = this.levels[start];
    levState.impTab = (levState.runLevel & 1) === 0 ? IMP_TAB_L_DEFAULT : IMP_TAB_R_DEFAULT;
    levState.impAct = IMP_ACT0;

    if (this.dirProps[start] === PDI) {
      levState.startON = this.isolates[this.isolateCount].startON;
      start1 = this.isolates[this.isolateCount].start1;
      stateImp = this.isolates[this.isolateCount].stateImp;
      levState.state = this.isolates[this.isolateCount].state;
      this.isolateCount--;
    } else {
      levState.startON = -1;
      start1 = start;
      if (this.dirProps[start] === NSM) {
        stateImp = 1 + sor;
      } else {
        stateImp = 0;
      }
      levState.state = 0;
      this.processPropertySeq(levState, sor, start, start);
    }
    start2 = start;

    for (let i = start; i <= limit; i++) {
      if (i >= limit) {
        // The last char that is not BN or an explicit code decides.
        let k = limit - 1;
        while (k > start && (dirPropFlag(this.dirProps[k]) & MASK_BN_EXPLICIT) !== 0) {
          k--;
        }
        dirProp = this.dirProps[k];
        if (dirProp === LRI || dirProp === RLI) {
          break;
        }
        gprop = eor;
      } else {
        let prop = this.dirProps[i];
        if (prop === B) {
          this.isolateCount = -1;
        }
        gprop = GROUP_PROP[prop];
      }
      oldStateImp = stateImp;
      cell = IMP_TAB_PROPS[oldStateImp][gprop];
      stateImp = getStateProps(cell);
      actionImp = getActionProps(cell);
      if (i === limit && actionImp === 0) {
        actionImp = 1;
      }
      if (actionImp !== 0) {
        resProp = IMP_TAB_PROPS[oldStateImp][IMPTABPROPS_RES];
        switch (actionImp) {
          case 1:
            this.processPropertySeq(levState, resProp, start1, i);
            start1 = i;
            break;
          case 2:
            start2 = i;
            break;
          case 3:
            this.processPropertySeq(levState, resProp, start1, start2);
            this.processPropertySeq(levState, _ON, start2, i);
            start1 = i;
            break;
          case 4:
            this.processPropertySeq(levState, resProp, start1, start2);
            start1 = start2;
            start2 = i;
            break;
          default:
            throw new Error('Internal ICU error in resolveImplicitLevels');
        }
      }
    }

    let i = limit - 1;
    while (i > start && (dirPropFlag(this.dirProps[i]) & MASK_BN_EXPLICIT) !== 0) {
      i--;
    }
    dirProp = this.dirProps[i];
    if ((dirProp === LRI || dirProp === RLI) && limit < this.length) {
      this.isolateCount++;
      if (this.isolates[this.isolateCount] === undefined) {
        this.isolates[this.isolateCount] = new Isolate();
      }
      this.isolates[this.isolateCount].stateImp = stateImp;
      this.isolates[this.isolateCount].state = levState.state;
      this.isolates[this.isolateCount].start1 = start1;
      this.isolates[this.isolateCount].startON = levState.startON;
    } else {
      this.processPropertySeq(levState, eor, limit, limit);
    }
  }

  /** L1 and X9: reset non-graphic levels and set the levels of BN. */
  private adjustWSLevels(): void {
    if ((this.flags & MASK_WS) === 0) {
      return;
    }
    let flag: number;
    let i = this.trailingWSStart;
    while (i > 0) {
      // Reset a run of WS/BN before eop and B/S to the paragraph level.
      while (i > 0 && ((flag = dirPropFlag(this.dirProps[--i])) & MASK_WS) !== 0) {
        this.levels[i] = this.getParaLevelAt(i);
      }
      // Reset BN to the next character's level until B/S restarts the loop.
      while (i > 0) {
        flag = dirPropFlag(this.dirProps[--i]);
        if ((flag & MASK_BN_EXPLICIT) !== 0) {
          this.levels[i] = this.levels[i + 1];
        } else if ((flag & MASK_B_S) !== 0) {
          this.levels[i] = this.getParaLevelAt(i);
          break;
        }
      }
    }
    // ICU leaves trailingWSStart at `length` for a paragraph object; only
    // setLine() narrows it. Keeping it there makes getLevelAt() and getRuns()
    // read the levels array directly, with no implicit trailing-WS run.
  }

  // ---------------------------------------------------------------------
  // Runs (BidiLine.getRuns)
  // ---------------------------------------------------------------------

  private getRuns(): void {
    if (this.runCount >= 0) {
      return;
    }
    if (this.direction !== DIR_MIXED) {
      this.runs = [new BidiRun(0, this.length, this.paraLevel)];
      this.runCount = 1;
      return;
    }
    const limit = this.trailingWSStart;
    let runCount = 0;
    let level = -1;
    for (let i = 0; i < limit; ++i) {
      if (this.levels[i] !== level) {
        ++runCount;
        level = this.levels[i];
      }
    }
    if (runCount === 1 && limit === this.length) {
      this.runs = [new BidiRun(0, this.length, this.levels[0])];
      this.runCount = 1;
      return;
    }
    if (limit < this.length) {
      ++runCount;
    }
    const runs: BidiRun[] = [];
    let minLevel = MAX_EXPLICIT_LEVEL + 1;
    let maxLevel = 0;
    let runIndex = 0;
    let i = 0;
    do {
      const start = i;
      level = this.levels[i];
      if (level < minLevel) {
        minLevel = level;
      }
      if (level > maxLevel) {
        maxLevel = level;
      }
      while (++i < limit && this.levels[i] === level) {
        // find the run limit
      }
      runs[runIndex++] = new BidiRun(start, i - start, level);
    } while (i < limit);

    if (limit < this.length) {
      runs[runIndex] = new BidiRun(limit, this.length - limit, this.paraLevel);
      if (this.paraLevel < minLevel) {
        minLevel = this.paraLevel;
      }
    }

    this.runs = runs;
    this.runCount = runCount;
    this.reorderLine(minLevel, maxLevel);

    let acc = 0;
    for (i = 0; i < runCount; i++) {
      runs[i].level = this.levels[runs[i].start];
      runs[i].limit += acc;
      acc = runs[i].limit;
    }
    if (runIndex < runCount) {
      const trailingRun = (this.paraLevel & 1) !== 0 ? 0 : runIndex;
      runs[trailingRun].level = this.paraLevel;
    }
  }

  private reorderLine(minLevel: number, maxLevel: number): void {
    if (maxLevel <= (minLevel | 1)) {
      return;
    }
    const runs = this.runs;
    let runCount = this.runCount;
    ++minLevel;

    if (this.trailingWSStart < this.length) {
      --runCount;
    }

    while (--maxLevel >= minLevel) {
      let firstRun = 0;
      for (; ; ) {
        while (firstRun < runCount && this.levels[runs[firstRun].start] < maxLevel) {
          ++firstRun;
        }
        if (firstRun >= runCount) {
          break;
        }
        let limitRun = firstRun;
        while (++limitRun < runCount && this.levels[runs[limitRun].start] >= maxLevel) {
          // find the limit run
        }
        let endRun = limitRun - 1;
        while (firstRun < endRun) {
          const tempRun = runs[firstRun];
          runs[firstRun] = runs[endRun];
          runs[endRun] = tempRun;
          ++firstRun;
          --endRun;
        }
        if (limitRun === runCount) {
          break;
        } else {
          firstRun = limitRun + 1;
        }
      }
    }

    if ((minLevel & 1) === 0) {
      let firstRun = 0;
      if (this.trailingWSStart === this.length) {
        --runCount;
      }
      while (firstRun < runCount) {
        const tempRun = runs[firstRun];
        runs[firstRun] = runs[runCount];
        runs[runCount] = tempRun;
        ++firstRun;
        --runCount;
      }
    }
  }

  private getLogicalToVisualRunsMap(): void {
    if (this.isGoodLogicalToVisualRunsMap) {
      return;
    }
    const count = this.runCount;
    const keys: number[] = [];
    for (let i = 0; i < count; i++) {
      keys.push(i);
    }
    // Sort by run start; the runs array is in visual order at this point.
    const starts: number[] = [];
    for (let i = 0; i < count; i++) {
      starts.push(this.runs[i].start);
    }
    const order: number[] = [];
    for (let i = 0; i < count; i++) {
      order.push(i);
    }
    order.sort((a: number, b: number): number => {
      if (starts[a] !== starts[b]) {
        return starts[a] - starts[b];
      }
      return a - b;
    });
    this.logicalToVisualRunsMap = [];
    for (let i = 0; i < count; i++) {
      this.logicalToVisualRunsMap.push(keys[order[i]]);
    }
    this.isGoodLogicalToVisualRunsMap = true;
  }
}

function isHighSurrogate(unit: number): boolean {
  return unit >= 0xd800 && unit <= 0xdbff;
}

function isLowSurrogate(unit: number): boolean {
  return unit >= 0xdc00 && unit <= 0xdfff;
}

function codePointAt(text: string, i: number): number {
  const unit = text.charCodeAt(i);
  if (isHighSurrogate(unit) && i + 1 < text.length) {
    const next = text.charCodeAt(i + 1);
    if (isLowSurrogate(next)) {
      return ((unit - 0xd800) << 10) + (next - 0xdc00) + 0x10000;
    }
  }
  return unit;
}

function codePointAtUnits(units: number[], i: number): number {
  const unit = units[i];
  if (isHighSurrogate(unit) && i + 1 < units.length) {
    const next = units[i + 1];
    if (isLowSurrogate(next)) {
      return ((unit - 0xd800) << 10) + (next - 0xdc00) + 0x10000;
    }
  }
  return unit;
}
