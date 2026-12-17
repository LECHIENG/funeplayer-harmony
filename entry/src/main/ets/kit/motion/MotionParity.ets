// M19: deterministic motion parity checklist — one row per audited behaviour
// (curves, sheets/panels/jump, pivot drag/spring, page transitions, press,
// list inertia). Values come from the original kit/tokens and kit/motion
// formulas; the device logs the result at startup (`motion parity: ...`).
//
// Pinch: the original source has no pinch/zoom gesture anywhere (fpsrc has no
// `pinch` symbol), so there is no original behaviour to port for it.

import { Tok } from '../../gen/Tok';
import { BOARDS } from '../../gen/TokBoard';
import { Curves } from './Curves';
import { Leg, PivotMotion, Press, jumpIn, jumpOut, panelIn, panelOut, pivotAt, sheetIn, sheetOut } from './Motion';
import {
  MoveEnds, MoveForms, MoveKind, PageMove, Part, Prop,
} from './PageMove';
import { Edge, Kind, Scroll, Velocity } from '../touch/Scroll';
import type { Track } from '../touch/Scroll';

export class ParityRow {
  name: string;
  ok: boolean;
  detail: string;

  constructor(name: string, ok: boolean, detail: string) {
    this.name = name;
    this.ok = ok;
    this.detail = detail;
  }
}

function near(a: number, b: number, eps: number = 0.01): boolean {
  return Math.abs(a - b) <= eps;
}

class ParityTrack implements Track {
  readonly canMove: boolean = true;
  moved: number = 0;

  by(delta: number): number {
    const used = delta;
    this.moved += used;
    return used;
  }

  atEnd(forward: boolean): boolean {
    return false;
  }
}

