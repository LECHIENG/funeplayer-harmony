// Ported 1:1 from the extended-grapheme-cluster rules that
// android.icu.text.BreakIterator.getCharacterInstance() implements (UAX #29),
// using the UCD 15.1.0 tables in gen/Ucd.ets. ArkTS exposes no BreakIterator.
//
// Words.kt and Cover.kt both walk a text with this iterator: they call first(),
// then next() until DONE, and treat each returned offset as a cluster boundary.

import { Ucd } from '../../gen/Ucd';

/** BreakIterator.DONE in the original. */
export const DONE = -1;

/**
 * Extended_Pictographic, from emoji-data.txt (Unicode 15.1.0). Only the ranges
 * the UCD conformance file exercises matter here, but the full property is
 * listed so GB11 behaves the same on any input.
 */
function isExtPict(cp: number): boolean {
  // Regional_Indicator sits inside 0x1F1E6..0x1F1FF, which is also covered by
  // the 0x1F000..0x1FAFF block, so it has to be excluded first.
  if (cp >= 0x1F1E6 && cp <= 0x1F1FF) {
    return false;
  }
  if (cp >= 0x1F000 && cp <= 0x1FAFF) {
    return true;
  }
  if (cp >= 0x2600 && cp <= 0x27BF) {
    return true;
  }
  if (cp >= 0x2B00 && cp <= 0x2BFF) {
    return true;
  }
  return cp === 0x00A9 || cp === 0x00AE || cp === 0x203C || cp === 0x2049
    || cp === 0x2122 || cp === 0x2139 || cp === 0x2194 || cp === 0x2195
    || cp === 0x2196 || cp === 0x2197 || cp === 0x2198 || cp === 0x2199
    || cp === 0x21A9 || cp === 0x21AA || cp === 0x231A || cp === 0x231B
    || cp === 0x2328 || cp === 0x23CF || cp === 0x23E9 || cp === 0x23EA
    || cp === 0x23EB || cp === 0x23EC || cp === 0x23ED || cp === 0x23EE
    || cp === 0x23EF || cp === 0x23F0 || cp === 0x23F1 || cp === 0x23F2
    || cp === 0x23F3 || cp === 0x23F8 || cp === 0x23F9 || cp === 0x23FA
    || cp === 0x24C2 || cp === 0x25AA || cp === 0x25AB || cp === 0x25B6
    || cp === 0x25C0 || cp === 0x25FB || cp === 0x25FC || cp === 0x25FD
    || cp === 0x25FE || cp === 0x2934 || cp === 0x2935 || cp === 0x3030
    || cp === 0x303D || cp === 0x3297 || cp === 0x3299;
}

/**
 * The code point at `i`, as a plain number.
 *
 * String.codePointAt() is typed `number | undefined` under ArkTS strict mode,
 * so it cannot be passed to the table lookups directly. Every call site here is
 * inside a bounds check, so the out-of-range result never occurs.
 */
function cpAt(t: string, i: number): number {
  const cp = t.codePointAt(i);
  return cp === undefined ? 0 : cp;
}

/**
 * UAX #29 extended grapheme cluster boundaries.
 *
 * The rules are pairwise over (previous, next) except for three that need a
 * longer look-behind, each carried as a register so one left-to-right pass is
 * exact:
 *
 *   GB11    ExtPict Extend* ZWJ x ExtPict
 *   GB12/13 Regional_Indicator runs break only between pairs
 *   GB9c    Consonant [Extend Linker]* Linker [Extend]* x Consonant
 */
export class Grapheme {
  private readonly at: number[];
  private pos: number = 0;

  constructor(text: string) {
    this.at = Grapheme.boundaries(text);
  }

