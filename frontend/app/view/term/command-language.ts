// Copyright 2026, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

function hasShellOperators(command: string): boolean {
    return /[;&|<>`\\]|\$\(|\${/.test(command);
}

function startsLikeShellCommand(command: string): boolean {
    return /^(?:\.\/|\/|~\/|\w+=|sudo\b|cd\b|ls\b|git\b|grep\b|rg\b|find\b|cat\b|echo\b|npm\b|pnpm\b|yarn\b|python(?:3)?\b|node\b|go\b|make\b|docker\b|kubectl\b|ssh\b|curl\b|wget\b|df\b|du\b|lsof\b|ps\b|kill\b|chmod\b|chown\b|mkdir\b|touch\b|cp\b|mv\b|rm\b|brew\b|apt(?:-get)?\b|pip(?:3)?\b|sed\b|awk\b|tail\b|head\b|less\b|more\b|vim\b|nvim\b|code\b|open\b)/i.test(
        command
    );
}

function containsCJKText(command: string): boolean {
    return /[㐀-鿿]/u.test(command);
}

export function isLikelyNaturalLanguageCommand(command: string): boolean {
    const trimmed = command.trim();
    if (!trimmed || hasShellOperators(trimmed) || startsLikeShellCommand(trimmed)) {
        return false;
    }
    if (containsCJKText(trimmed)) {
        return /帮|请|看|查|找|列|显示|告诉|解释|怎么|为什么|一下|磁盘|空间|文件|目录|端口|进程|状态|使用|容量/u.test(
            trimmed
        );
    }
    const words = trimmed.match(/[A-Za-z][A-Za-z'-]*/g) ?? [];
    if (words.length < 3 && !/[?.!]$/.test(trimmed)) {
        return false;
    }
    return (
        /[?.!]$/.test(trimmed) ||
        /\b(help|please|show|check|tell|what|why|how|can|could|need|want|me|my|usage|disk|file|files|folder|directory|port)\b/i.test(
            trimmed
        )
    );
}
