// Ported 1:1 from kit/kit/.../kit/Rows.kt (GPL-3.0-or-later).
//
// One row of any list: an album, an artist, a track, a divider letter. This file
// holds the model and the geometry — where the ring sits, where the art slot
// sits, where the title baseline is, how wide the trailing text is. The painters
// (which need text measurement and a canvas) live in RowsPaint.ets.
//
// Fidelity notes.
//   * `RowKind` is a Kotlin enum with no payload; the port uses a class with
//     static instances, the same shape the other enums in the port use.
//   * `RowModel` is a data class with 22 defaulted fields. ArkTS forbids
//     untyped object literals, so the port gives it a constructor with every
//     field defaulted and callers pass named arguments via a builder-free
//     constructor call. `copy` is not ported: nothing in the port mutates a
//     row model in place, and ArkTS has no data-class copy.
//   * `RowModel.glyph` defaults to `Glyphs.play`; the port stores the same
//     `Glyph` instance, since `Glyph` is a value object in both.
//   * `divider` calls `penCeil(pen64(label))` where `label` is the measured
//     width of the divider's letter in pixels-as-Float. That is exact.
//   * `Rows.ringRects` returns four Edges; the order matters because callers
//     fill them in order (top, bottom, left, right).

import { Edges } from './Edges';
import { Role, Roles } from './Fonts';
import type { Scale } from './Fonts';
import { px } from './Fonts';
import { Glyph, Glyphs } from '../gen/Glyphs';
import { pen64, pen64Px, penCeil, penFloor } from './Layout';
import { Tok } from '../gen/Tok';

const HALF = 2;

/** `RowKind`: a normal row, or a divider letter. */
export class RowKind {
  static readonly Item: number = 0;
  static readonly Divider: number = 1;
}

/**
 * `RowModel`: everything a row knows about itself.
 *
 * The fields fall into four groups: what it says (`primary`, `secondary`,
 * `album`, `number`, `trailing`), how it says it (`countLine`, `accent`, `bold`,
 * `collection`, `song`, `libSub`), what it draws besides text (`ring`,
 * `ringToggle`, `ringOn`, `ringBare`, `glyph`, `wifi`, `arc`, `level`,
 * `ringScale`, `art`, `appTile`), and whether it is hidden at all (`hide`).
 */
export class RowModel {
  readonly kind: number;
  readonly primary: string;
  readonly secondary: string;
  readonly album: string;
  readonly number: string;
  readonly trailing: string;
  readonly countLine: boolean;
  readonly accent: boolean;
  readonly bold: boolean;
  readonly ring: boolean;
  readonly ringToggle: boolean;
  readonly ringOn: boolean;
  readonly ringBare: boolean;
  readonly hide: boolean;
  readonly collection: boolean;
  readonly song: boolean;
  readonly libSub: boolean;
  readonly glyph: Glyph;
  readonly wifi: boolean;
  readonly arc: number;
  readonly level: number;
  readonly ringScale: number;
  readonly art: boolean;
  readonly appTile: boolean;

  constructor(kind: number = RowKind.Item, primary: string = '', secondary: string = '',
    album: string = '', number: string = '', trailing: string = '',
    countLine: boolean = false, accent: boolean = false, bold: boolean = false,
    ring: boolean = false, ringToggle: boolean = false, ringOn: boolean = false,
    ringBare: boolean = false, hide: boolean = false, collection: boolean = false,
    song: boolean = false, libSub: boolean = false, glyph: Glyph = Glyphs.play,
    wifi: boolean = false, arc: number = 0, level: number = -1,
    ringScale: number = 1.0, art: boolean = false, appTile: boolean = false) {
    this.kind = kind;
    this.primary = primary;
    this.secondary = secondary;
    this.album = album;
    this.number = number;
    this.trailing = trailing;
    this.countLine = countLine;
    this.accent = accent;
    this.bold = bold;
    this.ring = ring;
    this.ringToggle = ringToggle;
    this.ringOn = ringOn;
    this.ringBare = ringBare;
    this.hide = hide;
    this.collection = collection;
    this.song = song;
    this.libSub = libSub;
    this.glyph = glyph;
    this.wifi = wifi;
    this.arc = arc;
    this.level = level;
    this.ringScale = ringScale;
    this.art = art;
    this.appTile = appTile;
  }
}

