extends Node
# The vac hose and its outlet, used by the host and by a guest. Fresh Day-0 game, two copies over
# 127.0.0.1. Each side in turn, with its own hose and 100 straws in its vac each time:
#  floor:  the outlet throws onto the floor
#  bucket: into a bucket the other side made
#  hatch:  into the dump hatch
# Out: MP_SYNC/vachay_<role>.txt: per round what is left in the vac, the hay in tufts, buckets and
# the hatch. Pass: 100 straws in the tuft and in the bucket on both sides each time, and the host's
# hatch was given 100 by the host's round and 200 after the guest's.
# Run as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
const PORT := 7796


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/vachay_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


const LOAD := 100
var tipped := 0
var _was := 0


func _physics_process(_delta: float) -> void:
	if mp.world_sync == null or mp.world_sync.builds == null or mp.world_sync.builds.get("dump_hatches").is_empty():
		return
	var now := int(mp.world_sync.builds.get("dump_hatches")[0].get("stored"))
	tipped += maxi(now - _was, 0)
	_was = now


func world() -> Node:
	return mp.world_sync.world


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


func bucket_near(at: Vector3) -> Node3D:
	for it in world().get("props").items:
		if is_instance_valid(it) and String(it.item_id) == "bucket" and (it as Node3D).global_position.distance_to(at) < 3.0:
			return it
	return null


func state(tag: String, near: Vector3) -> void:
	var tufts := 0
	var n := 0
	var others := {}
	for it in world().get("props").items:
		if not is_instance_valid(it) or (it as Node3D).global_position.distance_to(near) > 10.0:
			continue
		if String(it.item_id) == "hay_tuft":
			tufts += int(it.get("strands"))
			n += 1
		elif "stored" in it:
			others[String(it.item_id)] = int(it.get("stored"))
	var hatch := []
	for h in mp.world_sync.builds.get("dump_hatches"):
		hatch.append([int(h.get("stored")), int(h.get("_state"))])
	var out: Variant = hose().get("outlet")
	w("%s: my vac=%d hose=%d outlet held=%s | tufts=%d in %d, containers=%s, hatch [stored, state]=%s given so far=%d" % [tag,
		world().get("player").get("yard_vac").call("fill"), hose().get("state"),
		out.get("held") if is_instance_valid(out) else "-", tufts, n, others, hatch, tipped])


func rounds(who: String) -> void:
	var mine := role == who
	var hatch_at := (mp.world_sync.builds.get("dump_hatches")[0] as Node3D).global_position
	var floor_at := hatch_at + Vector3(0, 0, 25 if who == "host" else -25)
	var bucket_at := floor_at + Vector3(30, 0, 0)
	floor_at = ground(floor_at)
	bucket_at = ground(bucket_at)
	w("%s: floor %s bucket %s hatch %s" % [who, floor_at, bucket_at, hatch_at])
	if not mine:
		world().get("props").call("spawn", "bucket", Transform3D(Basis(), bucket_at + Vector3(0, 0.3, -4)), {})
	await meet(who + " set")
	await sleep(2.0)
	if mine:
		await put_outlet(floor_at, floor_at + Vector3(0, 0, -4), null)
	await sleep(4.0)
	state(who + " floor", floor_at)
	await meet(who + " floor done")
	if mine:
		var b := bucket_near(bucket_at + Vector3(0, 0, -4))
		if b == null:
			w("NO BUCKET")
		else:
			await put_outlet(bucket_at, b.call("pour_point"), b)
	await sleep(4.0)
	state(who + " bucket", bucket_at)
	await meet(who + " bucket done")
	var h: Node3D = mp.world_sync.builds.get("dump_hatches")[0]
	if mine:
		var side := h.global_transform.basis.x.normalized() * 4.0
		await put_outlet(h.global_position + side, h.to_global(DumpHatch.AIM_CENTRE), h)
	for i in 3:
		await sleep(1.0)
		state(who + " hatch %ds" % (i + 1), h.global_position)
	await meet(who + " hatch done")
	if mine:
		hose().call("take_down")


# Both at once, each on its own spot:
#  heap: 40 straws onto a heap of 30 the other side made, 70 in the end
#  key:  the hose put down with its key, as a player does it
func heap_and_key() -> void:
	var hatch_at := (mp.world_sync.builds.get("dump_hatches")[0] as Node3D).global_position
	var spots := {}
	for r in ["host", "guest"]:
		spots[r] = ground(hatch_at + Vector3(-30, 0, 25 if r == "host" else -25))
	var here: Vector3 = spots[role]
	var there: Vector3 = spots["guest" if role == "host" else "host"]
	world().get("props").call("spawn", "hay_tuft", Transform3D(Basis(), there + Vector3(0, 0.3, -4)), {"strands": 30})
	await meet("heaps set")
	await sleep(3.0)
	await put_outlet(here, here + Vector3(0, 0, -4), null)
	world().get("player").get("yard_vac").call("debug_fill", 40)
	await sleep(6.0)
	for r in spots:
		state(r + " heap", spots[r])
	await meet("heap done")
	hose().call("take_down")
	ready_vac()
	var ev := InputEventAction.new()
	ev.action = "vac_hose"
	ev.pressed = true
	Input.parse_input_event(ev)
	await sleep(0.5)
	w("%s key: aiming=%s state=%d" % [role, hose().call("is_aiming"), hose().get("state")])
	for i in 2:
		if hose().call("is_aiming"):
			var click := InputEventAction.new()
			click.action = "primary"
			click.pressed = true
			Input.parse_input_event(click)
			await sleep(0.4)
	await sleep(4.0)
	w("%s key: state=%d vac=%d" % [role, hose().get("state"), world().get("player").get("yard_vac").call("fill")])
	await meet("key done")


# The host's hatch stands still with room for 10: a guest's hay above that is not taken.
func full_hatch() -> void:
	var h: Node3D = mp.world_sync.builds.get("dump_hatches")[0]
	await sleep(3.0)
	if role == "host":
		h.set_physics_process(false)
		h.set("stored", int(DumpHatch.CAPACITY) - 10)
	await sleep(3.0)
	await meet("hatch full")
	var took := 0
	if role == "guest":
		mp.world_sync.machines_sync._hatch_t = -0.4   # as on a slow line
		for i in 30:
			await get_tree().process_frame
			await get_tree().physics_frame
			took += int(h.call("take_loose", 100))
	await sleep(3.0)
	var loose := 0
	for it in world().get("props").items:
		if is_instance_valid(it) and String(it.item_id) == "hay_tuft" and (it as Node3D).global_position.distance_to(h.global_position) < 8.0:
			loose += int(it.get("strands"))
	w("full hatch: took %d, stored %d of %d, %d on the ground" % [took, h.get("stored"), DumpHatch.CAPACITY, loose])
	await meet("hatch full done")


func meet(word: String) -> void:
	w("@" + word)
	await wait_for("guest" if role == "host" else "host", "@" + word, 60.0)


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/vachay_" + role + ".txt", FileAccess.WRITE)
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
	while t < 200.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	w("ready after %ss" % t)
	if role == "host":
		await wait_for("guest", "ready", 200.0)
		while not mp.players.values().all(func(p): return p["state"] == "world"):
			await sleep(0.5)
		await sleep(3.0)
		Tech.grant_everything()
		mp.world_sync.builds.call("add_dump_hatch", ground((world().get("player") as Node3D).global_position), 0.0)
		await sleep(2.0)
	await meet("built")
	await sleep(1.0)
	await rounds("host")
	await rounds("guest")
	await heap_and_key()
	await full_hatch()
	w("end")
	await sleep(2.0)
	get_tree().quit()
