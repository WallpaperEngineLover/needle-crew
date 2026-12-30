extends "res://mods/needle_party/mp_testlib.gd"
# Do a guest's smelter arms, burner and pour run with the host's? The host loads MP_SLOT (a save with a smelter at
# work), both stand 5 m from it for 25 s and write its clocks down every frame, ~75 s in all.
# Out: MP_SYNC/smelter_<role>.txt, clocks_<role>.txt. Pass: the guest's last lines say each clock is off by a median
# under 0.1 s and "moved true". Both copies on one PC: they compare clocks.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.

const SECS := 25.0
const CLOCKS := ["load", "burn", "cast"]
var smelter: Node = null
var rows := PackedStringArray()
var on := false


func _process(_d: float) -> void:
	if on and is_instance_valid(smelter):
		rows.append("%.1f %.3f %.3f %.3f" % [Time.get_unix_time_from_system() * 1000.0,
			smelter.clock_position(0), smelter.clock_position(1), smelter.clock_position(2)])


func read_rows(who: String) -> Array:
	var out: Array = []
	for l in FileAccess.get_file_as_string(dir + "/clocks_%s.txt" % who).split("\n", false):
		out.append(Array(l.split(" ")).map(func(x: String) -> float: return float(x)))
	return out


func compare() -> void:
	var host := read_rows("host")
	var guest := read_rows("guest")
	for c in CLOCKS.size():
		var off: Array = []
		var seen := {}
		var k := 0
		for g in guest:
			while k < host.size() - 1 and host[k + 1][0] <= g[0]:
				k += 1
			off.append(absf(g[c + 1] - host[k][c + 1]))
			seen[snappedf(g[c + 1], 0.1)] = true
		off.sort()
		w("%s: off by a median of %.3f s, 90 %% under %.3f, moved %s" % [CLOCKS[c], off[off.size() / 2], off[off.size() * 9 / 10], seen.size() > 10])


func _ready() -> void:
	log_name = "smelter"
	await enter(7828, "@up;", 120.0, int(OS.get_environment("MP_SLOT")))
	if mp.world_sync == null:
		w("no world")
		quit()
		return
	await meet("up", 150.0)
	var ms: Node = mp.world_sync.machines_sync
	if role == "host":
		var seen := {}
		for i in 700:   # until one of them is really at work
			if i >= 60 and seen.values().any(func(a: Array) -> bool: return a[0].size() > 5 or a[1].size() > 5):
				break
			await sleep(0.1)
			mp.factory_join()
			for key in ms._nodes:
				if ms._is_smelter(ms._nodes[key]):
					var a: Array = seen.get_or_add(key, [{}, {}])
					for c in 2:
						a[c][snappedf(ms._nodes[key].clock_position([0, 2][c]), 0.1)] = true
		var best := 0
		for key in seen:
			var m: int = seen[key][0].size() + seen[key][1].size()
			w("smelter %s moves %d %d" % [key, seen[key][0].size(), seen[key][1].size()])
			if m > best:
				best = m
				smelter = ms._nodes[key]
		if smelter: w("key=%s=" % ms._key("pelletizers", smelter))
	await meet("picked", 90.0)
	if role == "guest":
		smelter = ms._nodes.get(ms._local_key(FileAccess.get_file_as_string(dir + "/smelter_host.txt").get_slice("key=", 1).get_slice("=", 0)))
	if smelter == null:
		w("no smelter at work")
		await finish(10.0)
		return
	mp.world_sync.player.global_position = smelter.global_position + Vector3(0, 2, -5.0 if role == "host" else -6.0)
	await sleep(5.0)
	await meet("go")
	on = true
	await sleep(SECS)
	on = false
	var f := FileAccess.open(dir + "/clocks_%s.txt" % role, FileAccess.WRITE)
	f.store_string("\n".join(rows))
	f.close()
	await meet("written")
	if role == "guest":
		compare()
	await finish(20.0)
