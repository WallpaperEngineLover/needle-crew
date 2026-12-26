extends Node
# How items fly on a guest in a busy yard. Fresh Day-0 game, two copies over 127.0.0.1, about 65 s.
# The host counts as over Steam, 700 buckets far off never lie still, and it drops 6 buckets from
# 8 m next to the guest every 2 s. The guest logs every frame of the ones in the air.
# Out: MP_SYNC/fly_<role>.txt. Pass: the longest stand in mid-air under 250 ms (the playback delay), the fall takes about as
# long as on the host (1.2 s); the bucket
# the host then carries past is always seen, within 2.5 m of its farmer. MP_PORT for two pairs side by side.
# Run as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
var other := ""
var port := 7805
var busy: Array = []
var falls := {}   # item -> [last y, ms it last moved, ms seen high, ms reached the ground, longest stand, frames, jumps]
var clock := 0.0
const DROP := Vector3(30, 8, 30)


func w(s) -> void:
	o.store_line("%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/fly_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func props() -> Node:
	return mp.world_sync.world.get("props")


func watch() -> void:
	var now := Time.get_ticks_msec()
	for it in props().items:
		if not is_instance_valid(it) or not it.is_inside_tree() or String(it.item_id) != "bucket":
			continue
		var at: Vector3 = it.global_position
		if absf(at.x - DROP.x) > 6.0 or absf(at.z - DROP.z) > 6.0:
			continue
		if not falls.has(it):
			if at.y > 6.0:
				falls[it] = [at.y, now, now, 0, 0, 0, 0]
			continue
		var f: Array = falls[it]
		if int(f[3]) > 0:
			continue
		f[5] += 1
		if absf(at.y - float(f[0])) > 0.002:
			if absf(at.y - float(f[0])) > 1.0:
				f[6] += 1
				w("jump: %.2f to %.2f m, %d ms after it came, last moved %d ms ago" % [f[0], at.y, now - int(f[2]), now - int(f[1])])
			f[1] = now
		f[4] = maxi(int(f[4]), now - int(f[1]))
		f[0] = at.y
		if at.y < 1.0:
			f[3] = now


func _process(delta: float) -> void:
	if mp == null or mp.world_sync == null or o == null:
		return
	clock += delta
	for i in busy.size():
		if is_instance_valid(busy[i]):
			busy[i].global_position = Vector3(-60 + (i % 35) * 1.0, 3.0 + sin(clock * 3.0 + i) * 0.4, -60 + (i / 35) * 1.0)
	watch()


# The host walks past the guest with a bucket in its hands.
func carried() -> void:
	w("carry")
	await wait_for(other, "carry", 20.0)
	var pl: Node3D = mp.world_sync.world.get("player")
	if role == "host":
		var b: Node3D = props().call("spawn", "bucket", Transform3D(Basis(), pl.global_position + Vector3(0, 1, -1)), {})
		await sleep(0.5)
		pl.get("carry").call("take", b)
		w("carried: held %s" % b.call("is_held"))
	var worst := 0.0
	var sum := 0.0
	var n := 0
	var unseen := 0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 7000:
		await get_tree().process_frame
		var secs := (Time.get_ticks_msec() - t0) / 1000.0
		if role == "host":
			pl.global_position = DROP + Vector3(-8 + secs * 2.5, -7, -4)
			continue
		if secs < 3.0:
			continue
		n += 1
		var held: Array = mp.world_sync.props_sync.held_by(1)
		if held.is_empty() or not (held[0] as Node3D).is_visible_in_tree():
			unseen += 1
			continue
		var d: float = (held[0] as Node3D).global_position.distance_to((mp.world_sync.avatars[1] as Node3D).global_position)
		worst = maxf(worst, d)
		sum += d
	if role == "guest":
		w("carried: %d frames, not seen in %d, from the farmer on average %.2f m, worst %.2f m" % [n, unseen, sum / maxi(n - unseen, 1), worst])


# Our name, the log, and into a fresh Day-0 game: the host starts it, the guest joins once the host's
# log says `up`.
func enter(default_port: int, up: String) -> void:
	role = OS.get_environment("MP_SELFTEST")
	other = "guest" if role == "host" else "host"
	dir = OS.get_environment("MP_SYNC")
	port = int(OS.get_environment("MP_PORT")) if OS.has_environment("MP_PORT") else default_port
	o = FileAccess.open(dir + "/fly_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(port)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", up, 60.0)
		mp.join("127.0.0.1", int(OS.get_environment("MP_JOIN")) if OS.has_environment("MP_JOIN") else port)
	var t := 0.0
	while t < 60.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5


func meet(word: String, limit := 60.0) -> void:
	w("@" + word + ";")
	await wait_for(other, "@" + word + ";", limit)


func build_keys() -> Array:
	var out: Array = mp.world_sync._scan_builds().keys()
	out.sort()
	return out


func _ready() -> void:
	await enter(7805, "ready")
	mp.world_sync.world.get("player").global_position = DROP + Vector3(3 if role == "guest" else -40, -7, 3)
	w("ready")
	await wait_for(other, "ready", 60.0)
	await sleep(2.0)
	if role == "host":
		mp.over_steam = true
		for i in 700:
			var b: RigidBody3D = props().call("spawn", "bucket", Transform3D(Basis(), Vector3(-60 + (i % 35) * 1.0, 3.0, -60 + (i / 35) * 1.0)), {})
			b.freeze = true
			busy.append(b)
		await sleep(5.0)
		for k in 6:
			for i in 6:
				props().call("spawn", "bucket", Transform3D(Basis(), DROP + Vector3(i * 0.8 - 2, 0, 0)), {})
			await sleep(2.0)
	else:
		await wait_for("host", "dropped", 60.0)
	w("dropped")
	await sleep(2.0)
	var stands: Array = []
	var times: Array = []
	var frames := 0
	var jumps := 0
	var never := 0
	for f in falls.values():
		if int(f[3]) == 0:
			never += 1   # came down on top of another one
			continue
		stands.append(f[4])
		frames += f[5]
		jumps += f[6]
		times.append(int(f[3]) - int(f[2]))
	stands.sort()
	times.sort()
	w("fly: %d falls seen, %d never down, stands in mid-air ms median %s worst %s, fall ms median %s worst %s, %d jumps in %d frames, items here %d" % [
		falls.size(), never, stands[stands.size() / 2] if stands else -1, stands[-1] if stands else -1,
		times[times.size() / 2] if times else -1, times[-1] if times else -1, jumps, frames, props().items.size()])
	await carried()
	w("end")
	await wait_for(other, "end", 10.0)
	await sleep(0.5)
	get_tree().quit()
