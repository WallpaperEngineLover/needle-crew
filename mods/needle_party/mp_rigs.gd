extends Node

# Skyline cranes, excavators, launchers and radars. All of them work on the host only.
#   * A guest's crane and excavator draw themselves: the host says each new leg of the crane, each new aim of
#     the excavator and what lies on its belt, and the game's own frame step does the rest, sounds too.
#   * Launchers and radars are posed like any machine (mp_machines); here is what they sound like.
#   * A guest at the crane's controls moves its own copy. The host's follows, and bites and lets go there.

const TICK := 0.05
const RESEND_MS := 3000    # for a player who joined since
const DRIVE_TICK := 0.1
const DRIVE_LOST_MS := 3000
const ANSWER_MS := 6000
const NEAR := 45.0
const EASE := 12.0
const POSE := ["swing", "s", "drop", "claw"]
const AIM := ["turret_yaw", "boom_pitch", "extension", "intake_pitch"]
const AIM_SLACK := 3.0
const LISTS := ["skyline_cranes", "hay_excavators", "tube_launchers", "needle_radars"]

var mp: Node
var world: Node
var _t := 0.0
var _said := {}      # host: machine -> [what we last said, msec]
var _shots := {}     # host: launcher -> [shots, the last one was hay]
var _heard := {}     # guest: machine -> the host's last word
var _aim := {}       # guest: crane -> where the host's stands while somebody drives it
var _drivers := {}   # host: crane -> [peer id, msec of its last word, pose it wants]
var _mine: Node3D = null   # guest: the crane we drive
var _mine_t := 0.0
var _bite_at := 0    # guest: msec we asked for a bite or to let go, 0 = no answer due
var _fling_t := 0.0


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node


func shutdown() -> void:
	for c in _drivers.keys():
		_stop_driver(c)
	_mine = null


func _machines() -> Node:
	return mp.world_sync.machines_sync


func _list(group: String) -> Array:
	return _machines()._list(group).filter(func(n: Variant) -> bool: return is_instance_valid(n) and n.is_inside_tree())


func _process(delta: float) -> void:
	if not mp.active() or not mp.linked() or _machines() == null:
		for c in _drivers.keys():
			_stop_driver(c)   # the session is over, the yard goes on
		return
	if mp.is_host:
		# waiting for the factory step costs the host its second thread: only when there is something to do
		if not _drivers.is_empty():
			mp.factory_join()
			_follow_drivers(delta)
		_t += delta
		if _t >= TICK and mp.players.size() >= 2:
			_t = 0.0
			mp.factory_join()
			_tell()
	else:
		mp.factory_join()
		_drive(delta)
		for c in _list("skyline_cranes"):
			_run_crane(c, delta)
		for x in _list("hay_excavators"):
			_run_excavator(x, delta)
		_run_launchers(delta)
		for r in _list("needle_radars"):
			if r.has_method("_tick_motor"):
				r._tick_motor(delta)


# ------------------------------------------------------------------ what the host says

func _tell() -> void:
	var rows := {}
	var now := Time.get_ticks_msec()
	for d: Dictionary in [_said, _shots]:
		for n in d.keys():
			if not is_instance_valid(n):
				d.erase(n)
	for group: String in LISTS:
		for n in _list(group):
			var word: Array = _word(group, n)
			if word.is_empty():
				continue
			var was: Array = _said.get(n, [null, -RESEND_MS])
			# word[0] is what makes it news, the rest only goes along
			if was[0] == word[0] and now - int(was[1]) < RESEND_MS:
				continue
			_said[n] = [word[0], now]
			rows[_machines()._key(group, n)] = word
	if not rows.is_empty():
		mp._rx_rigs.rpc(rows)


func _word(group: String, n: Node) -> Array:
	match group:
		"skyline_cranes":
			var driven: bool = n.is_driven()
			var news := [n.state, _row(n._from), _row(n._to), n._leg, n.load_strands, float(n.blocked_for) > 2.0,
				n._claw_goal, n.sections]
			if driven:
				news.append(_row(n._at))
			return [news, n._t, _row(n._at), n._dropped, n.hopper, n.load_needles.duplicate()]
		"hay_excavators":
			return [[n.state, _row(n._want, AIM), n._front_stopped, n._holding, n.thrown, n.riders.size(), n.load_needle],
				_row(n._controls, AIM), n.riders.map(func(r: Dictionary) -> Array: return [int(r["strands"]), float(r["s"]), int(r["needle"])]), n.load_needle]
		"tube_launchers":
			if not _shots.has(n):
				_shots[n] = [0, false]
				n.launched.connect(_on_launched.bind(n))
			return [_shots[n].duplicate()]
		"needle_radars":
			return [[n.phase, n._landed, n._delivered], n._target, n.last_found]
	return []


