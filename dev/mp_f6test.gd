extends Node
# May a guest's debug menu (F6) end the host's achievements? Two copies over 127.0.0.1.
#  1. setting off, the guest presses F6: no menu, the host's run stays clean
#  2. the guest sends the "cheated" message all the same: the host's run stays clean
#  3. the host allows it, the guest presses F6: run marked on both sides
# A game build without the DebugMenu class opens nothing; the test then marks the run the way
# the menu would (menu in build=false), so the host's side is still tested.
# Out: MP_SYNC/f6_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each.
var mp: Node
var o: FileAccess
var dir := ""
const PORT := 7799


func w(s) -> void:
	o.store_line(str(s))
	o.flush()


func sleep(s: float) -> void:
	await get_tree().create_timer(s, true, false, true).timeout


func wait_for(role: String, word: String, limit: float) -> void:
	var t := 0.0
	while t < limit and not FileAccess.get_file_as_string(dir + "/f6_" + role + ".txt").contains(word):
		await sleep(1.0)
		t += 1.0


func may() -> bool:
	return bool(mp.call("may_debug")) if mp.has_method("may_debug") else true


func _ready() -> void:
	var role := OS.get_environment("MP_SELFTEST")
	dir = OS.get_environment("MP_SYNC")
	o = FileAccess.open(dir + "/f6_" + role + ".txt", FileAccess.WRITE)
	w("version=%s fix=%s hooked=%s" % [mp.WIRE_VERSION, mp.has_method("may_debug"), mp.achievements != null])
	await sleep(6.0)
	SaveManager.block_save = true
	if role == "host":
		if mp.has_method("may_debug"):
			mp.guests_debug = false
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
		await sleep(5.0)
		w("start: host cheated=%s" % mp.run_cheated())
		await wait_for("guest", "step 1", 90.0)
		await sleep(3.0)
		w("after step 1: host cheated=%s" % mp.run_cheated())
		await wait_for("guest", "step 2", 60.0)
		await sleep(3.0)
		w("after step 2: host cheated=%s" % mp.run_cheated())
		if mp.has_method("may_debug"):
			mp.guests_debug = true
		await sleep(5.0)
		w("host allows F6")
		await wait_for("guest", "step 3", 60.0)
		await sleep(3.0)
		w("after step 3: host cheated=%s" % mp.run_cheated())
		w("end")
	else:
		await wait_for("host", "start:", 400.0)
		mp.ui._toggle_debug_menu()
		await sleep(1.0)
		var menu: bool = mp.ui._global_class("DebugMenu") != null
		w("step 1: menu in build=%s allowed=%s open=%s guest cheated=%s" % [menu, may(), mp.ui._debug_menu_open(), mp.run_cheated()])
		if mp.ui._debug_menu_open():
			mp.ui._toggle_debug_menu()
		await wait_for("host", "after step 1", 60.0)
		mp._rx_event.rpc_id(1, "cheated", {})
		w("step 2: message sent")
		await wait_for("host", "host allows F6", 60.0)
		mp.ui._toggle_debug_menu()
		await sleep(1.0)
		if not menu and may():
			mp.mark_run_cheated()
		w("step 3: allowed=%s open=%s guest cheated=%s" % [may(), mp.ui._debug_menu_open(), mp.run_cheated()])
		await wait_for("host", "end", 60.0)
	await sleep(2.0)
	get_tree().quit()
