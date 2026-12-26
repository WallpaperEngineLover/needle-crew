extends Node

# The full game keeps several yard-wide tables next to the buildings:
#   machine_paint  colours painted on machines
#   tags           power tags (names, colours, which machine is in which, start order)
#   routes         named splitter routes
#   clocks         machine clocks
#   plugs          which machine is pinned/unplugged from which pole
#   groups         blueprint groups
# None of them is in a building's own data. Each can write itself out (to_dict) and read itself
# back (from_dict + resolve), and it records machines by where they stand, so the same data
# works on every PC.
#
# Every TICK each player looks for a table that changed. A guest sends it to the host, the host
# applies it and passes it on to everyone. A guest that joins gets every table from the host.

const TABLES := ["machine_paint", "tags", "routes", "clocks", "plugs", "groups",
	# GameState settings either player can change: the depot's per-item limits
	# and the items it refuses
	"gs:depot_limits", "gs:depot_refused",
	# newer game builds: the depot's per-item "no drones" switch
	"gs:depot_no_drones",
	# newer game builds: each depot keeps its own (Depot.limits, Depot.refused); the pair a
	# build lacks reads as null and is skipped
	"depots",
	# the hay market (Buyers: prices that fall as hay is sold and recover over time)
	"market"]
const HOST_ONLY := ["market"]
const MARKET_PATH := "res://scripts/world/buyers.gd"
const MARKET_TICK := 4.0
const TICK := 0.5
var _market_t := 0.0
var _market: Script = null
var _market_tried := false

var mp: Node
var builds: Object
var _hash := {}      # table -> hash of what we last sent or applied
var _waiting := {}   # table -> [sender, data] that came while buildings were loading
var _market_seen := {}  # guest: the market's sold counts as we last looked
var _own_sent := {}  # guest: table -> [hash, msec]: sent, and the host has not said it back
var _held_back := {} # guest: table -> what the host said in the meantime
const OWN_MS := 2000
var _t := 0.0
const FrameSlots = preload("mp_frame_slots.gd")
var _slot := FrameSlots.new()


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	builds = world_node.get("builds")
	_rebaseline()
	_note_market()


func _table(name: String) -> Object:
	var t: Variant = builds.get(name) if is_instance_valid(builds) else null
	return t if is_instance_valid(t) and t.has_method("to_dict") and t.has_method("from_dict") else null


func _dict_of(name: String) -> Variant:
	if name.begins_with("gs:"):
		var v: Variant = GameState.get(name.substr(3))
		if v is Dictionary:
			return v.duplicate(true)
		if v is Array:
			return {"list": v.duplicate(true)}
		return null
	if name == "market":
		var m := _market_script()
		if m == null:
			return null
		var md: Variant = m.call("to_dict")
		return md if md is Dictionary else null
	if name == "depots":
		return _depots_dict()
	var t := _table(name)
	if t == null:
		return null
	var d: Variant = t.call("to_dict")
	return d if d is Dictionary else null


# Guest: the stand writes its price board after a sale, and sales run on the host only. It is
# written again when we first get the market and when a kind is sold for the first time
# ("ever"); after a host sale mp_machines (_grow_guest_sack) does it. Not on every market tick:
# each refresh writes the chalk anew.
var _board_sig := ""

func _refresh_stand_board(data: Dictionary) -> void:
	if mp.is_host or not is_instance_valid(builds):
		return
	var sig := "%s|%s" % [str(data.get("ever", [])), str(data.get("flat_ever", []))]
	if sig == _board_sig:
		return
	_board_sig = sig
	var st: Variant = builds.get("stand")
	if is_instance_valid(st) and st.has_method("_refresh_price_board"):
		st.call("_refresh_price_board")


# One of the game's scripts, null when this build lacks it or one of the methods.
func _script_with(path: String, methods: Array) -> Script:
	var s: Script = load(path) if ResourceLoader.exists(path) else null
	if s == null:
		return null
	var names := s.get_script_method_list().map(func(m: Dictionary) -> String: return m["name"])
	return s if methods.all(func(m: String) -> bool: return names.has(m)) else null


# Buyers keeps its state in static variables: its to_dict/from_dict are called on the script itself.
func _market_script() -> Script:
	if not _market_tried:
		_market_tried = true
		_market = _script_with(MARKET_PATH, ["to_dict", "from_dict"])
	return _market


