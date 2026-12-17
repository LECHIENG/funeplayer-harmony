// Ported 1:1 from kit/core/.../core/Section.kt (GPL-3.0-or-later).
//
// This file used to only export `count` and `letter(i)` (what JumpGrid.kt
// reads). With hub rows now needing section grouping we add the full classifier:
// SectionKey, Section.key(title, ignoreThe?), and all the private helpers
// (NFKC fold, kana base folding, han detect, latin accent fold tables, sortForm).

import { fold as artFold, trim as artTrim, lower as artLower } from './ArtKey';
import { PINYIN_FIRST } from './Pinyin';

/**
 * `SectionKey`: the letter index (0-37) that groups a title, plus a sort key.
 * ArtKey.kt:6.
 */
export class SectionKey {
  readonly letter: number;
  readonly sort: string;
  constructor(letter: number, sort: string) {
    this.letter = letter;
    this.sort = sort;
  }
}

/**
 * `Section`: the 38-section classifier used to group songs/artists/albums
 * alphabetically (Latin a-z, then hiragana rows, then kanji).
 *
 * Original order matches LETTERS: `#` then `a`..`z` then ten hiragana rows
 * then `漢`. The order is load-bearing for JumpGrid.
 */

const LETTERS: string[] = [
  '#', 'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm',
  'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
  '\u3042', '\u304B', '\u3055', '\u305F', '\u306A', '\u306F', '\u307E',
  '\u3084', '\u3089', '\u308F', '\u6F22',
];

/** ROW_STARTS[1..9] are code-points for the first kana in each of 9 rows. Section.kt:13. */
const ROW_STARTS: number[] = [0x3041, 0x304B, 0x3055, 0x305F, 0x306A, 0x306F, 0x307E, 0x3083, 0x3089, 0x308E];

/** Small kana variants in the 0x31F0..0x31FF range that map to hiragana. Section.kt:14-16. */
const SMALL_KATAKANA_EXT: number[] = [
  0x304F, 0x3057, 0x3059, 0x3068, 0x306C, 0x306F, 0x3072, 0x3075, 0x3078, 0x307B, 0x3080, 0x3089, 0x308A, 0x308B, 0x308C, 0x308D,
];

/** Half-width katakana & related marks that map via NFKC. Section.kt:17-22. */
const HALF_KANA: number[] = [
  0x30FB, 0x30F2, 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30E3, 0x30E5, 0x30E7, 0x30C3, 0x30FC, 0x30A2, 0x30A4, 0x30A6,
  0x30A8, 0x30AA, 0x30AB, 0x30AD, 0x30AF, 0x30B1, 0x30B3, 0x30B5, 0x30B7, 0x30B9, 0x30BB, 0x30BD, 0x30BF, 0x30C1, 0x30C4,
  0x30C6, 0x30C8, 0x30CA, 0x30CB, 0x30CC, 0x30CD, 0x30CE, 0x30CF, 0x30D2, 0x30D5, 0x30D8, 0x30DB, 0x30DE, 0x30DF, 0x30E0,
  0x30E1, 0x30E2, 0x30E4, 0x30E6, 0x30E8, 0x30E9, 0x30EA, 0x30EB, 0x30EC, 0x30ED, 0x30EF, 0x30F3, 0x3099, 0x309A,
];

const HASH_RANK = 1;
const LATIN_RANK = 2;
const KANA_RANK = 28;
const KANJI_RANK = 38;
const RUN_DIGITS = 9;

