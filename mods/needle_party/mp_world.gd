# Per-world sync for the multiplayer mod. Created by MPMod once the yard is
# built, freed when the scene changes. All network traffic goes through MPMod's
# RPCs; this node only reads and applies game state.
extends Node

var mp: Node
var world: Node
var field: Node
var builds: Node
var player: Node

const POSE_HZ := 20.0
const POSE_KEEPALIVE_MS := 500  # an unchanged pose still goes out this often
const HAY_TICK := 0.12
const HAY_FULL_SCAN := 3.0
const HAY_EPS := 0.002
const HAY_BATCH := 6000
const BUILD_TICK := 0.4
const STATE_TICK := 0.25
# The host sends a checksum per 16x16-vertex block of the pile this often. A
# guest compares it with its own pile and asks for the blocks that drifted.
const HAY_SUM_TICK := 4.0
const HAY_BLOCK := 16
# metres of height summed over a block before it counts as drifted: well above
# the HAY_EPS rounding every vertex is allowed, well below any real dig
const HAY_SUM_TOL := 0.5

# Machines that dig, scan, route, lift or turn hay into something, and the
# cabinets and radars. They run on the host only: their motion, settings, belt
# contents and the items they make are sent out, so running them twice would
# count the same hay twice. Conveyors, decks, walls and lamps stay live
# everywhere.
const CLIENT_FROZEN := ["piston_rakes", "robotic_arms", "hay_drones", "scanners",
	"compressors", "pulpers", "papers", "briquette_presses", "wrappers", "silos",
	"pelletizers", "tube_launchers", "dump_hatches", "needle_radars",
	"generators", "boreholes", "splitters", "joiners", "hay_lifts", "hay_stairs",
	"cabinets",
	# not in the demo
	"hay_excavators", "skyline_cranes", "pipe_pumps"]

# Lists that mix machines with plain fittings (jump pads, lamps, signs, ladders). Only what the
# factory clock runs as a machine is frozen; the rest has to keep working for the guest's player.
const CLIENT_FROZEN_IF_MACHINE := ["extras", "belt_gates", "switch_boxes",
	"fixtures", "belt_poles"]

# The areas a machine takes things in by, same as in mp_machines.
const MOUTHS := ["_intake", "_hopper", "_mouth", "_mouth_area", "_wad_mouth",
	"_brick_mouth", "_catch", "_scan_area", "_back", "_mouths"]
var mouth_spots: Array = []   # guest: where they are, for mp_strands
var put_outs: Array = []      # guest: machines that put out a part which blocks their belt, the host's do that

const BUILD_ARRAYS := ["conveyors", "corners", "water_mains", "water_splitters",
	"robotic_arms", "platforms", "stairs", "railings", "walls", "roofs", "scanners",
	"compressors", "pulpers", "papers", "briquette_presses", "wrappers", "silos",
	"pelletizers", "generators", "boreholes", "tube_launchers", "dump_hatches",
	"hay_stairs", "hay_lifts", "splitters", "joiners", "cabinets", "needle_radars",
	"paint_boards", "work_lamps", "hay_drones", "piston_rakes", "power_poles",
	# not in the demo
	"belt_gates", "switch_boxes", "hay_excavators", "skyline_cranes",
	"belt_poles", "fixtures", "pipe_pumps", "extras"]
const BUILD_SHAPE_KEYS := ["span", "rise", "kind", "sections", "rows", "side", "tri", "tee", "cross"]
const BUILD_WAY_KEYS := ["up", "fwd"]

# Settings the game keeps in a save's meta, as { the name on Cfg: the name in the meta }. Without
# them the guest's loader takes the defaults, and its warehouse, stand and shop end up elsewhere.
const CFG_META := {"shed_long_bays": "shed_bays", "shed_grid": "shed_grid"}
# save meta key -> SaveManager variable
const SAVE_META := {"sandbox": "current_sandbox", "cozy": "current_cozy"}

const ADD_F := ["money", "debt", "hay_total", "hay_dug", "hay_returned", "hay_sold",
	"money_earned", "stacks_ordered", "needles_found", "pile_needles_found"]
const ADD_A := ["needles_by_type", "needle_stock"]
const OR_A := ["needle_taken", "discovered"]
# counters per item kind, sent as changes like money: a whole stock from a guest would overwrite
# the host's, and items could be taken twice
const ADD_D := ["depot_stock", "gifts"]
const HOST_ABS := ["run_secs", "lot_tier", "hay_initial", "money_peak", "pile_cleared",
	"first_needle_secs", "first_clear_secs", "complete_secs", "demo_complete_secs",
	"mission_detour_to",
	"has_hatch", "key_taken", "hatch_open", "completed", "case_goal", "endings"]
# records: only the host sells
const HOST_BEST := ["best_sale", "best_sale_strands", "best_combo", "best_income"]
const HOST_MAX := ["mission_index", "contract_index"]

var avatars := {}
var _avatar_script: Script
var _me: Node  # our own body, seen when looking down
var props_sync: Node  # loose item replication
var belts_sync: Node  # what is riding on the belts
var machines_sync: Node  # how the machines move and what they are set to
var strands_sync: Node  # loose straw on the ground
var contracts_sync: Node  # the delivery truck and its contract
var boards_sync: Node  # what is drawn on the paint boards
var tables_sync: Node  # paint, power tags, routes, clocks, plugs, groups
var rigs_sync: Node
var yard_sync: Node  # doors, gates, the ending's hatch, fires, a guest's own tools
var sounds_sync: Node
var hose_sync: Node  # the yard vac's hose and outlet, to look at
var doors_sync: Node  # what waits at a machine's input door
var _pose_t := 0.0

var _hay_base := PackedFloat32Array()
var _hay_cand := {}
var _hay_t := 0.0

var _bkeys := {}  # key -> building dict
var _builds_dirty := false
var _build_t := 0.0
var _applying_builds := false

var _st_base := {}
var _st_pending: Array = []  # [seq, delta]
var _seq := 0
var _peer_ack := {}
var _state_t := 0.0
var _tech_mute := false
var _needles := {}  # needle index -> "free" | "held" | "away"
var _needle_put_at := {}  # guest: needle index -> msec we asked the game to put it in
var _needle_wait := {}    # guest: needle index -> [msec of the next ask, wait ms]
const NEEDLE_WAIT_MS := 5000
const NEEDLE_WAIT_MAX_MS := 60000
const NEEDLE_PUT_CHECK_MS := 150
var _holder := {}  # host: needle index -> peer holding it
var _last_at := {}  # peer -> where its last pose put it (outlives the avatar)
var _hay_sum_t := 0.0
var _hay_scan_at := 0  # where the rolling pile scan is
const FrameSlots = preload("mp_frame_slots.gd")
var _hay_sum_slot := FrameSlots.new()
var _pose_last: Array = []   # what our last pose packet said
var _pose_still := false     # ... and it said the same as the one before
var _pose_sent_at := 0
var _tech_queue := {}  # tech id -> rank changed this frame, sent at the end of it
var _tech_paid := {}   # tech id -> true if that change was bought, not granted
var _needle_t := 0.0
var _frozen := false  # stop sending (pile swap in progress, waiting for a reload)


# One part of the world sync. One that does not load in this game build is left out (null) and the
# others still start.
func _module(file: String, node_name: String) -> Node:
	var scr: Variant = load(mp.base_dir + "/" + file)
	if not (scr is Script) or not scr.can_instantiate():
		push_warning("[MPMod] %s did not load in this game build: that part of the sync is off" % file)
		return null
	var m: Variant = scr.new()
	if not (m is Node):
		return null
	m.name = node_name
	add_child(m)
	if m.has_method("start"):
		m.call("start", mp, world)
	return m


func _ready() -> void:
	field = world.get("field")
	builds = world.get("builds")
	player = world.get("player")
	_avatar_script = load(mp.base_dir + "/mp_avatar.gd")
	_me = _avatar_script.new()
	_me.setup_local(player, mp)
	world.add_child(_me)
	props_sync = _module("mp_props.gd", "MPProps")
	belts_sync = _module("mp_belts.gd", "MPBelts")
	machines_sync = _module("mp_machines.gd", "MPMachines")
	strands_sync = _module("mp_strands.gd", "MPStrands")
	contracts_sync = _module("mp_contracts.gd", "MPContracts")
	boards_sync = _module("mp_boards.gd", "MPBoards")
	tables_sync = _module("mp_tables.gd", "MPTables")
	hose_sync = _module("mp_hose.gd", "MPHose")
	rigs_sync = _module("mp_rigs.gd", "MPRigs")
	sounds_sync = _module("mp_sounds.gd", "MPSounds")
	doors_sync = _module("mp_doors.gd", "MPDoors")
	yard_sync = _module("mp_yard.gd", "MPYard")
	if field != null:
		field.cells_redrawn.connect(_on_cells_redrawn)
	if builds != null:
		builds.changed.connect(_on_builds_changed)
	Tech.tech_changed.connect(_on_tech_changed)
	GameState.pile_replaced.connect(_on_pile_replaced)
	GameState.needle_found.connect(_on_needle_found)
	get_tree().physics_frame.connect(_watch_shed)
	GameState.needle_lost.connect(_on_needle_lost_here)
	GameState.purchased.connect(_on_purchased)
	rebaseline()
	if mp.active():
		apply_session_rules()


func shutdown() -> void:
	end_load_hold()
	if is_instance_valid(_key_ghost):
		_key_ghost.queue_free()
	_key_ghost = null
	if Tech.tech_changed.is_connected(_on_tech_changed):
		Tech.tech_changed.disconnect(_on_tech_changed)
	if GameState.pile_replaced.is_connected(_on_pile_replaced):
		GameState.pile_replaced.disconnect(_on_pile_replaced)
	if GameState.needle_found.is_connected(_on_needle_found):
		GameState.needle_found.disconnect(_on_needle_found)
	if GameState.needle_lost.is_connected(_on_needle_lost_here):
		GameState.needle_lost.disconnect(_on_needle_lost_here)
	var tree := Engine.get_main_loop() as SceneTree   # on the way out of the game we are off it already
	if tree.physics_frame.is_connected(_watch_shed):
		tree.physics_frame.disconnect(_watch_shed)
	if GameState.purchased.is_connected(_on_purchased):
		GameState.purchased.disconnect(_on_purchased)
	for part: Node in [props_sync, belts_sync, machines_sync, strands_sync, contracts_sync, boards_sync,
			hose_sync, rigs_sync, sounds_sync, doors_sync, yard_sync]:
		if part != null:
			part.shutdown()
			_deaf(part)
	_deaf(self)
	clear_avatars()
	if is_instance_valid(_me):
		_me.queue_free()


# We last until the end of the frame, and in a yard of our own what happens in it is no business of ours any more.
func _deaf(part: Node) -> void:
	for c: Dictionary in part.get_incoming_connections():
		var from: Signal = c["signal"]
		if from.is_connected(c["callable"]):
			from.disconnect(c["callable"])


# Take the current world as the agreed starting point (nothing to send yet).
func rebaseline() -> void:
	if field != null:
		_hay_base = field.heights.duplicate()
	_hay_cand.clear()
	_bkeys = _scan_builds()
	_builds_dirty = false
	_build_fixed.clear()
	_build_tried.clear()
	_own_built.clear()
	_build_off = 0
	_st_base = _capture_state()
	_st_pending.clear()
	_needles.clear()
	_needle_put_at.clear()
	_needle_wait.clear()
	_holder.clear()
	var bodies := _needle_bodies()
	for idx in bodies:
		_needles[idx] = "free"
		_told_at[idx] = _npos(bodies[idx])
	_numbers_said = GameState.needle_positions.size()
	if _is_client():
		_note_belts()
	_frozen = false


# The world the host sends puts us beside the host (build_payload): keep that, one step aside per
# guest. The new-game spawn point is only the fallback, the pile often grows over it.
func place_at_spawn() -> void:
	if not is_instance_valid(player):
		return
	var slot: int = maxi(1, mp.players.keys().find(multiplayer.get_unique_id()))
	var from: Vector3 = player.global_position
	var yaw: float = player.rotation.y
	var near_host := from.length() > 0.5 and from.y > -20.0
	if not near_host:
		var consts: Dictionary = world.get_script().get_script_constant_map()
		from = consts.get("SPAWN_POS", Vector3(13.2, 0.4, 5.6))
	var side := Vector3(cos(yaw), 0.0, -sin(yaw))  # the host's right
	var sp := from + side * (0.9 * float(slot - 1))
	var at: Vector3 = world._seat(sp) if world.has_method("_seat") else sp
	# beside the host can be on a belt or inside a machine or a wall
	if near_host:
		var safe: Variant = _safe_spot(sp, slot)
		if safe != null:
			at = safe
	player.global_position = at
	if not near_host:
		player.look_at_from_position(at, Vector3(0, 3.0, 0), Vector3.UP)
		yaw = player.rotation.y
	player.rotation = Vector3(0, yaw, 0)
	if player.has_method("set_look"):
		player.set_look(yaw, 0.0)
	player.velocity = Vector3.ZERO


const SPAWN_RINGS := [0.0, 1.5, 2.5, 3.5, 5.0]
const SPAWN_DIRS := 8

# A free spot with real floor that is not a belt, in rings around center.
func _safe_spot(center: Vector3, slot: int, depth := 3.0) -> Variant:
	var space: PhysicsDirectSpaceState3D = player.get_world_3d().direct_space_state
	var consts: Dictionary = player.get_script().get_script_constant_map()
	var height := float(consts.get("STAND_HEIGHT", 1.78))
	var shape := CapsuleShape3D.new()
	shape.radius = float(consts.get("CAP_RADIUS", 0.34))
	shape.height = height
	var mask: int = int(player.get("collision_mask"))
	var me: RID = player.get_rid()
	for r in SPAWN_RINGS:
		for k in (1 if r == 0.0 else SPAWN_DIRS):
			# each guest starts its ring at another angle, so two never pick
			# the same spot
			var ang := TAU * (float(k) + 0.37 * float(slot)) / float(SPAWN_DIRS)
			var c: Vector3 = center + Vector3(cos(ang), 0.0, sin(ang)) * r
			var ray := PhysicsRayQueryParameters3D.create(c + Vector3.UP * 1.5, c + Vector3.DOWN * depth, mask, [me])
			var hit := space.intersect_ray(ray)
			if hit.is_empty() or hit["normal"].y < 0.7:
				continue  # no floor, or a slope
			if _is_belt(hit.get("collider")):
				continue
			var feet: Vector3 = hit["position"]
			var q := PhysicsShapeQueryParameters3D.new()
			q.shape = shape
			q.transform = Transform3D(Basis(), feet + Vector3.UP * (height * 0.5 + 0.05))
			q.collision_mask = mask
			q.exclude = [me]
			if space.intersect_shape(q, 1).is_empty():
				return feet + Vector3.UP * 0.02
	return null


# A belt, splitter, joiner or anything else that carries things along.
func _is_belt(n: Variant) -> bool:
	var node: Variant = n
	for i in 5:
		if not is_instance_valid(node) or not (node is Node):
			return false
		if node is BeltPath:
			return true
		var s: Variant = node.get_script()
		if s is Script:
			var f: String = s.resource_path.get_file()
			if f.contains("conveyor") or f.contains("belt") or f.contains("splitter") or f.contains("joiner"):
				return true
		node = node.get_parent()
	return false


func apply_session_rules() -> void:
	mp._mp_guard_online_services()
	mp.hold_profile()
	if props_sync != null:
		props_sync.session_started()
	if not mp.is_host:
		_leave_missions_to_host()
		SaveManager.block_save = true
		if "autosave_enabled" in world:
			world.autosave_enabled = false
		# needles that surface as the pile is dug are announced by the host;
		# letting both sides pop them out gives two bodies for one needle
		var live: Node = _live()
		if live != null and "expose_uncovered" in live:
			live.expose_uncovered = false
		_freeze_client_machines()


# Missions run on every player so the quest board keeps up, but only the host pays for them, or they
# are paid twice. With every step marked as paid a guest's director skips the money, the free
# building and the card.
var _missions_real := {}    # guest: the host's own marks and mission when its world came, for our backup
var _missions_from := 0

func _leave_missions_to_host() -> void:
	_missions_real = {"missions_paid": GameState.missions_paid.keys(), "gifts_given": GameState.gifts_given.keys()}
	_missions_from = int(GameState.mission_index)
	for i in MissionBook.count():
		var id := String(MissionBook.id_at(i))
		GameState.missions_paid[id] = true
		GameState.gifts_given[id] = true


# A backup with every mission marked as paid would never pay for one again.
func _real_missions(state: Dictionary) -> void:
	for f in _missions_real:
		var marks: Array = _missions_real[f].duplicate()
		for i in range(_missions_from, mini(int(GameState.mission_index), MissionBook.count())):
			var id := String(MissionBook.id_at(i))
			if not marks.has(id):
				marks.append(id)
		state[f] = marks


var _refreeze_t := 0.0


# The dismantle tool keeps a building the other player took down in its hover and mark lists and asks
# it for its belt ports every frame: an engine error with a backtrace, a hitch each. So whatever left
# the scene is dropped from them; the tool picks its target again on the next frame.
const TOOL_NODE_VARS := ["_hover", "_wreck"]
const TOOL_LIST_VARS := ["_hover_group", "_wreck_group", "_marked"]

func _tidy_build_tool() -> void:
	var pl: Variant = world.get("player") if is_instance_valid(world) else null
	if not is_instance_valid(pl) or not ("build" in pl):
		return
	var bt: Variant = pl.get("build")
	if not (bt is Object) or not is_instance_valid(bt):
		return
	for v in TOOL_NODE_VARS:
		var n: Variant = bt.get(v)
		if n != null and (not is_instance_valid(n) or not n.is_inside_tree()):
			bt.set(v, null)
	for v in TOOL_LIST_VARS:
		var arr: Variant = bt.get(v)
		if not (arr is Array):
			continue
		for i in range(arr.size() - 1, -1, -1):
			var m: Variant = arr[i]
			if not is_instance_valid(m) or not m.is_inside_tree():
				arr.remove_at(i)


func _is_client() -> bool:
	return mp.active() and not mp.is_host


# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("world", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	_back_was = GameState.hay_returned
	if _is_client():
		_straws_were = _straws_here()
	_ease_host_key(delta)
	if not mp.active() or not mp.linked():
		return
	_pose_t += delta
	if _pose_t >= 1.0 / POSE_HZ:
		_pose_t = 0.0
		_send_pose()
	_tidy_build_tool()
	if _load_held != 0:
		get_tree().paused = true
		if Time.get_ticks_msec() - _load_held > LOAD_HELD_MS:
			load_off()
	if _frozen:
		return
	if not _tech_queue.is_empty():
		_flush_tech()
	_hay_t += delta
	if _hay_t >= HAY_TICK:
		_hay_t = 0.0
		_hay_tick(true)
	_build_t += delta
	if _build_t >= BUILD_TICK:
		_build_t = 0.0
		_build_tick()
	if not mp.is_host:
		_refreeze_t += delta
		if _refreeze_t >= 1.0:
			_refreeze_t = 0.0
			_freeze_client_machines()
			_drop_silent_avatars()
	_needle_t += delta
	if _needle_t >= 0.2:
		_needle_t = 0.0
		_needle_tick()
	_state_t += delta
	if _state_t >= STATE_TICK:
		_state_t = 0.0
		_state_tick()
	_day_tick(delta)
	_watch_tick(delta)
	if mp.is_host:
		_hay_sum_t += delta
		if _hay_sum_t >= HAY_SUM_TICK and _hay_sum_slot.take():
			_hay_sum_t = 0.0
			_send_hay_sums()


# ---------------------------------------------------------------- avatars

func _send_pose() -> void:
	if not is_instance_valid(player):
		return
	var pitch := 0.0
	var p: Variant = player.get("_pitch")
	if p != null:
		pitch = float(p)
	var crouch := 0.0
	if player.has_method("crouch_amount"):
		crouch = float(player.crouch_amount())
	var moving: float = (player.velocity * Vector3(1, 0, 1)).length() if "velocity" in player else 0.0
	# unchanged poses are skipped but for a keep-alive (idea from xRangerDE's Multiplayer Enhanced, MIT)
	var now := Time.get_ticks_msec()
	var pose := [player.global_position, player.rotation.y, pitch,
		int(player.get("current_tool")), crouch, moving, _hands()]
	var still: bool = _pose_last.size() == pose.size() \
	and pose[0].distance_squared_to(_pose_last[0]) < 0.000001 \
	and absf(float(pose[1]) - float(_pose_last[1])) < 0.001 \
	and absf(float(pose[2]) - float(_pose_last[2])) < 0.001 \
	and pose[3] == _pose_last[3] and absf(float(pose[4]) - float(_pose_last[4])) < 0.01 \
	and absf(float(pose[5]) - float(_pose_last[5])) < 0.01 and pose[6] == _pose_last[6]
	# the first unchanged one goes out as well: the others carry a farmer on along his last two poses,
	# and after a landing he sank more than a metre into the ground until the keep-alive
	if not still or not _pose_still or now - _pose_sent_at >= POSE_KEEPALIVE_MS:
		_pose_still = still
		_pose_last = pose
		_pose_sent_at = now
		mp._rx_pose.rpc(now, pose[0], pose[1], pitch, pose[3], crouch, moving, pose[6])
	_poll_emote()


# ---------------------------------------------------------------- sell stand and supply shop
# Neither is a building; where they stand is Cfg.stand_spot and Cfg.shop_spot, {"x", "y", "z", "yaw"}
# or {"gone": true}. Whoever moves one sends the spot, the others take theirs down and put it up
# there with the game's own calls, and the host passes it on.
const WATCH_TICK := 0.5
const SPOTS := {"stand": "stand_spot", "shop": "shop_spot"}
var _watch_t := 0.0
var _spot_seen := {}   # kind -> the spot as last seen here


func _watch_tick(delta: float) -> void:
	_watch_t += delta
	if _watch_t < WATCH_TICK:
		return
	_watch_t = 0.0
	for kind: String in SPOTS:
		var spot: Variant = Cfg.get(SPOTS[kind])   # null on a game build without it
		if not (spot is Dictionary):
			continue
		var seen: Variant = _spot_seen.get(kind)
		if seen != null and spot != seen and not spot.is_empty():
			_send_spot(kind, spot)
		_spot_seen[kind] = spot.duplicate(true)


func _send_spot(kind: String, spot: Dictionary) -> void:
	var rpc_fn: Callable = mp._rx_stand if kind == "stand" else mp._rx_shop
	if mp.is_host:
		rpc_fn.rpc(spot)
	else:
		rpc_fn.rpc_id(1, spot)


func on_stand(sender: int, spot: Dictionary) -> void:
	_on_spot("stand", sender, spot)


func on_shop(sender: int, spot: Dictionary) -> void:
	_on_spot("shop", sender, spot)


func _on_spot(kind: String, sender: int, spot: Dictionary) -> void:
	var key: String = SPOTS[kind]
	var cur: Variant = Cfg.get(key)
	if cur == null or (cur is Dictionary and cur == spot):
		return
	var seen: Variant = _spot_seen.get(kind)
	if not mp.is_host and seen != null and cur is Dictionary and not cur.is_empty() and cur != seen:
		return   # our player has just changed it, and that is not said yet: ours is the newer one
	_put_spot(kind, spot)
	Cfg.set(key, spot.duplicate(true))   # the game's calls set it too; this makes sure
	_spot_seen[kind] = spot.duplicate(true)
	if mp.is_host and sender != 1:
		_send_spot(kind, spot)


# Taken down and put up again through the game's own handlers, the same ones its
# build menu uses, so it comes back exactly as when a player moves it here.
func _put_spot(kind: String, spot: Dictionary) -> void:
	if world == null or builds == null:
		return
	var gone := bool(spot.get("gone", false))
	var at: Variant = null
	var yaw := float(spot.get("yaw", 0.0))
	if spot.has("x") and spot.has("y") and spot.has("z"):
		at = Vector3(float(spot["x"]), float(spot["y"]), float(spot["z"]))
	else:
		for k in spot:   # an older shape: a Vector3 under some key
			if spot[k] is Vector3:
				at = spot[k]
				break
	if not gone and at == null:
		return
	var node: Variant = world.get(kind)
	var standing := node is Node3D and is_instance_valid(node)
	if standing and not gone:
		var n := node as Node3D
		if n.global_position.distance_to(at) < 0.01 \
				and absf(angle_difference(n.global_rotation.y, yaw)) < 0.001:
			return   # already there
	if standing:
		var down := "_take_%s_down" % kind
		if builds.has_method(down) and _is_client():   # what lies on its belt is the host's, and comes from there
			var straws := _straws_out
			_without_spill(func() -> void: builds.call(down))
			_straws_out = straws
			_straws_were = _straws_here()
		elif builds.has_method(down):
			builds.call(down)
	if gone:
		return
	var wanted := "_on_%s_wanted" % kind
	if world.has_method(wanted):
		world.call(wanted, at, yaw)
	elif world.has_method("_put_up_%s" % kind):
		world.call("_put_up_%s" % kind, at, yaw)
	if _is_client():
		_note_said()   # its belt is not our player's


