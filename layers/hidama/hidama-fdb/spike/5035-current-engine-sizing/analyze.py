#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>
# SPDX-License-Identifier: MIT
"""Turn the raw data of spike 5035 into the tables of its README and data/summary.json.

Standard library only. Reads data/bodies*.tsv, data/players/<size>/, data/commit-ceiling.jsonl.

  python3 analyze.py            print the tables and write data/summary.json
"""

import csv
import json
import math
import re
import statistics
from collections import defaultdict
from pathlib import Path

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
TICK_BUDGET_MS = 15.625
SHARED_BUDGET_MS = TICK_BUDGET_MS * 0.0625
TARGET_PLAYERS = 156_716
TARGET_ENTITIES = 20
TARGET_HERTZ = 15
TARGET_HELD = TARGET_PLAYERS * TARGET_ENTITIES
SIM_HERTZ = 1e6 / 15625
TICK_FLOOR_FRACTION = 0.97
FEED_KEEPS_UP_FRACTION = 0.9
TICK_SOURCE_MARKS = {"window": "", "last two lines": "*", "held feed": "†"}
LABEL = "FlowRV, desk core (Ryzen 7 3800X, WSL2), current engine"
HELD_STEADY_FROM_TICK = 64
TICK_LINE = re.compile(r"^(\d+\.\d+) .*island zone=(\d+) sim tick (\d+)\s+awake=(\d+)")


def percentile(values, fraction):
    ordered = sorted(values)
    if not ordered:
        return 0.0
    return ordered[int(fraction * (len(ordered) - 1))]


def linear_fit(points):
    """Least squares y = a + b x."""
    count = len(points)
    mean_x = sum(x for x, _ in points) / count
    mean_y = sum(y for _, y in points) / count
    slope_numerator = sum((x - mean_x) * (y - mean_y) for x, y in points)
    slope_denominator = sum((x - mean_x) ** 2 for x, _ in points)
    slope = slope_numerator / slope_denominator
    return mean_y - slope * mean_x, slope


def bodies():
    rows = defaultdict(list)
    path = DATA / "bodies.tsv"
    if not path.exists():
        return {}
    with path.open() as handle:
        for row in csv.DictReader(handle, delimiter="\t"):
            rows[(row["scene"], int(row["bodies"]))].append(
                (int(row["tick"]), int(row["wall_ns"]) / 1e6, int(row["instructions"]), int(row["awake"]))
            )
    table = []
    for (scene, count), ticks in sorted(rows.items()):
        first = HELD_STEADY_FROM_TICK if scene == "held" else 1
        steady = [tick for tick in ticks if tick[0] >= first]
        wall = [tick[1] for tick in steady]
        instructions = [tick[2] for tick in steady]
        table.append(
            {
                "scene": scene,
                "bodies": count,
                "ticks": len(steady),
                "median_ms": statistics.median(wall),
                "p95_ms": percentile(wall, 0.95),
                "max_ms": max(wall),
                "instructions_median": statistics.median(instructions),
                "ns_per_instruction": 1e6 * sum(wall) / max(1, sum(instructions)),
                "awake_median": statistics.median(tick[3] for tick in steady),
            }
        )
    fits = {}
    for scene in ("held", "rest"):
        points = [(row["bodies"], row["median_ms"]) for row in table if row["scene"] == scene and row["bodies"] <= 150]
        if len(points) >= 2:
            intercept, slope = linear_fit(points)
            fits[scene] = {
                "fixed_ms": intercept,
                "marginal_us_per_body_tick": slope * 1000.0,
                "bodies_at_budget": (TICK_BUDGET_MS - intercept) / slope,
                "bodies_at_shared_budget": (SHARED_BUDGET_MS - intercept) / slope,
            }
    settle = [row for row in table if row["scene"] in ("rest", "pile")]
    fits["settle_peak_us_per_body_tick"] = statistics.median(1000.0 * row["max_ms"] / row["bodies"] for row in settle)
    within = [row["bodies"] for row in table if row["scene"] == "held" and row["p95_ms"] <= TICK_BUDGET_MS]
    fits["held_largest_measured_within_budget_p95"] = max(within) if within else 0
    resting = [row["bodies"] for row in table if row["scene"] == "rest" and row["median_ms"] <= TICK_BUDGET_MS]
    fits["rest_largest_measured_within_budget_median"] = max(resting) if resting else 0
    return {"table": table, "fits": fits, "shared": shared_quota()}


