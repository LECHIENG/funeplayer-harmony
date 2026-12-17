// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqPage.kt
// (GPL-3.0-or-later) — the ten types an EQ page is made of.
//
// What this file is. `EqPage.kt` is the kit side of the EQ / headphone-correction
// page: the id the stack keys on, the screen the host hands the kit, the line and
// ink interfaces the rows are measured and drawn through, the per-row enter state,
// the measure, and the two interfaces the pane and the host talk over. Nothing
// here decides or draws anything by itself.
//
// What is ported here, and what is not. All ten types — `EqId` (:22), `EqScreen`
// (:24), `EqLine` (:26-28), `EqInk` (:30-32), `RowEnter` (:34-38), `EqLook` (:40),
// `EqMeasure` (:42-51), `EqPane` (:53-73), `EqActs` (:75-93) and `EqPage` (:95).
// Nothing is wired: `EqModel`, the rows pane, the painters and the app-side
// `EngineEq` are later slices, and the settings page's `eq` / `correction eq` rows
// answer true without opening anything (`pages/Index.ets`'s `openSettingsRow`).
//
// Fidelity notes.
//   * `EqId` is a `data class … : PageId` in the original; the port has no
//     `PageId` marker — a page is its tag number here (`MusicPage.ets`) — so
//     `EqId` is a plain class over its header, the way `SettingsId` is.
//   * `RowEnter.alpha` is a `Float` and is frounded, as every float the port
//     stores.
//   * `EqMeasure` carries `text: TextMeasurer`, `fonts`, `density` and `covers`
//     in the original. The port has no measurer object: a measure resolves a
//     role's face itself, the way `NpMeasure` does, so those four are not
//     constructor fields and `word` below is what the page's text code calls.
//   * `EqPane.pivots` is a Compose `State`; the port redraws from one frame
//     callback, so it is a method that hands the pivots over, as `FieldSheet`'s
//     computed members are.
//   * `EqPane.line` is a `DrawScope` extension taking `rec: DrawRecord?` and
//     `name`; the port draws on a `drawing.Canvas` and drops the recorder's two
//     arguments, as every other painter here does.
//   * `EqPane`'s default members (`enter` = `RowEnter.Rest`, `moving` = false,
//     `rest` / `opened` / `left` = no-op, `hold` = false) and `EqActs.sheet`'s
//     default arguments (`closed` = no-op, `keep` = false) cannot be written on
//     an ArkTS interface, so every member is declared and the implementer
//     supplies the original's default.
//   * `EqActs.adjust` returns the original's `RowAdjust` (RowAdjust.kt:5-17).
//     The port's app-side `settings/RangeAdjust.ets` keeps that interface for the
//     settings rows, and a kit file cannot import an app file, so the same shape
//     is declared here as `EqRowAdjust`. `key(d)` (RowAdjust.kt:16) is on both
//     as `keyPress` — the `key` name is the line's own — and `PaneAdjust` steps
//     coarse (EqRowsPane.kt:608-612).
//   * `EqActs.launch(block: suspend () -> Unit)` has no `suspend` in ArkTS; the
//     block is a plain call here and the host decides what it waits on.

import { drawing } from '@kit.ArkGraphics2D';
import { Role, roleFont, rolePx } from '../../Fonts';
import type { Scale } from '../../Fonts';
import { Cover, TextFace, Word, word } from '../../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../../text/Bidi';
import { AdjustHud, FieldSheet } from '../../np/AdjustHud';
import { RowGlow } from '../../RowsPaint';
import { SettingMeasure } from '../../SettingRows';
import { RowPivot, SettingLook, SettingSheet } from '../music/settings/SettingsModel';

/** `EqId` (EqPage.kt:22): which EQ page this is — the header word it prints. */
export class EqId {
  readonly header: string;

  constructor(header: string) {
    this.header = header;
  }
}

/** `EqScreen` (EqPage.kt:24): what the host hands the kit for an EQ page. */
export class EqScreen {
  readonly entry: number;
  readonly id: EqId;
  readonly pivot: string | null;

  constructor(entry: number, id: EqId, pivot: string | null = null) {
    this.entry = entry;
    this.id = id;
    this.pivot = pivot;
  }
}

/** `EqLine` (EqPage.kt:26-28): one line of an EQ page; its key is all the page knows. */
export interface EqLine {
  readonly key: string;
}

/** `EqInk` (EqPage.kt:30-32): a measured line, and how tall it is. */
export interface EqInk {
  readonly height: number;
}

/** `RowEnter` (EqPage.kt:34-38): how far a row has entered, and where it sits. */
export class RowEnter {
  readonly alpha: number;
  readonly shift: number;

  constructor(alpha: number, shift: number) {
    this.alpha = Math.fround(alpha);
    this.shift = shift;
  }

  /** `RowEnter.Rest` (EqPage.kt:36-37): a row that has arrived. */
  static readonly Rest: RowEnter = new RowEnter(1.0, 0);
}

/** `EqLook` (EqPage.kt:40): the row look and the enter state one frame draws with. */
export class EqLook {
  readonly look: SettingLook;
  readonly enter: RowEnter;

  constructor(look: SettingLook, enter: RowEnter) {
    this.look = look;
    this.enter = enter;
  }
}

