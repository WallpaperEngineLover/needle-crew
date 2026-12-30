extends "res://mods/needle_party/mp_haylib.gd"
# What the yard's small things look like to the other player (mp_yard.gd). Fresh Day-0 game, ~130 s.
# Out: MP_SYNC/yard_<role>.txt.
#  doors:  the host opens the warehouse and the yard gate, the guest a gate built into a fence, then the other way round
#  fire:   the guest lights a heap that is the host's: it burns away on both, the host sees a fire and sees it end
#  vac:    the guest's vac takes loose straw the host has dropped
#  sale:   the guest sells everything in the yard: the host's buckets are gone on both sides and stay gone
#  needle: the guest holds a needle out of the pile: it is on the host's list for the save, and off it once it is dropped
#  in vac: the host's vac holds a needle: it is nowhere in the guest's yard, and where it was let go afterwards
#  back:   the guest presses RETURN NEEDLES TO THE STACK: the needle is off the ground on both sides
#  lost:   the guest's own copy of the stand takes a needle out of its hand: the host's game has buried another of that kind
#  thrown: the needle is let go first, so every PC has it and every stand takes it: still only one is buried
#  truck:  the guest stands at the tail of the parked truck with a bale: it is taken once it is put down, not before
#  under:  the guest builds a deck over a bale of the host's, out of reach: it is gone for both
#  carried: the same button, with a needle in a bale the guest carries: it stays in there
#  prize:  the guest has taken the clock's prize: still so after RESYNC, and noted with the host
#  names:  a second guest of the same name does not get the first one's tools
#  full vac: somebody comes back with more hay noted than the vac holds: the tools are there as well
#  emptied: the guest's vac was emptied right before RESYNC: the host does not count the hay in it any more, and what the
#          guest had in the hands is back in the pile
#  rule:   the host changes a yard option and switches the board's lamp while the guest loads: both hold for the guest
#  alone:  the host plays on alone: the notes go with the save all the same
#  sweep:  the guest clears the floor: the host's heap is gone on both sides
#  hatch:  the host turns the key: the guest's hatch is unlocked too
#  tools:  the guest gets a broom of its own: still there after RESYNC, and lying in the yard once the guest has left
# Pass: every line that starts with SAME says "ok", 21 for the guest and 26 for the host.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd and mp_haylib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.


func same(tag: String, v: Callable, good: Callable, wait := 3.0) -> void:
	await sleep(wait)
	await meet(tag)
	var got: Variant = v.call()
	w("SAME %s %s %s" % [tag, "ok" if good.call(got) else "WRONG", got])
	await sleep(0.5)


func open_ones() -> Array:
	var y: Node = mp.world_sync.yard_sync
	var out := []
	for k in y._doors():
		if y._is_open(y._doors()[k]):
			out.append("bay" if k == "bay" else ("yard" if k == "yard" else "gate"))
	out.sort()
	return out


