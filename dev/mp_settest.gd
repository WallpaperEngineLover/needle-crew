extends "res://mods/needle_party/mp_haylib.gd"
# What a guest sets, makes taller, paints or slides on something that stands reaches the host. Fresh Day-0 game, ~80 s.
# Out: MP_SYNC/set_<role>.txt.
#  soon:   a machine the guest has put up a second ago is switched off: it stays off, on both
#  pole:   a belt pole made taller: as tall and as dear on the host
#  bend:   the guest paints a belt: the bend at its end is painted too
#  legs:   one leg taken out from under a belt: it is gone for the host too, and there again once the host puts it back
#  flowers: two decorations on one spot
#  glass:  the glass of a water pipe slid along
#  hands:  a bucket the guest carries is not the one the host's shop would sell
#  times:  the guest finds the first needle: the host has a time for it
#  cheer:  the guest has seen that the pile is empty: the host's older word does not take that back
#  sign:   the guest writes on a sign it has just put up: it stays, and so does the price that was paid for it
#  prices: three presses at three prices, the guest moves the cheapest: the prices stay
#  poles:  the middle one of three poles goes and comes back: all three are on one line again
#  upright: three foundations on their side: all three
#  pipes:   two quarter pipes foot to foot: both, and each its own way round
#  halves:  two triangles in one tile, painted differently
#  corners: two corners of leaning walls that face the same way: each in its place, one painted
#  hanger:  a belt hanger turned where it stands, four times: still one, and turned
#           painted afterwards
#  back to back: two signs on one spot, read from both sides
#  cables:  a tight and a loose cable between the same two points
#  gates:   two gates on one post: the one that was opened is open
#  lamp:    the lamp on the delivery board switched off
#  sky:     held by the host, made faster, stopped and set back to normal by the guest
#  left:    the guest goes to the title with the bucket in its hands: the bucket stays in the yard
# Pass: every line that starts with SAME says "ok", 29 for the guest and 30 for the host.


func same(tag: String, v: Callable, good: Callable, wait := 4.0) -> void:
	await sleep(wait)
	await meet(tag)
	var got: Variant = v.call()
	w("SAME %s %s %s" % [tag, "ok" if good.call(got) else "WRONG", got])
	await sleep(0.5)


func corner() -> Node:
	return builds().corners.filter(func(c: Variant) -> bool: return is_instance_valid(c) and c.is_inside_tree())[0]


