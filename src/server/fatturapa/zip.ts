import { crc32, inflateRawSync } from "node:zlib";

/**
 * A bounded reader of ZIP archives of e-invoice files. It opens nothing but the bytes it is given: no file system, no
 * network, names are labels only. Limits (the lead's, 2026-11-29): at most 100 entries, 4 MiB per entry, 40 MiB in all,
 * a compression ratio of at most 100 to 1. Only stored and deflate entries; zip64, multi-disk, encrypted and nested
 * archives are refused. Inflate is bounded by the declared size and the result must match it and the CRC-32; entries must not overlap.
 */
export const ZIP_MAX_ENTRIES = 100;
export const ZIP_MAX_ENTRY_BYTES = 4_194_304;
export const ZIP_MAX_TOTAL_BYTES = 41_943_040;
export const ZIP_MAX_RATIO = 100;

export type ZipArchiveReason =
  "not_zip" | "zip64" | "multi_disk" | "too_many_entries" | "total_too_big" | "overlap";

export type ZipEntryReason =
  | "entry_too_big"
  | "ratio"
  | "size_mismatch"
  | "bad_crc"
  | "encrypted"
  | "unsupported_method"
  | "corrupt"
  | "unsafe_name"
  | "nested_zip";

/** The whole archive is refused. */
export class ZipError extends Error {
  readonly reason: ZipArchiveReason;
  constructor(reason: ZipArchiveReason) {
    super(`zip: ${reason}`);
    this.name = "ZipError";
    this.reason = reason;
  }
}

export interface ZipEntry {
  name: string;
  /** Present when the entry could be read. */
  bytes?: Uint8Array;
  /** Present when this entry alone is refused. */
  refused?: ZipEntryReason;
}

const EOCD_SIG = 0x06054b50;
const ZIP64_LOCATOR_SIG = 0x07064b50;
const CD_SIG = 0x02014b50;
const LOCAL_SIG = 0x04034b50;
const EOCD_MIN = 22;
const MAX_COMMENT = 0xffff;

function view(bytes: Uint8Array): DataView {
  return new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
}

function findEocd(bytes: Uint8Array, dv: DataView): number {
  const from = Math.max(0, bytes.length - EOCD_MIN - MAX_COMMENT);
  for (let pos = bytes.length - EOCD_MIN; pos >= from; pos--) {
    if (dv.getUint32(pos, true) !== EOCD_SIG) continue;
    const commentLength = dv.getUint16(pos + 20, true);
    if (pos + EOCD_MIN + commentLength === bytes.length) return pos;
  }
  throw new ZipError("not_zip");
}

function cleanName(raw: Uint8Array, utf8: boolean): string {
  const decoded = new TextDecoder(utf8 ? "utf-8" : "latin1").decode(raw);
  return decoded.replace(/[\u0000-\u001f\u007f]/g, "?").slice(0, 200);
}

const unsafeName = (name: string) =>
  name.startsWith("/") ||
  name.startsWith("\\") ||
  /^[a-zA-Z]:/.test(name) ||
  name.split(/[\\/]/).includes("..") ||
  name.includes("?");

function inflateEntry(
  data: Uint8Array,
  method: number,
  declared: number,
  crc: number,
): { bytes: Uint8Array } | { refused: ZipEntryReason } {
  let out: Uint8Array;
  if (method === 0) {
    out = data;
  } else {
    try {
      // The bound is the declared size: a body that inflates past it throws, so memory stays within the entry limit.
      const inflated = inflateRawSync(data, { maxOutputLength: Math.max(declared, 1) });
      out = new Uint8Array(inflated.buffer, inflated.byteOffset, inflated.length);
    } catch (error) {
      const code = (error as { code?: string }).code;
      return { refused: code === "ERR_BUFFER_TOO_LARGE" ? "size_mismatch" : "corrupt" };
    }
  }
  if (out.length !== declared) return { refused: "size_mismatch" };
  if (crc32(out) !== crc) return { refused: "bad_crc" };
  return { bytes: out };
}

