// Copyright 2026, GenieTerm. Apache-2.0.

import type { Terminal } from "@xterm/xterm";
import { expect, it } from "vitest";
import { trackMacComposition } from "./term-ime";

function makeFixture(value: string, start: number, end: number) {
    const textarea = Object.assign(new EventTarget(), { value });
    const position = { start, end };
    const terminal = { textarea, _core: { _compositionHelper: { _compositionPosition: position } } };
    const listener = trackMacComposition(terminal as unknown as Terminal);
    const commit = (data: string) => textarea.dispatchEvent(Object.assign(new Event("compositionend"), { data }));
    const flush = () => textarea.value.substring(position.start, position.end);
    return { listener, commit, flush, position };
}

it("flushes the new word before the next key instead of repeating the previous space", () => {
    const { commit, flush } = makeFixture("ssh paw", 4, 3);
    expect(flush()).toBe(" ");
    commit("paw");
    expect(flush()).toBe("paw");
});

it.each(["中文", "𠮷", ""])("handles a commit or cancellation of %j after a hyphen", (text) => {
    const { commit, flush } = makeFixture("paw-" + text, 4, 3);
    commit(text);
    expect(flush()).toBe(text);
});

it("leaves unrelated edits and detached terminals alone", () => {
    const { listener, commit, position } = makeFixture("ssh paw", 4, 3);
    commit("other");
    expect(position.end).toBe(3);
    listener.dispose();
    commit("paw");
    expect(position.end).toBe(3);
});
