// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqEntryAsk.kt
// (GPL-3.0-or-later) — the keyboard entry an EQ field opens.
//
// What this file is. One declaration: the `TypedAsk` an EQ entry hands the host,
// which the host's keyboard answers. Nothing here draws or touches Compose.
//
// Fidelity notes.
//   * `fun EqEntry.ask()` is a Kotlin extension function, which ArkTS has no
//     counterpart for, so it is the free function `eqEntryAsk(e)`.
//   * `EqEntry`'s two function fields (`refusal` / `done`) are passed on as they
//     are; the port's `EqEntry` already carries them (EqRows.ets:198-228).

import { EqEntry } from './EqRows';
import { TypedAsk } from '../host/TypedEntry';

/** `EqEntry.ask()` (EqEntryAsk.kt:5). */
export function eqEntryAsk(e: EqEntry): TypedAsk {
  return new TypedAsk(e.title, e.start, e.text, e.extras, e.unit, e.decimals, e.min, e.max,
    e.refusal, e.done, e.reopen, e.adjust);
}
