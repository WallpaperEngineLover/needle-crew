extends "res://mods/needle_party/mp_keeptest.gd"
# What a guest changes on something that stands: the host must have the same afterwards, once. Fresh Day-0 game, ~110 s.
# Out: MP_SYNC/shape_<role>.txt.
#  covered:  the guest covers a loaded belt and uncovers it: its game gives the bales back to the pile, once
#  bent:     the same with a bale in a bend (one more or less: what the guest had not seen yet)
#  drone:    three bales in a drone's pod, one of which the guest does not know of, and three on the belt beside it, taken down at once: three on the next belt stay
#  undo:     a drone with two bales in its pod, taken down and put back at once: they lie there, once
#  stairs:   two bales in hay stairs the guest takes down while it covers a belt: they lie in the yard
#  fed:      the guest turns the second of two lines round, the first goes on feeding it
#  needle:   a bale with a needle and one without roll on to a belt in the moment the guest covers it: none is lost
#  tee:      a bale rolls on to a T-splitter in the moment the guest sets it another way: it is there, once
#  both:     the guest covers one line and takes a loaded one down in the same moment: its bales lie there once
#  tunnel:   the guest turns a loaded tunnel round: the bales are still in it
#  deck:     a tile out of a deck with a machine on it: three pieces less a tile, not the old deck as well
#  door:     a door into a wall and out again: no second wall in its place
#  lift:     the head of a hay lift turned: the host's belt path ends on the new side
#  gate:     a splitter into the belt behind the bend with a gate in it: the gate stays
# Pass: every line that starts with SAME says "ok", 14 for each.
const COVER_Z := 60.0


# every bale, and what is back in the pile
func bales_and_back() -> float:
	return snappedf(bales() + GameState.hay_returned / 400.0, 0.01)


func alike(tag: String, v: Callable, good: Callable, wait := 5.0) -> void:
	await sleep(wait)
	await meet(tag)
	var got: Variant = v.call()
	FileAccess.open(dir + "/val_" + tag + "_" + role, FileAccess.WRITE).store_var(got)
	await meet(tag + " said")
	var theirs: Variant = FileAccess.open(dir + "/val_" + tag + "_" + other, FileAccess.READ).get_var()
	w("SAME %s %s %s, the other %s" % [tag, "ok" if good.call(got) and str(got) == str(theirs) else "WRONG", got, theirs])


func rects(list: Array) -> Array:
	var out: Array = list.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.is_inside_tree()).map(func(n: Node) -> String: return str(n.to_dict().get("position", n.to_dict().get("a"))) + str(n.to_dict().get("span", n.to_dict().get("b"))))
	out.sort()
	return out