def shared_quota():
    log = DATA / "bodies-shared-quota.log"
    if not log.exists():
        return []
    overruns = [tuple(map(int, match)) for match in re.findall(r"(\d+) of (\d+) ticks ended after", log.read_text())]
    table = []
    path = DATA / "bodies-shared-quota.tsv"
    counts = []
    if path.exists():
        with path.open() as handle:
            for row in csv.DictReader(handle, delimiter="\t"):
                if not counts or counts[-1] != int(row["bodies"]):
                    counts.append(int(row["bodies"]))
    for count, (late, total) in zip(counts, overruns):
        table.append({"bodies": count, "late_ticks": late, "ticks": total, "late_fraction": late / total})
    return table


def window_ticks(journal, zone, start, end):
    """Sim ticks per second from netphysd's 64-tick debug lines inside the window. When the zone ticks so
    slowly that fewer than two lines fall in the window, the last two lines of the run are used instead
    (both are after the RESET and the grabs, since those take less than the warmup)."""
    every = []
    for line in journal.read_text(errors="replace").splitlines():
        match = TICK_LINE.search(line)
        if match and int(match.group(2)) == zone:
            every.append((float(match.group(1)), int(match.group(3)), int(match.group(4))))
    samples = [sample for sample in every if start <= sample[0] <= end]
    source = "window"
    if len(samples) < 2:
        samples = [sample for sample in every if sample[0] <= end][-2:]
        source = "last two lines"
    if len(samples) < 2:
        return None, None, None
    rate = (samples[-1][1] - samples[0][1]) / (samples[-1][0] - samples[0][0])
    return rate, statistics.median(sample[2] for sample in samples), source


def window_cpu(cpu_file, start, end, clock_ticks):
    samples = []
    for line in cpu_file.read_text().splitlines():
        stamp, user, system = line.split("\t")
        stamp = float(stamp)
        if start <= stamp <= end:
            samples.append((stamp, int(user) + int(system)))
    if len(samples) < 2:
        return None
    return (samples[-1][1] - samples[0][1]) / clock_ticks / (samples[-1][0] - samples[0][0])


def mean_of(samples, key):
    values = [sample[key] for sample in samples if sample.get(key) is not None]
    return statistics.mean(values) if values else None


