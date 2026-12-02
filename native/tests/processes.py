#!/usr/bin/env python3
# Copyright 2026, GenieTerm. Apache-2.0.
"""Snapshot the macOS processes owned by a benchmark instance, including known orphans."""
import ctypes as C
import json
import os
import subprocess
import sys


class Usage(C.Structure):
    _fields_ = [("uuid", C.c_ubyte * 16)] + [(name, C.c_uint64) for name in (
        "user_time", "system_time", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start_abstime", "proc_exit_abstime")]


root = int(sys.argv[1])
known = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
lib = C.CDLL("/usr/lib/libproc.dylib")
lib.proc_pid_rusage.argtypes = [C.c_int, C.c_int, C.POINTER(Usage)]
# CPU time is recorded in Mach absolute time units (sys/resource.h).
scale = (C.c_uint32 * 2)()
C.CDLL("/usr/lib/libSystem.B.dylib").mach_timebase_info(C.byref(scale))
seconds = scale[0] / scale[1] / 1e9
rows = {}
for line in subprocess.check_output(["/bin/ps", "-axo", "pid=,ppid=,comm="], text=True).splitlines():
    fields = line.split(None, 2)
    if len(fields) == 3:
        pid, ppid = map(int, fields[:2])
        rows[pid] = (ppid, os.path.basename(fields[2]))
usage = {}


def read(pid):
    if pid not in usage:
        info = Usage()
        usage[pid] = info if lib.proc_pid_rusage(pid, 0, C.byref(info)) == 0 else None
    return usage[pid]


# A remembered process can be reparented after its application quits.
owned = {int(pid) for pid, start in known.items() if int(pid) in rows and read(int(pid))
         and str(read(int(pid)).proc_start_abstime) == start}
if root in rows and (str(root) not in known or root in owned):
    owned.add(root)
while True:
    new = {pid for pid, (ppid, _) in rows.items() if ppid in owned} - owned
    if not new:
        break
    owned.update(new)
result = []
for pid in sorted(owned):
    info = read(pid)
    if info is None or not info.proc_start_abstime:
        continue
    ppid, name = rows[pid]
    result.append(dict(pid=pid, ppid=ppid, name=name, birth=str(info.proc_start_abstime),
                       footprintBytes=info.phys_footprint, userSeconds=info.user_time * seconds,
                       systemSeconds=info.system_time * seconds))
print(json.dumps(result))
