// Ported 1:1 from kit/kit/.../kit/Menu.kt (`menuInk`, lines 446-531, and
// `DrawScope.menu`, lines 533-601) and kit/kit/.../kit/MenuLayer.kt (`faded`
// and `menuLayer`, lines 46-72) (GPL-3.0-or-later).
//
// This is the drawing half the state files (`Menu.ets`, `MenuInk.ets`,
// `MenuLayer.ets`) left out:
//
//   * `menuInk`  — shapes the title and every row, and decides each row's height
//     (a lead row that carries parts is taller, and a mixed lead row that does
//     not fit wraps onto a second line).
//   * `drawMenu` — the panel: the elevated ground for a sheet, the title, every
//     laid-out row with its focus / press alpha, the value column, the swatches
//     and the scrollbar.
//   * `menuLayer` — the overlay around it: the scrim, the rise, and the fade
//     layer the whole panel is drawn through while it moves.
//
// Fidelity notes.
//   * `roleStyle(role, s, density, Ink.white, ppu)` becomes `faceOf`: the role's
//     font file at its `rolePx`, with the role's tracking scaled by `ppu` and
//     handed over as em, exactly as `HomeDraw.faceOf` does.
//   * `TextMeasurer.word` / `textWidth` are `Words.word` / `Words.textWidth`.
//     The styled and regular faces are the same file (the port's roles resolve
//     to one Selawik weight at a time), and the cover is still passed so a role
//     that diverges keeps its fallback.
//   * `Accent.bold(style, accentOff)` on the edited value row is
//     `Accent.boldWeight` applied to a copy of the role, which is the edit the
//     original performs on its `TextStyle`.
//   * `mixedRole(r)` is `Role(r.size, r.weight, Case.Mixed, r.alpha, r.tracking)`
//     — the original's private helper, kept private here.
//   * `pen64(px)` (the one-argument overload) is `pen64Px`; `pen64(u, ppu)` is
//     the two-argument one. `Menu.plan` already reads the port's names.
//   * The row's glow texts are built here, not in `MenuRow`: `MenuInk` keeps the
//     original's `List<GlowText>` as `object[]`, and `pressGlow` wants
//     `HomeGlowText`. The list is kept beside the row in a module map, rebuilt
//     with the ink, so nothing has to be cast.
//   * `faded(alpha, paint)` is `MoveTypes.layered`, which skips the layer at full
//     alpha exactly as the original does. `saveLayer` takes the whole surface,
//     which is what `drawContext.canvas.saveLayer(Rect(0, 0, w, h), paint)` does.
//   * `translate(0f, (sh.dy * plan.panelH).roundToInt().toFloat())` is a whole
//     pixel shift: `Math.round` rounds ties toward +Infinity, as Kotlin does.
//   * `dialogPivot` scales the dialog branch; a sheet never takes it, but the
//     branch is ported with it so `menuLayer` stays the original's function.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../gen/Tok';
import { Case, Metrics, Role, Roles, Scale, px, roleFont, rolePx } from './Fonts';
import { Edges } from './Edges';
import { pen64, pen64Px, penFloor, penPx } from './Layout';
import { alpha255 } from './Alpha';
import { Accent } from './Accent';
import { drawWord } from './text/Draw';
import { Cover, TextFace, Word, textWidth, word } from './text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from './text/Bidi';
import { Menu, MenuForm } from './Menu';
import { MenuInk, MenuPlan, MenuRow } from './MenuInk';
import { OverKind, Overlay } from './motion/Motion';
import { layered, zoomed } from './stack/MoveTypes';
import { dialogPivot } from './MenuLayer';
import { pressGlow } from './RowsPaint';
import { Rows } from './Rows';
import { HomeGlowText } from './home/Home';
import { drawThumb } from './np/LyricsDraw';
import { Ink } from './np/NpDraw';
import { nextCluster, wrapAt, wrapRanges } from './Wrap';

