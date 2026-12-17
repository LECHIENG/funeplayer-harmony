// Ported from kit/screens/.../saver/SaverScreen.kt + kit/saver/SaverScenes.kt
// (GPL-3.0-or-later): the idle screensaver's lane engine.
//
// `place()` below is a line-by-line port of SaverScenes.kt:731-809. The screen
// rectangle is projected into the lane's own (u along, v across) axes, clipped
// in v to the text's own vertical ink extent, and the smallest/largest u left
// become `umin`/`umax`. The starting u is then chosen by the same four-case
// rule (roll, tail, s>0, s<0), the text is snapped to the nearest integer
// corner of that point, and `u0` is re-derived from the snapped point — which is
// why the original's glyphs sit on whole pixels and why two lanes with close
// `across` values never overlap.
//
// Still not here, in dependency order: the glyph-level arrangement of
// `SaverArrange.kt` (per-glyph phases, pieces, half copies), `SaverLane.kt`'s
// exact copy pitch, the cover-tile slot pipeline, the now-playing interlude
// between scenes, and the MV visualiser.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Board } from '../../gen/TokBoard';
import { Tok } from '../../gen/Tok';
import { Case, Fonts, Scale, Weight, px, textPx } from '../Fonts';
import { Cover, TextFace, Word, word, wordGlyphBoxes } from '../text/Words';
import { charCount } from '../text/GlyphRun';
import { GlyphFaces, drawWord } from '../text/Draw';
import { SaverScene, Src, Spec, lengthOf, specsOf } from './SaverSpecs';
import { SaverGround } from './SaverGround';
import { SaverLay, SaverSlot, SaverTile } from './SaverLay';
import { SaverMv } from './mv/SaverMv';
import { MV_STAGE } from './mv/MvStage';
import { SaverWords, WORD_SLACK_MS, SW_TRIES, SW_OPENER_MIN, startLine, saverStripped, saverPlain, saverRtl, saverBounded, saverClusters, saverInitial } from './SaverWords';

/** SaverLane.Verse: an assigned lyric line (or the First echo) for a lane part. */
class Verse {
  line: number = -1;
  s: string = '';
  shaped: boolean = false;
}

/** SaverWords.assign's slot: which lane and which of its two parts. */
class WordSlot {
  lane: number;
  part: number;

  constructor(lane: number, part: number) {
    this.lane = lane;
    this.part = part;
  }
}

const WHITE: common2D.Color = { alpha: 255, red: 255, green: 255, blue: 255 };
const BLACK: common2D.Color = { alpha: 255, red: 0, green: 0, blue: 0 };
/** The original's `NEVER` (Long.MAX_VALUE / 4), as a plain number. */
const NEVER: number = Number.MAX_SAFE_INTEGER;

/** SaverChars.blankCp: space, tab or ideographic space. */
function saverBlankCp(c: number): boolean {
  return c === 0x20 || c === 0x09 || c === 0x3000;
}

/** SaverChars.cjkCp: CJK, hangul and full-width blocks. */
function saverCjkCp(c: number): boolean {
  return (c >= 0x1100 && c <= 0x11FF) || (c >= 0x2E80 && c <= 0x9FFF) ||
    (c >= 0xAC00 && c <= 0xD7AF) || (c >= 0xF900 && c <= 0xFAFF) ||
    (c >= 0xFF00 && c <= 0xFFEF) || (c >= 0x20000 && c <= 0x3FFFF);
}

/** SaverChars.phraseCp: commas and full stops. */
function saverPhraseCp(c: number): boolean {
  return c === 0x2C || c === 0x3B || c === 0x3001 || c === 0x3002 || c === 0xFF0C || c === 0xFF01 || c === 0xFF1F;
}

/** SaverChars.letterCp (simplified): not blank, mark or punctuation. */
function saverLetterCp(c: number): boolean {
  if (c === 0 || saverBlankCp(c)) {
    return false;
  }
  return !(c >= 0x20 && c <= 0x2F) && !(c >= 0x3A && c <= 0x40) &&
    !(c >= 0x5B && c <= 0x60) && !(c >= 0x7B && c <= 0x7E) &&
    !(c >= 0x2000 && c <= 0x206F) && !(c >= 0x3000 && c <= 0x303F);
}

/** Sutherland–Hodgman against one v half-plane; points are flattened [u,v,...]. */
function clipV(poly: number[], limit: number, above: boolean): number[] {
  const out: number[] = [];
  const n = poly.length / 2;
  if (n === 0) {
    return out;
  }
  for (let i = 0; i < n; i++) {
    const j = (i + 1) % n;
    const ui = poly[i * 2];
    const vi = poly[i * 2 + 1];
    const uj = poly[j * 2];
    const vj = poly[j * 2 + 1];
    const ia = above ? vi >= limit : vi <= limit;
    const ib = above ? vj >= limit : vj <= limit;
    if (ia) {
      out.push(ui, vi);
    }
    if (ia !== ib && vj !== vi) {
      const t = (limit - vi) / (vj - vi);
      out.push(ui + (uj - ui) * t, limit);
    }
  }
  return out;
}

/** One lane of one scene: a spec plus where it is and how far it has travelled. */
function turned(angle: number): boolean {
  return angle === 45 || angle === -45;
}

/** One laid-out glyph, as `SaverLane.G`: pen position, ink box and char index. */
class G {
  face: number;
  size: number;
  gid: number;
  ox: number;
  oy: number;
  box: number[] | null;
  byte: number;

  constructor(face: number, size: number, gid: number, ox: number, oy: number, box: number[] | null, byte: number) {
    this.face = face;
    this.size = size;
    this.gid = gid;
    this.ox = ox;
    this.oy = oy;
    this.box = box;
    this.byte = byte;
  }
}

/** One lane's shaped text, as `SaverLane.Text` (pixel units instead of fx). */
class Text {
  s: string = '';
  g: G[] = [];
  ink0: number = 0;
  ink1: number = 0;
  top: number = 0;
  bottom: number = 0;
  cut: number = 0;
  ink1a: number = 0;
  ink0b: number = 0;
  tm0: number = 0;
  tm1: number = 0;
  edge0: number = 0;
  edge1: number = 0;
  timed: boolean = false;
  two: boolean = false;
}

/** A kept character range, as `SaverLane.Span` (UTF-16 indices instead of bytes). */
class Span {
  b0: number = 0;
  b1: number = Number.MAX_SAFE_INTEGER;

  copy(): Span {
    const s = new Span();
    s.b0 = this.b0;
    s.b1 = this.b1;
    return s;
  }
}

/** The lane and copy count a solve blames, as `SaverLane.Blocker`. */
class Blocker {
  lane: number = -1;
  keep: number = 0;
  len64: number = 0;
}

/** A time window `[a, b]`, as `SaverLane.Seg`. */
class Seg {
  a: number = 0;
  b: number = 0;

  constructor(a: number, b: number) {
    this.a = a;
    this.b = b;
  }
}

/** A solve demand against another lane, as `SaverLane.Need`. */
class Need {
  k: number = 0;
  kind: number = 0;
  ry0: number = 0;
  ry1: number = 0;
  rk0: number = 0;
  rk1: number = 0;
  ryv0: number = 0;
  ryv1: number = 0;
  rkv0: number = 0;
  rkv1: number = 0;

  constructor(k: number, kind: number) {
    this.k = k;
    this.kind = kind;
  }
}

class Lane {
  spec: Spec;
  t0: number = 0;
  out: number = 0;
  across: number = 0;
  skip: boolean = false;
  sa: number = 0;
  sb: number = 0;
  wa: Word = Word.none;
  wb: Word = Word.none;
  ta: string = '';
  tb: string = '';
  ink0: number = 0;
  ink1: number = 0;
  top: number = 0;
  bottom: number = 0;
  period: number = 0;
  count: number = 0;
  two: boolean = false;
  enShift: number = 0;
  enDur: number = 0;
  en: boolean = false;
  // glyph-level text and solve state, as SaverLane.Lane.
  t: Text = new Text();
  span: Span[] = [new Span(), new Span()];
  kept: number = -1;
  cutBy: number = -1;
  cutFell: boolean = false;
  brkCopy: number = 0;
  brkKeep: number = 0;
  brkEdge: number = 0;
  brkStart: number = 0;
  grow: number = 0;
  half: boolean = false;
  pieced: boolean = false;
  gave: boolean = false;
  block: Blocker = new Blocker();
  // SaverLane.Verse pair: lyric lines assigned by `assign()`.
  w: Verse[] = [new Verse(), new Verse()];
  // SaverLane tile state: current tile, pending swap tile, took/job flags.
  tile: SaverTile | null = null;
  swap: SaverTile | null = null;
  took: boolean = false;
  job: boolean = false;
  // place(): the lane's own axes and the travel window they leave.
  ox: number = 0;
  oy: number = 0;
  dx: number = 1;
  dy: number = 0;
  nx: number = 0;
  ny: number = 1;
  umin: number = 0;
  umax: number = 0;
  u0: number = 0;
  vp: number = 0;

