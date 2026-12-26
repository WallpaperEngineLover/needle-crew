extends Node
# RESYNC (F8). Fresh Day-0 game, two copies over 127.0.0.1, about 80 s; MP_PORT when two pairs run side by side.
#  one:   the host presses F8 once
#  many:  the host presses F8 five times, half a second apart
#  guest: the guest presses F8 three times, half a second apart
#  pile:  the host sends its world, and a newer one half a second later, as after a new pile:
#         only the newer one is played in, so 5 worlds in all
# With MP_PART=guard instead (~55 s):
#  held:     a bucket falls on the guest when a world begins to arrive: it hangs still, and falls on
#            nowhere: F8 on the host brings the guest a new yard that is not paused
#  stranger: the guest leaves and comes back without saying hello, asks for the world, throws a bucket
#            and builds a pole: the host sends nothing, has no more buckets or poles, and drops it
# Out: MP_SYNC/resync_<role>.txt. Pass: after every round the guest is IN_WORLD with 60 poles and the
# host lists it as "world"; no phase OFFLINE before "end".
# Run as mods/needle_party/mp_selftest.gd with MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
var role := ""
var other := ""
var worlds := 0
var last_sync: Node = null
var last_phase := -1
var t0 := 0
var port := 7796
const POLES := 60


func w(s) -> void:
	o.store_line("%7.2f %s" % [(Time.get_ticks_msec() - t0) / 1000.0, s])
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(who: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/resync_" + who + ".txt").contains(word):
		await sleep(0.25)
		t += 0.25
	if t >= limit:
		w("TIMEOUT waiting for %s: %s" % [who, word])


func meet(word: String) -> void:
	w("@" + word)
	await wait_for(other, "@" + word, 25.0)


func _process(_d: float) -> void:
	if o == null:
		return
	if int(mp.phase) != last_phase:
		last_phase = int(mp.phase)
		w("phase %s" % mp.Phase.keys()[last_phase])
	if mp.world_sync != last_sync:
		last_sync = mp.world_sync
		if last_sync != null:
			worlds += 1
			w("world %d" % worlds)


func press_f8() -> void:
	var e := InputEventKey.new()
	e.keycode = KEY_F8
	e.physical_keycode = KEY_F8
	e.pressed = true
	Input.parse_input_event(e)


func builds() -> Node:
	return mp.world_sync.builds


func report(tag: String) -> void:
	var poles := -1
	if mp.world_sync != null:
		poles = builds().get("power_poles").size()
	var states: Array = []
	for pid in mp.players:
		states.append("%d=%s" % [pid, mp.players[pid].get("state", "")])
	w("%s: phase %s, %d worlds so far, %d poles, players %s" % [tag, mp.Phase.keys()[int(mp.phase)], worlds, poles, ", ".join(states)])


func round_of(tag: String, who: String, presses: int) -> void:
	await meet(tag)
	if role == who:
		for i in presses:
			w("F8")
			press_f8()
			await sleep(0.5)
	elif tag == "pile" and role == "host":
		mp.resync_all()
		await sleep(0.5)
		mp.resync_all()
	await sleep(18.0 if tag == "pile" else 11.0)
	# two worlds in a row take longer than that on a busy PC
	var more := 0.0
	while more < 40.0 and (mp.phase == mp.Phase.LOADING or mp.players.values().any(func(p: Dictionary) -> bool: return str(p.get("state", "")) == "loading")):
		await sleep(0.5)
		more += 0.5
	if more > 0.0:
		await sleep(2.0)
	report(tag)


func buckets() -> Array:
	return mp.world_sync.world.get("props").items.filter(func(it): return is_instance_valid(it) and String(it.item_id) == "bucket")


func guard() -> void:
	await meet("held")
	if role == "guest":
		mp.world_sync.world.get("props").call("spawn", "bucket", Transform3D(Basis(), Vector3(30, 60, 30)), {"stored": 3})
		await sleep(0.5)
		mp._rx_world_begin(1, 1, 1, mp._world_in)
		await sleep(0.2)
		var y0: float = buckets()[0].global_position.y
		await sleep(1.0)
		w("held: paused %s, bucket fell %.2f m" % [get_tree().paused, y0 - buckets()[0].global_position.y])
	else:
		await wait_for(other, "held: paused", 20.0)
		press_f8()
	await sleep(11.0)
	report("held")
	w("held: paused %s, %d buckets" % [get_tree().paused, buckets().size() if mp.world_sync != null else -1])
	await meet("stranger")
	if role == "host":
		await wait_for(other, "sent as a stranger", 20.0)
		await sleep(3.0)
		report("stranger")
		w("stranger: %d buckets, peers %s" % [buckets().size(), mp.multiplayer.get_peers().size()])
		await sleep(13.0)
		w("stranger: later peers %s" % mp.multiplayer.get_peers().size())
		return
	mp.leave()
	await sleep(3.0)
	mp.multiplayer.connected_to_server.disconnect(mp._on_connected)
	mp.join("127.0.0.1", port)
	await sleep(1.5)
	w("linked %s" % mp.linked())
	mp._rx_request_world.rpc_id(1)
	mp._rx_client_ready.rpc_id(1, 0)
	mp._rx_prop_add.rpc_id(1, 987654321, "bucket", Transform3D(Basis(), Vector3(30, 3, 30)), {"stored": 1})
	mp._rx_builds.rpc_id(1, [{"type": "power_pole", "position": Vector3(-90, 0, -90), "yaw": 0.0, "paid": 0.0}], [])
	mp._rx_state_delta.rpc_id(1, 1, {"money": 5000.0})
	w("sent as a stranger")
	await sleep(16.0)


func _ready() -> void:
	t0 = Time.get_ticks_msec()
	role = OS.get_environment("MP_SELFTEST")
	other = "guest" if role == "host" else "host"
	dir = OS.get_environment("MP_SYNC")
	if OS.get_environment("MP_PORT") != "":
		port = int(OS.get_environment("MP_PORT"))
	o = FileAccess.open(dir + "/resync_" + role + ".txt", FileAccess.WRITE)
	await sleep(4.0)
	SaveManager.block_save = true
	if role == "host":
		mp.host(port)
		await sleep(1.0)
		SaveManager.begin_new_game(int(SaveManager.next_free_slot()), true, SaveManager.DEFAULT_MAP, "standard", false, false, false)
		Loading.enter_scene("res://scenes/main.tscn")
	else:
		await wait_for("host", "ready", 100.0)
		mp.join("127.0.0.1", port)
	var t := 0.0
	while t < 100.0 and not (mp.world_sync != null and (mp.is_host or mp.phase == mp.Phase.IN_WORLD)):
		await sleep(0.5)
		t += 0.5
	w("ready")
	await meet("in")
	if role == "host":
		for i in POLES:
			builds().call("add_power_pole", Vector3(-60 - (i % 10) * 3, 0, -20 - (i / 10) * 3), 0.0)
	await sleep(4.0)
	report("start")
	if OS.get_environment("MP_PART") == "guard":
		await guard()
	else:
		await round_of("one", "host", 1)
		await round_of("many", "host", 5)
		await round_of("guest", "guest", 3)
		await round_of("pile", "", 0)
	w("end")
	await wait_for(other, "end", 10.0)
	await sleep(0.5)
	get_tree().quit()
