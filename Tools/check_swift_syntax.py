#!/usr/bin/env python3
"""Parses every .swift file and reports syntax errors (unbalanced braces,
stray tokens). It is NOT a compiler: it cannot catch type errors or wrong
API names. Those are only found by building on a Mac (see CI).

Run:  pip install tree-sitter tree-sitter-swift && python3 Tools/check_swift_syntax.py
"""
import pathlib
import sys

import tree_sitter_swift
from tree_sitter import Language, Parser

root = pathlib.Path(__file__).resolve().parent.parent
parser = Parser(Language(tree_sitter_swift.language()))
bad = 0
files = sorted(p for p in root.rglob("*.swift") if ".build" not in p.parts)
for path in files:
    src = path.read_bytes()
    tree = parser.parse(src)
    problems = []

    def walk(node):
        if node.type == "ERROR" or node.is_missing:
            problems.append(node)
            return
        for child in node.children:
            walk(child)

    walk(tree.root_node)
    for n in problems[:5]:
        line = n.start_point[0] + 1
        text = src.splitlines()[n.start_point[0]].decode("utf-8", "replace").strip()
        print(f"{path.relative_to(root)}:{line}: {'missing ' + n.type if n.is_missing else 'syntax error'}: {text[:110]}")
    bad += len(problems)
print(f"{len(files)} files, {bad} syntax problems")
sys.exit(1 if bad else 0)
