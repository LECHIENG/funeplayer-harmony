// Ported 1:1 from kit/core/.../core/ArtKey.kt (GPL-3.0-or-later).
//
// ArtKey provides three string helpers used by Section.key() to fold names
// before grouping: lower() strips case, trim() strips surrounding whitespace,
// and fold() applies both. The Kotlin original is an `object` with
// `internal` methods (package-private), so this file exists solely for Section.ets
// to import; nothing else should depend on it.

/**
 * `ArtKey`: case-folding and whitespace helpers for alphabetical grouping.
 *
 * Three functions:
 *   * `lower(code)` — fold one code point to lower case, covering Latin, Greek, Cyrillic
 *     (Kotlin ArtKey:4-10)
 *   * `trim(s)` — strip leading/trailing whitespace (ArtKey:13-19)
 *   * `fold(s)` — `foldLower(trim(s))`, i.e. trim then lower every code point (ArtKey:23)
 *
 * The Kotlin original also has `foldLower` (ArtKey:21), which we keep as a free function.
 */

/** `lower(c)` — fold one code point to lower case. ArtKey.kt:4-10. */
export function lower(c: number): number {
  // A-Z → a-z
  if (c >= 0x0041 && c <= 0x005A) {
    return c + 32;
  }
  // Latin-1 supplement & extended: 0xC0..0xDE except 0xD7 (×)
  if (c >= 0x00C0 && c <= 0x00DE && c !== 0x00D7) {
    return c + 32;
  }
  // Greek uppercase 0x391..0x3A9 except 0x3A2
  if (c >= 0x0391 && c <= 0x03A9 && c !== 0x03A2) {
    return c + 32;
  }
  // Cyrillic A..Я → а..я
  if (c >= 0x0410 && c <= 0x042F) {
    return c + 32;
  }
  // Cyrillic extended А..Ԑ → а..ԥ (+80)
  if (c >= 0x0400 && c <= 0x040F) {
    return c + 80;
  }
  return c;
}

/** `trim(s)` — strip leading/trailing whitespace. ArtKey.kt:13-19. */
export function trim(s: string): string {
  let a = 0;
  let b = s.length;
  while (a < b && s.charCodeAt(a) <= 0x20) {
    a++;
  }
  while (b > a && s.charCodeAt(b - 1) <= 0x20) {
    b--;
  }
  return s.substring(a, b);
}

/** `foldLower(s)` — fold every code point to lower. ArtKey.kt:21. */
export function foldLower(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    out += String.fromCharCode(lower(s.charCodeAt(i)));
  }
  return out;
}

/** `fold(s)` — trim + foldLower. ArtKey.kt:23. */
export function fold(s: string): string {
  return foldLower(trim(s));
}
