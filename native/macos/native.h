// Copyright 2026, GenieTerm. Apache-2.0.

#ifndef GENIETERM_NATIVE_H
#define GENIETERM_NATIVE_H

#include <stddef.h>
#include <stdbool.h>
#include <stdint.h>

void *gt_open(const char *helper, uint16_t cols, uint16_t rows,
              void (*wake)(void *), void *context);
void *gt_open_external(uint16_t cols, uint16_t rows, void (*wake)(void *), void *context);
int64_t gt_feed(void *terminal, const uint8_t *bytes, size_t length, uint64_t epoch, uint64_t offset,
                void (*reply)(void *, const uint8_t *, size_t), void *context);
void gt_reset(void *terminal, uint16_t cols, uint16_t rows);
void gt_configure(void *terminal, uint32_t history, const uint32_t colors[18]);
char *gt_effects(void *terminal, uint8_t *bell);
char *gt_link(void *terminal, int32_t row, uint16_t col);
void gt_status(void *terminal, const char *status);
const char *gt_last_error(void);
void gt_close(void *terminal);
void gt_input(void *terminal, const uint8_t *bytes, size_t length);
void gt_resize(void *terminal, uint16_t cols, uint16_t rows);
void gt_scroll(void *terminal, int32_t delta);
void gt_clear_scrollback(void *terminal);
void gt_jump_command(void *terminal, int32_t direction);
char *gt_snapshot(void *terminal);
char *gt_search(void *terminal, const char *query, int32_t start, int32_t end);
char *gt_find(void *terminal, const char *query, int32_t row, int32_t col, bool backwards);
char *gt_text_range(void *terminal, int32_t start_col, int32_t start_row,
                    int32_t end_col, int32_t end_row);
char *gt_text_block(void *terminal, int32_t start_col, int32_t start_row,
                    int32_t end_col, int32_t end_row);
bool gt_wrapped_bounds(void *terminal, int32_t row, int32_t *first, int32_t *last);
void gt_free_string(char *string);

char *gt_take_commands(void *terminal);
char *gt_retained_commands(void *terminal);

void *gt_csv(const char *text, size_t *columns, size_t *rows, bool *header);
// Cell storage is borrowed until gt_csv_free.
const char *gt_csv_field(const void *table, uint32_t row, size_t column);
void gt_csv_order(const void *table, size_t column, bool reverse, uint32_t *rows, size_t count);
void gt_csv_free(void *table);

#endif
