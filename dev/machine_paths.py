# The machine parts of mp_machinetest.gd, guest against host: python3 machine_paths.py <folder with parts_host.bin and parts_guest.bin>
#  behind: how long ago the host's part was where the guest shows it, by the guest's own reckoning, ms
#  off:    distance of the shown part from where the host's was at that moment, cm, while it moves
#  stood / leapt: per 100 s of a moving part, how often it stopped for 50 ms or more though the host's went on,
#          and moved on by 3 cm or more at over 2.5 times the host's quickest pace around then
import sys
import numpy as np

def load(f):
    a = np.fromfile(f, "<f4").reshape(-1, 9)
    return {int(i): a[a[:, 0] == i] for i in np.unique(a[:, 0])}

def at(h, t):
    return np.column_stack([np.interp(t, h[:, 1], h[:, c]) for c in range(3, 9)])

host, guest = load(sys.argv[1] + "/parts_host.bin"), load(sys.argv[1] + "/parts_guest.bin")
behind, off, turn, secs, stood, leapt, n = [], [], [], 0.0, 0, 0, 0
for i, g in guest.items():
    h = host.get(i)
    if h is None or len(h) < 50 or len(g) < 50:
        continue
    g = g[(g[:, 1] > h[0, 1] + 1500) & (g[:, 1] < h[-1, 1])]
    hp = h[:, 3:6]
    # the 1st axis' tip as well: a part that only turns
    grid = np.arange(h[0, 1], h[-1, 1], 25.0)
    path = at(h, grid)
    pace = np.linalg.norm(np.diff(path[:, :3] + 0.3 * path[:, 3:], axis=0), axis=1) / 0.025
    if pace.max(initial=0) < 0.05:
        continue
    n += 1
    ok = ~np.isnan(g[:, 2])
    if ok.mean() < 0.02:
        continue
    shown = np.where(ok, g[:, 2], g[:, 1] - 250)
    k = np.clip(((shown - grid[0]) / 25).astype(int), 0, len(pace) - 1)
    wide = np.max([np.roll(pace, s) for s in range(-6, 7)], axis=0)
    close = np.min([np.roll(pace, s) for s in range(-3, 4)], axis=0)
    # a part the guest moves by a clip of its own has no time of the host's
    sel = (pace[k] > 0.05) & ok
    behind += list((g[:, 1] - shown)[sel])
    d = at(h, shown)
    off += list(np.linalg.norm(g[:, 3:6] - d[:, :3], axis=1)[sel] * 100)
    turn += list(np.degrees(2 * np.arcsin(np.clip(np.linalg.norm(g[:, 6:9] - d[:, 3:], axis=1) / 2, 0, 1)))[sel])
    tip = g[:, 3:6] + 0.3 * g[:, 6:9]
    dt = np.maximum(np.diff(g[:, 1]), 0.5) / 1000
    step = np.linalg.norm(np.diff(tip, axis=0), axis=1)
    both = sel[1:] & sel[:-1]
    secs += dt[both].sum()
    leapt += int(((step > 0.03) & (step / dt > 2.5 * np.maximum(wide[k[1:]], 0.1)) & (dt < 0.05) & both).sum())
    still = 0.0
    for s, t, c, b in zip(step, dt, close[k[1:]], both):
        if b and s < 1e-4 and c > 0.1:
            still += t
        else:
            stood += still >= 0.05
            still = 0.0
pc = lambda a: "median %.1f, 95 %% under %.1f, worst %.0f" % (np.median(a), np.percentile(a, 95), max(a)) if len(a) else "none"
print("%d moving parts, %.0f s of motion; behind %s ms; off %s cm; turned off %s deg; per 100 s: stood %.1f, leapt %.1f" % (
    n, secs, pc(behind), pc(off), pc(turn), stood / max(secs, 1) * 100, leapt / max(secs, 1) * 100))
