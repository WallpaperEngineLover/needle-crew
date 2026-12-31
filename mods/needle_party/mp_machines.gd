extends Node

const FrameSlots = preload("mp_frame_slots.gd")
var _scan_slot := FrameSlots.new()
var _pose_slot := FrameSlots.new()

# Machines.
#
# A machine runs on the host only, or the same hay would become two bales. The host sends the
# others, for what changed:
#   * where its moving parts are, whatever drives them
#   * which parts are visible and which particles run
#   * the fields other systems read (fuel, stock) and every setting a panel can change

const TICK := 0.1
const FIELD_TICK := 0.5
const SETTINGS_TICK := 0.1  # switches/recipes go out this fast (see _send_fields)
const EDIT_TICK := 0.05   # how often a guest looks for a setting it changed
var _settings_t := 0.0
const FIELDS_FULL_TICK := 6.0  # every machine's fields go out in full this often
const EDIT_GUARD_MS := 1500    # see _apply_fields_of
const EDIT_RESEND_MS := 2000   # see _send_edits
var _edit_at := {}             # machine key -> when we last sent a new edit for it
var _edit_sent := {}           # machine key -> {field: [value, msec]} last sent
const RANGE := 32.0        # metres from a player before a machine is worth sending
const MOVE_EPS := 0.0015
const ANG_EPS := 0.004
# big machines have up to ~700 nodes, smoke and firebox far down the list
const MAX_PARTS := 1000
const MAX_RAW := 4 << 20

# What each kind of machine keeps that is worth copying: what other parts of the game read
# and everything a panel can change. A field a machine lacks is skipped.
const FIELDS := {
	# not what they make: a guest works that out, see _feed_generators
	"generators": ["fuel", "switched_off", "fed_kw", "unplugged", "tank", "water", "_net_sat",
		"_burning", "arriving", "full_wait", "starved_for",
		# made up: true while it makes no power at all, its signs ask for that
		"_makes_none",
		# worked out in the generator's own tick, which is off on a guest
		"low_fuel_minutes",
		# how long its last load lasted, -1 while it burns: "burns faster than it is fed", see _show_feed
		"_box_lasted", "_last_fed_at",
		# what the alerts of a gas plant and a hay generator read
		"_wrong_fuel", "_wrong_name", "_oversize"],
	# the panel's stop/start and rate dial live in discharge_rate/resume_rate
	"silos": ["switched_off", "stored", "queued", "discharge_rate", "resume_rate",
		"pending_needles", "power", "power_blocked", "starved_for", "blocked_for", "_clock", "_left_at"],
	# manual, then entry FIRST: set_entry() remaps the sides below, and a T still on "by belts"
	# gets its way in worked out again from the belts, which undoes the hand-set one
	"splitters": ["manual", "entry", "forced_side", "priority_side", "next_side", "left_share",
		"split_route", "split_route_on", "split_route_alt", "filters", "smart", "closed_lane", "_holding", "_stuck"],
	"joiners": ["manual", "next_side", "out_lane"],
	"hay_lifts": [],   # what its panel changes builds it anew
	"tube_launchers": ["switched_off", "aim", "power", "stored", "pending_needles"],
	# the last stroke, and the reasons its header and alert sign give
	"piston_rakes": ["switched_off", "throw_distance", "last_bite", "last_gathered", "last_thrown",
		"_jam_strokes", "_dry_strokes", "_holding",
		"throw_limit_hit", "_thrown_total", "_did_throw",
		# why the host would not drive it, shown next to Back/Forward
		"drive_blocked"],
	"pelletizers": ["switched_off", "throw_distance", "stored", "head_yaw", "_jam", "pending_needles", "iron_points", "copper_points", "poured",
		"_grind", "_cycle", "_holding", "starved_for", "furnace_heat",
		"thrown",
		# the smelter's working state, see _drive_smelter
		"_load_clock", "_heat_clock", "_pour_clock", "_casting_metal", "_gripped", "_released",
		"_held_out", "activity", "_load_rate", "_heat_rate", "_cast_rate", "_handoff_at", "_cast_length"],
	# _stall: the reason it shows, "nowhere to put it" and the like
	"robotic_arms": ["switched_off", "accept_mask", "tier_index", "pick_order", "completed_cycles", "delivered_needles", "_stall",
		# alert_reason reads these
		"_drop_fault", "_hold_tries",
		# made up: the belts it takes from and puts on, as links_to_save()
		"_links"],
	# _caught: made up, how many needles it has found since the host's yard was loaded (see _watch_catches)
	"scanners": ["_caught", "switched_off", "tier_index", "banked", "stored", "thrown", "cannon_yaw",
		"cannon_throw", "_cycle_left", "_emit_left", "_loads", "_loads_total", "_outgoing", "behind", "starved_for"],
	# renamed power lines, cables strung or cut by hand
	"power_poles": ["line_name", "links_at", "cuts_at", "wall_routes"],
	"compressors": ["switched_off", "stored", "_jam", "pending_needles", "_cycle", "starved_for", "_press", "handover_frame"],
	"pulpers": ["switched_off", "stored", "_jam", "pending_needles", "water", "slabs_made", "_cycle", "starved_for", "_bed",
		# is_running() is _run >= 0 (see COARSE)
		"_run"],
	# _t/_running: a fabricator's work timer. _cycle_recipe: the part its mould is making,
	# redrawn by _sync_mould (see REDRAW)
	"papers": ["switched_off", "queued", "recipe", "queued_needles", "pending_needles", "pressed", "_t", "_running",
		"_stage", "_out_left", "_out_strands", "made", "cycles", "starved_for", "_cycle_recipe", "_run",
		# how long a paper machine with slabs in it waits for more before it complains goes by this
		"arrival_gap",
		# made up: the bales in a panel press, its signs and its pump ask for them (see _set_bales)
		"_bales"],
	# assemblers, bioplastic reactors and carbon kilns are briquette presses underneath
	"briquette_presses": ["switched_off", "stored_strands", "stored_bricks", "recipe", "_jam", "pending_needles", "slots", "made",
		"_cycle", "starved_for",
		# alert_reason of an assembler
		"_push_failed", "_out_id",
		# running or not, and an assembler's cycle time, for the production panel
		"_run", "_cycle_duration"],
	# depots are wrappers underneath: emptying is theirs
	"wrappers": ["switched_off", "queued", "emptying", "emptying_kinds", "queued_needles", "pending_needles", "taken",
		"_wrap", "starved_for"],
	"boreholes": ["switched_off"],
	"dump_hatches": ["stored"],
	# each radar has its own tier in newer game builds
	"needle_radars": ["cooldown", "last_found", "phase", "_marks", "tier_index", "paid_cost",
		# a tier set by hand, and the tier of the last run
		"tier_override", "_fired_tier"],
	"work_lamps": ["brightness", "_off", "tint", "sensor_auto", "sensor_on", "sensor_off", "sensor_dark", "paint"],
	# Panel presses, fabricators and fibre machines are paper machines underneath, depot
	# drones are hay drones. _stowed: what a depot drone's pod holds, as stowed_records().
	"hay_drones": ["switched_off", "mode", "zone_at", "zone_r", "drop_at", "drop_kind", "takes", "trips", "strands_put",
		"_stowed", "fill_slots",
		# what its status line (plate_status) reads. Not power/power_line: the guest's own
		# power grid works those out.
		"_load_too_long", "_route_why", "_route_dirty",
		"_route_block_name", "_route_leg", "_route_block", "_phase", "_stall", "_empty_why",
		"_wait_traffic", "_wait",
		# depot drones only: what it fetches for an order, lorry bed or doorway
		"errand", "_fetch_short", "_bed_at", "_bed_refused",
		# made up: 1 while the claws hold something
		"_held_on",
		"tier_index"],
	"hay_excavators": ["switched_off", "throw_distance", "dug", "thrown", "aimed", "aim_yaw", "aim_pitch", "aim_intake",
		"state", "load_strands", "_holding"],
	"skyline_cranes": ["switched_off", "zone_at", "zone_radius", "dug", "lots", "feed_rate",
		# the feed slider's top end sets feed_full, not feed_rate
		"feed_full", "hopper", "sections", "paid_extra"],
	"pipe_pumps": ["switched_off", "tier"],
	# _end_left: presses left on the end button (see _apply_field)
	"cabinets": ["_open", "_end_left", "_unleashed"],
	# _sale: made up, its last sale (see _watch_sales)
	"stand": ["_combo", "_sale"],
}

# Machines from the full game's mixed lists (extras, fixtures, ...) go under
# "x:<script name>"; fittings there that keep running on a guest but have a
# switch go under "xs:<script name>". Both use these when nothing more
# specific is listed above.
const MIXED_FIELDS := ["switched_off", "recipe", "mode", "setting"]

# Machines that keep running on clients but whose settings still have to match.
const SETTINGS_ONLY := ["work_lamps", "power_poles"]

# A guest's copy of these draws itself, see mp_rigs.gd
const SELF_DRAWN := ["skyline_cranes", "hay_excavators"]

# BuildManager's single buildings whose moving parts and clips follow the host
const SINGLES := ["stand", "shop"]

const MOUTH_TICK := 0.25

# What a panel lets a player change. Only these travel back from a guest: fuel, stock and
# output are the host's to count, or the same hay could pay twice.
const SETTINGS := {
	"generators": ["switched_off"],
	"silos": ["switched_off", "discharge_rate", "resume_rate"],
	"splitters": ["manual", "entry", "forced_side", "priority_side", "left_share", "split_route",
		"split_route_on", "split_route_alt", "filters", "smart", "closed_lane"],
	"joiners": ["manual", "out_lane"],
	"hay_lifts": [],
	"tube_launchers": ["switched_off", "aim", "power"],
	# _drive: the panel's Back/Forward, made up, see _send_drives. throw_limit_hit: its reset.
	"piston_rakes": ["switched_off", "throw_distance", "_drive", "throw_limit_hit"],
	"pelletizers": ["switched_off", "throw_distance", "head_yaw", "_jam"],
	"robotic_arms": ["switched_off", "accept_mask", "tier_index", "paid_cost", PARTS, "pick_order", "_links"],
	"scanners": ["switched_off", "tier_index", "paid_cost", PARTS, "cannon_yaw", "cannon_throw"],
	"power_poles": ["line_name", "links_at", "cuts_at", "wall_routes"],
	"compressors": ["switched_off", "_jam"],
	"pulpers": ["switched_off", "_jam"],
	"papers": ["switched_off", "recipe"],
	"briquette_presses": ["switched_off", "recipe", "_jam"],
	"wrappers": ["switched_off", "emptying", "emptying_kinds"],
	"boreholes": ["switched_off"],
	# phase: the button, see _apply_field
	"needle_radars": ["phase", "tier_index", "paid_cost", PARTS],
	"work_lamps": ["brightness", "_off", "tint", "sensor_auto", "sensor_on", "sensor_off", "sensor_dark", "paint"],
	"hay_drones": ["switched_off", "mode", "zone_at", "zone_r", "drop_at", "drop_kind", "takes", "tier_index", "paid_cost", PARTS, "gift"],
	"hay_excavators": ["switched_off", "throw_distance", "aimed", "aim_yaw", "aim_pitch", "aim_intake"],
	"skyline_cranes": ["switched_off", "zone_at", "zone_radius", "feed_rate", "feed_full", "sections", "paid_extra"],
	"pipe_pumps": ["switched_off"],
	"cabinets": ["_open", "_end_left"],
}

# The full game's lists that mix machines with plain fittings.
const MIXED_GROUPS := ["extras", "belt_gates", "switch_boxes", "fixtures", "belt_poles"]

# Read by the game's refund. Sent for every group in FIELDS.
const PRICE_FIELDS := ["paid_cost", "gift", PARTS]
# made up: the parts paid for it, upgrades included, which the game keeps as a mark on it
const PARTS := "_paid_parts"
# made up: the legs a player took out from under a machine, which the game keeps as a mark on it
const LEGS := "_legs"
var _fields_cache := {}
var _settings_cache := {}

func _fields_of(group: String) -> Array:
	if not FIELDS.has(group):
		return _mixed_fields(group)
	if not _fields_cache.has(group):
		var out: Array = FIELDS[group].duplicate()
		for f in PRICE_FIELDS + [LEGS]:
			if not out.has(f):
				out.append(f)
		_fields_cache[group] = out
	return _fields_cache[group]

# Its price goes both ways: whoever changes it says it.
func price_is_said(n: Node) -> bool:
	for key in _nodes:
		if is_instance_valid(_nodes[key]) and _nodes[key] == n:
			return _settings_of(_group.get(key, "")).has("paid_cost")
	return false


func _settings_of(group: String) -> Array:
	if not SETTINGS.has(group):
		return _mixed_fields(group)
	if not _settings_cache.has(group):
		_settings_cache[group] = SETTINGS[group] + [LEGS]
	return _settings_cache[group]


# "x:"/"xs:"/"d:" groups: the fitting's own list when it has one (a fan's aim,
# a sign's text...), else the common machine settings; paint either way.
var _mixed_cache := {}

func _mixed_fields(group: String) -> Array:
	if _mixed_cache.has(group):
		return _mixed_cache[group]
	var out: Array = []
	var colon := group.find(":")
	if colon > 0:
		var kind := group.substr(colon + 1)
		if KIND_FIELDS.has(kind):
			out = (KIND_FIELDS[kind] as Array).duplicate()
		elif not group.begins_with("d:"):
			out = MIXED_FIELDS.duplicate()
		else:
			out = ["_p", "mat", "legs_out"]  # ramps have a finish, belts and pipes legs; fixtures; skipped for anything without apply_params
		if not out.has("paint"):
			out.append("paint")
		if out.has("_p") or out.has("_swaps") or out.has("segments"):
			out.append("paid_cost")   # making it taller or putting a door in costs
		out.append(LEGS)
	_mixed_cache[group] = out
	return out


func _settings_only(group: String) -> bool:
	return SETTINGS_ONLY.has(group) or group.begins_with("xs:") or group.begins_with("d:")

var mp: Node
var world: Node
var builds: Node

var _parts := {}    # key -> Array[Node3D] in walk order
var _ids := {}      # key -> PackedInt32Array, each part named by its path
var _slot := {}     # key -> {part id: index into _parts}
var _sent := {}     # key -> {part id: last transform broadcast}
var _full := false  # this machine (in _send_poses) gets a full refresh
const FULL_SLICES := 20  # one a TICK: each machine gets a full refresh every 2 s
var _full_phase := 0
# A full refresh only repeats what went out since the last one; every DEEP_EVERY rounds it repeats
# everything, for a guest that got out of step.
const DEEP_EVERY := 5
var _full_round := 0
var _full_done := {}
var _deep := false
var _since := {}  # host: key -> what went out since its last refresh:
                  #   {"i": {part id}, "f": {index in the part list}, "x": {effect}}
var _fx := {}       # key -> per part: its light and its shader values
var _fx_sent := {}  # key -> {part id << 16 | slot + 1: last value sent}
var _fx_seen := {}  # key -> {part id: its material's values when last looked at}
var _flags := {}    # key -> PackedByteArray last broadcast
var _vals := {}     # key -> Dictionary of fields last broadcast
var _nodes := {}    # key -> machine node
var _group := {}    # key -> which build array it came from
var _scan_t := -1.0   # the first scan is late, so it stays out of step with the 2 s full pose refresh
var _t := 0.0
var _edit_t := 0.0
var _mouth_t := 0.0
var _theirs := {}   # guest: key -> the settings as the host last stated them
var _alias := {}    # a key from the host -> our key for the same machine
var _rescan_at := -100000  # msec, last rescan forced by a key we did not know
# a key naming a machine we do not have (yet) forces a rescan at most this often
const UNKNOWN_KEY_WAIT := 1000
const KEY_SLACK := 0.25   # metres: the same machine, placed on both sides
const BIG_PACKET := 1000  # compressed bytes; past this a packet goes reliable


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	builds = world.get("builds")
	_rescan()
	get_tree().physics_frame.connect(_hold_depots)


# A depot told to send out does so by itself, held or not: on a guest it would take the shared stock a second time.
# This comes before the factory's step.
func _hold_depots() -> void:
	if mp.is_host or not mp.active() or mp.world_sync == null or mp.world_sync.is_going():
		return
	for group in ["wrappers", "depots"]:
		for n in _list(group):
			if is_instance_valid(n) and n.has_method("set_emptying_kind") and (n.emptying or not n.emptying_kinds.is_empty()):
				_attend(n, false)
	for n in mp.world_sync.put_outs:
		if is_instance_valid(n):
			_attend(n, false)


func _attend(n: Node, on: bool) -> void:
	var core: Script = mp._game_class("FactoryCore")
	if core != null and int(n.get("_core")) > 0:
		core.call("attend", n, on)


func shutdown() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree.physics_frame.is_connected(_hold_depots):
		tree.physics_frame.disconnect(_hold_depots)
	_lod_back({})
	# the next session in this yard counts its sales anew
	var stand: Variant = builds.get("stand") if is_instance_valid(builds) else null
	if is_instance_valid(stand) and stand.has_meta("mp_sale"):
		stand.remove_meta("mp_sale")
	if is_instance_valid(_held_stand_in):
		for d in _list("hay_drones"):
			if is_instance_valid(d) and "_held" in d and d.get("_held") == _held_stand_in:
				d.set("_held", null)
		_held_stand_in.free()
	_held_stand_in = null


# One of the game's building lists, empty when this build has none of that name.
func _list(group: String) -> Array:
	var arr: Variant = builds.get(group) if is_instance_valid(builds) else null
	return arr if arr is Array else []


# Where our own player stands, INF without one.
func _own_spot() -> Vector3:
	var pl: Variant = mp.world_sync.player
	return pl.global_position if is_instance_valid(pl) and pl.is_inside_tree() else Vector3.INF


# What we remember of a value must not be the machine's own list: that changes in place and
# would always match.
func _copy(v: Variant) -> Variant:
	return v.duplicate(true) if v is Array or v is Dictionary else v


# A silo's list is an Array when it is short and a Dictionary when it is long, and GDScript cannot compare the two.
func _equal(a: Variant, b: Variant) -> bool:
	return false if (a is Array and b is Dictionary) or (a is Dictionary and b is Array) else a == b


func _can_send(v: Variant) -> bool:
	return not (v == null or v is Object or v is RID or v is Callable)


# ------------------------------------------------------------------ the parts

# Every machine worth sending, under a key both sides work out the same way:
# the array it lives in and where it stands.
var _nodes_sig := 0
var _nodes_n := -1

func _tick_rescan(delta: float) -> void:
	_scan_t += delta
	if _scan_t >= 2.0 and _scan_slot.take():
		_scan_t = 0.0
		var tp := Time.get_ticks_usec()
		_rescan()
		mp.perf("machines.rescan", Time.get_ticks_usec() - tp)


func _rescan() -> void:
	if not is_instance_valid(builds):
		return
	var ws: Node = mp.world_sync
	_nodes.clear()
	_posed.clear()
	_mouthed.clear()
	_group.clear()
	var frozen: Array = ws.CLIENT_FROZEN + SETTINGS_ONLY
	for group: String in frozen:
		for n in _list(group):
			if is_instance_valid(n) and n is Node3D:
				_file(group, n)
	# poses and clips only: neither is frozen on a guest and neither has a setting
	for single: String in SINGLES:
		var s: Variant = builds.get(single)
		if is_instance_valid(s) and s is Node3D:
			_file(single, s)
			if single == "stand":
				if mp.is_host:
					_watch_sales(s)
				else:
					_note_stand(s)
					_watch_guest_sales(s)
	_rescan_mixed(ws)
	_rescan_deco(ws, frozen + MIXED_GROUPS)
	_refresh_parts()
	# the same machines as last time (the usual case): nothing to forget
	var sig := hash(_nodes.keys())
	if sig == _nodes_sig and _nodes.size() == _nodes_n:
		return
	_nodes_sig = sig
	_nodes_n = _nodes.size()
	if _key_cache.size() > _nodes.size() * 2 + 256:
		_key_cache.clear()
	for d: Dictionary in [_sent, _flags, _vals, _fx_sent, _fx_seen, _theirs, _edit_sent, _edit_at, _far_sent,
			_moved_ever, _anim_sent, _anim_on, _pbuf, _claw_sent, _claw_due, _claw_on, _claw_t, _wrote,
			_local_parts, _gap_ms, _words, _since, _queue_at, _queue_said, _behind, _guest_edit_at,
			_lively, _looked, _quiet, _look_turn, _queue_no, _cycle_sent, _cycle_seen, _cycle_at, _cues_due, _cycle_left,
			_waits_seen, _waits_sent, _waits_at, _own_drawn, _named, _full_done, _signs, _smelter_seen, _tier_up, _tier_of]:
		for key in d.keys():
			if not _nodes.has(key):
				d.erase(key)
	for key in _alias.keys():
		if not _nodes.has(_alias[key]):
			_alias.erase(key)


var _posed := {}       # the part of _nodes that moves (most of a yard is walls and the like)
var _mouthed := {}     # the part of _nodes with a mouth
var _mouths_of := {}   # script -> which of the MOUTHS it has

func _file(group: String, n: Node3D) -> void:
	var key := _key(group, n)
	_nodes[key] = n
	_group[key] = group
	if not _settings_only(group) and not SELF_DRAWN.has(group):
		_posed[key] = n
	if group == "scanners" and mp.is_host:
		_watch_catches(n)
	var s: Variant = n.get_script()
	if not _mouths_of.has(s):
		_mouths_of[s] = mp.world_sync.MOUTHS.filter(func(m: String) -> bool: return m in n)
	if not _mouths_of[s].is_empty():
		_mouthed[key] = n


# Full game: the mixed lists. What the factory clock runs as a machine is
# "x:<script>" (frozen on a guest, poses and fields from the host); a fitting
# with a switch is "xs:<script>" (runs everywhere, only its settings travel).
# Both sides ask the same clock, so they file a node under the same group.
func _rescan_mixed(ws: Node) -> void:
	var clock: Node = ws._factory_clock()
	for group in MIXED_GROUPS:
		for n in _list(group):
			if not is_instance_valid(n) or not (n is Node3D):
				continue
			var kind := _kind_of(n)
			# a guest's frozen copy may no longer count as running, so the
			# freeze mark settles it there
			if n.has_meta("mp_stopped") or (clock != null and bool(clock.call("is_machine", n))):
				_file("x:" + kind, n)
			elif "switched_off" in n:
				_file("xs:" + kind, n)
			elif KIND_FIELDS.has(kind) or _paintable(n):
				_file("d:" + kind, n)


# Our key for a machine the host named. Its position can come out a hair different here and the
# key is built from it, so an exact miss falls back to the nearest machine of the same kind.
func _local_key(key: String) -> String:
	if _nodes.has(key):
		return key
	var known: String = _alias.get(key, "")
	if known != "" and _nodes.has(known):
		return known
	var now := Time.get_ticks_msec()
	if now - _rescan_at >= UNKNOWN_KEY_WAIT:
		_rescan_at = now
		_rescan()
		if _nodes.has(key):
			return key
	var bar := key.find("|")
	if bar < 0:
		return ""
	var group := key.substr(0, bar)
	var xyz := key.substr(bar + 1).get_slice("|", 0).split(",")
	if xyz.size() != 3:
		return ""
	var at := Vector3(float(xyz[0]), float(xyz[1]), float(xyz[2]))
	var best := ""
	var best_d := KEY_SLACK * KEY_SLACK
	var shape := _shape_in(key)
	for k in _nodes:
		if _group.get(k, "") != group or _shape_in(k) != shape:
			continue
		var n: Variant = _nodes[k]
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var d := _pos_of(n).distance_squared_to(at)
		if d < best_d and _same_end(n, key):
			best_d = d
			best = k
	if best != "":
		_alias[key] = best
	return best


# What a key says but for the places: two pieces on one spot differ in this only.
func _shape_in(key: String) -> String:
	var out := ""
	for part in key.split("|").slice(2):
		var xyz := part.split(",")
		if xyz.size() != 3 or not xyz[0].is_valid_float():
			out += part + "|"
	return out


# The second end of a wall or a beam: several start at the same corner.
func _same_end(n: Node, key: String) -> bool:
	var xyz := key.substr(key.find("|") + 1).get_slice("|", 1).split(",") if key.count("|") > 1 else PackedStringArray()
	if xyz.size() != 3 or not "b" in n or not n.b is Vector3:
		return true
	return n.b.distance_to(Vector3(float(xyz[0]), float(xyz[1]), float(xyz[2]))) < KEY_SLACK


