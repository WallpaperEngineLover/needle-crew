extends "res://mods/needle_party/mp_haylib.gd"
# Loads must neither get lost nor be paid twice. Fresh Day-0 game, ~110 s. Out: MP_SYNC/keep_<role>.txt.
#  turned:  ten bales on the host's belt, the guest turns the line round
#  spliced: the guest puts a splitter into it
#  thin:    40 loose straws on a belt, the guest takes it down
#  claw:    the host's arm holds a bale, the guest takes the arm down
#  pile:    a guest's pile grows by 15 in the moment the host takes it over
#  ingots:  three iron ingots reach the stand on its belt, then the guest throws one into the mouth: paid once
#  records: the guest's own stand sells once more than the host's: nobody's records change
#  debt:    with a debt a bale is sold: half of it is paid off once
#  vac:     the guest leaves with 100 straws in its vac and loose ones in the air: those the host has seen are there as well
# Pass: every line that starts with SAME says "ok", 8 for the guest and 9 for the host.
const TURN_Z := 60.0
const THIN_Z := 68.0
var paid := 0.0   # by the host's own stand


func same(tag: String, v: Callable, good: Callable, wait := 3.0) -> void:
	await sleep(wait)
	await meet(tag)
	var got: Variant = v.call()
	w("SAME %s %s %s" % [tag, "ok" if good.call(got) else "WRONG", got])
	await sleep(0.5)


func row(z: float) -> Array:
	return builds().conveyors.filter(func(c: Variant) -> bool: return is_instance_valid(c) and not c.is_queued_for_deletion() and absf(c.a.z - z) < 0.5)


# bales on belts and on the ground
func bales() -> int:
	var n: int = items_of("hay_bale").size()
	for p in BeltPath._live:
		if is_instance_valid(p) and p.is_inside_tree():
			for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
				n += 1 if int(p.run.kind_of(i)) == BeltRun.Kind.BALE else 0
	return n


# hay in this corner of the yard: on belts, in piles, single straws, and what the game has put back into the big pile
func strands(at: Vector3, r := 12.0) -> int:
	var n := 0
	for it in items_of("hay_tuft"):
		n += int(it.strands) if it.global_position.distance_to(at) < r else 0
	for b in world().get("live")._active:
		n += 1 if is_instance_valid(b) and b.is_inside_tree() and not b.has_meta("needle_index") and b.global_position.distance_to(at) < r else 0
	for c in row(THIN_Z):
		for i in range(int(c.run.first()), int(c.run.first()) + int(c.run.count())):
			n += int(c.run.strands_of(i))
	return n + int(GameState.hay_returned)


func lay(z: float, n: int) -> void:
	var line: int = builds().new_line_id()
	for i in n:
		builds().add_conveyor(Vector3(60 + i * 4, 1, z), Vector3(64 + i * 4, 1, z), line)


