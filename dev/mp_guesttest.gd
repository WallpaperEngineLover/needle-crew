extends "res://mods/needle_party/mp_itemflytest.gd"
# A farmer that falls, a guest's backup and a guest's settings. Fresh Day-0 game, two copies over 127.0.0.1,
# about 60 s. Out: MP_SYNC/fly_<role>.txt. Pass: the farmer is never more than 10 cm in the ground, the backup has
# the host's paid missions and gifts, and always_day and pause_in_menu are true in the file after leaving.
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT for two pairs side by side.
const AT := Vector3(13, 0, 5)

func _process(_d: float) -> void:
	pass

func in_file(k: String) -> Variant:
	var c := ConfigFile.new()
	c.load("user://settings.cfg")
	return c.get_value("yard", k, "-")

func _ready() -> void:
	if OS.get_environment("MP_SELFTEST") == "guest":
		Cfg.set("always_day", true)
		Cfg.set("pause_in_menu", true)
		Cfg.save_settings()
	await enter(7821, "@up;")
	await meet("up")
	await sleep(4.0)
	var pl: Node3D = mp.world_sync.world.get("player")
	await meet("fall")
	if role == "host":
		await sleep(1.0)
		for i in 5:
			pl.global_position += Vector3(0, 2.5, 0)
			pl.set("velocity", Vector3.ZERO)
			await sleep(2.0)
		w("host stands at y %.2f" % pl.global_position.y)
	else:
		var av: Node3D = mp.world_sync.avatars.get(1)
		var low := INF
		var below := 0
		var n := 0
		var t0 := Time.get_ticks_msec()
		var rest := av.global_position.y
		while Time.get_ticks_msec() - t0 < 12000:
			await get_tree().process_frame
			n += 1
			low = minf(low, av.global_position.y)
			if av.global_position.y < rest - 0.1:
				below += 1
		w("farmer: stands at y %.2f, lowest %.2f, more than 10 cm in the ground in %d of %d frames" % [rest, low, below, n])
	await meet("backup")
	if role == "host":
		w("missions: at %d, paid %d, gifts %d of %d" % [GameState.mission_index, GameState.missions_paid.size(), GameState.gifts_given.size(), MissionBook.count()])
	else:
		var path: String = mp.backup_world("test")
		var f := FileAccess.open(path, FileAccess.READ)
		var d: Dictionary = f.get_var(true)
		w("backup: mission %s, paid %d, gifts %d" % [d["state"].get("mission_index"), d["state"].get("missions_paid").size(), d["state"].get("gifts_given").size()])
	await meet("end")
	if role == "guest":
		w("synced: %s, needles %d" % [not mp.world_sync._sync_due, mp.world_sync._needles.size()])
		Cfg.save_settings()
		w("in session: file has always_day %s, pause_in_menu %s" % [in_file("always_day"), in_file("pause_in_menu")])
		mp.leave()
		await sleep(3.0)
		w("after leaving: file has always_day %s, pause_in_menu %s" % [in_file("always_day"), in_file("pause_in_menu")])
	get_tree().quit()
