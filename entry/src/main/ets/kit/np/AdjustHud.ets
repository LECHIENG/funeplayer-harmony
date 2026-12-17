// Ported 1:1 from kit/screens/.../nowplaying/AdjustHud.kt and OffsetSheet.kt
// (GPL-3.0-or-later).
//
// `AdjustHud`'s state machine, `legs`, `colX` and hit testing are ported in
// full — they decide what a finger on the adjust overlay does and how it fades,
// which is interaction logic. `AdjustInk` and the composable are drawing and
// stay in the probe page, because they need the text engine's role resolution.
//
// `OffsetSheet` is a `FieldSheet`, so the `FieldSheet` / `FieldPress` shapes it
// implements are ported alongside it; `TypedAsk` is the host's keyboard-entry
// request, which `offsetAsk` builds but only the host consumes. `FieldPress`
// carries all three of the original's cases (`None` / `Field` / `Choice(sheet)`,
// FieldSheet.kt:6-12) and `FieldSheet` has `choose` / `gone` with the original's
// default bodies (FieldSheet.kt:30, :47) — the EQ page's band sheet needs them.
//
// Fidelity notes.
//   * `AdjustHud.legs` is Float arithmetic over `Curves.*.at`, whose results are
//     already Floats. Each product and difference is frounded, because Kotlin
//     evaluates them in 32-bit and the values feed an alpha that is then
//     multiplied by 255 and rounded.
//   * `progress(e, d)` divides a Long by a Float and coerces — the division is
//     done in Float, so `e` is narrowed first.
//   * `hit` / `numberAt` round the touch to Int with `roundToInt`, which rounds
//     ties toward +Infinity.
//   * `VolumeHud.closeMs()` is the one Volume.kt line this file needs: the max
//     of the touch close and the scrim close minus its lead.
//   * `line2.uppercase()` in the original uppercases with the default locale;
//     the port uses `toUpperCase()`, which for ASCII behaves identically.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../gen/Tok';
import { Scale, px, roleFont, rolePx, Metrics, Role, Roles } from '../Fonts';
import { Curves } from '../motion/Curves';
import { Glyphs } from '../../gen/Glyphs';
import { drawGlyph } from '../GlyphDraw';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, word } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import { NpLayout } from './NpLayout';
import { Ink } from './NpDraw';
import type { OverHud } from '../motion/Motion';// `OffsetEdit` lives in its own file so `PhoneLyrics` can name it without
// pulling the sheet — and through it this whole drawing layer — into the
// model's imports. Re-exporting it here would need `export type`, which the
// ArkTS loader does not accept, so callers import it from `OffsetEdit`.
import { TypedAsk } from '../screens/host/TypedEntry';
import type { OffsetEdit } from './OffsetEdit';
// `FieldPress.Choice` carries a settings sheet; only the EQ page's band sheet
// makes one, so the import is type-only — the Node verify harness loads this
// file, and a value import would drag `SettingsModel`'s whole graph into it.
import type { SettingSheet } from '../screens/music/settings/SettingsModel';

const HALF = 2;
const COLS = 2;

/** `VolumeHud.closeMs()` from Volume.kt. */
function closeMs(): number {
  return Math.max(Math.trunc(Tok.motion_volumeTouchClose),
    Math.trunc(Tok.motion_volumeTouchScrim) - Math.trunc(Tok.motion_volumeTouchScrimLead));
}

function f(v: number): number {
  return Math.fround(v);
}

/** `AdjustCol`. */
export class AdjustCol {
  readonly num: string;
  readonly label: string;
  readonly up: boolean;
  readonly down: boolean;

  constructor(num: string, label: string, up: boolean = true, down: boolean = true) {
    this.num = num;
    this.label = label;
    this.up = up;
    this.down = down;
  }
}

/**
 * `AdjustHit`, as a constant set.
 *
 * `entries[Up0.ordinal + 2 * i]` in the original indexes the enum by ordinal;
 * here the same ordering is a plain array, so the index arithmetic carries over
 * unchanged.
 */
