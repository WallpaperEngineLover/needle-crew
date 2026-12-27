extends "res://mods/needle_party/mp_testlib.gd"
# How long ago is what a guest sees: the host's farmer, items on the move, belts and machines, each in ms behind
# the host's own game, and what that does to an item that lands on a belt. The host loads MP_SLOT (a factory with
# running belts), the guest stands in the middle of it for 30 s.
# Out: MP_SYNC/time_<role>.txt. There is no pass mark. Both copies on one PC: they compare clocks.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT, MP_JOIN for slowline.py.

const SECS := 30.0
const SPOTS := [Vector3(1, 2, -28), Vector3(12, 2, -41), Vector3(37, 2, -33), Vector3(7, 6, -45)]
const NEAR := 40.0

var lags := {}
var waits := {}      # picture of a landed item -> [msec it last moved, where]
var landed: Array = []   # [ms it stood, m to the row that took over, m of that in height]
var row_first := {}
var measuring := false
var shift := 0.0     # our msec - the host's


func clock_base() -> float:
	var all: Array = []
	for i in 501:
		all.append(Time.get_unix_time_from_system() * 1000.0 - Time.get_ticks_usec() / 1000.0)
	all.sort()
	return all[250]


func note(what: String, ms: float) -> void:
	lags.get_or_add(what, []).append(ms)


func _process(_d: float) -> void:
	if not measuring or mp.world_sync == null:
		return
	var ws: Node = mp.world_sync
	var here := Time.get_ticks_usec() / 1000.0
	var host := here - shift
	var a: Variant = ws.avatars.get(1)
	if is_instance_valid(a):
		note("farmer", host - (here - a.INTERP_MS - a._clock_off))
	var ps: Node = ws.props_sync
	for id in ps._track:
		if ps._shown_at.has(id) and int(ps._owner.get(id, 0)) == 1 and is_instance_valid(ps._by_id.get(id)):
			note("items", host - ps._shown_at[id])
	note("belts", host - ws.belts_sync._sw_disp())
	var ms: Node = ws.machines_sync
	var me: Vector3 = ws.player.global_position
	for key in ms._pbuf:
		var n: Variant = ms._nodes.get(key)
		if not ms._behind.has(key) or not is_instance_valid(n):
			continue
		var what := "drones" if ms._group.get(key, "") == "hay_drones" else "machines"
		if what == "machines" and n.global_position.distance_to(me) > NEAR:
			what = "machines far off"
		note(what, host - (here - ms._pose_off - ms._behind[key]))
	watch_landings(ps, me)


func watch_landings(ps: Node, me: Vector3) -> void:
	var now := Time.get_ticks_msec()
	for id in ps._rp_shown:
		row_first[id] = true
	for g in ps._rp_wait:
		if is_instance_valid(g) and (not waits.has(g) or waits[g][1].distance_to(g.global_position) > 0.003):
			waits[g] = [now, g.global_position]
	for g in waits.keys():
		if ps._rp_wait.has(g):
			continue
		var at: Vector3 = waits[g][1]
		var stood: int = now - waits[g][0]
		waits.erase(g)
		var best := INF
		var up := 0.0
		for r in mp.belt_show.drawn_rows(at, 3.0):
			var d: float = at.distance_to(r[3])
			if d < best:
				best = d
				up = at.y - r[3].y
		landed.append([stood, best, up])


func spread(list: Array) -> String:
	if list.is_empty():
		return "none"
	list.sort()
	return "median %7.2f, 10-90 %%: %7.2f to %7.2f (%d)" % [list[list.size() / 2], list[list.size() / 10], list[list.size() * 9 / 10], list.size()]


func busiest() -> void:
	var p: Node3D = mp.world_sync.player
	var most := -1
	var best := Vector3.ZERO
	# the guest draws the belts itself only some seconds after it is in
	for i in 60:
		if not mp.belt_show.drawn_rows(p.global_position, 200.0).is_empty():
			break
		await sleep(0.5)
	for s: Vector3 in SPOTS:
		p.global_position = s
		await sleep(2.5)
		var n: int = mp.belt_show.drawn_rows(s, 12.0).size()
		if n > most:
			most = n
			best = s
	p.global_position = best
	w("at %s, %d rows within 12 m" % [best, most])


func _ready() -> void:
	log_name = "time"
	await enter(7826, "@up;", 120.0, int(OS.get_environment("MP_SLOT")))
	if mp.world_sync == null:
		w("no world")
		get_tree().quit()
		return
	w("clock=%.3f=" % clock_base())
	await meet("up", 150.0)
	if role == "guest":
		await sleep(5.0)
		await busiest()
		await sleep(5.0)
		var theirs := FileAccess.get_file_as_string(dir + "/time_host.txt").get_slice("clock=", 1).get_slice("=", 0)
		shift = float(theirs) - clock_base()
		w("replay %s, buffer %s" % [mp.world_sync.belts_sync.replay_on, mp.world_sync.belts_sync.buffer_ms])
		measuring = true
		await sleep(SECS)
		measuring = false
		for what in lags:
			w("ms behind the host, %-17s %s" % [what, spread(lags[what])])
		w("the row came first for %d" % row_first.size())
		w("landed on a belt: %d" % landed.size())
		w("  stood still, ms:          %s" % spread(landed.map(func(e: Array) -> float: return e[0])))
		var met := landed.filter(func(e: Array) -> bool: return e[1] < 3.0)
		w("  then jumped to the row, m: %s" % spread(met.map(func(e: Array) -> float: return e[1])))
		w("  of that downwards, m:     %s" % spread(met.map(func(e: Array) -> float: return e[2])))
	await finish(150.0)