func _ready() -> void:
	log_name = "set"
	plain = true
	await enter(7905, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var b := builds()
	await sleep(3.0)
	Tech.grant_everything()
	if host:
		b.add_conveyor(Vector3(60, 1, 60), Vector3(68, 1, 60), b.new_line_id())
		b.add_conveyor(Vector3(68, 1, 60), Vector3(68, 1, 68), b.new_line_id())
		b.add_rows([{"type": "water_main", "a": Vector3(60, 0.5, 76), "b": Vector3(72, 0.5, 76), "paid": 50.0}])
		b.changed.emit()
	player().global_position = Vector3(64, 0.3, 64 + (3 if host else -3))
	await sleep(4.0)
	await meet("laid")

	if not host:
		b.add_rows([{"type": "hay_compressor", "position": Vector3(50, 0, 60), "yaw": 0.0, "paid": 100.0},
			{"type": "belt_pole", "position": Vector3(50, 0, 70), "yaw": 0.0, "segments": 1, "paid": 20.0}])
		b.changed.emit()
		await sleep(1.0)
		b.compressors[0].set_switched_off(true)
	await same("soon", func() -> bool: return b.compressors[0].switched_off, func(v: bool) -> bool: return v, 9.0)

	if not host:
		b.stack_belt_pole(b.belt_poles[0], 2, 40.0)
	await same("pole", func() -> Array: return [b.belt_poles.size(), b.belt_poles[0].segments, b.belt_poles[0].build_cost()], func(v: Array) -> bool: return v == [1, 3, 60.0], 9.0)

	if not host:
		b.paint_building(b.conveyors.filter(func(c: Node) -> bool: return c.a.distance_to(Vector3(60, 1, 60)) < 0.1)[0], 5)
	await same("bend", func() -> int: return corner().paint, func(v: int) -> bool: return v == 5, 9.0)

	var belt: Node = b.conveyors.filter(func(c: Node) -> bool: return c.a.distance_to(Vector3(60, 1, 60)) < 0.1)[0]
	var stood: int = belt._built_legs.size()
	await meet("legs counted")
	if not host:
		w("legs %d, taken out %s" % [stood, belt.set_leg_out(belt._built_legs[0].origin)])
	await same("legs", func() -> int: return stood - belt._built_legs.size(), func(v: int) -> bool: return v >= 1, 5.0)

	await meet("leg out")
	if host:
		w("put back %s" % belt.set_leg_out(belt.legs_out[0], true))
	await same("leg back", func() -> int: return stood - belt._built_legs.size(), func(v: int) -> bool: return v == 0, 5.0)

	if host:
		b.add_rows([{"type": "decoration", "id": "wildflowers", "position": Vector3(40, 0, 90), "yaw": 0.0, "paid": 5.0}])
		b.changed.emit()
	await sleep(1.5)
	if host:
		b.add_rows([{"type": "decoration", "id": "gazanias", "position": Vector3(40, 0, 90), "yaw": 0.0, "paid": 5.0}])
		b.changed.emit()
	await same("flowers", func() -> int: return b.every_placed().filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.has_method("to_dict") and n.to_dict().get("type") == "decoration" and n.global_position.distance_to(Vector3(40, 0, 90)) < 0.5).size(), func(v: int) -> bool: return v == 2, 4.0)

	if not host:
		b.water_mains[0].move_glass(4.0)
	await same("glass", func() -> Vector3: return b.water_mains[0].glass_spot.snapped(Vector3.ONE * 0.1), func(v: Vector3) -> bool: return v.is_equal_approx(Vector3(64, 0.5, 76)), 9.0)

	if not host:
		props().spawn("bucket", Transform3D(Basis(), player().global_position + Vector3(0, 0.5, 1)), {})
		await sleep(1.0)
		player().get("carry").call("take", items_of("bucket")[0])
	await sleep(3.0)
	await meet("bucket")
	var ps: Node = mp.world_sync.props_sync
	ps._hide_carried()
	var shown := items_of("bucket").size()
	ps._show_carried()
	w("SAME hands %s %d of %d" % ["ok" if shown == (0 if host else 1) and items_of("bucket").size() == 1 else "WRONG", shown, items_of("bucket").size()])

	if not host:
		GameState.discover(3, Vector3.ZERO)
	await same("times", func() -> bool: return GameState.first_needle_secs > 0.0, func(v: bool) -> bool: return v)

	if not host:
		GameState.pile_cleared = true
	await same("cheer", func() -> bool: return GameState.pile_cleared, func(v: bool) -> bool: return v != host, 6.0)
	var sign := func() -> Node: return b.fixtures.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.to_dict().get("kind") == "sign")[0]
	if not host:
		b.add_rows([{"type": "fixture", "kind": "sign", "p": {"at": Vector3(40, 0, 80), "yaw": 0.0, "text": "A"}, "paint": 0, "paid": 400.0}])
		b.changed.emit()
		await sleep(1.0)
		var p: Dictionary = sign.call().to_dict()["p"].duplicate(true)
		p["text"] = "IRON"
		sign.call().apply_params(p)
		sign.call().paid_cost = 400.0
	await same("sign", func() -> Array: return [sign.call().to_dict()["p"].get("text"), sign.call().build_cost()], func(v: Array) -> bool: return v == ["IRON", 400.0], 9.0)

	if host:
		b.add_rows([200.0, 290.0, 420.0].map(func(c: float) -> Dictionary: return {"type": "hay_pulper", "position": Vector3(20 + c / 20.0, 0, 90), "yaw": 0.0, "paid": c}))
		b.changed.emit()
	await sleep(5.0)
	await meet("presses")
	if not host:
		var cheap: Node = b.pulpers.filter(func(n: Node) -> bool: return n.build_cost() == 200.0)[0]
		var d: Dictionary = cheap.to_dict()
		b._demolish_one(cheap)
		for n in b.pulpers:
			n.paid_cost = {34.5: 290.0, 41.0: 420.0}[snappedf(n.position.x, 0.5)]   # as the move tool does
		d["position"] += Vector3(0, 0, 4)
		b.add_rows([d])
		b.changed.emit()
	await same("prices", func() -> Array:
		var out: Array = b.pulpers.map(func(n: Node) -> float: return n.build_cost())
		out.sort()
		return out, func(v: Array) -> bool: return v == [200.0, 290.0, 420.0], 6.0)

	if host:
		for x in [0.0, 9.0, 18.0]:
			b.add_rows([{"type": "power_pole", "position": Vector3(20 + x, 0, 110), "yaw": 0.0, "paid": 10.0}])
			b.changed.emit()
			await sleep(1.0)
	else:
		await sleep(3.0)
	var row := func() -> Array: return b.power_poles.filter(func(n: Variant) -> bool: return is_instance_valid(n) and absf(n.global_position.z - 110.0) < 0.1)
	if host:
		w("joined %d %d" % [b.join_poles(row.call()[0], row.call()[1]), b.join_poles(row.call()[1], row.call()[2])])
	await sleep(4.0)
	await meet("poles stand")
	w("links %s" % [row.call().map(func(n: Node) -> int: return n.links_at.size())])
	if not host:
		b.demolish(row.call().filter(func(n: Node) -> bool: return absf(n.global_position.x - 29.0) < 0.1)[0])
	await sleep(4.0)
	await meet("pole gone")
	w("links %s, cuts %s" % [row.call().map(func(n: Node) -> int: return n.links_at.size()), row.call().map(func(n: Node) -> int: return n.cuts_at.size())])
	await same("poles", func() -> Array: return row.call().map(func(n: Node) -> int: return n.cuts_at.size()), func(v: Array) -> bool: return v == [0, 0])
	if not host:
		for i in 3:
			b.add_rows([{"type": "fixture", "kind": "rotated_foundation", "p": {"pose": Transform3D(Basis(Vector3.RIGHT, PI / 2), Vector3(60 + i * 4, 2, 100)), "span": Vector2(4, 4)}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
	await same("upright", func() -> int: return b.fixtures.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.to_dict().get("kind") == "rotated_foundation").size(), func(v: int) -> bool: return v == 3, 6.0)

	if not host:
		for yaw in [0.0, PI]:
			b.add_rows([{"type": "fixture", "kind": "quarter_pipe", "p": {"at": Vector3(80, 0, 100), "yaw": yaw}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
	await same("pipes", func() -> Array:
		var out: Array = b.fixtures.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.to_dict().get("kind") == "quarter_pipe").map(func(n: Node) -> float: return snappedf(n.params()["yaw"], 0.1))
		out.sort()
		return out, func(v: Array) -> bool: return v == [0.0, 3.1], 9.0)

	if host:
		for tri in [1, 3]:
			b.add_rows([{"type": "platform", "position": Vector3(80, 1, 80), "span": Vector2(4, 4), "tri": tri, "paid": 40.0}])
		b.changed.emit()
	await sleep(6.0)
	await meet("triangles")
	var halves := func() -> Array: return [1, 3].map(func(t: int) -> int: return b.platforms.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.tri == t)[0].paint)
	if not host:
		b.paint_building(b.platforms.filter(func(n: Node) -> bool: return n.tri == 1)[0], 5)
		b.paint_building(b.platforms.filter(func(n: Node) -> bool: return n.tri == 3)[0], 3)
	await same("halves", halves, func(v: Array) -> bool: return v == [5, 3], 9.0)

	var fixed := func(kind: String) -> Array:
		var out: Array = b.fixtures.filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.to_dict().get("kind") == kind)
		out.sort_custom(func(p: Node, q: Node) -> bool: return p.global_position.x < q.global_position.x)
		return out
	if not host:
		for x in [90.0, 98.0]:
			b.add_rows([{"type": "fixture", "kind": "wall_tilt_outer", "p": {"at": Vector3(x, 0, 60), "yaw": 0.0}, "paint": 0, "paid": 40.0}])
			b.changed.emit()
			await sleep(3.0)
		b.paint_building(fixed.call("wall_tilt_outer")[0], 5)
	else:
		await sleep(6.0)
	await same("corners", func() -> Array: return fixed.call("wall_tilt_outer").map(func(n: Node) -> Array: return [n.global_position.x, n.paint]), func(v: Array) -> bool: return v == [[90.0, 5], [98.0, 0]], 9.0)

	if not host:
		b.add_rows([{"type": "fixture", "kind": "belt_hanger", "p": {"at": Vector3(90, 3, 70), "yaw": 0.0}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
		await sleep(5.0)
		for i in 4:   # as a belt laid through it does
			var h: Node = fixed.call("belt_hanger")[0]
			var p: Dictionary = h.params()
			p["yaw"] = 0.3 * (i + 1)
			h.apply_params(p)
			b.changed.emit()
			await sleep(1.0)
	else:
		await sleep(9.0)
	if not host:
		await sleep(5.0)
		b.paint_building(fixed.call("belt_hanger")[0], 5)
		for yaw in [0.0, PI]:
			b.add_rows([{"type": "fixture", "kind": "sign", "p": {"at": Vector3(110, 1, 60), "yaw": yaw, "text": "IN" if yaw == 0.0 else "OUT"}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
	else:
		await sleep(5.0)
	await same("back to back", func() -> Array:
		var out: Array = fixed.call("sign").filter(func(n: Node) -> bool: return n.global_position.x > 100.0).map(func(n: Node) -> String: return n.params()["text"])
		out.sort()
		return out, func(v: Array) -> bool: return v == ["IN", "OUT"], 9.0)
	await same("hanger painted", func() -> int: return fixed.call("belt_hanger")[0].paint, func(v: int) -> bool: return v == 5, 1.0)
	await same("hanger", func() -> Array: return fixed.call("belt_hanger").map(func(n: Node) -> float: return snappedf(n.params()["yaw"], 0.1)), func(v: Array) -> bool: return v.size() == 1 and is_equal_approx(v[0], 1.2), 6.0)

	if not host:
		for slack in [0.0, 2.0]:
			b.add_rows([{"type": "fixture", "kind": "beam_cable", "p": {"a": Vector3(110, 3, 80), "b": Vector3(118, 3, 80), "slack": slack}, "paint": 0, "paid": 40.0}])
		for yaw in [0.0, PI / 2]:
			b.add_rows([{"type": "fixture", "kind": "gate", "p": {"at": Vector3(110, 0, 100), "yaw": yaw}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
		await sleep(6.0)
		fixed.call("gate")[0].toggle()
	else:
		await sleep(6.0)
	await same("cables", func() -> int: return fixed.call("beam_cable").size(), func(v: int) -> bool: return v == 2)
	await same("gates", func() -> Array: return [0.0, PI / 2].map(func(yaw: float) -> bool: return fixed.call("gate").filter(func(n: Node) -> bool: return is_equal_approx(n.params()["yaw"], yaw))[0].is_open()), func(v: Array) -> bool: return v == [true, false])

	# the host's word about a second sign on a spot, before the sign itself is there
	if not host:
		var ms: Node = mp.world_sync.machines_sync
		ms._rescan()
		var one: String = ms._nodes.keys().filter(func(k: String) -> bool: return k.begins_with("d:yard_sign|110.00"))[0]
		w("SAME unknown twin %s %s" % ["ok" if ms._local_key(one.replace("yaw", "yaw9")) == "" and ms._local_key(one) == one else "WRONG", one])
	else:
		w("SAME unknown twin ok here")

	if not host:
		GameState.board_lamp_off = true
	await same("lamp", func() -> bool: return GameState.board_lamp_off, func(v: bool) -> bool: return v)

	# the sky, as the sandbox menu sets it: held at noon by the host, then fast by the guest
	var was: Variant = SaveManager.current_sandbox
	SaveManager.current_sandbox = true
	var dc: Node = mp.world_sync._day_cycle()
	if host:
		dc.forced = true
		dc.speed = 0.0
		dc.set_hour(15.0)
	await same("sky held", func() -> Array: return [dc.forced, dc.speed, snappedf(dc.hour(), 0.5)], func(v: Array) -> bool: return v == [true, 0.0, 15.0], 7.0)
	if not host:   # as after a long load: its run is behind, the host's word sets it right
		GameState.run_secs -= 120.0
		dc.offset += 120.0
	await same("sky still held", func() -> Array: return [dc.forced, snappedf(dc.hour(), 0.1)], func(v: Array) -> bool: return v[0] and absf(v[1] - 15.0) < 0.15, 8.0)
	if not host:
		dc.speed = 60.0
	await same("sky fast", func() -> Array: return [dc.forced, dc.speed], func(v: Array) -> bool: return v == [true, 60.0], 3.0)
	if not host:
		dc.speed = 0.0
	await sleep(6.0)
	await meet("stopped")
	FileAccess.open(dir + "/val_day_" + role, FileAccess.WRITE).store_var(dc.day_number())
	await sleep(1.0)
	await same("sky stopped", func() -> Array: return [dc.forced, dc.speed, dc.day_number() - int(FileAccess.open(dir + "/val_day_" + other, FileAccess.READ).get_var())], func(v: Array) -> bool: return v == [true, 0.0, 0], 1.0)
	if not host:   # NORMAL
		dc.forced = false
		dc.speed = 1.0
		dc.follow_run_clock()
	await same("sky normal", func() -> Array: return [dc.forced, absf(fposmod(dc.offset + 100.0, dc.CYCLE_SECS) - 100.0) < 4.0], func(v: Array) -> bool: return v == [false, true], 7.0)
	SaveManager.current_sandbox = was

	w("carries %s" % [player().get("carry").call("held")])
	await meet("going")
	if not host:
		w("end")
		get_tree().change_scene_to_file(mp.MENU_SCENE)
		await sleep(6.0)
		quit()
		return
	await sleep(8.0)
	w("SAME left %s %d" % ["ok" if items_of("bucket").size() == 1 else "WRONG", items_of("bucket").size()])
	w("end")
	await sleep(1.0)
	quit()
