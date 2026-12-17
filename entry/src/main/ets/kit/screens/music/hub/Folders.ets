// Ported 1:1 from kit/screens/.../music/hub/Folders.kt lines 16-33
// (GPL-3.0-or-later).
//
// The folder breadcrumb: names joined with " / ", and `fitPath`, which shortens
// a long path to "... / last / segments" until it fits a pixel budget. The
// budget is measured with an injected `width64` so this file stays free of font
// machinery; `labelMax64` (Folders.kt:31) needs Scale/Tok and lives with the
// draw layer.
//
// Verified against the original Kotlin with an injected 1000-per-char width, so
// both sides measure identically (tools/gen/verify_hub.mjs).

/** `PATH_JOIN`: the breadcrumb separator. */
export const PATH_JOIN: string = ' / ';
/** `PATH_DOTS`: what a shortened path starts with. */
export const PATH_DOTS: string = '...';

/**
 * `fitPath`: shorten `path` until `width64` fits `max64`.
 *
 * Tries dropping one leading segment at a time, keeping an ellipsis in front;
 * if even the last segment is too wide, it is returned as is. A path with no
 * separator is returned unchanged - callers clip it at draw time.
 */
export function fitPath(path: string, max64: number,
  dots: string, width64: (s: string) => number): string {
  if (width64(path) <= max64) {
    return path;
  }
  let at = path.indexOf(PATH_JOIN);
  while (at >= 0) {
    const s = dots + path.substring(at);
    if (width64(s) <= max64) {
      return s;
    }
    at = path.indexOf(PATH_JOIN, at + PATH_JOIN.length);
  }
  const last = path.lastIndexOf(PATH_JOIN);
  return last < 0 ? path : path.substring(last + PATH_JOIN.length);
}

/** `labelPath`: the breadcrumb for a folder stack. */
export function labelPath(names: string[]): string {
  return names.join(PATH_JOIN);
}
