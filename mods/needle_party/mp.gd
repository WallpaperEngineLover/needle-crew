# Find The Needle - Co-op mod, Luna and Lolfa edition (autoload "MPMod").
# Based on AleDev11's FindTheNeedle-Coop-Mod v0.19.5 and its contributors (MIT).
# Loaded from override.cfg. Owns the ENet session, the lobby flow, the world
# hand-off and every RPC. Per-world syncing lives in mp_world.gd.
extends Node

const VERSION := "1.0.12"  # NEEDLE CREW, based on NEEDLE PARTY 1.3.5; other versions are refused at the hello
# Raise whenever what travels between PCs changes, also between test builds of one version.
# Godot numbers a node's RPCs in name order: a new @rpc here must sort after _rx_kick, or an
# older guest's _rx_hello lands on another method and the version check never runs.
const PROTOCOL := 39
const WIRE_VERSION := "crew-" + VERSION + "p%d" % PROTOCOL
const CREDIT := "NEEDLE CREW, based on NEEDLE PARTY by Luna and Lolfa"
const MAX_PEERS := 8  # players in a session, host included (Steam counts the same way)
const WORLD_CHUNK := 60000
const SESSION_DIR := "user://mp_session"
const SETTINGS_PATH := "user://mp_settings.cfg"
const GAME_SCENE := "res://scenes/main.tscn"
const MENU_SCENE := "res://scenes/main_menu.tscn"

const COLORS := [
	Color(0.95, 0.35, 0.3), Color(0.3, 0.65, 0.98), Color(0.4, 0.85, 0.4),
	Color(0.98, 0.78, 0.25), Color(0.75, 0.45, 0.95), Color(0.3, 0.9, 0.85),
	Color(0.98, 0.55, 0.8), Color(0.9, 0.9, 0.9),
]

enum Phase { OFFLINE, HOSTING, CONNECTING, LOBBY, LOADING, IN_WORLD }

var base_dir := ""
var ui: Node = null
var world_sync: Node = null
var phase: int = Phase.OFFLINE
var is_host := false
var players := {}  # peer id -> {name, color, state}
var my_name := "Player"  # replaced by the Steam name or the saved one

var i18n: RefCounted = null  # mp_i18n.gd: UI strings in the game's language
var steam: Node = null  # mp_steam.gd: Steam relay transport (no port forwarding)
var over_steam := false  # is the current session running through Steam?
var trace: Node = null  # mp_trace.gd: what came in last, for crash reports
var career: Node = null

var _last_scene: Node = null
var _world_rx := {}
var _mp_world_load := false  # client is loading a world sent by the host
var _host_game: Variant = null  # the host's game version: {"build", "text"}
var _world_watch: Node = null
var _steam_hosting := false  # waiting for our own lobby to be created
var _steam_joining := false  # we asked to join someone else (Steam also
# reports lobby_joined to the creator, which is not a join we should act on)


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if get_tree().node_added.is_connected(_on_node_added):
		get_tree().node_added.disconnect(_on_node_added)
	base_dir = get_script().resource_path.get_base_dir()
	trace = _add("mp_trace.gd", "MPTrace")
	trace.start(VERSION)
	i18n = load(base_dir + "/mp_i18n.gd").new()
	_load_settings()
	_take_own_settings()
	_load_cheats()
	_mp_guard_online_services()
	ui = _add("mp_ui.gd")
	belt_draw = _belt_module("mp_belt_draw.gd", "MPBeltDraw")
	belt_show = _belt_module("mp_belt_show.gd", "MPBeltShow")
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)
	steam = load(base_dir + "/mp_steam.gd").new()
	steam.name = "MPSteam"
	add_child(steam)
	steam.lobby_created.connect(_on_steam_lobby_created)
	steam.lobby_joined.connect(_on_steam_lobby_joined)
	steam.join_requested.connect(_on_steam_join_requested)
	steam.invite_received.connect(_on_invite_received)
	_start_steam.call_deferred()
	if OS.get_environment("MP_SELFTEST") != "":
		# dev only, not shipped: local copies host and join, then compare
		_add_dev("mp_selftest.gd")
	# test builds only, not shipped: a test tool can drive this game
	if FileAccess.file_exists(base_dir + "/ctl.cfg"):
		_add_dev("mp_control.gd", "MPControl")
	# test builds only, not shipped
	reporter = _add_dev("mp_report.gd")
	updater = _add("mp_update.gd")
	career = _add("mp_career.gd", "MPCareer")
	if OS.get_environment("MP_PROBE") != "":
		# dev only, not shipped: dump the game's script API for a new game build
		_add_dev("mp_probe.gd")
	# all of them now: after UPDATE NOW the folder has the next version's, and the two do not fit together
	for f in ["mp_world.gd", "mp_avatar.gd", "mp_i18n.gd", "mp_props.gd", "mp_belts.gd", "mp_belt_replay.gd",
			"mp_machines.gd", "mp_strands.gd", "mp_contracts.gd", "mp_trace.gd", "mp_boards.gd", "mp_tables.gd", "mp_hose.gd", "mp_rigs.gd", "mp_sounds.gd", "mp_doors.gd", "mp_yard.gd"]:
		var s: Script = load(base_dir + "/" + f)
		if s == null or not s.can_instantiate():
			push_error("[MPMod] %s failed to compile" % f)
	print("[MPMod] v%s (%s) loaded from %s" % [VERSION, CREDIT, base_dir])
	_warn_other_mods.call_deferred()
	_check_for_update.call_deferred()


func _add(file: String, node_name := "") -> Node:
	var n: Node = load(base_dir + "/" + file).new()
	n.mp = self
	if node_name != "":
		n.name = node_name
	add_child(n)
	return n


func _add_dev(file: String, node_name := "") -> Node:
	return _add(file, node_name) if FileAccess.file_exists(base_dir + "/" + file) else null


# ---------------------------------------------------------------- update check
# At the start, and again from remind_update. Nothing is installed before a click on UPDATE NOW.
const RELEASES_API := "https://api.github.com/repos/Xerionty/needle-crew/releases/latest"
const RELEASES_PAGE := "https://github.com/Xerionty/needle-crew/releases/latest"
var latest_version := ""   # set when a newer release exists
var latest_zip := ""       # its download, for the UPDATE NOW button
var latest_digest := ""
var updater: Node = null


func _check_for_update() -> void:
	_update_looked_ms = Time.get_ticks_msec()
	var http := HTTPRequest.new()
	http.timeout = 10.0
	add_child(http)
	http.request_completed.connect(func(result: int, code: int, _h: PackedStringArray, body: PackedByteArray) -> void:
		http.queue_free()
		if result != HTTPRequest.RESULT_SUCCESS or code != 200:
			return
		var data: Variant = JSON.parse_string(body.get_string_from_utf8())
		if not (data is Dictionary):
			return
		var tag := str(data.get("tag_name", "")).trim_prefix("v")
		if _newer(tag, VERSION):
			latest_version = tag
			var assets: Variant = data.get("assets")
			if assets is Array:
				for a in assets:
					if a is Dictionary and str(a.get("name", "")) == "NeedleCrew-%s.zip" % tag:
						latest_zip = str(a.get("browser_download_url", ""))
						latest_digest = str(a.get("digest", ""))
			print("[MPMod] update available: %s (this is %s)" % [tag, VERSION])
			# shown now if the menu or the world is up; still loading: when the menu comes
			var cs := get_tree().current_scene
			if is_menu(cs) or is_world(cs):
				remind_update(true)
			ui.refresh())
	http.request(RELEASES_API, ["User-Agent: NeedleCrew-mod", "Accept: application/vnd.github+json"])


# Says that a newer version is out: when it is found, back in the main menu (at most once every
# UPDATE_REMIND_S), and always (force) on hosting, joining or being turned away. While none is
# known it asks GitHub again instead, no more often than that either.
const UPDATE_REMIND_S := 600.0
var _update_looked_ms := 0
var _update_reminded_ms := -1

func remind_update(force := false) -> void:
	var now := Time.get_ticks_msec()
	if latest_version == "":
		if now - _update_looked_ms > UPDATE_REMIND_S * 1000.0:
			_check_for_update()
		return
	if updater == null or not updater.state in [updater.State.IDLE, updater.State.DONE]:
		return
	if not force and _update_reminded_ms >= 0 and now - _update_reminded_ms < UPDATE_REMIND_S * 1000.0:
		return
	_update_reminded_ms = now
	if updater.state == updater.State.DONE:
		ui.notify(t("update_restart") % latest_version)
	else:
		ui.notify(t("update_note") % [latest_version, VERSION], ui.COL_GOOD)


# "crew-1.0.3p13" -> "1.0.3": the version a player can read (anything else as it came)
static func plain_version(wire: String) -> String:
	var v := wire.trim_prefix("crew-")
	var p := v.find("p")
	return v.substr(0, p) if p > 0 else v


# A version from the network, fit for the screen: only digits and points.
static func _shown_version(ver: String) -> String:
	var v := plain_version(ver).substr(0, 12)
	for c in v:
		if not "0123456789.".contains(c):
			return "?"
	return v if v != "" else "?"


# What the guest reads: who of the two has to update ("" for equal versions).
func _who_updates(host_ver: String, guest_ver: String) -> String:
	if _newer(host_ver, guest_ver):
		return t("version_guest_old") % [host_ver, guest_ver]
	if _newer(guest_ver, host_ver):
		return t("version_host_old") % [host_ver, guest_ver]
	return ""


func _version_text(guest_ver: String) -> String:
	var theirs := _shown_version(guest_ver)
	var text := _who_updates(VERSION, theirs) if theirs != "?" else ""
	return text if text != "" else t("version_mismatch") % [WIRE_VERSION, guest_ver.substr(0, 16)]


# The host's reason comes in its own language. When it names our version and one other, say it in ours.
func _reason_text(reason: String) -> String:
	var ours := false
	var others := {}
	for m in RegEx.create_from_string("[0-9]+(\\.[0-9]+)+").search_all(reason):
		if m.get_string() == VERSION:
			ours = true
		else:
			others[m.get_string()] = true
	if not ours or others.size() != 1:
		return reason
	var text := _who_updates(others.keys()[0], VERSION)
	return text if text != "" else reason


# "1.10.0" is newer than "1.9.2"; anything not a plain number counts as 0
static func _newer(a: String, b: String) -> bool:
	var pa := a.split(".")
	var pb := b.split(".")
	for i in maxi(pa.size(), pb.size()):
		var x := int(pa[i]) if i < pa.size() and pa[i].is_valid_int() else 0
		var y := int(pb[i]) if i < pb.size() and pb[i].is_valid_int() else 0
		if x != y:
			return x > y
	return false


func open_update_page() -> void:
	OS.shell_open(RELEASES_PAGE)


# The update button, by what the update is doing.
func update_text() -> String:
	match updater.state:
		updater.State.DOWNLOADING:
			return t_or("update_busy", "DOWNLOADING THE UPDATE...")
		updater.State.DONE:
			return t_or("update_done", "UPDATED TO v%s  -  click to close the game, then start it again") % latest_version
		updater.State.FAILED:
			return t_or("update_failed", "UPDATE FAILED  -  click to open the download page")
	if active():
		return t_or("update_leave", "UPDATE v%s: leave the session first") % latest_version
	return t_or("update_now", "UPDATE NOW: v%s") % latest_version


func update_blocked() -> bool:
	return updater.state == updater.State.DOWNLOADING or (updater.state == updater.State.IDLE and active())


func update_click() -> void:
	match updater.state:
		updater.State.DONE:
			if _may_leave_yard():
				get_tree().quit()
		updater.State.FAILED:
			open_update_page()
		updater.State.IDLE:
			if latest_zip == "":
				open_update_page()
			else:
				updater.start(latest_zip, latest_version, latest_digest)


# Two multiplayer mods in one game fight over the same peer and RPC paths. The installer removes
# old ones; this catches a copy somebody put back into override.cfg by hand.
func _warn_other_mods() -> void:
	var others: Array = []
	for p in ProjectSettings.get_property_list():
		var key: String = p["name"]
		if not key.begins_with("autoload/"):
			continue
		var path := str(ProjectSettings.get_setting(key)).trim_prefix("*")
		var mp_like := key == "autoload/MPMod" or RegEx.create_from_string("(?i)(^|[^a-z])(multi(player)?|co-?op|mp)([^a-z]|$)|(?-i)(Multi[pP]layer|Co-?[oO]p)([^a-z]|$)").search(path) != null
		if mp_like and (path.begins_with("res://mods/") or path.begins_with("mods/")):
			if not path.trim_prefix("res://").begins_with(base_dir.trim_prefix("res://")):
				others.append("%s (%s)" % [key.trim_prefix("autoload/"), path])
	if not others.is_empty():
		push_warning("[MPMod] other mods are loaded too: %s" % ", ".join(others))
		ui.notify(t("other_mods") % ", ".join(others))


# One line in the trace for a message that just arrived: which one, from whom
# and, for the big ones, how many bytes or entries.
func _trace(what: String, size: int = -1) -> void:
	trace.rx(what, multiplayer.get_remote_sender_id(), size)


# Stopwatch: each sync part times its own frame and calls this. What takes longer than PERF_SLOW_US
# is a visible stutter and goes into mp_trace.log by name, at most twice a second per part.
const PERF_SLOW_US := 4000
var _perf_last := {}
var perf_sum: Variant = null  # a test tool puts a Dictionary here: every reading added up, per name
var reporter: Node = null     # mp_report.gd in a test build

func perf(what: String, usec: int) -> void:
	if perf_sum != null:
		perf_sum[what] = int(perf_sum.get(what, 0)) + usec
	if usec < PERF_SLOW_US:
		return
	var now := Time.get_ticks_msec()
	if now - int(_perf_last.get(what, -10000)) < 500:
		return
	_perf_last[what] = now
	trace.note("slow %s %.1f ms" % [what, usec / 1000.0])


# UI string in whatever language the game is set to.
func t(key: String) -> String:
	return i18n.t(key)


func _process(delta: float) -> void:
	_seed_seen = int(GameState.run_seed)
	var loads := _loading_screen()
	if loads and not _screen_was and not _mp_world_load:
		_load_began = Time.get_ticks_msec()   # a yard of our own, before its scene is there
	var cs := get_tree().current_scene
	# (the same screen is up on the way back to the title: that one is no yard)
	_from_menu = loads and (_from_menu or (not _screen_was and is_menu(cs)))
	if _screen_was and not loads and is_host:
		ui.refresh()
	_screen_was = loads
	if cs != _last_scene:
		_last_scene = cs
		_clear_dead_belts()
		_on_scene_changed(cs)
	_say_host_loads()
	# the world left the tree before the game named a new scene: we run before our children
	if world_sync != null and (not is_instance_valid(world_sync.world) or not world_sync.world.is_inside_tree()):
		_stop_world_sync()
	if not _next_world.is_empty() and not _loading_world() and not in_ending():
		var next := _next_world
		_next_world = {}
		_enter_mp_world(next)
	# a newer world is on its way: this one is out of date and is never played in
	if is_instance_valid(_world_watch) and world_sync == null and _bail_after_load:
		if bool(_world_watch.get("_built")):
			_world_watch = null
			_to_menu()
	elif is_instance_valid(_world_watch) and world_sync == null and _world_watch != _left_alone \
	and _next_world.is_empty() and not (_mp_world_load and not _world_rx.is_empty()):
		if bool(_world_watch.get("_built")):
			_start_world_sync(_world_watch)
	if _to_menu_after_show and not in_ending():
		_to_menu_after_show = false
		if active() and not is_host and phase == Phase.IN_WORLD and str(players.get(1, {}).get("state", "")) != "world":
			_host_left_yard()
	_keep_yard_running()
	_public_tick(delta)
	_ping_tick(delta)
	_rules_tick(delta)
	_backup_tick(delta)


# The game's "pause in menu" option would stop the yard for everybody (host) or for this guest. In a
# session it is held off, also when somebody turns it on meanwhile. The player's own value comes back
# after the session, and ours never stays in settings.cfg.
var _pause_saved: Variant = null
var _pause_menu: Node = null
var _pause_look_at := 0

