#!/usr/bin/env python3
"""Summarises one run directory (results/LABEL): the k6 table per load level, plus what the
mock counted over the whole run (LLM calls and tool calls per conversation, history the
platform sent) and, when the samplers' logs are there, per load level:

- cpu.log: the system under test's CPU (with I/O wait, steal and memory, where recorded)
  and the CPU time one turn cost;
- containers.log: the cores each container used, and its memory;
- mock-cpu.log, loadgen-cpu.log: the mock's and the load generator's CPU, to show that
  neither of them limited the run.

    python3 tools/report.py results/LABEL [--json]
"""
import json
import re
import sys
from datetime import datetime
from pathlib import Path

SETTLE = 5  # seconds after a hold starts before samples count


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


def machine_samples(path):
    """sample-cpu.sh output -> [(epoch, busy %, cpus, iowait % or None, steal % or None, mem MB or None)].
    The first published runs have only the first three columns."""
    rows = []
    if not path.exists():
        return rows
    for line in path.read_text().splitlines():
        p = line.split()
        if len(p) >= 3 and p[0].isdigit():
            extra = [float(x) for x in p[3:6]] + [None] * (6 - max(len(p), 3))
            rows.append((int(p[0]), float(p[1]), int(p[2]), *extra[:3]))
    return rows


def container_samples(path):
    """sample-containers.sh output -> {name: [(epoch, cpu usec, mem bytes, anon bytes)]}."""
    out = {}
    if not path.exists():
        return out
    for line in path.read_text().splitlines():
        p = line.split()
        if len(p) == 5 and p[0].isdigit():
            out.setdefault(p[1], []).append((int(p[0]), int(p[2]), int(p[3]), int(p[4])))
    return out