def players(pattern="players/*/runs.jsonl"):
    results = defaultdict(list)
    for runs in sorted(DATA.glob(pattern)):
        folder = runs.parent
        for line in runs.read_text().splitlines():
            run = json.loads(line)
            tag = run["tag"]
            client_lines = [entry for entry in (folder / f"{tag}.client.json").read_text().splitlines() if entry.startswith("{")]
            client = json.loads(client_lines[-1]) if client_lines else {}
            end = run["ended"]
            start = end - run["seconds"]
            tick_rate, awake, tick_source = window_ticks(folder / f"{tag}.journal", run["zone"], start, end)
            if tick_rate is None and client.get("held_feed_hz_mean"):
                # Fewer than 64 ticks in the whole run: each awake held cube is sent once per tick, so its
                # feed rate is the tick rate (a lower bound if the feed drops packets).
                tick_rate, tick_source = client["held_feed_hz_mean"], "held feed"
            cpu = window_cpu(folder / f"{tag}.cpu.tsv", start, end, run["clk_tck"])
            workload = [json.loads(entry) for entry in (folder / f"{tag}.fdb.jsonl").read_text().splitlines() if entry]
            committed = [entry.get("committed_hz") for entry in workload if entry.get("committed_hz") is not None]
            results[run["size"]].append(
                {
                    "sessions": run["sessions"],
                    "entities": run["entities"],
                    "hertz": run["hertz"],
                    "cubes": run["cubes"],
                    "tick_hz": tick_rate,
                    "tick_source": tick_source,
                    "zone_commits_per_second": None
                    if tick_rate is None
                    else tick_rate + (client.get("held_committed_per_second") or 0.0),
                    "loop_ms_per_tick": None if not tick_rate else 1000.0 / tick_rate,
                    "cpu_ms_per_tick": None if not tick_rate or cpu is None else 1000.0 * cpu / tick_rate,
                    "commits_per_zone_tick": None
                    if not tick_rate
                    else 1.0 + (client.get("held_committed_per_second") or 0.0) / tick_rate,
                    "awake_median": awake,
                    "netphysd_cores": cpu,
                    "sessions_up": client.get("sessions_up"),
                    "grabs_committed": client.get("grabs_committed"),
                    "grabs_refused": client.get("grabs_refused"),
                    "state_sent_per_second": client.get("states_per_second"),
                    "state_committed_per_second": client.get("held_committed_per_second"),
                    "held_feed_hz": client.get("held_feed_hz_mean"),
                    "feed_per_session_per_second": client.get("feed_per_session_per_second"),
                    "lab_committed_hz_end": committed[-1] if committed else None,
                    "lab_committed_hz_before": committed[0] if committed else None,
                    "lab_probe_ms": {
                        name: None if mean_of(workload, key) is None else 1000.0 * mean_of(workload, key)
                        for name, key in (("grv", "probe_grv_s"), ("read", "probe_read_s"), ("commit", "probe_commit_s"))
                    },
                    "started": run["started"],
                    "load": run["load"],
                }
            )
    return results


def commit_ceiling():
    """One row per (shape, threads per process, processes): the sum of the processes' rates and the worst
    process's latencies."""
    path = DATA / "commit-ceiling.jsonl"
    if not path.exists():
        return []
    groups = defaultdict(list)
    for line in path.read_text().splitlines():
        row = json.loads(line) if line.startswith("{") else {}
        if row.get("tool") == "commit_ceiling":
            groups[(row["shape"], row["threads"], row.get("processes", 1))].append(row)
    table = []
    for (shape, threads, processes), rows in sorted(groups.items()):
        table.append(
            {
                "shape": shape,
                "threads": threads,
                "processes": processes,
                "clients": threads * processes,
                "per_second": sum(row["per_second"] for row in rows),
                "retries": sum(row["retries"] for row in rows),
                "latency_ms_p50": max(row["latency_ms_p50"] for row in rows),
                "latency_ms_p99": max(row["latency_ms_p99"] for row in rows),
            }
        )
    return table


def marginal_costs(player_runs, body_fits):
    """Loop wall time a zone tick gains per held entity (one session, entity ramp) and per 20-entity player
    (player ramp), over the runs where the loop sets the tick rate and the feed still keeps up with it."""
    costs = {}
    for size, runs in player_runs.items():
        loop_bound = [
            run
            for run in runs
            if run["sessions"] > 0
            and run["loop_ms_per_tick"]
            and (run["held_feed_hz"] or 0.0) >= FEED_KEEPS_UP_FRACTION * run["tick_hz"]
        ]
        entity_points = [(run["entities"], run["loop_ms_per_tick"]) for run in loop_bound if run["sessions"] == 1]
        player_points = [
            (run["sessions"], run["loop_ms_per_tick"]) for run in loop_bound if run["entities"] == TARGET_ENTITIES
        ]
        entry = {}
        if len(entity_points) >= 2:
            intercept, slope = linear_fit(entity_points)
            entry["loop_ms_per_entity_tick"] = slope
            entry["loop_ms_fixed_with_one_session"] = intercept
            entry["entity_ramp_points"] = sorted(entity_points)
        if len(player_points) >= 2:
            intercept, slope = linear_fit(player_points)
            entry["loop_ms_per_player_tick"] = slope
            entry["player_ramp_points"] = sorted(player_points)
        costs[size] = entry
    costs["flowrv_ms_per_held_body_tick"] = body_fits.get("held", {}).get("marginal_us_per_body_tick", 0.0) / 1000.0
    costs["flowrv_ms_per_resting_body_tick"] = body_fits.get("rest", {}).get("marginal_us_per_body_tick", 0.0) / 1000.0
    return costs


