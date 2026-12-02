// Copyright 2026, GenieTerm. Apache-2.0.
import { VDomView } from "@/app/view/vdom/vdom";
import { VDomModel } from "@/app/view/vdom/vdom-model";
import { adaptFromReactOrNativeKeyEvent } from "@/util/keyutil";
import { atom } from "jotai";
import { flushSync } from "react-dom";
import { createRoot } from "react-dom/client";
import { block, globalStore } from "./vdom-env";

let model: VDomModel;
const focused = atom(false);

export async function mount(id: string, route: string, ref: string) {
    if (!crypto.randomUUID) Object.defineProperty(crypto, "randomUUID", { value: () => ref });
    globalStore.set(block, { oid: id, meta: { "vdom:route": route, "vdom:persist": true } });
    model = new VDomModel({ blockId: id, nodeModel: { isFocused: focused } } as ViewModelInitType);
    const root = createRoot(document.getElementById("app"));
    flushSync(() => root.render(<VDomView blockId={id} model={model} />));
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
    // The native bridge already verified the owner. Let the model confirm the
    // route, then send its first frame before WebKit can suspend hidden timers.
    await Promise.resolve();
    if (model.routeConfirmed && model.queuedUpdate) {
        clearTimeout(model.queuedUpdate.timeoutId);
        await model._sendRenderRequest(true);
    }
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
