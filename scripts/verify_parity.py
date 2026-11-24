from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "packages" / "python"))
from open_ratelimit_registry import parse_rate_limit  # noqa: E402

NOW_MS = 1795443500000


def _run_json(cmd: list[str], cwd: pathlib.Path | None = None, env: dict[str, str] | None = None) -> dict:
    proc = subprocess.run(
        cmd,
        cwd=cwd or ROOT,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"Command {' '.join(cmd)!r} failed (exit {proc.returncode}):\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    stdout = proc.stdout.strip()
    line = stdout.splitlines()[-1] if "\n" in stdout and stdout.rstrip().endswith("}") else stdout
    return json.loads(line)


def _load_language_outputs(require_all: bool, tmpdir: pathlib.Path) -> dict[str, dict]:
    outputs: dict[str, dict] = {}

    # 1. JavaScript / TypeScript (Node.js)
    if shutil.which("node"):
        js_script = f"""
import {{ parseRateLimit }} from "./packages/js/src/index.mjs";
import fs from "node:fs";
const reg = JSON.parse(fs.readFileSync("./packages/js/src/registry.json", "utf8")).providers;
const out = {{}};
for (const [pid, spec] of Object.entries(reg)) {{
  out[pid] = spec.examples.map((ex) => parseRateLimit(pid, ex.headers, ex.status, {NOW_MS}));
}}
console.log(JSON.stringify(out));
"""
        outputs["javascript"] = _run_json(["node", "--input-type=module", "-e", js_script])
    elif require_all:
        raise RuntimeError("Missing required toolchain: node")

    # 2. Go
    if shutil.which("go"):
        outputs["go"] = _run_json(["go", "run", "./cmd/parity", str(NOW_MS)], cwd=ROOT / "packages" / "go")
    elif require_all:
        raise RuntimeError("Missing required toolchain: go")

    # 3. Rust
    if shutil.which("cargo"):
        outputs["rust"] = _run_json(
            ["cargo", "run", "--quiet", "--bin", "parity", "--", str(NOW_MS)],
            cwd=ROOT / "packages" / "rust",
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: cargo")

    # 4. C# / .NET
    if shutil.which("dotnet"):
        outputs["dotnet"] = _run_json(
            [
                "dotnet",
                "run",
                "--project",
                str(ROOT / "packages" / "dotnet" / "OpenRateLimitRegistry.Cli"),
                "--",
                "--parity",
                str(NOW_MS),
            ]
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: dotnet")

    # 5. Java
    if shutil.which("javac") and shutil.which("java"):
        java_out = tmpdir / "java_classes"
        java_out.mkdir(parents=True, exist_ok=True)
        java_srcs = sorted((ROOT / "packages" / "java" / "src").rglob("*.java"))
        subprocess.run(
            ["javac", "--release", "17", "-encoding", "UTF-8", "-d", str(java_out), *[str(p) for p in java_srcs]],
            check=True,
        )
        outputs["java"] = _run_json(
            ["java", "-cp", str(java_out), "dev.ratelimit.registry.ParityAndTestRunner", "--parity", str(NOW_MS)]
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: javac/java")

    # 6. Kotlin
    if shutil.which("kotlinc") and shutil.which("java"):
        kt_jar = tmpdir / "ratelimit-kt.jar"
        kt_srcs = sorted((ROOT / "packages" / "kotlin" / "src").rglob("*.kt"))
        subprocess.run(
            ["kotlinc", *[str(p) for p in kt_srcs], "-include-runtime", "-d", str(kt_jar)],
            check=True,
        )
        outputs["kotlin"] = _run_json(["java", "-jar", str(kt_jar), "--parity", str(NOW_MS)])
    elif require_all:
        raise RuntimeError("Missing required toolchain: kotlinc")

    # 7. PHP
    if shutil.which("php"):
        outputs["php"] = _run_json(
            ["php", str(ROOT / "packages" / "php" / "tests" / "run.php"), "--parity", str(NOW_MS)]
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: php")

    # 8. Ruby
    if shutil.which("ruby"):
        outputs["ruby"] = _run_json(
            ["ruby", str(ROOT / "packages" / "ruby" / "test" / "run_tests.rb"), "--parity", str(NOW_MS)]
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: ruby")

    # 9. Dart
    if shutil.which("dart"):
        subprocess.run(["dart", "pub", "get"], cwd=ROOT / "packages" / "dart", check=True, capture_output=True)
        outputs["dart"] = _run_json(
            ["dart", "run", "bin/runner.dart", "--parity", str(NOW_MS)],
            cwd=ROOT / "packages" / "dart",
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: dart")

    # 10. C++17
    cxx = shutil.which("g++") or shutil.which("clang++")
    if cxx:
        cpp_bin = tmpdir / ("orlr_cpp_runner.exe" if os.name == "nt" else "orlr_cpp_runner")
        subprocess.run(
            [
                cxx,
                "-std=c++17",
                "-O2",
                f"-I{ROOT / 'packages' / 'cpp' / 'include'}",
                str(ROOT / "packages" / "cpp" / "tests" / "runner.cpp"),
                "-o",
                str(cpp_bin),
            ],
            check=True,
        )
        outputs["cpp"] = _run_json([str(cpp_bin), "--parity", str(NOW_MS)])
    elif require_all:
        raise RuntimeError("Missing required toolchain: g++/clang++")

    # 11. Lua
    lua_bin = shutil.which("lua5.4") or shutil.which("lua")
    if lua_bin:
        env = dict(os.environ)
        lua_dir = (ROOT / "packages" / "lua").as_posix()
        env["LUA_PATH"] = f"{lua_dir}/?.lua;{lua_dir}/?/init.lua;;"
        outputs["lua"] = _run_json(
            [lua_bin, str(ROOT / "packages" / "lua" / "spec" / "runner.lua"), "--parity", str(NOW_MS)],
            env=env,
        )
    elif require_all:
        raise RuntimeError("Missing required toolchain: lua5.4/lua")

    return outputs


def main() -> int:
    ap = argparse.ArgumentParser(description="Verify cross-language parity across all SDKs.")
    ap.add_argument("--require-all", action="store_true", help="Fail if any of the 12 language runtimes is missing.")
    args = ap.parse_args()

    reg_path = ROOT / "packages" / "python" / "open_ratelimit_registry" / "registry.json"
    reg = json.loads(reg_path.read_text(encoding="utf-8"))["providers"]

    with tempfile.TemporaryDirectory() as tmp:
        lang_outputs = _load_language_outputs(args.require_all, pathlib.Path(tmp))

    checked_per_lang = 0
    for pid, spec in reg.items():
        for idx, ex in enumerate(spec["examples"]):
            py_res = parse_rate_limit(pid, ex["headers"], status=ex["status"], now_ms=NOW_MS)
            checked_per_lang += 1
            for lang, out in lang_outputs.items():
                if pid not in out:
                    raise AssertionError(f"[{lang}] missing provider {pid!r}")
                cand = out[pid][idx]
                assert py_res.is_limited == cand["isLimited"], (
                    f"[{lang}] {pid}[{idx}] is_limited mismatch: py={py_res.is_limited} vs {cand['isLimited']}"
                )
                assert py_res.limit == cand["limit"], (
                    f"[{lang}] {pid}[{idx}] limit mismatch: py={py_res.limit} vs {cand['limit']}"
                )
                assert py_res.remaining == cand["remaining"], (
                    f"[{lang}] {pid}[{idx}] remaining mismatch: py={py_res.remaining} vs {cand['remaining']}"
                )
                assert py_res.retry_after_ms == cand["retryAfterMs"], (
                    f"[{lang}] {pid}[{idx}] retry_after_ms mismatch: py={py_res.retry_after_ms} vs {cand['retryAfterMs']}"
                )
                assert py_res.reset_after_ms == cand["resetAfterMs"], (
                    f"[{lang}] {pid}[{idx}] reset_after_ms mismatch: py={py_res.reset_after_ms} vs {cand['resetAfterMs']}"
                )

    langs_str = ", ".join(["python", *sorted(lang_outputs.keys())])
    total_langs = 1 + len(lang_outputs)
    print(
        f"Cross-language parity verified across {total_langs} languages ({langs_str}) "
        f"and {len(reg)} providers ({checked_per_lang * total_langs} total assertions)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
