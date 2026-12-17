// Ported 1:1 from kit/screens/.../music/nowplaying/LyricsForm.kt (GPL-3.0-or-later).
//
// What this file is. The three small enums that decide which lyrics surface the
// now-playing page shows, and the one function that picks between them:
// `LyricsStyle` (what the user picked in settings), `NoSynced` (what to do when a
// track has no synced lyrics) and `LyricsForm` (what the page draws).
//
// What is still missing, and why. Nothing in the port reads these yet. The
// settings page's `screens` pivot needs `Look`, and `Look` has a `lyricsStyle` and
// a `noSynced` field; the now-playing page's lyrics layer is not ported either.
// This slice lands the types so `Look` can.
//
// Fidelity notes.
//   * `internal fun lyricsForm` is exported here: ArkTS has no module-internal
//     visibility for a function another file may need.
//   * The enums are the port's plain int enums, in the Kotlin declaration order,
//     so an `ordinal` is the value itself.

/** `LyricsStyle`: how lyrics mode looks. */
export enum LyricsStyle {
  Text,
  Mv,
}

/** `NoSynced`: what lyrics mode shows when a track has no synced lyrics. */
export enum NoSynced {
  Saver,
  Text,
}

/** `LyricsForm`: the surface the now-playing page draws. */
export enum LyricsForm {
  Normal,
  Text,
  Mv,
  Zune,
}

/** `lyricsForm(style, noSynced, on, timed, any)` (LyricsForm.kt:9-16). */
export function lyricsForm(style: LyricsStyle, noSynced: NoSynced, on: boolean, timed: boolean,
  any: boolean): LyricsForm {
  if (style === LyricsStyle.Text) {
    return on && timed ? LyricsForm.Text : LyricsForm.Normal;
  }
  if (!on) {
    return LyricsForm.Normal;
  }
  if (timed) {
    return LyricsForm.Mv;
  }
  if (noSynced === NoSynced.Saver) {
    return LyricsForm.Zune;
  }
  if (any) {
    return LyricsForm.Text;
  }
  return LyricsForm.Normal;
}
