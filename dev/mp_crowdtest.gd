extends "res://mods/needle_party/mp_nettest.gd"
# Everybody builds at once, on a real yard if there is one. A host and two guests (or one). The host loads the save in
# slot MP_SLOT, without it the yard of mp_nettest.gd. For MP_MINUTES (2) each of them lays belt lines
# and pipes high over the yard, takes pieces out, puts splitters in and takes whole lines down.
# With MP_PART=idle: one gas plant by a guest, then nobody builds. Count "rx builds_list_ask" in the
# host's mp_trace: a repair that never ends asks every 10 s. Then every part and value of every machine on
# the guest against the host's ("same:"; compare with an older version, running counters are always off).
# Out: MP_SYNC/fly_<role>.txt.
#  gone:  pieces of our own that went away without us (looked for 5 times a second). Pass: 0
#  lists: all have the same number and the same "list" at the end
#  frames over 80 ms: the whole game stood
#  stops: how often an item in flight stood still for 0.15 s or more and then flew on, and jumps of
#         over 1.5 m in a frame. The host's numbers are the game's own
# Run as mods/needle_party/mp_selftest.gd, with mp_nettest.gd and mp_itemflytest.gd beside it,
# MP_SELFTEST=host|guest|guest2 and a separate APPDATA each. MP_GUESTS (1 or 2), MP_PORT, and MP_JOIN: the port the
# guests join, for dev/slowline.py in between.

var own := {}      # building key -> its row, what we put up and still want
var gone := 0
var watched := {}  # item -> [where, msec it last moved, how fast it was]
var measuring := false
var stops: Array = []
var jumps := 0
var odd := {}
var last_frame := -1000000
var hitches: Array = []
var moving := 0
var lines: Array = []
var gap := 0.0


func _process(delta: float) -> void:
	super(delta)
	if not measuring:
		return
	var took := Time.get_ticks_msec() - last_frame
	last_frame = Time.get_ticks_msec()
	if took > 80 and took < 100000:
		hitches.append(took)
		watched.clear()
		return
	var now := Time.get_ticks_msec()
	var here: Vector3 = mp.world_sync.world.get("player").global_position
	for it in props().items:
		if not is_instance_valid(it) or not it.is_inside_tree() or it.is_held():
			continue
		var at: Vector3 = it.global_position
		if at.distance_squared_to(here) > 1600.0:
			watched.erase(it)
			continue
		var e: Array = watched.get_or_add(it, [at, now, 0.0])
		var d: float = at.distance_to(e[0])
		if d < 0.002:
			continue
		var ms: int = now - e[1]
		var speed := d / maxf(delta, 0.001)
		if d > 1.5 and ms < 1000:
			jumps += 1
			odd[String(it.item_id) + " jump"] = int(odd.get(String(it.item_id) + " jump", 0)) + 1
		if ms >= 150 and ms < 2500 and e[2] > 2.0 and speed > 2.0:
			stops.append(ms)
			odd[String(it.item_id) + " stop"] = int(odd.get(String(it.item_id) + " stop", 0)) + 1
		moving += 1
		watched[it] = [at, now, speed]


func names() -> Array:
	return ["host", "guest", "guest2"].slice(0, 1 + int(OS.get_environment("MP_GUESTS")) if OS.has_environment("MP_GUESTS") else 3)


func all_at(word: String, limit := 90.0) -> void:
	w("@" + word + ";")
	for r in names():
		if r != role:
			await wait_for(r, "@" + word + ";", limit)


func mine(change: Callable) -> void:
	var ws: Node = mp.world_sync
	while ws._applying_builds:
		await get_tree().process_frame
	var was: Dictionary = ws._scan_builds()
	change.call()
	var now: Dictionary = ws._scan_builds()
	for k in was:
		if not now.has(k):
			own.erase(k)
	for k in now:
		if not was.has(k):
			own[k] = 0


func look() -> void:
	while true:
		await sleep(0.2)
		if mp.world_sync == null or mp.world_sync._applying_builds:
			continue
		var have: Dictionary = mp.world_sync._scan_builds()
		for k in own:
			if have.has(k):
				own[k] = 0
			else:
				own[k] += 1
				if own[k] == 3:
					gone += 1
					w("GONE: %s" % k)