  constructor(sp: Spec) {
    this.spec = sp;
  }
}

/**
 * The saver's clock and painter. One instance lives as long as the window;
 * `show`/`hide` arm it, `step` advances the scene, `draw` paints the frame.
 */
export class Saver {
  private readonly board: Board;
  private readonly ppu: number;
  private readonly w: number;
  private readonly h: number;
  private readonly minText: number;
  private readonly minStem: number;
  private readonly specs: Spec[];
  private readonly lens: number[];
  private readonly pass: number;
  private readonly pairBudget: number;
  private readonly crossGapPx: number;
  private readonly touchPx: number;
  private readonly ground: SaverGround;
  private readonly lay: SaverLay = new SaverLay();
  // M18: the MV engine is the app-wide shared instance (saver + artist page).
  private readonly mv: SaverMv = MV_STAGE.mv;
  private mvWant: boolean = false;
  private mvTrack: boolean = false;
  private cutPending: boolean = false;
  // SaverScenes.slot / slotFailed: the cover slot fed by SaverSlotFeed.
  slot: SaverSlot | null = null;
  slotFailed: boolean = false;
  readonly slotSide: number;

  private live: boolean = false;
  private shownAt: number = -1;
  private hideAt: number = -1;
  private sceneAt: number = 0;
  private scene: SaverScene = SaverScene.E;
  private lanes: Lane[] = [];
  private prevLanes: Lane[] = [];
  private prevAt: number = -1;
  private seedState: number = 1;
  private gapMs: number = 0;
  private readonly covers = new Map<number, Cover>();
  private brush: drawing.Brush = new drawing.Brush();

  title: string = '';
  artist: string = '';
  album: string = '';
  art: image.PixelMap | null = null;
  /** Baked blurred + dimmed artist-photo background (rebuilt by the host). */
  private backdrop: image.PixelMap | null = null;
  private backdropW: number = 0;
  private backdropH: number = 0;
  private position: (() => number) | null = null;
  // SaverScenes words: wantWords is what the host last fed; words is the set the
  // current scene was assigned from; start is the line the scene started on.
  private wantWords: SaverWords | null = null;
  private words: SaverWords | null = null;
  private start: number = -1;
  private startPos: number = -1;
  private worded: boolean = false;

  constructor(s: Scale) {
    this.board = s.board;
    this.ppu = s.ppu;
    this.w = s.widthPx;
    this.h = s.heightPx;
    this.minText = px(s.board.minTextPx, s.ppu);
    this.minStem = s.minStem;
    this.specs = specsOf(s.board);
    this.pass = Tok.motion_saverPass * 1000;
    this.pairBudget = Tok.motion_saverPairBudget * 1000;
    this.crossGapPx = px(s.board.saverCrossGap, s.ppu);
    this.touchPx = px(s.board.saverTouch, s.ppu);
    this.ground = new SaverGround(s.board, s.ppu, s.widthPx, s.heightPx);
    this.slotSide = Math.floor((px(s.board.saverTileK3, s.ppu) * 5 + 3) / 4);
    const lens: number[] = [];
    for (let i = 0; i < SaverScene.Q + 1; i++) {
      lens.push(lengthOf(i as SaverScene) * 1000);
    }
    this.lens = lens;
  }

  setPosition(f: () => number): void {
    this.position = f;
    this.mv.pos = (): number => this.position === null ? -1 : this.position();
  }

  /**
   * Original saver ground: the artist photo (blurred when `saver blur` is on)
   * under a dark scrim, instead of a flat black field (SaverGround.kt
   * `backdrop`/`npShade` + SaverFrames cover blur). Baked once per photo at
   * half resolution so each saver frame is a single cheap image blit; the
   * dark scrim keeps the white scrolling words readable.
   */
  rebuildBackdrop(src: image.PixelMap | null, blur: boolean): void {
    if (src === null || this.w <= 0 || this.h <= 0) {
      this.backdrop = null;
      this.backdropW = 0;
      this.backdropH = 0;
      return;
    }
    try {
      const bw = Math.max(2, Math.floor(this.w / 2));
      const bh = Math.max(2, Math.floor(this.h / 2));
      const pm = image.createPixelMapSync({
        editable: true,
        pixelFormat: image.PixelMapFormat.RGBA_8888,
        size: { width: bw, height: bh },
        alphaType: image.AlphaType.UNPREMUL,
      });
      const c = new drawing.Canvas(pm);
      const black: common2D.Color = { alpha: 255, red: 0, green: 0, blue: 0 };
      const white: common2D.Color = { alpha: 255, red: 255, green: 255, blue: 255 };
      const fill = new drawing.Brush();
      fill.setColor(black);
      fill.setAlpha(255);
      c.attachBrush(fill);
      c.drawRect({ left: 0, top: 0, right: bw, bottom: bh });
      c.detachBrush();
      const info = src.getImageInfoSync();
      const iw = info.size.width;
      const ih = info.size.height;
      if (iw > 0 && ih > 0) {
        const over = 1.06;
        const scale = Math.max(bw / iw, bh / ih) * over;
        const sw = Math.min(iw, bw / scale);
        const sh = Math.min(ih, bh / scale);
        const sx = Math.trunc((iw - sw) / 2);
        const sy = Math.trunc((ih - sh) / 2);
        const from: common2D.Rect = { left: sx, top: sy, right: sx + sw, bottom: sy + sh };
        const dst: common2D.Rect = { left: 0, top: 0, right: bw, bottom: bh };
        const ib = new drawing.Brush();
        ib.setColor(white);
        if (blur) {
          const sigma = Math.max(8, Math.round(bw * 0.035));
          ib.setImageFilter(drawing.ImageFilter.createBlurImageFilter(sigma, sigma, drawing.TileMode.CLAMP));
        }
        c.saveLayer(dst, ib);
        c.drawImageRectWithSrc(src, from, dst,
          new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
        c.restore();
      }
      const scrim = new drawing.Brush();
      scrim.setColor(black);
      scrim.setAlpha(92);
      c.attachBrush(scrim);
      c.drawRect({ left: 0, top: 0, right: bw, bottom: bh });
      c.detachBrush();
      this.backdrop = pm;
      this.backdropW = bw;
      this.backdropH = bh;
    } catch (e) {
      this.backdrop = null;
      this.backdropW = 0;
      this.backdropH = 0;
    }
  }

  /** Paints the saver's ground at `fade` (backdrop photo, or black). */
  private paintBackdrop(canvas: drawing.Canvas, fade: number): void {
    const brush = this.brush;
    const full: common2D.Rect = { left: 0, top: 0, right: this.w, bottom: this.h };
    if (this.backdrop !== null && this.backdropW > 0 && this.backdropH > 0) {
      const src: common2D.Rect = { left: 0, top: 0, right: this.backdropW, bottom: this.backdropH };
      brush.setColor({ alpha: 255, red: 255, green: 255, blue: 255 });
      brush.setAlpha(Math.max(0, Math.min(255, Math.round(255 * fade))));
      canvas.saveLayer(full, brush);
      canvas.drawImageRectWithSrc(this.backdrop, src, full,
        new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
      canvas.restore();
      return;
    }
    brush.setColor(BLACK);
    brush.setAlpha(Math.round(255 * fade));
    canvas.attachBrush(brush);
    canvas.drawRect(full);
    canvas.detachBrush();
  }

  /** SaverScenes.setMv: the MV lyric style is wanted while the saver is up. */
  setMv(on: boolean, known: boolean, now: number): boolean {
    this.mvWant = on;
    const m = this.mv;
    if (!this.live || !m.on || on || !known) {
      return false;
    }
    m.drop();
    this.sceneAt = now;
    return true;
  }

  private mvBegin(now: number): void {
    this.lanes = [];
    this.prevLanes = [];
    this.lay.drop();
    this.ground.clear();
    this.cutPending = false;
    this.mv.begin(now);
    this.mv.setWords(this.wantWords);
    MV_STAGE.activate('saver', now, (): number => this.position === null ? -1 : this.position(), this.wantWords);
  }

  // ---- clock -------------------------------------------------------------

  show(now: number, seed: number): void {
    if (this.live) {
      return;
    }
    this.live = true;
    this.shownAt = now;
    this.hideAt = -1;
    this.seedState = seed === 0 ? 7 : seed;
    this.ground.clear();
    this.cutPending = false;
    const delay = this.rand(Tok.motion_saverWordDelayMin, Tok.motion_saverWordDelayMax);
    this.pick(this.drawScene(false), now + delay);
  }

  hide(now: number): void {
    if (!this.live) {
      return;
    }
    this.live = false;
    this.hideAt = now;
  }

  /** True while the saver owns the screen, including its fade-out tail. */
  active(now: number): boolean {
    if (this.live) {
      return true;
    }
    return this.hideAt >= 0 && now < this.hideAt + Tok.motion_saverFade;
  }

  private fadeAt(now: number): number {
    if (this.live) {
      return Math.min(1, Math.max(0, (now - this.shownAt) / Math.max(1, Tok.motion_saverFade)));
    }
    const e = Math.min(1, Math.max(0, (now - this.hideAt) / Math.max(1, Tok.motion_saverFade)));
    return 1 - e;
  }

  setTrack(title: string, artist: string, album: string): void {
    if (title === this.title && artist === this.artist && album === this.album) {
      return;
    }
    this.title = title;
    this.artist = artist;
    this.album = album;
    if (this.live) {
      if (this.mv.on) {
        this.mvTrack = true;
        return;
      }
      // SaverScenes.trackStart: a track change cuts to the NP interlude.
      this.cutPending = true;
      for (let i = 0; i < this.lanes.length; i++) {
        this.lanes[i].span[0] = new Span();
        this.lanes[i].span[1] = new Span();
      }
      this.layoutAll();
    }
  }

  /** SaverScenes.setWords: the lyric lines the lanes may draw this scene. */
  setWords(w: SaverWords | null): void {
    if (w === this.wantWords) {
      return;
    }
    this.wantWords = w;
    this.mv.setWords(w);
  }

  /** SaverScenes.reword: re-assign lines and solve the scene again. */
  private reword(): void {
    this.words = this.wantWords;
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      l.t0 = this.sceneAt + l.spec.inAt * 1000;
      l.across = px(l.spec.across, this.ppu);
      l.span[0] = new Span();
      l.span[1] = new Span();
      l.kept = -1;
      l.cutBy = -1;
      l.cutFell = false;
    }
    this.assign();
    this.layoutAll();
  }

  /** SaverScenes.setSlot: install the cover slot read by SaverSlotFeed. */
  setSlot(s: SaverSlot | null, failed: boolean = false): void {
    const old = this.slot;
    if (old !== null && old !== s) {
      old.pixels = null;
    }
    this.slot = s;
    this.slotFailed = failed;
  }

  /** SaverScenes.tile: what a Src.Art lane draws right now. */
  private tileOf(l: Lane): SaverTile | null {
    const sl = this.slot;
    const a = this.art;
    if (sl === null && (a === null || this.slotFailed)) {
      return null;
    }
    const w = px(l.spec.size, this.ppu);
    const h = l.spec.tall !== 0 ? px(l.spec.tall, this.ppu) : w;
    const angle = turned(l.spec.angle) ? l.spec.angle : 0;
    return new SaverTile(sl === null ? a : null, w, h, angle, l.dx, l.dy, sl);
  }

  /** SaverScenes.askTiles: ask the tile cache for every art lane's tile. */
  private askTiles(): void {
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      if (l.skip || l.spec.src !== Src.Art) {
        continue;
      }
      const t = this.tileOf(l);
      if (t === null) {
        continue;
      }
      l.job = true;
      l.tile = t;
      this.lay.ask(t);
    }
  }

