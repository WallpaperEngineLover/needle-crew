# The flights of mp_throwtest.gd, guest against host: python3 throw_paths.py <folder with path_host.txt and path_guest.txt>
#  off:   distance of the guest's hay from the host's path, cm
#  uneven: how much faster or slower than real time it goes along that path, over 50 ms (0 % = even)
#  stood / leapt: share of the flight at under a fifth or over twice the speed
import collections, sys

def paths(f):
    out = collections.defaultdict(list)
    for l in open(f):
        a = l.split()
        out[a[0]].append((int(a[1]) / 1e6, tuple(map(float, a[2:5]))))
    return out

def nearest(p, line, k):
    best = (1e9, 0, k)
    for i in range(max(0, k - 2), min(len(line) - 1, k + 25)):
        (t0, a), (t1, b) = line[i], line[i + 1]
        d = [y - x for x, y in zip(a, b)]
        n = sum(x * x for x in d)
        u = min(1, max(0, sum((q - x) * y for q, x, y in zip(p, a, d)) / n)) if n > 1e-9 else 0
        e = sum((q - x - u * y) ** 2 for q, x, y in zip(p, a, d)) ** .5
        if e < best[0]:
            best = (e, t0 + u * (t1 - t0), i)
    return best

host, guest = paths(sys.argv[1] + "/path_host.txt"), paths(sys.argv[1] + "/path_guest.txt")
off, rate, late, n = [], [], [], 0
for q in guest:
    h = host.get(q, [])
    stop = next((i for i, e in enumerate(h) if i > 5 and e[1][1] < 1.0), len(h))
    h = h[:stop]
    if len(h) < 20:
        continue
    n += 1
    k, seen = 0, []
    for t, p in guest[q]:
        if p[1] < 1.0 and len(seen) > 5:
            break
        e, at, k = nearest(p, h, k)
        if h[2][0] < at < h[-3][0]:
            off.append(e * 100)
            seen.append((t, at))
    if seen:
        late.append(seen[len(seen) // 2])
    j = 0
    for i in range(len(seen)):
        while seen[i][0] - seen[j][0] > 0.05:
            j += 1
        if j and seen[i][0] - seen[j - 1][0] < 0.09:
            rate.append((seen[i][1] - seen[j - 1][1]) / (seen[i][0] - seen[j - 1][0]))
off.sort()
un = sorted(abs(r - 1) * 100 for r in rate)
pc = lambda l, x: l[min(len(l) - 1, int(len(l) * x))]
print(f"{n} flights: off median {pc(off, .5):.1f} cm, 95 % under {pc(off, .95):.1f}, worst {off[-1]:.0f}; uneven median {pc(un, .5):.0f} %, "
      f"95 % under {pc(un, .95):.0f} %; stood {100 * sum(r < .2 for r in rate) / len(rate):.1f} %, leapt {100 * sum(r > 2 for r in rate) / len(rate):.1f} % of the time")
