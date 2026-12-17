// Ported 1:1 from kit/kit/.../stack/PageStack.kt (GPL-3.0-or-later).
//
// The page stack is the navigation state machine: what is on screen, what is
// leaving, what is arriving, and which overlay is on top. Every call that
// changes it is *asked* rather than done: `push` / `pop` / `back` / `open` /
// `close` queue a closure in `asks`, and `frame(now)` drains the queue in order.
// That is why a push during an exit does not corrupt anything — it waits for
// the exit to land.
//
// Three details carry most of the behaviour and are easy to get wrong:
//
//   * `swap` happens at `move.swapAt`, not at the end: the page list changes
//     mid-transition, which is what lets the incoming page draw while the
//     outgoing one is still fading.
//   * `seq` is bumped by every turn and by every cut; a `Held` records the seq
//     it was armed under, so a hold that spans a turn is recognised as stale and
//     turns into a plain touch instead of a back.
//   * a play open (`pushOpen`) shuts the input gate (`gate.hold()`) while it
//     waits, so the tap that opened it cannot also reach the page underneath.
//
// The `@Composable PageStackClock` at the tail of the original is a frame pump,
// not state: it calls `frame(now)` on every frame while the stack is moving and
// sleeps until `wakeAt()` otherwise. The host drives `frame` itself, which is
// exactly what the composable does.

import { Tok } from '../../gen/Tok';
import { arriveGroup, MorphKind, MoveEnds, MoveForms, MoveKind, MoveLeg, npInGroup,
  npLeaveGroup, PageMove, Part, PartSet, Prop } from '../motion/PageMove';
import { OverKind, Overlay } from '../motion/Motion';
import { Curves } from '../motion/Curves';
import { GestureEdge } from '../touch/Gesture';
import { InputGate } from './InputGate';
import type { GateHost } from './InputGate';
import { Held, LATCH_DONE, LATCH_FAIL, LATCH_NONE, OpenForm, PlayOpen, PlayOpenState } from './PlayOpen';
import { hilog } from '@kit.PerformanceAnalysisKit';

const STACK_DOMAIN: number = 0x0F0E;
const STACK_TAG: string = 'FuneShell';
/** `stack split` probe budget: the push tick is rare, 24 lines outlive any session. */
const STACK_SPLIT_FRAMES = 24;

/** `Phase`: where the stack is in the push/pop cycle. */
export enum Phase {
  Rest,
  Exit,
  Enter,
}

/** `PageKind`: what kind of page a page is, for the content form. */
export enum PageKind {
  Grid,
  Hub,
  Plain,
}

/** `Turn`: one transition, as the machine records it. */
export class Turn<P> {
  readonly kind: MoveKind;
  readonly from: P | null;
  readonly to: P | null;
  readonly popping: boolean;
  readonly retarget: boolean;
  readonly at: number;
  readonly row: number;
  readonly album: number;
  readonly morph: boolean;
  readonly keep: P | null;
  readonly rowWord: string | null;

  constructor(kind: MoveKind, from: P | null, to: P | null, popping: boolean,
    retarget: boolean = false, at: number = 0, row: number = -1, album: number = -1,
    morph: boolean = true, keep: P | null = null, rowWord: string | null = null) {
    this.kind = kind;
    this.from = from;
    this.to = to;
    this.popping = popping;
    this.retarget = retarget;
    this.at = at;
    this.row = row;
    this.album = album;
    this.morph = morph;
    this.keep = keep;
    this.rowWord = rowWord;
  }
}

/** `Kept`: the row a page was pushed from, so a pop can put it back. */
class Kept<P> {
  readonly page: P;
  readonly row: number;
  readonly word: string | null;

  constructor(page: P, row: number, word: string | null) {
    this.page = page;
    this.row = row;
    this.word = word;
  }
}

/** `Removal`: a queued erase, with what to do after it. */
class Removal<P> {
  readonly page: P;
  readonly still: boolean;
  readonly popKind: (t: Turn<P>) => MoveKind;
  readonly after: () => void;

  constructor(page: P, still: boolean, popKind: (t: Turn<P>) => MoveKind, after: () => void) {
    this.page = page;
    this.still = still;
    this.popKind = popKind;
    this.after = after;
  }
}

/** `PageStack`: the navigation state machine. */
export class PageStack<P> {
  forms: MoveForms;
  private readonly kindOf: (p: P) => PageKind;
  private readonly pageBack: (p: P, now: number) => boolean;
  private readonly retargets: (p: P) => boolean;
  readonly move: PageMove;
  private readonly enter: (p: P) => void;
  private readonly drop_: (p: P) => void;
  private readonly started: (t: Turn<P>) => void;
  private readonly starting: (t: Turn<P>) => void;
  private readonly swapped: (p: P, now: number) => void;
  private readonly closing: (o: Overlay, now: number) => void;
  private readonly dropped: (p: P, now: number) => void;
  private readonly legs: (t: Turn<P>) => void;
  private readonly ready: (p: P) => boolean;
  private readonly isNp: (p: P) => boolean;
  readonly gate: InputGate | null;
  private readonly albumOf: (p: P) => number;
  private readonly found: (p: P) => boolean;
  private readonly ends: (t: Turn<P>) => MoveEnds;

  readonly pages: P[] = [];
  private pushRows: (Kept<P> | null)[] = [];
  private armedRow: number = -1;

  private phase_: Phase = Phase.Rest;
  private turn_: Turn<P> | null = null;
  private overlay_: Overlay | null = null;
  private opening: Overlay | null = null;
  private ending: Overlay | null = null;
  private onOpenRuns: boolean = false;
  private clock_: number = 0;
  private asked_: number = 0;
  private jumpSettled_: boolean = false;
  private hideFocus_: boolean = false;
  private covered_: boolean = false;
  private snap_: number = 0;
  private backs_: number = 0;
  private backing_: boolean = false;
  private entries_: number = 0;

  private held_: Held | null = null;
  private devicePop: boolean = false;

  private asks: ((now: number) => void)[] = [];
  /** `stack split` probe: how many of its lines the frame already printed. */
  private splitProbe: number = 0;
  private moveEnds: MoveEnds = new MoveEnds();
  private seq: number = 0;
  private openSeq: number = -1;
  private handedOff: boolean = false;
  private cutSeq: number = -1;
  private swapHeld: boolean = false;
  private waiting: boolean = false;
  private landAt: number = -1;
  private gone: P[] = [];
  private opened: PlayOpen | null = null;
  private pending: number = 0;
  private replayDue: boolean = false;
  private cutOwed: boolean = false;
  private leaveOwed: ((p: P) => boolean) | null = null;
  private leaveOwedKind: ((t: Turn<P>) => MoveKind) | null = null;
  private removeOwed: Removal<P>[] = [];
  private pushOwed: PushOwed<P>[] = [];

