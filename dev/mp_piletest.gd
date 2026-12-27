extends "res://mods/needle_party/mp_testlib.gd"
# Hay piles (HayTuft) between host and guest. Owner's report on 1.0.4 (2026-12-07): on the guest a
# pile on the belt looked tiny, and hay the guest threw from a pitchfork never became a pile and
# was gone. Straws that settle together become a pile (LiveStrandManager: clumps, _merge,
# _gather_poured for poured straws, _tuft_taking for a pile that takes more straw).
# Rounds, each with the other player 3 m away (so straws are tracked) and then 12 s to settle:
#  host_drop:    the host drops 40 straws on spot A
#  guest_drop:   the guest drops 40 straws on spot B
#  guest_onto_a: the guest drops 30 straws onto the host's pile at A
#  host_onto_b:  the host drops 30 straws onto the guest's pile at B
#  guest_pour:   the guest drops 40 straws on spot C marked poured (what a spade or fork dump does)
#  host_pour:    the host does the same on spot D
#  host_belt / guest_belt: that side puts its own first pile on the sell stand's belt; at 1.5 s
#                and 4 s both sides log the belt's rows (the core's and, on a guest, the replay
#                table's: kind and strands) and take a picture of the belt (pile_<role>_<round>_belt<n>.png)
# After each round both sides write every pile within 3 m of each spot: strands, _size_index,
# drawn scale, owner (mine/copy), physics on, emerging, and the loose straws there, plus a
# picture of the spot from the same camera: MP_SYNC/pile_<role>.txt, pile_<role>_<round>.png.
# Pass: the same piles with the same strands and size on both sides, nothing lost (sum of pile
# strands + loose straws per spot equal on both sides and to what was dropped).
# Run (with mp_testlib.gd beside it) as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest and a separate APPDATA each.
const ROUNDS := ["host_drop", "guest_drop", "guest_onto_a", "host_onto_b", "guest_pour", "host_pour", "host_belt", "guest_belt"]


func stand() -> Node:
	var wd := world()
	var builds: Variant = wd.get("builds") if wd != null else null
	return builds.get("stand") if builds != null else null


# the four spots: on the floor beside the stand, 2.5 m apart, the same on both sides
func spot(i: int) -> Vector3:
	var s := stand() as Node3D
	var base := s.global_position + s.global_basis.z.normalized() * 6.0 + s.global_basis.x.normalized() * (-3.75 + 2.5 * i)
	var space := (s as Node3D).get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(base + Vector3(0, 6, 0), base - Vector3(0, 6, 0))
	q.collision_mask = 1
	var hit := space.intersect_ray(q)
	return hit["position"] if not hit.is_empty() else base


func drop(i: int, n: int, poured: bool) -> void:
	var live: Node = world().get("live")
	var at := spot(i)
	var made := 0
	for k in n:
		var b: Variant = live.call("spawn", at + Vector3(randf_range(-0.2, 0.2), 0.25 + 0.02 * k, randf_range(-0.2, 0.2)),
			Basis(), Vector3.ZERO, Color(1, 1, 1), false)
		if b != null:
			made += 1
			if poured and live.has_method("mark_poured"):
				live.call("mark_poured", b)
	w("%s dropped %d straws on spot %d %s poured=%s" % [role, made, i, at.snapped(Vector3.ONE * 0.01), poured])


func me_near(i: int) -> void:
	# the player 3 m from the spot, so the other side tracks our straws and we see theirs
	var ws: Node = mp.world_sync
	var at := spot(i) + Vector3(3.0, 0.0, 0.0)
	var p: Variant = ws.call("_safe_spot", at, 0) if ws.has_method("_safe_spot") else null
	(ws.player as Node3D).global_position = p if p != null else at + Vector3(0, 0.5, 0)


var my_piles := []  # ids of the piles this side made, oldest first