func _apply_special(name: String, data: Dictionary) -> bool:
	if name.begins_with("gs:"):
		var f := name.substr(3)
		var cur: Variant = GameState.get(f)
		if cur is Dictionary:
			cur.clear()
			cur.merge(data, true)
		elif cur is Array and data.get("list") is Array:
			cur.assign(data["list"])
		else:
			return true
		if GameState.has_signal("depot_changed"):
			GameState.depot_changed.emit()
		return true
	if name == "market":
		var m := _market_script()
		if m != null:
			m.call("from_dict", data)
			if GameState.has_signal("buyers_changed"):
				GameState.buyers_changed.emit()
			_note_market()
			_refresh_stand_board(data)
		return true
	if name == "depots":
		_apply_depots(data)
		return true
	return false


# ------------------------------------------------------------ depots
# Each depot's item limits and refused items, by where the depot stands:
#   {"x,y,z": {"l": {item: n}, "r": [item, ...]}}
# Sorted, so the same settings give the same hash on every PC. A depot the
# others name but that is not built here yet waits in _depot_wait and is
# counted as it is, so this PC does not send the table back without it.
const DEPOT_LISTS := ["wrappers", "depots"]
var _depot_wait := {}

func _depot_nodes() -> Dictionary:
	var out := {}
	if not is_instance_valid(builds):
		return out
	for list in DEPOT_LISTS:
		var arr: Variant = builds.get(list)
		if not (arr is Array):
			continue
		for n in arr:
			if is_instance_valid(n) and n is Node3D and n.is_inside_tree() and n.has_method("set_limit") \
			and n.has_method("set_refused") and n.get("limits") is Dictionary and n.get("refused") is Dictionary:
				# snapped, and +0.0 so -0.0 and 0.0 give the same key on every PC
				var p: Vector3 = n.global_position
				out["%.1f,%.1f,%.1f" % [snappedf(p.x, 0.1) + 0.0, snappedf(p.y, 0.1) + 0.0, snappedf(p.z, 0.1) + 0.0]] = n
	return out


func _depot_rules(n: Node) -> Dictionary:
	var lim: Dictionary = n.get("limits")
	var ref: Dictionary = n.get("refused")
	var l := {}
	var by_name := {}
	for id in lim:
		by_name[str(id)] = id
	var ids: Array = by_name.keys()
	ids.sort()  # as Strings: StringNames would sort differently on each PC
	for id in ids:
		l[id] = int(lim[by_name[id]])
	var r: Array = []
	for id in ref:
		if bool(ref[id]):
			r.append(str(id))
	r.sort()
	return {"l": l, "r": r}


func _depots_dict() -> Variant:
	var nodes := _depot_nodes()
	if nodes.is_empty() and _depot_wait.is_empty():
		# no depot here, or a game build whose depots have no limits of their own
		return null if not _depots_exist() else {}
	var all := {}
	for k in nodes:
		var rules := _depot_rules(nodes[k])
		if not rules["l"].is_empty() or not rules["r"].is_empty():
			all[k] = rules
	for k in _depot_wait:
		if not nodes.has(k):
			all[k] = _depot_wait[k]
	var keys: Array = all.keys()
	keys.sort()
	var out := {}
	for k in keys:
		out[k] = all[k]
	return out


# Does this game build keep limits on the depots at all?
var _depots_known: Variant = null

func _depots_exist() -> bool:
	if _depots_known == null:
		_depots_known = _script_with("res://scripts/build/depot.gd", ["set_limit"]) != null
	return _depots_known


func _apply_depots(data: Dictionary) -> void:
	var nodes := _depot_nodes()
	_depot_wait.clear()
	for k in data:
		if not nodes.has(k) and data[k] is Dictionary:
			_depot_wait[k] = data[k]
	for k in nodes:
		var want: Dictionary = data.get(k, {}) if data.get(k) is Dictionary else {}
		_set_depot(nodes[k], want)
	if GameState.has_signal("depot_changed"):
		GameState.depot_changed.emit()


func _set_depot(n: Node, want: Dictionary) -> void:
	var have := _depot_rules(n)
	var wl: Dictionary = want.get("l", {}) if want.get("l") is Dictionary else {}
	var wr: Array = want.get("r", []) if want.get("r") is Array else []
	for id in have["l"]:
		if not wl.has(id):
			n.call("set_limit", id, -1)  # -1: no limit (the game's own way to clear one)
	for id in wl:
		if int(have["l"].get(id, -2)) != int(wl[id]):
			n.call("set_limit", id, int(wl[id]))
	for id in have["r"]:
		if not wr.has(id):
			n.call("set_refused", id, false)
	for id in wr:
		if not have["r"].has(id):
			n.call("set_refused", id, true)


