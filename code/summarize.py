#!/usr/bin/env python3
"""summarize.py - median / spread tables from measure-kali.sh results.

Usage:
    ./summarize.py                     # every run in ~/pq-lab/results
    ./summarize.py FILE.csv ...        # only these files
    ./summarize.py -m client_ms        # a different timing column (default hs_ms)
    ./summarize.py -o summary.csv      # also write the table as CSV

When both measure-X.csv and measure-X.reanalysed.csv exist, the re-analysed one
is used. Only rows with ok=1 are counted.

Columns of the table (for the chosen timing column):
    n        handshakes with a value (NA = missing)
    median   middle value; p25-p75 = interquartile range (the middle half)
    p90      90th percentile; max = slowest run
    slow     runs more than SLOW_MS (default 100 ms) above that row's median,
             i.e. runs that waited for a retransmission timer
    retx     runs with at least one TCP retransmission in the capture
Sizes (ClientHello and server flight bytes / segments) are shown as the most
common value, with the range if it varies.
"""
import argparse
import csv
import glob
import os
import statistics
import sys
from collections import Counter, defaultdict

CONFIG_ORDER = {"classical": 0, "hybrid-only": 1, "hybrid-default": 2}


def pick_files(args_files):
    if args_files:
        return args_files
    folder = os.path.expanduser("~/pq-lab/results")
    files = sorted(glob.glob(os.path.join(folder, "measure-*.csv")))
    chosen = []
    for f in files:
        if f.endswith(".reanalysed.csv"):
            chosen.append(f)
        elif f.replace(".csv", ".reanalysed.csv") not in files:
            chosen.append(f)
    return chosen


def num(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def mode_range(values):
    values = [int(v) for v in values if v is not None]
    if not values:
        return "NA"
    common = Counter(values).most_common(1)[0][0]
    lo, hi = min(values), max(values)
    return f"{common}" if lo == hi else f"{common} ({lo}-{hi})"


def quantile(sorted_vals, q):
    if len(sorted_vals) == 1:
        return sorted_vals[0]
    pos = q * (len(sorted_vals) - 1)
    lo = int(pos)
    hi = min(lo + 1, len(sorted_vals) - 1)
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * (pos - lo)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="*")
    ap.add_argument("-m", "--metric", default="hs_ms",
                    choices=["hs_ms", "conn_ms", "rtt_ms", "client_ms"])
    ap.add_argument("--slow-ms", type=float, default=100.0)
    ap.add_argument("-o", "--out", help="also write the table to this CSV file")
    args = ap.parse_args()

    files = pick_files(args.files)
    if not files:
        sys.exit("no result files found")

    groups = defaultdict(list)   # (label, file, config) -> rows
    for f in files:
        with open(f, newline="") as fh:
            for row in csv.DictReader(fh):
                if row.get("ok") != "1":
                    continue
                groups[(row["label"], os.path.basename(f), row["config"])].append(row)

    header = ["label", "config", "n", "median", "p25", "p75", "p90", "max",
              "slow", "retx", "ch_bytes", "ch_segs", "sf_bytes", "sf_segs", "file"]
    table = []
    for (label, fname, config), rows in sorted(
            groups.items(), key=lambda kv: (kv[0][1], CONFIG_ORDER.get(kv[0][2], 9))):
        vals = sorted(v for v in (num(r.get(args.metric)) for r in rows) if v is not None)
        missing = len(rows) - len(vals)
        if vals:
            med = statistics.median(vals)
            stats = [med, quantile(vals, 0.25), quantile(vals, 0.75), quantile(vals, 0.90), vals[-1]]
            slow = sum(1 for v in vals if v > med + args.slow_ms)
        else:
            stats, slow = [None] * 5, 0
        retx = sum(1 for r in rows if (num(r.get("retrans")) or 0) > 0)
        n_text = f"{len(vals)}" + (f" (+{missing} NA)" if missing else "")
        table.append([label, config, n_text] + stats + [
            slow, retx,
            mode_range(num(r.get("ch_bytes")) for r in rows),
            mode_range(num(r.get("ch_segs")) for r in rows),
            mode_range(num(r.get("sf_bytes")) for r in rows),
            mode_range(num(r.get("sf_segs")) for r in rows),
            fname])

    def fmt(x):
        return "NA" if x is None else (f"{x:.2f}" if isinstance(x, float) else str(x))

    print(f"Timing column: {args.metric} (ms); slow = more than {args.slow_ms:g} ms above the row's median\n")
    shown = header[:-1]
    print("| " + " | ".join(shown) + " |")
    print("|" + "---|" * len(shown))
    for row in table:
        print("| " + " | ".join(fmt(x) for x in row[:-1]) + " |")

    if args.out:
        with open(args.out, "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(header)
            for row in table:
                w.writerow([fmt(x) for x in row])
        print(f"\nWritten: {args.out}")


if __name__ == "__main__":
    main()
