# What passed: python3 check_results.py <folder of a test, or of an mp_suite.gd run> ...
# One line per test, "ok" or what is wrong. The rules are the pass marks in the tests' own headers.
import glob, os, re, sys

def text(d, name, role):
    f = os.path.join(d, "%s_%s.txt" % (name, role))
    return open(f, errors="replace").read() if os.path.exists(f) else ""

def ints(pattern, s):
    return [int(float(x)) for x in re.findall(pattern, s)]

def need(what, ok, wrong):
    if not ok:
        wrong.append(what)

def both(d, name):
    return text(d, name, "host"), text(d, name, "guest")

def pipe(d, bad):
    for t in both(d, "pipe"):
        last = {}
        for who, n, taps, water in re.findall(r"(pipe guest|pipe host|gone): pulper (\d) taps=(\d) water=([\d.]+)", t):
            last[who, n] = (taps, water)
        need("water", last.get(("pipe guest", "0")) == ("1", "1.00") and last.get(("pipe host", "1")) == ("1", "1.00")
             and last.get(("gone", "0")) == ("0", "0.00") and last.get(("gone", "1")) == ("1", "1.00"), bad)
        need("poles", "host poles 40, guest poles 40 of 40" in t, bad)

def line(d, bad):
    for t in both(d, "fly"):
        need("cut lines", "25 s later: cut=5 pipe=5 host=5 same_host=4 same_guest=0 lost=4" in t, bad)

def splice(d, bad):
    lists = [re.findall(r"(\w+): belts of .* worst ([\d.]+) m missing, \d+ buildings, list (\d+)", t) for t in both(d, "fly")]
    need("3 rounds", len(lists[0]) == 3 and lists[0] == lists[1], bad)
    need("nothing missing", all(float(x[1]) == 0 for l in lists for x in l), bad)

def buildlag(d, bad):
    h, g = both(d, "fly")
    want = re.search(r"before: (.*)", g)
    need("same pieces", want and all(l == want[1] for l in re.findall(r"(?:sync|list|guest has|host has): (.*)", h + g)), bad)

def kind(d, bad):
    for t in both(d, "fly"):
        need("only here", ints(r"(\d+) only here", t) == [0, 0], bad)

def board(d, bad):
    for t in both(d, "fly"):
        said = re.findall(r"\d (host|both|pen down|held|wiped|door [-\d]+): (\w+)", t)
        need("7 looks ok", len(said) >= 7 and all(x[1] == "ok" for x in said), bad)

def flow(d, bad):
    for t in both(d, "flow"):
        need("jumps", re.search(r"belts=8 .* jumps=0 back=0", t), bad)

def drone(d, bad):
    j = ints(r"jumps=(\d+)", text(d, "drone", "guest"))
    need("jumps %s" % j, len(j) == 4 and sum(j) <= 2, bad)

def itemfly(d, bad):
    g = text(d, "fly", "guest")
    s = ints(r"stands in mid-air ms median (\d+)", g)
    need("stands in the air %s ms" % s, s and s[0] <= 250, bad)
    need("falls", re.search(r"36 falls seen, [0-4] never down", g), bad)
    c = re.search(r"carried: \d+ frames, not seen in (\d+), .* worst ([\d.]+)", g)
    need("carried", c and int(c[1]) == 0 and float(c[2]) < 2.5, bad)

def lateitem(d, bad):
    for t in both(d, "fly"):
        need("20 bricks, twice", len(re.findall(r"late 10, others 10, listed 20", t)) == 2, bad)
    need("fast and hot", len(re.findall(r"in the yard true, checked all the way true, glows true", text(d, "fly", "host"))) == 2, bad)

def throw(d, bad):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    out = os.popen("python3 '%s/throw_paths.py' '%s'" % (os.path.dirname(os.path.abspath(__file__)), d)).read()
    m = re.search(r"(\d+) flights: off median ([\d.]+) cm.*uneven median (\d+) %.*stood ([\d.]+) %, leapt ([\d.]+) %", out)
    need("flights " + out.strip(), m and int(m[1]) == 100 and float(m[2]) < 2 and int(m[3]) < 15 and float(m[4]) < 4 and float(m[5]) < 2, bad)