# ---------------------------------------------------------------- day and night
# The host's clock counts: it sends it and the moon phase every DAY_TICK. A guest only steps its
# clock when it is off by more than DAY_SLACK_S, so the sky does not jump.
const DAY_TICK := 5.0
const DAY_SLACK_S := 4.0
const DAY_SCRIPT := "day_cycle.gd"
var _day_t := 0.0
var _day: Node = null
var _day_look_t := 0.0


func _day_cycle() -> Node:
	if is_instance_valid(_day):
		return _day
	if Time.get_ticks_msec() < _day_look_t:
		return null
	_day_look_t = Time.get_ticks_msec() + 10000  # look again at most every 10 s
	_day = mp.find_by_script(world, DAY_SCRIPT, 6)
	return _day


func _day_tick(delta: float) -> void:
	if not mp.is_host or mp.players.size() < 2 or mp.in_ending():   # the show has a light of its own
		return
	_day_t += delta
	if _day_t < DAY_TICK:
		return
	_day_t = 0.0
	var dc := _day_cycle()
	if dc == null or not dc.has_method("hour") or _sun_is_held():
		return
	var ph: float = float(dc.call("phase")) if dc.has_method("phase") else -1.0
	mp._rx_day.rpc(_sky_clock(dc), ph)


# The sandbox menu holds the sky at an hour or lets it run faster, for everybody: whoever has the menu open says so.
const SKY_SLACK := 0.1   # hours
var _sky: Variant = null   # [held, speed, hour] as last said or heard

func _sky_now() -> Array:
	var dc := _day_cycle()
	if dc == null or not ("forced" in dc and "speed" in dc and dc.has_method("hour")):
		return []
	return [bool(dc.forced), float(dc.speed), float(dc.hour()) if dc.forced and dc.speed == 0.0 else -1.0]


func watch_sky() -> void:
	var now := _sky_now()
	if now.is_empty() or mp.in_ending():
		return
	if _sky != null and _sky_differs(now):
		mp._rx_event.rpc("sky", sky_word())
		_sky_said_at = Time.get_ticks_msec()
	_sky = now


var _sky_said_at := -100000

func _sky_differs(now: Array) -> bool:
	return now[0] != _sky[0] or not is_equal_approx(now[1], _sky[1]) or absf(now[2] - _sky[2]) > SKY_SLACK


func sky_word() -> Dictionary:
	var dc := _day_cycle()
	return {"held": bool(dc.forced), "speed": float(dc.speed), "clock": _sky_clock(dc), "phase": float(dc.phase()) if dc.has_method("phase") else -1.0}


func on_sky(from: int, d: Dictionary) -> void:
	if mp.is_host and from != 1 and not SaveManager.sandbox_run():
		return
	if not (d.get("held") is bool and d.get("speed") is float and d.get("clock") is float and is_finite(d["clock"])) or _sky_now().is_empty():
		return
	var dc := _day_cycle()
	dc.forced = d["held"]
	dc.speed = clampf(d["speed"], 0.0, 1000.0)
	_set_sky_clock(dc, d["clock"])
	if d.get("phase") is float and d["phase"] >= 0.0 and dc.has_method("set_phase"):
		dc.set_phase(d["phase"])   # the moon stays as it was
	_sky = _sky_now()


# With "always day" on the sun stands still. Setting the hour then still lit the sky for that
# hour, and the game put it back: the screen flickered every 5 seconds.
func _sun_is_held() -> bool:
	var cfg := get_node_or_null("/root/Cfg")
	var dc := _day_cycle()   # (what is set in the sandbox menu goes before that option)
	return cfg != null and "always_day" in cfg and bool(cfg.get("always_day")) and not (dc != null and dc.get("forced") == true)


# The seconds since the first sunrise. Not the hour: the game sets that forwards only, and a clock that is a little ahead
# would skip a whole day.
func _sky_clock(dc: Node) -> float:
	return float(GameState.run_secs) + float(dc.offset)


func _set_sky_clock(dc: Node, clock: float) -> void:
	dc.offset = clock - float(GameState.run_secs)
	dc.relight()


func on_day(clock: float, phase: float) -> void:
	if mp.is_host or mp.in_ending():
		return
	var dc := _day_cycle()
	if dc == null or not dc.has_method("set_hour") or _sun_is_held():
		return
	var now := _sky_now()
	if Time.get_ticks_msec() - _sky_said_at < 2000 or (_sky != null and not now.is_empty() and _sky_differs(now)):
		return   # our player has just picked another one, and the host did not know that yet
	if absf(_sky_clock(dc) - clock) > DAY_SLACK_S:
		_set_sky_clock(dc, clock)
	if phase >= 0.0 and dc.has_method("set_phase") and dc.has_method("phase") \
	and absf(float(dc.call("phase")) - phase) > 0.01:
		dc.call("set_phase", phase)


# ---------------------------------------------------------------- emotes
# The game plays emotes on the first-person arms (SprintHands), which nobody else sees. The others get
# an icon and the name over our farmer's head, sent once when it starts.
var _emote_hands: Node = null
var _emote_look_t := 0.0
var _emote_last := ""
const EMOTES_PATH := "res://scripts/player/emotes.gd"


func _poll_emote() -> void:
	if not is_instance_valid(_emote_hands):
		_emote_hands = null
		_emote_look_t -= 0.1
		if _emote_look_t > 0.0:
			return
		_emote_look_t = 2.0  # look again at most every 2 s
		_emote_hands = player.find_child("SprintHands", true, false)
		if _emote_hands == null or not _emote_hands.has_method("emote_id"):
			_emote_hands = null
			return
	var id := str(_emote_hands.call("emote_id"))
	if id == _emote_last:
		return
	_emote_last = id
	if id != "" and id != "<null>":
		mp._rx_emote.rpc(id)


var _emotes: Object = null  # an instance of the game's Emotes helper

func _emote_info(id: String) -> Dictionary:
	if _emotes == null and ResourceLoader.exists(EMOTES_PATH):
		var scr: Script = load(EMOTES_PATH)
		if scr != null and scr.can_instantiate():
			_emotes = scr.new()
	var out := {"name": id.capitalize(), "icon": null, "secs": 3.0}
	if _emotes == null:
		return out
	var e: Variant = _emotes.call("get_emote", id) if _emotes.has_method("get_emote") else null
	if e is Dictionary:
		out["name"] = str(e.get("name", out["name"]))
		if _emotes.has_method("length_of"):
			var secs: Variant = _emotes.call("length_of", e)
			if typeof(secs) in [TYPE_FLOAT, TYPE_INT]:
				out["secs"] = clampf(float(secs), 2.0, 8.0)
	if _emotes.has_method("icon"):
		var tex: Variant = _emotes.call("icon", id)
		if tex is Texture2D:
			out["icon"] = tex
	return out


func on_emote(id: int, emote: String) -> void:
	var a: Node = avatars.get(id)
	if not is_instance_valid(a) or not (a is Node3D):
		return
	var old := a.get_node_or_null("MPEmote")
	if old != null:
		a.remove_child(old)   # or the new one cannot have its name
		old.queue_free()
	var info := _emote_info(emote.substr(0, 40))
	var bubble := Node3D.new()
	bubble.name = "MPEmote"
	bubble.visible = Cfg.get("no_hud") != true
	bubble.position = Vector3(0, 2.45, 0)
	a.add_child(bubble)
	if info["icon"] != null:
		var s := Sprite3D.new()
		s.texture = info["icon"]
		s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		s.no_depth_test = true
		s.render_priority = 10
		s.pixel_size = 0.55 / maxf(1.0, float(info["icon"].get_width()))
		bubble.add_child(s)
	var l := Label3D.new()
	l.text = str(info["name"])
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.no_depth_test = true
	l.render_priority = 11
	l.font_size = 40
	l.outline_size = 10
	l.modulate = Color(0.95, 0.92, 0.86)
	l.outline_modulate = Color(0.11, 0.095, 0.08)
	l.pixel_size = 0.004
	l.position = Vector3(0, -0.42 if info["icon"] != null else 0.0, 0)
	bubble.add_child(l)
	# pop in, hold, float up and fade
	bubble.scale = Vector3.ONE * 0.2
	var tw := bubble.create_tween()
	tw.tween_property(bubble, "scale", Vector3.ONE * 1.15, 0.14).set_trans(Tween.TRANS_BACK)
	tw.tween_property(bubble, "scale", Vector3.ONE, 0.1)
	tw.tween_interval(float(info["secs"]))
	tw.tween_property(bubble, "position:y", 2.85, 0.5)
	tw.parallel().tween_property(l, "modulate:a", 0.0, 0.5)
	for c in bubble.get_children():
		if c is Sprite3D:
			tw.parallel().tween_property(c, "modulate:a", 0.0, 0.5)
	tw.tween_callback(bubble.queue_free)


# What is in our bare hands, in one number: how many straws in the low four bits, and the type of
# needle plus one above that (0 for none; there are more than 15 types).
func _hands() -> int:
	var hand: Variant = player.get("hand")
	if not is_instance_valid(hand):
		return 0
	var straws: int = clampi(int(hand.count()), 0, 15)
	var needle := 0
	var idx := _held_needle()
	if idx >= 0:
		needle = int(GameState.type_of(idx)) + 1
		straws = 0   # count() counts the needle
	return straws | (needle << 4)


# Our own loose straws the host has no copy of: in the hand, on a blade, or on the ground with nobody near. The game's
# save counts them all as well.
func straws_carried() -> int:
	var live := _live()
	if live == null or strands_sync == null:
		return 0
	return live._active.filter(func(b: Variant) -> bool: return is_instance_valid(b) and b.is_inside_tree() \
		and not b.has_meta("mp_ghost") and not b.has_meta("needle_index") and not strands_sync._mine.has(int(b.get_meta("mp_sid", 0)))).size()


# by name: the game leaves it out of some builds, and this file would not load there
func _parts_key() -> String:
	return str((builds.get_script() as Script).get_script_constant_map().get("PAID_PARTS_KEY", "parts"))


func on_pose(id: int, pos: Vector3, yaw: float, pitch: float, tool: int, crouch: float, moving: float, hands: int = 0, stamp: int = -1) -> void:
	_last_at[id] = pos
	_pose_at[id] = Time.get_ticks_msec()
	var a: Node = avatars.get(id)
	if not is_instance_valid(a):
		a = _avatar_script.new()
		a.setup(mp.player_name(id), mp.player_color(id))
		world.add_child(a)
		a.global_position = pos
		avatars[id] = a
	a.set_target(pos, yaw, pitch, tool, crouch, moving)
	if stamp >= 0 and a.has_method("push_snapshot"):
		a.push_snapshot(stamp, pos, yaw, pitch)
	if a.has_method("set_hands"):
		a.set_hands(hands & 15, (hands >> 4) - 1)
	if strands_sync != null:
		# one straw is a straw; from two up the farmer holds a small ball of hay
		var straws: int = hands & 15
		strands_sync.set_hand(id, 0 if straws >= 2 else straws)


# Guest: poses come twice a second at least. Without any that player is loading the yard anew, which only the host hears.
const POSE_GONE_MS := 6000
var _pose_at := {}   # peer -> msec of its last pose

func _drop_silent_avatars() -> void:
	if mp.is_host:
		return
	var now := Time.get_ticks_msec()
	for id in avatars.keys():
		if now - int(_pose_at.get(id, now)) > POSE_GONE_MS:
			remove_avatar(id)


func remove_avatar(id: int) -> void:
	if strands_sync != null:
		strands_sync.drop_hand(id)
	var a: Node = avatars.get(id)
	if is_instance_valid(a):
		a.queue_free()
	avatars.erase(id)


func clear_avatars() -> void:
	for id in avatars.keys():
		remove_avatar(id)


func forget_peer(id: int) -> void:
	if mp.is_host:
		_drop_needles_of(id)
	if yard_sync != null:
		yard_sync.peer_gone(id, _last_at.get(id))
	_last_at.erase(id)
	if props_sync != null:
		props_sync.peer_gone(id)
	if strands_sync != null:
		strands_sync.peer_gone(id)
	_peer_ack.erase(id)
	_told.erase(id)


func sell_stand() -> Node:
	var s: Variant = builds.get("stand") if is_instance_valid(builds) else null
	return s if is_instance_valid(s) and s is Node3D and s.is_inside_tree() else null


func at_sell_stand(at: Vector3, reach := 0.3) -> bool:
	var s := sell_stand()
	if s == null:
		return false
	if s.has_method("payout_touches") and bool(s.call("payout_touches", at, reach)):
		return true
	if not s.has_method("over_skirt"):
		return false
	# the game takes what touches the plate around it, and an item's middle can be beside it then
	var plate: Variant = s.get("_scale_plate")
	if plate is Vector3:
		var mid: Vector3 = s.to_global(plate)
		at = at.move_toward(Vector3(mid.x, at.y, mid.z), reach)
	return bool(s.call("over_skirt", at))


# A payout empties the stand's pending count; this total only grows.
func stand_hay_taken() -> float:
	var s := sell_stand()
	var paid: float = float(machines_sync.guest_hay_paid_out) \
		if machines_sync != null else 0.0
	return paid + (float(s.get("_pending_hay")) if s != null else 0.0)


var stand_items_claimed := 0.0

func stand_hay_for_straws() -> float:
	return stand_hay_taken() - stand_items_claimed


# where the other players stand (avatars in the tree)
func watcher_spots() -> Array:
	var out: Array = []
	for id in avatars:
		var a: Variant = avatars[id]
		if is_instance_valid(a) and a.is_inside_tree():
			out.append(a.global_position)
	return out


# The yard is being taken apart: the game is on its way to the menu or to another one.
func is_going() -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	return not is_instance_valid(world) or not world.is_inside_tree() or tree.current_scene != world


func avatar_positions() -> Dictionary:
	var out := {}
	for id in avatars:
		if is_instance_valid(avatars[id]) and avatars[id].is_inside_tree():
			out[id] = avatars[id].global_position
	return out


# ---------------------------------------------------------------- hay

func _on_cells_redrawn(cells: PackedInt32Array) -> void:
	var nc: int = field.get("_nc")
	var nv: int = field.get("_nv")
	for gc in cells:
		var v := (gc / nc) * nv + (gc % nc)
		_hay_cand[v] = true
		_hay_cand[v + 1] = true
		_hay_cand[v + nv] = true
		_hay_cand[v + nv + 1] = true


func _hay_tick(full: bool) -> void:
	if field == null or _shaping():
		return
	var h: PackedFloat32Array = field.heights
	if h.size() != _hay_base.size():
		_hay_base = h.duplicate()
		_hay_cand.clear()
		return
	var idx := PackedInt32Array()
	var vals := PackedFloat32Array()
	if full:
		# a safety net: each tick checks the next slice, the whole pile every HAY_FULL_SCAN seconds
		var n := h.size()
		var slice := maxi(1, int(ceil(float(n) * HAY_TICK / HAY_FULL_SCAN)))
		var a := _hay_scan_at
		var b := mini(n, a + slice)
		# in one go first, much faster than the loop (idea from xRangerDE's Multiplayer Enhanced, MIT)
		if h.slice(a, b) != _hay_base.slice(a, b):
			for i in range(a, b):
				if absf(h[i] - _hay_base[i]) > HAY_EPS:
					idx.append(i)
					vals.append(h[i])
					_hay_base[i] = h[i]
		_hay_scan_at = 0 if b >= n else b
	if not _hay_cand.is_empty():
		var n := h.size()
		for i in _hay_cand:
			if i < n and absf(h[i] - _hay_base[i]) > HAY_EPS:
				idx.append(i)
				vals.append(h[i])
				_hay_base[i] = h[i]
	_hay_cand.clear()
	_send_hay(idx, vals)


# The host owns the pile. A guest hands its digs to the host, which settles them into its pile and
# sends the result to everybody (or to one guest, pid).
func _send_hay(idx: PackedInt32Array, vals: PackedFloat32Array, pid := 0) -> void:
	for at in range(0, idx.size(), HAY_BATCH):
		var p := _pack_hay(idx.slice(at, at + HAY_BATCH), vals.slice(at, at + HAY_BATCH))
		if pid > 0:
			mp._rx_hay.rpc_id(pid, p[0], p[1])
		elif mp.is_host:
			mp._rx_hay.rpc(p[0], p[1])
		else:
			mp.to_host(&"_rx_hay", p)


# Steps between places and rounded heights pack well.
func _pack_hay(idx: PackedInt32Array, vals: PackedFloat32Array) -> Array:
	var steps := idx.duplicate()
	for i in idx.size():
		if i > 0:
			steps[i] = idx[i] - idx[i - 1]
		vals[i] = snappedf(vals[i], 1.0 / 4096.0)
	return mp.pack([steps, vals])


func on_hay_packed(sender: int, packed: PackedByteArray, raw_size: int) -> void:
	var got: Variant = mp.unpack(packed, raw_size)
	if not (got is Array) or got.size() != 2 or not (got[0] is PackedInt32Array) or not (got[1] is PackedFloat32Array):
		return
	var idx: PackedInt32Array = got[0]
	for i in range(1, idx.size()):
		idx[i] += idx[i - 1]
	on_hay(sender, idx, got[1])


func on_hay(sender: int, idx: PackedInt32Array, vals: PackedFloat32Array) -> void:
	if field == null or _frozen or _shaping():
		return
	field.settle_join()
	var h: PackedFloat32Array = field.heights
	var n := h.size()
	if _hay_base.size() != n:
		_hay_base = h.duplicate()
	var nv: int = field.get("_nv")
	# our own digs not sent yet go first, or the numbers below overwrite them
	if not mp.is_host:
		_hay_tick(false)
	# Host, digs from a guest: take them in as our own change, so our pile
	# settles around them and our next tick sends the result to everyone (the
	# guest included). Everyone else: the host's word is final, write it down
	# without settling it again.
	var from_guest: bool = mp.is_host and sender != 1 and sender != 0
	var touched := PackedInt32Array()
	for k in mini(idx.size(), vals.size()):
		var i := idx[k]
		if i < 0 or i >= n:
			continue
		h[i] = vals[k]
		if not from_guest:
			_hay_base[i] = vals[k]
		touched.append(i)
	field.heights = h
	for i in touched:
		if from_guest:
			field._touch_vertex(i % nv, i / nv)
		else:
			field._dirty_vertex_cells(i % nv, i / nv)


func _hay_blocks_per_side() -> int:
	var nv: int = field.get("_nv")
	return int(ceil(float(nv) / HAY_BLOCK))


func _hay_block_sums() -> PackedFloat32Array:
	var nv: int = field.get("_nv")
	var per := _hay_blocks_per_side()
	var sums := PackedFloat32Array()
	sums.resize(per * per)
	var h: PackedFloat32Array = field.heights
	for j in nv:
		var row := (j / HAY_BLOCK) * per
		var base := j * nv
		for i in nv:
			sums[row + i / HAY_BLOCK] += h[base + i]
	return sums


func _send_hay_sums() -> void:
	if field == null or _shaping():
		return
	var sums := _hay_block_sums()
	for pid in mp.players.keys():
		if mp.in_yard(pid):
			mp._rx_hay_sums.rpc_id(pid, sums)


# Guest: the host's checksums. Anything we dug since our last tick goes out
# first, on the same channel, so the host has it before it answers; then ask
# for every block that does not add up.
func on_hay_sums(sums: PackedFloat32Array) -> void:
	if field == null or _frozen or _shaping() or mp.is_host:
		return
	_hay_tick(false)
	var mine := _hay_block_sums()
	if mine.size() != sums.size():
		return
	var want := PackedInt32Array()
	for b in sums.size():
		if absf(mine[b] - sums[b]) > HAY_SUM_TOL:
			want.append(b)
	if not want.is_empty():
		mp.to_host(&"_rx_hay_want", [want])


# Host: send a guest the blocks it asked for, as they are here.
func on_hay_want(pid: int, blocks: PackedInt32Array) -> void:
	if field == null:
		return
	var nv: int = field.get("_nv")
	var per := _hay_blocks_per_side()
	var h: PackedFloat32Array = field.heights
	var idx := PackedInt32Array()
	var vals := PackedFloat32Array()
	for b in blocks:
		if b < 0 or b >= per * per:
			continue
		var j0 := (b / per) * HAY_BLOCK
		var i0 := (b % per) * HAY_BLOCK
		for j in range(j0, mini(j0 + HAY_BLOCK, nv)):
			for i in range(i0, mini(i0 + HAY_BLOCK, nv)):
				idx.append(j * nv + i)
				vals.append(h[j * nv + i])
	_send_hay(idx, vals, pid)


# ---------------------------------------------------------------- buildings

var _dirty_since := 0

var laid_frames := {}   # guest: frames in which our player has changed the yard, since that last went out

func _on_builds_changed() -> void:
	var ours: bool = _is_client() and (not _applying_builds or _settling)
	if ours:
		laid_frames[Engine.get_process_frames()] = true
		var now := _straws_here()
		_straws_out += maxi(0, now - _straws_were)
		_straws_were = now
		_fold_hay += float(GameState.hay_returned) - _back_was
	_back_was = GameState.hay_returned
	if _is_client() and "last_splice_fold" in builds:
		_folded += int(builds.last_splice_fold)
		builds.last_splice_fold = 0
	if _is_client() and belts_sync != null:
		belts_sync.hold_new()
		if not _kept_due and ours:
			_kept_due = true
			_note_kept.call_deferred()
	if not _applying_builds or _settling:
		if not _builds_dirty:
			_dirty_since = Time.get_ticks_msec()
		_builds_dirty = true
	# a machine placed here would run on its own until the next build tick
	_freeze_soon()


var _freeze_due := false

# at the end of this frame, once for all that was built in it
func _freeze_soon() -> void:
	if _is_client() and not _freeze_due:
		_freeze_due = true
		_freeze_now.call_deferred()


func _freeze_now() -> void:
	_freeze_due = false
	if mp.world_sync == self:
		_freeze_client_machines()


func _bkey(d: Dictionary) -> String:
	var parts := [str(d.get("type", ""))]
	if parts[0] == "decoration":   # two flowers can stand on one spot
		parts.append(str(d.get("id", "")))
	for k in ["position", "a", "b"]:
		if d.has(k):
			parts.append(_qv(d[k]))
	if d.has("yaw"):
		parts.append(str(snappedf(float(d["yaw"]), 0.05)))
	for k in BUILD_SHAPE_KEYS:
		# a crane's masts are raised and lowered where it stands
		if d.has(k) and not (k == "sections" and d.get("type") == "skyline_crane"):
			parts.append("%s=%s" % [k, str(d[k])])
	# the game builds a lift anew for these
	if d.get("type") == "hay_lift":
		parts.append("%s %s" % [d.get("down"), d.get("head_turn")])
	for k in BUILD_WAY_KEYS:
		if d.get(k) is Vector3:
			parts.append("%s=%s" % [k, _qv(d[k])])
	# A row can keep its place elsewhere: a belt gate and a belt meter have a transform (a gate's two
	# ends are the belt's), a fixture has it in its parameter block. Without it all signs are one key.
	if d.get("xform") is Transform3D:
		parts.append(_qv(d["xform"].origin))
	_add_places(d.get("p"), parts)
	# nothing else says where it stands: whatever positions it has
	if parts.size() == 1 or (parts.size() == 2 and d.has("kind")):
		_add_places(d, parts)
	return "|".join(parts)


# Two of a kind can share the point they are built from, turned to different sides: the halves of a half pipe, an area
# and its outline, two signs back to back.
static func facing(p: Dictionary) -> String:
	var out := ""
	for k in ["yaw", "roll", "pitch", "spin", "flip", "side", "s", "face_roll", "floor", "ceiling", "slack", "w", "form", "lean"]:
		if p.has(k):
			out += "%s%s," % [k, snappedf(p[k], 0.05) if p[k] is float else p[k]]
	return out


