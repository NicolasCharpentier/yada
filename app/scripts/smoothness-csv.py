#!/usr/bin/env python3
"""Reads a YADA_SMOOTHNESS_CSV file and sums up each theme on one line.
Columns: theme, index, phase, age, rest, resume, clock, presentation, 8 stages, GPU start, GPU end, text."""
import csv, sys
T = float(sys.argv[2]) if len(sys.argv) > 2 else 1 / 60
themes = {}
for l in csv.reader(open(sys.argv[1])):
    themes.setdefault(l[0], []).append([float(x) for x in l[1:]])
q = lambda v, p: sorted(v)[min(len(v) - 1, int(p * len(v)))] * 1e3 if v else 0
print("theme     frames    fps   p50   p95   p99    max  missed           jerk p95/p99/max     clock→screen p50   GPU p95/max  encoding p99/max")
for name, im in themes.items():
    d, jerk, missed, late = [], [], 0, []
    i = 0
    while i < len(im):
        j, pause = i + 1, False
        while j < len(im) and im[j][6] <= 0:
            pause |= not im[j][3]
            j += 1
        if j < len(im) and im[i][6] > 0 and im[i][3] and not pause:
            x = im[j][6] - im[i][6]
            d.append(x)
            jerk.append(abs(im[j][5] - im[i][5] - x))
            step = max(1, round(x / T))
            missed += step - 1
            if step > 1: late.append(f"phase {im[j][1]:.0f} at {im[j][2]:.2f} s: {x*1e3:.0f} ms (text {im[j][17]*1e3:.0f}, GPU {(im[j][16]-im[j][15])*1e3:.0f})")
        i = j
    ok = [x for x in im if x[6] > 0 and x[14] > 0]
    lat, gpu, enc = [x[6] - x[5] for x in ok], [x[16] - x[15] for x in ok], [x[14] - x[13] for x in ok]
    tot = len(d) + missed
    print(f"{name:9} {len(d):6} {len(d)/sum(d):6.1f} {q(d,.5):5.1f} {q(d,.95):5.1f} {q(d,.99):5.1f} {q(d,1):6.1f}  {missed:3}/{tot} {100*missed/tot:5.2f} %  {q(jerk,.95):5.2f} {q(jerk,.99):6.2f} {q(jerk,1):6.2f}   {q(lat,.5):9.1f}        {q(gpu,.95):5.1f} {q(gpu,1):5.1f}   {q(enc,.99):6.1f} {q(enc,1):5.1f}")
    if "-v" in sys.argv: print("   ", "\n    ".join(late))
