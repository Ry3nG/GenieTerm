// Copyright 2026, GenieTerm. Apache-2.0.
import { execFileSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("../", import.meta.url));
const logo = join(root, "assets/logo");
const temp = mkdtempSync(join(tmpdir(), "genieterm-icon-"));
const iconset = join(temp, "GenieTerm.iconset");

function png(source, destination, size) {
  execFileSync("sips", ["-s", "format", "png", "-z", String(size), String(size), source, "--out", destination]);
}

try {
  mkdirSync(iconset);
  for (const variant of ["default", "black", "white"]) {
    const source = join(logo, `genieterm-logo-${variant}.svg`);
    const stem = variant === "default" ? "genieterm-logo" : `genieterm-logo-${variant}`;
    png(source, join(logo, stem + "-1024.png"), 1024);
    if (variant !== "default") png(source, join(logo, stem + ".png"), 512);
  }

  const master = join(logo, "genieterm-logo-1024.png");
  copyFileSync(master, join(root, "assets/genieterm-logo.png"));
  copyFileSync(master, join(root, "film/public/brand/genieterm-logo-1024.png"));
  copyFileSync(join(logo, "genieterm-logo-default.svg"), join(root, "site/img/logo.svg"));
  for (const size of [16, 32, 128, 256, 512]) {
    png(master, join(iconset, `icon_${size}x${size}.png`), size);
    png(master, join(iconset, `icon_${size}x${size}@2x.png`), size * 2);
  }
  execFileSync("iconutil", ["-c", "icns", iconset, "-o", join(root, "build/icon.icns")]);
} finally {
  rmSync(temp, { recursive: true, force: true });
}