# Kept per node, built again only when the node moved or its group changed.
var _key_cache := {}   # node instance id -> [group, position, b, key]

func _key(group: String, n: Node3D) -> String:
	var p := _pos_of(n)
	var b: Variant = n.get("b") if "a" in n and "b" in n else null
	var id := n.get_instance_id()
	var c: Variant = _key_cache.get(id)
	if c is Array and c[0] == group and c[1] == p and c[2] == b and c[4] == n.basis:
		return c[3]
	var k := "%s|%.2f,%.2f,%.2f" % [group, p.x, p.y, p.z]
	# belts, rails, beams, pipes: placed by two ends, and several can share one
	if b is Vector3:
		k += "|%.2f,%.2f,%.2f" % [b.x, b.y, b.z]
	if group == "d:platform" and int(n.tri) != 0:   # two halves of a tile
		k += "|t%d" % n.tri
	elif group == "d:roof":
		k += "|s%d" % n.side
	elif group.begins_with("d:") and n.has_method("params"):
		# as in the yard's rows: the corner of a leaning wall has its place under another name
		# (where it stands stays in front, _local_key goes by that)
		var parts: Array = [k, str(n.get("kind"))]
		mp.world_sync._add_places(n.params(), parts)
		k = "|".join(parts)
	_key_cache[id] = [group, p, b, k, n.basis]
	return k


func _pos_of(n: Node3D) -> Vector3:
	var a: Variant = n.get("a") if "a" in n else null
	if a is Vector3 and not (n.has_method("is_run") and not n.is_run()):   # the corner of a leaning wall has none
		return a
	return n.global_position if n.is_inside_tree() else n.position


# ------------------------------------------------------------------ fittings and paint
# What a player can set or paint on a fitting or decor, from the game's save data (to_dict).
const KIND_FIELDS := {
	"yard_fan": ["switched_off", "turn", "tilt", "height", "strength", "paint"],
	"jump_pad": ["switched_off", "angle", "strength", "paint", "throws"],
	"yard_light": ["switched_off", "tint", "brightness", "tilt", "sensor_auto",
		"sensor_on", "sensor_off", "sensor_dark", "paint"],
	# fixtures (signs, markings, ladders, ramps, beams...) keep their settings in
	# one parameter block, "p" in their save data, applied with apply_params()
	"yard_sign": ["_p", "paint"],
	"marking": ["_p", "paint"],
	"pipe_valve": ["setting"],
	"water_main": ["_p", "mat", "legs_out", "glass_spot"],
	"belt_pole": ["segments"],
	"belt_gate": ["shut"],
	"power_pole": ["line_name", "links_at", "cuts_at"],
	# generators that live in the mixed lists
	"gas_plant": ["switched_off", "fuel", "fed_kw", "unplugged", "tank", "water", "_net_sat", "_burning", "recipe", "mode", "setting"],
	"biogas_digester": ["switched_off", "fuel", "fed_kw", "unplugged", "tank", "water", "_net_sat", "_burning", "recipe", "mode", "setting"],
	"power_box": ["line_name", "links_at", "cuts_at"],
	"wall_outlet": ["line_name", "links_at", "cuts_at", "wall_routes"],
	"light_panel": ["mode", "brightness", "colour", "used"],
	"yard_wall": ["paint", "mat", "_part_paints", "_part_mats", "_swaps", "door_mode", "band_brightness", "band_off",
		"band_colour"],
	"roof": ["paint", "mat", "glass", "_part_paints"],
	"platform": ["paint", "mat", "glass", "_tile_mats", "_tile_paints", "_deck_marks", "legs_out"],
	"light_string": ["switched_off", "mode", "colours", "swatch", "brightness", "paint"],
}
# Settings the game reads and loads as one whole row: field -> [getter, loader]. An empty row clears it.
const ROW_FIELDS := {
	"_part_paints": ["part_paints_row", "load_part_paints"],
	"_part_mats": ["part_materials_row", "load_part_materials"],
	"_swaps": ["swaps_row", "read_swaps"],
	"_tile_mats": ["tile_materials_row", "load_tile_materials"],
	"_tile_paints": ["tile_paints_row", "load_tile_paints"],
	"_deck_marks": ["marks_row", "load_marks"],
}
# Every wall, roof and fixture has some of these, too many to read each tick: the host sends them in
# its full pass only, a guest looks at a building's every SLOW_SPREAD-th edit tick.
const SLOW_SETTINGS := {"paint": true, "_p": true, "mat": true, "glass": true, "_part_paints": true, "_part_mats": true,
	"_swaps": true, "_tile_mats": true, "_tile_paints": true, "_deck_marks": true, "legs_out": true, LEGS: true,
	"door_mode": true, "band_brightness": true, "band_off": true, "band_colour": true}
const SLOW_SPREAD := 10
# near and whole-yard turns count apart: they alternate, and one shared count would skip some keys for good
var _slow_near := 0
var _slow_all := 0
var _slow_turn := 0       # the one of the two that counts for the last _edit_turn()
var _edit_near_n := 0     # how many keys at the head of the last _edit_turn() get spread like that
# what to call after new values are in, so the fitting shows them
const KIND_REFRESH := {
	"yard_light": ["_apply", "apply_tilt"],
	"work_lamp": ["_apply_brightness", "_apply_tint"],
	"pipe_valve": ["_apply"],
	"belt_gate": ["_apply_wall"],
	"wall_outlet": ["_rewire"],
	"light_panel": ["_pose"],
	"hay_excavator": ["_aim_moved", "_draw_tube"],
	"yard_fan": ["_write_dial", "_apply_lamp", "_aim_arc"],
	"jump_pad": ["_apply_lamp"],
	"yard_wall": ["_build_model", "_refresh_band_light"],
	"roof": ["_build_model"],
	"platform": ["_build_model"],
}


func _kind_of(n: Node) -> String:
	var s: Variant = n.get_script()
	return s.resource_path.get_file().get_basename() if s is Script else "node"


func _paintable(n: Node) -> bool:
	return "paint" in n and n.has_method("set_paint")


# Everything in the yard's other lists that has settings or paint, filed as
# "d:<script>": runs on every PC, only its settings travel.
var _deco_group := {}   # node instance id -> "d:<kind>", or "" for nothing to watch

func _rescan_deco(ws: Node, taken: Array) -> void:
	if _deco_group.size() > 20000:
		_deco_group.clear()
	for group: String in ws.BUILD_ARRAYS:
		if taken.has(group):
			continue
		for n in _list(group):
			if not is_instance_valid(n) or not (n is Node3D):
				continue
			var id: int = n.get_instance_id()
			if not _deco_group.has(id):
				var kind := _kind_of(n)
				_deco_group[id] = "d:" + kind if KIND_FIELDS.has(kind) or _paintable(n) else ""
			if _deco_group[id] != "":
				_file(_deco_group[id], n)


# After a batch of fields landed on one node: repaint what needs it.
func _after_fields(n: Node) -> void:
	if _kind_of(n) == "yard_light":
		n.set_power(n.line_power)   # what its sensor says counts there
	elif "legs_out" in n and "legs_stamp" in builds and n.legs_out.hash() != int(n.get_meta("mp_legs", [].hash())):
		n.set_meta("mp_legs", n.legs_out.hash())
		builds.legs_stamp += 1
		_draw_legs.call_deferred(n)
	for m in KIND_REFRESH.get(_kind_of(n), []):
		if m == "_rewire":
			# cables strung by hand: let the game restring and rebuild the grid
			if is_instance_valid(builds) and builds.has_method("_rewire_now"):
				builds.call_deferred("_rewire_now")
		elif n.has_method(m):
			n.call(m)


func _draw_legs(n: Variant) -> void:
	if not is_instance_valid(n) or not n.is_inside_tree():
		return
	if not n is Platform:
		if n.has_method("refresh_supports"):
			n.refresh_supports()
	elif n.is_tri() or not builds.has_method("regroup_deck_legs_at"):
		n.refresh_supports(true)
	else:
		builds.regroup_deck_legs_at(n.footprint(), n.top_y())


# Each machine's part list is kept between scans and dropped when the machine is gone or was
# rebuilt. A few are walked again per scan in turn, for parts the game adds while it runs
# (smoke, lamps, markers).
const REWALK_PER_SCAN := 6
var _walked := {}      # key -> the node its part list was walked from

# Animations. A guest's copy is frozen, so the host sends what each AnimationPlayer plays
# (clip, time, speed) and the guest plays it itself at full frame rate; the poses leave the
# parts those clips move alone. The VAT machines (pulper, borehole, digester...) move by a
# clock in a shader that no pose carries: the host sends its phase and speed.
const ANIM_RESEND_MS := 1000   # host: a playing clip is stated again this often
const ANIM_DRIFT_S := 0.12     # guest: seek only when further off than this
const VAT_DRIFT := 0.05
const CLOCK_VARS := ["_clock", "_vat_clock", "_gen_clock"]
const VAT_MESH_VARS := ["_vat_meshes", "_gen_vat"]
var _players := {}     # key -> Array[AnimationPlayer] in a fixed order
var _moved_ever := {}  # host: key -> {part id: true} parts seen moving at least once
var _anim_seen := {}   # host: "key#player" -> [clip, time, usec, speed, a jump] when last read
var _anim_sent := {}   # host: key -> [msec, the last state sent, the last clock sent]
var _owned := {}       # guest: key -> {part id: true} parts a clip moves
var _anim_on := {}     # guest: key -> true once a clip state was applied
var _rewalk_at := 0    # round-robin position


func _refresh_parts() -> void:
	for key in _parts.keys():
		if not _nodes.has(key) or _nodes[key] != _walked.get(key):
			_forget_parts(key)
	# rotate over the machine list itself (same order every scan): _parts
	# reorders as lists are walked again, which made a fixed step skip some
	var keys: Array = _nodes.keys()
	if keys.is_empty():
		return
	for i in mini(REWALK_PER_SCAN, keys.size()):
		_forget_parts(keys[(_rewalk_at + i) % keys.size()], true)
	_rewalk_at = (_rewalk_at + REWALK_PER_SCAN) % maxi(1, keys.size())


var _owned_due := {}   # guest: machines whose clips are to be looked through again

# same: the machine stands, only its parts are listed anew. What its clips move stays theirs meanwhile.
func _forget_parts(key: Variant, same := false) -> void:
	for d: Dictionary in [_parts, _ids, _slot, _fx, _walked, _players]:
		d.erase(key)
	if same and _anim_on.has(key):
		_owned_due[key] = true
		return
	for d: Dictionary in [_owned, _anim_on, _owned_due]:
		d.erase(key)


func _parts_of(key: String) -> Array:
	if _parts.has(key):
		return _parts[key]
	var out: Array = []
	var ids := PackedInt32Array()
	var slot := {}
	var n: Variant = _nodes.get(key)
	_walked[key] = n
	if is_instance_valid(n):
		# from the machine itself, not from its model: the fire, the lamps and the smoke
		# column are made in code and hang off the machine
		var paths := PackedStringArray()
		_walk_named(n, "", out, paths, "_claw_straw" in n)
		# A part is named by where it hangs, not by its place in the list: the game adds and
		# removes nodes of its own (alert markers, dust, range rings), and one more of those
		# would hand every pose to the wrong part.
		for i in out.size():
			# 31 bits: these ids travel in a signed 32-bit array
			var id := int(paths[i].hash()) & 0x7fffffff
			ids.append(id)
			slot[id] = i
	_parts[key] = out
	_ids[key] = ids
	_slot[key] = slot
	return out


# The part a pose or flag names, null when it is not here (any more).
func _part_at(parts: Array, slot: Dictionary, id: int) -> Node3D:
	var i: int = slot.get(id, -1)
	return parts[i] if i >= 0 and is_instance_valid(parts[i]) else null


func _ids_of(key: String) -> PackedInt32Array:
	_parts_of(key)
	return _ids.get(key, PackedInt32Array())


func _slot_of(key: String) -> Dictionary:
	_parts_of(key)
	return _slot.get(key, {})


# Every Node3D below n, each named by its path: a node's own name, or "<class>#<n>" for a node
# the engine named ("@..."), n counting earlier siblings of the same class. The engine's names
# count up differently on each PC.
func _walk_named(n: Node, prefix: String, out: Array, paths: PackedStringArray, arm := false) -> void:
	var count := {}  # class -> siblings of that class seen so far
	for child in n.get_children():
		if out.size() >= MAX_PARTS:
			return
		var cls := child.get_class()
		var seen: int = count.get(cls, 0)
		count[cls] = seen + 1
		if not (child is Node3D):
			continue
		# a robot arm's hay in the claw ("ClawStraw", made when it first bites):
		# the guest builds its own from the count, see _claw_count
		if arm and child is MultiMeshInstance3D and child.top_level:
			continue
		# the game's shadow-only copies follow their part by themselves on every PC; posed
		# too, a guest's easing pulled them behind and the shadow jumped
		if _shadow_stand_in(child):
			continue
		var nm := String(child.name)
		if nm.begins_with("@"):
			nm = "%s#%d" % [cls, seen]
		var path := nm if prefix == "" else prefix + "/" + nm
		out.append(child)
		paths.append(path)
		_walk_named(child, path, out, paths)


func _shadow_stand_in(c: Node) -> bool:
	if c is GeometryInstance3D:
		return c.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY \
			and c.has_meta("shadow_fix_off") and c.get_meta("shadow_fix_off") is bool
	if c is RemoteTransform3D:
		var to: Node = c.get_node_or_null(c.remote_path)
		return String(c.name).begins_with("ShadowProxyFollow") or (to != null and _shadow_stand_in(to))
	if c is BoneAttachment3D and c.get_child_count() > 0:
		for k in c.get_children():
			if not _shadow_stand_in(k):
				return false
		return true
	return false


# The game holds a machine's clips, slows them or draws it only a few times a second when the
# HOST's own eye is far or looks elsewhere (world/machine_lod.gd), and the host's clips and
# parts are what guests get. So machines near a guest are kept as if they stood near the
# host's eye and in view, and given back when no guest is near any more.
# The LOD class and its members are looked up by name: the demo's older build lacks some, and
# naming them in code keeps this whole file from loading there.
var _lod_cls: Variant = false  # false = not looked up yet

func _lod_static(member: String) -> Variant:
	if _lod_cls is bool:
		_lod_cls = mp._game_class("MachineLod")
	return _lod_cls.get(member) if _lod_cls != null else null


const LOD_GUEST_M := 70.0
const LOD_EVERY := 0.5
var _lod_t := 0.0
var _lod_kept := {}  # machine root instance id -> [watch dict, gate, base, offok, reach]

func _lod_for_guests(delta: float) -> void:
	_lod_t += delta
	if _lod_t < LOD_EVERY:
		return
	_lod_t = 0.0
	var spots: Array = []
	if mp.is_host and mp.active():
		spots = mp.world_sync.avatar_positions().values()
	var keep := {}
	var watched: Variant = _lod_static("_watched")
	if not spots.is_empty() and watched is Array:
		for w: Dictionary in watched:
			var root: Variant = w.get("root")
			if not is_instance_valid(root) or not root.is_inside_tree() \
			or not mp.near_any(root.global_position, spots, LOD_GUEST_M):
				continue
			var id: int = root.get_instance_id()
			keep[id] = true
			if not _lod_kept.has(id):
				_lod_kept[id] = [w, w.get("gate"), w.get("base"), w.get("offok"), w.get("reach")]
			elif w.get("gate") != null and float(w["gate"]) != INF:   # upgraded meanwhile (refit)
				_lod_kept[id][1] = w["gate"]
				_lod_kept[id][2] = w.get("base")
			_lod_regated(w, _lod_kept[id])
			w["gate"] = INF
			w["offok"] = false
			w["reach"] = Vector2(INF, INF)
	_lod_back(keep)


# The game moves every gate by the same step when the view distance changes (regate), and gives it to the meshes too:
# from ours they would be drawn at any distance.
func _lod_regated(w: Dictionary, row: Array) -> void:
	if row[1] == null or row[2] == null or w.get("base") == null or w["base"] == row[2] or float(row[1]) <= 0.0:
		return
	row[1] = float(row[1]) + float(w["base"]) - float(row[2])
	row[2] = w["base"]
	var cls := mp._game_class("MachineDrawDistance") as Script
	var draw: Variant = cls.get("instance") if cls != null else null
	for mi: Variant in w.get("near", []):
		# by its note: the range itself may have been cut to the draw distance since
		if is_instance_valid(mi) and mi.get_meta(&"machine_lod_end", 0.0) == INF:
			mi.visibility_range_end = minf(mi.visibility_range_end, row[1])
			mi.set_meta(&"machine_lod_end", row[1])
			if is_instance_valid(draw) and Cfg.machine_distance_metres() > 0.0 and draw.has_method("_adopt") and "_entries" in draw and draw._entries.has(mi.get_instance_id()):
				draw._adopt(mi, int(draw._entries[mi.get_instance_id()]["root"]))   # it has read the old note
	var far: Variant = w.get("far")
	if is_instance_valid(far) and far.visibility_range_begin == INF:
		far.visibility_range_begin = row[1]


# as the game had it, for all but these
func _lod_back(keep: Dictionary) -> void:
	for id in _lod_kept.keys():
		if keep.has(id):
			continue
		var row: Array = _lod_kept[id]
		var w: Dictionary = row[0]
		_lod_kept.erase(id)
		if row[1] != null:
			_lod_regated(w, row)
			w["gate"] = row[1]
		if row[3] == null:
			w.erase("offok")
		else:
			w["offok"] = row[3]
		if row[4] == null:
			w.erase("reach")
		else:
			w["reach"] = row[4]


# Guest: the cabinet's last end press starts a KeyForge under our own copy, and that is not
# frozen with the cabinet: it would make a key the host never knew of. The press goes to the
# host (_apply_field "_end_left"); a forge started here is taken away.
var _forge_t := 0.0

func _no_local_key(delta: float) -> void:
	_forge_t += delta
	if _forge_t < 0.2:
		return
	_forge_t = 0.0
	for c in _list("cabinets"):
		if not is_instance_valid(c) or not ("_forge" in c):
			continue
		var forge: Variant = c.get("_forge")
		if is_instance_valid(forge):
			forge.queue_free()
			c.set("_forge", null)
			mp.trace.note("cabinet: a key forge started on this guest was taken away (the host forges it)")


# ------------------------------------------------------------------ ticks

# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("machines", Time.get_ticks_usec() - t0)


# One leg of the stopwatch: from is when it began, the end is the next one's start.
func _lap(what: String, from: int) -> int:
	var now := Time.get_ticks_usec()
	mp.perf("machines." + what, now - from)
	return now


func _process_inner(delta: float) -> void:
	var t := Time.get_ticks_usec()
	_play_samples()
	_play_claws()
	_hold_pins()
	_lap("ease", t)
	if mp.is_host or not _lod_kept.is_empty():
		_lod_for_guests(delta)
	if not mp.active() or not mp.linked():
		return
	if mp.is_host:
		if mp.players.size() >= 2:
			_host_tick(delta)
	else:
		_guest_tick(delta)


func _guest_tick(delta: float) -> void:
	# the game's machine setters and getters finish a running factory step, which must not
	# happen in the middle of our update
	mp.factory_join()
	var stand: Node = mp.world_sync.sell_stand()
	if stand != null:   # one just put up sells at once
		_watch_guest_sales(stand)
	var t := Time.get_ticks_usec()
	_drain_poses()
	t = _lap("drain_poses", t)
	# before the host's fields: a take from a scanner drawer this frame is ours, not theirs
	_watch_banks()
	t = _lap("banks", t)
	_hand_hatch_hay(delta)
	_drain_fields()
	t = _lap("drain_fields", t)
	_run_cycles()
	_run_waits(delta)
	_present_smelters(delta)
	for silo in _list("silos"):
		if is_instance_valid(silo) and silo.has_method("_tick_drive"):
			silo.call("_tick_drive", delta)   # its motor's sound, from its own tick, which is off here
	_play_rakes()
	for sc in _list("scanners"):
		if is_instance_valid(sc) and sc.is_inside_tree() and sc.has_method("_tick_scan_loop"):
			var hums: bool = sc.is_scanning() and sc.power > 0.0
			sc._scan_target = sc.SCAN_LOOP_DB if hums else sc.SCAN_LOOP_SILENT
			sc._tick_scan_loop(delta)
	t = _lap("smelters", t)
	_tick_radar_marks(delta)
	_no_local_key(delta)
	_lap("radar", t)
	_feed_generators(delta)
	_tick_rescan(delta)
	# a guest works the panels on its own copy, which the machine itself
	# ignores, so watch for what the player changed and hand it to the host
	_mend_info()
	_edit_t += delta
	if _edit_t >= EDIT_TICK:
		_edit_t = 0.0
		t = Time.get_ticks_usec()
		_send_drives()
		_send_edits()
		_lap("edits", t)


func _host_tick(delta: float) -> void:
	_tick_rescan(delta)
	_watch_masts()
	var t := 0
	_t += delta
	# A pose tick is done in two halves, TICK/2 apart, each with half the time budget. The
	# turns (full refresh, far machines) count whole ticks: they move on in the first half only.
	if _t >= TICK * 0.5 and _pose_slot.take():
		_t = 0.0
		_pose_second = not _pose_second
		# (idea from xRangerDE's Multiplayer Enhanced, MIT) each tick fully refreshes the
		# machines whose turn it is, never all at once
		if not _pose_second:
			_full_phase = (_full_phase + 1) % FULL_SLICES
			if _full_phase == 0:
				_full_round += 1
		t = Time.get_ticks_usec()
		_send_poses()
		_lap("poses", t)
	# Every SETTINGS_TICK the switches and settings of the machines in reach, plus the full
	# fields (stock, counters...) of the next few: each machine gets those every FIELD_TICK.
	_settings_t += delta
	if _settings_t >= SETTINGS_TICK:
		_settings_t = 0.0
		t = Time.get_ticks_usec()
		_send_fields(true)
		t = _lap("settings", t)
		if _field_at == 0:
			_field_keys = _nodes.keys()
			_field_round += 1
		var per := maxi(1, ceili(float(_field_keys.size()) * SETTINGS_TICK / FIELD_TICK))
		var slice: Array = _field_keys.slice(_field_at, _field_at + per)
		# say everything again now and then: a guest that once got out of step (a lost
		# update, a frozen copy that moved its own counter) would stay wrong
		if _field_round % int(FIELDS_FULL_TICK / FIELD_TICK) == 0:
			for k in slice:
				var q: Variant = _vals.get(k, {}).get("queued")
				if q is Dictionary and Time.get_ticks_msec() - int(_queue_said.get(k, 0)) < QUEUE_AGAIN_MS:
					_vals[k] = {"queued": q}
				else:
					_vals.erase(k)
		_field_todo.append_array(slice)
		_field_per = per
		_field_at += per
		if _field_at >= _field_keys.size():
			_field_at = 0
		_lap("fullslice", t)
	if not _field_todo.is_empty():
		t = Time.get_ticks_usec()
		_drain_field_todo()
		_lap("fullslice", t)
	_mouth_t += delta
	if _mouth_t >= MOUTH_TICK:
		_mouth_t = 0.0
		t = Time.get_ticks_usec()
		_feed_mouths()
		_lap("mouths", t)
	_sign_t += delta
	if _sign_t >= SIGN_TICK:
		_sign_t = 0.0
		t = Time.get_ticks_usec()
		_watch_signs()
		_lap("signs", t)


# The values a sign comes from go out twice a second, some of a far machine's only every FAR_EVERY_MS. When a sign
# changes here or a smelter starts a new move, that machine does not wait for its turn.
const SIGN_TICK := 0.05
const SIGN_NEAR_EVERY := 2   # looks: near ones by halves, far ones by eighths
const SIGN_FAR_EVERY := 8
var _sign_turn := 0
var _smelter_seen := {}   # host: key -> [its three clocks, how often one was set back]
var _sign_t := 0.0
var _signs := {}   # host: key -> [its sign, is it running]

