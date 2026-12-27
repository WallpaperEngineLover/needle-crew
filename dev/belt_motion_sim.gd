extends SceneTree
# Belt motion on a guest, without the game (issue #14): the real row table (mp_belt_replay.gd) and
# motion (mp_belt_motion.gd), a made-up host line and a made-up network.
#   godot --headless --path <empty project> -s <repo>/dev/belt_motion_sim.gd
# Two belts of 8 m; a machine at the end takes a row every 0.55 s, so the queue stops and goes.
# Per network the motion before (1.0.10) and now, each with the words of the same host run:
#   stood  frames a row stood while the host's row moved, at the moment the guest shows
#   jump   frames it went more than 2.2 x the belt's speed
#   back   frames it went back by more than 5 mm
const DIR := "../mods/needle_party/"
var LENS: Array = [8.0, 8.0]      # the belts of the line
var V := 1.5
var EVERY := 0.42                 # s between two rows
var TAKES := 0.55                 # s the machine needs for one
var MOUTH := 0.0                  # s a row waits at a splitter's mouth
var OWN_GAPS := false             # over the budget each belt waits for its own turn (as the host does it)
const GAP := 0.4
const SECS := 60.0
var Table: Script
var Motion: Script

class Run:
	extends RefCounted
	var a := 0.0
	var n := 8.0
	func line(): return PackedVector3Array([Vector3(0, 0, a), Vector3(0, 0, a + n)])
	func length(): return n
	func cum(): return PackedFloat64Array([0.0, n])
	func seg_bases(): return [Basis()]
	func is_straight(): return true
	func basis_at_start(): return Basis()

class Path:
	extends Node
	var run: Variant
	var downstream: Variant = null
	var _mid := Vector3.ZERO

class Bs:
	extends Node
	var _sw_stat := {}
	var _sw_stat_old := {}
	var _taken := {}
	var buffer_ms := 0.0
	func _sw_stat_of(q: int): return _sw_stat.get(q, _sw_stat_old.get(q))


# [name, base ms, jitter ms, stall every ms, stall ms]
const NETS := [["one PC", 1, 3, 0, 0], ["good Steam link", 35, 15, 4000, 60], ["test 3 of 9 Dec", 45, 60, 900, 380], ["very bad", 80, 120, 700, 650]]
var rng := RandomNumberGenerator.new()


func start_of(b: int) -> float:
	var x := 0.0
	for i in b:
		x += LENS[i]
	return x


