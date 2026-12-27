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


func w(s) -> void:
	o.store_line(str(s) if plain else "%d %s" % [Time.get_ticks_msec(), str(s)])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/" + log_name + "_" + who + ".txt").contains(word):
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
	get_tree().quit()


func items_of(kind: String) -> Array:
	return props().items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and String(it.item_id) == kind)


func world() -> Node:
	return mp.world_sync.world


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
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(port)
		await sleep(1.0)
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
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	return t
