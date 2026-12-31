extends "res://mods/needle_party/mp_keeptest.gd"
# The same for belts that are cut, bent or taken down and laid anew in one go, and for machines a guest moves. Fresh
# Day-0 game, ~120 s. Out: MP_SYNC/again_<role>.txt.
#  undone:   the guest takes a splitter out of a loaded belt again: the pieces and it go and the old belt is laid in the
#            same frame, as undo does. The bales that were on them lie in the yard, once
#  cut:      the guest cuts a loaded belt: every bale is on it, in the yard or back in the pile
#  bend:     a belt with a bend and a bale in it is taken down, by the host and by the guest
#  through the bend: a running line with a bend turned round four times
#  only theirs: a bale and a heap that only the guest's copy of a belt has are gone once the guest takes that belt down
#  put back: a loaded belt is taken up and laid down as it was in one go: three bales, not six
#  laid on:  a belt that bales fall off is joined to the next one round a corner
#  launcher: six bales wait in it, the guest moves it: they still do
#  claw:     120 straws of loose hay in an arm's claw, the guest moves it: they are back in the pile
#  market:   the guest throws two ingots into the stand: the market has counted two
# Pass: every line that starts with SAME says "ok", 11 for each.
const CUT_Z := 76.0


func piece(z: float, x: float) -> Node:
	return row(z).filter(func(c: Node) -> bool: return x >= minf(c.a.x, c.b.x) and x < maxf(c.a.x, c.b.x))[0]


func load_up(z: float, n: int, from := 66.0) -> void:
	for i in n:
		var x := from + i * 0.9
		piece(z, x).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(x, 1, z))


# every bale, and what is back in the pile
func bales_and_back() -> float:
	return bales() + GameState.hay_returned / 400.0


func moved(n: Node, by: Vector3) -> void:
	var d: Dictionary = n.to_dict()
	builds().demolish(n)
	d["position"] += by
	builds().add_rows([d])
	builds().changed.emit()


func bent(z: float) -> void:
	builds().add_conveyor(Vector3(60, 1, z), Vector3(64, 1, z), builds().new_line_id())
	builds().add_conveyor(Vector3(64, 1, z), Vector3(64, 1, z + 4), builds().new_line_id())


func corner_path(z: float) -> Node:
	for c in builds().corners:
		if is_instance_valid(c) and c.is_inside_tree() and c._point_at(c.path_length() * 0.5).distance_to(Vector3(64, 1, z)) < 1.0:
			return c
	return null


