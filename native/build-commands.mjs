// Copyright 2026, GenieTerm. Apache-2.0.
import { build } from "esbuild";
import { copyFileSync, readdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const output = process.argv[2];
const fig = dirname(fileURLToPath(import.meta.resolve("@withfig/autocomplete")));
await build({
  entryPoints: ["native/commands.ts"], bundle: true, format: "iife", globalName: "GenieCommands",
  alias: { "@": "./frontend" }, target: "safari15",
  // Vite's dynamic import hook is replaced by a native read of a single static spec.
  define: { "import.meta.glob": "emptyGlob" }, banner: { js: "function emptyGlob() { return {}; }" },
  outfile: join(output, "commands.js")
});

// Store data only. Each request reads one slice without evaluating third-party spec code in the app.
const index = Object.create(null);
const chunks = [];
let offset = 0;
for (const name of readdirSync(fig)) {
  if (!name.endsWith(".js") || name === "index.js") continue;
  const { default: spec } = await import(pathToFileURL(join(fig, name)));
  if (!spec || typeof spec !== "object") continue;
  const data = Buffer.from(JSON.stringify(spec));
  index[name.slice(0, -3)] = [offset, data.length];
  offset += data.length;
  chunks.push(data);
}
writeFileSync(join(output, "fig-data"), Buffer.concat(chunks));
writeFileSync(join(output, "fig-index.json"), JSON.stringify(index));
copyFileSync(join(fig, "..", "LICENSE"), join(output, "Fig-License.txt"));
