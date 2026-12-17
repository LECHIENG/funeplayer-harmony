// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/host/TypedEntry.kt
// (GPL-3.0-or-later) — the keyboard-entry request an ask hands to the host.
//
// What this file is. `TypedAsk` is what a row, a sheet or a page asks the host to
// have typed: the words around the field, what may be typed into it, and what the
// answer does. It carries no drawing and no Compose in it.
//
// What is ported here, and what is not. `NAME_MAX` / `ENTRY_MAX`, `TypedAsk` —
// its `shown` (the start text cut to `max` bytes when the ask is built), `edited`
// and `takes` — and `byteCut` are ported in full, and so is `TypedRun` with its
// `Overlay` / `Menu`, the `TypedCap` rewrite as `cap` and `editorForm` as
// `editorForm(ask)`. One declaration is not, because it is Compose shape rather
// than the request itself:
//   * `TypedCap`'s Compose `InputTransformation` shape — `cap` is the same three
//     steps over the text the host's hidden `TextInput` reports, because the port
//     has no `TextFieldBuffer` to transform.
//
// Fidelity notes.
//   * `takes(t: CharSequence)` takes a `string`; the loop walks code units by
//     index, the way Kotlin's `withIndex()` over a `String` yields `Char`s.
//   * `'0'..'9'` / `'-'` / `'.'` are compared as character codes, and
//     `'-' in extras` is `extras.indexOf('-') >= 0`.
//   * `offsetByCodePoints(length, -1)` in `byteCut` steps back over one code
//     point: two code units for a surrogate pair, one otherwise (an unpaired
//     surrogate counts as one, as it does in Kotlin).
//   * `byteCut` is `internal` in the original (visible across the kit module);
//     an ArkTS file only offers file-private or exported, so it is exported.

import { Menu } from '../../Menu';
import { OverKind, Overlay } from '../../motion/Motion';
import { searchBytes } from '../music/search/SearchQuery';

/** `NAME_MAX` (TypedEntry.kt:19). */
export const NAME_MAX: number = 64;

/** `ENTRY_MAX` (TypedEntry.kt:20). */
export const ENTRY_MAX: number = 8;

/** The character codes `takes` reads. */
const MINUS: number = 45;
const DOT: number = 46;
const ZERO: number = 48;
const NINE: number = 57;

/** The surrogate ranges `byteCut` walks back over. */
const HIGH_MIN: number = 0xD800;
const HIGH_MAX: number = 0xDBFF;
const LOW_MIN: number = 0xDC00;
const LOW_MAX: number = 0xDFFF;

/** `TypedAsk` (TypedEntry.kt:22-54): what the host is asked to have typed. */
export class TypedAsk {
  readonly title: string;
  readonly start: string;
  readonly text: boolean;
  readonly extras: string;
  readonly unit: string;
  readonly decimals: number;
  readonly min: number;
  readonly max: number;
  readonly refusal: (s: string) => string | null;
  readonly done: (s: string) => void;
  readonly reopen: boolean;
  readonly adjust: boolean;
  /** `shown` (TypedEntry.kt:36): the start text, cut to `max` bytes. */
  readonly shown: string;

  constructor(title: string, start: string, text: boolean, extras: string, unit: string,
    decimals: number, min: number, max: number, refusal: (s: string) => string | null,
    done: (s: string) => void, reopen: boolean = false, adjust: boolean = false) {
    this.title = title;
    this.start = start;
    this.text = text;
    this.extras = extras;
    this.unit = unit;
    this.decimals = decimals;
    this.min = min;
    this.max = max;
    this.refusal = refusal;
    this.done = done;
    this.reopen = reopen;
    this.adjust = adjust;
    this.shown = byteCut(start, max);
  }

  /** `edited(t)` (TypedEntry.kt:38): is this text something other than the start? */
  edited(t: string): boolean {
    return t.length > 0 && t !== this.start;
  }

  /** `takes(t)` (TypedEntry.kt:40-53): may this text be typed at all? */
  takes(t: string): boolean {
    if (searchBytes(t) > this.max) {
      return false;
    }
    if (this.text) {
      return true;
    }
    let dot = -1;
    for (let i = 0; i < t.length; i++) {
      const c = t.charCodeAt(i);
      if (c === MINUS) {
        if (i !== 0 || this.extras.indexOf('-') < 0) {
          return false;
        }
      } else if (c === DOT) {
        if (dot >= 0 || this.extras.indexOf('.') < 0) {
          return false;
        }
        dot = i;
      } else if (c >= ZERO && c <= NINE) {
        if (dot >= 0 && i - dot > this.decimals) {
          return false;
        }
      } else {
        return false;
      }
    }
    return true;
  }
}

