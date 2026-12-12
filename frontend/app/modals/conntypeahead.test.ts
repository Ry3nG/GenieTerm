// Copyright 2026, GenieTerm. Apache-2.0.

import { getConnStatusAtom, globalStore } from "@/app/store/global";
import { RpcApi } from "@/app/store/wshclientapi";
import { afterEach, expect, it, vi } from "vitest";
import { connectSelectedHost } from "./conntypeahead";

afterEach(() => vi.restoreAllMocks());

it.each(["error", "connected", "connecting", "disconnected"])("selecting an SSH host in %s state", async (status) => {
    const host = "user@test-" + status;
    globalStore.set(getConnStatusAtom(host), { connection: host, status } as ConnStatus);
    const connect = vi.spyOn(RpcApi, "ConnConnectCommand").mockResolvedValue(undefined);
    const ensure = vi.spyOn(RpcApi, "ConnEnsureCommand").mockResolvedValue(undefined);

    await connectSelectedHost(host, "test-block");

    if (status === "error") {
        expect(connect.mock.calls[0][1]).toEqual({ host, logblockid: "test-block" });
        expect(ensure).not.toHaveBeenCalled();
    } else {
        expect(ensure.mock.calls[0][1]).toEqual({ connname: host, logblockid: "test-block" });
        expect(connect).not.toHaveBeenCalled();
    }
});
