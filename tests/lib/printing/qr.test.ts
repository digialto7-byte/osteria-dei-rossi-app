import { encode } from "uqr";
import { describe, expect, it } from "vitest";
import { qrPath } from "@/lib/printing/qr";

/** The dark cells a path paints, from its runs "M x y h w v1 h-w z". */
function cells(d: string): Set<string> {
  const out = new Set<string>();
  for (const m of d.matchAll(/M(\d+) (\d+)h(\d+)v1h-\d+z/g)) {
    const [x, y, w] = [Number(m[1]), Number(m[2]), Number(m[3])];
    for (let i = 0; i < w; i++) out.add(`${x + i},${y}`);
  }
  return out;
}

describe("qrPath", () => {
  const url = "https://app.example.test/produzione/1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed";

  it("paints exactly the dark modules of the QR matrix (error correction M, no border)", () => {
    const { size, d } = qrPath(url);
    const { size: expected, data } = encode(url, { ecc: "M", border: 0 });
    expect(size).toBe(expected);
    const painted = cells(d);
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) expect(painted.has(`${x},${y}`)).toBe(data[y]![x]);
    }
  });

  it("has the three finder patterns' dark corners", () => {
    const { size, d } = qrPath(url);
    const painted = cells(d);
    for (const [x, y] of [
      [0, 0],
      [size - 1, 0],
      [0, size - 1],
    ]) {
      expect(painted.has(`${x},${y}`)).toBe(true);
    }
  });

  it("is deterministic and a plain path (no script, no external reference)", () => {
    expect(qrPath(url)).toEqual(qrPath(url));
    expect(qrPath(url).d).toMatch(/^(M\d+ \d+h\d+v1h-\d+z)+$/);
  });

  it("a longer text gives a larger code", () => {
    expect(qrPath(url + "?x=" + "a".repeat(80)).size).toBeGreaterThan(qrPath(url).size);
  });
});
