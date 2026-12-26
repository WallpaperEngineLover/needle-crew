extends "res://mods/needle_party/mp_itemflytest.gd"
# What stays behind when a guest goes, and what a guest brings home. Fresh Day-0 game, two copies over 127.0.0.1,
# about 110 s. Out: MP_SYNC/fly_<role>.txt. Pass:
#  hay at rest: "told_flight" 0 and the host's move clock stands (0 ms)
#  a rolling wad whose last word is lost goes on less than 0.3 m
#  the guest's floor cap is 1000000 all session, also after the host changed a rule, and 333 after it
#  no straw copy is loose after the shutdown
#  a bucket the leaving guest moved stays at its x and falls from there
#  the guest's own yard is written when it joins somebody
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT for two pairs side by side.
const AT := Vector3(30, 1, 30)

func _process(_d: float) -> void:
	pass

func ps() -> Node:
	return mp.world_sync.props_sync

func own_slot() -> int:
	return int(SaveManager.next_free_slot())

func _ready() -> void:
	if OS.get_environment("MP_SELFTEST") == "guest":
		Cfg.set("prop_cap", 333)
	await enter(7821, "@up;")
	await meet("up")
	mp.world_sync.world.get("player").global_position = AT + Vector3(4 if role == "guest" else -4, 0, 0)
	await sleep(3.0)
	# 1: hay thrown by the host, long at rest
	if role == "host":
		for i in 8:
			var b: RigidBody3D = props().call("spawn", "hay_wad", Transform3D(Basis(), AT + Vector3(i * 0.5, 2, -4)), {})
			b.linear_velocity = Vector3(2, 4, 0)
			await sleep(0.2)
		await sleep(8.0)
		w("told_flight at rest: %d" % ps()._told_flight.size())
	else:
		await sleep(9.0)
	await meet("rest")
	if role == "guest":
		var h0: float = ps()._heard.get(1, 0.0)
		await sleep(2.0)
		w("the host's move clock went on %d ms in 2 s of rest" % int(ps()._heard.get(1, 0.0) - h0))
	else:
		await sleep(2.0)
	# 2: a rolling wad's last word is lost
	if role == "guest":
		var id := 0
		for k in ps()._by_id:
			if String(ps()._by_id[k].item_id) == "hay_wad" and not ps()._mine(k):
				id = k
		if id != 0:
			var it: Node3D = ps()._by_id[id]
			var from: Transform3D = it.global_transform
			var stamp := int(ps()._heard.get(1, 0.0)) + 200
			for n in 12:
				var rows := StreamPeerBuffer.new()
				if n < 2:
					ps()._put_row(rows, id, Transform3D(from.basis, from.origin + Vector3(0.09 * (n + 1), 0, 0)), Vector3(0.9, 0, 0), Vector3.ZERO)
				ps().on_move(1, stamp + n * 100, rows.data_array)
				await sleep(0.1)
			w("rolled on %.2f m past its last word" % (it.global_position.x - from.origin.x - 0.18))
	await meet("rolled")
	# 3: the floor cap
	if role == "guest":
		w("cap in the session: %s" % Cfg.get("prop_cap"))
	else:
		mp.set_guests_debug(not mp.guests_debug)
	await sleep(4.0)
	if role == "guest":
		w("cap after the host changed a rule: %s" % Cfg.get("prop_cap"))
	await meet("cap")
	# 4: straw copies
	var live: Node = mp.world_sync.world.get("live")
	if role == "host":
		for i in 20:
			var made: Variant = live.call("spawn", mp.world_sync.watcher_spots()[0] + Vector3(1 + i * 0.1, 1.5, 1), Basis(), Vector3.ZERO, Color(1, 1, 1), false)
			if i == 0:
				w("straw made: %s" % made)
		await sleep(0.7)
		w("straws tracked: %d of %d loose, watchers %s" % [mp.world_sync.strands_sync._mine.size(), live.get("_active").size(), mp.world_sync.watcher_spots()])
	else:
		for i in 30:
			await sleep(0.1)
			if mp.world_sync.strands_sync._ghost.size() >= 15:
				break
	if role == "guest":
		var st: Node = mp.world_sync.strands_sync
		var had: int = st._ghost.size()
		var copies: Array = st._ghost.values()
		st.shutdown()
		w("straw copies: %d, still loose after shutdown: %d" % [had, copies.filter(func(b): return is_instance_valid(b) and b.get_parent() == live and b.is_inside_tree()).size()])
	await meet("straw")
	# 5: the guest goes while it carries something
	if role == "guest":
		var b: RigidBody3D = props().call("spawn", "bucket", Transform3D(Basis(), AT + Vector3(-6, 3, 5)), {})
		b.freeze = true
		w("bucket %d" % int(b.get_meta("mp_id")))
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 4000:
			await get_tree().process_frame
			if is_instance_valid(b):
				b.global_position = AT + Vector3(-6 + (Time.get_ticks_msec() - t0) * 0.003, 3, 5)
		w("gone at x %.2f" % (b.global_position.x - AT.x))
		mp.leave()
	else:
		var b: Node3D = null
		var was := 0.0
		var top := 0.0
		var t0 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t0 < 20000 and mp.players.size() > 1:
			await get_tree().process_frame
			if b == null:
				for it in props().items:
					if is_instance_valid(it) and String(it.item_id) == "bucket" and it.has_meta("mp_id") and int(it.get_meta("mp_id")) >> 31 != 1:
						b = it
			if b != null:
				was = b.global_position.x - AT.x
				top = b.global_position.y
		if b == null:
			w("no bucket seen")
		else:
			w("last seen at x %.2f y %.2f" % [was, top])
			for i in 4:
				await get_tree().process_frame
				w("frame %d after: x %.2f y %.2f" % [i, b.global_position.x - AT.x, b.global_position.y])
			for i in 5:
				await sleep(0.6)
				w("%.1f s after: x %.2f y %.2f" % [0.6 * (i + 1), b.global_position.x - AT.x, b.global_position.y])
	if role == "host":
		w("@end;")
		await wait_for("guest", "@end;", 60.0)
		get_tree().quit()
		return
	# 6: the guest alone again
	await sleep(4.0)
	w("cap after leaving: %s, scene %s" % [Cfg.get("prop_cap"), get_tree().current_scene.scene_file_path if get_tree().current_scene else "-"])
	SaveManager.block_save = false
	var slot := own_slot()
	SaveManager.begin_new_game(slot, true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
	Loading.enter_scene("res://scenes/main.tscn")
	var t := 0.0
	while t < 60.0 and mp.world_sync == null:
		await sleep(0.5)
		t += 0.5
	await sleep(25.0)
	GameState.money = 4321.0
	var path := str(SaveManager.slot_path(slot))
	var before := FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0
	await sleep(2.0)
	var yard: Node = mp.world_sync.world
	w("own yard flag %s, in_world %s, SaveManager.block_save %s, world.block_save %s, path %s there %s" % [mp.get("_own_yard"), mp.in_world(), SaveManager.block_save, yard.get("block_save"), path, FileAccess.file_exists(path)])
	mp.join("127.0.0.1", 9)
	w("refused: '%s' reason '%s'" % [yard.get("save_refused"), SaveManager.get("refuse_reason")])
	await sleep(1.5)
	var after := FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0
	w("own yard written on joining: %s" % (after > before))
	mp.leave("test")
	await sleep(2.0)
	w("then: scene %s" % (get_tree().current_scene.scene_file_path if get_tree().current_scene else "-"))
	w("@end;")
	await sleep(0.5)
	get_tree().quit()
