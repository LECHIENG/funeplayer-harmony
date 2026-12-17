// Ported 1:1 from kit/fake/.../fake/FakeQueue.kt and the parts of Kotlin's
// `kotlin.random.Random` it depends on (GPL-3.0-or-later).
//
// Fidelity notes. `FakeQueue` shuffles with `kotlin.random.Random(seed)`, which
// is `XorWowRandom`, NOT any host generator — so the generator itself is
// reproduced here bit for bit. Every value in this file is an `Int` (32-bit,
// two's complement) and every shift is the Kotlin one:
//   * `ushr` is a logical shift, `shr` arithmetic
//   * `nextInt(until)` for a non-power-of-two `until` is `nextInt().ushr(1) % n`
//   * `shuffled` is the Fisher-Yates loop `for (i in lastIndex downTo 1)`
// JS bitwise operators already work on 32-bit ints, so `|0` is all the masking
// needed; `%` on two non-negative values is the same as Kotlin's `rem`.

/** `XorWowRandom`: Kotlin's seeded generator, reproduced exactly. */
export class KotlinRandom {
  private x: number;
  private y: number;
  private z: number;
  private w: number;
  private v: number;
  private addend: number;

  constructor(seed: number) {
    // Random(seed: Long) = XorWowRandom(seed.toInt(), seed.shr(32).toInt())
    const s1 = seed | 0;
    const s2 = Math.floor(seed / 4294967296) | 0;
    this.x = s1;
    this.y = s2;
    this.z = 0;
    this.w = 0;
    this.v = ~s1;
    this.addend = ((s1 << 10) ^ (s2 >>> 4)) | 0;
    for (let i = 0; i < 64; i++) {
      this.nextInt();
    }
  }

  nextInt(): number {
    let t = this.x;
    t = t ^ (t >>> 2);
    this.x = this.y;
    this.y = this.z;
    this.z = this.w;
    this.w = this.v;
    let v0 = this.v;
    v0 = (v0 ^ (v0 << 4) ^ (t ^ (t << 1))) | 0;
    this.v = v0;
    this.addend = (this.addend + 362437) | 0;
    return (v0 + this.addend) | 0;
  }

  /** `nextBits(bitCount)` = `nextInt().takeUpperBits(bitCount)`. */
  nextBits(bitCount: number): number {
    if (bitCount === 0) {
      return 0;
    }
    return this.nextInt() >>> (32 - bitCount);
  }

  /** `nextInt(until)`, with `until > 0`. */
  nextIntUntil(until: number): number {
    return this.nextIntFromUntil(0, until);
  }

  /** `nextInt(from, until)`, with `from < until`. */
  nextIntFromUntil(from: number, until: number): number {
    const n = (until - from) | 0;
    if (n > 0 || n === -2147483648) {
      // power of two: `n and -n == n`
      if ((n & -n) === n) {
        const bitCount = fastLog2(n);
        return (this.nextBits(bitCount) + from) | 0;
      }
      const rnd = this.nextInt() >>> 1;
      return ((rnd % n) + from) | 0;
    }
    while (true) {
      const rnd = this.nextInt();
      if (rnd >= from && rnd < until) {
        return rnd;
      }
    }
  }
}

/** `FastLog2`: the position of the highest set bit, for a power of two. */
function fastLog2(value: number): number {
  let v = value;
  let log = 0;
  if (v >= 65536) {
    v = v >>> 16;
    log += 16;
  }
  if (v >= 256) {
    v = v >>> 8;
    log += 8;
  }
  if (v >= 16) {
    v = v >>> 4;
    log += 4;
  }
  if (v >= 4) {
    v = v >>> 2;
    log += 2;
  }
  if (v >= 2) {
    log += 1;
  }
  return log;
}

/** `MutableList.shuffle(random)`: Fisher-Yates from the end. */
export function shuffleList<T>(list: T[], random: KotlinRandom): void {
  for (let i = list.length - 1; i >= 1; i--) {
    const j = random.nextIntUntil(i + 1);
    const tmp = list[i];
    list[i] = list[j];
    list[j] = tmp;
  }
}

/**
 * `FakeQueue` from FakeQueue.kt.
 *
 * `entries` is the track list, `order` maps a slot to an index in `entries`.
 * With shuffle off they are the identity; with it on, `order` is permuted and
 * `entries` keeps insertion order, which is what `move` / `playNext` key on.
 */
export class FakeQueue {
  private readonly random: KotlinRandom;
  private readonly entries: number[] = [];
  private readonly order: number[] = [];

  slot: number = -1;
  shuffle: boolean = false;
  revision: number = 0;

  constructor(random: KotlinRandom) {
    this.random = random;
  }

  get size(): number {
    return this.entries.length;
  }

  get current(): number | null {
    if (this.slot < 0 || this.slot >= this.order.length) {
      return null;
    }
    return this.entries[this.order[this.slot]];
  }

  ids(): number[] {
    const out: number[] = [];
    for (let i = 0; i < this.order.length; i++) {
      out.push(this.entries[this.order[i]]);
    }
    return out;
  }