func _keep_yard_running() -> void:
	if _yard_held:
		return
	var cfg := get_node_or_null("/root/Cfg")
	var want := active() and in_world()
	if cfg != null and "pause_in_menu" in cfg:
		if want:
			if bool(cfg.get("pause_in_menu")):
				_pause_saved = true
				_note_own_settings()
				cfg.set("pause_in_menu", false)
				_tell_pause_setting(cfg, false)
			elif _pause_saved == null:
				_pause_saved = false
		elif _pause_saved != null:
			if _pause_saved:
				cfg.set("pause_in_menu", true)
				_tell_pause_setting(cfg, true)
				_write_settings(cfg)
			_pause_saved = null
			_note_own_settings()
	# safety net: the menu paused the tree anyway
	if want and get_tree().paused and not (world_sync != null and world_sync.stands_still()):
		var now := Time.get_ticks_msec()
		if not is_instance_valid(_pause_menu) and now >= _pause_look_at:
			_pause_look_at = now + 1000
			_pause_menu = find_by_script(get_tree().current_scene, "pause_menu.gd")
		if is_instance_valid(_pause_menu) and _pause_menu.has_method("is_open") and bool(_pause_menu.call("is_open")):
			get_tree().paused = false


# The game writes its whole settings file at many small moments (the first building of a kind, a hint
# seen), in a session too, and then our values are in it. So once more with the player's own.
# The game writes its settings during a session as well, with the host's rules in them. After a crash nobody would know the
# player's own any more, so they are noted for as long as others are in force.
const OWN_SETTINGS := "user://needle_crew_own_settings.cfg"

func _note_own_settings() -> void:
	var own := _rules_saved.duplicate()
	if _pause_saved == true:
		own["pause_in_menu"] = true
	if own.is_empty():
		if FileAccess.file_exists(OWN_SETTINGS):
			DirAccess.remove_absolute(OWN_SETTINGS)
		return
	var c := ConfigFile.new()
	for k in own:
		c.set_value("own", k, own[k])
	save_cfg(c, OWN_SETTINGS)


func _take_own_settings() -> void:
	var c := ConfigFile.new()
	var cfg := get_node_or_null("/root/Cfg")
	if cfg == null or not FileAccess.file_exists(OWN_SETTINGS):
		return
	if load_cfg(c, OWN_SETTINGS) and c.has_section("own"):
		trace.note("the last session did not end by itself: the player's own settings are put back")
		for k in c.get_section_keys("own"):
			if k in cfg and cfg.get(k) != c.get_value("own", k):
				cfg.set(k, c.get_value("own", k))
				_rule_changed(cfg, k)
		_write_settings(cfg)
	DirAccess.remove_absolute(OWN_SETTINGS)


func _write_settings(cfg: Node) -> void:
	if cfg.has_method("save_settings"):
		cfg.call("save_settings")


# The belt drawers name game classes. When a game update breaks one, only that drawer stays off.
func _belt_module(file: String, node_name: String) -> Node:
	var sc: Script = load(base_dir + "/" + file)
	if sc == null or not sc.can_instantiate():
		trace.note("%s did not load on this game build: off" % file)
		return null
	return _add(file, node_name)


# The pause menu of a world that is going away still listens and fails outside the tree, so
# listeners out there are disconnected during the signal and put back with their flags.
func _tell_pause_setting(cfg: Node, on: bool) -> void:
	if not cfg.has_signal("pause_in_menu_changed"):
		return
	var away: Array = []
	for c in cfg.get_signal_connection_list("pause_in_menu_changed"):
		var cb: Callable = c["callable"]
		var o: Variant = cb.get_object() if cb.is_valid() else null
		if o is Node and not o.is_inside_tree():
			away.append([cb, c["flags"]])
	for e in away:
		cfg.disconnect("pause_in_menu_changed", e[0])
	cfg.emit_signal("pause_in_menu_changed", on)
	for e in away:
		if e[0].is_valid() and not cfg.is_connected("pause_in_menu_changed", e[0]):
			cfg.connect("pause_in_menu_changed", e[0], e[1])


func find_by_script(n: Node, file: String, levels := 64) -> Node:
	if n == null or levels < 0:
		return null
	var s: Script = n.get_script()
	if s != null and s.resource_path.ends_with(file):
		return n
	for c in n.get_children():
		var hit := find_by_script(c, file, levels - 1)
		if hit != null:
			return hit
	return null


func near_any(at: Vector3, spots: Array, reach: float) -> bool:
	for s in spots:
		if at.distance_squared_to(s) < reach * reach:
			return true
	return false


# Of these methods (name -> number of arguments) and properties, the ones this object lacks or has changed, by name.
func missing_in(obj: Object, methods: Dictionary, props: Array) -> Array:
	var have := {}
	for m in obj.get_method_list():
		if m is Dictionary and m.has("name"):
			var args: Variant = m.get("args")
			have[String(m["name"])] = (args as Array).size() if args is Array else -1
	var miss: Array = []
	for name in methods:
		if not have.has(name):
			miss.append(String(name))
		elif int(have[name]) != int(methods[name]):
			miss.append("%s(%d args, want %d)" % [name, int(have[name]), int(methods[name])])
	for p in props:
		if not (p in obj):
			miss.append(p)
	return miss


# ---------------------------------------------------------------- scenes

func is_world(n: Node) -> bool:
	# exported scripts may be remapped to .gdc, so recognise the world by its members
	return n != null and "_built" in n and "field" in n and "builds" in n


func is_menu(n: Node) -> bool:
	return n != null and (n.scene_file_path == MENU_SCENE or n.has_method("_on_multiplayer"))


var _bail_after_load := false


# A world that is loading or held stands still, and the menu cannot wake itself.
func _to_menu() -> void:
	_sent_to_menu = true
	get_tree().paused = false
	_sound_on()
	get_tree().change_scene_to_file(MENU_SCENE)


var _sent_to_menu := false   # by us, not by the player

# The game's menu and a new load of hay silence the yard, and the next one would stay silent.
func _sound_on() -> void:
	if Audio.has_method("set_world_paused"):
		Audio.set_world_paused(false)


# The game's own repair of that list, should anything freed be on it all the same.
func _clear_dead_belts() -> void:
	var belts: Variant = _game_class("BeltPath")   # by name: without it this script would not load, and no update either
	if belts == null or not "_awake" in belts or not belts.has_method("_mend_awake_mirror"):
		return
	if belts._awake.any(func(p: Variant) -> bool: return not is_instance_valid(p)):
		trace.note("belts of a yard that is gone were still on the game's list")
		factory_join()
		belts._mend_awake_mirror()


func _on_scene_changed(cs: Node) -> void:
	_stop_world_sync()
	_stay_last.call_deferred()
	_watch_the_end.call_deferred()
	_world_watch = null
	if _bail_after_load and is_world(cs):
		_to_menu.call_deferred()
		return
	if is_menu(cs):
		var sent := _sent_to_menu
		_sent_to_menu = false
		if _bail_after_load:
			_bail_after_load = false
			SaveManager.block_save = false
			_leave_session_slot()
			release_profile()
		ui.hook_menu(cs)
		if not active():
			remind_update.call_deferred()
		elif is_host:
			# clients drop back to the lobby and get the world again when we return
			_guests_to_lobby()
			_broadcast_host_in_world(false)
		elif phase == Phase.IN_WORLD or (phase == Phase.LOADING and not _own_yard and not sent and not _began_in_show):
			# client walked back to the title: that ends its session, also while the world comes in anew
			leave(t("left_game"))
		elif phase == Phase.LOADING and _began_in_show:   # until it is here the menu has our own saves
			SaveManager.block_save = false
			SaveManager.use_player_saves()
			restore_rules()
			release_profile()
	elif is_world(cs):
		_world_watch = cs
		if not _mp_world_load:
			_load_began = Time.get_ticks_msec()
			_own_yard = not _is_hosts_copy()
		# a different world from a world (a load, a new pile): guests need it too
		if active() and is_host:
			_guests_to_lobby()


func _guests_to_lobby() -> void:
	for pid in players:
		if pid != 1:
			players[pid]["state"] = "lobby"


var _own_yard := false   # the loaded world is the player's own, not a copy of the host's

# Joining takes the player out of their own yard, also when the host turns them away. Every way out of
# a yard saves it. False: the game could not write it.
func _save_own_yard() -> bool:
	var w := get_tree().current_scene
	if not _own_yard or not is_world(w) or not bool(w.get("_built")) or not w.has_method("save_now") \
	or SaveManager.block_save or bool(w.get("block_save")):
		return true
	var intro: Variant = w.get("intro")
	if is_instance_valid(intro) and intro.has_method("is_running") and bool(intro.is_running()):
		return true   # a yard just begun: nothing to lose, and the game does not save it yet
	return bool(w.save_now())


func _leave_own_yard_alone() -> void:
	if is_world(get_tree().current_scene):
		_stop_world_sync()
		_left_alone = get_tree().current_scene
		_own_yard = not _bail_after_load   # one that still loads has had no sync yet to say so


func _may_leave_yard(quiet := false) -> bool:
	# (a new pile on its way in: the game saved right before it)
	if _save_own_yard() or str(get_tree().current_scene.get("save_refused")) == "not_ready":
		return true
	trace.note("own yard could not be saved: not leaving it")
	if not quiet:
		ui.notify(t_or("yard_not_saved", "Your own yard could not be saved, so it stays open. Is the disk full?"))
	return false


var _left_alone: Node = null   # guest: a world that is not the host's, nothing of the session touches it

# A guest in the host's world who presses QUICK LOAD gets the copy of it as it was when they came in.
func _is_hosts_copy() -> bool:
	return SaveManager.save_dir() == SESSION_DIR


func _start_world_sync(world: Node) -> void:
	_own_yard = not _mp_world_load and not _is_hosts_copy()
	if active() and not is_host and not _mp_world_load:
		_left_alone = world
		if not _own_yard:
			SaveManager.block_save = true
		if phase == Phase.IN_WORLD and not _own_yard:
			if str(players.get(1, {}).get("state", "")) != "world":
				_host_left_yard()   # meanwhile
				return
			trace.note("an old copy of the world was loaded: asking the host for it anew")
			_rx_request_world.rpc_id(1)
		return
	_left_alone = null
	trace.note("world sync starts (%s, %s)" % ["host" if is_host else "guest", "steam" if over_steam else "ip"])
	world_sync = load(base_dir + "/mp_world.gd").new()
	world_sync.name = "MPWorld"
	world_sync.mp = self
	world_sync.world = world
	add_child(world_sync)
	if not active():
		return
	if is_host:
		_broadcast_host_in_world(true)
		for pid in players.keys():
			if pid != 1 and not in_yard(pid):
				send_world(pid)
	elif _mp_world_load:
		_mp_world_load = false
		phase = Phase.IN_WORLD
		world_sync.place_at_spawn()
		ui.notify(t("connected_yard"))
		_check_game()
		_rx_client_ready.rpc_id(1, _world_in)
		_wait_less(1, Time.get_ticks_msec() - _load_began)


# Our frame comes after the yard's.
func _stay_last() -> void:
	var root := get_tree().root
	if get_parent() == root and get_index() != root.get_child_count() - 1:
		root.move_child(self, root.get_child_count() - 1)


# On the way out of the game the node added last goes first, wherever it stands: this one goes before the yard, so that
# our changes in it (straw copies, stopped machines, frozen puppets) are undone while it is still whole. And its belts
# spill their loads as they leave: sent on, those would be sold a second time at the host.
var _end_watch: Node = null

func _watch_the_end() -> void:
	if is_instance_valid(_end_watch):
		_end_watch.tree_exiting.disconnect(_stop_world_sync)
		_end_watch.queue_free()
	_end_watch = Node.new()
	_end_watch.name = "MPEndWatch"
	_end_watch.tree_exiting.connect(_stop_world_sync)
	get_tree().root.add_child(_end_watch)


func _exit_tree() -> void:
	_stop_world_sync()
	# or the others wait for us until the connection times out
	if active():
		multiplayer.multiplayer_peer.close()
		if steam_ready():
			steam.leave_lobby()
	var cfg := get_node_or_null("/root/Cfg")
	if cfg != null and _pause_saved:
		cfg.set("pause_in_menu", true)
		_pause_saved = null
		_write_settings(cfg)
	restore_rules()
	release_profile()


func _stop_world_sync() -> void:
	ui.drop_debug_menu()
	if world_sync != null:
		world_sync.shutdown()
		# queue_free waits for the end of the frame, and its children would still run this
		# frame on a world that may already have left the tree
		world_sync.process_mode = Node.PROCESS_MODE_DISABLED
		world_sync.queue_free()
		world_sync = null


func in_world() -> bool:
	return world_sync != null


func active() -> bool:
	return phase != Phase.OFFLINE


# Connected right now. active() is also true while a link is being made or has just dropped, and
# an RPC then raises an error.
func linked() -> bool:
	var p := multiplayer.multiplayer_peer
	return p != null and not (p is OfflineMultiplayerPeer) \
		and p.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


var _classes := {}   # name -> Script, null when this game build has none

func _game_class(cls: String) -> Script:
	if not _classes.has(cls):
		_classes[cls] = null
		for c in ProjectSettings.get_global_class_list():
			if String(c.get("class", "")) == cls:
				_classes[cls] = load(String(c.get("path", ""))) as Script
				break
	return _classes[cls]


# Newer game builds run the factory step on a thread. Call this before every change to belt rows or
# core machines, or it collides with a running step. Does nothing where the game has no factory clock.
var _factory_clock: Variant = null  # false: this game has none

func factory_join() -> void:
	if _factory_clock == null:
		var sc := _game_class("FactoryClock")
		_factory_clock = sc if sc != null and sc.has_script_method("join_now") else false
		trace.note("factory join: %s" % ("found" if _factory_clock is Script else "NOT FOUND, nothing waits for the factory step"))
	if _factory_clock is Script:
		_factory_clock.call("join_now")


# A guest's RPC to the host, only over a real link: with the offline peer, id 1 is this PC itself.
var _to_host_note_at := -100000

func to_host(method: StringName, args: Array = []) -> void:
	if not is_host and linked():
		callv("rpc_id", [1, method] + args)
		return
	var now := Time.get_ticks_msec()
	if now - _to_host_note_at >= 5000:
		_to_host_note_at = now
		trace.note("word to the host not sent (%s): %s" % ["we are the host" if is_host else "no link", method])


# ---------------------------------------------------------------- Steam session
# Steam's relay does the NAT work: both players connect out to Steam, so
# nobody opens a port and friends join from the Steam friends list.

func _start_steam() -> void:
	var res: Dictionary = steam.setup(base_dir)
	print("[MPMod] steam: ", res["status"])
	if not res["ok"]:
		if _custom_name == "":
			my_name = default_name()
		ui.refresh()
		return
	if _custom_name == "":
		my_name = steam.persona.substr(0, 24)
	ui.refresh()
	# launched by accepting an invite while the game was closed
	var lobby: int = steam.lobby_from_command_line()
	if lobby != 0:
		join_steam(lobby)


func steam_ready() -> bool:
	return steam != null and steam.available


func host_steam() -> bool:
	if not steam_ready():
		ui.notify(t("steam_unavailable_long"))
		return false
	if active():
		leave()
	_steam_hosting = true
	_steam_joining = false
	steam.public_info = _next_public
	_next_public = {}
	remind_update(true)
	ui.notify(t("steam_creating"))
	steam.host_lobby(MAX_PEERS)
	return true


# A public server: in the list for everyone on this mod.
var _next_public := {}
var _public_t := 0.0
const PUBLIC_TICK := 30.0

func host_public(server_name: String) -> bool:
	var shown := server_name.strip_edges().substr(0, 32)
	_next_public = {"np": "1", "np_ver": VERSION, "np_name": shown if shown != "" else t_or("server_default", "NEEDLE CREW server")}
	return host_steam()


func _public_tick(delta: float) -> void:
	_public_t += delta
	if _public_t < PUBLIC_TICK:
		return
	_public_t = 0.0
	if not is_host or not over_steam or steam.public_info.is_empty():
		return
	var buildings := 0
	var machines := 0
	if world_sync != null:
		buildings = world_sync._bkeys.size()
		var clock: Node = world_sync._factory_clock()
		if clock != null and clock.has_method("machine_census"):
			var census: Variant = clock.call("machine_census")
			if census is Array and not census.is_empty():
				machines = int(census[0])
	steam.set_lobby_data("np_b", str(buildings))
	steam.set_lobby_data("np_w", "1" if world_sync != null else "0")
	steam.set_lobby_data("np_m", str(machines))


