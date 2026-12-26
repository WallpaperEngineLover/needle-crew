extends Node
# Guest belt lag (2026-12-09, a friend's stutter): on a guest with belt replay, rows near the player
# go a little, stand, jump. The guest's core rows were 5-14 cm behind the host's spot when put back
# (reput_near / behind / mean_cm in the "belt min" lines), on a fast guest too.
# The host loads save slot 1 and hosts; the guest joins over 127.0.0.1, stands at the busiest of a
# few spots of the owner's factory and runs rounds of ROUND_S seconds with one replay setting each.
# Per round (guest): what is DRAWN near the player (mp_belt_show.drawn_rows, 12 m) frame by frame:
#   stood  = frames a moving row did not move (< 15 % of its own mean step)
#   jump   = frames it moved more than 2.5 x its mean step
#   back   = frames it moved backwards by more than 2 cm
# and the core counters (re-placed near rows, behind, over 20 cm, mean offset), snapped/eased, blinks, fps.
# Out: MP_SYNC/lag_<role>.txt. Run as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest
# and a separate APPDATA each (run_duo.bat).
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
const PORT := 7798
const ROUND_S := 30.0
const SETTLE_S := 14.0
const RADIUS := 12.0
const SPOTS := [Vector3(1, 2, -28), Vector3(12, 2, -41), Vector3(37, 2, -33), Vector3(7, 6, -45)]

# [tag, {belts_sync var: value}, max_fps]; NET = the line of the 9 December session (late95 ~345 ms)
const NET := [60, 900, 380]
const ROUNDS := [
	["before_40fps", {"st_glide": false}, 40],
	["glide_40fps", {}, 40],
	["glide_40fps_bad_line", {"st_net": NET}, 40],
	["glide_full_fps", {}, 0],
]
const DEFAULTS := {"st_glide": true, "st_net": [], "st_ins_now": false, "st_ins_step": false, "st_defer": 0, "st_pick_off": 0.06, "st_slack": 0.15}


