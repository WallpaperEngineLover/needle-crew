extends Node

# Small things of the yard that everybody sees and works: the warehouse door, the yard gate, gates built into fences,
# the hatch of the ending, a fire somebody has lit. And the tools a guest has got hold of: they are on that guest's own
# bar only, so they are kept over a new load of the world, and left in the yard when the guest goes.

const TICK := 0.2
const GATES_EVERY_MS := 2000
const SETTLE_MS := 4000     # a door on its way after a word of ours or theirs: not read
const FIRE_MAX_S := 90.0    # its end never came

var mp: Node
var world: Node
var builds: Node
var _t := 0.0
var _seen := {}      # door -> open or not, as last said or heard
var _settling := {}  # door -> msec until it is left alone
var _early := {}     # door we do not have (yet) -> [open, msec]
const EARLY_MS := 6000
var _gates := {}     # name -> gate
var _gates_at := -100000
var _hatch: Node = null
var _hatch_by_word := false
var _burning := false
var _burns_at := Vector3.ZERO
var _fires := {}     # peer -> [the fire we show for it, strands burned, seconds]
var _kits := {}      # host: guest -> tools it got since it came in
var _kit_names := {}   # who that is: one who has left has no name any more
var _kit_said := false


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	builds = world.get("builds")
	# as it is now: by the time we are taken down the session and the slot are others
	if (mp.is_host or not mp.active() or mp._own_yard) and int(SaveManager.current_slot) != mp.SESSION_SLOT:
		_notes_slot = int(SaveManager.current_slot)
		_save_path = SaveManager.slot_path(_notes_slot)
	if GameState.has_signal("tools_changed"):
		GameState.tools_changed.connect(_on_tools_changed)
	var dialog: Variant = world.get("sell_all_dialog")
	if is_instance_valid(dialog) and world.has_method("_take_the_yard_sale") and dialog.confirmed.is_connected(world._take_the_yard_sale):
		# what goes in the clearance sale is sold by us, also the things that are somebody else's
		dialog.confirmed.disconnect(world._take_the_yard_sale)
		dialog.confirmed.connect(_sell_the_yard)
	var needles: Variant = world.get("needle_panel")
	if is_instance_valid(needles) and world.has_method("_return_loose_needles") and needles.return_requested.is_connected(world._return_loose_needles):
		needles.return_requested.disconnect(world._return_loose_needles)
		needles.return_requested.connect(_return_needles)
	var loads: Variant = world.get("load_panel")
	if is_instance_valid(loads) and world.has_method("_deliver_new_pile") and loads.order_requested.is_connected(world._deliver_new_pile):
		loads.order_requested.disconnect(world._deliver_new_pile)
		loads.order_requested.connect(_order_load)
	# a needle our own copy of a machine takes is not lost: the host has it, and burying another would be one too many
	if mp.active() and not mp.is_host and world.has_method("_on_needle_lost") and GameState.needle_lost.is_connected(world._on_needle_lost):
		GameState.needle_lost.disconnect(world._on_needle_lost)
	_watch_hatch()
	_read_notes()
	_on_tools_changed()


func shutdown() -> void:
	# SAVE AND EXIT: the file may still be on its way
	if _notes_slot >= 0 and (_save_time() != _saved_at or (SaveManager.has_method("is_writing") and SaveManager.is_writing())):
		_write_notes()
	if GameState.has_signal("tools_changed") and GameState.tools_changed.is_connected(_on_tools_changed):
		GameState.tools_changed.disconnect(_on_tools_changed)
	var dialog: Variant = world.get("sell_all_dialog") if is_instance_valid(world) else null
	if is_instance_valid(dialog) and dialog.confirmed.is_connected(_sell_the_yard):
		dialog.confirmed.disconnect(_sell_the_yard)
		dialog.confirmed.connect(world._take_the_yard_sale)
	var needles: Variant = world.get("needle_panel") if is_instance_valid(world) else null
	if is_instance_valid(needles) and needles.return_requested.is_connected(_return_needles):
		needles.return_requested.disconnect(_return_needles)
		needles.return_requested.connect(world._return_loose_needles)
	var loads: Variant = world.get("load_panel") if is_instance_valid(world) else null
	if is_instance_valid(loads) and loads.order_requested.is_connected(_order_load):
		loads.order_requested.disconnect(_order_load)
		loads.order_requested.connect(world._deliver_new_pile)
	if is_instance_valid(_options) and is_instance_valid(_options._sweep_button) and _options._sweep_button.pressed.is_connected(_on_sweep):
		_options._sweep_button.pressed.disconnect(_on_sweep)
		_options._sweep_button.pressed.connect(_options._on_sweep_pressed)
	if is_instance_valid(_hatch) and _hatch.key_turned.is_connected(_on_key_turned):
		_hatch.key_turned.disconnect(_on_key_turned)
	for pid in _fires.keys():
		_put_out(pid)


