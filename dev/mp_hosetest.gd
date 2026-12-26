extends Node
# The yard vac in co-op (issues #7 and #9). Two copies over 127.0.0.1, fresh Day-0 game.
# Rounds, first by the host (baseline), then by the guest:
#  stand: the vac is emptied by hand straight into the sell stand (its "sack")
#  floor: the hose's outlet stands on the floor and spits the vac's hay out there
#  hose:  the outlet is placed at the sell stand and feeds it
# Both sides log after each round: hay sold, loose hay (tufts, straws), and the outlets they see.
# Pass: a guest's round sells or drops as much as the host's, on both sides, and each side sees
# the other's outlet. Out: MP_SYNC/hose_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
const PORT := 7796
const LOAD := 40
var bucket: Variant = null


func w(s) -> void:
	o.store_line("%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func wait_for(r: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/hose_" + r + ".txt").contains(word):
		await sleep(0.5)
		t += 0.5


func world() -> Node:
	return mp.world_sync.world


func player() -> Node3D:
	return mp.world_sync.player as Node3D


func vac() -> Node:
	return player().get("yard_vac")


func hose() -> Node:
	return vac().get("hose") if vac() != null else null


func stand() -> Node3D:
	return mp.world_sync.sell_stand() as Node3D


func outlets(n: Node, into: Array) -> void:
	for c in n.get_children():
		var s: Variant = c.get_script()
		if (s is Script and String((s as Script).resource_path).ends_with("hose_outlet.gd")) or c.is_in_group("mp_hose_outlet"):
			into.append(c)
		outlets(c, into)


func state(tag: String) -> void:
	var props: Node = world().get("props")
	var tufts := 0
	var strands := 0.0
	for it in props.get("items"):
		if is_instance_valid(it) and it.has_method("hay_strands") and float(it.call("hay_strands")) > 0.0:
			tufts += 1
			strands += float(it.call("hay_strands"))
	var buckets := []
	for it in props.get("items"):
		if is_instance_valid(it) and String(it.get("item_id")).contains("bucket"):
			buckets.append("%s hay=%s" % [it.get_meta("mp_id", "?"), it.call("hay_strands")])
	var outs: Array = []
	outlets(get_tree().root, outs)
	var where := []
	for x in outs:
		where.append("%s at %s held=%s vis=%s" % [x.name, (x as Node3D).global_position.snapped(Vector3.ONE * 0.01), x.get("held"), (x as Node3D).is_visible_in_tree()])
	w("%s: hay_sold=%s money=%.3f | loose items=%d with %.0f strands, straws=%s | vac fill=%s | outlets %s | buckets %s" % [tag, GameState.get("hay_sold"),
		float(GameState.money), tufts, strands, world().get("live").call("active_count"),
		vac().call("fill") if vac() != null else "-", where, buckets])
	items(tag)


# every loose hay item: where it is, what holds it
func items(tag: String) -> void:
	var ps: Node = mp.world_sync.props_sync
	for it in world().get("props").get("items"):
		if not is_instance_valid(it) or not it.has_method("hay_strands"):
			continue
		var n := float(it.call("hay_strands"))
		var box := String(it.get("item_id")).contains("bucket")
		if n <= 0.0 and not box:
			continue
		var id := int(it.get_meta("mp_id", 0))
		var rb := it as RigidBody3D
		w("%s:   item %d %s strands=%.0f stored=%s at %s v=%.2f sleep=%s freeze=%s layer=%d mask=%d owner=%s mine=%s rider=%s belt_under=%s" % [tag, id, it.get("item_id"), n,
			it.get("stored"), rb.global_position.snapped(Vector3.ONE * 0.01), rb.linear_velocity.length(), rb.sleeping, rb.freeze, rb.collision_layer, rb.collision_mask,
			(ps.get("_owner") as Dictionary).get(id, "?"), ps.call("_mine", id), ps.call("_is_rider", rb),
			mp.world_sync.strands_sync.call("_belt_under", rb)])