# A depot that was named before it was built here: give it its settings now.
func _resolve_depots() -> void:
	if _depot_wait.is_empty():
		return
	var nodes := _depot_nodes()
	var done := false
	for k in _depot_wait.keys():
		if nodes.has(k):
			_set_depot(nodes[k], _depot_wait[k])
			_depot_wait.erase(k)
			done = true
	if done and GameState.has_signal("depot_changed"):
		GameState.depot_changed.emit()


func _rebaseline() -> void:
	for name in TABLES:
		_agree(name)


# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("tables", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	if not mp.active() or not mp.linked():
		return
	_market_t += delta
	_t += delta
	if _t < TICK or not _slot.take():
		return
	_t = 0.0
	# clocks and paint are swapped for empty stand-ins while buildings load (see
	# mp_world._add_buildings) and the machines are parked: not now
	if _buildings_loading():
		return
	if _ask_tables:
		_ask_tables = false
		mp._rx_tables_want.rpc_id(1)
	for name in _waiting.keys():
		var w: Array = _waiting[name]
		_waiting.erase(name)
		on_table(int(w[0]), String(name), w[1])
	_release_held_back()
	_resolve_depots()
	if not mp.is_host:
		_send_market_sales()
	send_changes()


func send_changes() -> void:
	for name in TABLES:
		if _from_host.has(name):
			continue
		if HOST_ONLY.has(name):
			# the market moves every few seconds on its own
			if not mp.is_host or _market_t < MARKET_TICK:
				continue
			_market_t = 0.0
		var d: Variant = _dict_of(name)
		if d == null:
			continue
		var h: int = d.hash()
		if int(_hash.get(name, 0)) == h:
			continue
		_hash[name] = h
		if name == "clocks":
			_clock_agreed = _clock_rows(d)
		_note_table("changed here", name, d)
		# a row whose building does not stand on the other side yet is dropped there
		mp.world_sync.flush_builds_now()
		if mp.is_host:
			mp._rx_table.rpc(name, d)
		else:
			_own_sent[name] = [h, Time.get_ticks_msec()]
			mp.to_host(&"_rx_table", [name, d])


# The small tables the players edit by hand: what went where, in the log.
func _note_table(what: String, name: String, data: Variant) -> void:
	if name.begins_with("gs:") or name == "depots":
		mp.trace.note("table %s %s: %s" % [name, what, str(data).substr(0, 160)])


# Guest: dragging a slider sends a few values in a row, and the host says each of them back. An
# older one must not overwrite what the player has just set: wait for our last word to come
# back. If something else comes instead, somebody else changed it too, and after OWN_MS the
# host's word counts.
func _release_held_back() -> void:
	for name in _own_sent.keys():
		if Time.get_ticks_msec() - int(_own_sent[name][1]) < OWN_MS:
			continue
		_own_sent.erase(name)
		var w: Variant = _held_back.get(name)
		if w != null:
			_held_back.erase(name)
			on_table(int(w[0]), String(name), w[1])


# Host: everything, to a guest that just came in.
func send_all(pid: int, names: Array = TABLES) -> void:
	for name in names:
		var d: Variant = _dict_of(name)
		if d != null:
			mp._rx_table.rpc_id(pid, name, d)


# A machine taken down takes its rows out of these tables. When another player's change builds it
# anew here, that is no edit: its rows are kept over it, and nothing is sent. Every PC does the same.
const SAME_SPOT := 0.1   # metres, as the game's own resolve()

func _on_spots(rows: Variant, spots: Array, ends := 1) -> Array:
	var out: Array = []
	for r in rows if rows is Array else []:
		if _on_spot(r, spots) or (ends > 1 and r is Array and r.size() > 1 and _on_spot(r[1], spots)):
			out.append(r)
	return out


func _on_spot(row: Variant, spots: Array, reach := SAME_SPOT) -> bool:
	var at: Variant = row[0] if row is Array and not row.is_empty() else row
	if at is Vector3:
		for s in spots:
			if s.distance_to(at) < reach:
				return true
	return false


