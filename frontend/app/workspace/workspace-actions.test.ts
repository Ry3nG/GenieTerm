// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

import { beforeEach, describe, expect, it, vi } from "vitest";
import { splitShortcuts, workspaceActionSlots, WorkspaceShortcuts } from "./workspace-action-layout";
import { openPaneAction } from "./workspace-actions";

const state = vi.hoisted(() => ({
    tab: "here",
    focus: "web",
    create: vi.fn(),
    history: vi.fn(),
    connect: vi.fn(),
}));

vi.mock("@/app/store/global", () => ({
    atoms: { staticTabId: "tab" },
    globalStore: { get: (key: string) => (key === "tab" ? state.tab : { blockids: ["web", "shell"] }) },
    getFocusedBlockId: () => state.focus,
    refocusNode: (id: string) => (state.focus = id),
    createBlock: state.create,
    getBlockComponentModel: (id: string) =>
        id === "web"
            ? {}
            : {
                  viewModel: { viewType: "term", openCommandLibrary: state.history },
                  openSwitchConnection: state.connect,
              },
    WOS: { makeORef: () => "tab-data", getWaveObjectAtom: (ref: string) => ref },
}));
vi.mock("@/app/store/keymodel", () => ({}));

beforeEach(() => {
    vi.clearAllMocks();
    state.tab = "here";
    state.focus = "web";
    state.create.mockImplementation(async () => (state.focus = "new-shell"));
});

describe("workspace actions", () => {
    it("keeps More available and includes every action exactly once as the bar fills up", () => {
        expect(workspaceActionSlots(-800)).toBe(1);
        expect(workspaceActionSlots(1200)).toBe(7);
        expect(splitShortcuts(workspaceActionSlots(128)).visible.map((item) => item.label)).toEqual([
            "Command Palette",
            "Settings",
        ]);
        for (let slots = 1; slots <= 7; slots++) {
            const { visible, overflow } = splitShortcuts(slots);
            expect(visible.length).toBe(slots - 1);
            expect([...overflow, ...visible]).toEqual(WorkspaceShortcuts);
        }
    });

    it("uses an existing terminal in this tab for history", async () => {
        await openPaneAction("history");
        expect(state.focus).toBe("shell");
        expect(state.history).toHaveBeenCalledOnce();
        expect(state.create).not.toHaveBeenCalled();
    });

    it("changes connection in the focused pane if supported", async () => {
        state.focus = "shell";
        await openPaneAction("ssh");
        expect(state.connect).toHaveBeenCalledOnce();
        expect(state.create).not.toHaveBeenCalled();
    });

    it("creates a terminal instead of changing an unrelated pane's connection", async () => {
        await Promise.all([openPaneAction("ssh"), openPaneAction("ssh")]);
        expect(state.create).toHaveBeenCalledOnce();
        expect(state.focus).toBe("new-shell");
        expect(state.connect).toHaveBeenCalledOnce();
    });

    it("does not open the chooser after switching tabs", async () => {
        const pending = openPaneAction("ssh");
        state.tab = "elsewhere";
        await pending;
        expect(state.connect).not.toHaveBeenCalled();
    });
});
