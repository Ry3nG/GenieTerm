// Copyright 2026, GenieTerm. Apache-2.0.

import base64 from "base64-js";
import { describe, expect, it } from "vitest";
import { arrayToBase64, base64ToArray, base64ToString, stringToBase64 } from "./util";

describe("base64 helpers", () => {
    it("encodes just the selected bytes, including all byte values and padding lengths", () => {
        const all = Uint8Array.from({ length: 260 }, (_, i) => i);
        for (const end of [1, 2, 3, 257, 258, 259]) {
            const view = all.subarray(1, end);
            expect(arrayToBase64(view)).toBe(base64.fromByteArray(view));
            expect(base64ToArray(arrayToBase64(view))).toEqual(view);
        }
        const text = "a\0你好\r\n🌊";
        expect(base64ToString(stringToBase64(text))).toBe(text);
        expect(base64ToString(null)).toBeNull();
    });

    it("keeps the legacy whitespace, alphabet, padding and malformed input behavior", () => {
        for (const input of ["-_+/", "a\tGk=   ", "aG\u00a0k=   ", "aGl=", "!!!!", "AA==xxxx", ""]) {
            expect(base64ToArray(input)).toEqual(base64.toByteArray(input.replace(/\s+/g, "")));
            expect(base64ToString(input)).toBe(new TextDecoder().decode(base64.toByteArray(input)));
        }
        expect(base64ToArray("aGk=\n")).toEqual(new TextEncoder().encode("hi"));
        expect(() => base64ToString("aGk=\n")).toThrow();
        expect(() => base64ToArray("YQ")).toThrow();
        expect(() => base64ToString("====")).toThrow();
    });
});
