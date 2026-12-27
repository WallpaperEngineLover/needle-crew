extends "res://mods/needle_party/mp_testlib.gd"
# Issue #10: "needles taken from the scanner by the member get duplicated" (1.0.6, 2026-12-08).
# A scanner keeps the needles it found in its drawer (`banked`). That list only went from host
# to guest, so a guest's take came back with the next full field pass (3 s) and the same needle
# could be taken again and again ("needle 1 is already in the world" on the guest).
# Fresh Day-0 game. The host places a scanner (builds.add_scanner) and banks one needle
# (_bank). The guest opens the game's own needle drawer on its copy and clicks the card
# (NeedleDrawer.open / cards / click_card), then both sides log the drawer list, who holds the
# needle and the needle bodies for 8 s (past FIELDS_FULL_TICK). The guest then tries a second
# take and puts the needle back (rebank).
# Pass: after the take both lists lack the needle and stay so; the guest holds it and the host
# has the guest as its holder; no second card; after the put both lists have it again and no
# body of it is left in either world; no "already in the world" warning in the guest's log.
# Out: MP_SYNC/drawer_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each (run_duo.bat).
const IDX := 1   # the needle the report was about


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func player() -> Node:
	return mp.world_sync.player


func ground(at: Vector3) -> Vector3:
	var space := (player() as Node3D).get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(at + Vector3(0, 30, 0), at - Vector3(0, 30, 0))
	var hit := space.intersect_ray(q)
	return hit["position"] if not hit.is_empty() else Vector3(at.x, 0.0, at.z)


func spot() -> Vector3:
	var s: Variant = builds().get("stand")
	var c: Vector3 = (s as Node3D).global_position if s != null else Vector3.ZERO
	return ground(c + Vector3(16, 0, 14))


func scanner() -> Node:
	var list: Variant = builds().get("scanners")
	if list is Array:
		for n in list:
			if n != null and is_instance_valid(n):
				return n
	return null


func held() -> int:
	var hand: Variant = player().get("hand")
	return int(hand.call("held_needle_index")) if hand != null and hand.has_method("held_needle_index") else -2


func bodies() -> int:
	var live: Variant = world().get("live")
	var n := 0
	for b in live.get("needles"):
		if is_instance_valid(b) and not b.is_queued_for_deletion() and int(b.get_meta("needle_index", -1)) == IDX:
			n += 1
	return n


func state(tag: String) -> void:
	var sc := scanner()
	var ws: Node = mp.world_sync
	var ms: Variant = ws.get("machines_sync")
	w("%s %s: banked=%s (%s) held=%d bodies_of_%d=%d holder=%s needle_state=%s bank_reqs=%s bank_done=%s" % [
		role, tag, str(sc.get("banked")) if sc != null else "no scanner", type_string(typeof(sc.get("banked"))) if sc != null else "-", held(), IDX, bodies(),
		str((ws.get("_holder") as Dictionary).get(IDX, 0)), str((ws.get("_needles") as Dictionary).get(IDX, "-")),
		ms.get("bank_reqs") if ms != null else "?", ms.get("bank_done") if ms != null else "?"])


func drawer() -> Node:
	return _find_drawer(get_tree().root)


func _find_drawer(n: Node) -> Node:
	var sc: Variant = n.get_script()
	if sc is Script and (sc as Script).get_global_name() == "NeedleDrawer":
		return n
	for c in n.get_children():
		var f := _find_drawer(c)
		if f != null:
			return f
	return null


# The guest takes the needle the way a player does: open the drawer on the scanner, click a card.
func take_from_drawer(tag: String) -> void:
	var d := drawer()
	var sc := scanner()
	if d == null or sc == null:
		w("%s %s: drawer=%s scanner=%s" % [role, tag, d, sc])
		return
	(player() as Node3D).global_position = (sc as Node3D).global_position + Vector3(0, 0.5, 2.0)
	await frames(5)
	d.call("open", sc)
	await sleep(0.6)
	var cards: Variant = d.call("cards") if d.has_method("cards") else []
	w("%s %s: drawer open=%s cards=%d" % [role, tag, d.call("is_open"), (cards as Array).size() if cards is Array else -1])
	if cards is Array and not (cards as Array).is_empty():
		d.call("click_card", (cards as Array)[0])
		await frames(2)
		w("%s %s: clicked the card, held now %d" % [role, tag, held()])
	d.call("set_open", false)
	await frames(3)


func _ready() -> void:
	log_name = "drawer"
	var t := await enter(7799, "ready", 100.0)
	w("ready after %ss" % t)
	await sleep(8.0)
	if role == "host":
		await wait_for("guest", "guest in", 120.0)
		var at := spot()
		var made: Variant = builds().call("add_scanner", at, 0.0, 0)
		await sleep(1.0)
		w("host add_scanner at %s -> %s, scanner %s" % [at.snapped(Vector3.ONE * 0.01), made, scanner()])
		if scanner() != null:
			scanner().call("_bank", IDX)
		await sleep(0.5)
		state("banked")
		w("host scanner ready")
		await wait_for("guest", "guest took", 120.0)
		for i in 9:
			state("after take +%ds" % i)
			await sleep(1.0)
		await wait_for("guest", "guest put", 120.0)
		for i in 7:
			state("after put +%ds" % i)
			await sleep(1.0)
		w("host done")
	else:
		w("guest in")
		await wait_for("host", "host scanner ready", 180.0)
		var tt := 0.0
		while tt < 20.0 and (scanner() == null or not (scanner().get("banked") as Array).has(IDX)):
			await sleep(0.5)
			tt += 0.5
		state("before take")
		await take_from_drawer("take 1")
		w("guest took")
		for i in 9:
			state("after take +%ds" % i)
			await sleep(1.0)
		await take_from_drawer("take 2 (should find no card)")
		state("after take 2")
		var sc := scanner()
		if sc != null and held() == IDX:
			sc.call("rebank", IDX)
			await frames(3)
			w("guest rebank(%d): held now %d, banked %s" % [IDX, held(), str(sc.get("banked"))])
			# a player's put leaves the hand empty; if rebank did not, the hand lets go of it here
			if held() == IDX:
				var hand: Variant = player().get("hand")
				for m in ["consume_held", "drop_needle", "clear"]:
					if hand.has_method(m):
						w("guest hand still holds it: %s()" % m)
						break
		w("guest put")
		for i in 7:
			state("after put +%ds" % i)
			await sleep(1.0)
		await wait_for("host", "host done", 60.0)
	await sleep(2.0)
	quit()