# again: those that come back as they were. Only they keep the needles in their clock socket, whoever
# took down another one has them back.
func before_rebuild(nodes: Array, again: Array) -> Dictionary:
	var spots: Array = nodes.map(func(n: Node3D) -> Vector3: return n.global_position)
	var kept := {"spots": spots, "groups": [], "again": again.map(func(n: Node3D) -> Vector3: return n.global_position)}
	for name in ["tags", "plugs", "machine_paint", "clocks", "depots"]:
		kept[name] = _dict_of(name)
	var g := _table("groups")
	if g != null and g.has_method("snapshot") and g.has_method("rejoin") and g.has_method("anchor_of"):
		for n in nodes:
			var snap: Array = g.call("snapshot", n)
			if not snap.is_empty():
				kept["groups"].append([g.call("anchor_of", n), snap])
	# the game drops a machine from these once it is freed, at the end of the frame: until then they
	# hold it at (0, 0, 0). The paint and the groups look for themselves.
	for pair in [["tags", ["_of", "_order", "_machine"]], ["plugs", ["_pin", "_off", "_machine"]], ["clocks", ["_machine"]]]:
		var t := _table(pair[0])
		for part in pair[1]:
			var rows: Variant = t.get(part) if t != null else null
			if rows is Dictionary:
				for n in nodes:
					rows.erase(n.get_instance_id())
	return kept


# A machine turned on its spot keeps its clock and the needles in its socket here, the others cannot
# tell it from another one put there. A clock's row does not say how the machine stands, so the
# table looks unchanged: it is sent again.
func say_clocks_of(adds: Array) -> void:
	var spots: Array = adds.map(func(d: Dictionary) -> Variant: return d.get("position")).filter(func(v: Variant) -> bool: return v is Vector3)
	if not _on_spots(_rows(_dict_of("clocks"), "rows"), spots).is_empty():
		_hash.erase("clocks")


func after_rebuild(kept: Dictionary) -> void:
	var spots: Array = kept["spots"]
	_expect("tags", "expect", _on_spots(_rows(kept["tags"], "members"), spots))
	_expect("tags", "expect_order", _on_spots(_rows(kept["tags"], "member_priority"), spots))
	_expect("machine_paint", "expect", _on_spots(_rows(kept["machine_paint"], "members"), spots))
	_expect("plugs", "expect_pin", _on_spots(_rows(kept["plugs"], "pins"), spots, 2))
	_expect("plugs", "expect_off", _on_spots(_rows(kept["plugs"], "off"), spots).map(func(at: Vector3) -> Array: return [at]))
	for name in ["tags", "machine_paint", "plugs"]:
		var t := _table(name)
		if t != null and t.has_method("resolve"):
			t.call("resolve")
	if not _on_spots(_rows(kept["clocks"], "rows"), kept["again"]).is_empty():
		var c := _table("clocks")
		var clocks: Dictionary = _standing_clocks(kept["clocks"])
		clocks["rows"] = clocks["rows"].filter(func(r: Array) -> bool: return not _on_spot(r, spots) or _on_spot(r, kept["again"]))
		c.call("from_dict", clocks)
		c.call("resolve")
	if kept["depots"] is Dictionary and kept["depots"] != _dict_of("depots"):
		_apply_depots(kept["depots"])
	if not kept["groups"].is_empty():
		var g := _table("groups")
		var all: Array = builds.every_placed()
		all = all.filter(func(n: Variant) -> bool:
			return is_instance_valid(n) and not n.is_queued_for_deletion() and int(g.call("group_of", n)) == 0)
		for row in kept["groups"]:
			for n in all:
				if is_instance_valid(n) and not n.is_queued_for_deletion() and int(g.call("group_of", n)) == 0 \
						and (g.call("anchor_of", n) as Vector3).distance_to(row[0]) < SAME_SPOT:
					g.call("rejoin", [n], row[1][0], row[1][1])
					break
	for name in _of_buildings():
		_agree(name)


func _rows(d: Variant, key: String) -> Variant:
	return d.get(key) if d is Dictionary else null


func _expect(name: String, method: String, rows: Array) -> void:
	var t := _table(name)
	if t != null and t.has_method(method):
		for row in rows:
			t.callv(method, row)


func _agree(name: String) -> void:
	var d: Variant = _dict_of(name)
	if d != null:
		_hash[name] = d.hash()
		if name == "clocks":
			_clock_agreed = _clock_rows(d)