  constructor(forms: MoveForms, kindOf: (p: P) => PageKind,
    pageBack: (p: P, now: number) => boolean, retargets: (p: P) => boolean,
    move: PageMove, enter: (p: P) => void, drop: (p: P) => void,
    started: (t: Turn<P>) => void, starting: (t: Turn<P>) => void,
    swapped: (p: P, now: number) => void, closing: (o: Overlay, now: number) => void,
    dropped: (p: P, now: number) => void, legs: (t: Turn<P>) => void,
    ready: (p: P) => boolean, isNp: (p: P) => boolean, gate: InputGate | null,
    albumOf: (p: P) => number, found: (p: P) => boolean, ends: (t: Turn<P>) => MoveEnds) {
    this.forms = forms;
    this.kindOf = kindOf;
    this.pageBack = pageBack;
    this.retargets = retargets;
    this.move = move;
    this.enter = enter;
    this.drop_ = drop;
    this.started = started;
    this.starting = starting;
    this.swapped = swapped;
    this.closing = closing;
    this.dropped = dropped;
    this.legs = legs;
    this.ready = ready;
    this.isNp = isNp;
    this.gate = gate;
    this.albumOf = albumOf;
    this.found = found;
    this.ends = ends;
    if (gate !== null) {
      gate.host = new HostOf(this);
    }
  }

  // ------------------------------------------------------------ observables

  get phase(): Phase {
    return this.phase_;
  }

  get turn(): Turn<P> | null {
    return this.turn_;
  }

  get overlay(): Overlay | null {
    return this.overlay_;
  }

  get clock(): number {
    return this.clock_;
  }

  get asked(): number {
    return this.asked_;
  }

  get jumpSettled(): boolean {
    return this.jumpSettled_;
  }

  get hideFocus(): boolean {
    return this.hideFocus_;
  }

  get covered(): boolean {
    return this.covered_;
  }

  get snap(): number {
    return this.snap_;
  }

  get backs(): number {
    return this.backs_;
  }

  get backing(): boolean {
    return this.backing_;
  }

  get entries(): number {
    return this.entries_;
  }

  set entries(v: number) {
    this.entries_ = v;
  }

  get held(): Held | null {
    return this.held_;
  }

  get top(): P | null {
    return this.pages.length > 0 ? this.pages[this.pages.length - 1] : null;
  }

  get focusShown(): boolean {
    return !this.hideFocus_ && !this.covered_;
  }

  private get under(): P | null {
    const i = this.pages.length - 2;
    return i >= 0 ? this.pages[i] : null;
  }

  get moving(): boolean {
    if (this.phase_ !== Phase.Rest) {
      return true;
    }
    if (this.asks.length > 0) {
      return true;
    }
    const o = this.overlay_;
    return o !== null && (o.closing || o.moving(this.clock_));
  }

  get taken(): boolean {
    return this.overlay_ !== null || this.opening !== null;
  }

  holds(o: Overlay): boolean {
    return this.opening === o;
  }

  get canBack(): boolean {
    return this.pages.length > 0 || this.taken || this.pending > 0 || this.phase_ !== Phase.Rest;
  }

  get armed(): boolean {
    const h = this.opened;
    return h !== null && (h.state === PlayOpenState.Armed || h.state === PlayOpenState.Released);
  }

  /** `due`: a replay is owed. */
  get due(): boolean {
    return this.replayDue;
  }

  get replaying(): boolean {
    return this.replayDue || (this.gate !== null && this.gate.queued);
  }

  /** `wakeAt`: when the frame pump has something to do next. */
  wakeAt(): number | null {
    const o = this.overlay_;
    return o === null ? null : o.wakeAt(this.clock_);
  }

  heldTap(downAt: number): boolean {
    return this.gate !== null && this.gate.tapped(downAt);
  }

  // ---------------------------------------------------- gate-facing accessors
  //
  // `GateHost` is a separate class upstream (an anonymous object inside the
  // stack's `init`), so it can read the stack's private state. Two classes here
  // cannot, so these four reads and three calls are exposed instead. Each one is
  // exactly the private member it names; nothing is computed.

  /** `opened != null`. */
  gateArmed(): boolean {
    return this.opened !== null;
  }

  /** `pending`. */
  gatePending(): number {
    return this.pending;
  }

  /** `overlay`. */
  gateOverlay(): Overlay | null {
    return this.overlay_;
  }

  /** `npCut()`. */
  gateCut(): void {
    this.npCut();
  }

  /** `backKey()`. */
  gateBack(): void {
    this.backKey();
  }

  /** `carryLand()`. */
  gateLand(): void {
    this.carryLand();
  }

  // ----------------------------------------------------------------- asking

  private ask(a: (now: number) => void): void {
    this.asks.push(a);
    this.asked_++;
  }

  private askEnded(ended: Overlay | null, a: (now: number) => void): void {
    if (ended !== null) {
      this.ending = ended;
    }
    this.ask(a);
  }

  // -------------------------------------------------------------- page moves

  /** `push`: a new page on top, once the stack is at rest. */
  push(page: P, kind: MoveKind, row: number = -1, album: number = -1): void {
    const r = this.armedFor(kind, row);
    this.ask((now: number): void => {
      if (this.phase_ !== Phase.Rest || this.overlay_ !== null) {
        return;
      }
      this.start(new Turn<P>(kind, this.top, page, false, false, 0, r, album), now, false);
    });
  }

  /** `cutPush`: dismiss the overlay and push, in one frame. */
  cutPush(page: P, kind: MoveKind, row: number = -1, album: number = -1): void {
    const o = this.overlay_ !== null ? this.overlay_ : this.opening;
    const r = this.armedFor(kind, row);
    this.ask((now: number): void => {
      if (o === null || this.overlay_ !== o || !this.cuttable(o, now)) {
        return;
      }
      o.drop();
      this.dropOverlay(false);
      this.start(new Turn<P>(kind, this.top, page, false, false, 0, r, album), now, false);
    });
  }

  /** `fromRow`: the row a `T3` push came from, without threading it through. */
  fromRow<T>(row: number, block: () => T): T {
    this.armedRow = row;
    try {
      return block();
    } finally {
      this.armedRow = -1;
    }
  }

  private armedFor(kind: MoveKind, row: number): number {
    return row < 0 && kind === MoveKind.T3 ? this.armedRow : row;
  }

  /** `cut`: dismiss the overlay, once it is settled. */
  cut(): void {
    const o = this.overlay_ !== null ? this.overlay_ : this.opening;
    this.ask((now: number): void => {
      if (o === null || this.overlay_ !== o || !this.cuttable(o, now)) {
        return;
      }
      o.drop();
      this.dropOverlay(false);
    });
  }