func _watch_signs() -> void:
	var watchers := _watchers()
	if watchers.is_empty():
		return
	mp.factory_join()
	_sign_turn = (_sign_turn + 1) % SIGN_FAR_EVERY
	var due := []
	for key: String in _posed:
		var n: Variant = _posed[key]
		if not is_instance_valid(n) or not n.is_inside_tree() or not n.has_method("alert_reason"):
			continue
		var turn := posmod(_sign_turn - absi(key.hash()), SIGN_FAR_EVERY)
		if turn % SIGN_NEAR_EVERY != 0 or not mp.near_any(n.global_position, watchers, RANGE if turn > 0 else FAR_RANGE):
			continue
		var now := [n.alert_reason(), n.is_running() if n.has_method("is_running") else false]
		if _is_smelter(n):
			now.append(_smelter_moves(key, n))
		var was: Variant = _signs.get(key)
		_signs[key] = now
		if was != null and was != now:
			due.append(key)
			_waits_sent.erase(key)
			_looked.erase(key)
			_quiet.erase(key)
			_far_sent.erase(key)
	if not due.is_empty():
		_send_fields(false, due)


func _smelter_moves(key: String, n: Node) -> Array:
	var at := [float(n.get("_load_clock")), float(n.get("_heat_clock")), float(n.get("_pour_clock"))]
	var was: Array = _smelter_seen.get(key, [at, 0])
	var back := int(was[1])
	for i in 3:
		if at[i] < was[0][i] - 0.01:
			back += 1
	_smelter_seen[key] = [at, back]
	return [back, at[0] >= 0.0, at[1] >= 0.0, n.get("_casting_metal"), n.get("_held_out")]


func _watchers() -> Array:
	return mp.world_sync.watcher_spots()


func _near(at: Vector3, watchers: Array) -> bool:
	return mp.near_any(at, watchers, RANGE)


const NEAR_POSE_MS := 90.0
const FAR_RANGE := 90.0     # metres: out to here every MID_POSE_EVERY-th pose tick
const MID_POSE_EVERY := 2   # 5 a second
const FAR_POSE_EVERY := 4   # the rest of the yard: 2.5 a second (FULL_SLICES is a multiple of both)
const NEAR_SHARE_US := 4000 # of POSE_BUDGET_US: the near ones first, the rest for the far ones
var _due_at := 0            # host: where the far ones carry on next tick


# Where a drone in the air is, null for one that is parked (or no drone).
func _flying_at(n: Node) -> Variant:
	if not ("_parked" in n) or not ("_phase" in n) or bool(n.get("_parked")):
		return null
	var body: Variant = n.get("_model")
	return body.global_position if is_instance_valid(body) and body is Node3D and body.is_inside_tree() else null


func _send_poses() -> void:
	var watchers := _watchers()
	if watchers.is_empty():
		return
	var batch := {}
	var full_batch := {}
	_mat_vals.clear()
	# a time budget per tick, carried on next tick from where it stopped
	var t0 := Time.get_ticks_usec()
	var walks := 0
	# Every machine in the yard moves on a guest: near ones every tick, out to FAR_RANGE every
	# MID_POSE_EVERY-th, the rest every FAR_POSE_EVERY-th, by turns.
	var now := _host_ms()
	var near: Array = []   # [when last looked at, key]
	var due_k: Array = []
	for key: String in _posed:
		var group: String = _group.get(key, "")
		var n: Variant = _posed[key]
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var at: Vector3 = n.global_position
		# a drone counts by where it flies, not only by its pad
		var flies: Variant = _flying_at(n) if group == "hay_drones" else null
		if _near(at, watchers) or (flies != null and _near(flies, watchers)):
			var looked := float(_looked.get(key, 0.0))
			if now - looked > NEAR_POSE_MS:
				near.append([looked, key])
			continue
		if _pose_second:
			continue   # far ones: once per whole tick, in its first half
		var every := MID_POSE_EVERY if mp.near_any(at, watchers, FAR_RANGE) else FAR_POSE_EVERY
		if flies != null:
			every = 1
		# by the same turn as the full refresh below, so a far one still gets its full one
		if posmod(_full_phase - absi(key.hash()), every) == 0:
			due_k.append(key)
	# the near ones that waited longest first, the others from where the budget stopped them last tick; the near
	# ones get NEAR_SHARE_US of the budget first, the far ones the rest (with no share of their own they starved)
	near.sort()
	var dfirst := _due_at if _due_at < due_k.size() else 0
	var n_near := near.size()
	var keys: Array = near.map(func(e: Array) -> String: return e[1]) + due_k.slice(dfirst) + due_k.slice(0, dfirst)
	var total := keys.size()
	var step := 0
	var due_done := 0
	while step < total:
		var spent := Time.get_ticks_usec() - t0
		if spent > POSE_BUDGET_US / 2:
			break
		if step < n_near and spent > NEAR_SHARE_US / 2:
			step = n_near   # the rest of the near ones go on next tick
			continue
		var key: String = keys[step]
		step += 1
		if step > n_near:
			due_done = step - n_near
		var turn := absi(key.hash())
		# A busy tick can leave a near one out just when its turn comes: made up for at its next look. Not the far
		# ones, their share of the budget is too small for that.
		var round_no := (_full_round * FULL_SLICES + _full_phase + FULL_SLICES - turn % FULL_SLICES) / FULL_SLICES
		var done: int = _full_done.get_or_add(key, round_no)
		_full = round_no > done and (step <= n_near or turn % FULL_SLICES == _full_phase)
		_deep = _full and (round_no + turn) / DEEP_EVERY > (done + turn) / DEEP_EVERY
		var n: Node = _nodes[key]
		if not _parts.has(key):
			if walks >= POSE_WALKS:
				continue
			walks += 1
		var parts := _parts_of(key)
		if parts.is_empty():
			continue
		if _full:
			_full_done[key] = round_no
		# Every part now and then, not only the ones that just moved: poses go out on an
		# unreliable channel, and a part that moves once and stops would stay wrong for good.
		var last: Dictionary = _sent.get(key, {})
		var ever: Dictionary = _moved_ever.get(key, {})
		var since: Dictionary = _since.get(key, {"i": {}, "f": {}, "x": {}})
		if _full:
			# a part that never moved is still where the first send or the guest's own load put it
			last = last.duplicate()
			for id in ever if _deep else since["i"]:
				last.erase(id)
			_since.erase(key)
		else:
			_since[key] = since
		var part_ids := _ids_of(key)
		var shown: PackedByteArray = _flags.get(key, PackedByteArray())
		var flags := shown.duplicate()
		var lively: Dictionary = _lively.get_or_add(key, {})
		var fresh := shown.size() != parts.size()
		var look := _parts_to_look_at(key, parts.size(), fresh)
		flags.resize(parts.size())
		var moved := PackedInt32Array()
		var rows := StreamPeerBuffer.new()
		var known := lively.size()
		var at := 0
		while at < look.size():
			# one that starts is seldom alone
			if lively.size() > known and look.size() < parts.size():
				look.append_array(range(parts.size()))
			var i: int = look[at]
			at += 1
			if not is_instance_valid(parts[i]):
				continue
			var node: Node3D = parts[i]
			var id := part_ids[i]
			var flag := _flags_of(node)
			if flag != flags[i]:
				flags[i] = flag
				if not fresh:
					lively[id] = true
			var xf := node.transform
			var was: Variant = last.get(id)
			if was != null:
				if was == xf or _same(was, xf):
					continue
				ever[id] = true
				lively[id] = true
			last[id] = xf
			if not _full:
				since["i"][id] = true
			moved.append(id)
			_put_part(rows, xf)
		_sent[key] = last
		_moved_ever[key] = ever
		var entry := {}
		if moved.size() > 0:
			entry["i"] = moved
			entry["t"] = rows.data_array
		var again: Dictionary = since["f"] if _full else {}
		if _deep or not again.is_empty() or shown != flags:
			_flags[key] = flags
			var all := _deep or shown.size() != flags.size()
			var fl := PackedInt32Array()
			for i in parts.size():
				if not all and shown[i] == flags[i] and not again.has(i):
					continue
				if not _full:
					since["f"][i] = true
				fl.append(part_ids[i])
				fl.append(flags[i])
			entry["f"] = fl
		_read_anims(key, n, entry)
		_read_cycle(key, n, entry)
		_read_waits(key, n, entry)
		if "_claw_straw" in n:
			var c := _claw_count(n)
			if _full or int(_claw_sent.get(key, -1)) != c:
				_claw_sent[key] = c
				entry["c"] = c
		var fx_ids := PackedInt32Array()
		var fx_vals := PackedFloat32Array()
		_read_fx(key, look, fx_ids, fx_vals, since["x"])
		if fx_vals.size() > 0:
			entry["xi"] = fx_ids
			entry["xv"] = fx_vals
		if not entry.is_empty():
			if _quiet.erase(key):
				entry["h"] = roundi(now - float(_looked[key]))
			var short: Variant = _short_key(key)
			if _full:
				full_batch[key] = entry
				_named[key] = true
			else:
				batch[short] = entry
		else:
			_quiet[key] = true
		_looked[key] = now
	if not _pose_second:   # the second half has no far ones: keep their turn where it is
		_due_at = (dfirst + due_done) % maxi(1, due_k.size()) if due_done < due_k.size() else 0
	for full: bool in [true, false]:
		var part: Dictionary = full_batch if full else batch
		if part.is_empty():
			continue
		if mp.over_steam:
			_send_small(part, full, now)
		else:
			_send_batch(part, full, now)


# Most of a machine never moves: every time only the parts that ever changed, and one in LOOK_TURNS of the others.
const LOOK_TURNS := 8
var _lively := {}   # host: key -> {part id: true} parts seen changing
var _looked := {}
var _quiet := {}    # host: key -> true: nothing had changed then

func _parts_to_look_at(key: String, n: int, all: bool) -> Array:
	if _full or all:
		return range(n)
	var turn := int(_look_turn.get(key, 0))
	_look_turn[key] = (turn + 1) % LOOK_TURNS
	var out := range(turn, n, LOOK_TURNS)
	var slot := _slot_of(key)
	for id in _lively[key]:
		if slot.has(id):
			out.append(slot[id])
	return out


var _look_turn := {}


# Over Steam in small pieces: big machine updates (up to 9 KB in one message) crashed guests
# there. A machine too big for a message of about a kilobyte is split into pieces a guest can apply one by one.
const PIECE_PARTS := 10
const PIECE_PAIRS := 40
const SMALL_RAW := 1800   # before packing: that halves it at least

func _send_small(batch: Dictionary, full: bool, at: float) -> void:
	var pieces: Array = []  # [key, sub entry]
	for key in batch:
		var e: Dictionary = batch[key]
		if var_to_bytes(e).size() < SMALL_RAW - 100:
			pieces.append([key, e])
			continue
		var from := pieces.size()
		var av := {}
		for k in ["a", "v", "c", "k", "w"]:
			if e.has(k):
				av[k] = e[k]
		if not av.is_empty():
			pieces.append([key, av])
		if e.has("f"):
			var f: PackedInt32Array = e["f"]
			for a in range(0, f.size(), PIECE_PAIRS * 2):
				pieces.append([key, {"f": f.slice(a, a + PIECE_PAIRS * 2)}])
		if e.has("xi"):
			var xi: PackedInt32Array = e["xi"]
			var xv: PackedFloat32Array = e["xv"]
			for a in range(0, xv.size(), PIECE_PAIRS):
				pieces.append([key, {"xi": xi.slice(a * 2, (a + PIECE_PAIRS) * 2),
					"xv": xv.slice(a, a + PIECE_PAIRS)}])
		if e.has("i"):
			var ids: PackedInt32Array = e["i"]
			var rows: PackedByteArray = e["t"]
			var begin := 0
			for a in range(0, ids.size(), PIECE_PARTS):
				var end := begin
				for k in mini(PIECE_PARTS, ids.size() - a):
					end += _part_size(rows[end])
				pieces.append([key, {"i": ids.slice(a, a + PIECE_PARTS), "t": rows.slice(begin, end)}])
				begin = end
		if e.has("h"):
			for p in pieces.slice(from):
				p[1]["h"] = e["h"]
	var out := {}
	var size := 8  # var_to_bytes(out).size(): the dictionary header plus each key and value
	for p in pieces:
		var more := var_to_bytes(p[0]).size() + var_to_bytes(p[1]).size()
		if not out.is_empty() and (out.has(p[0]) or size + more > SMALL_RAW):
			_send_batch(out, full, at)
			out = {}
			size = 8
		out[p[0]] = p[1]
		size += more
	if not out.is_empty():
		_send_batch(out, full, at)


func _send_batch(batch: Dictionary, full: bool, at: float) -> void:
	batch["@t"] = at
	var p: Array = mp.pack(batch)
	# The periodic full refresh has to arrive, the moves in between may drop. A batch bigger
	# than a packet would be lost with any fragment of it (over Steam none gets that big).
	if full or (not mp.over_steam and p[0].size() > BIG_PACKET):
		mp._rx_machines_big.rpc(p[0], p[1])
	else:
		mp._rx_machines.rpc(p[0], p[1])


# A part's place: a byte that says how, then its origin (1 = in mm) and its basis (2 = a turn and nothing else,
# as a quaternion; some parts are scaled or skewed).
func _put_part(to: StreamPeerBuffer, xf: Transform3D) -> void:
	var o := xf.origin
	var b := xf.basis
	var mm := maxf(absf(o.x), maxf(absf(o.y), absf(o.z))) < 32.0
	var turned := b.is_conformal() and absf(b.x.length_squared() - 1.0) < 0.002 and b.determinant() > 0.0
	to.put_u8(int(mm) | (int(turned) << 1))
	if mm:
		to.put_16(roundi(o.x * 1000.0))
		to.put_16(roundi(o.y * 1000.0))
		to.put_16(roundi(o.z * 1000.0))
	else:
		to.put_float(o.x)
		to.put_float(o.y)
		to.put_float(o.z)
	if turned:
		var q := b.get_rotation_quaternion()
		to.put_16(roundi(q.x * 32767.0))
		to.put_16(roundi(q.y * 32767.0))
		to.put_16(roundi(q.z * 32767.0))
		to.put_16(roundi(q.w * 32767.0))
	else:
		for v: Vector3 in [b.x, b.y, b.z]:
			to.put_half(v.x)
			to.put_half(v.y)
			to.put_half(v.z)


func _part_size(how: int) -> int:
	return 1 + (6 if how & 1 else 12) + (8 if how & 2 else 18)


func _get_part(from: StreamPeerBuffer) -> Transform3D:
	var how := from.get_u8()
	var o := Vector3(from.get_16(), from.get_16(), from.get_16()) / 1000.0 if how & 1 \
		else Vector3(from.get_float(), from.get_float(), from.get_float())
	if how & 2:
		var q := Quaternion(from.get_16(), from.get_16(), from.get_16(), from.get_16())
		return Transform3D(Basis(q.normalized()) if q.length_squared() > 1.0 else Basis(), o)
	return Transform3D(Basis(Vector3(from.get_half(), from.get_half(), from.get_half()),
		Vector3(from.get_half(), from.get_half(), from.get_half()),
		Vector3(from.get_half(), from.get_half(), from.get_half())), o)


# Between its full words (reliable, every 2 s, they say the name) a machine goes by a number, once the first of them
# is out: a guest drops a number it was never told the name of.
var _key_of := {}   # number -> key; "" on the host: two keys have it, both go by name
var _named := {}    # host: key -> true: a full word of it went out since the last guest came

func _short_key(key: String) -> Variant:
	var number := key.hash()
	if _key_of.get_or_add(number, key) != key:
		_key_of[number] = ""
	return number if _named.has(key) and _key_of[number] == key else key


# bit 0: the part is drawn. bit 1: its particles are running.
func _flags_of(n: Node3D) -> int:
	var f := 1 if n.visible else 0
	if (n is GPUParticles3D or n is CPUParticles3D) and n.emitting:
		f |= 2
	return f


func _same(a: Transform3D, b: Transform3D) -> bool:
	if a.origin.distance_squared_to(b.origin) > MOVE_EPS * MOVE_EPS:
		return false
	return a.basis.x.distance_squared_to(b.basis.x) < ANG_EPS * ANG_EPS \
		and a.basis.y.distance_squared_to(b.basis.y) < ANG_EPS * ANG_EPS \
		and a.basis.z.distance_squared_to(b.basis.z) < ANG_EPS * ANG_EPS


var _field_keys: Array = []  # the machines the rolling full pass walks this round
var _field_todo: Array = []  # host: machines of the full pass not sent yet, a few go each frame
var _field_at := 0
var _field_round := 0
var _field_per := 0
const FIELD_TODO_US := 1000
const FIELD_TODO_STEP := 16


func _drain_field_todo() -> void:
	var t0 := Time.get_ticks_usec()
	# a slow host falls behind: send it all
	if _field_todo.size() > 3 * maxi(_field_per, FIELD_TODO_STEP):
		_send_fields(false, _field_todo)
		_field_todo = []
		return
	var i := 0
	while i < _field_todo.size() and Time.get_ticks_usec() - t0 < FIELD_TODO_US:
		_send_fields(false, _field_todo.slice(i, i + FIELD_TODO_STEP))
		i += FIELD_TODO_STEP
	_field_todo = _field_todo.slice(i)


const SETTINGS_REACH := 14.0  # metres: the fast settings pass only looks this far

var _slowest_us := 0      # diagnostics: the slowest single field this pass
var _slowest_what := ""

func _send_fields(only_settings := false, keys: Array = []) -> void:
	_slowest_us = 0
	_send_fields_inner(only_settings, keys)
	if _slowest_us > 1500:
		mp.trace.note("slow field %s %.1f ms" % [_slowest_what, _slowest_us / 1000.0])


# A full silo's list is over 100 KB and changes with every wad. The count goes out by itself
# ("stored"), so the list may be some seconds old.
const QUEUE_MS := 10000
const QUEUE_NEAR_MS := 3000
const QUEUE_NEAR_M := 8.0
const QUEUE_AGAIN_MS := 30000  # said again this often, changed or not: a guest's copy can have been built anew
var _queue_at := {}   # host: key -> msec its list was last looked at
var _queue_said := {}

var _queue_no := {}   # key -> number of the last word of its list, on both sides

# The whole list, or what left it at the front and came at the back since the last word.
func _queue_word(key: String, was: Variant, now: Variant) -> Variant:
	if not (now is Dictionary):
		return now
	_queue_no[key] = int(_queue_no.get(key, 0)) + 1
	var change: Dictionary = _queue_change(was["rle"], now["rle"]) if was is Dictionary else {}
	if change.is_empty():
		change = {"rle": now["rle"]}
	change["no"] = _queue_no[key]
	return change


const QUEUE_LOOK := 300   # runs that may have left at the front

func _queue_change(was: Array, now: Array) -> Dictionary:
	if now.is_empty():
		return {}
	var cut := 0
	for k in mini(was.size(), QUEUE_LOOK):
		if was[k][0] == now[0][0]:
			var kept := was.size() - k
			var c := cut + maxi(int(was[k][1]) - int(now[0][1]), 0)
			var add: Array = now.slice(kept)
			if kept <= now.size():
				var more := int(now[kept - 1][1]) - int(was[-1][1])
				if more > 0:
					add.push_front([now[kept - 1][0], more])
			var change := {"cut": c, "add": add}
			if _queue_after(was, change) == now:
				return change if add.size() < now.size() else {}
		cut += int(was[k][1])
	return {}


func _queue_after(was: Array, change: Dictionary) -> Array:
	var cut := int(change["cut"])
	var k := 0
	while k < was.size() and cut >= int(was[k][1]):
		cut -= int(was[k][1])
		k += 1
	var out: Array = was.slice(k)
	if cut > 0 and not out.is_empty():
		out[0] = [out[0][0], int(out[0][1]) - cut]
	for run: Array in change["add"]:
		if not out.is_empty() and out[-1][0] == run[0]:
			out[-1] = [run[0], int(out[-1][1]) + int(run[1])]
		else:
			out.append(run)
	return out


# Guest: the whole list again. null: we missed the one it goes on from, the next whole one comes within QUEUE_AGAIN_MS.
func _queue_heard(key: String, word: Dictionary, was: Variant) -> Variant:
	var no := int(word["no"])
	var follows: bool = was is Dictionary and int(_queue_no.get(key, -1)) == no - 1
	if not word.has("rle") and not follows:
		return null
	_queue_no[key] = no
	return {"rle": word["rle"] if word.has("rle") else _queue_after(was["rle"], word)}


func _queue_waits(key: String, at: Vector3, watchers: Array) -> bool:
	var now := Time.get_ticks_msec()
	var wait := QUEUE_NEAR_MS if mp.near_any(at, watchers, QUEUE_NEAR_M) else QUEUE_MS
	if now - int(_queue_at.get(key, -QUEUE_MS)) < wait:
		return true
	_queue_at[key] = now
	return false


# only_settings: the fast pass (switches, recipes, modes), so a machine turned on or off shows
# for everybody at once. The rest (stock, counters) goes out every FIELD_TICK.
func _send_fields_inner(only_settings: bool, keys: Array) -> void:
	var batch := {}
	var watchers := _watchers()
	# the fast pass only needs the machines our own farmer can reach, the rolling full pass
	# catches the others
	var here := _own_spot() if only_settings else Vector3.INF
	for key: String in (keys if not keys.is_empty() else _nodes.keys()):
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			continue
		var at := _pos_of(n)
		if here != Vector3.INF and n.is_inside_tree() \
		and at.distance_squared_to(here) > SETTINGS_REACH * SETTINGS_REACH:
			continue
		var group: String = _group.get(key, "")
		var names: Array = _settings_of(group) if only_settings else _fields_of(group)
		if names.is_empty():
			continue
		var was: Dictionary = _vals.get(key, {})
		var diff := {}
		var near := only_settings or _near(at, watchers)
		# far away they still go out now and then: a stale timer reads as a warning
		if not near and Time.get_ticks_msec() - int(_far_sent.get(key, -FAR_EVERY_MS)) >= FAR_EVERY_MS:
			near = true
			_far_sent[key] = Time.get_ticks_msec()
		for f: String in names:
			if not near and NEAR_ONLY.has(f):
				continue
			if (only_settings and SLOW_SETTINGS.has(f)) or (WAITS.has(f) and _posed.has(key)):
				continue   # the waits go with the poses, see _read_waits
			if f == "queued" and was.get(f) is Dictionary and _queue_waits(key, at, watchers):
				continue
			var t0 := Time.get_ticks_usec()
			var v: Variant = _get_field(n, f)
			if not _can_send(v):
				continue
			if not was.has(f) or not _equal(was[f], v):
				if f == "tier_index" and mp.is_host and _same_machine(key, n) and was.has(f):
					_note_tier(key, n, 1)
				if only_settings and was.has(f) and f != "_jam" \
				and Time.get_ticks_msec() - int(_guest_edit_at.get(key, -100000)) > 1500:
					mp.trace.act("ev=press m=%s f=%s" % [_mid(key), f])
					mp.trace.bump("presses")
				diff[f] = v
				if f == "queued":
					diff[f] = _queue_word(key, was.get(f), v)
					if not (diff[f] is Dictionary) or diff[f].has("rle"):
						_queue_said[key] = Time.get_ticks_msec()
				was[f] = _copy(v)
			var spent := Time.get_ticks_usec() - t0
			if spent > _slowest_us:
				_slowest_us = spent
				_slowest_what = "%s.%s" % [key, f]
		_vals[key] = was
		if not diff.is_empty():
			batch[key] = diff
	_send_field_batch(batch)


func _send_field_batch(batch: Dictionary) -> void:
	_rows_first(batch)
	if batch.is_empty():
		return
	var p: Array = mp.pack(batch)
	mp._rx_machine_fields.rpc(p[0], p[1])


# ------------------------------------------------------------------ from the net

# Applied a little at a time in _drain_poses: one full refresh near a busy factory took up to
# 230 ms in one frame.
func on_poses(packed: PackedByteArray, raw_size: int) -> void:
	var batch: Variant = mp.unpack(packed, raw_size, MAX_RAW)
	if not (batch is Dictionary) or not batch.has("@t"):
		return
	var t := float(batch["@t"])
	var off := _host_ms() - t
	if off < _pose_off:
		_pose_off = off
	else:
		_pose_off += (off - _pose_off) * 0.002
	batch.erase("@t")
	for host_key in batch:
		if host_key is String:
			_key_of[host_key.hash()] = host_key
		elif not _key_of.has(host_key):
			continue
		_pose_queue.append([host_key if host_key is String else _key_of[host_key], batch[host_key], t])


