// Copyright 2026, GenieTerm. Apache-2.0.

import type { Row, RowModel, Table } from "@tanstack/react-table";
import Papa from "papaparse";

export type CSVRow = Record<string, string | number | string[]>;

function cellValue(value: string) {
    const number = parseFloat(value);
    // Preserve leading zeros, large IDs, dates and other non-canonical numbers.
    return !Number.isNaN(number) && String(number) === value ? number : value;
}

export function parseCSV(content: string): CSVRow[] {
    if (!content) return [];
    const text = content.trim();
    if (/^[a-zA-Z"]/.test(text)) {
        const { data } = Papa.parse<CSVRow>(text, { header: true });
        for (const row of data) {
            for (const key in row) {
                const value = row[key];
                if (typeof value === "string") row[key] = cellValue(value);
            }
        }
        return data;
    }

    const { data } = Papa.parse<string[]>(text);
    const headers = data[0]?.map((_, i) => "Column " + (i + 1)) ?? [];
    return data.map((values) => {
        const row: CSVRow = {};
        for (let i = 0; i < values.length; i++) {
            row[headers[i]] = cellValue(values[i]);
        }
        return row;
    });
}

// The read-only preview uses only flat rows, column accessors and sorting. Share
// one getValue method across all rows instead of building TanStack's full set
// of feature methods, caches and context objects for every row and cell.
export function csvRowModel(table: Table<CSVRow>) {
    let data: CSVRow[];
    let model: RowModel<CSVRow>;

    function getValue(this: Row<CSVRow>, id: string) {
        return table.getColumn(id).accessorFn(this.original, this.index);
    }

    return () => {
        if (data !== table.options.data) {
            data = table.options.data;
            const rows = data.map(
                (original, index) => ({ original, index, id: String(index), getValue }) as Row<CSVRow>
            );
            const rowsById: Record<string, Row<CSVRow>> = {};
            for (const row of rows) rowsById[row.id] = row;
            model = { rows, flatRows: rows, rowsById };
        }
        return model;
    };
}