# The game puts the needles of a row whose machine does not stand into the stock. A guest that
# still lacks the machine would have them twice.
func _standing_clocks(d: Dictionary) -> Dictionary:
	var c := _table("clocks")
	if not (d.get("rows") is Array) or c == null or not c.has_method("clockable"):
		return d
	var spots: Array = []
	for m in _machines():
		if m is Node3D and m.is_inside_tree() and bool(c.call("clockable", m)):
			spots.append(m.global_position)
	var out := d.duplicate()
	out["rows"] = _on_spots(d["rows"], spots)
	return out


# The repair takes a building down before the host has sent the right one, so there is nothing to
# put the rows on: the guest keeps quiet about these tables until the host has sent its own.
var _from_host := {}
var _ask_tables := false

func _of_buildings() -> Array:
	return TABLES.filter(func(n: String) -> bool: return not n.begins_with("gs:") and not HOST_ONLY.has(n))


func take_from_host() -> void:
	for name in _of_buildings():
		if _dict_of(name) != null:
			_from_host[name] = true
	_ask_tables = true


func on_tables_want(pid: int) -> void:
	send_all(pid, _of_buildings())


func _buildings_loading() -> bool:
	return mp.world_sync._applying_builds


# Guest: the market moves on the host, so what we sold since we last looked goes there. Sold
# counts only ever fall by themselves, so a rise is a sale.
const MARKET_EPS := 0.000001
# A hay sale our stand made is taken back (mp_machines _on_guest_stand_sold), but the game may
# count it on the market later than that. For MARKET_HOLD_MS after such a sale a rise here is
# only noted, not sent. An item sold at our stand in that time ends the hold.
const MARKET_HOLD_MS := 2500
var _market_hold_until := 0
var market_held := 0  # rises noted, not sent, while held (tests)

func hold_market() -> void:
	_note_market()
	_market_hold_until = Time.get_ticks_msec() + MARKET_HOLD_MS


func release_market_hold() -> void:
	_market_hold_until = 0


# the market's to_dict, or {} when there is no market or it has no "sold" table
func _market_dict() -> Dictionary:
	var d: Variant = _dict_of("market")
	return d if d is Dictionary and d.get("sold") is Dictionary else {}


func _send_market_sales() -> void:
	var d := _market_dict()
	if d.is_empty():
		return
	var sold: Dictionary = d["sold"]
	if Time.get_ticks_msec() < _market_hold_until:
		for id in sold:
			if float(sold[id]) - float(_market_seen.get(id, 0.0)) > MARKET_EPS:
				market_held += 1
				mp.trace.note_once("market rise after a taken-back sale: noted, not sent")
				break
		_market_seen = sold.duplicate()
		return
	var more := {}
	for id in sold:
		var up: float = float(sold[id]) - float(_market_seen.get(id, 0.0))
		if up > MARKET_EPS:
			more[id] = up
	_market_seen = sold.duplicate()
	if not more.is_empty():
		mp.to_host(&"_rx_market_sale", [more, d.get("ever", []), d.get("flat_ever", [])])


func _note_market() -> void:
	var d := _market_dict()
	if not d.is_empty():
		_market_seen = d["sold"].duplicate()


# Host: a guest's sale counts on the real market; everyone hears on the next update.
func on_market_sale(sold: Dictionary, ever: Array, flat_ever: Array) -> void:
	var d := _market_dict()
	if d.is_empty():
		return
	var ours: Dictionary = d["sold"]
	for id in sold:
		ours[id] = float(ours.get(id, 0.0)) + maxf(0.0, float(sold[id]))
	for pair in [["ever", ever], ["flat_ever", flat_ever]]:
		var list: Variant = d.get(pair[0])
		if list is Array:
			for id in pair[1]:
				if not list.has(id):
					list.append(id)
	_market_script().call("from_dict", d)
	if GameState.has_signal("buyers_changed"):
		GameState.buyers_changed.emit()
	_market_t = MARKET_TICK