func join_steam(lobby_id: int) -> bool:
	if not steam_ready():
		ui.notify(t("steam_unavailable"))
		return false
	if lobby_id == steam.lobby_id and active():
		return true
	if not _may_leave_yard():
		return false
	if active():
		leave()
	remind_update(true)
	ui.notify(t("steam_entering"))
	_steam_joining = true
	_steam_hosting = false
	phase = Phase.CONNECTING
	_leave_own_yard_alone()
	steam.join_lobby(lobby_id)
	ui.refresh()
	_give_up_joining()
	return true


# A join that never gets through (a server gone, Steam unable to connect) gives up after JOIN_LIMIT_S.
const JOIN_LIMIT_S := 20.0
var _join_try := 0


func _give_up_joining() -> void:
	_join_try += 1
	var attempt := _join_try
	await get_tree().create_timer(JOIN_LIMIT_S).timeout
	if attempt == _join_try and phase == Phase.CONNECTING:
		trace.note("join gave up after %d s" % int(JOIN_LIMIT_S))
		leave(t("join_timeout"))


func invite_friends() -> void:
	if steam_ready() and steam.lobby_id != 0:
		steam.invite_overlay()
	else:
		ui.notify(t("create_first"))


func _on_steam_lobby_created(ok: bool, id: int) -> void:
	if not _steam_hosting:
		return
	_steam_hosting = false
	if not ok:
		ui.notify(t("steam_create_failed"))
		return
	var peer: MultiplayerPeer = steam.make_peer()
	if peer == null:
		steam.leave_lobby()   # or it stays in everybody's list with nobody behind it
		ui.notify(t("steam_peer_failed"))
		return
	var err: Variant = peer.call("host_with_lobby", id)
	if err is int and err != OK:
		steam.leave_lobby()
		ui.notify(t("peer_failed") % err)
		return
	multiplayer.multiplayer_peer = peer
	over_steam = true
	# who hosts, for a guest that Steam will not let into the lobby (see _join_host_directly)
	steam.set_lobby_data("np_host", str(steam.steam_id))
	_become_host()
	ui.notify(t("game_created"))


func _on_steam_lobby_joined(ok: bool, id: int, reason: String) -> void:
	if not _steam_joining:
		return  # Steam tells the creator it "joined" its own lobby; ignore that
	_steam_joining = false
	if not ok:
		# Steam sometimes says "does not exist" (code 2) for a lobby that is there. The lobby is
		# only the meeting point, the host takes any connection over the relay: go straight there.
		if reason == "code 2" and await _join_host_directly(id):
			return
		# code 2: it does not exist any more, an old invite from before the host restarted
		leave(t("steam_join_gone") if reason == "code 2" else t("steam_join_failed") % reason)
		return
	var peer: MultiplayerPeer = steam.make_peer()
	if peer == null:
		leave(t("steam_peer_failed"))
		return
	peer.call("connect_to_lobby", id)
	_use_steam_peer(peer)


func _use_steam_peer(peer: MultiplayerPeer) -> void:
	multiplayer.multiplayer_peer = peer
	over_steam = true
	is_host = false
	phase = Phase.CONNECTING
	ui.refresh()


# The host's Steam id: from the lobby's data (it is readable without being in the lobby,
# after a lookup), else from the invite that brought us here.
# True as well when the player has gone on to something else meanwhile.
func _join_host_directly(lobby: int) -> bool:
	var st: Object = steam.get("steam")
	var joining := _join_try
	var host := 0
	for attempt in 2:
		host = str(st.call("getLobbyData", lobby, "np_host")).to_int()
		if host != 0:
			break
		st.call("requestLobbyData", lobby)
		await get_tree().create_timer(2.0).timeout
		if joining != _join_try or phase != Phase.CONNECTING:
			return true
	if host == 0:
		host = str(st.call("getLobbyData", lobby, "np_host")).to_int()
	if host == 0 and int(_invite_taken.get("lobby", 0)) == lobby:
		host = int(_invite_taken.get("from", 0))
	if host == 0 or host == int(steam.steam_id):
		return false
	var peer: MultiplayerPeer = steam.make_peer()
	if peer == null or int(peer.call("create_client", host, 0)) != OK:
		return false
	trace.note("lobby refused us: straight to the host over the relay")
	_use_steam_peer(peer)
	_give_up_joining()
	return true


func _on_steam_join_requested(lobby_id: int, friend_id: int) -> void:
	# invite accepted (overlay or friends list) while the game is running
	var waiting := pending_invite
	pending_invite = {}
	_invite_taken = {"lobby": lobby_id, "from": friend_id}
	if not join_steam(lobby_id):
		pending_invite = waiting


# ---------------------------------------------------------------- invites in game

var pending_invite := {}  # {lobby, from, name, at} while an invite waits for an answer
var _invite_taken := {}   # {lobby, from}: the one we are following
const INVITE_KEEP_MS := 120000

func _on_invite_received(inviter: int, lobby_id: int) -> void:
	var who: String = steam.name_of(inviter)
	pending_invite = {"lobby": lobby_id, "from": inviter, "name": who, "at": Time.get_ticks_msec()}
	ui.notify(t_or("invite_got", "%s invited you to NEEDLE CREW!  Press F10 to join") % who)
	ui.refresh()


func has_invite() -> bool:
	if pending_invite.is_empty():
		return false
	if Time.get_ticks_msec() - int(pending_invite["at"]) > INVITE_KEEP_MS:
		pending_invite = {}
		return false
	return true


func accept_invite() -> void:
	if not has_invite():
		return
	var lobby := int(pending_invite["lobby"])
	_invite_taken = pending_invite
	pending_invite = {}
	if not join_steam(lobby):
		pending_invite = _invite_taken


# Invite one Steam friend from the in-game list.
func invite_friend(friend_id: int, friend_name: String) -> void:
	if not (steam_ready() and steam.lobby_id != 0):
		ui.notify(t("create_first"))
		return
	if steam.invite(friend_id):
		ui.notify(t_or("invite_sent", "Invite sent to %s") % friend_name)
	else:
		ui.notify(t_or("invite_failed", "Could not invite %s") % friend_name)


# A string from mp_i18n, or English when this key is new and not translated yet.
func t_or(key: String, fallback: String) -> String:
	var s := t(key)
	return fallback if s == "" or s == key else s


# ---------------------------------------------------------------- session

func _become_host() -> void:
	is_host = true
	phase = Phase.HOSTING
	# one name for this session in every PC's log: it goes out with the pings
	trace.session = "%08x" % (str(Time.get_unix_time_from_system()).hash() & 0xffffffff)
	trace._clock_line()
	players = {1: {"name": my_name, "color": COLORS[0], "state": "world" if in_world() else "menu"}}
	_mp_guard_online_services()
	if world_sync != null:
		world_sync.rebaseline()
		world_sync.apply_session_rules()
	if not in_world():
		ui.notify(t("now_load"))
	ui.refresh()


func host(port: int) -> bool:
	if active():
		leave()
	var peer := ENetMultiplayerPeer.new()
	# two test copies on one PC: inside this PC only, so Windows does not ask about its firewall
	if OS.get_environment("MP_SELFTEST") != "":
		peer.set_bind_ip("127.0.0.1")
	var err := peer.create_server(port, MAX_PEERS - 1)
	if err != OK:
		ui.notify(t("port_failed") % [port, err])
		return false
	multiplayer.multiplayer_peer = peer
	over_steam = false
	_save_settings()
	remind_update(true)
	ui.notify(t("server_open") % port)
	_become_host()
	return true


func join(ip: String, port: int) -> bool:
	if not _may_leave_yard():
		return false
	if active():
		leave()
	var peer := ENetMultiplayerPeer.new()
	_join_try += 1
	var err := peer.create_client(ip, port)
	if err != OK:
		ui.notify(t("peer_failed") % err)
		return false
	multiplayer.multiplayer_peer = peer
	over_steam = false
	is_host = false
	phase = Phase.CONNECTING
	_leave_own_yard_alone()
	_save_settings()
	remind_update(true)
	ui.notify(t("connecting"))  # no addresses on screen: people stream this
	ui.refresh()
	return true


func leave(reason: String = "") -> void:
	_join_try += 1   # nobody waits for that one any more
	trace.note("leave session: %s (%s)" % [reason if reason != "" else "our own doing", Phase.keys()[phase]])
	var was_client := active() and not is_host
	# the host's world is still loading: it arrives after we have left, see
	# _on_scene_changed. Nothing may save until it is gone.
	var was_loading := was_client and (_mp_world_load or _bail_after_load \
		or (not _own_yard and is_instance_valid(_world_watch) and not bool(_world_watch.get("_built"))))
	if was_client:
		_save_own_yard()
	# our own yard was never part of it: we stay there
	var stays := was_client and not was_loading and _own_yard and is_world(get_tree().current_scene)
	_left_alone = null
	# without its sync too: the next copy could not be written
	var was_in_mp_world := was_client and not stays and (in_world() or (not was_loading and is_world(get_tree().current_scene)))
	# the host plays on in this world: the guests' items must not stay frozen
	# copies, their straw must go and the needles they held come back
	if active() and is_host and world_sync != null:
		for pid in players.keys():
			if int(pid) != 1:
				world_sync.forget_peer(int(pid))
	# the ending goes to the title by itself, and that is where the rest is put right
	var show := was_in_mp_world and in_ending()
	if was_in_mp_world:
		_world_going()
	if multiplayer.multiplayer_peer != null and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		multiplayer.multiplayer_peer.close()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	if steam_ready():
		steam.leave_lobby()
	over_steam = false
	_steam_hosting = false
	_steam_joining = false
	phase = Phase.OFFLINE
	is_host = false
	players.clear()
	for d in _peer_tables():
		d.clear()
	restore_rules()
	_rules_hash = 0
	_world_rx.clear()
	_next_world.clear()
	_borne.clear()
	host_loads_since = 0
	kit_base = null
	ui.set_progress(-1.0)
	_let_yard_go()
	_mp_world_load = false
	if world_sync != null:
		world_sync.clear_avatars()
	if was_client:
		SaveManager.block_save = was_loading or show
		_bail_after_load = was_loading or show
		SaveManager.use_player_saves()
	# until it stands, the host's yard still asks for its slot's countdown and gives its prize to the profile
	if was_loading or show:
		hold_profile()
	else:
		if was_client:
			_leave_session_slot()
		release_profile()
	if reason != "":
		ui.notify(reason)
	ui.refresh()
	if was_in_mp_world and not show:
		# the client's world is a borrowed copy; never let it linger or save
		_to_menu()


func _leave_session_slot() -> void:
	if SaveManager.current_slot == SESSION_SLOT:
		SaveManager.current_slot = 0


func _mp_guard_online_services() -> void:
	# keep modded runs off the public leaderboard
	var lb := get_node_or_null("/root/Leaderboard")
	if lb != null and "enabled" in lb:
		lb.enabled = false


# GameState carries everyone's digging, selling and needles, and the game's Profile adds up whatever
# it gains: each player would be credited with the whole team's work. So in a session the profile is
# held: pending stats are saved first, then nothing. Afterwards it is read back from disk, which
# drops the team's totals, and the yard is entered again so that solo play counts.
var _profile_held := false
var _slots_were := {}   # countdown and prize per save slot as they were then

const SLOT_LISTS := ["countdown_spent", "forcetron_taken_slots"]


func hold_profile() -> void:
	if _profile_held:
		return
	var pf := get_node_or_null("/root/Profile")
	if pf == null or not ("_inert" in pf):
		return
	if not bool(pf.get("_inert")) and pf.has_method("save_profile"):
		var prize: Variant = pf.get("forcetron_unlocked")
		if _prize_was != null:
			pf.set("forcetron_unlocked", _prize_was)
		_no_borrowed_mark(pf)
		pf.save_profile()
		pf.set("forcetron_unlocked", prize)
	pf.set("_inert", true)
	_profile_held = true
	_slots_were = {}
	for f in SLOT_LISTS:
		if pf.get(f) is Array:
			_slots_were[f] = pf.get(f).duplicate()


var _prize_was: Variant = null   # guest: whether the player had the clock's prize themselves. The host's yard gives it to the profile.

var _mark_was: Variant = null    # guest: the same of the mark for having played in winter 2026, which the host's save has

func _no_borrowed_mark(pf: Node) -> void:
	if _mark_was != false:
		return
	# in that winter it is earned here and now. Who bought the game then gets it back in their own yard.
	var wm: Variant = _game_class("WinterMark")
	var now: bool = wm is Script and wm.get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "in_december") \
		and bool(wm.call("in_december", int(Time.get_unix_time_from_system())))
	if not now:
		pf.set("winter_2026", false)


func release_profile() -> void:
	var pf := get_node_or_null("/root/Profile")
	if pf != null and _prize_was != null:
		pf.set("forcetron_unlocked", _prize_was)
		_no_borrowed_mark(pf)
	_prize_was = null
	_mark_was = null
	if not _profile_held:
		return
	_profile_held = false
	if pf == null:
		return
	var anew := _new_games(pf)
	pf.set("_inert", false)
	if pf.has_method("load_profile"):
		pf.load_profile()
	for i in anew:
		for f in anew[i]:
			pf.get(f)[i] = anew[i][f]
	if not anew.is_empty() and pf.has_method("save_profile"):
		pf.save_profile()
	if in_world() and bool(pf.get("_in_yard")) and pf.has_method("enter_yard"):
		pf.enter_yard()


# Save slots that got a new game while the profile was held: the clock only ever runs up and a prize stays taken, so
# whatever went back was set back for one. {slot: {list: value}}
func _new_games(pf: Node) -> Dictionary:
	var out := {}
	if _slots_were.size() < SLOT_LISTS.size():
		return out
	var clock: Array = pf.get(SLOT_LISTS[0])
	var taken: Array = pf.get(SLOT_LISTS[1])
	for i in mini(clock.size(), taken.size()):
		if (i < _slots_were[SLOT_LISTS[0]].size() and clock[i] < _slots_were[SLOT_LISTS[0]][i]) \
		or (i < _slots_were[SLOT_LISTS[1]].size() and _slots_were[SLOT_LISTS[1]][i] and not taken[i]):
			out[i] = {SLOT_LISTS[0]: clock[i], SLOT_LISTS[1]: taken[i]}
	return out


const HELLO_LIMIT_S := 15.0

func _on_peer_connected(id: int) -> void:
	trace.note("peer %d connected" % id)
	if is_host:
		print("[MPMod] peer %d connected" % id)
		await get_tree().create_timer(HELLO_LIMIT_S).timeout
		if is_host and linked() and id in multiplayer.get_peers() and not players.has(id):
			trace.note("peer %d never said hello: dropped" % id)
			multiplayer.multiplayer_peer.disconnect_peer(id)


# A host whose mod has other RPCs never sees our hello, and one that is busy loading answers late:
# first only a note, and leave much later.
const ANSWER_NOTE_S := 15.0
const ANSWER_LEAVE_S := 60.0
var _welcomed := false   # guest: the host has let us in


# What is kept per connected player, by peer id.
func _peer_tables() -> Array[Dictionary]:
	return [pings, _way_out, way_ms, _behind_since, _loading_since, _world_no, _patient, _build_parts]


func _on_peer_disconnected(id: int) -> void:
	trace.note("peer %d disconnected" % id)
	for d in _peer_tables():
		d.erase(id)
	if players.has(id):
		ui.notify(t("left") % players[id]["name"], players[id]["color"])
		players.erase(id)
	if world_sync != null:
		world_sync.remove_avatar(id)
		# everyone, not only the host: their straw copies would stay for good
		world_sync.forget_peer(id)
	if is_host:
		_rx_players.rpc(players)
	ui.refresh()


func _on_connected() -> void:
	phase = Phase.LOBBY
	_welcomed = false
	ui.notify(t("connected_waiting"))
	_rx_hello.rpc_id(1, my_name, WIRE_VERSION)
	ui.refresh()
	_wait_for_answer()


