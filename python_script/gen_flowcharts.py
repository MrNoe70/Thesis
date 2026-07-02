#!/usr/bin/env python3
"""
Regenerate the four Appendix-E execution flowcharts (E.1-E.4) in a single
consistent matplotlib style that mimics the original draw.io palette.

  E.1 normal_traffic_flowchart.png   (all 11 whitelisted FCs)
  E.2 fc_inject_flowchart.png
  E.3 cmd_inject_flowchart.png
  E.4 mixed_traffic_flowchart.png

Boxes auto-size to their number of text lines so long content never overflows.
"""
import os
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, Ellipse, Polygon, FancyArrowPatch

# draw.io default palette (fill, stroke, text)
BLUE   = ("#dae8fc", "#6c8ebf", "#1f4e79")
GREEN  = ("#d5e8d4", "#82b366", "#2d5a2d")
PURPLE = ("#e1d5e7", "#9673a6", "#4a2d5a")
ORANGE = ("#ffe6cc", "#d79b00", "#7a4f00")
RED    = ("#f8cecc", "#b85450", "#7a2a27")
BEIGE  = ("#f5f5f0", "#999999", "#444444")

OUT_DIR = os.path.abspath(os.path.join(
    os.path.dirname(__file__), "..", "paper", "appendices", "appendix_E"))

ARROW = "#333333"


def new_axes():
    fig, ax = plt.subplots(dpi=150)
    ax.set_xlim(0, 1)
    ax.axis("off")
    ax.set_aspect("equal")
    return fig, ax


def box_height(n_sub):
    """Height for a process box given its subtitle-line count."""
    return 0.034 + 0.021 * (1 + max(n_sub, 0))


def draw_box(ax, cx, cy, title, sub, colors, w=0.44, title_fs=10):
    fill, stroke, tcol = colors
    h = box_height(len(sub))
    ax.add_patch(FancyBboxPatch(
        (cx - w / 2, cy - h / 2), w, h,
        boxstyle="round,pad=0.004,rounding_size=0.010",
        linewidth=1.4, edgecolor=stroke, facecolor=fill, zorder=2))
    if sub:
        ax.text(cx, cy + h / 2 - 0.020, title, ha="center", va="center",
                fontsize=title_fs, fontweight="bold", color=tcol, zorder=3)
        for j, line in enumerate(sub):
            ax.text(cx, cy + h / 2 - 0.043 - j * 0.0185, line,
                    ha="center", va="center", fontsize=7.5,
                    color="#555555", zorder=3)
    else:
        ax.text(cx, cy, title, ha="center", va="center",
                fontsize=10.5, fontweight="bold", color=tcol, zorder=3)
    return h


def draw_terminal(ax, cx, cy, text, w=0.18, h=0.052):
    fill, stroke, tcol = GREEN
    ax.add_patch(Ellipse((cx, cy), w, h, linewidth=1.4,
                         edgecolor=stroke, facecolor=fill, zorder=2))
    ax.text(cx, cy, text, ha="center", va="center",
            fontsize=10.5, fontweight="bold", color=tcol, zorder=3)


def draw_diamond(ax, cx, cy, title, sub, w=0.32, h=0.11):
    fill, stroke, tcol = PURPLE
    pts = [(cx, cy + h / 2), (cx + w / 2, cy), (cx, cy - h / 2), (cx - w / 2, cy)]
    ax.add_patch(Polygon(pts, closed=True, linewidth=1.4,
                        edgecolor=stroke, facecolor=fill, zorder=2))
    ax.text(cx, cy + 0.012, title, ha="center", va="center",
            fontsize=10, fontweight="bold", color=tcol, zorder=3)
    ax.text(cx, cy - 0.014, sub, ha="center", va="center",
            fontsize=7.5, color="#5a4a6a", zorder=3)
    return h / 2


def arrow(ax, p1, p2, dashed=False):
    ax.add_patch(FancyArrowPatch(
        p1, p2, arrowstyle="-|>", mutation_scale=20, linewidth=1.8,
        color=ARROW, zorder=4, shrinkA=0, shrinkB=0,
        linestyle="--" if dashed else "-"))


