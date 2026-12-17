// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqPaint.kt
// (GPL-3.0-or-later) — the EQ page's painter.
//
// What this file is. `EqPaint` is the whole of `EqPaint.kt`: a `RowsPaint` over
// `EqDraw`, nothing else. The original's constructor takes `d`, `chrome`, `item`,
// `bands` and `accent` and forwards them, and so does this one.
//
// Nothing is wired: no host builds one, and the EQ layer (`EqLayer.kt`, which
// only forwards to `RowsLayer`) has no port counterpart.

import { Chrome } from '../../Chrome';
import { Band } from '../../Ground';
import { RowsPaint } from '../music/settings/RowsPaint';
import { EqLine, EqLook } from './EqPage';
import { EqDraw } from './EqDraw';

/** `EqPaint` (EqPaint.kt:8-15): an EQ page as a `PagePaint`. */
export class EqPaint extends RowsPaint<EqLine, EqLook> {
  constructor(d: EqDraw, chrome: Chrome, item: number, bands: Band[], accent: number) {
    super(d, chrome, item, bands, accent);
  }
}
