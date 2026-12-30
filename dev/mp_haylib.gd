extends "res://mods/needle_party/mp_testlib.gd"
# Tools for the tests with hay in hand: the farmer's fork and vac, used with real mouse clicks.
# Must lie beside the test as mods/needle_party/mp_haylib.gd.
var heap_top := Vector3.ZERO
var vac_load := 100   # straws ready_vac() puts into the vac


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func stand() -> Node:
	return mp.world_sync.sell_stand()


func player() -> Node:
	return mp.world_sync.player


func find_heap() -> void:
	var field: Node = world().get("field")
	var c: Vector3 = (field as Node3D).global_position
	var best := -1.0
	var at := c
	for i in range(-60, 61):
		for j in range(-60, 61):
			var x := c.x + i * 2.0
			var z := c.z + j * 2.0
			var h := float(field.call("height_at", x, z))
			if h > best:
				best = h
				at = Vector3(x, h, z)
	heap_top = at
	w("%s heap top %s (field at %s)" % [role, at.snapped(Vector3.ONE * 0.01), c.snapped(Vector3.ONE * 0.01)])


func flank() -> Array:
	var field: Node = world().get("field")
	var s := stand() as Node3D
	var dir2 := (s.global_position - heap_top)
	dir2.y = 0.0
	dir2 = dir2.normalized()
	var p := heap_top
	for k in 400:
		p = heap_top + dir2 * (k * 0.25)
		if float(field.call("height_at", p.x, p.z)) < 1.0:
			break
	var h := float(field.call("height_at", p.x, p.z))
	var target := Vector3(p.x, h, p.z) - dir2 * 0.6
	target.y = float(field.call("height_at", target.x, target.z))
	var feet := p + dir2 * 1.2
	feet.y = 0.0
	return [target, feet]


func stand_at(feet: Vector3) -> void:
	var ws: Node = mp.world_sync
	var spot: Variant = ws.call("_safe_spot", feet, 0) if ws.has_method("_safe_spot") else null
	var p := player() as Node3D
	p.global_position = spot if spot != null else feet + Vector3(0, 0.5, 0)
	(p as CharacterBody3D).velocity = Vector3.ZERO
	await frames(6)


func look_at_point(target: Vector3) -> void:
	var p := player()
	var eye: Vector3 = p.call("eye_position")
	var d := target - eye
	var yaw := atan2(-d.x, -d.z)
	var pitch := atan2(d.y, Vector2(d.x, d.z).length())
	p.call("set_look", yaw, pitch)
	await frames(4)
	var look: Vector3 = p.call("look_direction")
	if look.dot(d.normalized()) < 0.9:
		p.call("set_look", yaw, -pitch)
		await frames(4)
		look = p.call("look_direction")
	w("%s look %s at %s: dot=%.3f" % [role, look.snapped(Vector3.ONE * 0.001), target.snapped(Vector3.ONE * 0.01),
		look.dot(d.normalized())])


func fork() -> Node:
	return player().get("pitchfork")


func equip_fork() -> void:
	var p := player()
	var tools: Dictionary = p.get_script().get_script_constant_map().get("Tool", {})
	var t := int(tools.get("PITCHFORK", 2))
	for tries in 10:
		if GameState.has_method("grant_tool") and not bool(GameState.call("has_tool", "pitchfork")):
			GameState.call("grant_tool", "pitchfork")
		p.call("_set_tool", t, true)
		await frames(10)
		if int(p.get("current_tool")) == t:
			break
		await sleep(1.0)
	if int(p.get("current_tool")) != t and fork() != null:
		fork().call("set_active", true)
	w("%s has pitchfork=%s unlocked=%s" % [role, GameState.call("has_tool", "pitchfork"), p.call("is_tool_unlocked", t)])
	w("%s tool=%s fork=%s active=%s" % [role, p.get("current_tool"), fork(), fork().get("_active") if fork() != null else "-"])


func carried() -> int:
	var f := fork()
	return int(f.call("carried_strands")) if f != null and f.has_method("carried_strands") else -1


func scoop() -> void:
	await equip_fork()
	var fl := flank()
	await stand_at(fl[1])
	for tries in 4:
		await look_at_point(fl[0])
		fork().call("scoop")
		await sleep(1.2)
		if carried() >= 30:
			break
	w("%s scooped: fork carries %d strands" % [role, carried()])


func click(action: String, ms: int) -> void:
	player().set("_mouse_captured", true)
	for down in [true, false]:
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = down
		Input.parse_input_event(ev)
		if down:
			await sleep(ms / 1000.0)


func hose() -> Node:
	return world().get("player").get("yard_vac").get("hose")


func ready_vac() -> void:
	var pl: Node = world().get("player")
	pl.set("current_tool", Player.Tool.YARD_VAC)
	pl.get("yard_vac").call("set_active", true)
	pl.get("yard_vac").call("debug_fill", vac_load)


func ground(home: Vector3) -> Vector3:
	var space := (world() as Node3D).get_world_3d().direct_space_state
	for r in 14:
		for k in 12:
			var at := home + Vector3(cos(TAU * k / 12.0), 0, sin(TAU * k / 12.0)) * r * 1.5
			var ok := stand() == null or at.distance_to(stand().global_position) > 9.0   # it buys what lands on its scale
			for o in [Vector3.ZERO, Vector3(0, 0, -4), Vector3(0, 0, 2), Vector3(4, 0, 0), Vector3(-4, 0, 0)]:
				var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(at + o + Vector3.UP * 12, at + o + Vector3.DOWN * 3, Cfg.L_WORLD | Cfg.L_PILE | Cfg.L_BUILD))
				if hit.is_empty() or absf((hit["position"] as Vector3).y) > 0.15:
					ok = false
					break
			if ok:
				return at
	w("NO FREE GROUND near %s" % home)
	return home


func put_outlet(at: Vector3, land: Vector3, into: Node3D) -> void:
	var h := hose()
	h.call("take_down")
	(world().get("player") as Node3D).global_position = at + Vector3(0, 0.2, 2)
	ready_vac()
	await sleep(0.5)
	var out: Node3D = h.call("_make_outlet")
	h.set("outlet", out)
	out.global_position = at
	out.call("aim", land, into)
	out.call("snap_head")
	h.call("_remember")
	h.call("_connect_rope")
	h.set("state", 2)
	ready_vac()
