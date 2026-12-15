import assert from "node:assert/strict";
import fs from "node:fs";
import { pathToFileURL } from "node:url";

const { listPck, pckEntryBytes } = await import(pathToFileURL(process.argv[3]));
const bytes = fs.readFileSync(process.argv[2]);
const listing = listPck(bytes);
for (const entry of listing.files) {
  assert(!/\.(so|dll|dylib|wasm|gdextension)$/i.test(entry.path), entry.path);
  const magic = Buffer.from(
    pckEntryBytes(bytes, listing, entry).subarray(0, 4),
  );
  assert(!["7f454c46", "0061736d"].includes(magic.toString("hex")), entry.path);
  assert(!magic.subarray(0, 2).equals(Buffer.from("MZ")), entry.path);
}
assert(listing.files.some((entry) => entry.path === "packs/demo/entry.tscn.remap"));
assert(listing.files.some((entry) => entry.path === "packs/demo/recording.rs24"));
assert(
  !listing.files.some((entry) => entry.path.split("/").includes("receiver")),
  "demo pack contains a receiver directory",
);
console.log(JSON.stringify(listing, null, 2));
