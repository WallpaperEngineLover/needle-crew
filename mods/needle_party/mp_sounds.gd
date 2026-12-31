extends Node

# What a guest does not hear by itself. Items land, machines take hay in and scanners scan on the host only, so
# the host passes these sounds on to the guests within reach. Every 3D sound of the game goes through one function,
# which mp.gd hooks (AUDIO_HOOK).
# An item somebody threw or dropped is theirs until it lies still: a guest says how it lands, for the host and, from
# there, for the other guests.

const KEYS := ["wad_land", "brick_land", "bale_land", "scrap_land", "key_land", "item_drop", "machine_feed",
	"machine_thud", "machine_clunk", "machine_vent", "rake_throw", "cannon_fire", "scan_start", "scan_stop", "scan_intake", "scan_ring",
	"scan_materialize", "hay_rustle", "hay_place"]
const ITEM_KEYS := ["wad_land", "brick_land", "bale_land", "scrap_land", "key_land", "item_drop"]
const ARM_RUSTLE_DB := -3.0   # hay_rustle is a robotic arm at this loudness, a tool in somebody's hand at any other
const TICK := 0.05
const TICK_MAX := 12
const SHOW_LATE := 0.13       # items and belts are shown this much behind the host's word
const SAME_MS := 500
const SAME_M := 3.0

var mp: Node
var world: Node
var _t := 0.0
var _out := {}       # peer id -> rows of six numbers: key, place, loudness, pitch
var _last := {}      # peer id -> {key: msec}
var _own := {}       # key -> [[msec, place], ...] just played by our own game
var _passed := {}    # the same for what others said
var _due := []       # [msec, key, place, loudness, pitch]
var _passing := false


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	mp.sounds = self


func shutdown() -> void:
	if mp.sounds == self:
		mp.sounds = null


# From the hook, before the game plays it. False: not again, theirs has just been played.
func on_sound(key: String, at: Vector3, db: float, pitch: float) -> bool:
	if _passing or not KEYS.has(key) or not mp.active() or _world_going():
		return true
	if _take_match(_passed, key, at):
		return false
	_note(_own, key, at)
	if mp.is_host:
		_pass_on(key, at, db, pitch)
	elif ITEM_KEYS.has(key) and mp.world_sync.props_sync.owns_at(at):   # and not one of our copies of a machine
		_queue(1, key, at, db, pitch)
	return true


# One with a delay, out of our own farmer's reach: the game drops those at once.
func on_far_sound(key: String, at: Vector3, delay: float, db: float, pitch: float) -> void:
	if mp.is_host and mp.active() and KEYS.has(key):
		get_tree().create_timer(delay, false, false, true).timeout.connect(_pass_on.bind(key, at, db, pitch))


# The factory finishes its step while the yard is taken apart on the way to the menu, and machines are heard once more.
# The farmers are gone by then: asking where they stand has crashed the game.
func _world_going() -> bool:
	return mp.world_sync == null or mp.world_sync.is_going()


func _pass_on(key: String, at: Vector3, db: float, pitch: float, but := 0) -> void:
	if _world_going():
		return
	if key == "hay_rustle" and not is_equal_approx(db, ARM_RUSTLE_DB):
		return
	var spots: Dictionary = mp.world_sync.avatar_positions()
	for id in spots:
		if id != but and at.distance_to(spots[id]) <= Audio._reach_of(key):
			_queue(id, key, at, db, pitch)


func _queue(id: int, key: String, at: Vector3, db: float, pitch: float) -> void:
	var now := Time.get_ticks_msec()
	var last: Dictionary = _last.get_or_add(id, {})
	# their game would not play it sooner either
	if now - int(last.get(key, -100000)) < 1000.0 * Audio.MIN_GAP.get(key, Audio.MIN_GAP_DEFAULT):
		return
	var rows: PackedFloat32Array = _out.get(id, PackedFloat32Array())
	if rows.size() >= TICK_MAX * 6:
		return
	last[key] = now
	rows.append_array([KEYS.find(key), at.x, at.y, at.z, db, pitch])
	_out[id] = rows


func _process(delta: float) -> void:
	if not _due.is_empty():
		_play_due()
	_t += delta
	if _t < TICK:
		return
	_t = 0.0
	for id in _out:
		if (id == 1 or mp.players.has(id)) and mp.linked():
			mp._rx_sounds.rpc_id(id, _out[id])
	_out.clear()


func on_rows(from: int, rows: PackedFloat32Array) -> void:
	var at := Time.get_ticks_msec() + int(SHOW_LATE * 1000.0)
	for i in range(0, mini(rows.size(), TICK_MAX * 6) - 5, 6):
		var k := int(rows[i])
		var spot := Vector3(rows[i + 1], rows[i + 2], rows[i + 3])
		if k < 0 or k >= KEYS.size() or not spot.is_finite():
			continue
		var db := clampf(rows[i + 4], -60.0, 6.0)
		if mp.is_host:
			if not ITEM_KEYS.has(KEYS[k]):
				continue
			_pass_on(KEYS[k], spot, db, rows[i + 5], from)
		_due.append([at, KEYS[k], spot, db, rows[i + 5]])


func _play_due() -> void:
	var now := Time.get_ticks_msec()
	while not _due.is_empty() and _due[0][0] <= now:
		var s: Array = _due.pop_front()
		if _take_match(_own, s[1], s[2]):
			continue
		_note(_passed, s[1], s[2])
		_passing = true
		Audio.play_3d(s[1], s[2], s[3], s[4])
		_passing = false


func _note(where: Dictionary, key: String, at: Vector3) -> void:
	var now := Time.get_ticks_msec()
	var list: Array = where.get(key, []).filter(func(e: Array) -> bool: return now - e[0] < SAME_MS)
	list.append([now, at])
	where[key] = list


# Is it one that was just played? Each stands for one sound only.
func _take_match(where: Dictionary, key: String, at: Vector3) -> bool:
	var now := Time.get_ticks_msec()
	var list: Array = where.get(key, [])
	for i in list.size():
		if now - list[i][0] < SAME_MS and at.distance_to(list[i][1]) < SAME_M:
			list.remove_at(i)
			return true
	return false
