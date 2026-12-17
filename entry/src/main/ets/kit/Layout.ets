// Ported 1:1 from kit/kit/.../kit/Layout.kt (GPL-3.0-or-later).
//
// Row geometry. Everything here answers one question: given the row pitch the
// design system chose, where do the title baseline, the secondary baseline and
// the text's left edge land? `Rows` builds on this to place rings, art slots and
// letter tiles; the list screens call `Layout.row` directly.
//
// Fidelity notes.
//   * The original declares `Edges` in this file; the port already has it in
//     Edges.ets, so this file imports rather than redeclares. Nothing else
//     changed about it.
//   * `Modifier.pxSize` / `Modifier.pxAt` / `edges(...)` are Compose layout
//     plumbing; HarmonyOS measures its own components, so they are not ported.
//   * `pen64(u, ppu) = Math.round(u * ppu * 64)` and `pen64(px) = round(px * 64)`
//     are two overloads in Kotlin; the port names them `pen64` and `pen64Px`.
//   * `Math.round` on a Float in Kotlin is floor(x + 0.5); Kotlin's
//     `Math.round(Float)` returns Int with the same rule, and JS `Math.round`
//     agrees, so the rounding matches without extra work.
//   * `penFloor` / `penCeil` use floorDiv, which differs from truncation for
//     negative values — `penCeil` is written as `-floorDiv(-x)` to keep that.
//   * `Layout.visibleRows` returns a Float; it is a division, not a rounding.

import { Edges } from './Edges';
import { Metrics, px, rolePx, textPx } from './Fonts';
import type { Scale } from './Fonts';
import { Role, Roles } from './Fonts';
import { Tok } from '../gen/Tok';
// `Layout.row` needs `Rows.pitch` and `Rows.appTile`, and `Rows` needs
// `Layout.row` — the two files are mutually recursive in the original too. The
// cycle is safe because both sides only touch each other inside methods.
import { Rows } from './Rows';

/** `PEN`: pen units per pixel, the sub-pixel grid text is laid out on. */
const PEN = 64;
/** `INDENT_DIGITS`: how many digit widths the song indent absorbs. */
const INDENT_DIGITS = 4;
const HALF = 2;

/** `fr`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function fr(v: number): number {
  return Math.fround(v);
}

/** `pen64(u, ppu)`: a design unit as pen units. */
export function pen64(u: number, ppu: number): number {
  return Math.round(u * ppu * PEN);
}

/** `pen64(px)`: an already-pixel value as pen units. */
export function pen64Px(px: number): number {
  return Math.round(px * PEN);
}

/** `penPx(x64)`: pen units back to pixels, as a Float. */
export function penPx(x64: number): number {
  return x64 / PEN;
}

/** `penFloor(x64)`. */
export function penFloor(x64: number): number {
  return Math.floor(x64 / PEN);
}

/** `penCeil(x64)`: `-floorDiv(-x64, PEN)`, which differs from truncation below zero. */
export function penCeil(x64: number): number {
  return -Math.floor(-x64 / PEN);
}

/** `RowLines`: the four numbers every row painter needs. */
export class RowLines {
  readonly pitch: number;
  readonly title: number;
  readonly sub: number;
  readonly titleX64: number;

  constructor(pitch: number, title: number, sub: number, titleX64: number) {
    this.pitch = pitch;
    this.title = title;
    this.sub = sub;
    this.titleX64 = titleX64;
  }

  /** `titleX`: the pen position rounded down to a whole pixel. */
  get titleX(): number {
    return penFloor(this.titleX64);
  }
}

/** `Layout`: the page and row geometry helpers. */
export class Layout {
  private constructor() {}

  /** `clipTop(s)`: `page_pivotBaseline + page_listClipDrop`, both Floats. */
  static clipTop(s: Scale): number {
    return fr(fr(s.board.page_pivotBaseline) + fr(s.board.page_listClipDrop));
  }

  /** `above(s)`: how much content sits above the clip line. */
  static above(s: Scale): number {
    return Math.max(0, px(s.board.page_contentTop, s.ppu) - px(Layout.clipTop(s), s.ppu));
  }

