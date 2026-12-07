#!/usr/bin/env python3
"""Fails if a tracked .swift file has a line over 100 characters.

Counts characters, not bytes: “, ” and … are one each. Lines that are left long on purpose (a
string literal shown to people, which can't be split cleanly) are listed in
tools/long-lines-allowed.txt as path:line, the line without its indentation.
"""
import subprocess
import sys
from pathlib import Path

LIMIT = 100

root = Path(subprocess.run(['git', 'rev-parse', '--show-toplevel'], capture_output=True,
                           text=True, check=True).stdout.strip())
allowed = set()
for entry in (root / 'tools' / 'long-lines-allowed.txt').read_text(encoding='utf-8').split('\n'):
    if entry.strip() and not entry.startswith('#'):
        path, _, line = entry.partition(':')
        allowed.add((path, line.strip()))

files = subprocess.run(['git', 'ls-files', '-z', '*.swift'], cwd=root, capture_output=True,
                       text=True, check=True).stdout.split('\0')
found = 0
used = set()
for path in filter(None, files):
    text = (root / path).read_text(encoding='utf-8')
    for number, line in enumerate(text.split('\n'), 1):
        line = line.rstrip('\r')
        if len(line) <= LIMIT:
            continue
        if (path, line.strip()) in allowed:
            used.add((path, line.strip()))
            continue
        print(f'{path}:{number}: {len(line)} characters')
        found += 1

for path, line in sorted(allowed - used):
    print(f'Note: no longer needed in tools/long-lines-allowed.txt: {path}:{line[:60]}…')
if found:
    print(f'{found} line(s) over {LIMIT} characters. Wrap them, or, for a string literal that '
          f"can't be split cleanly, add it to tools/long-lines-allowed.txt.")
    sys.exit(1)
print(f'No line over {LIMIT} characters (other than the {len(used)} allowed).')
