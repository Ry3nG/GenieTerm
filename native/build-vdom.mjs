// Copyright 2026, GenieTerm. Apache-2.0.
import { build } from "esbuild";
import { join } from "node:path";

// Only the desktop services are substituted. VDOM reconciliation, interaction,
// prop validation and event serialization use the shipped renderer.
const adapters = [
  "app/store/global", "app/store/wos", "app/store/wps", "app/store/wshclient", "app/store/wshclientapi",
  "app/store/wshrouter", "app/store/wshrpcutil", "util/endpoints", "util/platformutil", "app/element/markdown",
];
await build({
  entryPoints: ["native/vdom.tsx"], bundle: true, format: "iife", globalName: "GenieVDOM",
  alias: Object.fromEntries(adapters.map((name) => ["@/" + name, "./native/vdom-env.tsx"])),
  platform: "browser", target: "safari15", jsx: "automatic", minify: true,
  define: { "process.env.NODE_ENV": '"production"' },
  outfile: join(process.argv[2], "vdom.js"),
});
