extends Node
# Several tests one after another in one session: the game starts and loads its yard only once.
# MP_SUITE=pipe,line,line=splice: the tests by the middle of their names, after a "=" what they get as MP_PART.
# Each writes into a folder of its own in MP_SYNC. Only tests that extend mp_testlib.gd and stay in the session.
# Run as mods/needle_party/mp_selftest.gd with the tests, mp_testlib.gd and mp_haylib.gd beside it,
# MP_SELFTEST=host|guest and a separate APPDATA each. python3 dev/check_results.py <folder> says what passed.
var mp: Node

const LIMIT := 280.0


func _ready() -> void:
	var base := OS.get_environment("MP_SYNC")
	var role := OS.get_environment("MP_SELFTEST")
	var other := "guest" if role == "host" else "host"
	for name in OS.get_environment("MP_SUITE").split(","):
		var dir := base + "/" + name.replace("=", "_")
		DirAccess.make_dir_recursive_absolute(dir)
		OS.set_environment("MP_SYNC", dir)
		OS.set_environment("MP_PART", name.get_slice("=", 1) if name.contains("=") else "")
		var test: Node = load("res://mods/needle_party/mp_%stest.gd" % name.get_slice("=", 0)).new()
		test.mp = mp
		var t0 := Time.get_ticks_msec()
		add_child(test)
		while not test.ended and Time.get_ticks_msec() - t0 < LIMIT * 1000.0:
			await get_tree().create_timer(0.1).timeout
		var f := FileAccess.open(dir + "/over_%s.txt" % role, FileAccess.WRITE)
		f.store_line("%s after %.0f s" % ["over" if test.ended else "TIMEOUT", (Time.get_ticks_msec() - t0) / 1000.0])
		f.close()
		while not FileAccess.file_exists(dir + "/over_%s.txt" % other) and Time.get_ticks_msec() - t0 < LIMIT * 1200.0:
			await get_tree().create_timer(0.1).timeout
		test.queue_free()
	get_tree().quit()
