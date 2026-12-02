// Copyright 2026, GenieTerm. Apache-2.0.
import { build } from "esbuild";
import { mkdir, writeFile, copyFile } from "node:fs/promises";
import { basename, join } from "node:path";
import { deflateRawSync } from "node:zlib";

const outdir = join(process.argv[2], "editor");
const source = "node_modules/monaco-editor";
const vs = join(source, "esm/vs");
const { outputFiles } = await build({
  entryPoints: {
    main: "native/editor.js",
    common: join(vs, "editor/editor.worker.js"),
    css: join(vs, "language/css/css.worker.js"),
    html: join(vs, "language/html/html.worker.js"),
    json: join(vs, "language/json/json.worker.js"),
    typescript: join(vs, "language/typescript/ts.worker.js"),
  },
  bundle: true, platform: "browser", format: "iife", target: "safari15",
  loader: { ".ttf": "dataurl" },
  define: { "import.meta.url": '"genie-editor://assets/main.js"' },
  minify: true, outdir, write: false,
});
await mkdir(outdir, { recursive: true });
for (const file of outputFiles) {
  await writeFile(join(outdir, basename(file.path) + ".deflate"), deflateRawSync(file.contents));
}
await copyFile(join(source, "LICENSE"), join(outdir, "LICENSE"));
await copyFile(join(source, "ThirdPartyNotices.txt"), join(outdir, "ThirdPartyNotices.txt"));
