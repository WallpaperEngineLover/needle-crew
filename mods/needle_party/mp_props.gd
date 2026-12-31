extends Node

# Loose item replication.
#
# Every prop in the yard gets an id. The peer that made it owns it and is the
# only one that sends its movement; everyone else keeps a frozen copy that
# follows along. Picking up an item somebody else owns takes it over.
#
# The host is the reference: a joining client throws its own props away and
# rebuilds the list the host sends.

const MOVE_TICK := 0.1
const STATE_TICK := 1.0
const CENSUS_TICK := 6.0
const MOVE_EPS := 0.005
const BASIS_EPS := 0.01
const MOVE_BUDGET := 120   # items a tick
const MOVE_PACKET := 27    # MOVE_ROW bytes each: Steam cuts what is over about 1130 bytes in two, and then either half lost loses all
const MOVE_ROW := 40       # bytes, written by _put_row
const FAR_MOVE_M := 35.0   # nobody within this: fewer updates, the playback fills them in
const FAR_MOVE_MS := 280
const FLY_OFF_M := 0.06    # an item in flight is told again when it is this far off the path the others see ...
const FLY_OFF_TURN := 0.25 # ... or turned this far off it (rad) ...
const FLY_AGAIN_MS := 300  # ... or after this long
const FLY_TICK := 0.033    # looked at this often: a bounce has to be there before they show it
const FLY_STEP := 0.02     # s: it is drawn a physics step early or late, that is not off its path
const FLY_REPEAT := 2      # moves sent in any case after it left the path: one can get lost
const REST_BUDGET := 60
const STATE_BUDGET := 40
const RESET_BATCH := 30
const SMOOTH := 16.0
# tool items and the avatar tool that draws them, see _hide_held_tools
const TOOL_ITEMS := {"spade": 1, "pitchfork": 2, "broom": 3, "sand_shovel": 4,
	"metal_detector": 5, "yard_vac": 6}
const HELD_TICK := 0.2
# pushed with both hands, the owner's farmer draws them, see _hand_barrows
const PUSHED_ITEMS := {"wheelbarrow": true}

var mp: Node
var world: Node
var props: Node

var _by_id := {}     # mp id -> Carryable
var _owner := {}     # mp id -> peer id
var _sent := {}      # mp id -> last transform we broadcast
var _hash := {}      # mp id -> hash of the last state we broadcast
var _goal := {}      # mp id -> transform a remote copy is easing towards
var _want := {}      # mp id -> peer we expect it from
var _next := 0
var _ready_map := false
var _busy := false   # we are the ones touching the prop list, do not echo it
var _move_t := 0.0
var _state_t := 0.0
var _census_t := 0.0
var _held_t := 0.0
var _hidden := {}   # mp id -> the layer a hidden copy had, while it is hidden
var _off_truck := {}   # mp id -> the layer a carried copy had, while the truck is not to see it
var _held := {}     # mp id -> true while its owner says they're carrying it
var _pushed := {}   # mp id -> avatar placing that copy in its hands
var _boarded := {}  # mp id -> where one of ours got on a belt, guest only
var _belt_t := 0.0
var _handed := {}   # mp id -> when we handed it to the host's belt, guest only
var _poured := {}   # mp id -> when we last poured towards this container
var _taken_at := {} # mp id -> when another player last took it over


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	props = world.get("props")
	if not is_instance_valid(props):
		return
	props.item_added.connect(_on_added)
	props.item_removed.connect(_on_removed)
	var carry: Variant = _carry_tool()
	if carry != null:
		carry.carry_changed.connect(_on_carry_changed)
	session_started()


func _player() -> Variant:
	var pl: Variant = world.get("player") if is_instance_valid(world) else null
	return pl if is_instance_valid(pl) else null


func _belts() -> Node:
	return mp.world_sync.belts_sync if mp.world_sync != null else null


# The host can also open a session from inside a world, after this node is up.
func session_started() -> void:
	if mp.is_host and not _ready_map:
		_adopt_all()
		_ready_map = true


# Over the item cap a guest's game would fold away the only items it may touch, the guest's own. Only
# the host keeps the floor tidy: the cap is lifted while we are a guest and put back when we leave.
const NO_CAP := 1000000
var _cap_was: Variant = null
const PILE_CAPS := ["tuft_cap", "scrap_cap"]
var _pile_caps_were := {}

# Every frame: the host's rules set the cap again whenever one of them changes.
func _lift_floor_cap() -> void:
	var cfg := get_node_or_null("/root/Cfg")
	if cfg == null or cfg.get("prop_cap") == null or int(cfg.get("prop_cap")) == NO_CAP:
		return
	_cap_was = cfg.get("prop_cap")
	cfg.set("prop_cap", NO_CAP)
	for f in PILE_CAPS:
		if cfg.get(f) != null:
			_pile_caps_were[f] = cfg.get(f)
			cfg.set(f, NO_CAP)
	# nor may our belts drop the host's loads
	if cfg.get("belt_decay") == true:
		_pile_caps_were["belt_decay"] = true
		cfg.set("belt_decay", false)


# Over the floor cap the host's game folds loose items away but for the ones near its own player. So
# the host puts the game's "on hold" mark, which the clean-up skips, on items near every other player
# and renews it while they stay near.
const KEEP_TICK := 0.5
const HOLD_META := "hold_until"   # LiveStrandManager.META_HOLD_UNTIL (not in every build)
const KEEP_M := 12.0       # Cfg.PROP_KEEP_DIST
const KEEP_HOLD_S := 1.5   # outlasts a few ticks; lapses on its own once nobody is near
var _keep_t := 0.0
# The Forcetron passes over an item on hold, so what the host's Forcetron can reach gets no mark and
# loses ours (_kept), never a hold the game set itself. The keep distance around the host spares it.
const KEEP_FORCE_CONE := 0.5     # wider than FORCE_CONE: the game's own cone is not known
var _kept := {}   # mp id -> the hold_until we last put on it
var keep_spared := 0   # test counter: marks left off or taken off for the host's Forcetron

# Before the floor is cleared on somebody's word: our marks are for the clean-up nobody asked for.
func drop_marks() -> void:
	for id in _kept:
		var it: Variant = _by_id.get(id)
		if is_instance_valid(it) and is_equal_approx(float(it.get_meta(HOLD_META, 0.0)), float(_kept[id])):
			it.remove_meta(HOLD_META)
	_kept.clear()


func _keep_near_players() -> void:
	var spots: Array = mp.world_sync.watcher_spots()
	if spots.is_empty() and _kept.is_empty():
		return
	# a machine cannot push a bale on hold out of its way: only while the clean-up has something to fold
	if _by_id.size() <= int(Cfg.prop_cap):
		spots = []
	var aim := _force_aim()
	var until := _yard_now() + KEEP_HOLD_S
	var r2 := KEEP_M * KEEP_M
	for id in _kept.keys():
		if not _by_id.has(id):
			_kept.erase(id)
	for id in _by_id:
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_inside_tree() or it is HayTuft:   # piles have a clean-up of their own
			continue
		var at: Vector3 = it.global_position
		if not aim.is_empty() and _in_force_reach(at, aim):
			if _kept.has(id):
				if is_equal_approx(float(it.get_meta(HOLD_META, 0.0)), float(_kept[id])):
					it.remove_meta(HOLD_META)
				_kept.erase(id)
				keep_spared += 1
			continue
		for p in spots:
			if at.distance_squared_to(p) <= r2:
				# never shorten a longer hold the game set itself
				if float(it.get_meta(HOLD_META, 0.0)) < until:
					it.set_meta(HOLD_META, until)
					_kept[id] = until
				break


# [eye, look] of the host's own player while its Forcetron is out; empty otherwise.
func _force_aim() -> Array:
	var tool: Variant = _forcetron()
	if tool == null or not tool.has_method("is_active") or not bool(tool.call("is_active")):
		return []
	var pl: Variant = _player()
	if not pl.has_method("eye_position") or not pl.has_method("look_direction"):
		return []
	return [pl.call("eye_position"), pl.call("look_direction")]


func _in_force_reach(at: Vector3, aim: Array) -> bool:
	var to: Vector3 = at - aim[0]
	var d := to.length()
	return d <= _force_reach() + 1.0 and (d < 0.01 or to.normalized().dot(aim[1]) >= KEEP_FORCE_CONE)


# ---------------------------------------------------------------- game functions by name
# Some game builds lack functions the mod calls (the demo has no BeltRun.kind_of_item()), and naming
# one directly keeps this whole file from loading there.
static var _statics := {}   # "Class.method" -> the class (a Script) when it has it, else null

static func _static_of(cls: Variant, key: String, method: String) -> Variant:
	var k := key + "." + method
	if not _statics.has(k):
		var found: Variant = null
		if cls is Script:
			for f in cls.get_script_method_list():
				if String(f.get("name", "")) == method:
					found = cls
					break
		_statics[k] = found
	return _statics[k]


static var _yard_clock: Variant = false   # false = not looked up yet

# the game's own clock (YardClock.seconds()), or ours where a build has none
func _yard_now() -> float:
	if typeof(_yard_clock) == TYPE_BOOL:
		_yard_clock = mp._game_class("YardClock")
	if _yard_clock != null and _static_of(_yard_clock, "YardClock", "seconds") != null:
		return float(_yard_clock.call("seconds"))
	return float(Time.get_ticks_msec()) / 1000.0


static func _kind_of_item(item_id: String, state: Dictionary) -> int:
	var c: Variant = _static_of(BeltRun, "BeltRun", "kind_of_item")
	return int(c.call("kind_of_item", item_id, state)) if c != null else -1


static func _record_where(seq: int) -> Dictionary:
	var c: Variant = _static_of(BeltPath, "BeltPath", "record_where")
	return c.call("record_where", seq) if c != null else {}


static func _record_in(at: Vector3, r: float) -> Dictionary:
	var c: Variant = _static_of(BeltPath, "BeltPath", "record_in")
	return c.call("record_in", at, r) if c != null else {}


# The number of a belt row within SINK_ROW_R of a spot, -1 for none.
static func _row_near(at: Vector3) -> int:
	var hit := _record_in(at, SINK_ROW_R)
	return int(hit["record"].get("seq", -1)) if hit.has("record") else -1


static func _is_rider(rb: RigidBody3D) -> bool:
	var c: Variant = _static_of(BeltPath, "BeltPath", "is_rider")
	return bool(c.call("is_rider", rb)) if c != null else false


static func _release_rider(rb: RigidBody3D) -> void:
	var c: Variant = _static_of(BeltPath, "BeltPath", "release")
	if c != null:
		c.call("release", rb)


# Player.Tool.<name>, or -999 (no tool is that) where a build has no such tool
static var _tools: Variant = null

static func _tool(name: String) -> int:
	if _tools == null:
		var m: Dictionary = (Player as Script).get_script_constant_map() if Player is Script else {}
		_tools = m.get("Tool", {}) if m.get("Tool") is Dictionary else {}
	return int(_tools.get(name, -999))


# `o is <name>` for a game class a build may not have (by its script and the ones it extends)
static func _is_a(o: Variant, cname: String) -> bool:
	if not is_instance_valid(o):
		return false
	var sc: Variant = o.get_script()
	while sc is Script:
		if String(sc.get_global_name()) == cname:
			return true
		sc = sc.get_base_script()
	return false


func _restore_floor_cap() -> void:
	if _cap_was == null:
		return
	# as the game quits we are out of the tree, so no absolute path
	var ml := Engine.get_main_loop()
	var cfg: Node = ml.root.get_node_or_null("Cfg") if ml is SceneTree else null
	# leaving a session has put the player's own cap back before this, _cap_was is the host's
	if cfg != null and int(cfg.get("prop_cap")) == NO_CAP:
		cfg.set("prop_cap", _cap_was)
		for f in _pile_caps_were:
			if f == "belt_decay" or int(cfg.get(f)) == NO_CAP:
				cfg.set(f, _pile_caps_were[f])
	_pile_caps_were.clear()
	_cap_was = null


func shutdown() -> void:
	_restore_floor_cap()
	if not is_instance_valid(props):
		return
	if props.item_added.is_connected(_on_added):
		props.item_added.disconnect(_on_added)
	if props.item_removed.is_connected(_on_removed):
		props.item_removed.disconnect(_on_removed)
	var carry: Variant = _carry_tool()
	if carry != null and carry.carry_changed.is_connected(_on_carry_changed):
		carry.carry_changed.disconnect(_on_carry_changed)
	for id in _by_id:
		var it: Variant = _by_id[id]
		if is_instance_valid(it):
			_release(it)
			if _hidden.has(id):
				it.collision_layer = int(_hidden[id])
				it.visible = true
			if _off_truck.has(id):
				it.collision_layer = int(_off_truck[id])
	for id in _pushed:
		if is_instance_valid(_pushed[id]):
			_pushed[id].push_item(null)
	_pushed.clear()
	for it in _sinking.keys():
		if is_instance_valid(it) and it.is_inside_tree():
			_remove_copy(it)
	_sinking.clear()
	_boarded.clear()
	_late_boards.clear()
	for g in _rp_wait.keys():
		if is_instance_valid(g):
			g.queue_free()
	_rp_wait.clear()
	_rp_shown.clear()
	# hosted once more, this yard numbers its items anew
	for it in props.items:
		if is_instance_valid(it):
			for key in ["mp_id", "mp_told", "mp_due"]:
				if it.has_meta(key):
					it.remove_meta(key)
	for d in _item_tables():
		d.clear()


func _carry_tool() -> Variant:
	var pl: Variant = _player()
	var c: Variant = pl.get("carry") if pl != null else null
	return c if is_instance_valid(c) and c.has_signal("carry_changed") else null


# The carry tool keeps the item it aims at for a few frames and asks for its position in each, an
# engine error once the item is out of the tree. So it aims at nothing until it looks again.
func _carry_forgets(item: Node) -> void:
	var c: Variant = _carry_tool()
	if c == null or not ("_target" in c) or not c.has_method("_set_target"):
		return
	if c.get("_target") == item:
		c.call("_set_target", null)


func _me() -> int:
	return multiplayer.get_unique_id()


func _new_id() -> int:
	_next += 1
	return (_me() << 31) | (_next & 0x7FFFFFFF)


# ------------------------------------------------------------------ bookkeeping

func _adopt_all() -> void:
	for item in props.items:
		if is_instance_valid(item) and not item.has_meta("mp_id"):
			_adopt(item, _new_id(), _me())


func _adopt(item: Node, id: int, owner: int) -> void:
	# The counter starts over with every world load, but after a resync the host still lists items we
	# made before it: count on from the highest of ours, or a new item takes an old one's id.
	if id >> 31 == _me():
		_next = maxi(_next, id & 0x7FFFFFFF)
	item.set_meta("mp_id", id)
	_by_id[id] = item
	_owner[id] = owner
	_want.erase(id)
	if owner == _me():
		_release(item)
	else:
		_puppet(item)


# Everything kept per item, by mp id.
func _item_tables() -> Array[Dictionary]:
	return [_by_id, _owner, _sent, _sent_at, _told_flight, _hash, _held, _hidden, _off_truck, _carrying, _flying, _poured,
		_goal, _track, _behind, _shown_at, _apart, _rides]


func _forget(id: int) -> void:
	for d in _item_tables():
		d.erase(id)


func _end_playback(id: int) -> void:
	_goal.erase(id)
	_track.erase(id)
	_behind.erase(id)
	_shown_at.erase(id)
	_apart.erase(id)


# A copy owned by somebody else: no physics of its own, and off limits to the
# yard cleaner and to the machines that go looking for loose hay.
func _puppet(item: Node) -> void:
	if not item.has_meta("mp_copy"):
		_note_told(item)
	item.set_meta("mp_copy", true)
	if item.has_method("claim") and "on_hay" in item:
		item.claim()   # scrap out of the pile sinks after a while: only its owner's does
	if "_blocks" in item and not item.get("_blocks").is_empty():
		_leave_blocks(item)
	item.set_meta(PropManager.META_CLAIM, get_instance_id())
	item.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	item.freeze = true
	item.set_physics_process(false)
	# a new hay tuft has no collision layer until its own physics tick gives it back, and that tick is
	# off on a copy: nobody could aim at it
	if item is HayTuft and float(item.get("_emerging")) > 0.0:
		item.set("_emerging", 0.0)
		item.collision_layer = int(item.get("_emerge_layer"))
		item.collision_mask = int(item.get("_emerge_mask"))


# Moving a frozen body by its transform alone leaves its collision shape behind, so tell the physics
# server as well, the way the game does in Carryable.warp().
func _place(item: Node, xform: Transform3D) -> void:
	PhysicsServer3D.body_set_state(item.get_rid(),
		PhysicsServer3D.BODY_STATE_TRANSFORM, xform)
	item.global_transform = xform