  /**
   * `cutPick`: dismiss a settled overlay immediately and still deliver the pick
   * to the page behind (`dropped`), skipping the close animation's ghost frame.
   */
  cutPick(): void {
    const o = this.overlay_ !== null ? this.overlay_ : this.opening;
    this.ask((now: number): void => {
      if (o === null || this.overlay_ !== o || !this.cuttable(o, now)) {
        return;
      }
      o.drop();
      this.dropOverlay(true);
    });
  }

  private cuttable(o: Overlay | null, now: number): boolean {
    if (o === null) {
      return false;
    }
    if (o.kind !== OverKind.Sheet && o.kind !== OverKind.Jump && o.hudOf === null) {
      return false;
    }
    if (o.hudOf === null && (o.closing || o.moving(now))) {
      return false;
    }
    if (this.phase_ !== Phase.Rest) {
      return false;
    }
    return this.pending === 0;
  }

  /** `pop`: one page off the top. */
  pop(kind: MoveKind, album: number = -1): void {
    this.ask((now: number): void => {
      this.armedLand(now, true);
      if (this.phase_ !== Phase.Rest) {
        this.land(now);
      }
      if (this.pages.length === 0) {
        return;
      }
      this.start(new Turn<P>(kind, this.top, this.under, true, false, 0, -1, album), now, false);
    });
  }

  /** `entry`: the entry counter a page's key is made from. */
  entry(): number {
    // Kotlin's `entries++` is post-increment: the caller gets the value from
    // before the bump, which is what makes two pages pushed in the same frame
    // get distinct keys.
    const n = this.entries_;
    this.entries_++;
    return n;
  }

  // ---------------------------------------------------------------- overlays

  /** `open`: put an overlay on top, once the page transition has landed. */
  open(o: Overlay, hides: boolean = o.kind === OverKind.Dlg || o.kind === OverKind.Keyboard,
    covers: boolean = o.kind === OverKind.Sheet || o.kind === OverKind.Dlg || o.kind === OverKind.Keyboard,
    onOpen: (now: number) => void = (now: number): void => {
    }): boolean {
    if (this.overlay_ === null && this.opening !== null) {
      return false;
    }
    const up = this.overlay_;
    const noted = up !== null && this.ending === up;
    if (noted) {
      this.ending = null;
    }
    if (up === null || noted || (this.opening === null && up.hudOf === null && up.closing)) {
      this.opening = o;
    }
    this.ask((now: number): void => {
      this.armedLand(now, true);
      if (this.phase_ !== Phase.Rest) {
        this.land(now);
      }
      this.landOverlay(now, false, false);
      if (this.opening === o) {
        this.opening = null;
      }
      if (this.overlay_ !== null) {
        return;
      }
      o.open(now);
      this.overlay_ = o;
      this.seq++;
      this.openSeq = this.seq;
      if (this.handedOff) {
        this.handedOff = false;
        if (o.back === null) {
          o.back = (): boolean => true;
        }
      }
      this.snapshot(hides, covers);
      this.onOpenRuns = true;
      try {
        onOpen(now);
      } finally {
        this.onOpenRuns = false;
      }
    });
    return true;
  }

  /** `close`: dismiss the overlay with its own out animation. */
  close(): void {
    const o = this.overlay_ !== null ? this.overlay_ : this.opening;
    const ended = this.overlay_ !== null && this.overlay_.hudOf === null ? this.overlay_ : null;
    this.askEnded(ended, (now: number): void => {
      if (o !== null && this.overlay_ === o) {
        this.closeOverlay(o, now);
      }
    });
  }

  /** `accept`: the overlay was confirmed — snap, then close. */
  accept(): void {
    const o = this.overlay_ !== null ? this.overlay_ : this.opening;
    const ended = this.overlay_ !== null && this.overlay_.hudOf === null ? this.overlay_ : null;
    this.askEnded(ended, (now: number): void => {
      if (o === null || this.overlay_ !== o) {
        return;
      }
      this.snapshot(false, true);
      this.closeOverlay(o, now);
    });
  }

  /** `pick`: the overlay changed what is behind it. */
  pick(): void {
    this.ask((now: number): void => {
      if (this.overlay_ !== null) {
        this.snapshot(false, true);
      }
    });
  }

  /** `leave`: pop every page the predicate names, at rest. */
  leave(leaves: (p: P) => boolean, popKind: (t: Turn<P>) => MoveKind): void {
    this.ask((now: number): void => {
      const was = this.leaveOwed;
      this.leaveOwed = was === null ? leaves : (p: P): boolean => was(p) || leaves(p);
      this.leaveOwedKind = popKind;
    });
  }

  /** `cutOverlay`: drop one specific overlay. */
  cutOverlay(only: Overlay, closes: boolean = true, after: () => void = (): void => {
  }): void {
    const ended = only === this.overlay_ ? only : null;
    this.askEnded(ended, (now: number): void => {
      if (this.overlay_ !== only) {
        return;
      }
      if (closes && !only.closing) {
        this.closing(only, now);
      }
      only.drop();
      this.dropOverlay(closes);
      if (!closes) {
        this.handedOff = true;
      }
      after();
    });
  }

  private leaveNow(leaves: (p: P) => boolean, popKind: (t: Turn<P>) => MoveKind, now: number): void {
    this.leaveOwed = null;
    const goneIdx: number[] = [];
    for (let i = this.pages.length - 2; i >= 0; i--) {
      if (leaves(this.pages[i])) {
        goneIdx.push(i);
      }
    }
    const page = this.top;
    const pops = page !== null && leaves(page);
    if (goneIdx.length === 0 && !pops) {
      return;
    }
    this.seq++;
    this.cutSeq = this.seq;
    for (const i of goneIdx) {
      this.erase(i);
    }
    if (!pops || page === null) {
      return;
    }
    const t = new Turn<P>(MoveKind.None, page, this.under, true);
    this.start(new Turn<P>(popKind(t), t.from, t.to, true), now, false);
  }

  /** `remove`: erase a page, or pop it if it is on top. */
  remove(page: P, still: boolean, popKind: (t: Turn<P>) => MoveKind, after: () => void = (): void => {
  }): void {
    this.ask((now: number): void => {
      this.removeOwed.push(new Removal<P>(page, still, popKind, after));
    });
  }

  /** `pushAtRest`: push once everything has settled. */
  pushAtRest(page: P, kind: MoveKind, ok: () => boolean = (): boolean => true): void {
    this.ask((now: number): void => {
      this.pushOwed.push(new PushOwed<P>(page, kind, ok));
    });
  }

