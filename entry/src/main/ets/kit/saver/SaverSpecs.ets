// Ported 1:1 from kit/kit/src/main/kotlin/net/seilent/funekit/kit/saver/SaverSpecs.kt
// (GPL-3.0-or-later). The scene grammar is data: fifteen scenes, ninety specs.
// Every size, speed, offset and duration below is read from the same token the
// Kotlin does — board values are layout units (multiply by ppu for px), the
// Tok motion values are seconds or milliseconds exactly as the original uses
// them (`secsMs` for lengths and `inAt`, plain ms for whoosh/entry/fade/gap).
//
// Units in this file:
//   * size/across/tall/join/period/gap/shift/trail/split/roll/touch/on/off/roll
//     are layout units, as in the Kotlin (`fx(b.saverXxx)`).
//   * speed is layout units per second (`fx(b.motion_saverXxxSpeed)`).
//   * inAt is seconds (`fx(Tok.motion_saverXxxIn)`).
//   * whoosh/shiftT/fadeT are milliseconds (`fx(Tok.motion_saverXxxWhoosh)`).

import { Board } from '../../gen/TokBoard';
import { Tok } from '../../gen/Tok';
import { Weight } from '../Fonts';

export enum SaverScene { A, B, D, E, F, H, S1, K, P, R, J, L, M, N, Q }

export enum SaverStage { Scene, Whoosh, Gap, Cut, In, Hold, Out, Black }

export enum Src { None, Title, Artist, Album, Time, First, Art }

export enum Look { Plain, Eased, Slide }

/** Angles, in degrees, as the original's `0`, `DIAG`, `-DIAG`, `UP`. */
export const HOR: number = 0;
export const DIAG: number = -45;
export const ANTI: number = 45;
export const UP: number = -90;

const A3_PIECES: number = 5;
const B3_PIECES: number = 4;
const E3_PIECES: number = 2;
const H8_PIECES: number = 5;
const S5_PIECES: number = 4;
const K4_PIECES: number = 5;
const P2_PIECES: number = 3;
const R2_PIECES: number = 6;
const R3_PIECES: number = 3;

export class Spec {
  scene: SaverScene;
  angle: number;
  src: Src;
  src2: Src;
  w: Weight;
  w2: Weight;
  size: number;
  speed: number;
  inAt: number;
  across: number;
  whoosh: number;
  repeat: boolean;
  look: Look;
  on: number = 0;
  off: number = 0;
  tall: number = 0;
  pieces: number = 0;
  join: number = 0;
  period: number = 0;
  gap: number = 0;
  shift: number = 0;
  shiftT: number = 0;
  fadeT: number = 0;
  trail: number = 0;
  top: boolean = false;
  tail: boolean = false;
  even: boolean = false;
  split: number = 0;
  roll: number = 0;
  touch: number = 0;
  nominal: boolean = false;

  constructor(scene: SaverScene, angle: number, src: Src, src2: Src, w: Weight, w2: Weight,
    size: number, speed: number, inAt: number, across: number, whoosh: number,
    repeat: boolean, look: Look) {
    this.scene = scene;
    this.angle = angle;
    this.src = src;
    this.src2 = src2;
    this.w = w;
    this.w2 = w2;
    this.size = size;
    this.speed = speed;
    this.inAt = inAt;
    this.across = across;
    this.whoosh = whoosh;
    this.repeat = repeat;
    this.look = look;
  }
}

export function weightOf(style: string): Weight {
  if (style === 'Light') {
    return Weight.Light;
  }
  if (style === 'Bold') {
    return Weight.Bold;
  }
  if (style === 'SemiLight') {
    return Weight.SemiLight;
  }
  return Weight.Regular;
}

/** `length(scene)`, in seconds. */
export function lengthOf(scene: SaverScene): number {
  switch (scene) {
    case SaverScene.A:
      return Tok.motion_saverALength;
    case SaverScene.B:
      return Tok.motion_saverBLength;
    case SaverScene.D:
      return Tok.motion_saverDLength;
    case SaverScene.E:
      return Tok.motion_saverELength;
    case SaverScene.F:
      return Tok.motion_saverFLength;
    case SaverScene.H:
      return Tok.motion_saverHLength;
    case SaverScene.S1:
      return Tok.motion_saverSLength;
    case SaverScene.K:
      return Tok.motion_saverKLength;
    case SaverScene.P:
      return Tok.motion_saverPLength;
    case SaverScene.R:
      return Tok.motion_saverRLength;
    case SaverScene.J:
      return Tok.motion_saverJLength;
    case SaverScene.L:
      return Tok.motion_saverLLength;
    case SaverScene.M:
      return Tok.motion_saverMLength;
    case SaverScene.N:
      return Tok.motion_saverNLength;
    default:
      return Tok.motion_saverQLength;
  }
}

