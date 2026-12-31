extends "res://mods/needle_party/mp_testlib.gd"
# What a guest is told while the host loads: a save out of the menu, back to the title, the save again, QUICK LOAD in
# the yard. ~100 s. Out: MP_SYNC/loads_<role>.txt, each change of what the guest sees. Needs MP_SLOT, a save of the host.
# Pass: every line that starts with SAME says "ok", 7 for the guest.
var seen: Array = []   # guest: [state of the host, percent] at each change


func _process(_d: float) -> void:
	if o == null or role == "host":
		return
	var now := [str(mp.players.get(1, {}).get("state", "")), mp.host_load_pct if mp.host_loads_since != 0 else -1]
	if seen.is_empty() or seen[-1] != now:
		seen.append(now)
		w("host %s, %d %%, phase %s, card '%s', bar %s" % [now[0], now[1], mp.Phase.keys()[mp.phase], mp.ui._wait_names[1].text,
			mp.ui._wait_bar.value if mp.ui._wait_bar.visible else "off"])


func told() -> Array:
	var out := []
	for s in seen:
		if out.is_empty() or out[-1] != s[0]:
			out.append(s[0])
	return out


# the word can come and go within one frame, the notice of it stays
func noticed() -> bool:
	for l in mp.ui._feed.find_children("*", "Label", true, false) + mp.ui._feed.find_children("*", "RichTextLabel", true, false):
		if String(l.text).contains(mp.t("host_loading")):
			return true
	return false


func climbs() -> bool:
	var last := -1
	var n := 0
	for s in seen:
		if s[0] != "loading" or s[1] < 0:
			continue
		if s[1] < last:
			return false
		last = s[1]
		n += 1
	return n >= 5 and last >= 90


func check(tag: String, good: bool, got: Variant) -> void:
	w("SAME %s %s %s" % [tag, "ok" if good else "WRONG", got])


func out_of_menu(slot: int) -> void:
	var t := 0.0
	while t < 60.0 and (not is_instance_valid(get_tree().current_scene) or not is_instance_valid(get_tree().current_scene.get("_menu"))):
		await sleep(0.2)
		t += 0.2
	w("menu after %.1f s, scene %s" % [t, get_tree().current_scene])
	await sleep(1.0)
	get_tree().current_scene._menu._start(slot, false)


func in_yard(limit := 90.0) -> void:
	var t := 0.0
	while t < limit and (mp.world_sync == null or mp.phase == mp.Phase.LOADING):
		await sleep(0.1)
		t += 0.1


func _ready() -> void:
	log_name = "loads"
	port = int(OS.get_environment("MP_PORT")) if OS.has_environment("MP_PORT") else 7893
	var slot := int(OS.get_environment("MP_SLOT"))
	var host := role == "host"
	Cfg.menu_static = 0
	Cfg.locale_asked = true   # or the menu waits for a language first
	SaveManager.block_save = host
	while get_tree().current_scene == null:
		await get_tree().process_frame
	await sleep(2.0)
	o = FileAccess.open(dir + "/loads_" + role + ".txt", FileAccess.WRITE)
	if host:
		mp.host(port)
		w("@up;")
	else:
		await wait_for("host", "@up;", 60.0)
		mp.join("127.0.0.1", port)
		while mp.phase != mp.Phase.LOBBY or not mp.players.has(1):
			await sleep(0.1)
	await sleep(1.0)
	await meet("lobby")

	if host:
		await out_of_menu(slot)
	await sleep(3.0)
	var heard := noticed()
	await in_yard()
	if not host:
		check("menu", told().slice(-3) == ["menu", "loading", "world"] and heard, told())
		check("percent", climbs(), seen.map(func(s: Array) -> int: return s[1]))
	await sleep(2.0)
	await meet("in", 90.0)

	while mp.ui._feed.get_child_count() > 0:   # they go by themselves
		await sleep(0.2)
	mp.ui._last_note_text = ""
	seen.clear()
	await meet("feed empty")
	if not host:   # as after a while beside belts: some are held at their end, and many sleep
		var bs: Node = mp.world_sync.belts_sync
		mp.factory_join()
		for path in BeltPath._live.duplicate():
			if bs._sw_held.size() < 40 and is_instance_valid(path) and path.is_inside_tree() and path.line == null and int(path.run.count()) == 0:
				path._sleep()
				if path._asleep:
					bs._sw_held[path.get_instance_id()] = [path, bool(path.run.end_held)]
		get_tree().current_scene.tree_exited.connect(func() -> void: bs.replay_on = true)
	if host:
		Loading.show_screen("FIND THE NEEDLE", "")
		get_tree().change_scene_to_file(mp.MENU_SCENE)
		await sleep(1.0)
		w("back at the title, loading screen %s" % Loading.is_active())
		while Loading.is_active():
			await sleep(0.1)
	await sleep(1.0)
	await meet("title", 90.0)
	await sleep(1.0)
	if not host:
		check("title", told().slice(-2) == ["world", "menu"] and not noticed(), [told(), noticed()])
		check("belts", BeltPath._awake.all(func(p: Variant) -> bool: return is_instance_valid(p)), "%d of the old yard still on the game's list" % BeltPath._awake.size())
	await meet("title seen")

	seen.clear()
	if host:
		await out_of_menu(slot)
	else:
		mp.ui.open_panel()
		var bar := []
		var t0 := 0.0
		while t0 < 60.0 and told().slice(-1) != ["world"]:
			var now: int = int(mp.ui._progress.value) if mp.ui._progress.is_visible_in_tree() else -1
			if mp.host_loads_since != 0 and (bar.is_empty() or bar[-1] != now):
				bar.append(now)
			await sleep(0.05)
			t0 += 0.05
		check("panel", bar.filter(func(v: int) -> bool: return v > 0).size() >= 5 and bar.max() >= 90, bar)
	await sleep(3.0)
	await in_yard()
	if not host:
		check("again", told() == ["menu", "loading", "world"] and not mp.ui._progress.visible, told())
	await sleep(2.0)
	await meet("in again", 90.0)

	seen.clear()
	if host:
		SaveManager.begin_load(slot)
		get_tree().reload_current_scene()
	# a guest stays in the old yard until the new one is there
	var t := 0.0
	while t < 60.0 and (told().size() < 3 or mp.phase != mp.Phase.IN_WORLD if not host else mp.world_sync == null or t < 3.0):
		await sleep(0.2)
		t += 0.2
	await sleep(3.0)
	await in_yard()
	if not host:
		check("quick load", told() == ["world", "loading", "world"] and mp.in_world() and mp.world_sync != null, told())
	await meet("over", 90.0)
	w("end")
	await sleep(1.0)
	quit()