const DRAIN_BUDGET_US := 3000  # guest: applying poses, per frame
const POSE_BUDGET_US := 6000   # host: per pose tick; 3000 left the arms of busy yards updated 2-3 times a second
const POSE_WALKS := 2          # new part lists built per frame at most
var _pose_second := false      # host: this pose pass is the second half of its tick
var _pose_queue: Array = []    # guest: [host key, entry, host ms] waiting to be applied
var _walk_frame := -1          # the frame _walk_n counts for
var _walk_n := 0


# False when this machine's part list is missing and this frame has built its share already.
func _walk_ok(key: String) -> bool:
	if _parts.has(key):
		return true
	var f := Engine.get_process_frames()
	if f != _walk_frame:
		_walk_frame = f
		_walk_n = 0
	if _walk_n >= POSE_WALKS:
		return false
	_walk_n += 1
	return true


func _drain_poses() -> void:
	if _pose_queue.is_empty():
		return
	var t0 := Time.get_ticks_usec()
	var n := 0
	while n < _pose_queue.size():
		if Time.get_ticks_usec() - t0 > DRAIN_BUDGET_US:
			break
		var e: Array = _pose_queue[n]
		var key := _local_key(e[0])
		if key != "":
			if not _walk_ok(key):
				break
			_apply_pose(key, e[1], e[2])
		n += 1
	if n > 0:
		_pose_queue = _pose_queue.slice(n)
	# never let a backlog grow: old animation frames are worth nothing
	if _pose_queue.size() > 400:
		_pose_queue = _pose_queue.slice(_pose_queue.size() - 400)


func _apply_pose(key: String, entry: Dictionary, t: float) -> void:
	var parts := _parts_of(key)
	if parts.is_empty():
		return
	var slot := _slot_of(key)
	var stood := _note_word(key, t, int(entry.get("h", 0)))
	if entry.has("f"):
		var flags: PackedInt32Array = entry["f"]
		for k in range(0, flags.size() - 1, 2):
			var part := _part_at(parts, slot, flags[k])
			if part != null:
				_set_flags(part, flags[k + 1])
	if entry.has("xi") and entry.has("xv"):
		on_fx(key, entry["xi"], entry["xv"])
	if entry.has("a"):
		_apply_anims(key, entry["a"])
	if entry.has("v"):
		_apply_vat(key, entry["v"])
	if entry.has("k"):
		_hear_cycle(key, entry["k"], t)
	# a full word sent again on the way comes after newer ones
	if entry.has("w") and (not _waits_at.has(key) or t >= _waits_at[key][2]):
		_waits_at[key] = [entry["w"], Time.get_ticks_msec(), t]
	if entry.has("c"):
		_queue_claw(key, t, int(entry["c"]))
	if not entry.has("t") or not entry.has("i"):
		return
	var moved: PackedInt32Array = entry["i"]
	var rows := StreamPeerBuffer.new()
	rows.data_array = entry["t"]
	var owned: Dictionary = _owned.get(key, {}) if _anim_on.has(key) else _riders_of(key)
	for j in moved.size():
		if rows.get_available_bytes() < 1 \
		or rows.get_available_bytes() < _part_size(rows.data_array[rows.get_position()]):
			break
		var to := _get_part(rows)
		if not slot.has(moved[j]) or owned.has(moved[j]):
			continue
		var part := _part_at(parts, slot, moved[j])
		_add_sample(key, moved[j], t, stood, to, part.transform if part != null else to)


func _set_flags(n: Node3D, f: int) -> void:
	var on := (f & 1) != 0
	if n.visible != on:
		n.visible = on
	var running := (f & 2) != 0
	if (n is GPUParticles3D or n is CPUParticles3D) and n.emitting != running:
		n.emitting = running


# Applying a batch and repainting what it changed takes time, so it waits here and goes in a
# little per frame, like the poses.
const FIELD_BUDGET_US := 2000
var _field_queue: Array = []  # guest: [host key, values] not applied yet
var _redraw_due := {}         # guest: machine key -> true: its gauges want repainting

func on_fields(batch: Dictionary) -> void:
	for host_key in batch:
		_field_queue.append([String(host_key), batch[host_key]])


func _drain_fields() -> void:
	if _field_queue.is_empty() and _redraw_due.is_empty():
		return
	mp.factory_join()
	var t0 := Time.get_ticks_usec()
	var done := 0
	while done < _field_queue.size() and Time.get_ticks_usec() - t0 < FIELD_BUDGET_US:
		var e: Array = _field_queue[done]
		done += 1
		_apply_fields_of(e[0], e[1])
	_field_queue = _field_queue.slice(done)
	for key in _redraw_due.keys():
		if Time.get_ticks_usec() - t0 >= FIELD_BUDGET_US:
			break
		_redraw_due.erase(key)
		_redraw(key)
	_lap("fields", t0)


func _apply_fields_of(host_key: String, diff: Dictionary) -> void:
	var key := _local_key(host_key)
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n):
		return
	# a scanner drawer's needles: keep our own takes and puts the host has not answered yet
	var bank_in: bool = diff.has("banked") and _bank_list(diff["banked"]) != null
	if bank_in:
		diff = diff.duplicate()
		diff["banked"] = _bank_filter(key, diff["banked"])
	# what the host says, so we can tell a setting the player just changed from one it handed down
	var known: Dictionary = _theirs.get(key, {})
	var changed := false
	if diff.get("queued") is Dictionary:
		diff = diff.duplicate()
		var list: Variant = _queue_heard(key, diff["queued"], known.get("queued"))
		if list == null:
			diff.erase("queued")
		else:
			diff["queued"] = list
	# we changed this machine a moment ago: a packet already on its way would flip our switch
	# back. Keep ours; the edit tick sees the difference and asks again.
	var fresh := Time.get_ticks_msec() - int(_edit_at.get(key, -100000)) < EDIT_GUARD_MS
	var ours: Dictionary = _edit_sent.get(key, {})
	var settings: Array = _settings_of(_group.get(key, ""))
	for f: String in diff:
		var v: Variant = diff[f]
		var had := known.has(f)
		var before: Variant = known.get(f)
		known[f] = v
		if f == "stored" and n.has_meta("mp_host"):
			n.set_meta("mp_host", int(v))   # _hand_hatch_hay adds what is still on its way
			continue
		if f == "_burning":
			n.set_meta("mp_burning", bool(v))
		var same := _equal(_get_field(n, f), v)
		if settings.has(f):
			var mine: Variant = ours.get(f)   # [value, msec]
			if f == "sections" and same and mine == null and had and not _equal(before, v) and n.has_method("mast_parts"):
				_even_masts(known.get("paid_extra"), n.paid_extra)   # pressed here too, and the host never hears of it
			if f == "tier_index" and _same_machine(key, n) and same and mine == null and had and not _equal(before, v):
				_even_tier(n, known.get("paid_cost"), known.get(PARTS))
			if mine == null:
				# the host only repeats itself, but the player has changed this here and the edit
				# tick has not sent it yet. Not the jam meter, which runs down on its own.
				if had and _equal(before, v) and not same and f != "_jam":
					continue
			elif fresh:
				# only an edit the host has not answered yet is protected: once it says our
				# value back, its word counts again
				if mine[0] != v:
					continue
				# it does say ours back, but the player has switched again since: the next edit
				# tick sends that
				if not same:
					ours.erase(f)
					continue
		ours.erase(f)
		if same or (CYCLE_FIELDS.has(f) and _cycle_at.has(key) and _runs_on_core(n)):
			continue
		if f == "_left_at" and v is Array and known.has("_clock"):
			# a silo's times of the host's clock, in ours
			var ahead := float(n.get("_clock")) - float(known["_clock"])
			v = v.map(func(at: float) -> float: return at + ahead)
		_apply_field(n, f, v)
		if f == "fuel" and had and float(v) > float(before):
			_show_feed(n)
		elif f == "completed_cycles" and had and int(v) > int(before) and n.has_method("_play_cycle_sound"):
			n.call("_play_cycle_sound")
		elif f == "_caught" and had and int(v) > int(before):
			Audio.play_3d("needle_ting", n.global_position + Vector3(0, 1.2, 0), -4.0)
			Audio.play_3d("needle", n.global_position + Vector3(0, 1.2, 0), _const_of(n, "ALARM_DB", -6.0))
		# a timer ticking on is nothing to repaint a machine for
		if not NEAR_ONLY.has(f):
			changed = true
	_theirs[key] = known
	if bank_in:
		_bank_note(key, n)
	if _is_smelter(n):
		_drive_smelter(n)
	if changed:
		_redraw_due[key] = true
		_after_fields(n)


# The smelter's arms are played by the shader from a clock per group (where it started, from
# which position, how fast). The game sets those in its work tick, which is off on a guest, so
# the same clocks are started here; only one that drifted gets set again.
const VAT_LOAD := 0
const VAT_HEAT := 1
const VAT_CAST := 2
const VAT_SLACK := 0.35  # seconds: a little late is not worth a visible jump
const PRESENT_NEAR := 40.0

func _is_smelter(n: Variant) -> bool:
	return is_instance_valid(n) and n.has_method("cast_metal") and n.has_method("_set_clock")


func _drive_smelter(n: Node) -> void:
	_drive_clock(n, VAT_LOAD, float(n.get("_load_clock")), float(n.get("_load_rate")))
	_drive_clock(n, VAT_HEAT, float(n.get("_heat_clock")), float(n.get("_heat_rate")))
	# copper and iron share one long clip: iron's part starts further along
	var metal := str(n.get("_casting_metal"))
	var at := -1.0
	if metal != "":
		at = float(n.get("_pour_clock"))
		if metal == "iron":
			at += _iron_starts_at(n)
	_drive_clock(n, VAT_CAST, at, float(n.get("_cast_rate")))


var _iron_at := -1.0

func _iron_starts_at(n: Node) -> float:
	if _iron_at < 0.0:
		var s: Variant = n.get_script()
		var known: Dictionary = s.get_script_constant_map() if s is Script else {}
		_iron_at = float(known.get("TIMELINE_IRON_AT", 0.0))
	return _iron_at


func _drive_clock(n: Node, group: int, at: float, rate: float) -> void:
	var clocks: Variant = n.get("_clocks")
	if not (clocks is Array) or group >= clocks.size():
		return
	var ran := float(clocks[group].z)
	if at < 0.0:
		if ran != 0.0:
			n.call("_set_clock", group, 0.0, 0.0)
		return
	if absf(ran - rate) > 0.01 or absf(float(n.call("clock_position", group)) - at) > VAT_SLACK:
		n.call("_set_clock", group, at, rate)


# What the machine's own tick would have moved on since the last word from the host, and its own
# drawing code for what it shows (the pot, the stream, the ingot), that only near this player.
func _present_smelters(delta: float) -> void:
	var here := _own_spot()
	if here == Vector3.INF:
		return
	for n in _list("pelletizers"):
		if not _is_smelter(n) or not n.is_inside_tree():
			continue
		var load_at := float(n.get("_load_clock"))
		if load_at >= 0.0:
			n.set("_load_clock", load_at + delta * float(n.get("_load_rate")))
		var heat_at := float(n.get("_heat_clock"))
		if heat_at >= 0.0:
			n.set("_heat_clock", heat_at + delta * float(n.get("_heat_rate")))
		if str(n.get("_casting_metal")) != "":
			n.set("_pour_clock", float(n.get("_pour_clock")) + delta * float(n.get("_cast_rate")))
		if here.distance_squared_to(n.global_position) > PRESENT_NEAR * PRESENT_NEAR:
			continue
		# off the core nobody else lets its furnace roar or wakes its smoke and metal after a pause
		if n.has_method("_tick_roar"):
			n.call("_tick_roar", delta)
		if n.has_method("_wake_vfx") and (float(n.get("furnace_heat")) > 0.0 or str(n.get("_casting_metal")) != ""):
			n.call("_wake_vfx")
		# newer builds draw it themselves, both at once run its effects at twice the speed
		var shows: Variant = _lod_static("_show_ids")
		if not (shows is Dictionary and shows.has(n.get_instance_id())):
			n.call("present", delta, true)


# A guest's machine is frozen, so it never repaints its gauges, readout, heap and lamps from
# what it holds. Only drawing methods, and only the ones the machine has.
var _held_stand_in: Node3D = null  # guest: what a drone "holds" while the host's holds something
const REDRAW := ["_apply_dials", "_apply_heap", "_apply_readout", "_apply_lamps",
	"_apply_spin", "_draw_spin", "_apply_meter", "_apply_gauge", "_apply_lamp",
	"_refresh_screen", "_apply_cannon", "_sync_counts", "_sync_mould"]

func _redraw(key: String) -> void:
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n):
		return
	# Drawing must not touch how its clips play, those follow the host (_apply_anims): the
	# briquette press's _apply_spin sets their speed from the stopped copy's own numbers.
	var ps := _players_of(key)
	var speeds := PackedFloat32Array()
	for p in ps:
		speeds.append(p.speed_scale if is_instance_valid(p) else 0.0)
	for m in REDRAW:
		if n.has_method(m) and n.get_method_argument_count(m) == 0:
			n.call(m)
	for i in ps.size():
		if is_instance_valid(ps[i]) and ps[i].speed_scale != speeds[i]:
			ps[i].speed_scale = speeds[i]


# Guest: a machine we have just put up, with the settings that went out in its row. The host's first word about it takes
# seconds, and what the player sets until then would not count as a change.
func note_new(rows: Array) -> void:
	if mp.is_host or rows.is_empty():
		return
	_rescan()
	var spots := {}
	for d in rows:
		for v in [d.get("a"), d.get("position"), d.get("xform")] + (d["p"].values() if d.get("p") is Dictionary else []):   # a fixture's place is in "p"
			if v is Transform3D:
				v = v.origin
			if v is Vector3:
				spots[mp.world_sync._qv(v)] = true
	for key in _nodes:
		var n: Variant = _nodes[key]
		if _theirs.has(key) or not is_instance_valid(n) or not spots.has(mp.world_sync._qv(_pos_of(n))):
			continue
		var known := {}
		for f in _settings_of(_group.get(key, "")):
			var v: Variant = n.get("switched_off") if f == "_off" and "switched_off" in n else _get_field(n, f)
			if v != null:
				known[f] = _copy(v)
		_theirs[key] = known


# Guest: anything in SETTINGS that no longer matches what the host last told us is something
# the player just did on a panel. Send it and remember it as the new agreed value, so it does
# not go out again every tick while we wait for the echo.
func _send_edits() -> void:
	if _theirs.is_empty():
		return
	var batch := {}
	var now := Time.get_ticks_msec()
	var turn := _edit_turn()
	for i in turn.size():
		var key: String = turn[i]
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			continue
		# nothing from the host yet: a difference would be our own ignorance, not the player's doing
		var known: Dictionary = _theirs.get(key, {})
		if known.is_empty():
			continue
		var diff := {}
		var sent: Dictionary = _edit_sent.get(key, {})
		var fresh_value := false
		var slow_now := i >= _edit_near_n or (i + _slow_turn) % SLOW_SPREAD == 0
		for f in _settings_of(_group.get(key, "")):
			if not known.has(f):
				continue
			if not slow_now and SLOW_SETTINGS.has(f):
				continue
			# a work lamp keeps its switch in _off itself, the other lights do not
			var v: Variant = n.get("switched_off") if f == "_off" and "switched_off" in n else _get_field(n, f)
			if v == null or v == known[f]:
				continue
			# a jam only goes this way when we cleared one by hand; any other difference
			# (meter, decay) is the host's to decide
			if f == "_jam" and not (v is Dictionary and known[f] is Dictionary \
			and bool(known[f].get("jammed", false)) and not bool(v.get("jammed", false))):
				continue
			# the same value went out a moment ago and the host has not taken it: ask once more
			# after EDIT_RESEND_MS, or it goes out 20 times a second and floods the connection
			var last: Variant = sent.get(f)
			if last != null and last[0] == v:
				if now - int(last[1]) < EDIT_RESEND_MS:
					continue
			else:
				fresh_value = true
			sent[f] = [_copy(v), now]
			diff[f] = v
			known[f] = _copy(v)
		if not diff.is_empty():
			_edit_sent[key] = sent
			batch[key] = diff
			# a repeat does not restart the guard: once that runs out the host's value wins
			if fresh_value:
				_edit_at[key] = now
	_send_edit_batch(batch)


func _send_edit_batch(batch: Dictionary) -> void:
	if not batch.is_empty():
		_rows_first(batch)
		mp.to_host(&"_rx_machine_edit", [batch])
		_press_marks(batch, "")


# What the game turns or shifts where it stands (a belt hanger) goes out as a new row as well, and that one has to be
# there first: with the setting there already, the old row would not be found any more. And where belts at a T-junction
# have changed its arms, the word about what fell off it goes with their rows.
func _rows_first(batch: Dictionary) -> void:
	if batch.values().any(func(diff: Variant) -> bool: return diff is Dictionary and (diff.has("_p") or diff.has("entry") or diff.has("out_lane"))):
		mp.world_sync.flush_builds_now()


# Guest: the rake panel's Back/Forward only sets _drive_left on our stopped copy. Hand each
# press to the host and clear ours, so the buttons free up; the yard's change brings the rake
# here at its new spot.
func _send_drives() -> void:
	var batch := {}
	for key in _posed:
		if _group.get(key, "") != "piston_rakes":
			continue
		var n: Variant = _posed[key]
		if not is_instance_valid(n) or not ("_drive_left" in n):
			continue
		var left := float(n.get("_drive_left"))
		if left != 0.0:
			n.set("_drive_left", 0.0)
			batch[key] = {"_drive": signf(left)}
	_send_edit_batch(batch)


# "act ev=press m=splitters/1a2b3c f=forced_side" in the log: a button or switch a player used.
# by=guest on the host for one a guest pressed.
var _guest_edit_at := {}   # host: machine key -> msec a guest's edit was applied

func _mid(key: String) -> String:
	return "%s/%06x" % [_group.get(key, "?"), key.hash() & 0xffffff]


func _press_marks(batch: Dictionary, by: String) -> void:
	for key in batch:
		var fs: Variant = batch[key]
		if not (fs is Dictionary):
			continue
		var k := _local_key(String(key)) if by != "" else String(key)
		for f in fs:
			mp.trace.act("ev=press m=%s f=%s%s" % [_mid(k if k != "" else String(key)), f, by])
			mp.trace.bump("presses")


# Looking at every machine 20 times a second is too much. The ones around us, where the open
# panel is, go each tick and the rest in turn. With the mouse free (a panel, the menu) all of
# them go every EDIT_FREE_ALL-th tick.
const EDIT_NEAR := 14.0
const EDIT_NEAR_EVERY := 0.5
const EDIT_ALL_EVERY := 2.0
var _edit_near: Array = []
var _edit_near_t := 0.0
var _edit_all: Array = []
var _edit_i := 0

const EDIT_FREE_ALL := 4
var _edit_free_n := 0

func _edit_turn() -> Array:
	if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return _edit_turn_near()
	_edit_free_n += 1
	if _edit_free_n >= EDIT_FREE_ALL:
		_edit_free_n = 0
		_edit_near_n = _nodes.size()
		_slow_all = (_slow_all + 1) % SLOW_SPREAD
		_slow_turn = _slow_all
		return _nodes.keys()
	_edit_turn_near()   # keeps the near list fresh (and turns the rolling pass)
	return _edit_near


func _edit_turn_near() -> Array:
	_edit_near_t += EDIT_TICK
	if _edit_near_t >= EDIT_NEAR_EVERY or _edit_all.size() != _nodes.size():
		_edit_near_t = 0.0
		_edit_all = _nodes.keys()
		_edit_near = []
		var here := _own_spot()
		if here != Vector3.INF:
			for key in _edit_all:
				var n: Variant = _nodes[key]
				if is_instance_valid(n) and n.is_inside_tree() \
				and here.distance_squared_to(n.global_position) < EDIT_NEAR * EDIT_NEAR:
					_edit_near.append(key)
	var turn: Array = _edit_near.duplicate()
	_edit_near_n = turn.size()
	_slow_near = (_slow_near + 1) % SLOW_SPREAD
	_slow_turn = _slow_near
	var total := _edit_all.size()
	if total > 0:
		var step := mini(total, ceili(float(total) * EDIT_TICK / EDIT_ALL_EVERY))
		for i in step:
			turn.append(_edit_all[(_edit_i + i) % total])
		_edit_i = (_edit_i + step) % total
	return turn


# Host: hand the machines whatever a guest has put in their mouths. A copy somebody else owns
# is frozen, and a machine skips a frozen body that is not riding a belt. Taking the item over
# here lets the machine's own code do the rest.
func _feed_mouths() -> void:
	var props: Node = mp.world_sync.props_sync
	if not is_instance_valid(props):
		return
	# loose straw thrown in by a guest, not only their items
	var straws: Node = mp.world_sync.strands_sync
	var watchers := _watchers()
	if watchers.is_empty():
		return
	var joined := false
	for key in _mouthed:
		var n: Variant = _mouthed[key]
		if not is_instance_valid(n) or not n.is_inside_tree() or not _near(n.global_position, watchers):
			continue
		for a in mp.world_sync.mouths_of(n, _mouths_of[n.get_script()]):
			if not a.is_inside_tree():
				continue
			if not joined and not (a is Area3D):
				joined = true
				mp.factory_join()   # a running factory step may change the game's own volume
			for body in a.call("get_overlapping_bodies"):
				if not props.host_take(body) and is_instance_valid(straws):
					straws.host_take(body)


# An excavator's dig zone set by a guest: what the game's set_tube() does after the angles, or
# the host's never moves there. New target for the arm, state MOVING, tube redrawn, woken up.
const AIM_FIELDS := ["aimed", "aim_yaw", "aim_pitch", "aim_intake"]

func _retube(n: Node) -> void:
	if not n.has_method("aim_controls") or not ("_want" in n) or not bool(n.get("aimed")):
		return
	var states: Variant = n.get_script().get_script_constant_map().get("State")
	if not (states is Dictionary) or not states.has("MOVING"):
		return
	n.set("_want", n.call("aim_controls", 0.0))
	if "_extending" in n:
		n.set("_extending", false)
	if "_acc" in n:
		n.set("_acc", 0.0)
	n.set("state", int(states["MOVING"]))
	if "_tube_key" in n:
		n.set("_tube_key", "")
	if n.has_method("_draw_tube"):
		n.call("_draw_tube")
	if n.has_method("_wake"):
		n.call("_wake")


# Two pressed for the same mast at once: it stands once, and only one of them pays for it or is paid back.
const MASTS_MS := 1500
var _masts := {}   # host: key -> [sections, msec they changed, the parts paid for them, and before that, who has been evened out]

func _settle_masts(key: String, c: Node, from: int) -> void:
	_watch_masts()
	var m: Array = _masts.get(key, [0, -MASTS_MS, {}, {}, []])
	if Time.get_ticks_msec() - int(m[1]) > MASTS_MS or from in m[4]:
		return
	_even_masts(m[3], m[2])
	m[4].append(from)


# What one press took or gave back, the other way round. The masts a crane was built with give nothing back.
func _even_masts(before: Variant, now: Dictionary) -> void:
	if not before is Dictionary:
		return
	for id in before.merged(now):
		var more := int(now.get(id, 0)) - int(before.get(id, 0))
		if more > 0:
			GameState.depot_refund({id: more})
		elif more < 0:
			mp.world_sync.take_parts({id: -more})


func _watch_masts() -> void:
	for c in _list("skyline_cranes"):
		if not is_instance_valid(c) or not c.is_inside_tree():
			continue
		var key := _key("skyline_cranes", c)
		var was: Array = _masts.get(key, [])
		if was.is_empty():
			_masts[key] = [c.sections, -MASTS_MS, c.paid_extra.duplicate(), {}, []]
		elif was[0] != c.sections:
			_masts[key] = [c.sections, Time.get_ticks_msec(), c.paid_extra.duplicate(), was[2], []]


# The same for an upgrade: it is a model better once.
var _tier_up := {}   # host: key -> [msec, its price before, the parts in it before, who has paid]

func _even_tier(n: Node, cost: Variant, parts: Variant) -> void:
	if (cost is float or cost is int) and n.get("paid_cost") != null and float(n.paid_cost) > float(cost) and float(cost) >= 0.0:
		mp.world_sync._give_back(float(n.paid_cost) - float(cost))
	if parts is Dictionary:
		var now: Dictionary = _get_field(n, PARTS)
		var more := {}
		for id in now:
			if int(now[id]) > int(parts.get(id, 0)):
				more[id] = int(now[id]) - int(parts.get(id, 0))
		if not more.is_empty():
			GameState.depot_refund(more)


