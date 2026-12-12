// Copyright 2025, Command Line Inc.
// SPDX-License-Identifier: Apache-2.0

import { useTableNav } from "@table-nav/react";
import { createColumnHelper, flexRender, getSortedRowModel, useReactTable } from "@tanstack/react-table";
import clsx from "clsx";
import { useLayoutEffect, useMemo, useRef, useState } from "react";
import { csvRowModel, parseCSV, type CSVRow } from "./csvdata";

import { useDimensionsWithExistingRef } from "@/app/hook/useDimensions";
import "./csvview.scss";

interface CSVViewProps {
    parentRef: React.RefObject<HTMLDivElement>;
    content: string;
    filename: string;
    readonly: boolean;
}

const columnHelper = createColumnHelper<CSVRow>();

// TODO remove parentRef dependency -- use own height
const CSVView = ({ parentRef, content }: CSVViewProps) => {
    const headerRef = useRef<HTMLTableRowElement | null>(null);
    const probeRef = useRef<HTMLTableRowElement | null>(null);
    const [tbodyHeight, setHeight] = useState(0);
    const { listeners } = useTableNav();
    const domRect = useDimensionsWithExistingRef(parentRef, 30);
    const parentHeight = domRect?.height ?? 0;

    const parsedData = useMemo(() => parseCSV(content), [content]);
    // Column Definitions
    const columns = useMemo(() => {
        if (parsedData.length === 0) {
            return [];
        }
        const headers = Object.keys(parsedData[0]);
        return headers.map((header) =>
            columnHelper.accessor(header, {
                header: () => header,
            })
        );
    }, [parsedData]);

    useLayoutEffect(() => {
        if (probeRef.current && headerRef.current && parsedData.length && parentRef.current) {
            const rowHeight = probeRef.current.offsetHeight;
            const fullTBodyHeight = rowHeight * parsedData.length;
            const headerHeight = headerRef.current.offsetHeight;
            const maxHeightLessHeader = parentHeight - headerHeight;
            const tbodyHeight = Math.min(maxHeightLessHeader, fullTBodyHeight) - 3; // 3 for the borders

            setHeight(tbodyHeight);
        }
    }, [parentHeight, parsedData]);

    const table = useReactTable({
        manualPagination: true,
        data: parsedData,
        columns,
        getCoreRowModel: csvRowModel,
        getSortedRowModel: getSortedRowModel(),
    });

    const rows = table.getRowModel().rows;
    const visible = table.getVisibleLeafColumns();
    const body = useMemo(
        () =>
            rows.map((row, index) => (
                <tr key={row.id} id={row.id} tabIndex={index}>
                    {visible.map(({ id }) => (
                        <td className="ellipsis" key={id} id={row.id + "_" + id} tabIndex={index}>
                            {row.getValue<CSVRow[string]>(id)}
                        </td>
                    ))}
                </tr>
            )),
        [rows, visible]
    );

    return (
        <div className={clsx("csv-view ellipsis", { show: parentHeight > 0 })} style={{ height: "auto" }}>
            <table className="probe">
                <tbody>
                    <tr ref={probeRef}>
                        <td>dummy data</td>
                    </tr>
                </tbody>
            </table>
            <table {...listeners}>
                <thead>
                    {table.getHeaderGroups().map((headerGroup, index) => (
                        <tr key={headerGroup.id} ref={headerRef} id={headerGroup.id} tabIndex={index}>
                            {headerGroup.headers.map((header, index) => (
                                <th
                                    key={header.id}
                                    colSpan={header.colSpan}
                                    id={header.id}
                                    tabIndex={index}
                                    style={{ width: header.getSize() }}
                                >
                                    {header.isPlaceholder ? null : (
                                        <div
                                            {...{
                                                className: header.column.getCanSort()
                                                    ? "inner cursor-pointer select-none ellipsis"
                                                    : "",
                                                onClick: header.column.getToggleSortingHandler(),
                                            }}
                                        >
                                            {flexRender(header.column.columnDef.header, header.getContext())}
                                            {header.column.getIsSorted() === "asc" ? (
                                                <i className="sort-icon fa-sharp fa-solid fa-sort-up"></i>
                                            ) : header.column.getIsSorted() === "desc" ? (
                                                <i className="sort-icon fa-sharp fa-solid fa-sort-down"></i>
                                            ) : null}
                                        </div>
                                    )}
                                </th>
                            ))}
                        </tr>
                    ))}
                </thead>
                <tbody style={{ height: tbodyHeight }}>{body}</tbody>
            </table>
        </div>
    );
};

export { CSVView };
