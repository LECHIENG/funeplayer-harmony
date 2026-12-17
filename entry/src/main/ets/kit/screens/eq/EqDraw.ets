// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqDraw.kt
// (GPL-3.0-or-later) — the draw half of an EQ page.
//
// What this file is. `EqDraw` is the EQ page's `RowsDraw`: it measures each line
// through the pane (`ink`), trims that cache when lines are gone (`keep`),
// answers the scrollbar (`thumbAt`), builds the per-row look (`look`), draws one
// line (`row`) and draws the whole content of a pivot at a scroll offset
// (`content`). `eqDraw` builds it — the rows measure, the per-line ink height the
// model reads back, the visible band and the model's scale.
//
// Nothing is wired: no host opens an EQ page, and the EQ layer (`EqLayer.kt`,
// which only forwards to `RowsLayer`) has no port counterpart — the header of
// `music/settings/RowsLayer.ets` says why the layer is a later slice.
//
// Fidelity notes.
//   * `Color` is an ARGB `number`, as everywhere else in this port.
//   * `rec: DrawRecord?` and `name: String` are gone with the recorder, so `row`
//     and `content` take the canvas and the look only — that is the shape
//     `RowsDraw` declares.
//   * `settingMeasure(s, fonts, density, covers, accentOff)` is the port's
//     `new SettingStyle(s, Roles.pageRowTitle, accentOff).measure()`, the way
//     `settingsDraw` builds it.
//   * `EqMeasure(s, measurer, fonts, density, covers, rows, accent, accentOff)`
//     is the port's `EqMeasure(s, rows, accent, accentOff)` (`EqPage.ets`).
//   * `pageSideOf(measurer, fonts, s, density, covers)` is `pageSideOf(s)`.
//   * `m.groups[p].name` is read only after `m.rows(p)` answered a line, so the
//     pivot is there; the port's `rows(p)` answers an empty list otherwise.
//   * `thumbOf(…, view.toLong(), m.content(p).toLong(), off.toLong())` takes
//     numbers in the port.
//   * `size.width` is `canvas.getWidth()`.
//   * `inks.getOrPut(r) { … }` is a read and, when absent, a measure and a set.
//   * `inks.keys.retainAll(set)` deletes the keys that are not in the set.

import { drawing } from '@kit.ArkGraphics2D';
import { Roles, Scale, px } from '../../Fonts';
import { RowGlow } from '../../RowsPaint';
import { SettingMeasure, SettingStyle } from '../../SettingRows';
import { ThumbRect, thumbOf } from '../../Thumb';
import { clipped, shifted } from '../../stack/MoveTypes';
import { SettingLook } from '../music/settings/SettingsModel';
import { PageSideOf, RowsDraw, pageSideOf } from '../music/settings/RowsLayer';
import { EqInk, EqLine, EqLook, EqMeasure, EqPane, RowEnter } from './EqPage';
import { EqModel } from './EqModel';

/** `EqDraw` (EqDraw.kt:22-74): the draw half of an EQ page. */
export class EqDraw implements RowsDraw<EqLine, EqLook> {
  readonly m: EqModel;
  readonly s: Scale;
  /** `measure` (EqDraw.kt:25): what the pane measures a line with. */
  readonly measure: EqMeasure;
  private readonly paneOf: () => EqPane;
  readonly accent: number;
  readonly side: PageSideOf | null = null;
  /** `top` / `bottom` / `view` (EqDraw.kt:30-32): the rows' band. */
  readonly top: number;
  readonly bottom: number;
  readonly view: number;
  private readonly inks: Map<EqLine, EqInk> = new Map<EqLine, EqInk>();
  private inked: EqPane | null = null;

  constructor(m: EqModel, s: Scale, measure: EqMeasure, paneOf: () => EqPane, accent: number,
    side: PageSideOf | null = null) {
    this.m = m;
    this.s = s;
    this.measure = measure;
    this.paneOf = paneOf;
    this.accent = accent;
    this.side = side;
    this.top = px(s.board.page_contentTop, s.ppu);
    this.bottom = px(s.stdContentBottom, s.stdPpu);
    this.view = this.bottom - this.top;
  }