func _ready() -> void:
	log_name = "keep"
	plain = true
	await enter(7899, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var pl: Node3D = player()
	await sleep(3.0)
	Tech.grant_everything()
	if host:
		lay(TURN_Z, 8)
		lay(THIN_Z, 8)
		builds().add_rows([{"type": "robotic_arm", "position": Vector3(40, 0, 70), "yaw": 0.0, "tier": 1, "paid": 100.0}])
		builds().changed.emit()
		stand().sold.connect(func(_n: Variant, amount: Variant) -> void: paid += float(amount))
	pl.global_position = Vector3(68, 0.3, TURN_Z + (3 if host else -3))
	await sleep(4.0)
	await meet("laid")
	if host:
		for i in 10:
			var x := 66.0 + i * 0.9   # far from the ends: what falls off there is not meant here
			row(TURN_Z).filter(func(c: Node) -> bool: return x >= c.a.x and x < c.b.x)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(x, 1, TURN_Z))
	await sleep(1.0)
	var all := bales()
	w("bales at first %d" % all)
	await meet("loaded")
	if not host:
		builds().reverse_conveyor(row(TURN_Z)[0])
	await same("turned", bales, func(v: int) -> bool: return v == 10, 9.0)
	if host:
		for i in 4:
			row(TURN_Z).filter(func(c: Node) -> bool: return minf(c.a.x, c.b.x) > 83.0)[0].push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, Vector3(87.5 - i * 0.8, 1, TURN_Z))
		w("before the splitter %d" % bales())
	await sleep(1.0)
	await meet("more")
	if not host:
		builds().splice_compact_splitter(row(TURN_Z).filter(func(c: Node) -> bool: return absf(minf(c.a.x, c.b.x) - 76.0) < 0.5)[0], Vector3(78, 1, TURN_Z), PI * 0.5, false)
	await same("spliced", bales, func(v: int) -> bool: return v >= 13, 12.0)   # the splitter's own room can take one

	var corner := Vector3(70, 0, THIN_Z)
	var had := strands(corner, 30.0)
	pl.global_position = corner + Vector3(0, 0.3, 3 if host else -3)
	await sleep(1.0)
	if host:
		for i in 40:
			world().get("live").spawn(Vector3(60.6 + (i % 4) * 1.5, 1.35, THIN_Z + (i % 3) * 0.05), Basis(), Vector3.ZERO, Color(0.86, 0.74, 0.4), false)
			await sleep(0.02)
	await sleep(4.0)   # a guest hears of loose straws that join a heap a moment later
	await meet("strewn")
	w("strewn %d" % (strands(corner, 30.0) - had))
	if not host:
		for c in row(THIN_Z):
			builds().demolish_piece(c)
	await same("thin", func() -> int: return strands(corner, 30.0) - had, func(v: int) -> bool: return v > 20 and v <= 42, 6.0)   # not twice. What a guest sees is a few straws behind

	var arm: Node = builds().robotic_arms[0]
	all = bales()
	await meet("arm")
	if host:
		arm._claw_rec = {"kind": BeltRun.Kind.BALE, "strands": 400, "needle": -1, "state": {"strands": 400}, "seq": -1, "held": 1}
	await sleep(1.0)
	await meet("arm holds")
	if not host:
		builds().demolish(arm)
	await same("claw", func() -> int: return bales() - all, func(v: int) -> bool: return v == 1)

	var heap := Vector3(30, 0, 70)
	var lay_there := strands(heap, 3.0)
	await meet("heap")
	await sleep(0.5)
	await sleep(1.0 - fmod(Time.get_unix_time_from_system(), 1.0))
	if not host:
		props().spawn("hay_tuft", Transform3D(Basis(), heap + Vector3(0, 0.3, 0)), {"strands": 15})
	await sleep(0.4)
	var pile: Node = items_of("hay_tuft").filter(func(n: Node3D) -> bool: return n.global_position.distance_to(heap) < 3.0)[0]
	if host:
		await sleep(0.05)
		w("taken over: %s" % mp.world_sync.props_sync.host_take(pile))
	else:
		var st: Dictionary = pile.to_state()
		st["strands"] = 30
		pile.from_state(st)
	await same("pile", func() -> int: return strands(heap, 3.0) - lay_there, func(v: int) -> bool: return v == 30)

	# a sale only the guest's own stand has made
	await meet("records")
	var bests := func() -> Array: return ["best_sale", "best_sale_strands", "best_combo", "best_income"].map(func(f: String) -> float: return float(GameState.get(f)))
	var best_was: Array = bests.call()
	if not host:
		stand()._pending = 900.0
		stand()._pending_hay = 900.0
		stand()._combo = 70
		stand()._count_load()
		stand()._commit()
		w("records %s -> %s, log %s" % [best_was, bests.call(), GameState._income_log.size()])
	await same("records", bests, func(v: Array) -> bool: return str(v) == str(best_was), 4.0)

	var money: float = GameState.money
	if host:
		paid = 0.0
		var iron: int = BeltRun.kind_of_item("iron_ingot")
		for i in 3:
			w("ingot aboard %d" % stand()._belt.push_record(iron, 0, -1, {}, stand()._belt._point_at(0.4)))
			await sleep(1.5)
	else:
		await sleep(4.5)
	await sleep(8.0)
	await meet("three")
	if not host:
		props().spawn("iron_ingot", Transform3D(Basis(), stand()._payout_area.global_position + Vector3(0, 0.4, 0)), {})
	await sleep(6.0)
	if host:
		put("paid", paid)
	await meet("told")
	await same("ingots", func() -> Array: return [snappedf(GameState.money - money, 0.01), snappedf(told("paid"), 0.01)],
		func(v: Array) -> bool: return v[0] > 1.0 and absf(v[0] - v[1]) < 0.02)

	if host:
		GameState.debt = 1000.0
	await sleep(3.0)
	await meet("owing")
	money = GameState.money
	if host:
		paid = 0.0
		stand()._belt.push_record(BeltRun.Kind.BALE, 400, -1, {"strands": 400}, stand()._belt._point_at(0.4))
	await sleep(10.0)
	if host:
		put("half", paid)
	await meet("half")
	await same("debt", func() -> Array: return [snappedf(1000.0 - GameState.debt, 0.01), snappedf(GameState.money - money, 0.01)],
		func(v: Array) -> bool: return v[0] > 0.1 and absf(v[0] - v[1]) < 0.02 and absf(v[1] - told("half")) < 0.02)

	var here := ground(Vector3(14, 0, 24))
	pl.global_position = here + Vector3(0, 0.3, 4 if host else -4)
	await sleep(1.0)
	await meet("last place")
	if not host:
		ready_vac()
	var before := strands(here, 200.0)
	var heaps_were: int = items_of("hay_tuft").reduce(func(n: int, t: Node) -> int: return n + int(t.strands), 0)
	await sleep(4.0)
	await meet("full")
	if not host:
		for i in 40:   # far enough from each other to stay single straws, until the game puts them back a moment later
			world().get("live").spawn(here + Vector3(1.3 * (i % 8) - 4.5, 1.5, 1.3 * (i / 8) - 2.5), Basis(), Vector3.ZERO, Color(0.86, 0.74, 0.4), false)
		await sleep(0.3)
		w("end")
		mp.leave()
		await sleep(4.0)
		quit()
		return
	await sleep(8.0)
	var lies := strands(here, 200.0) - before
	var heaps: int = items_of("hay_tuft").reduce(func(n: int, t: Node) -> int: return n + int(t.strands), 0) - heaps_were
	w("SAME vac %s %d, %d in heaps" % ["ok" if heaps >= 100 and lies > 100 and lies <= 140 else "WRONG", lies, heaps])
	w("end")
	await sleep(1.0)
	quit()


func put(what: String, v: float) -> void:
	FileAccess.open(dir + "/val_" + what, FileAccess.WRITE).store_var(v)


func told(what: String) -> float:
	return float(FileAccess.open(dir + "/val_" + what, FileAccess.READ).get_var())