def line(ax, p1, p2):
    ax.add_patch(FancyArrowPatch(
        p1, p2, arrowstyle="-", linewidth=1.8, color=ARROW, zorder=4,
        shrinkA=0, shrinkB=0, linestyle="--"))


# ===========================================================================
# Linear charts (E.1, E.2, E.3): START -> parse -> prompt -> decision ->
# body... -> sleep, with No->STOP and a dashed i++ feedback loop.
# ===========================================================================
def build_linear(filename, parse_sub, prompt_sub, body):
    """body: list of (title, sub_list, colors) drawn between decision and sleep."""
    fig, ax = new_axes()
    CX = 0.46
    GAP = 0.045
    DEC_HALF = 0.055

    # Assemble the vertical node list
    nodes = [("terminal", "START", None, None)]
    nodes.append(("process", "Parse CLI args", parse_sub, BLUE))
    nodes.append(("process", "Prompt operator", prompt_sub, BEIGE))
    nodes.append(("decision", "i <= N?", "FOR i = 1 to N", None))
    for (t, s, c) in body:
        nodes.append(("process", t, s, c))
    nodes.append(("process", "sleep(delay)", [], BEIGE))

    # Pre-compute heights and y-centres
    ys, hs = [], []
    y = 0.97
    for kind, title, sub, col in nodes:
        if kind == "terminal":
            h = 0.052
        elif kind == "decision":
            h = 0.11
        else:
            h = box_height(len(sub))
        ys.append(y - h / 2)
        hs.append(h)
        y = y - h - GAP

    dec_i = 3
    sleep_i = len(nodes) - 1

    # Draw nodes
    for i, (kind, title, sub, col) in enumerate(nodes):
        cy = ys[i]
        if kind == "terminal":
            draw_terminal(ax, CX, cy, title)
        elif kind == "decision":
            draw_diamond(ax, CX, cy, title, sub)
            draw_terminal(ax, 0.85, cy, "STOP")
            arrow(ax, (CX + 0.16, cy), (0.76, cy))
            ax.text(CX + 0.205, cy + 0.018, "No", fontsize=8.5, color=ARROW)
        else:
            draw_box(ax, CX, cy, title, sub, col)

    # Spine arrows (top edge to top edge), respecting diamond vertices
    def top_edge(i):
        if nodes[i][0] == "decision":
            return ys[i] + DEC_HALF
        return ys[i] + hs[i] / 2

    def bot_edge(i):
        if nodes[i][0] == "decision":
            return ys[i] - DEC_HALF
        if nodes[i][0] == "terminal":
            return ys[i] - 0.026
        return ys[i] - hs[i] / 2

    for i in range(len(nodes) - 1):
        arrow(ax, (CX, bot_edge(i)), (CX, top_edge(i + 1)))

    # "Yes" label below decision
    ax.text(CX + 0.02, ys[dec_i] - DEC_HALF - 0.012, "Yes",
            fontsize=8.5, color=ARROW)

    # Dashed i++ feedback loop: sleep -> left rail -> decision left vertex
    fx = 0.06
    sleep_cy = ys[sleep_i]
    dec_cy = ys[dec_i]
    line(ax, (CX - 0.22, sleep_cy), (fx, sleep_cy))
    line(ax, (fx, sleep_cy), (fx, dec_cy))
    arrow(ax, (fx, dec_cy), (CX - 0.16, dec_cy), dashed=True)
    ax.text(fx - 0.006, (sleep_cy + dec_cy) / 2, "i++", fontsize=8.5,
            color=ARROW, rotation=90, va="center", ha="right")

    # Finalise extent
    bottom = ys[-1] - hs[-1] / 2 - 0.03
    ax.set_ylim(bottom, 1.0)
    fig.set_size_inches(7.0, 7.0 * (1.0 - bottom))
    out = os.path.join(OUT_DIR, filename)
    fig.savefig(out, bbox_inches="tight", dpi=150, facecolor="white")
    plt.close(fig)
    print("wrote:", out)


