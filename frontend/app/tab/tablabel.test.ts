// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

import { describe, expect, it } from "vitest";
import { tabLabel } from "./tablabel";

describe("horizontal tab titles", () => {
    it("keeps the generated number next to the first terminal's changing folder", () => {
        expect(tabLabel("T1", { view: "term", "cmd:cwd": "/home/me" }, "/home/me")).toEqual({
            icon: "regular@rectangle-terminal",
            label: "T1  Terminal",
        });
        expect(tabLabel("T1", { view: "term", "cmd:cwd": "D:\\dev\\工程" }).label).toBe("T1  工程");
        expect(tabLabel("T1", null).label).toBe("T1  Terminal");
    });

    it("honors long custom names and pane title and icon overrides", () => {
        const meta = { view: "preview", file: "/tmp/example.md", "frame:icon": "bookmark" };
        const name = "T1 Analysis and diagnostics";
        expect(tabLabel(name, meta)).toEqual({ icon: "bookmark", label: name });
        expect(tabLabel("T2", meta).label).toBe("T2  example.md");
        expect(tabLabel("T2", { ...meta, "frame:title": "Sample" }).label).toBe("T2  Sample");
        expect(tabLabel("T3", { view: "host" })).toEqual({ icon: "regular@server", label: "T3  Host" });
    });
});