  private tileKeys(lanes: Lane[]): string[] {
    const keys: string[] = [];
    for (let i = 0; i < lanes.length; i++) {
      const l = lanes[i];
      if (l.tile !== null) {
        keys.push(l.tile.key());
      }
      if (l.swap !== null) {
        keys.push(l.swap.key());
      }
    }
    return keys;
  }

  /**
   * SaverScenes.swapTiles: before an art lane enters, swap to a freshly made
   * tile without dropping the old one; once the lane is on, release the swap.
   */
  private swapTiles(now: number): void {
    let swapping = false;
    for (let i = 0; i < this.lanes.length; i++) {
      if (this.lanes[i].swap !== null) {
        swapping = true;
      }
    }
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      if (l.skip || l.spec.src !== Src.Art || l.took) {
        continue;
      }
      const sw = l.swap;
      if (sw !== null && this.lay.has(sw)) {
        const old = l.tile;
        l.tile = sw;
        l.swap = null;
        if (old !== null) {
          this.lay.release(old, this.tileKeys(this.lanes));
        }
      }
      const t = l.tile;
      if (t === null) {
        continue;
      }
      if (now >= l.t0) {
        if (!this.lay.has(t)) {
          continue;
        }
        l.took = true;
        const u = l.swap;
        if (u === null) {
          continue;
        }
        l.swap = null;
        this.lay.release(u, this.tileKeys(this.lanes));
        continue;
      }
      if (t.slot !== null || l.swap !== null || this.slot === null || swapping) {
        continue;
      }
      const n = this.tileOf(l);
      if (n === null) {
        continue;
      }
      l.swap = n;
      swapping = true;
      this.lay.swaps++;
      this.lay.ask(n);
    }
  }

  private cutNow(now: number): void {
    this.lanes = [];
    this.prevLanes = [];
    this.lay.retain([]);
    this.ground.begin(now, this.rand(Tok.motion_saverNpBlackMin, Tok.motion_saverNpBlackMax));
    this.ground.tick(now, this.art !== null);
  }

  step(now: number): void {
    if (!this.live) {
      return;
    }
    if (this.mvWant && !this.mv.on && !this.ground.active()) {
      this.mvBegin(now);
    }
    if (this.mv.on) {
      if (this.mvTrack) {
        this.mvTrack = false;
        this.mv.track(now);
      }
      this.mv.step(now);
      return;
    }
    if (this.ground.active()) {
      this.ground.tick(now, this.art !== null);
      if (now >= this.ground.nextAt()) {
        this.ground.clear();
        this.pick(this.drawScene(true), now);
      }
      return;
    }
    if (this.cutPending) {
      this.cutPending = false;
      this.cutNow(now);
      return;
    }
    if (this.lanes.length > 0 && now < this.sceneAt) {
      const p = this.position === null ? -1 : this.position();
      const w = this.words;
      if (this.wantWords !== w
        || (w !== null && Math.abs(p - this.startPos) > WORD_SLACK_MS && startLine(w, p) !== this.start)) {
        this.reword();
      }
    }
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      if (l.skip || l.spec.src !== Src.Art || l.job) {
        continue;
      }
      const on = this.laneIn(l, now);
      if (!on && !(now < l.t0 && now >= l.t0 - 1500)) {
        continue;
      }
      const t = this.tileOf(l);
      if (t === null) {
        if (on) {
          l.skip = true;
        }
      } else {
        l.job = true;
        l.tile = t;
        this.lay.ask(t);
      }
    }
    this.swapTiles(now);
    if (now >= this.sceneEnd(now) + Tok.motion_saverWhoosh + this.gapMs) {
      this.cutNow(now);
    }
  }

  private sceneEnd(now: number): number {
    return this.sceneAt + this.lens[this.scene];
  }

  private pick(scene: SaverScene, at: number): void {
    this.prevLanes = this.lanes;
    this.prevAt = at;
    this.scene = scene;
    this.sceneAt = at;
    this.gapMs = this.rand(Tok.motion_saverGapMin, Tok.motion_saverGapMax);
    const end = this.sceneAt + this.lens[this.scene];
    const fresh: Lane[] = [];
    for (let i = 0; i < this.specs.length; i++) {
      const sp = this.specs[i];
      if (sp.scene !== this.scene) {
        continue;
      }
      const l = new Lane(sp);
      l.t0 = this.sceneAt + sp.inAt * 1000;
      l.out = end;
      l.across = px(sp.across, this.ppu);
      l.enShift = px(sp.shift, this.ppu);
      l.enDur = sp.shiftT;
      l.en = sp.shiftT > 0 && sp.shift !== 0;
      fresh.push(l);
    }
    this.lanes = fresh;
    this.words = this.wantWords;
    this.assign();
    this.layoutAll();
    this.askTiles();
    const live = this.prevLanes.concat(this.lanes);
    this.lay.retain(this.tileKeys(live));
  }

  // ---- layout ------------------------------------------------------------

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  private sizePx(units: number): number {
    return Math.max(this.minText, textPx(units, this.ppu, this.board.minTextPx));
  }

  private face(units: number, weight: Weight): TextFace {
    const size = this.sizePx(units);
    const w = Fonts.stem(weight, size, this.minStem);
    return new TextFace(Fonts.file(w), size, (Tok.tracking * this.ppu) / size);
  }

  private measure(units: number, weight: Weight, text: string): Word {
    if (text.length === 0) {
      return Word.none;
    }
    const style = this.face(units, weight);
    return word(text, Case.Mixed, style, new TextFace(style.file, style.size, style.track),
      this.cover(style.file), this.board.fontHanMinPx);
  }

  private timeText(): string {
    const p = this.position === null ? 0 : this.position();
    const total = Math.max(0, Math.floor(p / 1000));
    const s = total % 60;
    return `${Math.floor(total / 60)}:` + (s < 10 ? '0' : '') + s;
  }

  /** SaverScenes.srcText: an assigned lyric line wins over the track field. */
  private partText(l: Lane, part: number): string {
    if (l.w[part].line >= 0) {
      return l.w[part].s;
    }
    const src = part !== 0 ? l.spec.src2 : l.spec.src;
    if (src === Src.None) {
      return '';
    }
    return this.textOf(src);
  }

  /** Word ink length in pixels over char range [b0, b1), as SaverWords.inkLen. */
  private inkLen(w: Word, b0: number, b1: number): number {
    const gs = wordGlyphBoxes(w);
    let x0 = Number.MAX_VALUE;
    let x1 = -Number.MAX_VALUE;
    for (let i = 0; i < gs.length; i++) {
      const g = gs[i];
      if (g.byte < b0 || g.byte >= b1 || g.ink === null) {
        continue;
      }
      x0 = Math.min(x0, g.x + g.ink[0]);
      x1 = Math.max(x1, g.x + g.ink[2]);
    }
    return x1 > x0 ? x1 - x0 : 0;
  }

  /** SaverWords.shapeWord: whether the shaped text has any ink at all. */
  private hasInk(w: Word): boolean {
    const gs = wordGlyphBoxes(w);
    for (let i = 0; i < gs.length; i++) {
      const ink = gs[i].ink;
      if (ink !== null && ink[2] > ink[0] && ink[3] > ink[1]) {
        return true;
      }
    }
    return false;
  }

  /**
   * SaverWords.assign: hand lyric lines to the Title/Artist/Album lanes (and
   * cut long vertical lines to fit), then echo the nearest title's first
   * glyph into every `Src.First` lane.
   */
  private assign(): void {
    this.worded = false;
    this.start = -1;
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      l.w[0] = new Verse();
      l.w[1] = new Verse();
      l.pieced = false;
      l.kept = -1;
      l.cutBy = -1;
      l.cutFell = false;
      l.span[0] = new Span();
      l.span[1] = new Span();
    }
    const w = this.words;
    const p = this.position === null ? -1 : this.position();
    this.startPos = p;
    this.start = w === null ? -1 : startLine(w, p);
    if (w === null || this.start < 0) {
      return;
    }
    const slots: WordSlot[] = [];
    for (let i = 0; i < this.lanes.length; i++) {
      const sp = this.lanes[i].spec;
      for (let k = 0; k < 2; k++) {
        const part = sp.speed >= 0 ? 1 - k : k;
        const src = part !== 0 ? sp.src2 : sp.src;
        if (src === Src.Title || src === Src.Artist || src === Src.Album) {
          slots.push(new WordSlot(i, part));
        }
      }
    }
    slots.sort((a: WordSlot, b: WordSlot): number =>
      this.lanes[a.lane].spec.inAt - this.lanes[b.lane].spec.inAt);
    const n = w.lines.length;
    let cur = this.start;
    const taken: string[] = [];
    let text = '';
    const next = (): number => {
      for (let pass = 0; pass < 2; pass++) {
        for (let k = 0; k < n; k++) {
          const i = (cur + k) % n;
          const t = saverStripped(w.lines[i]);
          if (t.length === 0 || (t.length >= 2 && t.charAt(0) === '[' && t.indexOf(']') === t.length - 1)) {
            continue;
          }
          if (pass === 0 && taken.indexOf(t) >= 0) {
            continue;
          }
          cur = (i + 1) % n;
          text = t;
          return i;
        }
      }
      return -1;
    };
    let rest = '';
    let restLine = -1;
    for (let si = 0; si < slots.length; si++) {
      const laneIdx = slots[si].lane;
      const part = slots[si].part;
      const l = this.lanes[laneIdx];
      const sp = l.spec;
      const weight = part !== 0 ? sp.w2 : sp.w;
      const take = (t: string, from: number): boolean => {
        const s = saverPlain(saverBounded(t, (sp.speed < 0) !== saverRtl(t)));
        if (s.length === 0) {
          l.w[part] = new Verse();
          return false;
        }
        const wd = this.measure(sp.size, weight, s);
        if (!this.hasInk(wd)) {
          l.w[part] = new Verse();
          return false;
        }
        const v = new Verse();
        v.line = from;
        v.s = s;
        v.shaped = true;
        l.w[part] = v;
        return true;
      };
      let got = false;
      if (rest.length > 0 && restLine >= 0) {
        got = take(rest, restLine);
      }
      rest = '';
      restLine = -1;
      let tries = 0;
      while (!got && tries < SW_TRIES) {
        const line = next();
        if (line < 0) {
          break;
        }
        got = take(text, line);
        if (got) {
          taken.push(text);
        }
        tries++;
      }
      if (!got) {
        continue;
      }
      this.worded = true;
      const v = l.w[part];
      const s = v.s;
      const len = s.length;
      if (sp.angle !== -90) {
        continue;
      }
      const wd = this.measure(sp.size, weight, s);
      if (this.inkLen(wd, 0, len) <= this.h) {
        continue;
      }
      const x = this.breakAt(s, 0, len, true, (c: number): boolean =>
        this.inkLen(wd, 0, c) <= this.h);
      if (x <= 0 || x >= len) {
        continue;
      }
      const y = this.breakAt(s, 0, len, true, (c: number): boolean =>
        this.inkLen(wd, 0, c) <= this.h && saverClusters(s, c, len) >= SW_OPENER_MIN);
      const moved = y > 0 && y < len && saverClusters(s, 0, y) >= SW_OPENER_MIN;
      l.span[part] = new Span();
      l.span[part].b0 = 0;
      l.span[part].b1 = moved ? y : x;
      if (moved) {
        rest = saverStripped(s.substring(y, len));
        restLine = v.line;
      }
    }
    // Src.First: echo the first ink-bearing glyph of the nearest title span.
    for (let i = 0; i < this.lanes.length; i++) {
      const l = this.lanes[i];
      const sp = l.spec;
      if (sp.src !== Src.First) {
        continue;
      }
      let echo: Verse | null = null;
      let near = 0;
      for (let j = 0; j < this.lanes.length; j++) {
        const k = this.lanes[j];
        for (let part = 0; part < 2; part++) {
          const src = part !== 0 ? k.spec.src2 : k.spec.src;
          if (src !== Src.Title) {
            continue;
          }
          const d = Math.abs(k.spec.inAt - sp.inAt);
          if (echo === null || d < near) {
            echo = k.w[part];
            near = d;
          }
        }
      }
      if (echo === null || echo.line < 0) {
        continue;
      }
      const c = saverInitial(echo.s, (ch: string): boolean =>
        this.hasInk(this.measure(sp.size, sp.w, ch)));
      if (c.length === 0) {
        continue;
      }
      l.w[0].line = echo.line;
      l.w[0].s = c;
    }
  }

  private textOf(src: Src): string {
    switch (src) {
      case Src.Title:
        return this.title;
      case Src.Artist:
        return this.artist;
      case Src.Album:
        return this.album;
      case Src.Time:
        return this.timeText();
      case Src.First:
        return this.title.length > 0 ? this.title.substring(0, 1) : '';
      default:
        return '';
    }
  }

  private layoutAll(): void {
    for (let i = 0; i < this.lanes.length; i++) {
      this.layout(this.lanes[i]);
    }
    this.pack();
    this.arrange();
    this.fit();
  }

  // SaverArrange.kt:408-465 (pack): the only composition step that runs before
  // collision solving. It pushes the upper of the two tightest UP lanes apart
  // when their ink would touch, then slides the whole diagonal block back
  // inside the square the design was drawn for.
  private pack(): void {
    const n = this.lanes.length;
    if (n === 0) {
      return;
    }
    const up: Lane[] = [];
    for (let i = 0; i < n; i++) {
      const l = this.lanes[i];
      if (!l.skip && l.spec.angle === -90 && l.spec.src !== Src.Art) {
        up.push(l);
      }
    }
    if (up.length >= 2) {
      up.sort((x: Lane, y: Lane) => x.across !== y.across ? x.across - y.across : 0);
      const i = up[0];
      const o = up[1];
      const gap = o.across - i.across + (i.top - o.bottom);
      if (gap < 1) {
        o.across += 1 - gap;
      }
    }
    let diag = false;
    for (let i = 0; i < n; i++) {
      if (!this.lanes[i].skip && turned(this.lanes[i].spec.angle)) {
        diag = true;
      }
    }
    let anchor = -1;
    for (let i = 0; i < n; i++) {
      const l = this.lanes[i];
      const sp = l.spec;
      if (l.skip || sp.src === Src.Art || sp.angle === -90 || turned(sp.angle) !== diag) {
        continue;
      }
      if (anchor < 0) {
        anchor = i;
        continue;
      }
      const ap = this.lanes[anchor].spec;
      if (sp.size > ap.size) {
        anchor = i;
      }
    }
    if (anchor < 0 || !turned(this.lanes[anchor].spec.angle)) {
      return;
    }
    const axis = this.lanes[anchor].spec.angle;
    const lim = (this.w + this.h) / (2 * Math.sqrt(2));
    let lo = 0;
    let hi = 0;
    let tlo = 0;
    let thi = 0;
    let any = false;
    let seen = false;
    for (let i = 0; i < n; i++) {
      const l = this.lanes[i];
      if (l.skip || l.spec.angle !== axis) {
        continue;
      }
      const base = l.across - (l.spec.top ? l.top : 0);
      const t = base + l.top;
      const b = base + l.bottom;
      lo = any ? Math.min(lo, t) : t;
      hi = any ? Math.max(hi, b) : b;
      any = true;
      if (l.spec.src === Src.Art) {
        continue;
      }
      tlo = seen ? Math.min(tlo, t) : t;
      thi = seen ? Math.max(thi, b) : b;
      seen = true;
    }
    let sh = 0;
    if (seen && thi > lim) {
      sh = -Math.min(thi - lim, Math.max(0, lo + lim));
    } else if (seen && tlo < -lim) {
      sh = Math.min(-lim - tlo, Math.max(0, lim - hi));
    }
    if (sh !== 0) {
      for (let i = 0; i < n; i++) {
        if (!this.lanes[i].skip && this.lanes[i].spec.angle === axis) {
          this.lanes[i].across += sh;
        }
      }
    }
  }

  private layout(l: Lane): void {
    const sp = l.spec;
    l.skip = false;
    l.wa = Word.none;
    l.wb = Word.none;
    l.ta = '';
    l.tb = '';
    l.t = new Text();
    if (sp.src === Src.Art) {
      l.sa = this.sizePx(sp.size);
      l.ink0 = 0;
      l.ink1 = l.sa;
      l.top = sp.tall !== 0 ? -px(sp.tall, this.ppu) : -l.sa;
      l.bottom = 0;
      l.period = Math.round(l.sa * 1.35);
      l.count = 0;
      this.place(l);
      return;
    }
    l.ta = this.partText(l, 0);
    l.tb = this.partText(l, 1);
    l.sa = this.sizePx(sp.size);
    l.sb = this.sizePx(sp.size);
    l.wa = this.measure(sp.size, sp.w, l.ta);
    l.wb = this.measure(sp.size, sp.w2, l.tb);
    if (l.wa.text.length === 0 && l.wb.text.length === 0) {
      l.skip = true;
      return;
    }
    this.compose(l, l.t);
    if (l.t.g.length === 0) {
      l.skip = true;
      return;
    }
    l.ink0 = l.t.ink0;
    l.ink1 = l.t.ink1;
    l.top = l.t.top;
    l.bottom = l.t.bottom;
    l.two = l.t.two;
    // SaverScenes.lay(): the copy pitch. `adv` is the ink width plus the spec's
    // gap when it has one, otherwise the laid advance plus a space; the period
    // token raises it, and the whole thing never goes below one pixel.
    const width = l.ink1 - l.ink0;
    const gapPx = sp.gap !== 0 ? px(sp.gap, this.ppu) : this.measure(sp.size, sp.w, ' ').width;
    let adv = sp.gap !== 0 ? width + px(sp.gap, this.ppu) : width + gapPx;
    if (sp.period !== 0) {
      adv = Math.max(adv, px(sp.period, this.ppu));
    }
    l.period = Math.max(1, Math.round(adv));
    // SaverScenes.lay(): `count` is how many fragments one pass shows. A
    // two-part lane splits `pieces` across its halves, rounding up.
    if (sp.repeat && sp.pieces > 0) {
      l.count = l.two ? Math.floor((sp.pieces + 1) / 2) : sp.pieces;
    } else {
      l.count = 0;
    }
    this.place(l);
  }

  /**
   * SaverScenes.compose: fold the two parts' glyphs into one `Text`, cutting
   * each part at its span first. Pixel units instead of the original's fixed
   * point, and UTF-16 char indices instead of UTF-8 bytes.
   */
  private compose(l: Lane, t: Text): void {
    const sp = l.spec;
    t.s = '';
    t.g = [];
    t.ink0 = Number.MAX_VALUE;
    t.ink1 = -Number.MAX_VALUE;
    t.top = Number.MAX_VALUE;
    t.bottom = -Number.MAX_VALUE;
    t.cut = 0;
    t.ink1a = 0;
    t.ink0b = 0;
    t.timed = false;
    t.two = false;
    let pen = 0;
    let any = false;
    let any0 = false;
    let any1 = false;
    let laid0 = 0;
    let laid1 = 0;
    let cutSet = false;
    for (let part = 0; part < 2; part++) {
      const src = part !== 0 ? sp.src2 : sp.src;
      const w = part !== 0 ? l.wb : l.wa;
      const full = part !== 0 ? l.tb : l.ta;
      if (full.length === 0) {
        continue;
      }
      let b0 = 0;
      let b1 = full.length;
      if (src !== Src.Time || l.span[part].b1 === 0) {
        b0 = Math.min(l.span[part].b0, full.length);
        b1 = Math.min(l.span[part].b1, full.length);
      }
      if (b1 <= b0) {
        continue;
      }
      if (part !== 0) {
        t.cut = t.g.length;
        cutSet = true;
      }
      const glyphs = wordGlyphBoxes(w);
      let off = 0;
      for (let k = 0; k < glyphs.length; k++) {
        if (glyphs[k].byte >= b0) {
          off = glyphs[k].x;
          break;
        }
      }
      const sub = full.substring(b0, b1);
      for (let k = 0; k < glyphs.length; k++) {
        const g = glyphs[k];
        if (g.byte < b0 || g.byte >= b1) {
          continue;
        }
        const ox = pen + g.x - off;
        const oy = g.y;
        const box = g.ink;
        if (box !== null) {
          const x0 = ox + box[0];
          const x1 = ox + box[2];
          const y0 = oy + box[1];
          const y1 = oy + box[3];
          t.ink0 = any ? Math.min(t.ink0, x0) : x0;
          t.ink1 = any ? Math.max(t.ink1, x1) : x1;
          t.top = any ? Math.min(t.top, y0) : y0;
          t.bottom = any ? Math.max(t.bottom, y1) : y1;
          any = true;
          if (part !== 0) {
            t.ink0b = any1 ? Math.min(t.ink0b, x0) : x0;
            any1 = true;
          } else {
            t.ink1a = any0 ? Math.max(t.ink1a, x1) : x1;
            any0 = true;
          }
        }
        t.g.push(new G(g.file, g.size, g.gid, ox, oy, box, g.byte));
        if (part !== 0) {
          laid1++;
        } else {
          laid0++;
        }
      }
      if (src === Src.Time) {
        t.timed = true;
        t.tm0 = pen;
        t.tm1 = pen + (w.width - off);
      }
      const gap = sp.join !== 0 ? px(sp.join, this.ppu)
        : (sp.split !== 0 ? px(sp.split, this.ppu) : l.sa * 0.3);
      if (t.s.length > 0) {
        t.s += ' ';
      }
      t.s += sub;
      pen += (w.width - off) + gap;
    }
    if (!any) {
      t.g = [];
      t.cut = 0;
      t.ink0 = 0;
      t.ink1 = 0;
      t.top = 0;
      t.bottom = 0;
      return;
    }
    if (!any0) {
      t.ink1a = t.ink1;
    }
    if (!any1) {
      t.ink0b = t.ink0;
    }
    t.cut = cutSet ? t.cut : t.g.length;
    t.two = laid0 > 0 && laid1 > 0;
  }

  // ---- glyph-level geometry (SaverArrange + SaverCopies) -----------------

  private sgn(l: Lane): number {
    return l.spec.speed >= 0 ? 1 : -1;
  }

  /** Along-lane position at `at` (ms), in pixels. */
  private along(l: Lane, at: number): number {
    const s = this.sgn(l);
    const t = Math.max(0, at - l.t0);
    let d = Math.abs(px(l.spec.speed, this.ppu)) * t / 1000;
    if (l.en && l.enDur > 0) {
      d += Math.abs(l.enShift) * this.ease(t / l.enDur);
    }
    return l.u0 + s * d;
  }

  /** First time the lane reaches `target` along its axis, or NEVER. */
  private reach(l: Lane, target: number, strict: boolean): number {
    const s = this.sgn(l);
    const ok = (t: number): boolean => {
      const p = s * this.along(l, t);
      return strict ? p > target : p >= target;
    };
    let lo = l.t0;
    let hi = Math.max(l.t0, l.out);
    if (ok(lo)) {
      return lo;
    }
    if (!ok(hi)) {
      return NEVER;
    }
    while (hi - lo > 1) {
      const mid = lo + (hi - lo) / 2;
      if (ok(mid)) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return hi;
  }

  /** SaverCopies.laneCopyOff: copy `c`'s pen offset in pixels. */
  private laneCopyOff(l: Lane, c: number): number {
    if (l.brkCopy !== 0 && c >= l.brkCopy) {
      return l.brkStart + (c - l.brkCopy) * l.period;
    }
    return c * l.period;
  }

  private cpAt(s: string, i: number): number {
    const cp = s.codePointAt(i);
    return cp === undefined ? 0 : cp;
  }

  /** Code-point boundaries in [b0, b1), as the original's cluster ends. */
  private cpBounds(s: string, b0: number, b1: number): number[] {
    const at: number[] = [];
    let i = b0;
    while (i < b1) {
      at.push(i);
      i += charCount(s, i);
    }
    return at;
  }

  /** SaverArrange.secondAt: when the second copy enters the screen, or NEVER. */
  private secondAt(l: Lane): number {
    const s = this.sgn(l);
    const lead = l.two
      ? (s > 0 ? l.t.ink1a : l.t.ink0b)
      : (s > 0 ? l.t.ink1 - this.laneCopyOff(l, 1) : l.t.ink0 + this.laneCopyOff(l, 1));
    return this.reach(l, s > 0 ? l.umin - lead : lead - l.umax, true);
  }

  /** SaverWords.breakAt: cut point between b0 and b1 where `fits` holds. */
  private breakAt(full: string, b0: number, b1: number, head: boolean, fits: (c: number) => boolean): number {
    const at = this.cpBounds(full, b0, b1);
    let lo = -1;
    let hi = at.length;
    while (hi - lo > 1) {
      const mid = (lo + hi) >> 1;
      if (fits(at[mid]) === head) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    const k = head ? lo : hi;
    if (k < 0 || k >= at.length) {
      return head ? b0 : b1;
    }
    let x = at[k];
    if (head) {
      while (x > b0 && (full.charAt(x - 1) === ' ' || full.charAt(x - 1) === '\t')) {
        x--;
      }
    } else {
      while (x < b1 && saverBlankCp(this.cpAt(full, x))) {
        x += charCount(full, x);
      }
    }
    return (head ? x > b0 : x < b1) ? x : at[k];
  }

  /** SaverArrange.keepGlyphs: keep glyph indices [k0, k1) across the two parts. */
  private keepGlyphs(l: Lane, k0: number, k1: number): void {
    const g = l.t.g;
    const n = g.length;
    const cut = l.t.cut;
    const base0 = l.span[0].copy();
    const base1 = l.span[1].copy();
    for (let p = 0; p < 2; p++) {
      const pa = p !== 0 ? cut : 0;
      const pb = p !== 0 ? n : cut;
      const a = Math.max(k0, pa);
      const b = Math.min(k1, pb);
      const sp = l.span[p];
      if (a >= b) {
        sp.b0 = 0;
        sp.b1 = 0;
        continue;
      }
      sp.b0 = a > pa ? g[a].byte : (p !== 0 ? base1.b0 : base0.b0);
      sp.b1 = b < pb ? g[b].byte : (p !== 0 ? base1.b1 : base0.b1);
    }
    this.layout(l);
    l.skip = l.spec.src !== Src.Art && l.t.g.length === 0;
    if (!l.skip) {
      this.place(l);
    }
  }

  /** SaverArrange.pieceCut: cut a copy so the second one can enter. */
  private pieceCut(l: Lane): boolean {
    const sp = l.spec;
    const s = this.sgn(l);
    const part = l.two && s > 0 ? 1 : 0;
    const w = part !== 0 ? l.wb : l.wa;
    if (w.text.length === 0) {
      return false;
    }
    const alt = l.period !== 0 && l.two && (sp.split !== 0 || sp.even);
    const once = !sp.repeat && l.two && s < 0 && sp.src2 === Src.Time;
    if (l.pieced || l.skip || (sp.pieces < 2 && !alt && !once) || this.secondAt(l) !== NEVER) {
      return false;
    }
    l.pieced = true;
    const full = part !== 0 ? l.tb : l.ta;
    const n = full.length;
    const b0 = Math.min(l.span[part].b0, n);
    const b1 = Math.min(l.span[part].b1, n);
    const head = s < 0;
    const keep = (b: number, e: number): void => {
      l.span[part].b0 = b;
      l.span[part].b1 = e;
      this.layout(l);
      l.skip = l.spec.src !== Src.Art && l.t.g.length === 0;
      if (!l.skip) {
        this.place(l);
      }
    };
    const x = this.breakAt(full, b0, b1, head, (c: number): boolean => {
      keep(head ? b0 : c, head ? c : b1);
      return !l.skip && this.secondAt(l) !== NEVER;
    });
    const cut = head ? x > b0 : x < b1;
    keep(head || !cut ? b0 : x, head && cut ? x : b1);
    return cut;
  }

  /** SaverArrange.fit: repeat pieceCut until no copy shrinks. */
  private fit(): void {
    for (let pass = 0; pass < 7; pass++) {
      let cut = false;
      for (let i = 0; i < this.lanes.length; i++) {
        const l = this.lanes[i];
        if (!l.skip && l.spec.src !== Src.Art) {
          cut = this.pieceCut(l) || cut;
        }
      }
      if (!cut) {
        break;
      }
    }
  }

  // ---- collision solving (SaverArrange schedule/hold, text-level) ---------

  /** The text's screen AABB at `at`, spanning every live copy, in pixels. */
  private textBox(l: Lane, at: number): number[] {
    const s = this.sgn(l);
    const pen = this.pen(l, at);
    const c1 = l.count !== 0 ? Math.min(l.count - 1, 64) : 0;
    const off0 = s * this.laneCopyOff(l, 0);
    const off1 = s * this.laneCopyOff(l, c1);
    const uLo = Math.min(pen[0] - off0, pen[0] - off1) + l.ink0;
    const uHi = Math.max(pen[0] - off0, pen[0] - off1) + l.ink1;
    const vLo = pen[1] + l.top;
    const vHi = pen[1] + l.bottom;
    let minX = Number.MAX_VALUE;
    let maxX = -Number.MAX_VALUE;
    let minY = Number.MAX_VALUE;
    let maxY = -Number.MAX_VALUE;
    for (let a = 0; a < 2; a++) {
      const u = a === 0 ? uLo : uHi;
      for (let b = 0; b < 2; b++) {
        const v = b === 0 ? vLo : vHi;
        const sx = l.ox + u * l.dx + v * l.nx;
        const sy = l.oy + u * l.dy + v * l.ny;
        minX = Math.min(minX, sx);
        maxX = Math.max(maxX, sx);
        minY = Math.min(minY, sy);
        maxY = Math.max(maxY, sy);
      }
    }
    return [minX, minY, maxX, maxY];
  }

  private overlap(a: number[], b: number[]): boolean {
    return a[2] > b[0] && b[2] > a[0] && a[3] > b[1] && b[3] > a[1];
  }

  /** SaverArrange.touchesOk (text-level): overlap in a time grid under budget. */
  private touchesOk(y: number, k: number): boolean {
    const Y = this.lanes[y];
    const K = this.lanes[k];
    const step = 32;
    let total = 0;
    for (let t = Math.max(Y.t0, K.t0); t <= Math.min(Y.out, K.out); t += step) {
      const shared = this.overlap(this.textBox(Y, t), this.textBox(K, t));
      total = shared ? total + step : 0;
      if (total > this.pass) {
        return false;
      }
    }
    return true;
  }

  /** SaverArrange.settle (text-level): least delay that clears lane `k`. */
  private settle(y: number, k: number, cap: number): number {
    const Y = this.lanes[y];
    const t0 = Y.t0;
    for (let d = 0; d <= cap; d += 16) {
      Y.t0 = t0 + d;
      if (this.touchesOk(y, k)) {
        Y.t0 = t0;
        return d;
      }
    }
    Y.t0 = t0;
    return NEVER;
  }

  /** SaverArrange.hold (simplified): delay a lane clear of its peers. */
  private holdLane(y: number): void {
    const Y = this.lanes[y];
    if (Y.skip || Y.t0 <= this.sceneAt) {
      return;
    }
    for (let k = 0; k < this.lanes.length; k++) {
      if (k === y) {
        continue;
      }
      const K = this.lanes[k];
      if (K.skip || K.spec.src === Src.Art) {
        continue;
      }
      const d = this.settle(y, k, Y.out - Y.t0);
      if (d > 0 && d !== NEVER) {
        Y.t0 += d;
        return;
      }
    }
  }

  /** SaverArrange.arrange (simplified): solve pairwise overlaps per pass. */
  private arrange(): void {
    for (let pass = 0; pass < 3; pass++) {
      let moved = false;
      for (let i = 0; i < this.lanes.length; i++) {
        const l = this.lanes[i];
        if (l.skip || l.spec.src === Src.Art || l.spec.angle === -90) {
          continue;
        }
        const before = l.t0;
        this.holdLane(i);
        if (l.t0 !== before) {
          moved = true;
        }
      }
      if (!moved) {
        break;
      }
    }
  }

  /**
   * SaverScenes.kt:731-809. Anchors the lane on the screen edge its angle
   * implies, clips the screen rectangle into the lane's (u, v) axes down to the
   * band the text really occupies, and derives `umin`/`umax`/`u0` from it.
   */
  private place(l: Lane): void {
    const sp = l.spec;
    const rad = sp.angle * Math.PI / 180;
    const dx = Math.cos(rad);
    const dy = Math.sin(rad);
    const nx = -dy;
    const ny = dx;
    const c = l.across;
    let ox = 0;
    let oy = 0;
    if (sp.angle === 0) {
      ox = 0;
      oy = c - (sp.top ? l.top : 0);
    } else if (sp.angle === -90) {
      ox = this.w - c;
      oy = this.h;
    } else {
      ox = this.w / 2 + c * nx;
      oy = this.h / 2 + c * ny;
    }
    l.ox = ox;
    l.oy = oy;
    l.dx = dx;
    l.dy = dy;
    l.nx = nx;
    l.ny = ny;

    const xs: number[] = [0, this.w, this.w, 0];
    const ys: number[] = [0, 0, this.h, this.h];
    let poly: number[] = [];
    for (let i = 0; i < 4; i++) {
      poly.push((xs[i] - ox) * dx + (ys[i] - oy) * dy, (xs[i] - ox) * nx + (ys[i] - oy) * ny);
    }
    poly = clipV(poly, l.top, true);
    poly = clipV(poly, l.bottom, false);
    if (poly.length === 0) {
      l.skip = true;
      return;
    }
    let umin = Number.MAX_VALUE;
    let umax = -Number.MAX_VALUE;
    for (let i = 0; i < poly.length / 2; i++) {
      umin = Math.min(umin, poly[i * 2]);
      umax = Math.max(umax, poly[i * 2]);
    }
    l.umin = umin;
    l.umax = umax;

    const s = sp.speed >= 0 ? 1 : -1;
    const e0 = l.ink0;
    const e1 = l.ink1;
    const lead0 = sp.join !== 0 ? Math.min(e0, 0) : e0;
    let u = 0;
    if (sp.roll !== 0) {
      u = px(sp.roll, this.ppu) - (s > 0 ? e1 : e0);
    } else if (sp.tail) {
      u = px(sp.trail, this.ppu) - (s > 0 ? e0 : e1) - s * px(sp.shift, this.ppu);
    } else if (s > 0) {
      u = umin - e1;
    } else {
      u = umax - lead0;
    }
    const rx = ox + u * dx;
    const ry = oy + u * dy;
    // Nearest integer corner of (rx, ry): the original snaps so glyph pens land
    // on whole pixels, and breaks ties on the across distance.
    let bx = Math.round(rx);
    let by = Math.round(ry);
    let bu = Math.abs((bx - ox) * dx + (by - oy) * dy - u);
    let bv = Math.abs((bx - ox) * nx + (by - oy) * ny);
    const fx = Math.floor(rx);
    const fy = Math.floor(ry);
    for (let k = 0; k < 4; k++) {
      const cx = fx + (k & 1);
      const cy = fy + (k >> 1);
      const au = Math.abs((cx - ox) * dx + (cy - oy) * dy - u);
      const av = Math.abs((cx - ox) * nx + (cy - oy) * ny);
      if (au < bu - 0.0001 || (Math.abs(au - bu) < 0.0001 && av < bv)) {
        bx = cx;
        by = cy;
        bu = au;
        bv = av;
      }
    }
    l.u0 = (bx - ox) * dx + (by - oy) * dy;
    l.vp = (bx - ox) * nx + (by - oy) * ny;
  }

  // ---- motion ------------------------------------------------------------

  private laneIn(l: Lane, now: number): boolean {
    if (l.skip || now < l.t0 || now >= l.out + Tok.motion_saverWhoosh) {
      return false;
    }
    if (l.spec.off > 0 && now >= this.sceneAt + l.spec.off * 1000) {
      return false;
    }
    return true;
  }

  private ease(p: number): number {
    const q = Math.min(1, Math.max(0, p));
    return 1 - (1 - q) * (1 - q) * (1 - q);
  }

  /** Distance travelled along the lane's own +u, in pixels. */
  private travel(l: Lane, now: number): number {
    const speed = Math.abs(px(l.spec.speed, this.ppu));
    let d = speed * Math.max(0, now - l.t0) / 1000;
    if (l.en && l.enDur > 0) {
      d += Math.abs(l.enShift) * this.ease((now - l.t0) / l.enDur);
    }
    return d;
  }

  // ---- paint -------------------------------------------------------------

  private fadePct(now: number): number {
    return Math.max(0, Math.min(1, this.fadeAt(now)));
  }

  private alphaOf(l: Lane, now: number, fade: number): number {
    let a = fade;
    const e = Math.max(0, now - l.t0);
    if (l.spec.fadeT > 0 && e < l.spec.fadeT) {
      a = Math.min(a, e / l.spec.fadeT);
    }
    const w = now - l.out;
    const whoosh = Math.max(1, l.spec.whoosh > 0 ? l.spec.whoosh : Tok.motion_saverWhoosh);
    if (w >= 0) {
      a = Math.min(a, Math.max(0, 1 - w / whoosh));
    }
    return Math.max(0, Math.min(255, Math.round(255 * a)));
  }

  draw(canvas: drawing.Canvas, now: number): void {
    const fade = this.fadePct(now);
    if (fade <= 0) {
      return;
    }
    if (this.mv.on) {
      canvas.save();
      canvas.clipRect({ left: 0, top: 0, right: this.w, bottom: this.h });
      this.mv.drawBackground(canvas, now, this.art, this.w, this.h, this.brush);
      this.drawMvLine(canvas, now, fade);
      canvas.restore();
      return;
    }
    if (this.ground.active()) {
      this.ground.draw(canvas, now, this.art, this.brush, fade, this.backdrop);
      return;
    }
    const brush = this.brush;
    canvas.save();
    canvas.clipRect({ left: 0, top: 0, right: this.w, bottom: this.h });
    this.paintBackdrop(canvas, fade);

    this.drawSet(canvas, this.lanes, now, fade);
    // SaverScenes.kt `begin(.., first)` keeps the outgoing scene alive for one
    // whoosh: the old lanes keep travelling and fade out under the new ones.
    if (this.prevLanes.length > 0) {
      const e = now - this.prevAt;
      if (e >= Tok.motion_saverWhoosh) {
        this.prevLanes = [];
      } else {
        this.drawSet(canvas, this.prevLanes, now, fade * (1 - Math.max(0, e) / Tok.motion_saverWhoosh));
      }
    }
    canvas.restore();
  }

  private drawSet(canvas: drawing.Canvas, lanes: Lane[], now: number, fade: number): void {
    for (let i = 0; i < lanes.length; i++) {
      const l = lanes[i];
      if (!this.laneIn(l, now)) {
        continue;
      }
      const alpha = this.alphaOf(l, now, fade);
      if (alpha <= 1) {
        continue;
      }
      if (l.spec.src === Src.Art) {
        this.drawArt(canvas, l, now, alpha);
        continue;
      }
      if (l.spec.src === Src.Time || l.spec.src2 === Src.Time) {
        const t = this.timeText();
        if (t !== l.ta || t !== l.tb) {
          this.layout(l);
          if (l.skip) {
            continue;
          }
        }
      }
      this.drawText(canvas, l, now, alpha);
    }
  }

  /** Where the pen sits at `now`: (u along the lane, v across it). */
  private pen(l: Lane, now: number): number[] {
    const s = l.spec.speed >= 0 ? 1 : -1;
    return [l.u0 + s * this.travel(l, now), l.vp];
  }

  private drawText(canvas: drawing.Canvas, l: Lane, now: number, alpha: number): void {
    const brush = this.brush;
    const p = this.pen(l, now);
    const s = l.spec.speed >= 0 ? 1 : -1;
    brush.setColor(WHITE);
    brush.setAlpha(alpha);
    canvas.save();
    canvas.translate(l.ox, l.oy);
    canvas.rotate(l.spec.angle, 0, 0);
    // SaverCopies.kt:59-89 (laneCopyRange): copies are indexed from zero and
    // only indices whose ink overlaps [umin, umax] are drawn; `count` caps the
    // run, which is how `pieces` shows exactly that many fragments.
    const per = l.period;
    let c0 = 0;
    let c1 = 0;
    if (per > 0) {
      const fwd = l.spec.speed >= 0;
      const lo = fwd ? p[0] + l.ink0 - l.umax : l.umin - p[0] - l.ink1;
      const hi = fwd ? p[0] + l.ink1 - l.umin : l.umax - p[0] - l.ink0;
      c0 = Math.max(0, Math.floor(lo / per));
      c1 = Math.max(c0, Math.min(Math.floor(hi / per) + 1, c0 + 64));
      if (l.count !== 0) {
        c1 = Math.min(c1, l.count - 1);
      }
    }
    canvas.attachBrush(brush);
    for (let c = c0; c <= c1; c++) {
      this.paintParts(canvas, l, p[0] - s * c * per, p[1]);
    }
    canvas.detachBrush();
    canvas.restore();
  }

  private paintParts(canvas: drawing.Canvas, l: Lane, u: number, v: number): void {
    // Per-glyph draw of the span-clipped run `t.g`, mirroring SaverPaint's
    // `laneCopyGlyphs` loop: each glyph outline is placed at its own pen offset
    // so a piece cut (span shrink) visibly drops the trailing glyphs.
    //
    // The brush is attached once per lane copy (drawText) and the canvas
    // translation accumulates glyph to glyph, so the hot path is one translate
    // and one drawPath per glyph instead of save/attach/detach/restore each.
    const gs = l.t.g;
    canvas.save();
    let px = 0;
    let py = 0;
    for (let k = 0; k < gs.length; k++) {
      const g = gs[k];
      if (g.box === null) {
        continue;
      }
      const path = GlyphFaces.path(g.face, g.size, g.gid);
      if (path === null) {
        continue;
      }
      const nx = u + g.ox;
      const ny = v + g.oy;
      canvas.translate(nx - px, ny - py);
      px = nx;
      py = ny;
      canvas.drawPath(path);
    }
    canvas.restore();
  }

  /** The MV style's current lyric line, drawn large over the cover wall. */
  private mvWordKey: string = '';
  private mvWord: Word = Word.none;

  /** The MV style's current lyric line, drawn large over the cover wall. */
  /**
   * Draw the standalone static-MV takeover over Now Playing (cover wall + the
   * current big lyric line). The caller keeps MV_STAGE activated for `'np'`.
   */
  drawMvOverlay(canvas: drawing.Canvas, now: number, art: image.PixelMap | null): void {
    this.mv.drawBackground(canvas, now, art, this.w, this.h, this.brush);
    this.drawMvLine(canvas, now, 1);
  }

  private drawMvLine(canvas: drawing.Canvas, now: number, fade: number): void {
    const v = this.mv.current(now);
    if (v.text.length === 0 || v.alpha <= 0) {
      return;
    }
    // SaverMv.kt / MvLay.kt: the chorus line is sized Tok.mvChorus and the
    // verse line Tok.mvLyric, both in design units through the same ppu as
    // every other saver face. The word is shaped once per text change and
    // drawn as one cached outline path, so the line does not re-shape or
    // issue per-glyph paths on every frame.
    const units = v.big ? Tok.mvChorus : Tok.mvLyric;
    const key = (v.big ? 'b' : 's') + '|' + v.text;
    if (key !== this.mvWordKey) {
      this.mvWordKey = key;
      this.mvWord = this.measure(units, Weight.Regular, v.text);
    }
    const wd = this.mvWord;
    if (wd.width <= 0 || !wd.inked) {
      return;
    }
    const yAt = this.h * (v.big ? Tok.mvBigY : Tok.mvSmallY);
    const fit = Math.min(1, (this.w * 0.9) / wd.width);
    const sc = v.scale * fit;
    const brush = this.brush;
    brush.setColor(WHITE);
    brush.setAlpha(Math.round(255 * v.alpha * fade));
    canvas.save();
    canvas.translate(this.w / 2, yAt);
    canvas.scale(sc, sc);
    drawWord(canvas, brush, wd, -wd.width / 2, 0);
    canvas.restore();
  }

  private drawArt(canvas: drawing.Canvas, l: Lane, now: number, alpha: number): void {
    const t = l.tile;
    if (t === null) {
      return;
    }
    // SaverPaint.saverLanes: tile lanes draw the cached raster of the lane's
    // tile at (px + r.x, py + r.y); a missing raster skips the lane.
    const r = this.lay.of(t, 0);
    if (r === null) {
      return;
    }
    const pm = r.pm !== null ? r.pm : r.art;
    if (pm === null) {
      return;
    }
    const p = this.pen(l, now);
    const brush = this.brush;
    brush.setAlpha(alpha);
    canvas.save();
    canvas.translate(l.ox, l.oy);
    canvas.rotate(l.spec.angle, 0, 0);
    canvas.attachBrush(brush);
    canvas.drawImageRect(pm, { left: p[0] + r.x, top: p[1] + r.y,
      right: p[0] + r.x + r.w, bottom: p[1] + r.y + r.h });
    canvas.detachBrush();
    canvas.restore();
  }

  // ---- rng ---------------------------------------------------------------

  private drawScene(other: boolean): SaverScene {
    const n = SaverScene.Q + 1;
    const r = this.randInt(0, n - 1);
    if (!other) {
      return r as SaverScene;
    }
    return (r >= this.scene ? (r + 1) % n : r) as SaverScene;
  }

  private randInt(lo: number, hi: number): number {
    this.seedState = (this.seedState * 1103515245 + 12345) & 0x7fffffff;
    const v = this.seedState / 0x7fffffff;
    return lo + Math.floor(v * (hi - lo + 1));
  }

  private rand(loMs: number, hiMs: number): number {
    return this.randInt(Math.round(loMs), Math.round(hiMs));
  }
}