export class AdjustHit {
  static readonly None: number = 0;
  static readonly Exit: number = 1;
  static readonly Up0: number = 2;
  static readonly Down0: number = 3;
  static readonly Up1: number = 4;
  static readonly Down1: number = 5;
}

export const ADJUST_HIT_ENTRIES: number[] = [
  AdjustHit.None, AdjustHit.Exit, AdjustHit.Up0, AdjustHit.Down0, AdjustHit.Up1, AdjustHit.Down1,
];

/** `AdjustLegs`: how far each part of the overlay has animated. */
export class AdjustLegs {
  readonly scrim: number;
  readonly number: number;
  readonly exit: number;
  readonly group: number;
  readonly text: number;
  readonly textDx: number;

  constructor(scrim: number, num: number, exit: number, group: number, text: number, textDx: number) {
    this.scrim = scrim;
    this.number = num;
    this.exit = exit;
    this.group = group;
    this.text = text;
    this.textDx = textDx;
  }

  static readonly Hidden: AdjustLegs = new AdjustLegs(0, 0, 0, 0, 0, 0);
}

/** An integer rectangle, as `IntRect`. */
export class IntRect {
  readonly left: number;
  readonly top: number;
  readonly right: number;
  readonly bottom: number;

  constructor(left: number, top: number, right: number, bottom: number) {
    this.left = left;
    this.top = top;
    this.right = right;
    this.bottom = bottom;
  }
}

/** `progress(e, d)`: a Long elapsed over a Float duration, coerced to 0..1. */
function progress(e: number, d: number): number {
  if (f(d) <= 0) {
    return 1;
  }
  const v = f(f(e) / f(d));
  return v < 0 ? 0 : (v > 1 ? 1 : v);
}

/**
 * `AdjustHud`: the adjust overlay's state, animation and hit testing.
 *
 * The original's `AdjustHud` is the `OverHud` the host hands to
 * `Overlay(OverKind.Adjust, …)` (MusicHost.kt:1261); the port's class has every
 * member but did not say so, which is what kept it out of an overlay.
 */
export class AdjustHud implements OverHud {
  private shownOn: boolean = false;
  private colsList: AdjustCol[] = [];
  private line1Text: string = '';
  private line2Text: string = '';
  private rev: number = 0;
  private inAt: number = 0;
  private hideAt: number = 0;
  private hidingOn: boolean = false;
  private readonly numbers: (IntRect | null)[] = [null, null];

  get shown(): boolean {
    return this.shownOn;
  }

  get cols(): AdjustCol[] {
    return this.colsList;
  }

  get line1(): string {
    return this.line1Text;
  }

  get line2(): string {
    return this.line2Text;
  }

  get revision(): number {
    return this.rev;
  }

  get hiding(): boolean {
    return this.hidingOn;
  }

  private bump(): void {
    this.rev++;
  }

  open(now: number, cols: AdjustCol[], line1: string, line2: string): void {
    this.shownOn = true;
    this.hidingOn = false;
    this.inAt = now;
    this.numbers[0] = null;
    this.numbers[1] = null;
    this.colsList = cols;
    this.line1Text = line1;
    this.line2Text = line2.toUpperCase();
    this.bump();
  }

  set(cols: AdjustCol[], line2: string): void {
    this.colsList = cols;
    this.line2Text = line2.toUpperCase();
    this.bump();
  }

  hide(now: number): void {
    if (this.hidingOn) {
      return;
    }
    this.hidingOn = true;
    this.hideAt = now;
    this.bump();
  }

  dismiss(): void {
    this.shownOn = false;
    this.hidingOn = false;
    this.numbers[0] = null;
    this.numbers[1] = null;
    this.bump();
  }

  opening(now: number): boolean {
    return this.shownOn && !this.hidingOn && now < this.inAt + Math.trunc(Tok.motion_volumeOpenEnd);
  }

  closing(now: number): boolean {
    return this.hidingOn;
  }

