// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

export const WorkspaceShortcuts = [
    { id: "ssh", label: "Change Connection (SSH)", icon: "globe" },
    { id: "block:new-host", label: "Open Host", icon: "server" },
    { id: "block:new-files", label: "Open Files", icon: "folder-open" },
    { id: "history", label: "Command History", icon: "clock-rotate-left" },
    { id: "palette", label: "Command Palette", icon: "magnifying-glass" },
    { id: "app:settings", label: "Settings", icon: "gear" },
];

export const ActionSlotWidth = 32;

// The last slot is always the More menu. Leave room to drag the window when tabs fit.
export function workspaceActionSlots(availableWidth: number): number {
    const slots = Math.floor((availableWidth - 32) / ActionSlotWidth);
    return Math.max(1, Math.min(slots, WorkspaceShortcuts.length + 1));
}

export function splitShortcuts(slots: number) {
    const first = WorkspaceShortcuts.length + 1 - slots;
    return { visible: WorkspaceShortcuts.slice(first), overflow: WorkspaceShortcuts.slice(0, first) };
}
