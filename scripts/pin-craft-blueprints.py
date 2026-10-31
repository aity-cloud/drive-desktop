#!/usr/bin/env python3
"""Check Craft's blueprint repositories out at the revisions the shelf records.

    scripts/pin-craft-blueprints.py <materialised-tree>/.craft.shelf

The shelf lists both repositories at |master|, and --unshelve parses that tree
before it moves to the revisions further down the same file, so a commit on
master can fail a rebuild of an unchanged Pin (MAINTAINING.md "Traps").
"""
import configparser
import re
import sys

path = sys.argv[1]
shelf = configparser.ConfigParser(allow_no_value=True, interpolation=None)
shelf.read(path, encoding="utf-8")

with open(path, encoding="utf-8", newline="") as f:
    text = f.read()


def pinned(repo: "re.Match[str]") -> str:
    return f"{repo[1]}||{shelf['craft/' + repo[2]]['revision']}"


text, n = re.subn(r"([^;\s]+/(craft-blueprints-\w+)\.git)\|master\|", pinned, text)
if n != 2:
    sys.exit(f"pin-craft-blueprints: expected 2 blueprint repositories at |master| in {path}, found {n}")

with open(path, "w", encoding="utf-8", newline="") as f:
    f.write(text)
print(f"pin-craft-blueprints: {n} repositories pinned")