func _ready() -> void:
	log_name = "yard"
	plain = true
	await enter(7870, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var b := builds()
	var pl: Node = world().get("player")
	var y: Node = mp.world_sync.yard_sync
	await sleep(3.0)
	Tech.grant_everything()
	if host:
		b.add_rows([{"type": "fixture", "kind": "gate", "p": {"at": Vector3(40, 0, 40), "yaw": 0.0}, "paint": 0, "paid": 40.0}])
		b.changed.emit()
	await sleep(4.0)
	w("doors %s, bay %s, fence %s, fixtures %s" % [y._doors().keys(), world().get("bay_door"), y._fence(), b.fixtures.size()])
	var gate: Variant = y._doors().values().filter(func(n: Node) -> bool: return n.has_method("toggle") and not n.has_method("slam") and not n.has_method("set_open"))
	var start := open_ones()
	w("open at first %s" % [start])
	await meet("read")
	await sleep(0.5)
	if host:
		world().bay_door.call("slam" if "bay" in start else "open")
		y._fence().set_open(not "yard" in start)
	elif not gate.is_empty():
		gate[0].toggle()
	var turned := ["bay", "gate", "yard"].filter(func(k: String) -> bool: return not k in start)
	await same("doors", open_ones, func(v: Array) -> bool: return v == turned and v != start, 6.0)
	if not host:
		world().bay_door.call("open" if "bay" in start else "slam")
		y._fence().set_open("yard" in start)
	elif not gate.is_empty():
		gate[0].toggle()
	await same("doors back", open_ones, func(v: Array) -> bool: return v == start, 6.0)

	var at := ground(Vector3(40, 0, 60))
	if host:
		props().spawn("hay_wad", Transform3D(Basis(), at + Vector3(0, 0.4, 0)), {"strands": 60, "stored": 60})
	await sleep(3.0)
	await meet("heap")
	var heaps := func() -> int: return items_of("hay_wad").filter(func(it: Node3D) -> bool: return it.global_position.distance_to(at) < 4.0).size()
	w("heaps %d" % heaps.call())
	if not host:
		pl.global_position = at + Vector3(0, 0.3, 1.6)
		pl.lighter.light_at(items_of("hay_wad").filter(func(it: Node3D) -> bool: return it.global_position.distance_to(at) < 4.0)[0].global_position)
	await sleep(1.0)
	var shown: int = y._fires.size()
	w("fires of others %d" % shown)
	await same("fire", func() -> Array: return [heaps.call(), shown, y._fires.size()],
		func(v: Array) -> bool: return v == [0, 1 if host else 0, 0], 14.0)

	var spot := ground(Vector3(14, 0, 20))
	pl.global_position = spot + (Vector3(0, 0.3, 3) if host else Vector3(0, 0.3, 1.2))
	await sleep(1.0)
	await meet("at the spot")
	if host:
		await sleep(0.5)
		for i in 4:   # more or closer ones become a heap
			world().get("live").spawn(spot + Vector3(0.9 * (i % 2) - 0.4, 0.3, 0.9 * int(i / 2.0) - 0.4), Basis(), Vector3.ZERO, Color(0.86, 0.74, 0.4))
	else:
		# they fold into a heap or the pile after a while
		for i in 40:
			await sleep(0.1)
			if mp.world_sync.strands_sync._ghost.size() >= 3:
				break
	var straws := func() -> int: return (world().get("live").get("_active") as Array).filter(func(s: Variant) -> bool: return is_instance_valid(s) and s.is_inside_tree() and s.global_position.distance_to(spot) < 3.0).size()
	w("straws %d" % straws.call())
	var copies := 0
	var had := 0
	if not host:
		var strands: Node = mp.world_sync.strands_sync
		copies = strands._ghost.size()
		pl.set("current_tool", Player.Tool.YARD_VAC)
		pl.yard_vac.set_active(true)
		pl.yard_vac.set("_has_bite", true)
		pl.yard_vac.set("_bite", spot)
		Input.action_press("primary")
		strands._take_in_reach(pl)
		Input.action_release("primary")
		w("copies left %d, ours %d" % [strands._ghost.size(), (world().get("live").get("_active") as Array).filter(func(s: Variant) -> bool: return is_instance_valid(s) and not s.freeze and not s.has_meta("mp_ghost")).size()])
		had = strands._ghost.size()
	else:
		await sleep(1.0)
	var mine: int = mp.world_sync.strands_sync._ghost.size()
	await same("vac", func() -> Array: return [copies, had, mine], func(v: Array) -> bool: return v[2] >= 3 if host else v[0] >= 3 and v[1] == 0, 1.0)

	if host:
		for i in 3:
			props().spawn("bucket", Transform3D(Basis(), at + Vector3(10 + i, 0.3, 0)), {})
	await sleep(3.0)
	await meet("buckets")
	w("buckets %d" % items_of("bucket").size())
	if not host:
		pl.global_position = at + Vector3(-10, 0.3, 0)
		world().sell_all_dialog.confirmed.emit()
	await same("sale", func() -> Array: return [items_of("bucket").size(), mp.world_sync.props_sync.yard_sale],
		func(v: Array) -> bool: return v == [0, false], 9.0)

	var idx: int = GameState.needle_positions.size()
	await meet("number")
	await sleep(0.5)
	if not host:
		GameState.register_needle(Vector3.ZERO, null, 2)
		GameState.needle_taken[idx] = 1
		pl.hand.take_needle(idx, pl.global_position + Vector3(0, 1, 0))
	await same("needle held", func() -> Array: return [GameState.needle_out.has(idx), mp.world_sync._needle_type(idx) < 1000],
		func(v: Array) -> bool: return v == [host, true])
	if host:
		y._write_notes()
		var c := ConfigFile.new()
		c.load(y.NOTES)
		var found: int = GameState.needles_found
		mp.world_sync._lend(idx, false)   # as after loading: in the stock, on no list
		y._read_notes()
		w("noted %s, found %d more on loading" % [c.get_value(y._slot(), "lent", []) == [idx], GameState.needles_found - found])
		GameState.needles_found = found
		GameState.pile_needles_found -= 1
		GameState.needles_by_type[2] -= 1
		mp.world_sync._lend(idx, true)
	if not host:
		world().get("live").consume_needle(mp.world_sync._needle_bodies()[idx])
		GameState.deposit_needle(idx, Vector3.ZERO)
	await same("needle in", func() -> bool: return GameState.needle_out.has(idx), func(v: bool) -> bool: return not v)

	var vac_at := ground(Vector3(14, 0, 24))
	pl.global_position = vac_at + Vector3(0, 0.3, 2.0 if host else -2.0)
	await sleep(1.0)
	var lies: int = GameState.needle_positions.size()
	await meet("vac number")
	await sleep(0.5)
	if host:
		GameState.register_needle(Vector3.ZERO, null, 3)
		GameState.needle_taken[lies] = 1
		world().get("live").reveal_needle(lies, vac_at + Vector3(0, 0.3, 0))
		await sleep(1.5)
		pl.yard_vac._needles.append(mp.world_sync._needle_bodies()[lies])
	else:
		await sleep(1.5)
	await same("in vac", func() -> bool: return mp.world_sync._needle_bodies().has(lies), func(v: bool) -> bool: return v == host, 2.0)
	if host:
		await get_tree().physics_frame   # or the vac's last move of it still counts after ours
		pl.yard_vac._needles.clear()
		mp.world_sync._needle_bodies()[lies].global_position = vac_at + Vector3(1.5, 0.3, 0)
	await same("let go", func() -> Vector3: return mp.world_sync._needle_bodies()[lies].global_position.snapped(Vector3.ONE * 0.5) if mp.world_sync._needle_bodies().has(lies) else Vector3.INF,
		func(v: Vector3) -> bool: return v.distance_to(vac_at + Vector3(1.5, 0, 0)) < 1.0)
	if host:
		props().spawn("hay_bale", Transform3D(Basis(), vac_at + Vector3(0, 0.3, -1)), {"strands": 400})
	await sleep(2.0)
	await meet("bale with a needle")
	var stuffed: Node = items_of("hay_bale").filter(func(n: Node3D) -> bool: return n.global_position.distance_to(vac_at) < 3.0)[0]
	if not host:
		pl.get("carry").call("take", stuffed)
		await sleep(0.5)
		stuffed.needle_index = lies - 1
	await sleep(3.0)
	w("in the guest's hand: %d, needle %d" % [mp.world_sync.props_sync._owner.get(stuffed.get_meta("mp_id"), 0), stuffed.needle_index])
	await meet("bale in hand")
	if not host:
		world().needle_panel.return_requested.emit()
	await same("carried", func() -> bool: return stuffed.needle_index == lies - 1, func(v: bool) -> bool: return v)
	if not host:
		stuffed.needle_index = -1
		pl.get("carry").call("drop")
	# buried again under a number both know, of the same kind and in the same place
	await same("back", func() -> Array: return [mp.world_sync._needle_bodies().has(lies), GameState.needle_positions.size() - lies, GameState.type_of(lies + 1), GameState.needle_taken[lies + 1], GameState.needle_positions[lies + 1] != Vector3.ZERO],
		func(v: Array) -> bool: return v == [false, 2, 3, 0, true])
	if host:
		props().remove(stuffed)

	var last: int = GameState.needle_positions.size()
	await meet("last number")
	await sleep(0.5)
	if not host:
		GameState.register_needle(Vector3.ZERO, null, 5)
		GameState.needle_taken[last] = 1
		pl.hand.take_needle(last, pl.global_position + Vector3(0, 1, 0))
		await sleep(2.0)
		world().get("live").consume_needle(mp.world_sync._needle_bodies()[last])
		GameState.lose_needle(last, 5, 0.0, GameState.NeedleLoss.SCRAPPED)
	else:
		await sleep(2.0)
	await same("lost", func() -> Array: return [mp.world_sync._needle_bodies().has(last), GameState.needle_positions.size() - last, GameState.type_of(last + 1), GameState.needle_taken[last + 1] if GameState.needle_taken.size() > last + 1 else -1],
		func(v: Array) -> bool: return v == [false, 2, 5, 0])

	var thrown: int = GameState.needle_positions.size()
	await meet("thrown number")
	await sleep(0.5)
	if not host:
		GameState.register_needle(Vector3.ZERO, null, 5)
		GameState.needle_taken[thrown] = 1
		pl.hand.take_needle(thrown, pl.global_position + Vector3(0, 1, 0))
		await sleep(1.0)
		pl.hand.drop_held()
		await sleep(2.0)
		world().get("live").consume_needle(mp.world_sync._needle_bodies()[thrown])
		GameState.lose_needle(thrown, 5, 0.0, GameState.NeedleLoss.SCRAPPED)
		await sleep(1.0)
		# the stand of a third player
		mp.to_host(&"_rx_needle_req", ["lost", thrown, Vector3.ZERO, 5, Vector3(GameState.NeedleLoss.SCRAPPED, 0, 0)])
	else:
		await sleep(3.0)
		w("the host has it too: %s" % mp.world_sync._needle_bodies().has(thrown))
	await same("thrown", func() -> Array: return [mp.world_sync._needle_bodies().has(thrown), GameState.needle_positions.size() - thrown], func(v: Array) -> bool: return v == [false, 2])

	var tail: Node = world().get("truck")
	if host:
		tail.snap_parked()
		await sleep(1.0)
		props().spawn("hay_bale", Transform3D(Basis(), ground(Vector3(14, 0, 34)) + Vector3(0, 0.4, 0)), {})
	await sleep(3.0)
	await meet("truck here")
	var cargo: Node = items_of("hay_bale").filter(func(n: Node3D) -> bool: return n.global_position.distance_to(ground(Vector3(14, 0, 34))) < 3.0)[0]
	if not host:
		pl.get("carry").call("take", cargo)
		await sleep(0.5)
	pl.global_position = tail.loading_point() + (Vector3(0, 0.3, 0) if not host else Vector3(5, 0.3, 5))
	await sleep(1.5)
	w("cargo at %s, the point %s" % [cargo.global_position, tail.loading_point()])
	var load := func() -> Array: return [is_instance_valid(cargo) and not cargo.is_queued_for_deletion(), int(GameState.contract_parts.get("hay_bale", 0))]
	await same("truck", load, func(v: Array) -> bool: return v == [true, 0])
	if not host and is_instance_valid(cargo):
		pl.get("carry").call("drop")
	await same("put down", load, func(v: Array) -> bool: return v == [false, 1])
	if host:
		tail.state = DeliveryTruck.State.AWAY
		tail.visible = false

	var under := ground(Vector3(18, 0, 30))
	if host:
		props().spawn("hay_bale", Transform3D(Basis(), under + Vector3(0, 0.4, 0)), {})
	await sleep(3.0)
	await meet("bale")
	var bales := func() -> int: return items_of("hay_bale").filter(func(it: Node3D) -> bool: return it.global_position.distance_to(under) < 3.0).size()
	w("bales %d" % bales.call())
	if not host:
		pl.global_position = under + Vector3(0, 0.3, 7)
		await sleep(0.5)
		b.add_rows([{"type": "platform", "position": under + Vector3(0, 0.1, 0), "span": Vector2(4, 4), "paid": 0.0}])
		for it in items_of("hay_bale").filter(func(n: Node3D) -> bool: return n.global_position.distance_to(under) < 3.0):
			props().fold_away(it)   # as the build tool clears the spot
		b.changed.emit()
	await same("under", bales, func(v: int) -> bool: return v == 0, 6.0)

	if host:
		props().spawn("hay_wad", Transform3D(Basis(), vac_at + Vector3(2, 0.4, 2)), {"strands": 60, "stored": 60})
	await sleep(10.0)   # the game spares what has only just come down
	await meet("litter")
	var litter: int = items_of("hay_wad").size()
	if not host:
		mp._rx_event.rpc_id(1, "sweep", {})
	await same("sweep", func() -> Array: return [litter > 0, items_of("hay_wad").size()], func(v: Array) -> bool: return v == [true, 0], 5.0)

	var hatch: Node = world().floor_hatch
	if host:
		hatch.turn_key(null)
	await same("hatch", func() -> bool: return hatch.unlocked, func(v: bool) -> bool: return v, 9.0)

	if not host:
		GameState.owned_tools.erase("broom")
		mp.kit_base = GameState.owned_tools.keys()
		GameState.grant_tool("broom")
		GameState.forcetron_taken = true   # the clock's prize
	await sleep(2.0)
	await meet("resync")
	if host:
		var twin: int = mp.players.keys().filter(func(p: int) -> bool: return p != 1)[0]
		mp.players[77] = {"name": mp.players[twin].name, "color": Color.RED, "state": "world"}
		var theirs := [y.kit_of(77), y.kit_of(twin)]
		y.on_event(77, "kit", {"tools": []})
		mp.players.erase(77)
		y.peer_gone(77, null)
		theirs.append(Array(y._notes["kits"].get(mp.players[twin].name, [])).filter(func(id: String) -> bool: return id != y.PRIZE))
		mp.players[78] = {"name": "Back again", "color": Color.RED, "state": "world"}
		y._notes["kits"]["Back again"] = ["pitchfork"]
		y._notes["vacs"]["Back again"] = int(Tech.vac_capacity()) + 5
		var again := [y.vac_of(78) == int(Tech.vac_capacity()), y.kit_of(78)]
		mp.players.erase(78)
		y.peer_gone(78, null)
		w("SAME full vac %s %s" % ["ok" if again == [true, ["pitchfork"]] else "WRONG", again])
		w("SAME names %s %s" % ["ok" if theirs == [[], ["broom"], ["broom"]] else "WRONG", theirs])
		y.on_event(twin, "vac", {"hay": 200, "loose": 30})   # what it said last before it emptied the vac
		y.set_meta("back", GameState.hay_returned)
		GameState.owned_tools.erase("broom")
		mp.request_resync()
		GameState.board_lamp_off = not GameState.board_lamp_off
		var cfg := get_node("/root/Cfg")
		cfg.always_day = not cfg.always_day
		w("the guest is %s as the rule changes" % [mp.players.values().map(func(p: Dictionary) -> String: return p.get("state", ""))])
		mp._rules_hash = mp.host_rules().hash()   # as if the word had come before the world
	await sleep(4.0)
	var t := 0.0
	while t < 40.0 and (mp.world_sync == null or mp.phase == mp.Phase.LOADING or mp.players.values().any(func(p: Dictionary) -> bool: return p.get("state") == "loading")):
		await sleep(0.5)
		t += 0.5
	await same("tools", func() -> bool: return GameState.has_tool("broom"), func(v: bool) -> bool: return v != host)
	if host:
		var back: float = GameState.hay_returned - float(y.get_meta("back"))
		w("SAME prize noted %s %s" % ["ok" if y.prize_of(y._kits.keys()[0]) and not GameState.forcetron_taken else "WRONG", y._kits])
		w("SAME emptied %s %s, %.0f back" % ["ok" if y._vacs.values() == [0] and is_equal_approx(back, 30.0) else "WRONG", y._vacs, back])
	if not host:
		w("SAME prize %s %s" % ["ok" if GameState.forcetron_taken else "WRONG", GameState.forcetron_taken])
	await meet("rule")
	FileAccess.open(dir + "/day_" + role, FileAccess.WRITE).store_var([get_node("/root/Cfg").always_day, GameState.board_lamp_off])
	await meet("rule said")
	var days: Array = ["host", "guest"].map(func(r: String) -> Array: return FileAccess.open(dir + "/day_" + r, FileAccess.READ).get_var())
	w("SAME rule %s %s" % ["ok" if days[0] == days[1] else "WRONG", days])
	if not host:
		w("end")
		mp.leave()
		await sleep(4.0)
		quit()
		return
	await sleep(6.0)
	var left: int = props().items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and String(it.item_id) == "broom").size()
	w("SAME left %s %d" % ["ok" if left == 1 else "WRONG", left])
	mp.leave()
	await sleep(2.0)
	y = mp.world_sync.yard_sync if mp.world_sync != null else null
	if y != null:
		y._saved_at = 1
		await sleep(2.0)
	w("SAME alone %s %s" % ["ok" if y != null and y._saved_at != 1 else "WRONG", y])
	w("end")
	await sleep(1.0)
	quit()