  /** `npArt(s)`: the now-playing art rectangle. */
  static npArt(s: Scale): Edges {
    return new Edges(px(Tok.npArtX, s.ppu), px(s.board.npArtTop, s.ppu),
      px(Tok.npArtX + s.board.npArt, s.ppu), px(s.board.npArtTop + s.board.npArt, s.ppu));
  }

  /** `npRingCy(s)`. */
  static npRingCy(s: Scale): number {
    return s.navOn ? s.board.npRingNavY : s.board.npRingY;
  }

  /** `npRingCx(i)`: the three ring centres across the now-playing footer. */
  static npRingCx(i: number): number {
    if (i === 0) {
      return Tok.npRingCx0;
    }
    if (i === 1) {
      return Tok.npRingCx1;
    }
    return Tok.npRingCx2;
  }

  /** `npTitleBaseline(s)`. */
  static npTitleBaseline(s: Scale): number {
    return s.board.npTitleY;
  }

  /** `contentTop(s)`. */
  static contentTop(s: Scale): number {
    return s.board.page_contentTop;
  }

  /** `visibleRows(s)`: how many whole rows fit, as a Float. */
  static visibleRows(s: Scale): number {
    return fr(fr(fr(s.stdContentBottom) - fr(s.board.page_contentTop)) / fr(Tok.rowHeight));
  }

  /** `homeFirstBaseline()`. */
  static homeFirstBaseline(): number {
    return Tok.homeFirstBaseline;
  }

  /**
   * `numberColumn64(s, digits, digit64)`: the width reserved for a track number.
   *
   * The indent grows with the digit count but never shrinks below the song
   * indent; `INDENT_DIGITS` digit widths are absorbed by the indent itself.
   */
  static numberColumn64(s: Scale, digits: number, digit64: number): number {
    const indent = pen64(Tok.songIndent, s.ppu);
    return Math.max(indent, digits * digit64 + indent - INDENT_DIGITS * digit64);
  }

  /** `collectionBase(s, top)`: the title baseline of a collection tile. */
  static collectionBase(s: Scale, top: number): number {
    const cap = Math.round(Tok.capHeight * rolePx(Roles.listCollection, s));
    return top + Math.floor((px(Tok.rowPlayRing, s.ppu) + cap + 1) / HALF);
  }

  /** `thumbsTop(s, top)`. */
  static thumbsTop(s: Scale, top: number): number {
    return Layout.collectionBase(s, top) + px(Tok.rowThumbDrop, s.ppu);
  }

  /** `thumbsX(s, collection)`: the left edge of the thumbnail strip. */
  static thumbsX(s: Scale, collection: boolean): number {
    const x64 = collection
      ? pen64(Tok.rowCollectionTextX, s.ppu)
      : pen64(Tok.hubEdge + Tok.songIndent, s.ppu);
    return Math.floor((x64 + pen64(Tok.rowThumbIndent, s.ppu) + PEN / HALF) / PEN);
  }

