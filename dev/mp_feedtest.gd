extends "res://mods/needle_party/mp_haylib.gd"
# Hay a guest throws into machines and belts by hand: the host's has to get all of it, once. Fresh Day-0 game, ~80 s.
# Out: MP_SYNC/feed_<role>.txt.
#  press:   40 loose straws onto the feed deck of a compressor
#  scan:    40 loose straws into the front of a scanner
#  wad:     a wad of 60 into the same
#  covered: 40 loose straws into the open end of a covered conveyor
#  far:     the same with the host 90 m away, who has never heard of these straws
# Pass: every line that starts with SAME says "ok", 5 for the host.
const COUNT := 40


func built(kind: String) -> Node3D:
	for list in ["compressors", "scanners", "conveyors"]:
		for n in builds().get(list):
			if is_instance_valid(n) and String(n.to_dict().get("type", "")) == kind:
				return n
	return null


func drop_hay(at: Vector3) -> void:
	for i in COUNT:
		world().get("live").spawn(at + Vector3((i % 5) * 0.06 - 0.12, 0.05 * (i % 3), (i % 4) * 0.06 - 0.09), Basis(), Vector3.ZERO, Color(0.86, 0.74, 0.4), false)
		await sleep(0.05)


# the most the host's had at one time, above what it had before
func most(count: Callable, seconds: float) -> int:
	var before: int = count.call()
	var top := 0
	var t := 0.0
	while t < seconds:
		await get_tree().physics_frame
		t += 1.0 / Engine.physics_ticks_per_second
		top = maxi(top, count.call() - before)
	return top


func on_belt(p: Node3D) -> int:
	var n := 0
	for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
		n += int(p.run.strands_of(i))
	return n


func step(tag: String, want: int, count: Callable, throw: Callable) -> void:
	await meet(tag)
	if role == "host":
		var got: int = await most(count, 8.0)
		w("SAME %s %s %d of %d" % [tag, "ok" if absi(got - want) <= want / 20 else "WRONG", got, want])
	else:
		await sleep(0.5)
		await throw.call()
	await meet(tag + " done")


func _ready() -> void:
	log_name = "feed"
	plain = true
	await enter(7895, "@up;", 90.0)
	await meet("up", 90.0)
	var host := role == "host"
	var pl: Node3D = player()
	await sleep(3.0)
	Tech.grant_everything()
	var at := Vector3(40, 0, 60)
	if host:
		builds().add_rows([{"type": "hay_compressor", "position": at, "yaw": 0.0, "paid": 100.0},
			{"type": "haystack_scanner", "position": at + Vector3(12, 0, 0), "yaw": 0.0, "tier": 1, "paid": 100.0},
			{"type": "enclosed_conveyor", "a": at + Vector3(24, 1, 0), "b": at + Vector3(24, 1, 12), "tier": 0, "paid": 100.0}])
		builds().changed.emit()
	await sleep(5.0)
	await meet("built")
	var press := built("hay_compressor")
	var scanner := built("haystack_scanner")
	var belt := built("enclosed_conveyor")
	w("press %s, scanner %s, belt %s, only rows %s, open to %s" % [press, scanner, belt, belt.record_only, belt.loose_mouth])
	pl.global_position = press._intake.global_position + Vector3(3 if host else -3, 0.3, 0)
	await sleep(1.0)
	var top: Vector3 = press._intake.global_position + Vector3(0, 0.6, 0)
	await step("press", COUNT, func() -> int: return int(press.stored), func() -> void: await drop_hay(top))

	pl.global_position = scanner._scan_area.global_position + Vector3(3 if host else -3, 0.3, 0)
	await sleep(1.0)
	var front: Vector3 = scanner._scan_area.global_position + Vector3(0, 0.6, 0)
	await step("scan", COUNT, func() -> int: return int(scanner.stored), func() -> void: await drop_hay(front))
	await step("wad", 60, func() -> int: return int(scanner.stored), func() -> void: props().spawn("hay_wad", Transform3D(Basis(), front + Vector3(0, 0.3, 0)), {"strands": 60, "stored": 60}))

	var end: Vector3 = belt._point_at(0.25) + Vector3(0, 0.35, 0)
	pl.global_position = end + Vector3(3 if host else -3, 0.3, 0)
	await sleep(1.0)
	await step("covered", COUNT, func() -> int: return on_belt(belt), func() -> void: await drop_hay(end))
	if host:
		pl.global_position = end + Vector3(0, 0.3, 90)
	await sleep(12.0)
	await step("far", COUNT, func() -> int: return on_belt(belt), func() -> void: await drop_hay(end))
	await finish(20.0)
	quit()