/** Runs every row and returns the human-readable report (also kept in rows). */
export function motionParity(): [ParityRow[], string] {
  const rows: ParityRow[] = [];

  // 1. Curves: endpoints, midpoints and finite difference monotonicity.
  rows.push(new ParityRow('curve.linear', near(Curves.linear.at(0.25), 0.25), `${Curves.linear.at(0.25)}`));
  rows.push(new ParityRow('curve.cubicOut', near(Curves.cubicOut.at(0.5), 0.875), `${Curves.cubicOut.at(0.5)}`));
  rows.push(new ParityRow('curve.smoothStep', near(Curves.smoothStep.at(0.5), 0.5), `${Curves.smoothStep.at(0.5)}`));
  rows.push(new ParityRow('curve.pop.ends', Curves.pop.at(0) === 0 && near(Curves.pop.at(1), 1),
    `${Curves.pop.at(0)}..${Curves.pop.at(1)}`));
  rows.push(new ParityRow('curve.quartOut', near(Curves.quartOut.at(0.5), 0.9375), `${Curves.quartOut.at(0.5)}`));
  rows.push(new ParityRow('curve.decel.ends', near(Curves.decel.at(0), 0) && near(Curves.decel.at(1), 1),
    `${Curves.decel.at(0)}..${Curves.decel.at(1)}`));

  // 2. Leg interpolation: delay, duration, end.
  const leg = new Leg(10, 110, 20, 80, Curves.linear);
  rows.push(new ParityRow('leg.hold', leg.at(19) === 10, `${leg.at(19)}`));
  rows.push(new ParityRow('leg.mid', near(leg.at(60), 60), `${leg.at(60)}`));
  rows.push(new ParityRow('leg.end', near(leg.at(200), 110), `${leg.at(200)}`));

  // 3. Overlay motion: sheet, panel and jump envelopes.
  const si = sheetIn(Tok.motion_sheet);
  const so = sheetOut(Tok.motion_sheet, sheetIn(0));
  rows.push(new ParityRow('sheet.in.settled', near(si.rise, 1) && near(si.alpha, 1) && near(si.scrim, 1),
    `${si.rise}/${si.alpha}/${si.scrim}`));
  rows.push(new ParityRow('sheet.out', near(so.rise, 0) && near(so.alpha, 0), `${so.rise}/${so.alpha}`));
  const piMs = Math.max(Tok.motion_panelInDelay + Tok.motion_panelIn,
    Tok.motion_panelFadeDelay + Tok.motion_panelFade);
  const poMs = Tok.motion_panelOutFade - Tok.motion_panelOutFadeLead;
  const pi = panelIn(piMs);
  const po = panelOut(poMs, panelIn(0));
  rows.push(new ParityRow('panel.in.settled', near(pi.dyU, 0) && near(pi.alpha, 1), `${pi.dyU}/${pi.alpha}`));
  rows.push(new ParityRow('panel.out', near(po.alpha, 0), `${po.alpha}`));
  const jiMs = Math.max(Tok.motion_jumpPageOut,
    Tok.motion_jumpInDelay + Math.max(Tok.motion_jumpRiseIn, Tok.motion_jumpIn));
  const joMs = Math.max(Tok.motion_jumpCloseIn, Tok.motion_jumpOut,
    Tok.motion_jumpPageInDelay + Tok.motion_jumpPageIn);
  const ji = jumpIn(jiMs);
  const jo = jumpOut(joMs, jumpIn(0));
  rows.push(new ParityRow('jump.in.settled', near(ji.dyU, 0) && near(ji.alpha, 1) && near(ji.page, 0),
    `${ji.dyU}/${ji.alpha}/${ji.page}`));
  rows.push(new ParityRow('jump.out', near(jo.alpha, 0) && near(jo.dyU, -Tok.motion_jumpCloseRise),
    `${jo.alpha}/${jo.dyU}`));

  // 4. Pivot strip drag and its expOut6 spring back.
  const pm = new PivotMotion();
  pm.begin(1000, 1);
  pm.drag(-120);
  const dragDx = pm.dx(1000, 1);
  pm.release(1010);
  const backMid = pm.dx(1010 + Math.floor(Tok.motion_pivotStrip / 2), 1);
  const backEnd = pm.dx(1010 + Tok.motion_pivotStrip + 1, 1);
  rows.push(new ParityRow('pivot.drag', dragDx === -120 && pm.dragging === false, `${dragDx}`));
  rows.push(new ParityRow('pivot.spring.back', backMid !== 0 && backEnd === 0, `${backMid}->${backEnd}`));
  const pa0 = pivotAt(0, 1);
  const paOut = pivotAt(Tok.motion_pivotOut + Tok.motion_pivotRows, 1);
  const paMid = pivotAt(Tok.motion_pivotOut / 2, 1);
  rows.push(new ParityRow('pivot.pan', paMid.rowsIn === false && paMid.rowsDx < 0
    && near(paMid.rowsAlpha, 0.5, 0.02) && paOut.rowsIn === true && paOut.rowsAlpha === 1,
    `${paMid.rowsDx}/${paMid.rowsAlpha}/${paOut.rowsIn}`));
  rows.push(new ParityRow('pivot.rows.in', paOut.rowsAlpha === 1 && paOut.rowsIn === true, `${paOut.rowsAlpha}`));

  // 5. Page transitions (push T3): start -> mid -> reverse -> end.
  const move = new PageMove();
  const ends = new MoveEnds();
  const forms = MoveForms.board(BOARDS[0]);
  move.start(MoveKind.T3, 0, ends, forms);
  const h0 = move.at(Part.Header, Prop.A, 0);
  const hMid = move.at(Part.Leave, Prop.A, Tok.motion_leave / 2);
  const aStart = move.at(Part.Leave, Prop.A, 0);
  move.reverse(Tok.motion_headerDelay + Tok.motion_header / 2);
  const hBackEnd = move.at(Part.Header, Prop.A, Tok.motion_headerDelay + Tok.motion_header + 5000);
  rows.push(new ParityRow('page.t3.start', h0 === 0, `${h0}`));
  rows.push(new ParityRow('page.t3.moving', hMid > 0 && hMid < 1, `${hMid}`));
  rows.push(new ParityRow('page.t3.reverse', near(hBackEnd, 0), `${hBackEnd}`));
  rows.push(new ParityRow('page.t3.leave.alpha', aStart === 1, `${aStart}`));

  // 6. Press: down scales, tap releases back, rest becomes true.
  const press = new Press();
  press.down(1000);
  const pressedScale = press.scale(1040);
  press.keyUp(1060);
  const restAfter = press.rest(4000);
  rows.push(new ParityRow('press.down', pressedScale < 1 && pressedScale > 0.9, `${pressedScale}`));
  rows.push(new ParityRow('press.rest', restAfter, `${restAfter}`));

  // 7. List inertia: Velocity estimate, drag moves track, fling decays by retention.
  const vel = new Velocity(Tok.motion_flingWindow);
  vel.add(0, 0);
  vel.add(16, 32);
  vel.add(32, 64);
  const speed = vel.perS();
  rows.push(new ParityRow('fling.velocity', near(speed, 2000, 100), `${speed}`));
  const track = new ParityTrack();
  const scroll = new Scroll(Kind.List, 3, 3, 3, track, Edge.Follow);
  scroll.begin(0);
  scroll.drag(40, 0);
  const movedWhileDrag = track.moved;
  scroll.release(16, 1000);
  const flinging = scroll.flinging;
  let t = 16;
  for (let i = 0; i < 8; i++) {
    t += Tok.motion_flingTick;
    scroll.step(t);
  }
  rows.push(new ParityRow('fling.drag', near(movedWhileDrag, -40, 0.01), `${movedWhileDrag}`));
  rows.push(new ParityRow('fling.coast', flinging && Math.abs(track.moved) > Math.abs(movedWhileDrag)
    && Math.abs(scroll.v) < 1000, `moved=${track.moved} v=${scroll.v}`));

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