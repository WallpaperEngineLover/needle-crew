extends Node
# Do both sides still have the same yard after a busy session? Fresh Day-0 game, two copies over
# 127.0.0.1, about 110 s.
#  water:  five wells and drums per side; that side runs a line to each with one kind of part in it
#          (none, valve, pump, splitter, underground). Then the guest turns the host's valve down.
#  stress: both build and take down at random at once, in the same corner, for 12 s
#  broken: the guest loses 60 poles and gets 60 others without the host hearing of it
#  written: 100 poles whose rows the host's list writes differently, as another build might, and a pulper with
#          a power tag between them. The tag is still there on both sides afterwards.
#  anew:   a pulper with tag, paint, unplugged, clock at 50%, group and two needles in its clock socket is
#          built anew by a change from the other PC, first on the host, then on the guest. All of it is
#          still there on both sides and the needles in stock are the same as before. Nor do they change by
#          the clock of a machine the guest lacks, and the needle in its drawer is not reported lost.
#  order:  the host tags a new pulper and its tables go out at once: the guest has the tag. The guest builds
#          it anew: its tables count as agreed. The guest puts another pulper there, turned, and has the
#          needles of the socket back: none in the host's. The guest takes that one down with needle 5 in
#          its drawer: lost_index is 5 on the host.
#  turn:   the guest turns a pulper with clock 50% and a needle in its socket on its spot, as the game's
#          move does: the host has both. Then the guest moves it with needle 5 in its drawer: the host
#          reports nothing lost. The host sets a tag in the frame after a rebuild: the guest has it.
#  hay:    300 buckets thrown down, how full they are and, where they lie on both sides
# Out: MP_SYNC/desync_<role>.txt. Pass: the same water, the same valve, 0 buildings differ after
# stress and after broken (with the time the repair took), 0 buckets missing or more than 0.3 m off,
# and of the 100 poles never more than 24 gone at once.
# Run as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
const PORT := 7794
const PARTS := ["none", "valve", "pump", "splitter", "underground"]
var other := ""
var rng := RandomNumberGenerator.new()


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/desync_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func builds() -> Node:
	return mp.world_sync.builds


func meet(word: String) -> void:
	w("@" + word)
	await wait_for(other, "@" + word, 60.0)


func put_file(name: String, v: Variant) -> void:
	var f := FileAccess.open(dir + "/" + name + "_" + role + ".tmp", FileAccess.WRITE)
	f.store_var(v)
	f.close()
	DirAccess.rename_absolute(dir + "/" + name + "_" + role + ".tmp", dir + "/" + name + "_" + role + ".bin")


func their_file(name: String) -> Variant:
	var path := dir + "/" + name + "_" + other + ".bin"
	for i in 60:
		if FileAccess.file_exists(path):
			return FileAccess.open(path, FileAccess.READ).get_var()
		await sleep(0.25)
	return null


func line(i: int) -> void:
	var from: Vector3 = builds().get("boreholes")[i].call("water_port")
	var p: Node = builds().get("pulpers")[i]
	var port: Node3D = p.call("add_tap", Vector3(-0.55, 0.78, 0.4), Vector3.LEFT, true)
	var tap := port.global_position
	var part: String = PARTS[i % PARTS.size()]
	var c := from + Vector3(6, 0, 0)
	var half := {"none": 0.0, "valve": 0.5, "pump": 1.0, "splitter": Cfg.PIPE_SPLITTER_PORT_R, "underground": 2.0}[part] as float
	var rows: Array = []
	if part == "none":
		rows.append({"type": "water_main", "a": from, "b": tap, "paid": 0.0})
	else:
		var a := c - Vector3(half, 0, 0)
		var b := c + Vector3(half, 0, 0)
		rows.append({"type": "water_main", "a": from, "b": a, "paid": 0.0})
		rows.append({"type": "water_main", "a": b, "b": tap, "paid": 0.0})
		match part:
			"valve":
				rows.append({"type": "pipe_valve", "position": c, "up": Vector3.UP, "fwd": Vector3.RIGHT, "setting": 0, "paid": 0.0})
			"pump":
				rows.append({"type": "pipe_pump", "tier": 1, "position": c, "up": Vector3.UP, "fwd": Vector3.RIGHT, "paid": 0.0})
			"splitter":
				var made: Array = builds().call("add_rows", [{"type": "water_splitter", "position": c, "yaw": 0.0, "paid": 0.0, "port_r": Cfg.PIPE_SPLITTER_PORT_R}])
				var ports: Array = made[0].call("water_ports").map(func(n): return n.global_position)
				ports.sort_custom(func(m, n): return m.distance_to(from) < n.distance_to(from))
				rows = [{"type": "water_main", "a": from, "b": ports[0], "paid": 0.0}, {"type": "water_main", "a": ports[-1], "b": tap, "paid": 0.0}]
				if i == PARTS.find("splitter"):
					w("splitter at %s, ports %s" % [c, ports])
			"underground":
				rows.append({"type": "underground_pipe", "a": a, "b": b, "paid": 0.0})
	builds().call("add_rows", rows)
	p.call("commit_tap", port)
	mp.world_sync._builds_dirty = true


