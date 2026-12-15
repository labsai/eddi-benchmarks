#!/usr/bin/env python3
"""Summarises one run directory (results/LABEL): the k6 table per load level, plus what the
mock counted over the whole run (LLM calls and tool calls per conversation, history the
platform sent) and, when cpu.log is there, the system under test's CPU per level and the
CPU time one turn cost.

    python3 tools/report.py results/LABEL [--json]
"""
import json
import re
import sys
from datetime import datetime
from pathlib import Path


def prom(path):
    """Prometheus text -> {(name, labels): value}."""
    out = {}
    if not path.exists():
        return out
    for line in path.read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        m = re.match(r'([a-zA-Z_:][a-zA-Z0-9_:]*)(\{[^}]*\})?\s+(\S+)', line)
        if m:
            out[(m.group(1), m.group(2) or "")] = float(m.group(3))
    return out


def main():
    d = Path(sys.argv[1])
    as_json = "--json" in sys.argv
    label = d.name
    summary = json.loads((d / f"{label}-summary.json").read_text())
    metrics = summary["metrics"]

    def count(name):
        return metrics.get(name, {}).get("values", {}).get("count", 0)

    turns = count("turns_ok") + count("turns_failed")
    convs_ok = count("conversations_ok")
    convs = convs_ok + count("conversations_failed")
    report = {"label": label, "turns_attempted": turns, "conversations": convs, "conversations_ok": convs_ok}

    # The mock's view of the whole run (warm-up excluded, ramps included).
    before, after = prom(d / "mock-before.prom"), prom(d / "mock-after.prom")
    if after:
        delta = {k: after[k] - before.get(k, 0) for k in after}
        g = lambda name, labels="": delta.get((name, labels), 0)
        steps = sorted({int(re.search(r'\d+', k[1]).group()) for k in delta if k[0] == "mock_llm_step_requests_total"})
        llm = g("mock_llm_requests_total")
        mock = {
            "llm_calls": llm,
            "llm_calls_per_conversation": llm / convs if convs else None,
            "tool_calls_issued": g("mock_tool_calls_issued_total"),
            "tool_requests": g("mock_tool_requests_total"),
            "tool_requests_per_conversation": g("mock_tool_requests_total") / convs if convs else None,
            "answers_missing_context": sum(g("mock_llm_step_missing_total", f'{{step="{s}"}}') for s in steps),
            "unmatched_requests": g("mock_llm_step_requests_total", '{step="0"}'),
            "per_step": {},
        }
        for s in steps:
            n = g("mock_llm_step_requests_total", f'{{step="{s}"}}')
            if s and n:
                mock["per_step"][s] = {
                    "llm_calls": n,
                    "avg_request_kb": round(g("mock_llm_step_request_bytes_total", f'{{step="{s}"}}') / n / 1024, 2),
                    "avg_messages": round(g("mock_llm_step_messages_total", f'{{step="{s}"}}') / n, 1),
                }
        report["mock"] = mock

    # CPU per level: the SUT's samples inside each level's hold window.
    levels = []
    start_file = d / "start.txt"
    windows, t0 = [], None
    if start_file.exists() and start_file.read_text().strip():
        m = re.search(r'START (\S+) \S+ \S+ windows (\[.*\])', start_file.read_text())
        if m:
            t0 = datetime.fromisoformat(m.group(1).replace("Z", "+00:00")).timestamp()
            windows = json.loads(m.group(2).replace('\\"', '"'))
    samples = []
    if (d / "cpu.log").exists():
        for line in (d / "cpu.log").read_text().splitlines():
            p = line.split()
            if len(p) == 3:
                samples.append((int(p[0]), float(p[1]), int(p[2])))
    for w in windows:
        lv = str(w["level"])
        k = f"level:{lv}"
        ok = count(f"turns_ok{{{k}}}")
        hold = w["to"] - w["from"]
        row = {"vus": w["level"], "turns_per_s": round(ok / hold, 1),
               "conversations_per_s": round(count(f"conversations_ok{{{k}}}") / hold, 1)}
        if samples and t0:
            inside = [s for s in samples if t0 + w["from"] + 5 <= s[0] <= t0 + w["to"]]
            if inside:
                cpu = sum(s[1] for s in inside) / len(inside)
                ncpu = inside[0][2]
                row["cpu_percent"] = round(cpu, 1)
                if ok:
                    row["cpu_ms_per_turn"] = round(cpu / 100 * ncpu * 1000 / (ok / hold), 1)
        levels.append(row)
    report["levels"] = levels

    if as_json:
        print(json.dumps(report, indent=2))
        return
    table = d / f"{label}.md"
    if table.exists():
        print(table.read_text())
    if levels and "cpu_percent" in levels[0]:
        print("| VUs | Turns/s | SUT CPU % | CPU ms per turn |\n|---:|---:|---:|---:|")
        for r in levels:
            print(f"| {r['vus']} | {r['turns_per_s']} | {r.get('cpu_percent', '-')} | {r.get('cpu_ms_per_turn', '-')} |")
        print()
    if "mock" in report:
        m = report["mock"]
        print(f"Mock, whole run: {m['llm_calls']:.0f} LLM calls = {m['llm_calls_per_conversation'] or 0:.2f} per conversation; "
              f"{m['tool_requests']:.0f} tool requests = {m['tool_requests_per_conversation'] or 0:.2f} per conversation; "
              f"{m['answers_missing_context']:.0f} answers missing context; {m['unmatched_requests']:.0f} unmatched requests")
        for s, v in m["per_step"].items():
            print(f"  step {s}: {v['llm_calls']:.0f} LLM calls, {v['avg_messages']} messages / {v['avg_request_kb']} KB per request")
    (d / "report.json").write_text(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
