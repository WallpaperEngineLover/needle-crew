extends "res://mods/needle_party/mp_testlib.gd"
# A guest's backup from end to end: the host's yard with a real factory (MP_SLOT, a save in the host's folder, 1 if not given) goes
# away without a word, the guest writes its copy, makes a save of it, loads that alone and it is the host's yard.
# ~110 s. Out: MP_SYNC/backup_<role>.txt.
# Pass: "DIFF" lines name nothing but what runs on between the two looks (machine clocks, belts), "restored" names a
# slot, "loaded" says what the host's "had" says,
# with the same needles and pictures, and no load was put on the floor.
# MP_CONTROL=1: the save is made from the host's own data instead: what differs then too is the game's loading.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
const FILE := "/backup_host.var"
var _refused := 0
const CONTROL := "/backup_control.save"


func look() -> Dictionary:
	var w0: Node = get_tree().current_scene
	var b: Node = w0.builds
	var out := {"money": snappedf(GameState.money, 0.01), "debt": GameState.debt, "hay_total": GameState.hay_total,
		"hay_dug": GameState.hay_dug, "hay_sold": GameState.hay_sold, "found": GameState.needles_found,
		"stock": Array(GameState.needle_stock), "discovered": Array(GameState.discovered), "taken": Array(GameState.needle_taken).count(1),
		"mission": GameState.mission_index, "seed": GameState.run_seed, "tech": Tech.to_dict(),
		"stacks": GameState.stacks_ordered, "depot": GameState.depot_stock.duplicate(), "day": GameState.get("day_time"),
		"clock": Profile.countdown_spent[SaveManager.current_slot]}
	var kinds := {}
	var rows := {}
	var hay_in := 0
	for r in b.to_array():
		var t := str(r.get("type"))
		kinds[t] = int(kinds.get(t, 0)) + 1
		hay_in += int(r.get("stored", 0)) if (r.get("stored", 0) is int or r.get("stored", 0) is float) else 0
		if r.get("position") is Vector3:
			rows["%s %s" % [t, r["position"].snapped(Vector3.ONE * 0.1)]] = r
	var items := {}
	var strands := 0
	for it in w0.props.items:
		if is_instance_valid(it):
			items[str(it.item_id)] = int(items.get(str(it.item_id), 0)) + 1
			strands += int(it.hay_strands()) + (int(it.stored) if "stored" in it else 0)
	var belts := 0
	var belt_hay := 0
	for p in BeltPath._live:
		if is_instance_valid(p) and p.is_inside_tree():
			for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
				belts += 1
				belt_hay += int(p.run.strands_of(i))
	var pictures: Array = b.paint_boards.filter(func(p: Variant) -> bool: return is_instance_valid(p)).map(func(p: Node) -> int: return hash(p.picture.get_data()))
	var needles: Array = w0.live.needles.filter(func(n: Variant) -> bool: return is_instance_valid(n)).map(func(n: Node) -> int: return int(n.get_meta("needle_index", -1)))
	needles.sort()
	var h := 0.0
	for v in w0.field.heights:
		h += v
	out.merge({"kinds": kinds, "rows": rows, "items": items, "item_hay": strands, "on_belts": belts, "belt_hay": belt_hay,
		"machine_hay": hay_in, "heights": snappedf(h, 0.1), "loose": w0.live._active.size(), "pictures": pictures, "needles": needles})
	return out


func say(tag: String, d: Dictionary) -> void:
	var s := d.duplicate()
	s["rows"] = d["rows"].size()
	s["tech"] = str(d["tech"]).hash()
	w("%s %s" % [tag, s])


func diff(tag: String, a: Variant, b: Variant, path := "") -> void:
	if a is Dictionary and b is Dictionary:
		for k in a:
			if not b.has(k):
				w("DIFF %s %s/%s gone, was %s" % [tag, path, k, str(a[k]).left(80)])
			else:
				diff(tag, a[k], b[k], "%s/%s" % [path, k])
		for k in b:
			if not a.has(k):
				w("DIFF %s %s/%s new: %s" % [tag, path, k, str(b[k]).left(80)])
	elif a is Transform3D and b is Transform3D and a.is_equal_approx(b):
		return
	elif str(a) != str(b) and not ((a is float or a is int) and (b is float or b is int) and absf(a - b) < 0.02):
		w("DIFF %s %s: %s -> %s" % [tag, path, str(a).left(70), str(b).left(70)])