# Another one can stand on the spot by now: a bigger model set down there is no upgrade.
var _tier_of := {}   # key -> instance id of the machine whose model we last heard or said

func _same_machine(key: String, n: Node) -> bool:
	var was: Variant = _tier_of.get(key)
	_tier_of[key] = n.get_instance_id()
	return was == n.get_instance_id()


func _settle_tier(key: String, n: Node, tier: int, from: int) -> void:
	if not _same_machine(key, n):
		_tier_up.erase(key)
		return
	var said: Dictionary = _vals.get(key, {})
	if said.has("tier_index") and int(said["tier_index"]) != int(n.tier_index):   # ours, not sent yet
		_note_tier(key, n, 1)
	if tier != int(n.tier_index):
		_note_tier(key, n, from)
		return
	var e: Array = _tier_up.get(key, [])
	if not e.is_empty() and Time.get_ticks_msec() - e[0] < MASTS_MS and not from in e[3]:
		e[3].append(from)
		_even_tier(n, e[1], e[2])


func _note_tier(key: String, n: Node, who: int) -> void:
	var said: Dictionary = _vals.get(key, {}) if who == 1 else {"paid_cost": n.get("paid_cost"), PARTS: _get_field(n, PARTS).duplicate()}
	_tier_up[key] = [Time.get_ticks_msec(), said.get("paid_cost"), said.get(PARTS), [who]]


# Host: a guest worked a panel. The machine is ours to run, so apply it here.
var _edits_of := 0   # host: whose settings we are taking over

func on_edit(from: int, batch: Dictionary) -> void:
	if not mp.is_host or not mp.players.has(from):
		return
	mp.factory_join()
	_edits_of = from
	_press_marks(batch, " by=guest")
	var echo := {}
	for guest_key in batch:
		var key := _local_key(String(guest_key))
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			continue
		var names: Array = _settings_of(_group.get(key, ""))
		var diff: Dictionary = batch[guest_key]
		var was: Dictionary = _vals.get(key, {})
		_guest_edit_at[key] = Time.get_ticks_msec()
		var aimed_now := false
		if diff.has("sections") and n.has_method("mast_parts") and int(diff["sections"]) == int(n.sections):
			_settle_masts(key, n, from)
		if diff.has("tier_index") and "tier_index" in n:
			_settle_tier(key, n, int(diff["tier_index"]), from)
		for f: String in diff:
			# only ever the settings: a guest does not get to set our stock
			if names.has(f):
				_apply_field(n, f, diff[f])
				if AIM_FIELDS.has(f):
					aimed_now = true
			# forget what we last sent for it either way, so the next field tick states our
			# value again: that puts a guest back in line when we would not take the change
			was.erase(f)
		_vals[key] = was
		_after_fields(n)
		if aimed_now:
			_retube(n)
		# say our value back now, not on the next field pass: a change of ours in between would
		# go out instead of the echo, and the guest would keep its own edit against it and undo ours
		var back := {}
		for f: String in diff:
			if not names.has(f):
				continue
			var v: Variant = _get_field(n, f)
			if _can_send(v):
				back[f] = v
				was[f] = _copy(v)
		if not back.is_empty():
			echo[key] = back
	_send_field_batch(echo)
	# the next field pass runs at once, for the others
	_settings_t = SETTINGS_TICK


# ---------------------------------------------------------------- scanner drawer
# A scanner keeps the needles it found in its drawer (`banked`, needle indices), and the host's
# list counts. A guest hands every take and put to the host (_rx_bank_req, on the needle
# channel, so it arrives before the needle's own spawn/claim/gone), which changes its list and
# says it back at once. Until then the guest keeps its own change against the host's older
# word. Who holds the needle itself is settled by the needle claim in mp_world.
const BANK_PEND_MS := 4000
var _bank_seen := {}   # guest: scanner key -> [node, its list as we last left it, the same as the game keeps it]
var _bank_pend := {}   # guest: scanner key -> {entry: [true = taken, false = put back, msec]}
var bank_reqs := 0     # test counters: drawer changes a guest sent / the host took
var bank_done := 0


# Guest, every frame: what the player took out of (or put into) a scanner drawer here.
func _watch_banks() -> void:
	# the game's own list, not _nodes: a new scanner is not in there until the next rescan
	for n in _list("scanners"):
		if not is_instance_valid(n) or not (n is Node3D):
			continue
		var key := _key("scanners", n)
		# compare the game's own value first: copying every drawer each frame took most of a
		# guest's frame
		var raw: Variant = n.get("banked")
		var seen: Variant = _bank_seen.get(key)
		if seen != null and seen[0] == n and _bank_same(seen[2], raw):
			continue
		var cur: Variant = _bank_list(raw)
		if cur == null:
			continue
		# Watched from the first sight, before the host's first field update: the list a new
		# copy starts with is the host's too, and a stopped scanner never fills its own drawer.
		if seen == null or seen[0] != n:
			_bank_note(key, n)
			continue
		var was: Array = seen[1]
		if was == cur:
			continue
		for e in was:
			if not cur.has(e):
				_bank_req(key, "take", e)
		for e in cur:
			if not was.has(e):
				_bank_req(key, "put", e)
		_bank_note(key, n)


func _bank_note(key: String, n: Node) -> void:
	var raw: Variant = n.get("banked")
	var cur: Variant = _bank_list(raw)
	if cur != null:
		# a copy: a packed array out of get() is shared with the game, which takes needles off it in place
		_bank_seen[key] = [n, cur, raw.duplicate()]


# Same drawer list as the one we kept? Native compare, no copy (the per-frame path).
func _bank_same(kept: Variant, raw: Variant) -> bool:
	return typeof(kept) == typeof(raw) and kept == raw


# The drawer list as a plain Array (the game may keep it packed), and back to its own type.
func _bank_list(v: Variant) -> Variant:
	if v is Array:
		return v.duplicate(true)
	if v is PackedInt32Array or v is PackedInt64Array or v is PackedFloat32Array:
		return Array(v)
	return null


func _bank_like(model: Variant, a: Array) -> Variant:
	if model is PackedInt32Array:
		return PackedInt32Array(a)
	if model is PackedInt64Array:
		return PackedInt64Array(a)
	if model is PackedFloat32Array:
		return PackedFloat32Array(a)
	if model is Array:
		var out: Array = model.duplicate()   # keeps the element type
		out.assign(a)
		return out
	return a


func _bank_req(key: String, kind: String, entry: Variant) -> void:
	var pend: Dictionary = _bank_pend.get(key, {})
	pend[entry] = [kind == "take", Time.get_ticks_msec()]
	_bank_pend[key] = pend
	bank_reqs += 1
	mp.trace.act("ev=bank_%s m=%s needle=%s" % [kind, _mid(key), str(entry)])
	mp._rx_bank_req.rpc_id(1, key, kind, entry)


# Guest: the host's drawer list with our own unanswered takes and puts kept.
func _bank_filter(key: String, theirs: Variant) -> Variant:
	var pend: Dictionary = _bank_pend.get(key, {})
	var got: Variant = _bank_list(theirs)
	if pend.is_empty() or got == null:
		return theirs
	var out: Array = got
	var now := Time.get_ticks_msec()
	for e in pend.keys():
		var took: bool = bool(pend[e][0])
		if now - int(pend[e][1]) > BANK_PEND_MS:
			pend.erase(e)   # no answer in time: the host's list wins
		elif took and out.has(e):
			out.erase(e)    # the host has not taken it off yet
		elif took:
			pend.erase(e)   # gone there too: settled
		elif not out.has(e):
			out.append(e)   # not back in there yet
		else:
			pend.erase(e)   # back in there too: settled
	if pend.is_empty():
		_bank_pend.erase(key)
	return _bank_like(theirs, out)


# Host: a guest took a needle out of a scanner drawer, or put one back.
func on_bank_req(from: int, guest_key: String, kind: String, entry: Variant) -> void:
	if not mp.is_host or not mp.players.has(from):
		return
	var key := _local_key(guest_key)
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n) or _group.get(key, "") != "scanners":
		return
	var list: Variant = n.get("banked")
	var got: Variant = _bank_list(list)
	if got == null:
		return
	var arr: Array = got
	var ok := false
	if kind == "take" and arr.has(entry):
		arr.erase(entry)
		ok = true
	elif kind == "put" and not arr.has(entry):
		# only a needle nobody else holds (the guest's own claim counts as theirs)
		var holder: int = mp.world_sync._holder_of(entry) if entry is int else 0
		if holder == 0 or holder == from:
			arr.append(entry)
			ok = true
	if ok:
		if list is Array:
			list.assign(arr)
		else:
			n.set("banked", _bank_like(list, arr))
		bank_done += 1
		if n.has_method("_refresh_screen"):
			n.call("_refresh_screen")
	mp.trace.act("ev=bank_%s m=%s needle=%s by=guest %s" % [kind, _mid(key), str(entry), "ok" if ok else "refused"])
	# say our list back now, taken or not: a refused take puts the card back on the guest
	if _vals.has(key):
		_vals[key].erase("banked")
	_send_fields(false, [key])


# ---------------------------------------------------------------- jams
# Machines that can choke on scrap keep it in a ScrapJam object (scrap_jam). It travels as the
# made-up field "_jam". The host's copy is the real one: guests get it and light the game's
# own jam glow, and a guest who clears a jam by hand sends the cleared state back.
const JAM_GLOW_PATH := "res://scripts/build/jam_glow.gd"
var _jam_glow: Object = null
var _jam_glow_tried := false


# Times that run all the time: rounded, or they would go out on every pass.
const COARSE := {"starved_for": 0.5, "blocked_for": 0.5, "arriving": 0.5, "full_wait": 0.5, "behind": 0.1,
	# -1 when stopped: only "running or not" matters on a guest
	"_run": 1.0}

# What only a panel or a lamp right in front of a player shows and changes all the time: held
# back for a machine nobody is standing near.
const FAR_EVERY_MS := 3000
var _far_sent := {}  # machine key -> when it last went out in full while far away
const NEAR_ONLY := {"_t": true, "_press": true, "_grind": true, "_wrap": true, "_cycle": true,
	"_bed": true, "_stage": true, "_out_left": true,
	"_out_strands": true, "_cycle_left": true, "_emit_left": true, "_loads": true,
	"_loads_total": true, "_outgoing": true, "behind": true, "arriving": true, "full_wait": true,
	"starved_for": true, "blocked_for": true, "_clock": true, "_left_at": true,
	"furnace_heat": true, "_holding": true, "_stuck": true,
	"_load_clock": true, "_heat_clock": true, "_pour_clock": true, "_gripped": true, "_released": true,
	"_held_out": true, "activity": true, "_handoff_at": true, "_cast_length": true,
	"_phase": true, "_wait": true, "_wait_traffic": true, "_wrong_fuel": true, "_run": true,
	"_held_on": true}


# A silo's "queued" holds every wad inside it, often thousands of identical entries. It
# travels as runs: [[entry, how many], ...].
func _rle(q: Array) -> Array:
	var out: Array = []
	var prev: Variant = null
	var count := 0
	for e in q:
		if count > 0 and e == prev:
			count += 1
		else:
			if count > 0:
				out.append([prev, count])
			prev = e
			count = 1
	if count > 0:
		out.append([prev, count])
	return out


func _unrle(runs: Array) -> Array:
	var out: Array = []
	for r in runs:
		if r is Array and r.size() == 2:
			for i in clampi(int(r[1]), 0, 100000):
				out.append(r[0].duplicate(true) if r[0] is Dictionary else r[0])
	return out


# A field's value as it goes over the wire.
func _get_field(n: Node, f: String) -> Variant:
	if ROW_FIELDS.has(f):
		var getter: String = ROW_FIELDS[f][0]
		return n.call(getter) if n.has_method(getter) else null
	if f == "_sale":
		return n.get_meta("mp_sale") if n.has_meta("mp_sale") else null
	if f == "_makes_none":
		if not "made_kw" in n:
			return null
		return float(n.get("made_kw")) <= 0.0 if mp.is_host else n.get_meta("mp_makes_none", false)
	if f == "_caught":
		return n.get_meta("mp_caught", 0)
	if f == "_bales":
		return n.get("_charge") if _is_panel_press(n) else null
	if f == "_held_on":
		return (1 if n.get("_held") != null else 0) if "_held" in n else null
	if f == "_net_sat":
		if not mp.is_host:
			return n.get_meta("mp_net_sat") if n.has_meta("mp_net_sat") else null
		var grid: Variant = builds.get("grid") if builds != null else null
		if grid == null:
			return null
		return snappedf(float(grid.call("report", n).get("satisfaction", 1.0)), 0.01)
	if COARSE.has(f):
		var v: Variant = n.get(f)
		return snappedf(float(v), float(COARSE[f])) if v != null else null
	if f == "_marks":
		if not n.has_method("marks"):
			return null
		var marked: Array = []
		for m in n.call("marks"):
			marked.append(int(m.get("index", -1)))
		marked.sort()
		return marked
	if f == "queued":
		var q: Variant = n.get("queued")
		if q is Array and q.size() > 16:
			return {"rle": _rle(q)}
		return q
	if f == "_p":
		if not n.has_method("apply_params") or not n.has_method("to_dict"):
			return null
		var d: Variant = n.call("to_dict")
		return d.get("p") if d is Dictionary else null
	if f == "_stowed":
		return n.call("stowed_records") if n.has_method("stowed_records") else null
	if f == "_drive":
		return null   # an action, never a value to compare (see _send_drives)
	if f == "_links":
		return n.call("links_to_save") if n.has_method("links_to_save") and n.has_method("load_links") else null
	if f == PARTS:
		# without a mark: what a machine of this model takes
		if n.has_meta(&"paid_parts") or not "tier_index" in n or not builds.has_method("paid_parts_of"):
			return n.get_meta(&"paid_parts", {})
		return builds.paid_parts_of(n)
	if f == LEGS:
		return n.get_meta(&"legs_out", []) if n.has_meta(&"machine_legs") or n.has_meta(&"legs_out") else null
	if f == "_jam":
		var sj: Variant = n.get("scrap_jam")
		if not (sj is Object) or not sj.has_method("to_dict"):
			return null
		# "decay" is a running timer: unrounded it would go out on every pass
		var d: Dictionary = sj.call("to_dict")
		if d.has("decay"):
			d["decay"] = snappedf(float(d["decay"]), 1.0)
		return d
	return n.get(f)


func _apply_wires(n: Node, f: String, v: Variant) -> void:
	if not (v is Array) or not is_instance_valid(builds):
		return
	var cuts: bool = f == "cuts_at"
	var was: Array = n.get(f).duplicate()
	var routes: Variant = n.get("wall_routes")   # joining and cutting drops them
	routes = routes.duplicate(true) if routes is Array else null
	for at in v:
		if not was.has(at):
			var other := _pole_at(at)
			if other != null:
				builds.call("cut_poles" if cuts else "join_poles", n, other)
	for at in was:
		if not v.has(at):
			var other := _pole_at(at)
			if other == null:
				continue
			if cuts:
				builds.call("join_poles", n, other)
			elif not other.links_at.any(func(p: Vector3) -> bool: return p.distance_to(n.global_position) < 0.05):
				# Not cut_poles: that marks the two as cut apart, and here a pole between them can have gone. Where
				# somebody has cut it, cuts_at says so.
				n.call("unlink", other)
				other.call("unlink", n)
				builds.call("_rewire_now")
			else:
				# laid anew from the other end: that one has the cable now, nobody cut it
				n.call("unlink", other)
				if not other.strung_to(n):
					var there: Array = other.links_at.duplicate()
					var span: Array[PowerPole] = [n]
					other.add_links(span)
					other.links_at.assign(there)
				builds.call("_rewire_now")
	# word for word the host's, or a guest would take the difference for an edit
	n.get(f).assign(v)
	if routes is Array and n.get("wall_routes") != routes:
		_apply_routes(n, routes if cuts else routes.filter(func(r: Dictionary) -> bool: return v.has(r["at"])))


# How a cable laid along a wall runs from this outlet. Without it the game takes the straight line, through the wall.
func _apply_routes(n: Node, v: Variant) -> void:
	if not v is Array or not n.has_method("valid_wall_route_row"):
		return
	n.wall_routes.assign(v.filter(func(r: Variant) -> bool: return n.valid_wall_route_row(r)))
	(n.get_script() as Script).set("wall_route_revision", int(n.get("wall_route_revision")) + 1)


func _pole_at(at: Variant) -> Node:
	var grid: Variant = builds.get("grid")
	var poles: Variant = grid.call("_poles") if grid != null and grid.has_method("_poles") else builds.get("power_poles")
	if not (poles is Array) or not (at is Vector3):
		return null
	var best: Node = null
	var best_d := 0.05
	for p in poles:
		if is_instance_valid(p):
			var d: float = p.global_position.distance_to(at)
			if d < best_d:
				best_d = d
				best = p
	return best


# The needles a radar marked, by index. The marks themselves are made and timed
# here, the way the radar does it, since a guest's radar is stopped.
func _apply_marks(n: Node, v: Variant) -> void:
	if not (v is Array) or not n.has_method("_add_mark"):
		return
	var have := {}
	for m in n.call("marks"):
		have[int(m.get("index", -1))] = true
	if v.is_empty():
		if not have.is_empty():
			n.call("clear_marks")
		return
	var data: Dictionary = n.call("tier_data")
	var fired := int(n.get("_fired_tier")) if "_fired_tier" in n else -1
	if fired >= 0 and fired < Cfg.RADAR_TIERS.size():
		data = Cfg.RADAR_TIERS[fired]
	for index in v:
		if have.has(int(index)):
			continue
		var body: Variant = n.call("_body_of", int(index))
		var ride := {}
		if body == null and bool(data.get("packed", false)):
			body = n.call("_block_of", int(index))
			for r in n.call("riding_in_yard") if body == null else []:
				if int(r.get("index", -1)) == int(index):
					ride = r
		if body == null and ride.is_empty() and (int(index) >= GameState.needle_taken.size() or GameState.needle_taken[int(index)] != 0):
			continue   # it is not here yet: the host says it again
		n.call("_add_mark", int(index), data, body, ride)


# A guest's hatch is stopped and its count is the host's. Hay a guest's vac puts in goes to the
# host's hatch, and is counted here on top of the host's last word for as long as that may not have it
# yet, or the vac would find the same room again and the host's hatch would drop it all on the ground.
const HATCH_WAIT_MS := 1000    # and the way there and back
const HATCH_HAND_TICK := 0.1
const HATCH_HAND_MAX := 500
var _hatch_hay := {}   # guest: hatch -> strands to hand over
var _hatch_t := 0.0

func _hand_hatch_hay(delta: float) -> void:
	var now := Time.get_ticks_msec()
	var wait := HATCH_WAIT_MS + 2000.0 * _one_way()
	for h in _list("dump_hatches"):
		if not is_instance_valid(h):
			continue
		var stored := int(h.get("stored"))
		if not h.has_meta("mp_host"):
			h.set_meta("mp_host", stored)
			h.set_meta("mp_told", stored)
			h.set_meta("mp_puts", [])
		var puts: Array = h.get_meta("mp_puts")
		var more := stored - int(h.get_meta("mp_told"))
		if more > 0:
			_hatch_hay[h] = int(_hatch_hay.get(h, 0)) + more
			puts.append([now, more])
		while not puts.is_empty() and now - puts[0][0] > wait:
			puts.pop_front()
		var count := int(h.get_meta("mp_host"))
		for p in puts:
			count += p[1]
		count = mini(count, stored + int(h.call("room")))
		if count != stored:
			h.set("stored", count)
			if h.has_method("_refresh_fill"):
				h.call("_refresh_fill")   # the hay in its tray
		h.set_meta("mp_told", count)
	_hatch_t += delta
	if _hatch_t < HATCH_HAND_TICK or _hatch_hay.is_empty() or not mp.linked():
		return
	_hatch_t = 0.0
	for h in _hatch_hay:
		if is_instance_valid(h):
			mp._rx_event.rpc_id(1, "hatch_hay", {"at": h.global_position, "n": int(_hatch_hay[h])})
	_hatch_hay.clear()


func on_hatch_hay(data: Dictionary) -> void:
	var at: Variant = data.get("at")
	var n := clampi(int(data.get("n", 0)), 0, HATCH_HAND_MAX)
	if not mp.is_host or not (at is Vector3) or n <= 0:
		return
	for h in _list("dump_hatches"):
		if is_instance_valid(h) and h.global_position.distance_to(at) < KEY_SLACK:
			n -= int(h.call("take_loose", n))
			break
	if is_instance_valid(mp.world_sync.props_sync):
		mp.world_sync.props_sync.spill_hay(at, n)


# A guest's power grid runs on the guest. Its generators make what the guest's own line asks
# for, times how well the host's line is fed, so a guest is short exactly when the host is.
# With the host's output as it is, any difference in demand would read as a shortage.
const POWER_TICK := 0.2
var _power_t := 0.0

func _feed_generators(delta: float) -> void:
	_power_t += delta
	if _power_t < POWER_TICK or not is_instance_valid(builds):
		return
	var since := _power_t
	_power_t = 0.0
	var grid: Variant = builds.get("grid")
	if grid == null:
		return
	for g in grid.call("machines"):
		if not is_instance_valid(g) or not g.has_method("deliverable_kw") or not ("made_kw" in g):
			continue
		if g.has_meta("mp_burning") and g.has_method("_run_loop_db"):
			g._loop_target = g._run_loop_db() if g.get_meta("mp_burning") else g.RUN_LOOP_SILENT
		# its panel's "not enough fuel is coming": the game counts that in the look _no_slow_look (mp_world) stops
		if "_fuel_short_for" in g:
			var drains: bool = not bool(g.get("switched_off")) and not g.is_full() \
				and float(g.get("arriving")) < float(g.burning_strands()) * 0.9
			g.set("_fuel_short_for", float(g.get("_fuel_short_for")) + since if drains else 0.0)
		var report: Dictionary = grid.call("report", g)
		var could := float(report.get("could", 0.0))
		var able := float(g.call("deliverable_kw"))
		if could <= 0.0 or able <= 0.0 or bool(g.get_meta("mp_makes_none", false)):
			g.set("made_kw", 0.0)
			continue
		var fed := float(report.get("demand", 0.0)) * float(g.get_meta("mp_net_sat", 1.0))
		g.set("made_kw", minf(able, fed * able / could))


func _tick_radar_marks(delta: float) -> void:
	for n in _list("needle_radars"):
		if is_instance_valid(n) and n.has_method("_tick_marks") and not n.call("marks").is_empty():
			n.call("_tick_marks", delta)


func _apply_jam(n: Node, v: Variant) -> void:
	var sj: Variant = n.get("scrap_jam")
	if not (v is Dictionary) or not (sj is Object) or not sj.has_method("from_dict"):
		return
	# from a guest: only ever take a clear, a new jam is the host's to decide
	if mp.is_host and (bool(v.get("jammed", false)) or not bool(sj.get("jammed"))):
		return
	sj.call("from_dict", v)
	if mp.is_host:
		return
	# the guest's machine is frozen, so it never lights its own glow
	if not _jam_glow_tried:
		_jam_glow_tried = true
		if ResourceLoader.exists(JAM_GLOW_PATH):
			var s: Script = load(JAM_GLOW_PATH)
			if s != null and s.can_instantiate():
				_jam_glow = s.new()
	if _jam_glow == null:
		return
	if bool(sj.get("jammed")):
		var icon: Variant = sj.call("icon") if sj.has_method("icon") else null
		_jam_glow.call("light", n, icon)
	elif bool(_jam_glow.call("is_lit", n)):
		_jam_glow.call("put_out", n)