func _on_launched(item: Variant, n: Node) -> void:
	if _shots.has(n):
		_shots[n] = [int(_shots[n][0]) + 1, is_instance_valid(item) and int(item.hay_strands()) > 0]


func _row(d: Dictionary, names: Array = POSE) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for k in names:
		if d.has(k):
			out.append(float(d[k]))
	return out


func _pose(row: PackedFloat32Array, names: Array = POSE) -> Dictionary:
	var out := {}
	for i in mini(row.size(), names.size()):
		out[names[i]] = row[i]
	return out


# The demo has no crane: what only a build with one knows is not named in code, or this file does not load there.
func _crane_rate(c: Node) -> float:
	var tech: Node = Tech
	return c.power * tech.crane_speed()


# ------------------------------------------------------------------ what a guest makes of it

func on_rows(rows: Dictionary) -> void:
	if mp.is_host or _machines() == null:
		return
	mp.factory_join()
	for d: Dictionary in [_heard, _aim]:
		for n in d.keys():
			if not is_instance_valid(n):
				d.erase(n)
	for key in rows:
		var n: Variant = _machines()._nodes.get(_machines()._local_key(String(key)))
		if not is_instance_valid(n) or not n.is_inside_tree():
			continue
		var was: Array = _heard.get(n, [])
		var word: Array = rows[key]
		_heard[n] = word
		match String(key).get_slice("|", 0):
			"skyline_cranes":
				_hear_crane(n, word)
			"hay_excavators":
				_hear_excavator(n, word)
			"tube_launchers":
				if not was.is_empty() and int(word[0][0]) > int(was[0][0]):
					_hear_shot(n, bool(word[0][1]))
			"needle_radars":
				if not was.is_empty():
					_hear_radar(n, was[0], word)


func _late() -> float:
	return _machines()._one_way()


func _hear_crane(c: Node, word: Array) -> void:
	var news: Array = word[0]
	c.hopper = word[4]
	c.blocked_for = 3.0 if news[5] else 0.0
	if c == _mine:
		return
	if c.load_strands != news[4]:
		c._dropped = word[3]
	c.load_strands = news[4]
	c.load_needles.assign(word[5])
	c._claw_goal = news[6]
	c._from = _pose(news[1])
	c._to = _pose(news[2])
	c._leg = news[3]
	c.state = news[0]
	c._t = minf(float(word[1]) + _late() * _crane_rate(c), maxf(c._leg, 0.0))
	if c.is_driven():
		_aim[c] = _pose(word[2])
	else:
		_aim.erase(c)
		c._at = _pose(word[2])


func _run_crane(c: Node, delta: float) -> void:
	if c != _mine and not _heard.has(c):
		return
	_wake_clips(c)
	if _aim.has(c) and c != _mine:
		for k in _aim[c]:
			c._at[k] = lerpf(float(c._at.get(k, 0.0)), _aim[c][k], minf(EASE * delta, 1.0))
	elif c != _mine:
		c._t = minf(c._t + delta * _crane_rate(c), maxf(c._leg, 0.0))
	c._ahead = -delta * _crane_rate(c)
	c.set_process(false)
	c._process(delta)


# A stopped machine's clips are switched off, the crane's wheels and winches run on theirs.
func _wake_clips(c: Node) -> void:
	if c.rig() == null or c.has_meta("mp_clips"):
		return
	c.set_meta("mp_clips", true)
	for a in c.rig()._loops.values():
		a.process_mode = Node.PROCESS_MODE_INHERIT


func _hear_excavator(x: Node, word: Array) -> void:
	var news: Array = word[0]
	var at := _pose(word[1], AIM)
	for k in at:
		if absf(float(x._controls[k]) - at[k]) > AIM_SLACK:
			x.pose_now(at)
			break
	x._want = _pose(news[1], AIM)
	x._front_stopped = news[2]
	x._holding = news[3]
	x._belt_speed = x.BELT_SPEED * x.belt_rate()
	var on: float = 0.0 if x._front_stopped else _late() * x._belt_speed * x.power
	x.riders.assign(word[2].map(func(r: Array) -> Dictionary:
		return {"strands": r[0], "scrap": [], "needle": r[2], "s": r[1] + on}))
	x.load_needle = word[3]   # whoever takes the machine down gives them back
	x.state = news[0]