func hose_state(tag: String) -> void:
	var h := hose()
	if h == null:
		w("%s: no hose" % tag)
		return
	var out: Variant = h.get("outlet")
	var ok := out != null and is_instance_valid(out)
	if ok:
		w("%s: outlet land=%s yaw=%s pitch=%s aimed=%s arc=%s mouth=%s socket=%s rope=%s len=%s pin=%s/%s flying=%s to_dict=%s" % [tag, out.get("land"), out.get("_yaw"), out.get("_pitch"),
			out.call("aimed"), out.call("launch"), out.call("mouth_position"), out.call("socket_position"), h.get("rope"),
			h.get("rope").get("length") if h.get("rope") != null else "-", h.get("rope").get("pin_a") if h.get("rope") != null else "-", h.get("rope").get("pin_b") if h.get("rope") != null else "-",
			out.call("is_flying"), out.call("to_dict")])
	w("%s: hose state=%s stage=%s preview ok=%s why=%s at=%s receiver=%s belt=%s parcels=%s | outlet=%s parent=%s receiver=%s held=%s room=%s" % [tag,
		h.get("state"), h.get("_stage"), h.get("_preview_ok"), h.get("_preview_why"), h.get("_preview_at"), h.get("_preview_receiver"), h.get("_preview_on_belt"),
		(h.get("_parcels") as Array).size() if h.get("_parcels") is Array else h.get("_parcels"), out,
		(out as Node).get_parent() if ok else "-", out.call("receiver") if ok else "-", out.get("held") if ok else "-", out.call("room") if ok else "-"])


func stand_at(feet: Vector3) -> void:
	var ws: Node = mp.world_sync
	var spot: Variant = ws.call("_safe_spot", feet, 0) if ws.has_method("_safe_spot") else null
	var p := player()
	p.global_position = spot if spot != null else feet + Vector3(0, 0.5, 0)
	(p as CharacterBody3D).velocity = Vector3.ZERO
	await frames(20)


func look_at_point(target: Vector3) -> void:
	var p := player()
	var eye: Vector3 = p.call("eye_position")
	var d := target - eye
	var yaw := atan2(-d.x, -d.z)
	var pitch := atan2(d.y, Vector2(d.x, d.z).length())
	p.call("set_look", yaw, pitch)
	await frames(4)
	if (p.call("look_direction") as Vector3).dot(d.normalized()) < 0.9:
		p.call("set_look", yaw, -pitch)
		await frames(4)
	w("look at %s from %s: dot=%.3f" % [target.snapped(Vector3.ONE * 0.01), eye.snapped(Vector3.ONE * 0.01),
		(p.call("look_direction") as Vector3).dot(d.normalized())])


func equip() -> void:
	var p := player()
	var tools: Dictionary = p.get_script().get_script_constant_map().get("Tool", {})
	var t := -1
	for k in tools:
		if String(k).contains("VAC"):
			t = int(tools[k])
	if not bool(GameState.call("has_tool", "yard_vac")):
		GameState.call("grant_tool", "yard_vac")
	var ranks: Variant = Tech.get("ranks")
	if ranks is Dictionary:
		for id in ["vac_hose"]:
			(ranks as Dictionary)[id] = maxi(1, int((ranks as Dictionary).get(id, 0)))
	for i in 10:
		p.call("_set_tool", t, true)
		await frames(15)
		if vac() != null and int(p.get("current_tool")) == t:
			break
		await sleep(0.5)
	w("tool %d now %s vac=%s hose=%s has_vac_hose=%s" % [t, p.get("current_tool"), vac(), hose(),
		Tech.call("has_vac_hose") if Tech.has_method("has_vac_hose") else "?"])


func load_vac() -> void:
	vac().call("clear")
	vac().call("debug_fill", LOAD)
	await frames(5)
	w("vac loaded: fill=%s" % vac().call("fill"))


