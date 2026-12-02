// Copyright 2026, GenieTerm. Apache-2.0.
// node native/tests/benchmark.mjs --native "/path/GenieTerm Native.app" --electron /Applications/GenieTerm.app --tabs 1,10 --runs 3 --out results.json [--pixels /path/to/pixels]
import { execFile, spawn } from "node:child_process";
import { constants, closeSync, existsSync, mkdirSync, mkdtempSync, openSync, readFileSync, readdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs, promisify } from "node:util";
import { setTimeout as sleep } from "node:timers/promises";

const exec = promisify(execFile);
const directory = dirname(fileURLToPath(import.meta.url));
const python = "/usr/bin/python3";
const { values: args } = parseArgs({ options: { "keep-position": { type: "boolean" }, ...Object.fromEntries(
  ["native", "electron", "pixels", "out", "runs", "tabs"].map((name) => [name, { type: "string" }])
) } });
if (args["keep-position"] && args.pixels) throw Error("Frame capture requires window placement.");
const apps = ["native", "electron"].filter((kind) => args[kind]);
const tabCounts = (args.tabs ?? "1").split(",").map(Number);
const repetitions = Number(args.runs ?? 1);
if (!apps.length || !args.out || !Number.isSafeInteger(repetitions) || repetitions < 1 ||
  tabCounts.some((n) => !Number.isSafeInteger(n) || n < 1 || n > 16)) {
  throw Error("Provide --out and --native and/or --electron, --tabs 1,10 and --runs N");
}
const destination = resolve(args.out);
const workload = join(directory, "workload.py");
const toolDirectory = !args.pixels && !args["keep-position"] && mkdtempSync(join(tmpdir(), "gt-native-probe-"));
const windowProbe = args.pixels ? resolve(args.pixels) : toolDirectory ? join(toolDirectory, "pixels") : null;
if (toolDirectory) {
  process.once("exit", () => rmSync(toolDirectory, { recursive: true, force: true }));
  await exec("xcrun", ["swiftc", "-O", "-parse-as-library", join(directory, "pixels.swift"), "-o", windowProbe]);
}
const shQuote = (s) => "'" + s.replaceAll("'", "'\\''") + "'";
const rc = `PS1='%# '
RPROMPT=''
autoload -Uz add-zle-hook-widget
_gt_ready() { /bin/stty size </dev/tty > "$HOME/ready-$$"; }
_gt_submit() {
  local line
  IFS= read -r -u "$1" line || return
  zle -I
  eval "$line" </dev/tty >/dev/tty 2>&1
  zle -R
}
_gt_fifo="$HOME/fifo-$$"
/usr/bin/mkfifo -m 600 "$_gt_fifo" || return
exec {_gt_fd}<>"$_gt_fifo"
zle -F "$_gt_fd" _gt_submit
add-zle-hook-widget line-init _gt_ready
`;

let stopping = false;
for (const signal of ["SIGTERM", "SIGINT"]) process.once(signal, () => { stopping = true; });
async function poll(label, check, timeout = 45000) {
  const end = Date.now() + timeout;
  do {
    if (stopping) throw Error("Benchmark interrupted");
    const value = await check();
    if (value) return value;
    await sleep(75);
  } while (Date.now() < end);
  throw Error("Timed out waiting for " + label);
}
const jsonFile = (path) => existsSync(path) && JSON.parse(readFileSync(path, "utf8"));
function submit(home, pid, line) {
  const fd = openSync(join(home, "fifo-" + pid), constants.O_WRONLY | constants.O_NONBLOCK);
  try { writeFileSync(fd, line + "\n"); } finally { closeSync(fd); }
}

