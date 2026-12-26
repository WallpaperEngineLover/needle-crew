extends RefCounted
# How a guest's belt rows move between the host's words (issue #14).
#
# Before: each word said "this row is at s, going at v, with this much room", and the guest carried
# the row on by itself until the next word. The room is what the row had at the host's last step, so
# a row in a queue ran into it and stood, a late word left it standing past its window, and the next
# word made it jump.
# Now the guest shows the belts a little later than it hears of them, and so mostly knows where a
# row will be next: it goes there in a straight line from where it is drawn NOW. It never starts from
# the word's own spot, so a word can change a row's speed but not its place. Only when no later word is
# here yet the row is carried on by the host's speed and room, as before.
#
# No game classes in here: dev/belt_motion_sim.gd runs this file without the game.

const AIM_MS := 90.0        # go for the host's state this far ahead, when a word that late is here
const AIM_MIN_MS := 15.0
const GUESS_MS := 200.0     # no later word: carried on this far
const GRACE_MS := 150.0     # past the spot we went for, when the row goes on there (a late frame or word)
const SNAP_M := 1.0         # further off than this: put there at once
const BACK_M := 0.004       # ahead of a row that stands on the host by more than this: glides back

# ---- the clock the belts are shown by (host ms)
const RATE := 0.06          # it runs at most this much fast or slow: nobody sees 6 %, everybody sees a leap
const LEAP_MS := 1500.0     # further off than this: set at once (a join, a long freeze)
var off := INF              # our clock - the shown host clock
var leaps := 0


# once a frame: `want` = the offset it should have, `dt_ms` = the frame's length
func clock_step(want: float, dt_ms: float) -> void:
	if off == INF or absf(want - off) > LEAP_MS:
		if off != INF:
			leaps += 1
		off = want
		return
	var most := maxf(dt_ms, 0.0) * RATE
	off += clampf(want - off, -most, most)


func clock_reset() -> void:
	off = INF
	_gap = 0
	_gap_at = -100000


# How far behind the host to show the belts: how late words come, and long enough to have the next
# word or two of a belt here. The host says how long a belt can wait for its word (it sends less often
# when there is too much to send); the longest of the last seconds counts, so it does not go up and down.
const AHEAD_MS := 120.0
const BEHIND_MAX_MS := 900.0
const GAP_HOLD_MS := 8000
var _gap := 0
var _gap_at := -100000

func note_gap(ms: int, now: int) -> void:
	if ms >= _gap or now - _gap_at > GAP_HOLD_MS:
		_gap = clampi(ms, 0, 1000)
		_gap_at = now


# how long a near belt can go without a word at most, as the host said
func told_gap() -> float:
	return clampf(_gap, 50.0, 350.0)


func behind_ms(late: float) -> float:
	return clampf(late + maxf(AHEAD_MS, _gap * 1.4 + 50.0), AHEAD_MS, BEHIND_MAX_MS)


# ---- what the words that wait in the queue say
# belt number -> [first row number in "i", rows, first spot in "s", host ms of the state]
static func index_word(d: Dictionary) -> Dictionary:
	var out := {}
	if not (d.get("i") is PackedInt32Array and d.get("l") is PackedFloat32Array):
		return out
	var ints: PackedInt32Array = d["i"]
	var ls: PackedFloat32Array = d["l"]
	var host_ms := float(d.get("ms", 0))
	var a := 0
	var b := 0
	var e := 0
	while a + 4 <= ints.size() and e + 2 <= ls.size():
		var n := ints[a + 1]
		var nst := ints[a + 3]
		if n < 0 or nst < 0:
			break
		out[ints[a]] = [a + 4, n, b, host_ms - (ls[e] * 1000.0 if (ints[a + 2] & 4) != 0 else 0.0)]
		a += 4 + n + nst * 4
		b += n
		e += 2
	return out


