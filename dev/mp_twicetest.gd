extends "res://mods/needle_party/mp_haylib.gd"
# The host leaves with a guest in the yard, stays in it and hosts again: does the guest see every item on the second
# visit, and are far machines drawn as the game has it? The host loads MP_SLOT (a factory). ~100 s.
# Out: MP_SYNC/twice_<role>.txt. Pass: each line with SAME says "ok", one per side.


func items() -> int:
	return mp.world_sync.props_sync.props.items.filter(func(i: Variant) -> bool: return is_instance_valid(i)).size()

func far() -> int:
	var n := 0
	for m in mp.world_sync.machines_sync._lod_static("_watched"):
		n += 1 if m.get("gate") != null and float(m["gate"]) == INF else 0
	return n

func _ready() -> void:
	log_name = "twice"
	plain = true
	await enter(7912, "@up;", 90.0, int(OS.get_environment("MP_SLOT")))
	await meet("up", 90.0)
	var host := role == "host"
	await sleep(4.0)
	await meet("go")
	if host:
		var was := far()   # some are without a limit in the game itself
		w("seen from the guest's place: %d" % was)
		mp.leave()
		mp._stop_world_sync()
		var watched: Array = mp._game_class("MachineLod").get("_watched")
		var left := watched.filter(func(m: Dictionary) -> bool: return m.get("gate") != null and float(m["gate"]) == INF).size()
		w("SAME drawn far %s: %d -> %d" % ["ok" if left < was else "WRONG", was, left])
		await meet("left")
		await sleep(2.0)
		w("sync anew: %s" % (mp.world_sync != null))
		mp.host(port + 100)
		await sleep(1.0)
		w("items %d, known %d" % [items(), mp.world_sync.props_sync._by_id.size()])
		await meet("again")
		await meet("in", 60.0)
		w("items at the end %d" % items())
		await meet("done")
	else:
		w("items first %d" % items())
		while mp.phase == mp.Phase.IN_WORLD:
			await sleep(0.2)
		await meet("left")
		await meet("again", 60.0)
		mp.join("127.0.0.1", port + 100)
		var t := 0.0
		while t < 50.0 and mp.phase != mp.Phase.IN_WORLD:
			await sleep(0.2)
			t += 0.2
		await sleep(4.0)
		w("SAME second visit %s: items %d, phase %s" % ["ok" if items() > 20 else "WRONG", items(), mp.Phase.keys()[mp.phase]])
		await meet("in", 60.0)
		await meet("done")
	quit()
