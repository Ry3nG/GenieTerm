// Copyright 2026, GenieTerm. Apache-2.0.

import { makeCompletionAcceptSequence } from "@/app/view/term/completion/accept";
import { TermCompletionService } from "@/app/view/term/completion/completion-service";
import { makeFigStaticCompletionProvider } from "@/app/view/term/completion/fig-static-provider";
import { makeFileCompletionProvider } from "@/app/view/term/completion/file-provider";
import { makeHelpFallbackCompletionProvider } from "@/app/view/term/completion/help-provider";
import { makeHistoryCompletionProvider } from "@/app/view/term/completion/history-provider";
import { makePathCommandCompletionProvider } from "@/app/view/term/completion/path-provider";
import { makePowerShellParameterCompletionProvider } from "@/app/view/term/completion/powershell-provider";
import { buildCompletionContext } from "@/app/view/term/completion/tokenizer";
import { normalizeShellName, normalizeShellType } from "@/app/view/term/completion/types";
export { isLikelyNaturalLanguageCommand } from "@/app/view/term/command-language";
export { classifyCommandRisk, commandHasHiddenCharacters } from "@/app/view/term/command-risk";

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
