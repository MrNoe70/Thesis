#!/usr/bin/env python3
"""
Build the detection-latency pipeline figure for Chapter 4.
Shows where the hardware cycle counter starts (rx_eof, last byte) and stops
(alert_valid), and that the byte-streaming/bridge transfer is NOT counted.
Output: paper/images/detection_latency_pipeline.png
"""
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch

OUT = "C:/Users/Admin/Desktop/Thesis3/paper/images/detection_latency_pipeline.png"

fig, ax = plt.subplots(figsize=(11, 3.6), dpi=300)
ax.set_xlim(0, 11.4)
ax.set_ylim(0, 4.0)
ax.axis("off")

# box: (center_x, width, facecolor, edgecolor, text)
boxes = [
    (1.25, 1.9, "#e8e8e8", "#888888",
     "Frame bytes\nstream in\n(≈66 bytes,\none per cycle)"),
    (3.55, 1.7, "#cfe6cf", "#2e7d32",
     "Last byte\nenters pipeline\n(rx_eof)"),
    (5.7, 1.7, "#dbe5f1", "#1f4e79",
     "Parser\ncompletes\n(≈2 cycles)"),
    (8.0, 2.1, "#fff2cc", "#bf9000",
     "FSM decides\nIDLE → VALIDATE_FC\n→ (VALIDATE_ADDR)\n→ LOG_ALERT"),
    (10.35, 1.7, "#f4cccc", "#c00000",
     "Alarm raised\n(alert_valid)"),
]
yc, h = 2.0, 1.25
centers = []
for cx, w, fc, ec, txt in boxes:
    ax.add_patch(FancyBboxPatch((cx - w/2, yc - h/2), w, h,
                 boxstyle="round,pad=0.02,rounding_size=0.08",
                 facecolor=fc, edgecolor=ec, linewidth=1.6))
    ax.text(cx, yc, txt, ha="center", va="center", fontsize=8.5)
    centers.append((cx, w))

# arrows between boxes
for i in range(len(centers) - 1):
    x0 = centers[i][0] + centers[i][1]/2
    x1 = centers[i+1][0] - centers[i+1][1]/2
    ax.annotate("", xy=(x1, yc), xytext=(x0, yc),
                arrowprops=dict(arrowstyle="-|>", color="black", lw=1.6))

def span(x0, x1, y, text, color, above=True):
    tick = 0.12 if above else -0.12
    ax.plot([x0, x1], [y, y], color=color, lw=1.8)
    ax.plot([x0, x0], [y, y - tick], color=color, lw=1.8)
    ax.plot([x1, x1], [y, y - tick], color=color, lw=1.8)
    va = "bottom" if above else "top"
    ax.text((x0 + x1)/2, y + (0.10 if above else -0.10), text,
            ha="center", va=va, fontsize=9, color=color, fontweight="bold")

# counter span: rx_eof (start) -> alert_valid (stop), ABOVE
span(3.55, 10.35, yc + h/2 + 0.45,
     "Hardware cycle counter  (this measurement)\n"
     "5 cycles / 100 ns  (FC injection)   ·   6 cycles / 120 ns  (CMD injection)",
     "#1f4e79", above=True)

# bridge span: streaming, BELOW, NOT counted
span(0.30, 2.20, yc - h/2 - 0.45,
     "Bridge transfer  ≈ 57 µs\n(timed separately in software — NOT counted)",
     "#7f7f7f", above=False)

# START / STOP labels
ax.text(3.55, yc - h/2 - 0.18, "START", ha="center", va="top",
        fontsize=9, color="#2e7d32", fontweight="bold")
ax.text(10.35, yc - h/2 - 0.18, "STOP", ha="center", va="top",
        fontsize=9, color="#c00000", fontweight="bold")

fig.tight_layout(pad=0.3)
fig.savefig(OUT, dpi=300, bbox_inches="tight", pad_inches=0.05)
print("[saved]", OUT)
