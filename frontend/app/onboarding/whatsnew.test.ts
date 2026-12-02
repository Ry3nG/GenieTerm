// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

import { describe, expect, it } from "vitest";
import { version } from "../../../package.json";
import { CurrentOnboardingVersion, isOlderThan, upgradeNotesFor, UpgradeReleases } from "./whatsnew";

describe("What's New release gate", () => {
    it("requires highlights for the exact version being shipped", () => {
        expect(CurrentOnboardingVersion).toBe(`v${version}`);
        const items = UpgradeReleases[0].items;
        expect(items.length).toBeGreaterThan(0);
        for (const item of items) {
            expect(item.title.trim()).not.toBe("");
            expect(item.description).toEqual(expect.stringMatching(/\S/));
        }
        for (const platform of ["darwin", "win32", "linux"] as const) {
            const latest = upgradeNotesFor(CurrentOnboardingVersion, platform);
            expect(latest).toHaveLength(1);
            expect(latest[0].version).toBe(CurrentOnboardingVersion);
        }
    });

    it.each([
        ["darwin", /Desktop DMG/, /Windows|AppImage|\.deb/],
        ["win32", /\.exe installer.*ZIP/, /Mac|Apple|Native|AppImage|\.deb/],
        ["linux", /AppImage.*\.deb/, /Mac|Apple|Native|Windows|\.exe/],
    ] as const)("shows only relevant %s guidance across skipped releases", (platform, expected, irrelevant) => {
        const releases = upgradeNotesFor("v1.7.3", platform);
        const advice = releases.find((release) => release.version === "v1.8.1");
        expect(advice.items).toHaveLength(1);
        expect(advice.items[0].description).toMatch(expected);
        expect(advice.items[0].description).not.toMatch(irrelevant);
        expect(releases.some((release) => release.version === "v1.8.0")).toBe(platform === "darwin");
        expect(releases.at(-1).version).toBe("v1.7.4");
    });

    it("offers unseen patch and stable releases in order and respects an acknowledged or newer version", () => {
        expect(isOlderThan("v1.7.0", "v1.7.1")).toBe(true);
        expect(isOlderThan("v1.7.1-beta.1", "v1.7.1")).toBe(true);
        expect(isOlderThan("v1.7.1", "v1.7.1")).toBe(false);
        expect(isOlderThan("v1.8.0", "v1.7.1")).toBe(false);
        expect(isOlderThan(undefined, "v1.7.1")).toBe(true);
    });
});
