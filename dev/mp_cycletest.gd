extends "res://mods/needle_party/mp_testlib.gd"
# Do a guest's pulpers, presses and wrappers show the host's cycle, warnings and water? The host loads MP_SLOT (a save
# with them at work, SPOT is where both stand), 25 s written down ten times a second, ~80 s in all.
# Out: MP_SYNC/cycle_<role>.txt, rows_<role>.txt. Pass, for the machines within NEAR in the guest's last lines: a cycle
# off by a median under 0.1 s, "running" and the warning wrong in under 10 % (a silo's sign can be half a second late:
# under 15 %), water and pump phase off by under 0.1,
# a silo's last wad by under 0.6 s.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. Both copies on one PC: they compare clocks.

const SPOT := Vector3(20, 2, -21)
const NEAR := 30.0
const SECS := 25.0
var rows := PackedStringArray()


func note(key: String, n: Node, kind: String, group: String) -> void:
	var cycle := NAN
	if n.has_method("_ci") and n.has_method("core_hold") and not n.has_method("cast_metal") and group != "silos":
		var len: float = n._ci(28)
		if int(n.get("_core")) > 0 and len > 0.0:
			cycle = n._ci(3)
	var clock: Variant = n.get("_clock")
	var phase := NAN
	if clock is Vector3 and clock.z != 0.0:
		phase = clock.y + GameState.yard_since(clock.x) * clock.z
	var last := NAN
	if group == "silos" and not n.get("_left_at").is_empty():
		last = float(clock) - float(n.get("_left_at").back())
	rows.append("\t".join([Time.get_unix_time_from_system() * 1000.0, key, kind, cycle, n.is_running() if n.has_method("is_running") else false,
		n.alert_reason() if n.has_method("alert_reason") else "", n.get("water") if "water" in n else NAN, phase, last]))


func read_rows(who: String) -> Dictionary:
	var out := {}
	for l in FileAccess.get_file_as_string(dir + "/rows_%s.txt" % who).split("\n", false):
		var a := l.split("\t")
		out.get_or_add(a[1], []).append([float(a[0])] + Array(a).slice(2))
	return out


func compare() -> void:
	var host := read_rows("host")
	var guest := read_rows("guest")
	var kinds := {}
	for key in guest:
		var k := 0
		var h: Array = host.get(key, [])
		for g in guest[key]:
			while k < h.size() - 1 and h[k + 1][0] <= g[0] + 50.0:
				k += 1
			if h.is_empty():
				continue
			var s: Dictionary = kinds.get_or_add(g[1], {"n": 0, "running": 0, "warning": 0, "cycle": [], "water": [], "phase": [], "last wad": []})
			s["n"] += 1
			s["running"] += int(g[3] != h[k][3])
			s["warning"] += int(g[4] != h[k][4])
			for c in [["cycle", 2], ["water", 5], ["phase", 6], ["last wad", 7]]:
				if h[k][c[1]] != "nan" and not (c[0] == "cycle" and float(h[k][2]) < 0.0):
					s[c[0]].append(absf(float(g[c[1]]) - float(h[k][c[1]])) if g[c[1]] != "nan" else INF)
	for kind in kinds:
		var s: Dictionary = kinds[kind]
		var line := "%s: running wrong %d %%, warning wrong %d %%" % [kind, 100 * s["running"] / s["n"], 100 * s["warning"] / s["n"]]
		for c in ["cycle", "water", "phase", "last wad"]:
			if not s[c].is_empty():
				s[c].sort()
				line += ", %s off %.2f" % [c, s[c][s[c].size() / 2]]
		w(line)


func _ready() -> void:
	log_name = "cycle"
	await enter(7834, "@up;", 120.0, int(OS.get_environment("MP_SLOT")))
	if mp.world_sync == null:
		w("no world")
		quit()
		return
	await meet("up", 150.0)
	mp.world_sync.player.global_position = SPOT
	await sleep(6.0)
	await meet("go")
	var ms: Node = mp.world_sync.machines_sync
	var end := Time.get_ticks_msec() + SECS * 1000.0
	while Time.get_ticks_msec() < end:
		await sleep(0.1)
		for key in ms._nodes:
			var n: Variant = ms._nodes[key]
			var group: String = ms._group[key]
			if group in ["pulpers", "compressors", "wrappers", "papers", "briquette_presses", "pelletizers", "silos", "boreholes"] \
			and is_instance_valid(n) and n.global_position.distance_to(SPOT) < NEAR:
				note(key, n, n.get_script().resource_path.get_file().get_basename(), group)
	var f := FileAccess.open(dir + "/rows_%s.txt" % role, FileAccess.WRITE)
	f.store_string("\n".join(rows))
	f.close()
	await meet("written")
	if role == "guest":
		compare()
	await finish(20.0)
