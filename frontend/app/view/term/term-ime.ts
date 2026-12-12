// Copyright 2026, GenieTerm. Apache-2.0.

import type { Terminal } from "@xterm/xterm";

// xterm 6 updates the composition end offset on a timer. A keydown arriving first
// forces a synchronous flush with the previous offset. substring swaps reversed
// offsets, so that flush can repeat the previous character instead of the new word.
export function trackMacComposition(terminal: Terminal) {
    const textarea = terminal.textarea;
    const onCommit = (event: CompositionEvent) => {
        // xterm has no public API for this offset. Leave other versions and
        // non-append edits alone. xterm still owns all input delivery.
        const core = (terminal as any)._core;
        const position = core?._compositionHelper?._compositionPosition;
        if (typeof position?.start !== "number" || typeof position.end !== "number") {
            return;
        }
        if (textarea.value.slice(position.start) === event.data && position.start <= textarea.value.length) {
            position.end = textarea.value.length;
        }
    };
    textarea.addEventListener("compositionend", onCommit);
    return { dispose: () => textarea.removeEventListener("compositionend", onCommit) };
}
