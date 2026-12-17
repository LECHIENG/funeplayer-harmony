// One shared alpha convention for the drawing layer (GPL-3.0-or-later).
//
// `drawing.Brush.setAlpha` / `drawing.Pen.setAlpha` take an integer in
// [0, 255] and round a float down (SDK `@ohos.graphics.drawing.d.ts`, @since 11):
//
//     "Alpha value. The value is an integer in the range [0, 255]. If a
//      floating point number is passed in, the value is rounded down."
//
// The Compose original takes 0-1 floats, so every ported call site has to
// convert. Passing the Compose value straight through rounds 1.0 down to 1,
// which is why text and icons rendered almost black on the device before this
// helper existed. `AdjustHud.ets` / `LyricsDraw.ets` / `NpBackdrop.ets` already
// did the conversion by hand; everything else goes through here.

/** Compose's 0-1 alpha as the 0-255 integer the drawing canvas wants. */
export function alpha255(a: number): number {
  if (a <= 0) {
    return 0;
  }
  if (a >= 1) {
    return 255;
  }
  return Math.round(a * 255);
}
