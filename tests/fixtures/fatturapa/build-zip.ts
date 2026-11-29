// Test-only builder of ZIP archives (PKWARE APPNOTE 6.3.x structure the reader walks). Local headers, a central
// directory and an end record; every field a test wants to falsify is an override.
import { crc32, deflateRawSync } from "node:zlib";

export interface ZipSpec {
  name: string;
  data: Uint8Array | string;
  /** 0 = stored, 8 = deflate (default). */
  method?: 0 | 8;
  /** Raw bytes to put in place of the compressed data (a lying or truncated body). */
  rawBody?: Uint8Array;
  flags?: number;
  /** Method number written as is (to test an unsupported one). */
  methodOverride?: number;
  /** The central directory points this entry at the local header of the entry at this index. */
  pointAtEntry?: number;
  crc?: number;
  /** Declared sizes in the central directory, when a test wants them to lie. */
  declaredUncompressed?: number;
  declaredCompressed?: number;
}

const u16 = (n: number) => [n & 0xff, (n >>> 8) & 0xff];
const u32 = (n: number) => [n & 0xff, (n >>> 8) & 0xff, (n >>> 16) & 0xff, (n >>> 24) & 0xff];

export function buildZip(
  specs: ZipSpec[],
  opts: { comment?: string; zip64Locator?: boolean; disk?: number } = {},
): Uint8Array {
  const out: Uint8Array[] = [];
  let outLength = 0;
  const add = (...parts: (number[] | Uint8Array)[]) => {
    for (const part of parts) {
      const chunk = Uint8Array.from(part);
      out.push(chunk);
      outLength += chunk.length;
    }
  };
  const central: number[] = [];
  const offsets: number[] = [];
  for (const spec of specs) {
    const raw = typeof spec.data === "string" ? new TextEncoder().encode(spec.data) : spec.data;
    const method = spec.method ?? 8;
    const body = spec.rawBody ?? (method === 8 ? deflateRawSync(raw) : raw);
    const name = Array.from(new TextEncoder().encode(spec.name));
    const crc = spec.crc ?? crc32(raw);
    const flags = spec.flags ?? 0x0800;
    const usize = spec.declaredUncompressed ?? raw.length;
    const csize = spec.declaredCompressed ?? body.length;
    const offset = outLength;
    offsets.push(offset);
    add(
      [
        ...u32(0x04034b50),
        ...u16(20),
        ...u16(flags),
        ...u16(method),
        ...u32(0),
        ...u32(crc),
        ...u32(csize),
        ...u32(usize),
        ...u16(name.length),
        ...u16(0),
        ...name,
      ],
      body,
    );
    central.push(
      ...u32(0x02014b50),
      ...u16(20),
      ...u16(20),
      ...u16(flags),
      ...u16(spec.methodOverride ?? method),
      ...u32(0),
      ...u32(crc),
      ...u32(csize),
      ...u32(usize),
      ...u16(name.length),
      ...u16(0),
      ...u16(0),
      ...u16(0),
      ...u16(0),
      ...u32(0),
      ...u32(spec.pointAtEntry === undefined ? offset : offsets[spec.pointAtEntry]!),
      ...name,
    );
  }
  const cdOffset = outLength;
  add(central);
  if (opts.zip64Locator) add([...u32(0x07064b50), ...new Array(16).fill(0)]);
  const comment = Array.from(new TextEncoder().encode(opts.comment ?? ""));
  add([
    ...u32(0x06054b50),
    ...u16(opts.disk ?? 0),
    ...u16(0),
    ...u16(specs.length),
    ...u16(specs.length),
    ...u32(central.length),
    ...u32(cdOffset),
    ...u16(comment.length),
    ...comment,
  ]);
  return Buffer.concat(out);
}