  /** `ink(r)` (EqDraw.kt:36-43): the line's measured ink, cached per pane. */
  ink(r: EqLine): EqInk {
    const pane: EqPane = this.paneOf();
    if (pane !== this.inked) {
      this.inks.clear();
      this.inked = pane;
    }
    const have: EqInk | undefined = this.inks.get(r);
    if (have !== undefined) {
      return have;
    }
    const made: EqInk = pane.ink(r, this.measure);
    this.inks.set(r, made);
    return made;
  }

  /** `keep()` (EqDraw.kt:45-47): forget the ink of lines that are gone. */
  keep(): void {
    const rows: Set<EqLine> = new Set<EqLine>();
    for (let i = 0; i < this.m.groups.length; i++) {
      const rs: EqLine[] = this.m.groups[i].rows;
      for (let j = 0; j < rs.length; j++) {
        rows.add(rs[j]);
      }
    }
    const drop: EqLine[] = [];
    this.inks.forEach((v: EqInk, k: EqLine): void => {
      if (!rows.has(k)) {
        drop.push(k);
      }
    });
    for (let i = 0; i < drop.length; i++) {
      this.inks.delete(drop[i]);
    }
  }

  /** `thumbAt(p, off)` (EqDraw.kt:49): pivot `p`'s scrollbar. */
  thumbAt(p: number, off: number): ThumbRect | null {
    return thumbOf(this.s, this.top, this.bottom, this.view, this.m.content(p), off);
  }

  /** `look(p, i, now)` (EqDraw.kt:51-55): the row look, plus how far it has entered. */
  look(p: number, i: number, now: number): EqLook {
    const look: SettingLook = this.m.look(p, i, now);
    const rows: EqLine[] = this.m.rows(p);
    if (i < 0 || i >= rows.length) {
      return new EqLook(look, RowEnter.Rest);
    }
    const line: EqLine = rows[i];
    return new EqLook(look, this.paneOf().enter(this.m.groups[p].name, line, now));
  }

  /** `row(r, look)` (EqDraw.kt:57-60): one line, with its press glow. */
  row(canvas: drawing.Canvas, r: EqLine, look: EqLook): void {
    const k: EqInk = this.ink(r);
    const g: number | null = look.look.glow;
    const glow: RowGlow | null = g === null ? null : new RowGlow(this.m.glow, g);
    this.paneOf().line(canvas, r, k, look, glow);
  }

  /**
   * `content(p, off, look)` (EqDraw.kt:62-73): every line of pivot `p` the band
   * shows, at the pane's own scroll.
   */
  content(canvas: drawing.Canvas, p: number, off: number, look: (i: number) => EqLook): void {
    const rows: EqLine[] = this.m.rows(p);
    const tops: number[] = this.m.tops(p);
    clipped(canvas, 0, this.top, canvas.getWidth(), this.bottom, (): void => {
      for (let i = 0; i < rows.length; i++) {
        const h: number = this.ink(rows[i]).height;
        const y: number = this.top + tops[i] - off;
        if (y + h <= this.top || y >= this.bottom) {
          continue;
        }
        shifted(canvas, 0, y, (): void => {
          this.row(canvas, rows[i], look(i));
        });
      }
    });
  }
}

/**
 * `eqDraw(m, s, measurer, fonts, density, covers, accent, accentOff, pane)`
 * (EqDraw.kt:76-93): the rows measure, the per-line ink height the model reads,
 * the visible band and the model's scale.
 */
export function eqDraw(m: EqModel, s: Scale, accent: number, accentOff: boolean,
  pane: () => EqPane): EqDraw {
  const style: SettingStyle = new SettingStyle(s, Roles.pageRowTitle, accentOff);
  const rows: SettingMeasure = style.measure();
  const d: EqDraw = new EqDraw(m, s, new EqMeasure(s, rows, accent, accentOff), pane, accent,
    pageSideOf(s));
  m.heightOf = (r: EqLine): number => d.ink(r).height;
  m.view = d.view;
  m.scale(s.ppu);
  return d;
}