  private removeNow(page: P, still: boolean, popKind: (t: Turn<P>) => MoveKind, now: number): void {
    const i = this.pages.lastIndexOf(page);
    if (i < 0) {
      return;
    }
    if (i < this.pages.length - 1 || still || this.taken) {
      this.seq++;
      this.cutSeq = this.seq;
      this.erase(i);
      if (i < this.pages.length) {
        return;
      }
      this.snapshot(this.hideFocus_, this.covered_);
      const t = this.top;
      if (!this.taken && t !== null) {
        this.dropped(t, now);
      }
      return;
    }
    const t = new Turn<P>(MoveKind.None, page, this.under, true);
    this.start(new Turn<P>(popKind(t), t.from, t.to, true), now, false);
  }

  private erase(i: number): void {
    const page = this.pages.splice(i, 1)[0];
    if (i < this.pushRows.length) {
      this.pushRows.splice(i, 1);
    }
    if (i < this.pushRows.length) {
      this.pushRows[i] = null;
    }
    this.drop_(page);
  }

  /** `swapMenu`: refill the open sheet in place. */
  swapMenu(only: Overlay | null, rise: boolean, swap: (now: number) => void): void {
    this.ask((now: number): void => {
      const o = this.overlay_;
      if (o === null || o.kind !== OverKind.Sheet) {
        return;
      }
      if (only !== null && (o !== only || o.closing)) {
        return;
      }
      swap(now);
      o.open(now);
      if (!rise) {
        this.openSeq = -1;
      }
    });
  }

  private snapshot(hide: boolean, covers: boolean): void {
    this.hideFocus_ = hide;
    this.covered_ = covers;
    this.snap_++;
  }

  private closeOverlay(o: Overlay, now: number): void {
    const settled = !o.closing && !o.moving(now);
    const was = o.closing;
    o.close(now);
    if (!was) {
      this.closing(o, now);
    }
    if (settled && o.kind === OverKind.Dlg) {
      this.snapshot(false, false);
    }
  }

  private dropOverlay(show: boolean = true): void {
    const was = this.overlay_;
    if (was !== null) {
      was.moved();
    }
    this.overlay_ = null;
    this.hideFocus_ = false;
    this.covered_ = false;
    if (show && was !== null && was.hudOf === null) {
      const t = this.top;
      if (t !== null) {
        this.dropped(t, this.clock_);
      }
    }
  }

  // ------------------------------------------------------------------- back

  /** `back`: the back gesture or key. */
  back(popKind: (t: Turn<P>) => MoveKind): void {
    this.backOf(false, popKind);
  }

  backOf(device: boolean, popKind: (t: Turn<P>) => MoveKind): void {
    this.backs_++;
    this.ask((now: number): void => {
      this.backNow(now, device, popKind);
    });
  }

  backed(): void {
    this.backs_++;
  }

  /** `gesture`: the predictive-back drag is in progress. */
  gesture(on: boolean): void {
    this.backing_ = on;
  }

  /** `edgeBack`: a swipe from the screen edge. */
  edgeBack(popKind: (t: Turn<P>) => MoveKind): void {
    this.backs_++;
    const o = this.overlay_;
    this.ask((now: number): void => {
      if (this.overlay_ !== o) {
        return;
      }
      if (o === null) {
        this.backNow(now, false, popKind);
      } else {
        this.overlayBack(o, now, popKind);
      }
    });
  }

  private overlayBack(o: Overlay, now: number, popKind: (t: Turn<P>) => MoveKind): void {
    if (o.kind !== OverKind.Sheet && o.kind !== OverKind.Dlg && o.kind !== OverKind.Jump) {
      return;
    }
    if (o.closing || o.moving(now)) {
      return;
    }
    if (o.back !== null && o.back()) {
      return;
    }
    this.backNow(now, false, popKind);
  }

  private backNow(now: number, device: boolean, popKind: (t: Turn<P>) => MoveKind): void {
    if (this.opened !== null) {
      if (this.gate !== null) {
        this.gate.drop();
      }
      this.refuse(now);
      this.devicePop = device;
      return;
    }
    const o = this.overlay_;
    if (o !== null && !o.closing && o.moving(now)) {
      this.closeOverlay(o, now);
    } else if (o === null && this.reversible()) {
      this.reverse(now);
    } else if (o === null && this.retargetable()) {
      this.retarget(now, popKind);
    } else if (device && (this.phase_ !== Phase.Rest || (o !== null && o.closing))) {
      // A device back during a transition is swallowed.
    } else {
      this.landBack(now, popKind);
    }
    this.devicePop = device;
  }

  private landBack(now: number, popKind: (t: Turn<P>) => MoveKind): void {
    this.landOverlay(now, true, true);
    if (this.phase_ !== Phase.Rest) {
      this.land(now);
    }
    const open = this.overlay_;
    const page = this.top;
    if (open !== null) {
      this.closeOverlay(open, now);
    } else if (page !== null && !this.pageBack(page, now)) {
      while (this.pages.length > 1 && !this.found(this.pages[this.pages.length - 2])) {
        this.erase(this.pages.length - 2);
      }
      const t = new Turn<P>(MoveKind.None, page, this.under, true);
      this.start(new Turn<P>(popKind(t), t.from, t.to, true), now, false);
    }
  }

  // ------------------------------------------------------------------- hold

  /** `hold`: arm a press the stack will watch for a hold. */
  hold(now: number, target: boolean, band: GestureEdge): boolean {
    const t = this.turn_;
    const pop = this.phase_ === Phase.Exit && t !== null && t.popping && this.overlay_ === null;
    let starts: boolean;
    if (pop) {
      starts = target;
    } else {
      starts = this.holdReversible(now) && (target || band !== GestureEdge.None);
    }
    this.held_ = starts ? new Held(now, target, band, this.seq, pop && this.devicePop) : null;
    return starts;
  }

  /** `heldBack`: the hold resolved into a back. */
  heldBack(popKind: (t: Turn<P>) => MoveKind): void {
    const h = this.held_;
    this.held_ = null;
    this.ask((now: number): void => {
      this.heldBackNow(h, now, popKind);
    });
  }

  private heldBackNow(h: Held | null, now: number, popKind: (t: Turn<P>) => MoveKind): void {
    const o = this.overlay_;
    if (this.opened !== null) {
      if (this.gate !== null) {
        this.gate.drop();
      }
      this.refuse(now);
    } else if (h !== null && h.seq <= this.cutSeq) {
      this.touchNow(now);
    } else if (h !== null && h.seq === this.seq && this.holdReversible(now) && o !== null) {
      this.closeOverlay(o, now);
    } else if (h !== null && h.seq === this.seq && this.holdReversible(now)) {
      this.reverse(now);
    } else if (h !== null && h.dev) {
      this.touchNow(now);
    } else if (o !== null) {
      this.overlayBack(o, now, popKind);
    } else {
      this.landBack(now, popKind);
    }
  }