func water(tag: String) -> void:
	var out := PackedStringArray()
	for i in builds().get("pulpers").size():
		var p: Node = builds().get("pulpers")[i]
		out.append("%s/%s=%.2f" % ["host" if i < PARTS.size() else "guest", PARTS[i % PARTS.size()], p.get("water")])
	w("%s: %s" % [tag, ", ".join(out)])


func valves() -> Array:
	return builds().get("extras").filter(func(n): return is_instance_valid(n) and n is PipeValve)


func compare(tag: String) -> void:
	put_file(tag, mp.world_sync._scan_builds().keys())
	var theirs: Variant = await their_file(tag)
	var mine: Dictionary = mp.world_sync._scan_builds()
	var only := PackedStringArray()
	for k in theirs:
		if not mine.has(k):
			only.append(k)
	w("%s: %d buildings here, %d there, %d of theirs missing here %s" % [tag, mine.size(), theirs.size(), only.size(), str(only.slice(0, 4))])


func corner() -> Vector3:
	return Vector3(rng.randi_range(0, 12) * 2.0 - 50.0, 0, rng.randi_range(0, 12) * 2.0 + 60.0)


func stress(secs: float) -> void:
	var end := Time.get_ticks_msec() + int(secs * 1000)
	var made := 0
	var gone := 0
	while Time.get_ticks_msec() < end:
		var at := corner()
		match rng.randi_range(0, 5):
			0: builds().call("add_power_pole", at, 0.0)
			1: builds().call("add_conveyor", at + Vector3.UP, at + Vector3(2, 1, 0))
			2: builds().call("add_scanner", at, 0.0)
			3: builds().call("add_water_main", at + Vector3.UP * 0.5, at + Vector3(0, 0.5, 2))
			4, 5:
				var near: Array = builds().call("every_placed").filter(func(n): return is_instance_valid(n) and not n.is_queued_for_deletion() \
					and "global_position" in n and stress_zone(n))
				if not near.is_empty():
					builds().call("demolish", near[rng.randi() % near.size()])
					gone += 1
		made += 1
		await sleep(0.12)
	w("stress: %d steps, %d taken down" % [made, gone])


func stress_zone(n: Node) -> bool:
	var at: Vector3 = n.get("a") if n.get("a") is Vector3 else (n as Node3D).global_position
	return at.x < -24.0 and at.z > 58.0


func buckets() -> Dictionary:
	var out := {}
	for it in mp.world_sync.world.get("props").items:
		if is_instance_valid(it) and String(it.item_id) == "bucket" and it.has_meta("mp_id"):
			out[int(it.get_meta("mp_id"))] = [(it as Node3D).global_position, int(it.get("stored"))]
	return out


func far_poles() -> Dictionary:
	var out := {}
	for n in builds().get("power_poles"):
		if is_instance_valid(n) and not n.is_queued_for_deletion() and (n as Node3D).global_position.z < -100.0:
			out[n.get_instance_id()] = true
	return out


func pulper_at(at: Vector3) -> Node3D:
	for n in builds().get("pulpers"):
		if is_instance_valid(n) and not n.is_queued_for_deletion() and (n as Node3D).global_position.distance_to(at) < 1.0:
			return n
	return null