# Where the host has the rows of belt `kid` next, seen from `now`. `queue`: [[due, word], ...] with
# word["ix"] = index_word(). `downs`: the belts after it, [[number, where it starts in this belt's s], ...],
# several belts on: a quick row is over a 1 m belt and onto the one after that between two words.
# Returns [host ms, spots, how much further each goes in GRACE_MS], both by place in `seqs`, NAN for a
# row no later word has; [] when no later word has the belt.
static func future(queue: Array, kid: int, seqs: PackedInt32Array, now: float, downs: Array) -> Array:
	var word: Dictionary = {}
	var e: Array = []
	for w in queue:
		var d: Dictionary = w[1]
		var c: Variant = (d["ix"] as Dictionary).get(kid) if d.has("ix") else null
		if c == null or float(c[3]) < now + AIM_MIN_MS:
			continue
		word = d
		e = c
		if float(c[3]) >= now + AIM_MS:
			break
	if e.is_empty():
		return []
	var ints: PackedInt32Array = word["i"]
	var ss: PackedFloat32Array = word["s"]
	var vs: PackedFloat32Array = word["v"]
	var rs: PackedFloat32Array = word["r"]
	var n := seqs.size()
	var spots := PackedFloat32Array()
	var more := PackedFloat32Array()
	spots.resize(n)
	more.resize(n)
	var a := int(e[0])
	var m := int(e[1])
	var b := int(e[2])
	if b + m > ss.size() or b + m > vs.size() or b + m > rs.size():
		return []
	var at := 0   # both lists are front first: the next row is nearly always the next one there
	for j in n:
		var q := seqs[j]
		var f := -1
		if at < m and ints[a + at] == q:
			f = at
		else:
			for k in m:
				if ints[a + k] == q:
					f = k
					break
		if f >= 0:
			at = f + 1
			spots[j] = ss[b + f]
			more[j] = minf(maxf(vs[b + f], 0.0) * GRACE_MS * 0.001, maxf(rs[b + f], 0.0))
			continue
		spots[j] = NAN
		more[j] = 0.0
		# gone over the end by then: on a belt after this one. That one's news can be in another word (each
		# belt has its own turn when there is too much to send): all that wait are looked through, and the
		# one nearest in time to ours is taken
		var best := INF
		for w in queue:
			var ixv: Variant = (w[1] as Dictionary).get("ix")
			if ixv == null:
				continue
			for dn in downs:
				var c: Variant = (ixv as Dictionary).get(dn[0])
				if c == null or absf(float(c[3]) - float(e[3])) >= best:
					continue
				var di: PackedInt32Array = w[1]["i"]
				var k := di.rfind(q, int(c[0]) + int(c[1]) - 1) - int(c[0]) if int(c[1]) > 0 else -1
				if k < 0 or k >= int(c[1]):
					continue
				var bd := int(c[2]) + k
				var go := maxf((w[1]["v"] as PackedFloat32Array)[bd], 0.0)
				var free := maxf((w[1]["r"] as PackedFloat32Array)[bd], 0.0)
				var dt := (float(e[3]) - float(c[3])) * 0.001
				best = absf(float(c[3]) - float(e[3]))
				spots[j] = float(dn[1]) + (w[1]["s"] as PackedFloat32Array)[bd] + (minf(go * dt, free) if dt > 0.0 else go * dt)
				more[j] = minf(go * GRACE_MS * 0.001, free)
	return [float(e[3]), spots, more]


# One row's way from `now` on. ns, nv, nr: the host's spot, speed and room at t0; prev: where it is
# drawn now (NAN: not yet); aim: where it is at `to` (NAN: not known), more: how much further then.
# out: [spot now, speed, room, glide back, 1 when it was put there at once].
static func way(ns: float, nv: float, nr: float, t0: float, now: float, prev: float, aim: float, more: float,
		to: float, out: PackedFloat32Array) -> void:
	var room := maxf(nr, 0.0)
	var here := ns + (minf(nv * maxf(now - t0, 0.0) * 0.001, room) if nv > 0.0 else 0.0)
	var h := maxf(to - now, 1.0) * 0.001
	if is_nan(aim):
		aim = ns + (minf(nv * maxf(to - t0, 0.0) * 0.001, room) if nv > 0.0 else 0.0)
		more = clampf(room - (aim - ns), 0.0, nv * GRACE_MS * 0.001) if nv > 0.0 else 0.0
	elif to > t0:
		here = lerpf(ns, aim, clampf((now - t0) / (to - t0), 0.0, 1.0))
	out[3] = 0.0
	out[4] = 0.0
	var s := prev
	if is_nan(prev):
		s = here
	elif absf(prev - here) > SNAP_M:
		s = here
		out[4] = 1.0
	var gap := aim - s
	if gap > 0.0:
		var usual := maxf(nv, (aim - ns) / maxf((to - t0) * 0.001, 0.02))
		out[0] = s
		out[1] = minf(gap / h, usual * 1.6 + 0.3)   # catching up, but never a flash
		out[2] = gap + more
	elif more > 0.0 or aim > ns + 0.01 or gap > -BACK_M:
		out[0] = s   # a bit ahead of a row that moves: waits for it
		out[1] = 0.0
		out[2] = 0.0
	else:
		out[0] = aim   # ahead of a row that stands: back to it, softly
		out[1] = 0.0
		out[2] = 0.0
		out[3] = -gap