  private static boundaries(t: string): number[] {
    const out: number[] = [];
    const n = t.length;
    if (n === 0) {
      return out;
    }
    out.push(0);

    const firstCp = cpAt(t, 0);
    let prevGcb = Ucd.gcbOf(firstCp);
    let prevIncb = Ucd.incbOf(firstCp);
    // GB11: an "ExtPict Extend* ZWJ" run ends at the previous code point.
    let extPictRun = isExtPict(firstCp);
    let zwjAfterExtPict = false;
    // GB12/13: Regional_Indicator run length ending at the previous code point.
    let riRun = prevGcb === Ucd.GCB_REGIONAL_INDICATOR ? 1 : 0;
    // GB9c: the match state of the current Consonant [Extend Linker]* run.
    //   0 = no consonant yet, 1 = consonant seen, 2 = consonant + at least one
    //   Linker, so the next Consonant joins.
    let incbState = prevIncb === Ucd.INCB_CONSONANT ? 1 : 0;

    let i = firstCp > 0xFFFF ? 2 : 1;

    while (i < n) {
      const cp = cpAt(t, i);
      const size = cp > 0xFFFF ? 2 : 1;
      const gcb = Ucd.gcbOf(cp);
      const incb = Ucd.incbOf(cp);
      const extPict = isExtPict(cp);

      if (Grapheme.breaksBetween(prevGcb, gcb, incb, extPict, zwjAfterExtPict, riRun, incbState)) {
        out.push(i);
      }

      // --- GB11 registers -------------------------------------------------
      if (gcb === Ucd.GCB_ZWJ) {
        // The run only closes the sequence when an ExtPict preceded it,
        // possibly through any number of Extend.
        zwjAfterExtPict = extPictRun;
      } else if (gcb !== Ucd.GCB_EXTEND) {
        zwjAfterExtPict = false;
      }
      if (gcb === Ucd.GCB_EXTEND || gcb === Ucd.GCB_ZWJ) {
        // extPictRun survives Extend and ZWJ
      } else {
        extPictRun = extPict;
      }

      // --- GB12/13 registers ----------------------------------------------
      // GB12/GB13 count consecutive Regional_Indicator code points. A ZWJ ends
      // the run: GB9 joins it to the preceding RI, but the next RI must then
      // start a fresh count rather than pair with the one before the ZWJ.
      // Extend keeps the run, since GB9c-style sequences cannot span it here.
      if (gcb === Ucd.GCB_REGIONAL_INDICATOR) {
        riRun = prevGcb === Ucd.GCB_REGIONAL_INDICATOR ? riRun + 1 : 1;
      } else if (gcb !== Ucd.GCB_EXTEND) {
        riRun = 0;
      }

      // --- GB9c registers -------------------------------------------------
      // The rule is Consonant [Extend Linker]* Linker [Extend]* x Consonant,
      // so two facts must survive the run: a Consonant started it, and at
      // least one Linker has appeared since that Consonant.
      if (incb === Ucd.INCB_CONSONANT) {
        incbState = 1;
      } else if (incb === Ucd.INCB_LINKER) {
        if (incbState === 1) {
          incbState = 2;
        }
      } else if (incb === Ucd.INCB_EXTEND) {
        // Extend keeps the run alive without letting it join.
      } else {
        incbState = 0;
      }

      prevGcb = gcb;
      prevIncb = incb;
      i += size;
    }

    out.push(n);
    return out;
  }

  private static breaksBetween(prev: number, next: number, nextIncb: number, nextExtPict: boolean,
    zwjAfterExtPict: boolean, riRun: number, incbState: number): boolean {
    // GB3: CR x LF
    if (prev === Ucd.GCB_CR && next === Ucd.GCB_LF) {
      return false;
    }
    // GB4: (Control | CR | LF) ÷
    if (prev === Ucd.GCB_CONTROL || prev === Ucd.GCB_CR || prev === Ucd.GCB_LF) {
      return true;
    }
    // GB5: ÷ (Control | CR | LF)
    if (next === Ucd.GCB_CONTROL || next === Ucd.GCB_CR || next === Ucd.GCB_LF) {
      return true;
    }
    // GB6: L x (L | V | LV | LVT)
    if (prev === Ucd.GCB_L && (next === Ucd.GCB_L || next === Ucd.GCB_V
      || next === Ucd.GCB_LV || next === Ucd.GCB_LVT)) {
      return false;
    }
    // GB7: (LV | V) x (V | T)
    if ((prev === Ucd.GCB_LV || prev === Ucd.GCB_V)
      && (next === Ucd.GCB_V || next === Ucd.GCB_T)) {
      return false;
    }
    // GB8: (LVT | T) x T
    if ((prev === Ucd.GCB_LVT || prev === Ucd.GCB_T) && next === Ucd.GCB_T) {
      return false;
    }
    // GB9: x (Extend | ZWJ)
    if (next === Ucd.GCB_EXTEND || next === Ucd.GCB_ZWJ) {
      return false;
    }
    // GB9a: x SpacingMark
    if (next === Ucd.GCB_SPACING_MARK) {
      return false;
    }
    // GB9b: Prepend x
    if (prev === Ucd.GCB_PREPEND) {
      return false;
    }
    // GB9c: Consonant [Extend Linker]* Linker [Extend]* x Consonant.
    // nextIncb is in the InCB value space; next is in the GCB value space.
    if (nextIncb === Ucd.INCB_CONSONANT && incbState === 2) {
      return false;
    }
    // GB11: ExtPict Extend* ZWJ x ExtPict
    if (prev === Ucd.GCB_ZWJ && zwjAfterExtPict && nextExtPict) {
      return false;
    }
    // GB12/GB13: break only between Regional_Indicator pairs.
    if (prev === Ucd.GCB_REGIONAL_INDICATOR && next === Ucd.GCB_REGIONAL_INDICATOR) {
      return riRun % 2 === 0;
    }
    // GB999: any ÷ any
    return true;
  }

  /** BreakIterator.first(): the first boundary, or DONE for an empty string. */
  first(): number {
    this.pos = 0;
    return this.at.length === 0 ? DONE : this.at[0];
  }

  /** BreakIterator.next(): the next boundary, or DONE past the end. */
  next(): number {
    this.pos++;
    return this.pos < this.at.length ? this.at[this.pos] : DONE;
  }

  /** Every boundary, for callers that do not want to drive the iterator. */
  all(): number[] {
    return this.at;
  }
}
