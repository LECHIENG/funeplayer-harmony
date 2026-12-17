// Ported 1:1 from kit/kit/.../kit/Layout.kt (`Edges`, lines 14-20)
// (GPL-3.0-or-later). The rest of Layout.kt is Modifier / layout work that the
// HarmonyOS port does not need.

/** An integer rectangle, as `Edges` in the original. */
export class Edges {
  readonly x0: number;
  readonly y0: number;
  readonly x1: number;
  readonly y1: number;

  constructor(x0: number, y0: number, x1: number, y1: number) {
    this.x0 = x0;
    this.y0 = y0;
    this.x1 = x1;
    this.y1 = y1;
  }

  get w(): number {
    return this.x1 - this.x0;
  }

  get h(): number {
    return this.y1 - this.y0;
  }

  same(o: Edges): boolean {
    return this.x0 === o.x0 && this.y0 === o.y0 && this.x1 === o.x1 && this.y1 === o.y1;
  }

  and(o: Edges): Edges {
    return new Edges(Math.max(this.x0, o.x0), Math.max(this.y0, o.y0),
      Math.min(this.x1, o.x1), Math.min(this.y1, o.y1));
  }

  toString(): string {
    return `Edges(${this.x0}, ${this.y0}, ${this.x1}, ${this.y1})`;
  }
}