# the host: [words, truth]; truth[ms / 5] = {seq: place on the whole line}
func host_run(step_ms: int, send_ms: int, throttle: bool) -> Array:
	var rows: Array = []   # [seq, x], front first
	var words: Array = []
	var truth: Array = []
	var seq := 1
	var feed := 0
	var free_at := 0
	var snap: Array = []   # state at the last step: [seq, x, v, room]
	var snap_t := 0
	var sent := -1000
	var ms := 0
	var held := 0
	var held_till := 0
	var let_go := {}
	var total := start_of(LENS.size())
	var was_b: Array = LENS.map(func(_x): return null)
	var last_b: Array = LENS.map(func(_x): return -1000)
	while ms < int(SECS * 1000):
		if ms % 5 == 0:
			if ms >= feed and (rows.is_empty() or rows.back()[1] > GAP):
				rows.append([seq, 0.0])
				seq += 1
				feed = ms + int(EVERY * 1000)
			var lim := total
			var i := 0
			while i < rows.size():
				rows[i][1] = maxf(rows[i][1], minf(rows[i][1] + V * 0.005, lim))
				lim = rows[i][1] - GAP
				i += 1
			# a splitter's mouth 0.4 m before the first belt's end: a row waits there until it is let go
			if MOUTH > 0.0:
				var at := start_of(1) - 0.4
				if held == 0:
					for r in rows:
						if r[1] >= at and r[1] < at + V * 0.006 and not let_go.has(r[0]):
							held = r[0]
							held_till = ms + int(MOUTH * 1000)
				if held != 0:
					for r in rows:
						if r[0] == held:
							r[1] = at
					if ms >= held_till:
						let_go[held] = true
						held = 0
			if not rows.is_empty() and rows[0][1] >= total - 0.001 and ms >= free_at:
				rows.pop_front()
				free_at = ms + int(TAKES * 1000)
			var tr := {}
			for r in rows:
				tr[r[0]] = r[1]
			truth.append(tr)
		if ms % step_ms == 0:
			snap = []
			snap_t = ms
			for i in rows.size():
				var ahead: float = total if i == 0 else rows[i - 1][1] - GAP
				var room := maxf(ahead - rows[i][1], 0.0)
				if rows[i][0] == held:
					room = 0.0
				snap.append([rows[i][0], rows[i][1], V if room > 0.001 else 0.0, room])
		var gap := send_ms
		var lvl2 := send_ms == 50   # now: 175 ms at level 2, and the guest is told
		if throttle and (ms / 2000) % 2 == 1:
			gap = 175 if lvl2 else 250   # over the budget half of the time
		if OWN_GAPS:
			gap = send_ms
		if ms - sent >= gap and ms % step_ms <= 8:
			sent = ms
			var ints := PackedInt32Array()
			var ss := PackedFloat32Array()
			var vs := PackedFloat32Array()
			var rs := PackedFloat32Array()
			var ls := PackedFloat32Array()
			for b in LENS.size():
				var from := start_of(b)
				var till: float = from + LENS[b] if b < LENS.size() - 1 else INF
				var mine := snap.filter(func(x): return x[1] >= from and x[1] < till)
				if OWN_GAPS and ms - int(last_b[b]) < 100 + 7 * b:
					continue
				# the host sends nothing of a belt that stands as it stood at its last word
				var still := mine.all(func(x): return x[2] <= 0.0)
				if still and was_b[b] == mine:
					continue
				was_b[b] = mine.duplicate(true) if still else null
				last_b[b] = ms
				ints.append_array([b + 1, mine.size(), 4, 0])
				for x in mine:
					ints.append(x[0])
					ss.append(x[1] - from)
					vs.append(x[2])
					rs.append(x[3])
				ls.append((ms - snap_t) / 1000.0)
				ls.append(maxf(step_ms / 1000.0, gap / 1000.0 + 0.1 if gap > send_ms else 0.0))
			words.append({"ms": ms, "at": float(snap_t), "i": ints, "s": ss, "v": vs, "r": rs, "l": ls, "gp": 150 if OWN_GAPS else gap})
		ms += 1
	return [words, truth]


func arrivals(words: Array, net: Array) -> PackedFloat64Array:
	rng.seed = 7
	var out := PackedFloat64Array()
	var last := 0.0
	for w in words:
		var t := float(w["ms"])
		var at := t + float(net[1]) + rng.randf() * float(net[2])
		if int(net[3]) > 0 and fmod(t, float(net[3])) < 120.0:
			at += float(net[4]) * rng.randf_range(0.5, 1.0)
		last = maxf(last, at)   # reliable and in order: a late one holds up the rest
		out.append(last)
	return out


