#!/usr/bin/env bash
# Line coverage (kcov over the Debug LLVM-backend test exe) for src/.
#   tools/coverage.sh [--check|--update [--force]]
# Output lives under $HOME/.cache/wgz-coverage (not the repo). Baseline: coverage-baseline.json. Zig comes from $ZIG, else PATH.
set -u
export COV_ROOT="$(cd "$(dirname "$0")/.." && pwd)" COV_OUT="${COV_OUT:-$HOME/.cache/wgz-coverage}"
exec python3 - "$@" <<'PY'
import json, os, re, subprocess, sys

root, out = os.environ["COV_ROOT"], os.environ["COV_OUT"]
base_path = os.path.join(root, "coverage-baseline.json")
zig = os.environ.get("ZIG", "zig")
TOL = 0.1
NOTES = [
	"Unmeasured by construction: Windows-only code (test-windows, D3D12/win32 surfaces), Android-only and web/wasm-only code.",
	"kcov sees only code compiled into the Linux Debug test exe, so files absent from the per-file list are not measured at all.",
	"*_tests.zig files are excluded, inline `test` blocks still count; line coverage only (Zig 0.17 has no branch instrumentation).",
]

args = sys.argv[1:]
mode = "check" if "--check" in args else "update" if "--update" in args else "report"
force = "--force" in args

def measure():
	subprocess.run(["rm", "-rf", out])
	os.makedirs(out)
	p = subprocess.run([zig, "build", "coverage", "-Dcoverage-out=" + out], cwd=root, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
	text = p.stdout
	m = re.findall(r"(\d+) passed; (\d+) skipped; (\d+) failed", text)
	if m: passed, skipped, failed = map(int, m[-1])
	else:
		a = re.findall(r"All (\d+) tests passed", text)
		if not a:
			sys.stderr.write(text[-3000:])
			return None, "no test summary line (tests did not run under kcov)"
		passed, skipped, failed = int(a[-1]), 0, 0
	best = None
	for name in os.listdir(out):
		f = os.path.join(out, name, "coverage.json")
		if name.startswith("test") and os.path.exists(f):
			j = json.load(open(f))
			if best is None or j["total_lines"] > best["total_lines"]: best = j
	if best is None or best["total_lines"] == 0: return None, "kcov recorded no lines"
	src = os.path.join(root, "src") + "/"
	files = {}
	for f in best["files"]:
		if f["file"].startswith(src):
			files[f["file"][len(src):]] = {"covered": int(f["covered_lines"]), "total": int(f["total_lines"])}
	cov = sum(v["covered"] for v in files.values())
	tot = sum(v["total"] for v in files.values())
	absent = []
	for dp, _, fn in os.walk(src):
		for n in fn:
			rel = os.path.relpath(os.path.join(dp, n), src)
			if n.endswith(".zig") and not n.endswith("_tests.zig") and rel not in files: absent.append(rel)
	r = {"percent": round(100.0 * cov / tot, 2) if tot else 0.0, "covered": cov, "total": tot,
		"tests": {"passed": passed, "skipped": skipped, "failed": failed},
		"files": {k: round(100.0 * v["covered"] / v["total"], 2) if v["total"] else 100.0 for k, v in sorted(files.items())},
		"_raw": files, "not_measured_files": sorted(absent)}
	if p.returncode != 0 or failed: return r, "tests failed under kcov (exit %d)" % p.returncode
	return r, None

print("== building and running under kcov ...", flush=True)
r, err = measure()
if r:
	t = r["tests"]
	print("\n== %.2f%% lines (%d/%d)  tests: %d passed, %d skipped, %d failed" % (r["percent"], r["covered"], r["total"], t["passed"], t["skipped"], t["failed"]))
	for k, v in sorted(r["_raw"].items(), key=lambda kv: kv[1]["covered"] - kv[1]["total"]):
		print("  %6.2f%%  %4d uncovered  %s" % (100.0 * v["covered"] / v["total"] if v["total"] else 100, v["total"] - v["covered"], k))
	if r["not_measured_files"]: print("  not compiled on Linux (unmeasured): " + ", ".join(r["not_measured_files"]))
print()
for n in NOTES: print("note: " + n)
if err:
	print("ERROR " + err)
	sys.exit(1)

baseline = json.load(open(base_path)) if os.path.exists(base_path) else {}
b = baseline.get("coverage")
if mode == "check":
	bad = []
	if not b: bad.append("no baseline")
	else:
		if r["percent"] < b["percent"] - TOL: bad.append("line coverage %.2f%% is below baseline %.2f%% (tolerance %.1f)" % (r["percent"], b["percent"], TOL))
		if r["tests"]["passed"] < b["tests"]["passed"]: bad.append("%d tests passed, baseline ran %d" % (r["tests"]["passed"], b["tests"]["passed"]))
	for m in bad: print("FAIL " + m)
	if bad: sys.exit(1)
	print("check ok: %.2f%%" % r["percent"])
elif mode == "update":
	if b and r["percent"] < b["percent"] and not force:
		print("skip: %.2f%% is below baseline %.2f%% (use --force to lower it)" % (r["percent"], b["percent"]))
		sys.exit(0)
	baseline = {"coverage": {k: r[k] for k in ("percent", "covered", "total", "tests", "files", "not_measured_files")}, "notes": NOTES, "tolerance": TOL}
	json.dump(baseline, open(base_path, "w"), indent="\t", sort_keys=False)
	open(base_path, "a").write("\n")
	print("wrote " + base_path)
PY