func _run_excavator(x: Node, delta: float) -> void:
	if not _heard.has(x):
		return
	var step: float = x._belt_speed * delta * x.power
	var cap: float = x._wait_s() if x._front_stopped else x._ride_total
	var moved := false
	for r: Dictionary in x.riders:
		var to := maxf(r["s"], minf(r["s"] + step, cap))
		moved = moved or to > r["s"]
		r["s"] = to
		if x._front_stopped:
			cap = to - x._queue_gap()
	x._queue_still = x._front_stopped and not moved
	while not x._front_stopped and not x.riders.is_empty() and x.riders[0]["s"] >= x._ride_total:
		x.riders.pop_front()
	x._ride_vis = 0.0
	x.set_process(false)
	x._process(delta)
	x.set_process(false)
	if x._boom_dirty:
		x._sync_rig()   # it only draws what is on the screen, but its turret is in the way either way
	x._tick_audio(delta)
	if x._auger_in != null:
		x._auger_strike(x._auger_in, x.mouth())


func _hear_shot(l: Node, hay: bool) -> void:
	var from: Vector3 = l.muzzle_position()
	if from.distance_to(_machines()._own_spot()) < NEAR:
		l._look_fx()
		l._fx_launch(hay)
	Audio.play_3d("launcher_fire", from, -6.0)


func _run_launchers(delta: float) -> void:
	_fling_t += delta
	var fling := _fling_t >= DRIVE_TICK
	for l in _list("tube_launchers"):
		# the barrel comes with the poses: this is its sound, and the tilt its panel reads
		if l._aim_length > 0.0:
			var want: float = clampf(l.aim, 0.0, 1.0) * l._aim_length
			l._tick_slew_sound(absf(want - l._aim_at))
			l._aim_at = move_toward(l._aim_at, want, l._slew_rate() * delta)
		if fling:
			_fling(l)
	if fling:
		_fling_t = 0.0


# Our own farmer in the mouth: only our game can throw them.
func _fling(l: Node) -> void:
	if Time.get_ticks_msec() < int(l.get_meta("mp_flung", 0)):
		return
	l._reload = -1.0
	l._intake_player()
	if l._reload > 0.0:
		l._reload = -1.0
		l.set_meta("mp_flung", Time.get_ticks_msec() + int(1000.0 * Cfg.LAUNCHER_CYCLE_SECONDS))


func _hear_radar(r: Node, was: Array, word: Array) -> void:
	var phase: int = word[0][0]
	var motor: Vector3 = r._motor_at()
	var horn: Vector3 = r.horn_position()
	if phase != was[0]:
		match phase:
			NeedleRadar.Phase.LOCK:
				Audio.play_3d("radar_stop", motor, r.STOP_DB)
				Audio.play_3d("radar_breaker", motor)
				Audio.play_3d("radar_charge", horn)
			NeedleRadar.Phase.BEAM:
				Audio.play_3d("needle_reveal", r.global_position)
				Audio.play_3d("radar_crack", horn)
				Audio.play_3d("radar_arc", horn)
			NeedleRadar.Phase.IDLE:
				Audio.play_3d("radar_stop", motor, r.STOP_DB - 4.0)
	if phase == NeedleRadar.Phase.BEAM:
		if word[0][1] and not was[1]:
			Audio.play_3d("radar_thunder", word[1])
		if word[0][2] and not was[2] and int(word[2]) > 0:
			Audio.play_3d("detector_beep", word[1])


# ------------------------------------------------------------------ the crane's controls

func _seat() -> Node3D:
	var d: Variant = world.get("crane_drive") if is_instance_valid(world) else null
	if not is_instance_valid(d) or not d.has_method("crane"):
		return null
	return d.crane()


func _say(c: Node3D, what: Array) -> void:
	mp.to_host(&"_rx_rig_drive", [_machines()._key("skyline_cranes", c), what])


