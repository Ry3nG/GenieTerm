// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

import { cwdBasename, isDefaultTabName } from "@/util/pathlabel";

function paneLabel(meta: MetaType, homeDir?: string): [string, string] {
    switch (meta?.view) {
        case "preview":
            return ["folder", cwdBasename(meta.file) || "Files"];
        case "codeeditor":
            return ["file-lines", cwdBasename(meta.file) || "Editor"];
        case "host":
        case "processviewer":
        case "sysinfo":
            return ["server", "Host"];
        case "web":
        case "webview":
            return ["globe", "Browser"];
        case "waveconfig":
            return ["gear", "Settings"];
        case "vdom":
            return ["layer-group", "App"];
        default: {
            const dir = cwdBasename(meta?.["cmd:cwd"], homeDir);
            return ["rectangle-terminal", !dir || dir === "~" ? "Terminal" : dir];
        }
    }
}

// The generated tab number is a visual prefix only. Never write it or the
// changing pane description back to the user's tab name.
export function tabLabel(name: string, meta: MetaType, homeDir?: string) {
    const [icon, detail] = paneLabel(meta, homeDir);
    const title = meta?.["frame:title"] || detail;
    return {
        icon: meta?.["frame:icon"] || meta?.icon || "regular@" + icon,
        label: isDefaultTabName(name) ? (name ? name + "  " + title : title) : name,
    };
}
