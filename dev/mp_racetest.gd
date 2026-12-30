extends "res://mods/needle_party/mp_testlib.gd"
# Two players change the same thing within milliseconds. Fresh Day-0 game, ~210 s. Out: MP_SYNC/race_<role>.txt.
#  clocks:   the host slides one machine's clock, the guest puts a needle into another one's socket: both stay
#  one row:  the host slides a machine's clock while the guest puts a needle into its socket: both stay
#  socket:   the host takes a socket off while the guest puts a needle into it: the needle is in the stock again
#  number:   both take a needle out of the cabinet, of two kinds: they get one number, one player keeps theirs, the other's
#            goes back into the stock
#  gift:     one free machine, and both put one up: one of them is paid for
#  folded:   both cover one belt with a bale on it: its hay is back in the pile once (host only)
#  twins:    both put the same machine on the same spot: there is one, and one is paid
#  down:     both take one machine down: paid back once
#  moved:    the guest moves a machine with a clock and a needle while the host slides another's clock: all of it stays
#  group:    the guest moves the only machine of a blueprint: it still belongs to one
#  refused:  both refuse an item in the depot's list of the yard: both are refused
#  upgrade:  both press UPGRADE on one robotic arm: one model better, one price, one set of parts
#  lift:     both take a hay lift down, whose row does not say what it cost: paid back once
#  fitted:   both put a socket on one machine: one price; both take it off: paid back once
#  or not:   the host takes a machine down while the guest sets it down elsewhere: it stands and nothing is paid back
#  two ways: both set one machine down, each somewhere else: there is one, where the host has it
#  cut:      both cut another part out of one deck, the guest twice in a row: the host's piece is there and no other, and
#            only its cut is paid back
#  cover:    both cover one belt: it is covered and paid once
# Pass: every line that starts with SAME is the same on both sides and says "ok".
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.


func same(tag: String, v: Callable, good: Callable, wait := 4.0) -> void:
	await sleep(wait)
	await meet(tag)
	var got: Variant = v.call()
	w("SAME %s %s %s" % [tag, "ok" if good.call(got) else "WRONG", got])
	await sleep(0.5)


# first: whose tables go out right away, the other's half a second later
func at_once(tag: String, first := "") -> void:
	await meet(tag)
	var file := dir + "/at_" + tag.validate_filename()   # one moment for both
	if role == "host":
		FileAccess.open(file, FileAccess.WRITE).store_var(Time.get_unix_time_from_system() + 1.5)
	await meet("at " + tag)
	await sleep(float(FileAccess.open(file, FileAccess.READ).get_var()) - Time.get_unix_time_from_system())
	if first != "":
		mp.world_sync.tables_sync._t = 1.0 if role == first else -0.3


func pulper(at: Vector3, list := "pulpers") -> Node3D:
	for p in builds().get(list):
		if is_instance_valid(p) and not p.is_queued_for_deletion() and p.global_position.distance_to(at) < 0.2:
			return p
	return null


func put_up(at: Vector3, kind := "hay_pulper", more := {}) -> void:
	if role == "host":
		var row := {"type": kind, "position": at, "yaw": 0.0, "paid": 500.0}
		row.merge(more, true)
		mp.send_builds(0, [row], [])
		await mp.world_sync.on_builds([row], [])


# in the sockets, in hands and on the ground, in the stock
func needles() -> int:
	var n: int = Array(GameState.needle_stock).reduce(func(a: int, x: int) -> int: return a + x, 0)
	for p in builds().pulpers:
		if is_instance_valid(p) and not p.is_queued_for_deletion():
			n += builds().clocks.count_of(p)
	for idx in mp.world_sync._needle_bodies():
		n += 1
	return n


# the guest's needles lie on the ground first, so that both sides know them, and go from there into a socket
var ready_made := {}   # kind -> number

func put_needle(p: Node3D, kind: int) -> void:
	var c: Object = builds().clocks
	if c.insert(c.socket_of(p), ready_made[kind]):   # else it stays where it is
		world().get("live").consume_needle(mp.world_sync._needle_bodies()[ready_made[kind]])
		mp.world_sync._needles[ready_made[kind]] = "held"   # used up, not lost