func guest_run(words: Array, truth: Array, net: Array, glide: bool, fps: float) -> Dictionary:
	var table: Node = Table.new()
	var bs := Bs.new()
	table.bs = bs
	table._ready()
	var paths: Array = []
	for b in LENS.size():
		var p := Path.new()
		p.run = Run.new()
		p.run.a = start_of(b)
		p.run.n = LENS[b]
		p._mid = Vector3(0, 0, start_of(b) + LENS[b] / 2)
		get_root().add_child(p)
		paths.append(p)
	for b in LENS.size() - 1:
		paths[b].downstream = paths[b + 1]
	for q in 2000:
		bs._sw_stat[q] = [0, 1, 0, 0.0, 0.0, 0.0, 0.0, {}]
	var arr := arrivals(words, net)
	var motion: RefCounted = Motion.new()
	var queue: Array = []
	var wi := 0
	var t := 0.0
	var ring: Array = []
	var off_min := INF
	var late: Array = []
	var buf := 20.0
	var n_buf := 0
	var last := {}
	var res := {"n": 0, "stood": 0, "jump": 0, "back": 0, "worst": 0.0, "delay": 0.0, "f": 0, "err": []}
	rng.seed = 11
	while t < SECS * 1000 - 1500:
		var dt := 1000.0 / fps * rng.randf_range(0.8, 1.2)
		t += dt
		while wi < words.size() and arr[wi] <= t:
			var w: Dictionary = words[wi].duplicate()
			wi += 1
			ring.append(t - float(w["ms"]))
			if ring.size() > 120:
				ring.pop_front()
			var was := off_min
			off_min = INF
			for o in ring:
				off_min = minf(off_min, o)
			if was != INF and off_min > was:
				off_min = minf(off_min, was + 1.0)
				ring[ring.size() - 1] = maxf(ring.back(), off_min)
			late.append(t - float(w["at"]) - off_min)
			if late.size() > 600:
				late.pop_front()
			var ls := late.duplicate()
			ls.sort()
			var p50: float = ls[int(ls.size() * 0.5)]
			var p99: float = ls[mini(ls.size() - 1, int(ls.size() * 0.99))]
			var lp: float = p99 if p99 - p50 > 30.0 else ls[mini(ls.size() - 1, int(ls.size() * 0.95))]
			n_buf += 1
			if glide:
				motion.note_gap(int(w["gp"]), int(t))
				buf = motion.behind_ms(lp)
				w["ix"] = Motion.index_word(w)
			else:
				var want := clampf(lp + 4.0, 6.0, 250.0)
				if n_buf <= 60:
					buf = want
				else:
					buf += clampf(want - buf, -0.15 if buf - want > 15.0 else -0.05, 0.05)
			queue.append([float(w["at"]), w])
		if off_min == INF:
			continue
		bs.buffer_ms = buf
		if glide:
			motion.clock_step(off_min + buf, dt)
		var disp: float = t - (motion.off if glide else off_min + buf)
		while not queue.is_empty() and queue[0][0] <= disp:
			var w: Dictionary = queue.pop_front()[1]
			var ix: Dictionary = Motion.index_word(w)
			for bi in LENS.size():
				var b := LENS.size() - bi   # the last belt first, as _sw_down_first
				if not ix.has(b):
					continue
				var e: Array = ix[b]
				var downs: Array = []
				for k in range(b, LENS.size()):
					downs.append([k + 1, start_of(k) - start_of(b - 1)])
				var seqs: PackedInt32Array = w["i"].slice(e[0], e[0] + e[1])
				var ident := PackedInt32Array(range(seqs.size()))
				var cap := 0.067
				var aims: Variant = Motion.future(queue, b, seqs, disp, downs) if glide else null
				table.put(paths[b - 1], seqs, ident, w["s"], w["v"], w["r"], e[2], e[3], e[3] + (cap + 0.15) * 1000.0, disp, [], aims)
		table.tick(disp)
		if glide:
			table.look_ahead(queue, disp, motion.told_gap() + 10.0, func(k): return paths[k - 1], func(k):
				var ds: Array = []
				for j in range(k, LENS.size()):
					ds.append([j + 1, start_of(j) - start_of(k - 1)])
				return ds)
		if t < 6000.0:
			continue
		res["delay"] += t - disp
		res["f"] += 1
		var cur := {}
		for b in LENS.size():
			var r: Variant = table._recs.get(paths[b].get_instance_id())
			if r == null:
				continue
			for i in r.seq.size():
				cur[r.seq[i]] = table._row_s(r, i, disp) + start_of(b)
			for x in r.tr:
				cur[int(x[0])] = table._tr_s(x, disp) + start_of(b)
		var ti := clampi(int(disp / 5.0), 0, truth.size() - 1)
		var tb := clampi(int((disp - dt) / 5.0), 0, truth.size() - 1)
		for q in cur:
			if not last.has(q) or not truth[ti].has(q) or not truth[tb].has(q):
				continue
			var d: float = cur[q] - last[q]
			var real: float = truth[ti][q] - truth[tb][q]
			res["n"] += 1
			res["worst"] = maxf(res["worst"], absf(d))
			res["err"].append(absf(cur[q] - truth[ti][q]))
			if real > V * dt * 0.0007 and d < V * dt * 0.00015:
				res["stood"] += 1
			elif d > V * dt * 0.0022:
				res["jump"] += 1
			if d < -0.005:
				res["back"] += 1
		last = cur
	res["snaps"] = (table.snap_log as Array).size()
	res["lost"] = table.transit_lost
	for p in paths:
		p.free()
	table.free()
	bs.free()
	return res