def avg(xs):
    xs = [x for x in xs if x is not None]
    return sum(xs) / len(xs) if xs else None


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
    if (d / "run.json").exists():
        report["run"] = json.loads((d / "run.json").read_text())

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
            "bad_requests": g("mock_llm_bad_requests_total") + g("mock_tool_bad_requests_total"),
            # Time the mock spent per LLM request before answering, beyond any configured delay.
            "mock_ms_per_llm_request": round(1000 * g("mock_llm_late_seconds_total") / llm, 3) if llm else None,
            # Only meaningful when run.sh reset it before the run (mock-config.txt is then there).
            "in_flight_max": after.get(("mock_in_flight_max", "")) if (d / "mock-config.txt").exists() else None,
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

    # Per level: the samples inside each level's hold window.
    levels = []
    start_file = d / "start.txt"
    windows, t0 = [], None
    if start_file.exists() and start_file.read_text().strip():
        m = re.search(r'START (\S+) \S+ \S+ windows (\[.*\])', start_file.read_text())
        if m:
            t0 = datetime.fromisoformat(m.group(1).replace("Z", "+00:00")).timestamp()
            windows = json.loads(m.group(2).replace('\\"', '"'))
    sut = machine_samples(d / "cpu.log")
    mock_cpu = machine_samples(d / "mock-cpu.log")
    loadgen_cpu = machine_samples(d / "loadgen-cpu.log")
    containers = container_samples(d / "containers.log")
    peak_mem = {}
    for w in windows:
        lv = str(w["level"])
        k = f"level:{lv}"
        ok = count(f"turns_ok{{{k}}}")
        hold = w["to"] - w["from"]
        row = {"vus": w["level"], "turns_per_s": round(ok / hold, 1),
               "conversations_per_s": round(count(f"conversations_ok{{{k}}}") / hold, 1)}
        if t0 is None:
            levels.append(row)
            continue
        lo, hi = t0 + w["from"] + SETTLE, t0 + w["to"]
        inside = [s for s in sut if lo <= s[0] <= hi]
        if inside:
            cpu = avg(s[1] for s in inside)
            ncpu = inside[0][2]
            row["cpu_percent"] = round(cpu, 1)
            if ok:
                row["cpu_ms_per_turn"] = round(cpu / 100 * ncpu * 1000 / (ok / hold), 1)
            for key, i in (("iowait_percent", 3), ("steal_percent", 4)):
                v = avg(s[i] for s in inside)
                if v is not None:
                    row[key] = round(v, 1)
            v = max((s[5] for s in inside if s[5] is not None), default=None)
            if v is not None:
                row["mem_used_mb_max"] = int(v)
        for key, samples in (("mock_cpu_percent", mock_cpu), ("loadgen_cpu_percent", loadgen_cpu)):
            inside = [s[1] for s in samples if lo <= s[0] <= hi]
            if inside:
                row[key] = round(avg(inside), 1)
                row[key.replace("_percent", "_percent_max")] = round(max(inside), 1)
        cores = {}
        for name, samples in containers.items():
            inside = [s for s in samples if lo <= s[0] <= hi]
            if len(inside) >= 2 and inside[-1][0] > inside[0][0]:
                c = (inside[-1][1] - inside[0][1]) / 1e6 / (inside[-1][0] - inside[0][0])
                if c >= 0.005:
                    cores[name] = round(c, 2)
                peak_mem[name] = max(peak_mem.get(name, 0), max(s[3] for s in inside))
        if cores:
            row["container_cores"] = dict(sorted(cores.items(), key=lambda kv: -kv[1]))
        levels.append(row)
    report["levels"] = levels
    if peak_mem:
        report["container_anon_mem_mb_max"] = {n: round(v / 2**20) for n, v in sorted(peak_mem.items(), key=lambda kv: -kv[1])}

    if as_json:
        print(json.dumps(report, indent=2))
        return
    table = d / f"{label}.md"
    if table.exists():
        print(table.read_text())
    if levels and "cpu_percent" in levels[0]:
        cols = [("vus", "VUs"), ("turns_per_s", "Turns/s"), ("cpu_percent", "SUT CPU %"), ("cpu_ms_per_turn", "CPU ms per turn"),
                ("iowait_percent", "I/O wait %"), ("steal_percent", "steal %"), ("mem_used_mb_max", "mem MB"),
                ("mock_cpu_percent_max", "mock CPU % (max)"), ("loadgen_cpu_percent_max", "loadgen CPU % (max)")]
        cols = [c for c in cols if any(c[0] in r for r in levels)]
        print("| " + " | ".join(h for _, h in cols) + " |\n|" + "---:|" * len(cols))
        for r in levels:
            print("| " + " | ".join(str(r.get(k, "-")) for k, _ in cols) + " |")
        print()
    if any("container_cores" in r for r in levels):
        print("Cores per container (hold windows):")
        for r in levels:
            top = ", ".join(f"{n} {c}" for n, c in list(r.get("container_cores", {}).items())[:8])
            print(f"  {r['vus']} VUs: {top}")
        print()
    if "mock" in report:
        m = report["mock"]
        print(f"Mock, whole run: {m['llm_calls']:.0f} LLM calls = {m['llm_calls_per_conversation'] or 0:.2f} per conversation; "
              f"{m['tool_requests']:.0f} tool requests = {m['tool_requests_per_conversation'] or 0:.2f} per conversation; "
              f"{m['answers_missing_context']:.0f} answers missing context; {m['unmatched_requests']:.0f} unmatched requests; "
              f"{m['bad_requests']:.0f} bad requests")
        if m.get("in_flight_max") is not None:
            print(f"  most requests in flight at the mock: {m['in_flight_max']:.0f}; "
                  f"mock time per LLM request: {m['mock_ms_per_llm_request']} ms")
        for s, v in m["per_step"].items():
            print(f"  step {s}: {v['llm_calls']:.0f} LLM calls, {v['avg_messages']} messages / {v['avg_request_kb']} KB per request")
    (d / "report.json").write_text(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
