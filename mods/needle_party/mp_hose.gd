extends Node

# The yard vac's hose. The outlet a player puts down, the hose to it and the hay it throws are
# drawn by that player's own vac only. Each side says where its outlet stands and points, and
# the others show a copy: only for looking at, it carries no hay and stops nobody. The hay
# itself is items and straws, which mp_props and mp_strands share.

const OUTLET := "res://scripts/tools/hose_outlet.gd"
const ROPE := "res://scripts/vfx/hose_rope.gd"
const TICK := 0.1
const RESEND_MS := 2000    # also reaches a player who joined after it was put down
const LOST_MS := 7000      # no word for this long: its player is gone
const CONNECTED := 2       # VacHose.State
const SPRAY := 5           # strands drawn per tick while it throws
const GROUP := "mp_hose_outlet"
const BELT_NEAR := 0.7
const BELT_LIFT := 0.2
const BELT_AIM_SLACK := 0.25   # the ring may sit on a belt's nose or rail, just off the deck
const BELT_CALLS := ["_nearest", "_point_at", "basis_at", "path_length", "load_shape", "_occupied",
	"_clear_within", "_lane_has_room"]
const BELT_ROOM := 0.15    # more than the belt asks for: a guest's clump boards the host's belt a moment later
const BELT_STEP := 0.15
const BELT_TRIES := 21
const BELT_END := 0.3
const LOOK_CALLS := ["_swing", "_reground", "receiver_near"]
const LOOK_EVERY := 0.5

var mp: Node
var world: Node
var _t := 0.0
var _last := {}        # what we last said
var _said_at := 0
var _held_back: Variant = null
var _next_throw := 0
var _look_t := 0.0
var _reach := 0.3
var _shown := {}       # peer id -> {node, rope, data, at}


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node


func shutdown() -> void:
	_hold(null)
	for id in _shown.keys():
		_drop(id)


func _exit_tree() -> void:
	shutdown()


func _process(delta: float) -> void:
	if not mp.active() or not mp.linked():
		if not _shown.is_empty():
			shutdown()
		return
	_t += delta
	if _t < TICK:
		return
	_t = 0.0
	_say()
	var now := Time.get_ticks_msec()
	for id in _shown.keys():
		if now - int(_shown[id]["at"]) > LOST_MS or not mp.players.has(id):
			_drop(id)
		else:
			_spray(_shown[id])


func _physics_process(delta: float) -> void:
	_lay_on_belt(delta)
	for id in _shown:
		_lay_rope(int(id), _shown[id], delta)


# ---------------------------------------------------------------- ours

func _our_hose() -> Variant:
	var player: Variant = world.get("player") if is_instance_valid(world) else null
	var vac: Variant = player.get("yard_vac") if is_instance_valid(player) else null
	var hose: Variant = vac.get("hose") if is_instance_valid(vac) else null
	return hose if is_instance_valid(hose) else null


func _our_outlet() -> Variant:
	var hose: Variant = _our_hose()
	var out: Variant = hose.get("outlet") if hose != null else null
	return out if is_instance_valid(out) and out is Node3D and out.is_inside_tree() else null


func _ours() -> Dictionary:
	var hose: Variant = _our_hose()
	var out: Variant = _our_outlet()
	if out == null:
		return {}
	var land: Variant = out.get("land")
	var vfx: Variant = out.get("vfx")
	var left: Variant = vfx.get("_spout_left") if is_instance_valid(vfx) else null
	var into: Variant = out.call("receiver")
	var room: bool = into == null or not out.has_method("_room_in") or int(out.call("_room_in", into)) > 0
	return {"at": out.global_position, "yaw": out.global_rotation.y,
		"land": land if land is Vector3 else out.global_position,
		"on": int(hose.get("state")) == CONNECTED,
		"flow": (int(out.get("held")) > 0 and room and out != _held_back) or (left is float and float(left) > 0.0)}


func _say() -> void:
	if mp.players.size() < 2:
		return
	var d := _ours()
	var now := Time.get_ticks_msec()
	if d == _last and (d.is_empty() or now - _said_at < RESEND_MS):
		return
	_last = d
	_said_at = now
	mp._rx_vac_hose.rpc(d)


