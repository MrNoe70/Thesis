#!/usr/bin/env python3
"""
Regenerate appendix_E/normal_traffic_flowchart.png to reflect the updated
normal_traffic.py, which now exercises all eleven whitelisted function codes
(OPERATIONS[i mod 11]). Style mimics the original draw.io palette.
"""
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Ellipse, Polygon, FancyArrowPatch
import os

# draw.io default palette (fill, stroke)
BLUE   = ("#dae8fc", "#6c8ebf")
GREEN  = ("#d5e8d4", "#82b366")
PURPLE = ("#e1d5e7", "#9673a6")
BEIGE  = ("#f5f5f0", "#999999")

fig, ax = plt.subplots(figsize=(7.0, 9.6), dpi=150)
ax.set_xlim(0, 1)
ax.set_ylim(0, 1)
ax.axis("off")

CX = 0.46          # main column centre
BW = 0.42          # standard box width
BH = 0.058         # standard box height


def rbox(cx, cy, title, sub, colors, w=BW, h=BH):
    fill, stroke = colors
    ax.add_patch(FancyBboxPatch(
        (cx - w / 2, cy - h / 2), w, h,
        boxstyle="round,pad=0.006,rounding_size=0.012",
        linewidth=1.4, edgecolor=stroke, facecolor=fill, zorder=2))
    if sub:
        ax.text(cx, cy + h * 0.16, title, ha="center", va="center",
                fontsize=10.5, fontweight="bold", color="#222222", zorder=3)
        ax.text(cx, cy - h * 0.26, sub, ha="center", va="center",
                fontsize=7.8, color="#555555", zorder=3)
    else:
        ax.text(cx, cy, title, ha="center", va="center",
                fontsize=11, fontweight="bold", color="#1f4e79", zorder=3)


def terminal(cx, cy, text, w=0.20, h=0.052):
    fill, stroke = GREEN
    ax.add_patch(Ellipse((cx, cy), w, h, linewidth=1.4,
                          edgecolor=stroke, facecolor=fill, zorder=2))
    ax.text(cx, cy, text, ha="center", va="center",
            fontsize=11, fontweight="bold", color="#2d5a2d", zorder=3)


def diamond(cx, cy, title, sub, w=0.34, h=0.10):
    fill, stroke = PURPLE
    pts = [(cx, cy + h / 2), (cx + w / 2, cy), (cx, cy - h / 2), (cx - w / 2, cy)]
    ax.add_patch(Polygon(pts, closed=True, linewidth=1.4,
                         edgecolor=stroke, facecolor=fill, zorder=2))
    ax.text(cx, cy + h * 0.13, title, ha="center", va="center",
            fontsize=10.5, fontweight="bold", color="#4a2d5a", zorder=3)
    ax.text(cx, cy - h * 0.18, sub, ha="center", va="center",
            fontsize=7.8, color="#5a4a6a", zorder=3)


def arrow(x1, y1, x2, y2, dashed=False):
    ax.add_patch(FancyArrowPatch(
        (x1, y1), (x2, y2),
        arrowstyle="-|>", mutation_scale=14, linewidth=1.3,
        color="#555555", zorder=1,
        linestyle="--" if dashed else "-",
        shrinkA=0, shrinkB=0))


# ---- node y-centres ----
y_start = 0.965
y_parse = 0.880
y_promp = 0.795
y_dec   = 0.690
y_sel   = 0.565
y_addr  = 0.470
y_eth   = 0.380
y_pdu   = 0.290
y_send  = 0.200
y_sleep = 0.110
SEL_H   = 0.085

# ---- nodes ----
terminal(CX, y_start, "START")
rbox(CX, y_parse, "Parse CLI args",
     "--num-packets, --delay, --target-ip", BLUE)
rbox(CX, y_promp, "Prompt operator",
     "Launch HPS bridge (mode 0), press Enter", BEIGE)
diamond(CX, y_dec, "i <= N?", "FOR i = 1 to N")
terminal(0.83, y_dec, "STOP")
rbox(CX, y_sel, "Select operation type",
     "OPERATIONS[i mod 11]   (all 11 whitelisted FCs)\n"
     "FC01 02 03 04 05 06 07 08 0F 10 18", BLUE, h=SEL_H)
rbox(CX, y_addr, "Set address within whitelist",
     "addr in 0x0000-0x00FF (authorized range)", GREEN)
rbox(CX, y_eth, "Build Ether / IP / TCP layers",
     "sport=50000, dport=502", BLUE)
rbox(CX, y_pdu, "Build MBAP + PDU",
     "Valid FC + authorized address + quantity", BLUE)
rbox(CX, y_send, "sendp(Ether/IP/TCP/Raw)",
     "Transmit over network interface", GREEN)
rbox(CX, y_sleep, "sleep(delay)", "", BEIGE)

# ---- arrows down the spine ----
arrow(CX, y_start - 0.026, CX, y_parse + BH / 2)
arrow(CX, y_parse - BH / 2, CX, y_promp + BH / 2)
arrow(CX, y_promp - BH / 2, CX, y_dec + 0.05)
arrow(CX, y_dec - 0.05, CX, y_sel + SEL_H / 2)
arrow(CX, y_sel - SEL_H / 2, CX, y_addr + BH / 2)
arrow(CX, y_addr - BH / 2, CX, y_eth + BH / 2)
arrow(CX, y_eth - BH / 2, CX, y_pdu + BH / 2)
arrow(CX, y_pdu - BH / 2, CX, y_send + BH / 2)
arrow(CX, y_send - BH / 2, CX, y_sleep + BH / 2)

# Yes / No labels
ax.text(CX + 0.02, (y_dec + y_sel) / 2 + 0.02, "Yes",
        fontsize=8.5, color="#555555")
ax.text((CX + 0.17) / 1, y_dec + 0.018, "No",
        fontsize=8.5, color="#555555")

# No -> STOP
arrow(CX + 0.17, y_dec, 0.83 - 0.10, y_dec)

# i++ feedback loop (dashed, left side)
fx = 0.07
ax.add_patch(FancyArrowPatch(
    (CX - BW / 2, y_sleep), (fx, y_sleep),
    arrowstyle="-", linewidth=1.3, color="#555555",
    linestyle="--", shrinkA=0, shrinkB=0, zorder=1))
ax.add_patch(FancyArrowPatch(
    (fx, y_sleep), (fx, y_dec),
    arrowstyle="-", linewidth=1.3, color="#555555",
    linestyle="--", shrinkA=0, shrinkB=0, zorder=1))
arrow(fx, y_dec, CX - 0.17, y_dec, dashed=True)
ax.text(fx - 0.005, (y_sleep + y_dec) / 2, "i++", fontsize=8.5,
        color="#555555", rotation=90, va="center", ha="right")

out = os.path.join(os.path.dirname(__file__), "..", "paper",
                   "appendices", "appendix_E", "normal_traffic_flowchart.png")
out = os.path.abspath(out)
fig.savefig(out, bbox_inches="tight", dpi=150, facecolor="white")
print("wrote:", out)
