extends "res://mods/needle_party/mp_haylib.gd"
# The vac hose and its outlet, used by the host and by a guest. Fresh Day-0 game, two copies over
# 127.0.0.1. Each side in turn, with its own hose and 100 straws in its vac each time:
#  floor:  the outlet throws onto the floor
#  bucket: into a bucket the other side made
#  hatch:  into the dump hatch
# Out: MP_SYNC/vachay_<role>.txt: per round what is left in the vac, the hay in tufts, buckets and
# the hatch. Pass: 100 straws in the tuft and in the bucket on both sides each time, and the host's
# hatch was given 100 by the host's round and 200 after the guest's.
# Last a guest at the host's hatch with room for 10 more. Pass: "full hatch" says took 10 for the guest,
# 8400 of 8400 and 0 on the ground on both sides.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd and mp_haylib.gd beside it, MP_SELFTEST=host|guest and a separate APPDATA each.


var tipped := 0
var _was := 0


func _physics_process(_delta: float) -> void:
	if mp.world_sync == null or mp.world_sync.builds == null or mp.world_sync.builds.get("dump_hatches").is_empty():
		return
	var now := int(mp.world_sync.builds.get("dump_hatches")[0].get("stored"))
	tipped += maxi(now - _was, 0)
	_was = now


func bucket_near(at: Vector3) -> Node3D:
	for it in items_of("bucket"):
		if (it as Node3D).global_position.distance_to(at) < 3.0:
			return it
	return null


func tufts_near(at: Vector3) -> int:
	var n := 0
	for it in items_of("hay_tuft"):
		if (it as Node3D).global_position.distance_to(at) <= 10.0:
			n += int(it.get("strands"))
	return n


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
	var sold: float = GameState.hay_sold
	if not mine:
		world().get("props").call("spawn", "bucket", Transform3D(Basis(), bucket_at + Vector3(0, 0.3, -4)), {})
	await meet(who + " set")
	await sleep(2.0)
	if mine:
		await put_outlet(floor_at, floor_at + Vector3(0, 0, -4), null)
	await sleep(4.0)
	# two heaps become one: the other side hears its new size up to a second after the second one is gone
	await settle(8.0)
	await sleep(1.5)
	state(who + " floor", floor_at)
	var all := []
	for it in items_of("hay_tuft"):
		all.append("%d at %s" % [int(it.get("strands")), (it as Node3D).global_position.snapped(Vector3.ONE * 0.1)])
	w("  returned %.0f all hay: %s, %d loose straws, %d sold" % [GameState.hay_returned, ", ".join(all), (world().get("live").get("_active") as Array).size(), GameState.hay_sold])
	# one of the two heaps can roll onto the sell stand's plate
	w("%s total: %d" % [who, tufts_near(floor_at) + int(GameState.hay_sold - sold)])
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
	for it in items_of("hay_tuft"):
		if (it as Node3D).global_position.distance_to(h.global_position) < 8.0:
			loose += int(it.get("strands"))
	w("full hatch: took %d, stored %d of %d, %d on the ground" % [took, h.get("stored"), DumpHatch.CAPACITY, loose])
	await meet("hatch full done")


func _ready() -> void:
	log_name = "vachay"
	plain = true
	var t := await enter(7796, "ready", 200.0)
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
	quit()
