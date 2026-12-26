extends "res://mods/needle_party/mp_hosetest.gd"
# The vac hose aimed at the sell stand's belt. Two copies over 127.0.0.1, fresh Day-0 game: the
# host, then the guest, sends loads of 40, 120 and 400 strands from an outlet 6 m from the belt's
# end. Pass: hay_sold is 560 after the host and 1120 after the guest, no loose items left.
# Out: MP_SYNC/hosebelt_<role>.txt. Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd and mp_hosetest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.


func equip() -> void:
	var p := player()
	var t: int = Player.Tool.YARD_VAC
	if not bool(GameState.call("has_tool", "yard_vac")):
		GameState.call("grant_tool", "yard_vac")
	var ranks: Variant = Tech.get("ranks")
	if ranks is Dictionary:
		ranks["vac_hose"] = maxi(1, int(ranks.get("vac_hose", 0)))
	for i in 10:
		p.call("_set_tool", t, true)
		await frames(15)
		if vac() != null and int(p.get("current_tool")) == t:
			break
		await sleep(0.5)
	w("tool %d now %s vac=%s hose=%s has_vac_hose=%s" % [t, p.get("current_tool"), vac(), hose(),
		Tech.call("has_vac_hose") if Tech.has_method("has_vac_hose") else "?"])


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
	var entry: Vector3 = s.call("belt_entry_point")
	w("belt entry %s" % entry)
	await put_outlet(Vector3(9.03, 0.0, -18.5), entry)
	await sleep(2.0)
	for i in 3:
		var n: int = [40, 120, 400][i]
		vac().call("clear")
		vac().call("debug_fill", n)
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 25000 and (int(vac().call("fill")) > 0 or int(hose().get("outlet").get("held")) > 0):
			await sleep(0.2)
		w("emptied in %d ms" % (Time.get_ticks_msec() - t0))
		w("%s throw %d of %d, fill=%s sold %s, belt speed %s" % [role, i, n, vac().call("fill"), GameState.get("hay_sold"), stand().get("_belt").get("drive_speed")])
	await sleep(12.0)
	state("%s total" % role)
	hose().call("take_down")
	await sleep(1.0)


func _ready() -> void:
	log_name = "hosebelt"
	var t := await enter(7796, "ready", 300.0)
	while stand() == null:
		await sleep(0.5)
		t += 0.5
	w("ready after %ss" % t)
	if role == "host":
		while t < 400.0 and not (mp.players.size() > 1 and mp.players.values().all(func(p): return p["state"] == "world")):
			await sleep(1.0)
			t += 1.0
		await sleep(6.0)
		await rounds()
		w("host rounds over")
		await stand_at(stand().global_position + Vector3(0, 0, 14))
		await wait_for("guest","guest rounds over",240.0)
		state("host final")
		w("end")
	else:
		await wait_for("host", "host rounds over", 90.0)
		await sleep(4.0)
		await rounds()
		w("guest rounds over")
		await wait_for("host", "end", 60.0)
	await sleep(2.0)
	get_tree().quit()