# made anew when the warehouse grows
func _fence() -> Node:
	var shed: Variant = world.get("warehouse")
	var fence: Variant = shed.yard_fence() if is_instance_valid(shed) and shed.has_method("yard_fence") else null
	return fence if is_instance_valid(fence) else null


func _is_guest() -> bool:
	return mp.active() and mp.linked() and not mp.is_host


# RETURN NEEDLES TO THE STACK: buried by one game only, the host's.
func _return_needles() -> void:
	if _is_guest():
		mp._rx_event.rpc_id(1, "return_needles", {})
	else:
		_bury_needles()


# Not one in a thing somebody else has in the hands: only their own copy counts, and that keeps it.
func _bury_needles() -> void:
	var ps: Node = mp.world_sync.props_sync if is_instance_valid(mp.world_sync) else null
	if ps == null or ps.props == null or not mp.active():
		world._return_loose_needles()
		return
	var items: Array = ps.props.items
	var away: Array = items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and int(ps._owner.get(int(it.get_meta("mp_id", 0)), 1)) != 1)
	for it in away:
		items.erase(it)
	world._return_loose_needles()
	for it in away:
		if is_instance_valid(it):
			items.append(it)


# Host: for a guest. What our own player has in the hand or the vac was not on that button.
func _return_for_guest() -> void:
	var live: Variant = world.get("live")
	if live == null or not world.has_method("_return_loose_needles"):
		return
	var bodies: Dictionary = mp.world_sync._needle_bodies()
	var ours: Array = mp.world_sync._held_needles().keys().filter(func(idx: int) -> bool: return bodies.has(idx)).map(func(idx: int) -> RigidBody3D: return bodies[idx])
	for b in ours:
		live.needles.erase(b)
	_bury_needles()
	for b in ours:
		if is_instance_valid(b):
			live.needles.append(b)


# CLEAR THE FLOOR in the options: on a guest nearly everything is somebody else's, and the game leaves that alone.
var _options: Node = null
var _options_at := 0

func _watch_options() -> void:
	var now := Time.get_ticks_msec()
	if now - _options_at < 1000 or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return
	_options_at = now
	if is_instance_valid(_options):   # the page can have been made anew, with a new button
		if is_instance_valid(_options._sweep_button) and not _options._sweep_button.pressed.is_connected(_on_sweep):
			_hook_sweep()
		return
	for layer in world.get_children():
		if not (layer is CanvasLayer or layer is Control):
			continue
		for n in layer.find_children("*", "Control", true, false):
			if n.get_script() is Script and String(n.get_script().get_global_name()) == "OptionsPanel" and is_instance_valid(n.get("_sweep_button")) \
			and n.has_method("_on_sweep_pressed") and n._sweep_button.pressed.is_connected(n._on_sweep_pressed):
				_options = n
				_hook_sweep()
				return


func _hook_sweep() -> void:
	var button: Button = _options._sweep_button
	if button.pressed.is_connected(_options._on_sweep_pressed):
		button.pressed.disconnect(_options._on_sweep_pressed)
	button.pressed.connect(_on_sweep)