func _ready() -> void:
	log_name = "backup"
	var slot := int(OS.get_environment("MP_SLOT")) if OS.has_environment("MP_SLOT") else 1
	await enter(7866, "@up;", 120.0, maxi(slot, 0))
	await meet("up", 120.0)
	await sleep(12.0)
	if role == "host":
		GameState.money += 1234.0
		var pb: Node = builds().add_paint_board(Vector3(60, 0, 80), 0.0)
		if pb == null:
			pb = builds().paint_boards.back()
		builds().changed.emit()
		await sleep(3.0)
		var im := Image.new()
		im.copy_from(pb.picture)
		im.fill_rect(Rect2i(8, 8, 30, 20), Color8(200, 30, 30))
		pb.set("picture", im)
		pb.set("blank", false)
		pb.set("drafting", true)
		pb.drawing_changed.emit()
		GameState.needle_stock[3] = 2
		var idx: int = GameState.withdraw_needle(3, Vector3(20, 1, 20))
		world().live.reveal_needle(idx, mp.world_sync.player.global_position + Vector3(0, 1, 2))
		await sleep(3.0)
		mp.world_sync._holder[idx] = 1
		mp.world_sync._needle_out("claim", idx, Vector3.ZERO, 1)   # as when the host picks it up
		await sleep(4.0)
		var had := look()
		had["slot"] = SaveManager.current_slot
		var f := FileAccess.open(dir + FILE, FileAccess.WRITE)
		f.store_var(had, true)
		f.close()
		f = FileAccess.open(dir + CONTROL, FileAccess.WRITE)
		f.store_var(mp.world_sync.build_payload(0), true)
		f.close()
		say("had", had)
		w("@saved;")
		await sleep(0.3)
		OS.kill(OS.get_process_id())
		return
	await wait_for("host", "@saved;", 60.0)
	var here := look()
	var t0 := Time.get_ticks_usec()
	var f := FileAccess.open(dir + FILE, FileAccess.READ)
	var had: Dictionary = f.get_var(true)
	diff("synced", had, here)
	var t := 0.0
	var before: Array = mp.backup_files()
	while mp.active() and t < 60.0:
		await sleep(0.2)
		t += 0.2
	w("host gone after %.1f s, phase %s, new backups %s" % [t, mp.Phase.keys()[mp.phase], mp.backup_files().filter(func(n: String) -> bool: return not before.has(n))])
	await sleep(4.0)
	w("in the menu %s, paused %s" % [not mp.is_world(get_tree().current_scene), get_tree().paused])
	if OS.has_environment("MP_CONTROL"):
		DirAccess.copy_absolute(dir + CONTROL, mp.BACKUP_DIR + "/" + str(mp.backup_files().back()))
	SaveManager.block_save = false
	var saves: Array = Array(SaveManager.existing_slots())
	w("restored: %s (slots before %s)" % [mp.restore_latest_backup(), saves])
	var now: Array = Array(SaveManager.existing_slots()).filter(func(i: int) -> bool: return not saves.has(i))
	w("new slot %s, summary %s" % [now, SaveManager.slot_summary(now[0]) if not now.is_empty() else {}])
	BeltPath.restore_census = func(_p: Variant, _rows: Array, _i: int) -> void: _refused += 1
	SaveManager.begin_load(now[0])
	Loading.enter_scene("res://scenes/main.tscn")
	t = 0.0
	while not (mp.is_world(get_tree().current_scene) and bool(get_tree().current_scene.get("_built"))) and t < 90.0:
		await sleep(0.1)
		t += 0.1
	var got := look()
	say("loaded", got)
	diff("loaded", had, got)
	w("loads the game put on the floor: %d" % _refused)
	await sleep(5.0)
	w("saves %s, blocked %s %s" % [get_tree().current_scene.save_now(), SaveManager.block_save, get_tree().current_scene.get("block_save")])
	mp.host(port + 40)
	await sleep(3.0)
	w("hosted again: %s" % mp.Phase.keys()[mp.phase])
	w("end")
	quit()