# Through the machine's own setter when it has one: several repaint lamps or dials from there.
func _apply_field(n: Node, f: String, v: Variant) -> void:
	if f == "legs_out" and f in n:
		n.set_meta("mp_legs", n.legs_out.hash())   # as it is drawn, see _after_fields
	if ROW_FIELDS.has(f):
		var loader: String = ROW_FIELDS[f][1]
		if (v is Array or v is PackedInt32Array) and n.has_method(loader):
			n.call(loader, v)
			# a platform does not notice by itself that it has to be rebuilt
			if "_built_span" in n:
				n.set("_built_span", Vector2.ZERO)
		return
	if f == "_jam":
		_apply_jam(n, v)
		return
	if f == "_combo" or f == "_sale":
		_apply_stand(n, f, v)
		return
	# its status line counts "_held != null" as on board, and nothing else reads it on a stopped
	# drone: one shared stand-in node, never in the tree
	if f == "_held_on":
		if "_held" in n:
			if int(v) != 0 and n.get("_held") == null:
				if _held_stand_in == null:
					_held_stand_in = Node3D.new()
				n.set("_held", _held_stand_in)
			elif int(v) == 0 and n.get("_held") == _held_stand_in:
				n.set("_held", null)
		return
	if f == "_stowed":
		# the list itself, not restore_stowed(): a depot drone's version hands what it held back
		# to the depot (GameState.depot_give), which from a guest makes the stock twice
		var pod: Variant = n.get("_stowed")
		if v is Array and pod is Array:
			pod.assign(v)
			n.set("_lamps_lit", -1)
			if n.has_method("_show_fill"):
				n.call("_show_fill")
		return
	if f == "wall_routes":
		_apply_routes(n, v)
		return
	if f == PARTS:
		if v is Dictionary and not v.is_empty() and builds.has_method("set_paid_parts"):
			builds.set_paid_parts(n, v)
		return
	if f == "glass_spot":
		n.set(f, v)
		if n.is_inside_tree() and n.has_method("_lay"):
			n.call("_lay")
		return
	if f == "segments" and n.has_method("set_shape"):
		n.call("set_shape", int(v))
		return
	if f == "paint" and n is Conveyor and builds.has_method("paint_bends"):
		for k in builds.paint_bends(n):   # the bend at its end is painted with it
			k.set("paint", v)
			if k.has_method("repaint"):
				k.call("repaint")
	if f == LEGS:
		if not v is Array:
			return
		if v.is_empty():
			n.remove_meta(&"legs_out")
		else:
			n.set_meta(&"legs_out", v.duplicate())
		for m in ["refresh_supports", "_build_stub_legs"]:
			if n.has_method(m):
				n.call_deferred(m)
				break
		if "legs_stamp" in builds:
			builds.legs_stamp += 1
		return
	# its setters switch every lamp on the line, and whoever pressed has sent those
	if n.has_method("lamps_lit") and n.has_method("dusk_dawn"):
		n.set(f, v)
		return
	if f == "_drive":
		# a guest pressed Back/Forward: drive ours, checked by our own build tool like a press
		# here; the yard's change then carries it to everyone
		if mp.is_host and n.has_method("drive") and float(v) != 0.0:
			var check := Callable()
			var pl: Variant = world.get("player") if is_instance_valid(world) else null
			var bt: Variant = pl.get("build") if is_instance_valid(pl) else null
			if is_instance_valid(bt) and bt.has_method("rake_drive_reason"):
				check = Callable(bt, "rake_drive_reason")
			n.call("drive", signf(float(v)), check)
		return
	if f == "queued" and v is Dictionary and v.has("rle"):
		v = _unrle(v["rle"])
	if f == "_p":
		if v is Dictionary and n.has_method("apply_params"):
			var paid: Variant = n.get("paid_cost")   # it takes today's price
			n.call("apply_params", v)
			if paid != null:
				n.set("paid_cost", paid)
			if n.has_method("rebuild"):
				n.call("rebuild")
		return
	# set_cannon_yaw(degrees, snap) turns the tube; the plain variable alone does not
	if f == "cannon_yaw" and n.has_method("set_cannon_yaw"):
		n.call("set_cannon_yaw", float(v))
		return
	# These change the model through a function of another name. Only on a real change:
	# set_tier rebuilds parts.
	if f == "tier_index" and n.has_method("set_tier"):
		if int(n.get(f)) != int(v):
			n.call("set_tier", int(v))
			var coat: Variant = builds.get("machine_paint")
			if coat is Object and coat.has_method("reapply"):
				coat.call("reapply", n)   # it comes in its factory colours
		return
	if f == "closed_lane" and n.has_method("set_closed"):
		if int(n.get(f)) != int(v):
			n.call("set_closed", int(v))
			# it can refuse a lane; the host's value still has to hold on both sides
			if int(n.get(f)) != int(v):
				n.set(f, v)
		return
	# the ring, route and arm follow these only through their setter (two values)
	if (f == "zone_at" or f == "zone_r" or f == "zone_radius") and n.has_method("set_zone") \
	and n.get_method_argument_count("set_zone") == 2:
		n.set(f, v)
		n.call("set_zone", n.get("zone_at"), n.get("zone_r") if "zone_r" in n else n.get("zone_radius"))
		return
	if (f == "drop_at" or f == "drop_kind") and n.has_method("set_drop") \
	and n.get_method_argument_count("set_drop") == 2:
		n.set(f, v)
		n.call("set_drop", n.get("drop_at"), n.get("drop_kind"))
		return
	if f == "_net_sat":
		n.set_meta("mp_net_sat", float(v))
		return
	if f == "_makes_none":
		n.set_meta("mp_makes_none", bool(v))
		return
	if f == "_bales":
		_set_bales(n, v)
		return
	if f == "_caught":
		n.set_meta("mp_caught", int(v))
		return
	# A T-junction's arms set by hand. Only set_entry/set_out lay its belt paths anew, and like
	# the game's set_t_by_hand the runs at its mouths are refitted and the joints worked out again.
	if (f == "entry" and n.has_method("set_entry")) or (f == "out_lane" and n.has_method("set_out")):
		if int(n.get(f)) != int(v):
			# what has no place on the new way out falls down where it was set, not here once more
			var turn := func() -> void:
				n.call("set_entry" if f == "entry" else "set_out", int(v))
				if is_instance_valid(builds):
					if n.has_method("ports") and builds.has_method("refit_runs_at"):
						builds.call("refit_runs_at", n.call("ports"))
					if builds.has_method("rebuild_junctions"):
						builds.call("rebuild_junctions")
			if mp.is_host:
				mp.world_sync.set_junction(turn, _edits_of)
			else:
				mp.world_sync._without_spill(turn)
				mp.world_sync._note_said()   # laid anew, but not by our player
			if not mp.is_host and mp.world_sync.belts_sync != null:
				mp.world_sync.belts_sync.hold_new()
		return
	# A compact splitter's door filters. set_filter() also drops the door it already picked for
	# the waiting item; on a guest it would hold the feeder belt, so only the tags are redrawn.
	if f == "filters" and n.has_method("set_filter") and (v is PackedInt32Array or v is Array):
		var cur_f: Variant = n.get("filters")
		if mp.is_host and (cur_f is PackedInt32Array or cur_f is Array) and cur_f.size() == v.size():
			var old_f: Array = Array(cur_f)
			for side in v.size():
				if int(old_f[side]) != int(v[side]):
					n.call("set_filter", side, int(v[side]))
			return
		n.set("filters", PackedInt32Array(v))
		if n.has_method("refresh_door_tags"):
			n.call("refresh_door_tags")
		return
	# through the game's own loader, as from a save
	if f == "_links":
		if v is Array and n.has_method("load_links"):
			n.call("load_links", v)
		return
	# The cabinet's end button: a guest sends its presses left, and the host presses its own
	# button that many times, with the game's checks (armed, the pile dug out).
	if f == "_end_left" and n.has_method("press_ending"):
		if mp.is_host:
			var guard := 0
			while int(n.get("_end_left")) > int(v) and guard < 6:
				guard += 1
				var before := int(n.get("_end_left"))
				if not (n.has_method("ending_armed") and bool(n.call("ending_armed"))):
					break
				n.call("press_ending")
				if int(n.get("_end_left")) >= before:
					break  # refused (the pile is not dug out yet): the game said why on the host
		else:
			n.set("_end_left", int(v))
			if n.has_method("_show_end_count"):
				n.call("_show_end_count")
		return
	if f == "_unleashed" and n.has_method("press_ending"):
		n.set("_unleashed", bool(v))
		if bool(v):
			n.set("_end_armed", false)  # the key is on its way: the button is done
		return
	# cabinet doors: a guest only takes the state, its stopped copy plays the host's clip
	if f == "_open" and n.has_method("open_doors") and n.has_method("close_doors"):
		if mp.is_host:
			n.call("open_doors" if bool(v) else "close_doors")
		else:
			n.set("_open", bool(v))
		return
	# the lists alone do nothing: the game works out the real links when it strings or cuts one
	if (f == "links_at" or f == "cuts_at") and n is PowerPole:
		_apply_wires(n, f, v)
		return
	if f == "sections" and n.has_method("climb"):
		_raise_masts(n, int(v))
		return
	# set_power is what the power grid feeds it through, this is its launch strength
	if f == "power" and n is TubeLauncher:
		n.set(f, v)
		return
	# a gate: on a guest at once, the host's belts say what gets through
	if f == "shut" and n.has_method("set_shut"):
		if bool(n.get("shut")) != bool(v):
			n.call("set_shut", bool(v), not mp.is_host)
		return
	# a guest pressed the radar's button: the host's radar goes off
	if f == "phase" and n is NeedleRadar and mp.is_host:
		if int(v) != 0 and not bool(n.call("is_busy")):
			n.call("activate")
		return
	if f == "_marks" and n is NeedleRadar:
		_apply_marks(n, v)
		return
	var setter := "set_switched_off" if f == "_off" else "set_" + f
	# a setter that wants more than the value (set_shut, set_sensor) is not called: the
	# variable is set and the fitting repainted in _after_fields
	if n.has_method(setter) and n.get_method_argument_count(setter) == 1:
		n.call(setter, v)
		return
	var cur: Variant = n.get(f)
	if cur is Array and v is Array:
		# in place: a typed array refuses a plain one handed to set()
		cur.assign(v)
		if _runs_on_core(n):
			n.set(f, cur)   # it hands out a copy of what the core holds
	elif cur is Dictionary and v is Dictionary:
		cur.clear()
		cur.merge(v)
	else:
		n.set(f, v)
	if mp.is_host:
		_after_filter(n, f)
		if (f == "discharge_rate" or f == "resume_rate") and n.has_method("_core_push"):
			n.call("_core_push")   # a silo's core has a rate of its own


# What the crane's climb() and lower() do, but for the parts it takes and gives back: whoever pressed did that. A
# guest's claw comes with the host's next word (mp_rigs.gd).
func _raise_masts(c: Node, to: int) -> void:
	var by := float(to - int(c.sections)) * float(c.rig().SECTION_HEIGHT)
	c.sections = to
	c.rig().set_layout(to, c.span, c.rail_from, c.rail_to)
	c._fit_bodies()
	for pose: Dictionary in ([c._at, c._from, c._to] if mp.is_host else []):
		if pose.has("drop"):
			pose["drop"] = maxf(float(pose["drop"]) + by, 0.0)
	c._refresh_towers()


# Host: filters the game sets with two-value setters, so a guest's change lands raw above. What
# those setters refresh is done here: a depot re-tells its belt which items to park, a drone
# forgets the spots it had marked as done, an arm looks again at once.
func _after_filter(n: Node, f: String) -> void:
	if f == "emptying_kinds" and n.has_method("_sync_parks"):
		_attend(n, true)
		n.call("_sync_parks")
	elif f == "takes" and "_covered" in n:
		var cov: Variant = n.get("_covered")
		if cov is Dictionary:
			cov.clear()
	elif f == "accept_mask" and "_scan_left" in n and "_stall" in n and "_clear" in n:
		n.set("_stall", "")
		n.set("_clear", false)
		n.set("_scan_left", minf(float(n.get("_scan_left")), 0.15))


# A client just arrived: forget what we think it knows, so the next ticks
# send every pose, flag and setting again.
func send_all(_pid: int) -> void:
	_rescan()
	for d: Dictionary in [_sent, _flags, _fx_sent, _fx_seen, _vals, _queue_at, _cycle_sent, _waits_sent, _named, _full_done]:
		d.clear()


# ------------------------------------------------------------------ glow

# Smoke columns, fire glow and dials are driven by a shader value or a light's strength, not by
# a node moving. Work out once per part what it has, then send only what changed.
func _fx_of(key: String) -> Array:
	if _fx.has(key):
		return _fx[key]
	var out: Array = []
	var glows := false
	for part in _parts_of(key):
		if is_instance_valid(part) and part is GeometryInstance3D and _is_build_glow(part.material_override):
			glows = true   # still being put up: its own look comes later
		# the game frees some parts of its own (markers, rings) while it runs
		if not is_instance_valid(part):
			out.append(null)
			continue
		var entry := {}
		if part is Light3D:
			entry["light"] = part
		var mat := _shader_of(part)
		if mat != null and mat.shader != null:
			var names := _float_uniforms(mat.shader)
			if names.size() > 0:
				entry["mat"] = mat
				entry["names"] = names
		out.append(entry if not entry.is_empty() else null)
	if not glows:
		_fx[key] = out
	return out


# A shader's float values, asked once per shader: get_shader_uniform_list costs a lot, and every
# machine of a kind shares its shaders.
var _uniforms := {}  # Shader instance id -> PackedStringArray

func _float_uniforms(shader: Shader) -> PackedStringArray:
	var id := shader.get_instance_id()
	if _uniforms.has(id):
		return _uniforms[id]
	var names := PackedStringArray()
	for u in shader.get_shader_uniform_list():
		if int(u.get("type", -1)) == TYPE_FLOAT:
			names.append(String(u.get("name", "")))
	_uniforms[id] = names
	return names


func _shader_of(n: Node3D) -> ShaderMaterial:
	if not (n is GeometryInstance3D):
		return null
	var g := n as GeometryInstance3D
	if g.material_override is ShaderMaterial:
		return null if _is_build_glow(g.material_override) else g.material_override
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		if mi.get_surface_override_material_count() > 0 \
		and mi.get_surface_override_material(0) is ShaderMaterial:
			return mi.get_surface_override_material(0)
		if mi.mesh != null and mi.mesh.get_surface_count() > 0 \
		and mi.mesh.surface_get_material(0) is ShaderMaterial:
			return mi.mesh.surface_get_material(0)
	return null


# While a machine is being put up, BuildFx swaps every mesh's material for its green hologram
# and puts the real one back only on a mesh still wearing that hologram. Never copy or change
# it, or the machine stays a half-built hologram for good.
func _is_build_glow(mat: Variant) -> bool:
	return mat is ShaderMaterial and BuildFx._shader != null \
		and mat.shader == BuildFx._shader


# -1 as the slot means the light's strength, 0 and up are shader values. A part whose material
# says what it said the last time this part was looked at is skipped.
func _read_fx(key: String, look: Array, ids: PackedInt32Array, vals: PackedFloat32Array, since: Dictionary) -> void:
	var fx := _fx_of(key)
	var part_ids := _ids_of(key)
	var was: Dictionary = _fx_sent.get(key, {})
	var seen: Dictionary = _fx_seen.get(key, {})
	if _deep:
		was = {}
	elif _full:
		for at in since:
			was.erase(at)
	var lively: Dictionary = _lively[key]
	for i: int in look:
		if fx[i] == null:
			continue
		var d: Dictionary = fx[i]
		var pid := part_ids[i]
		var said := ids.size()
		if d.has("light") and is_instance_valid(d["light"]):
			_note_fx(pid, -1, d["light"].light_energy, was, ids, vals)
			if ids.size() > said and not _full:
				lively[pid] = true
		if not d.has("mat") or not is_instance_valid(d["mat"]):
			continue
		var now := _mat_values(d["mat"], d["names"])
		if not _full and seen.has(pid) and seen[pid] == now:
			continue
		if seen.has(pid) and seen[pid] != now:
			lively[pid] = true
		seen[pid] = now
		for j in now.size():
			if not is_inf(now[j]):
				_note_fx(pid, j, now[j], was, ids, vals)
	_fx_sent[key] = was
	_fx_seen[key] = seen
	if not _full:
		for i in range(0, ids.size(), 2):
			since[(ids[i] << 16) | (ids[i + 1] + 1)] = true


# A material's float values, read once per pose pass (_send_poses empties this).
# INF stands for a value the material does not have.
var _mat_vals := {}  # material instance id -> PackedFloat32Array

func _mat_values(mat: ShaderMaterial, names: PackedStringArray) -> PackedFloat32Array:
	var id := mat.get_instance_id()
	var got: Variant = _mat_vals.get(id)
	# a part walked before its material's shader changed can hold another list
	if got != null and got.size() == names.size():
		return got
	var out := PackedFloat32Array()
	out.resize(names.size())
	for j in names.size():
		var v: Variant = mat.get_shader_parameter(names[j])
		out[j] = INF if v == null else float(v)
	if got == null:
		_mat_vals[id] = out
	return out


# not worth a word, nor a copy of a material
const FX_SAME := 0.004

func _note_fx(part_id: int, slot: int, v: float, was: Dictionary,
		ids: PackedInt32Array, vals: PackedFloat32Array) -> void:
	var at := (part_id << 16) | (slot + 1)
	var old: Variant = was.get(at)
	if old != null and absf(float(old) - v) < FX_SAME:
		return
	was[at] = v
	ids.append(part_id)
	ids.append(slot)
	vals.append(v)


func on_fx(key: String, ids: PackedInt32Array, vals: PackedFloat32Array) -> void:
	var fx := _fx_of(key)
	var slot := _slot_of(key)
	var k := 0
	while k + 1 < ids.size() and k / 2 < vals.size():
		var at: int = int(slot.get(ids[k], -1))
		var which: int = ids[k + 1]
		var v: float = vals[k / 2]
		k += 2
		if at < 0 or at >= fx.size() or fx[at] == null:
			continue
		var d: Dictionary = fx[at]
		if which < 0:
			if d.has("light") and is_instance_valid(d["light"]):
				d["light"].light_energy = v
			continue
		if not d.has("mat") or not is_instance_valid(d["mat"]):
			continue
		var names: PackedStringArray = d["names"]
		if which < names.size():
			# most values of a full refresh are what the shared material already says: a copy
			# for each of those piles up until the graphics card runs out of room
			var cur: Variant = d["mat"].get_shader_parameter(names[which])
			if cur != null and absf(float(cur) - v) < FX_SAME:
				continue
			var own := _own_material(key, at, d)
			if own != null:
				own.set_shader_parameter(names[which], v)


# A machine's shader material is often the mesh's own, shared by every copy of that machine.
# Give the part its own copy the first time we write to it.
const OWN_MAX := 800        # copies at most: a glow not matching is better than no picture
var _own_copies: Array = []   # instance ids; machines taken down take theirs along

func _own_material(key: String, at: int, d: Dictionary) -> ShaderMaterial:
	var mat: ShaderMaterial = d["mat"]
	if mat.has_meta("mp_own") or _is_build_glow(mat):
		return mat
	if _own_copies.size() >= OWN_MAX:
		_own_copies = _own_copies.filter(func(id: int) -> bool: return is_instance_id_valid(id))
		if _own_copies.size() >= OWN_MAX:
			return null
	var part: Variant = _parts_of(key)[at]
	if not is_instance_valid(part) or not (part is GeometryInstance3D):
		return mat
	var own := mat.duplicate() as ShaderMaterial
	own.set_meta("mp_own", true)
	if part.material_override == mat:
		part.material_override = own
	elif part is MeshInstance3D:
		part.set_surface_override_material(0, own)
	else:
		return mat
	d["mat"] = own
	_own_copies.append(own.get_instance_id())
	return own


# ------------------------------------------------------------------ animations

func _players_of(key: String) -> Array:
	if not _players.has(key):
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			return []   # not kept: a new machine is in _nodes only after the next rescan
		_players[key] = n.find_children("*", "AnimationPlayer", true, false)
	return _players[key]


# [clock var, meshes] of a VAT machine, or [] (the smelter has clocks of its own)
func _clock_of(n: Node) -> Array:
	if _is_smelter(n):
		return []
	for c in CLOCK_VARS:
		if n.get(c) is Vector3:
			for m in VAT_MESH_VARS:
				var arr: Variant = n.get(m)
				if arr is Array and not arr.is_empty():
					return [c, arr]
	return []


# The machines' shaders run on the game's yard time, in builds that lack it on RenderClock.
func _yard_now() -> float:
	if GameState.has_method("yard_time"):
		return float(GameState.call("yard_time"))
	var rc := get_node_or_null("/root/RenderClock")
	return float(rc.call("now")) if rc != null and rc.has_method("now") else 0.0


# Where a [when, phase, speed] clock is now.
func _phase_of(c: Vector3) -> float:
	var since := float(GameState.call("yard_since", c.x)) if GameState.has_method("yard_since") else _yard_now() - c.x
	return c.y + since * c.z


# Host: what this machine's players play, as [index, clip, time, speed, ...], and its
# VAT clock as [phase, speed]. Sent when it changes, and now and then anyway.
func _read_anims(key: String, n: Node, entry: Dictionary) -> void:
	var state: Array = []
	var ps := _players_of(key)
	for i in ps.size():
		if not is_instance_valid(ps[i]) or not ps[i].active:
			continue
		var a: AnimationPlayer = ps[i]
		var clip := String(a.current_animation)
		if clip == "":
			continue
		# Speed: the player's own while the clip really runs, the measured one only where a machine
		# holds a "playing" clip still or scrubs it by hand (the wrapper sits on 0.0 while idle).
		var pos := a.current_animation_position
		var mk := "%s#%d" % [key, i]
		var last: Variant = _anim_seen.get(mk)
		var stated := a.get_playing_speed() if a.is_playing() else 0.0
		var speed := stated
		var jumped := false
		var t_now := Time.get_ticks_usec()
		var anim: Animation = a.get_animation(clip) if a.has_animation(clip) else null
		var length := anim.length if anim != null else 0.0
		var looped := anim != null and anim.loop_mode != Animation.LOOP_NONE
		if last != null and last[0] == clip:
			var dt := float(t_now - int(last[2])) / 1000000.0
			var dp := pos - float(last[1])
			var kept: float = last[3]
			if dp < 0.0 and looped and length > 0.0:
				dp += length
			if dt <= 0.02:
				speed = kept
			elif dp < 0.0:
				pass                      # started again from the top, or a seek back: as stated
			elif dp < 0.0005:
				speed = 0.0               # held: "playing" but not moving
			elif not looped and length > 0.0 and pos >= length - 0.02:
				speed = kept              # ran into its end between two looks
			else:
				var measured := snappedf(clampf(dp / dt, 0.0, 8.0), 0.05)
				var near := 0.15 * maxf(absf(stated), 0.2)
				if stated > 0.0 and dp > 0.15 and measured > 2.5 * stated and not last[4] \
				and (absf(kept - stated) < near or absf(kept) < 0.05):
					# the game seeked its clip ahead (a rake's throw frame, a pulper's door) and
					# mostly holds it there. Sent as a fast run, the guest would go past it. Only
					# one look in a row counts as a jump: a clip scrubbed on fast by hand gets its
					# measured speed from the second look on.
					speed = 0.0
					jumped = true
				elif absf(measured - stated) >= near:
					speed = measured      # else the stated one, which does not jitter
		_anim_seen[mk] = [clip, pos, t_now, speed, jumped]
		state.append_array([i, clip, pos, speed])
	var vat := PackedFloat32Array()
	var ck := _clock_of(n)
	if not ck.is_empty():
		var c: Vector3 = n.get(ck[0])
		vat = PackedFloat32Array([_phase_of(c), c.z])
	var now := Time.get_ticks_msec()
	var was: Array = _anim_sent.get(key, [-ANIM_RESEND_MS, [], PackedFloat32Array()])
	var had_clips: bool = not was[1].is_empty()
	if state.is_empty() and vat.is_empty():
		# every clip has stopped: say so once, or a guest's copy runs on
		if had_clips:
			_anim_sent[key] = [now, state, vat]
			entry["a"] = state
		return
	if not _full and now - int(was[0]) < ANIM_RESEND_MS and not _anim_changed(ps, state, vat, was, now):
		return
	_anim_sent[key] = [now, state, vat]
	if not state.is_empty() or had_clips:
		entry["a"] = state
	if not vat.is_empty():
		entry["v"] = vat