/** Latin-1 supplement accent folds (0xC0..0xFF). Section.kt:28. */
const FOLD_LATIN1 = 'aaaaaa*ceeeeiiiidnooooo.ouuuuy**aaaaaa*ceeeeiiiidnooooo.ouuuuy*y';
/** Latin Extended-A folds (0x100..0x17F). Section.kt:29. */
const FOLD_EXT_A = 'aaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiii**jjkkkllllllllllnnnnnnnnnoooooo**rrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzs';
/** Latin Extended Additional folds (0x1E00..0x1EFF). Section.kt:30. */
const FOLD_EXT_ADD = 'aabbbbbbccddddddddddeeeeeeeeeeffgghhhhhhhhhhiiiikkkkkkllllllllmmmmmmnnnnnnnnoooooooopppprrrrrrrrssssssssssttttttttuuuuuuuuuuvvvvwwwwwwwwwwxxxxyyzzzzzzhtwy.sss*daaaaaaaaaaaaaaaaaaaaaaaaeeeeeeeeeeeeeeeeiiiioooooooooooooooooooooooouuuuuuuuuuuuuuyyyyyyyy**vvyy';

export class Section {
  /** `count`: the number of sections, and the number of letter tiles. */
  static get count(): number {
    return LETTERS.length;
  }

  /** `letter(i)`: the label for section `i`, falling back to `#` out of range. */
  static letter(i: number): string {
    return i >= 0 && i < LETTERS.length ? LETTERS[i] : LETTERS[0];
  }

  // --- Private helpers -----------------------------------------------------

  /** NFKC fold (fullwidth/halfwidth → compatibility). Section.kt:36-41. */
  private static nfkc(c: number): number {
    if (c >= 0xFF01 && c <= 0xFF5E) {
      return c - 0xFF01 + 0x21;
    }
    if (c >= 0xFF65 && c <= 0xFF9F) {
      return HALF_KANA[c - 0xFF65];
    }
    if (c === 0x3000) {
      return 0x0020;
    }
    return c;
  }

  /** Is c a kana mark (dakuten, handakuten, middle dot)? Section.kt:43. */
  private static kanaMark(c: number): boolean {
    return (c >= 0x3099 && c <= 0x309E) || (c >= 0x30FB && c <= 0x30FE);
  }

  /** Is c in the hiragana range? Section.kt:45. */
  private static hiragana(c: number): boolean {
    return c >= 0x3041 && c <= 0x3096;
  }

  /** Convert katakana → hiragana. Section.kt:47-52. */
  private static toHiragana(c: number): number {
    if (c >= 0x30A1 && c <= 0x30F6) {
      return c - 0x60;
    }
    if (c >= 0x30F7 && c <= 0x30FA) {
      return 0x308F + (c - 0x30F7);
    }
    if (c >= 0x31F0 && c <= 0x31FF) {
      return SMALL_KATAKANA_EXT[c - 0x31F0];
    }
    return c;
  }

  /** Fold hiragana to its base form (dakuten/handakuten removed, small→large, etc). Section.kt:54-68. */
  private static baseHiragana(c: number): number {
    if (c <= 0x304A) {
      return ((c - 0x3041) % 2 === 0) ? c + 1 : c;
    }
    if (c <= 0x3062) {
      return ((c - 0x304B) % 2 === 1) ? c - 1 : c;
    }
    if (c <= 0x3065) {
      return 0x3064;
    }
    if (c <= 0x3069) {
      return ((c - 0x3066) % 2 === 1) ? c - 1 : c;
    }
    if (c <= 0x306E) {
      return c;
    }
    if (c <= 0x307D) {
      return 0x306F + Math.floor((c - 0x306F) / 3) * 3;
    }
    if (c <= 0x3082) {
      return c;
    }
    if (c <= 0x3088) {
      return ((c - 0x3083) % 2 === 0) ? c + 1 : c;
    }
    if (c === 0x308E) {
      return 0x308F;
    }
    if (c === 0x3094) {
      return 0x3046;
    }
    if (c === 0x3095) {
      return 0x304B;
    }
    if (c === 0x3096) {
      return 0x3051;
    }
    return c;
  }

  /** Which of the ten kana rows does `base` belong to? Section.kt:70-73. */
  private static kanaRow(base: number): number {
    for (let i = 9; i >= 1; i--) {
      if (base >= ROW_STARTS[i]) {
        return i;
      }
    }
    return 0;
  }