func _release(item: Node) -> void:
	if not item.has_meta("mp_copy"):
		return
	item.remove_meta("mp_copy")
	if item.has_meta(PropManager.META_CLAIM) \
	and int(item.get_meta(PropManager.META_CLAIM)) == get_instance_id():
		item.remove_meta(PropManager.META_CLAIM)
	item.set_physics_process(true)
	# the game carries an item in a hand as a kinematic body, static it sweeps through things
	if item.is_held():
		item.freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
	else:
		item.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		item.freeze = false


func _mine(id: int) -> bool:
	return int(_owner.get(id, 0)) == _me()


# How an item moves and what it holds is by its last owner's word: that goes with the owner.
func _set_owner(id: int, owner: int) -> void:
	if _pushed.has(id) and _owner.get(id) != owner:
		var av: Variant = _pushed[id]   # or the farmer goes on holding it where it is not any more
		_pushed.erase(id)
		if is_instance_valid(av):
			av.push_item(null)
	_rides.erase(id)
	_owner[id] = owner
	_end_playback(id)
	_held.erase(id)
	_sent.erase(id)
	_hash.erase(id)


# It is ours from now on, and everybody hears it.
func _claim(id: int, it: Variant) -> void:
	if is_instance_valid(it) and it.has_method("takes_blocks") and bool(it.call("takes_blocks")):
		_claim_blocks(it)
	if is_instance_valid(it) and it is HayTuft and not _mine(id):
		_note_fill(id, it)
	_set_owner(id, _me())
	if is_instance_valid(it):
		_release(it)
	mp._rx_prop_claim.rpc(id)


# Host only. A guest's item is sitting in a machine's mouth. A machine does not touch a frozen copy
# of somebody else's, so take it over: the machine swallows it on its own tick, and the delete goes
# out like any other.
func host_take(item: Variant) -> bool:
	if not mp.is_host or not is_instance_valid(item):
		return false
	if not (item is Node) or not item.has_meta("mp_id"):
		return false
	var id := int(item.get_meta("mp_id"))
	# theirs to carry for as long as they are carrying it
	if _mine(id) or bool(_held.get(id, false)) or (_rides.has(id) and bool(_held.get(_rides[id][0], false))):
		return false
	_iev(id, "handover", item, " to=host via=mouth")
	_claim(id, item)
	return true


# ------------------------------------------------------------------ local events

# The game waits for the factory's step in the middle of taking an item out of the yard. What a machine throws
# out in that step does not get into the tree, only on the game's list.
func _put_in_yard(item: Variant) -> void:
	if is_instance_valid(item) and is_instance_valid(props) and item.get_parent() == null and props.items.has(item):
		# its _ready comes only now and undoes the throw's collision check and an ingot's glow
		var fast: bool = item.continuous_cd
		props.add_child(item)
		item.continuous_cd = fast
		if "_glowing" in item:
			item._glowing = false
			item._apply_heat()
		mp.trace.note("item put into the yard late: %s" % item.item_id)


func _on_added(item: Node) -> void:
	if item.get_parent() == null:
		_put_in_yard.call_deferred(item)
	if not _ready_map and not _busy and mp.active() and not mp.is_host and not item.has_meta("mp_id"):
		_early.append(item)
	if leaving or _busy or not _ready_map or item.has_meta("mp_id"):
		return
	# the game can add an item to its list that could not get into the tree yet
	if not item.is_inside_tree():
		if not item.tree_entered.is_connected(_on_added.bind(item)):
			item.tree_entered.connect(_on_added.bind(item), CONNECT_ONE_SHOT)
		return
	var id := int(item.get_meta("mp_due", 0))   # said already, see take_let_out
	if id == 0:
		id = _new_id()
	_adopt(item, id, _me())
	_sent[id] = item.global_transform
	var st := _state_of(item)
	_hash[id] = st.hash()
	mp._rx_prop_add.rpc(id, String(item.item_id), item.global_transform, st)
	_let_out.append([_kind_of_item(String(item.item_id), item.to_state()), item.global_position, Time.get_ticks_msec(), item.get_instance_id(), Engine.get_process_frames(), int(item.needle_index), id])
	if _let_out.size() > _let_out_most:   # (a whole hall can come down in one frame)
		var now := Time.get_ticks_msec()
		_let_out = _let_out.filter(func(e: Array) -> bool: return now - e[2] < LET_OUT_MS or mp.world_sync.laid_frames.has(e[4]))
		_let_out_most = maxi(500, _let_out.size() * 2)
	# Belt contents are records: taking one off a belt makes a new item in our hand, and the host's
	# belt has to lose the record too, or it exists twice. Only the record we aimed at: an item of its
	# kind, made where it was. Other items can be made in the same moment.
	var took := false
	if not mp.is_host and Time.get_ticks_msec() - _aim_at <= AIM_MS:
		var k := _kind_of_item(String(item.item_id), item.to_state())
		var aim_at: Variant = _aim.get("at")
		took = k != NOT_A_RIDE and k == int(_aim.get("kind", NOT_A_RIDE)) and aim_at is Vector3 \
			and item.global_position.distance_to(aim_at) <= AIM_NEAR_M and _row_is_gone(_aim)   # or a pile has formed beside it
	var from := _aim
	if not mp.is_host and not took and _takes_rows():
		var row := _row_that_went(_kind_of_item(String(item.item_id), item.to_state()), item.global_position)
		if not row.is_empty():
			from = row
			took = true
	_iev(id, "spawn", item, (" from=belt seq=%d" % int(from.get("seq", -1))) if took else "")
	if took:
		_let_out.pop_back()   # said by itself
		mp.trace.act("ev=belt_take id=%d kind=%s seq=%d" % [_iid(id), item.item_id, int(from.get("seq", -1))])
		_say_row_taken(id, from)
		_aim_at = -100000


# Items made here a moment ago, [kind, where, msec, instance id, frame, needle]: what a belt let out as it was taken
# down is among them.
var _let_out_most := 500
var _let_out: Array = []
const LET_OUT_MS := 1500

# Host: a guest's game has let out a load that has just fallen off the same belt here. One of the two goes.
func take_fallen(kind: int, at: Vector3, needle: int, strands := -1) -> bool:
	var now := Time.get_ticks_msec()
	for i in range(_let_out.size() - 1, -1, -1):
		var e: Array = _let_out[i]
		if now - e[2] >= LET_OUT_MS:
			break
		var it: Variant = instance_from_id(e[3])
		if e[0] == kind and e[5] == needle and e[1].distance_to(at) < FALLEN_M and is_instance_valid(it) and it.has_meta("mp_id") and _mine(int(it.get_meta("mp_id"))) and not it.is_held() \
		and mp.world_sync.same_heap(strands, _strands_in(it)):
			_let_out.remove_at(i)
			_props_remove(it)
			return true
	return false


const BESIDE_BELT_M := 1.5
const BESIDE_END_M := 4.0   # a junction there can turn, and lets go of what is on its other arms
const BESIDE_M := 5.0       # at any height: a hay lift

const HOLDS_NOTHING := ["platform", "roof", "wall", "support_leg", "stair", "railing", "fixture", "decoration", "belt_pole", "power_pole",
	"candle", "yard_light", "light_panel", "work_lamp", "paint_board", "needle_cabinet", "power_box", "switch_box", "wall_outlet", "yard_fan",
	"water_main", "underground_pipe", "water_splitter", "pipe_pump", "pipe_valve", "bubba_statue", "belt_gate", "belt_meter", "needle_radar"]

func _beside(at: Vector3, rows: Array) -> bool:
	return rows.any(func(d: Dictionary) -> bool:
		if HOLDS_NOTHING.has(d.get("type")):
			return false
		if d.get("a") is Vector3 and d.get("b") is Vector3:
			return at.distance_to(Geometry3D.get_closest_point_to_segment(at, d["a"], d["b"])) < BESIDE_BELT_M \
				or minf(at.distance_to(d["a"]), at.distance_to(d["b"])) < BESIDE_END_M
		return d.get("position") is Vector3 and Vector2(at.x - d["position"].x, at.z - d["position"].z).length() < BESIDE_M)


func _strands_in(it: Variant) -> int:
	return int(it.hay_strands()) if is_instance_valid(it) and it.has_method("hay_strands") else -1


# Host: nothing here has been given up for what a guest's belt or machine let out: it was only on their copy.
func drop_let_out(id: int) -> void:
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it):
		if id != 0:
			_dead_note(id)   # still on its way
	elif not in_hands(it):
		mp.trace.note("a load only a guest's copy had: %s goes" % it.item_id)
		_props_remove(it)


func has_needle(idx: int, but: int) -> bool:
	return props.items.any(func(it: Variant) -> bool: return is_instance_valid(it) and int(it.needle_index) == idx and int(it.get_meta("mp_id", 0)) != but)


const FALLEN_M := 3.0

# rows: the pieces of that change. A heap that has formed by itself in that frame lies elsewhere.
func take_let_out(rows: Array) -> Array:
	var laid: Dictionary = mp.world_sync.laid_frames   # made in the very frame of a change: no bale out of a hand
	var out: Array = _let_out.filter(func(e: Array) -> bool: return e[0] != NOT_A_RIDE and laid.has(e[4]) and _beside(e[1], rows)).map(func(e: Array) -> Array: return [e[0], e[1], e[5], e[6], _strands_in(instance_from_id(e[3]))])
	laid.clear()
	_let_out.clear()
	for it in props.items if _ready_map else []:   # what the game has not got into the yard yet
		if is_instance_valid(it) and not it.has_meta("mp_id") and not _early.has(it):
			var kind := _kind_of_item(String(it.item_id), it.to_state())
			if kind != NOT_A_RIDE:
				if not it.has_meta("mp_due"):
					it.set_meta("mp_due", _new_id())
				out.append([kind, it.global_position if it.is_inside_tree() else it.position, int(it.needle_index), int(it.get_meta("mp_due"))])
	return out


# The host's number for the record we took (our belt may have it under its own, see
# mp_belts.host_seq_for); -1 when we do not know it.
func _host_seq(aim: Dictionary) -> int:
	var seq := int(aim.get("seq", -1))
	var path: Variant = aim.get("path")
	if seq < 0 or not is_instance_valid(path) or _belts() == null:
		return seq
	return _belts().host_seq_for(path, seq)


const AIM_MS := 150     # in time, not frames: a fast PC has many frames in a click
const AIM_NEAR_M := 1.0 # a picked record appears where it was; in AIM_MS a belt moves it ~0.3 m
const NOT_A_RIDE := -1  # what the game answers for things that never ride as records
var _aim := {}          # guest: the record under our crosshair: {kind, at, seq, path}
var _aim_at := -100000  # ...and when we last saw it
var _aim_was := {}      # the one before it: once a row is taken the crosshair is on the next

# Guest only, every frame. What the game itself would pick up right now. It is
# gone from our belt by the time the new item appears, so look before that.
func _say_row_taken(id: int, row: Dictionary, box := 0) -> void:
	mp.trace.bump("belt_take")
	var hseq := _host_seq(row)
	mp.to_host(&"_rx_belt_take", [id, int(row["kind"]), row["at"], hseq, int(row.get("needle", -1)), int(row.get("strands", -1)), box])
	if _belts() != null:
		_belts().note_taken(hseq)


# Guest: the Forcetron, a bucket held into a load and a hand at loose stalks take rows off our belt without the
# crosshair being on them. So the rows near these are kept in mind from frame to frame.
const ROWS_HAND_M := 4.0
var _rows_seen: Array = []   # {kind, at, seq, path, strands, loose}
var _box_had := -1
var _hand_had := 0
var _rows_at := 0
const ROWS_IDLE_MS := 100   # nothing is being taken yet: looked at less often

# Whether a new item here can be a row off a belt: the Forcetron pulls, or a bucket is being filled that has no room for a
# whole load (the game then lays the load on the belt and takes a part of it). Hay poured beside a belt is none.
func _takes_rows() -> bool:
	var tool: Variant = _forcetron()
	if tool != null and tool.has_method("is_pulling") and bool(tool.call("is_pulling")):
		return true
	var pl: Variant = _player()
	var carry: Variant = _carry_tool()
	return pl != null and carry != null and _is_a(carry.call("held"), "HayContainer") \
		and not (pl.has_method("pour_intent") and bool(pl.call("pour_intent")))

func _watch_rows() -> void:
	var pl: Variant = _player()
	var carry: Variant = _carry_tool()
	if pl == null or carry == null:
		return
	var held: Variant = carry.call("held")
	var box: Variant = held if is_instance_valid(held) and _is_a(held, "HayContainer") else null
	var hand: Variant = pl.get("hand")
	var straws := int(hand.count()) if is_instance_valid(hand) and hand.has_method("count") else 0
	var had := int(box.get("stored")) if box != null else -1
	if box != null and _box_had >= 0 and had > _box_had:
		var got := had - _box_had
		var gone: Array = _rows_seen.filter(func(r: Dictionary) -> bool: return r["strands"] > 0 and box.global_position.distance_to(r["at"]) < ROWS_HAND_M and _row_is_gone(r))
		var one: Array = gone.filter(func(r: Dictionary) -> bool: return r["strands"] == got)
		if not one.is_empty():
			gone = [one[0]]
		# or several at once
		if gone.reduce(func(sum: int, r: Dictionary) -> int: return sum + int(r["strands"]), 0) == got:
			for r in gone:
				_rows_seen.erase(r)
				_say_row_taken(0, r, int(box.get_meta("mp_id", 0)))
	if straws > _hand_had:
		# the game takes the very row under the crosshair, and straw out of the pile fills the hand as well
		var aimed: Array = [_aim, _aim_was].filter(func(a: Dictionary) -> bool: return Time.get_ticks_msec() - int(a.get("ms", -100000)) <= AIM_MS)
		_row_eaten(func(r: Dictionary) -> bool: return r["loose"] and aimed.any(func(a: Dictionary) -> bool: return a["seq"] == r["seq"]))
	_box_had = had
	_hand_had = straws
	# a click takes them in the same step, before we look again: so also while nothing is pressed yet
	var tool: Variant = _forcetron()
	var force: bool = tool != null and tool.has_method("is_active") and bool(tool.call("is_active"))
	var busy: bool = box != null or Input.is_action_pressed("primary")
	var now := Time.get_ticks_msec()
	if not busy and now - _rows_at < ROWS_IDLE_MS:
		return
	_rows_at = now
	_rows_seen.clear()
	var reach := _force_reach() + 1.0 if force else (ROWS_HAND_M if busy or not is_instance_valid(held) else 0.0)
	if reach <= 0.0:
		return
	var eye: Vector3 = pl.eye_position()
	for path in BeltPath._live:
		if not is_instance_valid(path) or not path.is_inside_tree() or int(path.run.count()) == 0:
			continue
		var line: Variant = path.get("_line")   # the node itself is at the origin
		if line == null or line.is_empty() or line[0].distance_to(eye) > reach + float(path.path_length()) + 1.0:
			continue
		var run: Variant = path.run
		var f := int(run.first())
		for i in range(f, f + int(run.count())):
			var at: Vector3 = run.pose_of(i).origin
			if at.distance_to(eye) <= reach:
				_rows_seen.append({"kind": int(run.kind_of(i)), "at": at, "seq": int(run.seq_of(i)), "path": path,
					"needle": int(run.needle_of(i)), "strands": int(run.strands_of(i)), "loose": run.state_of(i) is Dictionary and run.state_of(i).has("stalks")})


func _row_that_went(kind: int, at: Vector3) -> Dictionary:
	var best := {}
	var best_d := AIM_NEAR_M
	for r in _rows_seen:
		var d: float = at.distance_to(r["at"])
		if r["kind"] == kind and d < best_d and _row_is_gone(r):
			best_d = d
			best = r
	_rows_seen.erase(best)
	return best


func _row_is_gone(r: Dictionary) -> bool:
	return is_instance_valid(r["path"]) and _record_where(r["seq"]).is_empty()


func _row_eaten(fits: Callable) -> void:
	for r in _rows_seen:
		if fits.call(r) and _row_is_gone(r):
			_rows_seen.erase(r)
			_say_row_taken(0, r)
			return


func _watch_aim() -> void:
	var carry: Variant = _carry_tool()
	# out of the tree it asks for a world that is not there, which crashes the engine
	if carry == null or not carry.has_method("_record_under_crosshair") or not carry.is_inside_tree():
		return
	var under: Dictionary = carry.call("_record_under_crosshair")
	if under.is_empty():
		return
	var path: Variant = under.get("path")
	var rec: Dictionary = under.get("record", {})
	if not is_instance_valid(path) or rec.is_empty():
		return
	var where: Dictionary = path.record_where(int(rec.get("seq", -1)))
	if where.is_empty():
		return
	if int(rec.get("seq", -1)) != int(_aim.get("seq", -1)):
		_aim_was = _aim
	_aim = {"kind": int(rec.get("kind", NOT_A_RIDE)), "at": where["pose"].origin,
		"seq": int(rec.get("seq", -1)), "path": path, "ms": Time.get_ticks_msec(),
		"needle": int(rec.get("needle", -1)), "strands": int(rec.get("strands", -1))}
	_aim_at = Time.get_ticks_msec()


