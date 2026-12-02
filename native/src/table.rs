// Copyright 2026, GenieTerm. Apache-2.0.

use csv::{ReaderBuilder, StringRecord};
use std::ffi::{c_char, CStr};
use std::ptr;

// The backing store is immutable after parsing. AppKit copies just the visible
// cells. Row and field offsets fit in 32 bits under the file preview size limit.
struct Table {
    bytes: Vec<u8>,
    fields: Vec<u32>,
    rows: Vec<u32>,
    columns: usize,
    header: bool,
}

fn delimiter(input: &str) -> u8 {
    let mut count = [0; 4];
    let separators = b",;\t|";
    let mut quoted = false;
    for byte in input.bytes() {
        if byte == b'"' {
            quoted = !quoted;
        }
        if quoted {
            continue;
        }
        if byte == b'\n' || byte == b'\r' {
            break;
        }
        if let Some(i) = separators.iter().position(|d| *d == byte) {
            count[i] += 1;
        }
    }
    separators[(0..4).rev().max_by_key(|&i| count[i]).unwrap()]
}

impl Table {
    fn parse(input: &str) -> Option<Table> {
        if input.len() > 10 * 1024 * 1024 {
            return None;
        }
        let input = input
            .trim_start_matches('\u{feff}')
            .trim_start_matches(['\r', '\n']);
        let header = input.starts_with('"') || input.starts_with(char::is_alphabetic);
        let mut reader = ReaderBuilder::new()
            .delimiter(delimiter(input))
            .has_headers(false)
            .flexible(true)
            .from_reader(input.as_bytes());
        let mut table = Table {
            bytes: Vec::with_capacity(input.len() + 1),
            fields: vec![0],
            rows: vec![0],
            columns: 0,
            header,
        };
        let mut record = StringRecord::new();
        while reader.read_record(&mut record).ok()? {
            // Fall back to the text viewer for exceptionally wide data.
            if record.len() > 512 {
                return None;
            }
            table.columns = table.columns.max(record.len());
            for field in record.iter() {
                table.bytes.extend_from_slice(field.as_bytes());
                table.bytes.push(0);
                table.fields.push(table.bytes.len() as u32);
            }
            table.rows.push((table.fields.len() - 1) as u32);
        }
        (table.columns != 0).then_some(table)
    }

    fn field(&self, row: usize, column: usize) -> &[u8] {
        if row >= self.rows.len() - 1 || column >= self.columns {
            return b"\0";
        }
        let index = self.rows[row] as usize + column;
        if index >= self.rows[row + 1] as usize {
            return b"\0";
        }
        &self.bytes[self.fields[index] as usize..self.fields[index + 1] as usize]
    }

    fn sort(&self, order: &mut [u32], column: usize, reverse: bool) {
        let offset = usize::from(self.header);
        let values: Option<Vec<f64>> = (offset..self.rows.len() - 1)
            .map(|i| {
                let bytes = self.field(i, column);
                std::str::from_utf8(&bytes[..bytes.len() - 1])
                    .ok()?
                    .parse()
                    .ok()
            })
            .collect();
        order.sort_by(|&a, &b| {
            let (a, b) = (a as usize, b as usize);
            let result = if let Some(numbers) = &values {
                numbers[a - offset].total_cmp(&numbers[b - offset])
            } else {
                self.field(a, column).cmp(self.field(b, column))
            };
            if reverse {
                result.reverse()
            } else {
                result
            }
        });
    }
}

#[no_mangle]
unsafe extern "C" fn gt_csv(
    text: *const c_char,
    columns: *mut usize,
    rows: *mut usize,
    header: *mut bool,
) -> *mut Table {
    if text.is_null() || columns.is_null() || rows.is_null() || header.is_null() {
        return ptr::null_mut();
    }
    let Some(table) = CStr::from_ptr(text).to_str().ok().and_then(Table::parse) else {
        return ptr::null_mut();
    };
    *columns = table.columns;
    *rows = table.rows.len() - 1;
    *header = table.header;
    Box::into_raw(Box::new(table))
}

#[no_mangle]
unsafe extern "C" fn gt_csv_field(table: *const Table, row: u32, column: usize) -> *const c_char {
    table.as_ref().map_or(ptr::null(), |t| {
        t.field(row as usize, column).as_ptr().cast()
    })
}

#[no_mangle]
unsafe extern "C" fn gt_csv_order(
    table: *const Table,
    column: usize,
    reverse: bool,
    rows: *mut u32,
    count: usize,
) {
    let Some(table) = table.as_ref() else {
        return;
    };
    let first = usize::from(table.header);
    if rows.is_null() || count != table.rows.len() - 1 - first {
        return;
    }
    let order = std::slice::from_raw_parts_mut(rows, count);
    for (index, row) in order.iter_mut().enumerate() {
        *row = (index + first) as u32;
    }
    table.sort(order, column, reverse);
}

#[no_mangle]
unsafe extern "C" fn gt_csv_free(table: *mut Table) {
    if !table.is_null() {
        drop(Box::from_raw(table));
    }
}

#[test]
fn table_handles_quoted_lines_numbers_and_ragged_rows() {
    let t = Table::parse("\u{feff}名称;数值\r\n\"a;b\";10\r\n\"c\nd\";-2\r\n中文;2;3\r\n").unwrap();
    assert_eq!(t.columns, 3);
    assert_eq!(t.field(2, 0), b"c\nd\0");
    assert_eq!(t.field(1, 2), b"\0");
    let mut order = [1, 2, 3];
    t.sort(&mut order, 1, false);
    assert_eq!(order, [2, 3, 1]);
    assert!(!Table::parse("1,2\n3,4").unwrap().header);
}
