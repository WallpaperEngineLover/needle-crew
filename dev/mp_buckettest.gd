extends Node
# Hay a guest throws into a bucket, by every way of throwing. Two copies over 127.0.0.1, fresh
# Day-0 game. The host puts a bucket down; the guest, 1.6 m away, throws into it with real mouse
# clicks (60 ms): a handful of straw, a wad, a small pile, a fork load, each twice.
# Both sides log the bucket's count, the number shown over it and who owns it whenever one of them
# changes. Pass: after each throw the same number on both sides, and the shown one is the count.
# Out: MP_SYNC/bucket_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
var bucket: Node3D = null
var heap_top := Vector3.ZERO
var _last := ""
const PORT := 7798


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
	while t < limit and not FileAccess.get_file_as_string(dir + "/bucket_" + who + ".txt").contains(word):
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


func seen() -> String:
	if not is_instance_valid(bucket):
		for it in world().get("props").items:
			if is_instance_valid(it) and String(it.item_id) == "bucket":
				bucket = it
	if not is_instance_valid(bucket):
		return "no bucket"
	var id := int(bucket.get_meta("mp_id", 0))
	var ps: Node = mp.world_sync.props_sync
	var c: Node = bucket.get_node_or_null("FillCount")
	var label: Variant = c.get("_label") if c != null else null
	return "stored=%s shown='%s' visible=%s owner=%s mine=%s copy=%s ticks=%s" % [bucket.get("stored"), label.text if label != null else "-", label.visible if label != null else "-",
		(ps.get("_owner") as Dictionary).get(id, "?"), ps.call("_mine", id), bucket.has_meta("mp_copy"), bucket.is_physics_processing()]


func _process(_d: float) -> void:
	if o == null or mp.world_sync == null or mp.world_sync.world == null or mp.world_sync.props_sync == null:
		return
	var s := seen()
	if s != _last:
		_last = s
		w("  bucket " + s)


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


func scoop() -> int:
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
	return carried()


func click(action: String, ms: int) -> void:
	player().set("_mouse_captured", true)
	for down in [true, false]:
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = down
		Input.parse_input_event(ev)
		if down:
			await sleep(ms / 1000.0)


func use_hand() -> void:
	player().call("_set_tool", Player.Tool.HAND, true)
	await frames(20)


func aim() -> void:
	await stand_at(bucket.global_position + Vector3(1.6, 0, 0))
	await look_at_point(bucket.call("pour_point"))


func throw_straws() -> void:
	await use_hand()
	await aim()
	var hand: Node = player().get("hand")
	var live: Node = world().get("live")
	for i in 5:
		var rb: Variant = live.call("spawn", player().call("eye_position") + player().call("look_direction") * 0.5, Basis(), Vector3.ZERO, Color.WHITE)
		if rb is RigidBody3D:
			hand.call("_grab", rb)
	await sleep(0.8)
	w("in hand: %s" % hand.call("count"))
	await click("secondary", 60)


func throw_item(kind: String, n: int) -> void:
	await use_hand()
	await aim()
	var it: Node = world().get("props").call("spawn", kind, Transform3D(Basis(), player().call("eye_position") + Vector3(0.4, 0, 0)), {"strands": n})
	var ok: Variant = player().get("carry").call("take", it)
	await sleep(1.0)
	w("carrying %s: %s, pour target %s" % [kind, ok, player().get("carry").call("pour_target")])
	await click("secondary", 60)


func throw_fork() -> void:
	await scoop()
	await aim()
	await sleep(0.5)
	w("fork carries %d, pour target %s" % [carried(), fork().call("pour_target")])
	await click("secondary", 60)


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/bucket_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "ready", 200.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 200.0 and not (mp.world_sync != null and stand() != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	w("ready")
	if role == "host":
		await wait_for("guest", "ready", 200.0)
		await sleep(4.0)
		Tech.grant_everything()
		var at: Vector3 = (player() as Node3D).global_position + Vector3(4, 0.3, 0)
		bucket = world().get("props").call("spawn", "bucket", Transform3D(Basis(), at), {})
		await sleep(2.0)
		w("bucket set at %s" % bucket.global_position)
		await wait_for("guest", "all done", 200.0)
	else:
		await wait_for("host", "bucket set", 200.0)
		await sleep(1.0)
		find_heap()
		for turn in 2:
			for way in ["straws", "hay_wad", "hay_tuft", "fork"]:
				w("== %s %d" % [way, turn])
				match way:
					"straws": await throw_straws()
					"fork": await throw_fork()
					_: await throw_item(way, 10)
				await sleep(4.5)
				w("after %s %d: %s" % [way, turn, seen()])
		w("all done")
	await sleep(2.0)
	get_tree().quit()
