extends Node

# Delivery contracts.
#
# The game's DeliveryDirector calls the truck, counts what lands in its bed and pays when the
# order is full. Run on every PC it would pay once per player, so only the host's runs. A
# guest's is stopped, and its truck, stack and board follow the contract the host sends.

const TICK := 0.5
const FULL_TICK := 3.0   # everything again now and then, for a guest that just came in

var mp: Node
var world: Node
var _t := 0.0
var _full_t := 0.0
var _last := {}
var _stopped := false
var _index_seen := -1  # guest: the contract in the host's last word
var _rig_due := -1     # guest: the contract to set the truck up for once it is away
var _rigged := -1      # guest: the contract our truck is set up for
var _load_checked: Variant = null  # guest: what we last put the truck's load right for
var _signed_here := {}  # guest: contracts finished here, from the debug menu


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node


func shutdown() -> void:
	var dd := _director()
	if _stopped and dd != null:
		dd.set_process(true)
	_stopped = false


func _director() -> Node:
	var dd: Variant = world.get("deliveries") if is_instance_valid(world) else null
	return dd if is_instance_valid(dd) else null


func _truck() -> Node:
	var tr: Variant = world.get("truck") if is_instance_valid(world) else null
	return tr if is_instance_valid(tr) else null


# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("contracts", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	if not mp.active() or multiplayer.multiplayer_peer == null:
		return
	if not mp.is_host:
		var dd := _director()
		if dd != null and dd.is_processing():
			dd.set_process(false)
			_stopped = true
		var tr := _truck() if _rig_due >= 0 else null
		if tr != null and int(tr.get("state")) == DeliveryTruck.State.AWAY:
			_rig_truck(_rig_due)
			_rig_due = -1
		return
	if mp.players.size() < 2:
		return
	_t += delta
	_full_t += delta
	if _t < TICK:
		return
	_t = 0.0
	var now := _state()
	if now == _last and _full_t < FULL_TICK:
		return
	_full_t = 0.0
	_last = now
	mp._rx_contract.rpc(now)


func _state() -> Dictionary:
	var tr := _truck()
	var dd := _director()
	return {
		# what the board's line goes by: seconds until the truck sets off, and the pause after the last piece
		"call": ceilf(dd.get("_call_in")) if dd != null and "_call_in" in dd else -1.0,
		"off": ceilf(dd.get("_sign_off")) if dd != null and "_sign_off" in dd else 0.0,
		"index": GameState.contract_index,
		"delivered": GameState.contract_delivered,
		# a contract that wants several things counts each one here
		"parts": GameState.contract_parts.duplicate(),
		"here": GameState.contract_truck_here,
		"done": GameState.contracts_done.keys(),
		"truck": int(tr.get("state")) if tr != null else -1,
	}


func on_state(s: Dictionary) -> void:
	if mp.is_host or mp.world_sync._frozen:
		return
	var index := int(s.get("index", GameState.contract_index))
	var delivered := int(s.get("delivered", 0))
	# not GameState's: the host's state (mp_world) may have brought the new one already
	var was_index: int = _index_seen if _index_seen >= 0 else GameState.contract_index
	_index_seen = index
	var was_delivered: int = GameState.contract_delivered
	var parts: Dictionary = s.get("parts", {})
	var was_parts: Dictionary = GameState.contract_parts.duplicate()
	var tr := _truck()
	var dd := _director()
	# a contract closed on the host: tick it off here too
	if index > was_index:
		if dd != null and dd.get("panel") != null:
			dd.panel.mark_complete(DeliveryBook.title_of(was_index))
		if dd != null and dd.has_method("_say_fun") and not _signed_here.has(_book.id_at(was_index)):
			dd._say_fun(was_index)
		Audio.play("sell_register", -2.0)
		Audio.play_delayed("coins", 0.18, -3.0)
		was_delivered = 0
		was_parts.clear()
	GameState.contract_index = index
	GameState.contract_delivered = delivered
	GameState.contract_parts.clear()
	GameState.contract_parts.merge(parts)
	GameState.contract_truck_here = bool(s.get("here", GameState.contract_truck_here))
	var done := {}
	for id in s.get("done", []):
		done[str(id)] = true
	# signed here and not yet on the host: ask for it and keep it meanwhile, or the
	# host's older list would take the signature back
	for id in GameState.contracts_done:
		var sid := str(id)
		if not done.has(sid) and DeliveryBook.index_of(sid) >= 0:
			done[sid] = true
			_signed_here[sid] = true
			mp.to_host(&"_rx_contract_sign", [sid])
	# which contracts, not how many: one finished on each side keeps the count equal
	var theirs: Array = done.keys()
	theirs.sort()
	var ours: Array = []
	for id in GameState.contracts_done:
		ours.append(str(id))
	ours.sort()
	if theirs != ours:
		GameState.contracts_done = done
		GameState.contracts_changed.emit()
	if tr != null:
		# as the game does it: a truck at the door drives off with its load first
		if _rigged < 0 or int(tr.get("state")) == DeliveryTruck.State.AWAY:
			_rig_truck(index)
		else:
			_rig_due = index if index != _rigged else -1
		_follow_truck(tr, int(s.get("truck", -1)))
		# what went into the host's truck, stacked in ours
		if index == was_index and _rig_due < 0:
			_stack_new(tr, index, delivered - was_delivered, parts, was_parts)
		if _rig_due < 0:
			_check_load(tr, parts, delivered, index)
	if dd != null:
		if "_call_in" in dd and "_sign_off" in dd:
			dd.set("_call_in", float(s.get("call", -1.0)))
			dd.set("_sign_off", float(s.get("off", 0.0)))
		dd._restate()