# Everybody's own loose straw: a copy is left alone.
func _sweep_straw() -> void:
	var live: Variant = world.get("live")
	if live != null and live.has_method("sweep_floor"):
		live.sweep_floor()


func _on_sweep() -> void:
	var panel := _options
	if not is_instance_valid(panel):
		return
	if not _is_guest() or not bool(panel._sweep_armed):
		if mp.active() and mp.linked() and bool(panel._sweep_armed):
			mp.world_sync.props_sync.drop_marks()
			mp._rx_event.rpc("swept", {})
		panel._on_sweep_pressed()
		return
	mp._rx_event.rpc_id(1, "sweep", {})
	panel._disarm_sweep()
	panel._say_sweep(mp.t_or("sweep_sent", "The host's game puts everything back on the pile."), Color(0.7, 0.73, 0.79))


# A guest only asks for a new load, or it would be paid for on two PCs. It comes to everybody with the host's yard.
func _order_load(pay_now: bool) -> void:
	if not mp.active():
		world._deliver_new_pile(pay_now)
		return
	if mp.is_host:
		mp.world_sync.take_load(pay_now)
		return
	if not GameState.may_order_pile() or (pay_now and not GameState.can_afford(GameState.next_stack_fee())):
		return
	var zone: Variant = world.get("landing_zone")
	if is_instance_valid(zone):
		zone.refresh()
		if zone.is_blocked():
			zone.set_shown(true)
			return
	mp.ui.notify(mp.t("new_pile_client"))
	mp.world_sync._state_tick()   # what we have just earned counts
	mp.to_host(&"_rx_new_pile_request", [pay_now])


func _sell_the_yard() -> void:
	var ps: Node = mp.world_sync.props_sync if is_instance_valid(mp.world_sync) else null
	if ps == null or not mp.active():
		world._take_the_yard_sale()
		return
	# not what somebody else has in the hands
	var items: Array = ps.props.items
	var held: Array = items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and ps.in_hands(it))
	for it in held:
		items.erase(it)
	ps.yard_sale = true
	world._take_the_yard_sale()
	ps.yard_sale = false
	for it in held:
		if is_instance_valid(it):
			items.append(it)


func _process(delta: float) -> void:
	_show_fires(delta)
	_t += delta
	if _t < TICK:
		return
	_t = 0.0
	if not mp.active():   # played on alone: the notes go with the save all the same
		_watch_saves()
		return
	if not mp.linked() or mp.world_sync._frozen:
		return
	_watch_hatch()
	_watch_fire()
	_watch_doors()
	_watch_lamp()
	mp.world_sync.watch_sky()
	if not mp.is_host and mp.kit_base != null:
		mp.note_kit()
		_say_vac()
		if _has_prize() != _prize_said:
			_on_tools_changed()
	_watch_saves()
	_watch_options()


# a guest that comes in
func send_all(pid: int) -> void:
	var open := {}
	var doors := _doors()
	for k in doors:
		open[k] = _is_open(doors[k])
	mp._rx_event.rpc_id(pid, "doors", open)
	if is_instance_valid(_hatch) and _hatch.unlocked:
		mp._rx_event.rpc_id(pid, "hatch", {})
	var sky: Array = mp.world_sync._sky_now()
	if not sky.is_empty() and sky[0]:
		mp._rx_event.rpc_id(pid, "sky", mp.world_sync.sky_word())
	if "board_lamp_off" in GameState:
		mp._rx_event.rpc_id(pid, "lamp", {"off": GameState.board_lamp_off})
	if _burning:
		mp._rx_event.rpc_id(pid, "fire", {"at": _burns_at})


