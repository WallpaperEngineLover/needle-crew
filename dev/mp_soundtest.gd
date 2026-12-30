extends "res://mods/needle_party/mp_testlib.gd"
# Does a guest hear the machines? The host loads MP_SLOT, both stand at two spots for 20 s each and count how often the
# game asks for each 3D sound (it notes the last time of each in Audio._last_play) and how long the loops run.
# Out: MP_SYNC/sound_<role>.txt. Pass: press_lock, press_hiss, pulper_start, pulper_slab, plastic_drop and rake_* about
# as often on the guest as on the host, and the same loops on. The *_land, item_drop, machine_feed,
# machine_thud, scan_*, hay_* ones come from the host (mp_sounds.gd): as often too, less a lost one now and then.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
var last := {}
var n := {}
var loops := {}
var voices := {}
var frames := 0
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
	for v in Audio.get("_loops"):
		var p: Variant = v if v is Node else (v.get("player") if v is Dictionary else null)
		if p != null and p.playing and p.stream != null:
			var name: String = p.stream.resource_path.get_file().get_basename()
			voices[name] = voices.get(name, 0) + 1
	frames += 1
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
		voices.clear()
		frames = 0
		started = false
		on = true
		await sleep(20.0)
		on = false
		for v in voices:
			voices[v] = snappedf(float(voices[v]) / frames, 0.1)
		w("at %s: %s | loops on (frames) %s | loop voices %s" % [spot, n, loops, voices])
	await finish(20.0)