func _wait_for_answer() -> void:
	var mpp := multiplayer.multiplayer_peer
	await get_tree().create_timer(ANSWER_NOTE_S).timeout
	if is_host or _welcomed or mpp != multiplayer.multiplayer_peer:
		return
	trace.note("the host did not answer our hello in %d s" % int(ANSWER_NOTE_S))
	ui.notify(t("host_no_answer") % VERSION)
	await get_tree().create_timer(ANSWER_LEAVE_S - ANSWER_NOTE_S).timeout
	if is_host or _welcomed or mpp != multiplayer.multiplayer_peer:
		return
	leave(t("host_no_answer") % VERSION)


func _on_connection_failed() -> void:
	leave(t("connect_failed"))


func _on_server_disconnected() -> void:
	trace.note("lost the host")
	if not _welcomed:
		leave(t("host_no_answer") % VERSION)
		return
	# keep the shared world before it goes away
	backup_world("host_left")
	leave(t("host_closed"))


func _broadcast_host_in_world(on: bool) -> void:
	# a public server's card says "Playing" at once, not up to PUBLIC_TICK later
	_public_t = PUBLIC_TICK
	if players.has(1):
		players[1]["state"] = "world" if on else "menu"
	_bear_with_guests()
	_rx_players.rpc(players)
	ui.refresh()


var _from_menu := false   # the loading screen went up in the menu: a save is on its way

# Host: a big save takes a minute to load, and to the guests that looks like a host who has walked off.
func _say_host_loads() -> void:
	if not is_host or not linked() or world_sync != null or not players.has(1):
		return
	var on: bool = _from_menu or (is_instance_valid(_world_watch) and _world_watch != _left_alone)
	if on != (str(players[1]["state"]) == "loading"):
		players[1]["state"] = "loading" if on else "menu"
		_load_pct_said = -1
		_rx_players.rpc(players)
		ui.refresh()
	_bear_with_guests()
	# as far as our own loading screen says
	var far: Variant = Loading.get("_target") if on and Loading.get("_active") == true else null
	if (far is float or far is int) and Time.get_ticks_msec() - _load_pct_at >= LOAD_PCT_MS:
		var pct := clampi(int(float(far) * 100.0), 0, 100)
		if pct != _load_pct_said:
			_load_pct_said = pct
			_load_pct_at = Time.get_ticks_msec()
			_rx_load_pct.rpc(pct)


var _borne := {}   # host: guests we do not give up while we load -> since when (msec)

func _bear_with_guests() -> void:
	if players.has(1) and str(players[1]["state"]) == "loading":
		for id in players:
			if id != 1 and not _borne.has(id):
				_borne[id] = Time.get_ticks_msec()
				_wait_long(id, true)
	elif not _borne.is_empty():
		for id in _borne:
			_wait_less(id, Time.get_ticks_msec() - int(_borne[id]))
		_borne.clear()


const LOAD_PCT_MS := 200
var _load_pct_said := -1
var _load_pct_at := 0
var host_load_pct := -1   # guest: how far the host's loading screen is

@rpc("authority", "call_remote", "reliable")
func _rx_load_pct(pct: int) -> void:
	if not is_host and host_loads_since != 0:
		host_load_pct = clampi(pct, 0, 100)


func player_name(id: int) -> String:
	if players.has(id):
		return str(players[id]["name"])
	return t("player_fallback") % id


func player_color(id: int) -> Color:
	if players.has(id):
		return players[id]["color"]
	return Color.WHITE


# ---------------------------------------------------------------- lobby RPCs

@rpc("any_peer", "call_remote", "reliable")
func _rx_hello(pname: String, ver: String) -> void:
	_trace("hello")
	if not is_host:
		return
	var id := multiplayer.get_remote_sender_id()
	if ver != WIRE_VERSION:
		trace.note("peer %d has another version: turned away" % id)
		_rx_kick.rpc_id(id, _version_text(ver))
		ui.notify(t("version_host_note") % [_shown_version(ver), VERSION])
		_drop_later(id)
		return
	pname = pname.strip_edges().substr(0, 24)
	if bans.has(_ban_key(id, pname)):
		trace.note("banned player %d turned away" % id)
		_rx_kick.rpc_id(id, t("you_banned"))
		_drop_later(id)
		return
	var used := {}
	for p in players.values():
		used[p["color"]] = true
	var col: Color = COLORS[players.size() % COLORS.size()]
	for c in COLORS:
		if not used.has(c):
			col = c
			break
	if pname == "":
		pname = t("player_fallback") % id
	players[id] = {"name": pname, "color": col, "state": "lobby"}
	ui.notify(t("joined") % pname, col)
	_rx_players.rpc(players)
	ui.refresh()
	if in_world():
		send_world(id)


@rpc("authority", "call_remote", "reliable")
func _rx_kick(reason: String) -> void:
	_trace("kick")
	var turned_away := not _welcomed
	leave(_reason_text(reason) if turned_away else reason)
	if turned_away and latest_version == "":
		remind_update(true)   # so the UPDATE NOW button is there


# ---------------------------------------------------------------- kick and ban
# Over Steam a ban sticks to the account, over a direct connection there is only the name. The list
# stays on this PC (mp_settings.cfg).
const KICK_DROP_S := 1.0  # asked to leave first, then cut off whatever they do

var bans := {}  # ban key -> the name they had


func _ban_key(id: int, pname := "") -> String:
	var mpp := multiplayer.multiplayer_peer
	if over_steam and mpp != null and mpp.has_method("get_steam_id_for_peer_id"):
		var sid := int(mpp.call("get_steam_id_for_peer_id", id))
		if sid != 0:
			return "s:%d" % sid
	var n := pname if pname != "" else str((players.get(id, {}) as Dictionary).get("name", ""))
	n = n.strip_edges().to_lower()
	return "n:" + n if n != "" else ""


func kick(id: int, ban := false) -> void:
	if not is_host or id == 1 or not players.has(id):
		return
	var who := player_name(id)
	if ban:
		var key := _ban_key(id)
		if key != "":
			bans[key] = who
			_save_settings()
	trace.note("%s player %d" % ["banned" if ban else "kicked", id])
	_rx_kick.rpc_id(id, t("you_banned") if ban else t("you_kicked"))
	ui.notify((t("banned_note") if ban else t("kicked_note")) % who)
	_drop_later(id)


func _drop_later(id: int) -> void:
	await get_tree().create_timer(KICK_DROP_S).timeout
	var mpp := multiplayer.multiplayer_peer
	if is_host and mpp != null and id in multiplayer.get_peers():
		mpp.disconnect_peer(id)


func clear_bans() -> void:
	bans.clear()
	_save_settings()
	ui.refresh()


# A guest's copy of the host's world goes next: the items leaving it are not ours to send.
func _world_going() -> void:
	if world_sync != null and is_instance_valid(world_sync.props_sync):
		world_sync.props_sync.leaving = true


@rpc("authority", "call_remote", "reliable")
func _rx_players(list: Dictionary) -> void:
	_trace("players", list.size())
	# the list goes to everyone connected, also to those not let in
	if not is_host and list.has(multiplayer.get_unique_id()):
		_welcomed = true
	var before := players.keys()
	players = list
	if world_sync != null:
		for id in before:
			if not players.has(id):
				world_sync.remove_avatar(id)
	if not is_host and players.has(1):
		var host_state := str(players[1].get("state", ""))
		if host_state != "loading":
			if host_loads_since != 0:
				_wait_less(1, Time.get_ticks_msec() - host_loads_since)
			host_loads_since = 0
		elif host_loads_since == 0:
			host_loads_since = Time.get_ticks_msec()
			host_load_pct = -1
			_wait_long(1, true)
			ui.notify(t("host_loading"))
		if phase == Phase.IN_WORLD and in_world() and host_state == "menu":
			_host_left_yard()
		elif phase == Phase.LOBBY and host_state != "world":
			ui.set_status(t("host_loading") if host_state == "loading" else t("host_in_menu"))
	ui.refresh()


var host_loads_since := 0   # guest: msec we heard that the host is loading a yard, 0: it is not
var _to_menu_after_show := false

func _host_left_yard() -> void:
	if in_ending():
		_to_menu_after_show = true   # see _process
		return
	_to_menu_after_show = false
	kit_base = null
	phase = Phase.LOBBY
	SaveManager.block_save = false
	SaveManager.use_player_saves()
	# we may play in a yard of our own until the host is back
	restore_rules()
	release_profile()
	ui.notify(t("host_back_menu"))
	_world_going()
	_to_menu()


@rpc("any_peer", "call_remote", "reliable")
func _rx_client_ready(world_no: int) -> void:
	if not _known():
		return
	_trace("client_ready")
	if not is_host:
		return
	var id := multiplayer.get_remote_sender_id()
	if world_no != int(_world_no.get(id, 0)):
		return  # a newer one is on its way
	_wait_less(id, Time.get_ticks_msec() - int(_loading_since.get(id, Time.get_ticks_msec())))
	_loading_since.erase(id)
	var here: bool = world_sync != null and not world_sync.is_going()
	players[id]["state"] = "world" if in_world() and here else "lobby"
	_rx_players.rpc(players)
	_rx_rules.rpc_id(id, host_rules())   # it has just gone back to those that came with the world
	if here:
		# its new belt module knows no row's fields yet: forget that we already sent them
		if is_instance_valid(world_sync.belts_sync):
			world_sync.belts_sync.stream_ask(id, false)
		if world_sync._shaping() or world_sync._frozen:   # it waits for the new yard like the others
			_rx_event.rpc_id(id, "load_comes", {})
		else:
			world_sync.send_full_sync(id)
	ui.refresh()


@rpc("any_peer", "call_remote", "reliable")
func _rx_chat(text: String) -> void:
	if not _known():
		return
	_trace("chat")
	var id := multiplayer.get_remote_sender_id()
	ui.chat_line(player_name(id), player_color(id), text.substr(0, 200))


func send_chat(text: String) -> void:
	text = text.strip_edges()
	if text == "" or not linked():
		return
	_rx_chat.rpc(text)
	ui.chat_line(my_name, player_color(multiplayer.get_unique_id()), text)


# ---------------------------------------------------------------- world hand-off

# Entering a second world while one is still loading crashes the game (its draw distance
# looks for the camera of a world that is already gone). A guest keeps the newer one until
# the load is through. A load that takes longer than the limit counts as failed.
const WORLD_LOAD_LIMIT_MS := 180000
var _patient := {}   # peer id -> when _wait_long was last called for it (usec)
var _loading_since := {}  # host: peer id -> when its world went out, until it says it is ready
var _next_world := {}     # guest: came in during a load, entered after it
var _load_began := 0
var _world_no := {}       # host: peer id -> number of the last world sent to it
var _world_in := 0        # guest: number of the last world that came in
var _yard_held := false   # guest: the old yard stands still while a new world comes in
var _began_in_show := false   # guest: the ending goes to the title by itself, and the new world waits for that


func _let_yard_go() -> void:
	if _yard_held:
		_yard_held = false
		get_tree().paused = _own_yard and _game_pauses(get_tree().current_scene)


# Our own yard, by the ESC menu or while a new load of hay lands.
func _game_pauses(yard: Node) -> bool:
	if not is_world(yard):
		return false
	var menu := find_by_script(yard, "pause_menu.gd")
	return (menu != null and menu.has_method("is_holding") and menu.is_holding()) or yard.get("_receiving_load") == true


# Has the sender said hello and been let in? 0: called from here, not by a message.
func _known() -> bool:
	var from := multiplayer.get_remote_sender_id()
	return from <= 1 or players.has(from)


# And is it in the world we are in? What it did before a newer one reached it does not count.
# Nor in one that is on its way out: a belt woken there stays on the game's list and crashes the next yard.
func _in_step() -> bool:
	return _known() and not (world_sync != null and world_sync.is_going()) and not (is_host and _loading_since.has(multiplayer.get_remote_sender_id()))


func _loading_world() -> bool:
	if Time.get_ticks_msec() - _load_began >= WORLD_LOAD_LIMIT_MS:
		return false
	# a yard of our own as well
	if is_instance_valid(_world_watch):
		return not bool(_world_watch.get("_built"))
	return _mp_world_load or _bail_after_load or _loading_screen()


var _screen_was := false

func _loading_screen() -> bool:
	var cs := get_tree().current_scene
	if Loading.has_method("is_active") and bool(Loading.call("is_active")):
		return true
	# the menu fades out for a moment after a click on a save
	var menu: Variant = cs.get("_menu") if is_menu(cs) else null
	return is_instance_valid(menu) and menu.get("_leaving") == true


func _still_loading(id: int) -> bool:
	return _loading_since.has(id) and Time.get_ticks_msec() - int(_loading_since[id]) < WORLD_LOAD_LIMIT_MS


# A yard can take a PC so long to load that it answers nothing for half a minute. On a direct connection the other
# side took it for gone after 5 to 30 s. (Steam answers by itself.)
func _wait_long(id: int, on: bool) -> void:
	_patient[id] = Time.get_ticks_usec()
	var e := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if e == null or not id in multiplayer.get_peers():
		return
	if on:
		e.get_peer(id).set_timeout(WORLD_LOAD_LIMIT_MS, WORLD_LOAD_LIMIT_MS, WORLD_LOAD_LIMIT_MS)
	else:
		e.get_peer(id).set_timeout(0, 0, 0)   # ENet's own


# After a load: what got lost on the way meanwhile is sent again only after about as long as the PC stood still.
func _wait_less(id: int, load_ms: int) -> void:
	var turn: Variant = _patient.get(id)
	await get_tree().create_timer(load_ms / 1000.0 + 10.0).timeout
	if _patient.get(id) == turn:   # no other world has gone out since
		_wait_long(id, false)


# Not with a pile that is half there. When it is in, everybody gets the yard (_on_pile_replaced): only if that has not
# come about it is sent from here.
func _send_when_shaped(id: int, no: int) -> void:
	var ws := world_sync
	while is_instance_valid(ws) and ws == world_sync and (ws._shaping() or ws._frozen):
		await get_tree().process_frame
	if is_instance_valid(ws) and ws == world_sync and is_host and players.has(id) and int(_world_no.get(id, 0)) == no:
		send_world(id)


func send_world(id: int) -> void:
	if world_sync == null or world_sync.is_going():   # everybody gets the next one
		return
	if world_sync._shaping() or world_sync._frozen:
		_send_when_shaped(id, int(_world_no.get(id, 0)))
		return
	factory_join()
	world_sync._drop_needles_of(id)   # its hands are empty after the load
	if world_sync.strands_sync != null:
		world_sync.strands_sync.peer_gone(id)
	if world_sync.yard_sync != null:
		world_sync.yard_sync.hands_empty(id)
	world_sync._peer_ack.erase(id)    # and its new yard counts its words from 1 again
	_loading_since[id] = Time.get_ticks_msec()
	_world_no[id] = int(_world_no.get(id, 0)) + 1
	var got := pack(world_sync.build_payload(id))
	var packed: PackedByteArray = got[0]
	var raw_size: int = got[1]
	var n := ceili(float(packed.size()) / WORLD_CHUNK)
	if players.has(id):
		players[id]["state"] = "loading"
	# no more poses come while it loads: no farmer standing frozen meanwhile
	world_sync.remove_avatar(id)
	_wait_long(id, true)
	print("[MPMod] sending world to %d: %d KB (%d KB raw), %d chunks" % [id, packed.size() / 1024, raw_size / 1024, n])
	_rx_world_begin.rpc_id(id, raw_size, packed.size(), n, int(_world_no[id]))
	for i in n:
		_rx_world_chunk.rpc_id(id, i, packed.slice(i * WORLD_CHUNK, mini((i + 1) * WORLD_CHUNK, packed.size())))
	_rx_world_end.rpc_id(id)


