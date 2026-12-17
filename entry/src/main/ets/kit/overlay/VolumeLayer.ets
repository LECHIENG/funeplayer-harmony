// Ported 1:1 from kit/kit/.../kit/overlay/VolumeLayer.kt (GPL-3.0-or-later).
//
// This is the drawing half of the volume HUD: `VolumeParts` places the parts,
// `VolumeMeasure` builds the words, `volumePlate` paints one frame. The state
// machine it draws lives in `Volume.ets`; the host wiring (`VolumeHost` /
// `openVolume` / `volPress` / `volStep` / `volAct`) is the shell's.
//
// What is not ported, and why:
//   * `DrawRecord` — `rec`, `record`, `partPoints`, `partBox`, `screenBox`,
//     `glyphPoints`, `markOf`, `pressOf` only feed the original's transition
//     recorder, which nothing on this side reads (the same drop NpDraw.ets
//     makes). `VolumePlace.matrix()` went with them.
//   * the composable's `rememberCovers` / `rememberLook` / `LaunchedEffect` —
//     the shell has one frame pump, so `volumeFrame` is the loop's body and
//     `volumeLayer` is the canvas.
//   * `TextMeasurer.volumeInk`'s `Density` / `FontFamily.Resolver` arguments —
//     the port resolves a role's face through `Fonts.stem` / `Fonts.file`, as
//     `AdjustInk` and `NpMeasure` do.
//
// Fidelity notes.
//   * Kotlin's Float is 32-bit, so every Float boundary is `Math.fround`ed and
//     every `roundToInt` rounds ties toward +Infinity (`Math.round`).
//   * `Tok.*` and the board's `vol_*` are Floats in the original; each read is
//     frounded.
//   * `pen64(u, ppu)` / `pen64(px)` are Layout.kt's two overloads.
//   * `scale(f.scale, f.scale, Offset.Zero)` is a scale about the origin after a
//     translate, which is what `canvas.translate` + `canvas.scale` does.
//   * `nc.concat(m)` with `Matrix.setValues(plate.map { it.toFloat() })` becomes
//     `drawing.Matrix.setMatrix` + `Canvas.concatMatrix`, narrowed to Float first
//     (MovePaint.ets:317-335).
//   * `lineInk` rasterises the word offscreen and reads the alpha back, exactly
//     as `GlowCache.raster` does: `drawing.Canvas(pixelMap)` is the surface and
//     the alpha byte is `pixels[it] ushr 24`.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Tok } from '../../gen/Tok';
import { Board } from '../../gen/TokBoard';
import { Glyph, Glyphs } from '../../gen/Glyphs';
import { Fonts, Metrics, Role, Roles, Scale, px, textPx } from '../Fonts';
import { Edges } from '../Edges';
import { alpha255 } from '../Alpha';
import { drawGlyph, drawRing } from '../GlyphDraw';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, word } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import { Glow } from '../Glow';
import { HomeGlowText } from '../home/Home';
import { pressGlow } from '../RowsPaint';
import { GlowCache, GlowMask, Ink } from '../np/NpDraw';
import { tiltMatrix } from '../proj/Proj';
import { VolumeHit, VolumeHud, VolumeLine, VolumeLook } from './Volume';

