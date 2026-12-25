extends Node
# Containers and the vac's hose when both sides are busy with them at once. Two copies over
# 127.0.0.1, fresh Day-0 game, about 90 s.
#  again:  the guest throws a fork load into the host's bucket, and another one right after the
#          bucket went back to the host. Pass: the second load counts like the first.
#  aside:  the guest throws at one bucket with another one 60 degrees to the side.
#          Pass: the other one stays the host's.
#  wide:   the guest empties the fork next to a bucket while looking 60 degrees past it.
#          Pass: it takes the bucket.
#  both:   both hoses into one bucket, 300 strands each. Pass: 600 on both sides, and it never
#          changed hands.
#  slide:  a part 5.6 m on after a pause, shown 320 ms late. Pass: its slide starts at most 320 ms
#          before the new pose.
#  full:   the guest's hose at a full bucket. Pass: held > 0 and flow=false on both sides,
#          and the host draws the guest's hose as long as it is.
#  wait:   the guest's hose at a belt that stands still, until it waits. Pass: it finds a bucket put
#          at its landing spot, and it falls when lifted 1 m.
#  backup: Pass: the guest's own backup has vac_outlet and all the hay in vac and hose, what a joining guest gets has not.
# Out: MP_SYNC/share_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
var heap_top := Vector3.ZERO
const PORT := 7799
const LOAD := 300