func _add_places(block: Variant, parts: Array) -> void:
	if not (block is Dictionary):
		return
	parts.append(facing(block))
	var names: Array = block.keys()
	names.sort()
	for k in names:
		if block[k] is Vector3:
			parts.append(_qv(block[k]))
		elif block[k] is Transform3D:   # a foundation on its side
			parts.append(_qv(block[k].origin) + _qv(block[k].basis.y) + _qv(block[k].basis.z))


func _qv(v: Variant) -> String:
	if v is Vector3:
		return "%.1f,%.1f,%.1f" % [snappedf(v.x, 0.1), snappedf(v.y, 0.1), snappedf(v.z, 0.1)]
	return str(v)


# A building being taken down can sit in the lists a moment after it left the tree, and its row
# cannot be read then.
const BUILDS_SETTLE_MS := 600
var _settling := false   # our player goes on building during the wait: that still counts as ours

var _build_lists: Array = []

func _builds_settled() -> bool:
	if not is_instance_valid(builds):
		return true
	if _build_lists.is_empty():
		for p in builds.get_property_list():
			if p["type"] == TYPE_ARRAY and p["usage"] & PROPERTY_USAGE_SCRIPT_VARIABLE:
				_build_lists.append(p["name"])
	for name in _build_lists:
		for n in builds.get(name):
			if is_instance_valid(n) and n is Node and not n.is_inside_tree() and not n.is_queued_for_deletion():
				return false
	return true


func _wait_builds_settled() -> void:
	var t0 := Time.get_ticks_msec()
	while not _builds_settled() and Time.get_ticks_msec() - t0 < BUILDS_SETTLE_MS:
		_settling = true
		await get_tree().process_frame
	if _settling:
		_settling = false
		mp.trace.note("builds: waited %d ms for a building leaving the tree" % (Time.get_ticks_msec() - t0))


var _row_keys := {}   # hash of a row -> [the row, its key], from the last scan

func _scan_builds() -> Dictionary:
	var out := {}
	if builds == null:
		return out
	var keys := {}
	for d in builds.to_array():
		# the yard's tables sit in the same list, but they are tables
		# (mp_tables sends them), not buildings
		if d is Dictionary and not TABLE_ROWS.has(str(d.get("type", ""))):
			# most rows are as they were, and the key takes longer to write than the row to compare
			var h: int = d.hash()
			var was: Array = _row_keys.get(h, [])
			if was.is_empty() or was[0] != d:
				was = [d, _bkey(d)]
			keys[h] = was
			out[was[1]] = d
	_row_keys = keys
	return out


func _build_tick() -> void:
	if _applying_builds:
		return
	if _builds_dirty:
		if not _builds_settled() and Time.get_ticks_msec() - _dirty_since < BUILDS_SETTLE_MS:
			return
		_flush_builds()
		return
	if mp.is_host and mp.players.size() >= 2:
		_build_check_t += BUILD_TICK
		if _build_check_t >= BUILD_CHECK:
			_build_check_t = 0.0
			mp._rx_builds_check.rpc(_bkeys_total())


func flush_builds_now() -> void:
	if _builds_dirty and not _applying_builds:
		_flush_builds()


var _drones_were := {}   # guest: key -> instance id, as the host knows them

func _drones_here() -> Dictionary:
	var out := {}
	for n in builds.get("hay_drones") if builds.get("hay_drones") is Array else []:
		if is_instance_valid(n) and not n.is_queued_for_deletion():
			out[_bkey(n.to_dict())] = n.get_instance_id()
	return out


func _flush_builds() -> void:
	_builds_dirty = false
	var tb := Time.get_ticks_usec()
	var cur := _scan_builds()
	mp.perf("builds.scan", Time.get_ticks_usec() - tb)
	var adds: Array = []
	var removes: Array = []
	for k in cur:
		if not _bkeys.has(k):
			adds.append(cur[k])
	for k in _bkeys:
		if not cur.has(k):
			removes.append(_bkeys[k])
	# a drone taken down and put back at once: what was in its pod lies there now
	if _is_client():
		var drones := _drones_here()
		for k in drones:
			if _bkeys.has(k) and cur.has(k) and _drones_were.has(k) and _drones_were[k] != drones[k]:
				adds.append(cur[k])
				removes.append(_bkeys[k])
	# a line cut in two: the pieces behind the cut stand where they stood and have a new number
	var cut: Array = []
	for k in cur:
		if _bkeys.has(k) and int(cur[k].get("line", 0)) != int(_bkeys[k].get("line", 0)):
			cut.append(cur[k])
	_name_new_lines(adds + cut)
	if _is_client():
		for d in removes:
			var k := _bkey(d)
			_own_built.erase(k)
			if _sync_due:
				_own_news[k] = false
		for d in adds:
			var k := _bkey(d)
			_own_built[k] = 0
			if _sync_due:
				_own_news[k] = true
	_bkeys = cur
	if adds.is_empty() and removes.is_empty() and _is_client():   # a junction set another way: not for the next word
		if _fold_hay >= THIN_HEAP:   # covered and uncovered again: the host's belt has kept all of it
			GameState.hay_total -= _fold_hay
			GameState.hay_returned -= _fold_hay
			_back_was = GameState.hay_returned
			GameState.set("_hay_dirty", true)
		_note_kept()
		var let_out: Array = props_sync.take_let_out(_tees() + _relaid()) if props_sync != null else []
		if (not let_out.is_empty() or _straws_out > 0) and mp.active() and mp.linked():
			mp._rx_event.rpc_id(1, "let_out", {"words": let_out, "straws": _straws_out, "belts": _relaid()})   # (the setting itself goes out after this)
		laid_frames.clear()
		_folded = 0
		_fold_hay = 0.0
		_note_belts()
	elif _straws_out > 0 and _is_client() and mp.active() and mp.linked():   # a junction can have been turned with it
		_note_kept()
		# (what touches a changed piece the host lays anew itself, and bends)
		mp._rx_event.rpc_id(1, "let_out", {"words": [], "straws": _straws_out, "belts": _relaid().filter(func(p: Dictionary) -> bool:
			return not (adds + removes).any(func(d: Dictionary) -> bool: return _touches(p, d)))})
	_straws_out = 0
	if not adds.is_empty() or not removes.is_empty():
		_flushed_at = Time.get_ticks_msec()
		if machines_sync != null:
			machines_sync.note_new(adds)
		mp.trace.note("own builds out: %s added, %s removed" % [_types_of(adds), _types_of(removes)])
		var word := _loads_word(adds, removes)
		mp.send_builds(0, _saying(adds, word if removes.is_empty() else null), _saying(removes, word))
		if _is_client():
			_note_belts()
		_touch_spots(adds + removes)
		if mp.is_host:
			var marks := _marks_of(adds)
			_note_put_up(adds, 1)
			for d in removes:
				_note_taken_down(_bkey(d), d, 1, _stands_again(d, marks), null, removes.size())
		if not adds.is_empty() and not removes.is_empty() and tables_sync != null:
			tables_sync.say_clocks_of(adds)
	if not cut.is_empty():
		var lines := {}
		for d in cut:
			lines[_bkey(d)] = int(d["line"])
		mp._rx_lines.rpc(lines)
	_freeze_soon()


# Guest: what our game has done with the loads of the belts we have just changed: kept on them, let out as items, or
# given back as hay. To the host a belt that was turned round and one that was laid anew look the same, and a load we
# have not seen yet is none of ours.
func _loads_word(adds: Array, removes: Array) -> Variant:
	if not _is_client():
		return null
	if removes.is_empty():   # a bend at the end of a belt that stands makes it shorter
		_note_kept()
		var let_out: Array = props_sync.take_let_out(adds + _relaid()) if props_sync != null else []
		_fold_hay = 0.0
		return [[], let_out, 0] if not let_out.is_empty() else null
	mp.factory_join()
	var ours := {}
	var spots := {}   # asked first: to_dict() of every belt in the yard takes long
	for d in adds:
		ours[_bkey(d)] = true
		spots[_qv(d.get("a", d.get("position")))] = true
	var kept: Array = []
	_note_kept()
	for id in _kept if not adds.is_empty() else {}:
		var p: Variant = instance_from_id(id)
		if not is_instance_valid(p) or not p.is_inside_tree() or _kept[id].is_empty():
			continue
		var n: Node = p
		while n != null and n != builds and not n.has_method("to_dict"):
			n = n.get_parent()
		if n == null or n == builds or not spots.has(_qv(n.a if "a" in n else n.global_position)) or not ours.has(_bkey(n.to_dict())):
			continue
		kept.append_array(_kept[id])
	var word := [kept, props_sync.take_let_out(adds + removes + _relaid()) if props_sync != null else [], _folded, roundi(_fold_hay)]
	_folded = 0
	_fold_hay = 0.0
	return word


# It goes along in the first row.
func _saying(rows: Array, word: Variant) -> Array:
	if word == null or rows.is_empty():
		return rows
	var out := rows.duplicate()
	out[0] = out[0].merged({LOADS_KEY: word})
	return out


# Guest: what lies on a belt that is new, or that starts elsewhere now, noted in the frame it was laid. A moment later
# it has caught what fell off the old one, and that comes to the host as items.
var _kept := {}         # belt instance id -> [[kind, where, needle], ...]
var _belts_said := {}   # belt instance id -> where it started when we last looked
var _kept_due := false

func _note_kept() -> void:
	_kept_due = false
	if mp.world_sync != self:
		return
	if props_sync != null:
		props_sync._watch_belts()   # they catch what has just come off the old ones at once
	if strands_sync != null:
		strands_sync._belts_n = -1
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree() or not p.has_method("_relay_point"):
			continue
		var id: int = p.get_instance_id()
		var start: Vector3 = p._point_at(0.0)
		if _kept.has(id) or (_belts_said.has(id) and start.distance_squared_to(_belts_said[id]) < 0.01):
			continue
		var rows: Array = []
		for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
			rows.append([int(p.run.kind_of(i)), p._relay_point(float(p.run.s_of(i))), int(p.run.needle_of(i)), 0, int(p.run.strands_of(i))])
		_kept[id] = rows


func _note_belts() -> void:
	if belts_sync != null:
		belts_sync.hold_new()
	_kept.clear()
	_belts_said.clear()
	_note_said()
	_drones_were = _drones_here()


func _note_said() -> void:
	for p in BeltPath._live:
		if is_instance_valid(p) and p.is_inside_tree() and not _kept.has(p.get_instance_id()):
			_belts_said[p.get_instance_id()] = p._point_at(0.0)


var _fold_hay := 0.0   # guest: strands given back in the frames our player has changed the yard
var _back_was := 0.0   # what was given back until this frame
# Loose straws in our yard, but for the copies of other players' ones.
func _straws_here() -> int:
	var live := _live()
	return live._active.size() - (strands_sync._ghost.size() if strands_sync != null else 0) if live != null else 0


# Belts the game has laid anew without telling: a line that found no other way is put back as it was, but empty.
func _relaid() -> Array:
	var out: Array = []
	for id in _kept:
		var p: Variant = instance_from_id(id)
		if is_instance_valid(p) and p.is_inside_tree():
			out.append({"a": p._point_at(0.0), "b": p._point_at(p.path_length())})
	return out


# Whether a belt with these ends meets that piece, or is it. A bend takes up to 0.85 m off a belt.
const TOUCH_END_M := 1.2
const TOUCH_M := 4.0

func _touches(belt: Dictionary, d: Dictionary) -> bool:
	var type := str(d.get("type", ""))
	if not (type.contains("conveyor") or type in ["underground_belt", "hay_lift", "hay_stairs"]):
		return false   # a machine at its end: the host leaves that belt alone
	for p: Vector3 in [belt["a"], belt["b"]]:
		if d.get("a") is Vector3 and d.get("b") is Vector3:
			if p.distance_to(Geometry3D.get_closest_point_to_segment(p, d["a"], d["b"])) < TOUCH_END_M:
				return true
		elif d.get("position") is Vector3 and Vector2(p.x - d["position"].x, p.z - d["position"].z).length() < TOUCH_M:
			return true
	return false


# where the junctions stand whose arms can be set
func _tees() -> Array:
	var out: Array = []
	for list in ["splitters", "joiners"]:
		for n in builds.get(list) if builds.get(list) is Array else []:
			if is_instance_valid(n) and n.is_inside_tree() and (n.has_method("set_entry") or n.has_method("set_out")):
				out.append({"position": n.global_position})
	return out


var _straws_out := 0   # guest: single straws our belts let out in those frames
var _straws_were := 0
var _folded := 0   # guest: loads our game has given back as hay since then. Each cut counts from 0 again.


const LOADS_KEY := "mp_loads"

# Whether a removed row comes back in the same change: moved (one of its kind) or made into another kind on its spot.
func _marks_of(adds: Array) -> Dictionary:
	var out := {}
	for d in adds:
		if d is Dictionary:
			out[d.get("type")] = true
			out[_ends_of(d)] = true
	return out


func _ends_of(d: Dictionary) -> String:
	return "@" + "|".join(["position", "a", "b"].map(func(k: String) -> String: return _qv(d.get(k))))


func _stands_again(d: Dictionary, marks: Dictionary) -> bool:
	return marks.has(d.get("type")) or marks.has(_ends_of(d))


# Where somebody has built or taken down a moment ago.
const TOUCHED_MS := 5000
var _touched: Array = []   # [where, msec]

func _touch_spots(rows: Array) -> void:
	var now := Time.get_ticks_msec()
	_touched = _touched.filter(func(e: Array) -> bool: return now - e[1] < TOUCHED_MS)
	for d in rows:
		if d is Dictionary and d.get("position") is Vector3 and _touched.size() < 500:
			_touched.append([d["position"], now])


func touched_lately(at: Vector3) -> bool:
	var now := Time.get_ticks_msec()
	return _touched.any(func(e: Array) -> bool: return now - e[1] < TOUCHED_MS and e[0].distance_to(at) < 0.1)


# Host: two took the same building down at the same moment, and both games gave back what it cost. Or one took it down
# and another set it down elsewhere: then it stands, and was paid back all the same.
const TAKEN_DOWN_MS := 5000
const REFUND_LOOKS := 40   # the exact refund is worked out for no more at once
var _taken_down := {}   # key -> [msec, who changed it, set down elsewhere, what it gives back]

# n: our copy that is about to go, null when it is gone already (or was ours to take)
func _note_taken_down(key: String, d: Dictionary, who: int, moved: bool, n: Node3D, many: int) -> void:
	if str(d.get("type", "")) == "candle":   # it burns down by itself, on every PC
		return
	var now := Time.get_ticks_msec()
	var e: Array = _taken_down.get(key, [])
	if n != null or who == 1:
		if _taken_down.size() > 500:
			for k in _taken_down.keys():
				if now - _taken_down[k][0] > TAKEN_DOWN_MS:
					_taken_down.erase(k)
		_taken_down[key] = [now, [who], moved, _refund_for(key, d, n if many <= REFUND_LOOKS else null, who == 1)]
		return
	if e.is_empty() or now - e[0] > TAKEN_DOWN_MS or who in e[1] or (e[2] and moved):
		return
	e[1].append(who)
	if SaveManager.sandbox_run():
		return
	mp.trace.note("%s taken down twice: one refund goes back" % str(d.get("type", "")))
	var back: Dictionary = e[3]
	GameState.money -= float(back["money"])
	GameState.money_changed.emit(GameState.money)
	if not back["parts"].is_empty():
		take_parts(back["parts"])
	if back["gift"] != "":
		GameState.take_gift(back["gift"])
	for pair in back["needles"]:
		GameState._hold(GameState.type_of(int(pair[0])), -1)


# Host: parts that are here twice go. A guest's own come with its next word on the stock: what is missing until then is
# taken as soon as it is in.
const PARTS_OWED_MS := 5000
var _parts_owed: Array = []   # [kind, how many, msec]

func take_parts(parts: Dictionary) -> void:
	for id in parts:
		var n: int = mini(int(parts[id]), GameState.depot_count(str(id)))
		GameState.depot_take(str(id), n)
		if n < int(parts[id]):
			_parts_owed.append([str(id), int(parts[id]) - n, Time.get_ticks_msec()])


func _take_owed() -> void:
	var owed := _parts_owed
	_parts_owed = []
	for e in owed:
		if Time.get_ticks_msec() - e[2] > PARTS_OWED_MS:
			continue
		var n: int = mini(e[1], GameState.depot_count(e[0]))
		GameState.depot_take(e[0], n)
		if n < e[1]:
			_parts_owed.append([e[0], e[1] - n, e[2]])


# Host: a guest's change of a piece that is not to be, because somebody else had changed it first (or in the very same way).
# The guest has paid what the new pieces cost more than the old ones, or got back what they cost less.
var _taken_back := {}   # key of a piece we did not let stand -> [msec, whose]

func _undo_payment(made: Array, was: Array) -> void:
	if SaveManager.sandbox_run():
		return
	var money := 0.0
	var parts := {}
	for pair in [[made, 1], [was, -1]]:
		for d in pair[0]:
			if not bool(d.get("gift", false)):
				money += float(d.get("paid", 0.0)) * pair[1]
			var bill: Variant = d.get(_parts_key())
			for id in bill if bill is Dictionary else {}:
				parts[id] = int(parts.get(id, 0)) + int(bill[id]) * pair[1]
	mp.trace.note("a change undone, %.2f goes back" % money)
	if money > 0.0:
		_give_back(money)
	elif money < 0.0:
		GameState.money += money
		GameState.money_changed.emit(GameState.money)
	for id in parts:
		if parts[id] > 0:
			GameState.depot_refund({id: parts[id]})
		elif parts[id] < 0:
			take_parts({id: -parts[id]})


# What our player has taken down of late, by its key: [entry of the undo list, which of its rows].
var _undo_rows := {}
var _undo_seen := []

func _undo_row(key: String) -> Array:
	var tool: Variant = player.get("build") if is_instance_valid(player) else null
	var undo: Variant = tool.undo_log() if is_instance_valid(tool) and tool.has_method("undo_log") else null
	var entries: Array = undo._entries if undo is Object and "_entries" in undo else []
	var seen := [Engine.get_process_frames(), entries.size()]
	if seen != _undo_seen:
		_undo_seen = seen
		_undo_rows.clear()
		for j in range(entries.size() - 1, maxi(entries.size() - 6, 0) - 1, -1):
			var rows: Array = entries[j].get("rows", [])
			for i in rows.size():
				if rows[i] is Dictionary:
					_undo_rows.get_or_add(_bkey(rows[i]), [entries[j], i])
	return _undo_rows.get(key, [])


func _refund_for(key: String, d: Dictionary, n: Node3D, ours: bool) -> Dictionary:
	var out := {"money": float(d.get("paid", 0.0)), "parts": {}, "gift": "", "needles": []}
	var clock: Array = tables_sync.clock_row(d["position"]) if tables_sync != null and d.get("position") is Vector3 else []
	if n != null and n.has_meta(&"clock_needles"):
		out["needles"] = n.get_meta(&"clock_needles").duplicate(true)
	elif n == null and not clock.is_empty():
		out["needles"] = clock[2].duplicate(true)
	# (of a belt the game works out the whole line, and belts that go with a machine have rows of their own)
	if n != null and not "line_id" in n and builds.has_method("refund_of") and builds.pieces_going(n, true).size() == 1:
		var r: Dictionary = builds.refund_of(n, true)
		out["money"] = float(r.get("money", 0.0))
		out["parts"] = r.get("parts", {})
		if n.get("gift") == true:
			out["gift"] = str(builds.id_of(n))
		return out
	if d.get(_parts_key()) is Dictionary:
		out["parts"] = d[_parts_key()]
	if bool(d.get("gift", false)):
		out["money"] = 0.0
	# what our player took down is on the game's list for taking it back, with what it gave (but for the socket)
	var row: Array = _undo_row(key) if ours else []
	if row.is_empty():
		return out
	var entry: Dictionary = row[0]
	var costs: Array = entry.get("costs", [])
	if entry["rows"].size() == 1:
		out["money"] = float(entry.get("money", out["money"]))
		out["parts"] = entry.get("parts", {})
		var gifts: Dictionary = entry.get("gifts", {})
		out["gift"] = str(gifts.keys()[0]) if gifts.size() == 1 else ""
	elif not d.has("paid") and row[1] < costs.size():
		out["money"] = float(costs[row[1]])
	if not clock.is_empty() and clock[3] != null:
		out["money"] += float(clock[4])
	return out


# Guest: when the warehouse grows, every game moves what hangs on its walls, and pays back what falls off. The host's
# refund counts, and ours is no change of our player's to tell anybody.
var _shed: Node = null
var _shed_known := false
var _shed_moves := false

func _watch_shed() -> void:
	if not _shed_known:
		_shed_known = true
		for c in world.find_children("*", "Node", true, false):
			if c.get_script() is Script and String(c.get_script().get_global_name()) == "ShedFixtures":
				_shed = c
				break
	if not _is_client() or not is_instance_valid(_shed) or _shed.get("_busy") != true:
		_shed_moves = false
		return
	if not _shed_moves:
		_shed_moves = true
		flush_builds_now()
	_after_shed.call_deferred(GameState.money, GameState.depot_stock.duplicate())


# (the game pays within the step it is done in)
func _after_shed(money: float, stock: Dictionary) -> void:
	if not is_instance_valid(_shed) or _shed.get("_busy") == true:
		return
	_bkeys = _scan_builds()
	_builds_dirty = false
	if GameState.money <= money and GameState.depot_stock == stock:
		return
	var was := _capture_state()
	GameState.money = minf(GameState.money, money)
	GameState.depot_stock = stock
	_emit_state_signals(was)


func on_lines(lines: Dictionary) -> void:
	if builds == null or (_frozen and not mp.is_host):
		return
	for c in builds.conveyors + builds.water_mains:
		if not is_instance_valid(c) or not c.is_inside_tree():
			continue
		var k := _bkey(c.to_dict())
		if lines.has(k):
			c.line_id = int(lines[k])
			if _bkeys.has(k):
				_bkeys[k]["line"] = int(lines[k])
	if builds.has_method("_lines_stale"):
		builds._lines_stale()


# The game takes all pieces with one line number down together, and numbers its lines by counting up:
# two players building at once get the same one. So a new line gets a random number.
func _name_new_lines(adds: Array) -> void:
	var fresh := {}
	for d in adds:
		if int(d.get("line", 0)) != 0:
			fresh[int(d["line"])] = 0
	if fresh.is_empty():
		return
	for k in _bkeys:
		fresh.erase(int(_bkeys[k].get("line", 0)))
	for line in fresh:
		fresh[line] = randi_range(1 << 20, 1 << 30)
	for c in builds.conveyors + builds.water_mains:
		if is_instance_valid(c) and int(fresh.get(c.line_id, 0)) != 0:
			c.line_id = fresh[c.line_id]
	for d in adds:
		if fresh.has(int(d.get("line", 0))):
			d["line"] = fresh[int(d["line"])]


# Do both sides still have the same buildings? The host says what its list adds up to, and a guest
# that stays different asks for the list and puts itself right. Only a few tries per building until
# both match again: a row written a little differently on the other PC would go up and down for ever.
const BUILD_CHECK := 5.0
const BUILD_FIX_STEP := 48
const BUILD_FIX_TRIES := 2
const BUILD_STRAYS := 16       # more extra ones than this with half our yard gone: the host is loading
const BUILD_BACK_OFF := -30    # nothing we may touch: ask again in about five minutes
const BUILD_QUIET_MS := 5000   # what we just built may still be on its way
var _build_check_t := 0.0
var _build_off := 0            # guest: checks in a row that did not match
var _build_fixed := {}
var _build_more := false
var _build_tried: Array = []
var _flushed_at := -100000     # when our last builds went out
var _list_due := false         # guest: asked for the host's list, not here yet
var _asked_at := 0
var _sync_due := true          # guest: the full sync after a load is not here yet
var _own_built := {}           # guest: key -> how often we sent the host again what it lacks of ours
var _own_news := {}            # guest: key -> built (true) or taken down (false) before it came


func _bkeys_total() -> int:
	var total := 0
	for k in _bkeys:
		total += k.hash()
	return total