  private holdReversible(now: number): boolean {
    const o = this.overlay_;
    if (o !== null) {
      return o.hudOf === null && !o.closing && o.moving(now) && this.openSeq === this.seq;
    }
    return this.reversible();
  }

  private moveHeld(at: number): boolean {
    const h = this.held_;
    if (h === null) {
      return false;
    }
    if (!h.target || !this.reversible()) {
      return false;
    }
    return h.at < this.move.swapAt && at < this.move.swapAt + Tok.input_keyHoldMs;
  }

  /** `home`: pop everything. */
  home(kind: MoveKind): void {
    this.homeOf((): MoveKind => kind);
  }

  homeOf(popKind: (t: Turn<P>) => MoveKind): void {
    const ended = this.overlay_;
    this.askEnded(ended, (now: number): void => {
      this.armedLand(now, false);
      if (this.overlay_ !== null) {
        this.overlay_.drop();
      }
      this.dropOverlay(true);
      if (this.phase_ !== Phase.Rest) {
        this.land(now);
      }
      if (this.pages.length === 0) {
        return;
      }
      const t = new Turn<P>(MoveKind.None, this.top, null, true);
      this.start(new Turn<P>(popKind(t), t.from, null, true, false, 0, -1, -1, false), now, false);
    });
  }

  /** `reset`: replace the whole page list. */
  reset(to: P[]): void {
    const ended = this.overlay_;
    this.askEnded(ended, (now: number): void => {
      this.armedLand(now, false);
      if (this.overlay_ !== null) {
        this.overlay_.drop();
      }
      this.dropOverlay(true);
      if (this.phase_ !== Phase.Rest) {
        this.land(now);
      }
      this.seq++;
      this.cutSeq = this.seq;
      const was = this.pages.slice();
      for (const p of to) {
        if (was.indexOf(p) < 0) {
          this.enter(p);
        }
      }
      this.pages.length = 0;
      for (const p of to) {
        this.pages.push(p);
      }
      while (this.pushRows.length > this.pages.length) {
        this.pushRows.splice(this.pushRows.length - 1, 1);
      }
      for (const p of was) {
        if (to.indexOf(p) < 0) {
          this.drop_(p);
        }
      }
    });
  }

  // ------------------------------------------------------------------ touch

  /** `touch`: a plain tap landed; land whatever is moving. */
  touch(): void {
    this.held_ = null;
    this.ask((now: number): void => {
      this.touchNow(now);
    });
  }

  /** `touchDown`: the finger went down, which lands a moving overlay. */
  touchDown(): void {
    this.held_ = null;
    const o = this.overlay_;
    if (o !== null && o.hudOf === null && !o.closing && o.moving(this.clock_)) {
      this.landOverlay(this.clock_, true, true);
    }
    this.ask((now: number): void => {
      const o2 = this.overlay_;
      if (o2 === null || !(o2.closing || o2.moving(now))) {
        this.touchNow(now);
      }
    });
  }

  /** `carryLand`: the gate handed a carried gesture back. */
  carryLand(): void {
    this.held_ = null;
    const c = this.overlay_ !== null && this.overlay_.closing ? this.overlay_ : null;
    this.ask((now: number): void => {
      const o = this.overlay_;
      if (o === null || !(o.closing || o.moving(now)) || (o === c && o.closing)) {
        this.touchNow(now);
      }
      this.replayDue = true;
    });
  }

  /** `heldReplay`: the gate kept the events; replay them after landing. */
  heldReplay(downAt: number, target: boolean): boolean {
    const g = this.gate;
    if (g === null) {
      return false;
    }
    if (!g.replayHeld(downAt, target)) {
      return false;
    }
    this.held_ = null;
    this.ask((now: number): void => {
      this.touchNow(now);
      this.replayDue = true;
    });
    return true;
  }

  private touchNow(now: number): void {
    this.armedLand(now, true);
    const o = this.overlay_;
    if (o !== null && (o.closing || o.moving(now))) {
      this.landOverlay(now, true, true);
    }
    if (this.phase_ !== Phase.Rest) {
      this.land(now);
    }
  }

  private landOverlay(now: number, show: boolean = true, step: boolean = false): void {
    const o = this.overlay_;
    if (o === null) {
      return;
    }
    const moved = step && o.hudOf === null && (o.closing || o.moving(now));
    if (o.land(now)) {
      this.dropOverlay(show);
    }
    if (moved && o.landed !== null) {
      o.landed();
    }
  }

  // ------------------------------------------------------------- transitions

  private reversible(): boolean {
    const t = this.turn_;
    if (t === null) {
      return false;
    }
    return this.phase_ === Phase.Exit && !t.popping && !this.move.reversed;
  }

  private retargetable(): boolean {
    const t = this.turn_;
    if (t === null) {
      return false;
    }
    const page = this.top;
    if (page === null) {
      return false;
    }
    return this.move.live && !this.move.reversed && this.phase_ === Phase.Enter
      && t.to !== null && t.kind !== MoveKind.T7 && this.retargets(page);
  }

  private formsFor(to: P | null): MoveForms {
    if (to === null) {
      return this.forms;
    }
    let content = this.forms.content;
    const k = this.kindOf(to);
    if (k === PageKind.Grid) {
      content = this.forms.content;
    } else if (k === PageKind.Hub) {
      content = this.forms.hubRows;
    } else {
      content = this.forms.pageRows;
    }
    return this.forms.copy(content);
  }

  private start(from: Turn<P>, now: number, retarget: boolean): void {
    this.devicePop = false;
    if (!from.popping && from.keep === null && from.to !== null) {
      this.enter(from.to);
    }
    this.seq++;
    this.swapHeld = false;
    this.landAt = -1;
    const popped = from.popping && from.row < 0;
    const kept = popped && from.from !== null ? this.pushed(from.from) : null;
    const row = popped ? (kept !== null ? kept.row : -1) : from.row;
    let album = from.album;
    if (album < 0) {
      const p = from.popping ? from.from : from.to;
      album = p !== null ? this.albumOf(p) : -1;
    }
    const word = popped ? (kept !== null ? kept.word : null) : from.rowWord;
    const t = new Turn<P>(from.kind, from.from, from.to, from.popping, retarget, now, row, album,
      from.morph, from.keep, word);
    this.turn_ = t;
    this.started(t);
    this.starting(t);
    // `side split` probe: `ends` builds the turn's two sides (`sideOf`), which on
    // a push tick constructs the target page's paint and runs its ink pass.
    const e0 = Date.now();
    const base = this.ends(t);
    const e1 = Date.now();
    if (e1 - e0 > 10 && this.splitProbe < STACK_SPLIT_FRAMES) {
      this.splitProbe = this.splitProbe + 1;
      hilog.info(STACK_DOMAIN, STACK_TAG, 'side split: ends=%{public}d kind=%{public}d retarget=%{public}s',
        e1 - e0, t.kind, String(retarget));
    }
    const rows = t.to !== null ? this.kindOf(t.to) !== PageKind.Grid : false;
    this.moveEnds = base.copy(retarget, rows);
    this.move.start(t.kind, now, this.moveEnds, this.formsFor(t.to));
    this.waiting = t.kind !== MoveKind.T7 && t.to !== null && !this.ready(t.to);
    if (!this.waiting) {
      this.arrive(now);
    }
    this.legs(t);
    if (t.kind === MoveKind.T4 && t.to !== null && this.isNp(t.to)) {
      this.move.npPop(Tok.motion_npContentDelay);
    }
    this.phase_ = Phase.Exit;
  }

