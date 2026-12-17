// Ported 1:1 from kit/screens/.../settings/SettingsPaint.kt (GPL-3.0-or-later).
//
// The settings page's painter: `SettingsDraw` measures every row of a pivot and
// draws one (`SettingsPaint.kt:37-104`), and `SettingsPaint` hands that to the
// transition painter as a `PagePaint` (`SettingsPaint.kt:123-151`).
//
// What the original splits in three, the port keeps in two files. `RowsDraw` and
// `RowsPaint` (`RowsLayer.kt:52-70`, `RowsPaint.kt:20-59`) are the generic rows
// page this one extends; they are not ported as classes, because no other page in
// this port extends them yet. Their bodies are folded in here exactly as they
// stand: the draw half (`m`, `s`, `top` / `bottom` / `view`, `look`, `row`,
// `content`, `thumbAt`, `keep`) is what `SettingsDraw` overrides, and the paint
// half (`chrome`, `header`, `grounded`, `kind`, `top`, `bottom`, `count`,
// `scroll`, `rowY`, `ground`, `row`, `thumbFade`, `thumb`) is what `SettingsPaint`
// implements.
//
// Fidelity notes.
//   * `Color` is an ARGB `number`, as everywhere else in this port.
//   * `rec: DrawRecord?` and `name: String` are gone with the recorder.
//   * `pageSideOf` is not ported, so `side` is null: `wordSide` answers
//     `headerSide(chrome, d.s)` for both pivot values — the same branch the
//     original takes when `side` is null (RowsPaint.kt:42-48) — and `rowSide`
//     answers null. `hideRow` is ported whole.
//   * `ground` is the ported `pageGround(bands, accent, leave, arrive)`, as
//     RowsPaint.kt:40 has it.
//   * The layer's scrollbar (`ThumbLayer` with `switchThumb`) is host-side; the
//     painter keeps `RowsPaint`'s own `thumbFade` / `thumb`, which is what the
//     shell's rest draw asks for.
//   * `SettingsDraw.content` is the layer's own draw call (the side being shown
//     while a pivot switch runs), not `PagePaint.content`, which is the
//     transition painter's `Content` machinery and stays the base class's.

import { drawing } from '@kit.ArkGraphics2D';
import { Chrome } from '../../../Chrome';
import { Roles, Scale, px } from '../../../Fonts';
import { Tok } from '../../../../gen/Tok';
import { Ink } from '../../../np/NpDraw';
import { PageKind } from '../../../stack/PageStack';
import { PagePaint, WordSide, clipped, layered, shifted } from '../../../stack/MoveTypes';
import type { Word } from '../../../text/Words';
import { RowGlow } from '../../../RowsPaint';
import { Band, pageGround } from '../../../Ground';
import {
  SettingInk, SettingMeasure, SettingStyle, settingInk, settingSub, settingSwatch, settingTitle,
  settingValue,
} from '../../../SettingRows';
import { ThumbRect, thumbOf } from '../../../Thumb';
import { drawThumb } from '../../../np/LyricsDraw';
import { HeaderLook, SettingLook, SettingRow, SettingsModel } from './SettingsModel';
import { headerSide } from '../hub/HubPagePaint';

/** `SettingsDraw` (SettingsPaint.kt:37-86): the draw half of a settings page. */
export class SettingsDraw {
  readonly m: SettingsModel;
  readonly s: Scale;
  readonly measure: SettingMeasure;
  private readonly inkOf: (r: SettingRow, edit: boolean) => SettingInk;
  readonly accent: number;
  /** `top` / `bottom` / `view` (SettingsPaint.kt:45-47): the rows' band. */
  readonly top: number;
  readonly bottom: number;
  readonly view: number;
  private readonly inks: Map<SettingRow, SettingInk> = new Map<SettingRow, SettingInk>();
  private readonly edits: Map<SettingRow, SettingInk> = new Map<SettingRow, SettingInk>();
  /** `hidden` (SettingsPaint.kt:50): the row the transition painter took away. */
  hidden: string | null = null;

  constructor(m: SettingsModel, s: Scale, measure: SettingMeasure,
    inkOf: (r: SettingRow, edit: boolean) => SettingInk, accent: number) {
    this.m = m;
    this.s = s;
    this.measure = measure;
    this.inkOf = inkOf;
    this.accent = accent;
    this.top = px(s.board.page_contentTop, s.ppu);
    this.bottom = px(s.stdContentBottom, s.stdPpu);
    this.view = this.bottom - this.top;
  }

  /** `ink(r, edit)` (SettingsPaint.kt:52): the row's measured ink, cached. */
  ink(r: SettingRow, edit: boolean = false): SettingInk {
    const map: Map<SettingRow, SettingInk> = edit ? this.edits : this.inks;
    const k: SettingInk | undefined = map.get(r);
    if (k !== undefined) {
      return k;
    }
    const made: SettingInk = this.inkOf(r, edit);
    map.set(r, made);
    return made;
  }

