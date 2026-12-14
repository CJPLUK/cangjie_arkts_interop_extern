#!/usr/bin/env python3
"""Build, install, and run the arkts_runtime benchmarks on connected HarmonyOS devices."""

from __future__ import annotations

import argparse
import csv
import datetime
import html
import json
import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
BUNDLE = "com.example.arkts.benchmarks"
LOG_TAG = "ArkTSBench"
WORK = HERE / ".devicetest"
RESULTS = HERE / "results"


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def strip_json5(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    in_string = False
    quote = ""
    while i < n:
        ch = text[i]
        if in_string:
            out.append(ch)
            if ch == "\\" and i + 1 < n:
                i += 1
                out.append(text[i])
            elif ch == quote:
                in_string = False
            i += 1
            continue
        if ch in ('"', "'"):
            in_string = True
            quote = ch
            out.append('"')
            i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        out.append(ch)
        i += 1
    cleaned = "".join(out)
    return re.sub(r",(\s*[}\]])", r"\1", cleaned)


def require_signing_credentials(profile_path: Path) -> None:
    if not profile_path.is_file():
        fail(f"missing {profile_path}")
    try:
        profile = json.loads(strip_json5(profile_path.read_text(encoding="utf-8")))
    except json.JSONDecodeError as exc:
        fail(f"could not parse {profile_path}: {exc}")

    app = profile.get("app", {})
    signing_configs = app.get("signingConfigs") or []
    products = app.get("products") or []
    default_product = next((p for p in products if p.get("name") == "default"), None)
    active_name = default_product.get("signingConfig") if default_product else None

    if not signing_configs or not active_name:
        fail(
            f"no signing credentials configured in {profile_path}.\n"
            "Open demos/benchmarks in DevEco Studio and configure signing\n"
            '(File -> Project Structure -> Project -> Signing Configs -> "Automatically generate signature"),\n'
            "then re-run."
        )

    config = next((c for c in signing_configs if c.get("name") == active_name), None)
    if not config:
        fail(
            f'product "default" references signingConfig "{active_name}", '
            f"which is not defined in {profile_path}."
        )

    material = config.get("material") or {}
    required_fields = ("certpath", "profile", "storeFile", "keyAlias", "keyPassword", "storePassword")
    missing_fields = [k for k in required_fields if not material.get(k)]
    if missing_fields:
        fail(
            f"signing config '{active_name}' in {profile_path} is incomplete "
            f"(missing: {', '.join(missing_fields)})."
        )

    missing_files = [
        f"{k}={material[k]}"
        for k in ("certpath", "profile", "storeFile")
        if not Path(material[k]).is_file()
    ]
    if missing_files:
        fail(
            f"signing credential files not found on disk ({', '.join(missing_files)}).\n"
            "Re-generate or update signing credentials in DevEco Studio before running."
        )


def resolve_toolchains() -> tuple[Path, Path, Path, Path]:
    deveco = Path(os.environ.get("DEVECO_HOME", "/Applications/DevEco-Studio.app/Contents"))
    cangjie_sdk = Path(os.environ.get("CANGJIE_SDK", str(Path.home() / ".cangjie-sdk/6.1/cangjie")))
    hdc = deveco / "sdk/default/openharmony/toolchains/hdc"
    hvigorw = deveco / "tools/hvigor/bin/hvigorw"

    if not deveco.is_dir():
        fail(f"DevEco Studio not found at {deveco} (set DEVECO_HOME to override).")
    if not cangjie_sdk.is_dir():
        fail(f"Cangjie SDK not found at {cangjie_sdk} (set CANGJIE_SDK to override).")
    if not hdc.is_file():
        fail(f"hdc not found at {hdc}.")
    if not hvigorw.is_file():
        fail(f"hvigorw not found at {hvigorw}.")
    return deveco, cangjie_sdk, hdc, hvigorw


def prepare_build_env(deveco: Path, cangjie_sdk: Path) -> dict[str, str]:
    ohos_dir = WORK / "node_modules/@ohos"
    ohos_dir.mkdir(parents=True, exist_ok=True)
    RESULTS.mkdir(parents=True, exist_ok=True)

    links = {
        "cangjie-build-support": cangjie_sdk / "build-tools/tools/hvigor/cangjie-build-support",
        "hvigor": deveco / "tools/hvigor/hvigor",
        "hvigor-ohos-plugin": deveco / "tools/hvigor/hvigor-ohos-plugin",
    }
    for name, target in links.items():
        link_path = ohos_dir / name
        if link_path.is_symlink() or link_path.exists():
            link_path.unlink()
        link_path.symlink_to(target)

    java_home = deveco / "jbr/Contents/Home"
    if not java_home.is_dir():
        java_home = deveco / "jbr"

    env = os.environ.copy()
    env["NODE_PATH"] = str(WORK / "node_modules")
    env["DEVECO_SDK_HOME"] = str(deveco / "sdk")
    env["DEVECO_CANGJIE_PLUGIN_ENABLED"] = "true"
    env["DEVECO_CANGJIE_PATH"] = str(cangjie_sdk)
    env["JAVA_HOME"] = str(java_home)
    env["PATH"] = f"{java_home / 'bin'}:{deveco / 'tools/node/bin'}:{env.get('PATH', '')}"
    return env


def list_devices(hdc: Path, run_all: bool, explicit_device: str | None) -> list[str]:
    result = subprocess.run([str(hdc), "list", "targets"], capture_output=True, text=True)
    connected = [
        line.strip()
        for line in result.stdout.splitlines()
        if line.strip() and line.strip() != "[Empty]"
    ]
    if run_all:
        devices = connected
    elif explicit_device:
        devices = [explicit_device]
    elif os.environ.get("DEVICE"):
        devices = [os.environ["DEVICE"]]
    else:
        devices = connected[:1]

    if not devices:
        fail("no HarmonyOS device connected (hdc list targets returned nothing).")
    return devices


def build_hap(hvigorw: Path, build_mode: str, env: dict[str, str]) -> Path:
    print(f"== build ({build_mode})")
    build_log = WORK / "build.log"
    with build_log.open("w", encoding="utf-8") as log_file:
        proc = subprocess.run(
            [
                str(hvigorw),
                "--mode", "module",
                "-p", "module=entry@default",
                "-p", "product=default",
                "-p", f"buildMode={build_mode}",
                "-p", "requiredDeviceType=phone",
                "assembleHap",
                "--no-daemon",
            ],
            cwd=HERE,
            env=env,
            stdout=log_file,
            stderr=subprocess.STDOUT,
        )
    if proc.returncode != 0:
        lines = build_log.read_text(encoding="utf-8", errors="replace").splitlines()
        print("\n".join(lines[-40:]), file=sys.stderr)
        fail(f"hvigorw build failed (see {build_log}).")

    hap = HERE / "entry/build/default/outputs/default/entry-default-signed.hap"
    if not hap.is_file():
        fail(
            f"expected signed HAP at {hap}, but it was not produced.\n"
            "Check signing configuration in demos/benchmarks/build-profile.json5."
        )
    return hap


def _inline_code_ticks(text: str) -> str:
    escaped = html.escape(text)
    parts = escaped.split("`")
    if len(parts) < 3:
        return escaped
    rebuilt: list[str] = []
    for idx, part in enumerate(parts):
        if idx % 2 == 1 and idx < len(parts) - 1:
            rebuilt.append(f"<code>{part}</code>")
        else:
            rebuilt.append(part)
    return "".join(rebuilt)


def extract_code_snippets() -> tuple[dict[str, str], str]:
    snippets: dict[str, str] = {}
    group_setups: list[str] = []
    cj_dir = HERE / "entry/src/main/cangjie"

    for path in sorted(cj_dir.glob("b*.cj")):
        lines = path.read_text(encoding="utf-8").splitlines()
        doc_lines: list[str] = []
        in_group = False
        in_setup = False
        setup_lines: list[str] = []
        bench_name = ""
        blocks: list[str] = []
        capturing = False
        buf: list[str] = []
        indent = 0
        depth = 0
        in_str = False

        def finish_block(line: str, start_idx: int | None, end_idx: int) -> None:
            nonlocal capturing, buf, bench_name
            if start_idx is not None:
                buf.append(line[start_idx : end_idx + 1])
            else:
                piece = line[: end_idx + 1]
                strip = min(indent, len(piece) - len(piece.lstrip(" ")))
                buf.append(piece[strip:])
            blocks.append("\n".join(buf))
            capturing = False
            buf = []
            if len(blocks) >= 2:
                parts: list[str] = []
                if doc_lines:
                    parts.append(f"<p>{_inline_code_ticks(' '.join(doc_lines))}</p>")
                parts.append(
                    '<div class="variants">'
                    f"<div><h3>ark_interop</h3><pre>{html.escape(blocks[0])}</pre></div>"
                    f"<div><h3>arkts_runtime</h3><pre>{html.escape(blocks[1])}</pre></div>"
                    "</div>"
                )
                snippets[bench_name] = "\n".join(parts)
                bench_name = ""

        def scan_line(line: str, pos: int) -> None:
            nonlocal capturing, indent, depth, in_str, buf
            start_idx: int | None = None
            for i in range(pos, len(line)):
                c = line[i]
                if in_str:
                    if c == '"':
                        in_str = False
                    continue
                if c == '"':
                    in_str = True
                    continue
                if c == "{":
                    if not capturing:
                        capturing = True
                        indent = i
                        start_idx = i
                        depth = 0
                    depth += 1
                elif c == "}" and capturing:
                    depth -= 1
                    if depth == 0:
                        finish_block(line, start_idx, i)
                        if not bench_name:
                            return
                        start_idx = None
            if capturing:
                if start_idx is not None:
                    buf.append(line[start_idx:])
                else:
                    strip = min(indent, len(line) - len(line.lstrip(" ")))
                    buf.append(line[strip:])

        for line in lines:
            if not in_group and line.startswith("// @report"):
                doc_lines.append(re.sub(r"^// @report ?", "", line))
                continue
            if re.match(r"^func [A-Za-z]+Benchmarks\(\)", line):
                in_group = True
                in_setup = True
                setup_lines = []
                continue
            if in_setup:
                if line.startswith("    ["):
                    in_setup = False
                    if setup_lines:
                        group_setups.append(
                            f"<h3>{html.escape(path.name)}: values shared by its benchmarks</h3>"
                            f"<pre>{html.escape(chr(10).join(setup_lines))}</pre>"
                        )
                    continue
                setup_lines.append(line[4:] if line.startswith("    ") else line)
                continue
            if bench_name:
                scan_line(line, 0)
                continue
            match = re.search(r'Benchmark\("([^"]+)"', line)
            if match:
                bench_name = match.group(1)
                blocks = []
                scan_line(line, match.end())

    bench_ets = (HERE / "entry/src/main/ets/Bench.ets").read_text(encoding="utf-8")
    bench_ets = re.sub(r"^// @report ", "// ", bench_ets, flags=re.MULTILINE)

    harness_lines = (cj_dir / "harness.cj").read_text(encoding="utf-8").splitlines()
    harness_out: list[str] = []
    pending: list[str] = []
    in_func = False
    for line in harness_lines:
        if line.startswith("// @report"):
            pending.append(re.sub(r"^// @report ?", "// ", line))
            continue
        if line.startswith("var sink"):
            harness_out.extend(pending)
            harness_out.append(line)
            harness_out.append("")
            pending = []
            continue
        if re.match(r"^func (onJSThread|interopBench|interopTarget|runtimeBench|runtimeTarget)[<(]", line):
            in_func = True
            harness_out.extend(pending)
            pending = []
        if in_func:
            harness_out.append(line)
            if line.startswith("}"):
                in_func = False
                harness_out.append("")
        else:
            pending = []

    shared_html = "\n".join(
        [
            f"<h3>Bench.ets: the ArkTS fixtures</h3><pre>{html.escape(bench_ets)}</pre>",
            *group_setups,
            f"<h3>harness.cj: helpers used by the benchmarks</h3><pre>{html.escape(chr(10).join(harness_out))}</pre>",
        ]
    )
    return snippets, shared_html


def parse_results(log_text: str) -> tuple[list[dict[str, str]], list[tuple[str, str, int, str, str]], list[str]]:
    seen_results: set[str] = set()
    rows: list[dict[str, str]] = []
    seen_samples: set[str] = set()
    samples: list[tuple[str, str, int, str, str]] = []
    errors: list[str] = []

    for raw_line in log_text.splitlines():
        line = raw_line.replace("\r", "")
        if "ERROR|" in line:
            errors.append(line.split("ERROR|", 1)[1])
        if "RESULT|" in line:
            payload = line.split("RESULT|", 1)[1]
            if payload in seen_results:
                continue
            seen_results.add(payload)
            parts = payload.split("|")
            if len(parts) < 5:
                continue
            while len(parts) < 7:
                parts.append("")
            interop_ns = float(parts[2])
            runtime_ns = float(parts[3])
            speedup = interop_ns / runtime_ns if runtime_ns > 0 else 0.0
            rows.append(
                {
                    "benchmark": parts[0],
                    "iterations": parts[1],
                    "ark_interop_ns_per_op": f"{interop_ns:.1f}",
                    "arkts_runtime_ns_per_op": f"{runtime_ns:.1f}",
                    "speedup": f"{speedup:.2f}",
                    "ark_interop_heap_kb": parts[5],
                    "arkts_runtime_heap_kb": parts[6],
                }
            )
        if "SAMPLE|" in line:
            payload = line.split("SAMPLE|", 1)[1]
            if payload not in seen_samples:
                seen_samples.add(payload)
                parts = payload.split("|")
                if len(parts) >= 5:
                    samples.append((parts[0], parts[1], int(parts[2]), parts[3], parts[4]))
        elif "SAMPLES|" in line:
            payload = line.split("SAMPLES|", 1)[1]
            if payload not in seen_samples:
                seen_samples.add(payload)
                parts = payload.split("|")
                if len(parts) >= 4:
                    for idx, val in enumerate(parts[3].split(",")):
                        samples.append((parts[0], parts[1], idx, parts[2], val))

    return rows, samples, errors


def write_outputs(
    rows: list[dict[str, str]],
    samples: list[tuple[str, str, int, str, str]],
    device_model: str,
    stamp: str,
    build_mode: str,
    snippets: dict[str, str],
    shared_html: str,
) -> tuple[Path, Path, Path]:
    base = RESULTS / f"{device_model}-{stamp}"
    csv_path = base.with_suffix(".csv")
    html_path = base.with_suffix(".html")
    tsv_path = Path(f"{base}.samples.tsv")

    fieldnames = [
        "date",
        "device",
        "build",
        "benchmark",
        "iterations",
        "ark_interop_ns_per_op",
        "arkts_runtime_ns_per_op",
        "speedup",
        "ark_interop_heap_kb",
        "arkts_runtime_heap_kb",
    ]
    with csv_path.open("w", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        for row in rows:
            writer.writerow({"date": stamp, "device": device_model, "build": build_mode, **row})

    with tsv_path.open("w", encoding="utf-8", newline="") as f:
        f.write("benchmark\tvariant\tsample\titerations\ttotal_ns\n")
        for b, v, s, n, t in samples:
            f.write(f"{b}\t{v}\t{s}\t{n}\t{t}\n")

    speedups = [float(r["speedup"]) for r in rows if float(r["speedup"]) > 0]
    median_sp = statistics.median(speedups) if speedups else 0.0
    geomean_sp = math.exp(sum(math.log(s) for s in speedups) / len(speedups)) if speedups else 0.0

    table_rows: list[str] = []
    for row in rows:
        name = row["benchmark"]
        code_html = snippets.get(name, "<p>Code not found in the sources.</p>")
        table_rows.append(
            f'<tr><td class="name">{html.escape(name)}</td>'
            f'<td class="num">{html.escape(row["iterations"])}</td>'
            f'<td class="num">{html.escape(row["ark_interop_ns_per_op"])}</td>'
            f'<td class="num">{html.escape(row["arkts_runtime_ns_per_op"])}</td>'
            f'<td class="num">{html.escape(row["speedup"])}x</td>'
            f'<td class="num">{html.escape(row["ark_interop_heap_kb"])}</td>'
            f'<td class="num">{html.escape(row["arkts_runtime_heap_kb"])}</td></tr>'
            f'<tr class="code" hidden><td colspan="7">{code_html}</td></tr>'
        )

    html_doc = f"""<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>arkts_runtime benchmarks: {html.escape(device_model)} {html.escape(stamp)}</title>
<style>
body {{ font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; margin: 2em; color: #1f2328; }}
table {{ border-collapse: collapse; }}
th, td {{ border: 1px solid #d0d7de; padding: 5px 10px; }}
td.num, th.num {{ text-align: right; font-variant-numeric: tabular-nums; }}
th {{ background: #f6f8fa; }}
tfoot tr {{ background: #f0f4f8; font-weight: 600; }}
td.name {{ cursor: pointer; color: #0969da; font-family: ui-monospace, Menlo, monospace; }}
td.name:hover {{ text-decoration: underline; }}
tr.code > td {{ background: #fafafa; }}
.variants {{ display: grid; grid-template-columns: 1fr 1fr; gap: 1em; }}
h3 {{ margin: 0.8em 0 0.3em; font-size: 1em; }}
pre {{ margin: 0; padding: 8px; background: #fff; border: 1px solid #d0d7de; overflow-x: auto; font-size: 12px; }}
</style></head><body>
<h1>arkts_runtime vs ark_interop</h1>
<p>Date: {html.escape(stamp)}<br>Device: {html.escape(device_model)}<br>Build: {html.escape(build_mode)}<br>
Median of 5 runs, nanoseconds per operation. <strong>Speedup</strong> = <code>ark_interop / arkts_runtime</code>
(values above <code>1.00x</code> mean <code>arkts_runtime</code> is faster).<br>
Overall ({len(rows)} benchmarks): median speedup <strong>{median_sp:.2f}x</strong>, geometric mean <strong>{geomean_sp:.2f}x</strong>.</p>
<p>Click a benchmark name to inspect its code. Shared fixtures and helpers are <a href="#shared">below the table</a>.</p>
<table>
<thead><tr><th>Benchmark</th><th class="num">N</th><th class="num">ark_interop (ns/op)</th><th class="num">arkts_runtime (ns/op)</th><th class="num">Speedup</th><th class="num">ark_interop heap KB</th><th class="num">arkts_runtime heap KB</th></tr></thead>
<tbody>
{"".join(table_rows)}
</tbody>
<tfoot><tr><td>Median ({len(rows)} benchmarks)</td><td class="num">&mdash;</td><td class="num">&mdash;</td><td class="num">&mdash;</td><td class="num">{median_sp:.2f}x</td><td class="num">&mdash;</td><td class="num">&mdash;</td></tr></tfoot>
</table>
<h2 id="shared">Fixtures and helpers</h2>
{shared_html}
<script>
document.querySelectorAll('td.name').forEach(function (cell) {{
  cell.addEventListener('click', function () {{
    var row = cell.parentElement.nextElementSibling;
    row.hidden = !row.hidden;
  }});
}});
</script>
</body></html>
"""
    html_path.write_text(html_doc, encoding="utf-8")
    return csv_path, html_path, tsv_path


def print_table(rows: list[dict[str, str]]) -> None:
    if not rows:
        print("  (no benchmark results recorded)")
        return
    headers = ("Benchmark", "N", "ark_interop ns/op", "arkts_runtime ns/op", "Speedup", "Heap KB (interop/rt)")
    formatted: list[tuple[str, ...]] = []
    for r in rows:
        heap = f"{r['ark_interop_heap_kb']}/{r['arkts_runtime_heap_kb']}" if r["ark_interop_heap_kb"] else ""
        formatted.append(
            (
                r["benchmark"],
                r["iterations"],
                r["ark_interop_ns_per_op"],
                r["arkts_runtime_ns_per_op"],
                f"{r['speedup']}x",
                heap,
            )
        )
    widths = [max(len(headers[i]), max(len(row[i]) for row in formatted)) for i in range(len(headers))]

    def fmt_row(cols: tuple[str, ...]) -> str:
        cells = [cols[0].ljust(widths[0])] + [cols[i].rjust(widths[i]) for i in range(1, len(cols))]
        return "  " + "  ".join(cells)

    print(fmt_row(headers))
    print("  " + "  ".join("-" * w for w in widths))
    for row in formatted:
        print(fmt_row(row))

    speedups = [float(r["speedup"]) for r in rows if float(r["speedup"]) > 0]
    if speedups:
        med = statistics.median(speedups)
        geo = math.exp(sum(math.log(s) for s in speedups) / len(speedups))
        print()
        print(f"  Median speedup: {med:.2f}x  |  Geometric mean: {geo:.2f}x  (>1.00x = arkts_runtime faster)")


def run_on_device(
    hdc: Path,
    device: str,
    hap: Path,
    timeout: int,
    build_mode: str,
    snippets: dict[str, str],
    shared_html: str,
) -> bool:
    print(f"== device {device}")
    subprocess.run([str(hdc), "-t", device, "uninstall", BUNDLE], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    install = subprocess.run([str(hdc), "-t", device, "install", "-r", str(hap)], capture_output=True, text=True)
    combined_out = (install.stdout + "\n" + install.stderr).strip()
    if "install bundle successfully" not in combined_out:
        print(combined_out, file=sys.stderr)
        return False

    subprocess.run([str(hdc), "-t", device, "shell", "power-shell wakeup"], stdout=subprocess.DEVNULL)
    subprocess.run(
        [str(hdc), "-t", device, "shell", "hilog -Q pidoff; hilog -Q domainoff; hilog -r"],
        stdout=subprocess.DEVNULL,
    )

    safe_device = re.sub(r"[^A-Za-z0-9]", "_", device)
    log_path = WORK / f"hilog-{safe_device}.txt"
    failed = False
    waited = 0

    try:
        with log_path.open("w", encoding="utf-8") as log_out:
            reader = subprocess.Popen(
                [str(hdc), "-t", device, "shell", "hilog", "-T", LOG_TAG],
                stdout=log_out,
                stderr=subprocess.DEVNULL,
            )
            try:
                time.sleep(1)
                subprocess.run(
                    [str(hdc), "-t", device, "shell", "aa", "start", "-a", "EntryAbility", "-b", BUNDLE],
                    stdout=subprocess.DEVNULL,
                    check=False,
                )
                while True:
                    time.sleep(5)
                    waited += 5
                    content = log_path.read_text(encoding="utf-8", errors="replace")
                    if "DONE" in content:
                        break
                    if waited >= timeout:
                        print(f"  timed out after {timeout}s", file=sys.stderr)
                        if "START" not in content:
                            print(f"  no line tagged {LOG_TAG} was logged", file=sys.stderr)
                        failed = True
                        break
            finally:
                reader.terminate()
                try:
                    reader.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    reader.kill()
                    reader.wait()
    finally:
        subprocess.run(
            [str(hdc), "-t", device, "shell", "hilog -Q pidon; hilog -Q domainon"],
            stdout=subprocess.DEVNULL,
        )

    print(f"== finished in {waited}s")
    log_text = log_path.read_text(encoding="utf-8", errors="replace")
    rows, samples, errors = parse_results(log_text)
    for err in errors:
        print(f"  ERROR {err}", file=sys.stderr)
        failed = True

    model_proc = subprocess.run(
        [str(hdc), "-t", device, "shell", "param", "get", "const.product.model"],
        capture_output=True,
        text=True,
    )
    model = re.sub(r"[^A-Za-z0-9-]", "_", model_proc.stdout.strip()) or "device"
    stamp = datetime.datetime.now().strftime("%Y-%m-%d-%H%M")
    csv_path, html_path, tsv_path = write_outputs(rows, samples, model, stamp, build_mode, snippets, shared_html)

    print(f"== {len(rows)} results: {csv_path.relative_to(HERE)}, {html_path.relative_to(HERE)}, {tsv_path.relative_to(HERE)}")
    print_table(rows)
    return not failed


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Build, install, and run arkts_runtime benchmarks on HarmonyOS devices."
    )
    parser.add_argument("--all", action="store_true", help="Run on every connected hdc device.")
    parser.add_argument("--device", help="Target a specific hdc device ID (overrides $DEVICE).")
    parser.add_argument("--build-mode", default="release", choices=("release", "debug"), help="Build mode (default: release).")
    parser.add_argument("--timeout", type=int, default=300, help="Per-device timeout in seconds (default: 300).")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)

    if sys.platform == "win32" or os.name == "nt":
        fail("Windows is not supported; run this benchmark runner on macOS or Linux.")

    require_signing_credentials(HERE / "build-profile.json5")
    deveco, cangjie_sdk, hdc, hvigorw = resolve_toolchains()
    env = prepare_build_env(deveco, cangjie_sdk)
    devices = list_devices(hdc, args.all, args.device)
    hap = build_hap(hvigorw, args.build_mode, env)
    snippets, shared_html = extract_code_snippets()

    all_ok = True
    for device in devices:
        if not run_on_device(hdc, device, hap, args.timeout, args.build_mode, snippets, shared_html):
            all_ok = False
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