def serial_fdb_split(run, costs):
    """A loaded tick's loop time, split into FlowRV compute (the tick_cost fits over the zone's held and
    resting cubes) and the rest: the loop's serial FDB waits and its packet work. With the lab's probe,
    also the FDB round trips the code makes per tick at those latencies: a snapshot (read version + 3
    reads) per awake cube, a STATE transaction (read version + 3 reads + commit) per committed push, and
    the fenced tick commit (read version + 2 reads + commit)."""
    held = run["grabs_committed"] or 0
    resting = max(run["cubes"] - held, 0)
    flowrv = held * costs["flowrv_ms_per_held_body_tick"] + resting * costs["flowrv_ms_per_resting_body_tick"]
    loop = run["loop_ms_per_tick"]
    serial = loop - flowrv
    split = {
        "held": held,
        "awake": run["awake_median"],
        "loop_ms_per_tick": loop,
        "flowrv_ms_per_tick": flowrv,
        "fdb_wait_and_rest_ms_per_tick": serial,
        "serial_fdb_fraction": serial / loop,
        "amdahl_speedup_bound": loop / serial,
        "fdb_round_trips_ms_per_tick_at_probe": None,
    }
    probe = run["lab_probe_ms"]
    if all(probe.get(name) is not None for name in ("grv", "read", "commit")):
        awake = run["awake_median"] if run["awake_median"] is not None else held
        state_per_tick = (run["state_committed_per_second"] or 0.0) / run["tick_hz"]
        split["fdb_round_trips_ms_per_tick_at_probe"] = (
            awake * (probe["grv"] + 3 * probe["read"])
            + state_per_tick * (probe["grv"] + 3 * probe["read"] + probe["commit"])
            + probe["grv"] + 2 * probe["read"] + probe["commit"]
        )
    return split


def serial_fdb_fractions(player_runs, interleaved_runs, costs):
    """The split for every loaded run on one or two cores. Under the shared-CPU quota the loop is CPU-throttled
    instead: it spins while it waits on FDB, and the spin spends the quota."""
    rows = []
    for source, runs_by_size in (("ramp", player_runs), ("in turn", interleaved_runs)):
        for size in ("one", "two"):
            for run in runs_by_size.get(size, []):
                if run["sessions"] > 0 and run["loop_ms_per_tick"]:
                    point = {"source": source, "size": size, "sessions": run["sessions"], "entities": run["entities"]}
                    rows.append(point | serial_fdb_split(run, costs))
    return rows


def largest_fitting(runs, floor_hz, key):
    fitting = [run[key] for run in runs if run["tick_hz"] and run["tick_hz"] >= floor_hz]
    return max(fitting) if fitting else 0