  /** `keep()` (SettingsPaint.kt:54-58): forget the ink of rows that are gone. */
  keep(): void {
    const rows: Set<SettingRow> = new Set<SettingRow>();
    for (let i = 0; i < this.m.groups.length; i++) {
      const rs: SettingRow[] = this.m.groups[i].rows;
      for (let j = 0; j < rs.length; j++) {
        rows.add(rs[j]);
      }
    }
    const drop: SettingRow[] = [];
    this.inks.forEach((v: SettingInk, k: SettingRow): void => {
      if (!rows.has(k)) {
        drop.push(k);
      }
    });
    this.edits.forEach((v: SettingInk, k: SettingRow): void => {
      if (!rows.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.inks.delete(drop[i]);
      this.edits.delete(drop[i]);
    }
  }

  /** `thumbAt(p, off)` (SettingsPaint.kt:60): pivot `p`'s scrollbar. */
  thumbAt(p: number, off: number): ThumbRect | null {
    return thumbOf(this.s, this.top, this.bottom, this.view,
      this.m.base(p) === 0 ? this.view : this.m.content(p), off);
  }

  /** `look(p, i, now)` (SettingsPaint.kt:62). */
  look(p: number, i: number, now: number): SettingLook {
    return this.m.look(p, i, now);
  }

  /**
   * `row(ink, look, swatch, title)` (SettingsPaint.kt:66-71): value, swatch,
   * sub-line, then the title — the title last, because its press glow is drawn
   * under its own words.
   */
  row(canvas: drawing.Canvas, ink: SettingInk, look: SettingLook, swatch: number | null,
    title: boolean = true): void {
    settingValue(canvas, ink, look.value, look.edit ? this.accent : Ink.WHITE);
    if (swatch !== null) {
      settingSwatch(canvas, ink, swatch, look.swatch);
    }
    settingSub(canvas, ink, look.sub);
    if (title) {
      settingTitle(canvas, ink, look.title,
        look.glow === null ? null : new RowGlow(this.m.glow, look.glow));
    }
  }

  /**
   * `content(p, off, …, look)` (SettingsPaint.kt:73-85): every row of pivot `p`
   * that the band shows, at the pane's own scroll.
   */
  content(canvas: drawing.Canvas, p: number, off: number,
    look: (i: number) => SettingLook): void {
    const rows: SettingRow[] = this.m.rows(p);
    const tops: number[] = this.m.tops(p);
    clipped(canvas, 0, this.top, canvas.getWidth(), this.bottom, (): void => {
      for (let i = 0; i < rows.length; i++) {
        const k: SettingInk = this.ink(rows[i]);
        const y: number = this.top + tops[i] - off;
        if (y + k.size.px <= this.top || y >= this.bottom) {
          continue;
        }
        const l: SettingLook = look(i);
        shifted(canvas, 0, y, (): void => {
          this.row(canvas, this.ink(rows[i], l.edit), l, rows[i].swatch);
        });
      }
    });
  }
}

/**
 * `settingsDraw(m, s, measurer, fonts, density, covers, accent, accentOff)`
 * (SettingsPaint.kt:88-104): the measure, the per-row ink, and the three model
 * fields the rows page reads back from its draw.
 */
export function settingsDraw(m: SettingsModel, s: Scale, accent: number,
  accentOff: boolean): SettingsDraw {
  const style: SettingStyle = new SettingStyle(s, Roles.pageRowTitle, accentOff);
  const meas: SettingMeasure = style.measure();
  const d: SettingsDraw = new SettingsDraw(m, s, meas, (r: SettingRow, edit: boolean): SettingInk => {
    const words: string[] = r.words.concat(r.shows);
    if (r.live !== null) {
      words.push(r.value);
    }
    return settingInk(style, meas, r.title, r.live !== null ? r.live : r.value, words, r.sub,
      r.editable, r.tall, r.swatch !== null, edit);
  }, accent);
  m.heightOf = (r: SettingRow): number => d.ink(r).size.px;
  m.view = d.view;
  m.scale(s.ppu);
  return d;
}

/** `settingsChrome(c, look)` (SettingsPaint.kt:106-121): the title's pen and alpha. */
export function settingsChrome(c: Chrome, look: HeaderLook): Chrome {
  switch (look) {
    case HeaderLook.Settings:
      c.headerPen = Tok.page_settingsHeaderX;
      c.headerAlpha = Tok.page_settingsHeaderAlpha;
      break;
    case HeaderLook.Page:
      c.headerPen = Tok.page_headerX;
      c.headerAlpha = Tok.page_settingsHeaderAlpha;
      break;
    case HeaderLook.Default:
      c.headerPen = Tok.page_headerX;
      c.headerAlpha = Roles.pageHeader.alpha;
      break;
  }
  return c;
}

/**
 * `SettingsPaint` (SettingsPaint.kt:123-151) over `RowsPaint` (RowsPaint.kt:20-59).
 *
 * The paint is built per frame by the host, so `p` and `tops` are read once at
 * construction, exactly as the original does. The base's `bands` and `accent`
 * feed `pageGround`; the recorder's `thumbParts` is gone with the recorder.
 */
export class SettingsPaint extends PagePaint {
  private readonly d: SettingsDraw;
  private readonly chrome_: Chrome;
  private readonly item_: number;
  private readonly m: SettingsModel;
  /** `p` (RowsPaint.kt:28): the pivot this paint was built for. */
  private readonly p: number;
  private readonly tops: number[];
  /** `bands` (RowsPaint.kt:24): the window's level bands, cut by the host. */
  private readonly bands_: Band[];
  /** `accent` (RowsPaint.kt:25): the colour the page ground tints towards. */
  private readonly accent: number;
  private readonly brush: drawing.Brush;

  constructor(d: SettingsDraw, chrome: Chrome, item: number, bands: Band[], accent: number) {
    super();
    this.d = d;
    this.chrome_ = chrome;
    this.item_ = item;
    this.m = d.m;
    this.p = d.m.pivot;
    this.tops = d.m.tops(this.p);
    this.bands_ = bands;
    this.accent = accent;
    this.brush = new drawing.Brush();
    this.brush.setAntiAlias(true);
  }

  chrome(): Chrome | null {
    return this.chrome_;
  }

  header(): Word | null {
    return this.chrome_.header;
  }

  item(): number {
    return this.item_;
  }

  grounded(): boolean {
    return true;
  }

  kind(): PageKind {
    return PageKind.Hub;
  }

  top(): number {
    return this.d.top;
  }

  bottom(): number {
    return this.d.bottom;
  }

  count(): number {
    return this.tops.length;
  }

  scroll(): number {
    return this.m.paneOf(this.p).px;
  }

  /** `rowY(i)` (RowsPaint.kt:38): past the last row, the list's end. */
  rowY(i: number): number {
    return this.d.top + (i < this.tops.length ? this.tops[i] : this.m.content(this.p));
  }

  /** `ground(leave, arrive)` (RowsPaint.kt:40): `pageGround(bands, accent, leave, arrive)`. */
  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
    pageGround(canvas, this.d.s.widthPx, this.d.s.heightPx, this.bands_, this.accent, leave, arrive);
  }

  /** `row(i, y, now)` (SettingsPaint.kt:132-136). */
  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
    const rows: SettingRow[] = this.m.rows(this.p);
    if (i < 0 || i >= rows.length) {
      return;
    }
    const r: SettingRow = rows[i];
    const look: SettingLook = this.d.look(this.p, i, now);
    shifted(canvas, 0, y, (): void => {
      this.d.row(canvas, this.d.ink(r, look.edit), look, r.swatch, r.key !== this.d.hidden);
    });
  }

