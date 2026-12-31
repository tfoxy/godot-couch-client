import assert from "node:assert/strict";
import fs from "node:fs";
import { dirname, join } from "node:path";
import { listPck, pckEntryBytes } from "./lib/godot-pck.ts";

const bytes = fs.readFileSync(process.argv[2]);
const exportDir = dirname(process.argv[2]);
const platform = process.argv[3] ?? "windows";
assert(["windows", "linux"].includes(platform), `unexpected platform: ${platform}`);
const listing = listPck(bytes);
const files = new Map(listing.files.map((entry) => [entry.path, entry]));
const entry = process.env.COUCHCLIENT_LAYERED === "0" ? "shell/shell.gd" : "shell/session/entry.gd";
for (const path of entry === "shell/shell.gd" ? ["shell.gd"] : ["shell.gd", entry]) {
  assert(files.has(path), `missing entry script: ${path}`);
  assert.deepEqual(Buffer.from(pckEntryBytes(bytes, listing, files.get(path))),
    fs.readFileSync(new URL("../" + entry, import.meta.url)), "wrong entry in desktop export");
}
for (const path of [
  "project.binary",
  // ICU's line breaking data: without it Thai, Japanese and Chinese cannot break inside a sentence.
  "icudt_godot.dat",
  "shell.gd",
  "self_check.gd",
  "ext/rs_core.gdextension",
  "core_ext/couch_core.gdextension",
  ".godot/extension_list.cfg",
  "legal/LICENSE",
  "legal/NOTICE",
  "legal/scenewire/LICENSE",
  "legal/scenewire/NOTICE",
  "legal/godot/LICENSE",
  "legal/godot/COPYRIGHT",
  "legal/rs_core_ext/THIRD_PARTY_LICENSES.txt",
  "legal/core_ext/THIRD_PARTY_LICENSES.txt",
]) {
  assert(files.has(path), `missing shell resource: ${path}`);
  if (path.startsWith("legal/")) {
    assert(
      Buffer.from(pckEntryBytes(bytes, listing, files.get(path))).equals(fs.readFileSync(join(exportDir, path))),
      `packaged legal resource differs: ${path}`,
    );
  }
}
const descriptor = Buffer.from(
  pckEntryBytes(bytes, listing, files.get("ext/rs_core.gdextension")),
).toString("utf8");
assert.match(descriptor, platform === "windows"
  ? /^windows\.x86_64\s*=\s*"build\/windows\/x86_64\/rs_core_ext\.dll"$/m
  : /^linux\.release\.x86_64\s*=\s*"build\/librs_core_ext\.so"$/m);
const otherPlatforms = platform === "windows" ? /^(linux|android|web)\./m : /^(windows|android|web)\./m;
assert(!otherPlatforms.test(descriptor), descriptor);
const coreDescriptor = Buffer.from(
  pckEntryBytes(bytes, listing, files.get("core_ext/couch_core.gdextension")),
).toString("utf8");
assert.match(coreDescriptor, platform === "windows"
  ? /^windows\.x86_64\s*=\s*"build\/windows\/x86_64\/couch_core_ext\.dll"$/m
  : /^linux\.release\.x86_64\s*=\s*"build\/libcouch_core_ext\.so"$/m);
assert(!otherPlatforms.test(coreDescriptor), coreDescriptor);
const libraries = platform === "windows" ? ["rs_core_ext.dll", "couch_core_ext.dll"]
  : ["librs_core_ext.so", "libcouch_core_ext.so"];
for (const name of libraries) {
  const library = fs.statSync(join(exportDir, name), { throwIfNoEntry: false });
  assert(library?.isFile() && library.size > 0, `missing shell library: ${name}`);
}
const extensionList = Buffer.from(
  pckEntryBytes(bytes, listing, files.get(".godot/extension_list.cfg")),
).toString("utf8");
assert(extensionList.includes("res://ext/rs_core.gdextension"), extensionList);
assert(extensionList.includes("res://core_ext/couch_core.gdextension"), extensionList);
assert(!listing.files.some((entry) => /\.(dll|so|wasm)$/i.test(entry.path)));
assert(!listing.files.some((entry) => entry.path.startsWith("packs/demo/")));
console.log(JSON.stringify(listing, null, 2));
