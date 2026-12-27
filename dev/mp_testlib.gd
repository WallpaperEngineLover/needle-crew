extends Node
# What the two-player tests share: the log, waiting for each other, the way into a fresh Day-0 game.
# A test extends this file, which must lie beside it as mods/needle_party/mp_testlib.gd.
# Out: MP_SYNC/<log_name>_<role>.txt.
var mp: Node
var o: FileAccess
var dir := OS.get_environment("MP_SYNC")
var role := OS.get_environment("MP_SELFTEST")
var other := "guest" if role == "host" else "host"
var port := 0
var log_name := "fly"
var plain := false   # lines without the time
var suite := OS.has_environment("MP_SUITE")   # one of several in one session, see mp_suite.gd
var ended := false


# Without a screen the engine still keeps every picture in memory, 0.5 GB a game: only their sizes are loaded.
# MP_PICTURES=1 loads them.
class NoPictures extends ResourceFormatLoader:
	func _get_recognized_extensions() -> PackedStringArray:
		return ["ctex"]

	func _recognize_path(path: String, _type: StringName) -> bool:
		return path.get_extension() == "ctex"

	func _handles_type(type: StringName) -> bool:
		return type in [&"CompressedTexture2D", &"Texture2D", &"Texture"]

	func _get_resource_type(path: String) -> String:
		return "CompressedTexture2D" if path.get_extension() == "ctex" else ""

	func _load(path: String, _original: String, _threads: bool, _cache: int) -> Variant:
		var f := FileAccess.open(path, FileAccess.READ)
		f.seek(8)
		var t := PlaceholderTexture2D.new()
		t.size = Vector2(f.get_32(), f.get_32())
		return t


func w(s) -> void:
	o.store_line(str(s) if plain else "%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


# Until no hay moves, lies down, rides or is sold any more for 2 s, `limit` at the most.
func settle(limit: float) -> void:
	var t := 0.0
	var calm := 0.0
	var last := ""
	while t < limit and calm < 2.0:
		await sleep(0.25)
		t += 0.25
		var now := "%s %s %s" % [GameState.get("hay_sold"), GameState.money, (world().get("live").get("_active") as Array).size()]
		for it in props().items:
			if is_instance_valid(it) and it.is_inside_tree():
				now += " %d %s" % [int(it.get_meta("mp_id", 0)), it.global_position.snapped(Vector3.ONE * 0.05)]
		for b in BeltPath._live:
			if is_instance_valid(b) and int(b.run.count()) > 0:
				now += " b%d" % int(b.run.count())
				if not b.run.end_held:
					now += str(Time.get_ticks_msec())
		calm = calm + 0.25 if now == last else 0.0
		last = now


func has_line(who: String, word: String) -> bool:
	return FileAccess.get_file_as_string(dir + "/" + log_name + "_" + who + ".txt").contains(word)


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not has_line(who, word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func meet(word: String, limit := 60.0) -> void:
	w("@" + word + ";")
	await wait_for(other, "@" + word + ";", limit)


func finish(limit: float) -> void:
	w("end")
	await wait_for(other, "end", limit)
	await sleep(0.5)
	quit()


func quit() -> void:
	ended = true
	if not suite:
		get_tree().quit()


func items_of(kind: String) -> Array:
	return props().items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and String(it.item_id) == kind)


func world() -> Node:
	return mp.world_sync.world if mp.world_sync != null else null


func props() -> Node:
	return world().get("props")


func builds() -> Node:
	return mp.world_sync.builds


func build_keys() -> Array:
	var out: Array = mp.world_sync._scan_builds().keys()
	out.sort()
	return out


# Into a fresh Day-0 game, or the save in `slot`: the host starts it, the guest joins once the host's log says `up`.
# Returns the seconds it took to load.
func enter(default_port: int, up := "ready", limit := 60.0, slot := 0) -> float:
	port = int(OS.get_environment("MP_PORT")) if OS.has_environment("MP_PORT") else default_port
	o = FileAccess.open(dir + "/" + log_name + "_" + role + ".txt", FileAccess.WRITE)
	if suite and mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD):
		return 0.0
	if DisplayServer.get_name() == "headless" and not OS.has_environment("MP_PICTURES"):
		ResourceLoader.add_resource_format_loader(NoPictures.new(), true)
	while get_tree().current_scene == null:
		await get_tree().process_frame
	await sleep(1.0)
	SaveManager.block_save = true
	var fps := Engine.max_fps
	Engine.max_fps = 0
	if role == "host":
		mp.host(port)
		await sleep(0.3)
		if slot > 0:
			SaveManager.begin_load(slot)
		else:
			SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", up, limit)
		mp.join("127.0.0.1", int(OS.get_environment("MP_JOIN")) if OS.has_environment("MP_JOIN") else port)
	var t := 0.0
	while t < limit and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.1)
		t += 0.1
		SaveManager.block_save = true
	Engine.max_fps = fps
	if mp.world_sync != null:
		# no Steam here to say the build number: do not wait 15 s for it
		mp.world_sync.belts_sync._sw_build_asked = Time.get_ticks_msec() - mp.world_sync.belts_sync.ST_BUILD_WAIT_MS
	return t