func to_belt() -> void:
	var props: Node = world().get("props")
	var s := stand()
	var at: Vector3 = s.call("belt_entry_point")
	for it in props.get("items"):
		if it is HayTuft and is_instance_valid(it) and int(it.get_meta("mp_id", 0)) == int(my_piles[0]):
			var xf := Transform3D(Basis(), at + Vector3(0, 0.45, 0))
			PhysicsServer3D.body_set_state((it as RigidBody3D).get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
			(it as Node3D).global_transform = xf
			(it as RigidBody3D).linear_velocity = Vector3.ZERO
			(it as RigidBody3D).sleeping = false
			w("%s put pile %d (%d strands) on the stand's belt at %s" % [role, my_piles[0], int(it.get("strands")), at.snapped(Vector3.ONE * 0.01)])
			return
	w("%s: own pile %s not found" % [role, my_piles])


func belt_rows(tag: String) -> void:
	var s := stand()
	var belt: Variant = s.get("_belt")
	var run: Variant = (belt as Object).get("run") if belt is Object else null
	var core := PackedStringArray()
	if run != null:
		for i in range(int(run.first()), int(run.first()) + int(run.count())):
			core.append("seq%d k%d st%d s%.2f" % [int(run.seq_of(i)), int(run.kind_of(i)), int(run.strands_of(i)), float(run.s_of(i))])
	w("%s belt core rows: %s" % [tag, core])
	var bs: Variant = mp.world_sync.get("belts_sync")
	var table: Variant = bs.get("table") if bs != null else null
	if table != null and is_instance_valid(table) and belt is Node:
		var ks := PackedInt32Array()
		var ss := PackedInt32Array()
		var xs: Array = []
		var n := int(table.call("rows_into", belt, float(table.call("_disp")), ks, ss, xs))
		w("%s belt table rows: n=%d kinds=%s strands=%s replay_on=%s" % [tag, n, ks, ss, bs.get("replay_on")])
	# items riding the belt (a pile can stay an item on it)
	var props: Node = world().get("props")
	for it in props.get("items"):
		if it is HayWad and is_instance_valid(it) and (it as Node3D).is_inside_tree() \
		and (it as Node3D).global_position.distance_to(s.call("belt_entry_point")) < 8.0:
			var model: Variant = it.call("model_node") if it.has_method("model_node") else null
			w("%s belt item %s id=%d strands=%d ride_scale=%s model_scale=%s copy=%s at %s" % [tag, it.get("item_id"),
				int(it.get_meta("mp_id", 0)), int(it.get("strands")), it.call("ride_scale") if it.has_method("ride_scale") else "?",
				(model as Node3D).global_basis.get_scale().snapped(Vector3.ONE * 0.001) if model is Node3D else "none",
				it.has_meta("mp_copy"), ((it as Node3D).global_position - (s.call("belt_entry_point") as Vector3)).snapped(Vector3.ONE * 0.01)])
	if DisplayServer.get_name() == "headless":
		return
	# a picture along the belt, from above
	var s3 := s as Node3D
	var was := get_viewport().get_camera_3d()
	var cam := Camera3D.new()
	cam.fov = 50.0
	s3.get_parent().add_child(cam)
	var at: Vector3 = s.call("belt_entry_point")
	cam.global_position = at + Vector3(0, 2.4, 0) + s3.global_basis.z.normalized() * 1.6
	cam.look_at(at)
	cam.make_current()
	for i in 3:
		await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.resize(img.get_width() / 2, img.get_height() / 2)
	img.save_png("%s/pile_%s_%s.png" % [dir, role, tag])
	cam.queue_free()
	if was != null and is_instance_valid(was):
		was.make_current()


func report(tag: String) -> void:
	var live: Node = world().get("live")
	var props: Node = world().get("props")
	var ps: Node = mp.world_sync.get("props_sync")
	var active: Variant = live.get("_active")
	w("== %s (%s) tuft_sizes=%s clump_sizes=%s" % [tag, role,
		live.call("tuft_sizes") if live.has_method("tuft_sizes") else "?",
		live.call("clump_sizes") if live.has_method("clump_sizes") else "?"])
	for i in 4:
		var at := spot(i)
		var sum := 0
		var piles := 0
		for it in props.get("items"):
			if not (it is HayWad) or not is_instance_valid(it) or not (it as Node3D).is_inside_tree():
				continue
			var n3 := it as Node3D
			if n3.global_position.distance_to(at) > 3.0:
				continue
			piles += 1
			var st := int(it.get("strands"))
			sum += st
			var model: Variant = it.call("model_node") if it.has_method("model_node") else null
			var msc: Variant = (model as Node3D).global_basis.get_scale().snapped(Vector3.ONE * 0.001) if model is Node3D and is_instance_valid(model) else "none"
			var id := int(it.get_meta("mp_id", 0))
			var mine: Variant = ps.call("_mine", id) if ps != null and id != 0 else "?"
			if mine is bool and mine and it is HayTuft and not my_piles.has(id):
				my_piles.append(id)
			w("%s spot %d: %s id=%d strands=%d size_index=%s draw_scale=%s model_scale=%s ride_scale=%s mine=%s copy=%s phys=%s emerging=%s frozen=%s at %s" % [
				tag, i, it.get("item_id"), id, st, it.get("_size_index"), it.get("_draw_scale"), msc,
				it.call("ride_scale") if it.has_method("ride_scale") else "?", mine, it.has_meta("mp_copy"),
				(it as Node).is_physics_processing(), it.get("_emerging"), (it as RigidBody3D).freeze,
				(n3.global_position - at).snapped(Vector3.ONE * 0.01)])
		var loose := 0
		var ghosts := 0
		if active is Array:
			for b in active:
				if b is Node3D and is_instance_valid(b) and (b as Node3D).is_inside_tree() \
				and (b as Node3D).global_position.distance_to(at) <= 3.0:
					if (b as Node).has_meta("mp_ghost"):
						ghosts += 1
					else:
						loose += 1
		w("%s spot %d: piles=%d pile_strands=%d loose=%d ghost_straws=%d total=%d" % [tag, i, piles, sum, loose, ghosts, sum + loose + ghosts])
	await shot(tag)


func shot(tag: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var s := stand() as Node3D
	var was := get_viewport().get_camera_3d()
	var cam := Camera3D.new()
	cam.fov = 55.0
	s.get_parent().add_child(cam)
	var mid := (spot(0) + spot(3)) * 0.5
	cam.global_position = mid + s.global_basis.z.normalized() * 4.0 + Vector3(0, 3.0, 0)
	cam.look_at(mid)
	cam.make_current()
	for i in 4:
		await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.resize(img.get_width() / 2, img.get_height() / 2)
	img.save_png("%s/pile_%s_%s.png" % [dir, role, tag])
	cam.queue_free()
	if was != null and is_instance_valid(was):
		was.make_current()


func _ready() -> void:
	log_name = "pile"
	plain = true
	var t := await enter(7799, "ready", 100.0)
	while stand() == null:
		await sleep(0.1)
	w("ready after %ss" % t)
	await sleep(3.0)
	w("ready2")
	await wait_for(other, "ready2", 240.0)
	# both stand between the spots, 3 m off
	me_near(1 if role == "host" else 2)
	await sleep(3.0)
	for r in ROUNDS:
		var mine: bool = String(r).begins_with(role)
		if mine:
			match r:
				"host_drop": drop(0, 40, false)
				"guest_drop": drop(1, 40, false)
				"guest_onto_a": drop(0, 30, false)
				"host_onto_b": drop(1, 30, false)
				"guest_pour": drop(2, 40, true)
				"host_pour": drop(3, 40, true)
				"host_belt", "guest_belt": to_belt()
			w("did %s" % r)
		else:
			await wait_for(other, "did %s" % r, 120.0)
		if String(r).ends_with("_belt"):
			await sleep(1.5)
			await belt_rows(r + "_belt1")
			await sleep(2.5)
			await belt_rows(r + "_belt2")
			await sleep(4.0)
			await belt_rows(r + "_belt3")
			w("reported %s" % r)
			await wait_for(other, "reported %s" % r, 120.0)
			continue
		await settle(12.0)
		await report(r)
		w("reported %s" % r)
		await wait_for(other, "reported %s" % r, 120.0)
	w("done")
	await sleep(3.0)
	quit()