def node_counts(player_runs, ceiling, body_summary):
    """Zones (one netphysd per node) a 156,716-player space needs: strictly at the 64 Hz tick, relaxed to a
    tick that keeps the 15 Hz STATE rate, and the FlowRV-only floor (FDB off the tick path)."""
    counts = {}
    fits = body_summary.get("fits", {})
    shared_bodies = [row["bodies"] for row in body_summary.get("shared", []) if row["late_fraction"] <= 0.02]
    flowrv_bodies = {
        "one": fits.get("held_largest_measured_within_budget_p95", 0),
        "two": fits.get("held_largest_measured_within_budget_p95", 0),
        "shared": max(shared_bodies) if shared_bodies else 0,
    }
    for size, runs in player_runs.items():
        baseline = [run for run in runs if run["sessions"] == 0]
        baseline_hz = baseline[0]["tick_hz"] if baseline and baseline[0]["tick_hz"] else SIM_HERTZ
        floor_hz = TICK_FLOOR_FRACTION * baseline_hz
        full = [run for run in runs if run["entities"] == TARGET_ENTITIES and run["sessions"] > 0]
        single = [run for run in runs if run["sessions"] == 1]
        strict_players = largest_fitting(full, floor_hz, "sessions")
        strict_entities = largest_fitting(single, floor_hz, "entities")
        relaxed_entities = largest_fitting(single, TARGET_HERTZ, "entities")
        relaxed_players = largest_fitting(full, TARGET_HERTZ, "sessions")
        held = flowrv_bodies.get(size, 0)
        counts[size] = {
            "idle_tick_hz": baseline_hz,
            "idle_netphysd_cores": baseline[0]["netphysd_cores"] if baseline else None,
            "strict_tick_floor_hz": floor_hz,
            "strict_players_per_zone": strict_players,
            "strict_held_entities_per_zone": strict_entities,
            "strict_nodes": math.ceil(TARGET_HELD / strict_entities) if strict_entities else None,
            "relaxed_tick_floor_hz": TARGET_HERTZ,
            "relaxed_players_per_zone": relaxed_players,
            "relaxed_held_entities_per_zone": relaxed_entities,
            "relaxed_nodes": math.ceil(TARGET_HELD / relaxed_entities) if relaxed_entities else None,
            "flowrv_held_bodies_per_zone": held,
            "flowrv_floor_nodes": math.ceil(TARGET_HELD / held) if held else None,
        }
    best = {}
    for row in ceiling:
        best[row["shape"]] = max(best.get(row["shape"], 0.0), row["per_second"])
    state_commits = TARGET_HELD * TARGET_HERTZ
    counts["fdb"] = {
        "held_entities": TARGET_HELD,
        "state_commits_per_second_needed": state_commits,
        "snapshot_reads_per_second_needed_at_64_hz": TARGET_HELD * SIM_HERTZ,
        "lab_ceiling_per_second": best,
        "lab_clusters_for_state_commits": math.ceil(state_commits / best["readwrite"]) if best.get("readwrite") else None,
        "lab_clusters_for_snapshot_reads": math.ceil(TARGET_HELD * SIM_HERTZ / best["read"]) if best.get("read") else None,
    }
    return counts


def show(value, digits=1):
    return "-" if value is None else f"{value:.{digits}f}"


