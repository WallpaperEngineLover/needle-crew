extends "res://mods/needle_party/mp_testlib.gd"
# Things both sides must agree on that no other test looks at. Fresh Day-0 game, ~135 s. Out: MP_SYNC/agree_<role>.txt.
#  colours: the host edits a swatch twice, the guest another in the same moment: the same swatches on both sides
#  socket:  the guest takes the needle out of a pulper's clock socket: none in the host's, none comes back, and it runs
#           at 100% again on both sides
#  needle:  the guest takes a needle of a given kind out of the cabinet and drops it: the same kind on the host
#  handed in: the host puts that one back, then the guest one of the host's: no new find, and on nobody's list of needles out
#  decks:   two half decks on one tile, both on both sides
#  line:    a guest gives the second half of a belt line another number: the host has it
#  mast:    both press for a crane's next mast at once: one more mast, paid once; then both lower it, and one it came with
#  sale:    a guest's stand sells 100 of scrap and 50 of hay as one sum: only the scrap is its to sell
#  load:    the guest orders a new load of hay for cash: paid once, no debt, the same pile on both sides
# Pass: every line that starts with SAME is the same on both sides, "mast" says 3 and twice the same number, "lowered"
# [2, 0] and [1, 0], "handed in" [0, 2, false], "sale" 100, "load" debt 0.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.


func add(d: Dictionary) -> void:
	mp.send_builds(0, [d], [])
	await mp.world_sync.on_builds([d], [])


func same(tag: String, v: Variant, wait := 2.5) -> void:
	await sleep(wait)
	await meet(tag)
	w("SAME %s %s" % [tag, v.call()])
	await sleep(0.5)   # the other one reads up to 0.25 s later


# both sides within a few ms
func at_once(tag: String) -> void:
	await meet(tag)
	await sleep(0.5)
	await sleep(1.0 - fmod(Time.get_unix_time_from_system(), 1.0))


func hand_in(idx: int) -> void:
	world().get("live").consume_needle(mp.world_sync._needle_bodies()[idx])
	GameState.deposit_needle(idx, Vector3.ZERO)