@rpc("authority", "call_remote", "reliable", 1)
func _rx_world_begin(raw_size: int, packed_size: int, chunks: int, world_no: int) -> void:
	_trace("world_begin")
	_asked_world_at = -100000
	# (a new pile on its way in: the game saved right before it)
	if not _may_leave_yard(true):
		leave(t_or("yard_not_saved", "Your own yard could not be saved, so it stays open. Is the disk full?"))
		return
	_world_in = world_no
	_world_rx = {"raw": raw_size, "size": packed_size, "n": chunks, "parts": {}}
	phase = Phase.LOADING
	_began_in_show = in_ending()
	# what is done in the old world from here on must not reach the new one
	if world_sync != null:
		world_sync.freeze()
	# (one that still loads is held by the game itself)
	var yard := get_tree().current_scene
	if is_world(yard) and bool(yard.get("_built")) and not in_ending():
		_yard_held = true
		get_tree().paused = true
	ui.set_status(t("receiving_world"))
	ui.set_progress(0.0)


@rpc("authority", "call_remote", "reliable", 1)
func _rx_world_chunk(i: int, data: PackedByteArray) -> void:
	_trace("world_chunk", data.size())
	if _world_rx.is_empty():
		return
	_world_rx["parts"][i] = data
	ui.set_progress(float(_world_rx["parts"].size()) / maxf(1.0, float(_world_rx["n"])))


@rpc("authority", "call_remote", "reliable", 1)
func _rx_world_end() -> void:
	_trace("world_end")
	if _world_rx.is_empty():
		return
	var packed := PackedByteArray()
	for i in int(_world_rx["n"]):
		if not _world_rx["parts"].has(i):
			leave(t("world_incomplete"))
			return
		packed.append_array(_world_rx["parts"][i])
	var raw := packed.decompress(int(_world_rx["raw"]), FileAccess.COMPRESSION_ZSTD)
	_world_rx.clear()
	var payload: Variant = bytes_to_var(raw)
	if typeof(payload) != TYPE_DICTIONARY:
		leave(t("world_unreadable"))
		return
	ui.set_progress(-1.0)
	_next_world = payload  # see _process


# The game keeps a countdown and a prize per save slot in the player's own profile, also for a world out of our session
# folder: so that one sits in a slot nobody has.
var SESSION_SLOT: int = SaveManager.SLOT_COUNT - 1

func _forget_slot(slot: int) -> void:
	var pf := get_node_or_null("/root/Profile")
	if pf == null:
		return
	for f in SLOT_LISTS:
		var list: Variant = pf.get(f)
		if list is Array and slot < list.size():
			list[slot] = 0 if f == SLOT_LISTS[0] else false


# The tools on a guest's bar, and the hay in its vac, are its own. A world of the host has the host's.
var kit_base: Variant = null   # guest: the tools it was given when it came in

var kit_given: Array = []      # guest: tools of its own that came with the host's world
var _kit := {}                 # guest: its bar and its vac as last seen, in the save's own form
var _kit_yard := 0             # guest: the host's yard that is for. After the host's QUICK LOAD it is another one.

func _keep_kit(payload: Dictionary) -> void:
	var yard := int(payload.get("mp_yard", 0))
	kit_given = payload.get("mp_kit", []) if payload.get("mp_kit") is Array else []
	if not payload.get("state") is Dictionary:
		return
	if kit_base != null and yard == _kit_yard and not _kit.is_empty():
		payload["state"].merge(_kit, true)
	else:
		kit_base = null
		_kit = {}
		var tools: Array = Array(payload["state"].get("owned_tools", []))
		for id in kit_given:
			if not tools.has(id):
				tools.append(id)
		payload["state"]["owned_tools"] = tools
	_kit_yard = yard


# Several times a second (mp_yard): a QUICK LOAD of ours has gone over it before we hear of it.
func note_kit() -> void:
	if world_sync == null or phase != Phase.IN_WORLD:
		return
	_kit = {"owned_tools": GameState.owned_tools.keys()}
	if "forcetron_taken" in GameState and GameState.forcetron_taken:
		_kit["forcetron_taken"] = true
	if GameState.has_method("hotbar_pins_on") and GameState.has_method("_saved_hotbar_pages"):
		_kit["hotbar"] = GameState.hotbar_pins_on(0)
		_kit["hotbar_pages"] = GameState._saved_hotbar_pages()
		_kit["hotbar_page"] = GameState.hotbar_page
	var pl: Variant = world_sync.player
	var vac: Variant = pl.get("yard_vac") if is_instance_valid(pl) else null
	if is_instance_valid(vac) and vac.has_method("fill"):
		var hose: Variant = vac.get("hose")
		var on_way := int(hose.carried()) if is_instance_valid(hose) and hose.has_method("carried") else 0
		_kit["vac_fill"] = int(vac.fill()) + on_way
		if "vac_outlet" in GameState:
			_kit["vac_outlet"] = GameState.vac_outlet.duplicate()


# Our player is watching the ending.
func in_ending() -> bool:
	var show: Variant = _game_class("EndingShow")
	return show is Script and is_instance_valid(show.get("running"))


func _enter_mp_world(payload: Dictionary) -> void:
	# our own yard was still loading as this world began to come in, and has been played in since
	if not _yard_held and not _may_leave_yard(true):
		leave(t_or("yard_not_saved", "Your own yard could not be saved, so it stays open. Is the disk full?"))
		return
	_keep_kit(payload)
	var old := get_tree().current_scene
	var could_save: bool = is_world(old) and "block_save" in old and not old.block_save
	if could_save:
		old.block_save = true   # its autosave would write over the world we are about to load
	SaveManager.use_scratch_dir(SESSION_DIR)
	var path := SaveManager.slot_path(SESSION_SLOT)
	var f := FileAccess.open(path, FileAccess.WRITE)
	var err := FileAccess.get_open_error() if f == null else OK
	if f != null:
		if not f.store_var(payload, true) or f.get_error() != OK:
			err = ERR_FILE_CANT_WRITE
		f.close()
	if err != OK:
		if could_save:
			old.block_save = false   # we stay in a yard of our own
		leave(t("world_write_failed") % err)
		return
	_own_yard = false
	_let_yard_go()
	_sound_on()
	if world_sync != null and world_sync._load_held != 0:   # the screen stays up
		world_sync._load_held = 0
		get_tree().paused = false
	_stop_world_sync()
	# Coming from a world (RESYNC, a new pile): the old one stays up while the new one loads. It must
	# not be taken for the new one, or the sync starts on it and the new one never gets its items.
	_world_watch = null
	# before the yard loads, so splitters are built the host's way
	apply_rules(payload.get("mp_rules"))
	_host_game = payload.get("mp_game")
	_forget_slot(SESSION_SLOT)
	var pf := get_node_or_null("/root/Profile")
	if pf != null and _prize_was == null:
		_prize_was = pf.get("forcetron_unlocked")
		_mark_was = pf.get("winter_2026")
	hold_profile()   # before it loads: the host's money and records would count as this player's best
	SaveManager.block_save = false
	SaveManager.begin_load(SESSION_SLOT)
	_bail_after_load = false
	_mp_world_load = true
	# not sooner: a host that is gone before its world is all here would leave us in a paused yard for as long
	_wait_long(1, true)
	_load_began = Time.get_ticks_msec()
	phase = Phase.LOADING
	ui.set_status(t("loading_world"))
	ui.close_panel()
	if ui._chat_box.visible:
		ui._close_chat()
	Loading.show_screen("FIND THE NEEDLE", t("entering_yard") % player_name(1).to_upper())
	Loading.enter_scene(GAME_SCENE)


# Host: re-send the whole world to every client (after a new pile, or on demand).
func resync_all() -> void:
	if not is_host or world_sync == null:
		return
	for pid in players.keys():
		if pid != 1:
			send_world(pid)


@rpc("any_peer", "call_remote", "reliable")
func _rx_request_world() -> void:
	if not _known():
		return
	_trace("request_world")
	var id := multiplayer.get_remote_sender_id()
	# pressed again before the first one got there: that one is on its way
	if _loading_since.has(id) and Time.get_ticks_msec() - int(_loading_since[id]) < ASK_AGAIN_MS:
		return
	if is_host and world_sync != null:
		send_world(id)


const ASK_AGAIN_MS := 5000
var _asked_world_at := -100000   # guest: until the world we asked for begins to come in


func request_resync() -> void:
	if not linked():
		return
	if is_host:
		# whoever is still loading gets all that changed since with the full sync after it
		var ready := players.keys().filter(func(pid): return int(pid) != 1 and not _still_loading(int(pid)))
		if ready.is_empty() and players.size() > 1:
			ui.notify(t_or("resync_busy", "The players are still loading the last resync."))
			return
		for pid in ready:
			send_world(int(pid))
		ui.notify(t("resyncing_all"))
	elif _loading_world() or not _world_rx.is_empty() or not _next_world.is_empty() \
	or Time.get_ticks_msec() - _asked_world_at < ASK_AGAIN_MS:
		ui.notify(t_or("resync_loading", "The world is still loading."))
	else:
		_asked_world_at = Time.get_ticks_msec()
		_rx_request_world.rpc_id(1)
		ui.notify(t("asking_world"))


# ---------------------------------------------------------------- in-world RPCs (forwarded to mp_world)

# Plain unreliable: GodotSteam sends "unreliable_ordered" as RELIABLE, and then a lost pose holds
# up every pose after it.
@rpc("any_peer", "call_remote", "unreliable", 2)
func _rx_pose(stamp: int, pos: Vector3, yaw: float, pitch: float, tool: int, crouch: float, moving: float, hands: int) -> void:
	if not _in_step():
		return
	if world_sync != null:
		world_sync.on_pose(multiplayer.get_remote_sender_id(), pos, yaw, pitch, tool, crouch, moving, hands, stamp)


# ---------------------------------------------------------------- yard rules
# Settings from the game's [yard] options that change how the shared world behaves. Different values
# clean up, decay or build different things per PC, so in a session the host's apply to everyone:
# in memory only, and a guest's own come back when the session ends.
const RULE_KEYS := ["prop_decay", "prop_cap", "belt_cap", "belt_decay", "auto_clean",
	"auto_clean_seconds", "always_day", "t_splitter_port_r",
	"auto_clean_metal", "scrap_cap", "scrap_decay", "tuft_cap", "scrap_jams"]
var _rules_saved := {}
var _rules_hash := 0
var _rules_t := 0.0


func host_rules() -> Dictionary:
	var out := {}
	if run_cheated():
		out["cheated_seed"] = int(GameState.run_seed)
	out["guest_f6"] = guests_debug
	var cfg := get_node_or_null("/root/Cfg")
	if cfg == null:
		return out
	for k in RULE_KEYS:
		if k in cfg:
			out[k] = cfg.get(k)
	return out


func apply_rules(d: Variant) -> void:
	if is_host or not (d is Dictionary):
		return
	if d.has("cheated_seed"):
		_mark_seed_cheated(int(d["cheated_seed"]))
	_host_lets_debug = bool(d.get("guest_f6", false))
	if not _host_lets_debug:
		ui.close_debug_menu()
	var cfg := get_node_or_null("/root/Cfg")
	if cfg == null:
		return
	var known := _rules_saved.size()
	for k in d:
		if RULE_KEYS.has(k) and k in cfg and not _rules_saved.has(k):
			_rules_saved[k] = cfg.get(k)
	if _rules_saved.size() > known:
		_note_own_settings()
	for k in d:
		if not RULE_KEYS.has(k) or not (k in cfg):
			continue
		if cfg.get(k) == d[k]:
			continue
		cfg.set(k, d[k])
		_rule_changed(cfg, k)


func restore_rules() -> void:
	_host_lets_debug = false
	var cfg := get_node_or_null("/root/Cfg")
	var changed := not _rules_saved.is_empty()   # the game may have written its file with the host's in it
	if cfg != null:
		for k in _rules_saved:
			if cfg.get(k) != _rules_saved[k]:
				cfg.set(k, _rules_saved[k])
				_rule_changed(cfg, k)
				changed = true
	_rules_saved.clear()
	if changed and cfg != null:
		_write_settings(cfg)
	_note_own_settings()


func _rule_changed(cfg: Node, k: String) -> void:
	if k == "always_day" and cfg.has_signal("always_day_changed"):
		cfg.emit_signal("always_day_changed", cfg.get(k))
	elif k == "t_splitter_port_r" and cfg.has_signal("t_splitter_size_changed"):
		cfg.emit_signal("t_splitter_size_changed", cfg.get(k))


func _rules_tick(delta: float) -> void:
	if not is_host or players.size() < 2:
		return
	_rules_t += delta
	if _rules_t < 2.0:
		return
	_rules_t = 0.0
	var r := host_rules()
	var h := r.hash()
	if h != _rules_hash:
		_rules_hash = h
		_rx_rules.rpc(r)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_rules(rules: Dictionary) -> void:
	_trace("rules", rules.size())
	if phase == Phase.IN_WORLD or phase == Phase.LOADING:   # not in a yard of our own; the world brings them along
		apply_rules(rules)


# ---------------------------------------------------------------- ping
# The host pings every guest once a second on its own unreliable channel (so
# it never waits behind world traffic), keeps a smoothed round trip per guest
# and shares the table every 2 s. Shown on the Tab list.
var pings := {}       # peer id -> ms to the host (host: 0)
var _ping_t := 0.0
var _pings_out_t := 0.0
# The ping does not show how long reliable messages wait in the queue. So a marker goes down the
# reliable way once a second and the guest answers it. While BEHIND_MARKS of them are unanswered the
# guest gets no belt messages: the next full one makes up for them. Counted, not timed: a host whose
# own frame stands sends no markers.
const BEHIND_MARKS := 3
const WAY_KEEP := 120    # markers remembered per guest
var _way_out := {}      # host: guest id -> send times (msec) of the unanswered markers, oldest first
var way_ms := {}        # host: guest id -> how long the last answered marker took, there and back
var _behind_since := {} # host: guest id -> since when it does not keep up (msec)


func pack(v: Variant) -> Array:
	var raw := var_to_bytes(v)
	return [raw.compress(FileAccess.COMPRESSION_ZSTD), raw.size()]


const UNPACK_MAX := 8 << 20

func unpack(packed: PackedByteArray, raw_size: int, limit := UNPACK_MAX) -> Variant:
	if raw_size <= 0 or raw_size > limit:
		return null
	var raw := packed.decompress(raw_size, FileAccess.COMPRESSION_ZSTD)
	return bytes_to_var(raw) if raw.size() == raw_size else null


func in_yard(id: int) -> bool:
	return id != 1 and players.has(id) and str(players[id].get("state", "")) == "world"


func _is_loading(id: int) -> bool:
	return players.has(id) and str(players[id].get("state", "")) == "loading"


func _way_late(id: int) -> bool:
	return _way_out.get(id, []).size() >= BEHIND_MARKS


# May this guest get belt messages now? Not while it loads our world: it gets every belt when it is ready.
func keeps_up(id: int) -> bool:
	return not _is_loading(id) and not _way_late(id)


func _note_behind(id: int) -> void:
	var now := Time.get_ticks_msec()
	if keeps_up(id) or _is_loading(id):
		if _behind_since.has(id):
			trace.note("guest %d keeps up again after %d ms" % [id, now - int(_behind_since[id])])
			_behind_since.erase(id)
	elif not _behind_since.has(id):
		_behind_since[id] = now
		var out: Array = _way_out[id]
		trace.note("guest %d does not keep up: %d markers not answered, the oldest of %d ms ago; belt words left out" % [id,
			out.size(), now - int(out[0])])


func _ping_tick(delta: float) -> void:
	if not is_host or not active() or multiplayer.multiplayer_peer == null:
		return
	_ping_t += delta
	_pings_out_t += delta
	if _ping_t >= 1.0:
		_ping_t = 0.0
		for pid in players.keys():
			if int(pid) != 1:
				_rx_ping.rpc_id(int(pid), Time.get_ticks_usec(), str(trace.session))
				_send_marker(int(pid))
				_note_behind(int(pid))
	if _pings_out_t >= 2.0:
		_pings_out_t = 0.0
		pings[1] = 0
		for pid in pings.keys():
			if not players.has(pid):
				pings.erase(pid)
		if players.size() > 1:
			_rx_pings.rpc(pings)


@rpc("authority", "call_remote", "unreliable", 4)
func _rx_ping(stamp: int, session: String) -> void:
	_rx_pong.rpc_id(1, stamp)
	# the host's clock and session, for the clock lines that put both logs on one axis
	trace.host_ping(stamp / 1000, session)


