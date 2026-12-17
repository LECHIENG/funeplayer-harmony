// The two row titles that are not track names, from hub/HubPaint.kt:50-51.
//
// They live in their own file because both the hub panes and the playlist row
// helpers compare against them, and the hub package already imports the helpers:
// putting them here keeps that one-way.

/** `NOW_PLAYING`: row 0 of the playlists pivot. */
export const NOW_PLAYING: string = 'now playing';

/** `FAVORITES`: row 1 of the playlists pivot. */
export const FAVORITES: string = 'favorites';
