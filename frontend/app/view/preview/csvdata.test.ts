// Copyright 2026, GenieTerm. Apache-2.0.

import { createTable, getCoreRowModel, getSortedRowModel, type SortingState } from "@tanstack/react-table";
import { describe, expect, it } from "vitest";
import { csvRowModel, parseCSV, type CSVRow } from "./csvdata";

describe("CSV preview", () => {
    it("preserves the header heuristic, canonical numbers and leading zeros", () => {
        expect(parseCSV("")).toEqual([]);
        expect(parseCSV("  a,b,c,d\n123,001,1.0,9007199254740993\r\n")).toEqual([
            { a: 123, b: "001", c: "1.0", d: "9007199254740993" },
        ]);
        expect(parseCSV('2,"3"\n4.5,6')).toEqual([
            { "Column 1": 2, "Column 2": 3 },
            { "Column 1": 4.5, "Column 2": 6 },
        ]);
        expect(parseCSV('"标签",n\r\n"二,三\r\n""四""",-4')).toEqual([{ 标签: '二,三\r\n"四"', n: -4 }]);
    });

    it("keeps PapaParse's handling of missing fields, excess fields and quoted text", () => {
        expect(parseCSV('a,b\nx\ny,2,03\nz,"unfinished')).toEqual([
            { a: "x" },
            { a: "y", b: 2, __parsed_extra: ["03"] },
            { a: "z", b: "unfinished" },
        ]);
    });

    it("matches TanStack row IDs, values and sort order, including multi-column ties", () => {
        const records = Array.from({ length: 220 }, (_, i) => [i % 3, "item" + (i % 25), i % 2].join(","));
        const data = parseCSV("n,name,flag.dotted\n" + records.join("\n") + "\n3");
        const columns = Object.keys(data[0]).map((header) => ({ accessorKey: header, header }));
        const build = (full: boolean) =>
            createTable<CSVRow>({
                data,
                columns,
                getCoreRowModel: full ? getCoreRowModel() : csvRowModel,
                getSortedRowModel: getSortedRowModel(),
                state: {},
                onStateChange: () => {},
                renderFallbackValue: null,
                manualPagination: true,
            });
        const original = build(true);
        const compact = build(false);
        const sorted = (table: typeof original, sorting: SortingState) => {
            table.setOptions((old) => ({ ...old, state: { ...table.initialState, sorting } }));
            return table.getRowModel().rows.map((row) => [row.id, row.getValue("n"), row.getValue("name")]);
        };
        for (const sorting of [
            [],
            [{ id: "n", desc: true }],
            [
                { id: "name", desc: false },
                { id: "n", desc: true },
            ],
        ]) {
            expect(sorted(compact, sorting)).toEqual(sorted(original, sorting));
        }
        expect(compact.getColumn("n").getAutoSortDir()).toBe("desc");
        expect(compact.getColumn("name").getAutoSortDir()).toBe("asc");
        compact.setOptions((options) => ({ ...options, data: [{ n: 88 }] }));
        expect(compact.getRowModel().rows.map((row) => row.getValue("n"))).toEqual([88]);
    });
});