@rpc("any_peer", "call_remote", "unreliable", 4)
func _rx_pong(stamp: int) -> void:
	if not _known():
		return
	if not is_host:
		return
	var id := multiplayer.get_remote_sender_id()
	var ms := float(Time.get_ticks_usec() - stamp) / 1000.0
	if ms < 0.0 or ms > 10000.0:
		return
	# smoothed, so one slow packet does not make the number jump
	pings[id] = roundi(lerpf(float(pings.get(id, ms)), ms, 0.35))


func _send_marker(id: int) -> void:
	var now := Time.get_ticks_msec()
	var out: Array = _way_out.get_or_add(id, [])
	out.append(now)
	if out.size() > WAY_KEEP:
		out.pop_front()
	_rx_way.rpc_id(id, now)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_way(stamp: int) -> void:
	_rx_way_back.rpc_id(1, stamp)


# Reliable as well: a lost answer would look like a late guest.
@rpc("any_peer", "call_remote", "reliable", 4)
func _rx_way_back(stamp: int) -> void:
	if not is_host:
		return
	var id := multiplayer.get_remote_sender_id()
	var now := Time.get_ticks_msec()
	var out: Array = _way_out.get(id, [])
	if not players.has(id) or out.is_empty() or stamp > now or stamp < int(out[0]):
		return
	# they arrive in order, so every older one came through too
	while not out.is_empty() and int(out[0]) <= stamp:
		out.pop_front()
	way_ms[id] = now - stamp


@rpc("authority", "call_remote", "reliable", 0)
func _rx_pings(table: Dictionary) -> void:
	pings = table


# One of the yard's side tables (paint, power tags, routes, clocks, plugs,
# blueprint groups) changed; see mp_tables.gd.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_table(table: String, packed: PackedByteArray, raw_size: int, base: int) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	var data: Variant = unpack(packed, raw_size)
	if not data is Dictionary:
		return
	_trace("market" if table == "market" else "table " + table, data.size())
	if world_sync != null and world_sync.tables_sync != null:
		world_sync.tables_sync.on_table(multiplayer.get_remote_sender_id(), table, data, base)
	perf("rx_table", Time.get_ticks_usec() - _t0_perf)


# The sell stand was moved (see mp_world).
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_stand(spot: Dictionary) -> void:
	if not _in_step():
		return
	_trace("stand")
	if world_sync != null:
		world_sync.on_stand(multiplayer.get_remote_sender_id(), spot)


# The supply shop, moved like the sell stand.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_shop(spot: Dictionary) -> void:
	if not _in_step():
		return
	_trace("shop")
	if world_sync != null:
		world_sync.on_shop(multiplayer.get_remote_sender_id(), spot)


# Host -> guests: the time of day and moon phase (see mp_world on_day).
@rpc("authority", "call_remote", "reliable", 0)
func _rx_day(clock: float, phase: float) -> void:
	if world_sync != null:
		world_sync.on_day(clock, phase)


# A player started an emote; shown over their farmer's head.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_emote(emote: String) -> void:
	if not _in_step():
		return
	_trace("emote")
	if world_sync != null:
		world_sync.on_emote(multiplayer.get_remote_sender_id(), emote)


# The game's Achievements.unlock() runs on the PC that saw it happen, also for an achievement
# unlocked long ago (then it asks Steam nothing), so a wrapper around it hears every one. It goes
# on as the node joins the tree, before its _ready: a script swapped under a running node loses
# whatever it was awaiting.
# The game marks every modded run debug_used and active() refuses marked runs. Only active()
# passes over the mark here, for the length of the game's own check: the mark itself must stay,
# it keeps the run off the leaderboards, run reports and the game's career totals (mp_career.gd
# keeps those for the achievements).
const ACH_HOOK := """extends "%s"

var mp_mod: Node

func _career(key: String) -> float:
	var c: Node = mp_mod.career
	return float(Profile.get(key)) + (float(c.totals[key]) if c != null else 0.0)

func _check_career() -> void:
	super()
	if not active():
		return
	var hay := _career("hay_dug")
	if hay >= HAY_1M:
		unlock("HAY_1M")
	if hay >= HAY_100M:
		unlock("HAY_100M")
	if _career("money_earned") >= MONEY_1M:
		unlock("MONEY_1M")
	if _career("play_secs") >= PLAY_10H:
		unlock("PLAY_10H")

func progress(api_name: String) -> Vector2:
	match api_name:
		"HAY_1M":
			return Vector2(_career("hay_dug"), HAY_1M)
		"HAY_100M":
			return Vector2(_career("hay_dug"), HAY_100M)
		"MONEY_1M":
			return Vector2(_career("money_earned"), MONEY_1M)
		"PLAY_10H":
			return Vector2(_career("play_secs"), PLAY_10H)
	return super(api_name)

func active() -> bool:
	if not mp_mod.guest_earns():
		return false
	if Cfg.has_method("debug_on") and bool(Cfg.call("debug_on")):
		mp_mod.mark_run_cheated()
	if not GameState.debug_used or mp_mod.run_cheated():
		return super()
	GameState.debug_used = false
	var on := super()
	GameState.debug_used = true
	return on

func unlock(api_name: String) -> void:
	super(api_name)
	mp_mod._on_achievement_heard(api_name)
"""
const ACH_RESEND_MS := 60000
var achievements: Node = null
var _ach_names := {}
var _ach_sent := {}
var _ach_granting := false


func _init() -> void:
	(Engine.get_main_loop() as SceneTree).node_added.connect(_on_node_added)


const AUDIO_HOOK := """extends "%s"

var mp_mod: Node

func play_3d(key: String, pos: Vector3, vol_db: float = 0.0, pitch: float = 1.0) -> void:
	if mp_mod.sounds == null or mp_mod.sounds.on_sound(key, pos, vol_db, pitch):
		super(key, pos, vol_db, pitch)

func play_3d_delayed(key: String, pos: Vector3, delay: float, vol_db: float = 0.0, pitch: float = 1.0) -> void:
	if mp_mod.sounds != null and delay > 0.0 and not _heard_at(pos, _reach_of(key)):
		mp_mod.sounds.on_far_sound(key, pos, delay, vol_db, pitch)
		return
	super(key, pos, delay, vol_db, pitch)
"""
var sounds: Node = null


func _hook_audio(n: Node) -> void:
	var base: Script = n.get_script()
	if base == null or not n.has_method("play_3d") or not n.has_method("play_3d_delayed") \
	or not n.has_method("_reach_of") or not n.has_method("_heard_at") \
	or not base.get_script_constant_map().has("MIN_GAP"):
		return
	var hook := GDScript.new()
	hook.source_code = AUDIO_HOOK % base.resource_path
	if hook.reload() != OK:
		print("[MPMod] sounds: unknown game build, guests hear less")
		return
	n.set_script(hook)
	n.set("mp_mod", self)


func _on_node_added(n: Node) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if n.name == "Audio" and n.get_parent() == tree.root:
		_hook_audio(n)
		return
	if n.name != "Achievements" or n.get_parent() != tree.root:
		return
	tree.node_added.disconnect(_on_node_added)
	var base: Script = n.get_script()
	if base == null or not n.has_method("unlock") or not n.has_method("has") or not n.has_method("active"):
		return
	var names: Variant = base.get_script_constant_map().get("NAMES")
	var hook := GDScript.new()
	hook.source_code = ACH_HOOK % base.resource_path
	if not (names is Array) or hook.reload() != OK:
		print("[MPMod] achievements: unknown game build, crew achievements off")
		return
	n.set_script(hook)
	n.set("mp_mod", self)
	achievements = n
	for api in names:
		_ach_names[str(api)] = true


# The game marks every modded run debug_used, so a run the debug menu was used in is only told
# apart by this list, which outlives a restart. A new pile changes run_seed in the same run.
const CHEATS_PATH := "user://needle_crew_cheats.cfg"
var _cheat_seeds := {}
var _cheats_read := false
var _seed_seen := 0


func _load_cheats() -> void:
	_read_cheats()
	if not GameState.pile_replaced.is_connected(_on_new_pile):
		GameState.pile_replaced.connect(_on_new_pile)


# the achievements hook can ask before our _ready: a list saved then must keep the old seeds
func _read_cheats() -> void:
	if _cheats_read:
		return
	_cheats_read = true
	var c := ConfigFile.new()
	if load_cfg(c, CHEATS_PATH):
		var seeds: Variant = c.get_value("runs", "seeds", [])
		if seeds is Array:
			for s in seeds:
				_cheat_seeds[int(s)] = true


func run_cheated() -> bool:
	_read_cheats()
	return _cheat_seeds.has(int(GameState.run_seed))


# The debug menu changes the host's world and ends achievements for the run on every PC, so a
# guest only gets it when the host says so (GUESTS MAY USE F6, off by default).
var _host_lets_debug := false

func may_debug() -> bool:
	return is_host or not active() or _host_lets_debug


# Host: a guest says it used the debug menu. Without our leave that is not taken: any guest
# could end the host's achievements for good with this one message.
func on_guest_cheated(id: int) -> void:
	if not is_host:
		return
	if guests_debug:
		trace.note("debug menu used by peer %d: no achievements for this run" % id)
		mark_run_cheated()
	else:
		trace.note_once("peer %d reports the debug menu, which guests may not use here: ignored" % id)


func mark_run_cheated() -> void:
	if run_cheated():
		return
	_mark_seed_cheated(int(GameState.run_seed))
	if not is_host and in_world() and linked():
		_rx_event.rpc_id(1, "cheated", {})


func _mark_seed_cheated(run_seed: int) -> void:
	_read_cheats()
	if _cheat_seeds.has(run_seed):
		return
	_cheat_seeds[run_seed] = true
	var c := ConfigFile.new()
	c.set_value("runs", "seeds", _cheat_seeds.keys())
	save_cfg(c, CHEATS_PATH)


# new_pile sets the new seed and then emits, so _seed_seen still holds the old one
func _on_new_pile() -> void:
	if _cheat_seeds.has(_seed_seen):
		mark_run_cheated()
	_seed_seen = int(GameState.run_seed)


# The host's world would otherwise hand its achievements and numbers to anybody who joins.
func guest_earns() -> bool:
	return is_host or not active() or crew_achievements or (_own_yard and world_sync == null)


func _on_achievement_heard(api: String) -> void:
	if _ach_granting or not _ach_names.has(api) or not (in_world() and linked()):
		return
	# what this game does not count (debug menu, sandbox) is not shared either
	if not bool(achievements.call("active")):
		return
	var now := Time.get_ticks_msec()
	if _ach_sent.has(api) and now - int(_ach_sent[api]) < ACH_RESEND_MS:
		return
	_ach_sent[api] = now
	trace.note("achievement %s unlocked here" % api)
	if is_host:
		_pass_achievement(api, 1)
	else:
		_rx_unlock.rpc_id(1, api, multiplayer.get_unique_id())


func _pass_achievement(api: String, earner: int) -> void:
	for pid in players.keys():
		var id := int(pid)
		if id != earner and in_yard(id):
			_rx_unlock.rpc_id(id, api, earner)


# A player's yard vac hose and outlet, for the others to see (mp_hose.gd). {} = put away.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_vac_hose(d: Dictionary) -> void:
	if not _in_step():
		return
	_trace("vac_hose")
	var h: Variant = world_sync.hose_sync if world_sync != null else null
	if h != null and is_instance_valid(h):
		h.on_hose(multiplayer.get_remote_sender_id(), d)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_unlock(api: String, earner: int) -> void:
	if not _known():
		return
	_trace("achievement")
	var from := multiplayer.get_remote_sender_id()
	if not _ach_names.has(api):
		return
	if is_host:
		if not in_yard(from):
			return
		earner = from
		_pass_achievement(api, earner)
	elif from != 1:
		return
	if not crew_achievements or not in_world() or bool(achievements.call("has", api)):
		return
	# the game's unlock only queues the name and drops it later when this game does not count
	if not bool(achievements.call("active")):
		return
	_ach_granting = true
	achievements.call("unlock", api)
	_ach_granting = false
	trace.note("achievement %s from peer %d" % [api, earner])
	ui.notify(t_or("crew_achievement", "Crew achievement: %s (thanks to %s)") % [steam.achievement_title(api), player_name(earner)],
		player_color(earner))


@rpc("any_peer", "call_remote", "reliable", 3)
func _rx_hay(packed: PackedByteArray, raw_size: int) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	_trace("hay", packed.size())
	if world_sync != null:
		world_sync.on_hay_packed(multiplayer.get_remote_sender_id(), packed, raw_size)
	perf("rx_hay", Time.get_ticks_usec() - _t0_perf)


# Host -> guest: a checksum per block of the pile, so a guest can find where it
# drifted from the host and ask for just those blocks.
@rpc("authority", "call_remote", "reliable", 3)
func _rx_hay_sums(sums: PackedFloat32Array) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("hay_sums", sums.size())
	if world_sync != null:
		world_sync.on_hay_sums(sums)
	perf("rx_hay_sums", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 3)
func _rx_hay_want(blocks: PackedInt32Array) -> void:
	if not _in_step():
		return
	_trace("hay_want", blocks.size())
	if is_host and world_sync != null:
		world_sync.on_hay_want(multiplayer.get_remote_sender_id(), blocks)


# Do we still have the same buildings? See mp_world.on_builds_check.
@rpc("authority", "call_remote", "reliable", 0)
func _rx_builds_check(total: int) -> void:
	if world_sync != null:
		world_sync.on_builds_check(total)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_builds_list_ask() -> void:
	if not _in_step():
		return
	_trace("builds_list_ask")
	if world_sync != null and is_host:
		world_sync.on_builds_list_ask(multiplayer.get_remote_sender_id())


@rpc("authority", "call_remote", "reliable", 0)
func _rx_builds_list(packed: PackedByteArray, raw_size: int) -> void:
	_trace("builds_list", packed.size())
	var keys: Variant = unpack(packed, raw_size)
	if world_sync != null and keys is PackedStringArray:
		world_sync.on_builds_list(keys)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_builds_want(keys: PackedStringArray) -> void:
	if not _in_step():
		return
	_trace("builds_want", keys.size())
	if world_sync != null and is_host:
		world_sync.on_builds_want(multiplayer.get_remote_sender_id(), keys)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_tables_want() -> void:
	if not _in_step():
		return
	_trace("tables_want")
	if is_host and world_sync != null and world_sync.tables_sync != null:
		world_sync.tables_sync.on_tables_want(multiplayer.get_remote_sender_id())


# A full silo's row alone is over 100 KB, and Steam takes no message over 512.
func send_builds(id: int, adds: Array, removes: Array) -> void:
	var p := pack([adds, removes])
	var n := ceili(float(p[0].size()) / WORLD_CHUNK)
	for i in n:
		_rx_builds.rpc_id(id, i, n, p[0].slice(i * WORLD_CHUNK, mini((i + 1) * WORLD_CHUNK, p[0].size())), p[1])


const BUILDS_MAX := 32 << 20   # unpacked, from a guest
var _build_parts := {}   # peer -> the pieces of its message so far