# Host only. The same record on our belt: it has moved on a little since the
# guest saw it, so look around that spot, nearest first, for one of its kind.
# None left means a machine had it first, and the guest's item is one too many.
const TAKE_RINGS := [0.0, 0.2, 0.4, 0.7, 1.0, 1.4]
const TAKE_NEAR := 0.25

# needle, strands: what is in it there, and box: the bucket it went into. A neighbour that is something else stays.
func on_belt_take(id: int, kind: int, at: Vector3, seq := -1, needle := -1, strands := -1, box := 0, from := 0) -> void:
	mp.factory_join()
	# the very record first, by its number: the guest's belt can show it up to a belt or so from ours,
	# and a neighbour of the same kind would be the wrong one
	if seq >= 0:
		var w: Dictionary = _record_where(seq)
		var wp: Variant = w.get("path")
		if is_instance_valid(wp) and int(wp.run.kind_of(int(w["row"]))) == kind:
			# it can refuse a row (returns {}): then the search below tries, or the item exists twice
			if not (wp.take_record_at(int(w["row"])) as Dictionary).is_empty():
				mp.trace.note("belt take: kind %d seq %d (by number)" % [kind, seq])
				mp.trace.bump("take_by_number")
				return
			mp.trace.bump("take_refused")
	var belt: Node = null
	for b in BeltPath._live:
		if is_instance_valid(b) and b.is_inside_tree():
			belt = b  # record_in looks through every belt, whichever we ask
			break
	if belt != null:
		for r in TAKE_RINGS:
			for i in (1 if float(r) == 0.0 else 8):
				var spot := at + Vector3(cos(i * TAU / 8.0), 0.0, sin(i * TAU / 8.0)) * float(r)
				var hit: Dictionary = belt.record_in(spot, TAKE_NEAR)
				if hit.is_empty() or int(hit["record"].get("kind", NOT_A_RIDE)) != kind or int(hit["record"].get("needle", -1)) != needle \
				or not mp.world_sync.same_heap(strands, int(hit["record"].get("strands", -1))):
					continue
				if (hit["path"].take_record_at(int(hit["row"])) as Dictionary).is_empty():
					mp.trace.bump("take_refused")
					continue
				mp.trace.note("belt take: kind %d seq %d" % [kind, int(hit["record"].get("seq", -1))])
				mp.trace.bump("take_nearby")
				return
	mp.trace.note("belt take: nothing left of kind %d" % kind)
	mp.trace.bump("take_none")
	if id == 0:   # it went into a bucket or a hand
		if box != 0 and strands > 0 and from > 1:
			mp._rx_event.rpc_id(from, "take_back", {"box": box, "hay": strands})
		return
	mp._rx_prop_gone.rpc(id)
	on_gone(id)


# Guest: our bucket has got a load the host's belt had delivered already.
func on_take_back(box: int, hay: int, again := true) -> void:
	var it: Variant = _by_id.get(box)
	if is_instance_valid(it) and not _mine(box):   # handed on meanwhile: its owner has to do it
		var owner := int(_owner.get(box, 1))
		if again and owner != _me():
			if mp.is_host:
				mp._rx_event.rpc_id(owner, "take_back", {"box": box, "hay": hay, "last": true})
			else:
				mp._rx_event.rpc_id(1, "take_back", {"box": box, "hay": hay})
		return
	if is_instance_valid(it) and it.has_method("take_out") and "stored" in it:
		mp.trace.note("%d strands out of the bucket again" % it.take_out(mini(hay, int(it.stored))))
		if box == _held_box:
			_box_had = int(it.stored)


# The host says this item does not exist any more, in our hands or not.
func on_gone(id: int) -> void:
	var it: Variant = _by_id.get(id)
	_forget(id)
	if is_instance_valid(it):
		_remove_copy(it)


# Out of our hands first, the carry code goes on asking where the thing it holds is.
func _remove_copy(it: Node) -> void:
	if it.has_method("is_held") and it.is_held():
		_let_go(it)
	_forcetron_lets_go(it)
	# before _busy: the end of the factory step can put an item on a belt, and _on_removed has to
	# hand that one over
	mp.factory_join()
	if not is_instance_valid(it):
		return
	_busy = true
	props.remove(it)
	_busy = false


# An item entering or leaving the tree finishes a running factory step, which adds items of its own
# under the same, then busy parent. So the step has to be over before.
func _props_remove(it: Node) -> void:
	mp.factory_join()
	props.remove(it)


func _props_spawn(item_id: String, xf: Variant, state: Variant) -> Variant:
	mp.factory_join()
	return props.spawn(item_id, xf, state)


# The Forcetron asks where each thing it pulled is, in this very frame as well: an engine error for an
# item already out of the world.
func _forcetron_lets_go(it: Node) -> void:
	var tool: Variant = _forcetron()
	if tool == null or not tool.has_method("_lose"):
		return
	var pulled: Variant = tool.get("_targets")
	if pulled is Array:
		var at: int = pulled.find(it)
		if at >= 0:
			tool.call("_lose", at)


# Set by mp.gd when a guest leaves: the host's world is taken down while we still listen, and
# offline all its items would count as ours.
var leaving := false

func _on_removed(item: Node) -> void:
	# EXIT TO TITLE and QUICK LOAD take the whole yard away, and every item in it says that it has gone
	if leaving or mp.world_sync == null or mp.world_sync.is_going():
		# but for what a belt has spilled on its way out: that has just been told as something new
		var now := int(item.get_meta("mp_id", 0))
		if now != 0 and mp.active() and mp.linked() and _let_out.any(func(e: Array) -> bool: return e[6] == now and e[4] == Engine.get_process_frames()):
			mp._rx_prop_del.rpc(PackedInt64Array([now]))
		return
	_carry_forgets(item)
	if not item.has_meta("mp_id"):
		return
	var id := int(item.get_meta("mp_id"))
	var mine := _mine(id)
	var theirs := not mine and in_hands(item)
	var belted := bool(_belted.get(id, false))
	_belted.erase(id)
	_forget(id)
	if _busy or not mp.active():
		return
	if mine and _boarded.has(id):
		# our belt took it, but the host's belts are the real ones: hand it over
		# there, or the host's next belt snapshot wipes it and the hay is gone
		if _builds_wait():
			_late_boards.append([id, _boarded[id]])
		else:
			_flush_builds_first()
			mp.to_host(&"_rx_prop_board", [id, _boarded[id]])
		_boarded.erase(id)
		_handed[id] = Time.get_ticks_msec()
		_iev(id, "handover", item, " to=host via=belt")
	elif mine and belted and mp.is_host:
		mp._rx_prop_boarded.rpc(PackedInt64Array([id]))
		_gone(id, item, "belt_eaten")
	elif mine and not mp.is_host and _sold_at_stand(item):
		_gone(id, item, "stand")
		mp._rx_prop_state.rpc(PackedInt64Array([id]), [_state_of(item)])
		mp._rx_prop_drop.rpc_id(1, id, _xform(item), Vector3.ZERO, Vector3.ZERO)
		_handed[id] = Time.get_ticks_msec()
		_iev(id, "handover", item, " to=host via=stand")
	elif mine:
		var why := _why_gone(item)
		_gone(id, item, why)
		if mp.is_host:
			mp._rx_prop_del_why.rpc(PackedInt64Array([id]), why)
		else:
			mp._rx_prop_del.rpc(PackedInt64Array([id]))
	elif theirs and _folded(item) and not _sold_by_me(item):
		# somebody carries it: the spot of a new machine is not cleared of that
		if item.has_method("hay_strands"):
			var hay := float(item.hay_strands())
			GameState.hay_total -= hay
			GameState.hay_returned -= hay
		_want[id] = 0
	elif mp.is_host or _taken_by_me(item) or _sold_by_me(item):
		_gone(id, item, _why_gone(item))
		# Used up here for good: something on the host took a guest's item (the delivery truck), or our
		# own player took a copy (a tool into the hotbar, an item sold). Asking for it back would let
		# it be loaded or sold again and again.
		mp._rx_prop_claim.rpc(id)
		mp._rx_prop_del.rpc(PackedInt64Array([id]))
	elif _folded(item):
		_settle_fold.call_deferred(id)
	else:
		# a local machine ate a copy far from us: ask for it back
		_want[id] = 0


# Guest: a copy folded away here. Where our player has just built, the game cleared the floor under it and gave back the
# hay: that is so for everybody. The clean-up of our own floor is not.
func _settle_fold(id: int) -> void:
	if mp.world_sync != null and mp.world_sync._builds_dirty:
		mp._rx_prop_claim.rpc(id)
		mp._rx_prop_del.rpc(PackedInt64Array([id]))
	else:
		_want[id] = 0


# Our stand's sales are taken back (mp_machines), so an item it ate must go to the host's
# stand or nobody is paid. Tools stay sold here. The stand counts an item
# before it takes it out; one picked up beside the stand does not raise the count.
var _stand_seen := 0.0
var _stand_due := 0.0   # what it is about to pay, for what has no hay in it

func _stand_owes() -> float:
	var s: Node = mp.world_sync.sell_stand()
	return float(s.get("_pending")) if s != null and "_pending" in s else 0.0


func _sold_at_stand(item: Node) -> bool:
	if not (item is RigidBody3D) or not item.has_method("sale_strands") or not item.has_method("hay_strands"):
		return false
	var held := float(item.call("hay_strands"))
	var ws: Node = mp.world_sync
	if ws == null or not ws.at_sell_stand(_where(item), _stand_reach(item)):
		return false
	var more := _stand_owes() - _stand_due
	_stand_due += more
	if held <= 0.0:
		return more > 0.000001
	# straws that left at the stand in this step are mp_strands' to claim
	var straws: int = ws.strands_sync.stand_straws_waiting() if ws.strands_sync != null else 0
	if float(ws.stand_hay_taken()) - _stand_seen - straws < held - 0.5:
		return false
	_stand_seen += held
	ws.stand_items_claimed += held
	return true


# The stand takes an item that only pokes into its mouth (a bale), so reach as far as the
# item's own shapes do. It is out of the tree by now: read the shapes, not its global box.
func _stand_reach(item: Node) -> float:
	var reach := 0.3
	for c in item.get_children():
		var cs := c as CollisionShape3D
		if cs != null and cs.shape != null and not cs.disabled:
			reach = maxf(reach, cs.position.length() + cs.shape.get_debug_mesh().get_aabb().size.length() * 0.5)
	return reach


# A belt laid or taken down here goes out on the next build tick, but what it does to the items goes
# out at once, and on the host they would fall on the floor. The belt first.
func _flush_builds_first() -> void:
	if mp.world_sync != null:
		mp.world_sync.flush_builds_now()


# _on_removed runs inside the game's belt work, no place to read the whole yard for the build news.
# With news waiting, the hand-over waits for our next frame: the news first, then these.
var _late_boards: Array = []   # [id, transform]


func _builds_wait() -> bool:
	var ws: Node = mp.world_sync
	return ws != null and ws._builds_dirty and not ws._applying_builds


func _send_late_boards() -> void:
	if _late_boards.is_empty():
		return
	var list := _late_boards
	_late_boards = []
	mp.factory_join()
	_flush_builds_first()
	for e in list:
		mp.to_host(&"_rx_prop_board", e)


# Selling a spare bucket at the shop takes one from anywhere in the yard, so where our copy was says
# nothing. Asked back from the host it could be sold again and again.
var yard_sale := false   # our player sells everything in the yard at this moment (mp_yard)

# held or pushed by another player, or lying in what that one pushes
func in_hands(it: Node) -> bool:
	var id := int(it.get_meta("mp_id", 0))
	return bool(_held.get(id, false)) or (_rides.has(id) and bool(_held.get(_rides[id][0], false)))


func _sold_by_me(item: Node) -> bool:
	if yard_sale:
		return true
	var menu: Variant = _open_shop()
	if menu == null:
		return false
	var rows: Variant = menu.get("_sell_buttons")
	return not (rows is Dictionary) or rows.has(String(item.item_id))


func _open_shop() -> Variant:
	var pl: Variant = _player()
	var menu: Variant = pl.get("shop") if pl != null else null
	if not is_instance_valid(menu) or not menu.has_method("is_open") or not menu.call("is_open"):
		return null
	return menu


# SELL takes the nearest one nobody holds, FETCH brings them all, and a copy somebody else carries looks like that: for
# as long as the button works it is not in the game's list.
var _carried_off: Array = []

func _hook_sell() -> void:
	var menu: Variant = _open_shop()
	if menu == null:
		return
	var buttons: Array = []
	for list in ["_sell_buttons", "_fetch_buttons"]:
		if menu.get(list) is Dictionary:
			buttons.append_array(menu.get(list).values())
	for b in buttons:
		if not is_instance_valid(b) or b.pressed.is_connected(_hide_carried):
			continue
		var theirs: Array = b.pressed.get_connections().map(func(c: Dictionary) -> Callable: return c["callable"])
		for c in theirs:
			b.pressed.disconnect(c)
		b.pressed.connect(_hide_carried)
		for c in theirs:
			b.pressed.connect(c)
		b.pressed.connect(_show_carried)


func _hide_carried() -> void:
	_carried_off = props.items.filter(func(it: Variant) -> bool: return is_instance_valid(it) and in_hands(it))
	for it in _carried_off:
		props.items.erase(it)


func _show_carried() -> void:
	for it in _carried_off:
		if is_instance_valid(it):
			props.items.append(it)
	_carried_off = []


# The shop can also bring your things to your feet from anywhere in the yard, copies as well, on this
# PC only. So a copy that jumps while our shop is open and nobody told us to move it is ours now, and
# the next move tick tells everybody where it is.
var _fetch_seen := {}

func _watch_fetch() -> void:
	if _open_shop() == null:
		_fetch_seen.clear()
		return
	for id in _by_id:
		if _mine(id) or bool(_held.get(id, false)) or _goal.has(id) or _track.has(id):
			_fetch_seen.erase(id)   # moved by somebody, not fetched by our shop
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_inside_tree():
			continue
		var at: Vector3 = it.global_position
		var was: Variant = _fetch_seen.get(id)
		_fetch_seen[id] = at
		if was != null and was.distance_squared_to(at) > 1.0:
			_claim(id, it)


const TAKE_REACH := 4.5  # metres from our eyes: hand reach plus a little slack

func _taken_by_me(item: Node) -> bool:
	var pl: Variant = _player()
	if pl == null or not pl.is_inside_tree():
		return false
	var at: Vector3 = item.global_position if item.is_inside_tree() \
		else item.position
	var eye: Vector3 = pl.eye_position() if pl.has_method("eye_position") else pl.global_position
	return at.distance_to(eye) <= TAKE_REACH


# Taking an item somebody else owns makes it ours, so we are the one moving it.
func _on_carry_changed(item: Variant) -> void:
	# picked up or let go: tell the others now, not in a second
	_state_t = STATE_TICK
	if not is_instance_valid(item) or not item.has_meta("mp_id"):
		return
	var id := int(item.get_meta("mp_id"))
	if item.is_held():
		_iev(id, "picked", item)
	if _mine(id):
		# what lies in our own barrow is the host's by now
		if item.is_held() and _held_box != id and item.has_method("takes_blocks") and bool(item.call("takes_blocks")):
			_claim_blocks(item)
		_held_box = id if item.is_held() else 0
		return
	# only a real pick-up: the game says "changed" a moment after a drop too, and that would claim a
	# wheelbarrow straight back from the dump hatch with its old load
	if not item.is_held() or _hatch_recent(id):
		return
	_note_fill(id, item)
	_claim(id, item)
	_held_box = id


var _held_box := 0   # mp id of what our player picked up last, 0 once it is down

# A belt says what it caught just before it takes the item out of
# the prop list, so note ours on the way past and _on_removed knows why it went.
var _belts_n := -1

func _watch_belts() -> void:
	for belt in BeltPath._live:
		if not is_instance_valid(belt):
			continue
		if not belt.caught.is_connected(_on_belt_caught):
			belt.caught.connect(_on_belt_caught)
		# marked with our id: a new session's sync node connects again
		if int(belt.get_meta("np_rows_watch", 0)) != get_instance_id():
			belt.set_meta("np_rows_watch", get_instance_id())
			belt.caught_record.connect(_on_row_caught.bind(belt))
			# which row an item became, for the guests (mp_belts.note_boarded)
			if mp.is_host:
				belt.caught.connect(_on_caught_at.bind(belt))


