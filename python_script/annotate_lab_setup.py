#!/usr/bin/env python3
"""
Annotate the laboratory test-setup photograph for Appendix G.
Draws numbered markers with leader lines on each component and a legend panel.
Output: Annotated_photograph_of_the_complete_laboratory_test_setup_annotated.png
"""
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.patches as mpatches
from matplotlib.lines import Line2D
from PIL import Image
import os

SRC = ("C:/Users/Admin/Desktop/Thesis3/paper/appendices/appendix/"
       "Annotated_photograph_of_the_complete_laboratory_test_setup.jpg")
OUT = ("C:/Users/Admin/Desktop/Thesis3/paper/appendices/appendix/"
       "lab_setup_annotated.png")

img = Image.open(SRC)
W, H = img.size  # 4100 x 2340

# (number, label, target_x, target_y, label_x, label_y) in pixel coords.
# label position is where the numbered circle sits; arrow points to target.
items = [
    (1, "DE1-SoC FPGA board",            1980, 1330, 1980,  900),
    (2, "TP-Link TL-SG105E managed switch", 2520, 1360, 2880, 1000),
    (3, "SCADA master workstation",       820,  640,  820,  280),
    (4, "PLC slave workstation",         3380,  620, 3380,  280),
    (5, "Ethernet patch cables",         1850, 2060, 1300, 2180),
    (6, "USB-UART console cable",        1640, 1060, 1150, 1300),
]

fig, ax = plt.subplots(figsize=(W/300, H/300), dpi=300)
ax.imshow(img)
ax.set_xlim(0, W); ax.set_ylim(H, 0)
ax.axis("off")

circle_r = 70  # marker radius in px
for n, label, tx, ty, lx, ly in items:
    # leader line from circle to target
    ax.annotate("", xy=(tx, ty), xytext=(lx, ly),
                arrowprops=dict(arrowstyle="-|>", color="yellow",
                                lw=3, shrinkA=circle_r/3, shrinkB=2))
    # numbered circle
    ax.add_patch(mpatches.Circle((lx, ly), circle_r, facecolor="yellow",
                                 edgecolor="black", lw=2.5, zorder=5))
    ax.text(lx, ly, str(n), ha="center", va="center",
            fontsize=20, fontweight="bold", color="black", zorder=6)

# legend panel (built from numbered handles)
handles = [Line2D([0], [0], marker="o", color="none",
                  markerfacecolor="yellow", markeredgecolor="black",
                  markersize=16, label=f"{n}.  {label}")
           for (n, label, *_rest) in items]
leg = ax.legend(handles=handles, loc="lower right",
                fontsize=13, framealpha=0.9, borderpad=1.0,
                handletextpad=0.6, labelspacing=0.7,
                title="Legend", title_fontsize=14)
leg.get_frame().set_edgecolor("black")

fig.tight_layout(pad=0)
fig.savefig(OUT, dpi=300, bbox_inches="tight", pad_inches=0)
print("[saved]", OUT, "size:", os.path.getsize(OUT), "bytes")