  /** Is c a CJK unified ideograph in any of the standard planes? Section.kt:75. */
  private static han(c: number): boolean {
    return (c >= 0x4E00 && c <= 0x9FFF)
      || (c >= 0x3400 && c <= 0x4DBF)
      || (c >= 0xF900 && c <= 0xFAFF)
      || (c >= 0x20000 && c <= 0x3FFFF)
      || c === 0x3005
      || c === 0x3007;
  }

  /**
   * The pinyin initial (0..25, a..z) of a Han ideograph, or -1 when the table
   * has none for it — the ideographs outside U+4E00..U+9FFF.
   *
   * This shell groups a Chinese name under its pinyin initial instead of the
   * original's kanji section, so 勾三搭四 sorts under `g` beside the English
   * names that start with `g`.
   */
  private static pinyin(c: number): number {
    if (c < 0x4E00 || c > 0x9FFF) {
      return -1;
    }
    return PINYIN_FIRST.charCodeAt(c - 0x4E00) - 0x0061;
  }

  /** The folded name with every Han ideograph replaced by its pinyin initial. */
  private static pinyinForm(v: number[], from: number): string {
    let out = '';
    for (let i = from; i < v.length; i++) {
      const p: number = Section.pinyin(v[i]);
      out += p >= 0 ? String.fromCharCode(0x0061 + p) : String.fromCharCode(v[i]);
    }
    return out;
  }

  /** Build a string from an Int32Array starting at `from`. Section.kt:77. */
  private static encode(v: number[], from: number): string {
    let out = '';
    for (let i = from; i < v.length; i++) {
      out += String.fromCharCode(v[i]);
    }
    return out;
  }

  /**
   * `latinFold(c, out)` — fold one accented Latin code point into base latin.
   * Returns true when consumed, false when the char is not in any fold table.
   * Section.kt:79-102.
   */
  private static latinFold(c: number, out: string[]): boolean {
    let t = '';
    if (c >= 0xC0 && c <= 0xFF) {
      t = FOLD_LATIN1.charAt(c - 0xC0);
    } else if (c >= 0x100 && c <= 0x17F) {
      t = FOLD_EXT_A.charAt(c - 0x100);
    } else if (c >= 0x1E00 && c <= 0x1EFF) {
      t = FOLD_EXT_ADD.charAt(c - 0x1E00);
    } else {
      return false;
    }
    if (t === '.') {
      return false;
    }
    if (t !== '*') {
      out.push(t);
      return true;
    }
    // Multi-char folds
    switch (c) {
      case 0xC6: case 0xE6: out.push('ae'); break;
      case 0xDE: case 0xFE: out.push('th'); break;
      case 0x132: case 0x133: out.push('ij'); break;
      case 0x152: case 0x153: out.push('oe'); break;
      case 0x1EFA: case 0x1EFB: out.push('ll'); break;
      default: out.push('ss'); break;
    }
    return true;
  }

  /** `sortForm(key)` — normalize digit runs so "a1" < "a2" < "a10". Section.kt:104-123. */
  private static sortForm(key: string): string {
    const out: string[] = [];
    let p = 0;
    while (p < key.length) {
      const c = key.charCodeAt(p);
      if (c >= 0x0030 && c <= 0x0039) {
        let q = p;
        while (q < key.length) {
          const cc = key.charCodeAt(q);
          if (cc < 0x0030 || cc > 0x0039) break;
          q++;
        }
        let d = p;
        while (d + 1 < q && key.charCodeAt(d) === 0x0030) {
          d++;
        }
        out.push(String.fromCharCode(0x0030 + Math.min(q - d, RUN_DIGITS)));
        out.push(key.substring(d, q));
        p = q;
        continue;
      }
      const consumed = Section.latinFold(c, out);
      if (!consumed) {
        out.push(String.fromCharCode(c));
      }
      p++;
    }
    return out.join('');
  }