func work(secs: float) -> void:
	var b: Node = mp.world_sync.builds
	var me := names().find(role)
	var until := Time.get_ticks_msec() + int(secs * 1000)
	var n := 0
	while Time.get_ticks_msec() < until:
		var z := me * 60.0 - 60.0 + (n % 24) * 2.0
		var y := 14.0 + (n / 24) % 6 * 2.0
		var pieces: Array = []
		await mine(func() -> void:
			var line: int = b.new_line_id()
			for i in 6:
				pieces.append(b.add_conveyor(Vector3(i * 4, y, z), Vector3(i * 4 + 4, y, z), line)))
		await sleep(randf_range(0.2, 1.0))
		await mine(func() -> void:
			var line: int = b.new_line_id()
			for i in 3:
				b.add_water_main(Vector3(30 + i * 4, y, z), Vector3(34 + i * 4, y, z), line))
		await sleep(randf_range(0.2, 1.0))
		match n % 4:
			0:
				await mine(func() -> void: if is_instance_valid(pieces[3]): b.demolish_piece(pieces[3]))
			1:
				await mine(func() -> void: if is_instance_valid(pieces[1]): b.splice_compact_splitter(pieces[1], Vector3(6, y, z), PI * 0.5, false))
			2:
				await mine(func() -> void: if is_instance_valid(pieces[0]): b.demolish(pieces[0]))
			3:
				await mine(func() -> void: b.add_power_pole(Vector3(-8 - me * 3, 0, -80 - n), 0.0))
		n += 1
		await sleep(randf_range(0.3, 1.2))
	w("laid %d lines" % n)


# A guest puts one gas plant up and then nobody builds: the lists have to agree by themselves.
func idle(secs: float) -> void:
	var b: Node = mp.world_sync.builds
	if role == "guest":
		await mine(func() -> void: b.add_gas_plant(Vector3(-70, 0, -70), PI))
	var dirty := 0
	var looks := 0
	var until := Time.get_ticks_msec() + int(secs * 1000)
	while Time.get_ticks_msec() < until:
		await sleep(0.05)
		looks += 1
		dirty += 1 if mp.world_sync._builds_dirty else 0
	w("idle: the yard said it had changed in %d of %d looks" % [dirty, looks])


# Every machine as it stands here: which parts are drawn, where the parts are, what its fields say.
func machines() -> Dictionary:
	var ms: Node = mp.world_sync.machines_sync
	var out := {}
	for key in ms._nodes:
		var n: Variant = ms._nodes[key]
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var parts: Array = ms._parts_of(key)
		var ids: PackedInt32Array = ms._ids_of(key)
		var e := {"on": {}, "at": {}, "f": {}}
		for i in parts.size():
			if is_instance_valid(parts[i]):
				e["on"][ids[i]] = ms._flags_of(parts[i])
				e["at"][ids[i]] = parts[i].transform
		for f in ms._fields_of(String(ms._group.get(key, ""))):
			var v: Variant = ms._get_field(n, f)
			if v != null and not (v is Object) and f != "queued":
				e["f"][f] = v
		out[key] = e
	return out


# Three looks, 3 s apart: only what is wrong in all of them counts, the rest was on its way.
func same() -> void:
	var wrong := {}
	var all := 0
	for look in 3:
		await all_at("look%d" % look, 30.0)
		var here := machines()
		var f := FileAccess.open(dir + "/m_%s_%d.bin" % [role, look], FileAccess.WRITE)
		f.store_var(here)
		f.close()
		await all_at("looked%d" % look, 30.0)
		if role != "guest":
			continue
		await sleep(0.5)
		var there: Dictionary = FileAccess.open(dir + "/m_host_%d.bin" % look, FileAccess.READ).get_var()
		var off := 0
		all = 0
		for key in there:
			for what in ["on", "at", "f"]:
				for i in there[key][what]:
					all += 1
					var a: Variant = there[key][what][i]
					var b: Variant = here.get(key, {}).get(what, {}).get(i)
					var bad: bool = b == null or (a.origin.distance_to(b.origin) > 0.05 if what == "at" else a != b)
					if bad:
						off += 1
						if look == 0 or wrong.has([key, what, i]):
							wrong[[key, what, i]] = look + 1
		w("look %d: %d of %d differ" % [look, off, all])
		await sleep(2.5)
	if role == "guest":
		var kinds := {}
		for k in wrong:
			if wrong[k] == 3:
				var name := "%s %s %s" % [String(k[0]).get_slice("|", 0), k[1], k[2] if k[1] == "f" else ""]
				kinds[name] = kinds.get(name, 0) + 1
		w("same: wrong in all three looks: %s" % kinds)


