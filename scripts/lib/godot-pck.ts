// A Godot `.pck` directory reader for the desktop build checks. Read from the engine source,
// `core/io/file_access_pack.cpp` (PackedSourcePCK::try_open_pack) and `file_access_pack.h`:
//
//   u32 magic "GDPC" (0x43504447), u32 format version (2 to 4), u32 major, minor, patch,
//   u32 pack flags (bit 0 encrypted directory, bit 1 relative file base, bit 2 sparse bundle),
//   u64 file base; v3 and v4: u64 directory offset (seek there); v2: 16 reserved u32;
//   then u32 file count and per file: u32 path length (padded), path bytes (NUL padded),
//   u64 offset, u64 size, 16 bytes md5, u32 flags (bit 0 encrypted, bit 1 removal, bit 2 delta).
//
// Only an unencrypted directory at the start of the file is read: the desktop exports write
// standalone `.pck` files, never embedded ones, and never encrypt them.

export interface PckEntry {
  path: string;
  offset: number;
  size: number;
  md5: string;
  flags: number;
}

export interface PckListing {
  formatVersion: number;
  engine: string;
  packFlags: number;
  /** absolute offset of the file data (an entry's bytes start at fileBase + offset) */
  fileBase: number;
  files: PckEntry[];
}

const MAGIC = 0x43504447;

export function listPck(bytes: Uint8Array): PckListing {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let at = 0;
  const u32 = (): number => {
    const v = view.getUint32(at, true);
    at += 4;
    return v;
  };
  const u64 = (): number => {
    const v = view.getBigUint64(at, true);
    at += 8;
    return Number(v);
  };
  if (u32() !== MAGIC)
    throw new Error("pck: bad magic (not a standalone GDPC file)");
  const formatVersion = u32();
  if (formatVersion < 2 || formatVersion > 4) {
    throw new Error(`pck: unsupported format version ${formatVersion}`);
  }
  const engine = `${u32()}.${u32()}.${u32()}`;
  const packFlags = u32();
  if (packFlags & 1) throw new Error("pck: encrypted directory");
  const fileBase = u64(); // standalone pack: relative-to-pack == absolute
  if (formatVersion >= 3) {
    at = u64();
  } else {
    at += 16 * 4;
  }
  const count = u32();
  const files: PckEntry[] = [];
  const decoder = new TextDecoder();
  for (let i = 0; i < count; i++) {
    const length = u32();
    const raw = bytes.subarray(at, at + length);
    at += length;
    const nul = raw.indexOf(0);
    const path = decoder.decode(nul >= 0 ? raw.subarray(0, nul) : raw);
    const offset = u64();
    const size = u64();
    const md5 = Buffer.from(bytes.subarray(at, at + 16)).toString("hex");
    at += 16;
    const flags = u32();
    files.push({ path, offset, size, md5, flags });
  }
  return { formatVersion, engine, packFlags, fileBase, files };
}

/** The bytes of one entry (an unencrypted standalone pack's data is stored uncompressed). */
export function pckEntryBytes(
  bytes: Uint8Array,
  listing: PckListing,
  entry: PckEntry,
): Uint8Array {
  const start = listing.fileBase + entry.offset;
  if (start + entry.size > bytes.length)
    throw new Error(`pck: ${entry.path} runs past the end of the pack`);
  return bytes.subarray(start, start + entry.size);
}