func _ready() -> void:
	log_name = "again"
	plain = true
	await enter(7901, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var pl: Node3D = player()
	await sleep(3.0)
	Tech.grant_everything()
	if host:
		lay(TURN_Z, 8)
		lay(CUT_Z, 8)
		bent(84.0)
		bent(94.0)
		builds().add_rows([{"type": "robotic_arm", "position": Vector3(40, 0, 70), "yaw": 0.0, "tier": 1, "paid": 100.0},
			{"type": "tube_launcher", "position": Vector3(40, 0, 50), "yaw": 0.0, "paid": 100.0}])
		builds().changed.emit()
	pl.global_position = Vector3(70, 0.3, TURN_Z + (3 if host else -3))
	await sleep(4.0)
	await meet("laid")
	var old := piece(TURN_Z, 77.0)
	var was := [old.a, old.b, old.line_id]
	var before: Array = row(TURN_Z)
	var made: Variant = null
	if not host:
		made = builds().splice_compact_splitter(old, Vector3(78, 1, TURN_Z), PI * 0.5, false)
	await sleep(3.0)
	await meet("spliced in")
	if host:
		load_up(TURN_Z, 6, 70.5)
	var waited := 0.0
	while not host and waited < 12.0 and piece(TURN_Z, 76.5).run.count() == 0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	if not host:
		w("a bale on it after %.1f s" % waited)
		for c in row(TURN_Z).filter(func(c: Node) -> bool: return not before.has(c)):
			builds().demolish_piece(c)
		builds()._demolish_one(made)
		builds().add_conveyor(was[0], was[1], was[2])
	await same("undone", bales, func(v: int) -> bool: return v == 6, 14.0)   # a guest shows a few too many at first

	pl.global_position = Vector3(70, 0.3, CUT_Z + (3 if host else -3))
	var had := bales_and_back()
	await meet("counted")
	if host:
		load_up(CUT_Z, 10)
	await sleep(1.0)
	await meet("loaded too")
	if not host:
		var c := piece(CUT_Z, 73.0)
		w("cut: %s" % builds().trim_run_end(c, c.a + Vector3(2, 0, 0)))
	await same("cut", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 10.0, 14.0)

	for who in ["host", "guest"]:
		var z := 84.0 if who == "host" else 94.0
		had = bales()
		await meet("bend " + who)
		if host:
			var c := corner_path(z)
			w("into the bend %s" % c)
			piece(z, 62.0).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(60.6, 1, z))
		var t := 0.0
		while role == who and t < 15.0 and int(corner_path(z).run.count()) == 0:
			await get_tree().process_frame
			t += get_process_delta_time()
		if role == who:
			w("in the bend after %.1f s" % t)
			for c in builds().conveyors.filter(func(p: Variant) -> bool: return is_instance_valid(p) and p.a.x < 65.0 and p.a.z > z - 1.0 and p.a.z < z + 5.0):
				builds().demolish_piece(c)
		await same("bend " + who, func() -> int: return bales() - int(had), func(v: int) -> bool: return v == 1)

	# a running line of twelve bales through a bend, turned round four times while they pass it
	had = bales_and_back()
	await meet("through")
	if host:
		builds().add_conveyor(Vector3(60, 1, 110), Vector3(84, 1, 110), builds().new_line_id())
		builds().add_conveyor(Vector3(84, 1, 110), Vector3(84, 1, 134), builds().new_line_id())
	await sleep(3.0)
	if host:
		for i in 12:
			builds().conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(60, 1, 110)) < 0.1)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(72.0 + i * 0.95, 1, 110))
	await sleep(3.0)
	for i in 4:
		await meet("turn %d" % i)
		if not host:
			builds().reverse_conveyor(builds().conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and absf(c.a.z - 110.0) < 0.1 and absf(c.b.z - 110.0) < 0.1)[0])
		await sleep(2.5)
	await same("through the bend", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 12.0, 12.0)

	# a bale only the guest's copy of a belt has
	if host:
		builds().add_conveyor(Vector3(40, 1, 100), Vector3(52, 1, 100), builds().new_line_id())
	await sleep(4.0)
	had = bales_and_back()
	var heaps_there := func() -> int: return items_of("hay_tuft").filter(func(n: Node3D) -> bool: return n.global_position.distance_to(Vector3(46, 0, 100)) < 9.0).size()
	await meet("only theirs")
	if not host:
		var lone: Node = builds().conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(40, 1, 100)) < 0.1)[0]
		lone.push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(46, 1, 100))
		lone.push_record(BeltRun.Kind.TUFT, 60, -1, {"strands": 60}, Vector3(43, 1, 100))
		builds().demolish_piece(lone)
		w("it lies here: %.2f, heaps %d" % [bales_and_back() - had, heaps_there.call()])
	await same("only theirs", func() -> Array: return [snappedf(bales_and_back() - had, 0.01), heaps_there.call()], func(v: Array) -> bool: return v == [0.0, 0], 5.0)

	# a loaded belt taken up and laid down as it was in one go
	if host:
		builds().add_conveyor(Vector3(40, 1, 104), Vector3(64, 1, 104), builds().new_line_id())
	await sleep(4.0)
	had = bales_and_back()
	await meet("put back")
	var there := func() -> Node: return builds().conveyors.filter(func(c: Variant) -> bool: return is_instance_valid(c) and not c.is_queued_for_deletion() and c.a.distance_to(Vector3(40, 1, 104)) < 0.1)[0]
	if host:
		for i in 3:
			there.call().push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(41.0 + i, 1, 104))
	var spent := 0.0
	while not host and spent < 6.0 and int(there.call().run.count()) < 3:
		await get_tree().process_frame
		spent += get_process_delta_time()
	if not host:
		var row: Dictionary = there.call().to_dict()
		w("on it: %d after %.1f s" % [there.call().run.count(), spent])
		builds().demolish_piece(there.call())
		builds().add_rows([row])
		builds().changed.emit()
	await same("put back", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 3.0, 10.0)

	# a belt with bales falling off its end, and the guest lays the next one round a corner
	had = bales_and_back()
	await meet("open end")
	if host:
		builds().add_conveyor(Vector3(60, 1, 144), Vector3(76, 1, 144), builds().new_line_id())
	await sleep(3.0)
	if host:
		for i in 12:
			builds().conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(60, 1, 144)) < 0.1)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(62.0 + i * 0.95, 1, 144))
	await sleep(3.0)
	await meet("falling")
	if not host:
		builds().add_conveyor(Vector3(76, 1, 144), Vector3(76, 1, 160), builds().new_line_id())
	await same("laid on", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 12.0, 14.0)

	var gun: Node = builds().tube_launchers[0]
	var shot := bales()
	if host:
		for i in 6:
			gun.queue_add({"id": "hay_bale", "state": {"strands": 400}})
		w("in the launcher: %d" % gun._queue_specs().size())
	await sleep(1.5)
	await meet("queued")
	if not host:
		moved(gun, Vector3(2, 0, 0))
	await sleep(3.0)
	await meet("gun moved")
	var waiting: int = builds().tube_launchers[0]._queue_specs().size()
	w("bales in the yard %d, before %d" % [bales(), shot])
	waiting += bales() - shot   # it may have shot one
	w("SAME launcher %s %d" % ["ok" if waiting == 6 or not host else "WRONG", waiting])

	var arm: Node = builds().robotic_arms[0]
	var back: float = GameState.hay_returned
	await meet("arm")
	if host:
		arm._payload_count = 120
	await sleep(0.5)
	await meet("arm full")
	if not host:
		moved(arm, Vector3(1, 0, 0))
	await same("claw", func() -> float: return GameState.hay_returned - back, func(v: float) -> bool: return v == 120.0)

	if not host:
		for i in 2:
			props().spawn("iron_ingot", Transform3D(Basis(), stand()._payout_area.global_position + Vector3(0, 0.4, 0)), {})
			await sleep(2.0)
	else:
		await sleep(4.0)
	await same("market", func() -> float: return snappedf(float(Buyers.to_dict()["sold"].get("iron_ingot", 0.0)), 0.01), func(v: float) -> bool: return v > 1.0 and v <= 2.0, 4.5)
	await finish(20.0)
	quit()