# Two clicks: where the outlet stands, then where it throws.
func put_outlet(site: Vector3, target: Vector3) -> void:
	var h := hose()
	if h == null:
		return
	if int(h.get("state")) != 0:
		h.call("take_down")
		await sleep(1.0)
	await look_at_point(site)
	h.call("press")
	await frames(20)
	hose_state("aiming at the site")
	h.call("place")
	await frames(10)
	await look_at_point(target)
	await frames(20)
	hose_state("aiming at the target")
	h.call("place")
	await sleep(2.0)
	hose_state("placed")


func pump(secs: float) -> void:
	vac().call("set_pouring", true)
	var t := 0.0
	while t < secs:
		await sleep(2.0)
		t += 2.0
		hose_state("pumping %.0fs fill=%s" % [t, vac().call("fill")])
	vac().call("set_pouring", false)


func rounds() -> void:
	await equip()
	if vac() == null:
		return
	var s := stand()
	var mouth: Vector3 = s.call("mouth_centre")
	var out := (mouth - s.global_position)
	out.y = 0.0
	out = out.normalized() if out.length() > 0.1 else s.global_transform.basis.x
	var feet := Vector3(mouth.x, 0.0, mouth.z) + out * 2.2
	await stand_at(feet)
	await load_vac()
	await look_at_point(mouth)
	w("unload_target=%s" % vac().call("unload_target"))
	await pump(6.0)
	await sleep(5.0)
	state("%s stand done" % role)
	await sleep(4.0)
	await stand_at(feet + out * 5.0)
	await load_vac()
	var here := player().global_position
	await put_outlet(Vector3(here.x, 0.0, here.z) + out * 2.0, Vector3(here.x, 0.0, here.z) + out * 5.0)
	w("%s outlet up" % role)
	await sleep(3.0)
	await pump(10.0)
	await sleep(5.0)
	state("%s floor done" % role)
	await sleep(4.0)
	await stand_at(feet)
	await load_vac()
	var side := out.cross(Vector3.UP)
	here = player().global_position
	await put_outlet(Vector3(here.x, 0.0, here.z) + side * 1.6 + out * 0.3, mouth)
	w("%s hose up" % role)
	await sleep(3.0)
	await pump(10.0)
	await sleep(6.0)
	state("%s hose done" % role)
	await sleep(3.0)
	# onto the stand's belt, then into a bucket: the outlet hands these over without loose hay
	here = player().global_position
	var entry: Vector3 = s.call("belt_entry_point")
	w("belt entry %s" % entry)
	for i in 3:
		await load_vac()
		await put_outlet(Vector3(here.x, 0.0, here.z) + side * 1.6 + out * 0.3, entry)
		vac().call("set_pouring", true)
		for k in 6:
			await sleep(1.0)
			items("%s belt %d +%ds" % [role, i, k])
		vac().call("set_pouring", false)
		await sleep(12.0)
		state("%s belt %d done" % [role, i])
	w("%s belt done" % role)
	await sleep(3.0)
	await stand_at(feet + out * 5.0)
	here = Vector3(player().global_position.x, 0.0, player().global_position.z)
	if role == "guest":
		here -= out * 3.0 + out.cross(Vector3.UP) * 3.0   # beside the host's
		await stand_at(here)
		here = Vector3(player().global_position.x, 0.0, player().global_position.z)
	bucket = world().get("props").call("spawn", "bucket", Transform3D(Basis(), here + out * 4.0 + Vector3(0, 0.1, 0)), {})
	await sleep(3.0)
	await load_vac()
	await put_outlet(here + out * 1.8, (bucket as Node3D).global_position + Vector3(0, 0.2, 0))
	await pump(10.0)
	await sleep(5.0)
	state("%s bucket done" % role)
	await sleep(4.0)
	if role == "guest":
		await into_theirs()
	if hose() != null and int(hose().get("state")) != 0:
		hose().call("take_down")
	await sleep(3.0)
	state("%s all done" % role)