async function snapshot(session) {
  const { stdout } = await exec(python, [join(directory, "processes.py"), String(session.app.pid), JSON.stringify(session.known)]);
  const rows = JSON.parse(stdout);
  for (const row of rows) session.known[row.pid] = row.birth;
  return rows;
}
function readyShells(home) {
  return readdirSync(home).filter((name) => /^ready-\d+$/.test(name) && /^\d+ \d+$/.test(readFileSync(join(home, name), "utf8").trim()))
    .map((name) => Number(name.slice(6)));
}
async function visiblePage(browser) {
  return poll("visible terminal page", async () => {
    for (const page of browser.contexts().flatMap((ctx) => ctx.pages())) {
      if (page.url().includes("app.asar") && await page.evaluate(() => document.visibilityState === "visible" && window.innerWidth > 0).catch(() => false)) return page;
    }
  });
}
async function electronTabs(s, count) {
  const { chromium } = await import("playwright");
  const endpoint = await poll("DevTools", () => s.log.match(/DevTools listening on (ws:\/\/[^\s]+)/)?.[1]);
  s.browser = await chromium.connectOverCDP(endpoint, { timeout: 15000 });
  let page = await visiblePage(s.browser);
  const skip = page.getByText("Skip", { exact: true }).first();
  await skip.click({timeout: 6000}).catch(() => {});
  page = await visiblePage(s.browser);
  s.geometry = await page.evaluate(() => ({
    width: window.outerWidth, height: window.outerHeight,
    viewportWidth: window.innerWidth, viewportHeight: window.innerHeight, devicePixelRatio: window.devicePixelRatio,
  }));
  for (let i = 1; i <= count; i++) {
    if (i > 1) {
      page = await visiblePage(s.browser);
      await page.evaluate(() => window.api.createTab());
    }
    await poll(i + " interactive Electron shell(s)", () => readyShells(s.home).length >= i);
  }
  page = await visiblePage(s.browser);
  await page.locator(".xterm-helper-textarea:visible").first().focus({ timeout: 10000 });
  await s.browser.close();
  s.browser = undefined;
}

async function terminate(s) {
  if (!s.app?.pid) return;
  let rows = await snapshot(s);
  // Allow the normal interactive exit path to release PTYs and helper sockets.
  for (const pid of readyShells(s.home)) {
    if (rows.some((p) => p.pid === pid)) try { submit(s.home, pid, "exit"); } catch {}
  }
  await sleep(300);
  await s.browser?.close().catch(() => {});
  for (const signal of ["SIGTERM", "SIGKILL"]) {
    rows = await snapshot(s);
    for (const p of rows) try { process.kill(p.pid, signal); } catch (e) { if (e.code !== "ESRCH") throw e; }
    for (let i = 0; i < 10 && rows.length; i++) { await sleep(120); rows = await snapshot(s); }
    if (!rows.length) return;
  }
  throw Error("Benchmark children survived cleanup: " + rows.map((p) => p.pid).join(", "));
}
function totalFootprint(rows) { return rows.reduce((n, p) => n + p.footprintBytes, 0); }
function cpuDelta(before, after) {
  return after.reduce((n, p) => {
    const first = before.find((q) => q.pid === p.pid && q.birth === p.birth);
    return n + (first ? p.userSeconds + p.systemSeconds - first.userSeconds - first.systemSeconds : 0);
  }, 0);
}