func _on_belt_caught(rb: Node) -> void:
	if not is_instance_valid(rb) or not rb.has_meta("mp_id") or not mp.active():
		return
	var id := int(rb.get_meta("mp_id"))
	_board_event(id, rb)
	if mp.is_host:
		# the belt made it a row; the game takes the item out of the list right after, in the
		# same frame (a hay tuft stays an item riding the belt: the mark goes at frame end)
		_belted[id] = true
		_unbelt.call_deferred(id)
		return
	if _mine(id):
		_boarded[id] = rb.global_transform
		# what it holds now, the host may know it as it was a second ago. A pile: without the hay it has just taken in
		# from the belt, the host's own does that there
		var st := _state_of(rb)
		if rb is HayTuft:
			st["strands"] = int(rb.get_meta("mp_was", st.get("strands", 0)))
		mp._rx_prop_state.rpc(PackedInt64Array([id]), [st])
		# by its instance id: the belt often frees the item before the frame ends
		_hand_rider.call_deferred(rb.get_instance_id())


func _unbelt(id: int) -> void:
	_belted.erase(id)


# Host: comes right after the belt's core boarded the row (run.last_seq is it).
func _on_caught_at(rb: Node, belt: Node) -> void:
	if mp.is_host and is_instance_valid(rb) and rb.has_meta("mp_id") and _belts() != null:
		_belts().note_boarded(int(rb.get_meta("mp_id")), belt, rb)


# ---------------------------------------------------------------- the item log
# "item ev=board id=1234 kind=hay_wad seq=881 belt=b12 s=4.02 role=guest", into
# mp_trace's items_events log. Numbers and the game's item names only. The id is ours made
# short (the full one is too long for the log's blanking, which takes any 15+ digit number
# for a Steam id): the host's own items keep their number, a guest's get its peer's slot
# (1-8) in front of it, so host and guest logs name an item the same way.
func _iid(id: int) -> int:
	var maker := id >> 31
	return (id & 0x7FFFFFFF) + (0 if maker == 1 else 1000000000 * (1 + maker % 8))


func _iev(id: int, ev: String, it: Variant, extra := "", last := false) -> void:
	var kind := String(it.get("item_id")) if is_instance_valid(it) and it.get("item_id") != null else "?"
	mp.trace.item(str(_iid(id)), "item ev=%s id=%d kind=%s%s role=%s" % [ev, _iid(id), kind, extra,
		"host" if mp.is_host else "guest"], last)


# An item left: the log line (its last), and the tick line's tally (del_belt, del_machine...).
const DEL_TALLY := {"belt_eaten": "del_belt"}

func _gone(id: int, it: Variant, why: String) -> void:
	_iev(id, "delete", it, " why=%s" % why, true)
	mp.trace.bump(str(DEL_TALLY.get(why, "del_" + why)))
	if mp.is_host:
		_dead_note(id)


# Host: items that went a moment ago. A guest's add for one can still be on its way and would
# make it a second time.
const DEAD_MS := 10000
const DEAD_MAX := 4000
var _dead := {}   # mp id -> msec it went
var _tufts: Variant = HayTuft   # by name, not every build has the list




func _dead_note(id: int) -> void:
	var now := Time.get_ticks_msec()
	if _dead.size() >= DEAD_MAX:
		for k in _dead.keys():
			if now - int(_dead[k]) > DEAD_MS:
				_dead.erase(k)
		if _dead.size() >= DEAD_MAX:
			_dead.clear()
	_dead[id] = now


func _just_gone(id: int) -> bool:
	return _dead.has(id) and Time.get_ticks_msec() - int(_dead[id]) <= DEAD_MS


# Why the game took one of our items out: sold at our stand, taken into our own player's
# hands or hotbar, folded away (the floor clean-up and the heaps: PropFold, made just before
# the remove), next to a machine, or none of those.
func _why_gone(item: Node) -> String:
	if _sold_by_me(item):
		return "sold"
	if _taken_by_me(item):
		return "picked"
	if _folded(item):
		return "despawn"
	if item is Node3D and _near_machine(_where(item)):
		return "machine"
	return "other"


# An item can already be out of the tree when its removal is reported, where its global position is an
# engine error. Items hang straight off the prop manager: its transform and the item's own say it.
func _xform(item: Node3D) -> Transform3D:
	if item.is_inside_tree():
		return item.global_transform
	if is_instance_valid(props) and props is Node3D and props.is_inside_tree():
		return props.global_transform * item.transform
	return item.transform


func _where(item: Node3D) -> Vector3:
	return _xform(item).origin


func _folded(item: Node) -> bool:
	if not is_instance_valid(props) or not (item is Node3D):
		return false
	var n: int = props.get_child_count()
	if n == 0:
		return false
	var c: Node = props.get_child(n - 1)
	return c is Node3D and String(c.name).begins_with("Fold") and c.is_inside_tree() \
		and c.global_position.distance_to(_where(item)) < 0.05


const MACHINE_NEAR := 4.0

func _near_machine(at: Vector3) -> bool:
	var ms: Node = mp.world_sync.machines_sync if mp.world_sync != null else null
	if ms == null:
		return false
	var nodes: Dictionary = ms._nodes
	for k in nodes:
		var m: Variant = nodes[k]
		if m is Node3D and is_instance_valid(m) and m.is_inside_tree() \
		and m.global_position.distance_to(at) <= MACHINE_NEAR:
			return true
	return false


# A belt took an item: which belt, which row (both sides; on the host the row is ours to
# name, on a guest it is our own copy's until the host's word renames it).
var _items_of := {}  # seq -> [mp id, kind, msec]: rows that were items, for the seam lines
const ROW_WATCH_MS := 120000

func _board_event(id: int, rb: Node3D) -> void:
	var hit: Dictionary = _record_in(rb.global_position, 0.8)
	var seq := -1
	var extra := ""
	if not hit.is_empty() and is_instance_valid(hit["path"]):
		var path: Node = hit["path"]
		seq = int(hit["record"].get("seq", -1))
		extra = " seq=%d belt=%s s=%.2f" % [seq, _belt_id(path), float(path.run.s_of(int(hit["row"])))]
	_iev(id, "board", rb, extra)
	if seq >= 0:
		if _items_of.size() > 512:
			var now := Time.get_ticks_msec()
			for q in _items_of.keys():
				if now - int(_items_of[q][2]) > ROW_WATCH_MS:
					_items_of.erase(q)
		_items_of[seq] = [id, String(rb.get("item_id")) if rb.get("item_id") != null else "?", Time.get_ticks_msec()]


func _on_row_caught(seq: int, _kind: int, _strands: int, belt: Node) -> void:
	var w: Variant = _items_of.get(seq)
	if w == null:
		return
	if Time.get_ticks_msec() - int(w[2]) > ROW_WATCH_MS:
		_items_of.erase(seq)
		return
	var id := int(w[0])
	mp.trace.item(str(_iid(id)), "item ev=caught id=%d kind=%s seq=%d belt=%s role=%s" % [_iid(id), w[1], seq,
		_belt_id(belt), "host" if mp.is_host else "guest"])


func _belt_id(path: Node) -> String:
	return _belts().belt_id(path) if _belts() != null else "b?"


# Guest only. Most items leave the prop list when a belt takes them, and _on_removed hands them to the
# host. A hay tuft stays an item riding the belt: hand it over now, where it got on, and drop it from
# our belt, which only mirrors the host's.
func _hand_rider(iid: int) -> void:
	var rb := instance_from_id(iid) as Node
	if rb == null or not rb.is_inside_tree() or not mp.active():
		return  # gone already: _on_removed handed it over
	var id := int(rb.get_meta("mp_id", 0))
	if not _mine(id) or not _is_rider(rb):
		return
	var xf: Transform3D = _boarded.get(id, rb.global_transform)
	_boarded.erase(id)
	_release_rider(rb)
	_set_owner(id, 1)
	_puppet(rb)
	_place(rb, xf)
	_flush_builds_first()
	mp.to_host(&"_rx_prop_board", [id, xf])


# Host only. The guest's belt took one of the guest's items at xf. Take our copy
# over, put it there and let it go: our belt catches it on its next tick and it
# reaches everyone in the belt snapshot, the way the host's own hay does.
func on_board(sender: int, id: int, xf: Transform3D) -> void:
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or int(_owner.get(id, 0)) != sender:
		return
	# it just left their hands, whatever the last state said
	_held.erase(id)
	_rides.erase(id)
	if not host_take(it):
		return
	_place(it, xf)
	_sent[id] = xf  # the guest has just forgotten it: a move would make it ask again
	it.linear_velocity = Vector3.ZERO
	it.sleeping = false


# Hay the other player dropped (HayTuft, wads). The spade passes over a frozen copy, so take over what
# lies in reach in front of us while we dig, the way picking up an item does.
const CLAIM_REACH := 2.4   # the spade's gather reach

# The game burns no heap that is somebody else's. So the one our lighter points at and those in our fire are ours first.
func _claim_to_burn(pl: Object, tool: int) -> void:
	var lighter: Variant = pl.get("lighter")
	if not is_instance_valid(lighter) or not lighter.has_method("current_fire"):
		return
	var fire: Variant = lighter.current_fire()
	var burns: bool = is_instance_valid(fire) and bool(fire.is_burning())
	var lit: bool = tool == _tool("LIGHTER") and lighter.has_method("state_name") and lighter.state_name() in ["STRIKING", "LIT"]
	var now := Time.get_ticks_msec()
	for id in _to_burn.keys():
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not _mine(id):
			_to_burn.erase(id)
		elif not burns and now - _to_burn[id] > TO_BURN_MS:   # it did not catch
			_to_burn.erase(id)
			if not mp.is_host and it is RigidBody3D and not it.is_held():
				_give_to_host(id, it)
	if not burns and not lit:
		return
	var eye: Vector3 = pl.eye_position()
	var look: Vector3 = pl.look_direction()
	for id in _by_id.keys():
		var it: Variant = _by_id[id]
		if _mine(id) or bool(_held.get(id, false)) or not is_instance_valid(it) or not it.is_inside_tree() \
		or not _is_a(it, "HayWad") or _is_rider(it):
			continue
		var to: Vector3 = it.global_position - eye
		if (burns and it.global_position.distance_to(fire.centre) < float(fire.radius()) + 0.3) \
		or (lit and to.length() < Cfg.LIGHTER_REACH + 0.5 and to.normalized().dot(look) > 0.93):
			_claim(id, it)
			_to_burn[id] = now


const TO_BURN_MS := 2000
var _to_burn := {}   # mp id -> msec we took it for our lighter


# Guest: whatever of ours lies still goes to the host: heaps that make themselves out of our straw, what we tipped out of a
# barrow or swept, what fell off a belt we took down. What was carried goes as it is let go, see _hand_drops. The host's
# arms, drones and rakes pass over what is somebody else's.
const REST_MS := 2500
const HAND_OVER_MAX := 6     # at once
var _rest_at := {}           # mp id -> [where, since msec]
var _rest_look := 0

func _hand_over_heaps() -> void:
	var now := Time.get_ticks_msec()
	if mp.is_host or now - _rest_look < 500:
		return
	_rest_look = now
	var n := 0
	var ss: Node = mp.world_sync.strands_sync
	var blades: Array = ss._blade_loads(_player()) if ss != null and _player() != null else []
	for id in _by_id.keys():
		var it: Variant = _by_id[id]
		# (scrap still on the hay glints, sinks and is counted where it was dug out)
		if not _mine(id) or not is_instance_valid(it) or not it.is_inside_tree() or not it is RigidBody3D or it.get("on_hay") == true \
		or it.is_held() or (it.has_method("is_pinned") and it.is_pinned()) or it.get("docked_in") != null or _in_forcetron(it) \
		or blades.any(func(load: Dictionary) -> bool: return load.has(it.get_instance_id())) \
		or _carrying.has(id) or _flying.has(id) or _to_burn.has(id) or _is_rider(it) or it.has_meta(PropManager.META_CLAIM):
			_rest_at.erase(id)
			continue
		var was: Variant = _rest_at.get(id)
		if was == null or was[0].distance_to(it.global_position) > 0.03:
			_rest_at[id] = [it.global_position, now]
		elif now - was[1] > REST_MS and n < HAND_OVER_MAX:
			_rest_at.erase(id)
			n += 1
			_give_to_host(id, it)
	for id in _rest_at.keys():
		if not _by_id.has(id):
			_rest_at.erase(id)


func _claim_in_reach() -> void:
	var pl: Variant = _player()
	if pl == null:
		return
	var tool := int(pl.get("current_tool"))
	_claim_to_burn(pl, tool)
	var vac: Variant = pl.get("yard_vac") if tool == _tool("YARD_VAC") else null
	if tool != _tool("SHOVEL") and tool != _tool("PITCHFORK") and tool != _tool("BROOM") and tool != _tool("TOY") \
	and not (is_instance_valid(vac) and vac.has_method("mouth_position")):
		return
	if not Input.is_action_pressed("primary"):
		return
	var eye: Vector3 = pl.eye_position()
	var look: Vector3 = pl.look_direction()
	var in_barrows: Variant = null
	for id in _by_id.keys():
		if _mine(id) or bool(_held.get(id, false)):
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_inside_tree() or in_hands(it):
			continue
		# a broom pushes whatever has hay in it
		var load: bool = tool == _tool("BROOM") and it.has_method("hay_strands") and not _is_a(it, "HayContainer") and int(it.hay_strands()) > 0
		if not load and not _is_a(it, "HayWad"):
			continue
		# taking one that rides somebody's belt would freeze it on the host's belt
		if _is_rider(it):
			continue
		var to: Vector3 = it.global_position - eye
		if vac != null:
			var bite: Vector3 = vac.get("_bite") if bool(vac.get("_has_bite")) else vac.mouth_position()
			if it.global_position.distance_to(bite) > float(Tech.vac_pull_radius()) + 0.5:
				continue
		elif to.length() > CLAIM_REACH or to.normalized().dot(look) < 0.6:
			continue
		if load:
			if in_barrows == null:
				in_barrows = _all_in_barrows()
			if in_barrows.has(id):
				continue
		_claim(id, it)


# What stands in a barrow, pushed or parked: it goes with that one only.
func _all_in_barrows() -> Dictionary:
	var out := {}
	for id in _by_id:
		var it: Variant = _by_id[id]
		if is_instance_valid(it) and it.is_inside_tree() and it.has_method("takes_blocks") and bool(it.call("takes_blocks")):
			for e in _in_tray(it, it.global_transform):
				out[e[0]] = true
	return out


# A container changes hands with its fill as we last heard it, which can be up to
# a second old. The old owner sends what it really holds; put the difference right.
var _fill_at := {}  # mp id -> what a container held as we took it

# What its owner last told us, not what is in our copy: a vac can have put hay in it already.
func _note_told(it: Node) -> void:
	if _is_a(it, "HayContainer"):
		it.set_meta("mp_told", int(it.get("stored")))
	elif it is HayTuft:
		it.set_meta("mp_told", it.strands)


func _note_fill(id: int, it: Node) -> void:
	if _is_a(it, "HayContainer"):
		_fill_at[id] = int(it.get_meta("mp_told", it.get("stored")))
	elif it is HayTuft:
		_fill_at[id] = int(it.get_meta("mp_told", it.strands))
		_pile_at[id] = _where(it)


var _pile_at := {}   # mp id -> where a pile lay as we took it


# The straws that joined it on their side since they last told us.
func _on_pile_fill(id: int, strands: int) -> void:
	var missed: int = strands - int(_fill_at.get(id, strands))
	var at: Vector3 = _pile_at.get(id, Vector3.INF)
	_fill_at.erase(id)
	_pile_at.erase(id)
	var it: Variant = _by_id.get(id)
	if missed == 0 or at == Vector3.INF:
		return
	if is_instance_valid(it) and _mine(id):
		if it.strands + missed > 0:
			var st: Dictionary = it.to_state()
			st["strands"] = it.strands + missed
			it.from_state(st)
	elif missed > 0:   # a machine has had it already
		spill_hay(at, missed)


func on_fill(id: int, stored: int, scrap: Array) -> void:
	if _pile_at.has(id):
		_on_pile_fill(id, stored)
		return
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or not _mine(id) or not _fill_at.has(id):
		return
	var missed: int = stored - int(_fill_at[id])
	_fill_at.erase(id)
	var ours: Variant = it.get("scrap")
	var more: bool = ours is Array and scrap.size() > ours.size()   # it swallowed some just before the change of hands
	if missed != 0 or more:
		var st: Dictionary = it.to_state()
		st["stored"] = maxi(0, int(it.get("stored")) + missed)
		if more:
			st["scrap"] = scrap
		it.from_state(st)


# The vac counts hay into a container by itself, also into a copy that is not ours, and the
# owner's next word wiped it. What is in it above that goes to the owner.
const HAY_MAX := 5000

func _hand_hay(id: int) -> void:
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or _mine(id) or not it.has_meta("mp_told") or it is HayTuft or not mp.linked():
		return
	var more := int(it.get("stored")) - int(it.get_meta("mp_told"))
	var owner := int(_owner.get(id, 1))
	if not mp.players.has(owner):
		owner = 1
	if more <= 0 or owner == _me():
		return
	_note_told(it)
	mp._rx_prop_hay.rpc_id(owner, id, more, it.global_position)


