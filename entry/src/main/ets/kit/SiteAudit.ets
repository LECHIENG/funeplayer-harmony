// M20: site-wide final audit — font metrics on the shared scale, every page
// transition kind starting and settling without NaN/out-of-range alpha, and
// the touch arbiter's tap / edge-swipe paths. Logged at startup as
// `site parity: n/n PASS`.

import { Tok } from '../gen/Tok';
import { BOARDS } from '../gen/TokBoard';
import {
  Metrics, Nav, Roles, Scale, px64, roleFont, rolePx, textPx,
} from './Fonts';
import { MoveEnds, MoveForms, MoveKind, PageMove, Part, Prop } from './motion/PageMove';
import { Arbiter, Swipes, Tap } from './touch/Arbiter';

export class SiteRow {
  name: string;
  ok: boolean;
  detail: string;

  constructor(name: string, ok: boolean, detail: string) {
    this.name = name;
    this.ok = ok;
    this.detail = detail;
  }
}

function near(a: number, b: number, eps: number = 0.001): boolean {
  return Math.abs(a - b) <= eps;
}

export function siteParity(): [SiteRow[], string] {
  const rows: SiteRow[] = [];

  // --- font metrics ------------------------------------------------------
  const scale = new Scale(1, 1, 360, 780, 780, 0, 1080, 2340, BOARDS[0], Nav.None,
    false, 0, false, false, false, 0, 0, null);
  const headerPx = rolePx(Roles.pageHeader, scale);
  const settingPx = rolePx(Roles.settingsItem, scale);
  rows.push(new SiteRow('font.minPx', headerPx >= scale.board.minTextPx && settingPx >= scale.board.minTextPx,
    `${headerPx}/${settingPx}`));
  const font = roleFont(Roles.pageHeader, scale);
  rows.push(new SiteRow('font.stem', font >= 0 && font <= 7, `${font}`));
  rows.push(new SiteRow('font.textPx.clamp', textPx(1, 1, 12) === 12, `${textPx(1, 1, 12)}`));
  rows.push(new SiteRow('font.px64.mono', px64(100, 65536) <= px64(101, 65536)
    && px64(100, 65536 * 2) >= px64(100, 65536), `${px64(100, 65536)}/${px64(100, 131072)}`));
  rows.push(new SiteRow('font.ascent', Metrics.ascent(16) > 0 && Metrics.descent(16) > 0,
    `${Metrics.ascent(16)}/${Metrics.descent(16)}`));
  rows.push(new SiteRow('font.capTop', Metrics.capTop(100, 16) < 100, `${Metrics.capTop(100, 16)}`));
  // Original ko: (height - ascent - descent) / 2 truncates toward zero; a
  // negative slack must not floor away an extra pixel (M20 fix).
  const slack = 30 - Metrics.ascent(30) - Metrics.descent(30);
  rows.push(new SiteRow('font.centered.trunc', slack < 0
    && Metrics.centered(10, 30, 30) === 10 + Math.trunc(slack / 2) + Metrics.ascent(30),
    `slack=${slack} c=${Metrics.centered(10, 30, 30)}`));
  rows.push(new SiteRow('font.role.lineHeight', Metrics.ascent(headerPx) + Metrics.descent(headerPx) > 0,
    `${Metrics.ascent(headerPx) + Metrics.descent(headerPx)}`));
  // The body/header roles are built through the shared role() helper, so their
  // case/tracking must agree with the token values.
  rows.push(new SiteRow('font.role.tracking', Roles.pageHeader.tracking === Tok.trackingHeader
    && Roles.settingsItem.tracking === Tok.tracking, `${Roles.pageHeader.tracking}`));

  // --- page transitions: every MoveKind starts, moves and settles ---------
  const kinds: MoveKind[] = [
    MoveKind.T2, MoveKind.T2n, MoveKind.T2w, MoveKind.T4h, MoveKind.T4n, MoveKind.T3,
    MoveKind.T4, MoveKind.T3m, MoveKind.T4m, MoveKind.T7, MoveKind.T8, MoveKind.T3c,
    MoveKind.T3a, MoveKind.T4a, MoveKind.T3z, MoveKind.T4z,
  ];
  let started = 0;
  let clean = 0;
  let detail = '';
  for (const k of kinds) {
    const move = new PageMove();
    const ends = new MoveEnds();
    const forms = MoveForms.board(BOARDS[0]);
    try {
      move.start(k, 0, ends, forms);
      const legs = move.legs.length;
      if (legs > 0) {
        started++;
      } else {
        detail += ` ${MoveKind[k]}:0legs`;
      }
      let ok = legs > 0;
      for (const leg of legs > 0 ? move.legs : []) {
        for (const t of [0, 42, 125, 434, 900, 2400]) {
          const v = move.at(leg.part, leg.prop, t);
          if (!isFinite(v)) {
            ok = false;
          }
          if (leg.prop === Prop.A && (v < -0.001 || v > 1.001)) {
            ok = false;
          }
        }
      }
      if (ok) {
        clean++;
      } else if (!detail.includes(`${MoveKind[k]}:`)) {
        detail += ` ${MoveKind[k]}:bad`;
      }
    } catch (e) {
      detail += ` ${MoveKind[k]}:throw`;
    }
  }
  rows.push(new SiteRow('motion.kinds.start', started === kinds.length, `${started}/${kinds.length}`));
  rows.push(new SiteRow('motion.kinds.clean', clean === kinds.length, `${clean}/${kinds.length}${detail}`));

  // --- gesture arbiter: tap and edge swipe ---------------------------------
  let taps = 0;
  const tap = new Tap();
  tap.onTap = (): void => {
    taps++;
  };
  const swipes = new Swipes();
  swipes.edges = true;
  swipes.acts = (_s: number): boolean => true;
  let swiped = 0;
  swipes.onSwipe = (_s: number, _edge: number): void => {
    swiped++;
  };
  const arb = new Arbiter(swipes, 1080, 2340, 3);
  arb.down(400, 800, 1000, tap, null);
  arb.up(400, 800, 1040, false);
  rows.push(new SiteRow('gesture.tap', taps === 1, `${taps}`));
  arb.down(8, 800, 2000, null, null);
  arb.move(360, 800, 2040);
  arb.up(360, 800, 2080, false);
  rows.push(new SiteRow('gesture.edge', swiped === 1, `${swiped}`));

  let ok = 0;
  let bad = '';
  for (const r of rows) {
    if (r.ok) {
      ok++;
    } else {
      bad += ` ${r.name}(${r.detail})`;
    }
  }
  const report = `${ok}/${rows.length}${bad.length === 0 ? ' PASS' : ' FAIL:' + bad}`;
  return [rows, report];
}