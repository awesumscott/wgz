#!/usr/bin/env python3
"""Static completeness check for the JS shim.

Parses a wasm binary's import section and verifies that every imported function is defined by
web/wgz.js (a method-style entry `name(args) {` inside the `wgpu`/`env` import tables) and that
the declared parameter count matches the function's arity in the wasm signature, where known.

usage: check_imports.py <file.wasm> <wgz.js> [app_import ...]    (exit 1 on any missing import)
       Names after wgz.js are imports the app supplies itself (start's `imports` option); they are accepted without a shim definition.
       check_imports.py <file.wasm> --list      (print imports with signatures)
"""
import re
import sys

VT = {0x7F: "i32", 0x7E: "i64", 0x7D: "f32", 0x7C: "f64"}


def parse_imports(path):
    d = open(path, "rb").read()
    if d[:4] != b"\0asm":
        sys.exit("not a wasm file")

    def leb(i):
        r = s = 0
        while True:
            b = d[i]
            i += 1
            r |= (b & 0x7F) << s
            s += 7
            if not b & 0x80:
                return r, i

    i = 8
    types, out = [], []
    while i < len(d):
        sid = d[i]
        i += 1
        sz, i = leb(i)
        end = i + sz
        if sid == 1:
            n, i = leb(i)
            for _ in range(n):
                i += 1  # 0x60
                p, i = leb(i)
                ps = [VT[d[i + k]] for k in range(p)]
                i += p
                r, i = leb(i)
                rs = [VT[d[i + k]] for k in range(r)]
                i += r
                types.append((ps, rs))
        elif sid == 2:
            n, i = leb(i)
            for _ in range(n):
                l, i = leb(i)
                mod = d[i : i + l].decode()
                i += l
                l, i = leb(i)
                name = d[i : i + l].decode()
                i += l
                kind = d[i]
                i += 1
                if kind == 0:
                    t, i = leb(i)
                    out.append((mod, name, types[t][0], types[t][1]))
                else:
                    sys.exit(f"unsupported non-function import {mod}.{name} (kind {kind})")
        i = end
    return out


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    imports = parse_imports(sys.argv[1])
    if sys.argv[2] == "--list":
        for m, n, ps, rs in imports:
            print(f"{m}.{n}({', '.join(ps)}) -> {', '.join(rs) or 'void'}")
        return
    src = open(sys.argv[2], encoding="utf-8").read()
    # `name(a, b) {` method entries at 2+ levels of indentation (tabs; 4+ spaces for legacy); arity = top-level comma count.
    defs = {}
    for m in re.finditer(r"^(?:[ ]{4,}|\t{2,})(?:async )?(\w+)\(([^)]*)\)\s*\{", src, re.M):
        params = [p for p in m.group(2).split(",") if p.strip()]
        defs[m.group(1)] = len(params)
    missing, bad = [], []
    app = set(sys.argv[3:])
    for mod, name, ps, rs in imports:
        if name in app:
            continue
        if name not in defs:
            missing.append(f"{mod}.{name}")
        elif defs[name] != len(ps):
            bad.append(f"{mod}.{name}: wasm has {len(ps)} params, shim declares {defs[name]}")
    for x in missing:
        print("MISSING", x)
    for x in bad:
        print("ARITY", x)
    print(f"{len(imports)} imports, {len(missing)} missing, {len(bad)} arity mismatches")
    sys.exit(1 if missing or bad else 0)


main()