func on_builds_check(total: int) -> void:
	_scan_now()
	if builds == null or _frozen or _applying_builds or _builds_dirty:
		return
	if total == _bkeys_total():
		_build_off = 0
		_build_fixed.clear()
		_build_tried.clear()
		return
	_build_off += 1
	if _build_off >= 2:
		_build_off = 0
		_ask_for_list()


func _ask_for_list() -> void:
	if _list_due:
		return
	_list_due = true
	_asked_at = Time.get_ticks_msec()
	mp.to_host(&"_rx_builds_list_ask")


# Host. What we built ourselves goes first, the two go down the same channel in order.
func on_builds_list_ask(pid: int) -> void:
	_scan_now()
	flush_builds_now()
	var p: Array = mp.pack(PackedStringArray(_bkeys.keys()))
	mp._rx_builds_list.rpc_id(pid, p[0], p[1])


func on_builds_list(keys: PackedStringArray) -> void:
	_list_due = false
	_scan_now()
	if builds == null or _frozen or _applying_builds or _builds_dirty:
		return
	# the list can be older than what we built since we asked for it
	if _flushed_at >= _asked_at or Time.get_ticks_msec() - _flushed_at < BUILD_QUIET_MS:
		_build_off = 1  # the next check asks again
		return
	var theirs := {}
	for k in keys:
		theirs[k] = true
	var extra: Array = []
	for k in _bkeys:
		if not theirs.has(k) and int(_build_fixed.get(k, 0)) < BUILD_FIX_TRIES:
			extra.append(k)
	var missing: Array = []
	for k in keys:
		if not _bkeys.has(k) and int(_build_fixed.get(k, 0)) < BUILD_FIX_TRIES:
			missing.append(k)
	mp.trace.note("builds differ from the host: %d extra here %s, %d missing here %s" % [extra.size(), str(extra.slice(0, 4)), missing.size(), str(missing.slice(0, 4))])
	if extra.is_empty() and missing.is_empty():
		_build_off = BUILD_BACK_OFF
		return
	if extra.size() > BUILD_STRAYS and extra.size() * 2 > _bkeys.size():
		_build_off = BUILD_BACK_OFF
		return
	var pairs := _same_places(extra, missing)
	if _send_again(extra, pairs):
		return
	var still := _build_tried.filter(func(k: String) -> bool: return theirs.has(k) != _bkeys.has(k))
	var stuck := _build_tried.size() > BUILD_STRAYS and still.size() * 2 > _build_tried.size()
	_build_tried.clear()
	if stuck:
		var same := pairs.filter(func(p: Array) -> bool: return _places_of(p[0]) == _places_of(p[1]))
		for p in same:
			for k in p:
				_build_fixed[k] = BUILD_FIX_TRIES
		mp.trace.note("builds: %d are written differently on the host, left alone" % same.size())
		_build_off = BUILD_BACK_OFF
		return
	var paired := {}
	for p in pairs:
		for k in p:
			paired[k] = true
	var steps: Array = []
	for k in extra + missing:
		if not paired.has(k):
			steps.append([k])
	steps.append_array(pairs)
	for s in steps:
		if _build_tried.size() + s.size() > BUILD_FIX_STEP:
			break
		_build_tried.append_array(s)
	var removes: Array = []
	var wants := PackedStringArray()
	for k in _build_tried:
		_build_fixed[k] = int(_build_fixed.get(k, 0)) + 1
		if _bkeys.has(k):
			removes.append(_bkeys[k])
		else:
			wants.append(k)
	if not removes.is_empty():
		if tables_sync != null:
			tables_sync.send_changes()
		on_builds([], removes, true)
	_build_more = extra.size() + missing.size() > _build_tried.size()
	if not wants.is_empty():
		mp._rx_builds_want.rpc_id(1, wants)
	if tables_sync != null:
		tables_sync.take_from_host()
	if wants.is_empty():
		_ask_for_more()


# What we built and the host lost goes there again before anything of it is taken down here.
func _send_again(extra: Array, pairs: Array) -> bool:
	var written := {}
	for p in pairs:
		written[p[0]] = true
	var rows: Array = []
	for k in extra:
		if int(_own_built.get(k, BUILD_FIX_TRIES)) < BUILD_FIX_TRIES and not written.has(k):
			_own_built[k] += 1
			rows.append(_bkeys[k])
	if rows.is_empty():
		return false
	mp.trace.note("builds: %d of ours are not on the host, sent again" % rows.size())
	if mp.linked():
		mp.send_builds(1, rows, [])
	return true


func _ask_for_more() -> void:
	if _build_more:
		_build_more = false
		_ask_for_list()


# One building that the two lists write differently: extra here and missing here at the same place.
# Both go in one step, or the yard is taken down before the first one comes back.
func _same_places(extra: Array, missing: Array) -> Array:
	var place := func(k: String) -> String: return "|".join([k.get_slice("|", 0)] + _places_of(k))
	var here := {}
	for k in extra:
		here.get_or_add(place.call(k), []).append(k)
	var out: Array = []
	for k in missing:
		var at: Array = here.get(place.call(k), [])
		if not at.is_empty():
			out.append([at.pop_back(), k])
	return out


func _places_of(k: String) -> Array:
	return Array(k.split("|")).filter(func(s: String) -> bool: return s.count(",") == 2 and not s.contains("="))


# Host: only this guest lacks these.
func on_builds_want(pid: int, keys: PackedStringArray) -> void:
	_scan_now()
	var adds: Array = []
	for k in keys:
		if _bkeys.has(k):
			adds.append(_bkeys[k])
	if not adds.is_empty():
		mp.send_builds(pid, adds, [])


# putting_right: our list is made the same as the host's, nobody took anything down.
# from_net: straight from the network, where several can come in one frame.
func on_builds(adds: Array, removes: Array, putting_right := false, from_net := false, from := 0) -> void:
	# a host that waits with a new pile still takes them: they are paid for already
	if builds == null or (_frozen and not mp.is_host):
		return
	while _applying_builds:
		await get_tree().process_frame
	_applying_builds = true
	await _wait_builds_settled()
	_applying_builds = false
	# "changed" since a change that is not read yet: that was the game, our player cannot build in between
	if _scan_due and _builds_dirty:
		_scan_now()
		_builds_dirty = false
	# anything we built locally goes out first so the rescan below can't swallow it
	if _builds_dirty:
		_flush_builds()
	var said: Variant = null   # what their game did with the loads
	var coming := {}
	var kinds := {}
	for a in adds:
		if a is Dictionary:
			if from_net:
				a.erase("claw")   # an arm's load is the host's: it has fallen out there
				if a.has(LOADS_KEY):
					said = a[LOADS_KEY]
					a.erase(LOADS_KEY)
			coming[_spot_of(a)] = true
			kinds[a.get("type")] = true
	var marks := _marks_of(adds)
	_touch_spots(adds + removes)
	var fought := {}   # host: kinds of which somebody else has just moved or cut the very same piece: theirs stands
	var alone := {}
	var clashed: Array = []   # the rows they started from
	var rows: Array = []
	var leaving := {}
	var gone: Array = []
	var again: Array = []
	var moved: Array = []
	# each search walks the whole yard: for more than a few they look in its cells
	var cells: Variant = _yard_cells() if removes.size() > 3 else null
	for d in removes:
		if not (d is Dictionary):
			continue
		if from_net and d.has(LOADS_KEY):
			said = d[LOADS_KEY]
			d.erase(LOADS_KEY)
		var key := _bkey(d)
		leaving[key] = true
		_own_built.erase(key)
		var n := _find_building(d, rows, cells)
		if mp.is_host and from > 1:
			var again_there := _stands_again(d, marks)
			var e: Array = _taken_down.get(key, [])
			var late: Array = _taken_back.get(key, [])
			# it goes on from a piece we have just taken back, and has not heard of that yet
			var chased: bool = n == null and not late.is_empty() and late[1] == from and Time.get_ticks_msec() - late[0] < TAKEN_DOWN_MS
			if chased or (n == null and again_there and not e.is_empty() and Time.get_ticks_msec() - e[0] < TAKEN_DOWN_MS \
			and e[2] and not from in e[1]):
				clashed.append(d)
				_taken_back.erase(key)
				if not e.is_empty():
					e[1].append(from)
				if kinds.has(d.get("type")) and not d.has("line"):
					fought[d.get("type")] = true
			elif n != null:
				alone[d.get("type")] = true
			if not chased:
				_note_taken_down(key, d, from, again_there, n, removes.size())
		if n != null and not gone.has(n):
			gone.append(n)
			# our player may have made the same change already: then its row is the new one
			leaving[_bkey(n.to_dict())] = true
			if coming.has(_spot_of(d)):
				again.append(n)
			if kinds.has(d.get("type")):
				moved.append(n)
	# also where somebody else has just covered the same belt, or taken it down
	var came: Array = adds.filter(func(d: Variant) -> bool: return d is Dictionary)
	var covers: bool = mp.is_host and from > 1 and removes.any(func(d: Variant) -> bool: return d is Dictionary and came.any(_row_covers.bind(d)))
	var stand: Array = adds.filter(func(d: Variant) -> bool: return d is Dictionary and not leaving.has(_bkey(d)) and _bkeys.has(_bkey(d)))
	adds = adds.filter(func(d: Variant) -> bool: return d is Dictionary and (leaving.has(_bkey(d)) or not _bkeys.has(_bkey(d))))
	# or there would be two machines for one, and two decks in each other
	var second: Array = adds.filter(func(d: Dictionary) -> bool: return fought.has(d.get("type")) and not alone.has(d.get("type")))
	if not second.is_empty():
		mp.trace.note("moved or cut by two at once, the second is taken back: %s" % _types_of(second))
		adds = adds.filter(func(d: Dictionary) -> bool: return not second.has(d))
		mp.send_builds(0, [], second)
		for d in second:
			_taken_back[_bkey(d)] = [Time.get_ticks_msec(), from]
	if not clashed.is_empty():
		if adds.is_empty():
			_undo_payment(second + stand, clashed)
		elif not second.is_empty():
			_undo_payment(second, clashed.filter(func(d: Dictionary) -> bool: return fought.has(d.get("type")) and not alone.has(d.get("type"))))
	elif mp.is_host and from > 1:
		_pay_back_twins(stand, from)
	if adds.is_empty() and removes.is_empty():
		if mp.is_host and from > 1 and said is Array and said.size() >= 3 and said[1] is Array:
			_give_up_for(said[1])
		_ask_for_more()
		return
	if mp.is_host and from > 1:
		_note_put_up(adds, from)
	var tables: Node = tables_sync if tables_sync != null \
		and not gone.is_empty() and not adds.is_empty() else null
	var kept := {}
	if tables != null:
		# set down elsewhere, by somebody who cannot know of the needle our player has just put in
		for n in gone:
			if not again.has(n) and n.has_meta(&"clock_needles"):
				n.set_meta(&"clock_needles", tables.bank_unsaid(n, n.get_meta(&"clock_needles")))
		tables.send_changes()
		kept = tables.before_rebuild(gone, again)
	_applying_builds = true
	mp.trace.note("builds begin: %s added, %s removed" % [_types_of(adds), _types_of(removes)])
	_mover_yield(adds, removes)
	var tb := Time.get_ticks_usec()
	# removed and new pieces in one sweep, or the game works out all the yard's belt joints again
	var sweep: bool = builds.has_method("begin_sweep") and builds.has_method("end_sweep") \
		and (not gone.is_empty() or builds.has_method("add_rows"))
	var adds_too: bool = not adds.is_empty() and builds.has_method("add_rows")
	if sweep:
		if builds.has_method("_jx_arm"):
			builds._jx_arm()
		builds.begin_sweep()
	if mp.is_host and from > 1:
		_fill_moved(moved, adds)
	# host: what their game has let out. What ours lets out besides is not known there, and stays
	var theirs: Variant = null
	var covered: Array = []
	var loads: Array = []   # host: what lies on the belts a guest has changed
	_fold_sum = 0
	var belts_were := {}
	if mp.is_host and from > 1:
		theirs = said[1].duplicate() if said is Array and said.size() >= 3 and said[1] is Array else []
		covered = gone.filter(_covers.bind(adds))
		if not covered.is_empty():   # what lay in its bends has gone back into the pile as well
			loads.append_array(_empty_bends(covered))
	# what stands on a deck goes before the deck, or the game refuses that
	gone = gone.filter(func(n: Node) -> bool: return not (n is Platform or n is Roof)) + gone.filter(func(n: Node) -> bool: return n is Platform or n is Roof)
	var gates := _gates_beside(gone)
	if theirs is Array:
		var pods: Array = gone.filter(func(n: Node) -> bool: return n.get("_stowed") is Array)
		var rows_of := _pod_rows(pods, adds)
		for n in pods:
			_match_pod(n, theirs, rows_of.get(n))
	for n in gone:
		if is_instance_valid(n) and not n.is_queued_for_deletion():
			if mp.is_host and from > 1 and said is Array and said.size() >= 3:
				if belts_were.is_empty():
					mp.factory_join()
					for p in BeltPath._live:
						belts_were[p] = true
				for p in _belts_in(n):
					loads.append_array(_fold(p._relay_take()) if _covers(n, adds) else p._relay_take())
			var pod: bool = theirs is Array and n.get("_stowed") is Array and not n._stowed.is_empty()
			_demolish(n, putting_right or moved.has(n), null if _covers(n, adds) else theirs, not "_carried" in n and not pod, pod)
	if sweep and not adds_too:
		_without_spill(builds.end_sweep, false, theirs)   # it takes the bends down as well
	elif sweep:
		_string_orphans()
	mp.perf("builds.remove", Time.get_ticks_usec() - tb)
	if not adds.is_empty():
		await _add_buildings(adds)
	if sweep and adds_too:
		tb = Time.get_ticks_usec()
		_without_spill(builds.end_sweep, false, theirs)
		mp.perf("builds.joints", Time.get_ticks_usec() - tb)
	var stood := {}
	if _is_client():
		_note_said()   # what our player lays while we wait is ours
	if not _builds_settled():
		stood = _standing()
		await _wait_builds_settled()
	if tables != null:
		tables.after_rebuild(kept)
	for d in gates:
		if not builds.belt_gates.any(func(g: Variant) -> bool: return is_instance_valid(g) and _bkey(g.to_dict()) == _bkey(d)):
			_add_gate(d)
	if not loads.is_empty():
		_lay_loads(loads, belts_were, [said[0], theirs, said[2], said[3] if said.size() > 3 else -1])
	if theirs is Array:
		_give_up_for(theirs)
		_even_fold(covers, came, said)
	if from_net and stood.is_empty():
		for k in leaving:
			_bkeys.erase(k)
		for d in adds:
			_bkeys[_bkey(d)] = d
		if not _scan_due:
			_scan_due = true
			_scan_now.call_deferred()
	else:
		_scan_due = true
		_scan_now()
	if stood.is_empty():
		_builds_dirty = false
	elif _builds_dirty:
		_leave_out_own(stood)
	if boards_sync != null:
		boards_sync.note_places()
	_applying_builds = false
	mp.trace.note("builds end")
	if _load_held != 0 and _builds_dirty:   # built and paid for just before (hold_for_load)
		_flush_builds()
	if _is_client():
		if _builds_dirty:   # our player has changed some meanwhile: what those have kept is still to be said
			if belts_sync != null:
				belts_sync.hold_new()
			var drones := _drones_here()
			for d in came:   # and these were not our player
				if drones.has(_bkey(d)):
					_drones_were[_bkey(d)] = drones[_bkey(d)]
		else:
			_note_belts()
	_freeze_soon()
	if _is_client():
		_ask_for_more()


func _belts_in(n: Node) -> Array:
	var out: Array = [n] if n is BeltPath else n.find_children("*", "Node3D", true, false).filter(func(c: Node) -> bool: return c is BeltPath)
	return out.filter(func(p: Node) -> bool: return p.has_method("_relay_take"))


# A belt that is only covered or uncovered: the game gives all its loads back.
func _covers(n: Node, adds: Array) -> bool:
	return n is BeltPath and n.has_method("to_dict") and adds.any(_row_covers.bind(n.to_dict()))


func _row_covers(a: Dictionary, d: Dictionary) -> bool:
	const BOTH := ["conveyor", "enclosed_conveyor"]
	return BOTH.has(d.get("type")) and BOTH.has(a.get("type")) and a["type"] != d["type"] and _qv(a.get("a")) == _qv(d.get("a")) and _qv(a.get("b")) == _qv(d.get("b"))


# What theirs let out of a drone's pod lies in a ring around the pad, and is none of the loads of a belt.
const POD_RING := 1.75

func _same_in_pod(a: Variant, b: Variant) -> bool:
	return a is Dictionary and b is Dictionary and a.get("id") == b.get("id") and _pod_needle(a) == _pod_needle(b)


# Which new row is which old drone, where several are moved at once: the one with the most of its load.
func _pod_rows(pods: Array, adds: Array) -> Dictionary:
	var out := {}
	var pairs: Array = []
	for n in pods:
		var type: Variant = n.to_dict().get("type")
		for i in adds.size():
			if adds[i].get("type") == type:
				var load: Array = adds[i].get("stowed", [])
				var same := load.filter(func(r: Variant) -> bool: return n._stowed.any(_same_in_pod.bind(r))).size()
				pairs.append([2 * same - load.size() - n._stowed.size(), n, i])
	pairs.sort_custom(func(a: Array, b: Array) -> bool: return a[0] > b[0])
	var used := {}
	for p in pairs:
		if not out.has(p[1]) and not used.has(p[2]):
			out[p[1]] = adds[p[2]]
			used[p[2]] = true
	return out


func _match_pod(drone: Node3D, theirs: Array, row: Variant) -> void:
	if row is Dictionary and row.get("stowed") is Array:   # moved: it has its load with it, but only what is still in ours
		var d: Dictionary = row
		var type := str(d["type"])
		var still: Array = []
		for r in d["stowed"]:
			var at: int = drone._stowed.find_custom(_same_in_pod.bind(r))
			if at >= 0:
				still.append(r)
				drone._stowed.remove_at(at)
			elif type == "depot_drone" and r is Dictionary and r.has("id"):
				take_parts({str(r["id"]): 1})   # delivered here already
		d["stowed"] = still
		if type == "depot_drone":   # the game puts it into the stock, and theirs has done that
			d.erase("stowed")
			for r in drone._stowed:
				if r.has("id"):
					GameState.depot_give({str(r["id"]): 1})
			drone._stowed.clear()
	for rec in drone._stowed.duplicate():
		if not rec.has("id"):
			var idx := int(rec.get("needle", -1))
			if _needle_bodies().has(idx) or _holder.has(idx):
				drone._stowed.erase(rec)
			continue
		var state: Dictionary = rec.get("state", {})
		var kind: int = props_sync._kind_of_item(String(rec["id"]), state)
		if kind < 0:   # they send no word of these
			drone._stowed.erase(rec)
			continue
		var best: Variant = null
		var best_off := 0.5
		for w in theirs:
			if _is_load_word(w) and w[0] == kind and w[2] == int(state.get("needle", -1)):
				var off := absf(Vector2(w[1].x - drone.global_position.x, w[1].z - drone.global_position.z).length() - POD_RING)
				if off < best_off:
					best_off = off
					best = w
		if best != null:
			theirs.erase(best)
			drone._stowed.erase(rec)


static func _pod_needle(rec: Dictionary) -> int:
	return int(rec["needle"]) if rec.has("needle") else int(rec.get("state", {}).get("needle", -1))


static func _covered(n: Node) -> bool:
	return String((n.get_script() as Script).get_global_name()).begins_with("Enclosed")


func _empty_bends(lines: Array) -> Array:
	var left: Array = []
	mp.factory_join()
	for c in builds.corners:
		if not is_instance_valid(c) or not c.is_inside_tree() or not c.has_method("_relay_take"):
			continue
		var at: Vector3 = c.apex   # (one between a covered and an open belt is open)
		if lines.any(func(n: Node) -> bool: return _covered(n) == _covered(c) and (at.distance_to(n.a) < 0.2 or at.distance_to(n.b) < 0.2)):
			left.append_array(_fold(c._relay_take()))
	return left


var _fold_sum := 0   # host: strands on the belts and bends a guest has covered

func _fold(loads: Array) -> Array:
	var left := _not_folded(loads)
	for e in loads:
		if not left.has(e):
			_fold_sum += int(e["rec"].get("strands", 0))
	return left


# Their game has given back what their copy showed. What has rolled on or off here since is put right.
func _even_fold(covers: bool, adds: Array, said: Variant) -> void:
	if not said is Array or said.size() < 4 or not said[3] is int or not (covers or int(said[2]) > 0) or adds.is_empty() \
	or not adds.all(func(d: Dictionary) -> bool: return str(d.get("type", "")).ends_with("conveyor")):
		return
	var more: int = _fold_sum - said[3]
	if more == 0:
		return
	mp.trace.note("covered here with %d strands on it, there with %d" % [_fold_sum, said[3]])
	GameState.hay_total += more
	GameState.hay_returned = maxf(0.0, GameState.hay_returned + more)
	GameState.set("_hay_dirty", true)


# The game folds no needle and no metal: a belt with that on it cannot be covered. It has come on here since.
func _not_folded(loads: Array) -> Array:
	return loads.filter(func(e: Dictionary) -> bool: return int(e["rec"].get("needle", -1)) >= 0 or int(e["rec"].get("strands", 0)) <= 0)


# Host: for every load a guest's game has let out one of ours goes. Where there is none, theirs was only on their copy.
func _give_up_for(words: Array) -> void:
	mp.factory_join()
	for w in words:
		if not _is_load_word(w) or w[0] < 0:
			continue
		var strands: int = w[4] if w.size() > 4 and w[4] is int else -1
		if props_sync.take_fallen(w[0], w[1], w[2], strands) or _take_ahead(w[0], w[1], w[2], strands):
			continue
		var id: int = w[3] if w.size() > 3 and w[3] is int else 0
		if w[2] < 0 or _has_needle(w[2], id):
			props_sync.drop_let_out(id)


# A heap is only taken for one of about its size, or the difference would be gone or made out of nothing.
static func same_heap(a: int, b: int) -> bool:
	return a < 0 or b < 0 or absi(a - b) <= 5 + maxi(a, b) / 5


# Host: what a guest's game let out as they set a junction another way. The setting comes right after it.
func on_let_out(from: int, words: Array, straws: int, belts: Array) -> void:
	var before: Variant = _tee_out.get(from)
	if before != null:   # no setting has come after that one
		_give_up_for(before[0])
		_take_thin(before[1], before[3])
	var word := [words, straws, Time.get_ticks_msec(), belts]
	_tee_out[from] = word
	# no setting follows where the game has put back a belt as it was, or ours is set that way already
	await get_tree().create_timer(TEE_WAIT_S).timeout
	while _frozen and is_inside_tree():
		await get_tree().process_frame
	if is_same(_tee_out.get(from), word):
		_tee_out.erase(from)
		if props_sync != null:
			_give_up_for(words)
			_take_thin(straws, belts)


# Host: thin loose hay a guest's game has let fall as single straws from a belt that is here as it was. belts: [{a, b}, ...]
func _take_thin(straws: int, belts: Array) -> void:
	if straws <= 0 or belts.is_empty():
		return
	mp.factory_join()
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree() or p.get("records_props") == false:
			continue
		var a: Vector3 = p._point_at(0.0)
		var b: Vector3 = p._point_at(p.path_length())
		if not belts.any(func(d: Variant) -> bool: return d is Dictionary and d.get("a") is Vector3 and d.get("b") is Vector3 and a.distance_to(d["a"]) < 0.1 and b.distance_to(d["b"]) < 0.1):
			continue
		for i in range(int(p.run.first()) + int(p.run.count()) - 1, int(p.run.first()) - 1, -1):
			var n := int(p.run.strands_of(i))
			if int(p.run.kind_of(i)) == BeltRun.Kind.TUFT and int(p.run.needle_of(i)) < 0 and n < THIN_HEAP and n <= straws:
				straws -= n
				p.take_record_at(i)


const TEE_MS := 1000
const TEE_WAIT_S := 0.5
var _tee_out := {}   # guest: [words, straws, msec]

func set_junction(what: Callable, from: int) -> void:
	var out: Array = _tee_out.get(from, [[], 0, -TEE_MS, []])
	_tee_out.erase(from)
	if Time.get_ticks_msec() - out[2] >= TEE_MS:
		out = [[], 0]
	var words: Array = out[0].duplicate()
	_without_spill(what, false, words, false, out[1])
	_give_up_for(words)