func on_hay(id: int, n: int, at: Vector3) -> void:
	var it: Variant = _by_id.get(id)
	n = clampi(n, 0, HAY_MAX)
	if not is_instance_valid(it):
		spill_hay(at, n)
		return
	if n == 0 or not _is_a(it, "HayContainer"):
		return
	# it changed hands while this was on its way
	if not _mine(id):
		var owner := int(_owner.get(id, 1)) if mp.is_host else 1
		if mp.players.has(owner):
			mp._rx_prop_hay.rpc_id(owner, id, n, at)
		else:
			spill_hay(at, n)
		return
	spill_hay(it.global_position, n - int(it.call("put_in", n)))


func spill_hay(at: Vector3, n: int) -> void:
	while n > 0:
		var k := mini(n, int(Cfg.TUFT_MAX))
		if _props_spawn("hay_tuft", Transform3D(Basis(), at + Vector3(randf_range(-0.6, 0.6), 1.5, randf_range(-0.6, 0.6))), {"strands": k}) == null:
			break
		n -= k


# A bucket catches straw in its own physics tick, which is off on a copy, and straw is real only on
# the side that pours it. So take over the bucket we are pouring into; a guest hands it back to the
# host afterwards.
const CATCH_REACH := 3.0
const CATCH_GIVE_BACK_MS := 3000
const CATCH_RETAKE_MS := 1000
const THROW_REACH := 5.0
const THROW_CONE := 0.7
var _straw_load := {}

# A click throws the whole load at once: by our next look the button is up and the hand empty. The
# smaller load tells it. Sprinting and jumping shake straw off as well, a fifth of the load at most.
func _just_threw(pl: Variant) -> bool:
	var threw := false
	for part in [["hand", "count"], ["shovel", "carried_strands"], ["pitchfork", "carried_strands"]]:
		var tool: Variant = pl.get(part[0])
		var n := int(tool.call(part[1])) if is_instance_valid(tool) and tool.has_method(part[1]) else 0
		threw = threw or n * 2 < int(_straw_load.get(part[0], 0))
		_straw_load[part[0]] = n
	return threw


# Asked before _may_catch, which walks the script chain of every item in the yard.
func _within(it: Variant, at: Vector3, r: float) -> bool:
	return is_instance_valid(it) and it.is_inside_tree() \
		and it.global_position.distance_squared_to(at) <= r * r


func _thrown_at(eye: Vector3, look: Vector3, held: Variant) -> int:
	var best := 0
	var best_dot := 0.0
	for id in _by_id:
		var it: Variant = _by_id[id]
		if it == held or not _within(it, eye, THROW_REACH + 3.0) or not _may_catch(id, it):
			continue
		var to: Vector3 = (it.call("pour_point") if it.has_method("pour_point") else it.global_position) - eye
		var dot := to.normalized().dot(look)
		var near := to.length() <= CATCH_REACH or (to.length() <= THROW_REACH and dot > THROW_CONE)
		if near and dot > best_dot:
			best = id
			best_dot = dot
	return best


func _catch_tick() -> void:
	var pl: Variant = _player()
	if pl == null:
		return
	var now := Time.get_ticks_msec()
	var carry: Variant = _carry_tool()
	var held: Variant = carry.call("held") if carry != null else null
	if not is_instance_valid(held):
		held = null
	# only what can really pour, or a mouse button takes a bucket straight back from the host the
	# moment it is put down
	var tool := int(pl.get("current_tool"))
	var hand: Variant = pl.get("hand")
	var in_hand: bool = is_instance_valid(hand) and hand.has_method("is_holding") \
		and bool(hand.call("is_holding"))
	var blade: bool = tool == _tool("SHOVEL") or tool == _tool("PITCHFORK")
	# the right button tips a held bucket; off a blade or out of the hand it is a throw
	var tipping: bool = pl.has_method("pour_intent") and bool(pl.call("pour_intent"))
	var pouring: bool = tipping and _is_a(held, "HayContainer")
	var working: bool = (blade or in_hand) and Input.is_action_pressed("primary")
	var threw := _just_threw(pl)
	var eye: Vector3 = pl.eye_position()
	var look: Vector3 = pl.look_direction()
	if threw or (tipping and (blade or in_hand)):
		var id := _thrown_at(eye, look, held)
		if id != 0:
			_catch_into(id, _by_id[id], now, threw)
	if pouring or working:
		var cone := 0.0 if pouring else 0.5
		for id in _by_id.keys():
			var it: Variant = _by_id[id]
			if it == held or not _within(it, eye, CATCH_REACH) or not _may_catch(id, it):
				continue
			var to: Vector3 = it.global_position - eye
			if to.normalized().dot(look) < cone:
				continue
			_catch_into(id, it, now)
	for it in _vac_fills(pl):
		var id := int(it.get_meta("mp_id", 0))
		if id != 0 and _may_catch(id, it):
			_poured[id] = now
	for id in _poured.keys():
		_hand_hay(id)
		if now - int(_poured[id]) < CATCH_GIVE_BACK_MS:
			continue
		_poured.erase(id)
		var it: Variant = _by_id.get(id)
		if not mp.is_host and _mine(id) and is_instance_valid(it) \
		and not it.is_held() and it.is_inside_tree():
			_give_to_host(id, it)


func _may_catch(id: int, it: Variant) -> bool:
	return is_instance_valid(it) and _is_a(it, "HayContainer") and not bool(_held.get(id, false)) \
		and not it.is_held() and it.get("docked_in") == null and it.is_inside_tree() \
		and not _is_rider(it)


# A throw is over in one tick, so it cannot wait for CATCH_RETAKE_MS as pouring can.
func _catch_into(id: int, it: Node, now: int, at_once := false) -> void:
	_poured[id] = now
	if not _mine(id) and (at_once or now - int(_taken_at.get(id, -100000)) >= CATCH_RETAKE_MS):
		_take_container(id, it)


# What our yard vac is filling: straight from its mouth, or at the far end of its hose.
func _vac_fills(pl: Node) -> Array:
	var vac: Variant = pl.get("yard_vac")
	if not is_instance_valid(vac):
		return []
	var out: Array = [vac.get("_into")]
	var hose: Variant = vac.get("hose")
	var end: Variant = hose.get("outlet") if is_instance_valid(hose) else null
	if is_instance_valid(end) and end.has_method("receiver") \
			and hose.has_method("carried") and int(hose.call("carried")) > 0:
		out.append(end.call("receiver"))
	return out.filter(func(n: Variant) -> bool: return is_instance_valid(n))


func _take_container(id: int, it: Node) -> void:
	_note_fill(id, it)
	_claim(id, it)


func _state_of(item: Node) -> Dictionary:
	var st: Dictionary = item.to_state()
	if item.holds_needle():
		st["needle"] = item.needle_index
	# the game's from_state only reads its own keys
	if item.is_held():
		st["held"] = true
	# in a barrow our player pushes: [the barrow, the place in it]
	var box: Object = instance_from_id(int(item.get_meta(PropManager.META_CLAIM))) if item.has_meta(PropManager.META_CLAIM) else null
	if box is Node and box.has_meta("mp_id") and box.has_method("is_held") and box.is_held() and box.get("_blocks") is Dictionary \
	and box._blocks.has(item.get_instance_id()):
		st["ride"] = [int(box.get_meta("mp_id")), box._blocks[item.get_instance_id()][1]]
	return st


# ------------------------------------------------------------------ ticks

# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	if not is_instance_valid(world) or not world.is_inside_tree():
		return
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("props", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	_smooth(delta)
	_hold_rides()
	_settle_sinking(delta)
	_rp_wait_tick(delta)
	_held_t += delta
	if _held_t >= HELD_TICK:
		_held_t = 0.0
		_note_barrows()
		_hook_sell()
		_hide_held_tools()
		_hide_from_truck()
		_hand_barrows()
	if not mp.active() or not mp.linked():
		return
	if not mp.is_host:
		_stand_seen = float(mp.world_sync.stand_hay_taken())
		_stand_due = _stand_owes()
	if not _ready_map:
		return
	_send_late_boards()
	if mp.is_host:
		_keep_t += delta
		if _keep_t >= KEEP_TICK:
			_keep_t = 0.0
			_keep_near_players()
	_belt_t += delta
	if BeltPath._live.size() != _belts_n:
		_belts_n = BeltPath._live.size()
		_belt_t = 1.0   # what lies on a new belt is seen from the first moment
	if _belt_t >= 0.5:
		_belt_t = 0.0
		_watch_belts()
	if not mp.is_host:
		_lift_floor_cap()
		_watch_aim()
		_watch_rows()
		for t in _tufts.all if "all" in _tufts else []:
			if is_instance_valid(t) and t.has_meta("mp_id"):
				t.set_meta("mp_was", t.strands)
	_feed_t += delta
	if _feed_t >= FEED_TICK:
		_feed_t = 0.0
		_feed_piles()
	_move_t += delta
	if _move_t >= MOVE_TICK:
		_move_t = 0.0
		_move_tick()
		_claim_in_reach()
		_hand_over_heaps()
		_catch_tick()
	_fly_t += delta
	if _fly_t >= FLY_TICK:
		_fly_t = 0.0
		_flight_tick()
	_state_t += delta
	if _state_t >= STATE_TICK:
		_state_t = 0.0
		_state_tick()
	_census_t += delta
	if _census_t >= CENSUS_TICK:
		_census_t = 0.0
		_census_tick()


# Hay thrown onto a pile that is not ours: the game's pile code leaves a frozen copy alone. So a
# guest's straws that lie still on or against such a pile go to the host as strands for it: taken
# here, added there (on_pile_feed), and the pile's new size comes back like any change of it. The host
# takes a guest's pile over (host_take) and puts its straws in itself.
const FEED_TICK := 0.5
const FEED_PAD := 0.45       # around the pile's own reach (0.21 m for 40 strands)
const FEED_HIGH := 0.8       # above the pile's foot
const FEED_STILL := 0.08     # m/s: lying, not flying past
const FEED_NEAR_M := 40.0    # piles this close to our player
const FEED_MAX := 400        # strands in one go
var _feed_t := 0.0

func _feed_piles() -> void:
	var live: Variant = world.get("live")
	var pl: Variant = _player()
	if not is_instance_valid(live) or pl == null:
		return
	var me: Vector3 = pl.global_position
	var piles: Array = []
	for id in _by_id:
		if _mine(id) or bool(_held.get(id, false)) or _goal.has(id):
			continue   # ours (the game feeds it), in a hand, or on its way somewhere
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not _is_a(it, "HayTuft") or not it.is_inside_tree():
			continue
		var at: Vector3 = it.global_position
		if at.distance_to(me) > FEED_NEAR_M:
			continue
		var reach := float(it.call("reach")) if it.has_method("reach") else 0.2
		piles.append([id, at, reach + FEED_PAD, []])
	if piles.is_empty():
		return
	var active: Variant = live.get("_active")
	if not (active is Array):
		return
	var n := 0
	for b in active:
		if not is_instance_valid(b) or not (b is RigidBody3D) or not b.is_inside_tree():
			continue
		var rb := b as RigidBody3D
		if rb.has_meta("mp_ghost") or rb.has_meta("needle_index") or bool(rb.get_meta("protected", false)) \
				or rb.has_meta("belt_rider") or rb.has_meta("machine_claim") or rb.has_meta("tuft_glide"):
			continue   # somebody else's copy, a needle, held, riding, a machine's or already going into a pile
		if not rb.sleeping and rb.linear_velocity.length() > FEED_STILL:
			continue
		var p := rb.global_position
		for e in piles:
			var c: Vector3 = e[1]
			if p.y - c.y > FEED_HIGH or p.y < c.y - 0.2:
				continue
			if Vector2(p.x - c.x, p.z - c.z).length() <= float(e[2]):
				e[3].append(rb)
				n += 1
				break
		if n >= FEED_MAX:
			break
	if n > 0:
		mp.factory_join()
	for e in piles:
		var got: Array = e[3]
		if got.is_empty():
			continue
		if mp.is_host:
			var it: Variant = _by_id.get(e[0])
			if not host_take(it) or not it.has_method("add_strands"):
				continue
			var was := int(it.get("strands"))
			it.call("add_strands", got.size())
			var took := clampi(int(it.get("strands")) - was, 0, got.size())
			for k in took:
				live.call("consume", got[k])
			mp.trace.note_once("host hay on a guest's pile: the host took the pile over and put it in")
			continue
		for rb in got:
			live.call("consume", rb)
		mp._rx_pile_feed.rpc_id(1, e[0], got.size(), e[1])
		mp.trace.note_once("guest hay on another player's pile: handed to the host as strands for it")


# Host: a guest's straws landed on pile `id` (_feed_piles). Into the pile if it is ours; what it
# does not take, and all of it when the pile is somebody else's or gone, lies there as loose hay.
func on_pile_feed(_sender: int, id: int, strands: int, at: Vector3) -> void:
	var n := clampi(strands, 0, FEED_MAX)
	if n == 0:
		return
	var it: Variant = _by_id.get(id)
	var left := n
	if is_instance_valid(it) and _mine(id) and _is_a(it, "HayTuft") and it.is_inside_tree() \
			and not bool(_held.get(id, false)) and it.has_method("add_strands"):
		var was := int(it.get("strands"))
		it.call("add_strands", n)
		left = n - maxi(int(it.get("strands")) - was, 0)
		at = it.global_position
	if left <= 0:
		return
	var live: Variant = world.get("live")
	if not is_instance_valid(live):
		return
	mp.factory_join()
	for k in left:
		live.call("spawn", at + Vector3(randf_range(-0.15, 0.15), 0.25 + 0.015 * k, randf_range(-0.15, 0.15)),
			Basis(), Vector3.ZERO, Color(1, 1, 1), false)


# A tool somebody else is carrying floats in front of their first-person view,
# but their farmer already draws it in its hand, so hide that copy while it's
# up there. Tools lying around, and every other item, stay visible.
func _hide_held_tools() -> void:
	var avatars: Dictionary = mp.world_sync.avatars
	for id in _by_id:
		var it: Variant = _by_id[id]
		if not is_instance_valid(it):
			continue
		var tool: int = TOOL_ITEMS.get(String(it.item_id), 0)
		if tool == 0:
			continue
		var hide := false
		if not _mine(id):
			var av: Variant = avatars.get(int(_owner.get(id, 0)))
			if is_instance_valid(av) and int(av.get("_tool")) == tool \
			and it.is_inside_tree() and av.is_inside_tree():
				var off: Vector3 = it.global_position - av.global_position
				hide = off.y > 0.5 and Vector2(off.x, off.z).length() < 2.0
		if hide and not _hidden.has(id):
			# no layer either: an invisible tool that is still solid catches the aim ray meant for
			# whatever is behind it
			_hidden[id] = it.collision_layer
			it.collision_layer = 0
			it.visible = false
		elif not hide and _hidden.has(id):
			it.collision_layer = int(_hidden[id])
			_hidden.erase(id)
			it.visible = true


# Host: the parked truck takes what lies still at its tail, and a copy somebody carries past looks like that to the game.
func _hide_from_truck() -> void:
	var truck: Variant = world.get("truck")
	var parked: bool = mp.is_host and is_instance_valid(truck) and int(truck.get("state")) != DeliveryTruck.State.AWAY
	for id in _by_id:
		if not parked and not _off_truck.has(id):
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or TOOL_ITEMS.has(String(it.item_id)) or PUSHED_ITEMS.has(String(it.item_id)):
			continue
		var hide: bool = parked and not _mine(id) and in_hands(it)
		if hide and not _off_truck.has(id):
			_off_truck[id] = it.collision_layer
			it.collision_layer = 0
		elif not hide and _off_truck.has(id):
			it.collision_layer = int(_off_truck[id])
			_off_truck.erase(id)


# A wheelbarrow somebody is pushing is drawn by their farmer, between its
# hands, instead of where their first-person view has it. When they let go it
# eases back to where the owner says it is.
func _hand_barrows() -> void:
	var avatars: Dictionary = mp.world_sync.avatars
	var want := {}  # mp id -> avatar
	for pid in avatars:
		var av: Variant = avatars[pid]
		if not is_instance_valid(av) or not av.has_method("push_item"):
			continue
		for it in held_by(int(pid)):
			if PUSHED_ITEMS.has(String(it.item_id)):
				want[int(it.get_meta("mp_id"))] = av
	for id in _pushed.keys():
		var av: Variant = _pushed[id]
		if is_instance_valid(av) and want.get(id) == av:
			continue
		_pushed.erase(id)
		# unless it's taking another one below
		if is_instance_valid(av) and not want.values().has(av):
			av.push_item(null)
	for id in want:
		if _pushed.has(id):
			continue
		var it: Node = _by_id[id]
		# keep where it really is, for when they let go
		if not _goal.has(id) and it.is_inside_tree():
			_track.erase(id)
			_goal[id] = it.global_transform
		if it.is_inside_tree() and _is_a(it, "HayContainer") and bool(it.call("takes_blocks")):
			for e in _in_tray(it, _barrow_at.get(id, it.global_transform)):
				if not _rides.has(e[0]) and _owner.get(e[0]) == _owner.get(id):
					_rides[e[0]] = [id, e[2], Time.get_ticks_msec()]
		_pushed[id] = want[id]
		want[id].push_item(it)


# What lies in a barrow somebody pushes: mp id -> [the barrow's, place in it, 0 or the msec we only took it for that].
# Shown in the barrow the farmer holds, not where it really is.
const RIDE_GUESS_MS := 1500
var _rides := {}

func _hold_rides() -> void:
	var now := Time.get_ticks_msec()
	for id in _rides.keys():
		var e: Array = _rides[id]
		if e[2] != 0 and now - e[2] > RIDE_GUESS_MS:
			_rides.erase(id)
			continue
		var barrow: Variant = _by_id.get(e[0])
		var it: Variant = _by_id.get(id)
		if _pushed.has(e[0]) and is_instance_valid(barrow) and barrow.is_inside_tree() and is_instance_valid(it) and it.is_inside_tree() \
		and not _held.get(id, false):
			_place(it, barrow.global_transform * e[1])


# Items a peer owns and says they're carrying (see _state_of).
func held_by(pid: int) -> Array:
	var out: Array = []
	for id in _held:
		var it: Variant = _by_id.get(id)
		if int(_owner.get(id, 0)) == pid and is_instance_valid(it):
			out.append(it)
	return out


# Remote copies ease towards the last position we heard about instead of
# jumping ten times a second.
func _smooth(delta: float) -> void:
	if _goal.is_empty():
		return
	var f := minf(1.0, delta * SMOOTH)
	var now := float(Time.get_ticks_msec())
	var done: Array = []
	for id in _goal:
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it):
			done.append(id)
			continue
		if _pushed.has(id):
			# a farmer is holding it, the goal waits for them to let go
			continue
		if not it.is_inside_tree():
			continue  # mid-reparent: it would read as the origin
		var want: Transform3D = _goal[id]
		if _track.has(id):
			_place(it, _on_track(id, _track[id], now, delta))
			if _owner_ms(id, now) - float(_track[id].back()[0]) > BEHIND_MAX_MS * 2.0:
				done.append(id)
			continue
		var step: Transform3D = it.global_transform.interpolate_with(want, f)
		_place(it, step)
		if step.origin.distance_to(want.origin) < 0.002:
			_place(it, want)
			done.append(id)
	for id in done:
		_end_playback(id)