func written() -> void:
	await meet("repaired")
	var ws: Node = mp.world_sync
	var spot := Vector3(-90, 0, -160)
	if role == "host":
		builds().call("add_pulper", spot, 0.0)
		await sleep(0.5)
		builds().get("tags").call("set_tag", pulper_at(spot), 1)
		for i in 100:
			builds().call("add_power_pole", Vector3(-60 - (i % 20) * 3, 0, -110 - (i / 20) * 3), 0.0)
	var t := 0.0
	while far_poles().size() < 100 and t < 20.0:
		await sleep(0.5)
		t += 0.5
	await sleep(2.0)
	await meet("far poles")
	if role == "host":
		for k in ws._bkeys.keys():
			var at: Variant = ws._bkeys[k].get("position")
			if at is Vector3 and at.z < -100.0:
				ws._bkeys[k + "|other=1"] = ws._bkeys[k]
				ws._bkeys.erase(k)
	else:
		var first := far_poles()
		var least := first.size()
		var drum := pulper_at(spot).get_instance_id()
		var end := Time.get_ticks_msec() + 25000
		while Time.get_ticks_msec() < end:
			await sleep(0.1)
			least = mini(least, far_poles().size())
		var now := far_poles()
		var kept := first.keys().filter(func(k): return now.has(k)).size()
		w("written: pulper rebuilt=%s" % (pulper_at(spot).get_instance_id() != drum))
		w("written: %d poles, at the least %d stood, %d in the end, %d of them never touched" % [first.size(), least, now.size(), kept])
	w("written: tag of the pulper %d" % builds().get("tags").call("tag_of", pulper_at(spot)))
	await meet("written done")


func about(at: Vector3) -> String:
	var n := pulper_at(at)
	var b := builds()
	var c: Object = b.get("clocks")
	return "tag %d, colour %d, unplugged %s, clock %.2f, group %d, needles %s, stock %d" % [b.get("tags").call("tag_of", n),
		b.get("machine_paint").call("swatch_of", n), b.get("plugs").call("unplugged", n), c.call("clock_of", n),
		b.get("groups").call("group_of", n), c.call("needles_of", n), Array(GameState.needle_stock).reduce(func(a, x): return a + x, 0)]


func anew() -> void:
	var at := Vector3(-90, 0, -190)
	var ws: Node = mp.world_sync
	if role == "host":
		builds().call("add_pulper", at, 0.0)
		await sleep(3.0)
		var n := pulper_at(at)
		builds().get("tags").call("set_tag", n, 2)
		builds().get("machine_paint").call("set_swatch", n, 3)
		builds().get("plugs").call("unplug", n)
		builds().get("groups").call("rejoin", [n], 7, {"bp": "x", "name": "x", "mk": 1})
		n.set_meta("clock_needles", [[1, 1], [2, 1]])
		var c: Object = builds().get("clocks")
		c.call("add_socket", n, Transform3D(Basis(), Vector3(0, 1, 0)))
		c.call("set_clock", n, 0.5)
	await sleep(6.0)
	await meet("anew set")
	w("anew: before: " + about(at))
	var told := [0]
	GameState.needle_lost.connect(func(_a = null, _b = null, _c = null, _d = null, _e = null): told[0] += 1)
	for who in ["host", "guest"]:
		var id := pulper_at(at).get_instance_id()
		pulper_at(at).set("pending_needles", PackedInt32Array([5]))
		await meet("anew go " + who)
		if role != who:
			var row: Dictionary = pulper_at(at).to_dict()
			mp._rx_builds.rpc([row], [row])
		await sleep(4.0)
		await meet("anew did " + who)
		w("anew: %s, built anew here=%s: %s" % [who, pulper_at(at).get_instance_id() != id, about(at)])
	if role == "guest":
		builds().get("machine_paint").call("set_swatch", pulper_at(at), 4)
	else:
		await sleep(0.1)
		var row: Dictionary = pulper_at(at).to_dict()
		mp._rx_builds.rpc([row], [row])
	await sleep(4.0)
	await meet("anew edited")
	w("anew: painted while the other one built: " + about(at))
	w("anew: needles said to be lost %d, lost_index %d" % [told[0], GameState.lost_index])
	if role == "guest":
		var d: Dictionary = builds().get("clocks").call("to_dict")
		d["rows"].append([Vector3(-90, 0, -230), 0.5, [[3, 1], [4, 1]], Transform3D(), 0.0])
		ws.tables_sync.on_table(1, "clocks", d)
		w("anew: clock of a machine not here yet: " + about(at))
	await meet("anew done")


