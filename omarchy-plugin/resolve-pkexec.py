#!/usr/bin/env python3
"""Resolve the full untruncated command line of a live pkexec process.

pkexec truncates command lines longer than 80 UTF-8 bytes in its polkit
message (`first 38 bytes + " ... " + last 37 bytes`), while keeping the full
argv in /proc/<pid>/cmdline. This helper matches the running pkexec owned by
the current real UID against the truncated string from polkit and prints the
full command line to stdout.
"""

import os
import shutil
import sys


def pkexec_short(line: str) -> str:
    raw = line.encode("utf-8", "surrogateescape")
    if len(raw) > 80:
        return (raw[:38] + b" ... " + raw[-37:]).decode("utf-8", "replace")
    return line


def strip_pkexec_flags(argv: list[str]) -> list[str]:
    if not argv:
        return []
    i = 1
    n = len(argv)
    while i < n:
        arg = argv[i]
        if arg == "--":
            i += 1
            break
        if arg in ("--user", "-u"):
            i += 2
            continue
        if arg.startswith("--user=") or arg in (
            "--disable-internal-agent",
            "--keep-cwd",
        ):
            i += 1
            continue
        if arg.startswith("-"):
            i += 1
            continue
        break
    return argv[i:]


def real_uid(pid: str) -> int | None:
    try:
        with open(f"/proc/{pid}/status", "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                if line.startswith("Uid:"):
                    parts = line.split()
                    if len(parts) >= 2:
                        return int(parts[1])
                    return None
    except OSError:
        return None
    return None


def resolve(short_cmd: str) -> str | None:
    my_uid = os.getuid()
    try:
        entries = os.listdir("/proc")
    except OSError:
        return None

    for pid in entries:
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/comm", "r", encoding="utf-8", errors="ignore") as f:
                if f.read().strip() != "pkexec":
                    continue
        except OSError:
            continue

        if real_uid(pid) != my_uid:
            continue

        try:
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                raw = f.read()
        except OSError:
            continue

        parts = [p.decode("utf-8", "surrogateescape") for p in raw.split(b"\x00")]
        if parts and parts[-1] == "":
            parts.pop()

        cmd_argv = strip_pkexec_flags(parts)
        if not cmd_argv:
            continue

        candidates = [cmd_argv]
        if "/" not in cmd_argv[0]:
            resolved = shutil.which(cmd_argv[0])
            if resolved:
                candidates.insert(0, [resolved, *cmd_argv[1:]])

        for cand in candidates:
            full_line = " ".join(cand)
            if pkexec_short(full_line) == short_cmd:
                return full_line

    return None


def main() -> int:
    if len(sys.argv) < 2 or not sys.argv[1]:
        return 0
    full = resolve(sys.argv[1])
    if full:
        sys.stdout.write(full)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