# Claim anything our own player holds, whichever way it got into the hands: carry_changed does not
# fire for all of them (hay and paper).
func _claim_held_copies() -> void:
	var me := _me()
	for id in _by_id:
		if int(_owner.get(id, 0)) == me:
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_held():
			continue
		if bool(_held.get(id, false)) or _hatch_recent(id):
			continue  # its owner says they are carrying it
		_claim(id, it)
		_carrying[id] = true
		_state_t = STATE_TICK


# Remember what we carry. Once it leaves a guest's hands (dropped or thrown) and has landed it goes to
# the host with its speed, where machines, belts and the truck actually run.
var _carrying := {}  # mp id -> true while our player holds it

func _hand_drops() -> void:
	var me := _me()
	for id in _by_id:
		if int(_owner.get(id, 0)) != me:
			continue
		var it: Variant = _by_id[id]
		if is_instance_valid(it) and it.is_held():
			_carrying[id] = true
	for id in _carrying.keys():
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not _mine(id):
			_carrying.erase(id)
			continue
		if it.is_held() or _in_forcetron(it):
			continue
		_carrying.erase(id)
		var thrown: bool = it.linear_velocity.length() > 2.5
		mp.trace.act("ev=%s id=%d kind=%s" % ["throw" if thrown else "drop", _iid(id), it.item_id])
		mp.trace.bump("throws" if thrown else "drops")
		if mp.is_host or not it.is_inside_tree() or _boarded.has(id) or _is_rider(it):
			continue
		if _container_near(it):
			_give_to_host(id, it)
		else:
			_flying[id] = [Time.get_ticks_msec(), -1]
	_land_flights()


# Our own physics flies what we throw, or it hangs in the air for a round trip. It goes to the host
# once it has landed (or after FLY_MAX_MS), and at once near a bucket or barrow, so that a lob into one
# counts there. A belt or a machine's mouth can take it on the way (_on_belt_caught, host_take).
const FLY_MAX_MS := 4000
const LANDED_V := 0.25     # m/s
const LANDED_MS := 250     # this long that slow: landed
const CONTAINER_NEAR := 3.0
var _flying := {}          # mp id -> [msec let go, msec it first looked landed or -1]

func _land_flights() -> void:
	var now := Time.get_ticks_msec()
	for id in _flying.keys():
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not _mine(id) or it.is_held() \
		or not it.is_inside_tree() or _boarded.has(id) or _is_rider(it):
			_flying.erase(id)
			continue
		var rb := it as RigidBody3D
		var f: Array = _flying[id]
		var still: bool = rb.sleeping or rb.freeze or (rb.linear_velocity.length() < LANDED_V \
			and rb.angular_velocity.length() < 1.0)
		if not still:
			f[1] = -1
		elif int(f[1]) < 0:
			f[1] = now
		if (still and now - int(f[1]) >= LANDED_MS) or now - int(f[0]) >= FLY_MAX_MS \
		or _container_near(it):
			_flying.erase(id)
			_give_to_host(id, rb)


func owns_at(at: Vector3) -> bool:
	var me := _me()
	for id in _owner:
		if _owner[id] == me:
			var it: Variant = _by_id.get(id)
			if is_instance_valid(it) and it.is_inside_tree() and it.global_position.distance_to(at) < 0.3:
				return true
	return false


# Bales and bricks in a barrow: the game holds them in its _blocks, {instance id: [item, place in the barrow]}, and moves
# them itself. Whoever takes the barrow takes them along.
var _barrow_at := {}   # mp id -> where a barrow that is not ours last stood: when we hear of the pick-up it is in our hands

func _note_barrows() -> void:
	for id in _barrow_at.keys():
		if not _by_id.has(id):
			_barrow_at.erase(id)
	for id in _by_id:
		var it: Variant = _by_id[id]
		if is_instance_valid(it) and it.is_inside_tree() and _is_a(it, "HayContainer") and bool(it.call("takes_blocks")) and not it.is_held() \
		and not _held.get(id, false) and not _pushed.has(id):
			_barrow_at[id] = it.global_transform


# The bales and bricks that stand in it: [[mp id, item, place in the barrow], ...]
func _in_tray(barrow: Node3D, stood: Transform3D) -> Array:
	var out: Array = []
	var tray: Variant = barrow.get("_hold_box")
	if not tray is AABB or not barrow.get("_blocks") is Dictionary:
		return out
	var back := stood.affine_inverse()
	# they stand on the tray's floor and on each other, and an item's own spot is at its foot
	var room := AABB(tray.position - Vector3(0.15, 0.6, 0.15), tray.size + Vector3(0.3, 1.6, 0.3))
	for id in _by_id:
		var it: Variant = _by_id[id]
		if it == barrow or not is_instance_valid(it) or bool(_held.get(id, false)) or not it.is_inside_tree() \
		or it.is_held() or not bool(barrow.call("_is_block", it)) or not room.has_point(back * it.global_position):
			continue
		out.append([id, it, back * it.global_transform])
	return out


func _claim_blocks(barrow: Node3D) -> void:
	var stood: Transform3D = _barrow_at.get(int(barrow.get_meta("mp_id", 0)), barrow.global_transform)
	if not barrow.get("_hold_box") is AABB or not barrow.get("_blocks") is Dictionary:
		return
	for e in _in_tray(barrow, stood):
		var it: Node = e[1]
		if not _mine(e[0]):
			_claim(e[0], it)
		it.freeze = true
		it.set_meta(PropManager.META_CLAIM, barrow.get_instance_id())
		barrow.add_collision_exception_with(it)
		it.add_collision_exception_with(barrow)
		barrow.get("_blocks")[it.get_instance_id()] = [it, e[2]]
	barrow.set("_blocks_at", stood)


# Our barrow went to somebody else: what is theirs by now stays as it is, the rest is let go.
func _leave_blocks(barrow: Node) -> void:
	var blocks: Dictionary = barrow.get("_blocks")
	for iid in blocks.keys():
		var it: Variant = blocks[iid][0]
		if is_instance_valid(it) and it.has_meta("mp_copy"):
			blocks.erase(iid)
			barrow.call("_unhold", it)
			it.set_meta(PropManager.META_CLAIM, get_instance_id())
			it.freeze = true
	barrow.call("_let_blocks_go", false)


func _container_near(n: Node3D) -> bool:
	var at := n.global_position
	for cid in _by_id:
		var c: Variant = _by_id[cid]
		if c != n and is_instance_valid(c) and c.is_inside_tree() \
		and c.global_position.distance_to(at) <= CONTAINER_NEAR and _is_a(c, "HayContainer"):
			return true
	return false


const GAVE_MS := 2000
var _gave := {}   # guest: mp id -> msec we handed it to the host

func _give_to_host(id: int, rb: RigidBody3D) -> void:
	if rb.get("_blocks") is Dictionary:
		for iid in rb.get("_blocks").keys():
			var it: Variant = rb.get("_blocks")[iid][0]
			if is_instance_valid(it) and _mine(int(it.get_meta("mp_id", 0))):
				_give_to_host(int(it.get_meta("mp_id")), it)
	_gave[id] = Time.get_ticks_msec()
	# just let go of: not to be taken straight back
	_taken_at[id] = Time.get_ticks_msec()
	_poured.erase(id)
	# its state as it left us: the host would keep the last one it heard, up to a
	# second old (a bucket poured out and put straight down)
	mp._rx_prop_state.rpc(PackedInt64Array([id]), [_state_of(rb)])
	var xf: Transform3D = rb.global_transform
	var vel := rb.linear_velocity
	var spin := rb.angular_velocity
	_set_owner(id, 1)
	_puppet(rb)
	_iev(id, "handover", rb, " to=host")
	# keep it moving the way it was thrown until the host's moves arrive
	_goal[id] = Transform3D(xf.basis, xf.origin + vel * 0.1)
	mp.to_host(&"_rx_prop_drop", [id, xf, vel, spin])


# Host only. A guest let go of its item: take our copy over at that spot and
# give it the guest's speed, so our physics, machines and belts carry on.
func on_drop(sender: int, id: int, xf: Transform3D, vel: Vector3, spin: Vector3) -> void:
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or int(_owner.get(id, 0)) != sender:
		return
	_held.erase(id)
	_rides.erase(id)
	if _barrow_at.has(id):
		_barrow_at[id] = xf   # what is in it is worked out from here
	if not host_take(it):
		return
	_place(it, xf)
	var rb := it as RigidBody3D
	rb.linear_velocity = vel
	rb.angular_velocity = spin
	rb.sleeping = false


var _sent_at := {}   # mp id -> msec of the last move we sent

# More items on the move than fit in a tick: the ones people see fly go first.
func _move_urgency(it: Node3D, at: Vector3, wait_ms: int, spots: Array) -> float:
	if it.call("is_held"):
		return 1e9 + wait_ms
	var near := INF
	for spot in spots:
		near = minf(near, at.distance_squared_to(spot))
	var speed := 1.0
	if it is RigidBody3D and not it.freeze:
		speed = clampf(it.linear_velocity.length(), 0.5, 5.0)
	return float(wait_ms) * speed / (1.0 + near / 100.0)


func _move_tick() -> void:
	_claim_held_copies()
	_claim_for_forcetron()
	_watch_hatches()
	_hand_drops()
	_watch_fetch()
	var now := Time.get_ticks_msec()
	var spots: Array = mp.world_sync.watcher_spots()
	var due: Array = []   # [-urgency, mp id, where it is]
	var me := _me()
	for id in _by_id:
		if int(_owner.get(id, 0)) != me:
			continue
		var it: Variant = _by_id[id]
		# out of the tree (mid-reparent) it reads as the origin and would
		# teleport the copy on the other side
		if not is_instance_valid(it) or not it.is_inside_tree():
			continue
		var xf: Transform3D = it.global_transform
		var last: Variant = _sent.get(id)
		if last != null and (last == xf or _same(last, xf)):
			continue
		var wait := now - int(_sent_at.get(id, now - 1000))
		if _flies_as_told(id, it, xf, wait):
			continue
		if wait < FAR_MOVE_MS and not it.call("is_held") and not mp.near_any(xf.origin, spots, FAR_MOVE_M):
			continue
		due.append([-_move_urgency(it, xf.origin, wait, spots), id, xf])
	if due.size() > MOVE_BUDGET:
		due.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		due.resize(MOVE_BUDGET)
	_send_moves(due, now)
	if due.is_empty() and not _told_flight.is_empty():
		mp._rx_prop_move.rpc(now, PackedByteArray())   # still here: what flies as told flies on
	if not _want.is_empty():
		var asking := PackedInt64Array()
		for id in _want:
			asking.append(id)
		_want.clear()
		mp._rx_prop_want.rpc(asking)


# due: [urgency, mp id, where it is]
func _send_moves(due: Array, now: int) -> void:
	for i in range(0, due.size(), MOVE_PACKET):
		var rows := StreamPeerBuffer.new()
		for d in due.slice(i, i + MOVE_PACKET):
			var xf: Transform3D = d[2]
			_sent[d[1]] = xf
			_sent_at[d[1]] = now
			_moving[d[1]] = true
			var speed := _speed_of(_by_id[d[1]])
			var spin: Vector3 = _by_id[d[1]].angular_velocity if speed != Vector3.ZERO else Vector3.ZERO
			_put_row(rows, d[1], xf, speed, spin)
			var left: int = _told_flight[d[1]][3] - 1 if _told_flight.has(d[1]) else FLY_REPEAT
			_told_flight[d[1]] = [xf, speed, spin, left]
		mp._rx_prop_move.rpc(now, rows.data_array)


var _fly_t := 0.0
var _told_flight := {}   # mp id -> [transform, speed, spin, moves still to send in any case], as last sent

# Not where the others work out by themselves that it is.
func _off_path(it: Node3D, at: Transform3D, told: Array, wait_ms: int) -> bool:
	var speed := _speed_of(it)
	var there := _flown_on(it, told[0], told[1], told[2], wait_ms / 1000.0)
	var off := at.origin - there.origin
	off -= speed * clampf(off.dot(speed) / speed.length_squared(), -FLY_STEP, FLY_STEP)
	return off.length_squared() > FLY_OFF_M * FLY_OFF_M \
		or there.basis.get_rotation_quaternion().angle_to(at.basis.get_rotation_quaternion()) > FLY_OFF_TURN


# In flight on the path the others know.
func _flies_as_told(id: int, it: Node3D, at: Transform3D, wait_ms: int) -> bool:
	var told: Array = _told_flight.get(id, [])
	# slower than this it tumbles on the ground
	if told.is_empty() or _speed_of(it).length_squared() < 1.0 or it.call("is_held"):
		_told_flight.erase(id)
		return false
	if _off_path(it, at, told, wait_ms):
		told[3] = FLY_REPEAT + 1
		return false
	return told[3] <= 0 and wait_ms < FLY_AGAIN_MS


# Between two move ticks: what has just left its path.
func _flight_tick() -> void:
	var now := Time.get_ticks_msec()
	var due: Array = []
	for id in _told_flight.keys():
		var it: Variant = _by_id.get(id)
		if due.size() >= MOVE_PACKET:
			break
		# slow or lying: nobody takes it to fly on
		if not is_instance_valid(it) or not _mine(id) or not it.is_inside_tree() or _speed_of(it).length_squared() < 1.0:
			_told_flight.erase(id)
			continue
		var told: Array = _told_flight[id]
		if told[3] > 0:
			continue
		if it.call("is_held"):
			_told_flight.erase(id)
		elif _off_path(it, it.global_transform, told, now - int(_sent_at.get(id, now))):
			told[3] = FLY_REPEAT + 1
			due.append([0.0, id, it.global_transform])
	_send_moves(due, now)


func _speed_of(it: Node3D) -> Vector3:
	return it.linear_velocity if it is RigidBody3D and not it.freeze and not it.sleeping else Vector3.ZERO


# MOVE_ROW bytes: id, position, rotation in 1/32767, speed in cm/s, spin in rad/100 s. on_move reads it.
func _put_row(to: StreamPeerBuffer, id: int, xf: Transform3D, speed: Vector3, spin: Vector3) -> void:
	var q := xf.basis.get_rotation_quaternion()
	to.put_64(id)
	to.put_float(xf.origin.x)
	to.put_float(xf.origin.y)
	to.put_float(xf.origin.z)
	for v in [q.x, q.y, q.z, q.w]:
		to.put_16(roundi(v * 32767.0))
	for v in [speed.x, speed.y, speed.z, spin.x, spin.y, spin.z]:
		to.put_16(clampi(roundi(v * 100.0), -32767, 32767))


