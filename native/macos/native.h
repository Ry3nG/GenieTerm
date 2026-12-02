// Copyright 2026, GenieTerm. Apache-2.0.

#ifndef GENIETERM_NATIVE_H
#define GENIETERM_NATIVE_H

#include <stddef.h>
#include <stdint.h>

void *gt_open(const char *helper, uint16_t cols, uint16_t rows,
              void (*wake)(void *), void *context);
const char *gt_last_error(void);
void gt_close(void *terminal);
void gt_input(void *terminal, const uint8_t *bytes, size_t length);
void gt_resize(void *terminal, uint16_t cols, uint16_t rows);
void gt_scroll(void *terminal, int32_t delta);
void gt_jump_command(void *terminal, int32_t direction);
char *gt_snapshot(void *terminal);
char *gt_text_range(void *terminal, int32_t start_col, int32_t start_row,
                    int32_t end_col, int32_t end_row);
void gt_free_string(char *string);

#endif
