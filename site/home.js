// Copyright 2026, GenieTerm. Apache-2.0.

const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];

const Themes = {
    dark: {
        src: "img/native/workspace-dark.webp",
        alt: "GenieTerm native macOS workspace in Dark Mode with split Rust terminals and an NVIDIA H100 remote host monitor",
    },
    light: {
        src: "img/native/workspace-light.webp",
        alt: "GenieTerm native macOS workspace in Light Mode with split terminals and a remote GPU host monitor",
    },
    sidebar: {
        src: "img/native/workspace-sidebar.webp",
        alt: "GenieTerm native macOS workspace with left tab bar and split panes",
    },
};

function selectView(name) {
    const target = $(`[data-view-pane="${name}"]`);
    if (!target) return;
    for (const tab of $$("[role=tab]")) {
        const active = tab.dataset.view === name;
        tab.setAttribute("aria-selected", String(active));
        tab.tabIndex = active ? 0 : -1;
    }
    for (const pane of $$("[data-view-pane]")) pane.hidden = pane.dataset.viewPane !== name;
}

for (const tab of $$("[role=tab]")) tab.addEventListener("click", () => selectView(tab.dataset.view));
$(".view-tabs").addEventListener("keydown", (event) => {
    const tabs = $$("[role=tab]");
    const index = tabs.indexOf(document.activeElement);
    if (index < 0) return;
    let next;
    if (event.key === "ArrowRight") next = (index + 1) % tabs.length;
    else if (event.key === "ArrowLeft") next = (index + tabs.length - 1) % tabs.length;
    else if (event.key === "Home") next = 0;
    else if (event.key === "End") next = tabs.length - 1;
    else return;
    event.preventDefault();
    tabs[next].focus();
    selectView(tabs[next].dataset.view);
});
selectView("ports");
document.documentElement.classList.remove("no-js");

for (const btn of $$("[data-appearance-toggle] button")) {
    btn.addEventListener("click", () => {
        const theme = Themes[btn.dataset.theme];
        if (!theme) return;
        for (const other of $$("[data-appearance-toggle] button")) {
            other.setAttribute("aria-pressed", String(other === btn));
        }
        const img = $("[data-workspace-img]");
        img.src = theme.src;
        img.alt = theme.alt;
    });
}

async function loadRelease() {
    const fallbackVersion = $("[data-version]").textContent.trim();
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 7000);
    try {
        const response = await fetch("https://api.github.com/repos/Ry3nG/GenieTerm/releases/latest", {
            headers: { Accept: "application/vnd.github+json" },
            signal: controller.signal,
        });
        if (!response.ok) throw new Error("Release unavailable");
        const release = await response.json();
        if (
            !/^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(release.tag_name) ||
            release.tag_name.localeCompare(fallbackVersion, "en", { numeric: true }) < 0 ||
            release.draft !== false ||
            release.prerelease !== false ||
            !Array.isArray(release.assets)
        ) {
            throw new Error("No newer stable release");
        }
        const root = "https://github.com/Ry3nG/GenieTerm/releases";
        const tag = release.tag_name;
        if (release.html_url !== `${root}/tag/${tag}`) throw new Error("Invalid release URL");
        const version = tag.slice(1);
        const expected = {
            dmg: `GenieTerm-darwin-arm64-${version}.dmg`,
            zip: `GenieTerm-darwin-arm64-${version}.zip`,
            checksums: "SHA256SUMS.txt",
        };
        const urls = {};
        for (const [key, name] of Object.entries(expected)) {
            const url = `${root}/download/${tag}/${name}`;
            const match = release.assets.filter((item) => item.name === name);
            if (match.length !== 1 || match[0].browser_download_url !== url || match[0].state !== "uploaded") {
                throw new Error("Missing release asset: " + name);
            }
            urls[key] = url;
        }
        for (const el of $$("[data-version], [data-version-secondary]")) el.textContent = tag;
        for (const el of $$(".release-link, .release-link-secondary")) el.href = release.html_url;
        for (const el of $$('[data-asset="dmg"], [data-primary-dmg]')) el.href = urls.dmg;
        for (const el of $$('[data-asset="zip"]')) el.href = urls.zip;
        $(".checksum-link").href = urls.checksums;
        $("[data-release-status]").textContent = "Stable downloads for " + tag;
    } catch {
        $("[data-release-status]").textContent =
            "Stable downloads for " + fallbackVersion + ". Check GitHub Releases for newer versions.";
    } finally {
        clearTimeout(timeout);
    }
}
loadRelease();