func _ready() -> void:
	log_name = "agree"
	await enter(7864, "@up;", 90.0)
	await meet("up", 90.0)
	var b := builds()
	var host := role == "host"
	await sleep(3.0)
	var n0: int = GameState.needle_positions.size()

	if host:
		Paint.set_colours(5, Color.RED, Color.BLUE)
	await sleep(1.5)
	await meet("both at once")
	if host:
		Paint.set_colours(5, Color.GREEN, Color.BLUE)
	else:
		Paint.set_colours(6, Color.YELLOW, Color.BLACK)
	await same("colours", func() -> Variant: return Paint.to_dict().get("edited"))

	if host:
		await add({"type": "hay_pulper", "position": Vector3(40, 0, 40), "yaw": 0.0})
	await sleep(2.0)
	var pulper: Node3D = b.pulpers.back()
	if host:
		b.clocks.add_socket(pulper, Transform3D(Basis(), Vector3(0, 1, 1)), 1.0)
		pulper.set_meta("clock_needles", [[3, 1]])
		b.clocks._keep(pulper)
	await same("socket in", func() -> Variant: return [b.clocks.needles_of(pulper), b.clocks.socket_of(pulper) != null], 3.0)
	if host:
		b.clocks.set_clock(pulper, 1.5)
	await same("clock up", func() -> Variant: return b.clocks.clock_of(pulper), 3.0)
	if not host:
		GameState.needle_out.remove_at(GameState.needle_out.find(b.clocks.take_out(b.clocks.socket_of(pulper))))
	await same("socket out", func() -> Variant: return [b.clocks.needles_of(pulper), b.clocks.socket_of(pulper) != null, b.clocks.clock_of(pulper)], 5.0)
	if host:
		b.clocks.remove_socket(b.clocks.socket_of(pulper))
	await same("socket gone", func() -> Variant: return [b.clocks.needles_of(pulper), b.clocks.socket_of(pulper) != null], 3.0)

	if not host:
		b.plugs.unplug(pulper)
	await same("plug", func() -> Variant: return b.plugs.unplugged(pulper))

	if not host:
		GameState.needle_stock[3] = 2
		var idx: int = GameState.withdraw_needle(3, Vector3(20, 1, 20))
		world().get("live").reveal_needle(idx, mp.world_sync.player.global_position + Vector3(0, 1, 2))
	await same("needle", func() -> Variant: return [GameState.needle_positions.size() - n0, GameState.type_of(n0), mp.world_sync._needle_bodies().has(n0)])

	var found: int = GameState.needles_found
	if host:
		hand_in(n0)
	var back := func() -> Variant: return [GameState.needles_found - found, GameState.needle_stock[3], not GameState.needle_out.is_empty()]
	await same("handed in", back, 3.0)
	if host:
		world().get("live").reveal_needle(GameState.withdraw_needle(3, Vector3(20, 1, 20)), mp.world_sync.player.global_position + Vector3(0, 1, 2))
	await same("the other way", func() -> Variant: return [GameState.needle_stock[3], mp.world_sync._needle_bodies().has(n0 + 1)], 3.0)
	if not host:
		mp.world_sync._needles[n0 + 1] = "held"
		mp.world_sync._needle_claim(n0 + 1)
		hand_in(n0 + 1)
	await same("handed in", back, 3.0)

	var deck := {"type": "platform", "position": Vector3(50, 3, 50), "span": Vector2(4, 4)}
	if host:
		for t in [1, 3]:
			var d := deck.duplicate()
			d["tri"] = t
			b.add_rows([d])
		b.changed.emit()
	await same("decks", func() -> Variant: return b.platforms.filter(func(p: Variant) -> bool: return is_instance_valid(p)).map(func(p: Variant) -> int: return int(p.tri)), 4.0)

	if host:
		b.add_conveyor(Vector3(60, 1, 60), Vector3(64, 1, 60), 5)
		b.add_conveyor(Vector3(64, 1, 60), Vector3(68, 1, 60), 5)
		b.changed.emit()
	var ids := func() -> Variant:
		var out: Array = b.conveyors.filter(func(c: Variant) -> bool: return is_instance_valid(c) and c.a.z > 59.0).map(func(c: Variant) -> int: return c.line_id)
		return [out.size(), out.size() == 2 and out[0] == out[1]]
	await same("line", ids, 3.0)
	if not host:
		b.conveyors.back().line_id = b.new_line_id()
		b.changed.emit()
	await same("line cut", ids, 3.0)

	if host:
		await add({"type": "skyline_crane", "position": Vector3(90, 0, 90), "yaw": 0.0, "paid": 1.0, "sections": 2, "extra": {}})
		for id in Cfg.CRANE_SECTION_PARTS:
			GameState.depot_give({id: 1000})
	await sleep(4.0)
	var crane: Node = b.skyline_cranes.back()
	var part := str(Cfg.CRANE_SECTION_PARTS.keys()[0])
	var had: int = GameState.depot_count(part)
	await at_once("press")
	crane.climb()
	await same("mast", func() -> Variant: return [crane.sections, had - GameState.depot_count(part), int(crane.mast_parts(1)[part])], 5.0)

	for i in 2:
		await at_once("lower %d" % i)
		crane.lower()
		await same("lowered", func() -> Variant: return [crane.sections, had - GameState.depot_count(part)], 5.0)

	var cash := [GameState.money, Tech.hay_price()]
	if not host and is_instance_valid(b.stand):
		b.stand._pending += 100.0
		b.stand._batch_idle = 1.0
		await sleep(0.3)
		b.stand._pending += 50.0
		b.stand._pending_hay += 50.0
	await same("sale", func() -> Variant: return [is_instance_valid(b.stand), snappedf((GameState.money - cash[0]) / cash[1], 1.0)], 6.0)

	if host:
		GameState.money = 1.0e9
		GameState.hay_total = 0.0
		GameState.hay_returned = 0.0
		GameState.pile_cleared = true
	for list in ["needle_taken", "discovered"]:
		var all: PackedByteArray = GameState.get(list)
		all.fill(1)
		GameState.set(list, all)
	var stock: PackedInt32Array = GameState.needle_stock
	stock.fill(2)
	if host:
		GameState.needle_stock = stock
	await sleep(2.0)
	var before := [GameState.money, GameState.debt, GameState.stacks_ordered, GameState.next_stack_fee()]
	w("before the load %s, may order %s, blocked %s" % [before, [GameState.may_order_pile(), GameState.load_needs(), GameState.lot_missing()], world().landing_zone.is_blocked()])
	if not host:
		world().load_panel.order_requested.emit(true)
	await sleep(8.0)
	await wait_for("guest", "@loaded;", 40.0) if host else null
	if not host:
		var t := 0.0
		while (mp.phase != mp.Phase.IN_WORLD or mp.world_sync == null) and t < 40.0:
			await sleep(0.25)
			t += 0.25
		await sleep(2.0)
		w("@loaded;")
	await sleep(3.0)
	w("SAME load money %.0f debt %.0f stacks %d seed %d hay %.0f" % [GameState.money, GameState.debt, GameState.stacks_ordered, GameState.run_seed, GameState.hay_total / 1000.0])
	await finish(20.0)