# A belt only takes what has stopped falling, and the outlet's clumps come down at ~4 m/s: most
# bounced off, in a game alone too. So ours are set down on the deck at rest, and the outlet waits
# while there is no room, as it does over a full bucket.
func _lay_on_belt(delta: float) -> void:
	var out: Variant = _our_outlet() if mp.active() else null
	var landing: Variant = out.get("_landing") if out != null else null
	var land: Variant = out.get("land") if out != null else null
	var belt: Node3D = null
	if landing is Array and land is Vector3 and not bool(out.call("is_flying")) \
			and (landing.size() > 0 or int(out.get("held")) > 0) and out.call("receiver") == null:
		belt = _belt_at(land)
	var wait := false
	if belt != null:
		_set_down(landing, land, belt)
		var at_s := float(belt._nearest(land)["s"])
		wait = int(out.get("held")) > 0 and (Time.get_ticks_msec() < _next_throw or _free_deck(belt, at_s, _reach) < 0.0)
	_hold(out if wait else null)
	if wait:
		_look_around(out, land, delta)


# The outlet does this in the physics tick that is off while it waits.
func _look_around(out: Node3D, land: Vector3, delta: float) -> void:
	if not _has_all(out, LOOK_CALLS):
		return
	out.call("_swing", delta)
	_look_t -= delta
	if _look_t > 0.0:
		return
	_look_t = LOOK_EVERY
	out.call("_reground")
	out.set("_receiver", out.call("receiver_near", out.get_world_3d().direct_space_state, land))


func _hold(out: Variant) -> void:
	if is_instance_valid(_held_back) and _held_back != out:
		_held_back.set_physics_process(true)
	_held_back = out
	if out != null:
		out.set_physics_process(false)


func _set_down(landing: Array, land: Vector3, belt: Node3D) -> void:
	for e in landing:
		var rb: Variant = e[0] if e is Array and not e.is_empty() else null
		if not is_instance_valid(rb) or not (rb is RigidBody3D) or not rb.is_inside_tree() \
				or rb.has_meta("mp_laid") or rb.freeze:
			continue
		if not rb.has_meta("mp_thrown"):
			rb.set_meta("mp_thrown", true)
			_reach = float(belt.call("load_shape", rb)["reach"])
			_next_throw = Time.get_ticks_msec() + int(1000.0 * (2.0 * _reach + BELT_ROOM + BELT_STEP) / maxf(float(belt.get("drive_speed")), 0.1))
		if rb.linear_velocity.y > 0.0:
			continue
		var at: Vector3 = rb.global_position
		if Vector2(at.x - land.x, at.z - land.z).length() > BELT_NEAR:
			continue
		var near: Dictionary = belt._nearest(at)
		if float(near["lift"]) > BELT_LIFT:
			continue
		var s := _free_deck(belt, float(near["s"]), float(belt.call("load_shape", rb)["reach"]))
		if s < 0.0:
			continue
		rb.set_meta("mp_laid", true)
		var deck: Basis = belt.basis_at(s)
		rb.global_transform = Transform3D(Basis(Vector3.UP, rb.global_rotation.y), belt._point_at(s) + deck.y * 0.02)
		rb.linear_velocity = Vector3.ZERO
		rb.angular_velocity = Vector3.ZERO


# -1: no room. On a spot that is taken the belt kicks the clump off.
func _free_deck(belt: Node3D, at_s: float, reach: float) -> float:
	var length := float(belt.path_length())
	var end := minf(BELT_END, length * 0.5)
	for i in BELT_TRIES:
		var off := BELT_STEP * ((i + 1) / 2) * (1.0 if i % 2 == 1 else -1.0)
		var s := clampf(at_s + off, end, length - end)
		if not bool(belt._occupied(s, 0.0, reach + BELT_ROOM)) and bool(belt._clear_within(s, reach + BELT_ROOM)) \
				and bool(belt._lane_has_room(s, 0.0)):
			return s
	return -1.0


func _has_all(o: Object, names: Array) -> bool:
	return names.all(func(m: String) -> bool: return o.has_method(m))


const FOUND_MS := 500
var _found: Array = []   # the last answer: [spot, belts in the yard, msec, belt's instance id or 0]

# Asked every physics tick while the outlet holds hay, mostly for the same spot.
func _belt_at(at: Vector3) -> Node3D:
	var now := Time.get_ticks_msec()
	if not _found.is_empty() and _found[0] == at and _found[1] == BeltPath._live.size() and now - _found[2] < FOUND_MS:
		if _found[3] == 0:
			return null
		var known := instance_from_id(_found[3]) as Node3D
		if known != null and known.is_inside_tree():
			return known
	var belt := _find_belt_at(at)
	_found = [at, BeltPath._live.size(), now, belt.get_instance_id() if belt != null else 0]
	return belt


