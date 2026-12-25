extends Node
# Crew achievements, two copies over 127.0.0.1, Steam replaced by the game's own
# Achievements test_mode with a fake API that keeps what was set.
#  1. the host's game unlocks PAINT, which its account has already: the guest gets it
#  2. the guest's game unlocks YEET: the host gets it
#  3. the guest turns crew achievements off, the host unlocks SPLAT: the guest must not get it
#  4. the host sends a name the game does not know: the guest drops it
# Out: MP_SYNC/ach_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var fake: FakeSteam
const PORT := 7799


class FakeSteam extends RefCounted:
	var got := {}
	var sets: Array = []

	func getAchievement(n: String) -> Dictionary:
		return {"ret": true, "achieved": got.has(n)}

	func setAchievement(n: String) -> bool:
		got[n] = true
		sets.append(n)
		return true

	func storeStats() -> bool:
		return true

	func requestCurrentStats() -> bool:
		return true


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func has_line(role: String, word: String) -> bool:
	return FileAccess.get_file_as_string(dir + "/ach_" + role + ".txt").contains(word)


func wait_for(role: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not has_line(role, word):
		await sleep(1.0)
		t += 1.0


func report(tag: String) -> void:
	await sleep(3.0)
	w("%s: set on steam=%s" % [tag, fake.sets])


func _ready() -> void:
	var role := OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/ach_" + role + ".txt", FileAccess.WRITE)
	var ach: Node = mp.achievements
	w("hooked=%s names=%d" % [ach != null, (mp._ach_names as Dictionary).size()])
	if ach == null:
		get_tree().quit()
		return
	fake = FakeSteam.new()
	ach.set("test_api", fake)
	ach.set("test_mode", true)
	mp.crew_achievements = true
	await sleep(6.0)
	SaveManager.block_save = true
	if role == "host":
		fake.got["PAINT"] = true
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await sleep(25.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 300.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(1.0)
		t += 1.0
		SaveManager.block_save = true
	w("ready after %ss" % t)
	if role == "host":
		while t < 400.0 and not (mp.players.size() > 1 and mp.players.values().all(func(p): return p["state"] == "world")):
			await sleep(1.0)
			t += 1.0
		w("guest in world after %ss" % t)
		await sleep(5.0)
		fake.sets.clear()
		ach.call("unlock", "PAINT")
		await report("host unlocked PAINT")
		await wait_for("guest", "after PAINT", 60.0)
		await wait_for("guest", "guest unlocked YEET", 60.0)
		await report("after YEET")
		await wait_for("guest", "crew off", 60.0)
		ach.call("unlock", "SPLAT")
		await report("host unlocked SPLAT")
		for id in mp.players:
			if int(id) != 1:
				mp._rx_unlock.rpc_id(int(id), "BOGUS", 1)
		w("bogus sent")
		await wait_for("guest", "end", 60.0)
	else:
		await wait_for("host", "host unlocked PAINT", 400.0)
		await report("after PAINT")
		fake.sets.clear()
		ach.call("unlock", "YEET")
		await report("guest unlocked YEET")
		mp.crew_achievements = false
		fake.sets.clear()
		w("crew off")
		await wait_for("host", "bogus sent", 60.0)
		await report("after SPLAT and BOGUS")
		w("end")
	await sleep(2.0)
	get_tree().quit()
