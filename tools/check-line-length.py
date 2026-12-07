#!/usr/bin/env python3
"""Fails if a tracked .swift file has a line over 100 characters.

Counts characters, not bytes: “, ” and … are one each. Lines left long on purpose (mostly a string
shown to people that can't be split cleanly) are listed in tools/long-lines-allowed.txt as
path:line, the line without its indentation, once for each such line in the file. An entry that no
longer matches a line fails too, so the list can't hide a new copy or go stale.
"""
import subprocess
import sys
from collections import Counter
from pathlib import Path

LIMIT = 100

root = Path(subprocess.run(['git', 'rev-parse', '--show-toplevel'], capture_output=True,
                           text=True, check=True).stdout.strip())
allowed = Counter()
for entry in (root / 'tools' / 'long-lines-allowed.txt').read_text(encoding='utf-8').split('\n'):
    if entry.strip() and not entry.startswith('#'):
        path, _, line = entry.partition(':')
        allowed[(path, line.strip())] += 1

files = subprocess.run(['git', 'ls-files', '-z', '*.swift'], cwd=root, capture_output=True,
                       text=True, check=True).stdout.split('\0')
found = 0
used = Counter()
for path in filter(None, files):
    text = (root / path).read_text(encoding='utf-8')
    for number, line in enumerate(text.split('\n'), 1):
        line = line.rstrip('\r')
        if len(line) <= LIMIT:
            continue
        key = (path, line.strip())
        if used[key] < allowed[key]:
            used[key] += 1
            continue
        print(f'{path}:{number}: {len(line)} characters')
        found += 1

stale = allowed - used
for (path, line), count in sorted(stale.items()):
    print(f'No longer matches a line (listed {count} more time(s) than found): {path}:{line[:60]}…')
if found or stale:
    if found:
        print(f"{found} line(s) over {LIMIT} characters. Wrap them, or, for a line that can't be "
              f'split cleanly (usually a string shown to people), add it to '
              f'tools/long-lines-allowed.txt, once for each time it appears.')
    if stale:
        print('Remove the entries above from tools/long-lines-allowed.txt.')
    sys.exit(1)
print(f'No line over {LIMIT} characters (other than the {sum(used.values())} allowed).')
