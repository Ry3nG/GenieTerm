// Copyright 2026, GenieTerm. Apache-2.0.
document.documentElement.classList.remove("no-js");
for (const button of document.querySelectorAll("button[disabled]")) button.disabled = false;
const $ = (selector) => document.querySelector(selector);
const $$ = (selector) => [...document.querySelectorAll(selector)];
const Panes = {
    terminal: $("[data-terminal-pair]"),
    files: $("[data-static-view]"),
    host: $("[data-live-host]"),
    ai: $("[data-live-ai]"),
};
function selectView(name) {
    if (!Panes[name]) return;
    for (const tab of $$("[role=tab]")) {
        const active = tab.dataset.view === name;
        tab.setAttribute("aria-selected", String(active));
        tab.tabIndex = active ? 0 : -1;
    }
    for (const [key, pane] of Object.entries(Panes)) pane.hidden = key !== name;
    $("#demo-note").textContent = {
        terminal: "Reconnect to a durable SSH session and pick up where you left off.",
        files: "Browse remote files over SSH. On smaller screens, scroll sideways to see the example.",
        host: "Try the host monitor with sample data. Port forwarding is simulated.",
        ai: "Try Command AI with sample responses. This demo never runs commands or contacts an AI service.",
    }[name];
    const pane = Panes[name];
    if (pane.dataset.src && !pane.hasAttribute("src")) pane.src = pane.dataset.src;
    $("#ui-panel").setAttribute("aria-labelledby", "tab-" + name);
}
for (const tab of $$("[role=tab]")) tab.addEventListener("click", () => selectView(tab.dataset.view));
$(".view-tabs").addEventListener("keydown", (event) => {
    const tabs = $$("[role=tab]"),
        index = tabs.indexOf(document.activeElement);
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
selectView("terminal");
window.addEventListener("message", (event) => {
    if (event.origin !== window.location.origin || event.source !== Panes.ai.contentWindow) return;
    if (event.data?.type !== "genieterm:demo-height" || !Number.isFinite(event.data.height)) return;
    Panes.ai.style.height = `${Math.max(300, Math.min(850, event.data.height))}px`;
});
const Video = $("[data-film]"),
    Play = $("[data-play-film]");
Video.controls = false;
Play.hidden = false;
Play.addEventListener("click", () => {
    Video.controls = true;
    Play.hidden = true;
    Video.play().catch(() => {
        Play.hidden = false;
    });
});
Video.addEventListener("ended", () => {
    Video.controls = false;
    Play.hidden = false;
});
const chooser = $(".chooser");
const primary = $(".primary-download");
const deb = $(".deb-download");
const asset = (name) => $(`[data-asset="${name}"]`);
const operatingSystems = {
    mac: { label: "Mac", note: "macOS 13+ · Not notarized by Apple. macOS may block first launch." },
    windows: { label: "Windows", note: "Windows x64. Unsigned. Windows may warn about an unknown publisher." },
    linux: {
        label: "Linux",
        note: "AppImage needs glibc 2.28+ and libfuse2. On Ubuntu 23.10+, use the .deb to keep the sandbox enabled.",
    },
};

function updateChooser() {
    const os = $('input[name="os"]:checked')?.value;
    const chip = $(`input[name="${os}"]:checked`)?.value;
    for (const field of $$("[data-chips]")) field.hidden = field.dataset.chips !== os;
    const system = operatingSystems[os];
    $("#download-note").hidden = !system;
    $("#download-note").textContent = system?.note ?? "";
    const choice = os === "windows" ? os : chip && `${os}-${chip}`;
    primary.hidden = !choice;
    $("[data-prompt]").hidden = Boolean(choice);
    if (choice) {
        const type = os === "windows" ? "EXE" : os === "mac" ? "DMG" : "AppImage";
        primary.href = asset(choice).href;
        primary.textContent = `Download for ${system.label} · ${type} ↓`;
    } else {
        primary.removeAttribute("href");
        $("[data-prompt]").textContent =
            os === "mac"
                ? "Choose your Mac chip to download."
                : os === "linux"
                  ? "Choose your architecture to download."
                  : "Choose a desktop operating system to download.";
    }
    deb.hidden = !(os === "linux" && choice);
    if (!deb.hidden) {
        deb.href = asset(choice + "-deb").href;
        deb.textContent = "Download .deb for Debian or Ubuntu ↓";
    } else {
        deb.removeAttribute("href");
    }
}

function detectOS() {
    const agent = navigator.userAgent;
    const hints = navigator.userAgentData;
    if (hints?.mobile || /Mobile|iPhone|iPad|iPod|Android|CrOS/i.test(agent)) return;
    const platform = hints?.platform || agent;
    if (/Mac/i.test(platform) && navigator.maxTouchPoints <= 1) return "mac";
    if (/Windows/i.test(platform)) return "windows";
    if (/Linux/i.test(platform)) return "linux";
}

async function detectChip(os) {
    // MacIntel appears on both Mac families. Reduced browser strings can also mask Linux on ARM.
    const hints = navigator.userAgentData;
    if (hints?.getHighEntropyValues) {
        try {
            const { architecture, bitness } = await hints.getHighEntropyValues(["architecture", "bitness"]);
            if (bitness === "64" && architecture === "arm") return "arm64";
            if (os === "linux" && bitness === "64" && architecture === "x86") return "x64";
        } catch {
            // If the browser withholds its architecture, the visitor can choose it explicitly.
        }
        return;
    }
    if (os === "linux") {
        if (/aarch64|arm64/i.test(navigator.userAgent)) return "arm64";
        if (/x86_64|amd64/i.test(navigator.userAgent)) return "x64";
    }
}

function setupDownloads() {
    const os = detectOS();
    if (os) {
        $(`input[name="os"][value="${os}"]`).checked = true;
        if (os !== "windows") {
            detectChip(os).then((chip) => {
                if (!chip || $(`input[name="${os}"]:checked`)) return;
                $(`input[name="${os}"][value="${chip}"]`).checked = true;
                updateChooser();
            });
        }
    }
    chooser.addEventListener("change", updateChooser);
    updateChooser();
    chooser.hidden = false;
    $("#installers").open = false;
    function showDetails() {
        if (["#installers", "#native"].includes(location.hash)) $(location.hash).open = true;
    }
    showDetails();
    window.addEventListener("hashchange", showDetails);
}
setupDownloads();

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
        )
            throw new Error("No stable release");
        const root = "https://github.com/Ry3nG/GenieTerm/releases";
        const tag = release.tag_name;
        if (release.html_url !== `${root}/tag/${tag}`) throw new Error("Invalid release URL");
        // A partial release must not mix installers from different versions.
        const downloads = $$("[data-asset]").map((link) => {
            const name = link.href.split("/").pop().replace(fallbackVersion.slice(1), tag.slice(1));
            const url = `${root}/download/${tag}/${name}`;
            const match = release.assets.filter((item) => item.name === name);
            if (match.length !== 1 || match[0].browser_download_url !== url || match[0].state !== "uploaded") {
                throw new Error("Missing download");
            }
            return { link, url };
        });
        $("[data-version]").textContent = tag;
        $(".release-link").href = release.html_url;
        for (const { link, url } of downloads) link.href = url;
        updateChooser();
        $("[data-release-status]").textContent = "Stable downloads for " + release.tag_name;
    } catch {
        $("[data-release-status]").textContent =
            "Stable downloads for " + fallbackVersion + ". Check GitHub Releases for newer versions.";
    } finally {
        clearTimeout(timeout);
    }
}
loadRelease();
