// Ported 1:1 from kit/kit/.../kit/Accent.kt (GPL-3.0-or-later).
//
// The user's accent colour. Settings offer 36 hues; `onGrid` snaps any hue to the
// nearest one on that grid, so a colour picked elsewhere (or a stale preference)
// still resolves to a real swatch. `color`/`bold` are the two things a painter
// asks for: the accent, or white when accents are switched off.
//
// Fidelity notes.
//   * `Tok.accent_hueStep.toInt()` is 10 and `Tok.accent_hueCount.toInt()` is 36;
//     the port keeps them as numbers and reads them the same way.
//   * `Math.floorDiv(hue + step / HALF, step)` is floor division, which differs
//     from truncation for negative hues. `Math.floor` reproduces it.
//   * The grid snap is `(n % count + count) % count * step`: the double modulo
//     brings a negative `n` back into range before scaling, so hue -10 snaps to
//     350 rather than -10.
//   * `Color(Tok.accent_hNN)` packs the token's ARGB long; the port stores the
//     same `number` (0xAARRGGBB), which is what every drawing call takes.
//   * `bold` copies the style with `fontWeight = Fonts.weight(Weight.Bold)`. The
//     port's style object is a plain class, so it returns a new one with the same
//     fields and the bold weight, rather than mutating.

import { Fonts, Weight } from './Fonts';
import { Tok } from '../gen/Tok';

/** `HALF`: used to centre the snap between two grid points. */
const HALF = 2;

/**
 * `Accent`: the accent colour and its grid.
 *
 * The 36 hues are the swatches the settings screen shows, in order. `hues[i]`
 * is the colour for grid position `i`, i.e. hue `i * step`.
 */
export class Accent {
  private constructor() {}

  /** `step`: the hue distance between two swatches. */
  private static readonly step_: number = Tok.accent_hueStep;

  /** `count`: how many swatches the grid has. */
  private static readonly count_: number = Tok.accent_hueCount;

  /** `defaultHue`: the hue used before the user picks one. */
  static readonly defaultHue: number = Tok.accent_hueDefault;

  /** `hues`: the 36 swatch colours, in grid order. */
  private static readonly hues_: number[] = [
    Tok.accent_h0, Tok.accent_h10, Tok.accent_h20, Tok.accent_h30,
    Tok.accent_h40, Tok.accent_h50, Tok.accent_h60, Tok.accent_h70,
    Tok.accent_h80, Tok.accent_h90, Tok.accent_h100, Tok.accent_h110,
    Tok.accent_h120, Tok.accent_h130, Tok.accent_h140, Tok.accent_h150,
    Tok.accent_h160, Tok.accent_h170, Tok.accent_h180, Tok.accent_h190,
    Tok.accent_h200, Tok.accent_h210, Tok.accent_h220, Tok.accent_h230,
    Tok.accent_h240, Tok.accent_h250, Tok.accent_h260, Tok.accent_h270,
    Tok.accent_h280, Tok.accent_h290, Tok.accent_h300, Tok.accent_h310,
    Tok.accent_h320, Tok.accent_h330, Tok.accent_h340, Tok.accent_h350,
  ];

  /**
   * `onGrid(hue)`: snap a hue to the nearest grid point, in degrees.
   *
   * The `step / HALF` offset makes the snap round to nearest rather than down;
   * the double modulo then brings a negative result back into `0..count-1`.
   *
   * `hue + step / HALF` is Int arithmetic in the original, so it wraps at 32
   * bits: `onGrid(Int.MAX_VALUE)` computes `MAX_VALUE + 5 = Int.MIN_VALUE + 4`
   * and lands on 230, not 130. `Math.trunc` + the explicit 32-bit wrap
   * reproduce that, which matters because a corrupt preference can hold any Int.
   */
  static onGrid(hue: number): number {
    const step = Accent.step_;
    const count = Accent.count_;
    const shifted = Math.trunc(hue + Math.floor(step / HALF)) | 0;
    const n = Math.floor(shifted / step) % count;
    return (n + count) % count * step;
  }

  /** `forHue(hue)`: the swatch colour for any hue. */
  static forHue(hue: number): number {
    return Accent.hues_[Accent.onGrid(hue) / Accent.step_];
  }

  /** `color(hue, off)`: the accent, or white when accents are off. */
  static color(hue: number, off: boolean): number {
    return off ? 0xFFFFFFFF : Accent.forHue(hue);
  }

  /**
   * `bold(style, off)` reduced to the one field it changes.
   *
   * The original returns `style.copy(fontWeight = Fonts.weight(Weight.Bold))` when
   * accents are off, and `style` unchanged otherwise — every other field is
   * carried over. The port has no Compose `TextStyle`; its painters keep the
   * weight as a separate number, so the faithful port of `bold` is "the bold
   * weight, or the one you passed in". Callers set that number on their own style
   * object, which is the same edit the original performs.
   */
  static boldWeight(weight: number, off: boolean): number {
    return off ? Fonts.weight(Weight.Bold) : weight;
  }
}