func on_table(sender: int, name: String, data: Dictionary) -> void:
	if not TABLES.has(name):
		return
	if not mp.is_host and sender != 1:
		return  # guests only take tables from the host
	if mp.is_host and HOST_ONLY.has(name):
		return  # the host's market is the real one
	if _buildings_loading():
		_waiting[name] = [sender, data]
		return
	if not mp.is_host and _own_sent.has(name):
		if data.hash() == int(_own_sent[name][0]):
			_own_sent.erase(name)
			_held_back.erase(name)
		else:
			_held_back[name] = [sender, data]
			return
	var known := int(_hash.get(name, 0))
	if _from_host.erase(name):
		var ours_now: Variant = _dict_of(name)
		known = ours_now.hash() if ours_now is Dictionary else 0
		_hash[name] = known
	if data.hash() == known:
		return
	_note_table("from %d" % sender, name, data)
	if _apply_special(name, data):
		_settle(sender, name, data)
		return
	var t := _table(name)
	if t == null:
		return
	# start from empty so removed entries go too; never for clocks, whose
	# reset can hand inserted needles back out (that would duplicate them)
	if name != "clocks" and t.has_method("reset"):
		t.call("reset")
	var gone: Array = _clock_gone(data) if name == "clocks" else []
	t.call("from_dict", _standing_clocks(data) if name == "clocks" and not mp.is_host else data)
	if t.has_method("resolve"):
		t.call("resolve")
	if name == "clocks":
		_match_clocks(t, gone)
	# paint has to be put back on every machine it now names (and taken off
	# the ones it no longer does)
	if name == "machine_paint" and t.has_method("reapply"):
		for m in _machines():
			t.call("reapply", m)
	if t.has_signal("changed"):
		t.emit_signal("changed")
	_settle(sender, name, data)


# What the table holds now, after the game's own tidying, is the agreed state: remember it so it
# is not sent straight back. The host passes a guest's edit on to everybody, that guest included.
func _settle(sender: int, name: String, data: Dictionary) -> void:
	var now: Variant = _dict_of(name)
	_hash[name] = now.hash() if now is Dictionary else data.hash()
	if name == "clocks" and now is Dictionary:
		_clock_agreed = _clock_rows(now)
	if mp.is_host and sender != 1:
		mp._rx_table.rpc(name, now if now is Dictionary else data)


# Clocks are read in without a reset (see on_table), and from_dict only touches the machines it
# has rows for, so one set back to 100% elsewhere would keep its old clock here. Rows are
# [where the machine stands, clock, needles, ...]. Only a row that both sides had (the last
# table sent or taken here) and that is now gone counts as "set back to 100%". Never touches
# needles: a machine without a row has none.


# Clocks are read in without a reset (see on_table). A machine set back to 100% somewhere
# else has no row any more, and from_dict only touches the machines it has rows for, so
# here it kept its old clock: a pulper ran at 1% on the host and at 100% on the guest.
# Rows are [where the machine stands, clock, needles, ...]. Only a row that both sides
# had (the last table sent or taken here) and that is now gone counts as "set back to
# 100%": a machine this PC set on its own, or one the other side never heard of, is
# left alone. Never touches needles: a machine without a row has none.
const CLOCK_EPS := 0.0001
const CLOCK_AT := 0.01  # metres: same machine
var _clock_agreed: Array = []  # where the rows of the last agreed clocks table stand

func _clock_rows(d: Variant) -> Array:
	var out: Array = []
	if d is Dictionary and d.get("rows") is Array:
		for row in d["rows"]:
			if row is Array and not row.is_empty() and row[0] is Vector3:
				out.append(row[0])
	return out


# The agreed rows that the incoming table no longer has.
func _clock_gone(data: Dictionary) -> Array:
	var rows: Variant = data.get("rows")
	if not (rows is Array):
		return []
	var named := _clock_rows(data)
	if named.size() != rows.size():
		return []  # rows of a shape we do not know: take nothing away
	return _clock_agreed.filter(func(at: Vector3) -> bool: return not _on_spot(at, named, CLOCK_AT))


func _match_clocks(t: Object, gone: Array) -> void:
	if gone.is_empty() or not t.has_method("clockable") or not t.has_method("clock_of") or not t.has_method("set_clock"):
		return
	for m in _machines():
		if not (m is Node3D) or not m.is_inside_tree() or not _on_spot(m.global_position, gone, CLOCK_AT) \
		or not bool(t.call("clockable", m)):
			continue
		if absf(float(t.call("clock_of", m)) - 1.0) > CLOCK_EPS:
			mp.trace.note("clock back to 100%% on %s (set back on the other side)" % m.name)
			t.call("set_clock", m, 1.0)


func _machines() -> Array:
	var out: Array = []
	for group in mp.world_sync.BUILD_ARRAYS:
		var arr: Variant = builds.get(group)
		if arr is Array:
			for n in arr:
				if is_instance_valid(n) and n is Node:
					out.append(n)
	return out