  set(ids: number[], start: number, shuffled: boolean = false): void {
    if (shuffled) {
      this.shuffle = true;
    }
    this.entries.length = 0;
    for (let i = 0; i < ids.length; i++) {
      this.entries.push(ids[i]);
    }
    this.identity();
    if (ids.length === 0) {
      this.slot = -1;
    } else if (start >= 0 && start < ids.length) {
      this.slot = start;
      if (this.shuffle) {
        this.front();
      }
    } else {
      this.slot = 0;
      if (this.shuffle) {
        shuffleList(this.order, this.random);
      }
    }
    this.revision++;
  }

  select(at: number): void {
    if (at >= 0 && at < this.order.length) {
      this.slot = at;
    }
  }

  shuffleOn(on: boolean): void {
    if (on === this.shuffle) {
      return;
    }
    this.shuffle = on;
    if (this.entries.length !== 0) {
      if (on) {
        this.front();
      } else {
        const row = this.order[this.slot];
        this.identity();
        this.slot = row;
      }
    }
    this.revision++;
  }

  enqueue(ids: number[]): void {
    if (ids.length === 0) {
      return;
    }
    const empty = this.entries.length === 0;
    const first = this.entries.length;
    for (let i = 0; i < ids.length; i++) {
      this.entries.push(ids[i]);
    }
    if (!this.shuffle) {
      this.identity();
    } else if (empty) {
      this.identity();
      shuffleList(this.order, this.random);
    } else {
      // `for (row in first until entries.size) order.add(slot + 1 + random.nextInt(order.size - slot), row)`
      for (let row = first; row < this.entries.length; row++) {
        const at = this.slot + 1 + this.random.nextIntUntil(this.order.length - this.slot);
        this.order.splice(at, 0, row);
      }
    }
    if (empty) {
      this.slot = 0;
    }
    this.revision++;
  }

  playNext(ids: number[]): void {
    if (this.entries.length === 0) {
      this.enqueue(ids);
      return;
    }
    if (ids.length === 0) {
      return;
    }
    const at = this.order[this.slot] + 1;
    for (let i = 0; i < ids.length; i++) {
      this.entries.splice(at + i, 0, ids[i]);
    }
    for (let i = 0; i < this.order.length; i++) {
      if (this.order[i] >= at) {
        this.order[i] += ids.length;
      }
    }
    const rows: number[] = [];
    for (let i = at; i < at + ids.length; i++) {
      rows.push(i);
    }
    this.order.splice(this.slot + 1, 0, ...rows);
    this.revision++;
  }

  move(from: number, to: number): boolean {
    if (from < 0 || from >= this.order.length || to < 0 || to >= this.order.length || from === to) {
      return false;
    }
    if (this.shuffle) {
      const row = this.order.splice(from, 1)[0];
      this.order.splice(to, 0, row);
    } else {
      const row = this.entries.splice(from, 1)[0];
      this.entries.splice(to, 0, row);
    }
    if (from === this.slot) {
      this.slot = to;
    } else if (from < this.slot && to >= this.slot) {
      this.slot = this.slot - 1;
    } else if (from > this.slot && to <= this.slot) {
      this.slot = this.slot + 1;
    }
    this.revision++;
    return true;
  }

  remove(at: number): boolean {
    if (at < 0 || at >= this.order.length) {
      return false;
    }
    const row = this.order.splice(at, 1)[0];
    this.entries.splice(row, 1);
    for (let i = 0; i < this.order.length; i++) {
      if (this.order[i] > row) {
        this.order[i] -= 1;
      }
    }
    if (at < this.slot) {
      this.slot -= 1;
    }
    this.slot = Math.min(this.slot, this.order.length - 1);
    this.revision++;
    return true;
  }

  drop(ids: Set<number>): boolean {
    let changed = false;
    for (let i = this.order.length - 1; i >= 0; i--) {
      if (ids.has(this.entries[this.order[i]])) {
        // `changed = remove(i) || changed` — `remove` runs first, always.
        const removed = this.remove(i);
        changed = removed || changed;
      }
    }
    return changed;
  }

  clear(): void {
    this.entries.length = 0;
    this.order.length = 0;
    this.slot = -1;
    this.shuffle = false;
    this.revision++;
  }

  private identity(): void {
    this.order.length = 0;
    for (let i = 0; i < this.entries.length; i++) {
      this.order.push(i);
    }
  }

  private front(): void {
    const row = this.order[this.slot];
    this.identity();
    this.order.splice(row, 1);
    // `val rest = order.shuffled(random)` — a copy, shuffled in place.
    const rest: number[] = [];
    for (let i = 0; i < this.order.length; i++) {
      rest.push(this.order[i]);
    }
    shuffleList(rest, this.random);
    this.order.length = 0;
    this.order.push(row);
    for (let i = 0; i < rest.length; i++) {
      this.order.push(rest[i]);
    }
    this.slot = 0;
  }
}