  // --- Public API ----------------------------------------------------------

  /**
   * `key(title, ignoreThe)` — compute the SectionKey for a title.
   * Section.kt:125-155.
   *
   * 1. fold the title to lower-case, trim whitespace (ArtKey.fold)
   * 2. optionally strip a leading "the " (ignoreThe)
   * 3. build sortForm (digit-normalized + accent-folded) for ASCII
   * 4. look at first non-mark code point:
   *      a-z → letter 1..26
   *      other ASCII → letter 0 (#)
   *      kanji → its pinyin initial → letter 1..26 (this shell; the original
   *      answers the kanji section 37)
   *      kana, and everything else → letter 0 (#)
   */
  static key(title: string, ignoreThe: boolean = false): SectionKey {
    let k = artFold(title);
    if (ignoreThe && k.startsWith('the ')) {
      k = artTrim(k.substring(4));
    }
    let form = Section.sortForm(k);
    if (form !== k) {
      form = form + '\u0001' + k;
    }
    const first = form.length === 0 ? 0 : form.charCodeAt(0);
    if (first >= 0x0061 && first <= 0x007A) {
      return new SectionKey(1 + (first - 0x0061), String.fromCharCode(LATIN_RANK + (first - 0x0061)) + form);
    }
    if (first < 0x0080) {
      return new SectionKey(0, String.fromCharCode(HASH_RANK) + form);
    }

    // Non-ASCII path
    const n: number[] = [];
    for (let i = 0; i < k.length; i++) {
      n.push(artLower(Section.nfkc(k.charCodeAt(i))));
    }
    let i = 0;
    while (i < n.length && Section.kanaMark(n[i])) {
      i++;
    }
    if (i < n.length) {
      const c = n[i];
      if (i === 0 && c >= 0x0061 && c <= 0x007A) {
        return new SectionKey(1 + (c - 0x0061), String.fromCharCode(LATIN_RANK + (c - 0x0061)) + Section.encode(n, 0));
      }
      const h = Section.toHiragana(c);
      if (Section.hiragana(h)) {
        const row = Section.kanaRow(Section.baseHiragana(h));
        const folded: number[] = [];
        const hira: number[] = [];
        for (let kk = i; kk < n.length; kk++) {
          const u = n[kk];
          const hu = Section.toHiragana(u);
          if (!Section.kanaMark(u)) {
            folded.push(Section.hiragana(hu) ? Section.baseHiragana(hu) : hu);
          }
          hira.push(hu);
        }
        return new SectionKey(0,
          String.fromCharCode(HASH_RANK) + String.fromCharCode(0x30 + row)
          + Section.encode(folded, 0)
          + '\u0001'
          + Section.encode(hira, 0));
      }
      if (Section.han(c)) {
        const initial: number = Section.pinyin(c);
        if (initial >= 0) {
          return new SectionKey(1 + initial,
            String.fromCharCode(LATIN_RANK + initial)
            + Section.pinyinForm(n, i)
            + '\u0001'
            + Section.encode(n, i));
        }
        return new SectionKey(0, String.fromCharCode(HASH_RANK) + Section.encode(n, i));
      }
    }
    return new SectionKey(0, String.fromCharCode(HASH_RANK) + form);
  }

  /** `Section.compare` (Section.kt:157-166): code point order, not locale order. */
  static compare(a: string, b: string): number {
    let i = 0;
    let j = 0;
    while (i < a.length && j < b.length) {
      const ca: number = a.codePointAt(i) ?? 0;
      const cb: number = b.codePointAt(j) ?? 0;
      if (ca !== cb) {
        return ca < cb ? -1 : 1;
      }
      i += ca > 0xFFFF ? 2 : 1;
      j += cb > 0xFFFF ? 2 : 1;
    }
    const ra: number = a.length - i;
    const rb: number = b.length - j;
    return ra === rb ? 0 : (ra < rb ? -1 : 1);
  }
}
