#!/usr/bin/env python3
"""
============================================================================
Bridge Transfer Latency Histogram Plotter
============================================================================
Purpose : Parse the per-packet HPS log produced by hps_eth_bridge and plot
          the distribution of host-to-FPGA bridge transfer latency.
          Produces two PNGs at 300 dpi for the thesis:
            1. Histogram (bridge_latency_hist.png)
            2. Box plot  (bridge_latency_box.png)

Author  : Noe S Setenta Jr
Usage   : python plot_bridge_latency.py [logfile]
          (default logfile = bridge_log.txt in the current folder)

How to capture the log on the DE1-SoC:
    ./hps_eth_bridge mixed | tee bridge_log.txt
    (then copy bridge_log.txt to this folder)

Requires: pip install matplotlib numpy
============================================================================
"""

import sys
import re
import numpy as np
import matplotlib.pyplot as plt

LOGFILE = sys.argv[1] if len(sys.argv) > 1 else "bridge_latency.csv"

# Matches terminal log lines like:
#   [MODBUS] #8033 | 66 bytes | 53090 ns (53.1 us) | SW:FC_INJ  HW:FC_INJ
# Captures the nanosecond value (the number directly before "ns").
PAT = re.compile(r"\|\s*(\d+)\s*ns")


def load_latencies(path):
    """Read a CSV (bridge_latency.csv) or a terminal log and return an
    array of bridge transfer latencies in microseconds."""
    ns = []
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            # --- CSV format: index,bytes,bridge_ns,det_cycles,sw,hw ---
            if "," in line:
                parts = line.split(",")
                if len(parts) >= 3 and parts[2].strip().isdigit():
                    ns.append(int(parts[2].strip()))
                    continue
            # --- Terminal log format fallback ---
            m = PAT.search(line)
            if m:
                ns.append(int(m.group(1)))
    if not ns:
        print("[ERROR] No latency samples found. Check the file format.")
        sys.exit(1)
    return np.array(ns, dtype=float) / 1000.0  # ns -> us


def print_stats(us):
    print("Samples : {}".format(us.size))
    print("Min     : {:.2f} us".format(us.min()))
    print("Max     : {:.2f} us".format(us.max()))
    print("Mean    : {:.2f} us".format(us.mean()))
    print("Median  : {:.2f} us".format(np.median(us)))
    print("Std dev : {:.2f} us".format(us.std()))


def plot_histogram(us):
    fig, ax = plt.subplots(figsize=(8, 5))
    ax.hist(us, bins=60, color="#1f4e79", edgecolor="white", linewidth=0.4)

    mean_v = us.mean()
    med_v = np.median(us)
    ax.axvline(mean_v, color="#c00000", linestyle="--", linewidth=1.8,
               label="Mean = {:.2f} us".format(mean_v))
    ax.axvline(med_v, color="#2e7d32", linestyle=":", linewidth=1.8,
               label="Median = {:.2f} us".format(med_v))

    ax.set_xlabel("Bridge transfer latency (µs)", fontsize=12)
    ax.set_ylabel("Number of frames", fontsize=12)
    ax.set_title("Host-to-FPGA Bridge Transfer Latency\n"
                 "(N = {} frames)".format(us.size),
                 fontsize=13, fontweight="bold")
    ax.legend(fontsize=10)
    ax.grid(axis="y", alpha=0.3)

    # Annotation explaining the multi-modal shape
    ax.text(0.98, 0.70,
            "Min {:.1f}  Max {:.1f}\nMean {:.1f}  SD {:.1f}".format(
                us.min(), us.max(), us.mean(), us.std()),
            transform=ax.transAxes, ha="right", va="top", fontsize=9,
            bbox=dict(boxstyle="round", fc="white", ec="gray", alpha=0.8))

    fig.tight_layout()
    fig.savefig("bridge_latency_hist.png", dpi=300, bbox_inches="tight")
    print("[saved] bridge_latency_hist.png")
    plt.close(fig)


def plot_box(us):
    fig, ax = plt.subplots(figsize=(7, 3.2))
    ax.boxplot(us, vert=False, widths=0.6, showfliers=True,
               flierprops=dict(marker="o", markersize=3,
                               markerfacecolor="#c00000", alpha=0.4),
               boxprops=dict(color="#1f4e79"),
               medianprops=dict(color="#c00000", linewidth=2))
    ax.set_xlabel("Bridge transfer latency (µs)", fontsize=12)
    ax.set_yticks([])
    ax.set_title("Host-to-FPGA Bridge Transfer Latency "
                 "(N = {} frames)".format(us.size),
                 fontsize=12, fontweight="bold")
    ax.grid(axis="x", alpha=0.3)
    fig.tight_layout()
    fig.savefig("bridge_latency_box.png", dpi=300, bbox_inches="tight")
    print("[saved] bridge_latency_box.png")
    plt.close(fig)


def main():
    us = load_latencies(LOGFILE)
    print_stats(us)
    plot_histogram(us)
    plot_box(us)
    print("\nDone. Two PNG files were created in the current folder.")


if __name__ == "__main__":
    main()
