import { deflateRawSync } from "node:zlib";
import { describe, expect, it } from "vitest";
import {
  ZIP_MAX_ENTRIES,
  ZIP_MAX_ENTRY_BYTES,
  ZIP_MAX_TOTAL_BYTES,
  ZipError,
  readZip,
} from "@/server/fatturapa/zip";
import { buildZip } from "../../fixtures/fatturapa/build-zip";

const enc = new TextEncoder();
const text = (b: Uint8Array | undefined) => new TextDecoder().decode(b);

function reasonOf(bytes: Uint8Array): string {
  try {
    readZip(bytes);
  } catch (error) {
    expect(error).toBeInstanceOf(ZipError);
    return (error as ZipError).reason;
  }
  throw new Error("expected readZip to throw");
}

describe("readZip", () => {
  it("returns deflated and stored entries byte for byte", () => {
    const zip = buildZip([
      { name: "a.xml", data: "<a>uno</a>" },
      { name: "b.xml.p7m", data: "due", method: 0 },
    ]);
    const { entries } = readZip(zip);
    expect(entries.map((e) => e.name)).toEqual(["a.xml", "b.xml.p7m"]);
    expect(text(entries[0]!.bytes)).toBe("<a>uno</a>");
    expect(text(entries[1]!.bytes)).toBe("due");
  });

  it("skips directory entries and ignores a trailing archive comment", () => {
    const zip = buildZip(
      [
        { name: "cartella/", data: "", method: 0 },
        { name: "a.xml", data: "x" },
      ],
      {
        comment: "ciao",
      },
    );
    expect(readZip(zip).entries.map((e) => e.name)).toEqual(["a.xml"]);
  });

  it("refuses bytes that are not a zip", () => {
    expect(reasonOf(enc.encode("not a zip at all"))).toBe("not_zip");
    expect(reasonOf(new Uint8Array(0))).toBe("not_zip");
  });

  it("refuses a truncated archive", () => {
    const zip = buildZip([{ name: "a.xml", data: "<a/>" }]);
    expect(reasonOf(zip.slice(0, zip.length - 30))).toBe("not_zip");
  });

  it("refuses zip64 and multi-disk archives", () => {
    expect(reasonOf(buildZip([{ name: "a.xml", data: "x" }], { zip64Locator: true }))).toBe(
      "zip64",
    );
    expect(reasonOf(buildZip([{ name: "a.xml", data: "x" }], { disk: 1 }))).toBe("multi_disk");
  });

  it("refuses an archive with too many entries before reading any", () => {
    const specs = Array.from({ length: ZIP_MAX_ENTRIES + 1 }, (_, i) => ({
      name: `f${i}.xml`,
      data: "x",
      method: 0 as const,
    }));
    expect(reasonOf(buildZip(specs))).toBe("too_many_entries");
  });

  it("refuses an entry whose declared size is over the per-file limit, without inflating it", () => {
    const big = new Uint8Array(ZIP_MAX_ENTRY_BYTES + 1);
    const { entries } = readZip(
      buildZip([
        { name: "bomb.xml", data: big },
        { name: "ok.xml", data: "x" },
      ]),
    );
    expect(entries[0]!.refused).toBe("entry_too_big");
    expect(entries[1]!.refused).toBeUndefined();
  });

  it("refuses a high compression ratio (zip bomb) per entry", () => {
    const zeros = new Uint8Array(3 * 1024 * 1024);
    const { entries } = readZip(buildZip([{ name: "z.xml", data: zeros }]));
    expect(entries[0]!.refused).toBe("ratio");
  });

  it("does not trust the header: a body that inflates past its declared size is refused", () => {
    const real = new Uint8Array(200_000).map((_, i) => (i * 7919) % 251);
    const { entries } = readZip(
      buildZip([{ name: "liar.xml", data: real, declaredUncompressed: 100 }]),
    );
    expect(entries[0]!.refused).toBe("size_mismatch");
  });

  it("refuses a wrong checksum", () => {
    const { entries } = readZip(buildZip([{ name: "a.xml", data: "<a/>", crc: 123 }]));
    expect(entries[0]!.refused).toBe("bad_crc");
  });

  it("refuses an encrypted entry and an unsupported method per entry", () => {
    const { entries } = readZip(
      buildZip([
        { name: "enc.xml", data: "x", flags: 0x0801 },
        { name: "bz.xml", data: "x", rawBody: enc.encode("x") },
      ]),
    );
    expect(entries[0]!.refused).toBe("encrypted");
    // method 8 with a body that is not deflate data
    expect(entries[1]!.refused).toBe("corrupt");
  });

  it("refuses unsafe names per entry and keeps the others", () => {
    const { entries } = readZip(
      buildZip([
        { name: "../evil.xml", data: "x" },
        { name: "/abs.xml", data: "x" },
        { name: "ok.xml", data: "x" },
      ]),
    );
    expect(entries.map((e) => e.refused)).toEqual(["unsafe_name", "unsafe_name", undefined]);
  });

  it("refuses a nested zip entry", () => {
    const inner = buildZip([{ name: "a.xml", data: "x" }]);
    const { entries } = readZip(buildZip([{ name: "inner.zip", data: inner }]));
    expect(entries[0]!.refused).toBe("nested_zip");
  });

  it("stops an archive whose entries add up to more than the total limit", () => {
    // Each entry is below the per-file limit and the ratio; random-ish data does not compress.
    const chunk = new Uint8Array(ZIP_MAX_ENTRY_BYTES).map((_, i) => (i * 2654435761) >>> 24);
    const n = Math.ceil(ZIP_MAX_TOTAL_BYTES / ZIP_MAX_ENTRY_BYTES) + 1;
    const specs = Array.from({ length: n }, (_, i) => ({
      name: `f${i}.xml`,
      data: chunk,
      method: 0 as const,
    }));
    expect(reasonOf(buildZip(specs))).toBe("total_too_big");
  });

  it("reads a body that deflate would only accept with the right bound", () => {
    const data = enc.encode(
      Array.from({ length: 400 }, (_, i) => `<r n="${i * 37}">riga ${i}</r>`).join(""),
    );
    expect(deflateRawSync(data).length).toBeLessThan(data.length);
    const { entries } = readZip(buildZip([{ name: "a.xml", data }]));
    expect(entries[0]!.bytes).toEqual(data);
  });

  it("refuses an archive whose entries share bytes (one body listed many times)", () => {
    const zip = buildZip([
      { name: "a.xml", data: "<a/>" },
      { name: "b.xml", data: "<a/>", pointAtEntry: 0 },
    ]);
    expect(reasonOf(zip)).toBe("overlap");
  });

  it("refuses an unsupported compression method per entry", () => {
    const { entries } = readZip(
      buildZip([{ name: "a.xml", data: "x", methodOverride: 12, rawBody: enc.encode("x") }]),
    );
    expect(entries[0]!.refused).toBe("unsupported_method");
  });

  it("refuses an inner archive hidden under an xml name, by its content", () => {
    const inner = buildZip([{ name: "a.xml", data: "x" }]);
    const { entries } = readZip(buildZip([{ name: "fattura.xml", data: inner }]));
    expect(entries[0]!.refused).toBe("nested_zip");
  });

  it("reports the bytes it opened, and honours a smaller budget", () => {
    const zip = buildZip([{ name: "a.xml", data: "0123456789" }]);
    expect(readZip(zip).totalBytes).toBe(10);
    expect(() => readZip(zip, 5)).toThrow(ZipError);
  });
});
