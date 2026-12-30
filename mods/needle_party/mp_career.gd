extends Node

# The game's Profile stops counting hay dug, money earned and play time in a modded run, and
# never may: those totals are uploaded to the leaderboards. The career achievements need them,
# so they are kept here, in a file nothing uploads. In a session they are the crew's totals.

const PATH := "user://needle_crew_career.cfg"
const POLL_SECS := 2.0
const SAVE_SECS := 60.0

var mp: Node
var totals := {"hay_dug": 0.0, "money_earned": 0.0, "play_secs": 0.0}
var _seen := {}
var _poll_left := 0.0
var _save_left := SAVE_SECS
var _secs_frac := 0.0
var _dirty := false
var _gained := false
var _scene := 0   # a new world (a save loaded, a session joined) must not count as gained


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var cfg := ConfigFile.new()
	if mp.load_cfg(cfg, PATH):
		for key in totals:
			totals[key] = maxf(0.0, float(cfg.get_value("career", key, 0.0)))


func _exit_tree() -> void:
	_write()


# exactly where the game's Profile would count, were the run not marked
func _counts() -> bool:
	if not (Profile.in_yard() and GameState.debug_used and SaveManager.on_career() and mp.guest_earns()) \
			or mp.run_cheated():
		return false
	# a guest plays on the host's save, which the game files under another account
	return (mp.active() and not mp.is_host) or not GameState.board_foreign


func _process(delta: float) -> void:
	var scene := get_tree().current_scene
	var scene_id := scene.get_instance_id() if scene != null else 0
	if scene_id != _scene:
		_scene = scene_id
		_seen.clear()
	if not _counts():
		_seen.clear()
		_secs_frac = 0.0
		return
	if Profile.play_time_counts(true, get_tree().paused, DisplayServer.window_is_focused()):
		_secs_frac += delta
		if _secs_frac >= 1.0:
			var whole := floorf(_secs_frac)
			_secs_frac -= whole
			_add("play_secs", whole)
	_poll_left -= delta
	if _poll_left <= 0.0:
		_poll_left = POLL_SECS
		_take("hay_dug", float(GameState.hay_dug))
		_take("money_earned", float(GameState.money_earned))
		if _gained and mp.achievements != null:
			_gained = false
			mp.achievements.call("_check_career")
	if _dirty:
		_save_left -= delta
		if _save_left <= 0.0:
			_write()


func _take(key: String, run_value: float) -> void:
	var seen: float = _seen.get(key, -1.0)
	_seen[key] = run_value
	if seen >= 0.0 and run_value > seen:
		_add(key, run_value - seen)


func _add(key: String, amount: float) -> void:
	totals[key] = float(totals[key]) + amount
	_dirty = true
	_gained = true


func _write() -> void:
	if not _dirty:
		return
	_save_left = SAVE_SECS
	var cfg := ConfigFile.new()
	for key in totals:
		cfg.set_value("career", key, totals[key])
	_dirty = not mp.save_cfg(cfg, PATH)