  visible(now: number): boolean {
    return this.shownOn && (!this.hidingOn || now < this.hideAt + closeMs());
  }

  wakeAt(now: number): number | null {
    return null;
  }

  moving(now: number): boolean {
    if (!this.shownOn) {
      return false;
    }
    if (this.hidingOn) {
      return now < this.hideAt + closeMs();
    }
    return now < this.inAt + Math.trunc(Tok.motion_volumeOpenEnd);
  }

  legs(now: number): AdjustLegs {
    if (!this.shownOn) {
      return AdjustLegs.Hidden;
    }
    const e = now - this.inAt;
    let scrim = progress(e + Math.trunc(Tok.motion_volumeScrimLead), Tok.motion_volumeOpen);
    let num = Curves.powOut17.at(progress(e - Math.trunc(Tok.motion_volumeNumberAt),
      Tok.motion_volumeNumberIn));
    let exit = Curves.powOut17.at(progress(e - Math.trunc(Tok.motion_volumeExitAt),
      Tok.motion_volumeExitIn));
    let group = Curves.cubicOut.at(progress(e + Math.trunc(Tok.motion_volumeGroupLead),
      Tok.motion_volumeGroupFade));
    let text = Curves.easeOut.at(progress(e - Math.trunc(Tok.motion_volumeTextFadeAt),
      Tok.motion_volumeTextFadeIn));
    const slid = Curves.easeOut.at(progress(e - Math.trunc(Tok.motion_volumeTextAt),
      Tok.motion_volumeTextSlide));
    const dx = f(f(Tok.motion_volumeTextShift) * f(1 - slid));
    if (this.hidingOn) {
      const c = now - this.hideAt;
      const part = f(1 - progress(c, Tok.motion_volumeTouchClose));
      num = f(num * part);
      exit = f(exit * part);
      group = f(group * part);
      text = f(text * part);
      scrim = f(scrim * f(1 - Curves.easeOut.at(
        progress(c + Math.trunc(Tok.motion_volumeTouchScrimLead), Tok.motion_volumeTouchScrim))));
    }
    return new AdjustLegs(scrim, num, exit, group, text, dx);
  }

  colX(i: number, s: Scale): number {
    const p = s.stdPpu;
    if (this.colsList.length < COLS) {
      return Math.trunc(s.widthPx / HALF);
    }
    return i === 0
      ? px(f(Tok.edge + Tok.adjustColumn), p)
      : px(f(Tok.canvasW - Tok.edge - Tok.adjustColumn), p);
  }

  hit(x: number, y: number, s: Scale): number {
    const p = s.stdPpu;
    const hx = Math.round(x);
    const hy = Math.round(y);
    const e = px(Tok.adjustExit, p);
    const r = Math.trunc(px(Tok.overlayRing, p) / HALF);
    if (hx < e && hy < e) {
      return AdjustHit.Exit;
    }
    const n = Math.min(this.colsList.length, COLS);
    for (let i = 0; i < n; i++) {
      const cx = this.colX(i, s);
      if (hx < cx - r || hx >= cx + r) {
        continue;
      }
      const py = px(Tok.overlayPlusY, p);
      const my = px(s.board.overlayMinusY, p);
      if (hy >= py - r && hy < py + r) {
        return this.colsList[i].up ? ADJUST_HIT_ENTRIES[AdjustHit.Up0 + HALF * i] : AdjustHit.None;
      }
      if (hy >= my - r && hy < my + r) {
        return this.colsList[i].down ? ADJUST_HIT_ENTRIES[AdjustHit.Down0 + HALF * i] : AdjustHit.None;
      }
    }
    return AdjustHit.None;
  }

  placed(i: number, r: IntRect | null): void {
    if (i >= 0 && i < COLS) {
      this.numbers[i] = r;
    }
  }

  numberAt(x: number, y: number): number {
    const hx = Math.round(x);
    const hy = Math.round(y);
    const n = Math.min(this.colsList.length, COLS);
    for (let i = 0; i < n; i++) {
      const r = this.numbers[i];
      if (r === null) {
        continue;
      }
      if (hx >= r.left && hx < r.right && hy >= r.top && hy < r.bottom) {
        return i;
      }
    }
    return -1;
  }
}