def main():
    summary = {"label": LABEL, "bodies": bodies(), "players": players(), "commit_ceiling": commit_ceiling()}
    summary["one_and_two_cores_interleaved"] = players("players-ab/*/runs.jsonl")
    summary["marginal_costs"] = marginal_costs(summary["players"], summary["bodies"].get("fits", {}))
    summary["node_counts"] = node_counts(summary["players"], summary["commit_ceiling"], summary["bodies"])
    summary["serial_fdb_fraction"] = serial_fdb_fractions(
        summary["players"], summary["one_and_two_cores_interleaved"], summary["marginal_costs"]
    )
    probed = [row for row in summary["serial_fdb_fraction"] if row["source"] == "in turn"]
    snapshots_at_probe = [
        run["lab_probe_ms"]["grv"] + 3 * run["lab_probe_ms"]["read"]
        for runs in summary["one_and_two_cores_interleaved"].values()
        for run in runs
        if run["lab_probe_ms"]["grv"] is not None
    ]
    per_entity = summary["marginal_costs"].get("one", {}).get("loop_ms_per_entity_tick")
    if per_entity and snapshots_at_probe:
        summary["marginal_costs"]["one_entity_tick_split"] = {
            "loop_ms": per_entity,
            "flowrv_ms": summary["marginal_costs"]["flowrv_ms_per_held_body_tick"],
            "fdb_and_rest_ms": per_entity - summary["marginal_costs"]["flowrv_ms_per_held_body_tick"],
            "snapshot_ms_at_probe_median": statistics.median(snapshots_at_probe),
            "snapshot_ms_at_probe_range": [min(snapshots_at_probe), max(snapshots_at_probe)],
            "probed_runs": len(probed),
        }
    (DATA / "summary.json").write_text(json.dumps(summary, indent=1, sort_keys=True) + "\n")
    print(f"label: {LABEL}")
    print("\n## bodies (tick ms; held = steady from tick 64, rest/pile = all ticks after the RESET)")
    print("| scene | bodies | median | p95 | max | instructions | ns/instr |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for row in summary["bodies"].get("table", []):
        print(
            f"| {row['scene']} | {row['bodies']} | {row['median_ms']:.2f} | {row['p95_ms']:.2f} | {row['max_ms']:.2f} "
            f"| {row['instructions_median'] / 1e3:.0f}k | {row['ns_per_instruction']:.1f} |"
        )
    print("\nfits:", json.dumps(summary["bodies"].get("fits", {}), indent=1))
    print("shared quota:", json.dumps(summary["bodies"].get("shared", []), indent=1))
    for size, runs in summary["players"].items():
        print(f"\n## players, size {size}")
        print(
            "| sessions | entities | held | tick Hz | loop ms/tick | netphysd cores | STATE sent/s "
            "| STATE committed/s | held feed Hz | commits/zone-tick | lab commits/s |"
        )
        print("|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for run in sorted(runs, key=lambda item: (item["entities"] != TARGET_ENTITIES, item["sessions"], item["entities"])):
            print(
                f"| {run['sessions']} | {run['entities']} | {run['grabs_committed'] or 0} | {show(run['tick_hz'])}"
                f"{TICK_SOURCE_MARKS.get(run['tick_source'], '')} | {show(run['loop_ms_per_tick'])} "
                f"| {show(run['netphysd_cores'], 2)} | {show(run['state_sent_per_second'])} "
                f"| {show(run['state_committed_per_second'])} | {show(run['held_feed_hz'])} "
                f"| {show(run['commits_per_zone_tick'], 2)} | {show(run['lab_committed_hz_end'])} |"
            )
    interleaved = sorted(
        (run | {"size": size} for size, runs in summary["one_and_two_cores_interleaved"].items() for run in runs),
        key=lambda item: item["started"],
    )
    if interleaved:
        print("\n## one core and two cores, interleaved (one session)")
        print("| order | size | entities | tick Hz | loop ms/tick | netphysd cores | STATE committed/s | lab probe read version / read / commit ms | load |")
        print("|---:|---|---:|---:|---:|---:|---:|---|---|")
        for order, run in enumerate(interleaved, 1):
            probe = " / ".join("-" if value is None else f"{value:.1f}" for value in run["lab_probe_ms"].values())
            print(
                f"| {order} | {run['size']} | {run['entities']} | {show(run['tick_hz'])} | {show(run['loop_ms_per_tick'])} "
                f"| {show(run['netphysd_cores'], 2)} | {show(run['state_committed_per_second'])} | {probe} | {run['load']} |"
            )
    print("\n## serial FDB fraction of a loaded tick (one and two cores)")
    print(
        "| runs | size | sessions | entities | awake | loop ms/tick | FlowRV ms/tick | FDB waits and the rest, ms/tick "
        "| serial fraction | Amdahl bound | FDB round trips at the probe, ms/tick |"
    )
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for row in summary["serial_fdb_fraction"]:
        print(
            f"| {row['source']} | {row['size']} | {row['sessions']} | {row['entities']} | {show(row['awake'], 0)} "
            f"| {show(row['loop_ms_per_tick'])} | {show(row['flowrv_ms_per_tick'])} "
            f"| {show(row['fdb_wait_and_rest_ms_per_tick'])} | {show(row['serial_fdb_fraction'], 2)} "
            f"| {show(row['amdahl_speedup_bound'], 2)}× | {show(row['fdb_round_trips_ms_per_tick_at_probe'])} |"
        )
    print("\none entity-tick:", json.dumps(summary["marginal_costs"].get("one_entity_tick_split"), indent=1))
    print("\n## commit ceiling")
    print("| shape | processes | threads each | transactions/s | retries | p50 ms | p99 ms |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    for row in summary["commit_ceiling"]:
        print(
            f"| {row['shape']} | {row['processes']} | {row['threads']} | {row['per_second']:.0f} | {row['retries']} "
            f"| {row['latency_ms_p50']:.2f} | {row['latency_ms_p99']:.2f} |"
        )
    print("\nmarginal costs:", json.dumps(summary["marginal_costs"], indent=1))
    print("\nnode counts:", json.dumps(summary["node_counts"], indent=1))


if __name__ == "__main__":
    main()
