// Ported 1:1 from kit/kit/.../kit/Menu.kt (`MenuRow` … `MenuPlan`, lines
// 380-444) (GPL-3.0-or-later).
//
// The menu's ink: one `MenuRow` per line of the panel and one `MenuInk` per
// menu. These are the value types the drawing half fills in; the arithmetic
// that reads them (`Menu.plan`, `Menu.thumbBar`) lives in `Menu.ets`.
//
// The port keeps the exact field order and names, because `Menu.plan` reads
// `rows[i].h` and `title.width`/`titleClip` and the swatch helpers read
// `textPx`/`pitch`/`edge`.
//
// Not ported here: `menuInk` (Menu.kt line 446), which shapes every label
// through a `TextMeasurer` and therefore belongs to the drawing layer. This file
// is what that function will produce.

import { Edges } from './Edges';
import { Word } from './text/Words';
import { Tok } from '../gen/Tok';
import { px } from './Fonts';

/** `PAIR`: the divisor for centring a line in its pitch. */
const PAIR = 2;
/** `GROW`: how many borders a swatch frame grows by. */
const GROW = 2;

/** `MenuRow`: one line of a menu panel, already shaped. */
export class MenuRow {
  readonly text: Word;
  readonly second: Word | null;
  readonly wrap: Word | null;
  readonly sub: Word | null;
  readonly value: Word | null;
  readonly vx64: number;
  readonly clipX: number;
  readonly h: number;
  readonly base: number;
  readonly valueBase: number;
  readonly textPx: number;
  readonly note: boolean;
  readonly line: boolean;
  readonly glow: object[];
  readonly glowClip: Edges;

  constructor(text: Word, second: Word | null, wrap: Word | null, sub: Word | null,
    value: Word | null, vx64: number, clipX: number, h: number, base: number,
    valueBase: number, textPx: number, note: boolean, line: boolean,
    glow: object[], glowClip: Edges) {
    this.text = text;
    this.second = second;
    this.wrap = wrap;
    this.sub = sub;
    this.value = value;
    this.vx64 = vx64;
    this.clipX = clipX;
    this.h = h;
    this.base = base;
    this.valueBase = valueBase;
    this.textPx = textPx;
    this.note = note;
    this.line = line;
    this.glow = glow;
    this.glowClip = glowClip;
  }
}

/** `MenuInk`: everything the panel needs to lay itself out, already measured. */
export class MenuInk {
  readonly ppu: number;
  readonly pitch: number;
  readonly edge: number;
  readonly title: Word;
  readonly titleH: number;
  readonly titleAscent: number;
  readonly titleDescent: number;
  readonly dialogTitleBase: number;
  readonly dialogTop: number;
  readonly titleClip: number;
  readonly pin: number;
  readonly parts: boolean;
  readonly countPx: number;
  readonly rows: MenuRow[];

  constructor(ppu: number, pitch: number, edge: number, title: Word, titleH: number,
    titleAscent: number, titleDescent: number, dialogTitleBase: number, dialogTop: number,
    titleClip: number, pin: number, parts: boolean, countPx: number, rows: MenuRow[]) {
    this.ppu = ppu;
    this.pitch = pitch;
    this.edge = edge;
    this.title = title;
    this.titleH = titleH;
    this.titleAscent = titleAscent;
    this.titleDescent = titleDescent;
    this.dialogTitleBase = dialogTitleBase;
    this.dialogTop = dialogTop;
    this.titleClip = titleClip;
    this.pin = pin;
    this.parts = parts;
    this.countPx = countPx;
    this.rows = rows;
  }

  /**
   * `MenuInk.swatch(r)`: the colour square of a swatch row, in panel-local
   * coordinates.
   *
   * The square is `textPx` wide and is centred in the row's pitch; its left edge
   * is the panel edge, which is why `edge` doubles as the swatch column.
   */
  swatch(r: MenuRow): Edges {
    const sy = Math.trunc((this.pitch - r.textPx) / PAIR);
    return new Edges(this.edge, sy, this.edge + r.textPx, sy + r.textPx);
  }

  /** `MenuInk.swatchBorder()`: the focus border width at this scale. */
  swatchBorder(): number {
    return px(Tok.focus_border, this.ppu);
  }

  /** `MenuInk.swatchFrame(r)`: the square grown by `GROW` borders on each side. */
  swatchFrame(r: MenuRow): Edges {
    const sq = this.swatch(r);
    const g = GROW * this.swatchBorder();
    return new Edges(sq.x0 - g, sq.y0 - g, sq.x1 + g, sq.y1 + g);
  }
}

/** `MenuSlot`: one laid-out row — which item, and where. */
export class MenuSlot {
  readonly i: number;
  readonly top: number;
  readonly h: number;

  constructor(i: number, top: number, h: number) {
    this.i = i;
    this.top = top;
    this.h = h;
  }
}

/** `MenuPlan`: the result of laying a menu out. */
export class MenuPlan {
  readonly pitch: number;
  readonly top: number;
  readonly pinH: number;
  readonly rowsH: number;
  readonly panelH: number;
  readonly titleBase: number;
  readonly titleRect: Edges | null;
  readonly rows: MenuSlot[];
  readonly first: number;
  readonly pin: number;
  readonly shown: number;
  readonly maxFirst: number;
  readonly flow: boolean;

  constructor(pitch: number, top: number, pinH: number, rowsH: number, panelH: number,
    titleBase: number, titleRect: Edges | null, rows: MenuSlot[], first: number, pin: number,
    shown: number, maxFirst: number, flow: boolean = false) {
    this.pitch = pitch;
    this.top = top;
    this.pinH = pinH;
    this.rowsH = rowsH;
    this.panelH = panelH;
    this.titleBase = titleBase;
    this.titleRect = titleRect;
    this.rows = rows;
    this.first = first;
    this.pin = pin;
    this.shown = shown;
    this.maxFirst = maxFirst;
    this.flow = flow;
  }
}