func _same(a: Transform3D, b: Transform3D) -> bool:
	if a.origin.distance_squared_to(b.origin) > MOVE_EPS * MOVE_EPS:
		return false
	return a.basis.x.distance_squared_to(b.basis.x) < BASIS_EPS * BASIS_EPS \
		and a.basis.y.distance_squared_to(b.basis.y) < BASIS_EPS * BASIS_EPS


# Moves can get lost and nothing would ever correct the last one: an item that
# came to rest sends where it lies once more, reliably, on the state tick.
var _moving := {}  # mp id -> true: it moved since we last said where it rests

func _send_rests() -> void:
	var ids := PackedInt64Array()
	var xfs: Array = []
	for id in _moving.keys():
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not _mine(id) or not it.is_inside_tree():
			_moving.erase(id)
			continue
		var last: Variant = _sent.get(id)
		if last == null or not _same(last, it.global_transform):
			continue  # still on its way
		_moving.erase(id)
		ids.append(id)
		xfs.append(last)
		if ids.size() >= REST_BUDGET:
			break
	if ids.size() > 0:
		mp._rx_prop_rest.rpc(ids, xfs)


var _state_at := 0

func _state_tick() -> void:
	_send_rests()
	var ids := PackedInt64Array()
	var states: Array = []
	# by turns, or items that change all the time (buckets being filled) take the whole budget
	var keys: Array = _by_id.keys()
	var total := keys.size()
	var start := _state_at % maxi(total, 1)
	var walked := 0
	while walked < total:
		var id: int = keys[(start + walked) % total]
		walked += 1
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not _mine(id):
			continue
		var st := _state_of(it)
		var h := st.hash()
		if int(_hash.get(id, 0)) == h:
			continue
		_hash[id] = h
		ids.append(id)
		states.append(st)
		if ids.size() >= STATE_BUDGET:
			break
	_state_at = (start + walked) % maxi(total, 1)
	if ids.size() > 0:
		mp._rx_prop_state.rpc(ids, states)


func _census_tick() -> void:
	var ids := PackedInt64Array()
	var have := PackedInt64Array()
	for id in _by_id:
		if is_instance_valid(_by_id[id]):
			if _mine(id):
				ids.append(id)
			else:
				have.append(id)
	mp._rx_prop_census.rpc(ids, have)


# ------------------------------------------------------------------ from the net

func on_add(sender: int, id: int, item_id: String, xf: Transform3D, state: Dictionary) -> void:
	var have: Variant = _by_id.get(id)
	if is_instance_valid(have):
		if _mine(id):
			return   # taken since we asked for it
		_track.erase(id)
		_goal[id] = xf
		return
	if mp.is_host and sender != _me() and _just_gone(id):
		mp.trace.bump("add_after_gone")
		mp.trace.note("item add refused: it went here %d ms ago" % (Time.get_ticks_msec() - int(_dead[id])))
		mp._rx_prop_gone.rpc_id(sender, id)
		return
	if not ItemDb.has_item(item_id):
		return
	mp.factory_join()   # before _busy, as in _remove_copy
	_busy = true
	var it: Variant = props.spawn(item_id, xf, state)
	_busy = false
	if it != null:
		_adopt(it, id, sender)
		_note_held(id, state)


func on_del(ids: PackedInt64Array, why := "guest") -> void:
	for id in ids:
		if _mine(id):
			continue
		var it: Variant = _by_id.get(id)
		_gone(id, it, why)
		on_gone(id)


# Guest: the host's belt took these and they are rows now (see below).
func on_boarded(ids: PackedInt64Array) -> void:
	var rp := _belt_replay()
	for id in ids:
		if _mine(id):
			continue
		var it: Variant = _by_id.get(id)
		# a picture of it stays until its row is on our belt: mp_belts plays the host's words back
		# a little later. Far from our player belts get a word every 2 s, there it goes at once.
		var waits: bool = rp and is_instance_valid(it) and not _rp_shown.has(id) and not _far_from_me(it)
		var way := _way_to_belt(id, it) if waits else []
		_gone(id, it, "belt_eaten")
		_forget(id)
		if not is_instance_valid(it):
			continue
		if waits:
			var g := _row_wait_ghost(it)
			_remove_copy(it)
			if g != null:
				_rp_wait[g] = [id, Time.get_ticks_msec(), way]
		elif rp:
			_rp_shown.erase(id)
			_remove_copy(it)
		elif not _sink_onto_belt(it):
			_remove_copy(it)


# items the host's belt took, waiting for their rows here; rows that came first
const RP_WAIT_MS := 700   # a near belt's row shows within ~0.3 s even at 100 ms lag
const RP_NEAR_M := 40.0
var _rp_wait := {}   # its picture (_row_wait_ghost) -> [mp id, msec, _way_to_belt]
var _rp_shown := {}  # mp id -> msec

func _belt_replay() -> bool:
	return _belts() != null and _belts().replay_on


# mp_belts: the row of item `id` is on our belt now (this frame).
func rp_row_shown(id: int) -> void:
	for it in _rp_wait.keys():
		if int(_rp_wait[it][0]) == id:
			_rp_wait.erase(it)
			if is_instance_valid(it):
				it.queue_free()
			return
	_rp_shown[id] = Time.get_ticks_msec()


# Only the item's meshes: the item itself goes at once, or it could still be picked up or pushed.
func _row_wait_ghost(it: Node3D) -> Node3D:
	if not is_instance_valid(world) or not it.is_inside_tree():
		return null
	var g := Node3D.new()
	g.name = "MPRowWait"
	world.add_child(g)
	g.global_transform = it.global_transform
	for mesh: MeshInstance3D in it.find_children("*", "MeshInstance3D", true, false):
		if not mesh.is_visible_in_tree():
			continue
		var copy := mesh.duplicate(0) as Node3D
		for child in copy.get_children():
			child.free()
		g.add_child(copy)
		copy.global_transform = mesh.global_transform
	return g


# Our copy trails the host's, so it is still in the air when the belt there takes it: the rest of its
# flight, and last where it lies on the belt.
const WAY_STEP_MS := 20.0

func _way_to_belt(id: int, it: Node3D) -> Array:
	var way: Array = [it.global_transform]
	if _track.has(id) and _shown_at.has(id):
		var at: float = _shown_at[id]
		var taken := _owner_ms(id, Time.get_ticks_msec())
		var off: Vector3 = _apart.get(id, Vector3.ZERO)
		for k in range(1, ceili(clampf(taken - at, 0.0, BEHIND_MAX_MS) / WAY_STEP_MS) + 1):
			var xf := _path_at(id, _track[id], at + k * WAY_STEP_MS)
			xf.origin += off * exp(-k * WAY_STEP_MS / 1000.0 * APART_FADE)
			way.append(xf)
	# the word can be late, then the flight goes on through the belt
	var out: Array = []
	for n in range(way.size(), 0, -2):
		var last: Transform3D = way[n - 1]
		var deck: Variant = _deck_under(last.origin)
		if deck == null:
			continue
		var met := absf(deck.y - last.origin.y) < 0.1
		if met or out.is_empty():
			out = way.slice(0, n) + [Transform3D(last.basis, deck)]
		if met:
			break
	return out


func _far_from_me(n: Node3D) -> bool:
	var me: Variant = _player()
	if me == null or not n.is_inside_tree():
		return false
	return me.global_position.distance_to(n.global_position) > RP_NEAR_M


func _rp_wait_tick(delta: float) -> void:
	if _rp_wait.is_empty() and _rp_shown.is_empty():
		return
	var now := Time.get_ticks_msec()
	for it in _rp_wait.keys():
		if not is_instance_valid(it):
			_rp_wait.erase(it)
		elif now - int(_rp_wait[it][1]) > RP_WAIT_MS:
			_rp_wait.erase(it)
			it.queue_free()
		elif not _rp_wait[it][2].is_empty():
			var way: Array = _rp_wait[it][2]
			var into: float = (now - int(_rp_wait[it][1])) / WAY_STEP_MS
			if into < way.size() - 2:
				it.global_transform = way[int(into)].interpolate_with(way[int(into) + 1], fmod(into, 1.0))
			else:
				it.global_position = it.global_position.lerp(way.back().origin, 1.0 - exp(-14.0 * delta))
	for id in _rp_shown.keys():
		if now - int(_rp_shown[id]) > RP_WAIT_MS:
			_rp_shown.erase(id)


# An item that lands on a belt becomes one of the belt's rows. The host's "it is gone" comes at once,
# the row only with the belt's next word. So a copy the host's belt took stays, settling onto the deck,
# until a new row shows up where it is, at most SINK_MS.
const SINK_MS := 600
const SINK_ROW_R := 1.0
var _sinking := {}   # copy -> [msec, deck spot, the row there before (seq or -1)]
var _belted := {}    # host: mp id -> true, its belt took it this frame (see _on_belt_caught)

func _sink_onto_belt(it: Node3D) -> bool:
	if not it.is_inside_tree() or (it.has_method("is_held") and it.is_held()):
		return false
	var at := it.global_position
	var deck: Variant = _deck_under(at)
	if deck == null:
		deck = at   # our copy is a little off the belt (it trails the host's): stay put
	_sinking[it] = [Time.get_ticks_msec(), deck, _row_near(at)]
	return true


# The deck point under `at` when it lies over a belt (within its width, a little above it).
func _deck_under(at: Vector3) -> Variant:
	var best := INF
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree() or not p.has_method("_nearest"):
			continue
		var mid: Variant = p.get("_mid")
		var half: Variant = p.get("_half_len")
		if mid is Vector3 and half != null and mid.distance_to(at) > float(half) + 1.5:
			continue
		var n: Dictionary = p.call("_nearest", at)
		var s := float(n.get("s", -1.0))
		if s < 0.0 or s > float(p.call("path_length")) + 0.1:
			continue
		var lift := float(n.get("lift", 9.0))
		if absf(float(n.get("side", 9.0))) <= 0.75 and lift > -0.25 and lift < 1.6 and absf(lift) < absf(best):
			best = lift
	return at + Vector3.UP * (clampf(best, 0.0, 0.25) - best) if best != INF else null


func _settle_sinking(delta: float) -> void:
	if _sinking.is_empty():
		return
	var now := Time.get_ticks_msec()
	for it in _sinking.keys():
		if not is_instance_valid(it):
			_sinking.erase(it)
			continue
		var e: Array = _sinking[it]
		it.global_position = it.global_position.lerp(e[1], clampf(delta * 14.0, 0.0, 1.0))
		var row := _row_near(it.global_position)
		if (row >= 0 and row != int(e[2])) or now - int(e[0]) >= SINK_MS:
			_sinking.erase(it)
			_remove_copy(it)


func on_rest(sender: int, ids: PackedInt64Array, xfs: Array) -> void:
	for i in ids.size():
		if not _movable(sender, ids[i], false):   # a late one must not undo a claim
			continue
		_goal[ids[i]] = xfs[i]
		# the moves before it are still being played back: it ends them
		if _track.has(ids[i]):
			var list: Array = _track[ids[i]]
			var at: float = _shown_at.get(ids[i], 0.0)
			var was := _path_at(ids[i], list, at).origin
			list.back()[1] = xfs[i]
			list.back()[2] = Vector3.ZERO
			_leave_from(ids[i], was, _path_at(ids[i], list, at).origin)


# Is this ours to move for them? A lost or late move must not bring an old owner back, so
# only the reliable messages say whose it is.
func _movable(sender: int, id: int, owns: bool) -> bool:
	if _mine(id):
		return false
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it):
		if not _just_handed(id):
			_want[id] = sender
		return false
	if int(_owner.get(id, 0)) != sender:
		if not owns:
			return false
		_set_owner(id, sender)
		_puppet(it)
	return not it.is_held()


var _track := {}      # mp id -> [[sender's msec, transform, speed, spin], ...] still to be played back
var _heard := {}      # peer id -> its msec of the newest message
var _clock_off := {}  # peer id -> our msec - theirs, by the quickest message lately
const BEHIND_MS := 130.0       # shown this far back: one move tick and some jitter
const BEHIND_MAX_MS := 400.0
const BEHIND_RATE := 0.15      # of real time: how fast it changes, all at once it is a jump
var _behind := {}     # mp id -> how far back it is shown
const TRACK_MAX := 12

func on_move(sender: int, stamp: int, rows: PackedByteArray) -> void:
	var from := StreamPeerBuffer.new()
	from.data_array = rows
	var off := float(Time.get_ticks_msec() - stamp)
	# creeps up, so one quick message long ago does not count for good
	_clock_off[sender] = minf(off, float(_clock_off.get(sender, off)) + 0.2)
	_heard[sender] = maxf(stamp, _heard.get(sender, 0.0))
	for i in rows.size() / MOVE_ROW:
		from.seek(i * MOVE_ROW)
		var id := from.get_64()
		if not _movable(sender, id, false):
			continue
		var at := Vector3(from.get_float(), from.get_float(), from.get_float())
		var q := Quaternion(from.get_16(), from.get_16(), from.get_16(), from.get_16())
		var speed := Vector3(from.get_16(), from.get_16(), from.get_16()) / 100.0
		var spin := Vector3(from.get_16(), from.get_16(), from.get_16()) / 100.0
		if not at.is_finite() or q.length_squared() < 1.0:
			continue
		var now_xf: Transform3D = _by_id[id].global_transform
		var to := Transform3D(Basis(q.normalized()).scaled_local(now_xf.basis.get_scale()), at)
		var list: Array = _track.get(id, [])
		if list.is_empty() or not _goal.has(id):
			# it stood here until a tick before this
			list = [[stamp - MOVE_TICK * 1000.0, now_xf, Vector3.ZERO, Vector3.ZERO]]
			_shown_at.erase(id)
			_apart.erase(id)
		elif stamp <= float(list.back()[0]):
			continue
		var was: Variant = _path_at(id, list, _shown_at[id]).origin if _shown_at.has(id) else null
		list.append([float(stamp), to, speed, spin])
		if was != null:
			_leave_from(id, was, _path_at(id, list, _shown_at[id]).origin)
		if list.size() > TRACK_MAX:
			list.pop_front()
		_track[id] = list
		_goal[id] = to


func _owner_ms(id: int, now: float) -> float:
	return now - float(_clock_off.get(int(_owner.get(id, 0)), 0.0))


# Where a copy is on its way at this moment, by its owner's clock.
func _on_track(id: int, list: Array, now: float, delta: float) -> Transform3D:
	# nothing comes while an item flies as told: that is no slow line
	var gap := float(list.back()[0]) - float(list[-2][0]) if list[-2][2] == Vector3.ZERO else 0.0
	var behind := move_toward(float(_behind.get(id, BEHIND_MS)), clampf(gap * 1.3, BEHIND_MS, BEHIND_MAX_MS), delta * 1000.0 * BEHIND_RATE)
	_behind[id] = behind
	var at := _owner_ms(id, now) - behind
	# its game may stand still: no further than this without a word from there
	at = minf(at, _heard.get(int(_owner.get(id, 0)), 0.0) + COAST_MS)
	var to := _path_at(id, list, at)
	var on_time: float = _shown_at.get(id, at) + delta * 1000.0
	if absf(at - on_time) > AT_LEAP_MS:
		_leave_from(id, _path_at(id, list, on_time).origin, to.origin)
	_shown_at[id] = at
	if _apart.has(id):
		_apart[id] *= exp(-delta * APART_FADE)
		to.origin += _apart[id]
	return to


# By its owner's words: between two of them, or in flight past one.
func _path_at(id: int, list: Array, at: float) -> Transform3D:
	var last: Array = list.back()
	if at >= last[0]:
		if last[2] == Vector3.ZERO:
			return last[1]
		# its owner is only quiet about what flies: a slow one has stopped, or its last word is lost
		var on: float = at - last[0]
		if last[2].length_squared() < 1.0:
			on = minf(on, COAST_MS)
		return _flown_on(_by_id[id], last[1], last[2], last[3], on / 1000.0)
	var k := 1
	while k < list.size() - 1 and list[k][0] < at:
		k += 1
	var a: Array = list[k - 1]
	var b: Array = list[k]
	var from: Transform3D = a[1]
	var since: float = a[0]
	if a[2] != Vector3.ZERO:
		# on its path until just before the next word, whatever made that necessary came after
		since = maxf(since, b[0] - FLY_TICK * 1000.0)
		from = _flown_on(_by_id[id], from, a[2], a[3], maxf(minf(at, since) - a[0], 0.0) / 1000.0)
	return from.interpolate_with(b[1], clampf((at - since) / maxf(b[0] - since, 1.0), 0.0, 1.0))


# A word that puts it elsewhere than it is shown: how far off that was goes away over a few frames.
const COAST_MS := 250.0
const AT_LEAP_MS := 50.0
const APART_FADE := 12.0
const APART_MAX := 3.0
var _shown_at := {}   # mp id -> its owner's msec it is shown at
var _apart := {}      # mp id -> how far from its path it still is

