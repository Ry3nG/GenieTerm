// Copyright 2026, GenieTerm. Apache-2.0.
import { VDomView } from "@/app/view/vdom/vdom";
import { VDomModel } from "@/app/view/vdom/vdom-model";
import { adaptFromReactOrNativeKeyEvent } from "@/util/keyutil";
import { atom } from "jotai";
import { createRoot } from "react-dom/client";
import { block, globalStore } from "./vdom-env";

let model: VDomModel;
const focused = atom(false);

export function mount(id: string, route: string, ref: string) {
    if (!crypto.randomUUID) Object.defineProperty(crypto, "randomUUID", { value: () => ref });
    globalStore.set(block, { oid: id, meta: { "vdom:route": route, "vdom:persist": true } });
    model = new VDomModel({ blockId: id, nodeModel: { isFocused: focused } } as ViewModelInitType);
    const root = createRoot(document.getElementById("app"));
    root.render(<VDomView blockId={id} model={model} />);
    window.addEventListener("resize", () => model.queueUpdate());
    window.addEventListener("focus", () => {
        globalStore.set(focused, true);
        model.queueUpdate();
    });
    window.addEventListener("blur", () => {
        globalStore.set(focused, false);
        model.queueUpdate();
    });
    document.addEventListener("keydown", (event) => {
        if (!event.defaultPrevented && model.keyDownHandler(adaptFromReactOrNativeKeyEvent(event))) {
            event.preventDefault();
        }
    });
}

export function requestUpdate() {
    model?.queueUpdate(true);
}

export function finish() {
    if (model) {
        model.disposed = true;
        model.dispose();
    }
}
