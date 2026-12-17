// Ported 1:1 from kit/core/src/main/kotlin/net/seilent/funekit/core/AutoEq.kt
// (GPL-3.0-or-later) — what an imported AutoEQ profile may be called.
//
// What this file is. Three rules about a profile's name: what a file name turns
// into (`name`), whether a typed name is allowed (`validName`), and the folded
// key two names are compared by (`foldKey`). No drawing and no Compose in it.
//
// Fidelity notes.
//   * Kotlin's `object` has no ArkTS counterpart, so the three functions are
//     static members of a class, the way `OffsetSheet`'s are. `name` is
//     `nameOf`: a static `name` collides with `Function.name`, which ArkTS
//     rejects (`Static property 'name' conflicts with built-in property
//     'Function.name'`).
//   * `n.toByteArray(Charsets.UTF_8)` is walked by hand: `bytesOf` yields the
//     same byte values, because the port must not depend on a platform text
//     encoder existing (the same reason `searchBytes` counts by hand). An
//     unpaired surrogate encodes as U+FFFD there; `validName` rejects any name
//     that is not well formed, so how a malformed one encodes never changes the
//     answer.
//   * `wellFormed(n)` (kotlin.text) is true when no surrogate is unpaired.
//   * `endsWith(".txt", ignoreCase = true)` is `toLowerCase().endsWith('.txt')`,
//     which for ASCII behaves identically.
//   * `foldKey` folds by code unit, as `n.forEach { append(...) }` does over
//     `Char`s; a surrogate pair passes through untouched.

/** `AutoEq` (AutoEq.kt:3-25). */
export class AutoEq {
  private static readonly NAME_MAX_BYTES: number = 64;
  private static readonly SUFFIXES: string[] = [' ParametricEQ', ' GraphicEQ'];
  private static readonly RESERVED: Set<string> = new Set<string>(['off', 'flat', 'custom']);

  /** `name(file)` (AutoEq.kt:8-13): the profile name a file name means. */
  static nameOf(file: string): string {
    let n = file.trim();
    if (n.toLowerCase().endsWith('.txt')) {
      n = n.substring(0, n.length - 4);
    }
    for (let i = 0; i < AutoEq.SUFFIXES.length; i++) {
      const s = AutoEq.SUFFIXES[i];
      if (n.endsWith(s)) {
        n = n.substring(0, n.length - s.length);
      }
    }
    return n.trim();
  }

  /** `validName(n)` (AutoEq.kt:15-22): may a preset be called this? */
  static validName(n: string): boolean {
    const bytes = bytesOf(n);
    if (bytes.length === 0 || bytes.length > AutoEq.NAME_MAX_BYTES || !wellFormed(n)) {
      return false;
    }
    for (let i = 0; i < bytes.length; i++) {
      const b = bytes[i] & 0xff;
      if (b < 0x20 || b === 0x7f) {
        return false;
      }
    }
    if (n.indexOf('/') >= 0 || n.startsWith('.') || n.startsWith(' ') || n.endsWith(' ')) {
      return false;
    }
    for (let i = 0; i < AutoEq.SUFFIXES.length; i++) {
      if (n.endsWith(AutoEq.SUFFIXES[i])) {
        return false;
      }
    }
    return !AutoEq.RESERVED.has(AutoEq.foldKey(n));
  }

  /** `foldKey(n)` (AutoEq.kt:24): the name with `A..Z` folded to `a..z`. */
  static foldKey(n: string): string {
    let out = '';
    for (let i = 0; i < n.length; i++) {
      const c = n.charCodeAt(i);
      out += (c >= 65 && c <= 90) ? String.fromCharCode(c + 32) : n.charAt(i);
    }
    return out;
  }
}

/** `n.toByteArray(Charsets.UTF_8)`: the UTF-8 bytes of a text, as numbers. */
function bytesOf(s: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xC0 | (c >> 6), 0x80 | (c & 0x3F));
    } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1);
      if (d >= 0xDC00 && d <= 0xDFFF) {
        const cp = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
        out.push(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F), 0x80 | ((cp >> 6) & 0x3F),
          0x80 | (cp & 0x3F));
        i++;
      } else {
        out.push(0xEF, 0xBF, 0xBD);
      }
    } else if (c >= 0xD800 && c <= 0xDFFF) {
      out.push(0xEF, 0xBF, 0xBD);
    } else {
      out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
    }
  }
  return out;
}

/** `wellFormed(n)` (kotlin.text): is every surrogate part of a pair? */
function wellFormed(s: string): boolean {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c >= 0xD800 && c <= 0xDBFF) {
      if (i + 1 >= s.length) {
        return false;
      }
      const d = s.charCodeAt(i + 1);
      if (d < 0xDC00 || d > 0xDFFF) {
        return false;
      }
      i++;
    } else if (c >= 0xDC00 && c <= 0xDFFF) {
      return false;
    }
  }
  return true;
}
