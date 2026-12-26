extends "res://mods/needle_party/mp_itemflytest.gd"
# Belt lines: taking one piece out of a line, or two players laying a line at the same moment, must
# not take the rest down. Fresh Day-0 game, two copies over 127.0.0.1, about 70 s.
#  cut:   the guest lays 6 pieces as one line and takes the 3rd out: 5 stay, on both sides
#  pipe:  the same with a water pipe
#  host:  the host lays 6 pieces and takes the 3rd out: 5 stay
#  same:  both lay a line of 4 in the same moment, then the guest takes its own down: the host's 4 stay
#  lost:  the host loses 2 pieces of the guest's without a word: the guest's come back there
# Every count is taken again 25 s later, after the building repair has run.
# With MP_PART=splice instead (~50 s): each side puts a splitter into the other's line, reverses and
# encloses one, while both watch the yard. Pass: "worst" (metres of belt missing against the end of the
# round before, longer than 1 s) is 0 and the two lists are the same.
# Out: MP_SYNC/fly_<role>.txt. Pass: "cut=5 pipe=5 host=5 same_host=4 same_guest=0 lost=4" in every line, on both.
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.

const ROWS := {"cut": 60.0, "pipe": 63.0, "host": 66.0, "same_host": 69.0, "same_guest": 72.0, "lost": 75.0}


func _process(_d: float) -> void:
	pass


func bl() -> Node:
	return mp.world_sync.builds


func on_row(z: float) -> Array:
	return (bl().conveyors + bl().water_mains).filter(func(c: Node) -> bool:
		return is_instance_valid(c) and not c.is_queued_for_deletion() and absf(c.a.z - z) < 0.5)


func lay(z: float, n: int, kind := "add_conveyor") -> void:
	var line: int = bl().new_line_id()
	for i in n:
		bl().call(kind, Vector3(60 + i * 4, 1, z), Vector3(64 + i * 4, 1, z), line)


func take(z: float, i: int) -> void:
	var c: Node = on_row(z).filter(func(p: Node) -> bool: return absf(p.a.x - (60 + i * 4)) < 0.5)[0]
	if bl().conveyors.has(c):
		bl().demolish_piece(c)
	else:
		bl().demolish(c, true)


func count(tag: String) -> void:
	var out: Array = []
	for k in ROWS:
		out.append("%s=%d" % [k, on_row(ROWS[k]).size()])
	w(tag + ": " + " ".join(out))


func metres(z: float) -> float:
	var sum := 0.0
	for c in on_row(z):
		sum += c.a.distance_to(c.b)
	return sum


func watch_rows(secs: float, tag: String) -> void:
	var low := {}
	var worst := 0.0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < secs * 1000.0:
		await sleep(0.1)
		for z in [60.0, 66.0]:
			var gone := 22.0 - metres(z)
			low[z] = low.get(z, 0.0) + 0.1 if gone > 0.5 else 0.0
			if low[z] > 1.0:
				worst = maxf(worst, gone)
	var keys := build_keys()
	w("%s: belts of %.1f and %.1f m, worst %.1f m missing, %d buildings, list %d" % [tag, metres(60.0), metres(66.0), worst, keys.size(), str(keys).hash()])


func splice() -> void:
	var own := 60.0 if role == "guest" else 66.0
	var theirs := 66.0 if role == "guest" else 60.0
	lay(own, 6)
	await sleep(3.0)
	await meet("s1")
	if role == "guest":
		await sleep(2.0)
	bl().splice_compact_splitter(on_row(theirs).filter(func(c: Node) -> bool: return absf(c.a.x - 68.0) < 0.5)[0], Vector3(70, 1, theirs), PI * 0.5, false)
	await watch_rows(9.0, "splitter")
	await meet("s2")
	if role == "host":
		bl().reverse_conveyor(on_row(theirs)[0])
	await watch_rows(8.0, "reversed")
	await meet("s3")
	if role == "host":
		bl().upgrade_line(on_row(theirs)[0])
	await watch_rows(12.0, "enclosed")
	await meet("s4")


func _ready() -> void:
	await enter(7809, "@up;")
	await meet("up")
	await sleep(3.0)
	if OS.get_environment("MP_PART") == "splice":
		await splice()
		get_tree().quit()
		return
	if role == "guest":
		lay(ROWS["cut"], 6)
		lay(ROWS["pipe"], 6, "add_water_main")
		lay(ROWS["lost"], 4)
	await sleep(2.0)
	if role == "host":
		lay(ROWS["host"], 6)
	await sleep(2.0)
	await meet("same")
	lay(ROWS["same_" + role], 4)
	await sleep(3.0)
	count("laid")
	await meet("take")
	if role == "guest":
		take(ROWS["cut"], 2)
		await sleep(1.5)
		take(ROWS["pipe"], 2)
		await sleep(1.5)
		bl().demolish(on_row(ROWS["same_guest"])[0])
	else:
		await sleep(3.0)
		take(ROWS["host"], 2)
	await sleep(3.0)
	if role == "host":
		mp.world_sync._applying_builds = true
		for i in 2:
			bl()._demolish_one(on_row(ROWS["lost"])[0])
		mp.world_sync._bkeys = mp.world_sync._scan_builds()
		mp.world_sync._builds_dirty = false
		mp.world_sync._applying_builds = false
	await meet("taken")
	count("at once")
	await sleep(25.0)
	count("25 s later")
	await meet("end")
	await sleep(0.5)
	get_tree().quit()
