extends "res://mods/needle_party/mp_testlib.gd"
# Does a guest hear the machines? The host loads MP_SLOT, both stand at two spots for 20 s each and count how often the
# game asks for each 3D sound (it notes the last time of each in Audio._last_play) and how long the loops run.
# Out: MP_SYNC/sound_<role>.txt. Pass: press_lock, press_hiss, pulper_start, pulper_slab, plastic_drop and rake_* about
# as often on the guest as on the host, and the same loops on. A guest does not hear items land (wad_land, brick_land)
# nor most of a scanner's own sounds.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
var last := {}
var n := {}
var loops := {}
var on := false
var started := false


func _process(_d: float) -> void:
	if not on:
		return
	var lp: Dictionary = Audio.get("_last_play")
	for k in lp:
		if last.get(k) != lp[k]:
			if started:
				n[k] = n.get(k, 0) + 1
			last[k] = lp[k]
	started = true
	var ms: Node = mp.world_sync.machines_sync
	for g in [["wrappers", "_ring_gain"], ["silos", "_drive_gain"], ["compressors", "_press_gain"], ["pulpers", "_churn_gain"]]:
		for m in ms._list(g[0]):
			if g[1] in m and float(m.get(g[1])) > -60.0:
				loops[g[1]] = loops.get(g[1], 0) + 1


func _ready() -> void:
	log_name = "sound"
	await enter(7845, "@up;", 120.0, int(OS.get_environment("MP_SLOT")))
	await meet("up", 150.0)
	for spot in [Vector3(20, 2, -16), Vector3(-20, 2, -8)]:
		mp.world_sync.player.global_position = spot
		await sleep(6.0)
		await meet("go%s" % spot)
		last.clear()
		n.clear()
		loops.clear()
		started = false
		on = true
		await sleep(20.0)
		on = false
		w("at %s: %s | loops on (frames) %s" % [spot, n, loops])
	await finish(20.0)