  private arrive(now: number): void {
    // `move.release(arriveGroup + Part.Ground, now)` (PageStack.kt:609-611): the
    // ground of a rows-in page is held with its content, so it arrives with it.
    this.move.releaseGroup(new PartSet(arriveGroup.toArray().concat([Part.Ground])), now);
  }

  private retarget(now: number, popKind: (t: Turn<P>) => MoveKind): void {
    const v = this.move;
    const ca = v.at(Part.Content, Prop.A, now);
    const cs = this.moveEnds.rows ? 1.0 : v.at(Part.Content, Prop.S, now);
    const ha = v.at(Part.Header, Prop.A, now);
    const zoomed = this.moveEnds.zoom && v.at(Part.Zoom, Prop.A, now) > 0 && ha <= 0;
    const zs = v.at(Part.Zoom, Prop.S, now);
    const pa = v.at(Part.Pivots, Prop.A, now);
    const pvx = v.at(Part.Pivots, Prop.X, now);
    const pvy = v.at(Part.Pivots, Prop.Y, now);
    const ga = v.at(Part.Ground, Prop.A, now);
    const word = v.has(Part.Word, Prop.S) && v.at(Part.Word, Prop.A, now) > 0;
    const ws = v.at(Part.Word, Prop.S, now);
    const wx = v.at(Part.Word, Prop.X, now);
    const wy = v.at(Part.Word, Prop.Y, now);
    const tile = v.has(Part.Tile, Prop.S) && v.at(Part.Tile, Prop.A, now) > 0;
    const ts = v.at(Part.Tile, Prop.S, now);
    const tx = v.at(Part.Tile, Prop.X, now);
    const ty = v.at(Part.Tile, Prop.Y, now);
    const wasMorph = this.moveEnds.morph && now < v.t0 + v.wordEnd;
    const mwa = v.at(Part.Word, Prop.A, now);
    const t = new Turn<P>(MoveKind.None, this.top, this.under, true);
    this.start(new Turn<P>(popKind(t), t.from, t.to, true), now, true);
    const n = this.move;
    const e = this.moveEnds;
    const leave = n.kind === MoveKind.T4h || n.kind === MoveKind.T4n
      ? Tok.motion_t4hContent : Tok.motion_leave;
    n.fadeFrom(Part.Leave, ca);
    n.set(Part.Leave, Prop.S, cs);
    n.fadeFrom(Part.LeaveHeader, ha);
    n.fadeFrom(Part.LeavePivots, pa);
    if (n.has(Part.LeavePivots, Prop.X)) {
      n.from(Part.LeavePivots, Prop.X, pvx);
      n.from(Part.LeavePivots, Prop.Y, pvy);
    } else {
      n.set(Part.LeavePivots, Prop.X, pvx);
      n.set(Part.LeavePivots, Prop.Y, pvy);
    }
    if (n.has(Part.LeaveGround, Prop.A)) {
      n.from(Part.LeaveGround, Prop.A, ga);
    }
    if (wasMorph && e.morph && e.morphBack) {
      n.from(Part.Word, Prop.S, ws);
      n.from(Part.Word, Prop.X, wx);
      n.from(Part.Word, Prop.Y, wy);
      n.from(Part.Word, Prop.A, mwa);
      if (e.morphKind !== MorphKind.Row) {
        n.shift(Part.Word, -Tok.motion_t4mDelay);
      }
    } else if (zoomed && !e.morph) {
      n.set(Part.LeaveWord, Prop.S, zs);
      n.add(new MoveLeg(Part.LeaveWord, Prop.A, 1.0, 0.0, 0, leave));
    } else if (zoomed) {
      n.from(Part.LeaveHeader, Prop.A, 1.0);
    }
    if (word && !e.morph && n.has(Part.Word, Prop.S)) {
      n.from(Part.Word, Prop.S, ws);
      n.from(Part.Word, Prop.X, wx);
      n.from(Part.Word, Prop.Y, wy);
    }
    if (!tile) {
      return;
    }
    if (n.has(Part.Tile, Prop.S)) {
      const qs: Prop[] = [Prop.S, Prop.X, Prop.Y];
      const vs: number[] = [ts, tx, ty];
      for (let i = 0; i < 3; i++) {
        const l = n.leg(Part.Tile, qs[i]);
        if (l === null) {
          continue;
        }
        n.add(new MoveLeg(l.part, l.prop, vs[i], l.to, l.delay, l.dur, Curves.easeIn, l.pin));
      }
      n.set(Part.Tile, Prop.A, 1.0);
      return;
    }
    n.set(Part.Tile, Prop.S, ts);
    n.set(Part.Tile, Prop.X, tx);
    n.set(Part.Tile, Prop.Y, ty);
    n.add(new MoveLeg(Part.Tile, Prop.A, 1.0, 0.0, 0, leave));
  }

  private reverse(now: number): void {
    this.seq++;
    this.swapHeld = false;
    this.waiting = false;
    this.landAt = -1;
    this.move.reverse(now);
    const t0 = this.turn_;
    if (t0 !== null && t0.to !== null) {
      this.gone.push(t0.to);
    }
    if (t0 !== null) {
      this.turn_ = new Turn<P>(t0.kind, t0.to, t0.from, true, t0.retarget, t0.at, -1, -1, t0.morph);
    }
    this.phase_ = Phase.Enter;
  }

  private swap(at: number): void {
    const t = this.turn_;
    if (t === null) {
      return;
    }
    const by = this.swapHeld ? Math.trunc(at - this.move.swapAt) : 0;
    this.swapHeld = false;
    if (by > 0) {
      this.move.shift(Part.Content, by, at);
    }
    if (t.popping) {
      if (t.to === null) {
        for (const p of this.pages) {
          this.gone.push(p);
        }
        this.pages.length = 0;
      } else if (this.pages.length > 0) {
        this.gone.push(this.pages.splice(this.pages.length - 1, 1)[0]);
      }
    } else if (t.to !== null && t.keep === null) {
      this.pages.push(t.to);
      this.keepRow(t.to, t.row, this.moveEnds.rowWord);
    }
    this.phase_ = Phase.Enter;
    const p = t.keep !== null ? t.keep : this.top;
    if (p !== null) {
      this.swapped(p, at);
    }
  }

