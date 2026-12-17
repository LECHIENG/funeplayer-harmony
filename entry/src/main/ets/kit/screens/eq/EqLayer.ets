// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqLayer.kt
// (GPL-3.0-or-later) — the EQ page's layer, which is one forward to `RowsLayer`.
//
// What this file is. `EqLayer` takes the arguments of the generic rows layer in
// the same order and hands them over unchanged, with the EQ page's own types:
// `EqModel` / `EqDraw` / `EqLine`. The port's `RowsLayer` is a plain class
// (`music/settings/RowsLayer.ets`), so the forward is a factory that builds it
// with `R = EqLine` and `L = EqLook`; `onHold` is not optional here, as in the
// original.
//
// Nothing is wired: no host builds an EQ layer, and the EQ page still cannot be
// opened. The original's only caller is `MusicHost.kt:2380` (`EqPages`,
// :2373-2390), which answers the model (`eqOf`), the draw half and chrome
// (`types.eq.drawOf` / `types.eq.chromes`), the tap (`eqTap`) and the pane's
// hold (`types.eq.panes.getValue(m.id).hold(m.names[m.pivot], line, actsOf(m))`);
// the port has no `MusicHost`, and its host is `pages/Index.ets`.
//
// Fidelity notes.
//   * The arguments the port's `RowsLayer` does not take — `a`, `bands`,
//     `visible`, `frozen`, `snap`, `onBack` and `leavesLit` — fed the Compose
//     pieces that are not ported, so they are gone here; `track` and `scroll`
//     take the place of the `LazyListState` the original's layer scrolls.
//   * `live` is the original's `live` parameter.

import { Chrome } from '../../Chrome';
import { Track } from '../../touch/Scroll';
import { RowsLayer } from '../music/settings/RowsLayer';
import { EqDraw } from './EqDraw';
import { EqModel } from './EqModel';
import { EqLine, EqLook } from './EqPage';

/** `EqLayer(...)` (EqLayer.kt:10-25): an EQ page's rows layer. */
export function eqLayer(m: EqModel, draw: EqDraw, chrome: Chrome, track: Track,
  scroll: () => number, now: () => number, live: boolean, onTap: (line: EqLine) => void,
  onHold: (line: EqLine) => boolean): RowsLayer<EqLine, EqLook> {
  return new RowsLayer<EqLine, EqLook>(m, draw, chrome, track, scroll, now, live, onTap, onHold);
}