# A new clip, a new speed, a stop or a start; the time runs on by itself. Also when the host's
# clip is not where the guest's copy will be by now: a restart, a hold or a seek.
func _anim_changed(ps: Array, state: Array, vat: PackedFloat32Array, was: Array, now: int) -> bool:
	var old: Array = was[1]
	if old.size() != state.size():
		return true
	var since := float(now - int(was[0])) / 1000.0
	for j in range(0, state.size(), 4):
		var speed: float = old[j + 3]
		if old[j] != state[j] or old[j + 1] != state[j + 1] \
				or absf(speed - float(state[j + 3])) > 0.1 * maxf(absf(speed), 0.5):
			return true
		if _anim_off(ps[state[j]], state[j + 1], float(old[j + 2]) + speed * since, state[j + 2]) > ANIM_DRIFT_S:
			return true
	var old_vat: PackedFloat32Array = was[2]
	return vat.size() == 2 and (old_vat.size() != 2 or absf(old_vat[1] - vat[1]) > 0.0001)


# ------------------------------------------------------------------ cycles on the factory core
# A guest's pulper, press or wrapper is held on the game's factory core, and what its own code shows (water, doors,
# sounds, panel, warnings) reads the cycle from there. So the host says where the cycle is and how fast it runs,
# and the guest puts its held machine there.
const CYCLE_GROUPS := {"pulpers": true, "compressors": true, "wrappers": true, "papers": true,
	"briquette_presses": true, "pelletizers": true}
const CYCLE_FIELDS := {"_run": true, "_press": true, "_running": true}   # as fields they are too coarse
const CYCLE_RESEND_MS := 1000
const CYCLE_DRIFT_S := 0.1
const CYCLE_HELD_S := 0.02   # so far behind its release point a machine that waits for room is shown
const CYCLE_FEEDS := -2.0   # in place of the cycle: a panel press takes its bales in
const FEED_SHOWN_S := 1.9   # from 2 s on its code draws as many bales as it holds, a number that comes a little late
var _cycle_sent := {}
var _cycle_seen := {}  # host: key -> where it waited for room at the last look, -1: it did not
var _cycle_at := {}    # guest: key -> [the host's row, msec it came, host ms]: [s into the cycle or -1, speed, left to come out, makes, length, s into the feed]
var _core_const := {}


func _core_no(what: String) -> int:
	if _core_const.is_empty():
		var s: Script = mp._game_class("FactoryCore")
		_core_const = s.get_script_constant_map() if s != null else {}
	return int(_core_const.get(what, -1))


func _runs_on_core(n: Node) -> bool:
	return n.has_method("_ci") and n.has_method("core_hold") and int(n.get("_core")) > 0 and not _is_smelter(n)


func _read_cycle(key: String, n: Node, entry: Dictionary) -> void:
	if not CYCLE_GROUPS.has(_group.get(key, "")) or not _runs_on_core(n) or _core_no("IN_CYCLE") < 0:
		return
	var at: float = n._ci(_core_no("IN_CYCLE"))
	var left: float = n._ci(_core_no("IN_OUT_LEFT"))
	var feed: float = n._ci(_core_no("IN_FEED"))
	if at < 0.0 and feed >= 0.0:
		at = CYCLE_FEEDS
	var speed: float = n._ci(_core_no("IN_SPEED_NOW")) * n._ci(_core_no("IN_POWER")) if at >= 0.0 or at == CYCLE_FEEDS else 0.0
	# It waits for room. Not said at the first look: every machine stands there for a moment as its part goes out
	var seen: float = _cycle_seen.get(key, -1.0)
	_cycle_seen[key] = at if left > 0.0 and (int(n._ci(_core_no("IN_STATUS"))) & _core_no("ST_HOLDING")) != 0 else -1.0
	if seen >= 0.0 and _cycle_seen[key] >= 0.0:
		speed = 0.0
		if at != seen:   # a press runs to and fro behind its release point meanwhile, the others stand still
			at = minf(at, _release_time(n, n._ci(_core_no("IN_CYC_LEN"))) + CYCLE_HELD_S)
	var row := PackedFloat32Array([at, speed, left, n._ci(_core_no("IN_MAKES")), n._ci(_core_no("IN_CYC_LEN"))])
	if at == CYCLE_FEEDS:
		row.append(feed)
	var now := Time.get_ticks_msec()
	if _cycle_sent.has(key) and not _full:
		var since := now - int(_cycle_sent[key][0])
		var was: PackedFloat32Array = _cycle_sent[key][1]
		if since < CYCLE_RESEND_MS and minf(was[0], 0.0) == minf(at, 0.0) and was[2] == left \
		and absf(was[1] - speed) < 0.02 and absf(_into(was, since / 1000.0) - _into(row, 0.0)) < CYCLE_DRIFT_S:
			return
	_cycle_sent[key] = [now, row]
	entry["k"] = row


func _into(row: PackedFloat32Array, later: float) -> float:
	return (row[5] if row[0] == CYCLE_FEEDS else row[0]) + row[1] * later


# These play each sound of a cycle once and start over when the core reports a new cycle, which it never does for a
# held one. By kind: a sugar cooker has the mark of the press it is built on, and leaves it alone.
const CUE_MARKS := {"hay_compressor": "_cue_frame", "panel_press": "_cue_frame", "paper_machine": "_mill_cue_frame",
	"hay_pulper": "_pour_cue_frame"}
const CYCLE_BACK_S := 0.5   # a host that hung for a moment puts us back a little too: no new cycle
var _cues_due := {}   # guest: key -> the old cycle's mark: drawn once more before the core shows the new one, it comes back

func _cue_mark(n: Variant) -> String:
	var mark: String = CUE_MARKS.get(_kind_of(n), "") if is_instance_valid(n) and _runs_on_core(n) else ""
	return mark if mark != "" and mark in n else ""


func _hear_cycle(key: String, row: PackedFloat32Array, t: float) -> void:
	var was: Array = _cycle_at.get(key, [])
	if not was.is_empty() and t < was[2]:
		return
	var anew: bool = was.is_empty() or minf(was[0][0], 0.0) != minf(row[0], 0.0)
	if not anew:
		var here := _into(was[0], _since_word(key))
		anew = _into(row, 0.0) < minf(here * 0.5, here - CYCLE_BACK_S)
	_cycle_at[key] = [row, Time.get_ticks_msec(), t]
	var n: Variant = _nodes.get(key)
	var mark := _cue_mark(n) if anew else ""
	if mark != "":
		if float(n.get(mark)) > 0.0:
			_cues_due[key] = float(n.get(mark))
		n.set(mark, -1.0)
	if is_instance_valid(n) and _runs_on_core(n):
		if anew and row[0] >= 0.0 and not was.is_empty():
			_play_part(n, 0)
		if "_ring_target" in n:
			n.set("_ring_target", _const_of(n, "RING_LOOP_DB" if row[0] >= 0.0 else "RING_LOOP_SILENT", -80.0))
	_put_cycle(key)


# What a machine plays as a cycle starts, and as its product comes out: [sound, dB, delay]. Its own code does that when
# the core reports it, never for a held one.
const CLUNK := [["machine_clunk", -9.0, 0.0]]
const THUD := [["machine_thud", -12.0, 0.0]]
const CYCLE_SOUNDS := {
	"hay_wrapper": [[["machine_clunk", -10.0, 0.0]],
		[["plastic_drop", -9.0, 0.0], ["machine_vent", -8.0, 0.1], ["machine_thud", -5.0, 0.22]]],
	"hay_compressor": [[["press_lock", -1.0, 0.0]], [["press_hiss", -4.0, 0.0], ["machine_thud", -5.0, 0.12]]],
	"sugar_cooker": [[], [["machine_vent", -9.0, 0.0], ["bale_land", -8.0, 0.12]]],
	"hay_pulper": [[["pulper_start", -8.0, 0.0]], [["pulper_slab", -5.0, 0.0]]],
	"paper_machine": [[], [["paper_roll_land", -5.0, 0.0]]],
	"panel_press": [[["press_lock", 0.0, 0.0]], [["machine_clunk", -13.0, 0.0], ["machine_thud", -8.0, 0.2]]],
	"briquette_press": [[["machine_clunk", -8.0, 0.0]], [["machine_thud", -6.0, 0.0]]],
	"hay_pelletizer": [[["machine_clunk", -12.0, 0.0]], [["machine_vent", -4.0, 0.0], ["machine_clunk", -9.0, 0.05]]],
	"fabricator": [CLUNK, THUD], "fibre_spinner": [CLUNK, THUD], "assembler": [CLUNK, THUD],
	"bioplastic_reactor": [CLUNK, THUD], "carbon_kiln": [CLUNK, THUD],
}
const PRODUCT_SPOTS := ["slab_spot", "product_spot", "disc_spot"]
const OUT_AGAIN_MS := 400
var _cycle_left := {}   # guest: key -> [parts still to come out as last shown, msec one last did]

func _play_part(n: Node, which: int) -> void:
	var sounds: Array = CYCLE_SOUNDS.get(_kind_of(n), [[], []])[which]
	if sounds.is_empty():
		return
	var at: Vector3 = n.global_position + Vector3.UP
	for spot in (PRODUCT_SPOTS if which == 1 else ["_emitter"]):
		if n.has_method(spot):
			at = n.call(spot)
			break
	for sound in sounds:
		Audio.play_3d_delayed(sound[0], at, sound[2], sound[1])


func _note_left(key: String, n: Node, at: float, left: int) -> void:
	var was: Array = _cycle_left.get(key, [left, 0])
	var now := Time.get_ticks_msec()
	var out: bool = at >= 0.0 and left < was[0] and now - was[1] > OUT_AGAIN_MS
	_cycle_left[key] = [left, now if out else was[1]]
	if out:
		_play_part(n, 1)


# A rake plays these at two frames of its stroke, in its own tick. The clip runs here as well. Its throw comes from the
# host (mp_sounds.gd).
var _rake_at := {}

func _play_rakes() -> void:
	for n in _list("piston_rakes"):
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var ps := _players_of(_key("piston_rakes", n))
		var strokes: bool = not ps.is_empty() and is_instance_valid(ps[0]) and ps[0].is_playing()
		if n.has_method("_set_engine"):
			n._set_engine(strokes and n.power > 0.0)
		if not strokes:
			continue
		var id: int = n.get_instance_id()
		var frame: float = ps[0].current_animation_position * _const_of(n, "CLIP_FPS", 30.0)
		var was: float = _rake_at.get(id, frame)
		var anew := frame < was * 0.5 - 1.0   # and not a clip put right a little: nothing is played twice for that
		_rake_at[id] = frame if anew else maxf(frame, was)
		if anew:
			was = -1.0
			Audio.play_3d("rake_chunk", n.global_position)
		var bite := _const_of(n, "F_BITE", INF)
		if was < bite and frame >= bite:
			Audio.play_3d("rake_clack", n.global_position)


func _watch_catches(n: Node) -> void:
	# by who listens: the mark outlives a session, and the next one in the same yard has to listen anew
	if n.has_signal("caught") and int(n.get_meta("mp_catch_watch", 0)) != get_instance_id():
		n.set_meta("mp_catch_watch", get_instance_id())
		n.set_meta("mp_caught", int(n.get_meta("mp_caught", 0)))
		n.connect("caught", func(_needle: int, _at: Vector3) -> void: n.set_meta("mp_caught", int(n.get_meta("mp_caught")) + 1))


func _const_of(n: Node, name: String, otherwise: float) -> float:
	return float((n.get_script() as Script).get_script_constant_map().get(name, otherwise))


func _is_panel_press(n: Node) -> bool:
	return _kind_of(n) == "panel_press"


func _is_far_press(key: String) -> bool:
	return _group.get(key, "") == "papers" and is_instance_valid(_nodes.get(key)) and _is_panel_press(_nodes[key])


func _set_bales(n: Node, list: Array) -> void:
	var bales: Array[int] = []
	bales.assign(list)
	if n.get("_charge") != bales:
		n.set("_charge", bales)


func _release_time(n: Node, length: float) -> float:
	# its _release_at() is that of the paper machine it is built on
	if _is_panel_press(n) and n.has_method("_handoff_at"):
		return float(n.call("_handoff_at"))
	# a pelletizer has none: its brick goes at the end of the cycle
	return float(n.call("_release_at")) if n.has_method("_release_at") else length


func _run_cycles() -> void:
	for key in _cues_due.keys():
		var n: Variant = _nodes.get(key)
		var mark := _cue_mark(n)
		if mark != "":
			if float(n.get(mark)) > _cues_due[key] * 0.5:
				n.set(mark, -1.0)
			if n._ci(_core_no("IN_CYCLE")) > _into(_cycle_at[key][0], _since_word(key)) + CYCLE_BACK_S:
				continue
		_cues_due.erase(key)
	for key in _cycle_at:
		# a panel press far away too: its sign hangs on when the panel leaves
		if _cycle_at[key][0][0] >= 0.0 and _cycle_at[key][0][1] > 0.0 and (_near_us(key) or _is_far_press(key)):
			_put_cycle(key)


func _near_us(key: String) -> bool:
	var n: Variant = _nodes.get(key)
	return is_instance_valid(n) and n.is_inside_tree() \
		and _own_spot().distance_squared_to(n.global_position) < PRESENT_NEAR * PRESENT_NEAR


func _put_cycle(key: String) -> void:
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n) or not _runs_on_core(n):
		return
	var row: PackedFloat32Array = _cycle_at[key][0]
	var at := row[0]
	var left := int(row[2])
	var out_at := _release_time(n, row[4])
	if at >= 0.0:
		at = minf(at + row[1] * (_one_way() + _since_word(key)), row[4])
		# it came out on time, the host's word for that is on its way. An assembler's release time moves on once its
		# part is out, so the one from while it was in counts
		if n._ci(_core_no("IN_OUT_LEFT")) > 0.0:
			n.set_meta("mp_out_at", out_at)
		if row[1] > 0.0 and row[3] <= 1.0 and at >= float(n.get_meta("mp_out_at", INF)):
			left = 0
		elif row[1] > 0.0 and left > 0 and row[0] < out_at:
			at = minf(at, out_at - 0.001)   # several parts: past it with one still in it looks blocked
		elif row[1] == 0.0 and left > 0 and at > out_at - CYCLE_HELD_S:
			at = maxf(at, out_at + 0.001)   # rounded on the way it could be just short of it
	# through, and nothing waits in it: a wrapper stops
	if at >= row[4] and left == 0 and row[1] > 0.0 and _kind_of(n) == "hay_wrapper" and n.get("queued").is_empty():
		at = -1.0
	_note_left(key, n, at, left)
	var bales: Variant = _theirs.get(key, {}).get("_bales")
	if bales != null:
		_set_bales(n, [] if at >= 0.0 and left == 0 else bales)   # gone with the panel, the host's word for that is late
	ClassDB.class_call_static(&"FactoryCoreApi", &"set_cycle_latch", 0, n.get("_core"), at, left, int(row[3]),
		0, -1, 0.0, 0, row[4], minf(out_at, row[4]), 0.0)
	n.set("_info_at", -1)


# What the core takes no word for: a panel press taking its bales in, a machine that waits for room, a generator
# burning. Their own code reads all that from what it last fetched from the core, so that is put right after every
# factory step, before anything is drawn.
func _physics_process(_delta: float) -> void:
	if not mp.is_host and mp.active() and mp.linked():
		mp.factory_join()
		_mend_info()


func _mend_info() -> void:
	for key in _cycle_at:
		var row: PackedFloat32Array = _cycle_at[key][0]
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			continue
		if row[0] == CYCLE_FEEDS and _runs_on_core(n):
			_mend(n, "IN_FEED", clampf(_into(row, _one_way() + _since_word(key)), 0.0, FEED_SHOWN_S))
		elif row[0] >= 0.0 and row[1] == 0.0 and row[2] > 0.0:
			if _runs_on_core(n) and row[0] > _release_time(n, row[4]) - CYCLE_HELD_S:
				_mend(n, "IN_STATUS", int(n._ci(_core_no("IN_STATUS"))) | _core_no("ST_HOLDING"))
	var bit := _core_no("ST_RUNNING")
	for g in _list("generators"):
		if is_instance_valid(g) and g.has_meta("mp_burning") and _runs_on_core(g) and g.get("_burning") != g.get_meta("mp_burning"):
			var status := int(g._ci(_core_no("IN_STATUS")))
			_mend(g, "IN_STATUS", status | bit if g.get_meta("mp_burning") else status & ~bit)


func _mend(n: Node, what: String, v: float) -> void:
	n._ci(0)   # fetches when a step has gone by
	var info: PackedFloat64Array = n.get("_info")
	info[_core_no(what)] = v
	n.set("_info", info)


func _since_word(key: String) -> float:
	return (Time.get_ticks_msec() - int(_cycle_at[key][1])) / 1000.0


# The timers behind "nothing coming in" and "outfeed blocked" stand at 0 or run. The host says so when one starts, stops
# or falls back, and the guest counts on by itself, so its signs come and go with the host's.
const WAITS := {"starved_for": "PK_STARVED", "blocked_for": "PK_BLOCKED"}
const WAIT_DRIFT_S := 0.3
const WAIT_STILL_MS := 400
const WAIT_TICK := 0.05
var _waits_seen := {}   # host: key -> per timer [value, msec it last changed]
var _waits_sent := {}   # host: key -> [msec, the row sent, a word that may be lost]
var _waits_at := {}     # guest: key -> [the host's row, msec it came, host ms]: [starved, blocked, does the first run, the second]
var _waits_t := 0.0


func _read_waits(key: String, n: Node, entry: Dictionary) -> void:
	if not "starved_for" in n:
		return
	var now := Time.get_ticks_msec()
	var row := PackedFloat32Array([n.get("starved_for"), n.get("blocked_for") if "blocked_for" in n else 0.0, 0.0, 0.0])
	var seen: Array = _waits_seen.get_or_add(key, [[0.0, 0], [0.0, 0]])
	for i in 2:
		if row[i] != seen[i][0]:
			seen[i] = [row[i], now]
		row[i + 2] = float(row[i] > 0.0 and now - int(seen[i][1]) < WAIT_STILL_MS)
	var last: Array = _waits_sent.get(key, [])
	if not last.is_empty():
		var since := (now - int(last[0])) / 1000.0
		var fits := absf(_waited(last[1], 0, since) - row[0]) < WAIT_DRIFT_S and absf(_waited(last[1], 1, since) - row[1]) < WAIT_DRIFT_S
		if fits and not _deep and not (_full and last[2]):
			return
	_waits_sent[key] = [now, row, not _full]
	entry["w"] = row


func _waited(row: PackedFloat32Array, i: int, later: float) -> float:
	return row[i] + row[i + 2] * later


func _run_waits(delta: float) -> void:
	_waits_t += delta
	if _waits_t < WAIT_TICK:
		return
	_waits_t = 0.0
	var lead := _one_way()
	for key in _waits_at:
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n):
			continue
		var later: float = lead + (Time.get_ticks_msec() - int(_waits_at[key][1])) / 1000.0
		# a panel press that takes bales in does not wait, but the core takes no word for that
		var feeds: bool = _cycle_at.has(key) and _cycle_at[key][0][0] == CYCLE_FEEDS
		for i in 2:
			var f: String = WAITS.keys()[i]
			if f in n:
				_set_wait(n, f, 0.0 if feeds else _waited(_waits_at[key][0], i, later))


# Some machines only read them from the core.
func _set_wait(n: Node, f: String, v: float) -> void:
	if is_equal_approx(float(n.get(f)), v):
		return
	n.set(f, v)
	if n.has_method("_ci") and int(n.get("_core")) > 0 and not is_equal_approx(float(n.get(f)), v):
		ClassDB.class_call_static(&"FactoryCoreApi", &"poke", 0, n.get("_core"), _core_no(WAITS[f]), v)
		n.set("_info_at", -1)


func _show_feed(n: Node) -> void:
	if "_last_fed_at" in n:
		n.set("_last_fed_at", GameState.run_secs)
	var fx: Variant = n.get("_vfx") if "_vfx" in n else null
	if is_instance_valid(fx) and fx.has_method("feed") and n.has_method("intake_water"):
		var belt: Variant = n.get("_belt")
		fx.feed(n.intake_water(), float(belt.drive_speed) if is_instance_valid(belt) else 1.0)


# How far apart two times in a clip are: round the loop for a looping clip, and
# a clip that plays once stands at its end after it.
func _anim_off(a: AnimationPlayer, clip: String, expected: float, actual: float) -> float:
	var anim: Animation = a.get_animation(clip) if a.has_animation(clip) else null
	if anim == null or anim.length <= 0.0:
		return absf(expected - actual)
	var length := anim.length
	if anim.loop_mode != Animation.LOOP_NONE:
		var d := absf(fposmod(expected, length) - fposmod(actual, length))
		return minf(d, length - d)
	return absf(clampf(expected, 0.0, length) - actual)


func _one_way() -> float:
	return clampf(float(mp.pings.get(multiplayer.get_unique_id(), 0)) / 2000.0, 0.0, 0.3)


# Guest: play what the host plays, from where it is now; seek only when off.
func _apply_anims(key: String, state: Array) -> void:
	var ps := _players_of(key)
	if ps.is_empty():
		return
	if not _anim_on.has(key) or _owned_due.erase(key):
		_anim_on[key] = true
		_owned[key] = _owned_parts(key, ps)
		for id in _owned[key]:
			_pbuf.get(key, {}).erase(id)
	var lead := _one_way()
	var told := {}
	for j in range(0, state.size() - 3, 4):
		var i := int(state[j])
		if i < 0 or i >= ps.size() or not is_instance_valid(ps[i]):
			continue
		var a: AnimationPlayer = ps[i]
		var clip := String(state[j + 1])
		if not a.has_animation(clip):
			continue
		told[i] = true
		var speed := float(state[j + 3])
		var anim := a.get_animation(clip)
		var length := anim.length
		var want := float(state[j + 2]) + speed * lead
		if length > 0.0:
			want = clampf(want, 0.0, length) if anim.loop_mode == Animation.LOOP_NONE else fposmod(want, length)
		if not a.active:
			a.active = true
		# the freeze switched it off (mp_world _still_animations). Not one the game's LOD
		# steps by hand (see _lod_steps).
		if a.process_mode == Node.PROCESS_MODE_DISABLED and not _lod_steps(a):
			a.process_mode = Node.PROCESS_MODE_INHERIT
		if speed == 0.0:
			if a.current_animation != clip:
				a.play(clip)
			a.speed_scale = 1.0
			a.pause()
			if absf(a.current_animation_position - want) > 0.001:
				a.seek(want, true)
			continue
		if a.current_animation != clip or not a.is_playing():
			a.play(clip)
			a.seek(want, true)
		a.speed_scale = speed
		if _anim_off(a, clip, want, a.current_animation_position) > ANIM_DRIFT_S:
			a.seek(want, true)
	# a player the host no longer names has stopped there
	for i in ps.size():
		if not told.has(i) and is_instance_valid(ps[i]) and ps[i].is_playing():
			ps[i].pause()


# The game's LOD runs the clips of a machine at mid distance by hand (MachineLod._slow: player
# switched off, advance() a few times a second). Such a player switched back on runs at 2x.
var _slow_frame := -1
var _slow_set := {}

func _lod_steps(a: AnimationMixer) -> bool:
	var f := Engine.get_process_frames()
	if f != _slow_frame:
		_slow_frame = f
		_slow_set.clear()
		var slow: Variant = _lod_static("_slow")
		for e in (slow if slow is Array else []):
			if e is Array and e.size() > 0 and is_instance_valid(e[0]):
				_slow_set[e[0].get_instance_id()] = true
	return _slow_set.has(a.get_instance_id())


# The parts any clip of these players moves: the poses leave them to the clips.
func _owned_parts(key: String, ps: Array) -> Dictionary:
	var by_node := {}
	var parts := _parts_of(key)
	var ids := _ids_of(key)
	for i in mini(parts.size(), ids.size()):
		if is_instance_valid(parts[i]):
			by_node[parts[i].get_instance_id()] = ids[i]
	var out := {}
	for p in ps:
		if not is_instance_valid(p):
			continue
		var a := p as AnimationPlayer
		var root: Node = a.get_node_or_null(a.root_node)
		if root == null:
			continue
		for clip in a.get_animation_list():
			var anim: Animation = a.get_animation(clip)
			for t in anim.get_track_count():
				var tt := anim.track_get_type(t)
				if tt != Animation.TYPE_POSITION_3D and tt != Animation.TYPE_ROTATION_3D \
						and tt != Animation.TYPE_SCALE_3D and tt != Animation.TYPE_VALUE:
					continue
				var path := anim.track_get_path(t)
				if tt == Animation.TYPE_VALUE:
					var prop := String(path.get_concatenated_subnames())
					if not (prop.begins_with("position") or prop.begins_with("rotation")
							or prop.begins_with("transform") or prop.begins_with("quaternion")
							or prop.begins_with("scale") or prop.begins_with("basis")):
						continue
				var target := root.get_node_or_null(NodePath(String(path.get_concatenated_names())))
				if target != null and by_node.has(target.get_instance_id()):
					out[by_node[target.get_instance_id()]] = true
	return out


