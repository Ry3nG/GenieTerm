// Copyright 2026, GenieTerm. Apache-2.0.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream, mkdirSync } from "node:fs";

// Pinned to the SHA-256 reported by GitHub for each public asset.
const checksums = {
  "GenieTerm-win32-x64-1.8.0.exe": "027a9b9840fee73b68ac3a01458b996e4d460d3277a97cc9f910971fbb113e4a",
  "GenieTerm-linux-x64-1.8.0.deb": "03209cb8ad1e37345ceed90e6fbc264d7cbd0d3cdc3cd15fab21fb695e4ccb24",
  "GenieTerm-win32-x64-1.8.1.exe": "c8f526b52667ccd4f523853b4410a3a6c7daf838e578081f95e428311ccef61d",
  "GenieTerm-linux-x64-1.8.1.deb": "82fe16a3a2452b9f2a88b1ede04c24e2e1be0ce3296b56aba00cb0f84ec37426",
  "GenieTerm-win32-x64-1.8.1.zip": "1c4c4d460b45add675b4080efab0857ca9e6d45ea0dbce265bbee7a188d8226e",
  "latest.yml": "ad5bdc973e2811fe0304929a623c3f2bbc9f1d5a8739df7f9870eac1f1943ac5"
};
const platform = process.argv[2];
assert(["win32", "linux"].includes(platform) && platform === process.platform);
mkdirSync("make", { recursive: true });
for (const version of ["1.8.0", "1.8.1"]) {
  const prefix = `GenieTerm-${platform}-x64-${version}`;
  const files = platform === "linux" ? [prefix + ".deb"] : [prefix + ".exe"];
  if (platform === "win32" && version === "1.8.1") files.push(prefix + ".zip", "latest.yml");
  for (const name of files) {
    const url = `https://github.com/Ry3nG/GenieTerm/releases/download/v${version}/${name}`;
    const path = "make/" + name;
    execFileSync("curl", ["-fsSL", "--retry", "5", "--retry-all-errors", url, "-o", path]);
    const hash = createHash("sha256");
    for await (const chunk of createReadStream(path)) hash.update(chunk);
    assert.equal(hash.digest("hex"), checksums[name], name);
    console.log(name, checksums[name]);
  }
}