/** `PAIR`: the divisor for centring a line in its pitch, and the wrap row count. */
const PAIR = 2;

function f(v: number): number {
  return Math.fround(v);
}

/** `mixedRole(r)`: the same role, cased `Mixed`. */
function mixedRole(r: Role): Role {
  return new Role(r.size, r.weight, Case.Mixed, r.alpha, r.tracking);
}

/**
 * One role's `TextFace`, resolved the way `HomeDraw.faceOf` resolves it: the
 * role's font file at its `rolePx`, with the role's tracking scaled by `ppu`.
 */
function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/** The cover of one font file, resolved once. */
const covers: Map<number, Cover> = new Map<number, Cover>();

function coverOf(file: number): Cover {
  let c = covers.get(file);
  if (c === undefined) {
    c = Cover.ofFile(file);
    covers.set(file, c);
  }
  return c;
}

function wordOf(t: string, r: Role, s: Scale, ppu: number): Word {
  const face = faceOf(r, s, ppu);
  return word(t, r.cased, face, face, coverOf(face.file), s.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
}

/** The glow texts of each row, rebuilt with the ink (`MenuRow.glow`'s contents). */
const glowTexts: Map<MenuRow, HomeGlowText[]> = new Map<MenuRow, HomeGlowText[]>();

/**
 * `menuInk(m, fonts, menu, s, density, accentOff, covers)`: measure the title and
 * every row.
 *
 * `pin` is the count of rows that stay put — a sheet with values or cells, or any
 * menu with lead parts, pins its `lead` rows. `parts` says whether the lead rows
 * carry a second line (`wraps`) or a sub line (`subs`).
 */
export function menuInk(menu: Menu, s: Scale, accentOff: boolean): MenuInk {
  const pitch = px(Tok.settingsPitch, s.ppu);
  const edge = px(Tok.edge, s.ppu);
  const titleRole = menu.mixedTitle ? mixedRole(Roles.dialogTitle) : Roles.dialogTitle;
  const titlePx = rolePx(titleRole, s, s.stdPpu);
  const itemRole = Roles.dialogItem;
  const mixedItem = mixedRole(Roles.dialogItem);
  const itemPx = rolePx(itemRole, s, s.ppu);
  const valuePx = rolePx(Roles.settingsValue, s, s.ppu);
  const countPx = rolePx(Roles.listCount, s, s.ppu);
  const title = wordOf(menu.title, titleRole, s, s.stdPpu);
  const titleH = menu.title.length === 0 ? 0 : Metrics.ascent(titlePx) + Metrics.descent(titlePx);
  const parts = menu.wraps.length > 0 || menu.subs.length > 0 || menu.wrapLeadOn;
  const pin = ((menu.form === MenuForm.Sheet && (menu.valueSheet || menu.cellsOn)) || parts)
    ? menu.lead : 0;
  const w = s.widthPx;
  const mixedFace = faceOf(mixedItem, s, s.ppu);
  const mixedWidth = textWidth(mixedItem.cased, mixedFace, mixedFace, coverOf(mixedFace.file),
    s.board.fontHanMinPx);
  const width64 = (t: string): number => pen64Px(mixedWidth(t));
  let leadRows: string[] = [];
  if (menu.wrapLeadOn && menu.lead > 0) {
    const t0 = menu.items[0];
    const ranges = wrapRanges(t0, pen64Px(w - edge) - pen64(Tok.edge, s.ppu), PAIR,
      (b: number, e: number): number => width64(t0.substring(b, e)),
      (p: number, e: number): number => nextCluster(t0, p, e));
    leadRows = ranges.map((r: number[]): string => t0.substring(r[0], r[1]));
  }
  const rows: MenuRow[] = [];
  glowTexts.clear();
  for (let i = 0; i < menu.items.length; i++) {
    const item = menu.items[i];
    const t = leadRows.length > 0 && i === 0 ? leadRows[0] : item;
    const line = menu.readOnly || i < menu.lead;
    const note = menu.valueSheet && i < menu.lead && !menu.wrapLeadOn;
    const isMixed = i === menu.mixedRow || (i < menu.mixed.length ? menu.mixed[i] : false);
    const role = note ? Roles.settingsValue : (isMixed ? mixedItem : itemRole);
    const rowPx = note ? valuePx : itemPx;
    const v = i < menu.values.length ? menu.values[i] : '';
    // `Accent.bold(style(valueRole), accentOff)` on the edited row.
    const vr = Roles.settingsValue;
    const valueRole = i === menu.edit
      ? new Role(vr.size, Accent.boldWeight(vr.weight, accentOff), vr.cased, vr.alpha, vr.tracking)
      : vr;
    const value = v.length === 0 ? null : wordOf(v, valueRole, s, s.ppu);
    const vx64 = value === null
      ? -2147483648
      : pen64Px(w) - pen64(Tok.edge, s.ppu) - pen64Px(value.width);
    const clipX = value === null ? w - edge : penFloor(vx64) - px(Tok.gutter, s.ppu);
    let h = pitch;
    let cut = 0;
    const si = i - menu.lead;
    const swatch = si >= 0 && si < menu.swatchColors.length;
    const wrapText = leadRows.length > 1 && i === 0
      ? leadRows[1]
      : (i < menu.wraps.length ? menu.wraps[i] : '');
    const subText = i < menu.subs.length ? menu.subs[i] : '';
    if (parts && i < menu.lead) {
      if (wrapText.length > 0) {
        h += Metrics.ascent(itemPx) + Metrics.descent(itemPx);
      }
      if (subText.length > 0) {
        h += Metrics.ascent(countPx) + Metrics.descent(countPx);
      }
    } else if (menu.form === MenuForm.Sheet && line && !note && isMixed
      && (menu.readOnly || i < pin) && !swatch) {
      const room64 = pen64Px(clipX) - pen64(Tok.edge, s.ppu);
      if (width64(t) > room64) {
        const k = wrapAt(t, room64, width64);
        if (k > 0) {
          cut = k;
          h = pitch + Metrics.ascent(itemPx) + Metrics.descent(itemPx);
        }
      }
    }
    const base = Math.trunc((pitch - Metrics.ascent(rowPx) - Metrics.descent(rowPx)) / PAIR)
      + Metrics.ascent(rowPx);
    const head = cut > 0 ? t.substring(0, cut) : t;
    let restAt = -1;
    if (cut > 0) {
      for (let it = cut; it < t.length; it++) {
        if (t.charAt(it) !== ' ') {
          restAt = it;
          break;
        }
      }
    }
    const second = cut > 0 ? wordOf(restAt >= 0 ? t.substring(restAt) : '', role, s, s.ppu) : null;
    const first = wordOf(head, role, s, s.ppu);
    const step = Metrics.ascent(rowPx) + Metrics.descent(rowPx);
    const x64 = pen64(Tok.edge, s.ppu);
    const wrapWord = parts && i < menu.lead && wrapText.length > 0
      ? wordOf(wrapText, role, s, s.ppu) : null;
    const subWord = parts && i < menu.lead && subText.length > 0
      ? wordOf(subText, Roles.listCount, s, s.ppu) : null;
    const row = new MenuRow(first, second, wrapWord, subWord, value, vx64, clipX, h, base,
      Math.trunc((pitch - Metrics.ascent(valuePx) - Metrics.descent(valuePx)) / PAIR)
      + Metrics.ascent(valuePx),
      rowPx, note, line, [], new Edges(0, 0, clipX, h));
    const glow: HomeGlowText[] = [new HomeGlowText(first, x64, base, rowPx)];
    if (second !== null) {
      glow.push(new HomeGlowText(second, x64, base + step, rowPx));
    }
    glowTexts.set(row, glow);
    rows.push(row);
  }
  return new MenuInk(s.ppu, pitch, edge, title, titleH, Metrics.ascent(titlePx),
    Metrics.descent(titlePx), px(Tok.pivotBaseline, s.ppu), px(Tok.contentTop, s.ppu),
    w - edge, pin, parts, countPx, rows);
}

/**
 * `DrawScope.menu(menu, ink, plan, s, now, accent, accentOff)`: the panel itself,
 * in panel coordinates — the caller has already translated to the rise.
 */
export function drawMenu(canvas: drawing.Canvas, menu: Menu, ink: MenuInk, plan: MenuPlan,
  s: Scale, now: number, accent: number, accentOff: boolean): void {
  const w = s.widthPx;
  const hgt = s.heightPx;
  const brush = new drawing.Brush();
  brush.setAntiAlias(true);
  if (menu.form === MenuForm.Sheet) {
    const y0 = menu.bottomPx - plan.panelH;
    brush.setColor(Ink.ELEVATED);
    brush.setAlpha(255);
    canvas.attachBrush(brush);
    const ground: common2D.Rect = { left: 0, top: y0, right: w, bottom: menu.bottomPx };
    canvas.drawRect(ground);
    canvas.detachBrush();
  }
  if (plan.titleRect !== null) {
    canvas.save();
    const titleClip: common2D.Rect = { left: 0, top: 0, right: ink.titleClip, bottom: hgt };
    canvas.clipRect(titleClip, drawing.ClipOp.INTERSECT, true);
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(Roles.dialogTitle.alpha));
    drawWord(canvas, brush, ink.title, penPx(pen64(Tok.edge, ink.ppu)), plan.titleBase);
    canvas.restore();
  }
  const x = penPx(pen64(Tok.edge, ink.ppu));
  for (let k = 0; k < plan.rows.length; k++) {
    const slot = plan.rows[k];
    const i = slot.i;
    const r = ink.rows[i];
    canvas.save();
    canvas.translate(0, slot.top);
    let a = r.note ? Roles.settingsValue.alpha
      : (r.line ? Tok.type_dialogItem_alphaDim
        : menu.focus.rowAlpha(i, now, Tok.type_dialogItem_alpha, Tok.type_dialogItem_alphaDim));
    const value = r.value;
    if (value !== null) {
      const va = i === menu.edit ? 1.0
        : (r.line ? Tok.settingsValueDim
          : menu.focus.rowAlpha(i, now, Tok.settingsValueFocused, Tok.settingsValueDim));
      brush.setColor(i === menu.edit ? accent : Ink.WHITE);
      brush.setAlpha(alpha255(va));
      drawWord(canvas, brush, value, penPx(r.vx64), r.valueBase);
    }
    const si = i - menu.lead;
    const swatch = si >= 0 && si < menu.swatchColors.length;
    const color = i === menu.mark ? accent : Ink.WHITE;
    if (i === menu.pressed) {
      a = 1.0;
    }
    const clipped = r.line || menu.cellsOn;
    const right = clipped ? r.clipX : w;
    const bottom = clipped ? slot.h : hgt;
    const top = clipped ? 0 : -slot.top;
    if (i === menu.pressed && !swatch && menu.glowing && menu.glow.key !== null
      && (i !== menu.mark || accentOff)) {
      const texts = glowTexts.get(r);
      pressGlow(canvas, menu.glow, texts === undefined ? [] : texts, r.glowClip, ink.ppu,
        menu.glow.level(now));
    }
    if (swatch) {
      const sq = ink.swatch(r);
      brush.setColor(menu.swatchColors[si]);
      brush.setAlpha(255);
      canvas.attachBrush(brush);
      const square: common2D.Rect = { left: sq.x0, top: sq.y0, right: sq.x1, bottom: sq.y1 };
      canvas.drawRect(square);
      canvas.detachBrush();
      if (!menu.readOnly && i === menu.focus.row) {
        const bars = Rows.letterBorder(ink.swatchFrame(r), ink.swatchBorder());
        brush.setColor(Ink.WHITE);
        brush.setAlpha(255);
        canvas.attachBrush(brush);
        for (let b = 0; b < bars.length; b++) {
          const bar = bars[b];
          const box: common2D.Rect = { left: bar.x0, top: bar.y0, right: bar.x1, bottom: bar.y1 };
          canvas.drawRect(box);
        }
        canvas.detachBrush();
      }
    } else {
      canvas.save();
      const rowClip: common2D.Rect = { left: 0, top: top, right: right, bottom: bottom };
      canvas.clipRect(rowClip, drawing.ClipOp.INTERSECT, true);
      brush.setColor(color);
      brush.setAlpha(alpha255(a));
      drawWord(canvas, brush, r.text, x, r.base);
      const second = r.second;
      if (second !== null) {
        drawWord(canvas, brush, second, x,
          r.base + Metrics.ascent(r.textPx) + Metrics.descent(r.textPx));
      }
      canvas.restore();
    }
    if (ink.parts && i < menu.lead) {
      canvas.save();
      const partClip: common2D.Rect = { left: 0, top: top, right: right, bottom: bottom };
      canvas.clipRect(partClip, drawing.ClipOp.INTERSECT, true);
      let next = r.base;
      const wrap = r.wrap;
      if (wrap !== null) {
        next += Metrics.ascent(r.textPx) + Metrics.descent(r.textPx);
        brush.setColor(color);
        brush.setAlpha(alpha255(a));
        drawWord(canvas, brush, wrap, x, next);
      }
      const sub = r.sub;
      if (sub !== null) {
        brush.setColor(Ink.WHITE);
        brush.setAlpha(alpha255(Roles.listCount.alpha));
        drawWord(canvas, brush, sub, x,
          next + Metrics.descent(r.textPx) + Metrics.ascent(ink.countPx));
      }
      canvas.restore();
    }
    canvas.restore();
  }
  const bar = menu.thumbBar(ink, plan, s);
  if (bar !== null) {
    drawThumb(canvas, brush, bar, f(menu.fade.at(now)));
  }
}