func _has_needle(idx: int, but: int) -> bool:
	if _holder.has(idx) or _held_needles().has(idx) or _in_a_socket(idx):
		return true
	var save: Variant = SaveManager
	if save.has_method("needles_held_in_row") and builds.every_placed().any(func(n: Variant) -> bool:
		return is_instance_valid(n) and n.has_method("to_dict") and save.needles_held_in_row(n.to_dict()).has(idx)):
		return true
	return _needle_bodies().has(idx) or props_sync.has_needle(idx, but) or BeltPath._live.any(func(p: Variant) -> bool:
		return is_instance_valid(p) and p.is_inside_tree() and range(int(p.run.first()), int(p.run.first()) + int(p.run.count())).any(func(i: int) -> bool: return int(p.run.needle_of(i)) == idx))


# Host: who has put up what a moment ago. Two who build the very same piece both pay, and there is only one.
var _put_up := {}   # key -> [msec, whose]

func _note_put_up(adds: Array, who: int) -> void:
	var now := Time.get_ticks_msec()
	if _put_up.size() > 500:
		for k in _put_up.keys():
			if now - _put_up[k][0] > TAKEN_DOWN_MS:
				_put_up.erase(k)
	for d in adds:
		_put_up[_bkey(d)] = [now, [who]]


# Host: a guest has put up a free building that somebody else had just used: it is paid for.
# the kinds that get dearer the more there are
const CROWDED := ["scanners", "compressors", "pulpers", "papers", "briquette_presses", "wrappers", "silos", "pelletizers", "generators",
	"boreholes", "tube_launchers", "piston_rakes", "hay_drones", "robotic_arms"]

# What the game gives away: where it stands, and who knows its price (a free one says 0). "": its own build_cost().
const GIFTS := {"compressor": ["compressors", "compressor_price"], "depot": ["wrappers", "depot_price"], "rake": ["piston_rakes", "rake_price"],
	"depot_drone": ["hay_drones", "depot_drone_price"], "pole": ["power_poles", ""], "cabinet": ["cabinets", ""]}

var _gifts_owed := {}   # host: guest and kind -> how many it has used that were gone

func _note_gifts(who: int, dict: Dictionary, delta: Dictionary) -> void:
	for id in delta:
		var key := "%d %s" % [who, id]
		var owed := int(_gifts_owed.get(key, 0))
		if int(delta[id]) > 0 and owed > 0:   # it has taken that one down again: it never was one
			var off := mini(owed, int(delta[id]))
			delta[id] -= off
			_gifts_owed[key] = owed - off
		var short := -(int(dict.get(id, 0)) + int(delta[id]))
		if short > 0 and GIFTS.has(id) and not SaveManager.sandbox_run():
			_gifts_owed[key] = owed + short
			if owed == 0:
				_charge_gift(who, str(id), key)


func _charge_gift(who: int, id: String, key: String) -> void:
	var stood := 0
	for i in 10:   # its row can still be on the way
		await get_tree().create_timer(0.4).timeout
		var since := Time.get_ticks_msec()
		while _frozen and is_inside_tree():
			await get_tree().process_frame
		stood += Time.get_ticks_msec() - since
		if int(_gifts_owed.get(key, 0)) <= 0 or not builds.get(GIFTS[id][0]) is Array:
			break
		_gifts_owed[key] = _charge_gifts(who, id, _gifts_owed[key], stood)
	_gifts_owed.erase(key)


# How many are still to be found.
func _charge_gifts(who: int, id: String, n: int, stood := 0) -> int:
	for b in builds.get(GIFTS[id][0]).duplicate():
		if n <= 0:
			break
		if not is_instance_valid(b) or b.get("gift") != true:
			continue
		var put: Array = _put_up.get(_bkey(b.to_dict()), [])
		if put.is_empty() or put[1][0] != who or Time.get_ticks_msec() - put[0] > TAKEN_DOWN_MS + stood:
			continue
		n -= 1
		# (as before it stood: a free one does not count for the next one's price, but every depot does)
		var price := 0.0
		if id == "depot" and builds.has_method("depot_price_at") and builds.has_method("depot_count"):
			price = builds.depot_price_at(maxi(0, builds.depot_count() - 1))
		elif builds.has_method(GIFTS[id][1]):
			price = builds.call(GIFTS[id][1])
		b.gift = false
		if GIFTS[id][1] == "":
			price = b.build_cost()
		if "paid_cost" in b:
			b.paid_cost = price
		var catalog: Variant = mp._game_class("BuildCatalog")
		var bill: Variant = catalog.parts_of(id) if catalog is Script and builds.has_method("set_paid_parts") \
			and catalog.get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "parts_of") else null
		if bill is Dictionary and not bill.is_empty():
			take_parts(bill)
			builds.set_paid_parts(b, bill)
		mp.trace.note("%s was free for one only: %.2f to pay" % [id, price])
		GameState.money -= price
		GameState.money_changed.emit(GameState.money)
	return n


func _pay_back_twins(stand: Array, who: int) -> void:
	var twice: Array = []
	for d in stand:
		var e: Array = _put_up.get(_bkey(d), [])
		if not e.is_empty() and not who in e[1] and Time.get_ticks_msec() - e[0] < TAKEN_DOWN_MS:
			e[1].append(who)
			twice.append(d)
	if not twice.is_empty():
		mp.trace.note("built by two at once, the second is paid back: %s" % _types_of(twice))
		# the row of some kinds does not say what it cost
		_undo_payment(twice.map(func(d: Dictionary) -> Dictionary:
			var n: Node3D = _find_building(d) if not d.has("paid") else null
			return d.merged({"paid": float(n.build_cost())}) if n != null and n.has_method("build_cost") else d), [])


# Gates of the belts next to those that go. The game takes every gate down that touches one, but theirs stay.
func _gates_beside(gone: Array) -> Array:
	var out: Array = []
	if not builds.has_method("gates_on") or not "belt_gates" in builds:
		return out
	for n in gone:
		if not n is Conveyor:
			continue
		for g in builds.gates_on(n):
			var home: Variant = g.get("conveyor")
			if is_instance_valid(home) and not gone.has(home) and not gone.has(g):
				out.append(g.to_dict())
	return out


# said: see _loads_word.
func _lay_loads(loads: Array, belts_were: Dictionary, said: Array) -> void:
	mp.factory_join()
	var stay: Array = []
	for w in said[0] if said[0] is Array else []:
		var e: Variant = _load_like(loads, w)
		if e != null:
			e["at"] = w[1]
			stay.append(e)
	var out := 0
	for w in said[1].duplicate():
		if _load_like(loads, w) != null:
			said[1].erase(w)
			out += 1
	var fresh: Array = BeltPath._live.filter(func(p: Variant) -> bool: return is_instance_valid(p) and p.is_inside_tree() and not belts_were.has(p) and p.get("records_props") != false)
	# given back: what has no belt under it any more, then what lies nearest to an end
	loads.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return _room_for(a, fresh)[1] < _room_for(b, fresh)[1])
	# (as many as there, and of about the same size)
	var back := 0
	var most: int = said[2] if said[2] is int else 0
	var hay: int = said[3] if said.size() > 3 and said[3] is int else -1
	while back < most:
		var could: Array = loads.filter(func(e: Dictionary) -> bool: return _not_folded([e]).is_empty())
		if could.is_empty():
			break
		var each := maxi(hay - _fold_sum, 0) / (most - back) if hay >= 0 else -1
		var like: Array = could.filter(func(e: Dictionary) -> bool: return same_heap(each, int(e["rec"].get("strands", 0))))
		var e: Dictionary = like[0] if not like.is_empty() else could[0]
		loads.erase(e)
		_fold_sum += int(e["rec"].get("strands", 0))
		back += 1
	# Thin loose hay comes out as single straws there, also what has grown to a small heap here since. That is so where
	# nothing has stayed on their belts, or no belt is under it.
	loads = loads.filter(func(e: Dictionary) -> bool:
		var thin: bool = int(e["rec"]["kind"]) == BeltRun.Kind.TUFT and int(e["rec"].get("strands", 0)) < THIN_HEAP and int(e["rec"].get("needle", -1)) < 0
		return not thin or (not stay.is_empty() and _room_for(e, fresh)[0] != null))
	var laid := {}
	var n := 0
	var any: Array = BeltPath._live.filter(func(p: Variant) -> bool: return is_instance_valid(p) and p.is_inside_tree() and not p.is_queued_for_deletion() and p.has_method("_relay_spill"))
	for e in stay + loads:
		var p: Variant = _room_for(e, fresh)[0]
		if p != null:
			laid.get_or_add(p, []).append(e)
			n += 1
		elif not any.is_empty() and not _is_loose(e["rec"]):
			any[0]._relay_spill(e)
		elif props_sync != null:
			props_sync.spill_hay(e["at"], int(e["rec"].get("strands", 0)))
	for p in laid:
		p._relay_put_back(laid[p])
	mp.trace.note("loads of changed belts: %d kept, %d let out, %d given back, %d they had not seen; %d on belts again" % [stay.size(), out, back, loads.size(), n])


const END_SLACK := 0.05   # BeltPath.RELAY_END_SLACK

# [the belt under it, how far it is from that one's nearer end]
func _room_for(e: Dictionary, belts: Array) -> Array:
	for p in belts:
		var s: float = p._relay_s(e["at"])
		if not is_nan(s) and s >= -END_SLACK and s <= p.path_length() + END_SLACK:
			return [p, maxf(minf(s, p.path_length() - s), 0.0)]
	return [null, -1.0]


# Straw by the stalk: the game lays that out along the belt it was on.
static func _is_loose(rec: Dictionary) -> bool:
	return rec.get("state") is Dictionary and rec["state"].has("stalks")


# Takes the nearest load of that kind off the list, one of about the same size if there is one. w: [kind, where, needle,
# id, strands]. A needle in it is never taken for another.
func _load_like(loads: Array, w: Variant, words: Array = []) -> Variant:
	if not _is_load_word(w):
		return null
	var best: Variant = null
	var best_d := 2.0 * LOAD_NEAR_M
	var strands: int = w[4] if w.size() > 4 else -1
	for e in loads:
		var d: float = e["at"].distance_to(w[1])
		if int(e["rec"]["kind"]) != w[0] or int(e["rec"].get("needle", -1)) != w[2] or d >= LOAD_NEAR_M:
			continue
		if not same_heap(strands, int(e["rec"].get("strands", -1))):
			d += LOAD_NEAR_M
		if d < best_d:
			best_d = d
			best = e
	if best != null:
		loads.erase(best)
		words.erase(best.get("word"))
	return best


const THIN_HEAP := 20      # strands, twice what the game makes a heap of
# Host: a load a guest's game has let out that has gone on to a belt that stays, here: a guest sees them a little late.
func _take_ahead(kind: int, at: Vector3, needle: int, strands := -1) -> bool:
	var best: Node = null
	var row := -1
	var best_d := AHEAD_M
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree() or int(p.run.count()) == 0 or p.get("records_props") == false:
			continue
		if p._point_at(clampf(p._nearest(at)["s"], 0.0, p.path_length())).distance_to(at) > AHEAD_M:
			continue
		for i in range(int(p.run.first()), int(p.run.first()) + int(p.run.count())):
			var d: float = p._point_at(float(p.run.s_of(i))).distance_to(at)
			if d < best_d and int(p.run.kind_of(i)) == kind and int(p.run.needle_of(i)) == needle and same_heap(strands, int(p.run.strands_of(i))):
				best_d = d
				best = p
				row = i
	if best != null:
		best.take_record_at(row)
		mp.trace.note("a load of a guest's belt had gone on here: taken off, %.1f m further" % best_d)
	return best != null


const AHEAD_M := 2.5
const LOAD_NEAR_M := 6.0   # a cut moves the first load behind it to the new end, and a guest sees all a little late

# Host: what is in a machine a guest has moved, where their copy cannot know it (the bales waiting in a launcher).
const ONLY_OURS := ["queue", "cannon_queue", "scrap", "blocks", "jam", "riders"]

func _fill_moved(moved: Array, adds: Array) -> void:
	var left := adds.duplicate()
	for n in moved:
		if not n is Node3D or n is BeltPath or not n.has_method("to_dict"):
			continue
		var d: Dictionary = n.to_dict()
		if not ONLY_OURS.any(func(k: String) -> bool: return d.has(k)):
			continue
		var to: Array = left.filter(func(a: Dictionary) -> bool: return a.get("type") == d.get("type") and a.get("position") is Vector3)
		if to.is_empty():
			continue
		# several at once keep their places to each other
		var kin: Array = moved.filter(func(m: Node) -> bool: return m.get_script() == n.get_script())
		var way := Vector3.ZERO
		if kin.size() == to.size():
			for m in kin:
				way -= m.global_position / kin.size()
			for a in to:
				way += a["position"] / to.size()
		var spot: Vector3 = n.global_position + way
		to.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return a["position"].distance_squared_to(spot) < b["position"].distance_squared_to(spot))
		left.erase(to[0])
		for k in ONLY_OURS:
			if d.has(k):
				to[0][k] = d[k]
			else:
				to[0].erase(k)


# those come out as single straws there
func _is_thin(it: Node3D) -> bool:
	return it is HayTuft and int(it.strands) < THIN_HEAP and int(it.needle_index) < 0


func _is_theirs(it: Node3D, theirs: Array, thin := true) -> bool:
	var kind: int = props_sync._kind_of_item(String(it.item_id), it.to_state())
	var words: Array = theirs.filter(_is_load_word).map(func(w: Array) -> Dictionary: return {"rec": {"kind": w[0], "needle": w[2], "strands": w[4] if w.size() > 4 else -1}, "at": w[1], "word": w})
	var theirs_too: bool = _load_like(words, [kind, it.global_position if it.is_inside_tree() else it.position, int(it.needle_index), 0, props_sync._strands_in(it)], theirs) != null
	return theirs_too or (thin and _is_thin(it))


static func _is_load_word(w: Variant) -> bool:
	return w is Array and w.size() >= 3 and w[0] is int and w[1] is Vector3 and w[2] is int


# What our own copy lets out as it goes, items and single straws, is not kept: whoever made the change has let it out
# already. claw: but for the last item. theirs: what they have let out, when only that is to go (all: the rest as well).
# most: so many single straws, those they have let out themselves.
func _without_spill(what: Callable, claw := false, theirs: Variant = null, all := false, most := -1) -> void:
	var ps := props_sync
	if ps == null or ps.props == null:
		what.call()
		return
	var live: Variant = ps.props.live
	var had: Array = ps.props.items.duplicate()
	var straws := {}
	if live != null:   # thin loose hay comes off a belt as single straws
		for b in live._active:
			straws[b] = true
	var was: bool = ps._busy
	ps._busy = true
	what.call()
	if ps.props.items != had:
		var before := {}
		for it in had:
			before[it] = true
		var out: Array = ps.props.items.filter(func(x: Variant) -> bool: return not before.has(x))
		if claw and not out.is_empty():
			ps._on_added.call_deferred(out.pop_back())
		for it in out:
			var not_theirs: bool = theirs is Array and not _is_theirs(it, theirs, most < 0) and not all
			if not_theirs and most > 0 and _is_thin(it) and int(it.strands) <= most:
				most -= int(it.strands)
				not_theirs = false
			if not_theirs:
				ps._on_added.call_deferred(it)
			else:
				ps._props_remove(it)
	if live != null and strands_sync != null and live._active.size() > 0:
		var fresh: Array = live._active.filter(func(b: Variant) -> bool: return is_instance_valid(b) and not straws.has(b) and b.is_inside_tree() and not b.has_meta("needle_index"))
		for b in fresh if most < 0 else fresh.slice(0, most):
			strands_sync._consume(b)
	ps._busy = was


# What an arm holds is the host's. A guest's copy would keep it and drop it when it is moved.
func _without_claw(d: Dictionary) -> Dictionary:
	d.erase("claw")
	if d.get("type") == "depot_drone":   # the game puts that into the stock as it loads one
		d.erase("stowed")
	return d


# Before the moved pole stands: end_sweep() would string its old neighbours to it, not to each other.
func _string_orphans() -> void:
	var orphans: Variant = builds.get("_sweep_orphans")
	if orphans is Array and not orphans.is_empty() and builds.has_method("_heal_poles"):
		var left: Array = orphans.duplicate()
		orphans.clear()
		builds._heal_poles(left)


var _scan_due := false

# The whole yard, read once after the last change of a frame. Deferred calls of the network run
# before any node's _process, so our player has built nothing since.
func _scan_now() -> void:
	if not _scan_due:
		return
	_scan_due = false
	var tb := Time.get_ticks_usec()
	_bkeys = _scan_builds()
	mp.perf("builds.scan", Time.get_ticks_usec() - tb)


func _standing() -> Dictionary:
	var out := {}
	for n in builds.every_placed():
		if is_instance_valid(n):
			out[n.get_instance_id()] = n.to_dict() if n.is_inside_tree() and n.has_method("to_dict") else {}
	return out


# What our player built or took down during the wait has not gone out yet: kept out of the list, so
# the next build tick finds it.
func _leave_out_own(stood: Dictionary) -> void:
	for n in builds.every_placed():
		if is_instance_valid(n) and not stood.erase(n.get_instance_id()) and n.has_method("to_dict"):
			_bkeys.erase(_bkey(n.to_dict()))
	for id in stood:
		if not stood[id].is_empty():
			_bkeys[_bkey(stood[id])] = stood[id]


# Two rows with the same spot are the same machine, changed.
func _spot_of(d: Dictionary) -> String:
	return "|".join(["type", "position", "a", "b", "yaw", "xform"].map(func(k: String) -> String: return _qv(d.get(k))))


# Cancelling a lift touches freed nodes if the other player's change took part of it away, so it goes
# back first when their change is on it or right next to it.
const MOVER_NEAR_M := 2.5

func _mover_yield(adds: Array, removes: Array) -> void:
	if not is_instance_valid(player):
		return
	var tool: Variant = player.get("build")
	if not is_instance_valid(tool) or not tool.has_method("back_out"):
		return
	var mover: Variant = tool.get("mover")
	if not is_instance_valid(mover) or mover.get("on") != true or not is_instance_valid(mover.get("target")):
		return
	var held: Array = []
	_mover_nodes([mover.get("target"), mover.get("pieces"), mover.get("_lifted")], held)
	if _touches_held(held, adds, removes):
		mp.trace.note("move tool: the other player's build is on what we hold up; it goes back first")
		tool.back_out()


func _mover_nodes(v: Variant, out: Array, depth := 0) -> void:
	if v is Array:
		if depth < 4:
			for e in v:
				_mover_nodes(e, out, depth + 1)
	elif is_instance_valid(v) and v is Node3D and not out.has(v):
		out.append(v)


func _touches_held(held: Array, adds: Array, removes: Array) -> bool:
	for d in removes:
		if d is Dictionary and held.has(_find_building(d)):
			return true
	var spans := held.map(_span_of).filter(func(s: Array) -> bool: return not s.is_empty())
	for d in adds + removes:
		if not (d is Dictionary):
			continue
		for k in ["position", "a", "b"]:
			var at: Variant = d.get(k)
			if not (at is Vector3):
				continue
			for s in spans:
				if at.distance_to(Geometry3D.get_closest_point_to_segment(at, s[0], s[1])) <= MOVER_NEAR_M:
					return true
	return false


# A belt by its two ends, anything else by its position twice.
func _span_of(n: Node3D) -> Array:
	var row: Variant = n.to_dict() if n.has_method("to_dict") else null
	if row is Dictionary:
		if row.get("a") is Vector3 and row.get("b") is Vector3:
			return [row["a"], row["b"]]
		if row.get("position") is Vector3:
			return [row["position"], row["position"]]
	return [n.global_position, n.global_position] if n.is_inside_tree() else []


func _types_of(dicts: Array) -> String:
	var out := PackedStringArray()
	for d in dicts:
		if d is Dictionary:
			out.append(str(d.get("type", "?")))
	return "[" + ",".join(out) + "]"


const NEAR_FIND_M := 1.0

# cell of NEAR_FIND_M -> {place in every_placed(): building}
func _yard_cells() -> Dictionary:
	var cells := {}
	var all: Array = builds.every_placed()
	for i in all.size():
		var n: Variant = all[i]
		if not is_instance_valid(n):
			continue
		var spots: Array = [n.get("a")]
		if n is Node3D:
			spots.append(n.position)
			if n.is_inside_tree():
				spots.append(n.global_position)
		for at in spots:
			if at is Vector3:
				cells.get_or_add(Vector3i((at / NEAR_FIND_M).floor()), {})[i] = n
	return cells


# the buildings of the cells around a row's spot, in the yard's order
func _around(d: Dictionary, cells: Dictionary) -> Array:
	var at: Variant = d["a"] if d.get("a") is Vector3 and d.get("b") is Vector3 else d.get("position")
	if not (at is Vector3):
		return []
	var c := Vector3i((at / NEAR_FIND_M).floor())
	var found := {}
	for x in range(-1, 2):
		for y in range(-1, 2):
			for z in range(-1, 2):
				found.merge(cells.get(c + Vector3i(x, y, z), {}))
	var order: Array = found.keys()
	order.sort()
	return order.map(func(i: int) -> Variant: return found[i])


func _near_buildings(d: Dictionary, among: Array) -> Array:
	var out: Array = []
	var da: Variant = d.get("a")
	var db: Variant = d.get("b")
	var dp: Variant = d.get("position")
	if not (da is Vector3 and db is Vector3) and not (dp is Vector3):
		return out
	for n in among:
		if not is_instance_valid(n) or n.is_queued_for_deletion() or not n.has_method("to_dict"):
			continue
		if da is Vector3 and db is Vector3:
			var na: Variant = n.get("a")
			var nb: Variant = n.get("b")
			if na is Vector3 and nb is Vector3 and na.distance_to(da) <= NEAR_FIND_M \
			and nb.distance_to(db) <= NEAR_FIND_M:
				out.append(n)
		elif n is Node3D:
			if n.position.distance_to(dp) <= NEAR_FIND_M \
					or (n.is_inside_tree() and n.global_position.distance_to(dp) <= NEAR_FIND_M):
				out.append(n)
	return out


# Only rounding, not a neighbour: if the building is really gone, take nothing down.
const FIND_SLACK := 0.15

# rows: every building with its row, filled here and shared by searches with nothing changed in between.
# cells: _yard_cells(), for many searches in one go
func _find_building(d: Dictionary, rows: Array = [], cells: Variant = null) -> Node3D:
	var want := str(d.get("type", ""))
	var key := _bkey(d)
	# to_dict() of the whole yard takes 10-18 ms, so first only what stands at this spot
	for n in _near_buildings(d, builds.every_placed() if cells == null else _around(d, cells)):
		var nd: Dictionary = n.to_dict()
		if str(nd.get("type", "")) == want and _bkey(nd) == key:
			return n
	var best: Node3D = null
	var best_err := FIND_SLACK
	if rows.is_empty():
		for n in builds.every_placed():
			if is_instance_valid(n) and not n.is_queued_for_deletion() and n.has_method("to_dict"):
				var row: Dictionary = n.to_dict()
				rows.append([n, row, _bkey(row)])
	for e in rows:
		var n: Node3D = e[0]
		var nd: Dictionary = e[1]
		if str(nd.get("type", "")) != want:
			continue
		if e[2] == key:
			return n
		var err := 0.0
		var compared := false
		for k in ["position", "a", "b"]:
			if d.has(k) and nd.has(k) and d[k] is Vector3 and nd[k] is Vector3:
				err += d[k].distance_to(nd[k])
				compared = true
		# nothing to measure by: it would take the first of its type
		# (nor the other half of a tile, the other slope of a roof)
		if compared and err < best_err and ["tri", "side", "id"].all(func(k: String) -> bool: return nd.get(k) == d.get(k)) and _turned_alike(nd, d):
			best_err = err
			best = n
	return best


# rest: what is in the pod still is only ours, and comes out.
func _turned_alike(a: Dictionary, b: Dictionary) -> bool:
	for k in ["up", "fwd"]:
		if a.get(k) is Vector3 and b.get(k) is Vector3 and not a[k].is_equal_approx(b[k]) and a[k].distance_to(b[k]) > 0.1:
			return false
	return not (a.has("yaw") and b.has("yaw")) or absf(angle_difference(float(a["yaw"]), float(b["yaw"]))) < 0.1


