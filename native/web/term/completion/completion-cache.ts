// Copyright 2026, GenieTerm.
// SPDX-License-Identifier: Apache-2.0

const MaxCompletionEntries = 128;

// A workspace may visit many directories and hosts. Evict old results on
// insertion without waking idle terminals to service expiration timers.
export function cacheCompletion<T extends { ts: number }>(cache: Map<string, T>, key: string, entry: T, ttlMs: number) {
    cache.delete(key);
    for (const [oldKey, old] of cache) {
        if (entry.ts - old.ts <= ttlMs) break;
        cache.delete(oldKey);
    }
    if (cache.size >= MaxCompletionEntries) cache.delete(cache.keys().next().value);
    cache.set(key, entry);
}
