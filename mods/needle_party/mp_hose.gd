extends Node

# The yard vac's hose (issue #9). The outlet a player puts down, the hose to it and the hay it
# throws are drawn by that player's own vac only: no item, no building, so nothing of it ever
# reached the others. Each side now says where its outlet stands and points, and the others show
# a copy: only for looking at, it carries no hay and stops nobody. The hay itself needs nothing
# here: what comes out is items and straws, which mp_props and mp_strands already share.

const OUTLET := "res://scripts/tools/hose_outlet.gd"
const ROPE := "res://scripts/vfx/hose_rope.gd"
const TICK := 0.1
const RESEND_MS := 2000    # also reaches a player who joined after it was put down
const LOST_MS := 7000      # no word for this long: its player is gone
const CONNECTED := 2       # VacHose.State
const SPRAY := 5           # strands drawn per tick while it throws
const GROUP := "mp_hose_outlet"

var mp: Node
var world: Node
var _t := 0.0
var _last := {}        # what we last said
var _said_at := 0
var _shown := {}       # peer id -> {node, rope, data, at}


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node


func shutdown() -> void:
	for id in _shown.keys():
		_drop(id)


func _exit_tree() -> void:
	shutdown()


func _process(delta: float) -> void:
	if mp == null or not mp.active() or not mp.linked():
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
	for id in _shown:
		_lay_rope(int(id), _shown[id], delta)


# ---------------------------------------------------------------- ours

func _ours() -> Dictionary:
	var player: Variant = world.get("player") if world != null and is_instance_valid(world) else null
	var vac: Variant = player.get("yard_vac") if player != null and is_instance_valid(player) else null
	var hose: Variant = vac.get("hose") if vac != null and is_instance_valid(vac) else null
	var out: Variant = hose.get("outlet") if hose != null and is_instance_valid(hose) else null
	if not (out is Node3D) or not is_instance_valid(out) or not (out as Node3D).is_inside_tree():
		return {}
	var land: Variant = out.get("land")
	var vfx: Variant = out.get("vfx")
	var left: Variant = vfx.get("_spout_left") if vfx != null and is_instance_valid(vfx) else null
	return {"at": (out as Node3D).global_position, "yaw": (out as Node3D).global_rotation.y,
		"land": land if land is Vector3 else (out as Node3D).global_position,
		"on": int(hose.get("state")) == CONNECTED,
		"flow": int(out.get("held")) > 0 or (left is float and float(left) > 0.0)}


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


# ---------------------------------------------------------------- theirs

func on_hose(id: int, d: Dictionary) -> void:
	if d.is_empty():
		_drop(id)
		return
	if not (d.get("at") is Vector3 and d.get("land") is Vector3 and d.get("yaw") is float) \
			or not (d["at"] as Vector3).is_finite() or not (d["land"] as Vector3).is_finite() or not is_finite(d["yaw"]):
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
	if world == null or not is_instance_valid(world) or not ResourceLoader.exists(OUTLET):
		return null
	var scr: Variant = load(OUTLET)
	if not (scr is Script) or not (scr as Script).can_instantiate():
		return null
	var node: Variant = (scr as Script).new()
	if not (node is Node3D):
		return null
	(node as Node3D).name = "MPHoseOutlet"
	(node as Node3D).add_to_group(GROUP)
	world.add_child(node as Node3D)
	(node as Node3D).set_process(false)
	(node as Node3D).set_physics_process(false)
	# our own hose must not find it under the crosshair, nor anything stand on it
	for c in (node as Node3D).find_children("*", "CollisionObject3D", true, false):
		(c as CollisionObject3D).collision_layer = 0
		(c as CollisionObject3D).collision_mask = 0
	return node as Node3D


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
	if vfx != null and is_instance_valid(vfx) and vfx.has_method("stream") and node.has_method("mouth_position") and node.has_method("launch"):
		vfx.call("stream", node.call("mouth_position"), node.call("launch"), (d["land"] as Vector3).y, SPRAY)


func _lay_rope(id: int, e: Dictionary, delta: float) -> void:
	var node: Variant = e["node"]
	var ws: Node = mp.world_sync
	var av: Variant = ws.avatars.get(id) if ws != null and is_instance_valid(ws) else null
	var on: bool = bool((e["data"] as Dictionary).get("on", false)) and is_instance_valid(node) \
		and av != null and is_instance_valid(av) and (av as Node3D).is_inside_tree()
	var rope: Variant = e["rope"]
	if not on:
		if rope != null and is_instance_valid(rope):
			(rope as Node).queue_free()
		e["rope"] = null
		return
	var from: Vector3 = av.hand_xform().origin
	var to: Vector3 = node.call("socket_position")
	if rope == null or not is_instance_valid(rope):
		if not ResourceLoader.exists(ROPE):
			return
		rope = (load(ROPE) as Script).new()
		(rope as Node).name = "MPHoseRope"
		world.add_child(rope)
		e["rope"] = rope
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
		if n != null and is_instance_valid(n):
			(n as Node).queue_free()