  private keepRow(page: P, row: number, word: string | null): void {
    const i = this.pages.length - 1;
    while (this.pushRows.length > i) {
      this.pushRows.splice(this.pushRows.length - 1, 1);
    }
    while (this.pushRows.length < i) {
      this.pushRows.push(null);
    }
    this.pushRows.push(row >= 0 ? new Kept<P>(page, row, word) : null);
  }

  private pushed(page: P): Kept<P> | null {
    const i = this.pages.length - 1;
    if (i < 0 || i >= this.pushRows.length) {
      return null;
    }
    const r = this.pushRows[i];
    if (r === null) {
      return null;
    }
    return r.page === page && this.pages[i] === page ? r : null;
  }

  private land(now: number): void {
    if (this.phase_ === Phase.Exit) {
      this.swap(now);
    }
    this.rest();
    this.clock_ = now;
  }

  private rest(): void {
    const k = this.turn_ !== null ? this.turn_.keep : null;
    this.move.stop();
    this.phase_ = Phase.Rest;
    this.turn_ = null;
    this.waiting = false;
    this.landAt = -1;
    if (k !== null) {
      const i = this.pages.lastIndexOf(k);
      if (i >= 0) {
        while (this.pages.length - 1 > i) {
          this.gone.push(this.pages.splice(this.pages.length - 1, 1)[0]);
        }
      }
    }
    const g = this.gone.slice();
    this.gone.length = 0;
    while (this.pushRows.length > this.pages.length) {
      this.pushRows.splice(this.pushRows.length - 1, 1);
    }
    for (const p of g) {
      this.drop_(p);
    }
  }

  // -------------------------------------------------------------- play opens

  /** `pushOpen`: open now playing, replacing nothing. */
  pushOpen(page: P, tapAt: number, boundMs: number): PlayOpen {
    return this.playOpen(OpenForm.Push, page, tapAt, boundMs);
  }

  /** `cutThenPush`: dismiss the sheet and open now playing. */
  cutThenPush(page: P, tapAt: number, boundMs: number): PlayOpen {
    return this.playOpen(OpenForm.Cut, page, tapAt, boundMs);
  }

  /** `popToNp`: pop back to an already-open now playing. */
  popToNp(np: P, tapAt: number, boundMs: number): PlayOpen {
    return this.playOpen(OpenForm.Keep, np, tapAt, boundMs);
  }

  private playOpen(form: OpenForm, page: P, tapAt: number, boundMs: number): PlayOpen {
    const g = this.gate;
    if (g === null) {
      throw new Error('a play open needs the stack InputGate');
    }
    const h = new PlayOpen(tapAt, boundMs,
      (x: PlayOpen): void => this.openDone(x),
      (x: PlayOpen): void => this.openFail(x));
    this.pending++;
    this.gateNow();
    this.ask((now: number): void => {
      this.arm(h, form, page, now);
    });
    return h;
  }

  private arm(h: PlayOpen, form: OpenForm, page: P, now: number): void {
    this.pending--;
    const back = this.gate !== null && this.gate.backOwed;
    if (this.gate !== null) {
      this.gate.backOwed = false;
    }
    if (h.latch === LATCH_FAIL) {
      h.state = PlayOpenState.Refused;
      this.gateNow();
      return;
    }
    if (this.phase_ !== Phase.Rest || (form !== OpenForm.Cut && this.overlay_ !== null)) {
      h.state = PlayOpenState.Local;
      this.gateNow();
      return;
    }
    if (form === OpenForm.Cut && this.overlay_ !== null) {
      const o = this.overlay_;
      if (!o.closing) {
        this.closing(o, now);
      }
      o.drop();
      this.dropOverlay(false);
    }
    const keep = form === OpenForm.Keep ? page : null;
    this.start(new Turn<P>(MoveKind.T7, this.top, page, false, false, 0, -1, -1, true, keep), now, false);
    this.move.holdGroup(npInGroup);
    this.opened = h;
    if (h.latch === LATCH_DONE) {
      h.doneAt = now;
      h.state = PlayOpenState.Released;
    } else {
      h.state = PlayOpenState.Armed;
    }
    if (this.cutOwed) {
      this.cutNow();
    }
    if (back) {
      if (this.gate !== null) {
        this.gate.drop();
      }
      this.refuse(now);
      return;
    }
    this.gateNow();
  }

  private openDone(h: PlayOpen): void {
    if (h.state === PlayOpenState.Pending) {
      if (h.latch === LATCH_NONE) {
        h.latch = LATCH_DONE;
      }
    } else if (h === this.opened && h.state === PlayOpenState.Armed) {
      h.doneAt = this.clock_;
      h.state = PlayOpenState.Released;
    }
  }

  private openFail(h: PlayOpen): void {
    if (h.state === PlayOpenState.Pending) {
      if (h.latch === LATCH_NONE) {
        h.latch = LATCH_FAIL;
      }
    } else if (h === this.opened && h.state === PlayOpenState.Armed) {
      h.state = PlayOpenState.Refused;
      this.ask((now: number): void => {
        if (this.opened === h) {
          this.refuse(now);
        }
      });
    }
  }

  /** `npCut`: the page under the open asked for the hold to be cut short. */
  npCut(): void {
    this.cutOwed = true;
    if (this.opened !== null && this.move.live && this.move.kind === MoveKind.T7) {
      this.cutNow();
    }
  }

  private cutNow(): void {
    this.cutOwed = false;
    this.move.land(Part.NpLeave);
    this.move.land(Part.NpPeek);
    for (const p of npLeaveGroup.toArray()) {
      this.move.land(p);
    }
  }

  private backKey(): void {
    this.backs_++;
    this.ask((now: number): void => {
      if (this.opened !== null) {
        this.refuse(now);
      }
    });
  }

  private gateNow(): void {
    const g = this.gate;
    if (g === null) {
      return;
    }
    const hold = this.pending > 0 || this.opened !== null;
    if (hold && !g.holding) {
      g.hold();
    }
    if (!hold && g.holding) {
      g.free();
      this.cutOwed = false;
      this.replayDue = true;
    }
  }

  private opens(now: number): void {
    const h = this.opened;
    if (h === null) {
      return;
    }
    if (h.state === PlayOpenState.Armed) {
      if (now >= h.bound) {
        this.refuse(now);
      }
    } else if (h.state === PlayOpenState.Released) {
      const to = this.turn_ !== null ? this.turn_.to : null;
      if ((to !== null && this.ready(to)) || now >= h.doneAt + h.boundMs) {
        this.release(now);
      }
    }
  }

