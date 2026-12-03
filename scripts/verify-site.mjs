// Copyright 2026, GenieTerm. Apache-2.0.
import assert from "node:assert/strict";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";
import { extname } from "node:path";
import { chromium } from "playwright";

const SiteRoot = new URL("../site/", import.meta.url);
const Mime = {
  ".html": "text/html",
  ".css": "text/css",
  ".js": "application/javascript",
  ".webp": "image/webp",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
};

async function serveSite() {
  const server = createServer(async (req, res) => {
    const { pathname } = new URL(req.url, "http://localhost");
    const asset = new URL("." + (pathname === "/" ? "/index.html" : pathname), SiteRoot);
    try {
      if (!asset.href.startsWith(SiteRoot.href)) throw Error("Outside site");
      const bytes = await readFile(asset);
      res.writeHead(200, { "Content-Type": Mime[extname(asset.pathname)] || "application/octet-stream" });
      res.end(bytes);
    } catch {
      res.writeHead(404).end();
    }
  });
  return new Promise((resolve, reject) => {
    server.once("error", reject).listen(0, "127.0.0.1", () => resolve(server));
  });
}
const Output = "artifacts/site-qa";
const ReleaseVersion = JSON.parse(readFileSync(new URL("../package.json", import.meta.url), "utf8")).version;
const ReleaseApiUrl = "https://api.github.com/repos/Ry3nG/GenieTerm/releases/latest";

function releaseFixture(version) {
  return {
    tag_name: "v" + version,
    html_url: "https://github.com/Ry3nG/GenieTerm/releases/tag/v" + version,
    draft: false,
    prerelease: false,
    assets: [`GenieTerm-darwin-arm64-${version}.dmg`, `GenieTerm-darwin-arm64-${version}.zip`, "SHA256SUMS.txt"].map(
      (name) => {
        return {
          name,
          state: "uploaded",
          browser_download_url: `https://github.com/Ry3nG/GenieTerm/releases/download/v${version}/${name}`,
        };
      }
    ),
  };
}

async function mockRelease(context, version) {
  await context.route(ReleaseApiUrl, (route) =>
    route.fulfill({ contentType: "application/json", body: JSON.stringify(releaseFixture(version)) })
  );
}

async function verifyDownloadLinks(page, version) {
  const fixture = releaseFixture(version);
  const dmg = fixture.assets[0].browser_download_url;
  const zip = fixture.assets[1].browser_download_url;
  assert.equal(await page.locator('[data-asset="dmg"]').getAttribute("href"), dmg);
  assert.equal(await page.locator('[data-asset="zip"]').getAttribute("href"), zip);
  assert.equal(await page.locator("[data-primary-dmg]").getAttribute("href"), dmg);
  assert.equal(await page.locator("[data-version]").textContent(), "v" + version);
  assert.equal(await page.locator(".release-link").getAttribute("href"), fixture.html_url);
  assert.equal(
    await page.locator(".checksum-link").getAttribute("href"),
    `https://github.com/Ry3nG/GenieTerm/releases/download/v${version}/SHA256SUMS.txt`
  );
}

const Executable = [
  process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE,
  chromium.executablePath(),
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
].find((p) => p && existsSync(p));
const Browser = await chromium.launch({ executablePath: Executable, headless: true });
const Server = process.argv[2] ? null : await serveSite();
const Url = process.argv[2] || `http://127.0.0.1:${Server.address().port}/`;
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
      if (r.status() >= 400 && new URL(r.url()).origin === new URL(Url).origin) {
        Errors.push(r.status() + " " + r.url());
      }
    });
    await page.goto(Url, { waitUntil: "networkidle" });
    await page.evaluate(() => document.fonts.ready);
    await verifyDownloadLinks(page, ReleaseVersion);

    for (const theme of ["light", "sidebar", "dark"]) {
      await page.locator(`[data-appearance-toggle] button[data-theme="${theme}"]`).click();
      await page.locator("[data-workspace-img]").evaluate((img) => img.decode());
    }

    for (const view of ["ports", "ai", "settings"]) {
      await page.locator(`[role=tab][data-view="${view}"]`).click();
      const panel = page.getByRole("tabpanel");
      assert.equal(await panel.getAttribute("id"), "panel-" + view);
      const screenshot = panel.locator("img");
      await screenshot.scrollIntoViewIfNeeded();
      await screenshot.evaluate(async (img) => {
        try {
          await img.decode();
        } catch (error) {
          throw new Error(`Could not decode ${img.currentSrc || img.src}: ${error.message}`);
        }
      });
      assert.equal(
        await page.evaluate(() => document.documentElement.scrollWidth > innerWidth),
        false,
        `${name}/${view}: page overflow`
      );
    }
    await page.keyboard.press("Home");
    assert.equal(await page.getByRole("tab", { selected: true }).getAttribute("data-view"), "ports");
    await page.keyboard.press("ArrowRight");
    assert.equal(await page.getByRole("tab", { selected: true }).getAttribute("data-view"), "ai");
    await page.keyboard.press("Home");
    if (name !== "compact") {
      await page.screenshot({ path: `${Output}/${name}-2.0.png`, fullPage: true });
    }
    await context.close();
    console.log(`${name}: layout, appearance toggle, tabs, and download links passed`);
  }

  const nojs = await Browser.newContext({ javaScriptEnabled: false });
  const nojsPage = await nojs.newPage();
  await nojsPage.goto(Url);
  assert.equal(await nojsPage.locator(".view-tabs").isVisible(), false);
  for (const panel of await nojsPage.locator("[data-view-pane]").all()) {
    assert.equal(await panel.isVisible(), true);
    assert.equal(await panel.locator("h2").isVisible(), true);
  }
  await verifyDownloadLinks(nojsPage, ReleaseVersion);
  await nojs.close();

  const updated = await Browser.newContext();
  await mockRelease(updated, "99.0.0");
  const updatedPage = await updated.newPage();
  await updatedPage.goto(Url);
  await updatedPage.waitForFunction(() => document.querySelector("[data-version]").textContent === "v99.0.0");
  await verifyDownloadLinks(updatedPage, "99.0.0");
  await updated.close();

  for (const fixture of [
    releaseFixture("1.8.1"),
    { ...releaseFixture("99.0.0"), prerelease: true },
    { ...releaseFixture("99.0.0"), assets: [] },
  ]) {
    const fallback = await Browser.newPage();
    await fallback.route(ReleaseApiUrl, (route) => route.fulfill({ json: fixture }));
    await fallback.goto(Url);
    await fallback.waitForFunction(() =>
      document.querySelector("[data-release-status]").textContent.includes("Check GitHub")
    );
    await verifyDownloadLinks(fallback, ReleaseVersion);
    await fallback.close();
  }

  assert.deepEqual(Errors, []);
  console.log("GenieTerm 2.0 product page passed all checks.");
} finally {
  await Browser.close();
  Server?.close();
}