# theirs: what the guest has let out. all: ours goes in any case, but for hay stairs, whose load a guest's copy does not have.
# What the other player took down goes here as well, but without giving anything back: they have got
# the gift, the parts and the needles already, and twice would be one more of each.
func _demolish(n: Node3D, quiet := false, theirs: Variant = null, all := false, rest := false) -> void:
	mp.factory_join()
	if not quiet and tables_sync != null and n.has_meta(&"clock_needles"):
		tables_sync.bank_unsaid(n, n.get_meta(&"clock_needles"))
	# hay that is only a number in it, in an arm's claw or before a rake: the guest's copy has none to give back
	if mp.is_host:
		for f in ["_credit_the_undrawn", "_let_go_of_scraps"]:
			if n.has_method(f):
				n.call(f)
	# All this reaches us as a change of the shared state. Needles in its drawer are lost: that does
	# not, so each side notes it, unless the machine is only moved or built anew.
	var back := {}
	for f in ADD_F + ADD_A + ADD_D + ["needle_out"] + (["lost_index", "board_events"] if quiet else []):
		var v: Variant = GameState.get(f)
		if v != null:
			back[f] = v if v is int or v is float else v.duplicate()
	var deaf: bool = GameState.is_blocking_signals()
	GameState.set_block_signals(deaf or quiet)
	var clocks: Variant = builds.get("clocks")
	if clocks is Object:
		var held: Variant = (clocks.get_script() as Script).get_script_constant_map().get("NEEDLES_META")
		if held != null and n.has_meta(held):
			n.remove_meta(held)
	# What the building holds comes out where it is taken down. They have let it
	# out already and it reaches us as items, so ours would make it all twice.
	# But for what an arm or a drone has in its claw: only ours has it.
	var claw: bool = mp.is_host and (("_claw_rec" in n and not n._claw_rec.is_empty()) or (n.has_method("_holds_record") and n._holds_record()))
	# a drone lets its pod out, and the item clean-up below does not catch needles or depot stock.
	# The list itself is emptied: restore_stowed() of a depot drone gives stock back.
	var pod: Variant = n.get("_stowed")
	if pod is Array and not rest:
		pod.clear()
	# The game gives back the price of the dearest of its kind and lets that one have this one's. Not for one that is
	# only moved, nor where the price comes from whoever took it down.
	var prices := {}
	for list in CROWDED:
		var arr: Variant = builds.get(list)
		if arr is Array and Array(arr, TYPE_NIL, &"", null).has(n):   # a typed list complains about any other kind
			if quiet or (machines_sync != null and "paid_cost" in n and machines_sync.price_is_said(n)):
				for m in arr:
					if is_instance_valid(m) and m != n and m.get("paid_cost") != null:
						prices[m] = m.paid_cost
			break
	# a door, or a hatch in a roof: the piece that fills the gap comes as a row of its own
	var closes: bool = "hatch_close_off" in builds and not builds.hatch_close_off
	if closes:
		builds.hatch_close_off = true
	_without_spill(func() -> void:
		if not _takes_more(n) and builds.has_method("demolish_blocked_reason") and str(builds.demolish_blocked_reason(n)) == "":
			builds.demolish(n)
		if is_instance_valid(n) and not n.is_queued_for_deletion():
			builds._demolish_one(n), claw, theirs, all)
	for m in prices:
		if is_instance_valid(m):
			m.paid_cost = prices[m]
	if closes:
		builds.hatch_close_off = false
	# a deck or a roof with something on it, that has only lost a tile: its pieces are on their way
	if quiet and is_instance_valid(n) and not n.is_queued_for_deletion() and (n is Platform or n is Roof):
		(builds.platforms if n is Platform else builds.roofs).erase(n)
		n.get_parent().remove_child(n)
		n.queue_free()
	if back.keys().any(func(f: String) -> bool: return GameState.get(f) != back[f]):
		var said := _capture_state()
		for f in back:
			GameState.set(f, back[f])
		_emit_state_signals(said)
	GameState.set_block_signals(deaf)


# The game's demolish() also takes the rest of the line down. The other side told us every piece that
# went, so only this one goes here.
func _takes_more(n: Node3D) -> bool:
	if "line_id" in n:
		return true
	return builds.has_method("pieces_going") and builds.pieces_going(n).size() > 1


# from_array() starts with clear(): the lists it empties are parked while it runs and merged back,
# the demo's withheld buildings too, or they drop out of the host's save.
const BUILD_EXTRAS := ["demo_withheld"]
# clear() also resets these tables. An empty stand-in takes that: a real reset can hand the needles
# in a socket back out.
const CLEARED_TABLES := ["clocks", "machine_paint", "tags", "routes", "plugs", "groups"]
const TABLE_ROWS := ["paint", "machine_clocks", "machine_paint", "power_tags", "power_plugs",
	"blueprint_groups", "splitter_routes"]


# A belt gate sits on a belt that is already standing. The game's loader only looks for that belt
# among what it has just made and skips the gate without a word, so gates get their belt from us.
func _add_buildings(dicts: Array) -> void:
	var gates: Array = []
	var rows: Array = []
	for d in dicts:
		if d is Dictionary and str(d.get("type", "")) == "belt_gate":
			gates.append(d)
		else:
			rows.append(d)
	if not rows.is_empty():
		await _add_rows(rows)
	for d in gates:
		_add_gate(d)


func _add_gate(d: Dictionary) -> void:
	var a: Variant = d.get("a")
	var b: Variant = d.get("b")
	var at: Variant = d.get("xform")
	if not (a is Vector3) or not (b is Vector3) or not (at is Transform3D) or not builds.has_method("add_belt_gate"):
		return
	var belt := _belt_between(a, b)
	if belt == null:
		mp.trace.note("gate: no belt from %s to %s here" % [_qv(a), _qv(b)])
		return
	var gate: Variant = builds.add_belt_gate(belt, at)
	if bool(d.get("shut", false)) and is_instance_valid(gate) and gate.has_method("set_shut"):
		gate.set_shut(true, true)


const GATE_BELT_SLACK := 0.1  # metres: the same belt, placed on both sides

func _belt_between(a: Vector3, b: Vector3) -> Node:
	var best: Node = null
	var best_err := GATE_BELT_SLACK
	for list in ["conveyors", "corners"]:
		var arr: Variant = builds.get(list)
		if not (arr is Array):
			continue
		for c in arr:
			if not is_instance_valid(c) or not (c.get("a") is Vector3) or not (c.get("b") is Vector3):
				continue
			var err: float = c.a.distance_to(a) + c.b.distance_to(b)
			if err < best_err:
				best_err = err
				best = c
	return best


# Buildings that never sit at a belt end or a machine port: placing one changes no belt joint.
const JUNCTION_FREE := ["power_pole", "power_box", "wall_outlet", "yard_light", "work_lamp", "yard_fan",
	"candle", "bubba_statue", "fixture", "paint_board", "railing", "roof", "stair", "wall",
	"water_main", "water_splitter", "underground_pipe", "pipe_valve", "jump_pad", "landing_pad"]

# Lists whose buildings are belts or sit at belt ends themselves.
const BELT_LISTS := ["conveyors", "corners", "splitters", "joiners", "hay_lifts", "hay_stairs",
	"belt_gates", "belt_poles"]
const BELT_PORTS := ["port_in", "port_out", "intake_port", "port_brick", "outfeed_port"]

func _any_belt_side(nodes: Array) -> bool:
	for n in nodes:
		if not is_instance_valid(n):
			continue
		if "run" in n:
			return true   # a belt of some kind (BeltPath)
		for m in BELT_PORTS:
			if n.has_method(m):
				return true
	return false


# from_array() below, for game builds without add_rows(), starts with clear(): what it empties has
# to be put aside first, and the yard's own colours are still lost there. add_rows() clears nothing.
func _add_rows(dicts: Array) -> void:
	if _is_client():
		dicts = dicts.map(func(d: Variant) -> Variant: return _without_claw(d.duplicate()) if d is Dictionary and d.get("type") == "depot_drone" else d)
	if builds.has_method("add_rows"):
		var t0 := Time.get_ticks_usec()
		builds.add_rows(dicts)
		_tap_pulpers(dicts)
		mp.perf("builds.load", Time.get_ticks_usec() - t0)
		return
	var parked := {}
	for a in BUILD_ARRAYS + BUILD_EXTRAS:
		var arr: Variant = builds.get(a)
		if arr is Array:
			parked[a] = arr.duplicate()
			arr.clear()
	var shells: Variant = builds.get("_enclosed_visuals")
	var shells_sig: Variant = builds.get("_enclosed_built")
	var on_show: Variant = builds.get("_enclosed_on_show")
	var on_show_kept: Dictionary = on_show.duplicate() if on_show is Dictionary else {}
	if shells != null:
		# clear() frees whatever this points at; keep the node alive
		builds.set("_enclosed_visuals", null)
	var tables_kept := {}
	for t in CLEARED_TABLES:
		var table: Variant = builds.get(t)
		if table is Object and table.get_script() != null:
			tables_kept[t] = table
			builds.set(t, (table.get_script() as Script).new(builds))
	var slice: int = builds.restore_slice_usec
	builds.restore_slice_usec = 0
	var tb := Time.get_ticks_usec()
	await builds.from_array(dicts)
	mp.perf("builds.load", Time.get_ticks_usec() - tb)
	builds.restore_slice_usec = slice
	for t in tables_kept:
		builds.set(t, tables_kept[t])
	var belt_side := false
	var made_nodes: Array = []
	for a in parked:
		var arr: Array = builds.get(a)
		var fresh := arr.duplicate()
		arr.clear()
		arr.append_array(parked[a])
		arr.append_array(fresh)
		made_nodes.append_array(fresh)
		if not belt_side and not fresh.is_empty():
			belt_side = BELT_LISTS.has(a) or _any_belt_side(fresh)
	if is_instance_valid(shells):
		var made: Variant = builds.get("_enclosed_visuals")
		if is_instance_valid(made) and made != shells:
			builds.remove_child(made)
			made.queue_free()
		builds.set("_enclosed_visuals", shells)
		if shells_sig != null:
			builds.set("_enclosed_built", shells_sig)
	if on_show is Dictionary:
		var now_show: Dictionary = builds.get("_enclosed_on_show")
		for k in on_show_kept:
			if not now_show.has(k):
				now_show[k] = on_show_kept[k]
	_price_rows(made_nodes, dicts)
	tb = Time.get_ticks_usec()
	if builds.has_method("_rebuild_enclosed_visuals"):
		builds._rebuild_enclosed_visuals()
	mp.perf("builds.enclosed", Time.get_ticks_usec() - tb)
	tb = Time.get_ticks_usec()
	# Working out every belt joint of the yard takes 16-29 ms, so only when something was made that can
	# sit at a belt end, or when nothing is found in the lists we know.
	var all_free := dicts.all(func(d: Variant) -> bool: return d is Dictionary and JUNCTION_FREE.has(str(d.get("type", ""))))
	if not all_free and (belt_side or made_nodes.is_empty()):
		builds.rebuild_junctions()
	mp.perf("builds.junctions", Time.get_ticks_usec() - tb)
	tb = Time.get_ticks_usec()
	_tap_pulpers(dicts)
	builds.rebuild_water_joints()
	builds.fit_posts_to_decks()
	builds.share_joints()
	mp.perf("builds.joints", Time.get_ticks_usec() - tb)
	tb = Time.get_ticks_usec()
	builds.changed.emit()
	mp.perf("builds.changed", Time.get_ticks_usec() - tb)


# A pipe onto a standing pulper also puts a flange on its drum, and that never goes out as a row:
# the other side's pulper stayed dry. The game's own load pass makes the flanges the pipes ask for.
const TAP_ROWS := ["water_main", "underground_pipe", "hay_pulper"]

func _tap_pulpers(dicts: Array) -> void:
	if not dicts.any(func(d: Variant) -> bool: return d is Dictionary and TAP_ROWS.has(str(d.get("type", "")))):
		return
	var drums: Variant = builds.get("pulpers")
	if not (drums is Array):
		return
	for p in drums:
		if is_instance_valid(p) and p.has_method("adopt_loose_ends"):
			p.adopt_loose_ends()


# With the other lists parked the game prices each building as the first of its kind: what was made
# gets the price of its row back.
func _price_rows(made: Array, dicts: Array) -> void:
	var priced := dicts.filter(func(d: Variant) -> bool:
		return d is Dictionary and d.get("position") is Vector3 and (d.has("paid") or d.has("gift")))
	for n in made:
		if not is_instance_valid(n) or not (n is Node3D) or not ("paid_cost" in n):
			continue
		var at: Vector3 = n.position
		var at_g: Vector3 = n.global_position if n.is_inside_tree() else at
		for d in priced:
			var spot: Vector3 = d["position"]
			if spot.distance_squared_to(at) >= 0.0025 and spot.distance_squared_to(at_g) >= 0.0025:
				continue
			var paid: Variant = d.get("paid")
			if paid is float or paid is int:
				n.paid_cost = float(paid) if n.paid_cost is float else int(paid)
			if d.get("gift") is bool and "gift" in n:
				n.gift = d["gift"]
			break


# The factory clock runs machines from its own list, so the processing flags alone do not stop one:
# its products would reach the host as new items. Only the clock's own switch does. Asked again every
# second, the game can switch a machine back on.
func _freeze_client_machines() -> void:
	if builds == null:
		return
	mp.factory_join()
	var clock := _factory_clock()
	var clock_stops: bool = clock != null and clock.has_method("set_machine_on")
	mouth_spots.clear()
	put_outs.clear()
	for a in CLIENT_FROZEN + CLIENT_FROZEN_IF_MACHINE:
		var arr: Variant = builds.get(a)
		if not (arr is Array):
			continue
		var only_machines: bool = CLIENT_FROZEN_IF_MACHINE.has(a)
		for n in arr:
			if not is_instance_valid(n):
				continue
			var runs: bool = clock != null and bool(clock.call("is_machine", n))
			# machines on the factory core are not in the clock's list
			if only_machines and not runs and not _on_core(n):
				continue
			if runs and clock_stops and bool(clock.call("machine_on", n)):
				clock.call("set_machine_on", n, false)
			# the factory core runs machines outside the clock and _process. The excavator has no hold; a held
			# smelter reads its clocks from the stopped core, so the host's would never show
			var leaves: bool = n.has_method("cast_metal") or not n.has_method("core_hold")
			if leaves and n.has_method("_core_leave") and _on_core(n):
				n._core_leave()
			elif n.has_method("core_hold"):
				n.core_hold(true)
			if n.has_method("core_slow"):
				_no_slow_look(n)
			if n.has_method("_put_out_blocker"):
				put_outs.append(n)
			_close_mouths(n)
			if n.has_meta("mp_stopped"):
				continue
			n.set_meta("mp_stopped", true)
			# another recipe hands out what it holds, on every PC that hears of it: only the host's does
			if n.has_method("set_recipe") and "props" in n:
				n.set("props", null)
			n.set_process(false)
			n.set_physics_process(false)
			# not process_mode: a disabled node has no collision body and no smoke or fire
			if n.process_mode == Node.PROCESS_MODE_DISABLED:
				n.process_mode = Node.PROCESS_MODE_INHERIT
			_still_animations(n)


# Once a second the game looks at a machine, held or not: how long a generator's fuel lasts (it would wipe the host's
# answer), what waits before an assembler and has to be put out, the bale that has fallen against a panel press.
func _no_slow_look(n: Node) -> void:
	var core: Script = mp._game_class("FactoryCore")
	if core != null and core.has_script_method("slow"):
		core.call("slow", n, false)


# A held machine still takes in what its mouth sees, so the guest's mouths see nothing: the host's
# machine takes the item. Asked again every second, an upgrade makes a new area.
func _close_mouths(n: Node) -> void:
	# a launcher still sees our own farmer, see mp_rigs.gd
	var sees: int = Cfg.L_PLAYER if n is TubeLauncher else 0
	for a in mouths_of(n, MOUTHS):
		if int(a.get("collision_mask")) != sees:
			a.set("collision_mask", sees)
		if a.is_inside_tree():
			mouth_spots.append(a.global_position)


# An Area3D each, or the game's own LooseVolume (silo, smelter), which is none but works alike.
static func mouths_of(n: Node, names: Array) -> Array:
	var out: Array = []
	for mouth in names:
		var v: Variant = n.get(mouth)
		for a in v if v is Array else [v]:
			if is_instance_valid(a) and a is Node3D and a.has_method("get_overlapping_bodies"):
				out.append(a)
	return out


func _on_core(n: Object) -> bool:
	if n.has_method("core_hold"):
		return true
	var c: Variant = n.get("_core")
	return c is int and c > 0


# The world's FactoryClock node, which knows which nodes it runs as machines; null on a build
# without one.
var _clock: Node = null
var _clock_looked := false

func _factory_clock() -> Node:
	if is_instance_valid(_clock):
		return _clock
	if _clock_looked or world == null:
		return null
	_clock_looked = true
	_clock = _clock_under(world)
	if _clock == null:
		_clock = _clock_under(world.get_tree().root)
	mp.trace.note("factory clock %s" % ("found" if _clock != null else "not found"))
	return _clock


func _clock_under(top: Node) -> Node:
	for n in top.find_children("*", "Node", true, false):
		var s: Script = n.get_script()
		if s != null and s.get_global_name() == &"FactoryClock" and n.has_method("is_machine"):
			return n
	return null


# Their clips would otherwise hold whatever frame they stopped on, or keep
# looping, and fight the poses coming from the host.
func _still_animations(n: Node) -> void:
	for child in n.get_children():
		if child is AnimationPlayer:
			child.pause()
			child.process_mode = Node.PROCESS_MODE_DISABLED
		_still_animations(child)


# ---------------------------------------------------------------- shared game state

func _capture_state() -> Dictionary:
	var s := {}
	for f in ADD_F:
		s[f] = GameState.get(f)
	for a in ADD_A + OR_A:
		var v: Variant = GameState.get(a)
		s[a] = v.duplicate() if v != null else null
	for a in ADD_D:
		var v: Variant = GameState.get(a)
		s[a] = v.duplicate(true) if v is Dictionary else null
	for f in ["case_goal", "best_combo"]:
		s["_" + f] = GameState.get(f)
	return s


# ADD_D helpers: per-key differences of two {kind: count} dictionaries.
func _dict_delta(c: Variant, b: Variant) -> Dictionary:
	var out := {}
	if not (c is Dictionary) or not (b is Dictionary):
		return out
	for k in c.keys() + b.keys():
		if out.has(k):
			continue
		var cv: Variant = c.get(k, 0)
		var bv: Variant = b.get(k, 0)
		if not (typeof(cv) in [TYPE_INT, TYPE_FLOAT]) or not (typeof(bv) in [TYPE_INT, TYPE_FLOAT]):
			continue
		var d := int(cv) - int(bv)
		if d != 0:
			out[k] = d
	return out


# sums deltas without clamping (pending changes may be negative)
var _gifts_short := {}   # guest: free buildings used that were gone already

func _dict_add_signed(target: Dictionary, delta: Dictionary) -> void:
	for k in delta:
		target[k] = int(target.get(k, 0)) + int(delta[k])


func _dict_add(target: Dictionary, delta: Dictionary) -> void:
	for k in delta:
		var cur: Variant = target.get(k, 0)
		if typeof(cur) in [TYPE_INT, TYPE_FLOAT]:
			var n := maxi(0, int(cur) + int(delta[k]))
			if n == 0 and not target.has(k):
				continue
			target[k] = n


# The hatch key at the end of a run is the host's (see the cabinet in mp_machines) and no item of the
# item sync. A guest sees a model of it: no body, nothing to pick up or turn.
var _key_ghost: Node3D = null
var _key_goal := Transform3D()

func _show_host_key(xf: Variant) -> void:
	if mp.is_host:
		return
	if not (xf is Transform3D):
		if is_instance_valid(_key_ghost):
			_key_ghost.queue_free()
		_key_ghost = null
		return
	_key_goal = xf
	if is_instance_valid(_key_ghost):
		return
	if not is_instance_valid(world):
		return
	var own: Variant = world.get("hatch_key")
	if own is Node3D and is_instance_valid(own):
		# the game makes a real one out of a save with the key in it
		own.queue_free()
		world.set("hatch_key", null)
	var cls: Script = mp._game_class("HatchKey")
	if cls == null or not cls.get_script_method_list().any(func(m: Dictionary) -> bool: return m["name"] == "build_parts"):
		return
	_key_ghost = Node3D.new()
	_key_ghost.name = "MPHostKey"
	cls.call("build_parts", _key_ghost)
	world.add_child(_key_ghost)
	_key_ghost.global_transform = xf


func _ease_host_key(delta: float) -> void:
	if not is_instance_valid(_key_ghost) or not _key_ghost.is_inside_tree():
		return
	var cur := _key_ghost.global_transform
	var k := clampf(delta * 12.0, 0.0, 1.0)
	_key_ghost.global_transform = Transform3D(cur.basis.orthonormalized().slerp(_key_goal.basis.orthonormalized(), k),
		cur.origin.lerp(_key_goal.origin, k))


func _state_tick() -> void:
	if mp.is_host:
		var snap := _capture_state()
		for f in HOST_ABS + HOST_MAX + HOST_BEST:
			snap[f] = GameState.get(f)
		# it only moves when something sells and is read as a total over a minute
		if Time.get_ticks_msec() - _income_sent_at >= 2000:
			_income_sent_at = Time.get_ticks_msec()
			snap["income_log"] = _income_ages()
		var hk: Variant = world.get("hatch_key") if is_instance_valid(world) else null
		snap["key_xf"] = hk.global_transform \
				if is_instance_valid(hk) and hk is Node3D and hk.is_inside_tree() else null
		for pid in mp.players.keys():
			if mp.in_yard(pid):
				_tell_state(pid, snap)
			else:
				_told.erase(pid)
		return
	var cur := _capture_state()
	var delta := {}
	for f in ADD_F:
		var d: float = float(cur[f]) - float(_st_base[f])
		if absf(d) > 1e-6:
			delta[f] = d
	for a in ADD_A:
		var c: Variant = cur[a]
		var b: Variant = _st_base[a]
		if c == null or b == null or c.size() != b.size():
			continue
		var diff := PackedInt32Array()
		diff.resize(c.size())
		var any := false
		for i in c.size():
			diff[i] = c[i] - b[i]
			any = any or diff[i] != 0
		if any:
			delta[a] = diff
	for a in OR_A:
		var c: Variant = cur[a]
		var b: Variant = _st_base[a]
		if c == null or b == null or c.size() != b.size():
			continue
		var bits := PackedInt32Array()
		for i in c.size():
			if c[i] != 0 and b[i] == 0:
				bits.append(i)
		if not bits.is_empty():
			delta[a] = bits
	for a in ADD_D:
		var dd := _dict_delta(cur.get(a), _st_base.get(a))
		if a == "gifts" and not _gifts_short.is_empty():
			_dict_add_signed(dd, _gifts_short)
			_gifts_short.clear()
		if not dd.is_empty():
			delta[a] = dd
	_st_base = cur
	if delta.is_empty():
		return
	_seq += 1
	_st_pending.append([_seq, delta])
	mp.to_host(&"_rx_state_delta", [_seq, delta])


# The money per minute on the HUD adds up what add_money saw, and on a guest that is nothing. The
# list goes over as how long ago, the two PCs' clocks started at different times.
var _income_sent_at := 0

func _income_now() -> float:
	return float(GameState.get("_income_clock"))


func _income_ages() -> Array:
	var out: Array = []
	var log: Variant = GameState.get("_income_log")
	if log is Array:
		var now := _income_now()
		for e in log:
			out.append(Vector2(now - float(e.x), float(e.y)))
	return out


func _income_from_ages(ages: Array) -> void:
	var log: Variant = GameState.get("_income_log")
	if not (log is Array):
		return
	var now := _income_now()
	var rebuilt: Array = []
	for e in ages:
		rebuilt.append(Vector2(now - float(e.x), float(e.y)))
	log.assign(rebuilt)