# The host's bucket, standing on the floor: by the hose, then straight from the vac.
func into_theirs() -> void:
	var ps: Node = mp.world_sync.props_sync
	var theirs: Node3D = null
	for it in world().get("props").get("items"):
		if is_instance_valid(it) and String(it.get("item_id")).contains("bucket") and not bool(ps.call("_mine", int(it.get_meta("mp_id", 0)))):
			theirs = it
	if theirs == null:
		w("no bucket of the host found")
		return
	await stand_at(theirs.global_position + Vector3(2.5, 0, 0))
	items("theirs before")
	vac().call("clear")
	vac().call("debug_fill", 20)
	await put_outlet(theirs.global_position + Vector3(1.2, 0, 1.0), theirs.global_position + Vector3(0, 0.2, 0))
	await pump(8.0)
	await sleep(6.0)
	state("guest theirs hose done")
	await sleep(3.0)
	if int(hose().get("state")) != 0:
		hose().call("take_down")
	await sleep(1.0)
	await stand_at(theirs.global_position + Vector3(1.3, 0, 0))
	vac().call("clear")
	vac().call("debug_fill", 20)
	await look_at_point(theirs.global_position + Vector3(0, 0.3, 0))
	await frames(20)
	vac().call("set_pouring", true)
	var was := ""
	for i in 240:
		var v := vac()
		var now := "pouring=%s/%s into=%s target=%s loaded=%s fill=%s outbound=%s stored=%s mine=%s" % [v.call("is_pouring"), v.get("_pouring"), v.get("_into"),
			v.call("unload_target"), v.call("is_loaded"), v.call("fill"), v.get("_outbound").size(), theirs.get("stored"), ps.call("_mine", int(theirs.get_meta("mp_id", 0)))]
		if now != was:
			w("vac frame %d: %s" % [i, now])
			was = now
		await get_tree().physics_frame
	vac().call("set_pouring", false)
	await sleep(6.0)
	state("guest theirs vac done")
	await sleep(4.0)


# a picture of the other player's outlet and hose, from a few metres
func shot(tag: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	var outs: Array = []
	outlets(get_tree().root, outs)
	for x in outs:
		if not (x as Node).is_in_group("mp_hose_outlet"):
			continue
		var at: Vector3 = (x as Node3D).global_position
		await stand_at(at + Vector3(3.2, 0, 1.5))
		await look_at_point(at + Vector3(0, 0.6, 0))
		await frames(30)
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("%s/hose_%s_%s.png" % [dir, role, tag])
		w("picture %s taken" % tag)
		return
	w("picture %s: no outlet of the other player" % tag)


func watch(other: String) -> void:
	for tag in ["stand done", "outlet up", "floor done", "hose up", "hose done", "belt 0 done", "belt 1 done", "belt 2 done", "bucket done", "theirs hose done", "theirs vac done", "all done"]:
		if other == "host" and tag.begins_with("theirs"):
			continue
		await wait_for(other, other + " " + tag, 90.0)
		await sleep(1.5)
		state("%s saw: %s %s" % [role, other, tag])
		if tag == "outlet up":
			await shot("floor")


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/hose_" + role + ".txt", FileAccess.WRITE)
	await sleep(6.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await sleep(25.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 300.0 and not (mp.world_sync != null and mp.world_sync.player != null and stand() != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(1.0)
		t += 1.0
		SaveManager.block_save = true
	w("ready after %ss" % t)
	if role == "host":
		while t < 400.0 and not (mp.players.size() > 1 and mp.players.values().all(func(p): return p["state"] == "world")):
			await sleep(1.0)
			t += 1.0
		await sleep(6.0)
		await rounds()
		w("host rounds over")
		# out of the guest's way
		await stand_at(stand().global_position + Vector3(0, 0, 14))
		await watch("guest")
		w("end")
	else:
		await watch("host")
		await wait_for("host", "host rounds over", 90.0)
		await sleep(4.0)
		await rounds()
		w("guest rounds over")
		await wait_for("host", "end", 60.0)
	await sleep(2.0)
	get_tree().quit()