# ===========================================================================
# E.4 mixed_traffic: two decisions + 3-way weighted branch
# ===========================================================================
def build_mixed(filename):
    fig, ax = new_axes()
    CX = 0.46
    DEC_HALF = 0.055
    WD_HALF = 0.055

    y_start = 0.975
    y_parse = 0.870
    y_seed  = 0.760
    y_promp = 0.650
    y_dec   = 0.520
    y_wd    = 0.380
    y_brch  = 0.245
    y_build = 0.115
    y_send  = 0.000
    y_sleep = -0.110

    draw_terminal(ax, CX, y_start, "START")
    h_parse = draw_box(ax, CX, y_parse, "Parse CLI args",
                       ["-n, -d, --ratio, --seed, --iface"], BLUE)
    h_seed = draw_box(ax, CX, y_seed, "Seed PRNG",
                      ["Fixed seed or random seed"], BEIGE)
    h_promp = draw_box(ax, CX, y_promp, "Prompt operator",
                       ["Launch HPS bridge (mixed mode)"], BEIGE)
    draw_diamond(ax, CX, y_dec, "i <= N?", "FOR i = 1 to N")

    # No -> Print summary -> STOP (right side)
    draw_box(ax, 0.83, y_dec, "Print summary", ["Counts per class"], BEIGE, w=0.26)
    draw_terminal(ax, 0.83, y_dec - 0.105, "STOP")
    arrow(ax, (CX + 0.16, y_dec), (0.70, y_dec))
    ax.text(CX + 0.20, y_dec + 0.018, "No", fontsize=8.5, color=ARROW)
    arrow(ax, (0.83, y_dec - box_height(1) / 2), (0.83, y_dec - 0.105 + 0.026))

    # Yes -> weighted draw diamond
    draw_diamond(ax, CX, y_wd, "Weighted draw", "Normal / FC / CMD", w=0.34, h=0.11)
    ax.text(CX + 0.02, y_dec - DEC_HALF - 0.012, "Yes", fontsize=8.5, color=ARROW)
    arrow(ax, (CX, y_dec - DEC_HALF), (CX, y_wd + WD_HALF))

    # Three branch boxes
    xL, xM, xR = 0.19, 0.47, 0.81
    draw_box(ax, xL, y_brch, "Read or write",
             ["addr 0x0000-0x00FF"], GREEN, w=0.25, title_fs=9)
    draw_box(ax, xM, y_brch, "Random invalid FC",
             ["from invalid FC pool"], ORANGE, w=0.25, title_fs=9)
    draw_box(ax, xR, y_brch, "Unauth. address",
             ["or overflow write"], RED, w=0.25, title_fs=9)

    # weighted-draw exits
    arrow(ax, (CX - 0.17, y_wd), (xL, y_brch + box_height(1) / 2))
    arrow(ax, (CX, y_wd - WD_HALF), (xM, y_brch + box_height(1) / 2))
    arrow(ax, (CX + 0.17, y_wd), (xR, y_brch + box_height(1) / 2))
    ax.text(0.27, y_wd + 0.012, "Normal 60%", fontsize=7.5, color=ARROW, ha="center")
    ax.text(CX + 0.06, (y_wd + y_brch) / 2 + 0.01, "FC 20%", fontsize=7.5, color=ARROW)
    ax.text(0.66, y_wd + 0.012, "CMD 20%", fontsize=7.5, color=ARROW, ha="center")

    # Converge to build box
    h_build = draw_box(ax, CX, y_build, "Build Ether / IP / TCP / Raw",
                       ["MBAP + PDU for selected class"], BLUE)
    bt = y_build + h_build / 2
    arrow(ax, (xL, y_brch - box_height(1) / 2), (CX - 0.10, bt))
    arrow(ax, (xM, y_brch - box_height(1) / 2), (CX, bt))
    arrow(ax, (xR, y_brch - box_height(1) / 2), (CX + 0.10, bt))

    h_send = draw_box(ax, CX, y_send, "sendp(packet, iface)",
                      ["Transmit over network interface"], RED)
    h_sleep = draw_box(ax, CX, y_sleep, "sleep(delay)", [], BEIGE)

    arrow(ax, (CX, y_build - h_build / 2), (CX, y_send + h_send / 2))
    arrow(ax, (CX, y_send - h_send / 2), (CX, y_sleep + h_sleep / 2))

    # i++ feedback loop
    fx = 0.04
    line(ax, (CX - 0.22, y_sleep), (fx, y_sleep))
    line(ax, (fx, y_sleep), (fx, y_dec))
    arrow(ax, (fx, y_dec), (CX - 0.16, y_dec), dashed=True)
    ax.text(fx - 0.006, (y_sleep + y_dec) / 2 + 0.10, "i++", fontsize=8.5,
            color=ARROW, rotation=90, va="center", ha="right")

    bottom = y_sleep - h_sleep / 2 - 0.03
    ax.set_ylim(bottom, 1.0)
    fig.set_size_inches(7.2, 7.2 * (1.0 - bottom))
    out = os.path.join(OUT_DIR, filename)
    fig.savefig(out, bbox_inches="tight", dpi=150, facecolor="white")
    plt.close(fig)
    print("wrote:", out)


