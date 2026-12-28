"""How far apart the two apps were, while both played."""
import bisect, sys
def read(f):
    out = []
    for line in open(f, encoding="utf-8", errors="replace"):
        p = line.split()
        if len(p) == 5 and p[1] == "POS":
            out.append((int(p[0]), float(p[2]), p[3] == "1", float(p[4])))
    return out
h, g = read(sys.argv[1] + "/host.log"), read(sys.argv[1] + "/guest.log")
ts = [x[0] for x in g]
ds, start = [], None
for i, (t, p, on, _) in enumerate(h):
    j = bisect.bisect(ts, t)
    if not on or j == 0 or j >= len(g):
        continue
    a, b = g[j - 1], g[j]
    if not (a[2] and b[2]) or b[0] - a[0] > 600 or b[1] < a[1]:
        continue
    gp = a[1] + (b[1] - a[1]) * (t - a[0]) / max(1, b[0] - a[0])
    ds.append((t, gp - p))
if not ds:
    sys.exit("no samples with both playing")
v = sorted(abs(d) for _, d in ds)
print(f"both playing in {len(v)} samples; apart: median {v[len(v)//2]:.2f} s, 95% {v[int(len(v)*.95)]:.2f} s, worst {v[-1]:.2f} s")
last = None
for t, d in ds:
    if last is None or t - last >= 5000:
        print(f"  {(t - ds[0][0]) / 1000:6.1f} s  guest {d:+.2f}")
        last = t
for name, r in (("host", h), ("guest", g)):
    prev = False
    for t, p, on, _ in r:
        if on != prev:
            print(f"{name} {'plays' if on else 'stops'} at {p:.2f} ({t})")
        prev = on
