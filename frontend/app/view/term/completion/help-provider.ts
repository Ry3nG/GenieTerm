// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import { cacheCompletion } from "./completion-cache";
import type { RunCompletionGenerator } from "./fig-static-provider";
import { getPowerShellCommandMetadata } from "./powershell-provider";
import type { CompletionItem, CompletionProvider } from "./types";

// Fallback completions for commands with no Fig spec (e.g. nvidia-smi, lsb_release, internal
// tools): run `<cmd> --help` once (cached) and extract flags from the output. This covers the
// long tail that even Warp misses, since Warp's completions are the same Fig corpus that has
// no nvidia-smi spec either.

const HelpCacheTtlMs = 60000;
const HelpCache = new Map<string, { ts: number; items: Promise<RawHelpFlag[]> }>();

type RawHelpFlag = { label: string; insertText: string; detail?: string };

function stripCommandPath(text: string): string {
    if (!text) {
        return text;
    }
    return text.split("/").pop() ?? text;
}

function startsWithIgnoreCase(value: string, prefix: string): boolean {
    return value.toLowerCase().startsWith(prefix.toLowerCase());
}

// Heuristic flag extractor for `--help` output: look at lines that introduce an option
// (leading whitespace then a dash), pull every -x/--long form, and treat the text after the
// last 2+-space column gap as the description.
export function parseHelpFlags(helpText: string): RawHelpFlag[] {
    const flags: RawHelpFlag[] = [];
    const seen = new Set<string>();
    for (const line of helpText.split("\n")) {
        if (!/^\s*-{1,2}[A-Za-z]/.test(line)) {
            continue;
        }
        const names = [...line.matchAll(/(?<![\w-])(--?[A-Za-z][\w-]*)/g)].map((match) => match[1]);
        if (names.length === 0) {
            continue;
        }
        const descMatch = line.match(/.*\s{2,}(\S.*)$/);
        const detail = descMatch ? descMatch[1].trim() : undefined;
        for (const name of names) {
            if (seen.has(name)) {
                continue;
            }
            seen.add(name);
            flags.push({ label: name, insertText: name, detail });
        }
    }
    return flags;
}

export function makeHelpFallbackCompletionProvider(
    runGenerator: RunCompletionGenerator | undefined,
    hasFigSpec: (command: string) => boolean | Promise<boolean>
): CompletionProvider {
    return {
        id: "help",
        priority: 3,
        provideCompletions: async (ctx): Promise<CompletionItem[]> => {
            if (runGenerator == null || ctx.tokenIndex <= 0) {
                return [];
            }
            // only when completing a flag, and only for commands Fig doesn't already cover
            // (so we never run `git --help` etc. - that would page and Fig has it anyway)
            const completingFlag = ctx.searchTerm.startsWith("-") || ctx.tokenType === "option";
            if (!completingFlag) {
                return [];
            }
            const command = stripCommandPath(ctx.tokens[0]?.text);
            if (!command || (await hasFigSpec(command))) {
                return [];
            }
            if (ctx.shellType === "pwsh" && !(await getPowerShellCommandMetadata(runGenerator, ctx))?.native) {
                return [];
            }
            const cacheKey = `${ctx.connId}\u0000${command}`;
            let entry = HelpCache.get(cacheKey);
            if (entry == null || Date.now() - entry.ts > HelpCacheTtlMs) {
                const itemsPromise = runGenerator({ command, args: ["--help"], cwd: ctx.cwd, connId: ctx.connId })
                    .then((res) => (res != null && res.supported ? parseHelpFlags(res.stdout) : []))
                    .catch(() => []);
                entry = { ts: Date.now(), items: itemsPromise };
                cacheCompletion(HelpCache, cacheKey, entry, HelpCacheTtlMs);
            }
            const raw = await entry.items;
            return raw
                .filter((flag) => startsWithIgnoreCase(flag.label, ctx.searchTerm))
                .map((flag, idx) => ({
                    label: flag.label,
                    insertText: flag.insertText,
                    kind: "flag" as const,
                    detail: flag.detail,
                    score: 300 - idx,
                    source: "help",
                }));
        },
    };
}