/** `RingSpot`: the circle a row draws its play/state glyph in. */
export class RingSpot {
  readonly cx: number;
  readonly cy: number;
  readonly d: number;
  readonly stroke: number;
  readonly alpha: number;

  constructor(cx: number, cy: number, d: number, stroke: number, alpha: number) {
    this.cx = cx;
    this.cy = cy;
    this.d = d;
    this.stroke = stroke;
    this.alpha = alpha;
  }
}

/** `Rows`: the geometry shared by every list row. */
export class Rows {
  private constructor() {}

  /** `primaryRole(r)`: which font the title uses. */
  static primaryRole(r: RowModel): Role {
    if (r.collection) {
      return Roles.listCollection;
    }
    if (r.song) {
      return Roles.listSong;
    }
    if (r.bold) {
      return Roles.listPlaylist;
    }
    return Roles.listPrimary;
  }

  /** `secondaryRole(r)`: which font the sub-line uses. */
  static secondaryRole(r: RowModel): Role {
    if (r.collection) {
      return Roles.listCollectionCount;
    }
    if (r.song) {
      return Roles.listSongSub;
    }
    if (r.countLine || r.bold) {
      return Roles.listCount;
    }
    return Roles.listSecondary;
  }

  /** `pitch(s, collection, song)`: the row height in pixels. */
  static pitch(s: Scale, collection: boolean, song: boolean = false): number {
    let u = Tok.rowHeight;
    if (collection) {
      u = Tok.rowCollection;
    } else if (song) {
      u = Tok.rowSong;
    }
    return px(u, s.ppu);
  }

  /** `pitch(s, r)`. */
  static pitchOf(s: Scale, r: RowModel): number {
    return Rows.pitch(s, r.collection, r.song);
  }

  /** `right(s)`: the right edge rows may draw to. */
  static right(s: Scale): number {
    return px(s.w - Tok.hubEdge, s.ppu);
  }

  /** `ringSide(s, collection)`: the ring's diameter. */
  private static ringSide(s: Scale, collection: boolean): number {
    return px(collection ? Tok.rowPlayRing : Tok.rowRing, s.ppu);
  }

  /** `ringCx(s, d)`. */
  private static ringCx(s: Scale, d: number): number {
    return px(Tok.hubEdge, s.ppu) + Math.floor(d / HALF);
  }

  /**
   * `ringCy(s, top, collection, appTile, d)`.
   *
   * A collection row without an app tile centres the ring on the top edge, so
   * the ring hangs half above the row; everything else centres it in the pitch.
   */
  private static ringCy(s: Scale, top: number, collection: boolean, appTile: boolean,
    d: number): number {
    if (collection && !appTile) {
      return top + Math.floor(d / HALF);
    }
    return top + Math.floor(Rows.pitch(s, collection) / HALF);
  }

  /** `square(cx, cy, d)`. */
  private static square(cx: number, cy: number, d: number): Edges {
    const x0 = cx - Math.floor(d / HALF);
    const y0 = cy - Math.floor(d / HALF);
    return new Edges(x0, y0, x0 + d, y0 + d);
  }

  /** `ring(s, top, r, focused)`: the ring, lit or not. */
  static ring(s: Scale, top: number, r: RowModel, focused: boolean): RingSpot {
    const d = Rows.ringSide(s, r.collection);
    const lit = r.ringToggle ? r.ringOn : focused;
    const stroke = px(focused ? Tok.ringStrokeFocused : Tok.ringStrokeIdle, s.ppu);
    return new RingSpot(Rows.ringCx(s, d),
      Rows.ringCy(s, top, r.collection, r.appTile, d), d, stroke,
      lit ? Tok.alpha_full : Tok.alpha_mid);
  }

  /** `artSlot(spot)`: the square an album cover fills. */
  static artSlot(spot: RingSpot): Edges {
    return Rows.square(spot.cx, spot.cy, spot.d);
  }