def bucket(d, bad):
    h, g = (re.findall(r"after (\w+) (\d): stored=(\d+) shown='(\d+)", t) for t in both(d, "bucket"))
    need("8 loads", len(g) == 8, bad)
    n = [int(x[2]) for x in g]
    need("goes up", all(b > a or (b == a and x[0] == "straws") for a, b, x in zip(n, n[1:], g[1:])) and all(x[2] == x[3] for x in g), bad)

def vachay(d, bad):
    for t in both(d, "vachay"):
        for who in ("host", "guest"):
            need(who + " floor", who + " total: 100" in t, bad)
            need(who + " bucket", re.search(who + r' bucket: .*"bucket": 100', t), bad)
            need(who + " heap", re.search(who + r" heap: .*tufts=70 ", t), bad)
        need("full hatch", re.search(r"stored 8400 of 8400, 0 on the ground", t), bad)
    need("guest's 10 went in", "full hatch: took 10," in text(d, "vachay", "guest"), bad)

def share(d, bad):
    for t in both(d, "share"):
        need("lost hay", "lost: 40 straws on the ground" in t, bad)
    g = text(d, "share", "guest")
    need("aside", "took the one aimed at=true, the other one=false" in g, bad)
    need("wide", "wide: took it=true" in g, bad)
    need("wait", re.search(r"finds the bucket=true, it took 250", g), bad)
    need("slide", "short pause in order=true" in g and "stood until 100 ms" in g, bad)
    need("shaken", "threw=[false, false, false, true]" in g, bad)

def hosebelt(d, bad):
    need("host sold 560", "hay_sold=560.0" in text(d, "hosebelt", "host"), bad)
    for t in both(d, "hosebelt"):
        need("sold 1120, nothing loose", re.search(r"hay_sold=1120\.0 .*loose items=0 ", t), bad)

def hose(d, bad):
    h, g = both(d, "hose")
    for who in ("host", "guest"):
        a, b = (re.findall(r"%s(?: \w+)* done: (hay_sold=\S+ money=\S+)" % who, t) for t in (h, g))
        a, b = a[-1:], b[-1:]
        if a or b:
            need("%s: same sales" % who, a == b, bad)
    need("a round", re.search(r"all done: hay_sold=[1-9]", h + g), bad)

def stand(d, bad):
    for t in both(d, "stand"):
        n = {w: float(x) for w, x in re.findall(r"(\w+) after: own stand sold .* hay_sold=([\d.]+)", t)}
        # the host looks for the first 15 only when the wad may be in already
        need("sold 15, 25, 40: %s" % n, n.get("far") in (15, 25) and n.get("wad") == 25 and n.get("near") == 40, bad)

def fork(d, bad):
    for t in both(d, "fork"):
        need("to the end", re.search(r"host after", t), bad)
    # what a guest forks onto the belt is sold, on the belt, beside it or back in the pile afterwards: nothing is lost
    for who in ("guest_near", "guest_far"):
        def there(when):
            part = "".join(re.findall(r"guest %s %s: .*\n?" % (who, when), t))
            sold, lies = re.search(r"hay_sold=([\d.]+)", part), re.search(r"active=(\d+) .*tufts=\[(.*?)\]", part)
            rows = re.search(r"stand belt rows=\d+ strands=(\d+)", part)
            if not (sold and lies and rows):
                return None
            back = re.search(r"returned=(\d+)", part)
            return float(sold[1]) + (int(back[1]) if back else 0) + int(lies[1]) + int(rows[1]) + sum(int(x) for x in re.findall(r"\d+", lies[2]))
        load, a, b = re.search(r"guest %s: load (\d+)" % who, t), there("before"), there("after")
        need("%s: load %s, there before %s, after %s" % (who, load and load[1], a, b), load and a is not None and b is not None and abs(b - a - int(load[1])) <= 1, bad)