/**
 * `EqMeasure` (EqPage.kt:42-51): the scale, the rows' geometry and the two accent
 * facts an EQ page measures and draws with.
 *
 * The original also carries `text: TextMeasurer`, `fonts`, `density` and
 * `covers`; the port has no measurer object, so those four are not constructor
 * fields and `word` below resolves a role's face itself, as `NpMeasure` does.
 */
export class EqMeasure {
  readonly s: Scale;
  readonly rows: SettingMeasure;
  readonly accent: number;
  readonly accentOff: boolean;
  private readonly covers: Map<number, Cover> = new Map<number, Cover>();

  constructor(s: Scale, rows: SettingMeasure, accent: number, accentOff: boolean) {
    this.s = s;
    this.rows = rows;
    this.accent = accent;
    this.accentOff = accentOff;
  }

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  /**
   * `m.text.word(text, role)`: one shaped word in a role.
   *
   * The port's roles all resolve to one Selawik weight at a time, so the styled
   * face is the regular face and no fallback applies — but the cover is still
   * passed, so a role that does diverge keeps working (`NpMeasure.word`).
   */
  word(t: string, r: Role): Word {
    const size = rolePx(r, this.s, this.s.ppu);
    const file = roleFont(r, this.s, this.s.ppu);
    const style = new TextFace(file, size, Math.fround(r.tracking * this.s.ppu) / size);
    return word(t, r.cased, style, new TextFace(file, size, style.track), this.cover(file),
      this.s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  }
}

/**
 * `EqPane` (EqPage.kt:53-73): what an EQ page's rows do.
 *
 * The original's default members are `enter` = `RowEnter.Rest`, `moving` = false,
 * `rest` / `opened` / `left` = no-op and `hold` = false.
 */
export interface EqPane {
  /** `pivots: State<List<RowPivot<EqLine>>>`: the pivots and their lines, right now. */
  pivots(): RowPivot<EqLine>[];

  /** `ink(line, m)`: the line's measured ink. */
  ink(line: EqLine, m: EqMeasure): EqInk;

  /** `DrawScope.line(line, ink, look, glow, rec, name)`: draw one line. */
  line(canvas: drawing.Canvas, line: EqLine, ink: EqInk, look: EqLook, glow: RowGlow | null): void;

  /** `enter(pivot, line, now)`: how far a line has entered. */
  enter(pivot: string, line: EqLine, now: number): RowEnter;

  /** `moving(now)`: is anything in the pane still moving? */
  moving(now: number): boolean;

  /** `rest(now)`: the pane settled. */
  rest(now: number): void;

  /** `opened()`: the page was opened. */
  opened(): void;

  /** `tap(pivot, line, acts)`: a line was tapped; true when the pane took it. */
  tap(pivot: string, line: EqLine, acts: EqActs): boolean;

  /** `hold(pivot, line, acts)`: a line was held; true when the pane took it. */
  hold(pivot: string, line: EqLine, acts: EqActs): boolean;

  /** `left(pivot)`: the page left this pivot. */
  left(pivot: string): void;
}

/**
 * `EqRowAdjust` (RowAdjust.kt:5-17): what the host's adjust overlay drives for an
 * EQ line — the kit-side shape of the port's app-side `RowAdjust`.
 */
export interface EqRowAdjust {
  readonly hud: AdjustHud;
  readonly key: string;

  open(now: number): boolean;

  tap(h: number): void;

  back(): void;

  revert(): void;

  number(side: number): boolean;

  /**
   * `key(d)` (RowAdjust.kt:16): a volume key while the adjust is open. The
   * line's own `key` already owns the name, so it is `keyPress` here.
   */
  keyPress(d: number): boolean;

  landed(): void;

  finish(): void;
}

/**
 * `EqActs` (EqPage.kt:75-93): what the pane may ask the host to do.
 *
 * `sheet`'s arguments `closed` and `keep` default to a no-op and false in the
 * original.
 */
export interface EqActs {
  /** `now()`: the frame clock. */
  now(): number;

  /** `sheet(sheet, pick, closed, keep)`: open a menu; false when the host refused it. */
  sheet(sheet: SettingSheet, pick: (i: number) => boolean, closed: () => void, keep: boolean): boolean;

  /** `fields(sheet)`: open a field sheet. */
  fields(sheet: FieldSheet): boolean;

  /** `adjust(make)`: open the adjust overlay over what `make` builds. */
  adjust(make: (hud: AdjustHud, done: (ok: boolean) => void) => EqRowAdjust): boolean;

  /** `focus(key)`: carry the focus to a line. */
  focus(key: string): void;

  /** `toast(line1, line2)`: say two lines. */
  toast(line1: string, line2: string): void;

  /** `close()`: close the page. */
  close(): void;

  /** `handOff()`: the page is being left. */
  handOff(): void;

  /** `launch(block)`: run a block off the frame's work. */
  launch(block: () => void): void;
}

/** `EqPage` (EqPage.kt:95): an EQ page — its id and the pane that draws it. */
export class EqPage {
  readonly id: EqId;
  readonly pane: EqPane;

  constructor(id: EqId, pane: EqPane) {
    this.id = id;
    this.pane = pane;
  }
}