func on_event(from: int, kind: String, data: Dictionary) -> void:
	match kind:
		"doors":
			for k in data:
				_set_door(String(k), bool(data[k]))
			if from == 1 and not _kit_said:
				_kit_said = true
				_on_tools_changed()   # what we said while we were loading was not taken
		"sky":
			mp.world_sync.on_sky(from, data)
		"lamp":
			if data.get("off") is bool and "board_lamp_off" in GameState:
				GameState.board_lamp_off = data["off"]
				_lamp_off = data["off"]
		"hatch":
			_watch_hatch()
			if is_instance_valid(_hatch) and _hatch.has_method("turn_key") and _hatch.is_locked():
				_hatch_by_word = true
				_hatch.turn_key(null)
		"fire":
			if data.get("at") is Vector3:
				_light(from, data["at"])
		"fire_out":
			_put_out(int(data.get("who", from)) if from == 1 else from)
		"return_needles":
			if mp.is_host:
				_return_for_guest()
		"sweep":
			var ps: Variant = world.get("props")
			if mp.is_host and is_instance_valid(ps) and ps.has_method("sweep_floor"):
				mp.world_sync.props_sync.drop_marks()
				ps.sweep_floor()
				_sweep_straw()
				mp._rx_event.rpc("swept", {})
				mp.ui.notify(mp.t_or("sweep_by", "%s cleared the floor.") % mp.player_name(from))
		"swept":
			_sweep_straw()
		"load_comes":
			if from == 1:
				mp.world_sync.hold_for_load()
		"load_off":
			if from == 1:
				mp.world_sync.load_off()
		"load_refused":
			if from == 1:
				mp.ui.notify(mp.t("load_refused"))
		"vac":
			if mp.is_host and data.get("hay") is int:
				_vacs[from] = clampi(data["hay"], 0, VAC_MOST)
				_loose[from] = clampi(data["loose"], 0, LOOSE_MOST) if data.get("loose") is int else 0
				_note(from)
		"take_back":
			if (from == 1 or mp.is_host) and mp.world_sync.props_sync != null:
				mp.world_sync.props_sync.on_take_back(int(data.get("box", 0)), int(data.get("hay", 0)), not data.has("last"))
		"let_out":
			if mp.is_host and data.get("words") is Array:
				mp.world_sync.on_let_out(from, data["words"], int(data.get("straws", 0)), data["belts"] if data.get("belts") is Array else [])
		"kit":
			if mp.is_host and data.get("tools") is Array:
				_kits[from] = data["tools"].slice(0, 20)
				_note(from)


# ---------------------------------------------------------------- doors and gates

func _doors() -> Dictionary:
	var now := Time.get_ticks_msec()
	if now - _gates_at > GATES_EVERY_MS:
		_gates_at = now
		_gates.clear()
		var list: Variant = builds.get("fixtures") if is_instance_valid(builds) else null
		for n in list if list is Array else []:
			if is_instance_valid(n) and n.has_method("is_open") and n.has_method("toggle") and n.is_inside_tree():
				var p: Vector3 = n.global_position
				# (two can hang on the same post)
				_gates["%.1f,%.1f,%.1f %s" % [p.x + 0.0, p.y + 0.0, p.z + 0.0, mp.world_sync._qv(n.global_basis.z + Vector3.ZERO)]] = n
	var out := {}
	for k in _gates:
		if is_instance_valid(_gates[k]):
			out[k] = _gates[k]
	# the truck works these two by itself, on every PC
	var truck: Variant = world.get("truck")
	if not is_instance_valid(truck) or int(truck.get("state")) == DeliveryTruck.State.AWAY:
		var bay: Variant = world.get("bay_door")
		if is_instance_valid(bay) and bay.get("held") != true and not mp.in_ending():   # the show opens and shuts it
			out["bay"] = bay
		var fence := _fence()
		if fence != null:
			out["yard"] = fence
	return out


func _is_open(door: Node) -> bool:
	return bool(door.is_open()) if door.has_method("is_open") else not bool(door.is_shut())


# The lamp on the delivery board: the board looks at this value by itself.
var _lamp_off: Variant = null

func _watch_lamp() -> void:
	if not "board_lamp_off" in GameState:
		return
	var off: bool = GameState.board_lamp_off
	if _lamp_off != null and off != _lamp_off:
		mp._rx_event.rpc("lamp", {"off": off})
	_lamp_off = off