func balls() -> void:
	while true:
		for i in 4:
			var it: RigidBody3D = props().call("spawn", "bucket", Transform3D(Basis(), Vector3(6 + i * 2, 5, 40)), {})
			if it != null:
				it.linear_velocity = Vector3(randf_range(-2, 2), 7, randf_range(4, 8))
				get_tree().create_timer(8.0).timeout.connect(func() -> void: if is_instance_valid(it): props().call("remove", it))
		await sleep(1.0)


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	port = int(OS.get_environment("MP_PORT")) if OS.has_environment("MP_PORT") else 7811
	var slot := int(OS.get_environment("MP_SLOT"))
	var secs := (float(OS.get_environment("MP_MINUTES")) if OS.has_environment("MP_MINUTES") else 2.0) * 60.0
	o = FileAccess.open(dir + "/fly_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(port)
		await sleep(1.0)
		SaveManager.block_save = true
		if slot > 0:
			SaveManager.begin_load(slot)
		else:
			SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "@up;", 240.0)
		await sleep(12.0 if role == "guest2" else 0.0)
		mp.join("127.0.0.1", int(OS.get_environment("MP_JOIN")) if OS.has_environment("MP_JOIN") else port)
	var t := 0.0
	while t < 240.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	w("in the yard after %.1f s" % t)
	if mp.world_sync == null:
		get_tree().quit()
		return
	if role == "host" and slot <= 0:
		yard()
		await sleep(1.0)
	if slot <= 0:
		mp.world_sync.world.get("player").global_position = Vector3(14 + names().find(role) * 2, 1, 34)
	await all_at("up", 240.0)
	w("%d buildings, %d items" % [mp.world_sync._scan_builds().size(), props().items.size()])
	if role == "host" and slot <= 0:
		balls()
		feed()
	await sleep(6.0 if OS.get_environment("MP_PART") != "idle" else 3.0)
	count_from_here()
	var t0 := Time.get_ticks_msec()
	measuring = true
	look()
	if OS.get_environment("MP_PART") == "idle":
		await idle(secs)
	else:
		await work(secs)
	var took := (Time.get_ticks_msec() - t0) / 1000.0
	measuring = false
	stops.sort()
	rates(took)
	w("flight: %d stops, median %d ms, worst %d ms, %d jumps, in %d moves" % [stops.size(), stops[stops.size() / 2] if stops else 0,
		stops[-1] if stops else 0, jumps, moving])
	w("flight, by kind: %s" % odd)
	hitches.sort()
	w("frames over 80 ms: %d, median %d, worst %d (not counted as flight)" % [hitches.size(), hitches[hitches.size() / 2] if hitches else 0, hitches[-1] if hitches else 0])
	if role == "host":
		w("reliable words there and back, ms: %s" % mp.way_ms)
	tables(took)
	await all_at("worked")
	if OS.get_environment("MP_PART") == "idle":
		await same()
	await sleep(15.0)
	var keys := build_keys()
	var f := FileAccess.open(dir + "/keys_" + role + ".txt", FileAccess.WRITE)
	f.store_string("\n".join(keys))
	f.close()
	w("gone: %d of our own %d, %d buildings, list %d" % [gone, own.size(), keys.size(), str(keys).hash()])
	await all_at("end", 30.0)
	await sleep(1.0)
	get_tree().quit()
