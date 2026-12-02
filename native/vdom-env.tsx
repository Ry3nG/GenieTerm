// Copyright 2026, GenieTerm. Apache-2.0.
import { atom, getDefaultStore } from "jotai";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";

export const globalStore = getDefaultStore();
export const block = atom({ oid: "", meta: { "vdom:route": "", "vdom:persist": true } });
export const WOS = { getWaveObjectAtom: () => block };
export const makeORef = (type: string, id: string) => type + ":" + id;
export const makeFeBlockRouteId = (id: string) => "feblock:" + id;
export const getBlockMetaKeyAtom = (_id: string, key: string) => atom((get) => get(block).meta[key]);
export const PLATFORM = "darwin";
export const PlatformMacOS = "darwin";
export const getWebServerEndpoint = () => "genie-app://assets";

export class WshClient {
    constructor(readonly routeId: string) {}
}

// The native workspace owns route registration and watches route:down.
// JavaScript only submits frontend updates to this block's chosen process.
export const DefaultRouter = { registerRoute() {}, unregisterRoute() {} };
export const waveEventSubscribeSingle = () => () => {};
export const TabRpcClient = null;

declare const webkit: { messageHandlers: { render: { postMessage: (json: string) => Promise<string> } } };
export const RpcApi = {
    WaitForRouteCommand: async () => true,
    async VDomRenderCommand(_client, update) {
        const result = await webkit.messageHandlers.render.postMessage(JSON.stringify(update));
        return JSON.parse(result);
    },
};

export function Markdown({ text, className, style }) {
    return (
        <div className={className} style={style}>
            <ReactMarkdown remarkPlugins={[remarkGfm]}>{text}</ReactMarkdown>
        </div>
    );
}
