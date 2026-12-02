// Copyright 2025, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import { assert, test } from "vitest";
import defaults from "../../../pkg/wconfig/defaultconfig/widgets.json";
import { shouldIncludeWidgetForWorkspace, widgetsVisible } from "./widgetfilter";

test("only collapses the stock rail alongside the horizontal toolbar", () => {
    const config = { widgets: defaults, settings: {} };
    assert(!widgetsVisible(undefined, "a", config));
    assert(widgetsVisible(true, "a", config));
    assert(widgetsVisible(undefined, "a", { ...config, settings: { "app:hidetabbar": true } }));
    assert(widgetsVisible(undefined, "a", { ...config, settings: { "app:tabbar": "left" } }));
});

test("keeps customized rails visible in their workspaces and honors a saved hide", () => {
    const widget = { ...defaults["defwidget@host"], label: "My host", workspaces: ["a"] };
    const config = { widgets: { ...defaults, "defwidget@host": widget }, settings: {} };
    assert(widgetsVisible(undefined, "a", config));
    assert(!widgetsVisible(undefined, "b", config));
    assert(!widgetsVisible(false, "a", config));
    assert(widgetsVisible(undefined, "a", { settings: {}, widgets: { custom: widget } }));
});

test("shouldIncludeWidgetForWorkspace includes widgets with missing or empty workspaces", () => {
    assert(shouldIncludeWidgetForWorkspace({ blockdef: { meta: {} } }, "ws-1"));
    assert(shouldIncludeWidgetForWorkspace({ blockdef: { meta: {} }, workspaces: [] }, "ws-1"));
});

test("shouldIncludeWidgetForWorkspace only includes configured workspace IDs", () => {
    assert(shouldIncludeWidgetForWorkspace({ blockdef: { meta: {} }, workspaces: ["ws-1", "ws-2"] }, "ws-1"));
    assert(!shouldIncludeWidgetForWorkspace({ blockdef: { meta: {} }, workspaces: ["ws-1", "ws-2"] }, "ws-3"));
    assert(!shouldIncludeWidgetForWorkspace({ blockdef: { meta: {} }, workspaces: ["ws-1"] }, null));
});