  private release(now: number): void {
    this.opened = null;
    this.move.npRelease(now);
    if (this.gate !== null && this.gate.queued) {
      this.land(now);
    }
    this.gateNow();
  }

  /** `armedDrop`: the press was dropped while the open was armed. */
  armedDrop(): void {
    this.armedLand(this.clock_, false);
  }

  private armedLand(now: number, replay: boolean = true): void {
    const h = this.opened;
    if (h === null) {
      return;
    }
    this.opened = null;
    h.state = PlayOpenState.Released;
    this.move.npRelease(now);
    this.land(now);
    if (!replay && this.gate !== null) {
      this.gate.drop();
    }
    this.gateNow();
  }

  private refuse(now: number): void {
    const h = this.opened;
    if (h === null) {
      return;
    }
    this.opened = null;
    h.state = PlayOpenState.Refused;
    if (this.phase_ === Phase.Exit) {
      this.swap(now);
    }
    const t = this.turn_;
    this.turn_ = null;
    this.rest();
    const np = t !== null ? t.to : null;
    const q = this.top;
    if (t !== null && t.keep !== null) {
      if (np !== null && q !== null) {
        this.start(new Turn<P>(MoveKind.T8, np, q, false, false, 0, -1, -1, true, q), now, false);
      }
    } else if (q !== null) {
      this.start(new Turn<P>(MoveKind.T8, q, this.under, true), now, false);
    }
    this.move.clear(Part.NpOut);
    if (this.gate !== null && this.gate.queued) {
      this.land(now);
    }
    this.gateNow();
  }

  // ------------------------------------------------------------------- frame

  /** `frame`: one frame of the pump. Drains the asks, then advances motion. */
  frame(now: number): void {
    // `stack split` probe: the push tick's cost is not the model build once the
    // word memo landed (enter page stopped firing), so the frame itself needs
    // splitting — the asks drain (which runs `start`), `opens`, and the rest.
    const f0 = Date.now();
    this.clock_ = now;
    if (this.replayDue) {
      this.replayDue = false;
      if (this.gate !== null && this.gate.replay(now)) {
        this.replayDue = true;
      }
    }
    const a0 = Date.now();
    while (this.asks.length > 0) {
      const a = this.asks.shift();
      if (a !== undefined) {
        a(now);
      }
    }
    const a1 = Date.now();
    this.ending = null;
    this.handedOff = false;
    this.opens(now);
    const o1 = Date.now();
    if (this.phase_ === Phase.Exit && now >= this.move.swapAt) {
      if (this.moveHeld(now)) {
        this.swapHeld = true;
      } else {
        this.swap(now);
      }
    }
    if (this.phase_ === Phase.Enter && this.opened === null) {
      const k = this.turn_ !== null ? this.turn_.kind : MoveKind.None;
      const np = k === MoveKind.T7 || k === MoveKind.T8;
      if ((this.landAt >= 0 && this.landAt < now) || (np && now >= this.move.endAt)) {
        this.rest();
      } else if (this.landAt < 0 && now >= this.move.endAt) {
        this.landAt = now;
        this.waiting = false;
      }
    }
    if (this.waiting && this.turn_ !== null && this.turn_.to !== null && this.ready(this.turn_.to)) {
      this.waiting = false;
      this.arrive(now);
    }
    const o = this.overlay_;
    if (o !== null) {
      o.rise(now);
      if (o.done(now)) {
        if (o.hudOf !== null) {
          o.hudOf.dismiss();
        }
        this.dropOverlay(true);
      }
    }
    this.jumpSettled_ = this.overlay_ !== null && this.overlay_.kind === OverKind.Jump
      && !this.overlay_.closing && !this.overlay_.moving(now);
    const l = this.leaveOwed;
    if (l !== null && this.phase_ === Phase.Rest && this.overlay_ === null && this.opened === null
      && this.pending === 0 && this.asks.length === 0 && !this.replayDue) {
      const k = this.leaveOwedKind;
      if (k !== null) {
        this.leaveNow(l, k, now);
      }
    }
    while (this.removeOwed.length > 0 && this.phase_ === Phase.Rest && this.opened === null
      && this.pending === 0 && !this.replayDue) {
      const r = this.removeOwed.shift();
      if (r !== undefined) {
        this.removeNow(r.page, r.still, r.popKind, now);
        r.after();
      }
    }
    while (this.pushOwed.length > 0 && this.phase_ === Phase.Rest && this.overlay_ === null
      && this.opened === null && this.pending === 0 && !this.replayDue) {
      const w = this.pushOwed.shift();
      if (w !== undefined && w.ok()) {
        this.start(new Turn<P>(w.kind, this.top, w.page, false), now, false);
      }
    }
    const f1 = Date.now();
      if (f1 - f0 > 15 && this.splitProbe < STACK_SPLIT_FRAMES) {
      this.splitProbe = this.splitProbe + 1;
      hilog.info(STACK_DOMAIN, STACK_TAG, 'stack split: total=%{public}d asks=%{public}d opens=%{public}d '
        + 'rest=%{public}d turn=%{public}s', f1 - f0, a1 - a0, o1 - a1, f1 - o1,
        String(this.turn_ !== null));
    }
  }

}

/** `GateHost` over a `PageStack`. */
class HostOf<P> implements GateHost {
  private readonly s: PageStack<P>;

  constructor(s: PageStack<P>) {
    this.s = s;
  }

  asked(): number {
    return this.s.asked;
  }

  armed(): boolean {
    return this.s.gateArmed();
  }

  turning(): boolean {
    const st = this.s;
    const o = st.gateOverlay();
    return st.phase !== Phase.Rest && !st.gateArmed() && st.gatePending() === 0
      && (o === null || !(o.closing || o.moving(st.clock)));
  }

  closing(): boolean {
    const st = this.s;
    const o = st.gateOverlay();
    return st.phase === Phase.Rest && !st.gateArmed() && st.gatePending() === 0
      && o !== null && o.hudOf === null && o.closing;
  }

  motion(): boolean {
    const st = this.s;
    const o = st.gateOverlay();
    return st.phase !== Phase.Rest || (o !== null && (o.closing || o.moving(st.clock)));
  }

  cut(): void {
    this.s.gateCut();
  }

  back(): void {
    this.s.gateBack();
  }

  land(): void {
    this.s.gateLand();
  }
}

/** `pushOwed` entry. */
class PushOwed<P> {
  readonly page: P;
  readonly kind: MoveKind;
  readonly ok: () => boolean;

  constructor(page: P, kind: MoveKind, ok: () => boolean) {
    this.page = page;
    this.kind = kind;
    this.ok = ok;
  }
}