func _leave_from(id: int, here: Vector3, path: Vector3) -> void:
	var off: Vector3 = _apart.get(id, Vector3.ZERO) + here - path
	_apart[id] = off if off.length_squared() < APART_MAX * APART_MAX else Vector3.ZERO


# An item in flight flies on by itself until the next word.
const SPACE_DAMP := 0.1   # the engine adds this to an item's own

func _flown_on(it: RigidBody3D, from: Transform3D, speed: Vector3, spin: Vector3, secs: float) -> Transform3D:
	var damp := it.linear_damp + SPACE_DAMP
	var at := from.origin + speed * (1.0 - exp(-damp * secs)) / damp
	if absf(speed.y) > 0.3 and speed.length_squared() > 1.0:
		at.y -= 4.9 * secs * secs * (1.0 - damp * secs / 3.0)
	damp = it.angular_damp + SPACE_DAMP
	var turn := spin.length() * (1.0 - exp(-damp * secs)) / damp
	return Transform3D(Basis(spin.normalized(), turn) * from.basis if turn > 0.001 else from.basis, at)


func on_state(sender: int, ids: PackedInt64Array, states: Array) -> void:
	for i in ids.size():
		var id: int = ids[i]
		if _mine(id):
			continue
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it):
			if not _just_handed(id):
				_want[id] = sender
			continue
		var st: Dictionary = states[i]
		_hand_hay(id)
		it.from_state(st)
		_note_told(it)
		it.needle_index = int(st.get("needle", -1))
		_note_held(id, st)


func _note_held(id: int, st: Dictionary) -> void:
	if st.get("held", false):
		_held[id] = true
	else:
		_held.erase(id)
	var ride: Variant = st.get("ride")
	if ride is Array and ride.size() == 2 and ride[0] is int and ride[1] is Transform3D:
		_rides[id] = [ride[0], ride[1], 0]
	elif _rides.has(id) and _rides[id][2] == 0:   # tipped out
		_rides.erase(id)


# We gave this one to the host's belt a moment ago. A move or state already on its way must not make
# us ask for it back, or there is a second, loose copy here.
const HANDED_MS := 3000

func _just_handed(id: int) -> bool:
	if not _handed.has(id):
		return false
	if Time.get_ticks_msec() - int(_handed[id]) < HANDED_MS:
		return true
	_handed.erase(id)
	return false


func on_claim(sender: int, id: int) -> void:
	var it: Variant = _by_id.get(id)
	var alive: bool = is_instance_valid(it)
	# the host has used this one up in the time it took them to grab it
	if not alive and mp.is_host and sender != _me():
		mp._rx_prop_gone.rpc(id)
		_forget(id)
		_dead_note(id)   # their add may follow
		return
	# a hatch is emptying it: nobody pulls it out
	if alive and mp.is_host and sender != _me() and it.get("docked_in") != null:
		mp._rx_prop_claim.rpc(id)
		return
	var was_mine := _mine(id)
	# the host's word for what we handed over, while we have picked it up again: our own claim is on its way. Only the
	# first one: what comes after it is news.
	if sender == 1:
		var gave := int(_gave.get(id, -100000))
		_gave.erase(id)
		if was_mine and Time.get_ticks_msec() - gave < GAVE_MS:
			return
	# Two players took it in the same moment: the lower id keeps it, the other lets go.
	if alive and was_mine and sender != _me() and it.is_held():
		if _me() < sender:
			mp._rx_prop_claim.rpc(id)
			return
		_owner[id] = sender
		_let_go(it)
	_set_owner(id, sender)
	if sender != _me():
		_taken_at[id] = Time.get_ticks_msec()
	if not alive:
		return
	if was_mine and sender != _me() and it is HayTuft:
		mp._rx_prop_fill.rpc_id(sender, id, it.strands, [])
	if was_mine and sender != _me() and _is_a(it, "HayContainer"):
		mp._rx_prop_fill.rpc_id(sender, id, int(it.get("stored")), it.get("scrap").duplicate() if it.get("scrap") is Array else [])
	if mp.is_host and sender != _me():
		# Two claims can cross on the way, and then each side thinks the other owns it. The order
		# the host saw them in counts for everybody.
		mp._rx_prop_owner.rpc(id, sender)
		# they took it off our belt: without this our belt keeps carrying the copy
		if _is_rider(it):
			_release_rider(it)
	if sender == _me():
		_release(it)
	else:
		_puppet(it)


# The host's word on who owns an item.
func on_owner(id: int, owner: int) -> void:
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or int(_owner.get(id, 0)) == owner:
		return
	_set_owner(id, owner)
	if owner == _me():
		_release(it)
		return
	if it.is_held():
		_let_go(it)
	_puppet(it)


# Host: somebody is not sure about these.
func on_ask(sender: int, ids: PackedInt64Array) -> void:
	for id in ids:
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it):
			mp._rx_prop_gone.rpc_id(sender, id)
		else:
			mp._rx_prop_owner.rpc_id(sender, id, int(_owner.get(id, _me())))


func _let_go(it: Node) -> void:
	var carry: Variant = _carry_tool()
	if carry == null or not carry.is_carrying():
		return
	if carry.held() == it:
		carry.drop()
	else:
		carry.drop_all()


func on_want(sender: int, ids: PackedInt64Array) -> void:
	for id in ids:
		if not _mine(id):
			continue
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not it.is_inside_tree():
			continue
		mp._rx_prop_add.rpc_id(sender, id, String(it.item_id),
			it.global_transform, _state_of(it))


# The owner lists what it still has. Anything of theirs we are holding on to that is not on the list
# is gone; anything on the list we lack, we ask for. have: what they
# have but take for somebody else's. That is not gone, we only disagree about the owner, and the host's
# word settles it.
func on_census(sender: int, ids: PackedInt64Array, have: PackedInt64Array) -> void:
	if not _ready_map:
		return   # the whole list is still on its way
	var theirs := {}
	for id in ids:
		theirs[id] = true
	var still := {}
	for id in have:
		still[id] = true
	var drop: Array = []
	var unsure := PackedInt64Array()
	for id in _by_id:
		if int(_owner.get(id, 0)) != sender or theirs.has(id):
			continue
		if still.has(id):
			unsure.append(id)
		else:
			drop.append(id)
	if mp.is_host:
		for id in unsure:
			_claim(id, _by_id.get(id))
	elif unsure.size() > 0:
		mp.to_host(&"_rx_prop_ask", [unsure])
	for id in drop:
		on_gone(id)
	var missing := PackedInt64Array()
	for id in ids:
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it):
			missing.append(id)
	if missing.size() > 0:
		mp._rx_prop_want.rpc_id(sender, missing)


# ------------------------------------------------------------------ joining

# Host side: hand a client the whole yard, in batches so no single packet gets
# out of hand. Sent right after the client reports it is in the world.
func send_all(pid: int) -> void:
	for id in _dead.keys():   # its game counts on from the highest number that is left
		if int(id) >> 31 == pid:
			_dead.erase(id)
	var ids := PackedInt64Array()
	var owners := PackedInt32Array()
	var entries: Array = []
	var first := true
	for id in _by_id:
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_inside_tree():
			continue
		ids.append(id)
		owners.append(int(_owner.get(id, 1)))
		var st := _state_of(it)
		# someone else carrying it right now
		if _held.has(id):
			st["held"] = true
		if _rides.has(id) and _rides[id][2] == 0:   # in somebody's wheelbarrow
			st["ride"] = [_rides[id][0], _rides[id][1]]
		entries.append({
			"id": String(it.item_id),
			"xform": it.global_transform,
			"state": st,
		})
		if entries.size() >= RESET_BATCH:
			mp._rx_prop_reset.rpc_id(pid, first, ids, owners, entries)
			first = false
			ids = PackedInt64Array()
			owners = PackedInt32Array()
			entries = []
	mp._rx_prop_reset.rpc_id(pid, first, ids, owners, entries)
	mp._rx_prop_reset_end.rpc_id(pid)


# What our player bought since we came in, before the host's list was here: it is kept over the list and said afterwards.
# Not what was made out of the yard's own things: the list brings those back.
const EARLY_M := 6.0
var _early: Array = []

func _early_ones() -> Array:
	var pl: Variant = _player()
	if pl == null:
		return []
	return _early.filter(func(it: Variant) -> bool:
		return is_instance_valid(it) and not it.is_queued_for_deletion() and it.is_inside_tree() and not it.has_meta("mp_id") \
			and props.items.has(it) and ItemDb.price(String(it.item_id)) > 0.0 \
			and (it.is_held() or it.global_position.distance_to(pl.global_position) < EARLY_M))


func on_reset(first: bool, ids: PackedInt64Array, owners: PackedInt32Array, entries: Array) -> void:
	if first:
		mp.factory_join()
		_late_boards.clear()
		_busy = true
		_early = _early_ones()
		var kept: Array = _early.map(func(it: Node) -> Array: return [String(it.item_id), it.global_transform, it.to_state()])
		props.clear()
		_early.clear()
		for e in kept:
			var it: Variant = _props_spawn(e[0], e[1], e[2])
			if it != null:
				_early.append(it)
		_busy = false
		for d in _item_tables():
			d.clear()
		_want.clear()
		for it in _sinking.keys():
			if is_instance_valid(it):
				_remove_copy(it)
		_sinking.clear()
	for i in ids.size():
		var e: Dictionary = entries[i]
		var item_id: String = e.get("id", "")
		if not ItemDb.has_item(item_id):
			continue
		_busy = true
		var it: Variant = _props_spawn(item_id, e.get("xform", Transform3D.IDENTITY), e.get("state", {}))
		_busy = false
		if it != null:
			_adopt(it, ids[i], owners[i])
			_note_held(ids[i], e.get("state", {}))


func on_reset_end() -> void:
	_ready_map = true
	for it in _early:
		if is_instance_valid(it) and props.items.has(it):
			_on_added(it)
	_early.clear()


# A peer left: the host keeps their things and takes over sending them.
func peer_gone(pid: int) -> void:
	for id in _owner:
		if int(_owner[id]) != pid:
			continue
		_set_owner(id, 1)
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it):
			continue
		if _me() == 1:
			_release(it)


# ------------------------------------------------------------------ Forcetron
#
# It cannot pull a frozen body, and everything somebody else owns is one here. So what it aims at
# while pulling becomes ours first, and once it lets go it goes back to the host like anything
# dropped.
const FORCE_CONE := 0.8     # how close to the middle of the view

var _force_m := 0.0

# Metres along the beam.
func _force_reach() -> float:
	if _force_m == 0.0:
		_force_m = float((Cfg.get_script() as Script).get_script_constant_map().get("FORCETRON_RANGE", 9.0))
	return _force_m


func _forcetron() -> Variant:
	var pl: Variant = _player()
	var tool: Variant = pl.get("forcetron") if pl != null else null
	return tool if is_instance_valid(tool) else null


func _in_forcetron(it: Node) -> bool:
	var tool: Variant = _forcetron()
	if tool == null:
		return false
	var pulled: Variant = tool.get("_targets")
	return pulled is Array and pulled.has(it)


var _force_claimed := {}  # mp id -> msec we took it for the Forcetron

func _claim_for_forcetron() -> void:
	var now := Time.get_ticks_msec()
	# taken for the Forcetron: once it holds them they count as carried (and go back to
	# the host when it lets go); what it did not take within a moment goes back now
	for id in _force_claimed.keys():
		var it: Variant = _by_id.get(id)
		if not is_instance_valid(it) or not _mine(id):
			_force_claimed.erase(id)
		elif _in_forcetron(it):
			_carrying[id] = true
			_force_claimed.erase(id)
		elif now - int(_force_claimed[id]) > 1500:
			_force_claimed.erase(id)
			if not mp.is_host and not it.is_held():
				_give_to_host(id, it)
	var tool: Variant = _forcetron()
	if tool == null or not tool.has_method("is_active") or not bool(tool.call("is_active")):
		return
	var pulled: Variant = tool.get("_targets")
	if pulled is Array:
		for it in pulled:
			if is_instance_valid(it) and it.has_meta("mp_id") and _mine(int(it.get_meta("mp_id"))):
				_carrying[int(it.get_meta("mp_id"))] = true
	if not tool.has_method("is_pulling") or not bool(tool.call("is_pulling")):
		return
	var pl: Variant = _player()
	var eye: Vector3 = pl.eye_position()
	var look: Vector3 = pl.look_direction()
	for id in _by_id.keys():
		if _mine(id) or bool(_held.get(id, false)):
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not it.is_inside_tree() or it.is_held() or in_hands(it):
			continue
		if _is_rider(it) or it.get("docked_in") != null \
		or (tool.has_method("pulls_kind") and not bool(tool.call("pulls_kind", String(it.item_id)))):
			continue
		var to: Vector3 = it.global_position - eye
		if to.length() > _force_reach() or to.normalized().dot(look) < FORCE_CONE:
			continue
		_claim(id, it)
		_force_claimed[id] = now


# ------------------------------------------------------------------ dump hatch
#
# The hatch is a machine and runs on the host only. So a guest's wheelbarrow that docks here, or is
# pushed onto a hatch that wants it, goes to the host with its load, and the host's hatch takes it.
const HATCH_PUSH_MS := 300    # pushed onto a hatch that wants it this long: load it
const HATCH_AGAIN_MS := 2000
var _hatch_near := {}   # mp id -> msec it was first pushed onto a hatch that wanted it
var _hatch_sent := {}   # mp id -> msec we last asked the host

func _hatch_recent(id: int) -> bool:
	return Time.get_ticks_msec() - int(_hatch_sent.get(id, -100000)) < HATCH_AGAIN_MS


func _watch_hatches() -> void:
	if mp.is_host:
		return
	var builds: Variant = world.get("builds")
	if not is_instance_valid(builds) or not builds.has_method("hatch_wanting"):
		return
	var pl: Variant = _player()
	if pl == null:
		return
	var carry: Variant = _carry_tool()
	var held: Variant = carry.call("held") if carry != null else null
	var now := Time.get_ticks_msec()
	# The game can still start a docking in our frozen copy of a hatch (with a barrow just handed to the
	# host), and then it stays busy for good. Anything not ours that it holds is let go of.
	var hatches: Variant = builds.get("dump_hatches")
	if hatches is Array:
		for h in hatches:
			if not is_instance_valid(h) or int(h.get("_state")) == 0:
				continue
			var ld: Variant = h.get("_load")
			if not is_instance_valid(ld) or not ld.has_meta("mp_id") or not _mine(int(ld.get_meta("mp_id"))):
				if is_instance_valid(ld) and ld.get("docked_in") == h:
					ld.set("docked_in", null)
				h.set("_load", null)
				h.set("_state", 0)
	var me := _me()
	for id in _by_id.keys():
		if int(_owner.get(id, 0)) != me:
			continue
		var it: Variant = _by_id[id]
		if not is_instance_valid(it) or not _is_a(it, "HayContainer"):
			continue
		var hatch: Variant = it.get("docked_in")
		var docked: bool = is_instance_valid(hatch)
		if not docked:
			hatch = null
			var w: Variant = builds.call("hatch_wanting", it, pl.global_position) if is_instance_valid(held) and it == held else null
			if not is_instance_valid(w):
				_hatch_near.erase(id)
			elif now - int(_hatch_near.get_or_add(id, now)) >= HATCH_PUSH_MS:
				hatch = w
		if hatch == null or _hatch_recent(id):
			continue
		_hatch_sent[id] = now
		_hatch_near.erase(id)
		if docked:
			# our copy of the hatch is frozen: undo its half-done docking, the host's does it
			hatch.set("_load", null)
			hatch.set("_state", 0)
			it.set("docked_in", null)
		if it == held and carry.has_method("drop"):
			carry.call("drop")
		_carrying.erase(id)
		_give_to_host(id, it)
		mp.to_host(&"_rx_hatch_load", [id, hatch.global_position])


# Host: a guest's wheelbarrow wants into the dump hatch at `at`. It came with
# _give_to_host just before (same channel, in order), so it is ours by now.
func on_hatch_load(sender: int, id: int, at: Vector3) -> void:
	if not mp.is_host:
		return
	var it: Variant = _by_id.get(id)
	if not is_instance_valid(it) or not _is_a(it, "HayContainer"):
		return
	if int(_owner.get(id, 0)) == sender:
		_held.erase(id)
		host_take(it)
	if not _mine(id):
		return
	var builds: Variant = world.get("builds") if is_instance_valid(world) else null
	var hatches: Variant = builds.get("dump_hatches") if is_instance_valid(builds) else null
	if not (hatches is Array):
		return
	var best: Variant = null
	var best_d := 2.5
	for h in hatches:
		if not is_instance_valid(h):
			continue
		var d: float = h.global_position.distance_to(at)
		if d < best_d:
			best_d = d
			best = h
	if best == null or bool(best.call("is_busy")) or not bool(best.call("will_take", it)):
		mp.trace.note("hatch load %d refused (hatch %s)" % [id, best])
		return
	best.call("take", it)
	mp.trace.note("hatch load %d from %d: taken" % [id, sender])
