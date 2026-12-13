import { describe, expect, it } from "vitest";
import {
  batchQrUrl,
  labelPage,
  lengthFromPx,
  pageBox,
  pm,
  pmmValue,
  printCss,
  scaledMm,
  suggestedScale,
} from "@/lib/printing/sheet";

// Label printing (plan 2026-12-13 §2, ADR-052): the page is exactly the label, in scaled mm, never "fit to page".
describe("scaledMm and pageBox", () => {
  it("100 % keeps the size; other scales multiply it, rounded up to 0.1 mm", () => {
    expect(scaledMm(62, 100)).toBe(62);
    expect(scaledMm(62, 95)).toBe(58.9);
    expect(scaledMm(40, 150)).toBe(60);
    expect(scaledMm(33.3, 97)).toBe(32.4);
    expect(scaledMm(41, 103)).toBe(42.3);
    expect(scaledMm(62, 97)).toBe(60.2);
  });

  it("the @page box is never smaller than the printed page, for every length and scale in range (no blank second label)", () => {
    for (let length = 25; length <= 120; length++) {
      for (let scale = 50; scale <= 200; scale++) {
        const box = pageBox(labelPage(length, scale));
        const exactW = (62 * scale) / 100;
        const exactL = (length * scale) / 100;
        if (box.width < exactW - 1e-9 || box.length < exactL - 1e-9)
          throw new Error(`${length}/${scale}`);
        if (box.width - exactW > 0.1 || box.length - exactL > 0.1)
          throw new Error(`too large ${length}/${scale}`);
      }
    }
  });

  it("the label page is 62 mm wide and the venue's length", () => {
    expect(labelPage(40, 100)).toEqual({ widthMm: 62, lengthMm: 40, scalePct: 100 });
    expect(pageBox(labelPage(40, 50))).toEqual({ width: 31, length: 20 });
  });
});

describe("printCss", () => {
  const css = printCss(labelPage(40, 100));

  it("sets @page to exactly 62 mm × the length with no margin, in print only", () => {
    expect(css).toContain("@media print{@page{size:62mm 40mm;margin:0}");
  });

  it("scales the @page with the setting", () => {
    expect(printCss(labelPage(50, 90))).toContain("@page{size:55.8mm 45mm;margin:0}");
  });

  it("hides every other child of body in print, and the sheet on screen", () => {
    expect(css).toContain("body>*:not([data-print-sheet]){display:none!important}");
    expect(css.startsWith("[data-print-sheet]{display:none}")).toBe(true);
  });

  it("one page per label: a page break after each but the last", () => {
    expect(css).toContain("break-after:page");
    expect(css).toContain("[data-print-page]:last-child{break-after:auto");
  });

  it("never asks the browser to fit or zoom", () => {
    expect(css).not.toMatch(/zoom|fit|scale\(/);
  });
});

describe("pm and pmmValue", () => {
  it("every size is a multiple of the scaled millimetre", () => {
    expect(pm(3.2)).toBe("calc(var(--pmm) * 3.2)");
    expect(pmmValue(100)).toBe("1mm");
    expect(pmmValue(95)).toBe("0.95mm");
  });
});

describe("suggestedScale", () => {
  it("a 50 mm ruler that measures 52 mm at 100 % suggests 96 %", () => {
    expect(suggestedScale(100, 52)).toBe(96);
  });

  it("starts from the current scale", () => {
    expect(suggestedScale(96, 50)).toBe(96);
    expect(suggestedScale(90, 45)).toBe(100);
  });

  it("clamps to the setting's range: a 6× print suggests the minimum, not 17 %", () => {
    expect(suggestedScale(100, 300)).toBe(50);
    expect(suggestedScale(100, 10)).toBe(200);
  });

  it("no measure, or nonsense: no suggestion", () => {
    expect(suggestedScale(100, Number.NaN)).toBeNull();
    expect(suggestedScale(100, 0)).toBeNull();
    expect(suggestedScale(100, -5)).toBeNull();
  });
});

describe("lengthFromPx", () => {
  it("turns a measured height into whole mm, rounded up, at least the minimum", () => {
    expect(lengthFromPx(378, 30)).toBe(101);
    expect(lengthFromPx(10, 30)).toBe(30);
  });
});

describe("batchQrUrl", () => {
  it("carries only the batch id, on the app's origin", () => {
    expect(batchQrUrl("https://app.example.test", "1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed")).toBe(
      "https://app.example.test/produzione/1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed",
    );
  });

  it("ignores a trailing slash and escapes the id", () => {
    expect(batchQrUrl("https://a.test/", "x y")).toBe("https://a.test/produzione/x%20y");
  });
});