/**
 * `FieldPress` (FieldSheet.kt:6-12): what a field's press answers with.
 *
 * The original is a sealed interface with two objects and one class; the port is
 * one class carrying the case and, for `Choice`, the sheet the host opens.
 */
export class FieldPress {
  static readonly NONE: number = 0;
  static readonly FIELD: number = 1;
  static readonly CHOICE: number = 2;

  readonly kind: number;
  readonly sheet: SettingSheet | null;

  constructor(kind: number, sheet: SettingSheet | null = null) {
    this.kind = kind;
    this.sheet = sheet;
  }

  /** `FieldPress.None`. */
  static readonly None: FieldPress = new FieldPress(FieldPress.NONE);

  /** `FieldPress.Field`. */
  static readonly Field: FieldPress = new FieldPress(FieldPress.FIELD);

  /** `FieldPress.Choice(sheet)`. */
  static choice(sheet: SettingSheet): FieldPress {
    return new FieldPress(FieldPress.CHOICE, sheet);
  }
}

/** `FieldSheet` from settings/FieldSheet.kt. */
export interface FieldSheet {
  readonly hud: AdjustHud;

  title(): string;

  items(): string[];

  values(): string[];

  mixed(): boolean[];

  field(): number;

  press(i: number): FieldPress;

  pickLive(i: number): void;

  choose(i: number): void;

  adjust(now: number): boolean;

  tap(h: number): void;

  back(): boolean;

  typed(i: number): boolean;

  hold(i: number): boolean;

  holdNumber(): boolean;

  scrim(): boolean;

  key(d: number): boolean;

  gone(): boolean;

  dismiss(): void;
}

/** The lyric-offset sheet: one field, plus the adjust overlay it opens. */
export class OffsetSheet implements FieldSheet {
  readonly edit: OffsetEdit;
  readonly hud: AdjustHud = new AdjustHud();

  constructor(edit: OffsetEdit) {
    this.edit = edit;
  }

  static readonly MAX_MS: number = 60000;
  static readonly TITLE: string = 'lyrics';
  static readonly ITEM: string = 'offset';
  static readonly LABEL: string = 'offset ms';
  static readonly ENTRY_MAX: number = 6;
  static readonly DIGITS: number = 5;
  static readonly UNIT: string = 'ms';
  static readonly RANGE: string = '-60000 to +60000 ms';

  /** `text(ms)`: the value as the sheet prints it. */
  static text(ms: number): string {
    return (ms > 0 ? '+' : '') + ms + ' MS';
  }

  title(): string {
    return OffsetSheet.TITLE;
  }

  items(): string[] {
    return [OffsetSheet.ITEM];
  }

  value(): string {
    return OffsetSheet.text(this.edit.shownMs);
  }

  values(): string[] {
    return [this.value()];
  }

  mixed(): boolean[] {
    return [false];
  }

  field(): number {
    return this.edit.editing ? 0 : -1;
  }

  private colsOf(): AdjustCol[] {
    const v = this.edit.shownMs;
    return [new AdjustCol(v.toString(), OffsetSheet.LABEL, v < OffsetSheet.MAX_MS, v > -OffsetSheet.MAX_MS)];
  }

  private refresh(): void {
    if (this.hud.shown) {
      this.hud.set(this.colsOf(), this.value());
    }
  }

  press(i: number): FieldPress {
    if (i === 0 && !this.edit.editing) {
      this.edit.begin();
    }
    return this.edit.editing ? FieldPress.Field : FieldPress.None;
  }

  pickLive(i: number): void {
  }

  /** `choose(i)` (FieldSheet.kt:30): the original's default is a no-op. */
  choose(i: number): void {
  }

  /** `gone()` (FieldSheet.kt:47): the original's default answers false. */
  gone(): boolean {
    return false;
  }

