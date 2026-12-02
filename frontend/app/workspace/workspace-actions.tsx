// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import { Tooltip } from "@/app/element/tooltip";
import { OnboardingAnchor } from "@/app/onboarding/onboarding-events";
import { ContextMenuModel } from "@/app/store/contextmenu";
import {
    atoms,
    createBlock,
    getBlockComponentModel,
    getFocusedBlockId,
    globalStore,
    refocusNode,
    WOS,
} from "@/app/store/global";
import { getAppCommands, getNewBlockCommands, toggleWidgetsBar } from "@/app/store/keymodel";
import { modalsModel } from "@/app/store/modalmodel";
import type { TermViewModel } from "@/app/view/term/term-model";
import { fireAndForget } from "@/util/util";
import { memo } from "react";
import { widgetsVisible } from "./widgetfilter";
import { ActionSlotWidth, splitShortcuts } from "./workspace-action-layout";

function tryPaneAction(blockId: string, action: "ssh" | "history"): boolean {
    const pane = getBlockComponentModel(blockId);
    if (action === "ssh" && pane?.openSwitchConnection) {
        refocusNode(blockId);
        pane.openSwitchConnection();
        return true;
    }
    if (action === "history" && pane?.viewModel?.viewType === "term") {
        refocusNode(blockId);
        (pane.viewModel as TermViewModel).openCommandLibrary();
        return true;
    }
    return false;
}

const PendingTabs = new Set<string>();

export async function openPaneAction(action: "ssh" | "history") {
    const tabId = globalStore.get(atoms.staticTabId);
    if (!tabId || PendingTabs.has(tabId)) return;
    if (tryPaneAction(getFocusedBlockId(), action)) return;

    // History belongs to a terminal. Never switch the connection of an unrelated pane.
    if (action === "history") {
        const tab = globalStore.get(WOS.getWaveObjectAtom<Tab>(WOS.makeORef("tab", tabId)));
        if (tab?.blockids?.some((id) => tryPaneAction(id, action))) return;
    }
    PendingTabs.add(tabId);
    try {
        const blockId = await createBlock({ meta: { view: "term", controller: "shell" } });
        // The layout is focused synchronously, but its block frame mounts in React.
        const deadline = performance.now() + 3000;
        while (globalStore.get(atoms.staticTabId) === tabId && getFocusedBlockId() === blockId) {
            if (tryPaneAction(blockId, action) || performance.now() >= deadline) return;
            await new Promise((resolve) => setTimeout(resolve, 50));
        }
    } finally {
        PendingTabs.delete(tabId);
    }
}

function runShortcut(id: string) {
    if (id === "ssh" || id === "history") {
        fireAndForget(() => openPaneAction(id));
    } else if (id === "palette") {
        if (!modalsModel.isModalOpen("CommandPalette")) modalsModel.pushModal("CommandPalette");
    } else {
        const commands = id.startsWith("app:") ? getAppCommands() : getNewBlockCommands();
        commands.find((command) => command.id === id)?.run();
    }
}

const ExtraCommands = new Set([
    "block:new-terminal",
    "block:new-host-processes",
    "block:new-host-ports",
    "block:new-web",
    "app:quick-start",
    "app:keybindings-editor",
]);

function showMore(slots: number, event: React.MouseEvent) {
    const menu: ContextMenuItem[] = splitShortcuts(slots).overflow.map(({ id, label }) => ({
        label,
        click: () => runShortcut(id),
    }));
    for (const commands of [getNewBlockCommands(), getAppCommands()]) {
        if (menu.length) menu.push({ type: "separator" });
        for (const command of commands) {
            if (ExtraCommands.has(command.id)) menu.push({ label: command.label, click: command.run });
        }
    }
    const ws = globalStore.get(atoms.workspace);
    const config = globalStore.get(atoms.fullConfigAtom);
    if (!config?.settings?.["app:hidesidebar"]) {
        menu.push(
            { type: "separator" },
            {
                label: "Show Widgets Bar",
                type: "checkbox",
                checked: widgetsVisible(ws?.meta?.["layout:widgetsvisible"], ws?.oid, config),
                click: toggleWidgetsBar,
            }
        );
    }
    ContextMenuModel.getInstance().showContextMenu(menu, event);
}

const More = { id: "more", label: "More", icon: "ellipsis" };
const Anchors = { "block:new-host": OnboardingAnchor.WidgetHost, "block:new-files": OnboardingAnchor.WidgetFiles };

export const WorkspaceActions = memo(({ slots }: { slots: number }) => (
    <div
        role="group"
        onKeyDown={(event) => {
            if (!event.ctrlKey && !event.metaKey && !event.altKey && [" ", "Enter", "Tab"].includes(event.key)) {
                // Leave native button activation and focus traversal to the browser.
                event.stopPropagation();
            }
        }}
        aria-label="Workspace actions"
        className="flex items-center"
        style={{ WebkitAppRegion: "no-drag" } as React.CSSProperties}
    >
        {[...splitShortcuts(slots).visible, More].map(({ id, label, icon }) => (
            <Tooltip
                key={id}
                content={label}
                placement="bottom"
                hideOnClick
                divStyle={{ width: ActionSlotWidth }}
                divClassName="flex justify-center"
            >
                <button
                    type="button"
                    data-onboarding={Anchors[id]}
                    aria-label={label}
                    aria-haspopup={id === "more" ? "menu" : undefined}
                    className="flex h-[26px] w-[30px] cursor-pointer items-center justify-center rounded-md text-[14px] text-secondary hover:bg-hoverbg hover:text-primary focus-visible:outline-2 focus-visible:outline-accent"
                    onMouseDown={(event) => event.preventDefault()}
                    onClick={(event) => (id === "more" ? showMore(slots, event) : runShortcut(id))}
                >
                    <i aria-hidden="true" className={`fa-sharp fa-regular fa-${icon}`} />
                </button>
            </Tooltip>
        ))}
    </div>
));

WorkspaceActions.displayName = "WorkspaceActions";