func w(s) -> void:
	o.store_line("%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/share_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func world() -> Node:
	return mp.world_sync.world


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
	pl.get("yard_vac").call("debug_fill", LOAD)


func ground(home: Vector3) -> Vector3:
	var space := (world() as Node3D).get_world_3d().direct_space_state
	for r in 14:
		for k in 12:
			var at := home + Vector3(cos(TAU * k / 12.0), 0, sin(TAU * k / 12.0)) * r * 1.5
			var ok := true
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


func meet(word: String) -> void:
	w("@" + word)
	await wait_for("guest" if role == "host" else "host", "@" + word, 60.0)


func bucket_at(at: Vector3) -> Node3D:
	for it in world().get("props").items:
		if is_instance_valid(it) and String(it.item_id) == "bucket" and (it as Node3D).global_position.distance_to(at) < 0.8:
			return it
	return null


func put_bucket(at: Vector3, stored := 0) -> void:
	if role == "host":
		world().get("props").call("spawn", "bucket", Transform3D(Basis(), at + Vector3(0, 0.1, 0)), {"stored": stored})
	var t := 0.0
	while bucket_at(at) == null and t < 10.0:
		await sleep(0.2)
		t += 0.2
	await sleep(1.0)


func props_sync() -> Node:
	return mp.world_sync.props_sync


func mine(b: Node) -> bool:
	return props_sync().call("_mine", int(b.get_meta("mp_id")))


func throw_at(b: Node3D) -> void:
	await stand_at(b.global_position + Vector3(1.6, 0, 0))
	await look_at_point(b.call("pour_point"))
	await sleep(0.3)


func again(at: Vector3) -> void:
	await put_bucket(at)
	var b := bucket_at(at)
	if role == "guest":
		await scoop()
		await throw_at(b)
		var was := carried()
		await click("secondary", 60)
		await sleep(1.0)
		w("again: first load %d, bucket %d" % [was, b.get("stored")])
		await scoop()
		await throw_at(b)
		var before := int(b.get("stored"))
		while mine(b):
			await frames(1)
		await sleep(0.3)
		was = carried()
		await click("secondary", 60)
		await sleep(3.0)
		w("again: second load %d, bucket took %d" % [was, int(b.get("stored")) - before])
	await meet("again done")
	w("again: bucket %d in the end" % b.get("stored"))


func aside(at: Vector3) -> void:
	var side := at + Vector3(0.8, 0, 2.2)
	await put_bucket(at)
	await put_bucket(side)
	var b := bucket_at(at)
	var c := bucket_at(side)
	if role == "guest":
		await scoop()
		await throw_at(b)
		await click("secondary", 60)
		var took := [false, false]
		for i in 60:
			await frames(1)
			took = [took[0] or mine(b), took[1] or mine(c)]
		w("aside: took the one aimed at=%s, the other one=%s" % took)
		await sleep(4.0)
		await scoop()
		await stand_at(c.global_position + Vector3(0, 0, 1.6))
		await look_at_point(c.global_position + Vector3(2.8, 0.5, 0))
		var had := false
		await click("secondary", 300)
		for i in 30:
			await frames(1)
			had = had or mine(c)
		w("wide: took it=%s" % had)
	await meet("aside done")


func both(at: Vector3) -> void:
	await put_bucket(at)
	var b := bucket_at(at)
	await meet("both set")
	var was := mine(b)
	var swaps := 0
	await put_outlet(at + Vector3(0, 0, 4 if role == "host" else -4), b.call("pour_point"), b)
	for i in 300:
		await sleep(0.05)
		if mine(b) != was:
			was = not was
			swaps += 1
		if int(player().get("yard_vac").call("fill")) == 0 and int(hose().get("outlet").get("held")) == 0:
			break
	await sleep(3.0)
	await meet("both poured")
	await sleep(1.5)
	w("both: changed hands %d times, bucket %d, my vac %d, hose state %d, outlet held %d, tool %d" % [swaps, b.get("stored"), player().get("yard_vac").call("fill"),
		hose().get("state"), hose().get("outlet").get("held"), player().get("current_tool")])
	await meet("both done")
	hose().call("take_down")


func full(at: Vector3) -> void:
	await put_bucket(at, 100000)
	var b := bucket_at(at)
	var sync := hose_sync()
	if role == "guest":
		await put_outlet(at + Vector3(0, 0, 4), b.call("pour_point"), b)
	await sleep(4.0)
	await meet("full on")
	if role == "guest":
		w("full: room %d, held %d, flow=%s" % [b.call("loose_room"), hose().get("outlet").get("held"), sync.call("_ours").get("flow")])
		ready_vac()
		w("backup: own has vac_outlet=%s, for a guest=%s" % [_has_outlet(0), _has_outlet(5)])
		w("backup: vac holds %d and the hose %d, saved vac_fill=%s" % [player().get("yard_vac").call("fill"), hose().call("carried"), (mp.world_sync.build_payload(0)["state"] as Dictionary).get("vac_fill", "-")])
	else:
		for id in sync.get("_shown"):
			var rope: Variant = sync.get("_shown")[id]["rope"]
			w("full: the guest's hose here has flow=%s, length %s of %s" % [sync.get("_shown")[id]["data"].get("flow"),
				rope.get("length") if rope != null else "-", Tech.vac_hose_length()])
	await meet("full done")
	if role == "guest":
		hose().call("take_down")


func _has_outlet(id: int) -> bool:
	return not ((mp.world_sync.build_payload(id)["state"] as Dictionary).get("vac_outlet", {}) as Dictionary).is_empty()


func hose_sync() -> Node:
	return mp.world_sync.hose_sync


func wait_at_belt(at: Vector3) -> void:
	if role == "host":
		mp.world_sync.builds.call("add_conveyor", at + Vector3(-1, 0.6, 0), at + Vector3(1, 0.6, 0))
		mp.world_sync._builds_dirty = true
	await sleep(3.0)
	await meet("belt set")
	if role == "guest":
		var hs := hose_sync()
		await put_outlet(at + Vector3(0, 0, 4), at + Vector3(0, 0.6, 0), null)
		var out: Node3D = hose().get("outlet")
		var belt: Variant = hs.call("_belt_at", at + Vector3(0, 0.6, 0))
		if belt == null:
			w("NO BELT")
		else:
			belt.call("set_drive_speed", 0.0)
		var t := 0.0
		var steady := 0.0
		while t < 25.0 and steady < 3.0:
			await sleep(0.1)
			t += 0.1
			steady = steady + 0.1 if hs.get("_held_back") == out else 0.0
		w("wait: waits=%s after %.1f s, held %d" % [hs.get("_held_back") == out, t, out.get("held")])
		var y := out.global_position.y
		out.global_position.y += 1.0
		await sleep(2.0)
		w("wait: lifted 1 m, now %.2f m over its old place" % (out.global_position.y - y))
		var b: RigidBody3D = world().get("props").call("spawn", "bucket", Transform3D(Basis(), at + Vector3(0, 0.62, 0)), {})
		b.freeze = true
		var was := int(b.get("stored"))
		await sleep(3.0)
		w("wait: finds the bucket=%s, it took %d" % [out.call("receiver") == b, int(b.get("stored")) - was])
	await meet("wait done")


func slide() -> void:
	var ms: Node = mp.world_sync.machines_sync
	ms._behind["test"] = 320.0
	ms._add_sample("test", 0, 1000.0, Transform3D(), Transform3D())
	ms._add_sample("test", 0, 2000.0, Transform3D(Basis(), Vector3(5.6, 0, 0)), Transform3D())
	var list: Array = ms._pbuf["test"][0]
	w("slide: starts %d ms before the new pose" % int(2000.0 - float(list[list.size() - 2][0])))
	ms._pbuf.erase("test")
	ms._behind["test"] = 900.0
	ms._add_sample("test", 0, 3000.0, Transform3D(), Transform3D())
	ms._add_sample("test", 0, 3750.0, Transform3D(Basis(), Vector3(7, 0, 0)), Transform3D())
	list = ms._pbuf["test"][0]
	w("slide: after a short pause in order=%s" % range(1, list.size()).all(func(i): return float(list[i][0]) >= float(list[i - 1][0])))
	ms._pbuf.erase("test")


class Load extends RefCounted:
	var n := 0
	func carried_strands() -> int:
		return n


# Straw shaken off on the run is no throw. Hay for a bucket that is gone lies where the bucket stood.
func shaken() -> void:
	var ps := props_sync()
	var fork := Load.new()
	var pl := {"pitchfork": fork}
	var said: Array = []
	for n in [100, 97, 78, 0]:
		fork.n = n
		said.append(ps.call("_just_threw", pl))
	ps.set("_straw_load", {})
	w("shaken: 100, 97, 78, 0 straws: threw=%s" % [said])


func lost(at: Vector3) -> void:
	if role == "guest":
		mp._rx_prop_hay.rpc_id(1, 987654321, 40, at)
	await sleep(3.0)
	var n := 0
	for it in world().get("props").items:
		if is_instance_valid(it) and String(it.item_id) == "hay_tuft" and (it as Node3D).global_position.distance_to(at) < 4.0:
			n += int(it.get("strands"))
	w("lost: %d straws on the ground" % n)
	await meet("lost done")


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/share_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "ready", 100.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 100.0 and not (mp.world_sync != null and stand() != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	w("ready")
	await meet("in")
	await sleep(4.0)
	if role == "host":
		Tech.grant_everything()
	await sleep(1.0)
	find_heap()
	var spots: Array = []
	for i in 5:
		spots.append(ground(Vector3(25 + i * 11, 0, 45)))
	await again(spots[0])
	await aside(spots[1])
	await both(ground(Vector3(13, 0, 3)))
	await full(spots[3])
	await wait_at_belt(spots[4])
	if role == "guest":
		slide()
		shaken()
	await lost(Vector3(60, 0, 45))
	w("end")
	await sleep(2.0)
	get_tree().quit()