/** Reads every entry of the archive. A structural problem throws ZipError; a bad entry is marked `refused`. */
export function readZip(
  bytes: Uint8Array,
  maxTotalBytes: number = ZIP_MAX_TOTAL_BYTES,
): { entries: ZipEntry[]; totalBytes: number } {
  if (bytes.length < EOCD_MIN) throw new ZipError("not_zip");
  const dv = view(bytes);
  const eocd = findEocd(bytes, dv);
  if (eocd >= 20 && dv.getUint32(eocd - 20, true) === ZIP64_LOCATOR_SIG)
    throw new ZipError("zip64");
  const disk = dv.getUint16(eocd + 4, true);
  const cdDisk = dv.getUint16(eocd + 6, true);
  const onDisk = dv.getUint16(eocd + 8, true);
  const total = dv.getUint16(eocd + 10, true);
  const cdSize = dv.getUint32(eocd + 12, true);
  const cdOffset = dv.getUint32(eocd + 16, true);
  if (total === 0xffff || cdSize === 0xffffffff || cdOffset === 0xffffffff) {
    throw new ZipError("zip64");
  }
  if (disk !== 0 || cdDisk !== 0 || onDisk !== total) throw new ZipError("multi_disk");
  if (total > ZIP_MAX_ENTRIES) throw new ZipError("too_many_entries");
  if (cdOffset + cdSize > eocd) throw new ZipError("not_zip");

  const entries: ZipEntry[] = [];
  let pos = cdOffset;
  let written = 0;
  const ranges: [number, number][] = [];
  for (let i = 0; i < total; i++) {
    if (pos + 46 > eocd || dv.getUint32(pos, true) !== CD_SIG) throw new ZipError("not_zip");
    const flags = dv.getUint16(pos + 8, true);
    const method = dv.getUint16(pos + 10, true);
    const crc = dv.getUint32(pos + 16, true);
    const csize = dv.getUint32(pos + 20, true);
    const usize = dv.getUint32(pos + 24, true);
    const nameLength = dv.getUint16(pos + 28, true);
    const extraLength = dv.getUint16(pos + 30, true);
    const commentLength = dv.getUint16(pos + 32, true);
    const localOffset = dv.getUint32(pos + 42, true);
    if (csize === 0xffffffff || usize === 0xffffffff || localOffset === 0xffffffff) {
      throw new ZipError("zip64");
    }
    const nameEnd = pos + 46 + nameLength;
    if (nameEnd + extraLength + commentLength > eocd) throw new ZipError("not_zip");
    const name = cleanName(bytes.subarray(pos + 46, nameEnd), (flags & 0x0800) !== 0);
    pos = nameEnd + extraLength + commentLength;
    if (name.endsWith("/")) continue; // a folder

    const refuse = (refused: ZipEntryReason): void => {
      entries.push({ name, refused });
    };
    if (unsafeName(name)) {
      refuse("unsafe_name");
      continue;
    }
    if (flags & 0x0001) {
      refuse("encrypted");
      continue;
    }
    if (method !== 0 && method !== 8) {
      refuse("unsupported_method");
      continue;
    }
    if (usize > ZIP_MAX_ENTRY_BYTES) {
      refuse("entry_too_big");
      continue;
    }
    if (usize > 1024 && usize / Math.max(csize, 1) > ZIP_MAX_RATIO) {
      refuse("ratio");
      continue;
    }
    if (localOffset + 30 > cdOffset || dv.getUint32(localOffset, true) !== LOCAL_SIG) {
      refuse("corrupt");
      continue;
    }
    const dataStart =
      localOffset +
      30 +
      dv.getUint16(localOffset + 26, true) +
      dv.getUint16(localOffset + 28, true);
    if (dataStart + csize > cdOffset) {
      refuse("corrupt");
      continue;
    }
    // Two entries may never share bytes of the archive: one body listed many times would multiply what it opens to.
    const end = dataStart + csize;
    if (ranges.some(([a, b]) => localOffset < b && a < end)) throw new ZipError("overlap");
    ranges.push([localOffset, end]);
    const result = inflateEntry(bytes.subarray(dataStart, dataStart + csize), method, usize, crc);
    if ("refused" in result) {
      refuse(result.refused);
      continue;
    }
    written += result.bytes.length;
    if (written > maxTotalBytes) throw new ZipError("total_too_big");
    const nested =
      name.toLowerCase().endsWith(".zip") ||
      (result.bytes.length > 3 &&
        result.bytes[0] === 0x50 &&
        result.bytes[1] === 0x4b &&
        result.bytes[2] === 0x03 &&
        result.bytes[3] === 0x04);
    if (nested) refuse("nested_zip");
    else entries.push({ name, bytes: result.bytes });
  }
  return { entries, totalBytes: written };
}