@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_builds(i: int, n: int, piece: PackedByteArray, raw_size: int) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	var from := multiplayer.get_remote_sender_id()
	if i == 0:
		_build_parts[from] = []
	var parts: Array = _build_parts.get(from, [])
	var limit := BUILDS_MAX if is_host else FULL_SYNC_MAX
	if parts.size() != i or n > ceili(float(limit) / WORLD_CHUNK) or piece.size() > WORLD_CHUNK:
		return   # its beginning was for another yard
	parts.append(piece)
	if i < n - 1:
		return
	_build_parts.erase(from)
	var packed := PackedByteArray()
	for part in parts:
		packed.append_array(part)
	var got: Variant = unpack(packed, raw_size, limit)
	if not got is Array or got.size() != 2 or not got[0] is Array or not got[1] is Array:
		return
	_trace("builds", got[0].size())
	if world_sync != null:
		world_sync.on_builds(got[0], got[1], false, true, from)
	perf("rx_builds", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_state_delta(seq: int, delta: Dictionary) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	_trace("state_delta", delta.size())
	if is_host and world_sync != null:
		world_sync.on_state_delta(multiplayer.get_remote_sender_id(), seq, delta)
	perf("rx_state_delta", Time.get_ticks_usec() - _t0_perf)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_state_snap(ack: int, changed: Dictionary) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("state_snap", changed.size())
	if world_sync != null:
		world_sync.on_state_change(ack, changed)
	perf("rx_state_snap", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_tech(id: String, rank: int, paid: bool) -> void:
	if not _in_step():
		return
	_trace("tech")
	if world_sync != null:
		world_sync.on_tech(multiplayer.get_remote_sender_id(), id, rank, paid)


# Packed, and in pieces: one full silo alone is over 100 KB in here, and Steam sends no message of over 512 KB.
const FULL_SYNC_MAX := 256 << 20
var _full_parts: Array = []

func send_full_sync_to(id: int, what: Array) -> void:
	var p := pack(what)
	var n := ceili(float(p[0].size()) / WORLD_CHUNK)
	for i in n:
		_rx_full_sync.rpc_id(id, i, n, p[0].slice(i * WORLD_CHUNK, mini((i + 1) * WORLD_CHUNK, p[0].size())), p[1])


@rpc("authority", "call_remote", "reliable", 0)
func _rx_full_sync(i: int, n: int, piece: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("full_sync", piece.size())
	if i == 0:
		_full_parts.clear()
	_full_parts.append(piece)
	if i < n - 1:
		return
	var packed := PackedByteArray()
	for part in _full_parts:
		packed.append_array(part)
	_full_parts.clear()
	var got: Variant = unpack(packed, raw_size, FULL_SYNC_MAX)
	if world_sync != null and got is Array and got.size() == 4:
		world_sync.on_full_sync(got[0], got[1], got[2], got[3])
	else:
		trace.note("full sync of %d KB not taken" % (raw_size / 1024))
	perf("rx_full_sync", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_new_pile_request(pay_now: bool) -> void:
	if not _in_step():
		return
	_trace("new_pile_request")
	if is_host and world_sync != null:
		world_sync.take_load(pay_now, multiplayer.get_remote_sender_id())


# Host -> everyone: what happened to a loose needle. The host decides who holds
# it, so two players grabbing the same needle cannot both hand it in.
@rpc("authority", "call_remote", "reliable", 3)
func _rx_needle(kind: String, idx: int, pos: Vector3, holder: int, type: int, vel: Vector3) -> void:
	_trace("needle")
	if world_sync != null:
		world_sync.on_needle(kind, idx, pos, holder, type, vel)


# Host -> guests: needles that have got a number, from this one on: [kind, where, taken, owed] each.
@rpc("authority", "call_remote", "reliable", 3)
func _rx_needles_new(from: int, rows: Array) -> void:
	_trace("needles_new", rows.size())
	if world_sync != null:
		world_sync.on_needles_new(from, rows)


# Guest -> host: a guest picked a needle up, put it down or used it up.
@rpc("any_peer", "call_remote", "reliable", 3)
func _rx_needle_req(kind: String, idx: int, pos: Vector3, type: int, vel: Vector3) -> void:
	if not _in_step():
		return
	_trace("needle_req")
	if is_host and world_sync != null:
		world_sync.on_needle_req(multiplayer.get_remote_sender_id(), kind, idx, pos, type, vel)


# Guest -> host: a needle taken out of a scanner drawer ("take") or put back ("put"). Same channel
# as _rx_needle_req, so it lands before the needle's own spawn and claim.
@rpc("any_peer", "call_remote", "reliable", 3)
func _rx_bank_req(key: String, kind: String, entry: Variant) -> void:
	if not _in_step():
		return
	_trace("bank_req")
	if is_host and world_sync != null and world_sync.machines_sync != null:
		world_sync.machines_sync.on_bank_req(multiplayer.get_remote_sender_id(), key, kind, entry)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_event(kind: String, data: Dictionary) -> void:
	if not _in_step():
		return
	_trace("event", data.size())
	if world_sync != null:
		world_sync.on_event(multiplayer.get_remote_sender_id(), kind, data)


# ---------------------------------------------------------------- loose items

func _props() -> Node:
	if world_sync == null:
		return null
	return world_sync.props_sync


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_add(id: int, item_id: String, xf: Transform3D, state: Dictionary) -> void:
	if not _in_step():
		return
	_trace("prop_add", state.size())
	var p := _props()
	if p != null:
		p.on_add(multiplayer.get_remote_sender_id(), id, item_id, xf, state)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_del(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("prop_del", ids.size())
	var p := _props()
	if p != null:
		p.on_del(ids)


# The host: these items are gone, and why (belt_eaten, machine, sold, despawn, picked, other).
# Like _rx_prop_del (which a guest uses for its own), with the reason for the item log.
@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_del_why(ids: PackedInt64Array, why: String) -> void:
	_trace("prop_del", ids.size())
	var p := _props()
	if p != null:
		p.on_del(ids, why)


# The host: these items went onto one of its belts and are rows now. Like _rx_prop_del, but
# a guest keeps showing each until the row arrives (mp_props.on_boarded).
@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_boarded(ids: PackedInt64Array) -> void:
	_trace("prop_boarded", ids.size())
	var p := _props()
	if p != null:
		p.on_boarded(ids)


# Plain unreliable, like _rx_pose; the stamp keeps them in order.
@rpc("any_peer", "call_remote", "unreliable", 2)
func _rx_prop_move(stamp: int, rows: PackedByteArray) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	_trace("prop_move", rows.size())
	var p := _props()
	if p != null:
		p.on_move(multiplayer.get_remote_sender_id(), stamp, rows)
	perf("rx_prop_move", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_state(ids: PackedInt64Array, states: Array) -> void:
	if not _in_step():
		return
	_trace("prop_state", ids.size())
	var p := _props()
	if p != null:
		p.on_state(multiplayer.get_remote_sender_id(), ids, states)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_claim(id: int) -> void:
	if not _in_step():
		return
	_trace("prop_claim")
	var p := _props()
	if p != null:
		p.on_claim(multiplayer.get_remote_sender_id(), id)


# A log starts on every PC at once, so they show the same moment.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_report_mark(mark: String, why: String, unix: float) -> void:
	if not _known():
		return
	if reporter != null:
		reporter.call("on_mark", mark, why, unix, multiplayer.get_remote_sender_id())


# A guest took something off a belt (see mp_props._watch_aim).
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_belt_take(id: int, kind: int, at: Vector3, seq: int, needle: int, strands: int, box: int) -> void:
	if not _in_step():
		return
	_trace("belt_take")
	var p := _props()
	if p != null and is_host:
		p.on_belt_take(id, kind, at, seq, needle, strands, box, multiplayer.get_remote_sender_id())


# The host: this item does not exist any more.
@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_gone(id: int) -> void:
	_trace("prop_gone")
	var p := _props()
	if p != null:
		p.on_gone(id)


# A bucket's old owner: what it really held as it changed hands.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_fill(id: int, stored: int, scrap: Array) -> void:
	if not _in_step():
		return
	_trace("prop_fill")
	var p := _props()
	if p != null:
		p.on_fill(id, stored, scrap)


# Hay a player's vac counted into their copy of a container that is not theirs.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_hay(id: int, n: int, at: Vector3) -> void:
	if not _in_step():
		return
	_trace("prop_hay")
	var p := _props()
	if p != null:
		p.on_hay(id, n, at)


# Where an item came to rest, once more and reliably (moves can get lost).
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_rest(ids: PackedInt64Array, xfs: Array) -> void:
	if not _in_step():
		return
	_trace("prop_rest", ids.size())
	var p := _props()
	if p != null:
		p.on_rest(multiplayer.get_remote_sender_id(), ids, xfs)


# Guest -> host: straws of the guest's that landed on pile `id`, which is not the guest's own.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_pile_feed(id: int, strands: int, at: Vector3) -> void:
	if not _in_step():
		return
	_trace("pile_feed")
	var p := _props()
	if p != null and is_host:
		p.on_pile_feed(multiplayer.get_remote_sender_id(), id, strands, at)


# A guest's belt took one of its items. Only the host's belts count, so the
# host puts its own copy down there instead.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_board(id: int, xf: Transform3D) -> void:
	if not _in_step():
		return
	_trace("prop_board")
	var p := _props()
	if p != null and is_host:
		p.on_board(multiplayer.get_remote_sender_id(), id, xf)


# A guest's wheelbarrow wants into the dump hatch at `at`. Same channel as _rx_prop_drop, which
# hands it over just before.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_hatch_load(id: int, at: Vector3) -> void:
	if not _in_step():
		return
	_trace("hatch_load")
	var p := _props()
	if p != null and is_host:
		p.on_hatch_load(multiplayer.get_remote_sender_id(), id, at)

# A guest let go of one of its items. Machines, belts, hoppers and the contract truck run on the host,
# so the host takes it over with the same speed and spin, and everyone sees the host's copy.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_drop(id: int, xf: Transform3D, vel: Vector3, spin: Vector3) -> void:
	if not _in_step():
		return
	_trace("prop_drop")
	var p := _props()
	if p != null and is_host:
		p.on_drop(multiplayer.get_remote_sender_id(), id, xf, vel, spin)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_want(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("prop_want", ids.size())
	var p := _props()
	if p != null:
		p.on_want(multiplayer.get_remote_sender_id(), ids)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_census(ids: PackedInt64Array, have: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("prop_census", ids.size())
	var p := _props()
	if p != null:
		p.on_census(multiplayer.get_remote_sender_id(), ids, have)


# The host: who owns this item, when two claims crossed or somebody asked.
@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_owner(id: int, owner: int) -> void:
	_trace("prop_owner")
	var p := _props()
	if p != null:
		p.on_owner(id, owner)


# Somebody is not sure who owns these items: the host says.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_prop_ask(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("prop_ask", ids.size())
	var p := _props()
	if p != null and is_host:
		p.on_ask(multiplayer.get_remote_sender_id(), ids)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_reset(first: bool, ids: PackedInt64Array, owners: PackedInt32Array, entries: Array) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("prop_reset", ids.size())
	var p := _props()
	if p != null:
		p.on_reset(first, ids, owners, entries)
	perf("rx_prop_reset", Time.get_ticks_usec() - _t0_perf)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_prop_reset_end() -> void:
	_trace("prop_reset_end")
	var p := _props()
	if p != null:
		p.on_reset_end()


@rpc("authority", "call_remote", "reliable", 0)
func _rx_belts(packed: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("belts", packed.size())
	if world_sync == null or world_sync.belts_sync == null:
		return
	world_sync.belts_sync.on_belts(packed, raw_size)
	perf("rx_belts", Time.get_ticks_usec() - _t0_perf)


# A guest with belt replay asks for the belt stream: the host then sends it _rx_belt_stream right
# after its belts step instead of _rx_belts. Reliable, because a lost word makes rows blink for a
# step, and on a channel of its own, so nothing else waits behind it.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_belt_stream_ask(on: bool) -> void:
	if not _in_step():
		return
	if not is_host or world_sync == null or world_sync.belts_sync == null:
		return
	world_sync.belts_sync.stream_ask(multiplayer.get_remote_sender_id(), on)


@rpc("authority", "call_remote", "reliable", 5)
func _rx_belt_stream(packed: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	if world_sync == null or world_sync.belts_sync == null:
		return
	world_sync.belts_sync.on_belt_stream(packed, raw_size)
	perf("rx_belt_stream", Time.get_ticks_usec() - _t0_perf)


# ---------------------------------------------------------------- machines

# unreliable for the same reason as poses; the 2 s full refresh on the
# reliable channel puts right anything a lost packet missed
@rpc("authority", "call_remote", "unreliable", 0)
func _rx_machines(packed: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("machines", packed.size())
	if world_sync == null or world_sync.machines_sync == null:
		return
	world_sync.machines_sync.on_poses(packed, raw_size)
	perf("rx_machines", Time.get_ticks_usec() - _t0_perf)


# The same, for the periodic full refresh and batches too big for one packet: a lost fragment would
# drop the whole batch on the unreliable channel. Channel 1 else only carries the world at join time.
@rpc("authority", "call_remote", "reliable", 1)
func _rx_machines_big(packed: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	_trace("machines_big", packed.size())
	if world_sync == null or world_sync.machines_sync == null:
		return
	world_sync.machines_sync.on_poses(packed, raw_size)
	perf("rx_machines_big", Time.get_ticks_usec() - _t0_perf)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_machine_fields(packed: PackedByteArray, raw_size: int) -> void:
	var _t0_perf := Time.get_ticks_usec()
	var batch: Variant = unpack(packed, raw_size)
	if not (batch is Dictionary):
		return
	_trace("machine_fields", batch.size())
	if world_sync == null or world_sync.machines_sync == null:
		return
	world_sync.machines_sync.on_fields(batch)
	perf("rx_machine_fields", Time.get_ticks_usec() - _t0_perf)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_rigs(rows: Dictionary) -> void:
	_trace("rigs", rows.size())
	if world_sync != null and world_sync.rigs_sync != null:
		world_sync.rigs_sync.on_rows(rows)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_lines(lines: Dictionary) -> void:
	if not _in_step():
		return
	_trace("lines", lines.size())
	if world_sync != null:
		world_sync.on_lines(lines)


@rpc("any_peer", "call_remote", "unreliable", 0)
func _rx_sounds(rows: PackedFloat32Array) -> void:
	var from := multiplayer.get_remote_sender_id()
	if not _in_step() or (not is_host and from != 1):
		return
	_trace("sounds", rows.size())
	if sounds != null:
		sounds.on_rows(from, rows)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_rig_drive(key: String, what: Array) -> void:
	if not _in_step():
		return
	_trace("rig_drive", 1)
	if is_host and world_sync != null and world_sync.rigs_sync != null:
		world_sync.rigs_sync.on_drive(multiplayer.get_remote_sender_id(), key, what)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_rig_answer(what: Array) -> void:
	_trace("rig_answer", 1)
	if world_sync != null and world_sync.rigs_sync != null:
		world_sync.rigs_sync.on_answer(what)


# A guest worked a machine's panel. The machine runs on the host, so the host
# is the only one that acts on this; everyone else hears about it in the next
# field tick like any other change.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_machine_edit(batch: Dictionary) -> void:
	if not _in_step():
		return
	_trace("machine_edit", batch.size())
	if not is_host or world_sync == null or world_sync.machines_sync == null:
		return
	world_sync.machines_sync.on_edit(multiplayer.get_remote_sender_id(), batch)


# A piece of a paint board's drawing; boards_sync puts the pieces together.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_board(key: String, id: int, i: int, n: int, raw_size: int, piece: PackedByteArray) -> void:
	if not _in_step():
		return
	_trace("board", piece.size())
	if world_sync == null or world_sync.boards_sync == null:
		return
	world_sync.boards_sync.on_piece(key, id, i, n, raw_size, piece)


# Which item waits at which belt door.
@rpc("authority", "call_remote", "reliable", 0)
func _rx_port_items(items: Array) -> void:
	_trace("door_items", items.size())
	if world_sync == null or world_sync.doors_sync == null:
		return
	world_sync.doors_sync.on_items(items)


@rpc("authority", "call_remote", "reliable", 0)
func _rx_contract(state: Dictionary) -> void:
	_trace("contract", state.size())
	if world_sync == null or world_sync.contracts_sync == null:
		return
	world_sync.contracts_sync.on_state(state)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_contract_sign(id: String) -> void:
	if not _in_step():
		return
	if world_sync == null or world_sync.contracts_sync == null:
		return
	world_sync.contracts_sync.on_sign(id)


# ---------------------------------------------------------------- loose straw

func _straws() -> Node:
	if world_sync == null:
		return null
	return world_sync.strands_sync


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_add(adds: Array) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	_trace("straw_add", adds.size())
	var s := _straws()
	if s != null:
		s.on_add(multiplayer.get_remote_sender_id(), adds)
	perf("rx_straw_add", Time.get_ticks_usec() - _t0_perf)


# Plain unreliable, like _rx_prop_move.
@rpc("any_peer", "call_remote", "unreliable", 2)
func _rx_straw_move(stamp: int, ids: PackedInt64Array, rows: PackedFloat32Array) -> void:
	if not _in_step():
		return
	var _t0_perf := Time.get_ticks_usec()
	_trace("straw_move", ids.size())
	var s := _straws()
	if s != null and s.in_order(multiplayer.get_remote_sender_id(), stamp):
		s.on_move(ids, rows)
	perf("rx_straw_move", Time.get_ticks_usec() - _t0_perf)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_del(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("straw_del", ids.size())
	var s := _straws()
	if s != null:
		s.on_del(ids)


# Somebody lacks these straws of ours (joined late, or could not make them).
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_want(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("straw_want", ids.size())
	var s := _straws()
	if s != null:
		s.on_want(multiplayer.get_remote_sender_id(), ids)


# Where a straw came to rest, once more and reliably (moves can get lost).
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_rest(ids: PackedInt64Array, rows: PackedFloat32Array) -> void:
	if not _in_step():
		return
	_trace("straw_rest", ids.size())
	var s := _straws()
	if s != null:
		s.on_move(ids, rows)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_census(ids: PackedInt64Array) -> void:
	if not _in_step():
		return
	_trace("straw_census", ids.size())
	var s := _straws()
	if s != null:
		s.on_census(multiplayer.get_remote_sender_id(), ids)


# Guest -> host: one of the guest's straws went onto a belt at `at`.
@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_board(sid: int, at: Vector3) -> void:
	if not _in_step():
		return
	_trace("straw_board")
	var s := _straws()
	if s != null and is_host:
		s.on_board(multiplayer.get_remote_sender_id(), sid, at)


@rpc("any_peer", "call_remote", "reliable", 0)
func _rx_straw_claim(sid: int) -> void:
	if not _in_step():
		return
	_trace("straw_claim")
	var s := _straws()
	if s != null:
		s.on_claim(multiplayer.get_remote_sender_id(), sid)


# ---------------------------------------------------------------- settings

var _custom_name := ""  # a name typed in the panel; empty = use the Steam name


# ConfigFile.save() empties the file first: on a full disk everything in it would be gone.
static func save_cfg(c: ConfigFile, path: String) -> bool:
	# (it says OK on a full disk too)
	if c.save(path + ".part") != OK or FileAccess.get_file_as_string(path + ".part") != c.encode_to_text():
		DirAccess.remove_absolute(path + ".part")
		return false
	return DirAccess.rename_absolute(path + ".part", path) == OK


static func load_cfg(c: ConfigFile, path: String) -> bool:
	# (without the file: the game went down between taking the old one away and putting this one there)
	return c.load(path if FileAccess.file_exists(path) else path + ".part") == OK


func _load_settings() -> void:
	var c := ConfigFile.new()
	if load_cfg(c, SETTINGS_PATH):
		_custom_name = str(c.get_value("mp", "custom_name", ""))
		public_told = bool(c.get_value("mp", "public_told", false))
		belt_replay_off = bool(c.get_value("mp", "belt_replay_off", false))
		belt_smooth = bool(c.get_value("mp", "belt_smooth", true))
		crew_achievements = bool(c.get_value("mp", "crew_achievements", false))
		guests_debug = bool(c.get_value("mp", "guests_debug", false))
		var b: Variant = c.get_value("bans", "list", {})
		bans = b if b is Dictionary else {}
	# the Steam persona replaces this once Steam is up (see _start_steam); the
	# slower lookup in default_name() only runs when Steam is not available
	var user := OS.get_environment("USERNAME").substr(0, 24)
	my_name = _custom_name if _custom_name != "" else (user if user != "" else t("default_name"))


func _save_settings() -> void:
	var c := ConfigFile.new()
	c.set_value("mp", "custom_name", _custom_name)
	c.set_value("mp", "public_told", public_told)
	c.set_value("mp", "belt_replay_off", belt_replay_off)
	c.set_value("mp", "belt_smooth", belt_smooth)
	c.set_value("mp", "crew_achievements", crew_achievements)
	c.set_value("mp", "guests_debug", guests_debug)
	c.set_value("bans", "list", bans)
	save_cfg(c, SETTINGS_PATH)


var public_told := false  # the note about public servers was read (mp_ui show_public_notice)

# A guest replays the host's belts whenever smooth belts are on and the belt core is there.
# belt_replay_off is a test switch only, no button.
var belt_replay_off := false
var belt_replay: bool:
	get:
		return belt_smooth and not belt_replay_off
var belt_smooth := true      # smooth belt drawing on this PC, visual only
var belt_draw: Node = null
var belt_show: Node = null   # the host's belt rows drawn by us, on a guest


func set_belt_smooth(on: bool) -> void:
	belt_smooth = on
	_save_settings()


var crew_achievements := false


func set_crew_achievements(on: bool) -> void:
	crew_achievements = on
	_save_settings()


var guests_debug := false  # host: may guests open the F6 debug menu here?


func set_guests_debug(on: bool) -> void:
	guests_debug = on
	_save_settings()


func set_belt_replay(on: bool) -> void:
	belt_replay_off = not on
	_save_settings()


func set_public_told() -> void:
	public_told = true
	_save_settings()


# Called by the panel when the player edits the name field.
func set_player_name(n: String) -> void:
	n = n.strip_edges().substr(0, 24)
	if n == "":
		return
	my_name = n
	_custom_name = "" if n == default_name() else n
	_save_settings()


func default_name() -> String:
	var steam := steam_name()
	if steam != "":
		return steam.substr(0, 24)
	var user := OS.get_environment("USERNAME")
	return user.substr(0, 24) if user != "" else t("default_name")


# The game's own version text ("V66 Early Access V20.4 full"), "" when the build has none.
func game_text() -> String:
	var cfg := get_node_or_null("/root/Cfg")
	if cfg != null and cfg.has_method("build_string"):
		return str(cfg.call("build_string"))
	return ""


# Two game versions do not have the same buildings. Only a note: Steam does not update both PCs at once.
func _check_game() -> void:
	if not (_host_game is Dictionary):
		return
	var host_build := str(_host_game.get("build", ""))
	var host_text := str(_host_game.get("text", ""))
	var build := game_build()
	var text := game_text()
	var same := host_build == build
	if host_build == "" or build == "":
		same = host_text == "" or text == "" or host_text == text
	if same:
		return
	var theirs := _short_version(host_text, host_build)
	var ours := _short_version(text, build)
	trace.note("game version differs: host %s, here %s" % [theirs, ours])
	ui.notify(t("game_differs") % [theirs, ours])


# "V66 Early Access V20.4 full" + "27482856" -> "V20.4 (27482856)"
func _short_version(text: String, build: String) -> String:
	var found := RegEx.create_from_string("V\\d+\\.\\d+(?:\\.\\d+)?").search_all(text)
	var v := found[-1].get_string() if not found.is_empty() else text
	if build != "":
		return "%s (%s)" % [v, build] if v != "" else build
	return v if v != "" else "?"


# The tick the game's belts count in (run.stepped_tick, lead_seconds). Builds from 20 December 2026
# on step the factory once per drawn frame with a clock of its own; before, it was the physics frame.
var _belt_clock: Variant = null

func _find_belt_clock() -> Variant:
	if _belt_clock == null:
		var s := _game_class("FactoryClock")
		_belt_clock = s if s != null and s.has_script_method("now_tick") else false
	return _belt_clock


func belt_tick() -> int:
	var c: Variant = _find_belt_clock()
	return int(c.call("now_tick")) if c is Script else Engine.get_physics_frames()


# true: the factory's steps follow this PC's frame rate, so no two PCs count the same ticks
func belt_steps_by_frame() -> bool:
	var c: Variant = _find_belt_clock()
	return c is Script and c.get("frame_step") == true


# The game's Steam build id ("26646592"): from the appmanifest next to steamapps/common, else from
# Steam itself once it is up; "" while it cannot be known yet. Test copies can pretend another build
# with the environment variable NP_GAME_BUILD.
var _build_cache: Variant = null

func game_build() -> String:
	if _build_cache != null:
		return _build_cache
	var fake := OS.get_environment("NP_GAME_BUILD").strip_edges()
	if fake != "":
		_build_cache = fake
		return fake
	var acf := OS.get_executable_path().get_base_dir().get_base_dir().get_base_dir() + "/appmanifest_5160800.acf"
	if FileAccess.file_exists(acf):
		var hit := RegEx.create_from_string("\"buildid\"\\s+\"(\\d+)\"").search(FileAccess.get_file_as_string(acf))
		if hit != null:
			_build_cache = hit.get_string(1)
			return _build_cache
	if steam != null and int(steam.get("steam_id")) != 0 and Engine.has_singleton("Steam"):
		var st: Object = Engine.get_singleton("Steam")
		if st.has_method("getAppBuildId"):
			var b: Variant = st.call("getAppBuildId")
			if (b is int or b is float) and int(b) > 0:
				_build_cache = str(int(b))
				return _build_cache
	return ""


var _steam_name_cache: Variant = null

# Without the Steam API: the persona name Steam keeps on disk (config/loginusers.vdf), of the
# MostRecent account, else of the newest login.
func steam_name() -> String:
	if _steam_name_cache != null:
		return _steam_name_cache
	_steam_name_cache = ""
	var roots: Array[String] = []
	var out: Array = []
	if OS.execute("reg", ["query", "HKCU\\Software\\Valve\\Steam", "/v", "SteamPath"], out) == 0 and not out.is_empty():
		var rx := RegEx.create_from_string("SteamPath\\s+REG_SZ\\s+(.+)")
		var hit := rx.search(str(out[0]))
		if hit != null:
			roots.append(hit.get_string(1).strip_edges())
	var pf := OS.get_environment("ProgramFiles(x86)")
	if pf != "":
		roots.append(pf.replace("\\", "/") + "/Steam")
	for root in roots:
		var f := FileAccess.open(root + "/config/loginusers.vdf", FileAccess.READ)
		if f == null:
			continue
		var text := f.get_as_text()
		f.close()
		var best := ""
		var best_stamp := -1
		var block_rx := RegEx.create_from_string("\"\\d+\"\\s*\\{([^}]*)\\}")
		var name_rx := RegEx.create_from_string("\"PersonaName\"\\s*\"([^\"]*)\"")
		var stamp_rx := RegEx.create_from_string("\"Timestamp\"\\s*\"(\\d+)\"")
		var recent_rx := RegEx.create_from_string("\"MostRecent\"\\s*\"1\"")
		for b in block_rx.search_all(text):
			var body := b.get_string(1)
			var n := name_rx.search(body)
			if n == null:
				continue
			var stamp := 0
			var s := stamp_rx.search(body)
			if s != null:
				stamp = int(s.get_string(1))
			if recent_rx.search(body) != null:
				stamp = 1 << 62
			if stamp > best_stamp:
				best_stamp = stamp
				best = n.get_string(1)
		if best != "":
			_steam_name_cache = best
			break
	return _steam_name_cache


# ---------------------------------------------------------------- guest backups
# Only the host saves. So a guest writes its synced copy of the shared world, in the game's own save
# format, every few minutes and once more when the host goes away. The newest BACKUP_KEEP are kept.
const BACKUP_DIR := "user://crew_backups"
const BACKUP_EVERY := 300.0
const BACKUP_KEEP := 5
var _backup_t := 0.0
var _backup_host := ""     # the host's name, kept: it leaves the player list before host_left


func _backup_tick(delta: float) -> void:
	if is_host or phase != Phase.IN_WORLD or world_sync == null:
		_backup_t = 0.0
		return
	if players.has(1):
		_backup_host = player_name(1)
	_backup_t += delta
	if _backup_t >= BACKUP_EVERY:
		_backup_t = 0.0
		backup_world("periodic")


# Returns the file written, or "" when there was nothing to keep or it failed.
func backup_world(why: String) -> String:
	# LOADING: a newer world is on its way, this one is still whole
	if is_host or not phase in [Phase.IN_WORLD, Phase.LOADING] or _own_yard or world_sync == null \
	or not is_instance_valid(world_sync.world):
		return ""
	factory_join()
	# 0: for ourselves, with our own vac's hay and hose outlet
	var payload: Variant = world_sync.build_payload(0)
	if not (payload is Dictionary):
		trace.note("backup (%s): no world to keep" % why)
		return ""
	var host := player_name(1) if players.has(1) else _backup_host
	if host == "":
		host = t_or("backup_host_unknown", "host")
	if payload.get("meta") is Dictionary:
		payload["meta"]["name"] = "Co-op backup (%s)" % host
	payload["mp_pictures"] = world_sync.board_pictures()
	DirAccess.make_dir_recursive_absolute(BACKUP_DIR)
	var stamp := Time.get_datetime_string_from_system(false).replace(":", "-").replace("T", "_")
	var path := "%s/%s_%s.save" % [BACKUP_DIR, stamp, why]
	var f := FileAccess.open(path + ".part", FileAccess.WRITE)
	if f == null:
		trace.note("backup (%s): cannot write %s (error %d)" % [why, path, FileAccess.get_open_error()])
		return ""
	var written := f.store_var(payload, true) and f.get_error() == OK
	f.close()
	if not written or DirAccess.rename_absolute(path + ".part", path) != OK:
		DirAccess.remove_absolute(path + ".part")
		trace.note("backup (%s): could not be written whole, is the disk full?" % why)
		return ""
	trace.note("backup (%s): %s" % [why, path])
	print("[MPMod] world backup written: %s" % path)
	_prune_backups()
	return path


# Backup file names, oldest first. By when they were written: the time in the names jumps back in autumn.
func backup_files() -> Array:
	var names: Array = []
	if not DirAccess.dir_exists_absolute(BACKUP_DIR):
		return names
	for n in DirAccess.get_files_at(BACKUP_DIR):
		if n.ends_with(".save"):
			names.append([FileAccess.get_modified_time(BACKUP_DIR + "/" + n), n])
	names.sort()
	return names.map(func(e: Array) -> String: return e[1])


func _prune_backups() -> void:
	var names := backup_files()
	while names.size() > BACKUP_KEEP:
		DirAccess.remove_absolute(BACKUP_DIR + "/" + str(names.pop_front()))


# Writes the newest backup into a free save slot with the game's own writer (never over an
# existing save). Returns the line the panel shows.
func restore_latest_backup() -> String:
	if active():
		return t_or("backup_busy", "Leave the co-op session first.")
	var names := backup_files()
	if names.is_empty():
		return t_or("backup_none", "No backups yet.")
	var failed := t_or("backup_failed", "Could not restore the backup (%s).")
	var path := ""
	var payload: Variant = null
	while not payload is Dictionary and not names.is_empty():
		path = BACKUP_DIR + "/" + str(names.pop_back())
		var f := FileAccess.open(path, FileAccess.READ)
		if f != null:
			payload = f.get_var(true)
			f.close()
	if not (payload is Dictionary):
		return failed % "damaged"
	var pictures: Variant = payload.get("mp_pictures")
	payload.erase("mp_pictures")
	for m in ["use_player_saves", "next_free_slot", "has_save", "slot_path", "write_file"]:
		if not SaveManager.has_method(m):
			return failed % ("game has no " + m)
	SaveManager.call("use_player_saves")
	var slot := int(SaveManager.call("next_free_slot"))
	if slot < 0 or bool(SaveManager.call("has_save", slot)):
		return failed % "no free slot"
	var target := str(SaveManager.call("slot_path", slot))
	SaveManager.call("write_file", target, payload)
	if SaveManager.has_method("_forget_summary"):
		SaveManager.call("_forget_summary", slot)
	if not FileAccess.file_exists(target):
		return failed % "write"
	# the slot may have held a game before: its countdown and prize are not this one's
	_forget_slot(slot)
	var pf := get_node_or_null("/root/Profile")
	if pf != null and pf.has_method("save_profile"):
		pf.save_profile()
	if pictures is Dictionary and not pictures.is_empty():
		var dir := "user://paintings/slot_%d" % slot
		DirAccess.make_dir_recursive_absolute(dir)
		for key in pictures:
			var png := FileAccess.open("%s/board_%s.png" % [dir, str(key).validate_filename()], FileAccess.WRITE)
			if png != null and pictures[key] is PackedByteArray:
				png.store_buffer(pictures[key])
	trace.note("backup restored: %s -> slot %d" % [path, slot])
	return t_or("backup_done", "Saved as a new game in slot %d. Load it with LOAD GAME, then host.") % (slot + 1)   # as the game counts them
