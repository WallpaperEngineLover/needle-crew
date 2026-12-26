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
const LEN := 8.0
const V := 1.5
const GAP := 0.4
const SECS := 60.0
var Table: Script
var Motion: Script

class Run:
	extends RefCounted
	var a := 0.0
	func line(): return PackedVector3Array([Vector3(0, 0, a), Vector3(0, 0, a + 8.0)])
	func length(): return 8.0
	func cum(): return PackedFloat64Array([0.0, 8.0])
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
	var _taken := {}
	var buffer_ms := 0.0


# [name, base ms, jitter ms, stall every ms, stall ms]
const NETS := [["one PC", 1, 3, 0, 0], ["good Steam link", 35, 15, 4000, 60], ["test 3 of 9 Dec", 45, 60, 900, 380], ["very bad", 80, 120, 700, 650]]
var rng := RandomNumberGenerator.new()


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
	while ms < int(SECS * 1000):
		if ms % 5 == 0:
			if ms >= feed and (rows.is_empty() or rows.back()[1] > GAP):
				rows.append([seq, 0.0])
				seq += 1
				feed = ms + 420
			var lim := LEN * 2
			var i := 0
			while i < rows.size():
				rows[i][1] = maxf(rows[i][1], minf(rows[i][1] + V * 0.005, lim))
				lim = rows[i][1] - GAP
				i += 1
			if not rows.is_empty() and rows[0][1] >= LEN * 2 - 0.001 and ms >= free_at:
				rows.pop_front()
				free_at = ms + 550
			var tr := {}
			for r in rows:
				tr[r[0]] = r[1]
			truth.append(tr)
		if ms % step_ms == 0:
			snap = []
			snap_t = ms
			for i in rows.size():
				var ahead: float = LEN * 2 if i == 0 else rows[i - 1][1] - GAP
				var room := maxf(ahead - rows[i][1], 0.0)
				snap.append([rows[i][0], rows[i][1], V if room > 0.001 else 0.0, room])
		var gap := send_ms
		var lvl2 := send_ms == 50   # now: 175 ms at level 2, and the guest is told
		if throttle and (ms / 2000) % 2 == 1:
			gap = 175 if lvl2 else 250   # over the budget half of the time
		if ms - sent >= gap and ms % step_ms <= 8:
			sent = ms
			var ints := PackedInt32Array()
			var ss := PackedFloat32Array()
			var vs := PackedFloat32Array()
			var rs := PackedFloat32Array()
			var ls := PackedFloat32Array()
			for b in 2:
				var mine := snap.filter(func(x): return (x[1] >= LEN) == (b == 1))
				ints.append_array([b + 1, mine.size(), 4, 0])
				for x in mine:
					ints.append(x[0])
					ss.append(x[1] - LEN * b)
					vs.append(x[2])
					rs.append(x[3])
				ls.append((ms - snap_t) / 1000.0)
				ls.append(maxf(step_ms / 1000.0, gap / 1000.0 + 0.1 if gap > send_ms else 0.0))
			words.append({"ms": ms, "at": float(snap_t), "i": ints, "s": ss, "v": vs, "r": rs, "l": ls, "gp": gap})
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
	for b in 2:
		var p := Path.new()
		p.run = Run.new()
		p.run.a = LEN * b
		p._mid = Vector3(0, 0, LEN * b + LEN / 2)
		get_root().add_child(p)
		paths.append(p)
	paths[0].downstream = paths[1]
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
			for b in [2, 1]:
				var e: Array = ix[b]
				var seqs: PackedInt32Array = w["i"].slice(e[0], e[0] + e[1])
				var ident := PackedInt32Array(range(seqs.size()))
				var cap: float = w["l"][(b - 1) * 2 + 1]
				var aims: Variant = Motion.future(queue, b, seqs, disp, [[2, LEN]] if b == 1 else []) if glide else null
				table.put(paths[b - 1], seqs, ident, w["s"], w["v"], w["r"], e[2], e[3], e[3] + (cap + 0.15) * 1000.0, disp, [], aims)
		table.tick(disp)
		if t < 6000.0:
			continue
		res["delay"] += t - disp
		res["f"] += 1
		var cur := {}
		for b in 2:
			var r: Variant = table._recs.get(paths[b].get_instance_id())
			if r == null:
				continue
			for i in r.seq.size():
				cur[r.seq[i]] = table._row_s(r, i, disp) + LEN * b
			for x in r.tr:
				cur[int(x[0])] = table._tr_s(x, disp) + LEN * b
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
	res["puts_us"] = 0
	for p in paths:
		p.free()
	table.free()
	bs.free()
	return res


func _init() -> void:
	var here: String = (get_script() as Script).resource_path.get_base_dir()
	Table = load(here.path_join(DIR + "mp_belt_replay.gd"))
	Motion = load(here.path_join(DIR + "mp_belt_motion.gd"))
	var bad := 0
	for step in [67, 16]:
		var host_old := host_run(step, 12, true)
		var host_new := host_run(step, 50, false)
		var host_new_thr := host_run(step, 50, true)
		print("host steps every %d ms (words: before %d, now %d)" % [step, host_old[0].size(), host_new[0].size()])
		for net in NETS:
			for m in [["1.0.10", host_old, false], ["now", host_new, true], ["now, over budget", host_new_thr, true]]:
				var r := guest_run(m[1][0], m[1][1], net, m[2], 40.0)
				var n := maxi(r["n"], 1)
				r["err"].sort()
				print("  %-16s %-17s stood %5.2f%%  jump %5.2f%%  back %5.2f%%  biggest step %5.1f cm  off p95 %5.1f cm  behind the host %4.0f ms" % [net[0], m[0],
					100.0 * r["stood"] / n, 100.0 * r["jump"] / n, 100.0 * r["back"] / n, r["worst"] * 100.0,
					r["err"][int(r["err"].size() * 0.95)] * 100.0, r["delay"] / r["f"]])
				if m[2] and 100.0 * (r["stood"] + r["jump"] + r["back"]) / n > 2.0:
					bad += 1
	print("PASS" if bad == 0 else "FAIL: %d cases over 2 %%" % bad)
	quit(0 if bad == 0 else 1)