# DeliveryBook.wanted_items() is not in every build, and naming it in code keeps this whole
# file from loading there: called by name, or else the contract's one "want".
var _has_wanted: Variant = null   # null = not looked up yet
# the same for these
var _book: Variant = DeliveryBook
var _belts: Variant = BeltPath

func _wanted_items(index: int) -> Array:
	var db: Variant = DeliveryBook
	if _has_wanted == null:
		_has_wanted = db is Script and db.get_script_method_list().any(
			func(m: Dictionary) -> bool: return m["name"] == "wanted_items")
	if _has_wanted:
		var v: Variant = db.call("wanted_items", index)
		return v if v is Array else []
	var want := str(DeliveryBook.contract(index).get("want", ""))
	return [want] if want != "" else []


# The stopped director never sets the truck up for a new contract, so it would keep the old
# contract's spots.
func _rig_truck(index: int) -> void:
	if index == _rigged or DeliveryBook.contract(index).is_empty():
		return
	var dd := _director()
	if dd != null:
		dd._rig(index)
		_rigged = index
		_load_checked = null


# A guest that joins with a load already aboard, or misses a step: lay the host's
# load out again. Once per change, so a truck that shows fewer cannot loop on it.
func _check_load(tr: Node, counted: Dictionary, delivered: int, index: int) -> void:
	var parts := counted
	# a contract for one thing may only count in the total
	if parts.is_empty() and delivered > 0:
		var wanted := _wanted_items(index)
		if wanted.size() == 1:
			parts = {str(wanted[0]): delivered}
	if parts.is_empty() or int(tr.get("state")) == DeliveryTruck.State.AWAY:
		return
	var total := 0
	for id in parts:
		if parts[id] is int or parts[id] is float:
			total += int(parts[id])
	if int(tr.load_shown()) == total:
		return
	var key := [parts.duplicate(), int(tr.get("state"))]
	if key == _load_checked:
		return
	_load_checked = key
	tr.restore_load(parts)


func _stack_new(tr: Node, index: int, more: int, parts: Dictionary, was_parts: Dictionary) -> void:
	if parts.is_empty():
		var want := str(DeliveryBook.contract(index).get("want", ""))
		for i in maxi(0, more):
			tr.stack_one(want)
		return
	var wanted: Array = _wanted_items(index)
	for id in parts:
		if str(id) in wanted and (parts[id] is int or parts[id] is float):
			for i in maxi(0, int(parts[id]) - int(was_parts.get(id, 0))):
				tr.stack_one(str(id))


# Host: a guest signed a contract on the board.
func on_sign(id: String) -> void:
	if not mp.is_host or DeliveryBook.index_of(id) < 0 or GameState.contract_signed(id):
		return
	GameState.sign_contract(id)
	if DeliveryBook.index_of(id) != GameState.contract_index:
		return
	# The open one: the rest of what the game does when it closes an order. The guest's own money is on its way.
	GameState.contract_index = _book.first_open(GameState.contracts_done)
	GameState.contract_delivered = 0
	GameState.contract_parts = {}
	GameState.contract_truck_here = false
	if "pushed_kinds" in _belts:
		_belts.pushed_kinds = 0
	var dd := _director()
	if dd != null:
		for pair in [["_sign_off", 0.0], ["_call_in", -1.0], ["_aboard", 0], ["_belt_look_in", 0.0], ["_lap_at", 0], ["_lap_mask", 0]]:
			if pair[0] in dd:
				dd.set(pair[0], pair[1])
		if dd.get("panel") != null:
			dd.panel.mark_complete(DeliveryBook.title_of(DeliveryBook.index_of(id)))
		if dd.has_method("_say_fun"):
			dd._say_fun(DeliveryBook.index_of(id))
	var tr := _truck()
	if tr != null and int(tr.get("state")) != DeliveryTruck.State.AWAY:
		tr.depart()
	if dd != null:
		dd._restate()


# The truck drives itself once told to come or go, so only the moves are sent.
func _follow_truck(tr: Node, want: int) -> void:
	var st := int(tr.get("state"))
	if want < 0 or want == st:
		return
	match want:
		DeliveryTruck.State.ARRIVING:
			tr.arrive()
		DeliveryTruck.State.PARKED:
			if st == DeliveryTruck.State.AWAY:
				tr.snap_parked()
		DeliveryTruck.State.LEAVING, DeliveryTruck.State.AWAY:
			if st == DeliveryTruck.State.ARRIVING:
				tr.snap_parked()
			tr.depart()