async function measure(kind, tabs, run) {
  const home = mkdtempSync(join(tmpdir(), "gt-native-bench-"));
  const s = { home, log: "", known: {} };
  const report = { kind, tabs, run, app: resolve(args[kind]) };
  try {
    const profile = join(home, "chromium");
    for (const dir of ["data", "config", "tmp", "chromium"]) mkdirSync(join(home, dir));
    writeFileSync(join(home, ".zshrc"), rc);
    const env = { ...process.env, HOME: home, ZDOTDIR: home, CFFIXED_USER_HOME: home, SHELL: "/bin/zsh",
      GENIETERM_NATIVE_HOME: home, GENIETERM_TEST_SECRETS: "1",
      TMPDIR: join(home, "tmp"), XDG_CONFIG_HOME: join(home, "config"), XDG_DATA_HOME: join(home, "data"),
      WAVETERM_CONFIG_HOME: join(home, "config"), WAVETERM_DATA_HOME: join(home, "data"),
      GENIETERM_SKIP_SINGLE_INSTANCE: "1" };
    for (const key of ["TMUX", "STY", "WAVETERM_JWT", "WAVETERM_BLOCKID", "WAVETERM_SWAPTOKEN", "GENIETERM_ORIGINAL_ZDOTDIR"]) delete env[key];
    const info = JSON.parse((await exec("plutil", ["-convert", "json", "-o", "-", join(report.app, "Contents/Info.plist")])).stdout);
    report.version = info.GenieTermVersion ?? info.CFBundleShortVersionString;
    report.build = info.CFBundleVersion;
    const exe = join(report.app, "Contents/MacOS", info.CFBundleExecutable);
    const cmdArgs = kind === "native" ? ["--tabs", String(tabs)] : ["--remote-debugging-port=0", "--user-data-dir=" + profile];
    // macOS can prefer the account's login shell over SHELL. The readiness
    // signal and workload driver are ZLE hooks in the isolated .zshrc.
    writeFileSync(join(home, "config", "settings.json"), JSON.stringify({
      "term:localshellpath": "/bin/zsh", "autoupdate:enabled": false, "window:dimensions": "1050x708", "term:fontsize": 14,
    }));
    const start = performance.now();
    s.app = spawn(exe, cmdArgs, { env, stdio: ["ignore", "ignore", "pipe"] });
    await new Promise((ok, fail) => { s.app.once("spawn", ok); s.app.once("error", fail); });
    s.app.stderr.on("data", (data) => { s.log = (s.log + data.toString()).slice(-64000); });
    await snapshot(s);
    if (!s.known[s.app.pid]) throw Error("App exited during startup");
    if (kind === "electron") await electronTabs(s, tabs);
    await poll(tabs + " interactive shell(s)", () => {
      if (s.app.exitCode !== null || s.app.signalCode !== null) throw Error("App exited before the shell became ready");
      return readyShells(home).length >= tabs;
    });
    report.launchToShellsMs = performance.now() - start;
    let display, beforeIdle;
    if (windowProbe) {
      const placement = await exec(windowProbe, [String(s.app.pid), "--position"], { timeout: 10000 });
      display = JSON.parse(placement.stdout);
      // The shipping app releases hidden WebGL contexts ten seconds after a tab becomes inactive.
      await sleep(15000);
      const geometry = (mode) => exec(windowProbe, [String(s.app.pid), mode, String(display.windowID)], { timeout: 10000 });
      let verified;
      try {
        verified = await geometry("--verify");
      } catch (error) {
        if (!error.stderr?.includes("Benchmark window moved during idle")) throw error;
        // Stage Manager may have moved the window to its thumbnail strip.
        // Repeat the idle interval after restoring it, then check without resizing.
        report.idleRepositioned = true;
        await geometry("--position");
        await sleep(15000);
        verified = await geometry("--verify");
      }
      beforeIdle = JSON.parse(verified.stdout);
      if (beforeIdle.displayID !== display.displayID) throw Error("Benchmark moved to another display");
    } else {
      report.requestedWindowSize = [1050, 708];
      await sleep(15000);
    }
    const { idle, shells } = await poll(tabs + " live shells in the app process tree", async () => {
      const idle = await snapshot(s);
      const ready = new Set(readyShells(home));
      const shells = idle.filter((p) => p.name === "zsh" && ready.has(p.pid))
        .sort((a, b) => Number(BigInt(b.birth) - BigInt(a.birth)));
      return shells.length === tabs && { idle, shells };
    }, 5000);
    const activePid = shells[0].pid;
    report.idleProcesses = idle;
    report.idleFootprintBytes = totalFootprint(idle);
    report.geometry = { display, beforeIdle, electronWindowBeforePositioning: s.geometry, shellCells: shells.map((p) => readFileSync(join(home, "ready-" + p.pid), "utf8").trim()) };
    const outputFile = join(home, "output.json");
    const runInShell = (mode, result) => submit(home, activePid, [python, workload, mode, result].map(shQuote).join(" "));
    const before = await snapshot(s);
    runInShell("output", outputFile);
    report.output = await poll("foreground output workload", () => jsonFile(outputFile), 150000);
    await sleep(300);
    const after = await snapshot(s);
    report.outputCpuSeconds = cpuDelta(before, after);
    report.cpuBefore = before;
    report.cpuAfter = after;
    for (let attempt = 0; args.pixels && attempt < 3; attempt++) {
      const pixelReady = join(home, "pixels-" + attempt + ".json");
      try {
        const placement = await exec(windowProbe, [String(s.app.pid), "--position", String(display.windowID)], { timeout: 10000 });
        report.geometry.beforePixelPaint = JSON.parse(placement.stdout);
        if (report.geometry.beforePixelPaint.windowID !== display.windowID || report.geometry.beforePixelPaint.displayID !== display.displayID) {
          throw Error("Pixel workload no longer targets the original window and display");
        }
        runInShell("pixels", pixelReady);
        report.geometry.pixelGrid = await poll("pixel workload", () => jsonFile(pixelReady));
        const { stdout } = await exec(windowProbe, [String(s.app.pid), String(display.windowID)], { timeout: 90000 });
        report.pixels = JSON.parse(stdout);
      } catch (e) { report.pixels = { error: e.stderr?.trim() || e.message }; }
      finally {
        writeFileSync(pixelReady + ".stop", "");
        if (existsSync(pixelReady)) {
          report.pixelWorkload = await poll("pixel workload exit", () => jsonFile(pixelReady + ".done"), 3000);
          if (!report.pixels.error && (report.pixelWorkload.repaints !== report.pixels.samplesMs.length ||
            report.pixelWorkload.parserReplies !== report.pixelWorkload.repaints)) {
            report.pixels.error = "Captured frame, terminal repaint and parser acknowledgement counts differ";
          }
        }
      }
      // The desktop can redirect synthetic keys. Retry only when input never
      // reached the workload, and retain the complete failed probe diagnostics.
      const missed = report.pixels?.error?.match(/^Key (\d+):/);
      if (!missed || !report.pixelWorkload || report.pixelWorkload.inputBytes >= Number(missed[1]) || attempt === 2) break;
      (report.missedKeyProbes ??= []).push({ error: report.pixels.error, workload: report.pixelWorkload });
      await sleep(350);
    }
  } catch (e) { report.error = e.message; }
  finally {
    try { await terminate(s); }
    catch (e) { report.cleanupError = e.message; }
    if (!report.cleanupError) rmSync(home, { recursive: true, force: true });
    else report.tempHome = home;
  }
  return report;
}
const results = { startedAt: new Date().toISOString(), host: process.arch, runs: [] };
mkdirSync(dirname(destination), { recursive: true });
for (let run = 1; run <= repetitions && !stopping; run++) {
  for (const tabs of tabCounts) {
    for (const kind of run % 2 ? apps : apps.toReversed()) {
      if (stopping) break;
      console.error(`Running ${kind} with ${tabs} tab(s), repetition ${run}/${repetitions}`);
      const item = await measure(kind, tabs, run);
      results.runs.push(item);
      writeFileSync(destination + ".partial", JSON.stringify(results, null, 2) + "\n");
      renameSync(destination + ".partial", destination);
      if (item.error || item.cleanupError || item.pixels?.error) {
        console.error(item.error || item.cleanupError || item.pixels.error);
        process.exitCode = 1;
      }
    }
  }
}
if (stopping) process.exitCode = 130;
