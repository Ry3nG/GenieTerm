// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

import { expect, it } from "vitest";
import { cacheCompletion } from "./completion-cache";

it("bounds results across directories and releases expired entries on the next insertion", () => {
    const entries = new Map<string, { ts: number }>();
    const put = (key: string, ts: number) => cacheCompletion(entries, key, { ts }, 1000);
    for (let i = 0; i < 128; i++) put(String(i), i);
    put("0", 128);
    put("more", 129);
    expect(entries.size).toBe(128);
    expect(entries.has("1")).toBe(false);
    put("fresh", 1128);
    expect([...entries.keys()]).toEqual(["0", "more", "fresh"]);
});