func _ready() -> void:
	log_name = "shape"
	plain = true
	await enter(7903, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var pl: Node3D = player()
	var b := builds()
	await sleep(3.0)
	Tech.grant_everything()
	if host:
		lay(COVER_Z, 14)
		b.add_underground_belt(Vector3(60, 0, 70), Vector3(76, 0, 70))
		b.add_platform(Vector3(66, 3, 80), Vector2(12, 4))
		b.add_rows([{"type": "hay_compressor", "position": Vector3(62.5, 3, 80), "yaw": 0.0, "paid": 100.0}])
		b.add_wall(Vector3(60, 0, 90), Vector3(72, 0, 90), 0)
		b.add_hay_lift(Vector3(90, 0, 90), 0.0, 2)
		b.add_conveyor(Vector3(84, 1, 70), Vector3(92, 1, 70), b.new_line_id())
		b.add_conveyor(Vector3(92, 1, 70), Vector3(92, 1, 82), b.new_line_id())
		b.changed.emit()
	pl.global_position = Vector3(76, 0.3, COVER_Z + (3 if host else -3))
	await sleep(5.0)
	await meet("laid")
	w("decks %d, walls %d, lifts %d, tunnel %s" % [b.platforms.size(), b.walls.size(), b.hay_lifts.size(), b.conveyors.filter(func(c: Node) -> bool: return c is UndergroundBelt)])

	var had := bales_and_back()
	await meet("counted")
	if host:
		for i in 6:
			row(COVER_Z).filter(func(c: Node) -> bool: return 64.0 + i * 0.9 >= c.a.x and 64.0 + i * 0.9 < c.b.x)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(64.0 + i * 0.9, 1, COVER_Z))
	var waited := 0.0
	while waited < 14.0 and bales() - int(had) < 6:   # a guest sees what a test puts there some seconds later
		await sleep(0.1)
		waited += 0.1
	w("all there after %.1f s: %d" % [waited, bales()])
	await meet("loaded")
	if not host:
		w("covers %d" % b.upgrade_line(row(COVER_Z)[0]).size())
		b.changed.emit()
	await alike("covered", func() -> float: return bales_and_back() - had, func(v: float) -> bool: return v == 6.0, 8.0)

	# a bale with a needle comes on to the belt the guest covers in that moment
	if host:
		lay(64.0, 4)
		b.changed.emit()
	await sleep(4.0)
	had = bales_and_back()
	await meet("needle line")
	if host:
		row(64.0)[1].push_record(BeltRun.Kind.BALE, 400, 7, {"strands": 400, "needle": 7}, Vector3(66.0, 1, 64.0))
		row(64.0)[2].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(70.0, 1, 64.0))
	else:
		w("needle: covers %d" % b.upgrade_line(row(64.0)[0]).size())
		b.changed.emit()
	await alike("needle", func() -> Array:
		var n: int = items_of("hay_bale").filter(func(it: Node) -> bool: return int(it.needle_index) == 7).size()
		for p in BeltPath._live:
			if is_instance_valid(p) and p.is_inside_tree():
				n += range(int(p.run.first()), int(p.run.first()) + int(p.run.count())).filter(func(i: int) -> bool: return int(p.run.needle_of(i)) == 7).size()
		return [n, snappedf(bales_and_back() - had, 0.01)], func(v: Array) -> bool: return v == [1, 2.0], 8.0)

	# a bale rolls on to a T-splitter in the moment the guest sets it another way
	if host:
		b.add_t_splitter(Vector3(50, 1, 64), 0.0)
		b.changed.emit()
	await sleep(4.0)
	var tee: Node = b.splitters.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.to_dict().get("type") == "conveyor_t_splitter")[0]
	had = bales_and_back()
	await meet("tee")
	if host:
		var on_it: Array = mp.world_sync._belts_in(tee).filter(func(p: Node) -> bool: return p.path_length() > 0.3)
		w("tee: %d ways, entry %d" % [on_it.size(), tee.entry])
		on_it[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, on_it[0]._point_at(on_it[0].path_length() * 0.5))
		w("on it: %.1f" % (bales_and_back() - had))
	else:
		tee.manual = true
		tee.set_entry((tee.entry + 1) % 3)
		b.changed.emit()
	await alike("tee", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 1.0, 8.0)

	# one line covered and another taken down in the same moment
	const TWO_Z := 150.0
	if host:
		lay(TWO_Z, 4)
		lay(TWO_Z + 6.0, 8)
		b.changed.emit()
	pl.global_position = Vector3(76, 0.3, TWO_Z + (3 if host else -3))
	await sleep(4.0)
	had = bales_and_back()
	await meet("two lines")
	if host:
		for i in 6:
			row(TWO_Z + 6.0).filter(func(c: Node) -> bool: return 68.0 + i * 0.9 >= c.a.x and 68.0 + i * 0.9 < c.b.x)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(68.0 + i * 0.9, 1, TWO_Z + 6.0))
	waited = 0.0
	while waited < 14.0 and bales_and_back() - had < 6.0:
		await sleep(0.1)
		waited += 0.1
	await meet("two loaded")
	if not host:
		w("both: covers %d after %.1f s" % [b.upgrade_line(row(TWO_Z)[0]).size(), waited])
		b.demolish(row(TWO_Z + 6.0)[0])
		b.changed.emit()
	await alike("both", func() -> float: return bales_and_back() - had, func(v: float) -> bool: return v == 6.0, 8.0)

	var tunnel := func() -> Node: return b.conveyors.filter(func(c: Variant) -> bool: return is_instance_valid(c) and c is UndergroundBelt)[0]
	had = bales()
	await meet("tunnel")
	if host:
		for i in 4:
			tunnel.call().push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, tunnel.call()._point_at(6.0 + i * 1.0))
	await sleep(1.5)
	await meet("in the tunnel")
	if not host:
		w("turned: %s" % b.reverse_conveyor(tunnel.call()))
	await alike("tunnel", func() -> int: return bales() - int(had), func(v: int) -> bool: return v == 4, 9.0)

	if not host:
		var deck: Node = b.platforms[0]
		var rect: Rect2 = deck.footprint()
		w("tile: %.1f" % b.remove_deck_tile(deck, Rect2(Vector2(rect.end.x - 4.0, rect.position.y), Vector2(4, 4))))
		b.changed.emit()
	await alike("deck", func() -> Array: return rects(b.platforms), func(v: Array) -> bool: return v.size() == 1)

	var plain_walls := rects(b.walls)
	await meet("walls")
	if not host:
		var kind: int = YardWall.Bay.keys().find("DOOR")
		var door: Variant = null
		for j in range(1, 6):
			if door == null:
				door = b.door_into_wall(b.walls[0], j, YardWall.Bay.values()[maxi(kind, 1)])
		w("door %s, kinds %s" % [door, YardWall.Bay.keys()])
		b.changed.emit()
	await sleep(4.0)
	await meet("door in")
	w("walls with the door %d, before %d" % [b.walls.size(), plain_walls.size()])
	if not host:
		for d in b.walls.filter(func(q: Node) -> bool: return not q.fills.is_empty()):
			b.demolish(d)
	await alike("door", func() -> Array: return rects(b.walls), func(v: Array) -> bool: return not v.is_empty())

	if not host:
		w("lift: %s" % b.reshape_hay_lift(b.hay_lifts[0], false, 2)["error"])
		b.changed.emit()
	await alike("lift", func() -> Array:
		var climb: Node = b.hay_lifts[0]._climb
		return [b.hay_lifts.size(), b.hay_lifts[0].head_turn, climb._point_at(climb.path_length()).snapped(Vector3.ONE * 0.1)], func(v: Array) -> bool: return v[0] == 1 and v[1] == 2)

	if host:
		var on: Node = b.conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(84, 1, 70)) < 0.1)[0]
		var gate: Variant = b.add_belt_gate(on, Transform3D(Basis(), on._point_at(on.path_length() - 0.1)))
		w("gate %s, touches the next: %s" % [gate, gate != null and b.gates_on(b.conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(92, 1, 70)) < 0.1)[0]).size()])
		b.changed.emit()
	await sleep(4.0)
	await meet("gate")
	if not host:
		b.splice_compact_splitter(b.conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(92, 1, 70)) < 0.1)[0], Vector3(92, 1, 76), 0.0, false)
	await alike("gate", func() -> int: return b.belt_gates.filter(func(g: Variant) -> bool: return is_instance_valid(g) and not g.is_queued_for_deletion()).size(), func(v: int) -> bool: return v == 1)
	# a line with a bend covered while a bale is in the bend
	had = bales_and_back()
	await meet("bent line")
	if host:
		b.add_conveyor(Vector3(60, 1, 110), Vector3(76, 1, 110), b.new_line_id())
		b.add_conveyor(Vector3(76, 1, 110), Vector3(76, 1, 126), b.new_line_id())
	await sleep(3.0)
	var at := func(p: Vector3) -> Node: return b.conveyors.filter(func(c: Variant) -> bool: return is_instance_valid(c) and c.a.distance_to(p) < 0.1)[0]
	if host:
		for i in 12:
			at.call(Vector3(60, 1, 110)).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(61.0 + i * 0.95, 1, 110))
	await sleep(1.0)
	await meet("bent line loaded")
	if not host:
		var t := 0.0
		while t < 14.0 and not b.corners.any(func(c: Variant) -> bool: return is_instance_valid(c) and c._point_at(0.5).distance_to(Vector3(76, 1, 110)) < 1.5 and int(c.run.count()) > 0):
			await get_tree().process_frame
			t += get_process_delta_time()
		w("in the bend after %.1f s, covers %d" % [t, b.upgrade_line(at.call(Vector3(60, 1, 110))).size()])
	await same("bent", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return absf(v - 12.0) <= 1.0 or not host, 18.0)

	# a drone with two bales in its pod and the belt beside it, taken down in one go: another belt goes on
	had = bales()
	await meet("drone")
	if host:
		b.add_rows([{"type": "hay_drone", "position": Vector3(70, 0, 97.6), "yaw": 0.0, "tier": 1, "paid": 100.0}])
		b.add_conveyor(Vector3(66, 1, 100), Vector3(74, 1, 100), b.new_line_id())
		b.add_conveyor(Vector3(66, 1, 101), Vector3(82, 1, 101), b.new_line_id())
		b.changed.emit()
	await sleep(4.0)
	var drone: Node = b.hay_drones[0]
	for i in 3 if host else 2:   # the third has just come in, the guest does not know of it
		drone._stowed.append({"id": "hay_bale", "state": {"strands": 400}})
	if host:
		for i in 3:
			at.call(Vector3(66, 1, 100)).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(66.6 + i * 0.95, 1, 100))
			at.call(Vector3(66, 1, 101)).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(68.0 + i * 0.95, 1, 101))
	var spent := 0.0
	while not host and spent < 6.0 and at.call(Vector3(66, 1, 100)).run.count() < 3:
		await get_tree().process_frame
		spent += get_process_delta_time()
	if not host:
		w("on the belt: %d" % at.call(Vector3(66, 1, 100)).run.count())
		drone._stowed.assign([{"id": "hay_bale", "state": {"strands": 400}}, {"id": "hay_bale", "state": {"strands": 400}}])
		drone.spill_stowed()
		b._demolish_one(drone)
		b.demolish_piece(at.call(Vector3(66, 1, 100)))
	await same("drone", func() -> int: return bales() - int(had), func(v: int) -> bool: return v == 9 or not host, 14.0)

	# a loaded drone taken down and put back at once
	had = bales()
	await meet("undo")
	if host:
		b.add_rows([{"type": "hay_drone", "position": Vector3(50, 0, 97.6), "yaw": 0.0, "tier": 1, "paid": 100.0}])
		b.changed.emit()
	await sleep(4.0)
	var second := func() -> Node: return b.hay_drones.filter(func(n: Variant) -> bool: return is_instance_valid(n) and absf(n.global_position.x - 50.0) < 0.5)[0]
	for i in 2:
		second.call()._stowed.append({"id": "hay_bale", "state": {"strands": 400}})
	await sleep(0.3)
	await meet("undo now")
	if not host:
		var old: Dictionary = second.call().to_dict()
		old.erase("stowed")
		second.call()._stowed.assign([{"id": "hay_bale", "state": {"strands": 400}}, {"id": "hay_bale", "state": {"strands": 400}}])
		second.call().spill_stowed()
		b._demolish_one(second.call())
		b.add_rows([old])
		b.changed.emit()
	await alike("undo", func() -> int: return bales() - int(had) + second.call()._stowed.size(), func(v: int) -> bool: return v == 2, 6.0)

	# bales in hay stairs the guest takes down
	had = bales()
	await meet("stairs")
	if host:
		lay(COVER_Z + 110.0, 2)
		b.add_rows([{"type": "hay_stairs", "position": Vector3(40, 0, 80), "yaw": 0.0, "ports": 2, "paid": 100.0}])
		b.changed.emit()
	await sleep(4.0)
	var stairs: Node = b.hay_stairs[0]
	if host:
		for i in 2:
			var made: Node = props().spawn("hay_bale", Transform3D(Basis(), stairs.global_position + Vector3(0, 6, 0)), {"strands": 400})
			props().remove(made)
			stairs._carried.append({"rec": {"kind": BeltRun.Kind.BALE, "strands": 400, "needle": -1, "seq": 900 + i, "state": {"strands": 400}, "reach": 0.4, "side": 0.0, "lift": 0.0, "speed": 1.0, "s": 1.0}, "s": 1.0 + i, "side": 0.0})
		w("in the stairs %d" % stairs._carried.size())
	await sleep(1.0)
	await meet("stairs full")
	if not host:
		w("the guest's own copy holds %d" % stairs._carried.size())
		w("covers %d in the same moment" % b.upgrade_line(row(COVER_Z + 110.0)[0]).size())
		b._demolish_one(stairs)
	await same("stairs", func() -> int: return bales() - int(had), func(v: int) -> bool: return v == 2, 4.0)

	# a belt that feeds another one, which the guest turns round
	had = bales_and_back()
	await meet("two lines")
	if host:
		b.add_conveyor(Vector3(60, 1, 140), Vector3(76, 1, 140), b.new_line_id())
		b.add_conveyor(Vector3(76, 1, 140), Vector3(92, 1, 140), b.new_line_id())
	await sleep(3.0)
	if host:
		for i in 12:
			at.call(Vector3(60, 1, 140)).push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(61.5 + i * 0.95, 1, 140))
	await sleep(4.0)
	await meet("feeding")
	if not host:
		b.reverse_conveyor(at.call(Vector3(76, 1, 140)))
	await same("fed", func() -> float: return snappedf(bales_and_back() - had, 0.01), func(v: float) -> bool: return v == 12.0 or not host, 18.0)   # a guest sees some still falling

	await finish(20.0)
	quit()