func on_state_delta(pid: int, seq: int, delta: Dictionary) -> void:
	var before := _capture_state()
	for f in ADD_F:
		if delta.has(f):
			_set_typed(f, float(GameState.get(f)) + float(delta[f]))
	if GameState.debt < 0.0:   # paid off by two at once
		GameState.money -= GameState.debt
		GameState.debt = 0.0
	if GameState.money < 0.0 and float(delta.get("debt", 0.0)) < 0.0:   # or with the same money
		GameState.debt -= GameState.money
		GameState.money = 0.0
	for a in ADD_A:
		if delta.has(a):
			var arr: Variant = GameState.get(a)
			var d: PackedInt32Array = delta[a]
			if arr != null and arr.size() == d.size():
				for i in d.size():
					arr[i] = maxi(0, arr[i] + d[i])
				GameState.set(a, arr)
	for a in OR_A:
		if delta.has(a):
			var arr: Variant = GameState.get(a)
			if arr != null:
				for i in delta[a]:
					if i >= 0 and i < arr.size():
						arr[i] = 1
				GameState.set(a, arr)
	for a in ADD_D:
		if delta.has(a) and delta[a] is Dictionary:
			var dict: Variant = GameState.get(a)
			if dict is Dictionary:
				if a == "gifts":
					_note_gifts(pid, dict, delta[a])
				_dict_add(dict, delta[a])
				_drop_used_gifts(a, dict)
	if not _parts_owed.is_empty() and not SaveManager.sandbox_run():
		_take_owed()
	_note_times(before)
	_peer_ack[pid] = seq
	_emit_state_signals(before)


# Host: the game notes these times where a needle is found or put into the cabinet, and that was at a guest's.
func _note_times(before: Dictionary) -> void:
	if not "run_timed" in GameState or not GameState.run_timed:
		return
	var known: Variant = before.get("discovered")
	if GameState.first_needle_secs < 0.0 and known != null:
		for i in GameState.discovered.size():
			if GameState.discovered[i] == 1 and (i >= known.size() or known[i] != 1):
				GameState.first_needle_secs = GameState.run_secs
				break
	GameState._latch_finish()


# Only what changed since the last word goes out, and everything once to a guest that comes in.
var _told := {}         # host: guest id -> [ack, what it was told last, msec]
var _host_state := {}   # guest: all of it put together

func _tell_state(pid: int, snap: Dictionary) -> void:
	var ack := int(_peer_ack.get(pid, 0))
	var was: Array = _told.get(pid, [-1, {}, 0])
	var said: Dictionary = was[1]
	var changed := {}
	for f in snap:
		if not said.has(f) or said[f] != snap[f]:
			changed[f] = snap[f]
	var ms := Time.get_ticks_msec()
	if changed.is_empty() and ack == was[0] and ms - was[2] < 1000:
		return
	mp._rx_state_snap.rpc_id(pid, ack, changed)
	said.merge(changed.duplicate(true), true)
	_told[pid] = [ack, said, ms]


func on_state_change(ack: int, changed: Dictionary) -> void:
	if mp.is_host or _load_held != 0:   # paid for a load that we would not have yet
		return
	_host_state.merge(changed, true)
	var snap := _host_state.duplicate(true)
	while not _st_pending.is_empty() and int(_st_pending[0][0]) <= ack:
		_st_pending.pop_front()
	var pend := {}
	for entry in _st_pending:
		var d: Dictionary = entry[1]
		for f in d:
			if f in ADD_F:
				pend[f] = float(pend.get(f, 0.0)) + float(d[f])
			elif f in ADD_A:
				if not pend.has(f):
					pend[f] = d[f].duplicate()
				elif pend[f].size() == d[f].size():
					for i in d[f].size():
						pend[f][i] += d[f][i]
			elif f in OR_A:
				if not pend.has(f):
					pend[f] = PackedInt32Array()
				pend[f].append_array(d[f])
			elif f in ADD_D and d[f] is Dictionary:
				if not pend.has(f):
					pend[f] = {}
				_dict_add_signed(pend[f], d[f])
	var before := _capture_state()
	for f in ADD_F:
		if not snap.has(f):
			continue
		var unsent: float = float(before[f]) - float(_st_base[f])
		var nb: float = float(snap[f]) + float(pend.get(f, 0.0))
		_st_base[f] = nb
		_set_typed(f, nb + unsent)
		if f == "hay_returned":
			_back_was += nb + unsent - float(before[f])
	for a in ADD_A:
		if not snap.has(a) or snap[a] == null:
			continue
		var s: PackedInt32Array = snap[a]
		var c: Variant = before[a]
		var b: Variant = _st_base[a]
		if c == null or b == null or c.size() != s.size() or b.size() != s.size():
			GameState.set(a, s.duplicate())
			_st_base[a] = s.duplicate()
			continue
		var p: Variant = pend.get(a)
		var nb := s.duplicate()
		var nv := s.duplicate()
		for i in s.size():
			var pi: int = p[i] if p != null and p.size() == s.size() else 0
			nb[i] = s[i] + pi
			nv[i] = nb[i] + (c[i] - b[i])
		_st_base[a] = nb
		GameState.set(a, nv)
	for a in OR_A:
		if not snap.has(a) or snap[a] == null:
			continue
		var s: PackedByteArray = snap[a]
		var c: Variant = before[a]
		if a == "needle_taken" and c != null:
			# one of us can have numbered a needle out of the cabinet the other has not heard of yet
			var n: int = GameState.needle_positions.size()
			s = s.slice(0, n) + c.slice(s.size(), n)
		if c == null or c.size() != s.size():
			GameState.set(a, s.duplicate())
			_st_base[a] = s.duplicate()
			continue
		var nb := s.duplicate()
		for i in pend.get(a, PackedInt32Array()):
			if i >= 0 and i < nb.size():
				nb[i] = 1
		var nv := nb.duplicate()
		for i in s.size():
			if c[i] != 0:
				nv[i] = 1
		_st_base[a] = nb
		GameState.set(a, nv)
	# depot stock: the host's, plus what we sent and it has not counted yet,
	# plus what changed here since our last delta
	for a in ADD_D:
		if not (snap.get(a) is Dictionary):
			continue
		var nb: Dictionary = snap[a].duplicate(true)
		if pend.get(a) is Dictionary:
			_dict_add(nb, pend[a])
		var nv: Dictionary = nb.duplicate(true)
		var unsent := _dict_delta(before.get(a), _st_base.get(a))
		for k in unsent if a == "gifts" else {}:   # somebody else has just used it as well: the host has to know
			_gifts_short[k] = int(_gifts_short.get(k, 0)) + mini(0, int(nv.get(k, 0)) + int(unsent[k]))
		_dict_add(nv, unsent)
		_st_base[a] = nb
		var live: Variant = GameState.get(a)
		if live is Dictionary:
			live.clear()
			live.merge(nv)
			_drop_used_gifts(a, live)
	if GameState.pile_cleared:
		snap["pile_cleared"] = true   # we have noticed first: not all of it again when the host does
	var cleared: bool = bool(snap.get("pile_cleared", false)) and not GameState.pile_cleared
	var ran: float = GameState.run_secs
	for f in HOST_ABS:
		if snap.has(f) and snap[f] != null:
			GameState.set(f, snap[f])
	var dc := _day_cycle()
	if dc != null and dc.get("forced") == true and dc.get("speed") == 0.0:   # a sky that is held stays where it is
		dc.offset -= GameState.run_secs - ran
	for f in HOST_MAX:
		if snap.has(f):
			GameState.set(f, maxi(int(GameState.get(f)), int(snap[f])))
	for f in HOST_BEST:   # only the host sells: what our own stand has added is wrong
		if snap.get(f) != null:
			GameState.set(f, snap[f])
	if changed.get("income_log") is Array:
		_income_from_ages(snap["income_log"])
	if snap.has("key_xf"):
		_show_host_key(snap["key_xf"])
	_emit_state_signals(before)
	if cleared:
		GameState.pile_emptied.emit()   # the game's own check finds it cleared already and says nothing


# A free building nobody has left has no row at all in the game's own list.
func _drop_used_gifts(a: String, dict: Dictionary) -> void:
	if a != "gifts":
		return
	for k in dict.keys():
		if int(dict[k]) <= 0:
			dict.erase(k)


func _set_typed(f: String, v: float) -> void:
	var cur: Variant = GameState.get(f)
	if typeof(cur) == TYPE_INT:
		GameState.set(f, int(round(v)))
	else:
		GameState.set(f, v)


func _emit_state_signals(before: Dictionary) -> void:
	if not is_equal_approx(float(before["money"]), float(GameState.money)):
		GameState.money_changed.emit(GameState.money)
	if not is_equal_approx(float(before["debt"]), float(GameState.debt)):
		GameState.debt_changed.emit(GameState.debt)
	if not is_equal_approx(float(before["hay_total"]), float(GameState.hay_total)) \
	or not is_equal_approx(float(before["hay_dug"]), float(GameState.hay_dug)):
		GameState.set("_hay_dirty", true)
		GameState.hay_changed.emit(GameState.hay_total, GameState.hay_dug)
	if not is_equal_approx(float(before["hay_sold"]), float(GameState.hay_sold)):
		GameState.hay_sold_changed.emit(GameState.hay_sold)
	var bs: Variant = before["needle_stock"]
	var ns: PackedInt32Array = GameState.needle_stock
	if bs != null and bs.size() == ns.size():
		for t in ns.size():
			if bs[t] != ns[t]:
				GameState.needle_stock_changed.emit(t, ns[t])
	if before.get("depot_stock") is Dictionary and GameState.get("depot_stock") is Dictionary \
	and before["depot_stock"] != GameState.get("depot_stock") and GameState.has_signal("depot_changed"):
		GameState.depot_changed.emit()
	if before.get("gifts") is Dictionary and GameState.get("gifts") is Dictionary \
	and before["gifts"] != GameState.get("gifts") and GameState.has_signal("gifts_changed"):
		GameState.gifts_changed.emit()
	if before.get("_case_goal") != GameState.get("case_goal") and GameState.has_signal("case_goal_changed"):
		GameState.case_goal_changed.emit(GameState.get("case_goal"))
	if before.get("_best_combo") != GameState.get("best_combo") and GameState.has_signal("best_combo_changed"):
		GameState.best_combo_changed.emit(GameState.get("best_combo"))
	var bd: Variant = before["discovered"]
	var nd: PackedByteArray = GameState.discovered
	if bd != null and bd.size() == nd.size():
		var at: Vector3 = player.global_position if is_instance_valid(player) else Vector3.ZERO
		for t in nd.size():
			if bd[t] == 0 and nd[t] != 0:
				GameState.needle_discovered.emit(t, at)


# ---------------------------------------------------------------- tech tree

# Tech.buy() changes the rank first and records the purchase right after, and
# a grant (bundled cards, rewards) never records one. So collect this frame's
# changes and send them at the end of it, marked bought or granted.
func _on_tech_changed(id: String, rank: int) -> void:
	if _tech_mute or not mp.active() or _frozen:
		return
	_tech_queue[id] = rank


var _own_ranks := {}   # guest: bought before the full sync came

func _on_purchased(kind: String, id: String) -> void:
	if kind == "card":
		_tech_paid[id] = true
	elif kind == "tool":
		# worn things are cards of the shop
		var db: Script = mp._game_class("ItemDb")
		if db != null and WORN.has(id):
			_tech_paid[db.call("unlock_of", id)] = true


const WORN := ["jetpack", "flashlight"]

func _worn_price(tech: String) -> float:
	var db: Script = mp._game_class("ItemDb")
	for id in WORN:
		if db != null and str(db.call("unlock_of", id)) == tech:
			return float(db.call("price", id))
	return 0.0


func _flush_tech() -> void:
	for id in _tech_queue:
		if _is_client() and _sync_due:
			_own_ranks[id] = int(_tech_queue[id])
		mp._rx_tech.rpc(String(id), int(_tech_queue[id]), bool(_tech_paid.get(id, false)))
	_tech_queue.clear()
	_tech_paid.clear()


# Money handed back for something paid twice or not delivered. The game's give_back() hands back
# nothing in a sandbox run, where nothing was taken either.
func _give_back(amount: float) -> void:
	if GameState.has_method("give_back"):
		GameState.give_back(amount)
	else:
		GameState.money += amount
		GameState.money_changed.emit(GameState.money)


func on_tech(sender: int, id: String, rank: int, paid: bool = false) -> void:
	var have := int(Tech.ranks.get(id, 0))
	if rank > 0 and rank <= have:
		# Two players bought the same rank at once and both paid for it. The
		# host puts the second payment back into the shared money.
		if mp.is_host and paid and sender != 1:
			var cost := float(TechTree.cost_at(id, rank - 1))
			if cost <= 0.0:
				cost = _worn_price(id)
			if cost > 0.0:
				_give_back(cost)
			# the parts it took from the depot too
			var parts: Variant = Tech.parts_at(id, rank - 1)
			if parts is Dictionary and not parts.is_empty():
				GameState.depot_refund(parts)
				print("[MPMod] %s rank %d was bought twice, refunded %.0f" % [id, rank, cost])
		return
	_tech_mute = true
	if rank <= 0:
		Tech.ranks.erase(id)
	else:
		Tech.ranks[id] = rank
	Tech.tech_changed.emit(id, rank)
	_tech_mute = false


# ---------------------------------------------------------------- full sync / pile swaps

# The host's world in the same shape SaveManager writes to disk, so a client
# can drop it into a scratch slot and load it with the game's own loader.
func build_payload(pid: int) -> Dictionary:
	var xf: Transform3D = player.global_transform
	xf.origin += xf.basis.x * 1.2 + Vector3.UP * 0.2
	# Without floor under the spot (a host on a raised belt or a roof edge) the game starts the guest
	# somewhere else or lets it fall.
	var slot: int = maxi(1, mp.players.keys().find(pid))
	var floor_at: Variant = _safe_spot(xf.origin, slot)
	if floor_at == null:
		floor_at = _safe_spot(xf.origin, slot, 60.0)
	if floor_at != null:
		xf.origin = (floor_at as Vector3) + Vector3.UP * 0.2
	var props_arr: Array = []
	var props: Variant = world.get("props")
	if props != null and props.has_method("to_array"):
		props_arr = props.to_array()
	var belts: Dictionary = {}
	if world.has_method("_belts_to_dict"):
		belts = world._belts_to_dict()
		if pid != 0:   # what hay stairs hold is the host's: a guest's stand still, and would drop it when taken down
			for k in belts:
				if k != "paths" and belts[k] is Array:
					belts[k] = []
	# the list of needles on the ground is the game's last save's
	if world.has_method("_gather_loose_needles"):
		world._gather_loose_needles()
	# our own vac's hay and hose outlet are not for a guest
	var gs: Dictionary = GameState.to_dict()
	gs.erase("vac_fill")
	if pid != 0:
		if yard_sync != null:
			gs["vac_fill"] = yard_sync.vac_of(pid)
			if yard_sync.prize_of(pid):
				gs["forcetron_taken"] = true
		gs.erase("vac_outlet")
		# those are in somebody's hand
		var out_now := PackedInt32Array()
		for idx in gs.get("needle_out", PackedInt32Array()):
			if not _lent.has(idx):
				out_now.append(idx)
		gs["needle_out"] = out_now
		_add_held(gs, _lent.keys())   # or the game takes them for lost and hides others in the pile
	else:
		_real_missions(gs)
		var vac: Variant = player.get("yard_vac")
		if is_instance_valid(vac) and vac.has_method("fill"):
			var hose: Variant = vac.get("hose")
			var on_way := int(hose.call("carried")) if is_instance_valid(hose) and hose.has_method("carried") else 0
			gs["vac_fill"] = int(vac.call("fill")) + on_way
	var out := {
		"version": SaveManager.FORMAT_VERSION,
		"pile_shape_version": SaveManager.current_pile_shape_version,
		"state": gs,
		"heights": field.heights,
		"player": xf,
		"buildings": builds.to_array().map(_without_claw) if pid != 0 else builds.to_array(),
		"props": props_arr,
		"belts": belts,
		"tech": Tech.to_dict(),
		"mp_rules": mp.host_rules(),  # the host's yard options, see mp.gd
		"mp_game": {"build": mp.game_build(), "text": mp.game_text()},
		"mp_yard": world.get_instance_id(),
		"mp_kit": yard_sync.kit_of(pid) if yard_sync != null and pid != 0 else [],
		"cell": Cfg.CELL,
		"extent": Cfg.FIELD_EXTENT,
		"meta": {
			"name": SaveManager.current_name if "current_name" in SaveManager and SaveManager.current_name != "" else "NEEDLE CREW",
			"locked": false,
			"map": SaveManager.current_map,
			"pile_size": SaveManager.current_pile_size,
			"saved_at": int(Time.get_unix_time_from_system()),
			"hay_dug": GameState.hay_dug,
			"hay_initial": GameState.hay_initial,
			"hay_total": GameState.hay_total,
			"needles_found": GameState.needles_found,
			"money": GameState.money,
			"money_earned": GameState.money_earned,
		},
	}
	# the pile's starting shape: without it the guest re-shapes the dome from
	# the seed, which is slow and not what the host's pile was dug from
	var dome: Variant = field.get("dome")
	if dome is PackedFloat32Array and dome.size() == field.heights.size():
		out["dome"] = dome
		out["dome_seed"] = int(field.get("dome_seed"))
	var meta: Dictionary = out["meta"]
	for key in CFG_META:
		var v: Variant = Cfg.get(key)
		if v != null:
			meta[CFG_META[key]] = v
	_fill_from_game_save(out)
	# The run's mode, if the game's save builder did not give it: a guest must not load the world as a
	# plain career run.
	for key in SAVE_META:
		var sv: Variant = SaveManager.get(SAVE_META[key])
		if sv != null and not meta.has(key):
			meta[key] = sv
	var sm_script: Script = SaveManager.get_script()
	var rules: Variant = sm_script.get_script_constant_map().get("RULES_STAGES") if sm_script != null else null
	if rules is String and not meta.has("rules"):
		meta["rules"] = rules
	if pid == 0:
		_complete_backup(out)
	return out


# What a guest's yard shows a little differently than the host's, put right for a save of its own.
func _complete_backup(out: Dictionary) -> void:
	var gs: Dictionary = out["state"]
	# straws lying about go back into the pile, as in the game's own save
	var live := _live()
	var loose: float = live.call("active_count") if live != null and live.has_method("active_count") else 0.0
	for d in [gs, out["meta"]]:
		for f in ["hay_total", "hay_returned"]:
			if d.has(f):
				d[f] = float(d[f]) + loose
	if bool(gs.get("key_taken", false)) and is_instance_valid(_key_ghost) and _key_ghost.is_inside_tree():
		gs["key_at"] = _key_ghost.global_position
	_add_held(gs, _needles.keys().filter(func(idx: int) -> bool: return _needles[idx] == "away"))
	if out["belts"].get("paths") is Array:
		_space_rows(out["belts"]["paths"])


# A needle in somebody else's hand has no body here: in a save it lies where that player stands.
func _add_held(gs: Dictionary, numbers: Array) -> void:
	if not (gs.get("needle_loose") is PackedInt32Array and gs.get("needle_loose_at") is PackedVector3Array and gs.get("needle_loose_on") is Array):
		return
	var which: PackedInt32Array = gs["needle_loose"].duplicate()
	var where: PackedVector3Array = gs["needle_loose_at"].duplicate()
	var rode: Array = gs["needle_loose_on"].duplicate()
	for idx in numbers:
		if which.has(idx):
			continue
		var by: Variant = avatars.get(int(_away_with.get(idx, 1)))
		var spot: Node3D = by if is_instance_valid(by) and by.is_inside_tree() else player
		which.append(idx)
		where.append(spot.global_position + Vector3.UP * 0.5)
		rode.append(PackedVector3Array())
	gs["needle_loose"] = which
	gs["needle_loose_at"] = where
	gs["needle_loose_on"] = rode


# Our rows are where the host's word, rounded, has them. In a queue that is a hair too close, and the game puts such
# a load on the floor when it loads the save. It asks for the back one's reach plus the larger of the two.
const ROW_GAP := 0.0005

func _space_rows(paths: Array) -> void:
	var lengths := {}
	for p in BeltPath._live:
		if is_instance_valid(p) and p.is_inside_tree() and p._line.size() >= 2:
			lengths[[p._line[0], p._line[p._line.size() - 1]]] = float(p.path_length())
	for path: Dictionary in paths:
		var most := float(lengths.get([path.get("a"), path.get("b")], INF))
		var ahead := 0.0
		for row: Dictionary in path.get("records", []):
			if not row.has("s") or not row.has("reach"):
				break
			var reach := float(row["reach"])
			if ahead > 0.0:
				most -= reach + maxf(reach, ahead) + ROW_GAP
			row["s"] = minf(float(row["s"]), most)
			most = float(row["s"])
			ahead = reach


# Whatever the game keeps in a save and build_payload does not list, from the game's own save
# builder. Ours wins where both have a value: those are the ones the sync relies on.
func _fill_from_game_save(out: Dictionary) -> void:
	if not SaveManager.has_method("build_payload"):
		return
	# By name, so a build with other parameters cannot stop this script from loading. The 5th value is
	# the amount of loose straw on the ground, which travels on its own.
	var game: Variant = SaveManager.call("build_payload", field.heights, out["player"], out["buildings"],
		out["props"], 0.0, out["belts"], out.get("dome", PackedFloat32Array()),
		int(out.get("dome_seed", 0)))
	if not (game is Dictionary):
		return
	var added: Array = []
	for k in game:
		if not out.has(k):
			out[k] = game[k]
			added.append(k)
		elif k == "meta" and game[k] is Dictionary:
			for mk in game[k]:
				if not out["meta"].has(mk):
					out["meta"][mk] = game[k][mk]
					added.append("meta." + str(mk))
	if not added.is_empty():
		mp.trace.note("world from the game's save adds: %s" % ", ".join(added))


# Building a board's row has just written its file.
func board_pictures() -> Dictionary:
	var out := {}
	for b in builds.get("paint_boards") if "paint_boards" in builds else []:
		if is_instance_valid(b) and b.has_method("picture_path") and str(b.get("pic_key")) != "":
			var png := FileAccess.get_file_as_bytes(b.picture_path())
			if not png.is_empty():
				out[b.pic_key] = png
	return out


func send_full_sync(pid: int) -> void:
	mp.factory_join()
	# loose needles the late joiner missed: [index, position, who holds it]
	var needles: Array = []
	var bodies := _needle_bodies()
	for idx in bodies:
		needles.append([idx, _npos(bodies[idx]), _holder_of(idx), _needle_type(idx)])
	for idx in _holder:
		if not bodies.has(idx):
			needles.append([idx, Vector3.ZERO, int(_holder[idx]), _needle_type(idx)])
	_told.erase(pid)
	# numbers given out while it was loading
	var from := maxi(0, GameState.needle_positions.size() - 50)
	mp._rx_needles_new.rpc_id(pid, from, _number_rows(from))
	mp.send_full_sync_to(pid, [field.heights, builds.to_array().map(_without_claw), Tech.to_dict(), needles])
	for part: Node in [props_sync, belts_sync, boards_sync, tables_sync, machines_sync, doors_sync, yard_sync]:
		if part != null:
			part.send_all(pid)
	# moved while the guest was loading
	for kind: String in SPOTS:
		var spot: Variant = Cfg.get(SPOTS[kind])
		if spot is Dictionary and not spot.is_empty():
			if kind == "stand":
				mp._rx_stand.rpc_id(pid, spot)
			else:
				mp._rx_shop.rpc_id(pid, spot)