# mp_belts starts a new cache of the rows' kinds and sizes now and then: rows from before and after are drawn as what they are.
func kinds_kept() -> bool:
	var table: Node = Table.new()
	var bs := Bs.new()
	table.bs = bs
	table._ready()
	var p := Path.new()
	p.run = Run.new()
	get_root().add_child(p)
	var ss := PackedFloat32Array([5.0, 4.0])
	var moves := PackedFloat32Array([1.0, 1.0])
	bs._sw_stat[1] = [7, 30, -1, 0.1, 0.1, 0.0, 0.0, {}]
	table.put(p, PackedInt32Array([1]), PackedInt32Array([0]), ss, moves, moves, 0, 0.0, 100.0, 0.0, [])
	bs._sw_stat_old = bs._sw_stat
	bs._sw_stat = {2: [8, 31, -1, 0.1, 0.1, 0.0, 0.0, {}]}
	table.put(p, PackedInt32Array([1, 2]), PackedInt32Array([0, 1]), ss, moves, moves, 0, 0.0, 100.0, 0.0, [])
	var rec: Variant = table._recs[p.get_instance_id()]
	var ok: bool = rec.kind == PackedInt32Array([7, 8]) and rec.strands == PackedInt32Array([30, 31])
	p.free()
	table.free()
	bs.free()
	return ok


func _init() -> void:
	var here: String = (get_script() as Script).resource_path.get_base_dir()
	Table = load(here.path_join(DIR + "mp_belt_replay.gd"))
	Motion = load(here.path_join(DIR + "mp_belt_motion.gd"))
	var bad := 0
	if not kinds_kept():
		bad += 1
		print("a row that came after a new cache of kinds is drawn as something else")
	for line in [["two long belts", [8.0, 8.0], 1.5, 0.42, 0.55, false], ["short quick belts", [3.4, 1.0, 1.0, 1.0, 2.0, 1.0, 4.1], 4.36, 0.3, 0.0, false],
			["short quick belts, each with its own turn", [3.4, 1.0, 1.0, 1.0, 2.0, 1.0, 4.1], 4.36, 0.3, 0.0, true],
			["the same with a queue", [3.4, 1.0, 1.0, 1.0, 2.0, 1.0, 4.1], 4.36, 0.3, 0.34, true],
			["a splitter that lets rows go", [3.4, 1.0, 1.0, 1.0, 2.0, 1.0, 4.1], 4.36, 0.9, 0.0, true, 0.5]]:
		LENS = line[1]
		V = line[2]
		EVERY = line[3]
		TAKES = line[4]
		OWN_GAPS = line[5]
		MOUTH = line[6] if line.size() > 6 else 0.0
		for step in ([16] if not OWN_GAPS else [16]):
			var host_old := host_run(step, 12, not OWN_GAPS)
			var host_new := host_run(step, 50, false)
			print("%s, host steps every %d ms" % [line[0], step])
			for net in NETS:
				for m in [["1.0.10", host_old, false], ["now", host_new, true]]:
					var r := guest_run(m[1][0], m[1][1], net, m[2], 40.0)
					var n := maxi(r["n"], 1)
					r["err"].sort()
					print("  %-16s %-7s stood %5.2f%%  jump %5.2f%%  back %5.2f%%  biggest step %5.1f cm (a frame's way %.1f)  put at once %d  lost over joints %d  behind %4.0f ms" % [net[0], m[0],
						100.0 * r["stood"] / n, 100.0 * r["jump"] / n, 100.0 * r["back"] / n, r["worst"] * 100.0, V * 3.0, r["snaps"], r["lost"], r["delay"] / r["f"]])
					# (a queue on quick belts moves up in 0.09 s bursts, shorter than a word's gap: some standing stays)
					if m[2] and (100.0 * (r["stood"] + r["jump"] + r["back"]) / n > (5.0 if TAKES > 0.0 and OWN_GAPS else 2.0) or r["snaps"] > 0):
						bad += 1
	print("PASS" if bad == 0 else "FAIL: %d cases (over 2 %% of the frames, a row put somewhere at once, or a wrong kind)" % bad)
	quit(0 if bad == 0 else 1)