/** `specsOf(board)`: the ninety-spec table, in the original's order. */
export function specsOf(b: Board): Spec[] {
  const out: Spec[] = [];
  let s: Spec;

  // ---- A: a crossed pair of diagonals.
  s = new Spec(SaverScene.A, DIAG, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverA1Speed, Tok.motion_saverA1In, b.saverA1Across,
    b.motion_saverA1Whoosh, false, Look.Eased);
  s.shift = b.saverA1Shift;
  s.shiftT = Tok.motion_saverA1Entry;
  out.push(s);

  s = new Spec(SaverScene.A, DIAG, Src.Album, Src.Artist, Weight.Regular, Weight.Regular,
    b.saverRow, b.motion_saverA2Speed, Tok.motion_saverA2In, b.saverA2Across,
    b.motion_saverA2Whoosh, true, Look.Plain);
  s.gap = b.saverA2Gap;
  out.push(s);

  s = new Spec(SaverScene.A, DIAG, Src.Album, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverA3Speed, Tok.motion_saverA3In, b.saverA3Across,
    b.motion_saverA3Whoosh, true, Look.Plain);
  s.pieces = A3_PIECES;
  s.gap = b.saverA3Gap;
  s.split = b.saverA3Split;
  out.push(s);

  out.push(new Spec(SaverScene.A, DIAG, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverA4Speed, Tok.motion_saverA4In, b.saverA4Across,
    b.motion_saverA4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.A, DIAG, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileA5, b.motion_saverA5Speed, Tok.motion_saverA5In, b.saverA5Across,
    b.motion_saverA5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.A, ANTI, Src.Time, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverDigits, b.motion_saverA6Speed, Tok.motion_saverA6In, b.saverA6Across,
    b.motion_saverA6Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.A, ANTI, Src.Title, Src.None, Weight.Bold, Weight.Bold,
    b.saverRow, b.motion_saverA7Speed, Tok.motion_saverA7In, b.saverA7Across,
    b.motion_saverA7Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.A, ANTI, Src.Time, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverDigits, b.motion_saverA8Speed, Tok.motion_saverA8In, b.saverA8Across,
    b.motion_saverA8Whoosh, false, Look.Plain));

  // ---- B.
  out.push(new Spec(SaverScene.B, ANTI, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverB1Size, b.motion_saverB1Speed, Tok.motion_saverB1In, b.saverB1Across,
    b.motion_saverB1Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.B, ANTI, Src.Artist, Src.Album, Weight.Regular, Weight.Regular,
    b.saverRow, b.motion_saverB2Speed, Tok.motion_saverB2In, b.saverB2Across,
    b.motion_saverB2Whoosh, true, Look.Plain));

  s = new Spec(SaverScene.B, ANTI, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverB3Speed, b.motion_saverB3In, b.saverB3Across,
    b.motion_saverB3Whoosh, true, Look.Plain);
  s.pieces = B3_PIECES;
  s.gap = b.saverB3Gap;
  s.split = b.saverB3Split;
  out.push(s);

  s = new Spec(SaverScene.B, ANTI, Src.Album, Src.Time, Weight.Regular, Weight.SemiLight,
    b.saverLargeCjk, b.motion_saverB4Speed, Tok.motion_saverB4In, b.saverB4Across,
    b.motion_saverB4Whoosh, true, Look.Plain);
  s.period = b.saverB4Period;
  out.push(s);

  out.push(new Spec(SaverScene.B, ANTI, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileB5, b.motion_saverB5Speed, Tok.motion_saverB5In, b.saverB5Across,
    b.motion_saverB5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.B, DIAG, Src.Time, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverDigits, b.motion_saverB6Speed, Tok.motion_saverB6In, b.saverB6Across,
    b.motion_saverB6Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.B, DIAG, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileB7, b.motion_saverB7Speed, Tok.motion_saverB7In, b.saverB7Across,
    b.motion_saverB7Whoosh, false, Look.Plain));

  // ---- D: the giant time.
  s = new Spec(SaverScene.D, ANTI, Src.Time, Src.Album, Weight.SemiLight, Weight.Bold,
    b.saverGiantDigits, b.motion_saverD1Speed, Tok.motion_saverD1In, b.saverD1Across,
    b.motion_saverD1Whoosh, false, Look.Plain);
  s.join = b.saverD1Join;
  out.push(s);

  out.push(new Spec(SaverScene.D, ANTI, Src.Artist, Src.Album, Weight.Regular, Weight.Regular,
    b.saverRow, b.motion_saverD2Speed, Tok.motion_saverD2In, b.saverD2Across,
    b.motion_saverD2Whoosh, true, Look.Plain));

  s = new Spec(SaverScene.D, ANTI, Src.Album, Src.Title, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverD3Speed, b.motion_saverD3In, b.saverD3Across,
    b.motion_saverD3Whoosh, true, Look.Plain);
  s.gap = b.saverD3Gap;
  s.split = b.saverD3Split;
  out.push(s);

  out.push(new Spec(SaverScene.D, ANTI, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverD4Size, b.motion_saverD4Speed, Tok.motion_saverD4In, b.saverD4Across,
    b.motion_saverD4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.D, ANTI, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileD5, b.motion_saverD5Speed, Tok.motion_saverD5In, b.saverD5Across,
    b.motion_saverD5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.D, DIAG, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileD6, b.motion_saverD6Speed, b.motion_saverD6In, b.saverD6Across,
    b.motion_saverD6Whoosh, false, Look.Plain));

  // ---- E: stacked horizontals.
  s = new Spec(SaverScene.E, HOR, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverE1Speed, Tok.motion_saverE1In, b.saverE1Across,
    b.motion_saverE1Whoosh, true, Look.Eased);
  s.shift = b.saverE1Shift;
  s.shiftT = Tok.motion_saverE1Entry;
  s.fadeT = Tok.motion_saverE1Fade;
  out.push(s);

  s = new Spec(SaverScene.E, HOR, Src.Album, Src.Title, Weight.Regular, Weight.Bold,
    b.saverRowE, b.motion_saverE2Speed, Tok.motion_saverE2In, b.saverE2Across,
    b.motion_saverE2Whoosh, true, Look.Plain);
  s.period = b.saverE2Period;
  s.even = true;
  s.nominal = true;
  out.push(s);

  s = new Spec(SaverScene.E, HOR, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmallE, b.motion_saverE3Speed, Tok.motion_saverE3In, b.saverE3Across,
    b.motion_saverE3Whoosh, true, Look.Plain);
  s.pieces = E3_PIECES;
  s.gap = b.saverE3Gap;
  out.push(s);

  s = new Spec(SaverScene.E, HOR, Src.Title, Src.Time, weightOf(Tok.type_saverFourth_style),
    Weight.Bold, b.type_saverFourth_size, b.motion_saverE4Speed, Tok.motion_saverE4In,
    b.saverFourthBaseline, b.motion_saverE4Whoosh, true, Look.Plain);
  s.touch = b.saverE4Touch;
  out.push(s);

  s = new Spec(SaverScene.E, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileE5, b.motion_saverE5Speed, Tok.motion_saverE5In, b.saverE5Across,
    b.motion_saverE5Whoosh, false, Look.Plain);
  s.on = Tok.motion_saverE5On;
  s.off = Tok.motion_saverE5Off;
  s.tall = b.saverTileE5Tall;
  out.push(s);

  // ---- F: the slide-in pair.
  s = new Spec(SaverScene.F, ANTI, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverLarge, b.motion_saverF1Speed, Tok.motion_saverF1In, b.saverF1Across,
    b.motion_saverF1Whoosh, true, Look.Slide);
  s.gap = b.saverF1Gap;
  s.shift = b.saverF1Shift;
  s.shiftT = Tok.motion_saverF1Entry;
  s.fadeT = Tok.motion_saverFFade;
  s.trail = b.saverF1Trail;
  s.tail = true;
  out.push(s);

  s = new Spec(SaverScene.F, ANTI, Src.Album, Src.None, Weight.Bold, Weight.Bold,
    b.saverF2Size, b.motion_saverF2Speed, Tok.motion_saverF2In, b.saverF2Across,
    b.motion_saverF2Whoosh, true, Look.Slide);
  s.gap = b.saverF2Gap;
  s.shift = b.saverF2Shift;
  s.shiftT = Tok.motion_saverF2Entry;
  s.fadeT = Tok.motion_saverFFade;
  s.trail = b.saverF2Trail;
  s.tail = true;
  out.push(s);

  out.push(new Spec(SaverScene.F, ANTI, Src.First, Src.None, Weight.Bold, Weight.Bold,
    b.saverGiantCjk, b.motion_saverF3Speed, b.motion_saverF3In, b.saverF3Across,
    b.motion_saverF3Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.F, DIAG, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileF4, b.motion_saverF4Speed, Tok.motion_saverF4In, b.saverF4Across,
    b.motion_saverF4Whoosh, false, Look.Plain));

  s = new Spec(SaverScene.F, ANTI, Src.Album, Src.Title, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverF5Speed, b.motion_saverF5In, b.saverF5Across,
    b.motion_saverF5Whoosh, true, Look.Plain);
  s.gap = b.saverF5Gap;
  s.split = b.saverF5Split;
  out.push(s);

  // ---- H: horizontals with a giant first letter.
  s = new Spec(SaverScene.H, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileH1, b.motion_saverH1Speed, Tok.motion_saverH1In, b.saverH1Across,
    b.motion_saverH1Whoosh, false, Look.Slide);
  s.shift = b.saverH1Shift;
  s.shiftT = Tok.motion_saverH1Entry;
  s.fadeT = Tok.motion_saverH1Fade;
  s.roll = b.saverH1Roll;
  out.push(s);

  s = new Spec(SaverScene.H, HOR, Src.First, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverH2Speed, Tok.motion_saverH2In, b.saverH2Across,
    b.motion_saverH2Whoosh, false, Look.Plain);
  s.top = true;
  out.push(s);

  out.push(new Spec(SaverScene.H, HOR, Src.Album, Src.Title, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverH3Speed, Tok.motion_saverH3In, b.saverH3Across,
    b.motion_saverH3Whoosh, true, Look.Plain));

  s = new Spec(SaverScene.H, HOR, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverH4Speed, Tok.motion_saverH4In, b.saverH4Across,
    b.motion_saverH4Whoosh, true, Look.Plain);
  s.top = true;
  out.push(s);

  out.push(new Spec(SaverScene.H, HOR, Src.Artist, Src.None, Weight.Bold, Weight.Bold,
    b.saverLargeBlack, b.motion_saverH5Speed, Tok.motion_saverH5In, b.saverH5Across,
    b.motion_saverH5Whoosh, true, Look.Plain));

  s = new Spec(SaverScene.H, HOR, Src.Album, Src.Title, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverH6Speed, Tok.motion_saverH6In, b.saverH6Across,
    b.motion_saverH6Whoosh, true, Look.Plain);
  s.gap = b.saverH6Gap;
  s.split = b.saverH6Split;
  out.push(s);

  out.push(new Spec(SaverScene.H, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileH7, b.motion_saverH7Speed, Tok.motion_saverH7In, b.saverH7Across,
    b.motion_saverH7Whoosh, false, Look.Plain));

  s = new Spec(SaverScene.H, HOR, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverH8Speed, Tok.motion_saverH8In, b.saverH8Across,
    b.motion_saverH8Whoosh, true, Look.Plain);
  s.pieces = H8_PIECES;
  out.push(s);

  // ---- S1: vertical type.
  out.push(new Spec(SaverScene.S1, UP, Src.Title, Src.None, Weight.Bold, Weight.Bold,
    b.saverS1Size, b.motion_saverS1Speed, Tok.motion_saverS1In, b.saverS1Across,
    b.motion_saverS1Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.S1, UP, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverS2Speed, Tok.motion_saverS2In, b.saverS2Across,
    b.motion_saverS2Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.S1, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileS3, b.motion_saverS3Speed, Tok.motion_saverS3In, b.saverS3Across,
    b.motion_saverS3Whoosh, false, Look.Plain));

  s = new Spec(SaverScene.S1, HOR, Src.Title, Src.Album, Weight.SemiLight, Weight.Bold,
    b.saverS4Size, b.motion_saverS4Speed, Tok.motion_saverS4In, b.saverS4Across,
    b.motion_saverS4Whoosh, true, Look.Plain);
  s.period = b.saverS4Period;
  out.push(s);

  s = new Spec(SaverScene.S1, HOR, Src.Title, Src.Time, Weight.Bold, Weight.Bold,
    b.saverS5Size, b.motion_saverS5Speed, Tok.motion_saverS5In, b.saverS5Across,
    b.motion_saverS5Whoosh, true, Look.Plain);
  s.pieces = S5_PIECES;
  out.push(s);

  out.push(new Spec(SaverScene.S1, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileS6, b.motion_saverS6Speed, Tok.motion_saverS6In, b.saverS6Across,
    b.motion_saverS6Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.S1, HOR, Src.Artist, Src.None, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverS7Speed, Tok.motion_saverS7In, b.saverS7Across,
    b.motion_saverS7Whoosh, false, Look.Plain));

  // ---- K.
  s = new Spec(SaverScene.K, HOR, Src.Album, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverK1Speed, Tok.motion_saverK1In, b.saverK1Across,
    b.motion_saverK1Whoosh, true, Look.Eased);
  s.shift = b.saverK1Shift;
  s.shiftT = Tok.motion_saverK1Entry;
  s.fadeT = Tok.motion_saverK1Fade;
  s.top = true;
  out.push(s);

  s = new Spec(SaverScene.K, HOR, Src.Album, Src.Artist, Weight.Bold, Weight.SemiLight,
    b.saverRowE, b.motion_saverK2Speed, Tok.motion_saverK2In, b.saverK2Across,
    b.motion_saverK2Whoosh, true, Look.Plain);
  s.gap = b.saverK2Gap;
  s.split = b.saverK2Split;
  s.roll = b.saverK2Roll;
  out.push(s);

  out.push(new Spec(SaverScene.K, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileK3, b.motion_saverK3Speed, Tok.motion_saverK3In, b.saverK3Across,
    b.motion_saverK3Whoosh, false, Look.Plain));

  s = new Spec(SaverScene.K, HOR, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverK4Speed, Tok.motion_saverK4In, b.saverK4Across,
    b.motion_saverK4Whoosh, true, Look.Plain);
  s.pieces = K4_PIECES;
  out.push(s);

  out.push(new Spec(SaverScene.K, HOR, Src.Album, Src.Title, Weight.SemiLight, Weight.SemiLight,
    b.saverLarge, b.motion_saverK5Speed, Tok.motion_saverK5In, b.saverK5Across,
    b.motion_saverK5Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.K, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileK6, b.motion_saverK6Speed, Tok.motion_saverK6In, b.saverK6Across,
    b.motion_saverK6Whoosh, false, Look.Plain));

  // ---- P.
  s = new Spec(SaverScene.P, HOR, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverP1Speed, Tok.motion_saverP1In, b.saverP1Across,
    b.motion_saverP1Whoosh, true, Look.Slide);
  s.shift = b.saverP1Shift;
  s.shiftT = Tok.motion_saverP1Entry;
  s.fadeT = Tok.motion_saverP1Fade;
  s.top = true;
  out.push(s);

  s = new Spec(SaverScene.P, HOR, Src.Album, Src.Title, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverP2Speed, Tok.motion_saverP2In, b.saverP2Across,
    b.motion_saverP2Whoosh, true, Look.Plain);
  s.pieces = P2_PIECES;
  s.gap = b.saverP2Gap;
  s.split = b.saverP2Split;
  out.push(s);

  out.push(new Spec(SaverScene.P, HOR, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverLargeCjk, b.motion_saverP3Speed, Tok.motion_saverP3In, b.saverP3Across,
    b.motion_saverP3Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.P, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileP4, b.motion_saverP4Speed, Tok.motion_saverP4In, b.saverP4Across,
    b.motion_saverP4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.P, HOR, Src.Artist, Src.None, Weight.Bold, Weight.Bold,
    b.saverS5Size, b.motion_saverP5Speed, Tok.motion_saverP5In, b.saverP5Across,
    b.motion_saverP5Whoosh, false, Look.Plain));

  // ---- R.
  s = new Spec(SaverScene.R, HOR, Src.Album, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverR1Size, b.motion_saverR1Speed, Tok.motion_saverR1In, b.saverR1Across,
    b.motion_saverR1Whoosh, true, Look.Slide);
  s.shift = b.saverR1Shift;
  s.shiftT = Tok.motion_saverR1Entry;
  out.push(s);

  s = new Spec(SaverScene.R, HOR, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverLargeCjk, b.motion_saverR2Speed, Tok.motion_saverR2In, b.saverR2Across,
    b.motion_saverR2Whoosh, true, Look.Plain);
  s.pieces = R2_PIECES;
  out.push(s);

  s = new Spec(SaverScene.R, HOR, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverR3Size, b.motion_saverR3Speed, Tok.motion_saverR3In, b.saverR3Across,
    b.motion_saverR3Whoosh, true, Look.Plain);
  s.pieces = R3_PIECES;
  out.push(s);

  out.push(new Spec(SaverScene.R, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileR4, b.motion_saverR4Speed, Tok.motion_saverR4In, b.saverR4Across,
    b.motion_saverR4Whoosh, false, Look.Plain));

  // ---- J.
  s = new Spec(SaverScene.J, DIAG, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverB1Size, b.motion_saverJ1Speed, Tok.motion_saverJ1In, b.saverJ1Across,
    b.motion_saverJ1Whoosh, true, Look.Eased);
  s.gap = b.saverF1Gap;
  s.shift = b.saverA1Shift;
  s.shiftT = Tok.motion_saverA1Entry;
  out.push(s);

  s = new Spec(SaverScene.J, DIAG, Src.Artist, Src.Album, Weight.Regular, Weight.Regular,
    b.saverRow, b.motion_saverJ2Speed, Tok.motion_saverJ2In, b.saverJ2Across,
    b.motion_saverJ2Whoosh, true, Look.Plain);
  s.gap = b.saverF2Gap;
  out.push(s);

  s = new Spec(SaverScene.J, DIAG, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverLarge, b.motion_saverJ3Speed, Tok.motion_saverJ3In, b.saverJ3Across,
    b.motion_saverJ3Whoosh, true, Look.Plain);
  s.gap = b.saverF1Gap;
  out.push(s);

  out.push(new Spec(SaverScene.J, DIAG, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileM, b.motion_saverJ4Speed, Tok.motion_saverJ4In, b.saverJ4Across,
    b.motion_saverJ4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.J, DIAG, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverJ5Speed, Tok.motion_saverJ5In, b.saverJ5Across,
    b.motion_saverJ5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.J, ANTI, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileM, b.motion_saverJ6Speed, Tok.motion_saverJ6In, b.saverJ6Across,
    b.motion_saverJ6Whoosh, false, Look.Plain));

  // ---- L.
  s = new Spec(SaverScene.L, DIAG, Src.Album, Src.Time, Weight.Bold, Weight.SemiLight,
    b.saverGiantDigits, b.motion_saverL1Speed, Tok.motion_saverL1In, b.saverL1Across,
    b.motion_saverL1Whoosh, true, Look.Eased);
  s.gap = b.saverF1Gap;
  s.shift = b.saverA1Shift;
  s.shiftT = Tok.motion_saverA1Entry;
  out.push(s);

  out.push(new Spec(SaverScene.L, DIAG, Src.Artist, Src.Title, Weight.Regular, Weight.Regular,
    b.saverRow, b.motion_saverL2Speed, Tok.motion_saverL2In, b.saverL2Across,
    b.motion_saverL2Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.L, DIAG, Src.Album, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverL3Speed, Tok.motion_saverL3In, b.saverL3Across,
    b.motion_saverL3Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.L, DIAG, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverLarge, b.motion_saverL4Speed, Tok.motion_saverL4In, b.saverL4Across,
    b.motion_saverL4Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.L, ANTI, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileS, b.motion_saverL5Speed, Tok.motion_saverL5In, b.saverL5Across,
    b.motion_saverL5Whoosh, false, Look.Plain));

  // ---- M: the clock.
  s = new Spec(SaverScene.M, HOR, Src.Time, Src.Album, Weight.SemiLight, Weight.Bold,
    b.saverGiantDigits, b.motion_saverM1Speed, Tok.motion_saverM1In, b.saverM1Across,
    b.motion_saverM1Whoosh, true, Look.Eased);
  s.shift = b.saverE1Shift;
  s.shiftT = Tok.motion_saverE1Entry;
  out.push(s);

  out.push(new Spec(SaverScene.M, HOR, Src.Title, Src.None, Weight.Bold, Weight.Bold,
    b.saverRowE, b.motion_saverM2Speed, Tok.motion_saverM2In, b.saverM2Across,
    b.motion_saverM2Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.M, HOR, Src.Artist, Src.None, Weight.Bold, Weight.Bold,
    b.saverLargeBlack, b.motion_saverM3Speed, Tok.motion_saverM3In, b.saverM3Across,
    b.motion_saverM3Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.M, HOR, Src.Album, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverM4Speed, Tok.motion_saverM4In, b.saverM4Across,
    b.motion_saverM4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.M, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileM, b.motion_saverM5Speed, Tok.motion_saverM5In, b.saverM5Across,
    b.motion_saverM5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.M, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileM, b.motion_saverM6Speed, Tok.motion_saverM6In, b.saverM6Across,
    b.motion_saverM6Whoosh, false, Look.Plain));

  // ---- N.
  s = new Spec(SaverScene.N, HOR, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverGiant, b.motion_saverN1Speed, Tok.motion_saverN1In, b.saverN1Across,
    b.motion_saverN1Whoosh, true, Look.Eased);
  s.shift = b.saverE1Shift;
  s.shiftT = Tok.motion_saverE1Entry;
  out.push(s);

  out.push(new Spec(SaverScene.N, HOR, Src.Album, Src.None, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverN2Speed, Tok.motion_saverN2In, b.saverN2Across,
    b.motion_saverN2Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.N, HOR, Src.Title, Src.Time, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverN3Speed, Tok.motion_saverN3In, b.saverN3Across,
    b.motion_saverN3Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.N, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileM, b.motion_saverN4Speed, Tok.motion_saverN4In, b.saverN4Across,
    b.motion_saverN4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.N, UP, Src.Title, Src.None, Weight.Bold, Weight.Bold,
    b.saverRowE, b.motion_saverN5Speed, Tok.motion_saverN5In, b.saverN5Across,
    b.motion_saverN5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.N, UP, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverN6Speed, Tok.motion_saverN6In, b.saverN6Across,
    b.motion_saverN6Whoosh, false, Look.Plain));

  // ---- Q.
  s = new Spec(SaverScene.Q, HOR, Src.Time, Src.Album, Weight.SemiLight, Weight.Bold,
    b.saverGiantDigits, b.motion_saverQ1Speed, Tok.motion_saverQ1In, b.saverQ1Across,
    b.motion_saverQ1Whoosh, true, Look.Slide);
  s.shift = b.saverP1Shift;
  s.shiftT = Tok.motion_saverP1Entry;
  out.push(s);

  out.push(new Spec(SaverScene.Q, HOR, Src.Artist, Src.None, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverQ2Speed, Tok.motion_saverQ2In, b.saverQ2Across,
    b.motion_saverQ2Whoosh, true, Look.Plain));

  out.push(new Spec(SaverScene.Q, HOR, Src.Title, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverQ3Speed, Tok.motion_saverQ3In, b.saverQ3Across,
    b.motion_saverQ3Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.Q, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileL, b.motion_saverQ4Speed, Tok.motion_saverQ4In, b.saverQ4Across,
    b.motion_saverQ4Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.Q, UP, Src.Title, Src.None, Weight.Regular, Weight.Regular,
    b.saverRowE, b.motion_saverQ5Speed, Tok.motion_saverQ5In, b.saverQ5Across,
    b.motion_saverQ5Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.Q, UP, Src.Artist, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverSmall, b.motion_saverQ6Speed, Tok.motion_saverQ6In, b.saverQ6Across,
    b.motion_saverQ6Whoosh, false, Look.Plain));

  out.push(new Spec(SaverScene.Q, HOR, Src.Art, Src.None, Weight.SemiLight, Weight.SemiLight,
    b.saverTileL, b.motion_saverQ7Speed, Tok.motion_saverQ7In, b.saverQ7Across,
    b.motion_saverQ7Whoosh, false, Look.Plain));

  return out;
}