func on_full_sync(heights: PackedFloat32Array, host_builds: Array, tech: Dictionary, needles: Array = []) -> void:
	# what we spent or earned since the last state tick goes out before the new baseline below
	if _is_client():
		_flush_tech()
		_state_tick()
	var known := _needle_news.duplicate()   # what we heard of these since is newer than this list
	for n in needles:
		if _needle_news.has(int(n[0])):
			continue
		var holder := int(n[2])
		known[int(n[0])] = true
		on_needle("claim" if holder != 0 else "spawn", int(n[0]), n[1], holder, int(n[3]))
	# handed in since the host's last save
	var bodies := _needle_bodies()
	for idx in bodies:
		if not known.has(idx) and not _held_needles().has(idx) and _live() != null:
			_live().consume_needle(bodies[idx])
			_needles.erase(idx)
	_needle_news.clear()
	# upgrades and what we count our own changes from: before the buildings, which can take a while
	_tech_mute = true
	Tech.from_dict(tech)
	for id in _own_ranks:
		if _own_ranks[id] > int(Tech.ranks.get(id, 0)):
			Tech.ranks[id] = _own_ranks[id]
			Tech.tech_changed.emit(id, _own_ranks[id])
	_own_ranks.clear()
	_tech_mute = false
	_st_base = _capture_state()
	if field != null and heights.size() == field.heights.size():
		var idx := PackedInt32Array()
		var vals := PackedFloat32Array()
		var h: PackedFloat32Array = field.heights
		for i in heights.size():
			if absf(heights[i] - h[i]) > HAY_EPS:
				idx.append(i)
				vals.append(heights[i])
		if not idx.is_empty():
			on_hay(1, idx, vals)
		_hay_base = field.heights.duplicate()
	if builds != null:
		var want := {}
		for d in host_builds:
			if d is Dictionary and not TABLE_ROWS.has(str(d.get("type", ""))):
				want[_bkey(d)] = d
		# what we built or took down since we said "ready" is not in the host's list
		if _is_client():
			flush_builds_now()
		var have := _scan_builds()
		var adds: Array = []
		var removes: Array = []
		for k in want:
			if not have.has(k) and _own_news.get(k) != false:
				adds.append(want[k])
		for k in have:
			if not want.has(k) and _own_news.get(k) != true:
				removes.append(have[k])
		# a line cut in two while we loaded: its pieces stand where they stood
		var lines := {}
		for k in want:
			if have.has(k) and int(want[k].get("line", 0)) != int(have[k].get("line", 0)):
				lines[k] = int(want[k]["line"])
		if not lines.is_empty():
			on_lines(lines)
		if not _own_news.is_empty():
			mp.trace.note("full sync: %d of our own builds are newer" % _own_news.size())
		_sync_due = false
		_own_news.clear()
		if not adds.is_empty() or not removes.is_empty():
			_builds_dirty = false
			await on_builds(adds, removes, true)
		if not _builds_dirty:
			_bkeys = _scan_builds()


func freeze() -> void:
	_frozen = true
	process_mode = Node.PROCESS_MODE_DISABLED


func _on_pile_replaced() -> void:
	if not mp.active():
		return
	_frozen = true
	if not mp.is_host:   # not by an order (mp_yard _order_load): whatever it was, the pile is the host's
		mp._rx_request_world.rpc_id(1)
		return
	mp.ui.notify(mp.t("new_pile_host"))
	await get_tree().create_timer(1.5).timeout
	while is_inside_tree() and _shaping():
		await get_tree().process_frame
	if not is_inside_tree():
		return
	for pid in mp.players.keys():
		_drop_needles_of(int(pid))
	# not under the new hay
	var zone: Variant = world.get("landing_zone")
	if is_instance_valid(zone) and zone.has_method("lift_loose"):
		zone.lift_loose(world.get("props"), world.get("live"), field)
	rebaseline()
	mp.resync_all()


# A new load is taking shape: what the pile shows meanwhile is nobody's digging.
func _shaping() -> bool:
	return is_instance_valid(world) and world.get("_receiving_load") == true


# Host: somebody (0: our own player) has ordered a load. It is ordered and paid for here and nowhere else.
func take_load(pay_now: bool, pid := 0) -> void:
	if _frozen or _shaping():
		return   # one is on its way to everybody
	var seed_before := GameState.run_seed
	world._deliver_new_pile(pay_now)   # up to its first wait
	if not _shaping():
		if mp.in_yard(pid):
			mp._rx_event.rpc_id(pid, "load_refused", {})
		return
	_tell_yard("load_comes")
	while is_inside_tree() and _shaping():
		await get_tree().process_frame
	if is_inside_tree() and GameState.run_seed == seed_before:
		_tell_yard("load_off")


func _tell_yard(kind: String) -> void:
	for pid in mp.players.keys():
		if mp.in_yard(int(pid)):
			mp._rx_event.rpc_id(int(pid), kind, {})


# Guest: the host's yard stands still while a load takes shape, and so does ours, as when one plays alone. What we did
# in that time would be lost or there twice.
var _load_held := 0
const LOAD_HELD_MS := 180000

func hold_for_load() -> void:
	if mp.is_host or _load_held != 0 or mp.in_ending():
		return
	if not _frozen:   # our last words: they are paid for
		_needle_tick()
		flush_builds_now()
		_flush_tech()
		_state_tick()
		mp.note_kit()
		if yard_sync != null:
			yard_sync._vac_said_at = -100000
			yard_sync._say_vac()
	if mp.ui._chat_box.visible:
		mp.ui._close_chat()
	mp.ui.close_panel()
	_frozen = true
	_load_held = Time.get_ticks_msec()
	Loading.show_screen("FIND THE NEEDLE", tr("SHAPING THE PILE"))
	get_tree().paused = true


func stands_still() -> bool:
	return _load_held != 0 or _shaping()


# without a new yard
func end_load_hold() -> void:
	if _load_held == 0:
		return
	_load_held = 0
	(Engine.get_main_loop() as SceneTree).paused = false
	mp._sound_on()
	Loading.hide_screen()


func load_off() -> void:
	if _load_held != 0:
		end_load_hold()
		mp._rx_request_world.rpc_id(1)   # we have missed what came meanwhile


# ---------------------------------------------------------------- loose needles
# Uncovered needles are physics bodies in LiveStrandManager.needles, tagged
# with meta "needle_index". Everyone sees a needle once someone uncovers it;
# picking it up claims it (it vanishes for the others) so it can only be
# handed in once. States per index: "free" (lying here), "held" (in our hand),
# "away" (someone else is holding it).

func _live() -> Node:
	return world.get("live")


# A needle in a hand or tucked into a building can be out of the tree for a moment, where its global
# position is an engine error and the origin.
func _npos(b: Variant) -> Vector3:
	var n := b as Node3D
	if n == null:
		return Vector3.ZERO
	return n.global_position if n.is_inside_tree() else n.position


func _needle_bodies() -> Dictionary:
	var out := {}
	var live := _live()
	if live == null:
		return out
	for b in live.get("needles"):
		if is_instance_valid(b) and not b.is_queued_for_deletion():
			var idx := int(b.get_meta("needle_index", -1))
			if idx >= 0:
				out[idx] = b
	return out


func _held_needle() -> int:
	var hand: Variant = player.get("hand") if is_instance_valid(player) else null
	if is_instance_valid(hand) and hand.has_method("held_needle_index"):
		return int(hand.held_needle_index())
	return -1


# Needles our player has: in the hand, in the vac, where the body goes along unseen, or on a blade.
func _held_needles() -> Dictionary:
	var out := {}
	var idx := _held_needle()
	if idx >= 0:
		out[idx] = true
	var vac: Variant = player.get("yard_vac") if is_instance_valid(player) else null
	var inside: Variant = vac.get("_needles") if is_instance_valid(vac) else null
	for b in inside if inside is Array else []:
		if is_instance_valid(b):
			out[int(b.get_meta("needle_index", -1))] = true
	# or on the spade or the fork
	for load in strands_sync._blade_loads(player) if strands_sync != null and is_instance_valid(player) else []:
		for id in load:
			var b := instance_from_id(id) as Node
			if b != null and b.has_meta("needle_index"):
				out[int(b.get_meta("needle_index"))] = true
	return out


const NEEDLE_MOVED_M := 0.6
var _told_at := {}   # host: needle -> where we last said it lies

func _needle_tick() -> void:
	var cur := _needle_bodies()
	var held := _held_needles()
	for idx in cur:
		_needle_put_at.erase(idx)
		_needle_wait.erase(idx)
		_lost_here.erase(idx)
		var st: String = _needles.get(idx, "")
		if st == "away":
			if held.has(idx):   # out of a socket that somebody else has just emptied: theirs
				_live().consume_needle(cur[idx])
			continue
		if st == "":
			# a new needle here: the host's own pile uncovered it, or one of our
			# tools lifted it out (the shovel does); either way everyone sees it
			if _is_fresh(idx):
				_fresh_out[idx] = GameState.type_of(idx)
			_needles[idx] = "free"
			st = "free"
			if mp.is_host:
				_needle_out("spawn", idx, _npos(cur[idx]), 0)
			else:
				mp.to_host(&"_rx_needle_req", ["spawn", idx, _npos(cur[idx]), _needle_type(idx), Vector3.ZERO])
		if held.has(idx) and st == "free":
			_needles[idx] = "held"
			_needle_claim(idx)
		elif mp.is_host and st == "free" and _told_at.has(idx) and _npos(cur[idx]).distance_to(_told_at[idx]) > NEEDLE_MOVED_M \
		and cur[idx].linear_velocity.length() < 0.2:
			_needle_out("spawn", idx, _npos(cur[idx]), 0)   # pushed or fallen since
		elif not held.has(idx) and st == "held":
			_needles[idx] = "free"
			if mp.is_host:
				_holder.erase(idx)
				_needle_out("spawn", idx, _npos(cur[idx]), 0, cur[idx].linear_velocity)
			else:
				mp.to_host(&"_rx_needle_req", ["drop", idx, _npos(cur[idx]), _needle_type(idx), cur[idx].linear_velocity])
	_numbers_seen = GameState.needle_positions.size()
	if mp.is_host and _numbers_said < _numbers_seen:
		mp._rx_needles_new.rpc(_numbers_said, _number_rows(_numbers_said))
		_numbers_said = _numbers_seen
	for idx in _needles.keys():
		if _needles[idx] == "away" or cur.has(idx) or _revealing.has(idx):
			continue
		var was: String = _needles[idx]
		_needles.erase(idx)
		if mp.is_host:
			# the host's copy is the one that counts
			_holder.erase(idx)
			_needle_out("gone", idx, Vector3.ZERO, 0)
		elif _lost_here.has(idx):
			# our copy of the stand took it: the host's game counts it as lost and buries another
			mp.to_host(&"_rx_needle_req", ["lost", idx, Vector3.ZERO, _needle_type(idx), Vector3(_lost_here[idx], 0, 0)])
			_lost_here.erase(idx)
		elif was == "held" or _in_a_socket(idx):
			# ours, and we used it up (handed it in, or it flew into a machine's socket)
			mp.to_host(&"_rx_needle_req", ["gone", idx, Vector3.ZERO, _needle_type(idx), Vector3.ZERO])
		else:
			# a loose needle vanished here only (our physics lost it): that is
			# no reason to take it off everybody, ask the host where it is
			if _needle_held_back(idx):
				_needles[idx] = was
				continue
			mp.to_host(&"_rx_needle_req", ["want", idx, Vector3.ZERO, _needle_type(idx), Vector3.ZERO])


var _lost_here := {}   # guest: needle -> why, since our own game has just lost it

func _on_needle_lost_here(_type: int, _paid: float, cause: int) -> void:
	if _is_client() and int(GameState.lost_index) >= 0:
		_lost_here[int(GameState.lost_index)] = cause


func _in_a_socket(idx: int) -> bool:
	for group in ["pulpers", "compressors", "pelletizers", "scanners", "papers", "briquette_presses", "wrappers", "boreholes", "robotic_arms", "piston_rakes", "hay_excavators", "skyline_cranes"]:
		var list: Variant = builds.get(group)
		for m in list if list is Array else []:
			if is_instance_valid(m) and m.has_meta(&"clock_needles") and m.get_meta(&"clock_needles").any(func(pair: Array) -> bool: return int(pair[0]) == idx):
				return true
	return false


# The game can refuse a needle it counts as there already, and we would ask the host for it on every
# tick. True: not now, the wait doubles with each refusal.
func _needle_held_back(idx: int) -> bool:
	var now := Time.get_ticks_msec()
	var w: Array = _needle_wait.get(idx, [0, 0])
	if now < w[0]:
		return true
	if not _needle_put_at.has(idx):
		return false
	# the game may add it at the end of the frame
	if now - _needle_put_at[idx] >= NEEDLE_PUT_CHECK_MS:
		_needle_put_at.erase(idx)
		var wait := clampi(w[1] * 2, NEEDLE_WAIT_MS, NEEDLE_WAIT_MAX_MS)
		_needle_wait[idx] = [now + wait, wait]
		mp.trace.note("needle %d: the game did not put it in (it counts it as there); asking again in %d s" % [idx, wait / 1000])
	return true


func _holder_of(idx: int) -> int:
	if _holder.has(idx):
		return int(_holder[idx])
	return 1 if mp.is_host and _held_needles().has(idx) else 0


# A needle the game buries again, or lets out of the cabinet, gets a new number on one PC. The host says each of its own,
# with the place: guests dig for it, and their detector and radar look for it.
var _numbers_said := 0   # host

func _number_rows(from: int) -> Array:
	var rows: Array = []
	for i in range(from, GameState.needle_positions.size()):
		rows.append([GameState.type_of(i), GameState.needle_positions[i], int(GameState.needle_taken[i]), GameState.needle_owed.has(i)])
	return rows


func on_needles_new(from: int, rows: Array) -> void:
	if _frozen or mp.is_host or from < 0 or rows.size() > NEW_NEEDLES_MAX or from - GameState.needle_positions.size() > NEW_NEEDLES_MAX:
		return
	for i in rows.size():
		var idx := from + i
		var r: Array = rows[i]
		if _is_fresh(idx):
			continue   # ours of the same number: the host's answer to our claim settles that
		while GameState.needle_positions.size() <= idx:
			GameState.needle_taken[GameState.register_needle(Vector3.ZERO, null, 0)] = 1
		GameState.needle_positions[idx] = r[1]
		GameState.needle_type[idx] = int(r[0])
		GameState.needle_taken[idx] = int(r[2])
		if bool(r[3]) and not GameState.needle_owed.has(idx):
			GameState.needle_owed.append(idx)
	# the host's word, no change of ours to tell
	var base: Variant = _st_base.get("needle_taken")
	if base is PackedByteArray:
		for idx in range(base.size(), GameState.needle_taken.size()):
			base.append(GameState.needle_taken[idx])
		for i in rows.size():
			if from + i < base.size():
				base[from + i] = GameState.needle_taken[from + i]
		_st_base["needle_taken"] = base


# but: who let it go, there it is under way already
func _needle_out(kind: String, idx: int, pos: Vector3, holder: int, vel := Vector3.ZERO, but := 0) -> void:
	if kind == "spawn":
		_told_at[idx] = pos
	else:
		_told_at.erase(idx)
	if but == 0:
		mp._rx_needle.rpc(kind, idx, pos, holder, _needle_type(idx), vel)
		return
	for pid in mp.players:
		if pid != 1 and pid != but:
			mp._rx_needle.rpc_id(pid, kind, idx, pos, holder, _needle_type(idx), vel)


# We picked a needle up. The host decides: first come, first served.
# Two who take a needle out of a cabinet at the same moment give it the same number. The first to be heard keeps it, the
# other one's goes back into the stock.
var _fresh_out := {}   # number -> kind: ours out of the cabinet, the host has not answered yet
var _numbers_seen := 0   # how many needle numbers there were at our last look

func _is_fresh(idx: int) -> bool:
	return _fresh_out.has(idx) or (idx >= _numbers_seen and idx == _held_needle() and GameState.needle_out.has(idx))


func _give_back_twin(idx: int, type: int) -> void:
	if not _is_fresh(idx):
		return
	GameState.return_needle(int(_fresh_out.get(idx, GameState.type_of(idx))))
	_fresh_out.erase(idx)
	if type >= 0 and idx < GameState.needle_type.size():
		GameState.needle_type[idx] = type % FROM_CABINET
	mp.trace.note("needle %d is somebody else's too: ours is back in the cabinet" % idx)


func _needle_claim(idx: int) -> void:
	if not mp.is_host:
		mp.to_host(&"_rx_needle_req", ["claim", idx, Vector3.ZERO, _needle_type(idx), Vector3.ZERO])
		return
	var h := int(_holder.get(idx, 0))
	if h != 0 and h != 1:
		# a guest's claim got here first: it is theirs
		_give_back_twin(idx, -1)
		_apply_needle("claim", idx, Vector3.ZERO, h)
		return
	_fresh_out.erase(idx)
	_holder[idx] = 1
	_needle_out("claim", idx, Vector3.ZERO, 1)


# Host: what a guest says happened to a needle.
func on_needle_req(sender: int, kind: String, idx: int, pos: Vector3, type: int, vel := Vector3.ZERO) -> void:
	# with a new pile in we wait, but a needle handed in meanwhile is in the stock already
	if idx < 0 or (_frozen and not kind in ["gone", "lost"]):
		return
	_know_needle(idx, type)
	var h := _holder_of(idx)
	match kind:
		"claim":
			if h != 0 and h != sender:
				# somebody else has it: tell the guest who, so it lets go
				mp._rx_needle.rpc_id(sender, "claim", idx, Vector3.ZERO, h, _needle_type(idx), Vector3.ZERO)
				return
			_give_back_twin(idx, type)
			_holder[idx] = sender
			_apply_needle("claim", idx, Vector3.ZERO, sender)
			_needle_out("claim", idx, Vector3.ZERO, sender)
		"drop":
			if h != sender:
				return
			_holder.erase(idx)
			_apply_needle("spawn", idx, pos, 0, vel)
			_needle_out("spawn", idx, pos, 0, vel, sender)
		"gone":
			if h != sender and h != 0:
				return
			_holder.erase(idx)
			_apply_needle("gone", idx, Vector3.ZERO, 0)
			if type < FROM_CABINET:
				_note_cabinet(idx, false)   # handed in, not only put into something
			_needle_out("gone", idx, Vector3.ZERO, 0)
		"lost":
			# nobody holds it and it is not here: our own stand has taken it, or another guest's was first
			if h != sender and (h != 0 or not _needle_bodies().has(idx)):
				return
			_holder.erase(idx)
			_apply_needle("gone", idx, Vector3.ZERO, 0)
			_needle_out("gone", idx, Vector3.ZERO, 0)
			# (what the stand paid for it comes with the guest's money)
			GameState.lose_needle(idx, GameState.type_of(idx), 0.0, int(vel.x))
		"spawn":
			if h != 0 or _needle_bodies().has(idx):
				return
			_apply_needle("spawn", idx, pos, 0)
			_needle_out("spawn", idx, pos, 0)
		"want":
			var body: Variant = _needle_bodies().get(idx)
			if h != 0:
				mp._rx_needle.rpc_id(sender, "claim", idx, Vector3.ZERO, h, _needle_type(idx), Vector3.ZERO)
			elif body != null:
				mp._rx_needle.rpc_id(sender, "spawn", idx, _npos(body), 0, _needle_type(idx), Vector3.ZERO)
			else:
				mp._rx_needle.rpc_id(sender, "gone", idx, Vector3.ZERO, 0, _needle_type(idx), Vector3.ZERO)


# A needle taken out of the cabinet gets a new number on that PC only. Back in there it is no new find, whoever brings
# it: the game keeps a list of these, so a needle's type says over the wire that it is on it.
const NEW_NEEDLES_MAX := 1000
const FROM_CABINET := 1000

func _needle_type(idx: int) -> int:
	var out: Variant = GameState.get("needle_out")
	return GameState.type_of(idx) + (FROM_CABINET if out is PackedInt32Array and out.has(idx) and not _lent.has(idx) else 0)


# Host: a needle in a guest's hand has no body here, and the game's save knows neither where it is nor that it is out: it
# would be gone. On the list of those out of the cabinet it goes into the stock when that save is loaded.
var _lent := {}   # number -> true: on that list for this only

func _lend(idx: int, on: bool) -> void:
	if on == _lent.has(idx) or not mp.is_host or not "needle_out" in GameState:
		return
	if not on:
		_lent.erase(idx)
		_note_cabinet(idx, false)
	elif not GameState.needle_out.has(idx):
		_lent[idx] = true
		_note_cabinet(idx, true)


func _note_cabinet(idx: int, on: bool) -> void:
	var out: Variant = GameState.get("needle_out")
	if not out is PackedInt32Array or out.has(idx) == on:
		return
	if on:
		out.append(idx)
	else:
		out.remove_at(out.find(idx))
	GameState.set("needle_out", out)


# ours: the host's answer to our own claim, we may have handed it in since
func _know_needle(idx: int, type: int, ours := false) -> void:
	if type < 0 or idx - GameState.needle_positions.size() > NEW_NEEDLES_MAX:
		return
	while GameState.needle_positions.size() <= idx:
		var i: int = GameState.register_needle(Vector3.ZERO, null, type % FROM_CABINET)
		GameState.needle_taken[i] = 1
	if type >= FROM_CABINET and not ours:
		_note_cabinet(idx, true)


var _needle_news := {}   # guest: needles we heard of before the full sync was here

func on_needle(kind: String, idx: int, pos: Vector3, holder: int = 0, type := -1, vel := Vector3.ZERO) -> void:
	if _frozen:
		return
	if _sync_due and _is_client():
		_needle_news[idx] = true
	_know_needle(idx, type, holder == multiplayer.get_unique_id())
	if kind == "gone" and type < FROM_CABINET:
		_note_cabinet(idx, false)
	if kind == "claim":
		if holder != multiplayer.get_unique_id():
			_give_back_twin(idx, type)
		_fresh_out.erase(idx)
	_apply_needle(kind, idx, pos, holder, vel)


var _away_with := {}   # needle index -> who has it in the hand

func _apply_needle(kind: String, idx: int, pos: Vector3, holder: int, vel := Vector3.ZERO) -> void:
	var live := _live()
	if live == null:
		return
	_lend(idx, false)
	var me := multiplayer.get_unique_id()
	var body: RigidBody3D = _needle_bodies().get(idx)
	match kind:
		"spawn":
			if _held_needles().has(idx):
				return  # our claim is on its way; the host will settle it
			if body != null:
				body.global_position = pos
				body.linear_velocity = vel
			elif _needle_leaving(live, idx):
				# the game still counts the old body, freed this frame, and would refuse a new one
				_reveal_soon(idx, pos)
			else:
				var made: RigidBody3D = live.reveal_needle(idx, pos)
				if made != null:
					made.linear_velocity = vel
				if not mp.is_host:
					_needle_put_at[idx] = Time.get_ticks_msec()
			_needles[idx] = "free"
		"claim":
			if holder == me:
				_needles[idx] = "held"
				return
			# someone else holds it. If we grabbed it too, we were second: it
			# leaves our hand as well, so it can only be handed in once
			if body != null:
				live.consume_needle(body)
			_needles[idx] = "away"
			_away_with[idx] = holder
			_lend(idx, true)
			return
		"gone":
			if body != null:
				live.consume_needle(body)
			_needles.erase(idx)


func _needle_leaving(live: Object, idx: int) -> bool:
	for b in live.get("needles"):
		if is_instance_valid(b) and b.is_queued_for_deletion() and int(b.get_meta("needle_index", -1)) == idx:
			return true
	return false


var _revealing := {}

func _reveal_soon(idx: int, pos: Vector3) -> void:
	_revealing[idx] = true
	await _reveal_later(idx, pos)
	_revealing.erase(idx)


func _reveal_later(idx: int, pos: Vector3) -> void:
	for i in 3:
		await get_tree().process_frame
		var live := _live()
		if live == null or _frozen:
			return
		if _needles.get(idx) != "free" or _needle_bodies().has(idx):
			return
		if not _needle_leaving(live, idx):
			live.reveal_needle(idx, pos)
			return


# A guest left while holding a needle: put it down where they were standing, so
# it is not lost to everybody.
func _drop_needles_of(pid: int) -> void:
	for idx in _holder.keys():
		if int(_holder[idx]) != pid:
			continue
		_holder.erase(idx)
		# the avatar is already gone by now, so use the last pose we had
		var at: Vector3 = GameState.needle_positions[idx] if idx < GameState.needle_positions.size() else Vector3.ZERO
		if _last_at.has(pid):
			at = (_last_at[pid] as Vector3) + Vector3.UP * 0.4
		_apply_needle("spawn", idx, at, 0)
		_needle_out("spawn", idx, at, 0)


# ---------------------------------------------------------------- events / toasts

func _on_needle_found(_index: int, _pos: Vector3) -> void:
	if mp.active() and not _frozen:
		mp._rx_event.rpc("needle", {})


func on_event(id: int, kind: String, data: Dictionary) -> void:
	match kind:
		"needle":
			toast(mp.t("needle_found") % mp.player_name(id))
		"cheated":
			mp.on_guest_cheated(id)
		"hatch_hay":
			if machines_sync != null:
				machines_sync.on_hatch_hay(data)
		_:
			if yard_sync != null:
				yard_sync.on_event(id, kind, data)


func toast(text: String, seconds: float = 3.5) -> void:
	var hud: Variant = world.get("hud")
	if is_instance_valid(hud) and hud.has_method("show_toast"):
		hud.show_toast(text, seconds)
	else:
		mp.ui.notify(text)
