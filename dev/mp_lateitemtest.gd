extends "res://mods/needle_party/mp_testlib.gd"
# An item made while the game takes another one out of the yard, as a machine's throw is when the factory's step
# ends right then. Fresh Day-0 game, ~45 s: the host does that with 10 bricks, and drops 10 others beside them,
# then with a fast brick and a hot ingot.
# Out: MP_SYNC/fly_<role>.txt. Pass: "late 10, others 10" on both sides, at the same heights, and "listed 20";
# on the host "true" three times each for a fast brick and a hot ingot.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.


func brick(at: Vector3, strands: int) -> Node3D:
	return props().spawn("eco_brick", Transform3D(Basis(), at), {"strands": strands})


func heights(strands: int) -> Array:
	return items_of("eco_brick").filter(func(it: Node3D) -> bool: return it.strands == strands and it.is_inside_tree()) \
		.map(func(it: Node3D) -> float: return snappedf(it.global_position.y, 0.1))


func look(when: String) -> void:
	var late := heights(77)
	var others := heights(66)
	w("%s: late %d, others %d, listed %d, heights %s / %s" % [when, late.size(), others.size(), items_of("eco_brick").size(), late, others])


func throw_all(at: Vector3) -> Array:
	var fast := brick(at, 88)
	fast.linear_velocity = Vector3.UP * 32.0
	BeltPath.mark_machine_throw(fast)
	return [fast, props().spawn("copper_ingot", Transform3D(Basis(), at + Vector3(0, 0, 1)), HotIngots.stamp())]


func fast_and_hot() -> void:
	var at: Vector3 = mp.world_sync.player.global_position + Vector3(0, 2.5, -3)
	var late: Array = []
	var old := brick(at + Vector3(3, 0, 0), 40)
	old.tree_exiting.connect(func() -> void: late.append_array(throw_all(at)), CONNECT_ONE_SHOT)
	props().remove(old)
	var others := throw_all(at + Vector3(1, 0, 0))
	await sleep(0.1)
	for e in [["late", late], ["others", others]]:
		w("%s: in the yard %s, checked all the way %s, glows %s" % [e[0], e[1][0].is_inside_tree() and e[1][1].is_inside_tree(),
			e[1][0].continuous_cd, e[1][1]._shells.size() > 0 and e[1][1].is_processing()])


func _ready() -> void:
	await enter(7827)
	await sleep(3.0)
	await meet("ready")
	if role == "host":
		for i in 10:
			var at: Vector3 = mp.world_sync.player.global_position + Vector3(i * 0.6 - 3.0, 2.5, -2)
			var old := brick(at + Vector3(0, 0, 3), 40)
			old.tree_exiting.connect(func() -> void: brick(at, 77).linear_velocity = Vector3.UP * 2.0, CONNECT_ONE_SHOT)
			await sleep(0.1)
			props().remove(old)
			brick(at + Vector3(0, 0, 1), 66).linear_velocity = Vector3.UP * 2.0
	await meet("thrown")
	await sleep(0.3)
	look("in the air")
	await sleep(5.0)
	look("landed")
	if role == "host":
		await sleep(2.0)
		await fast_and_hot()
	await finish(30.0)
