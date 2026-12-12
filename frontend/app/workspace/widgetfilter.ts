// Copyright 2025, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import defaultWidgets from "../../../pkg/wconfig/defaultconfig/widgets.json";

function shouldIncludeWidgetForWorkspace(widget: WidgetConfigType, workspaceId?: string): boolean {
    const workspaces = widget.workspaces;
    return (
        !Array.isArray(workspaces) ||
        workspaces.length === 0 ||
        (workspaceId != null && workspaces.includes(workspaceId))
    );
}

export { shouldIncludeWidgetForWorkspace };

// Compare the definitions, including overrides of built-in widgets. The Go
// config loader can return object fields in a different order than the JSON.
function matchesDefault(value: unknown, expected: unknown): boolean {
    if (value === expected) return true;
    if (!value || !expected || typeof value !== "object" || typeof expected !== "object") return false;
    return (
        Object.keys(value).length === Object.keys(expected).length &&
        Object.keys(expected).every((key) => matchesDefault(value[key], expected[key]))
    );
}

export function widgetsVisible(
    preference: boolean | undefined,
    workspaceId: string,
    config: Partial<Pick<FullConfigType, "settings" | "widgets" | "configerrors">>
): boolean {
    if (preference != null) return preference;
    // Only collapse a redundant rail. Alternate layouts and user-defined
    // actions keep their previous defaults. Never write an inferred preference.
    if (config?.settings?.["app:hidetabbar"] || config?.settings?.["app:tabbar"] === "left") return true;
    if (config?.configerrors?.length) return true;
    return Object.entries(config?.widgets ?? {}).some(
        ([id, widget]) =>
            widget &&
            !widget["display:hidden"] &&
            shouldIncludeWidgetForWorkspace(widget, workspaceId) &&
            !matchesDefault(widget, defaultWidgets[id])
    );
}