func _watch_doors() -> void:
	var now := Time.get_ticks_msec()
	var doors := _doors()
	var news := {}
	for k in doors:
		var open := _is_open(doors[k])
		var early: Variant = _early.get(k)
		if early != null:   # a word that came before the door was here, or while the truck was at it
			_early.erase(k)
			if now - early[1] < EARLY_MS:
				_set_door(k, early[0])
				continue
		if not _seen.has(k):
			_seen[k] = open
			if open and _gates.has(k):   # built and opened between two looks
				news[k] = true
			continue
		if open == _seen[k]:
			_settling.erase(k)
		elif now > int(_settling.get(k, 0)):
			_seen[k] = open
			news[k] = open
	for k in _seen.keys():
		if not doors.has(k):
			_seen.erase(k)
	if not news.is_empty():
		mp._rx_event.rpc("doors", news)


func _set_door(k: String, open: bool) -> void:
	var door: Variant = _doors().get(k)
	if door == null:
		_gates_at = -100000
		_early[k] = [open, Time.get_ticks_msec()]
		return
	_seen[k] = open
	if _is_open(door) == open:
		return
	_settling[k] = Time.get_ticks_msec() + SETTLE_MS
	if door.has_method("set_open"):
		door.set_open(open)
	elif door.has_method("slam"):
		door.call("open" if open else "slam")
	else:
		door.toggle()


# ---------------------------------------------------------------- the hatch

func _watch_hatch() -> void:
	var h: Variant = world.get("floor_hatch")
	if h == _hatch or not is_instance_valid(h) or not h.has_signal("key_turned"):
		return
	_hatch = h
	_hatch.key_turned.connect(_on_key_turned)


func _on_key_turned() -> void:
	if not _hatch_by_word and mp.active() and mp.linked():
		mp._rx_event.rpc("hatch", {})
	_hatch_by_word = false


# ---------------------------------------------------------------- fire

func _watch_fire() -> void:
	var pl: Variant = world.get("player")
	var lighter: Variant = pl.get("lighter") if is_instance_valid(pl) else null
	var fire: Variant = lighter.current_fire() if is_instance_valid(lighter) and lighter.has_method("current_fire") else null
	var on: bool = is_instance_valid(fire) and bool(fire.is_burning())
	if on == _burning:
		return
	_burning = on
	if on:
		_burns_at = fire.centre
		mp._rx_event.rpc("fire", {"at": _burns_at})
	else:
		mp._rx_event.rpc("fire_out", {})


# Somebody else's: to look at and listen to, it burns nothing. What burns there reaches us as hay that is gone.
func _light(pid: int, at: Vector3) -> void:
	_put_out(pid)
	var cls: Script = mp._game_class("HayFire")
	if cls == null or not cls.can_instantiate():
		return
	var fire: Node3D = cls.new()
	fire.name = "MPFire%d" % pid
	world.add_child(fire)
	fire.ignite(world.get("field"), world.get("live"), world.get("props"), at)
	fire.set_physics_process(false)
	_fires[pid] = [fire, 0.0, 0.0]


func _show_fires(delta: float) -> void:
	for pid in _fires.keys():
		var e: Array = _fires[pid]
		if not is_instance_valid(e[0]):
			_fires.erase(pid)
			continue
		e[2] += delta
		if e[2] > FIRE_MAX_S or not mp.players.has(pid):
			_put_out(pid)
			continue
		var fire: Node3D = e[0]
		e[1] = minf(e[1] + float(fire._rate) * delta, float(fire.burn_budget))
		fire.burned = int(e[1])
		fire._age += delta
		fire._follow_surface()
		fire._drive_visuals()


func _put_out(pid: int) -> void:
	var e: Variant = _fires.get(pid)
	_fires.erase(pid)
	if e != null and is_instance_valid(e[0]):
		e[0]._go_out()
		e[0].set_physics_process(true)   # it fades and goes


# ---------------------------------------------------------------- a guest's tools

