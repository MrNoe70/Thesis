#!/usr/bin/env python3
"""
============================================================================
Confusion Matrix Plotter for FPGA Modbus/TCP IDS Results
============================================================================
Purpose : Generate publication-quality confusion matrix figures from the
          mixed-traffic experiment results (FPGA HW IDS vs SW ground truth).
          Produces two PNGs at 300 dpi suitable for the thesis:
            1. Binary  (Normal vs Attack)
            2. 3-class (Normal / FC Injection / CMD Injection)

Author  : Noe S Setenta Jr
Usage   : python plot_confusion_matrix.py
Requires: pip install matplotlib numpy
============================================================================
"""

import numpy as np
import matplotlib.pyplot as plt
from matplotlib.colors import LinearSegmentedColormap

# ===========================================================================
# EDIT THESE VALUES to match your latest experiment run
# ===========================================================================

# --- Binary confusion matrix (SW ground truth vs FPGA HW verdict) ---
TP = 5941  # SW=attack, HW=attack
TN = 4059  # SW=normal, HW=normal
FP = 0     # SW=normal, HW=attack
FN = 0     # SW=attack, HW=normal

# --- Per-type agreement (among packets both label as attack) ---
FC_CORRECT  = 3983  # SW=FC_INJ,  HW=FC_INJ
CMD_CORRECT = 1958  # SW=CMD_INJ, HW=CMD_INJ
FC_AS_CMD   = 0     # SW=FC_INJ,  HW=CMD_INJ
CMD_AS_FC   = 0     # SW=CMD_INJ, HW=FC_INJ

# Normal count (for the 3-class matrix diagonal) = TN
NORMAL_CORRECT = TN

OUT_DIR = "."  # where to save the PNGs

# Blue colormap (white -> deep blue) for a clean academic look
_blue = LinearSegmentedColormap.from_list("ids_blue", ["#ffffff", "#1f4e79"])


def annotated_matrix(matrix, row_labels, col_labels, title, fname,
                     row_axis="Software Ground Truth",
                     col_axis="FPGA Hardware Verdict"):
    """Render one confusion matrix with counts + per-cell percentage."""
    matrix = np.array(matrix, dtype=float)
    total = matrix.sum()
    n = matrix.shape[0]

    fig, ax = plt.subplots(figsize=(6.2, 5.4))
    im = ax.imshow(matrix, cmap=_blue, vmin=0, vmax=matrix.max())

    # Ticks / labels
    ax.set_xticks(np.arange(n))
    ax.set_yticks(np.arange(n))
    ax.set_xticklabels(col_labels, fontsize=11)
    ax.set_yticklabels(row_labels, fontsize=11, rotation=90, va="center")
    ax.set_xlabel(col_axis, fontsize=12, fontweight="bold", labelpad=10)
    ax.set_ylabel(row_axis, fontsize=12, fontweight="bold", labelpad=10)
    ax.xaxis.set_label_position("top")
    ax.xaxis.tick_top()

    # Cell annotations: count on top, percentage below
    thresh = matrix.max() / 2.0
    for i in range(n):
        for j in range(n):
            val = int(matrix[i, j])
            pct = 100.0 * matrix[i, j] / total if total else 0.0
            color = "white" if matrix[i, j] > thresh else "#1a1a1a"
            ax.text(j, i - 0.10, f"{val}", ha="center", va="center",
                    color=color, fontsize=16, fontweight="bold")
            ax.text(j, i + 0.18, f"{pct:.1f}%", ha="center", va="center",
                    color=color, fontsize=10)

    # Gridlines between cells
    ax.set_xticks(np.arange(-0.5, n, 1), minor=True)
    ax.set_yticks(np.arange(-0.5, n, 1), minor=True)
    ax.grid(which="minor", color="white", linewidth=2)
    ax.tick_params(which="minor", length=0)

    cbar = fig.colorbar(im, ax=ax, fraction=0.046, pad=0.04)
    cbar.set_label("Packet count", fontsize=10)

    ax.set_title(title, fontsize=13, fontweight="bold", pad=28)
    fig.tight_layout()
    fig.savefig(f"{OUT_DIR}/{fname}", dpi=300, bbox_inches="tight")
    print(f"[saved] {OUT_DIR}/{fname}")
    plt.close(fig)


def main():
    total = TP + TN + FP + FN
    acc = 100.0 * (TP + TN) / total if total else 0.0
    print(f"Total packets analyzed : {total}")
    print(f"Accuracy               : {acc:.2f}%")

    # ----- Figure 1: Binary (Normal vs Attack) -----
    #            HW Normal   HW Attack
    # SW Normal     TN          FP
    # SW Attack     FN          TP
    binary = [[TN, FP],
              [FN, TP]]
    annotated_matrix(
        binary,
        row_labels=["Normal", "Attack"],
        col_labels=["Normal", "Attack"],
        title="Confusion Matrix: FPGA IDS vs Ground Truth\n"
              f"(N = {total}, Accuracy = {acc:.2f}%)",
        fname="confusion_matrix_binary.png",
    )

    # ----- Figure 2: 3-class (Normal / FC Injection / CMD Injection) -----
    #              HW Normal  HW FC    HW CMD
    # SW Normal      TN        0        0
    # SW FC          0      FC_CORRECT FC_AS_CMD
    # SW CMD         0      CMD_AS_FC  CMD_CORRECT
    three = [[NORMAL_CORRECT, 0,          0],
             [0,              FC_CORRECT,  FC_AS_CMD],
             [0,              CMD_AS_FC,   CMD_CORRECT]]
    annotated_matrix(
        three,
        row_labels=["Normal", "FC Injection", "CMD Injection"],
        col_labels=["Normal", "FC Injection", "CMD Injection"],
        title="Per-Type Confusion Matrix: FPGA IDS vs Ground Truth\n"
              f"(N = {total})",
        fname="confusion_matrix_3class.png",
    )

    print("\nDone. Two PNG files were created in the current folder.")


if __name__ == "__main__":
    main()