  /** `appTile(s, top, collection)`: the square an app icon fills. */
  static appTile(s: Scale, top: number, collection: boolean): Edges {
    const d = Rows.ringSide(s, collection);
    return Rows.square(Rows.ringCx(s, d),
      Rows.ringCy(s, top, collection, true, d), d);
  }

  /** `capBaseline(tile, cap)`: the baseline of text centred on a tile. */
  static capBaseline(tile: Edges, cap: number): number {
    return tile.y0 + Math.floor((tile.h + cap) / HALF);
  }

  /** `appTextX(tile, s)`: where the app name starts. */
  static appTextX(tile: Edges, s: Scale): number {
    return tile.x1 + px(Tok.tileLGutter, s.ppu);
  }

  /**
   * `divider(s, top, collection, label, appTile, song)`.
   *
   * A divider letter tile is as wide as the letter plus its inset on both
   * sides, but never narrower than the tile's own minimum.
   */
  static divider(s: Scale, top: number, collection: boolean, label: number,
    appTile: boolean = false, song: boolean = false): Edges {
    if (appTile) {
      return Rows.appTile(s, top, collection);
    }
    const h = Rows.pitch(s, collection, song);
    const d = px((collection || song) ? Tok.dividerTileCollection : Tok.dividerTile, s.ppu);
    const inset = px(Tok.letterInsetX, s.ppu);
    const x = px(Tok.hubEdge, s.ppu);
    const y = (collection || song) ? top : top + Math.floor((h - d) / HALF);
    return new Edges(x, y, x + Math.max(d, penCeil(pen64Px(label)) + inset + inset), y + d);
  }

  /** `dividerBorder(s, focused)`. */
  static dividerBorder(s: Scale, focused: boolean): number {
    return px(focused ? Tok.letterTileBorderFocused : Tok.letterTileBorder, s.ppu);
  }

  /** `dividerAlpha(focused)`. */
  static dividerAlpha(focused: boolean): number {
    return focused ? Tok.alpha_full : Tok.letterTileBorderAlpha;
  }

  /** `letterRight(t, s)`: the letter's right edge inside its tile. */
  static letterRight(t: Edges, s: Scale): number {
    return t.x1 - px(Tok.letterInsetX, s.ppu);
  }

  /** `letterBaseline(t, s)`. */
  static letterBaseline(t: Edges, s: Scale): number {
    return t.y1 - px(Tok.letterInsetBaseline, s.ppu);
  }

  /** `trailingX64(s, trailing64)`: the pen position of right-aligned text. */
  static trailingX64(s: Scale, trailing64: number): number {
    return pen64Px(Rows.right(s)) - trailing64;
  }

  /** `ringRects(r, w)`: the four bars that make a ring out of rectangles. */
  static ringRects(r: Edges, w: number): Edges[] {
    return [
      new Edges(r.x0 - w, r.y0 - w, r.x1 + w, r.y0),
      new Edges(r.x0 - w, r.y1, r.x1 + w, r.y1 + w),
      new Edges(r.x0 - w, r.y0, r.x0, r.y1),
      new Edges(r.x1, r.y0, r.x1 + w, r.y1),
    ];
  }

  /** `insetRing(t, center, width, ppu)`: a ring drawn inside a tile. */
  static insetRing(t: Edges, center: number, width: number, ppu: number): Edges[] {
    const inset = px(center + width / HALF, ppu);
    const w = Math.max(1, inset - px(center - width / HALF, ppu));
    return Rows.ringRects(new Edges(t.x0 + inset, t.y0 + inset, t.x1 - inset,
      t.y1 - inset), w);
  }

  /** `letterBorder(t, bw)`: the four bars of a letter tile's outline. */
  static letterBorder(t: Edges, bw: number): Edges[] {
    return [
      new Edges(t.x0, t.y0, t.x1, t.y0 + bw),
      new Edges(t.x0, t.y1 - bw, t.x1, t.y1),
      new Edges(t.x0, t.y0 + bw, t.x0 + bw, t.y1 - bw),
      new Edges(t.x1 - bw, t.y0 + bw, t.x1, t.y1 - bw),
    ];
  }
}
