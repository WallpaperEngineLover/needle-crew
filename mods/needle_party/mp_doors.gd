extends Node

# What waits at a machine's input door, for the guests.
#
# A machine works out "WRONG LOAD" or "WRONG BELT" from the item its input belt's door refuses. A guest's
# belts never carry the host's items, so its machines said something else. The host tells which item
# waits at which door, and the guest puts a stand-in of it on its own belt there, as a rider.
#
# The stand-in is a bare body that gets the item's script only once it is in the tree, so the item's own
# setup never runs: nothing can see, hit or take it, and it is not one of the yard's items.

const SCAN := 0.5          # host: look at the doors this often
const RESEND := 5.0        # host: the whole list again this often, even unchanged
const CHECK := 0.25        # guest: keep the stand-ins on their belts this often
const META_RIDER := "belt_rider"   # the game's mark on a body a belt carries
const MAX_ITEMS := 256

var mp: Node
var world: Node
var _scan_t := 0.0
var _resend_t := 0.0
var _sent: Array = []      # host: the list last sent
var _check_t := 0.0
var _stands := {}          # guest: key -> {e: entry, node: stand-in, rider: rider, belt: belt node}
var _rider_cls: Variant = false     # false = not looked up yet, null = not in this game build
var _scripts := {}         # item id -> [script, tool_id or null]


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node


func shutdown() -> void:
	for k in _stands.keys():
		_drop_stand(k)
	_sent = []


func _belts_sync() -> Variant:
	var ws: Variant = mp.get("world_sync") if mp != null else null
	if ws == null or not is_instance_valid(ws):
		return null
	var bs: Variant = ws.get("belts_sync")
	return bs if bs != null and is_instance_valid(bs) else null


# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	if mp != null and is_instance_valid(mp):
		mp.perf("doors", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	if mp == null or not mp.active() or multiplayer.multiplayer_peer == null:
		if not _stands.is_empty():
			shutdown()
		return
	if mp.is_host:
		_scan_t += delta
		_resend_t += delta
		if _scan_t < SCAN:
			return
		_scan_t = 0.0
		if multiplayer.get_peers().is_empty():
			_sent = []
			return
		var now := _scan()
		if now != _sent or _resend_t >= RESEND:
			_resend_t = 0.0
			_sent = now
			mp._rx_port_items.rpc(now)
	else:
		_check_t += delta
		if _check_t >= CHECK:
			_check_t = 0.0
			_keep()


# ------------------------------------------------------------------ host

# What every belt's door holds back right now, one entry per item: the belt that carries it, the item,
# its place, side and reach on that belt, its collision bits, its needle. Sorted by belt, item, place.
func _scan() -> Array:
	var out: Array = []
	var bs: Variant = _belts_sync()
	if bs == null or not bs.has_method("_key_of"):
		return out
	var seen := {}
	var by_key := {}
	for b in BeltPath._live:
		if by_key.size() >= MAX_ITEMS:
			break
		if not is_instance_valid(b) or b.get("_door_set") != true:
			continue
		for m in ["door_stopped", "door_inside"]:
			if not b.has_method(m):
				continue
			var body: Variant = b.call(m)
			if not is_instance_valid(body) or not (body is RigidBody3D):
				continue
			var id: int = body.get_instance_id()
			if seen.has(id):
				continue
			seen[id] = true
			var e := _entry(body, bs)
			if not e.is_empty():
				by_key["%s|%s|%09.3f" % [e[0], e[1], float(e[2]) + 1000.0]] = e
	var keys := by_key.keys()
	keys.sort()
	for k in keys:
		out.append(by_key[k])
	return out


func _entry(body: RigidBody3D, bs: Object) -> Array:
	var item: Variant = body.get("item_id")
	if not (item is String) or item == "":
		return []
	var on: Variant = body.get_meta(META_RIDER, null)
	if not is_instance_valid(on) or not (on is Node):
		return []
	var key := String(bs.call("_key_of", on))
	if key == "":
		return []
	var riders: Variant = on.get("_riders")
	if not (riders is Array):
		return []
	for r in riders:
		if r != null and r.get("body") == body:
			return [key, item, snappedf(float(r.get("s")), 0.001), snappedf(float(r.get("side")), 0.001),
				snappedf(float(r.get("reach")), 0.001), body.collision_layer, int(body.get_meta("needle_index", -1))]
	return []


# a guest that came in later: the list it missed
func send_all(pid: int) -> void:
	if mp.is_host:
		mp._rx_port_items.rpc_id(pid, _sent)


# ------------------------------------------------------------------ guest

func on_items(list: Array) -> void:
	if mp == null or mp.is_host:
		return
	mp.factory_join()
	var want := {}
	for e in list:
		if want.size() >= MAX_ITEMS:
			break
		if not (e is Array) or e.size() < 7 or not (e[0] is String) or not (e[1] is String):
			continue
		if not e.slice(2, 7).all(func(v: Variant) -> bool: return v is float or v is int):
			continue
		# the n-th item of this kind on this belt: one that moves on keeps its stand-in
		var base := "%s|%s" % [e[0], e[1]]
		var nth := 0
		while want.has("%s|%d" % [base, nth]):
			nth += 1
		want["%s|%d" % [base, nth]] = e
	for k in _stands.keys():
		if not want.has(k):
			_drop_stand(k)
	for k in want:
		if not _stands.has(k):
			_stands[k] = {"e": want[k], "node": null, "rider": null, "belt": null}
		else:
			var st: Dictionary = _stands[k]
			var had: Array = st["e"]
			st["e"] = want[k]
			var r: Variant = st["rider"]
			if r != null and (float(had[2]) != float(want[k][2]) or float(had[3]) != float(want[k][3])):
				r.set("s", float(want[k][2]))
				r.set("ps", float(want[k][2]))
				r.set("side", float(want[k][3]))
	_keep()


# Every stand-in on its belt, at its place, as one of the belt's riders.
func _keep() -> void:
	if _stands.is_empty():
		return
	mp.factory_join()
	var bs: Variant = _belts_sync()
	var paths: Variant = bs.get("_paths") if bs != null else null
	if not (paths is Dictionary):
		return
	for k in _stands.keys():
		var st: Dictionary = _stands[k]
		var e: Array = st["e"]
		var belt: Variant = paths.get(e[0])
		if not is_instance_valid(belt) or not belt.is_inside_tree():
			continue
		var riders: Variant = belt.get("_riders")
		if not (riders is Array):
			continue
		var node: Variant = st["node"]
		if not is_instance_valid(node):
			node = _make_stand(e[1], int(e[5]), int(e[6]))
			if node == null:
				_stands.erase(k)
				continue
			st["node"] = node
			st["rider"] = null
		var r: Variant = st["rider"]
		if st["belt"] != belt or r == null or not riders.has(r):
			# the old belt (rebuilt) may still hold it
			var old: Variant = st["belt"]
			if is_instance_valid(old) and old != belt and r != null:
				var oldr: Variant = old.get("_riders")
				if oldr is Array:
					oldr.erase(r)
			r = _rider_for(node, e)
			if r == null:
				continue
			riders.append(r)
			belt.set("_queued_still", false)
			node.set_meta(META_RIDER, belt)
			st["rider"] = r
			st["belt"] = belt
		# the belt may have let it go once (thawed it): ours stays frozen and still
		if not node.freeze:
			node.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
			node.freeze = true


func _rider_for(body: RigidBody3D, e: Array) -> Variant:
	if typeof(_rider_cls) == TYPE_BOOL:
		_rider_cls = null
		var c: Variant = (BeltPath as Script).get_script_constant_map().get("Rider")
		if c is Script and c.can_instantiate():
			_rider_cls = c
		else:
			push_warning("[NP] door items: no belt rider class in this game build, off")
	if _rider_cls == null:
		return null
	var r: Variant = _rider_cls.new()
	var s := float(e[2])
	r.set("body", body)
	r.set("reach", float(e[4]))
	r.set("prop", true)
	r.set("seq", -1)
	r.set("s", s)
	r.set("ps", s)
	r.set("side", float(e[3]))
	r.set("rest", Basis())
	r.set("speed", 0.0)
	return r


# A bare body in the tree first, then the item's script: the script's setup (_ready) never runs.
func _make_stand(item: String, layer: int, needle: int) -> RigidBody3D:
	if not ItemDb.has_item(item):
		return null
	if not _scripts.has(item):
		var made: Variant = ItemDb.make(item)
		if not is_instance_valid(made):
			return null
		_scripts[item] = [made.get_script(), made.get("tool_id")]
		made.free()
	var pair: Array = _scripts[item]
	if not (pair[0] is Script):
		return null
	var rb := RigidBody3D.new()
	rb.name = "NPDoorStand"
	rb.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	rb.freeze = true
	rb.visible = false
	rb.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(rb)
	rb.set_script(pair[0])
	rb.set("item_id", item)
	rb.set("display_name", ItemDb.display_name(item))
	if pair[1] != null:
		rb.set("tool_id", pair[1])
	rb.collision_layer = layer
	rb.collision_mask = 0
	if needle >= 0:
		rb.set_meta("needle_index", needle)
	return rb


func _drop_stand(k: String) -> void:
	var st: Dictionary = _stands[k]
	_stands.erase(k)
	var belt: Variant = st["belt"]
	var r: Variant = st["rider"]
	if is_instance_valid(belt) and r != null:
		if is_instance_valid(mp):
			mp.factory_join()
		var riders: Variant = belt.get("_riders")
		if riders is Array:
			riders.erase(r)
			belt.set("_queued_still", false)
	var node: Variant = st["node"]
	if is_instance_valid(node):
		node.set_script(null)   # or the item's own exit code runs
		node.queue_free()