# ===========================================================================
if __name__ == "__main__":
    # E.1 normal_traffic
    build_linear(
        "normal_traffic_flowchart.png",
        parse_sub=["--num-packets, --delay, --target-ip"],
        prompt_sub=["Launch HPS bridge (mode 0), press Enter"],
        body=[
            ("Select operation type",
             ["OPERATIONS[i mod 11]",
              "FC 01, 02, 03, 04, 05, 06,",
              "07, 08, 0F, 10, 18"], BLUE),
            ("Set address within whitelist",
             ["addr in 0x0000-0x00FF (authorized range)"], GREEN),
            ("Build Ether / IP / TCP layers",
             ["sport=50000, dport=502"], BLUE),
            ("Build MBAP + PDU",
             ["Valid FC + authorized address + quantity"], BLUE),
            ("sendp(Ether/IP/TCP/Raw)",
             ["Transmit over network interface"], GREEN),
        ])

    # E.2 fc_inject
    build_linear(
        "fc_inject_flowchart.png",
        parse_sub=["--num-attacks, --delay, --fc"],
        prompt_sub=["Launch HPS bridge, press Enter"],
        body=[
            ("Select FC from pool",
             ["INVALID_FCS[i mod 6]",
              "0x99, 0xAB, 0xFF,",
              "0x20, 0x7F, 0x90"], BLUE),
            ("Build Ether / IP / TCP layers",
             ["sport=50000, dport=502"], BLUE),
            ("Build MBAP header",
             ["TxnID=1000+i, ProtoID=0, Len=6, UnitID=1"], BLUE),
            ("Build PDU",
             ["FC, addr=0x0000, qty=0x0001"], BLUE),
            ("sendp(Ether/IP/TCP/Raw)",
             ["Transmit over network interface"], ORANGE),
        ])

    # E.3 cmd_inject
    build_linear(
        "cmd_inject_flowchart.png",
        parse_sub=["--num-packets, --delay, --addr, --overflow"],
        prompt_sub=["Launch HPS bridge, press Enter"],
        body=[
            ("Select attack variant",
             ["ATTACKS[i mod 5]",
              "FC=05, addr=0x0200",
              "FC=06, addr=0xFFFF or 0x0150",
              "FC=05, addr=0x1000"], BLUE),
            ("FC=0F, addr=0x00F0, qty=32",
             ["Multi-coil overflow variant"], ORANGE),
            ("Build Ether / IP / TCP layers",
             ["sport=50000, dport=502"], BLUE),
            ("Build MBAP + PDU",
             ["Valid FC + unauthorized address or overflow qty"], BLUE),
            ("sendp(Ether/IP/TCP/Raw)",
             ["Transmit over network interface"], ORANGE),
        ])

    # E.4 mixed_traffic
    build_mixed("mixed_traffic_flowchart.png")
