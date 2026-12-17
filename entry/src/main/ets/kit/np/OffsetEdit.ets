// Ported 1:1 from kit/screens/.../nowplaying/OffsetSheet.kt (GPL-3.0-or-later).
//
// `OffsetEdit` lives in its own file rather than with `OffsetSheet` so that
// `PhoneLyrics` can name it without importing the sheet — and through the sheet
// the whole drawing layer, which would close an import cycle back into
// `LyricsModel`.

export interface OffsetEdit {
  readonly shownMs: number;

  readonly editing: boolean;

  readonly hasEntry: boolean;

  begin(): void;

  step(d: number): void;

  coarse(d: number): void;

  keep(): void;

  restore(): void;

  entry(adjust: boolean): void;

  end(): void;
}