func _on_tools_changed() -> void:
	if mp.is_host or not mp.active() or not mp.linked() or not "owned_tools" in GameState:
		return
	var mine: Array = GameState.owned_tools.keys()
	if mp.kit_base == null:
		mp.kit_base = mine.filter(func(id: String) -> bool: return not mp.kit_given.has(id))
	_prize_said = _has_prize()
	mp._rx_event.rpc_id(1, "kit", {"tools": ([PRIZE] if _prize_said else []) + mine.filter(func(id: String) -> bool: return not mp.kit_base.has(id))})


# The clock gives everybody its prize once: noted with the tools, as something that is none.
const PRIZE := "@prize"
var _prize_said := false

func _has_prize() -> bool:
	return "forcetron_taken" in GameState and bool(GameState.forcetron_taken)


func prize_of(pid: int) -> bool:
	return PRIZE in _noted("kits", _kits, pid, [])


# The hay in a guest's vac is off the pile already and nowhere in the host's save.
const VAC_MOST := 100000
const VAC_SAY_MS := 1000
const LOOSE_MOST := 5000
var _vacs := {}         # host: guest id -> the hay in its vac
var _loose := {}        # host: guest id -> its straws we have no copy of
var _vac_said := [-1, 0]
var _vac_said_at := 0

func _say_vac() -> void:
	var now := Time.get_ticks_msec()
	var has := [int(mp._kit.get("vac_fill", 0)), mp.world_sync.straws_carried()]
	# what gets less lies in the yard already: that is said at once
	var less: bool = has[0] < _vac_said[0] or has[1] < _vac_said[1]
	if has == _vac_said or (now - _vac_said_at < VAC_SAY_MS and not less) or not mp.active() or not mp.linked():
		return
	_vac_said = has
	_vac_said_at = now
	mp._rx_event.rpc_id(1, "vac", {"hay": has[0], "loose": has[1]})


# Host: this guest loads the yard anew and comes back with empty hands, the vac stays as it is.
func hands_empty(pid: int) -> void:
	if _fires.has(pid):   # it stays behind in the yard they come from
		_put_out(pid)
		mp._rx_event.rpc("fire_out", {"who": pid})
	GameState.return_hay(float(_loose.get(pid, 0)))
	if _loose.erase(pid):
		_note(pid)


# Host: a guest has gone, with tools that were bought or found here.
func peer_gone(pid: int, at: Variant) -> void:
	var tools: Array = _kits.get(pid, [])
	var hay := int(_vacs.get(pid, 0)) + int(_loose.get(pid, 0))
	_kits.erase(pid)
	_vacs.erase(pid)
	_loose.erase(pid)
	_put_out(pid)
	if mp.is_host and at is Vector3:
		_note(pid)
		if PRIZE in tools:
			_notes["kits"][_note_key(pid)] = [PRIZE]
	_kit_names.erase(pid)
	if not mp.is_host or not at is Vector3 or mp.world_sync.props_sync == null:
		return
	if hay > 0:
		mp.world_sync.props_sync.spill_hay(at, hay)
		mp.trace.note("%d strands out of the vac and the hands of a guest who left" % hay)
	for i in tools.size():
		var id := str(tools[i])
		if GameState.TOOL_IDS.has(id) and ItemDb.has_item(id):
			mp.world_sync.props_sync._props_spawn(id, Transform3D(Basis(), at + Vector3(0.4 * i, 0.5, 0.0)), {})
			mp.trace.note("%s of a guest who left stays in the yard" % id)


# ---------------------------------------------------------------- what the game's save does not know

# Host: a guest's own tools and the needles in guests' hands are nowhere in the save. When the host leaves first they
# would be gone, so they are noted per save slot, for the pile they belong to: whenever the game has saved, so that both
# speak of the same moment.
const NOTES := "user://needle_crew_yard.cfg"
var _notes := {"kits": {}, "vacs": {}}   # {player name: tools}, {player name: hay in the vac}
var _saved_at := 0           # when the save was last written, by its file
var _notes_slot := -1        # -1: not our own yard
var _save_path := ""


func _save_time() -> int:
	return FileAccess.get_modified_time(_save_path)


func _watch_saves() -> void:
	if _notes_slot >= 0 and _save_time() != _saved_at:
		_write_notes()


