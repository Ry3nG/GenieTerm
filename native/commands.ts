// Copyright 2026, GenieTerm. Apache-2.0.

import { makeCompletionAcceptSequence } from "./web/term/completion/accept";
import { TermCompletionService } from "./web/term/completion/completion-service";
import { makeFigStaticCompletionProvider } from "./web/term/completion/fig-static-provider";
import { makeFileCompletionProvider } from "./web/term/completion/file-provider";
import { makeHelpFallbackCompletionProvider } from "./web/term/completion/help-provider";
import { makeHistoryCompletionProvider } from "./web/term/completion/history-provider";
import { makePathCommandCompletionProvider } from "./web/term/completion/path-provider";
import { makePowerShellParameterCompletionProvider } from "./web/term/completion/powershell-provider";
import { buildCompletionContext } from "./web/term/completion/tokenizer";
import { normalizeShellName, normalizeShellType } from "./web/term/completion/types";
export { isLikelyNaturalLanguageCommand } from "./web/term/command-language";
export { classifyCommandRisk, commandHasHiddenCharacters } from "./web/term/command-risk";

declare function loadSpecJSON(command: string): string;
declare function hasSpec(command: string): boolean;
type Call = (method: string, data: object, result: (value: any) => void) => void;

export async function suggest(input, env, call: Call, done) {
    try {
        const ctx = buildCompletionContext(input, {
            ...env,
            env: {},
            shellType: normalizeShellType(env.shell),
            shellName: normalizeShellName(env.shell),
        });
        const rpc = (method: string, data: object) => new Promise<any>((resolve) => call(method, data, resolve));
        const runGenerator = (req) =>
            rpc("runcompletiongen", {
                connname: req.connId,
                command: req.command,
                args: req.args,
                env: req.env,
                cwd: req.cwd,
                timeoutms: 1500,
            });
        const service = new TermCompletionService(
            [
                makeHistoryCompletionProvider(),
                makeFigStaticCompletionProvider({
                    loadSpec: async (name) => JSON.parse(loadSpecJSON(name)),
                    runGenerator,
                }),
                makePathCommandCompletionProvider(runGenerator),
                makePowerShellParameterCompletionProvider(runGenerator),
                makeHelpFallbackCompletionProvider(runGenerator, hasSpec),
                makeFileCompletionProvider((path, c) =>
                    rpc("fileliststream", {
                        path: "genie://" + (c.connId || "local") + "/" + path,
                        opts: { limit: 1000 },
                    })
                ),
            ],
            { providerTimeoutMs: 0 }
        );
        const items = await service.provideCompletions(ctx);
        done(
            items.slice(0, 50).map((item) => ({
                label: item.label,
                detail: item.detail || item.kind,
                dangerous: !!item.isDangerous,
                sequence: makeCompletionAcceptSequence(ctx, item),
            }))
        );
    } catch {
        done([]);
    }
}