const HALF = 2;
const ROOM = 3;
const EIGHTHS = 8;
const PEN = 64;
const PADS = 3;
const EXIT = 'exit';
const LABEL = 'volume';

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Float.roundToInt()`: ties round toward +Infinity. */
function roundToInt(v: number): number {
  return Math.round(v);
}

/** `pen64(u, ppu)` from Layout.kt: `Math.round(u * ppu * 64)` in Float. */
function pen64(u: number, ppu: number): number {
  return Math.round(f(f(f(u) * f(ppu)) * PEN));
}

/** `pen64(px)`: a pixel width as a 1/64 pen coordinate. */
function pen64Px(v: number): number {
  return Math.round(f(f(v) * PEN));
}

/** `VolumePart`: every part of the plate, in the original's order. */
export enum VolumePart {
  GlowPrev, GlowRing, GlowNext, GlowPlus, GlowMinus, Disc, Readout, Seek, Prev, Next, Ring, Play,
  Pause, Plus, Minus, Label, Number
}

const VOLUME_PARTS: VolumePart[] = [
  VolumePart.GlowPrev, VolumePart.GlowRing, VolumePart.GlowNext, VolumePart.GlowPlus,
  VolumePart.GlowMinus, VolumePart.Disc, VolumePart.Readout, VolumePart.Seek, VolumePart.Prev,
  VolumePart.Next, VolumePart.Ring, VolumePart.Play, VolumePart.Pause, VolumePart.Plus,
  VolumePart.Minus, VolumePart.Label, VolumePart.Number,
];

/** `VolumePart.tilts()`: the parts the plate's matrix is applied to. */
function tilts(p: VolumePart): boolean {
  return p !== VolumePart.Number && p !== VolumePart.Seek;
}

/** `VolumePlace`: where a part sits and how far it is scaled. */
export class VolumePlace {
  readonly scale: number;
  readonly x: number;
  readonly y: number;

  constructor(scale: number, x: number, y: number) {
    this.scale = f(scale);
    this.x = f(x);
    this.y = f(y);
  }
}

/** `VolumeShown`: one part's place and alpha. */
export class VolumeShown {
  readonly place: VolumePlace;
  readonly alpha: number;

  constructor(place: VolumePlace, alpha: number) {
    this.place = place;
    this.alpha = f(alpha);
  }
}

/** `VolumeText`: one line of the artist / title pair. */
export class VolumeText {
  readonly alpha: number;
  readonly dx: number;

  constructor(alpha: number, dx: number) {
    this.alpha = f(alpha);
    this.dx = dx;
  }
}

/** `VolumeDraw`: everything one frame paints. */
export class VolumeDraw {
  readonly revision: number;
  readonly scrim: number;
  readonly plate: number[] | null;
  readonly parts: VolumeShown[];
  readonly exit: number;
  readonly exitGlow: number;
  readonly left: number;
  readonly cross: boolean;
  readonly lines: VolumeText[];
  readonly old: VolumeText[];

  constructor(revision: number, scrim: number, plate: number[] | null, parts: VolumeShown[],
    exit: number, exitGlow: number, left: number, cross: boolean, lines: VolumeText[],
    old: VolumeText[]) {
    this.revision = revision;
    this.scrim = f(scrim);
    this.plate = plate;
    this.parts = parts;
    this.exit = f(exit);
    this.exitGlow = f(exitGlow);
    this.left = left;
    this.cross = cross;
    this.lines = lines;
    this.old = old;
  }
}

/** `VolumeInk`: the words the plate shows, and where the two lines landed. */
export class VolumeInk {
  readonly label: Word;
  readonly exit: Word;
  readonly number: Word;
  readonly numberPx: number;
  readonly readout: Word;
  readonly artist: Word;
  readonly title: Word;
  readonly oldArtist: Word;
  readonly oldTitle: Word;
  readonly artistBase: number;
  readonly titleBase: number;
  readonly seekLeft: Word;
  readonly seekRight: Word;

  constructor(label: Word, exit: Word, number: Word, numberPx: number, readout: Word,
    artist: Word, title: Word, oldArtist: Word, oldTitle: Word, artistBase: number,
    titleBase: number, seekLeft: Word, seekRight: Word) {
    this.label = label;
    this.exit = exit;
    this.number = number;
    this.numberPx = numberPx;
    this.readout = readout;
    this.artist = artist;
    this.title = title;
    this.oldArtist = oldArtist;
    this.oldTitle = oldTitle;
    this.artistBase = artistBase;
    this.titleBase = titleBase;
    this.seekLeft = seekLeft;
    this.seekRight = seekRight;
  }
}

/** One `Pair` of `VolumeParts.anchor`. */
class VolumeAnchor {
  readonly x: number;
  readonly y: number;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }
}

/** One `Pair` of `VolumeParts.glyphOf`. */
class VolumeGlyph {
  readonly glyph: Glyph;
  readonly size: number;

  constructor(glyph: Glyph, size: number) {
    this.glyph = glyph;
    this.size = size;
  }
}

/** `LineInk`: one line rasterised offscreen, as a coverage mask. */
export class LineInk {
  private readonly m: Int32Array;
  readonly w: number;
  readonly h: number;
  readonly up: number;

  constructor(m: Int32Array, w: number, h: number, up: number) {
    this.m = m;
    this.w = w;
    this.h = h;
    this.up = up;
  }

  at(x: number, y: number): boolean {
    return x >= 0 && x < this.w && y >= 0 && y < this.h && this.m[y * this.w + x] !== 0;
  }

  /** The first and last row with ink between `x0` and `x1`, as `[top, bottom]`. */
  rows(x0: number, x1: number): number[] {
    let top = -1;
    let bottom = -1;
    for (let y = 0; y < this.h; y++) {
      let hit = false;
      for (let x = x0; x < x1; x++) {
        if (this.at(x, y)) {
          hit = true;
          break;
        }
      }
      if (hit) {
        if (top < 0) {
          top = y;
        }
        bottom = y;
      }
    }
    return [top, bottom];
  }

  low(): number {
    for (let y = this.h - 1; y >= 0; y--) {
      for (let x = 0; x < this.w; x++) {
        if (this.at(x, y)) {
          return y;
        }
      }
    }
    return -1;
  }
}

/**
 * The coverage of `line` drawn at (`x`, `base`) on a `w` x `h` surface, as the
 * alpha byte of each pixel. An uninked word is an empty mask, as the original's
 * blank `ImageBitmap` is.
 */
function rasterLine(line: Word, w: number, h: number, x: number, base: number): Int32Array {
  const out = new Int32Array(Math.max(0, w) * Math.max(0, h));
  if (w <= 0 || h <= 0 || !line.inked) {
    return out;
  }
  const opts: image.InitializationOptions = {
    alphaType: image.AlphaType.PREMUL,
    editable: true,
    srcPixelFormat: image.PixelMapFormat.RGBA_8888,
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    size: { width: w, height: h },
  };
  const target = image.createPixelMapSync(opts);
  if (target === null) {
    return out;
  }
  const canvas = new drawing.Canvas(target);
  canvas.clear(0x00000000);
  const brush = new drawing.Brush();
  brush.setColor(Ink.WHITE);
  brush.setAntiAlias(true);
  brush.setAlpha(255);
  drawWord(canvas, brush, line, x, base);
  const buf = new ArrayBuffer(w * h * 4);
  target.readPixelsToBufferSync(buf);
  const px8 = new Uint8Array(buf);
  for (let i = 0; i < w * h; i++) {
    out[i] = px8[i * 4 + 3];
  }
  return out;
}

/** `numberFit`: the biggest size whose ink fits the room, from `full` down. */
export function numberFit(full: number, room64: number, ink64: (size: number) => number): number {
  let size = full;
  const w = ink64(size);
  if (w > room64 && w > 0) {
    size = Math.trunc(size * room64 / w);
  }
  while (size > 1 && ink64(size) > room64) {
    size--;
  }
  return size;
}

/** `VolumeParts`: the plate's geometry on one surface. */
export class VolumeParts {
  readonly board: Board;
  readonly ppu: number;
  readonly w: number;
  readonly minStem: number;

  constructor(board: Board, ppu: number, w: number = Tok.canvasW) {
    this.board = board;
    this.ppu = f(ppu);
    this.w = f(w);
    this.minStem = f(board.minStemPx);
  }

  get cx(): number {
    return Math.trunc(px(this.w, this.ppu) / HALF);
  }

  get ringY(): number {
    return px(this.board.vol_ringY, this.ppu);
  }

  rolePx(r: Role): number {
    return textPx(r.size, this.ppu, this.board.minTextPx);
  }

  capMid(size: number): number {
    return roundToInt(f(f(f(size) * f(Tok.capHeight)) / f(HALF)));
  }

  labelBase(): number {
    return px(this.board.vol_labelY, this.ppu)
      + roundToInt(f(f(this.rolePx(Roles.volLabel)) * f(Tok.capHeight)));
  }

  labelX(label: Word): number {
    return f(f(this.cx) - f(label.width / HALF));
  }

  /** The label's ink box, as `[left, top, right, bottom]`. */
  labelBox(label: Word): number[] {
    const x = this.labelX(label);
    const b = this.labelBase();
    return [Math.trunc(x + label.inkLeft), Math.trunc(b + label.inkTop),
      Math.trunc(x + label.inkRight), Math.trunc(b + label.inkBottom)];
  }

  exitX(exit: Word): number {
    return f(f(f(Tok.vol_exitX) * f(this.ppu)) - f(f(exit.inkLeft + exit.inkRight) / HALF));
  }

  exitBase(): number {
    return px(this.board.vol_exitY, this.ppu) + this.capMid(this.rolePx(Roles.volExit));
  }

  numberRoom64(): number {
    return pen64(f(f(f(Tok.canvasW) / f(HALF))
      - f(f(f(Tok.vol_plus) * f(ROOM)) / f(EIGHTHS))), this.ppu)
      - pen64(f(Tok.vol_numberX), this.ppu);
  }

  numberX(number: Word): number {
    return f(f(f(Tok.vol_numberX) * f(this.ppu)) - f(number.inkLeft));
  }

  numberBase(size: number): number {
    return px(this.board.vol_numberY, this.ppu) + this.capMid(size);
  }

  readoutX(readout: Word): number {
    return f(f(this.cx) - f(readout.width / HALF));
  }

  readoutBase(): number {
    return this.ringY
      + roundToInt(f(f(this.rolePx(Roles.overlayNumber)) * f(Tok.adjustNumberDrop)));
  }

  seekLeftX(left: Word): number {
    return f(f(f(Tok.vol_seekX) * f(this.ppu)) - f(left.inkLeft));
  }

  seekRightX(right: Word): number {
    return f(f(f(this.w - f(Tok.vol_seekRight)) * f(this.ppu)) - f(right.inkRight));
  }

  seekBase(): number {
    return px(f(this.board.vol_plusY + f(Tok.vol_seekDrop)), this.ppu)
      + this.capMid(this.rolePx(Roles.volSeek));
  }

  textTop(): number {
    const label = this.labelBase() - this.capMid(this.rolePx(Roles.volLabel));
    return Math.max(px(this.board.vol_textY, this.ppu), label + px(this.board.vol_textGap, this.ppu));
  }

  artistBase(): number {
    return this.textTop() + this.capMid(this.rolePx(Roles.volArtist));
  }

  titleBase(): number {
    return this.artistBase() + px(Tok.vol_textPitch, this.ppu);
  }

  lineRight(): number {
    return px(f(this.w - f(Tok.edge)), this.ppu);
  }

  anchor(p: VolumePart, label: number[] | null = null): VolumeAnchor {
    const sx = px(Tok.vol_skipX, this.ppu);
    switch (p) {
      case VolumePart.Prev:
      case VolumePart.GlowPrev:
        return new VolumeAnchor(this.cx - sx, this.ringY);
      case VolumePart.Next:
      case VolumePart.GlowNext:
        return new VolumeAnchor(this.cx + sx, this.ringY);
      case VolumePart.Plus:
      case VolumePart.GlowPlus:
        return new VolumeAnchor(this.cx, px(this.board.vol_plusY, this.ppu));
      case VolumePart.Minus:
      case VolumePart.GlowMinus:
        return new VolumeAnchor(this.cx, px(this.board.vol_minusY, this.ppu));
      case VolumePart.Label:
        if (label !== null) {
          return new VolumeAnchor(Math.trunc((label[0] + label[2]) / HALF),
            Math.trunc((label[1] + label[3]) / HALF));
        }
        return new VolumeAnchor(this.cx, this.ringY);
      default:
        return new VolumeAnchor(this.cx, this.ringY);
    }
  }

  flat(p: VolumePart, l: VolumeLook, label: number[] | null = null): VolumePlace {
    if (p === VolumePart.Number || p === VolumePart.Readout || p === VolumePart.Seek) {
      return new VolumePlace(1, 0, 0);
    }
    const a = this.anchor(p, label);
    const x = f(f(f(this.cx) + f(f(a.x - this.cx) * l.k)) - f(l.size * a.x));
    const y = f(f(f(this.ringY) + f(f(a.y - this.ringY) * l.k)) - f(l.size * a.y));
    if (l.size === 1) {
      return new VolumePlace(1, roundToInt(x), roundToInt(y));
    }
    return new VolumePlace(l.size, x, y);
  }

  alpha(p: VolumePart, l: VolumeLook, hud: VolumeHud): number {
    const lit = f(l.group * f(Tok.overlayLit));
    const glow = (at: VolumeHit): number =>
      (hud.pressed() === at ? f(f(l.group * l.press) * f(Tok.overlayLit)) : 0);
    switch (p) {
      case VolumePart.Number:
        return f(l.number * f(Tok.overlayLit));
      case VolumePart.Play:
        return hud.playing ? 0 : lit;
      case VolumePart.Pause:
        return hud.playing ? lit : 0;
      case VolumePart.Readout:
        return (hud.seeking && l.seek <= 0) ? f(l.group * f(Tok.overlayDim)) : 0;
      case VolumePart.Seek:
        return f(l.seek * f(Tok.overlayLit));
      case VolumePart.GlowPrev:
        return glow(VolumeHit.Prev);
      case VolumePart.GlowRing:
        return glow(VolumeHit.Ring);
      case VolumePart.GlowNext:
        return glow(VolumeHit.Next);
      case VolumePart.GlowPlus:
        return glow(VolumeHit.Plus);
      case VolumePart.GlowMinus:
        return glow(VolumeHit.Minus);
      case VolumePart.Disc:
        return hud.pressed() === VolumeHit.Ring
          ? f(f(l.group * l.press) * f(Tok.vol_discAlpha)) : 0;
      default:
        return lit;
    }
  }

  exitAlpha(l: VolumeLook): number {
    return f(l.exit * f(Tok.overlayLit));
  }

  exitGlowAlpha(l: VolumeLook): number {
    return f(f(l.exit * l.exitGlow) * f(Tok.overlayLit));
  }

  lineLeft(l: VolumeLook): number {
    return px(l.cross ? Tok.vol_textClip : Tok.vol_textX, this.ppu);
  }

  lineAlpha(line: VolumeLine, r: Role): number {
    return f(f(line.a * f(Tok.overlayLit)) * f(r.alpha));
  }

  lineDx(line: VolumeLine): number {
    return roundToInt(f(line.dx * f(this.ppu)));
  }

  plate(hud: VolumeHud, k: number): number[] {
    return tiltMatrix(hud.poseAt(k), 1.0, px(this.w, this.ppu) / HALF,
      px(hud.h, this.ppu) / HALF, f(f(f(Tok.motion_volumeTiltEye) * f(this.w)) * f(this.ppu)));
  }

  pausePx(): number {
    const p = px(Tok.vol_pause, this.ppu);
    if (((p - px(Tok.vol_ring, this.ppu)) & 1) === 0) {
      return p;
    }
    return f(f(Tok.vol_pause) * f(this.ppu)) < p ? p - 1 : p + 1;
  }

  playPx(): number {
    const want = f(f(f(Tok.vol_pause) * f(this.ppu)) * f(Tok.vol_playScale));
    const p = roundToInt(want);
    if (((p - px(Tok.vol_ring, this.ppu)) & 1) === 0) {
      return p;
    }
    return want < p ? p - 1 : p + 1;
  }

  glyphOf(p: VolumePart): VolumeGlyph | null {
    switch (p) {
      case VolumePart.Plus:
      case VolumePart.GlowPlus:
        return new VolumeGlyph(Glyphs.plus, px(Tok.vol_plus, this.ppu));
      case VolumePart.Minus:
      case VolumePart.GlowMinus:
        return new VolumeGlyph(Glyphs.minus, px(Tok.vol_minus, this.ppu));
      case VolumePart.Prev:
      case VolumePart.GlowPrev:
        return new VolumeGlyph(Glyphs.skipPrevious, px(Tok.vol_skip, this.ppu));
      case VolumePart.Next:
      case VolumePart.GlowNext:
        return new VolumeGlyph(Glyphs.skipNext, px(Tok.vol_skip, this.ppu));
      case VolumePart.Play:
        return new VolumeGlyph(Glyphs.play, this.playPx());
      case VolumePart.Pause:
        return new VolumeGlyph(Glyphs.pauseWide, this.pausePx());
      default:
        return null;
    }
  }

  glyphGlow(p: VolumePart): GlowMask | null {
    const g = this.glyphOf(p);
    if (g === null) {
      return null;
    }
    return GlowCache.glyph(g.glyph, g.size, 0, px(Tok.vol_glowSkip, this.ppu));
  }

  lineInk(line: Word, size: number): LineInk {
    const w = px(f(f(this.w - f(Tok.edge)) + f(Tok.motion_volumeTextOutShift)), this.ppu);
    const up = Metrics.ascent(size) + Metrics.descent(size);
    const h = up + PADS * Metrics.descent(size) + PADS;
    const mask = rasterLine(line, w, h, f(f(Tok.vol_textX) * f(this.ppu)), up);
    return new LineInk(mask, w, h, up);
  }

  /** `placeLines`: where the artist and title baselines land, as `[a, t]`. */
  placeLines(artist: LineInk, title: LineInk, artistTop: number, labelBottom: number,
    h: number): number[] {
    let a = this.artistBase();
    const x0 = px(Tok.vol_textX, this.ppu);
    const x1 = this.lineRight();
    const ar = artist.rows(x0, x1);
    const a0 = ar[0];
    const a1 = ar[1];
    const tr = title.rows(x0, x1);
    const t0 = tr[0];
    const t1 = tr[1];
    const low = title.low();
    const shared = (d: number): boolean => {
      if (a0 < 0 || t0 < 0) {
        return false;
      }
      for (let y = a0; y <= a1; y++) {
        const ty = y - artist.up + title.up - d;
        if (ty >= t0 && ty <= t1) {
          for (let x = x0; x < x1; x++) {
            if (artist.at(x, y) && title.at(x, ty)) {
              return true;
            }
          }
        }
      }
      return false;
    };
    let d = this.titleBase() - a;
    while (shared(d)) {
      d++;
    }
    const drop = low < 0 ? 0 : low - title.up + 1;
    const need = low < 0 ? 0 : Math.max(0, a + d + drop - h);
    const room = Math.max(0, a + artistTop - labelBottom);
    if (need <= room) {
      a -= need;
      return [a, a + d];
    }
    a -= room;
    for (let e = 1; e < d; e++) {
      if (a + e + drop > h) {
        break;
      }
      const clear = a0 < 0
        || (e + t0 - title.up > a0 - artist.up && e + t1 - title.up > a1 - artist.up);
      if (clear && !shared(e)) {
        return [a, a + e];
      }
    }
    return [a, a + d];
  }

  /** `VolumeParts.drawn`: the frame's numbers, or null when nothing is shown. */
  drawn(hud: VolumeHud, ink: VolumeInk, now: number): VolumeDraw | null {
    if (now < 0 || !hud.visible(now)) {
      return null;
    }
    const l = hud.look(now);
    const k = hud.tiltK(now);
    const plate = k !== 0 ? this.plate(hud, k) : null;
    const label = this.labelBox(ink.label);
    const still = new VolumePlace(1, 0, 0);
    const parts: VolumeShown[] = [];
    for (let i = 0; i < VOLUME_PARTS.length; i++) {
      const p = VOLUME_PARTS[i];
      parts.push(new VolumeShown(plate === null ? this.flat(p, l, label) : still,
        this.alpha(p, l, hud)));
    }
    const roles: Role[] = [Roles.volArtist, Roles.volTitle];
    const texts = (ls: VolumeLine[]): VolumeText[] => {
      const out: VolumeText[] = [];
      for (let i = 0; i < ls.length && i < roles.length; i++) {
        out.push(new VolumeText(this.lineAlpha(ls[i], roles[i]), this.lineDx(ls[i])));
      }
      return out;
    };
    return new VolumeDraw(hud.revision, f(l.scrim * f(Tok.scrim_overlay_alpha)), plate, parts,
      this.exitAlpha(l), this.exitGlowAlpha(l), this.lineLeft(l), l.cross,
      texts(l.line), texts(l.old));
  }
}

/**
 * `TextMeasurer.volumeInk` over the shell: the words the plate shows, rebuilt
 * when anything the original's `remember` keys on changes, and the words
 * themselves cached per role, size and text.
 */
export class VolumeMeasure {
  readonly s: Scale;
  private readonly words = new Map<string, Word>();
  private readonly covers = new Map<number, Cover>();
  private parts: VolumeParts | null = null;
  private key: string = '';
  private made: VolumeInk | null = null;

  constructor(s: Scale) {
    this.s = s;
  }

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  /** `of(text, r, size)`: one word in a role at an explicit size. */
  word(r: Role, t: string, size: number): Word {
    const key = `${r.size}|${r.weight}|${r.cased}|${r.alpha}|${r.tracking}|${size}|${t}`;
    const hit = this.words.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const file = Fonts.file(Fonts.stem(r.weight, size, this.s.minStem));
    const style = new TextFace(file, size, f(r.tracking * this.s.ppu) / size);
    const regular = new TextFace(file, size, style.track);
    const made = word(t, r.cased, style, regular, this.cover(file), this.s.board.fontHanMinPx,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    this.words.set(key, made);
    return made;
  }

  inkFor(hud: VolumeHud, v: VolumeParts): VolumeInk {
    const key = `${v.ppu}|${hud.w}|${hud.h}|${hud.artist}|${hud.title}|${hud.oldArtist}`
      + `|${hud.oldTitle}|${hud.percent}|${String(hud.seeking)}|${hud.readout}`
      + `|${hud.seekLeft}|${hud.seekRight}`;
    const had = this.made;
    if (had !== null && this.parts === v && this.key === key) {
      return had;
    }
    const num = VolumeHud.numberText(hud.percent);
    const full = v.rolePx(Roles.volNumber);
    const size = numberFit(full, v.numberRoom64(), (sz: number): number => {
      const w = this.word(Roles.volNumber, num, sz);
      return Math.round(f(f(w.inkRight - w.inkLeft) * PEN));
    });
    const label = this.word(Roles.volLabel, LABEL, v.rolePx(Roles.volLabel));
    const artist = this.word(Roles.volArtist, hud.artist, v.rolePx(Roles.volArtist));
    const title = this.word(Roles.volTitle, hud.title, v.rolePx(Roles.volTitle));
    const placed = v.placeLines(
      v.lineInk(artist, v.rolePx(Roles.volArtist)),
      v.lineInk(title, v.rolePx(Roles.volTitle)),
      Math.floor(artist.inkTop),
      v.labelBase() + Math.ceil(label.inkBottom),
      px(hud.h, v.ppu),
    );
    const made = new VolumeInk(
      label,
      this.word(Roles.volExit, EXIT, v.rolePx(Roles.volExit)),
      this.word(Roles.volNumber, num, size),
      size,
      hud.seeking ? this.word(Roles.overlayNumber, hud.readout, v.rolePx(Roles.overlayNumber))
        : Word.none,
      artist,
      title,
      this.word(Roles.volArtist, hud.oldArtist, v.rolePx(Roles.volArtist)),
      this.word(Roles.volTitle, hud.oldTitle, v.rolePx(Roles.volTitle)),
      placed[0],
      placed[1],
      hud.seekLeft.length === 0 ? Word.none
        : this.word(Roles.volSeek, hud.seekLeft, v.rolePx(Roles.volSeek)),
      hud.seekRight.length === 0 ? Word.none
        : this.word(Roles.volSeek, hud.seekRight, v.rolePx(Roles.volSeek)),
    );
    this.parts = v;
    this.key = key;
    this.made = made;
    return made;
  }
}

/** One halo mask at a pixel origin with `a`, as `drawImage(alpha = a)`. */
function drawMask(canvas: drawing.Canvas, m: GlowMask, x: number, y: number, a: number): void {
  if (a <= 0) {
    return;
  }
  const size = m.image.getImageInfoSync().size;
  const layer: common2D.Rect = {
    left: x, top: y, right: x + size.width, bottom: y + size.height,
  };
  const brush = new drawing.Brush();
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(Math.min(1.0, a)));
  canvas.saveLayer(layer, brush);
  canvas.drawImage(m.image, x, y);
  canvas.restore();
}

/** `DrawScope.volumePart`: one part of the plate at alpha `a`. */
function volumePart(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen,
  v: VolumeParts, ink: VolumeInk, p: VolumePart, a: number): void {
  if (a <= 0) {
    return;
  }
  const an = v.anchor(p);
  const ax = an.x;
  const ay = an.y;
  const rpx = px(Tok.vol_ring, v.ppu);
  const stroke = px(Tok.vol_ringStroke, v.ppu);
  switch (p) {
    case VolumePart.Ring:
      drawRing(canvas, pen, ax, ay, rpx, stroke, a);
      return;
    case VolumePart.Disc: {
      const d = rpx - HALF * stroke;
      if (d > 0) {
        drawRing(canvas, pen, ax, ay, d, d / HALF, a);
      }
      return;
    }
    case VolumePart.GlowRing: {
      const m = GlowCache.halo(rpx, stroke, px(Tok.vol_glowRing, v.ppu));
      if (m !== null) {
        drawMask(canvas, m, ax + m.x, ay + m.y, a);
      }
      return;
    }
    case VolumePart.GlowPrev:
    case VolumePart.GlowNext:
    case VolumePart.GlowPlus:
    case VolumePart.GlowMinus: {
      const m = v.glyphGlow(p);
      if (m !== null) {
        drawMask(canvas, m, ax + m.x, ay + m.y, a);
      }
      return;
    }
    case VolumePart.Label:
      brush.setAlpha(alpha255(a));
      drawWord(canvas, brush, ink.label, v.labelX(ink.label), v.labelBase());
      return;
    case VolumePart.Number:
      brush.setAlpha(alpha255(a));
      drawWord(canvas, brush, ink.number, v.numberX(ink.number), v.numberBase(ink.numberPx));
      return;
    case VolumePart.Readout:
      brush.setAlpha(alpha255(a));
      drawWord(canvas, brush, ink.readout, v.readoutX(ink.readout), v.readoutBase());
      return;
    case VolumePart.Seek:
      brush.setAlpha(alpha255(a));
      drawWord(canvas, brush, ink.seekLeft, v.seekLeftX(ink.seekLeft), v.seekBase());
      drawWord(canvas, brush, ink.seekRight, v.seekRightX(ink.seekRight), v.seekBase());
      return;
    default: {
      const g = v.glyphOf(p);
      if (g === null) {
        return;
      }
      drawGlyph(canvas, brush, pen, g.glyph, ax, ay, g.size, a);
      return;
    }
  }
}

/** `DrawScope.volumePlate`: the scrim, the parts, the exit word and the lines. */
export function volumePlate(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen,
  s: Scale, v: VolumeParts, ink: VolumeInk, glow: Glow, d: VolumeDraw): void {
  brush.setColor(Ink.BLACK);
  brush.setAlpha(alpha255(d.scrim));
  const all: common2D.Rect = { left: 0, top: 0, right: s.widthPx, bottom: s.heightPx };
  canvas.attachBrush(brush);
  canvas.drawRect(all);
  canvas.detachBrush();
  brush.setColor(Ink.WHITE);
  const plate = d.plate;
  if (plate !== null) {
    const vals: number[] = [];
    for (let i = 0; i < plate.length; i++) {
      vals.push(f(plate[i]));
    }
    const m = new drawing.Matrix();
    m.setMatrix(vals);
    for (let i = 0; i < VOLUME_PARTS.length; i++) {
      const p = VOLUME_PARTS[i];
      const a = d.parts[p].alpha;
      if (!tilts(p)) {
        volumePart(canvas, brush, pen, v, ink, p, a);
        continue;
      }
      canvas.save();
      canvas.concatMatrix(m);
      volumePart(canvas, brush, pen, v, ink, p, a);
      canvas.restore();
    }
  } else {
    for (let i = 0; i < VOLUME_PARTS.length; i++) {
      const p = VOLUME_PARTS[i];
      const sh = d.parts[p];
      canvas.save();
      canvas.translate(sh.place.x, sh.place.y);
      if (sh.place.scale !== 1) {
        canvas.scale(sh.place.scale, sh.place.scale);
      }
      volumePart(canvas, brush, pen, v, ink, p, sh.alpha);
      canvas.restore();
    }
  }
  const ex = v.exitX(ink.exit);
  const eb = v.exitBase();
  const screen = new Edges(0, 0, s.widthPx, s.heightPx);
  if (d.exitGlow > 0) {
    pressGlow(canvas, glow,
      [new HomeGlowText(ink.exit, pen64Px(ex), eb, v.rolePx(Roles.volExit))], screen, v.ppu,
      d.exitGlow);
  }
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(d.exit));
  drawWord(canvas, brush, ink.exit, ex, eb);
  const left = d.left;
  const right = v.lineRight();
  const x = f(f(Tok.vol_textX) * f(v.ppu));
  const ab = ink.artistBase;
  const tb = ink.titleBase;
  const artist = d.lines[0];
  const title = d.lines[1];
  const oldArtist = d.old[0];
  const oldTitle = d.old[1];
  const clip: common2D.Rect = { left: left, top: 0, right: right, bottom: s.heightPx };
  canvas.save();
  canvas.clipRect(clip, drawing.ClipOp.INTERSECT, true);
  if (d.cross) {
    brush.setAlpha(alpha255(oldTitle.alpha));
    drawWord(canvas, brush, ink.oldTitle, f(x + oldTitle.dx), tb);
    brush.setAlpha(alpha255(oldArtist.alpha));
    drawWord(canvas, brush, ink.oldArtist, f(x + oldArtist.dx), ab);
  }
  brush.setAlpha(alpha255(title.alpha));
  drawWord(canvas, brush, ink.title, f(x + title.dx), tb);
  brush.setAlpha(alpha255(artist.alpha));
  drawWord(canvas, brush, ink.artist, f(x + artist.dx), ab);
  canvas.restore();
}

/**
 * `VolumeLayer`'s `LaunchedEffect` body: the two per-frame model steps the
 * composable runs before it asks whether the HUD is still visible.
 */
export function volumeFrame(hud: VolumeHud, now: number): void {
  hud.tiltFrame(now);
  hud.seekFrame(now);
}

/** `VolumeLayer`: the HUD at `now`, painted on `canvas`. */
export function volumeLayer(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen,
  hud: VolumeHud, s: Scale, v: VolumeParts, measure: VolumeMeasure, glow: Glow, now: number): void {
  const ink = measure.inkFor(hud, v);
  const d = v.drawn(hud, ink, now);
  if (d === null) {
    return;
  }
  volumePlate(canvas, brush, pen, s, v, ink, glow, d);
}