# The rod of a pump, which its own code moves by the pump's clock (_apply_vat).
func _riders_of(key: String) -> Dictionary:
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n) or not ("_riders" in n):
		return {}
	if not _owned.has(key):
		var out := {}
		var parts := _parts_of(key)
		for r in n.get("_riders"):
			var i := parts.find(r[0])
			if i >= 0:
				out[_ids_of(key)[i]] = true
		_owned[key] = out
	return _owned[key]


# Guest: the VAT clock where the host's is now, only when it is off.
func _apply_vat(key: String, v: PackedFloat32Array) -> void:
	if v.size() < 2:
		return
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n):
		return
	var ck := _clock_of(n)
	if ck.is_empty():
		return
	var speed: float = v[1]
	var phase: float = v[0] + speed * _one_way()
	var c: Vector3 = n.get(ck[0])
	if absf(c.z - speed) < 0.0001 and absf(_phase_of(c) - phase) < VAT_DRIFT:
		return
	var to := Vector3(_yard_now(), phase, speed)
	n.set(ck[0], to)
	if n.has_method("_rider_frames"):
		n.call("_rider_frames")
	for m in ck[1]:
		var meshes: Array = m if m is Array else [m]
		for g in meshes:
			if is_instance_valid(g) and g is GeometryInstance3D:
				g.set_instance_shader_parameter("vat_clock", to)


# ------------------------------------------------------------------ hay in a robot arm's claw
# The arm draws what it carries as one MultiMesh ("ClawStraw", top level) that it makes when it
# bites and moves to its socket every frame. A guest's arm is frozen, so the host sends how many
# straws its claw shows, on the pose clock; the guest's arm draws as many with its own code
# (_show_decoy) and keeps them at its socket, which the poses move.
const CLAW_STALE_MS := 5000   # shown and no word for this long (out of range): hide
var _claw_sent := {}   # host: key -> count last sent
var _claw_due := {}    # guest: key -> [[host ms, count], ...] oldest first
var _claw_t := {}      # guest: key -> host ms of the count last shown
var _claw_on := {}     # guest: key -> msec of the last word while shown


func _claw_count(n: Node) -> int:
	var pv: Variant = n.get("_payload_visual")
	if not is_instance_valid(pv) or not (pv is MultiMeshInstance3D) or not pv.visible:
		return 0
	return pv.multimesh.instance_count if pv.multimesh != null else 0


func _queue_claw(key: String, t: float, c: int) -> void:
	if _claw_on.has(key):
		_claw_on[key] = Time.get_ticks_msec()
	if t <= float(_claw_t.get(key, -1.0)):
		return  # old news
	var list: Array = _claw_due.get(key, [])
	var at := list.size()
	while at > 0 and list[at - 1][0] > t:
		at -= 1
	list.insert(at, [t, c])
	_claw_due[key] = list


func _play_claws() -> void:
	if _claw_due.is_empty() and _claw_on.is_empty():
		return
	var now_there := _host_ms() - _pose_off
	for key in _claw_due.keys():
		var list: Array = _claw_due[key]
		var rt := now_there - float(_behind.get(key, SHOW_BEHIND_MS))   # with its arm
		var c := -1
		while not list.is_empty() and list[0][0] <= rt:
			var e: Array = list.pop_front()
			_claw_t[key] = e[0]
			c = e[1]
		if list.is_empty():
			_claw_due.erase(key)
		if c >= 0:
			_set_claw(key, c)
	var now := Time.get_ticks_msec()
	for key in _claw_on.keys():
		var n: Variant = _nodes.get(key)
		if not is_instance_valid(n) or now - int(_claw_on[key]) > CLAW_STALE_MS:
			_set_claw(key, 0)
			continue
		var cs: Variant = n.get("_claw_straw")
		var sock: Variant = n.get("_socket")
		if is_instance_valid(cs) and is_instance_valid(sock) and cs is Node3D and sock is Node3D \
		and sock.is_inside_tree():
			cs.global_transform = Transform3D(sock.global_basis.orthonormalized(), sock.global_position)


func _set_claw(key: String, c: int) -> void:
	var n: Variant = _nodes.get(key)
	if not is_instance_valid(n):
		_claw_on.erase(key)
		return
	if c > 0 and n.has_method("_show_decoy"):
		n.call("_show_decoy", c)
		_claw_on[key] = Time.get_ticks_msec()
	else:
		var cs: Variant = n.get("_claw_straw")
		if is_instance_valid(cs) and cs is Node3D:
			cs.visible = false
		if "_payload_visual" in n and n.get("_payload_visual") == cs:
			n.set("_payload_visual", null)
		_claw_on.erase(key)


# ------------------------------------------------------------------ smooth parts
# Poses come every 0.1 s at best, and late or bunched up as often as not. Every message carries
# the host's clock, and a guest shows parts SHOW_BEHIND_MS in the past, sliding between the two
# poses around that moment. The delay is the belts' (mp_belts EV_DELAY_MS), so machines and
# belts stay together.
const SHOW_BEHIND_MS := 200.0
const SHOW_WITH_BELTS_MS := 450.0
const SHOW_BEHIND_MAX_MS := 900.0
const BEHIND_RATE := 0.15
var _behind := {}     # guest: key -> how far back this machine is shown (ms)
var _played_at := 0.0
var _gap_ms := {}
var _words := {}      # guest: key -> [host ms of its last word, of the look before]
const SAMPLES_MIN := 2
const SAMPLES_MAX := 16
const KEEP_BACK_MS := SHOW_BEHIND_MAX_MS + 250.0  # history kept per part, host ms
const HOLD_GAP_MS := 700.0
const HOLD_SPEED := 8.0
var _pose_off := INF        # guest: local ms - host ms of the quickest message lately
var _pbuf := {}             # guest: key -> {part id: [[host ms, Transform3D], ...]}


func _host_ms() -> float:
	return float(Time.get_ticks_usec()) / 1000.0


# When the host looked at this machine before this word. It says nothing about one that has not moved: `quiet_ms`
# is how long ago that look was. Without it the last word was the look before.
func _note_word(key: String, t: float, quiet_ms: int) -> float:
	var w: Array = _words.get(key, [])
	if not w.is_empty() and t <= float(w[0]):
		return float(w[1]) if t == float(w[0]) else t - TICK * 1000.0
	var before := t - TICK * 1000.0
	if quiet_ms > 0:
		before = t - quiet_ms
	elif not w.is_empty():
		before = float(w[0])
	_words[key] = [t, before]
	if t - before < HOLD_GAP_MS:
		var g := float(_gap_ms.get(key, t - before))
		_gap_ms[key] = g + (t - before - g) * 0.2
	return before


# stood: until when a part no word spoke of stood where it was
func _add_sample(key: String, id: int, t: float, stood: float, to: Transform3D, now_xf: Transform3D) -> void:
	var parts: Dictionary = _pbuf.get(key, {})
	var list: Array = parts.get(id, [])
	if list.is_empty():
		# no longer ago than it is shown behind: after a lost word `stood` can be long ago, and it would jump
		list.append([maxf(stood, t - float(_behind.get(key, SHOW_BEHIND_MS))), now_xf])
	else:
		var last: Array = list.back()
		if t <= float(last[0]):
			return  # old news (messages can overtake each other)
		if stood > float(last[0]):
			list.append([stood, last[1]])
		elif t - float(last[0]) > HOLD_GAP_MS:
			# the word that it went on is lost: held until just before this pose
			var far := (last[1] as Transform3D).origin.distance_to(to.origin)
			# no longer than it is shown behind, or part of the slide is over when it comes
			var slide := clampf(far / HOLD_SPEED * 1000.0, TICK * 1000.0, minf(float(_behind.get(key, SHOW_BEHIND_MS)), t - float(last[0])))
			list.append([t - slide, last[1]])
	list.append([t, to])
	# keep what covers the time being shown, not a fixed count: a part whose oldest sample still
	# lies ahead of that time waits on it and jumps
	while list.size() > SAMPLES_MIN and float(list[1][0]) < t - KEEP_BACK_MS:
		list.pop_front()
	while list.size() > SAMPLES_MAX:
		list.pop_front()
	parts[id] = list
	_pbuf[key] = parts


# ------------------------------------------------------------------ the sell stand
# A sale runs on the host only. The host notes each one (number, amount, kind of celebration)
# as the made-up field _sale, and a guest near the stand plays the game's own celebration for
# it. Not its till drawer and work clip: those follow the host's clips. No coins: they are
# items of their own. The combo count travels as _combo.
var _sale_seen := {}      # host: stand instance id -> [number, best_sale, combo told, popup tween ids]
var _stand_first := {}    # guest: stand instance id -> ms its first field came
var _sale_last := {}      # guest: stand instance id -> number of the last sale seen
const SALE_SHOW_M := 60.0 # guest: beyond this the celebration is not worth playing
const SALE_JOIN_MS := 3000
const SALE_FRESH_MS := 4000  # a sale older than this is not celebrated any more
# The stand's hay sack fills per sale too: _sale carries the strands sold since we started
# watching, a running total so that sales between two syncs are not lost, and a guest grows its
# sack by the difference. The first total it sees on joining is only noted.
var _sale_strands := {}   # host: stand instance id -> strands sold since watched
var _sack_seen := {}      # guest: stand instance id -> the host's running total last applied
var sack_notched := 0.0   # guest: strands put on the sack from the host's sales (tests)

func _watch_sales(s: Node) -> void:
	var id := s.get_instance_id()
	if _sale_seen.has(id) or not s.has_signal("sold"):
		return
	_sale_seen[id] = [0, float(GameState.get("best_sale")), s.get("_combo_told") == true, _tween_ids(s)]
	s.connect("sold", _on_stand_sold.bind(s))


func _tween_ids(s: Node) -> Array:
	var out: Array = []
	var tw: Variant = s.get("_popup_tweens")
	if tw is Array:
		for t in tw:
			out.append(t.get_instance_id() if is_instance_valid(t) else 0)
	return out


# Whether popup i was started since old (tween ids) was noted.
func _new_popup(ids: Array, old: Array, i: int) -> bool:
	return ids[i] != 0 and (i >= old.size() or old[i] != ids[i])


# Called right after the game's celebration of the sale (sold is emitted after it).
func _on_stand_sold(_strands: Variant, amount: Variant, s: Node) -> void:
	if not is_instance_valid(s):
		return
	var id := s.get_instance_id()
	var seen: Array = _sale_seen[id]
	var best_now := float(GameState.get("best_sale"))
	var best := best_now > float(seen[1])
	var told: bool = s.get("_combo_told") == true
	var combo_best: bool = told and not seen[2] and not best
	# "selling too fast" shows in its own colour: the popup this sale just started tells
	var cheap := false
	var ids := _tween_ids(s)
	var pops: Variant = s.get("_popups")
	var cheap_col: Variant = s.get_script().get_script_constant_map().get("COL_CHEAP")
	if not best and not combo_best and pops is Array and cheap_col is Color:
		for i in mini(ids.size(), pops.size()):
			if _new_popup(ids, seen[3], i) and pops[i] is Label3D:
				cheap = pops[i].modulate.is_equal_approx(cheap_col)
	var n_sale := int(seen[0]) + 1
	_sale_seen[id] = [n_sale, best_now, told, ids]
	var sold_now := maxf(float(_strands), 0.0)
	_sale_strands[id] = float(_sale_strands.get(id, 0.0)) + sold_now
	# the amount exactly as the host has it: the till and popup round it the same way then
	s.set_meta("mp_sale", [n_sale, float(amount), best, combo_best, cheap, Time.get_ticks_msec(),
		_sale_strands[id], sold_now])


# guest: when the stand was first seen here (see _rescan); what comes within SALE_JOIN_MS of
# that is the state the host had before we came, not news
func _note_stand(s: Node) -> void:
	if not _stand_first.has(s.get_instance_id()):
		_stand_first[s.get_instance_id()] = Time.get_ticks_msec()


# guest: how long ago the host made a sale stamped with its clock (the host's pings carry
# that clock; mp_trace keeps the last one). -1: not known yet.
func _host_age_ms(host_ms: int) -> int:
	var pair: Variant = mp.trace.get("_clock_pair")
	if not (pair is Array) or pair.size() < 2:
		return -1
	return int(pair[1]) + (Time.get_ticks_msec() - int(pair[0])) - host_ms


func _apply_stand(n: Node, f: String, v: Variant) -> void:
	var id := n.get_instance_id()
	var now := Time.get_ticks_msec()
	_note_stand(n)
	var settled := now - int(_stand_first[id]) >= SALE_JOIN_MS
	if f == "_combo":
		if not ("_combo" in n):
			return
		var was := int(n.get("_combo"))
		n.set("_combo", int(v))
		if settled and int(v) > was and _sale_near(n) and n.has_method("combo_milestone") \
		and n.has_method("_fly_combo") and bool(n.call("combo_milestone", int(v))):
			n.call("_fly_combo", int(v))
		return
	if not (v is Array) or v.size() < 6:
		return
	n.set_meta("mp_sale", v)  # so the host's repeat of it reads as known
	_grow_guest_sack(n, v, settled)
	var last: Variant = _sale_last.get(id)
	var number := int(v[0])
	_sale_last[id] = number
	if last != null and int(last) == number:
		return
	# the host's last sale (maybe an hour old) comes along when we join or walk near: old news
	var age := _host_age_ms(int(v[5]))
	if (age >= 0 and age > SALE_FRESH_MS) or (age < 0 and not settled):
		return
	if not _sale_near(n) or not n.has_method("_celebrate"):
		return
	var amount := float(v[1])
	if bool(v[2]):
		GameState.set("best_sale", maxf(float(GameState.get("best_sale")), amount))
	var keep := {}
	for p in ["_till_anim", "_anim"]:
		if p in n:
			keep[p] = n.get(p)
			n.set(p, null)
	n.call("_celebrate", amount, 0, bool(v[2]), bool(v[3]), bool(v[4]))
	for p in keep:
		n.set(p, keep[p])
	_note_popups(n)  # the host's sale shown here: not one of ours to hide


# guest: grow our sack by what the host's stand sold, and write the board again. Far away too:
# the sack is the stand's state, not a celebration.
func _grow_guest_sack(n: Node, v: Array, settled: bool) -> void:
	if v.size() < 8:
		return
	var id := n.get_instance_id()
	var total := float(v[6])
	var seen: Variant = _sack_seen.get(id)
	_sack_seen[id] = total
	if not settled:
		return  # what the host sold before we came is not ours to replay
	# the first sale seen since we came (a fresh stand has no sale to send at the join)
	var more := float(v[7]) if seen == null else total - float(seen)
	if more <= 0.0:
		return  # the same sale again, or the host started counting anew
	if n.has_method("_earn_notch"):
		n.call("_earn_notch", more)
		sack_notched += more
	if n.has_method("_refresh_price_board"):
		n.call("_refresh_price_board")


# Guest: hay is sold on the host only (mp_strands hands it over), yet our stand now and then
# sells hay that reached it too, and that would be paid twice. Such a sale is taken back at
# once, before the next state delta: money, money earned, debt and hay sold.
# It sells what the host's belts bring as well, and an item of ours goes to the host (mp_props _sold_at_stand):
# so nothing it pays for is a sale of its own.
var _guest_sales_watched := {}  # guest: stand instance id -> true
var guest_sales_undone := 0      # counter (tests)
var guest_hay_paid_out := 0.0

func _watch_guest_sales(s: Node) -> void:
	var id := s.get_instance_id()
	if _guest_sales_watched.has(id) or not s.has_signal("sold"):
		return
	_guest_sales_watched[id] = true
	_guest_popups[id] = _tween_ids(s)
	s.connect("sold", _on_guest_stand_sold.bind(s))
	if not GameState.hay_sold_changed.is_connected(_on_sale_booked):
		GameState.hay_sold_changed.connect(_on_sale_booked)


# In a sale this comes right before a part of it goes into the debt.
var _debt_was := 0.0

func _on_sale_booked(_sold: float) -> void:
	_debt_was = GameState.debt


func _on_guest_stand_sold(strands: Variant, amount: Variant, s: Node) -> void:
	if mp.is_host or not mp.active():
		return
	var a := float(amount)
	var paid_off := maxf(0.0, _debt_was - GameState.debt)
	_debt_was = GameState.debt
	GameState.money -= a
	if "money_earned" in GameState:
		GameState.money_earned -= a + paid_off
	if paid_off > 0.0:
		GameState.debt += paid_off
		GameState.debt_changed.emit(GameState.debt)
	if "hay_sold" in GameState:
		GameState.hay_sold -= float(strands)
	var log: Variant = GameState.get("_income_log")
	if log is Array and not log.is_empty() and is_equal_approx(float(log.back().y), a + paid_off):
		log.pop_back()
	if GameState.has_signal("money_changed"):
		GameState.money_changed.emit(GameState.money)
	_hide_taken_back_popup(s)
	guest_sales_undone += 1
	guest_hay_paid_out += float(strands)
	mp.trace.note_once("guest stand sale taken back (%s strands, $%s): the host sells it" % [strands, a])


# The stand shows its payout popup ("+$0.42") before it says `sold`: the one a taken-back sale
# started is stopped and made clear. The game sets the colour anew each time it uses one.
var _guest_popups := {}  # guest: stand instance id -> popup tween ids last seen
var guest_popups_hidden := 0  # (tests)

func _note_popups(s: Node) -> void:
	if is_instance_valid(s):
		_guest_popups[s.get_instance_id()] = _tween_ids(s)


func _hide_taken_back_popup(s: Node) -> void:
	if not is_instance_valid(s):
		return
	var id := s.get_instance_id()
	var old: Array = _guest_popups.get(id, [])
	var ids := _tween_ids(s)
	_guest_popups[id] = ids
	var tweens: Variant = s.get("_popup_tweens")
	var pops: Variant = s.get("_popups")
	if not (pops is Array):
		return
	for i in ids.size():
		if not _new_popup(ids, old, i):
			continue
		if tweens[i] is Tween:
			tweens[i].kill()
		if i < pops.size() and is_instance_valid(pops[i]) and pops[i] is Label3D:
			pops[i].modulate.a = 0.0
			guest_popups_hidden += 1


func _sale_near(n: Node) -> bool:
	var here := _own_spot()
	return here != Vector3.INF and n is Node3D and n.is_inside_tree() \
		and here.distance_to(n.global_position) < SALE_SHOW_M


# The sell stand and the shop are not frozen on a guest (SINGLES): their own code moves some
# parts there too, and host poses on the same parts made them fight. A part that moved since we
# last put it somewhere is moved by the game here; from then on the host's pose is put back on
# it every frame (_hold_pins).
var _wrote := {}        # key -> {part id: transform we last gave it}
var _local_parts := {}  # key -> {part id: true} driven by the guest's own game

# Guest: the stand's hay sack is left to our own stand, which grows it from the host's sales
# (_grow_guest_sack). Host poses could hold it at scale 0, caught in the middle of a hop.
func _own_sack_part(key: String, part: Node3D) -> bool:
	if _group.get(key, "") != "stand":
		return false
	var n: Variant = _nodes.get(key)
	var sack: Variant = n.get("_sack") if is_instance_valid(n) else null
	return is_instance_valid(sack) and sack is Node and (part == sack or sack.is_ancestor_of(part))


func _moved_here(key: String, id: int, part: Node3D) -> void:
	var mine: Dictionary = _local_parts.get(key, {})
	# a part a clip moves (here and on the host) is the clip's: not held
	if mine.has(id) or _owned.get(key, {}).has(id):
		return
	var was: Dictionary = _wrote.get(key, {})
	if was.has(id) and not part.transform.is_equal_approx(was[id]):
		mine[id] = true
		_local_parts[key] = mine


# Some machines (the bioplastic reactor) place parts by their cycle in code of their own. That is closer to the host's
# than the poses, and both at once would shake the part: one found moved a few times is left to the machine.
const DRAWN_AFTER := 3
var _own_drawn := {}   # key -> {part id: how often it was not where we had put it}

func _drawn_here(key: String, id: int, part: Node3D) -> bool:
	var seen: Dictionary = _own_drawn.get_or_add(key, {})
	var times := int(seen.get(id, 0))
	if times >= DRAWN_AFTER:
		return true
	var was: Variant = _wrote.get(key, {}).get(id)
	if was != null and not part.transform.is_equal_approx(was):
		seen[id] = times + 1
	return false


func _hold_pins() -> void:
	for key in _local_parts:
		var was: Dictionary = _wrote.get(key, {})
		var parts := _parts_of(key)
		var slot := _slot_of(key)
		var owned: Dictionary = _owned.get(key, {})
		for id in _local_parts[key]:
			if not was.has(id) or owned.has(id):
				continue  # a clip's part (it may have been posed before the clips were synced)
			var part := _part_at(parts, slot, id)
			if part != null and not _own_sack_part(key, part) and not part.transform.is_equal_approx(was[id]):
				part.transform = was[id]


func _play_samples() -> void:
	if _pbuf.is_empty():
		return
	var now := _host_ms()
	var rt0 := now - _pose_off
	var since := clampf(now - _played_at, 0.0, 100.0)
	_played_at = now
	# as far back as the belts are shown, so what a machine handles stays with it
	var belts: Node = mp.world_sync.belts_sync
	var least := SHOW_BEHIND_MS
	if belts != null and belts.replay_on:
		least = clampf(rt0 - belts._sw_disp(), SHOW_BEHIND_MS, SHOW_WITH_BELTS_MS)
	for key in _pbuf.keys():
		# Shown far enough back for how often this machine's poses come: the ones out of RANGE get
		# theirs 5 or 2.5 times a second. A drone crosses the open yard fast, where one lost packet
		# shows as a jump: room for three.
		var group: String = _group.get(key, "")
		var gaps := 4.5 if group == "hay_drones" else 1.6
		var want := clampf(float(_gap_ms.get(key, 0.0)) * gaps, least, SHOW_BEHIND_MAX_MS)
		# taken over at once, every word a little early or late would show as a jump
		var behind := move_toward(float(_behind.get(key, want)), want, since * BEHIND_RATE)
		_behind[key] = behind
		var rt := rt0 - behind
		var single := SINGLES.has(group)
		var cycles := _cycle_at.has(key)
		if cycles and not _near_us(key):
			_own_drawn.erase(key)
			cycles = false
		var parts := _parts_of(key)
		var slot := _slot_of(key)
		var ids: Dictionary = _pbuf[key]
		for id in ids.keys():
			var part := _part_at(parts, slot, id)
			if part == null or (single and _own_sack_part(key, part)):
				ids.erase(id)
				continue
			var list: Array = ids[id]
			var xf: Transform3D
			if rt <= float(list[0][0]):
				xf = list[0][1]
			elif rt >= float(list.back()[0]):
				xf = list.back()[1]
				if rt - float(list.back()[0]) > 1000.0:
					ids.erase(id)  # settled: nothing to slide any more
			else:
				# from the newest back: what is shown is never far behind it
				var k := list.size() - 1
				while k > 1 and float(list[k - 1][0]) >= rt:
					k -= 1
				var a: Array = list[k - 1]
				var b: Array = list[k]
				var f := clampf((rt - float(a[0])) / maxf(float(b[0]) - float(a[0]), 0.001), 0.0, 1.0)
				var x0: Transform3D = a[1]
				var x1: Transform3D = b[1]
				# axis by axis: interpolate_with would pull a skewed part through a rotation it never had
				xf = Transform3D(Basis(x0.basis.x.lerp(x1.basis.x, f), x0.basis.y.lerp(x1.basis.y, f),
					x0.basis.z.lerp(x1.basis.z, f)), x0.origin.lerp(x1.origin, f))
			if single:
				_moved_here(key, id, part)
			elif cycles and _drawn_here(key, id, part):
				continue
			part.transform = xf
			if single or cycles:
				if not _wrote.has(key):
					_wrote[key] = {}
				_wrote[key][id] = part.transform
		if ids.is_empty():
			_pbuf.erase(key)
			_behind.erase(key)