func _slot() -> String:
	return "slot_%d" % _notes_slot


func _read_notes() -> void:
	if _notes_slot < 0:
		return
	_saved_at = _save_time()
	var c := ConfigFile.new()
	if not mp.load_cfg(c, NOTES) or int(c.get_value(_slot(), "seed", 0)) != int(GameState.run_seed):
		return
	var kits: Variant = c.get_value(_slot(), "kits", {})
	if kits is Dictionary:
		_notes["kits"] = kits
	var vacs: Variant = c.get_value(_slot(), "vacs", {})
	if vacs is Dictionary:
		_notes["vacs"] = vacs
	# The game has put these into the stock as it loaded, but nobody has counted them as found.
	var lent: Variant = c.get_value(_slot(), "lent", [])
	var bodies: Dictionary = mp.world_sync._needle_bodies() if mp.world_sync != null else {}
	for idx in lent if lent is Array else []:
		if idx is int and idx >= 0 and idx < GameState.needle_taken.size() and GameState.needle_taken[idx] == 1 \
		and not bodies.has(idx) and not GameState.needle_out.has(idx):
			var type: int = GameState.type_of(idx)
			GameState.needles_found += 1
			GameState.pile_needles_found += 1
			if type < GameState.needles_by_type.size():
				GameState.needles_by_type[type] += 1
			mp.trace.note("needle %d was in a guest's hand when this was saved: found, in the cabinet" % idx)


func _write_notes() -> void:
	_saved_at = _save_time()
	var c := ConfigFile.new()
	mp.load_cfg(c, NOTES)
	c.set_value(_slot(), "seed", int(GameState.run_seed))
	c.set_value(_slot(), "kits", _notes["kits"])
	c.set_value(_slot(), "vacs", _notes["vacs"])
	c.set_value(_slot(), "lent", mp.world_sync._lent.keys())
	mp.save_cfg(c, NOTES)


# Host: under what this guest's things are noted. Several can have one name, each gets a note of its own.
func _note_key(pid: int) -> String:
	if not _kit_names.has(pid):
		var who: String = mp.player_name(pid)
		var spare: Array = range(1, 10).map(func(n: int) -> String: return who if n == 1 else "%s\n%d" % [who, n]).filter(func(k: String) -> bool: return not _kit_names.values().has(k))
		var full: Array = spare.filter(func(k: String) -> bool: return _notes["kits"].has(k) or _notes["vacs"].has(k))
		_kit_names[pid] = full[0] if not full.is_empty() else (spare[0] if not spare.is_empty() else "%s\n%d" % [who, pid])
	return _kit_names[pid]


func _note(pid: int) -> void:
	var key := _note_key(pid)
	for e in [["kits", _kits.get(pid, [])], ["vacs", int(_vacs.get(pid, 0)) + int(_loose.get(pid, 0))]]:
		if e[1]:
			_notes[e[0]][key] = e[1]
		else:
			_notes[e[0]].erase(key)


func _noted(kind: String, own: Dictionary, pid: int, none: Variant) -> Variant:
	if not own.has(pid) and mp.players.has(pid):
		var v: Variant = _notes[kind].get(_note_key(pid), none)
		own[pid] = v if typeof(v) == typeof(none) else none
	return own.get(pid, none)


# Host: the hay this player had in the vac when the host last left.
func vac_of(pid: int) -> int:
	kit_of(pid)   # read first: the note is written anew below, with both
	var hay := clampi(_noted("vacs", _vacs, pid, 0), 0, VAC_MOST)
	var most := int(Tech.vac_capacity()) if Tech.has_method("vac_capacity") else VAC_MOST
	if hay > most:   # its loose straw is in the note as well
		GameState.return_hay(float(hay - most))
		_vacs[pid] = most
		_note(pid)
	return mini(hay, most)


# Host: the tools this player had when the host last left.
func kit_of(pid: int) -> Array:
	return _noted("kits", _kits, pid, []).filter(func(id: Variant) -> bool: return id is String and GameState.TOOL_IDS.has(id))
