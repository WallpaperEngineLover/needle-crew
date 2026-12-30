extends "res://mods/needle_party/mp_testlib.gd"
# What a guest takes off the host's belt without the crosshair on it, and a barrow with bales in it. Fresh Day-0 game,
# ~80 s. Out: MP_SYNC/rows_<role>.txt.
#  bucket: a load of hay goes from the belt into the bucket a guest holds: gone from the host's belt too
#  three:  three loads at once become items, as the Forcetron takes them: three items and three rows fewer
#  edge:   a guest's hay touches only the edge of the plate around the scale: sold, and paid by the host
#  barrow: two bales lie in the host's barrow, a guest takes it 6 m away and puts it down: they are in it on both sides
# Pass: rows and wads are the same on both sides after each step and "hay" stays 480; "bales" says 2 of 2 and "sold" 200 on both.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
# next to where the game puts both players
const AT := Vector3(20, 0, 3.6)


func rows() -> Array:
	var out := []
	for p in BeltPath._live:
		if is_instance_valid(p) and p.is_inside_tree() and p._line.size() > 1 and p._line[0].distance_to(AT) < 12.0:
			for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
				out.append([p, i])
	return out


func say(tag: String) -> void:
	await sleep(3.0)
	await meet(tag)
	var hay := 0
	for r in rows():
		hay += int(r[0].run.strands_of(r[1]))
	for it in items_of("hay_wad") + items_of("bucket"):
		hay += int(it.stored) if "stored" in it else int(it.hay_strands())
	w("rows %d after %s, wads %d, hay %d" % [rows().size(), tag, items_of("hay_wad").size(), hay])


func _ready() -> void:
	log_name = "rows"
	await enter(7865, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var b := builds()
	var pl: Node3D = mp.world_sync.player
	if host:
		var c: Node = b.add_conveyor(AT + Vector3(0, 1, 0), AT + Vector3(10, 1, 0), b.new_line_id())
		b.changed.emit()
		await sleep(2.0)
		var path: Node = null
		for p in BeltPath._live:
			if is_instance_valid(p) and p._line.size() > 1 and p._line[0].distance_to(c.a) < 1.5:
				path = p
		path.run.set_end_held(true)   # they queue at its end
		for i in 8:
			path.push_record(BeltRun.Kind.WAD, 60, -1, {"strands": 60}, path._point_at(0.5))
			await sleep(1.2)
		props().spawn("bucket", Transform3D(Basis(), AT + Vector3(4, 0.3, 1.5)), {})
	else:
		await sleep(12.0)
	await say("start")
	var p: Node = mp.world_sync.props_sync
	if not host:
		var box: Node = items_of("bucket").front()
		w("took the bucket %s" % pl.carry.take(box))
		await sleep(1.5)
		var near: Array = rows().filter(func(r: Array) -> bool: return r[0].run.pose_of(r[1]).origin.distance_to(pl.eye_position()) < 3.8)
		near.sort_custom(func(x: Array, y: Array) -> bool: return x[0].run.pose_of(x[1]).origin.distance_to(box.global_position) < y[0].run.pose_of(y[1]).origin.distance_to(box.global_position))
		w("rows near the bucket %d" % near.size())
		if not near.is_empty():
			var got: Dictionary = near[0][0].take_record_at(near[0][1])
			box.stored += int(got["strands"])
			w("bucket has %d of %s" % [box.stored, got.get("strands")])
	await say("bucket")
	await meet("counted")
	if not host:
		var seen: int = p._rows_seen.size()
		var made := 0
		for k in 3:
			var near: Array = rows().filter(func(r: Array) -> bool: return r[0].run.pose_of(r[1]).origin.distance_to(pl.eye_position()) < 3.8)
			if near.is_empty():
				break
			var at: Transform3D = near[0][0].run.pose_of(near[0][1])
			var got: Dictionary = near[0][0].take_record_at(near[0][1])
			props().spawn("hay_wad", at, got["state"]).global_position += Vector3(0, 0, -3)
			made += 1
		w("made %d items, rows in mind %d" % [made, seen])
		pl.carry.drop()
	await say("three")

	var home := AT + Vector3(0, 0, 4)
	if host:
		var barrow: Node3D = props().spawn("wheelbarrow", Transform3D(Basis(), home + Vector3(0, 0.3, 0)), {})
		await sleep(2.0)
		for i in 2:
			props().spawn("eco_brick", Transform3D(Basis(), barrow.to_global(barrow._hold_local) + Vector3(0.0, 0.5 + 0.4 * i, 0.0)), {})
			await sleep(1.0)
	await sleep(4.0)
	await meet("loaded")
	var barrow: Node3D = items_of("wheelbarrow").front()
	w("blocks in it here %d, at %s" % [barrow._blocks.size(), barrow.global_position.snapped(Vector3.ONE * 0.1)])
	if not host:
		w("we stand at %s, barrow stood %s, tray %s" % [pl.global_position.snapped(Vector3.ONE * 0.1), p._barrow_at, barrow._hold_box])
		w("took the barrow %s, blocks in it %d" % [pl.carry.take(barrow), barrow._blocks.size()])
		await sleep(1.0)
		var from := pl.global_position
		for i in 60:
			pl.global_position = from + Vector3(0.1 * i, 0, 0)
			await get_tree().physics_frame
			await get_tree().physics_frame
		await sleep(1.0)
		pl.carry.drop()
	await sleep(4.0)
	await meet("put down")
	var inside: Array = items_of("eco_brick").filter(func(it: Node3D) -> bool: return it.global_position.distance_to(barrow.global_position) < 1.6)
	w("bales in it %d of %d, barrow at %s, bales %s" % [inside.size(), items_of("eco_brick").size(), barrow.global_position.snapped(Vector3.ONE * 0.1), items_of("eco_brick").map(func(it: Node3D) -> Vector3: return it.global_position.snapped(Vector3.ONE * 0.1))])

	var st: Node3D = mp.world_sync.sell_stand()
	var mid: Vector3 = st.to_global(st._scale_plate)
	for k in 4:
		var side: float = (st.skirt_half().x + 0.08) * (1.0 if k < 2 else -1.0)
		if not host:
			props().spawn(["hay_tuft", "hay_wad"][k % 2], Transform3D(Basis(), Vector3(mid.x, 0.25, mid.z) + st.global_basis.x * side), {"strands": 50})
		await sleep(3.5)
	await meet("sold")
	w("sold %.0f" % GameState.hay_sold)
	await finish(15.0)