func _drive(delta: float) -> void:
	var c := _seat()
	if c != _mine:
		if is_instance_valid(_mine):
			_say(_mine, ["end"])
		_mine = c
		_bite_at = 0
		if c != null:
			_say(c, ["begin"])
	if c == null:
		return
	_mine_t += delta
	var claw: bool = c._claw_due > 0.0 and _bite_at == 0
	if claw:
		_bite_at = Time.get_ticks_msec()
		_say(c, ["claw", _row(c._at)])
	elif _mine_t >= DRIVE_TICK:
		_mine_t = 0.0
		_say(c, ["at", _row(c._at)])
	if _bite_at > 0:
		# our own must not bite: the host's does, and its answer ends the wait
		c._claw_due = 99.0
		if Time.get_ticks_msec() - _bite_at > ANSWER_MS:
			_bite_at = 0
			c._claw_due = 0.0


# Guest: ["no"] = not yours to drive, ["claw", load, goal] = how the bite went.
func on_answer(what: Array) -> void:
	var c := _seat()
	if c == null or c != _mine or what.is_empty():
		return
	if what[0] == "no":
		_mine = null
		c._sway = Vector2.ZERO
		c._sway_v = Vector2.ZERO
		c.rig().set_sway(Vector2.ZERO)
		c._claw_due = 0.0
		c.state = c.State.UNSET
		world.crane_drive.end()
		return
	_bite_at = 0
	c._claw_due = 0.0
	c.load_strands = int(what[1])
	c._claw_goal = float(what[2])
	if c.load_strands > 0:
		c._dropped = false


func on_drive(from: int, key: String, what: Array) -> void:
	if what.is_empty():
		return
	var c: Variant = _machines()._nodes.get(_machines()._local_key(key))
	if not is_instance_valid(c) or not c.has_method("begin_drive"):
		mp._rx_rig_answer.rpc_id(from, ["no"])
		return
	mp.factory_join()
	if what[0] == "begin":
		if _seat() == c or (_drivers.has(c) and _drivers[c][0] != from):
			mp._rx_rig_answer.rpc_id(from, ["no"])
			return
		c.begin_drive()
		_drivers[c] = [from, Time.get_ticks_msec(), {}]
		return
	if not _drivers.has(c) or _drivers[c][0] != from:
		if what[0] != "end":
			mp._rx_rig_answer.rpc_id(from, ["no"])   # we gave them up, or never heard them sit down
		return
	if what[0] == "end":
		_stop_driver(c)
		return
	if mp.world_sync._shaping():
		_drivers[c][1] = Time.get_ticks_msec()
		return
	if what.size() < 2 or not (what[1] is PackedFloat32Array) or what[1].size() != POSE.size():
		return
	var at := _pose(what[1])
	at["swing"] = clampf(at["swing"], c.rail_from, c.rail_to)
	var cfg: Node = Cfg
	at["s"] = clampf(at["s"], c.DRIVE_NEAREST, c.span - cfg.CRANE_REACH_TAIL)
	at["drop"] = maxf(at["drop"], 0.0)
	at.erase("claw")
	_drivers[c][1] = Time.get_ticks_msec()
	_drivers[c][2] = at
	if what[0] == "claw":
		c._at.merge(at, true)
		c._show_pose()
		c.drive_claw()
		if c._claw_due <= 0.0:
			_answer(c)


func _answer(c: Node) -> void:
	mp._rx_rig_answer.rpc_id(_drivers[c][0], ["claw", c.load_strands, c._claw_goal])


func _follow_drivers(delta: float) -> void:
	if mp.world_sync._shaping():   # no bite out of half a pile
		return
	for c in _drivers.keys():
		if not is_instance_valid(c):
			_drivers.erase(c)
			continue
		var d: Array = _drivers[c]
		if _seat() == c:
			# our own player sat down there since
			mp._rx_rig_answer.rpc_id(d[0], ["no"])
			_drivers.erase(c)
			continue
		if not mp.players.has(d[0]) or Time.get_ticks_msec() - int(d[1]) > DRIVE_LOST_MS or not c.is_driven():
			_stop_driver(c)
			continue
		for k in d[2]:
			c._at[k] = lerpf(float(c._at.get(k, 0.0)), d[2][k], minf(EASE * delta, 1.0))
		var due: float = c._claw_due
		c.drive(Vector3.ZERO, false, delta)
		if due > 0.0 and c._claw_due <= 0.0:
			_answer(c)


func _stop_driver(c: Variant) -> void:
	_drivers.erase(c)
	if is_instance_valid(c):
		c.end_drive()