  typed(i: number): boolean {
    return i === 0 && this.edit.hasEntry;
  }

  adjust(now: number): boolean {
    if (!this.edit.editing || this.hud.shown) {
      return false;
    }
    this.hud.open(now, this.colsOf(), OffsetSheet.TITLE, this.value());
    return true;
  }

  tap(h: number): void {
    if (h === AdjustHit.Exit) {
      this.edit.keep();
      this.hud.dismiss();
    } else if (h === AdjustHit.Up0) {
      this.edit.step(1);
    } else if (h === AdjustHit.Down0) {
      this.edit.step(-1);
    } else {
      return;
    }
    this.refresh();
  }

  hold(i: number): boolean {
    if (i !== 0) {
      return false;
    }
    if (this.edit.editing) {
      this.edit.restore();
    }
    this.edit.entry(false);
    return true;
  }

  holdNumber(): boolean {
    if (!this.hud.shown) {
      return false;
    }
    this.edit.keep();
    this.hud.dismiss();
    this.edit.entry(true);
    return true;
  }

  scrim(): boolean {
    if (!this.edit.editing) {
      return false;
    }
    this.edit.restore();
    return true;
  }

  back(): boolean {
    if (this.hud.shown) {
      this.edit.restore();
      this.hud.dismiss();
      return true;
    }
    if (!this.edit.editing) {
      return false;
    }
    this.edit.restore();
    return true;
  }

  key(d: number): boolean {
    if (!this.hud.shown) {
      return false;
    }
    this.edit.coarse(d);
    this.refresh();
    return true;
  }

  dismiss(): void {
    this.hud.dismiss();
    if (this.edit.editing) {
      this.edit.restore();
    }
    this.edit.end();
  }
}

/** `offsetAsk(start, adjust, set)` (OffsetSheet.kt:147-160). */
export function offsetAsk(start: number, adjust: boolean, set: (ms: number) => void): TypedAsk {
  return new TypedAsk(OffsetSheet.ITEM, start.toString(), false, '-', OffsetSheet.UNIT, 0, 1,
    OffsetSheet.ENTRY_MAX,
    (t: string): string | null => (lyrOffsetParse(t) === null ? OffsetSheet.RANGE : null),
    (t: string): void => {
      const ms = lyrOffsetParse(t);
      if (ms !== null) {
        set(ms);
      }
    },
    true, adjust);
}

/** `lyrOffsetParse`: a typed offset, or null when it is out of range. */
export function lyrOffsetParse(s: string): number | null {
  const neg = s.startsWith('-');
  const d = neg ? s.substring(1) : s;
  if (d.length === 0 || d.length > OffsetSheet.DIGITS) {
    return null;
  }
  for (let i = 0; i < d.length; i++) {
    const c = d.charCodeAt(i);
    if (c < 48 || c > 57) {
      return null;
    }
  }
  const v = parseInt(d, 10);
  if (v > OffsetSheet.MAX_MS) {
    return null;
  }
  return neg ? -v : v;
}

// ------------------------------------------------------------------ drawing

const PEN = 64;

/** `pen64(u, ppu)` from Layout.kt: Math.round over a Float product. */
function pen64(u: number, ppu: number): number {
  return Math.round(f(f(f(u) * f(ppu)) * PEN));
}

/** `pen64(px)`: a pixel width as a 1/64 pen coordinate. */
function pen64Px(v: number): number {
  return Math.round(f(f(v) * PEN));
}

/**
 * `AdjustInk`: the words the overlay shows, cached per role and text.
 *
 * `roleStyle` in the original is `Fonts.style(role, rolePx, density,
 * role.tracking * ppu, scale.minStem)`; the port resolves the same face through
 * `roleFont` / `rolePx`, exactly as `NpMeasure` and `LyricsInk` do.
 */
export class AdjustInk {
  readonly g: NpLayout;
  private readonly used = new Map<string, Word>();
  private last = new Map<string, Word>();
  private readonly covers = new Map<number, Cover>();

