// Ported 1:1 from kit/screens/.../music/overlay/TrackInfo.kt (21 lines)
// (GPL-3.0-or-later).
//
// The read-only info sheet's lines: the track's own tag lines, plus one line for
// the file's path when it has one. The path is shortened with the folder
// breadcrumb's `fitPath`, measured with an injected `width64` so this file stays
// free of font machinery.

import { Tok } from '../../../../gen/Tok';
import { Scale } from '../../../Fonts';
import { pen64 } from '../../../Layout';
import { TrackInfo } from '../../../api/Library';
import { PATH_DOTS, PATH_JOIN, fitPath } from '../hub/Folders';

const SEP = '/';

/** `InfoLines`: the lines to show, and which row is the path. */
export class InfoLines {
  readonly lines: string[];
  readonly pathRow: number;

  constructor(lines: string[], pathRow: number) {
    this.lines = lines;
    this.pathRow = pathRow;
  }
}

/** `infoMax64(s)`: the width one info line may take, in pen units. */
export function infoMax64(s: Scale): number {
  return pen64(s.w - Tok.edge, s.ppu) - pen64(Tok.edge, s.ppu);
}

/** `infoLines(info, max64, width64)`: the tag lines, then the fitted path. */
export function infoLines(info: TrackInfo, max64: number,
  width64: (s: string) => number): InfoLines {
  if (info.path.length === 0) {
    return new InfoLines(info.lines, -1);
  }
  const path = fitPath(info.path.split(SEP).join(PATH_JOIN), max64, PATH_DOTS, width64);
  return new InfoLines(info.lines.concat([path]), info.lines.length);
}
