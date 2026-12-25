extends Node
# Water pipes and buildings placed by both sides at once. Fresh Day-0 game, two copies over
# 127.0.0.1, power unmetered on both so only the water is looked at.
#  pipe guest: the host stands a well and a pulper, the guest runs the pipe onto the drum
#  pipe host:  the same the other way round
#  gone:       the guest takes its pipe away again, the drum's flange goes with it
#  tables:     the host's splitter route and power tag name are still there after that
#  race:       both sides place 40 poles, one every 50 ms, then compare the two lists
# Pass: after each pipe both sides show 1 tap and water=1.00, after "gone" 0 taps and water=0.00,
# and after the race both have all 80 poles.
# Out: MP_SYNC/pipe_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
const PORT := 7798
const RACE_N := 40


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/pipe_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func builds() -> Node:
	return mp.world_sync.builds


func well(i: int) -> Node:
	return builds().get("boreholes")[i]


func pulper(i: int) -> Node:
	return builds().get("pulpers")[i]


func lay_pipe(i: int) -> void:
	var p := pulper(i)
	var tap: Node3D = p.call("add_tap", Vector3(-0.55, 0.78, 0.4), Vector3.LEFT, true)
	builds().call("add_water_main", well(i).call("water_port"), tap.global_position)
	p.call("commit_tap", tap)


func state(tag: String) -> void:
	for i in builds().get("pulpers").size():
		var p := pulper(i)
		w("%s: pulper %d taps=%d water=%.2f blocked=%s well=%.2f l/s net=%d" % [tag, i, p.get("taps").size(),
			p.get("water"), p.get("water_blocked"), float(well(i).call("water_lps")) if i < builds().get("boreholes").size() else -1.0,
			builds().get("water").call("network_of", p)])


func tables(tag: String) -> void:
	var line := []
	for t in ["routes", "tags", "plugs", "groups"]:
		line.append("%s=%s" % [t, str(builds().get(t).call("to_dict")).left(70)])
	w("%s: tables %s" % [tag, " ".join(line)])


func race(x: float) -> void:
	for i in RACE_N:
		builds().call("add_power_pole", Vector3(x, 0, 60 + i * 3), 0.0)
		await sleep(0.05)


func count(tag: String) -> void:
	var a := 0
	var b := 0
	for p in builds().get("power_poles"):
		if absf((p as Node3D).global_position.x - 120) < 0.5:
			a += 1
		elif absf((p as Node3D).global_position.x - 150) < 0.5:
			b += 1
	w("%s: host poles %d, guest poles %d of %d" % [tag, a, b, RACE_N])


func _ready() -> void:
	role = OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/pipe_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(PORT)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "ready", 200.0)
		mp.join("127.0.0.1", PORT)
	var t := 0.0
	while t < 200.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
		SaveManager.block_save = true
	builds().get("grid").set("unmetered", true)
	w("ready after %ss" % t)
	if role == "host":
		await wait_for("guest", "ready", 200.0)
		while not mp.players.values().all(func(p): return p["state"] == "world"):
			await sleep(0.5)
		await sleep(3.0)
		for i in 2:
			builds().call("add_borehole", Vector3(60 + i * 20, 0, 60), 0.0)
			builds().call("add_pulper", Vector3(68 + i * 20, 0, 60), 0.0)
		builds().get("routes").call("add_route")
		builds().get("tags").call("rename", 1, "wells")
		await sleep(2.0)
		tables("before")
		w("placed")
		await wait_for("guest", "laid", 60.0)
		await sleep(4.0)
		state("pipe guest")
		tables("pipe guest")
		lay_pipe(1)
		w("laid")
		await sleep(4.0)
		state("pipe host")
		w("go remove")
		await wait_for("guest", "removed", 60.0)
		await sleep(4.0)
		state("gone")
		w("go race")
		await race(120)
		await sleep(6.0)
		count("race")
		w("end")
		await wait_for("guest", "end", 60.0)
	else:
		await wait_for("host", "placed", 90.0)
		await sleep(3.0)
		lay_pipe(0)
		w("laid")
		await sleep(4.0)
		state("pipe guest")
		tables("pipe guest")
		await wait_for("host", "laid", 60.0)
		await sleep(4.0)
		state("pipe host")
		await wait_for("host", "go remove", 60.0)
		for run in builds().get("water_mains").duplicate():
			if (run.a as Vector3).x < 75.0:
				mp.world_sync._demolish(run)
		w("removed")
		await sleep(4.0)
		state("gone")
		await wait_for("host", "go race", 60.0)
		await race(150)
		await sleep(6.0)
		count("race")
		w("end")
		await wait_for("host", "end", 60.0)
	await sleep(1.0)
	get_tree().quit()
