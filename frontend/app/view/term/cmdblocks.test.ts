// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import type * as TermTypes from "@xterm/xterm";
import { describe, expect, it } from "vitest";

import {
    type CmdBlock,
    blockEndLine,
    blockHasCommand,
    findCmdBlockAtLine,
    getBlockOutputText,
    hashTerminalSnapshot,
    isCmdBlockCommandPlaceholder,
    makeCmdBlockCommandTooLargePlaceholder,
    makeCmdBlockDecorationSpecs,
    makeCmdBlockIndexSnapshot,
    parseCmdBlockIndexSnapshot,
} from "./cmdblocks";

function marker(line: number): TermTypes.IMarker {
    return { line, dispose: () => {} } as any;
}

function block(overrides: Partial<CmdBlock>): CmdBlock {
    return {
        id: 1,
        startMarker: marker(2),
        endMarker: marker(5),
        command: "npm test",
        exitCode: 0,
        state: "done",
        startTs: 100,
        doneTs: 200,
        cwd: "/repo",
        ...overrides,
    };
}

function buffer(overrides: Partial<TermTypes.IBuffer> = {}): TermTypes.IBuffer {
    return {
        baseY: 10,
        cursorY: 4,
        type: "normal",
        ...overrides,
    } as any;
}

describe("cmdblocks", () => {
    it("binds checkpoint hashes to the raw offset and command index", async () => {
        const size = { rows: 24, cols: 80 };
        const first = await hashTerminalSnapshot("terminal", 100, size, "[]", 2, 1000);
        expect(await hashTerminalSnapshot("terminal", 100, size, "[]", 2, 1000)).toBe(first);
        expect(await hashTerminalSnapshot("terminal", 101, size, "[]", 2, 1000)).not.toBe(first);
        expect(await hashTerminalSnapshot("terminal", 100, size, "[1]", 2, 1000)).not.toBe(first);
    });

    it("copies output after a multiline shell prompt without including the command", () => {
        const values = ["~", "❯ echo hello", "hello", "world", "~"];
        const terminal = {
            buffer: {
                active: {
                    baseY: 0,
                    cursorY: 4,
                    length: values.length,
                    getLine: (index: number) => ({ translateToString: () => values[index], isWrapped: false }),
                },
            },
        } as unknown as TermTypes.Terminal;
        expect(
            getBlockOutputText(
                block({ startMarker: marker(0), outputMarker: marker(2), endMarker: marker(4) }),
                terminal
            )
        ).toBe("hello\nworld");
    });

    it("extracts the exact logical tail for AI without decoding unrelated scrollback", () => {
        const values = [...Array(20000).fill("old"), "start ", "中文", "", "last", "   ", ""];
        let decoded = 0;
        const terminal = {
            buffer: {
                active: buffer({
                    length: values.length,
                    getLine: (i) =>
                        ({
                            isWrapped: i === 20001 || i === 20004,
                            translateToString(trim: boolean) {
                                decoded++;
                                return trim ? values[i].trimEnd() : values[i];
                            },
                        }) as TermTypes.IBufferLine,
                }),
            },
        } as unknown as TermTypes.Terminal;
        const command = block({ endMarker: marker(values.length) });
        const tail = getBlockOutputText(command, terminal, 3);
        expect(tail).toBe("start 中文\n\nlast");
        expect(decoded).toBeLessThan(10);
        expect(tail).toBe(getBlockOutputText(command, terminal).split("\n").slice(-3).join("\n"));
    });

    it("restores only a command index paired with the same terminal checkpoint", () => {
        const snapshot = makeCmdBlockIndexSnapshot(
            [block({ id: 3, startMarker: marker(2), endMarker: marker(5) }), block({ id: 4, startMarker: marker(-1) })],
            512,
            90,
            2000,
            40
        );

        expect(snapshot.blocks).toHaveLength(1);
        expect(parseCmdBlockIndexSnapshot(JSON.stringify(snapshot), 512, 90, 2000)).toEqual(snapshot);
        expect(parseCmdBlockIndexSnapshot(JSON.stringify(snapshot), 513, 90, 2000)).toBeNull();
        expect(parseCmdBlockIndexSnapshot(JSON.stringify(snapshot), 512, 80, 2000)).toBeNull();
        expect(parseCmdBlockIndexSnapshot("{", 512, 90, 2000)).toBeNull();
        expect(
            parseCmdBlockIndexSnapshot(
                { ...snapshot, blocks: [{ ...snapshot.blocks[0], startline: -1 }] },
                512,
                90,
                2000
            )
        ).toBeNull();
    });

    it("rejects a command index recorded with a different scrollback or buffer length", () => {
        const snapshot = makeCmdBlockIndexSnapshot(
            [block({ id: 3, startMarker: marker(2), endMarker: marker(5) })],
            512,
            90,
            2000,
            40
        );

        expect(snapshot).toMatchObject({ scrollback: 2000, bufferlength: 40 });
        expect(parseCmdBlockIndexSnapshot(JSON.stringify(snapshot), 512, 90, 1000)).toBeNull();
        expect(parseCmdBlockIndexSnapshot({ ...snapshot, bufferlength: 4 }, 512, 90, 2000)).toBeNull();
        expect(parseCmdBlockIndexSnapshot({ ...snapshot, version: 1 }, 512, 90, 2000)).toBeNull();
        const { scrollback: _scrollback, ...legacy } = snapshot;
        expect(parseCmdBlockIndexSnapshot(legacy, 512, 90, 2000)).toBeNull();
    });

    it("round-trips interrupted blocks and recognizes oversized command placeholders", () => {
        const snapshot = makeCmdBlockIndexSnapshot(
            [block({ id: 3, exitCode: null, interrupted: true, startTs: 0, doneTs: null })],
            512,
            90,
            2000,
            40
        );

        expect(parseCmdBlockIndexSnapshot(JSON.stringify(snapshot), 512, 90, 2000).blocks[0].interrupted).toBe(true);
        expect(isCmdBlockCommandPlaceholder(makeCmdBlockCommandTooLargePlaceholder(9000))).toBe(true);
        expect(isCmdBlockCommandPlaceholder("# command too large")).toBe(false);
        expect(isCmdBlockCommandPlaceholder("npm test")).toBe(false);
        expect(isCmdBlockCommandPlaceholder(null)).toBe(false);
    });

    it("treats a missing block as having no command", () => {
        expect(blockHasCommand(undefined)).toBe(false);
        expect(blockHasCommand(null)).toBe(false);
    });

    it("builds decoration specs only for completed command blocks with valid ranges", () => {
        const first = block({ id: 1, startMarker: marker(2), endMarker: marker(6) });
        const last = block({ id: 2, startMarker: marker(8), endMarker: null });

        expect(
            makeCmdBlockDecorationSpecs(
                [
                    first,
                    block({ id: 3, command: "  " }),
                    block({ id: 4, state: "running" }),
                    block({ id: 5, startMarker: marker(-1) }),
                    last,
                ],
                buffer(),
                120
            )
        ).toEqual([
            { block: first, cols: 120, rows: 4 },
            { block: last, cols: 120, rows: 7 },
        ]);
    });

    it("resolves jump-past-output and hover targets from buffer ranges", () => {
        const first = block({ id: 1, startMarker: marker(2), endMarker: marker(6) });
        const running = block({
            id: 2,
            startMarker: marker(6),
            endMarker: null,
            state: "running",
            exitCode: null,
        });
        const buf = buffer({ baseY: 8, cursorY: 2 });

        expect(blockEndLine(first, buf)).toBe(6);
        expect(findCmdBlockAtLine([first, running], 3, buf)?.id).toBe(1);
        expect(findCmdBlockAtLine([first, running], 7, buf)?.id).toBe(2);
        expect(findCmdBlockAtLine([first, running], 1, buf)).toBeNull();
    });
});
