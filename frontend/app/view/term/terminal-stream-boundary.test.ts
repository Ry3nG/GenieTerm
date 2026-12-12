// Copyright 2026, GenieTerm. Apache-2.0.

import { describe, expect, it } from "vitest";
import { TerminalStreamBoundaryTracker } from "./terminal-stream-boundary";

describe("TerminalStreamBoundaryTracker", () => {
    it("waits for split OSC, CSI, and UTF-8 sequences before allowing a cache checkpoint", () => {
        const tracker = new TerminalStreamBoundaryTracker();
        tracker.feed(new TextEncoder().encode("hello\x1b]16162;A"));
        expect(tracker.isSafe).toBe(false);
        tracker.feed(new Uint8Array([0x1b]));
        expect(tracker.isSafe).toBe(false);
        tracker.feed(new Uint8Array([0x5c, 0x1b, 0x5b, 0x33]));
        expect(tracker.isSafe).toBe(false);
        tracker.feed(new Uint8Array([0x31, 0x6d, 0xe4, 0xbd]));
        expect(tracker.isSafe).toBe(false);
        tracker.feed(new Uint8Array([0xa0]));
        expect(tracker.isSafe).toBe(true);
    });

    it("resets after terminal truncation", () => {
        const tracker = new TerminalStreamBoundaryTracker();
        tracker.feed(new Uint8Array([0x1b, 0x5d]));
        expect(tracker.isSafe).toBe(false);
        tracker.reset();
        expect(tracker.isSafe).toBe(true);
    });

    it("skips ASCII runs only outside strings, C1 sequences and incomplete UTF-8", () => {
        const tracker = new TerminalStreamBoundaryTracker();
        const ascii = new TextEncoder().encode("logs\r\n".repeat(1024));
        tracker.feed(ascii);
        tracker.feed(Uint8Array.of(0xc2));
        tracker.feed(Uint8Array.of(0x9d)); // continuation, not an OSC introducer
        expect(tracker.isSafe).toBe(true);
        tracker.feed(Uint8Array.of(0xe4, 0x1b, 0x50)); // ESC interrupts incomplete UTF-8
        tracker.feed(ascii);
        expect(tracker.state).toBe("string");
        tracker.feed(Uint8Array.of(0x18, 0x9d)); // cancel DCS and start OSC
        tracker.feed(ascii);
        expect(tracker.state).toBe("osc");
        tracker.feed(Uint8Array.of(7));
        expect(tracker.isSafe).toBe(true);
    });
});
