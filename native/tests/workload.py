#!/usr/bin/env python3
# Copyright 2026, GenieTerm. Apache-2.0.
"""Foreground PTY workloads shared by both renderers."""

import json
import os
import re
import select
import sys
import termios
import time
import tty
from pathlib import Path


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def cursor_reply(fd, pending=None, stop=None):
    write_all(fd, b"\x1b[6n")
    reply = b""
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        remaining = max(0, deadline - time.monotonic())
        if not select.select([fd], [], [], min(0.25, remaining) if stop else remaining)[0]:
            if stop and stop.exists():
                return None
            continue
        reply += os.read(fd, 512)
        match = re.search(rb"\x1b\[\d+;\d+R", reply)
        if match:
            if pending is not None:
                pending.extend(reply[:match.start()] + reply[match.end():])
            return match.group().hex()
    raise TimeoutError("Terminal did not return a cursor position")


def publish(path, value):
    pending = path.with_suffix(".partial")
    pending.write_text(json.dumps(value))
    pending.replace(path)


def output(fd, destination):
    lines = 200_000
    data = b"".join((str(i) + "\r\n").encode() for i in range(1, lines + 1))
    cursor_reply(fd)
    samples = []
    for _ in range(5):
        cols, rows = os.get_terminal_size(fd)
        start = time.perf_counter()
        write_all(fd, data)
        reply = cursor_reply(fd)
        samples.append({"seconds": time.perf_counter() - start, "reply": reply, "cols": cols, "rows": rows})
    publish(destination, {"linesPerBatch": lines, "bytesPerBatch": len(data), "batches": samples})


def paint(fd, green):
    cols, rows = os.get_terminal_size(fd)
    width = max(1, 3 * cols // 4)
    start_col = max(1, cols // 8)
    color = b"\x1b[48;2;0;255;0m" if green else b"\x1b[48;2;255;0;0m"
    patch = bytearray(color)
    for row in range(max(1, rows // 8), max(2, 7 * rows // 8)):
        patch.extend(f"\x1b[{row};{start_col}H".encode())
        patch.extend(b" " * width)
    patch.extend(b"\x1b[0m")
    write_all(fd, patch)
    return {"cols": cols, "rows": rows}


def pixels(fd, ready):
    write_all(fd, b"\x1b[?1049h\x1b[?25l")
    green = False
    input_bytes = 0
    repaints = 0
    confirmed = 0
    pending = bytearray()
    try:
        grid = paint(fd, green)
        cursor_reply(fd, pending)
        publish(ready, {"initial": "red", **grid})
        stop = Path(str(ready) + ".stop")
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and not stop.exists():
            if pending:
                key = bytes([pending.pop(0)])
            else:
                if not select.select([fd], [], [], 0.25)[0]:
                    continue
                key = os.read(fd, 1)
            input_bytes += len(key)
            if key in (b"q", b"\x03", b""):
                return
            if key == b"x":
                green = not green
                paint(fd, green)
                repaints += 1
                if cursor_reply(fd, pending, stop) is None:
                    break
                confirmed += 1
    finally:
        write_all(fd, b"\x1b[0m\x1b[?25h\x1b[?1049l")
        publish(Path(str(ready) + ".done"), {"inputBytes": input_bytes, "repaints": repaints, "parserReplies": confirmed})


if __name__ == "__main__":
    mode, target = sys.argv[1:]
    operation = {"output": output, "pixels": pixels}[mode]
    with open("/dev/tty", "r+b", buffering=0) as terminal:
        fd = terminal.fileno()
        saved = termios.tcgetattr(fd)
        try:
            tty.setraw(fd)
            operation(fd, Path(target))
        finally:
            termios.tcsetattr(fd, termios.TCSANOW, saved)