func order() -> void:
	var at := Vector3(-90, 0, -230)
	var ws: Node = mp.world_sync
	GameState.lost_index = -1
	await meet("order go")
	if role == "host":
		while ws._applying_builds:
			await get_tree().process_frame
		builds().call("add_pulper", at, 0.0)
		var n := pulper_at(at)
		builds().get("tags").call("set_tag", n, 3)
		n.set_meta("clock_needles", [[1, 1]])
		builds().get("clocks").call("add_socket", n, Transform3D(Basis(), Vector3(0, 1, 0)))
		ws._builds_dirty = true
		ws.tables_sync.send_changes()
	await sleep(4.0)
	w("order: tag before its pulper: " + about(at))
	await meet("order tagged")
	if role == "guest":
		var row: Dictionary = pulper_at(at).to_dict()
		var sync: Node = ws.tables_sync
		ws.on_builds([row], [row])
		await get_tree().process_frame
		await get_tree().process_frame
		w("order: agreed after building anew=%s" % ["tags", "plugs", "clocks"].all(func(t): return sync._hash[t] == sync._dict_of(t).hash()))
		await sleep(1.0)
		var turned: Dictionary = row.duplicate(true)
		turned["yaw"] = 1.5
		mp._rx_builds.rpc_id(1, [turned], [row])
	await sleep(3.0)
	await meet("order turned")
	if role == "host":
		w("order: another one in its place: " + about(at))
		pulper_at(at).set("pending_needles", PackedInt32Array([5]))
	await meet("order last")
	if role == "guest":
		var row: Dictionary = pulper_at(at).to_dict()
		row["yaw"] = 1.5
		mp._rx_builds.rpc_id(1, [], [row])
	await sleep(3.0)
	if role == "host":
		w("order: taken down=%s, lost_index %d" % [pulper_at(at) == null, GameState.lost_index])
	await meet("order done")


# The game's move: another node with the same clock and needles, and no word about it.
func put_elsewhere(from: Vector3, to: Vector3, yaw: float, drawer := PackedInt32Array()) -> void:
	var ws: Node = mp.world_sync
	while ws._applying_builds:
		await get_tree().process_frame
	var n := pulper_at(from)
	var c: Object = builds().get("clocks")
	var needles: Array = c.call("needles_of", n)
	var clock: float = c.call("clock_of", n)
	var stock: Variant = GameState.needle_stock.duplicate()
	ws._demolish(n, true)
	GameState.needle_stock = stock
	c.get("_machine").erase(n.get_instance_id())
	builds().call("add_pulper", to, yaw)
	n = pulper_at(to)
	n.set("pending_needles", drawer)
	if not needles.is_empty():
		n.set_meta("clock_needles", needles)
		c.call("add_socket", n, Transform3D(Basis(), Vector3(0, 1, 0)))
	c.call("set_clock", n, clock)
	ws._builds_dirty = true


