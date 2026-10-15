#!/usr/bin/env python3
"""Fails on style drift: tracked JS indented with spaces instead of tabs (spaces are allowed only for alignment
after a tab-indented prefix), and tracked Zig files that are not `zig fmt` clean. Zig comes from $ZIG, else PATH.
Run from anywhere: python3 tools/check-style.py
"""
import os
import shutil
import subprocess
import sys

PATTERNS = ["*.js", "*.mjs"]
SKIP = {"web/wgz_enums.js"}  # generated

def main():
	root = subprocess.check_output(["git", "rev-parse", "--show-toplevel"], text=True, cwd=os.path.dirname(os.path.abspath(__file__))).strip()
	files = subprocess.check_output(["git", "-C", root, "ls-files", *PATTERNS], text=True).split("\n")
	bad = 0
	for f in files:
		if not f or f in SKIP: continue
		for no, ln in enumerate(open(f"{root}/{f}", encoding="utf-8", newline="").read().split("\n"), 1):
			if ln.startswith("  "):
				print(f"{f}:{no}: indent with tabs, not spaces"); bad += 1
	bad += zig_fmt(root)
	if bad:
		print(f"{bad} style violation(s)")
		sys.exit(1)

def zig_fmt(root):
	zigs = [f for f in subprocess.check_output(["git", "-C", root, "ls-files", "*.zig"], text=True).split("\n") if f]
	if not zigs: return 0
	zig = os.environ.get("ZIG") or shutil.which("zig")
	if not zig:
		print("zig not found ($ZIG or PATH): cannot check Zig formatting"); return 1
	r = subprocess.run([zig, "fmt", "--check", *zigs], cwd=root, capture_output=True, text=True)
	unformatted = [ln for ln in r.stdout.split("\n") if ln]
	for f in unformatted: print(f"{f}: not zig fmt clean (run zig fmt {f})")
	if r.returncode and not unformatted: print(r.stderr.strip()); return 1
	return len(unformatted)

main()
