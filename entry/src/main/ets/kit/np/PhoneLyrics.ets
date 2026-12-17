// Ported 1:1 from kit/screens/.../nowplaying/PhoneLyrics.kt (GPL-3.0-or-later).
//
// The lyric source an external session supplies when the now-playing page is
// mirroring another app's playback (the `variant` layout). The original exposes
// `mode` and `revision` as `StateFlow`s and `lyrics` as `suspend`; here `mode`
// and `revision` are read through `mode()` / `revision()` and `lyrics` returns
// directly, because the port has no dispatcher to hop to — the parse is
// synchronous either way, so the result is identical.
//
// Kept in its own file rather than in Track.ets: `offset` hands back an
// `OffsetEdit`, which lives with the offset sheet, and `LyricsModel` must be
// able to name this interface without pulling the drawing layer in behind it.

import type { OffsetEdit } from './OffsetEdit';
import { PhoneTrack } from './Track';

export interface PhoneLyrics {
  /** `mode`: whether the mirrored session wants lyrics on screen. */
  mode(): boolean;

  /** `setMode`: tells the mirrored session what the user chose. */
  setMode(on: boolean): void;

  /** `revision`: bumped when the mirrored lyrics change, so a read re-runs. */
  revision(): number;

  /** `lyrics`: the LRC text for a track, or null when there is none. */
  lyrics(t: PhoneTrack): string | null;

  /** `offsetMs`: the user's offset for a track, in ms. */
  offsetMs(t: PhoneTrack): number;

  /** `offset`: the editor for a track, or null when offsets are not offered. */
  offset(t: PhoneTrack): OffsetEdit | null;
}