func turn() -> void:
	var at := Vector3(-90, 0, -270)
	var ws: Node = mp.world_sync
	if role == "host":
		builds().call("add_pulper", at, 0.0)
		var n := pulper_at(at)
		var c: Object = builds().get("clocks")
		n.set_meta("clock_needles", [[1, 1]])
		c.call("add_socket", n, Transform3D(Basis(), Vector3(0, 1, 0)))
		c.call("set_clock", n, 0.5)
		ws._builds_dirty = true
	await sleep(5.0)
	await meet("turn set")
	if role == "guest":
		await put_elsewhere(at, at, 1.5)
	await sleep(4.0)
	w("turn: turned on its spot: " + about(at))
	await meet("turn did")
	var told := [0]
	GameState.needle_lost.connect(func(_a = null, _b = null, _c = null, _d = null, _e = null): told[0] += 1)
	GameState.lost_index = -1
	var to := at + Vector3(12, 0, 0)
	if role == "host":
		pulper_at(at).set("pending_needles", PackedInt32Array([5]))
	await meet("turn move")
	if role == "guest":
		await put_elsewhere(at, to, 1.5, PackedInt32Array([5]))
	await sleep(4.0)
	w("turn: moved: %s, said to be lost %d, lost_index %d" % [about(to), told[0], GameState.lost_index])
	await meet("turn moved")
	if role == "host":
		var row: Dictionary = pulper_at(to).to_dict()
		ws.on_builds([row], [row])
		builds().get("tags").call("set_tag", pulper_at(to), 4)
	await sleep(3.0)
	w("turn: tagged right after a rebuild: " + about(to))
	await meet("turn done")


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/desync_" + role + ".txt", FileAccess.WRITE)
	for f in DirAccess.get_files_at(dir):
		if f.ends_with("_" + role + ".bin"):
			DirAccess.remove_absolute(dir + "/" + f)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "ready", 100.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 100.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	w("ready after %ss" % t)
	other = "guest" if role == "host" else "host"
	rng.seed = 11 if role == "host" else 22
	builds().get("grid").set("unmetered", true)
	await meet("in")
	if role == "host":
		for i in PARTS.size() * 2:
			var at := Vector3(40 + (i % PARTS.size()) * 24, 0, 60 if i < PARTS.size() else 90)
			builds().call("add_borehole", at, 0.0)
			builds().call("add_pulper", at + Vector3(14, 0, 0), 0.0)
		for i in 300:
			mp.world_sync.world.get("props").call("spawn", "bucket", Transform3D(Basis(), Vector3(10 + (i % 20) * 1.2, 2.0, 20 + (i / 20) * 1.2)), {"stored": i % 50})
	var t1 := Time.get_ticks_msec()
	while builds().get("pulpers").size() < PARTS.size() * 2 or buckets().size() < 300:
		if Time.get_ticks_msec() - t1 > 30000:
			w("TIMEOUT: %d drums, %d buckets" % [builds().get("pulpers").size(), buckets().size()])
			break
		await sleep(0.1)
	w("wells and buckets here after %.1f s" % ((Time.get_ticks_msec() - t1) / 1000.0))
	await sleep(3.0)
	await meet("wells")
	for i in PARTS.size():
		line(i if role == "host" else i + PARTS.size())
	await sleep(6.0)
	water("water")
	await meet("lines")
	await compare("lines")
	if role == "guest":
		valves()[0].call("interact", mp.world_sync.world.get("player"))
	await sleep(3.0)
	w("valves: %s" % str(valves().map(func(v): return [v.global_position.snapped(Vector3.ONE), v.get("setting")])))
	await meet("valve")
	var st := buckets()
	put_file("hay", st)
	var theirs: Variant = await their_file("hay")
	var missing := 0
	var off := 0
	var worst := 0.0
	var fill := 0
	for id in theirs:
		if not st.has(id):
			missing += 1
		else:
			var d: float = (st[id][0] as Vector3).distance_to(theirs[id][0])
			fill += absi(int(st[id][1]) - int(theirs[id][1]))
			worst = maxf(worst, d)
			if d > 0.3:
				off += 1
	w("hay: %d buckets here, %d there, %d missing here, %d more than 0.3 m off (worst %.2f), fill differs by %d" % [st.size(), theirs.size(), missing, off, worst, fill])
	await meet("hay")
	await stress(12.0)
	await sleep(3.0)
	await meet("stressed")
	await compare("stress")
	await sleep(12.0)
	await meet("settled")
	await compare("settled")
	if role == "host":
		for i in 60:
			builds().call("add_power_pole", Vector3(-60 - (i % 10) * 3, 0, -20 - (i / 10) * 3), 0.0)
	await sleep(4.0)
	await meet("poles")
	if role == "guest":
		var ws: Node = mp.world_sync
		ws._applying_builds = true
		for n in builds().get("power_poles").duplicate():
			if (n as Node3D).global_position.x < -58 and (n as Node3D).global_position.z < -18:
				builds().call("_demolish_one", n)
		for i in 60:
			builds().call("add_power_pole", Vector3(-60 - (i % 10) * 3, 0, -60 - (i / 10) * 3), 0.0)
		ws._bkeys = ws._scan_builds()
		ws._builds_dirty = false
		ws._applying_builds = false
	await meet("broke")
	put_file("total", mp.world_sync._bkeys_total())
	if role == "guest":
		var want: int = await their_file("total")
		var t0 := Time.get_ticks_msec()
		while mp.world_sync._bkeys_total() != want and Time.get_ticks_msec() - t0 < 40000:
			await sleep(0.25)
		w("broken: same again=%s after %.1f s" % [mp.world_sync._bkeys_total() == want, (Time.get_ticks_msec() - t0) / 1000.0])
	await written()
	await anew()
	await order()
	await turn()
	w("end")
	await wait_for(other, "end", 60.0)
	await sleep(0.5)
	get_tree().quit()
