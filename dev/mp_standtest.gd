extends Node
# Hay a guest throws straight into the sell stand (1.0.10). Fresh Day-0 game, two copies over
# 127.0.0.1. Rounds, all by the guest:
#  far:   15 loose straws dropped into the stand's mouth, the host far away (straws untracked)
#  wad:   a hay wad of 10 made beside the stand, then put into the mouth (an item the guest owns)
#  near:  the host next to the stand, 15 straws again (tracked straws, the host has copies)
# Each side logs its own stand's sales, what the guest took back, the shared hay_sold and money.
# Pass: after each round the host's stand sold what went in (15, 10, 15 strands) and the shared
# hay_sold rose by as much on both sides; the guest's sales are all taken back.
# Out: MP_SYNC/stand_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
const PORT := 7797

var own_sales := 0
var own_strands := 0.0
var own_amount := 0.0


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func stand() -> Node:
	return mp.world_sync.sell_stand() if mp.world_sync != null else null


func has_line(role: String, word: String) -> bool:
	return FileAccess.get_file_as_string(dir + "/stand_" + role + ".txt").contains(word)


func wait_for(role: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not has_line(role, word):
		await sleep(1.0)
		t += 1.0


func _on_sold(strands: Variant, amount: Variant) -> void:
	own_sales += 1
	own_strands += float(strands)
	own_amount += float(amount)


func state(tag: String, s: Node) -> void:
	var ws: Node = mp.world_sync
	var ms: Variant = ws.get("machines_sync")
	var ss: Variant = ws.get("strands_sync")
	var others := []
	for id in ws.avatars:
		var a: Variant = ws.avatars[id]
		if a != null and is_instance_valid(a):
			others.append("%s at %.1f m" % [id, (a as Node3D).global_position.distance_to((s as Node3D).global_position)])
	w("%s: own stand sold %d times, %s strands, $%.2f; taken back here %s; hay_sold=%s money=%.2f money_earned=%.2f debt=%s" % [
		tag, own_sales, own_strands, own_amount, ms.get("guest_sales_undone") if ms != null else "?",
		GameState.get("hay_sold"), float(GameState.money), float(GameState.get("money_earned")), GameState.get("debt")])
	w("%s: pending hay=%s, players near the stand: %s, my tracked straws=%s" % [
		tag, s.get("_pending_hay"), others, (ss.get("_mine") as Dictionary).size() if ss != null else "?"])


func drop_straws(s: Node) -> void:
	var live: Node = mp.world_sync.world.get("live")
	var at: Vector3 = s.call("mouth_centre")
	w("guest drops 15 straws into the mouth at %s" % at)
	for i in 15:
		live.call("spawn", at + Vector3(randf_range(-0.1, 0.1), 0.3 + 0.03 * i, randf_range(-0.1, 0.1)),
			Basis(), Vector3.ZERO, Color(1, 1, 1), false)


func throw_wad(s: Node) -> void:
	var props: Node = mp.world_sync.world.get("props")
	var at: Vector3 = s.call("mouth_centre")
	var side := (s as Node3D).global_transform.basis.z.normalized() * 4.0
	var wad: Node = props.call("spawn", "hay_wad", Transform3D(Basis(), at + side + Vector3(0, 1.0, 0)), {"strands": 10})
	w("guest made a wad of %s at %s, id=%s" % [wad.call("hay_strands"), (wad as Node3D).global_position, wad.get_meta("mp_id", "?")])
	await sleep(3.0)
	var rb := wad as RigidBody3D
	var xf := Transform3D(Basis(), at + Vector3(0, 0.4, 0))
	PhysicsServer3D.body_set_state(rb.get_rid(), PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
	rb.global_transform = xf
	rb.linear_velocity = Vector3.DOWN
	rb.sleeping = false
	w("guest put the wad into the mouth")


func _ready() -> void:
	var role := OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/stand_" + role + ".txt", FileAccess.WRITE)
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
	while t < 300.0 and not (mp.world_sync != null and stand() != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(1.0)
		t += 1.0
		SaveManager.block_save = true
	w("ready after %ss" % t)
	var s := stand()
	if s.has_signal("sold"):
		s.connect("sold", _on_sold)
	if role == "host":
		var ws: Node = mp.world_sync
		var home: Vector3 = (s as Node3D).global_position + Vector3(40, 0, 40)
		var spot: Variant = ws.call("_safe_spot", home, 0) if ws.has_method("_safe_spot") else null
		(ws.player as Node3D).global_position = spot if spot != null else home + Vector3(0, 1, 0)
		w("host walked away")
		await wait_for("guest", "far before", 300.0)
		await state("far before", s)
		await wait_for("guest", "far after", 120.0)
		await sleep(3.0)
		await state("far after", s)
		await wait_for("guest", "wad after", 120.0)
		await sleep(3.0)
		await state("wad after", s)
		var near: Vector3 = (s as Node3D).global_position + (s as Node3D).global_transform.basis.z.normalized() * 4.0
		spot = ws.call("_safe_spot", near, 0) if ws.has_method("_safe_spot") else null
		(ws.player as Node3D).global_position = spot if spot != null else near + Vector3(0, 1, 0)
		await sleep(3.0)
		await state("host near", s)
		await wait_for("guest", "near after", 120.0)
		await sleep(3.0)
		await state("near after", s)
		await wait_for("guest", "end", 60.0)
	else:
		await sleep(15.0)
		await state("far before", s)
		drop_straws(s)
		await sleep(15.0)
		await state("far after", s)
		await throw_wad(s)
		await sleep(15.0)
		await state("wad after", s)
		await wait_for("host", "host near", 120.0)
		await sleep(5.0)
		await state("near before", s)
		drop_straws(s)
		await sleep(15.0)
		await state("near after", s)
		w("end")
	await sleep(2.0)
	get_tree().quit()