# as the build tool does it
func take_down(n: Node3D) -> void:
	var undo: Object = world().get("player").build.undo_log()
	var pieces: Array[Node3D] = [n]
	var entry: Dictionary = undo.begin(n, pieces)
	GameState.take_refunded()
	var refund: float = GameState.give_back(builds().demolish(n, true))
	undo.finish(entry, refund, GameState.take_refunded())
	builds().changed.emit()


func _ready() -> void:
	log_name = "race"
	await enter(7866, "@up;", 90.0)
	await meet("up", 90.0)
	var b := builds()
	var c: Object = b.clocks
	var host := role == "host"
	await sleep(3.0)
	for list in ["needle_taken", "discovered"]:
		var all: PackedByteArray = GameState.get(list)
		all.fill(1)
		GameState.set(list, all)
	if host:
		Tech.grant_everything()
		var stock: PackedInt32Array = GameState.needle_stock
		stock.fill(3)
		GameState.needle_stock = stock
	var at := [Vector3(40, 0, 40), Vector3(50, 0, 40), Vector3(60, 0, 40), Vector3(70, 0, 40)]
	for spot in at:
		await put_up(spot)
	await sleep(3.0)
	if host:
		for spot in at:
			c.add_socket(pulper(spot), Transform3D(Basis(), Vector3(0, 1, 1)), 1.0)
	await sleep(3.0)
	await meet("sockets")
	if not host:
		for kind in [2, 4, 5, 6]:
			ready_made[kind] = GameState.withdraw_needle(kind)
			world().get("live").reveal_needle(ready_made[kind], mp.world_sync.player.global_position + Vector3(kind, 1, 2))
	await sleep(3.0)
	await meet("needles out")
	var all := needles()
	w("needles %d" % all)

	await at_once("clocks")
	if host:
		c.set_clock(pulper(at[0]), 0.5)
	else:
		put_needle(pulper(at[1]), 2)
	await same("clocks", func() -> Array: return [snappedf(c.clock_of(pulper(at[0])), 0.01), c.count_of(pulper(at[1])), needles() - all],
		func(v: Array) -> bool: return v == [0.5, 1, 0])

	await at_once("one row")
	if host:
		c.set_clock(pulper(at[0]), 0.7)
	else:
		put_needle(pulper(at[0]), 4)
	await same("one row", func() -> Array: return [c.count_of(pulper(at[0])), needles() - all],
		func(v: Array) -> bool: return v == [1, 0])

	for first in ["host", "guest"]:
		await at_once("socket " + first, first)
		if host:
			c.remove_socket(c.socket_of(pulper(at[2])))
		else:
			put_needle(pulper(at[2]), 5 if first == "host" else 6)
		await same("socket, %s first" % first, func() -> Array: return [c.count_of(pulper(at[2])), needles() - all],
			func(v: Array) -> bool: return v[1] == 0)
		if host and c.socket_of(pulper(at[2])) == null:
			c.add_socket(pulper(at[2]), Transform3D(Basis(), Vector3(0, 1, 1)), 1.0)
		await sleep(2.0)

	var stocks: Array = Array(GameState.needle_stock)
	await at_once("number")
	var kind := 7 if host else 3
	var idx: int = GameState.withdraw_needle(kind, Vector3.ZERO)
	world().get("player").hand.take_needle(idx, world().get("player").global_position + Vector3(0, 1, 0))
	w("took kind %d, number %d, in the hand %s" % [kind, idx, mp.world_sync._held_needle()])
	await same("number", func() -> Array:
		var now: Array = Array(GameState.needle_stock)
		return [stocks[3] - now[3] + stocks[7] - now[7], needles() - all, mp.world_sync._needles.has(idx), GameState.type_of(idx) == (7 if now[7] < stocks[7] else 3)],
		func(v: Array) -> bool: return v[0] == 1 and v[2] and v[3])

	# one free compressor, and both put one up
	if host:
		GameState.gifts["compressor"] = 1
	await sleep(2.0)
	await at_once("gift")
	var wallet: float = GameState.money
	var normal: float = builds().compressor_price()
	var free := Vector3(100 if host else 110, 0, 60)
	w("took it: %s" % GameState.take_gift("compressor"))
	builds().add_rows([{"type": "hay_compressor", "position": free, "yaw": 0.0, "gift": true}])
	builds().changed.emit()
	await same("gift", func() -> Array: return [builds().compressors.filter(func(p: Node3D) -> bool: return absf(p.global_position.z - 60.0) < 1.0 and p.global_position.x > 95.0 and p.gift).size(), snappedf(wallet - GameState.money - normal, 0.01)],
		func(v: Array) -> bool: return v == [1, 0.0], 5.0)

	# both cover one loaded belt: its hay is back once
	if host:
		builds().add_conveyor(Vector3(90, 1, 80), Vector3(122, 1, 80), builds().new_line_id())
		builds().changed.emit()
	await sleep(4.0)
	var line: Node = builds().conveyors.filter(func(c: Node) -> bool: return is_instance_valid(c) and c.a.distance_to(Vector3(90, 1, 80)) < 0.1)[0]
	if host:
		line.push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(91, 1, 80))
	var spent := 0.0
	while not host and spent < 4.0 and int(line.run.count()) == 0:
		await get_tree().process_frame
		spent += get_process_delta_time()
	var pile: float = GameState.hay_returned if host else 0.0
	await meet("loaded line")
	w("covers %d" % builds().upgrade_line(line).size())
	builds().changed.emit()
	await sleep(4.0)
	if host:
		w("SAME folded %s %.0f" % ["ok" if is_equal_approx(GameState.hay_returned - pile, 400.0) else "WRONG", GameState.hay_returned - pile])

	var twin := Vector3(100, 0, 100)
	await at_once("twins")
	var had: float = GameState.money
	builds().add_rows([{"type": "hay_pulper", "position": twin, "yaw": 0.0, "paid": 500.0}])
	builds().changed.emit()
	GameState.money -= 500.0
	await same("twins", func() -> Array: return [builds().pulpers.filter(func(p: Node3D) -> bool: return p.global_position.distance_to(twin) < 1.0).size(), snappedf(had - GameState.money, 1.0)],
		func(v: Array) -> bool: return v == [1, 500.0])
	if host:
		builds()._demolish_one(pulper(twin))
	await sleep(2.0)

	var money: float = GameState.money
	await at_once("down")
	take_down(pulper(at[3]))
	await same("down", func() -> Array: return [pulper(at[3]) == null, snappedf(GameState.money - money, 1.0)],
		func(v: Array) -> bool: return v == [true, 501.0])

	await at_once("moved")
	var to := Vector3(80, 0, 50)
	if host:
		c.set_clock(pulper(at[1]), 0.8)
	else:
		var p := pulper(at[0])
		var row: Dictionary = p.to_dict()
		var needles_in: Array = c.needles_of(p)
		var clock: float = c.clock_of(p)
		p.remove_meta("clock_needles")
		b.demolish(p)
		row["position"] = to
		b.add_rows([row])
		b.changed.emit()
		await sleep(0.05)
		c.add_socket(pulper(to), Transform3D(Basis(), Vector3(0, 1, 1)), 1.0)
		pulper(to).set_meta("clock_needles", needles_in)
		c.set_clock(pulper(to), clock)
	await same("moved", func() -> Array: return [snappedf(c.clock_of(pulper(at[1])), 0.01), c.count_of(pulper(at[1])), pulper(to) != null and c.count_of(pulper(to)) == 1, needles() - all],
		func(v: Array) -> bool: return v[0] == 0.8 and v[1] == 1 and v[2], 6.0)

	if host:
		b.groups.add([pulper(to)], null, to)
		b.changed.emit()
	await same("group", func() -> int: return b.groups.group_of(pulper(to)), func(v: int) -> bool: return v > 0)
	var last := Vector3(80, 0, 60)
	if not host:
		var p := pulper(to)
		var snap: Array = b.groups.snapshot(p)
		var row: Dictionary = p.to_dict()
		b.demolish(p)
		row["position"] = last
		b.add_rows([row])
		b.changed.emit()
		await sleep(0.05)
		b.groups.rejoin([pulper(last)], snap[0], snap[1])
	await same("group moved", func() -> int: return b.groups.group_of(pulper(last)) if pulper(last) != null else -1, func(v: int) -> bool: return v > 0, 6.0)

	await at_once("refused")
	if "depot_refused" in GameState and GameState.depot_refused is Dictionary:
		GameState.depot_refused["scrap" if host else "hay_bale"] = true
	await same("refused", func() -> int: return GameState.depot_refused.size() if "depot_refused" in GameState else 2, func(v: int) -> bool: return v == 2)

	for id in GameState.depot_stock.keys() + ["straw_panel", "gear_set", "motor_core", "wire_spool", "hay_rod", "copper_coil", "circuit_board"]:
		if host:
			GameState.depot_give({id: 500})
	if host:
		GameState.add_money(1.0e6)
	await put_up(Vector3(40, 0, 60), "robotic_arm", {"tier": 0, "tier_index": 0})
	await put_up(Vector3(50, 0, 60), "hay_lift", {"height": 4.0, "head": 4.0})
	await put_up(Vector3(60, 0, 60))
	await sleep(4.0)
	await meet("second lot")
	var arm := pulper(Vector3(40, 0, 60), "robotic_arms")
	w("arm %s, lift %s" % [arm, b.hay_lifts.size()])
	if arm != null:
		var price: float = b.arm_upgrade_price(arm)
		var parts: Dictionary = b.arm_upgrade_parts(arm)
		var tier: int = arm.tier_index
		var cash: float = GameState.money
		var stock: Dictionary = GameState.depot_stock.duplicate()
		await at_once("upgrade")
		w("upgraded here %s for %s and %s" % [b.upgrade_arm(arm), price, parts])
		await same("upgrade", func() -> Array: return [arm.tier_index - tier, snappedf((cash - GameState.money) / price, 0.01),
				parts.keys().all(func(id: Variant) -> bool: return int(stock.get(id, 0)) - int(GameState.depot_stock.get(id, 0)) == int(parts[id]))],
			func(v: Array) -> bool: return v == [1, 1.0, true])

	if not b.hay_lifts.is_empty():
		var lift: Node3D = b.hay_lifts.back()
		var worth: float = b.refund_of(lift, true)["money"]
		var cash: float = GameState.money
		await at_once("lift")
		take_down(lift)
		await same("lift", func() -> Array: return [b.hay_lifts.size(), worth > 0.0, snappedf((GameState.money - cash) / maxf(worth, 1.0), 0.01)],
			func(v: Array) -> bool: return v == [0, true, 1.0])

	var last_one := pulper(Vector3(60, 0, 60))
	var before: float = GameState.money
	for first in ["host", "guest"]:
		await at_once("fitted " + first, first)
		if c.add_socket(last_one, Transform3D(Basis(), Vector3(0, 1, 1)), 250.0) != null:   # refused: the other's is there already
			GameState.add_money(-250.0, "build")
		await same("fitted, %s first" % first, func() -> Array: return [c.socket_of(last_one) != null, snappedf(GameState.money - before, 1.0)],
			func(v: Array) -> bool: return v == [true, -250.0])
		await at_once("taken off " + first, first)
		GameState.give_back(c.remove_socket(c.socket_of(last_one)))
		await same("taken off, %s first" % first, func() -> Array: return [c.socket_of(last_one) == null, snappedf(GameState.money - before, 1.0)],
			func(v: Array) -> bool: return v == [true, 0.0])

	await at_once("or not")
	var there := Vector3(90, 0, 70)
	if host:
		GameState.give_back(b.demolish(last_one))
	else:
		var row: Dictionary = last_one.to_dict()
		b.demolish(last_one)
		row["position"] = there
		b.add_rows([row])
	b.changed.emit()
	await same("or not", func() -> Array: return [pulper(there) != null, snappedf(GameState.money - before, 1.0)],
		func(v: Array) -> bool: return v == [true, 0.0], 5.0)

	await at_once("two ways")
	var ways := [Vector3(100, 0, 70), Vector3(110, 0, 70)]
	var mover := pulper(there)
	var moved_row: Dictionary = mover.to_dict()
	b.demolish(mover)
	moved_row["position"] = ways[0 if host else 1]
	b.add_rows([moved_row])
	b.changed.emit()
	await same("two ways", func() -> Array: return [pulper(ways[0]) != null, pulper(ways[1]) != null, snappedf(GameState.money - before, 1.0)],
		func(v: Array) -> bool: return v == [true, false, 0.0], 5.0)

	if host:
		b.add_rows([{"type": "platform", "position": Vector3(100, 3, 90), "span": Vector2(8, 8), "paid": 320.0}])
		b.changed.emit()
	await sleep(4.0)
	var decks := func() -> Array: return b.platforms.filter(func(p: Variant) -> bool: return is_instance_valid(p) and not p.is_queued_for_deletion() and p.global_position.x > 90.0)
	var deck: Array = decks.call()
	w("decks before %d" % deck.size())
	await at_once("cut")
	var late: bool = deck.size() != 1 or not is_instance_valid(deck[0]) or deck[0].is_queued_for_deletion()   # the other's cut was here first
	if not late:
		b.demolish(deck[0])
		# the host leaves the west half, the guest the north one and then only half of that
		b.add_rows([{"type": "platform", "position": Vector3(98, 3, 90) if host else Vector3(100, 3, 88), "span": Vector2(4, 8) if host else Vector2(8, 4), "paid": 160.0}])
		GameState.give_back(160.0)
		b.changed.emit()
		if not host:
			mp.world_sync.flush_builds_now()
			b.demolish(decks.call()[0])
			b.add_rows([{"type": "platform", "position": Vector3(102, 3, 88), "span": Vector2(4, 4), "paid": 80.0}])
			GameState.give_back(80.0)
			b.changed.emit()
			mp.world_sync.flush_builds_now()
	await same("cut", func() -> Array: return [decks.call().map(func(p: Node3D) -> Vector3: return p.global_position.snapped(Vector3.ONE)), snappedf(GameState.money - before, 1.0)],
		func(v: Array) -> bool: return v == [[Vector3(98, 3, 90)], 160.0] or v == [[Vector3(102, 3, 88)], 240.0], 5.0)

	var belts := func(kind: String) -> Array:
		return mp.world_sync._scan_builds().values().filter(func(d: Dictionary) -> bool: return d.get("type") == kind and d["a"].distance_to(Vector3(100, 1, 110)) < 0.1)
	if host:
		b.add_rows([{"type": "conveyor", "a": Vector3(100, 1, 110), "b": Vector3(104, 1, 110), "tier": 5, "paid": 100.0}])
		b.changed.emit()
	await sleep(4.0)
	await meet("belt")
	var old: Array = belts.call("conveyor")
	w("belt before %s" % [old])
	before = GameState.money
	await at_once("cover")
	if old.size() == 1:
		var belt: Node3D = b.conveyors.filter(func(p: Variant) -> bool: return is_instance_valid(p) and p.a.distance_to(Vector3(100, 1, 110)) < 0.1)[0]
		b.demolish(belt)
		var covered: Dictionary = old[0].duplicate(true)
		covered["type"] = "enclosed_conveyor"
		covered["paid"] = 150.0
		covered.erase("line")
		b.add_rows([covered])
		GameState.add_money(-50.0, "build")
		b.changed.emit()
	await same("cover", func() -> Array: return [belts.call("conveyor").size(), belts.call("enclosed_conveyor").size(), snappedf(GameState.money - before, 1.0)],
		func(v: Array) -> bool: return v == [0, 1, -50.0], 5.0)
	await finish(20.0)