  constructor(g: NpLayout) {
    this.g = g;
  }

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  px(r: Role): number {
    return rolePx(r, this.g.s, this.g.p);
  }

  frame(): void {
    this.last = this.used;
    this.used.clear();
  }

  word(r: Role, t: string): Word {
    const key = `${r.size}|${r.weight}|${r.cased}|${r.alpha}|${r.tracking}|${t}`;
    const hit = this.used.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const prev = this.last.get(key);
    if (prev !== undefined) {
      this.used.set(key, prev);
      return prev;
    }
    const s = this.g.s;
    const size = rolePx(r, s, this.g.p);
    const file = roleFont(r, s, this.g.p);
    const style = new TextFace(file, size, f(r.tracking * this.g.p) / size);
    const regular = new TextFace(file, size, style.track);
    const made = word(t, r.cased, style, regular, this.cover(file), s.board.fontHanMinPx,
      DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    this.used.set(key, made);
    return made;
  }
}

/** `AdjustText`: one word of the overlay, at a pen x and a baseline. */
export class AdjustText {
  readonly role: Role;
  readonly text: string;
  readonly x64: number;
  readonly base: number;
  readonly alpha: number;
  readonly clip: IntRect | null;

  constructor(role: Role, text: string, x64: number, base: number, alpha: number,
    clip: IntRect | null) {
    this.role = role;
    this.text = text;
    this.x64 = x64;
    this.base = base;
    this.alpha = alpha;
    this.clip = clip;
  }
}

/** `AdjustGlyph`: a plus or minus icon at a pixel centre. */
export class AdjustGlyph {
  readonly plus: boolean;
  readonly x: number;
  readonly y: number;
  readonly alpha: number;

  constructor(plus: boolean, x: number, y: number, alpha: number) {
    this.plus = plus;
    this.x = x;
    this.y = y;
    this.alpha = alpha;
  }
}

/** `AdjustPlace`: everything one overlay frame draws, and where. */
export class AdjustPlace {
  readonly scrim: number;
  readonly texts: AdjustText[];
  readonly glyphs: AdjustGlyph[];
  readonly numbers: IntRect[];

