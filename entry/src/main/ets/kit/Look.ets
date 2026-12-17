// Ported 1:1 from kit/kit/.../kit/Look.kt (GPL-3.0-or-later).
//
// `lookOf` is the "hold the last value while covered" rule: when a page is
// covered by another, its look (its colours, its measured text) must not be
// recomputed, because a covered page is not redrawn and recomputing would both
// waste work and produce a value that briefly disagrees with what is on screen.
// So while `covered` is true it keeps returning the last value it computed, and
// it only calls `look()` again once the page is uncovered.
//
// Fidelity notes.
//   * `Last<T>` is a one-field holder so the closure can write to it; the port
//     keeps a nullable `last` variable in the closure, which is the same thing.
//   * `derivedStateOf { … }` recomputes lazily on read and caches. The port
//     returns a `LookState` whose `value` getter does the same: it checks
//     `covered`, returns the cached value if covered, and otherwise calls `look()`
//     and caches. Nothing is cached at construction time, matching `derivedStateOf`.
//   * `rememberLook(vararg keys, covered, look)` rebuilds the state when a key
//     changes. The port splits that in two: `lookOf` for the rule, and
//     `rememberLook` for the "start over when the key changes" part, since there
//     is no composition to remember against.
//   * The original's `rememberUpdatedState` wrappers exist only so the remembered
//     closure sees the newest `covered`/`look`; the port passes them by reference
//     through a mutable holder, which is equivalent.

/**
 * `LookState<T>`: a lazily recomputed value that freezes while covered.
 *
 * Read `value` to get the current look. While `covered` is true the value from
 * the last uncovered read is returned instead of calling `look` again.
 */
export class LookState<T> {
  private readonly covered: () => boolean;
  private readonly look: () => T;
  private last: T | null = null;
  private has: boolean = false;

  constructor(covered: () => boolean, look: () => T) {
    this.covered = covered;
    this.look = look;
  }

  /** `value`: the look, frozen while covered. */
  get value(): T {
    const c = this.covered();
    if (c && this.has) {
      return this.last as T;
    }
    const v = this.look();
    this.last = v;
    this.has = true;
    return v;
  }
}

/**
 * `lookOf(covered, look)`: the freeze-while-covered rule.
 *
 * `covered` is a thunk rather than a value because the original takes a
 * `State<Boolean>` and reads it at recompute time; a thunk is the same contract
 * without a snapshot system.
 */
export function lookOf<T>(covered: () => boolean, look: () => T): LookState<T> {
  return new LookState<T>(covered, look);
}

/**
 * `rememberLook(keys, covered, look)`: `lookOf`, restarted when a key changes.
 *
 * The original keys off `vararg keys: Any?` and rebuilds the derived state when
 * any of them differs. ArkTS forbids `Any?`, so the port takes one `string` key:
 * callers with several keys encode them into a single string (the page id, the
 * listing revision, whatever the composition would have keyed on). When the
 * string differs from the previous one the state is replaced, which is the same
 * restart. Callers that never change their key keep one state for the page's
 * lifetime.
 */
export class RememberedLook<T> {
  private key: string = '';
  private started: boolean = false;
  private state: LookState<T> | null = null;
  private readonly covered: () => boolean;
  private readonly look: () => T;

  constructor(covered: () => boolean, look: () => T) {
    this.covered = covered;
    this.look = look;
  }

  /** `valueFor(key)`: the look for `key`, rebuilding the state if it changed. */
  valueFor(key: string): T {
    if (!this.started || key !== this.key) {
      this.key = key;
      this.started = true;
      this.state = new LookState<T>(this.covered, this.look);
    }
    return (this.state as LookState<T>).value;
  }
}

/** `rememberLook(keys, covered, look)`: a `RememberedLook` over the same thunks. */
export function rememberLook<T>(covered: () => boolean, look: () => T): RememberedLook<T> {
  return new RememberedLook<T>(covered, look);
}