/**
 * `DrawScope.menuLayer(menu, ink, plan, o, s, now, accent, accentOff, paint, tick)`.
 *
 * A sheet draws the scrim over the whole surface and then the panel through a
 * fade layer, translated down by the part of its height it has not risen yet. A
 * dialog draws its scrim and scales about `dialogPivot` instead.
 */
export function menuLayer(canvas: drawing.Canvas, menu: Menu, ink: MenuInk, plan: MenuPlan,
  o: Overlay, s: Scale, now: number, accent: number, accentOff: boolean,
  tick: boolean = true): void {
  if (tick) {
    menu.tick(now, ink, plan, s);
  }
  const brush = new drawing.Brush();
  if (o.kind === OverKind.Sheet) {
    const sh = o.sheet(now);
    brush.setColor(Ink.BG);
    brush.setAlpha(alpha255(sh.scrim));
    canvas.attachBrush(brush);
    const all: common2D.Rect = { left: 0, top: 0, right: s.widthPx, bottom: s.heightPx };
    canvas.drawRect(all);
    canvas.detachBrush();
    layered(canvas, sh.alpha, (): void => {
      canvas.save();
      canvas.translate(0, Math.round(sh.dy * plan.panelH));
      drawMenu(canvas, menu, ink, plan, s, now, accent, accentOff);
      canvas.restore();
    });
    return;
  }
  const md = o.dialog(now);
  brush.setColor(Ink.BG);
  brush.setAlpha(alpha255(md.scrim));
  canvas.attachBrush(brush);
  const whole: common2D.Rect = { left: 0, top: 0, right: s.widthPx, bottom: s.heightPx };
  canvas.drawRect(whole);
  canvas.detachBrush();
  const pivot = dialogPivot(s.widthPx, s.heightPx);
  zoomed(canvas, md.scale, pivot[0], pivot[1], (): void => {
    layered(canvas, md.alpha, (): void => {
      drawMenu(canvas, menu, ink, plan, s, now, accent, accentOff);
    });
  });
}
