extends "res://mods/needle_party/mp_itemflytest.gd"
# How smoothly thrown hay flies for a guest. Fresh Day-0 game, two copies over 127.0.0.1, about 50 s. The host
# throws a hay wad every 0.2 s past the guest, for 20 s; half of them hit a row of depots on the way.
# Out: MP_SYNC/path_<role>.txt: item, usec, x, y, z in every frame. python3 dev/throw_paths.py <MP_SYNC> compares
# the two. With a copy of the mod run through dev/count_bytes.py, fly_<role>.txt has the bytes of the moves.
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT, and MP_JOIN for dev/slowline.py in between.

const FROM := Vector3(20, 3, 40)
var seen := {}
var measuring := false
var path_file: FileAccess


func _process(_delta: float) -> void:
	if not measuring:
		return
	for it in props().items:
		if is_instance_valid(it) and it.is_inside_tree() and String(it.item_id) == "hay_wad" and it.has_meta("mp_id"):
			var at: Vector3 = it.global_position
			if absf(at.z - FROM.z) < 12.0 and absf(at.x - FROM.x) < 30.0:
				seen[it] = true
				path_file.store_line("%d %d %.4f %.4f %.4f" % [int(it.get_meta("mp_id")), Time.get_ticks_usec(), at.x, at.y, at.z])


func _ready() -> void:
	Engine.max_fps = 60
	await enter(7814, "@up;")
	await meet("up")
	mp.world_sync.world.get("player").global_position = FROM + Vector3(6, -2, 7 if role == "guest" else 30)
	await sleep(3.0)
	if role == "host":
		for i in 3:
			mp.world_sync.builds.add_depot(FROM + Vector3(11, -3, -8 + i * 1.0), 0.0)
	await sleep(3.0)
	await meet("go")
	if "nb" in mp:
		mp.nb.clear()
	path_file = FileAccess.open(dir + "/path_" + role + ".txt", FileAccess.WRITE)
	measuring = true
	if role == "host":
		for i in 100:
			var b: RigidBody3D = props().call("spawn", "hay_wad", Transform3D(Basis(), FROM + Vector3(0, 0, 0.0 if i % 2 else 4.0)), {})
			if i == 0:
				w("wad: damp %.2f %.2f, gravity x %.2f, steps %d" % [b.linear_damp, b.angular_damp, b.gravity_scale, Engine.physics_ticks_per_second])
			b.linear_velocity = Vector3(5.0 + (i % 5), 6.0 + (i % 3), 0)
			b.angular_velocity = Vector3(0, 0, -4)
			await sleep(0.2)
	else:
		await sleep(20.0)
	await sleep(1.5)
	measuring = false
	path_file.close()
	w("thrown: %d wads" % seen.size())
	if "nb" in mp:
		for k in mp.nb:
			if "_prop_" in k:
				w("%s %s" % [k, mp.nb[k]])
	await meet("end")
	get_tree().quit()
