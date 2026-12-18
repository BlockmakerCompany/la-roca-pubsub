#!/usr/bin/env python3
"""Builds the Markdown summary of a benchmark run directory.

Reads every loadgen JSON report (``*-rN.json``) and the ingress report, groups
the repeats per scenario and prints median throughput/latency plus total errors.
Usage: summarize.py <results-dir>
"""

import json
import statistics
import sys
from pathlib import Path

ORDER = [
    "standalone-pub",
    "standalone-mpub",
    "standalone-batch",
    "workers4-pub",
    "concrete-pub",
    "concrete-state",
    "concrete-grid-pub",
    "concrete-grid-meta",
]


def scenario_of(label):
    base, sep, run = label.rpartition("-r")
    if sep and run.isdigit():
        return base
    return label


def load_reports(results):
    groups = {}
    for path in sorted(results.glob("*.json")):
        try:
            data = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        if "requests_per_s" not in data:
            continue
        groups.setdefault(scenario_of(data.get("label", path.stem)), []).append(data)
    return groups


def median(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else 0.0


def fmt(value, digits=0):
    if digits:
        return f"{value:,.{digits}f}"
    return f"{value:,.0f}"


def main():
    results = Path(sys.argv[1])
    groups = load_reports(results)

    print("| Escenario | Modo | Runs | req/s (mediana) | msgs/s (mediana) | p50 µs | p90 µs | p99 µs | p99.9 µs | max µs | Errores |")
    print("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")

    names = [n for n in ORDER if n in groups]
    names += [n for n in sorted(groups) if n not in ORDER]
    for name in names:
        runs = groups[name]
        mode = runs[0].get("mode", "")
        rps = median([r.get("requests_per_s") for r in runs])
        msgs = median([r.get("messages_per_s") for r in runs])
        p50 = median([r.get("latency_us", {}).get("p50") for r in runs])
        p90 = median([r.get("latency_us", {}).get("p90") for r in runs])
        p99 = median([r.get("latency_us", {}).get("p99") for r in runs])
        p999 = median([r.get("latency_us", {}).get("p999") for r in runs])
        pmax = median([r.get("latency_us", {}).get("max") for r in runs])
        errors = sum(r.get("errors", 0) for r in runs)
        msgs_cell = fmt(msgs) if msgs else "-"
        print(
            f"| `{name}` | {mode} | {len(runs)} | {fmt(rps)} | {msgs_cell} | "
            f"{fmt(p50, 1)} | {fmt(p90, 1)} | {fmt(p99, 1)} | {fmt(p999, 1)} | "
            f"{fmt(pmax, 1)} | {errors} |"
        )

    ingress = sorted(results.glob("concrete-ingress-[0-9]*.json"))
    if ingress:
        print()
        print("| Ingress | Ritmo objetivo | Writes externos | Capturados | Ratio | msgs/s |")
        print("| :--- | ---: | ---: | ---: | ---: | ---: |")
        for path in ingress:
            data = json.loads(path.read_text())
            print(
                f"| `{data['label']}` | {data['target_rate']:,}/s | "
                f"{data['writes']:,} | {data['captured']:,} | "
                f"{data['capture_ratio']*100:.1f}% | {data['messages_per_s']:,.0f} |"
            )


if __name__ == "__main__":
    main()
