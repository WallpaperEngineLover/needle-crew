extends "res://mods/needle_party/mp_testlib.gd"
# How drones fly on a guest. Fresh Day-0 game, two copies over 127.0.0.1, about 45 s.
# The host moves two sets of drones along circles at 12 m/s itself (their own flying is stopped),
# so the path is known: "near" with pads by the guest, "far" with pads 60 m away. The guest throws
# away one pose in ten, as a bad connection does. Two rounds:
#  by the guest: the far set flies next to the guest, 60 m from its pads
#  off:          the far set flies 100 m away
# Every frame each drone's step on the guest is checked against its speed.
# Out: MP_SYNC/drone_<role>.txt. Pass: 0 jumps, only the far set in "off" may have one or two (two
# lost poses in a row), and moving in over 95 % of the frames.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest and a separate APPDATA each.
const N := 4
const SPEED := 12.0
const SPAWN := Vector3(13, 0, 6)
const FAR := Vector3(0, 0, 60)
var away := Vector3.ZERO
var clock := 0.0
var on := false
var last := {}
var last_us := 0
var got := {}
var lost := 0


func drones() -> Array:
	return mp.world_sync.builds.get("hay_drones")


func is_far(d: Node) -> bool:
	return (d as Node3D).global_position.distance_to(SPAWN) > 40.0


func _process(delta: float) -> void:
	if mp == null or mp.world_sync == null or mp.world_sync.builds == null:
		return
	if role == "host":
		clock += delta
		for i in drones().size():
			var d: Node = drones()[i]
			var a := clock * SPEED / 8.0 + i
			d.set("_parked", false)
			(d.get("_model") as Node3D).position = away + Vector3(cos(a) * 8.0, 6.0, sin(a) * 8.0) if is_far(d) else Vector3(cos(a) * 8.0, 6.0, sin(a) * 8.0)
		return
	var ms: Node = mp.world_sync.machines_sync
	if ms != null:
		var kept := []
		for e in ms._pose_queue:
			if int(e[2]) % 10 == 3:
				lost += 1
			else:
				kept.append(e)
		ms._pose_queue = kept
	if not on:
		return
	var now := Time.get_ticks_usec()
	var dt := (now - last_us) / 1000000.0
	last_us = now
	for d in drones():
		var at: Vector3 = (d.get("_model") as Node3D).position
		if last.has(d) and dt < 0.1:
			var go: float = at.distance_to(last[d])
			var g: Array = got.get_or_add("far" if is_far(d) else "near", [0, 0, 0, 0.0])
			g[0] += 1
			if go > 0.001:
				g[1] += 1
			if go > SPEED * dt * 3.0 + 0.3:
				g[2] += 1
				g[3] = maxf(g[3], go)
		last[d] = at


func round_at(tag: String, off: Vector3) -> void:
	away = off
	await sleep(3.0)
	if role == "guest":
		last.clear()
		got.clear()
		last_us = Time.get_ticks_usec()
		on = true
		await sleep(8.0)
		on = false
		for k in got:
			var g: Array = got[k]
			w("%s, %s set: %d frames x drones, moving in %d%%, jumps=%d, worst %.2f m (poses lost %d)" % [tag, k, g[0],
				100 * g[1] / maxi(g[0], 1), g[2], g[3], lost])
	await meet(tag)


func _ready() -> void:
	process_priority = -50
	log_name = "drone"
	plain = true
	var t := await enter(7793, "ready", 100.0)
	w("ready after %ss" % t)
	mp.world_sync.builds.get("grid").set("unmetered", true)
	await meet("in")
	if role == "host":
		for i in N * 2:
			var k := i / N
			var d: Node = mp.world_sync.builds.call("add_hay_drone", SPAWN + Vector3(i * 4, 0, 8) + (FAR if k == 1 else Vector3.ZERO), 0.0)
			d.set_process(false)
			d.set_physics_process(false)
	await sleep(4.0)
	w("drones here %d, stopped %s" % [drones().size(), drones().all(func(d): return not d.is_processing() and not d.is_physics_processing())])
	await round_at("by the guest", -FAR)
	await round_at("off", FAR * 0.6)
	w("end")
	await wait_for(other, "end", 30.0)
	await sleep(0.5)
	get_tree().quit()
