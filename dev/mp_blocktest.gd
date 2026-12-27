extends "res://mods/needle_party/mp_testlib.gd"
# Does a guest see "OUTFEED BLOCKED" when the host does? The host loads MP_SLOT (a save with machines at work, SPOT is
# where both stand), tells every machine on the factory core for 14 s that its outfeed is blocked, then frees them.
# ~75 s. Out: MP_SYNC/block_<role>.txt. Pass: the BLOCKED and the FREE lines are the same on both sides but for the
# time at the head of the line, with some "OUTFEED BLOCKED" in the first and none in the second.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
const SPOT := Vector3(20, 2, -21)
const G := ["pulpers", "compressors", "papers", "wrappers", "briquette_presses"]


func signs(tag: String) -> void:
	var ms: Node = mp.world_sync.machines_sync
	for k in ms._nodes:
		var n: Variant = ms._nodes[k]
		if ms._group[k] in G and is_instance_valid(n) and ms._runs_on_core(n) and n.global_position.distance_to(SPOT) < 30.0:
			w("%s\t%s\t%s\t%s" % [tag, k, n.get_script().resource_path.get_file(), n.alert_reason().left(16)])


func _ready() -> void:
	log_name = "block"
	await enter(7839, "@up;", 120.0, int(OS.get_environment("MP_SLOT")))
	await meet("up", 150.0)
	mp.world_sync.player.global_position = SPOT
	await sleep(6.0)
	await meet("go")
	var ms: Node = mp.world_sync.machines_sync
	var t := 0.0
	while t < 14.0:
		if role == "host":
			for k in ms._nodes:
				var n: Variant = ms._nodes[k]
				if ms._group[k] in G and is_instance_valid(n) and ms._runs_on_core(n):
					ClassDB.class_call_static(&"FactoryCoreApi", &"set_cond", 0, n.get("_core"), ms._core_no("C_OUT_BLOCKED"), true)
					if "_out_blocked" in n:
						n.set("_out_blocked", true)
		await sleep(0.1)
		t += 0.1
	signs("BLOCKED")
	await meet("free")
	if role == "host":
		for k in ms._nodes:
			var n: Variant = ms._nodes[k]
			if ms._group[k] in G and is_instance_valid(n) and ms._runs_on_core(n):
				ClassDB.class_call_static(&"FactoryCoreApi", &"set_cond", 0, n.get("_core"), ms._core_no("C_OUT_BLOCKED"), false)
				if "_out_blocked" in n:
					n.set("_out_blocked", false)
	await sleep(6.0)
	signs("FREE")
	await finish(20.0)