func _find_belt_at(at: Vector3) -> Node3D:
	var best: Node3D = null
	var best_d := BELT_AIM_SLACK
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.is_inside_tree():
			continue
		if "_mid" in p and "_half_len" in p:
			var span := float(p._half_len) + 2.0 * BELT_AIM_SLACK + Cfg.BELT_WIDTH
			if at.distance_squared_to(p._mid) > span * span:
				continue
		if not _has_all(p, BELT_CALLS):
			continue
		var near: Dictionary = p._nearest(at)
		var on: Vector3 = p._point_at(float(near["s"]))
		var d := on.distance_to(at)
		if absf(float(near["side"])) <= Cfg.BELT_WIDTH * 0.5:
			var along: Vector3 = p.basis_at(float(near["s"])).z
			d = maxf(absf(float(near["lift"])), absf((at - on).dot(along)))
		if d < best_d:
			best = p
			best_d = d
	return best


# ---------------------------------------------------------------- theirs

func on_hose(id: int, d: Dictionary) -> void:
	if d.is_empty():
		_drop(id)
		return
	if not (d.get("at") is Vector3 and d.get("land") is Vector3 and d.get("yaw") is float) \
			or not d["at"].is_finite() or not d["land"].is_finite() or not is_finite(d["yaw"]):
		return
	var e: Dictionary = _shown.get(id, {})
	if e.is_empty() or not is_instance_valid(e.get("node")):
		var node := _make()
		if node == null:
			return
		e = {"node": node, "rope": null, "data": {}}
		_shown[id] = e
	e["at"] = Time.get_ticks_msec()
	var was: Dictionary = e["data"]
	e["data"] = d
	if was.get("at") != d["at"] or was.get("land") != d["land"] or was.get("yaw") != d["yaw"]:
		_point(e["node"], d)


func _make() -> Node3D:
	if not is_instance_valid(world) or not ResourceLoader.exists(OUTLET):
		return null
	var scr: Variant = load(OUTLET)
	if not (scr is Script) or not scr.can_instantiate():
		return null
	var node := (scr as Script).new() as Node3D
	if node == null:
		return null
	node.name = "MPHoseOutlet"
	node.add_to_group(GROUP)
	world.add_child(node)
	node.set_process(false)
	node.set_physics_process(false)
	# our own hose must not find it under the crosshair, nor anything stand on it
	for c in node.find_children("*", "CollisionObject3D", true, false):
		c.collision_layer = 0
		c.collision_mask = 0
	return node


func _point(node: Node3D, d: Dictionary) -> void:
	node.global_position = d["at"]
	node.rotation = Vector3(0.0, float(d["yaw"]), 0.0)
	if node.has_method("aim") and node.has_method("snap_head"):
		node.call("aim", d["land"], null)
		node.call("snap_head")


func _spray(e: Dictionary) -> void:
	var node: Variant = e["node"]
	var d: Dictionary = e["data"]
	if not bool(d.get("flow", false)) or not is_instance_valid(node):
		return
	var vfx: Variant = node.get("vfx")
	if is_instance_valid(vfx) and vfx.has_method("stream") and node.has_method("mouth_position") and node.has_method("launch"):
		vfx.call("stream", node.call("mouth_position"), node.call("launch"), d["land"].y, SPRAY)


func _lay_rope(id: int, e: Dictionary, delta: float) -> void:
	var node: Variant = e["node"]
	var ws: Node = mp.world_sync
	var av: Variant = ws.avatars.get(id) if is_instance_valid(ws) else null
	var on: bool = bool(e["data"].get("on", false)) and is_instance_valid(node) \
		and is_instance_valid(av) and av.is_inside_tree()
	var rope: Variant = e["rope"]
	if not on:
		if is_instance_valid(rope):
			rope.queue_free()
		e["rope"] = null
		return
	var from: Vector3 = av.hand_xform().origin
	var to: Vector3 = node.call("socket_position")
	var fresh: bool = not is_instance_valid(rope)
	if fresh:
		if not ResourceLoader.exists(ROPE):
			return
		rope = (load(ROPE) as Script).new()
		rope.name = "MPHoseRope"
		world.add_child(rope)
		e["rope"] = rope
	if Tech.has_method("vac_hose_length"):
		rope.set("length", float(Tech.call("vac_hose_length")))
	if fresh:
		rope.call("lay", from, to)
	rope.set("a", from)
	rope.set("b", to)
	rope.set("pin_a", true)
	rope.set("pin_b", true)
	if node.has_method("socket_direction"):
		rope.set("b_dir", node.call("socket_direction"))
	rope.call("step", delta)


func _drop(id: int) -> void:
	var e: Dictionary = _shown.get(id, {})
	_shown.erase(id)
	for k in ["node", "rope"]:
		var n: Variant = e.get(k)
		if is_instance_valid(n):
			n.queue_free()