/** `byteCut` (TypedEntry.kt:56-60): `s` with tail code points dropped until it fits. */
export function byteCut(s: string, max: number): string {
  let t = s;
  while (t.length > 0 && searchBytes(t) > max) {
    let end = t.length - 1;
    const low = t.charCodeAt(end);
    if (end > 0 && low >= LOW_MIN && low <= LOW_MAX) {
      const high = t.charCodeAt(end - 1);
      if (high >= HIGH_MIN && high <= HIGH_MAX) {
        end--;
      }
    }
    t = t.substring(0, end);
  }
  return t;
}

/**
 * `editorForm(info, ask)` (TypedEntry.kt:70-79): what the IME is told about the
 * field. The original writes an Android `EditorInfo`; the port's field is the
 * host's hidden `TextInput`, so this answers the `InputType` that field is given.
 *
 * The original's text arm is `TYPE_CLASS_TEXT or TYPE_TEXT_FLAG_NO_SUGGESTIONS`;
 * ArkUI's `InputType.Normal` is the text type and has no suggestions flag to
 * set, so that half has no counterpart. The number arm is `TYPE_CLASS_NUMBER`
 * with `TYPE_NUMBER_FLAG_SIGNED` / `TYPE_NUMBER_FLAG_DECIMAL` for what `extras`
 * allows: `InputType.Number` is digits only and `InputType.NUMBER_DECIMAL` is
 * digits and one decimal point, so `DECIMAL` is answered and `SIGNED` is not —
 * ArkUI has no signed number keyboard, and a `-` never reaches the field.
 *
 * The original's `imeOptions` (`IME_ACTION_DONE or IME_FLAG_NO_FULLSCREEN or
 * IME_FLAG_NO_EXTRACT_UI`) is the host field's `enterKeyType(EnterKeyType.Done)`
 * for the first flag and nothing for the other two — ArkUI has no fullscreen or
 * extract-UI IME mode to turn off.
 */
export function editorForm(ask: TypedAsk): InputType {
  if (ask.text) {
    return InputType.Normal;
  }
  return ask.extras.indexOf('.') >= 0 ? InputType.NUMBER_DECIMAL : InputType.Number;
}

/**
 * `TypedRun` (TypedEntry.kt:81-104): one typed entry — the text, the keyboard's
 * own overlay and the dialog it asks its question on.
 *
 * The original's `state` is a Compose `TextFieldState(ask.shown,
 * TextRange(ask.shown.length))`: the start text with all of it selected, so the
 * first thing typed replaces it, and `TypedCap` puts the caret at the end after
 * every change. The port has no Compose text field — the host's hidden
 * `TextInput` is what the IME types into, and the selection is that field's, so
 * `text` is what `cap` last accepted and `cap` is `TypedCap.transformInput`
 * (TypedEntry.kt:62-68) run over the buffer the field reports.
 */
export class TypedRun {
  readonly ask: TypedAsk;
  readonly over: Overlay;
  private textNow: string;
  /** `asking` (TypedEntry.kt:83). */
  asking: boolean = false;
  /** `ended` (TypedEntry.kt:85). */
  ended: boolean = false;
  /** `shows` (TypedEntry.kt:87). */
  shows: number = 0;
  /** `hides` (TypedEntry.kt:89). */
  hides: number = 0;
  /** `armed` (TypedEntry.kt:91). */
  armed: boolean = false;
  /** `fell` (TypedEntry.kt:92). */
  fell: boolean = false;
  /** `up` (TypedEntry.kt:93). */
  up: boolean = false;
  /** `leave` (TypedEntry.kt:94). */
  leave: (() => void) | null = null;
  /** `kept` (TypedEntry.kt:95). */
  kept: (() => void) | null = null;
  /** `dlg` (TypedEntry.kt:96). */
  readonly dlg: Overlay = new Overlay(OverKind.Dlg);
  /** `menu` (TypedEntry.kt:97). */
  readonly menu: Menu = new Menu();

  constructor(ask: TypedAsk, over: Overlay) {
    this.ask = ask;
    this.over = over;
    this.textNow = ask.shown;
  }

  /** `text` (TypedEntry.kt:99). */
  get text(): string {
    return this.textNow;
  }

  /** `edited` (TypedEntry.kt:101). */
  get edited(): boolean {
    return this.ask.edited(this.textNow);
  }

  /** `live` (TypedEntry.kt:103). */
  get live(): boolean {
    return !this.asking && !this.ended;
  }

  /**
   * `TypedCap.transformInput` (TypedEntry.kt:62-68) over `next`, the buffer the
   * field reports after the IME's own change; answers the text the field is
   * given back.
   *
   * A comma becomes a dot on a numeric ask that takes dots, a buffer the ask
   * does not take is reverted to what was held, and the caret goes to the end —
   * the host's field is told the selection, since the caret is the field's.
   */
  cap(next: string): string {
    let t = next;
    if (!this.ask.text && this.ask.extras.indexOf('.') >= 0) {
      t = t.split(',').join('.');
    }
    if (!this.ask.takes(t)) {
      t = this.textNow;
    }
    this.textNow = t;
    return t;
  }
}