  /**
   * `row(s, top, collection, bold, countLine, twoLine, ring, number64, appTile, song)`.
   *
   * Six different vertical arrangements, chosen by what the row is: an app tile
   * puts the title on the tile's cap line, a collection row centres it under the
   * play ring, a song row lifts it above the sub-line, a two-line row hangs it
   * from the top inset, and a plain row centres it in the pitch.
   */
  static row(s: Scale, top: number, collection: boolean, bold: boolean, countLine: boolean,
    twoLine: boolean, ring: boolean, number64: number = 0, appTile: boolean = false,
    song: boolean = false): RowLines {
    const pitch = Rows.pitch(s, collection, song);
    const inset = px(Tok.rowTextInset, s.ppu);
    let primaryRole: Role;
    if (collection) {
      primaryRole = Roles.listCollection;
    } else if (song) {
      primaryRole = Roles.listSong;
    } else if (bold) {
      primaryRole = Roles.listPlaylist;
    } else {
      primaryRole = Roles.listPrimary;
    }
    const primary = rolePx(primaryRole, s);
    let secondaryRole: Role;
    if (collection) {
      secondaryRole = Roles.listCollectionCount;
    } else if (song) {
      secondaryRole = Roles.listSongSub;
    } else if (countLine || bold) {
      secondaryRole = Roles.listCount;
    } else {
      secondaryRole = Roles.listSecondary;
    }
    const secondary = rolePx(secondaryRole, s);
    const cap = Math.round(Tok.capHeight * primary);
    const tile = appTile ? Rows.appTile(s, top, collection) : null;

    let title = 0;
    if (tile !== null) {
      title = Rows.capBaseline(tile, cap);
    } else if (collection) {
      title = top + Math.floor((px(Tok.rowPlayRing, s.ppu) + cap + 1) / HALF);
    } else if (song) {
      title = top + Math.floor((px(Tok.dividerTileCollection, s.ppu) - cap - px(Tok.songSubDrop, s.ppu)) / HALF) + cap;
    } else if (twoLine) {
      title = top + inset + Metrics.ascent(primary);
    } else {
      title = Metrics.centered(top, pitch, primary);
    }

    let sub = 0;
    if (song) {
      sub = title + px(Tok.songSubDrop, s.ppu);
    } else if (collection && tile === null) {
      sub = title + px(Tok.rowCountDrop, s.ppu) + Math.round(Tok.capHeight * secondary);
    } else {
      sub = top + pitch - inset - Metrics.descent(secondary);
    }

    let x64 = 0;
    if (tile !== null) {
      x64 = pen64Px(Rows.appTextX(tile, s));
    } else if (collection && ring) {
      x64 = pen64(Tok.rowCollectionTextX, s.ppu);
    } else if (ring) {
      x64 = pen64(Tok.hubEdge + Tok.songIndent, s.ppu);
    } else if (number64 > 0 && !song) {
      x64 = pen64(Tok.hubEdge, s.ppu) + number64;
    } else {
      x64 = pen64(Tok.hubEdge, s.ppu);
    }
    return new RowLines(pitch, title, sub, x64);
  }
}

/** `StatusBox`: where the status line sits, in design units. */
export class StatusBox {
  readonly top: number;
  readonly height: number;
  readonly right: number;
  readonly gap: number;
  readonly left: number;
  readonly batteryW: number;
  readonly batteryH: number;
  readonly text: number;
  readonly batteryNub: number;
  readonly batteryNubH: number;

  constructor(top: number, height: number, right: number, gap: number, left: number,
    batteryW: number, batteryH: number, text: number, batteryNub: number = 0,
    batteryNubH: number = 0) {
    this.top = top;
    this.height = height;
    this.right = right;
    this.gap = gap;
    this.left = left;
    this.batteryW = batteryW;
    this.batteryH = batteryH;
    this.text = text;
    this.batteryNub = batteryNub;
    this.batteryNubH = batteryNubH;
  }
}

/** `pageStatus()`. */
export function pageStatus(): StatusBox {
  return new StatusBox(Tok.statusTop, Tok.statusHeight, Tok.edge, Tok.statusGap,
    fr(fr(Tok.backRingX) + fr(Tok.backRing)), 0.0, 0.0, Tok.type_time_size);
}

/** `npStatus(s)`. */
export function npStatus(s: Scale): StatusBox {
  return new StatusBox(Tok.npStatusTop, Tok.npStatusHeight, Tok.npStatusRight,
    s.board.npStatusGap, fr(fr(Tok.npBackRingX) + fr(Tok.npBackRing)), Tok.npStatusBatteryW,
    Tok.npStatusBatteryH, Tok.npStatusText, Tok.npStatusBatteryNub,
    s.board.npStatusBatteryNubH);
}

/** `StatusLine`: the status line resolved to pixels. */
export class StatusLine {
  readonly top: number;
  readonly size: number;
  readonly gap: number;
  readonly right: number;
  readonly baseline: number;
  readonly textPx: number;

  constructor(top: number, size: number, gap: number, right: number, baseline: number,
    textPx: number) {
    this.top = top;
    this.size = size;
    this.gap = gap;
    this.right = right;
    this.baseline = baseline;
    this.textPx = textPx;
  }
}

/** `statusLine(s, box)`. */
export function statusLine(s: Scale, box: StatusBox = pageStatus()): StatusLine {
  const top = px(box.top, s.ppu);
  const size = px(box.height, s.ppu);
  const text = textPx(box.text, s.ppu, s.board.minTextPx);
  return new StatusLine(top, size, px(box.gap, s.ppu), px(s.w - box.right, s.ppu),
    Metrics.centered(top, size, text), text);
}