def pile(d, bad):
    h, g = (re.findall(r"(\w+) spot (\d): piles=(\d+) pile_strands=(\d+) loose=(\d+) \S+ total=(\d+)", t) for t in both(d, "pile"))
    need("6 rounds", len(h) == 24, bad)
    off = [(a[0], a[1], a[3], b[3]) for a, b in zip(h, g) if a[3] != b[3]]
    need("same piles %s" % off, len(h) == len(g) and not off, bad)

def magnet(d, bad):
    need("6 of 6, four times", len(re.findall(r"PULLED 6 of 6", text(d, "mag", "host"))) == 4, bad)

def drawer(d, bad):
    h, g = both(d, "drawer")
    need("stays out", len(re.findall(r"after take \+\d+s: banked=\[\]", h)) == 9 and "cards=0" in g, bad)
    need("put back", re.search(r"after put \+6s: banked=\[1\]", h) and re.search(r"after put \+6s: banked=\[1\]", g), bad)

def desync(d, bad):
    for t in both(d, "desync"):
        w = re.search(r"water: (.*)", t)
        need("water", w and set(re.findall(r"=([\d.]+)", w[1])) == {"1.00"}, bad)
        need("hay", "0 missing here, 0 more than 0.3 m off" in t, bad)
        need("settled", re.search(r"settled: (\d+) buildings here, \1 there, 0 of theirs missing", t), bad)
    need("same again", "same again=true" in "".join(both(d, "desync")), bad)
    for t in both(d, "desync"):
        need("a turned machine keeps its clock and needles", re.search(r"turned on its spot: .*clock 0\.50, .*needles \[\[\d+, 1\]\]", t), bad)


def resync(d, bad):
    need("5 worlds, 60 poles", re.search(r"pile: phase IN_WORLD, 5 worlds so far, 60 poles", text(d, "resync", "guest")), bad)

def guard(d, bad):
    need("held", re.search(r"held: phase IN_WORLD, 2 worlds so far, 60 poles", text(d, "resync", "guest")), bad)
    need("stranger gone", "later peers 0" in text(d, "resync", "host"), bad)

def leave(d, bad):
    h, g = both(d, "fly")
    need("caps", "cap in the session: 1000000" in g and "cap after leaving: 333" in g, bad)
    need("straw", "still loose after shutdown: 0" in g, bad)
    need("own yard", "own yard written on joining: true" in g, bad)
    need("bucket falls", re.search(r"3\.0 s after: x [\d.]+ y -?0\.\d", h), bad)
    m = re.search(r"rolled on ([\d.]+) m", h + g)
    need("rolls on", m and float(m[1]) < 0.3, bad)

def guest(d, bad):
    g = text(d, "fly", "guest")
    need("farmer", "in the ground in 0 of" in g, bad)
    need("settings", "after leaving: file has always_day true, pause_in_menu true" in g, bad)

RULES = {k: v for k, v in globals().items() if callable(v) and k not in ("text", "ints", "need", "both")}
RULES["line_splice"], RULES["resync_guard"], RULES["hose_host"], RULES["hose_guest"] = splice, guard, hose, hose

wrong = 0
for top in sys.argv[1:]:
    inner = [d for d in sorted(glob.glob(os.path.join(top, "*/")))]
    errors = sum(open(f, errors="replace").read().count("SCRIPT ERROR") for f in glob.glob(os.path.join(top, "log_*.txt")))
    if errors:
        print("%s: %d script errors" % (top, errors))
        wrong += 1
    if not inner:
        print("%s: nothing ran" % top)
        wrong += 1
    for d in inner:
        name = os.path.basename(d.rstrip("/"))
        bad = []
        for f in glob.glob(os.path.join(d, "*.txt")):
            need("TIMEOUT in " + os.path.basename(f), "TIMEOUT" not in open(f, errors="replace").read(), bad)
        need("both sides got to the end", len(glob.glob(os.path.join(d, "over_*.txt"))) == 2, bad)
        if name in RULES:
            RULES[name](d, bad)
        else:
            bad.append("no rule")
        print("%-14s %s" % (name, "ok" if not bad else "WRONG: " + "; ".join(dict.fromkeys(bad))))
        wrong += bool(bad)
sys.exit(1 if wrong else 0)