  constructor(scrim: number, texts: AdjustText[], glyphs: AdjustGlyph[], numbers: IntRect[]) {
    this.scrim = scrim;
    this.texts = texts;
    this.glyphs = glyphs;
    this.numbers = numbers;
  }
}

const EXIT = 'exit';

/** `adjustPlace`: the overlay's geometry at `now`. */
export function adjustPlace(h: AdjustHud, g: NpLayout, ink: AdjustInk, now: number): AdjustPlace {
  const s = g.s;
  const p = s.stdPpu;
  const b = s.board;
  const o = h.legs(now);
  const ls = Roles.overlayLabel;
  const ns = Roles.overlayNumber;
  const lit = f(f(o.group) * f(Tok.overlayLit));
  const dim = f(f(o.group) * f(Tok.overlayDim));
  const texts: AdjustText[] = [];
  const glyphs: AdjustGlyph[] = [];
  const numbers: IntRect[] = [];
  texts.push(new AdjustText(ls, EXIT, pen64(Tok.edge, p),
    px(Tok.edge, p) + Metrics.ascent(ink.px(ls)), f(f(o.exit) * f(Tok.overlayLit)), null));
  const n = Math.min(h.cols.length, COLS);
  const ltop = px(f(b.overlayMinusY + f(Tok.overlayGlyph / HALF)), p);
  const npx = ink.px(ns);
  const base = px(b.overlayRingY, p) + Math.round(f(f(npx) * f(Tok.adjustNumberDrop)));
  for (let i = 0; i < n; i++) {
    const col = h.cols[i];
    const cx = h.colX(i, s);
    glyphs.push(new AdjustGlyph(true, cx, px(Tok.overlayPlusY, p), col.up ? lit : dim));
    glyphs.push(new AdjustGlyph(false, cx, px(b.overlayMinusY, p), col.down ? lit : dim));
    texts.push(new AdjustText(ls, col.label,
      cx * PEN - Math.trunc(pen64Px(ink.word(ls, col.label).width) / HALF),
      ltop + px(Tok.overlayLabelDrop, p), dim, null));
    const w64 = pen64Px(ink.word(ns, col.num).width);
    const x64 = n < COLS ? pen64(Tok.edge, p) : cx * PEN - Math.trunc(w64 / HALF);
    const x0 = Math.trunc(x64 / PEN);
    numbers.push(new IntRect(x0, base - Metrics.ascent(npx),
      x0 + Math.ceil(f(w64 / PEN)) + 1, base + Metrics.descent(npx)));
    texts.push(new AdjustText(ns, col.num, x64, base, f(f(o.number) * f(Tok.overlayLit)), null));
  }
  const tb = px(b.overlayTitleBottom, p) - Metrics.descent(ink.px(Roles.toastTitle));
  const clip = new IntRect(px(Tok.edge, p), 0, px(f(Tok.canvasW - Tok.edge), p), s.heightPx);
  const dx = pen64Px(px(o.textDx, p));
  texts.push(new AdjustText(Roles.toastTitle, h.line2, pen64(Tok.edge, p) + dx, tb,
    f(f(f(o.text) * f(Tok.overlayDim)) * f(Roles.toastTitle.alpha)), clip));
  texts.push(new AdjustText(Roles.toastArtist, h.line1, pen64(Tok.edge, p) + dx,
    tb - px(Tok.overlayTextPitch, p),
    f(f(f(o.text) * f(Tok.overlayDim)) * f(Roles.toastArtist.alpha)), clip));
  return new AdjustPlace(f(f(o.scrim) * f(Tok.scrim_overlay_alpha)), texts, glyphs, numbers);
}

/** `adjustHud`: the overlay, drawn on `canvas`. */
export function adjustHud(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen,
  h: AdjustHud, g: NpLayout, ink: AdjustInk, now: number): void {
  if (!h.visible(now)) {
    return;
  }
  ink.frame();
  const pl = adjustPlace(h, g, ink, now);
  for (let i = 0; i < COLS; i++) {
    h.placed(i, i < pl.numbers.length ? pl.numbers[i] : null);
  }
  brush.setColor(Ink.BLACK);
  brush.setAlpha(Math.round(f(pl.scrim) * 255));
  // The scrim is the one raw `drawRect` here: it has to carry its own brush, the
  // way every other rect in the port does (`ToastDraw`, `MenuDraw`, `VolumeLayer`
  // …). Without the attach the canvas paints it with whatever brush is still
  // attached — the default opaque black — so the fade is ignored and the page
  // under the overlay disappears completely.
  canvas.attachBrush(brush);
  canvas.drawRect({ left: 0, top: 0, right: g.s.widthPx, bottom: g.s.heightPx });
  canvas.detachBrush();
  const gpx = px(Tok.overlayGlyph, g.s.stdPpu);
  brush.setColor(Ink.WHITE);
  for (const gl of pl.glyphs) {
    drawGlyph(canvas, brush, pen, gl.plus ? Glyphs.plus : Glyphs.minus, gl.x, gl.y, gpx,
      Math.round(f(gl.alpha) * 255));
  }
  for (const t of pl.texts) {
    if (t.alpha <= 0 || t.text.length === 0) {
      continue;
    }
    const w = ink.word(t.role, t.text);
    brush.setAlpha(Math.round(f(t.alpha) * 255));
    const c = t.clip;
    if (c === null) {
      drawWord(canvas, brush, w, f(t.x64 / PEN), f(t.base));
    } else {
      const rect: common2D.Rect = {
        left: c.left, top: c.top, right: c.right, bottom: c.bottom,
      };
      canvas.save();
      canvas.clipRect(rect, drawing.ClipOp.INTERSECT, true);
      drawWord(canvas, brush, w, f(t.x64 / PEN), f(t.base));
      canvas.restore();
    }
  }
}
