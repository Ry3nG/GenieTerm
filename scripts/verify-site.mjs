// Copyright 2026, GenieTerm. Apache-2.0.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { chromium } from "playwright";
const Url = process.argv[2] || "http://127.0.0.1:58764/";
const Output = "artifacts/site-qa";
const ReleaseVersion = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")).version;
const ReleaseApiUrl = "https://api.github.com/repos/Ry3nG/GenieTerm/releases/latest";
function releaseFixture(version) {
  return {
    tag_name: "v" + version,
    html_url: "https://github.com/Ry3nG/GenieTerm/releases/tag/v" + version,
    draft: false,
    prerelease: false,
    assets: [
      ["darwin-arm64", "dmg"],
      ["darwin-x64", "dmg"],
      ["win32-x64", "exe"],
      ["win32-x64", "zip"],
      ["linux-x64", "AppImage"],
      ["linux-x64", "deb"],
      ["linux-arm64", "AppImage"],
      ["linux-arm64", "deb"],
      ["native-darwin-arm64", "zip"],
    ].map(([platform, extension]) => {
      const name = `GenieTerm-${platform}-${version}.${extension}`;
      return {
        name,
        state: "uploaded",
        browser_download_url: `https://github.com/Ry3nG/GenieTerm/releases/download/v${version}/${name}`,
      };
    }),
  };
}
async function mockRelease(context, version) {
  await context.route(ReleaseApiUrl, (route) =>
    route.fulfill({ contentType: "application/json", body: JSON.stringify(releaseFixture(version)) })
  );
}
async function verifyDownloadLinks(page, version) {
  const actual = await page.locator("[data-asset]").evaluateAll((links) => links.map((link) => link.href));
  assert.deepEqual(
    actual,
    releaseFixture(version).assets.map((asset) => asset.browser_download_url)
  );
  assert.equal(await page.locator("[data-version]").textContent(), "v" + version);
  assert.equal(await page.locator(".release-link").getAttribute("href"), releaseFixture(version).html_url);
}
async function checkPrimary(page, key) {
  const link = page.locator(".primary-download");
  assert.equal(await link.isVisible(), Boolean(key));
  if (!key) {
    assert.equal(await link.getAttribute("href"), null);
    return;
  }
  const target = await page.locator(`[data-asset="${key}"]`).getAttribute("href");
  assert.equal(await link.getAttribute("href"), target);
  assert.ok(await page.locator("#download-note").isVisible());
  const deb = page.locator(".deb-download");
  if (key.startsWith("linux-")) {
    assert.ok(await deb.isVisible());
    assert.equal(await deb.getAttribute("href"), await page.locator(`[data-asset="${key}-deb"]`).getAttribute("href"));
  } else assert.ok(await deb.isHidden());
}
async function testChooser(page) {
  await page.locator('input[value="mac"]').focus();
  await page.keyboard.press("Space");
  await page.locator('[name="mac"][value="arm64"]').focus();
  await page.keyboard.press("Space");
  await checkPrimary(page, "mac-arm64");
  await page.keyboard.press("ArrowRight");
  await checkPrimary(page, "mac-x64");
  await page.keyboard.press("Tab");
  assert.ok(await page.locator(".primary-download").evaluate((e) => e.matches(":focus")));
  await page.getByText("Windows", { exact: true }).click();
  await checkPrimary(page, "windows");
  await page.locator(".chooser").getByText("Linux", { exact: true }).click();
  for (const chip of ["x64", "arm64"]) {
    await page.locator(`input[name="linux"][value="${chip}"] + span`).click();
    await checkPrimary(page, "linux-" + chip);
  }
  await page.getByText("Mac", { exact: true }).click();
  await page.locator('[name="mac"][value="arm64"] + span').click();
  for (const id of ["#installers", "#native"]) {
    const summary = page.locator(id + " summary");
    await summary.focus();
    await page.keyboard.press("Enter");
    assert.ok(
      await page
        .locator(id + " [data-asset]")
        .first()
        .isVisible()
    );
    assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await page.keyboard.press("Space");
    assert.ok(
      await page
        .locator(id + " [data-asset]")
        .first()
        .isHidden()
    );
  }
}
async function testDetection() {
  for (const [agent, hints, os, expected] of [
    ["Macintosh; Intel Mac OS X 10_15_7", null, "mac", null],
    ["MacIntel", "x86", "mac", null],
    ["MacIntel", "arm", "mac", "mac-arm64"],
    ["Windows NT 10.0; Win64; x64", null, "windows", "windows"],
    ["Linux x86_64", "arm", "linux", "linux-arm64"],
    ["Linux x86_64", null, "linux", "linux-x64"],
    ["Linux", null, "linux", null],
    ["Linux; Android 14 Mobile", null, null, null],
    ["iPhone like Mac OS X", null, null, null],
  ]) {
    const context = await Browser.newContext({ userAgent: agent });
    await context.addInitScript((arch) => {
      const data = arch ? { getHighEntropyValues: async () => ({ architecture: arch, bitness: "64" }) } : undefined;
      Object.defineProperty(navigator, "userAgentData", { value: data });
    }, hints);
    await mockRelease(context, "99.0.0");
    const page = await context.newPage();
    await page.goto(Url, { waitUntil: "domcontentloaded" });
    await page.waitForFunction(() => document.querySelector("[data-version]").textContent === "v99.0.0");
    assert.equal(await page.evaluate(() => document.querySelector("input[name=os]:checked")?.value ?? null), os);
    await checkPrimary(page, expected);
    await context.close();
  }
}
const Executable = [
  process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,
  chromium.executablePath(),
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
].find((p) => p && existsSync(p));
const Browser = await chromium.launch({ executablePath: Executable, headless: true });
const Errors = [];
mkdirSync(Output, { recursive: true });
try {
  for (const [name, width, height] of [
    ["desktop", 1440, 1100],
    ["narrow", 768, 1024],
    ["mobile", 390, 844],
    ["compact", 320, 740],
  ]) {
    const context = await Browser.newContext({ viewport: { width, height }, deviceScaleFactor: 2 });
    await mockRelease(context, ReleaseVersion);
    const page = await context.newPage();
    page.on("pageerror", (e) => Errors.push(e.message));
    page.on("response", (r) => {
      if (r.status() >= 400 && new URL(r.url()).origin === new URL(Url).origin) Errors.push(r.status() + " " + r.url());
    });
    await page.goto(Url, { waitUntil: "networkidle" });
    await page.evaluate(() => document.fonts.ready);
    assert.equal(await page.locator("iframe[src]").count(), 0, "Interactive bundles load on selection");
    assert.equal(await page.getByRole("link", { name: "GitHub", exact: true }).count(), 1);
    assert.equal(await page.locator(".github-action svg").count(), 1);
    assert.equal(await page.locator('nav a[href="#download"]').count(), 1);
    assert.equal(await page.locator('a[href="https://github.com/Ry3nG/GenieTerm/issues"]').count(), 1);
    assert.equal(await page.evaluate(() => getComputedStyle(document.body).backgroundColor), "rgb(16, 16, 16)");
    const film = await page.locator(".film-poster").boundingBox();
    assert.ok(film.y < height * 0.6 && film.width > width * 0.7);
    await page.locator("[data-play-film]").click();
    await page.waitForFunction(() => document.querySelector("[data-film]").currentTime > 0);
    assert.equal(await page.locator("[data-film]").evaluate((v) => v.controls && v.playsInline), true);
    assert.equal(context.pages().length, 1);
    await page.locator("[data-film]").evaluate((v) => v.pause());
    for (const view of ["terminal", "files", "host", "ai"]) {
      await page.locator('[role=tab][data-view="' + view + '"]').click();
      if (view === "terminal") {
        await page.locator(".terminal-pair img").evaluateAll((imgs) => Promise.all(imgs.map((i) => i.decode())));
        const boxes = await page
          .locator(".terminal-pair img")
          .evaluateAll((es) => es.map((e) => ({ x: e.getBoundingClientRect().x, y: e.getBoundingClientRect().y })));
        if (width <= 700) assert.ok(boxes[1].y > boxes[0].y);
        else {
          assert.equal(boxes[0].y, boxes[1].y);
          assert.ok(boxes[1].x > boxes[0].x);
        }
      }
      if (view === "files") await page.locator("[data-ui-image]").evaluate((i) => i.decode());
      if (view === "host") {
        await page.locator("[data-live-host]").scrollIntoViewIfNeeded();
        const host = page.frameLocator("[data-live-host]");
        await host.getByRole("tab", { name: "Processes", exact: true }).click();
        await host.getByText("tensorboard", { exact: true }).waitFor();
        await host.getByRole("tab", { name: /^Ports/ }).click();
        await host.getByRole("button", { name: "Forward a port", exact: true }).waitFor();
        const count = await host.getByRole("button", { name: "Stop forwarding", exact: true }).count();
        await host.getByRole("button", { name: "Forward & open", exact: true }).first().click();
        await page.waitForFunction(
          (expected) =>
            document
              .querySelector("[data-live-host]")
              .contentDocument.querySelectorAll('button[aria-label="Stop forwarding"]').length === expected,
          count + 1
        );
        await host.getByRole("tab", { name: "Overview", exact: true }).click();
        if (width >= 768) {
          await host.getByRole("button", { name: /^CPU/ }).first().click();
          await host.getByText("Load average", { exact: true }).waitFor();
        }
        const root = host.locator("html");
        assert.equal(await root.evaluate((e) => e.scrollWidth > e.clientWidth + 1), false, name + ": Host overflow");
        const fontBytes = await root.evaluate(() =>
          performance
            .getEntriesByType("resource")
            .filter((r) => r.name.includes("/fonts/") && /\.(woff2|ttf)$/.test(r.name))
            .reduce((sum, r) => sum + r.encodedBodySize, 0)
        );
        assert.ok(fontBytes < 250000, "Interactive text font payload exceeds budget");
      }
      if (view === "ai") {
        await page.locator("[data-live-ai]").scrollIntoViewIfNeeded();
        const ai = page.frameLocator("[data-live-ai]");
        await ai.getByRole("button", { name: "Send", exact: true }).click();
        await ai.getByRole("button", { name: /^Insert/ }).click();
        await page.waitForFunction(() =>
          document
            .querySelector("[data-live-ai]")
            .contentDocument.querySelector(".xterm-rows")
            ?.textContent.includes("find .")
        );
        await ai.getByRole("button", { name: "Fix", exact: true }).click();
        await ai.getByText("The build needs Node.js type definitions.").waitFor();
        await ai.getByRole("button", { name: "Explain", exact: true }).click();
        await ai.getByText("Shows the total disk space", { exact: false }).waitFor();
        await ai.getByRole("button", { name: "Continue in AI terminal", exact: true }).click();
        await ai.getByText("Continue in an AI terminal", { exact: true }).waitFor();
        await ai.getByText("Command: du -sh ./logs", { exact: false }).waitFor();
        assert.equal(
          await ai.getByRole("button", { name: "Copy context & open Codex", exact: true }).isEnabled(),
          true
        );
        assert.equal(
          await ai.getByRole("button", { name: "Copy context & open Claude", exact: true }).isEnabled(),
          true
        );
        assert.equal(
          await ai.locator("html").evaluate((e) => e.scrollWidth > e.clientWidth + 1),
          false,
          name + ": AI overflow"
        );
        await ai.getByRole("button", { name: "Back", exact: true }).click();
        await ai.getByText("Shows the total disk space", { exact: false }).waitFor();
      }
      assert.equal(
        await page.evaluate(() => document.documentElement.scrollWidth > innerWidth),
        false,
        name + "/" + view + ": page overflow"
      );
      if (name !== "compact")
        await page.screenshot({ path: Output + "/" + name + "-" + view + ".png", fullPage: true });
    }
    await page.locator("[role=tab][aria-selected=true]").focus();
    await page.keyboard.press("Home");
    assert.equal(await page.locator("[role=tab][aria-selected=true]").getAttribute("data-view"), "terminal");
    await page.keyboard.press("ArrowRight");
    assert.equal(await page.locator("[role=tab][aria-selected=true]").getAttribute("data-view"), "files");
    assert.equal(await page.locator("#contribute a").count(), 3);
    await verifyDownloadLinks(page, ReleaseVersion);
    await testChooser(page);
    await page.locator("#download").screenshot({ path: Output + "/" + name + "-downloads.png" });
    console.log(
      name +
        ": inline video, paired terminals, Host pages and forwarding, AI Write/Fix/Explain/Insert/Handoff, layout passed"
    );
    await context.close();
  }
  const nojs = await Browser.newContext({ javaScriptEnabled: false });
  const page = await nojs.newPage();
  await page.goto(Url);
  assert.equal(await page.locator("[data-film]").evaluate((v) => v.controls), true);
  assert.equal(await page.locator(".fallback-interface").isVisible(), true);
  assert.equal(await page.locator(`[data-asset][href*="/v${ReleaseVersion}/"]`).count(), 9);
  await verifyDownloadLinks(page, ReleaseVersion);
  assert.equal(await page.locator("[role=tab]:enabled").count(), 0);
  assert.ok(await page.locator(".chooser").isHidden());
  await page.locator("#native summary").click();
  assert.equal(await page.locator("[data-asset]:visible").count(), 9);
  await nojs.close();
  const offline = await Browser.newContext();
  await offline.route(ReleaseApiUrl, (r) => r.abort());
  const p = await offline.newPage();
  await p.goto(Url);
  await p.waitForFunction(() => document.querySelector("[data-release-status]").textContent.includes("Check GitHub"));
  assert.equal(await p.locator(`[data-asset][href*="/v${ReleaseVersion}/"]`).count(), 9);
  await verifyDownloadLinks(p, ReleaseVersion);
  await offline.close();
  const partial = releaseFixture("99.0.0");
  partial.assets.pop();
  const wrongUrl = releaseFixture("99.0.0");
  wrongUrl.assets[0].browser_download_url = wrongUrl.assets[1].browser_download_url;
  for (const json of [partial, wrongUrl, releaseFixture("0.0.1")]) {
    const invalid = await Browser.newContext();
    await invalid.route(ReleaseApiUrl, (route) => route.fulfill({ json }));
    const fallback = await invalid.newPage();
    await fallback.goto(Url);
    await fallback.waitForFunction(() =>
      document.querySelector("[data-release-status]").textContent.includes("Check GitHub")
    );
    await verifyDownloadLinks(fallback, ReleaseVersion);
    await invalid.close();
  }
  await testDetection();
  const updated = await Browser.newContext();
  await mockRelease(updated, "99.0.0");
  const updatedPage = await updated.newPage();
  await updatedPage.goto(new URL("#native", Url).href);
  assert.ok(await updatedPage.locator('[data-asset="native"]').isVisible());
  await updatedPage.waitForFunction(() => document.querySelector("[data-version]").textContent === "v99.0.0");
  await verifyDownloadLinks(updatedPage, "99.0.0");
  await updated.close();
  assert.deepEqual(Errors, []);
  console.log("Desktop choices, no-JavaScript downloads, API fallbacks and nine-asset release updates passed.");
} finally {
  await Browser.close();
}