func w(s) -> void:
	o.store_line("%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func has_line(r: String, word: String) -> bool:
	return FileAccess.get_file_as_string(dir + "/lag_" + r + ".txt").contains(word)


# the session and its world are still there (a lost link takes the world down)
func alive() -> bool:
	return mp.active() and mp.world_sync != null and is_instance_valid(mp.world_sync) and bs() != null and is_instance_valid(bs())


# Two copies on one PC: the guest freezes for seconds while it builds its shaders right after
# joining, and ENet's default (5-30 s) dropped the link (runs lag3, lag4). Long timeouts here.
var _linked := {}

func _keep_link() -> void:
	while is_inside_tree():
		var mpp: Variant = mp.multiplayer.multiplayer_peer
		if mpp is ENetMultiplayerPeer:
			for id in mp.multiplayer.get_peers():
				if _linked.has(id):
					continue
				var pp: ENetPacketPeer = (mpp as ENetMultiplayerPeer).get_peer(id)
				if pp != null:
					pp.set_timeout(64, 60000, 120000)
					_linked[id] = true
					w("long timeout set for peer %d" % id)
		await sleep(0.5)


func bs() -> Node:
	return mp.world_sync.get("belts_sync") if mp.world_sync != null else null


func player() -> Node3D:
	return mp.world_sync.player as Node3D


func stand_at(feet: Vector3) -> void:
	var ws: Node = mp.world_sync
	var spot: Variant = ws.call("_safe_spot", feet, 0) if ws.has_method("_safe_spot") else null
	var p := player()
	p.global_position = spot if spot != null else feet + Vector3(0, 0.5, 0)
	if p is CharacterBody3D:
		(p as CharacterBody3D).velocity = Vector3.ZERO
	await sleep(0.5)


func drawn(center: Vector3) -> Array:
	var sh: Variant = mp.get("belt_show")
	if sh == null or not is_instance_valid(sh) or not sh.has_method("drawn_rows"):
		return []
	return sh.call("drawn_rows", center, RADIUS)


func pick_spot() -> Vector3:
	var best := SPOTS[0] as Vector3
	var most := -1
	for sp in SPOTS:
		await stand_at(sp)
		await sleep(3.0)
		var n := drawn(player().global_position).size()
		w("spot %s: %d rows drawn within %.0f m" % [sp, n, RADIUS])
		if n > most:
			most = n
			best = sp
	await stand_at(best)
	w("standing at %s (%d rows)" % [best, most])
	return best


func counters() -> Dictionary:
	var b := bs()
	var st: Dictionary = b.call("replay_stats") if b != null and b.has_method("replay_stats") else {}
	return {"n": int(b.get("sw_drift_n")), "behind": int(b.get("sw_drift_behind")), "far": int(b.get("sw_drift_far")),
		"sum": float(b.get("sw_drift_sum")), "reput": int(b.get("sw_reput")), "blinks": int(b.get("sw_blinks")),
		"eased": int(st.get("eased", 0)), "snapped": int(st.get("snapped", 0)), "late95": float(st.get("late_p95_ms", 0.0)),
		"buf": float(st.get("buffer_ms", 0.0))}


# What an eye sees, the same sum on both sides: a row that goes, stands 15 to 250 ms and goes on ("stop"), and a
# frame it moves at more than 2.5 x its usual speed and 3 cm or more ("leap"). Per 100 seconds of a moving row.
var _g := {}
var _g_stops := 0
var _g_leaps := 0
var _g_big := 0.0
var _g_s := 0.0
var _g_places := {}   # leaps of over 25 cm: from -> to, how often
var _g_same := 0      # ... of those on one and the same belt (the rest: over a joint)

func _go_reset() -> void:
	_g = {}
	_g_stops = 0
	_g_leaps = 0
	_g_big = 0.0
	_g_s = 0.0
	_g_places = {}
	_g_same = 0

# cur: row number -> [place in the world, belt]: followed over the joints too
func _go_frame(cur: Dictionary, dt: float) -> void:
	var out := {}
	for k in cur:
		var e: Array = _g.get(k, [])
		if e.is_empty():
			out[k] = [cur[k][0], 0.0, -1.0, cur[k][1]]   # spot, usual speed, how long it stands (-1: has not gone yet)
			continue
		var d := (cur[k][0] as Vector3).distance_to(e[0])
		var v := d / maxf(dt, 0.001)
		var usual := float(e[1])
		var st := float(e[2])
		if v > 0.08:
			if st > 0.015 and st < 0.25:
				_g_stops += 1
			# quicker than the belt itself can carry it (a row leaving a queue is much quicker than it was: no leap)
			if d > 0.03 and v > 1.5 * _top_of(str(cur[k][1])):
				_g_leaps += 1
				if d > 0.25:
					var from: Vector3 = e[0]
					var pl := "%s -> %s" % [from.snapped(Vector3.ONE * 0.5), (cur[k][0] as Vector3).snapped(Vector3.ONE * 0.5)]
					_g_places[pl] = int(_g_places.get(pl, 0)) + 1
					_g_same += 1 if str(e[3]) == str(cur[k][1]) else 0
				_g_big = maxf(_g_big, d)
			usual = v if usual <= 0.0 else usual + (minf(v, usual * 2.0) - usual) * 0.05
			st = 0.0
			_g_s += dt
		elif st >= 0.0:
			st += dt
		out[k] = [cur[k][0], usual, st, cur[k][1]]
	_g = out

# the speed a belt runs at: the quickest row on it (or on any, 4.4 m/s at least) seen so far
var _tops := {}
var _tops_at := -10000

func _top_of(key: String) -> float:
	var now := Time.get_ticks_msec()
	if now - _tops_at > 1000:
		_tops_at = now
		for p in BeltPath._live:
			if not is_instance_valid(p) or not p.is_inside_tree():
				continue
			var top := 0.0
			var f := int(p.run.first())
			for i in range(f, f + int(p.run.count())):
				top = maxf(top, float(p.run.speed_of(i)))
			for kk in [bs().call("_key_of", p), str(p.get_instance_id())]:
				_tops[kk] = maxf(float(_tops.get(kk, 0.0)), top)
	var t := float(_tops.get(key, 0.0))
	return t if t > 0.0 else 4.4

func _go_line(tag: String) -> void:
	var m := maxf(_g_s, 1.0) / 100.0
	w("EYE %s: stops=%.1f leaps=%.1f per 100 s of a moving row, biggest leap %.0f cm (%.0f s of moving rows)" % [tag, _g_stops / m, _g_leaps / m, _g_big * 100.0, _g_s])
	var pls := _g_places.keys()
	pls.sort_custom(func(a, b): return _g_places[a] > _g_places[b])
	var sum := 0
	for pl in pls:
		sum += int(_g_places[pl])
	w("  leaps over 25 cm: %d (%d on one belt, the rest over a joint)" % [sum, _g_same])
	for pl in pls.slice(0, 12):
		w("    %d x %s" % [_g_places[pl], pl])


# the host's own rows near `center`, as the game draws them
func host_rows(center: Vector3) -> Dictionary:
	var out := {}
	mp.factory_join()
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree() or not (p.get("_mid") is Vector3):
			continue
		var mid: Vector3 = p.get("_mid")
		if Vector2(mid.x - center.x, mid.z - center.z).length() > RADIUS:
			continue
		var run: Variant = p.run
		var n := int(run.count())
		if n == 0:
			continue
		var f := int(run.first())
		var ln: PackedVector3Array = run.line()
		var a := ln[0]
		var ab := (ln[ln.size() - 1] - a) / maxf(float(run.length()), 0.01)
		for k in n:
			# where the game's own drawer has it (mp_flowtest)
			var q := int(run.seq_of(f + k))
			var got: Variant = ClassDB.class_call_static("BeltFrameDraw", "debug_drawn", run, q)
			if got == null or got.size() < 2 or float(got[1]) < 0.0:
				continue
			out[q] = [a + ab * float(got[0]), p.get_instance_id()]
	return out

func host_eye() -> void:
	_go_reset()
	var t0 := Time.get_ticks_usec()
	var last := t0
	while Time.get_ticks_usec() - t0 < int(ROUND_S * 1e6):
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		_go_frame(host_rows(Vector3(12, 2, -41)), (now - last) / 1e6)
		last = now
	_go_line("host_itself")


func measure(tag: String) -> void:
	_go_reset()
	if _tab != null and is_instance_valid(_tab):
		(_tab.get("snap_log") as Array).clear()
	var c0 := counters()
	_why_reset()
	var center := player().global_position
	var prev := {}       # "key|seq" -> s
	var steps := {}      # "key|seq" -> PackedFloat32Array of ds per frame
	var frames := 0
	var t0 := Time.get_ticks_usec()
	var last := t0
	var worst_frame := 0
	while Time.get_ticks_usec() - t0 < int(ROUND_S * 1e6):
		await get_tree().process_frame
		if not alive():
			w("lost the host during %s" % tag)
			break
		var now := Time.get_ticks_usec()
		worst_frame = maxi(worst_frame, now - last)
		var was_us := last
		last = now
		frames += 1
		var cur := {}
		var eye := {}
		for r in drawn(center):
			eye[int(r[1])] = [r[3], str(r[0])]
			var k := "%s|%d" % [str(r[0]), int(r[1])]
			var s := float(r[4])
			cur[k] = s
			if prev.has(k):
				# a packed array taken out of a dictionary is a copy: append to it and put it back
				var a0: PackedFloat32Array = steps.get(k, PackedFloat32Array())
				a0.append(s - float(prev[k]))
				steps[k] = a0
		_go_frame(eye, (now - was_us) / 1e6)
		prev = cur
		_why_frame(center)
	var secs := (Time.get_ticks_usec() - t0) / 1e6
	var n_rows := 0
	var n := 0
	var stood := 0
	var jump := 0
	var back := 0
	for k in steps:
		var a: PackedFloat32Array = steps[k]
		if a.size() < 20:
			continue
		var tot := 0.0
		for x in a:
			tot += x
		var mean := tot / a.size()
		if tot < 0.3 or mean <= 0.0005:
			continue   # a row that hardly moved: a jam, a standing belt
		n_rows += 1
		for x in a:
			n += 1
			if x < -0.02:
				back += 1
			elif x < 0.15 * mean:
				stood += 1
			elif x > 2.5 * mean:
				jump += 1
	var c1 := counters()
	var dn: int = c1["n"] - c0["n"]
	var es: int = c1["eased"] - c0["eased"]
	var sn: int = c1["snapped"] - c0["snapped"]
	_why_line(tag)
	_go_line(tag)
	if _tab != null and is_instance_valid(_tab):
		var sl: Array = _tab.get("snap_log")
		for i in mini(sl.size(), 400):
			if i % maxi(sl.size() / 6, 1) == 0:
				w("  SNAP %s" % sl[i])
		w("  SNAPS noted: %d, queue %d, gap told %d" % [sl.size(), (bs().get("_sw_queue") as Array).size(), int((bs().get("_motion") as RefCounted).get("_gap"))])
	w("ROUND %s: fps=%.0f worst_frame_ms=%.0f rows=%d frames=%d stood=%.1f%% jump=%.1f%% back=%.2f%% | reput_near=%d behind=%d over20cm=%d mean_cm=%.1f snapped=%.1f%% blinks=%d late95=%.0f buf=%.0f" % [
		tag, frames / secs, worst_frame / 1000.0, n_rows, n, 100.0 * stood / maxi(n, 1), 100.0 * jump / maxi(n, 1),
		100.0 * back / maxi(n, 1), dn, c1["behind"] - c0["behind"], c1["far"] - c0["far"],
		100.0 * (float(c1["sum"]) - float(c0["sum"])) / maxi(dn, 1), 100.0 * sn / maxi(sn + es, 1),
		c1["blinks"] - c0["blinks"], c1["late95"], c1["buf"]])


# ---- why rows stand: per frame, rows of the replay table near us that the host has moving (v > 0):
# past the word's window (now >= until), at their room (v x lead >= room), or moving. Per belt the
# gap between its words (t0 changes) and the window a word gives (until - t0), display ms.
var _why := {"moving": 0, "expired": 0, "room": 0}
var _gaps := PackedFloat32Array()
var _wins := PackedFloat32Array()
var _late := PackedFloat32Array()   # how long a belt stood expired before its next word (ms)
var _last_t0 := {}   # rec id -> [t0, until]
var _tab: Object = null   # the replay table, taken while replay is on

func _why_reset() -> void:
	_why = {"moving": 0, "expired": 0, "room": 0}
	_gaps = PackedFloat32Array()
	_wins = PackedFloat32Array()
	_late = PackedFloat32Array()
	_last_t0 = {}

func _why_frame(center: Vector3) -> void:
	var b := bs()
	if b == null or not is_instance_valid(b) or not bool(b.get("replay_on")) or _tab == null or not is_instance_valid(_tab):
		return
	var tab: Object = _tab
	var now := float(tab.call("_disp"))
	var recs: Dictionary = tab.get("_recs")
	var c2 := Vector2(center.x, center.z)
	for pid in recs:
		var r: Variant = recs[pid]
		if not bool(r.ok) or not is_instance_valid(r.path):
			continue
		var mid: Vector3 = r.mid
		if Vector2(mid.x, mid.z).distance_to(c2) > RADIUS:
			continue
		var t0 := float(r.t0)
		var until := float(r.until)
		var was: Variant = _last_t0.get(pid)
		if was is Array:
			if t0 != float(was[0]):
				_gaps.append(t0 - float(was[0]))
				_wins.append(until - t0)
				_late.append(maxf(now - float(was[1]), 0.0))
		_last_t0[pid] = [t0, until]
		var v: PackedFloat32Array = r.v
		var room: PackedFloat32Array = r.room
		var lead := maxf((now - t0) * 0.001, 0.0)
		for i in v.size():
			if v[i] <= 0.0:
				continue
			if now >= until:
				_why["expired"] += 1
			elif v[i] * lead >= room[i]:
				_why["room"] += 1
			else:
				_why["moving"] += 1

func _pct_of(a: PackedFloat32Array, q: float) -> float:
	if a.is_empty():
		return -1.0
	var b := a.duplicate()
	b.sort()
	return b[mini(int(q * b.size()), b.size() - 1)]

func _why_line(tag: String) -> void:
	var tot: int = int(_why["moving"]) + int(_why["expired"]) + int(_why["room"])
	w("WHY %s: rows the host has moving, per frame: moving=%.1f%% past_window=%.1f%% at_room=%.1f%% | word gap ms p50/p90=%.0f/%.0f window ms p50/p10=%.0f/%.0f | stood past window before the next word ms p50/p90=%.0f/%.0f (n=%d)" % [
		tag, 100.0 * int(_why["moving"]) / maxi(tot, 1), 100.0 * int(_why["expired"]) / maxi(tot, 1), 100.0 * int(_why["room"]) / maxi(tot, 1),
		_pct_of(_gaps, 0.5), _pct_of(_gaps, 0.9), _pct_of(_wins, 0.5), _pct_of(_wins, 0.1), _pct_of(_late, 0.5), _pct_of(_late, 0.9), _gaps.size()])


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/lag_" + role + ".txt", FileAccess.WRITE)
	w("NEEDLE CREW %s guest lag test, %s" % [mp.VERSION, role])
	_keep_link()
	await sleep(6.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.block_save = true
		SaveManager.begin_load(1)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await sleep(30.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 300.0 and not (mp.world_sync != null and mp.world_sync.player != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(1.0)
		t += 1.0
		SaveManager.block_save = true
	w("ready after %ss" % t)
	if role == "host":
		var tg := 0.0
		while tg < 400.0 and not has_line("guest", "standing at"):
			await sleep(1.0)
			tg += 1.0
		# (measuring the host at the same time as the guest slows the host down: after the guest's rounds)
		var lv := [0, 0, 0, 0]
		var kb := PackedFloat32Array()
		var fp := PackedFloat32Array()
		while tg < 900.0 and not has_line("guest", "rounds over"):
			await sleep(1.0)
			tg += 1.0
			if not alive():
				break
			var hb: Dictionary = bs().call("replay_stats")
			lv[clampi(int(hb.get("st_level", 0)), 0, 3)] += 1
			kb.append(float(hb.get("st_rate_kbs", 0.0)))
			fp.append(Engine.get_frames_per_second())
		w("host stream: kB/s p50/p90=%.0f/%.0f, seconds at level 0..3: %s, fps p50/p10=%.0f/%.0f" % [_pct_of(kb, 0.5), _pct_of(kb, 0.9), str(lv), _pct_of(fp, 0.5), _pct_of(fp, 0.1)])
		await host_eye()
		await wait_for_guest()
		get_tree().quit()
		return
	await sleep(20.0)   # replay comes on, the first full word
	var b := bs()
	# replay goes off for a while when the host is silent (it loads): wait until it is on again
	var tw := 0.0
	while tw < 180.0 and alive() and not bool(b.get("replay_on")):
		await sleep(2.0)
		tw += 2.0
	if not alive():
		w("guest done (lost the host before measuring)")
		await sleep(3.0)
		get_tree().quit()
		return
	w("drawer: %s" % str(mp.belt_show.call("stats")).left(400))
	w("replay_on=%s script=%s (waited %ss)" % [b.get("replay_on"), b.get("_sw_script"), tw])
	if not bool(b.get("replay_on")):
		w("guest done (replay never came on)")
		await sleep(3.0)
		get_tree().quit()
		return
	await sleep(10.0)
	_tab = b.get("table")
	await stand_at(Vector3(12, 2, -41))   # the busiest spot of run lag2 (614 rows within 12 m)
	await sleep(2.0)
	w("standing at (12, 2, -41): %d rows drawn within %.0f m" % [drawn(player().global_position).size(), RADIUS])
	for rd in ROUNDS:
		if not alive():
			break
		for k in DEFAULTS:
			b.set(k, DEFAULTS[k])
		var cfg: Dictionary = rd[1]
		for k in cfg:
			b.set(k, cfg[k])
		Engine.max_fps = int(rd[2])
		await sleep(SETTLE_S)
		await measure(String(rd[0]))
	if alive():
		for k in DEFAULTS:
			b.set(k, DEFAULTS[k])
	Engine.max_fps = 0
	w("rounds over")
	var th := 0.0
	while th < 60.0 and not has_line("host", "EYE host"):
		await sleep(1.0)
		th += 1.0
	w("guest done")
	await sleep(3.0)
	get_tree().quit()


func wait_for_guest() -> void:
	var t := 0.0
	var had := false
	var alone := 0.0
	while t < 700.0 and not has_line("guest", "guest done"):
		await sleep(2.0)
		t += 2.0
		if not mp.multiplayer.get_peers().is_empty():
			had = true
			alone = 0.0
		elif had or t > 180.0:
			alone += 2.0
			if alone >= 60.0:
				w("host: no guest for 60 s, giving up")
				break
	w("host saw guest done after %ss" % t)
