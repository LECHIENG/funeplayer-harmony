// Ported 1:1 from kit/kit/.../kit/Toast.kt (`DrawScope.toast`, lines 283-306, and
// the ink `ToastStrip` measures, lines 325-329) (GPL-3.0-or-later).
//
// This is the drawing half `Toast.ets` left out: the band, its scrim, and the one
// or two words inside it.
//
// Fidelity notes.
//   * `roleStyle(r, s, density, Ink.white)` becomes `faceOf`: the role's font file
//     at its `rolePx`, with the role's tracking scaled by `ppu` and handed over as
//     em, exactly as `MenuDraw.faceOf` does.
//   * `TextMeasurer.word` is `Words.word`; the styled and regular faces are the
//     same file, and the cover is still passed so a role that diverges keeps its
//     fallback.
//   * `drawRect(Ink.black, Offset(0, y), Size(width, stripBottom - y), scrim)` is a
//     whole-pixel rect in the surface's own coordinates, painted with `Ink.BLACK`
//     at `alpha255(scrim)` — the drawing canvas takes 0-255.
//   * `clipRect(c.x0, c.y0, c.x1, c.y1)` is the look's own clip, and the typed
//     branch leaves it exactly as the original's `return@clipRect` does.
//   * `GlowText` is `HomeGlowText`: the toast's glow texts are built here, the way
//     `MenuDraw` builds a row's.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../gen/Tok';
import { Role, Roles, Scale, px, roleFont, rolePx } from './Fonts';
import { pen64, penPx } from './Layout';
import { alpha255 } from './Alpha';
import { drawWord } from './text/Draw';
import { Cover, TextFace, Word, word } from './text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from './text/Bidi';
import { Toast, ToastInk } from './Toast';
import { HomeGlowText } from './home/Home';
import { pressGlow } from './RowsPaint';
import { Ink } from './np/NpDraw';

/** `f`: round to float32, so tracking math matches the kit's Float口径. */
function f(v: number): number {
  return Math.fround(v);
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

/**
 * `ToastStrip`'s `remember(t.artist, t.title, t.typed, …)` (Toast.kt:325-329):
 * the measured words.
 *
 * A typed toast carries its line in `artist` and shows one line; a track toast
 * shows the artist over the title.
 */
export function toastInk(t: Toast, s: Scale): ToastInk {
  if (t.typed) {
    return new ToastInk(Word.none, Word.none, wordOf(t.artist, Roles.toastLine, s, s.ppu));
  }
  return new ToastInk(wordOf(t.artist, Roles.toastArtist, s, s.ppu),
    wordOf(t.title, Roles.toastTitle, s, s.ppu));
}

/**
 * `DrawScope.toast(t, ink, s, now)` — the band, in the surface's own coordinates.
 *
 * Nothing is drawn when the toast has no look yet: `look` answers null while the
 * position or the fade is non-positive, which is also what keeps a faded-out
 * toast from painting while it is still sliding away.
 */
export function drawToast(canvas: drawing.Canvas, t: Toast, ink: ToastInk, s: Scale,
  now: number): void {
  const l = t.look(s, now);
  if (l === null) {
    return;
  }
  const brush = new drawing.Brush();
  brush.setAntiAlias(true);
  brush.setColor(Ink.BLACK);
  brush.setAlpha(alpha255(l.scrim));
  canvas.attachBrush(brush);
  const band: common2D.Rect = { left: 0, top: l.y, right: s.widthPx, bottom: l.stripBottom };
  canvas.drawRect(band);
  canvas.detachBrush();
  const c = l.clip;
  canvas.save();
  const box: common2D.Rect = { left: c.x0, top: c.y0, right: c.x1, bottom: c.y1 };
  canvas.clipRect(box, drawing.ClipOp.INTERSECT, true);
  if (t.typed) {
    const lx64 = pen64(s.board.toastLineX, s.ppu);
    const lb = l.y + px(Tok.toastLineBaseline, s.ppu);
    const g = t.glow.follow(0, l.lit * l.alpha, l.lit > 0);
    if (g !== null) {
      pressGlow(canvas, g, [new HomeGlowText(ink.line, lx64, lb, rolePx(Roles.toastLine, s))],
        c, s.ppu, g.level(now));
    }
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(l.alpha * Roles.toastLine.alpha));
    drawWord(canvas, brush, ink.line, penPx(lx64), lb);
    canvas.restore();
    return;
  }
  const x64 = pen64(Tok.edge, s.ppu);
  const ab = l.y + px(Tok.toastArtistBaseline, s.ppu);
  const tb = l.y + px(Tok.toastTitleBaseline, s.ppu);
  const g = t.glow.follow(0, l.lit * l.alpha, l.lit > 0);
  if (g !== null) {
    pressGlow(canvas, g, [
      new HomeGlowText(ink.artist, x64, ab, rolePx(Roles.toastArtist, s)),
      new HomeGlowText(ink.title, x64, tb, rolePx(Roles.toastTitle, s)),
    ], c, s.ppu, g.level(now));
  }
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(l.alpha * Roles.toastArtist.alpha));
  drawWord(canvas, brush, ink.artist, penPx(x64), ab);
  brush.setAlpha(alpha255(l.alpha * Roles.toastTitle.alpha));
  drawWord(canvas, brush, ink.title, penPx(x64), tb);
  canvas.restore();
}