  /**
   * `rest`: the page at rest, or the switching layer while a pivot switch runs.
   *
   * RowsLayer.kt:216-221 puts the live column at `alpha = 0` while switching and
   * lets it ride `dragX` otherwise; RowsLayer.kt:237-251 draws the side's own
   * content through the motion's `dx` and `alpha`, with the incoming side's look
   * clock starting at `at + motion_pivotOut`.
   */
  rest(canvas: drawing.Canvas, now: number): void {
    const m: SettingsModel = this.m;
    const at: number | null = m.switchAt;
    if (at === null || !m.switching(now)) {
      const drag: number = m.dragX(now, this.d.s.ppu);
      // FuneList 的 translationY = -touch.over：设置行列表跟着超滚位移回弹。
      const ov: number = m.over;
      if (drag === 0 && ov === 0) {
        super.rest(canvas, now);
      } else {
        shifted(canvas, drag, -ov, (): void => {
          super.rest(canvas, now);
        });
      }
      return;
    }
    const side: number = m.side(now);
    const shownAt: number = side === m.pivot ? at + Tok.motion_pivotOut : at;
    const dx: number = m.motion.dx(now, this.d.s.ppu);
    const a: number = m.motion.alpha(now);
    layered(canvas, a, (): void => {
      shifted(canvas, dx, 0, (): void => {
        this.d.content(canvas, side, m.paneOf(side).px, (r: number): SettingLook =>
          this.d.look(side, r, shownAt));
      });
    });
  }

  /** `tapsRow` (SettingsPaint.kt:130): a settings row is not a morph source. */
  tapsRow(): boolean {
    return false;
  }

  /** `hideRow(row)` (SettingsPaint.kt:148-150). */
  hideRow(row: number): void {
    const rows: SettingRow[] = this.m.rows(this.p);
    this.d.hidden = row >= 0 && row < rows.length ? rows[row].key : null;
  }

  /**
   * `wordSide(pivot)` — RowsPaint.kt:42-48.
   *
   * The original reads the active pivot label when `pivot` is set and `d.side`
   * is not null; the port has no `pageSideOf`, so `side` is null and both
   * branches answer the header side.
   */
  wordSide(_pivot: boolean): WordSide | null {
    return headerSide(this.chrome_, this.d.s);
  }

  /** `thumbFade(at)` (RowsPaint.kt:55). */
  thumbFade(at: number): number {
    return this.m.fade.at(at);
  }

  /** `thumb(fade)` (RowsPaint.kt:57-60). */
  thumb(canvas: drawing.Canvas, fade: number): void {
    const r: ThumbRect | null = this.d.thumbAt(this.p, this.scroll());
    if (r !== null) {
      drawThumb(canvas, this.brush, r, fade);
    }
  }
}
