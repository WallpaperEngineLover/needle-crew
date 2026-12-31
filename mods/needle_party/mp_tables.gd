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
	"paint",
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
var _agreed := {}    # table -> what that was
var _said := {}      # table -> hash of the last word about it, either way
var _past := {}      # host: table -> {hash: what it was}, the last few: a guest's word starts from one of these
const PAST_MAX := 12
var _waiting := {}   # table -> [[sender, data, base], ...] that came while buildings were loading
var _asked := {}     # host: guest -> tables it still gets, asked for meanwhile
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
	if name == "paint":
		if _paint_script() == null:
			return null
		var p := _paint_dict()
		for k in OWN_BRUSH:
			p.erase(k)
		return p if not p.is_empty() else {"type": "paint", "edited": {}}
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
			_refresh_stand_board(data)
		return true
	if name == "depots":
		_apply_depots(data)
		return true
	if name == "paint":
		var p := _paint_dict()
		data = data.duplicate()
		for k in OWN_BRUSH:
			data.erase(k)
			if p.has(k):
				data[k] = p[k]
		var s := _paint_script()
		var brush: Variant = s.get("brush")
		var ink: Variant = s.get("brush_ink")
		s.call("from_dict", data)
		# reading it in puts away a brush in a colour of the player's own
		for pair in [["brush", brush], ["brush_ink", ink]]:
			if pair[1] is int and pair[1] != s.get(pair[0]) and _swatch_stands(s, pair[1]):
				s.set(pair[0], pair[1])
		return true
	return false


func _swatch_stands(s: Script, i: int) -> bool:
	var own: Variant = s.get("_custom_names")
	var away: Variant = s.get("_removed_custom")
	return own is Dictionary and own.has(i) and not (away is Dictionary and away.has(i))


# What the next wall or deck gets, in the yard's list of colours: each player's own.
const OWN_BRUSH := ["default", "defaults", "mats", "platform_design", "slim_wall_design"]
var _paint: Script = null

func _paint_script() -> Script:
	if _paint == null:
		_paint = _script_with("res://scripts/build/paint.gd", ["to_dict", "from_dict"])
	return _paint


func _paint_dict() -> Dictionary:
	var d: Variant = _paint_script().call("to_dict") if _paint_script() != null else null
	return d if d is Dictionary else {}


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
		var words: Array = _waiting[name]
		_waiting.erase(name)
		for w in words:
			on_table(int(w[0]), String(name), w[1], int(w[2]))
	for pid in _asked.keys():
		var names: Array = _asked[pid]
		_asked.erase(pid)
		if mp.players.has(pid):
			send_all(int(pid), names)
	_release_held_back()
	_resolve_depots()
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
		# first: a row whose building does not stand on the other side yet is dropped there, and what a machine that is gone
		# had in its socket is looked up in the table agreed before
		mp.world_sync.flush_builds_now()
		_agree_on(name, d)
		_note_table("changed here", name, d)
		if mp.is_host:
			_tell_guests(name, d)
		else:
			_own_sent[name] = [h, Time.get_ticks_msec()]
			mp.to_host(&"_rx_table", [name] + mp.pack(d) + [int(_said.get(name, 0))])
			_said[name] = h


# re: hash of a guest's word this answers
func _tell_guests(name: String, d: Dictionary, pid := 0, re := 0) -> void:
	_keep_past(name, d)
	var packed: Array = mp.pack(d)
	mp._rx_table.rpc_id(pid, name, packed[0], packed[1], re)


func _keep_past(name: String, d: Dictionary) -> void:
	if HOST_ONLY.has(name):
		return
	var past: Dictionary = _past.get_or_add(name, {})
	var h := d.hash()
	past.erase(h)
	past[h] = d
	if past.size() > PAST_MAX:
		past.erase(past.keys()[0])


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
	if _buildings_loading():   # rows are missing from them until that is done
		_asked[pid] = names if not _asked.has(pid) or names.size() > _asked[pid].size() else _asked[pid]
		return
	for name in names:
		var d: Variant = _dict_of(name)
		if d != null:
			_tell_guests(name, d, pid)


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
	kept["was"] = {}
	for name in _of_buildings():
		var d: Variant = kept.get(name) if name != "groups" else _dict_of(name)
		if d == null:
			d = _dict_of(name)
		if d is Dictionary:
			kept["was"][name] = [d.hash() == int(_hash.get(name, 0)), _besides(d, spots)]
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
	if kept["depots"] is Dictionary:
		var depots: Variant = _dict_of("depots")
		var back: Dictionary = depots.duplicate() if depots is Dictionary else {}
		for k in kept["depots"]:
			if not back.has(k) and _depot_on_spot(k, spots):
				back[k] = kept["depots"][k]
		if back != depots:
			_apply_depots(back)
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
	# a table our player changed in the meantime is still to be said
	for name in _of_buildings():
		var was: Variant = kept["was"].get(name)
		var now: Variant = _dict_of(name)
		if now is Dictionary and (was == null or (was[0] and was[1] == _besides(now, spots))):
			_agree_on(name, now)
	# Rows went from the clocks because of the rebuild, nobody took them out: whoever moved the machine says how they are
	# now. So they were never in what we remember either.
	var left: Array = spots.filter(func(at: Vector3) -> bool: return not _on_spot(at, kept["again"]))
	if left.is_empty() or not mp.is_host:
		return
	# the same for the pieces of a blueprint
	var groups: Dictionary = _past.get("groups", {})
	var anchors: Array = kept["groups"].map(func(row: Array) -> Vector3: return row[0])
	for h in groups:
		groups[h] = groups[h].duplicate(true)
		for g in groups[h].get("groups", []):
			g["members"] = g["members"].filter(func(m: Array) -> bool: return not _on_spot(m[1], anchors))
		groups[h]["groups"] = groups[h].get("groups", []).filter(func(g: Dictionary) -> bool: return not g["members"].is_empty())
	var past: Dictionary = _past.get("clocks", {})
	var known := {}
	for h in past:
		for r in _on_spots(_rows(past[h], "rows"), left):
			for pair in r[2] if _is_clock(r) else []:
				known[pair[0]] = true
	for h in past:
		past[h] = past[h].duplicate()
		past[h]["rows"] = _rows(past[h], "rows").filter(func(r: Variant) -> bool: return not _on_spot(r, left))
	_left_spots = _left_spots.filter(func(e: Array) -> bool: return Time.get_ticks_msec() - e[1] < LEFT_MS)
	_left_spots.append([left, Time.get_ticks_msec(), known])


# Host: a guest's clocks can still name a machine where it stood a moment ago. The game would put that row's needles into
# the stock, and whoever moved the machine has them.
const LEFT_MS := 5000
var _left_spots: Array = []   # [[where, ...], msec, the needles that were in there]

func _without_moved(d: Dictionary) -> Dictionary:
	var stand: Array = _standing_clocks(d).get("rows", [])
	var held := {}
	for r in stand:
		for pair in r[2] if _is_clock(r) else []:
			held[pair[0]] = true
	var out := d.duplicate()
	out["rows"] = []
	for r in d.get("rows", []):
		if not stand.has(r) and _is_clock(r):
			var gone := _left_spots.filter(func(e: Array) -> bool: return Time.get_ticks_msec() - e[1] < LEFT_MS and _on_spot(r, e[0]))
			if not gone.is_empty():
				for pair in r[2]:
					if not held.has(pair[0]) and not gone.any(func(e: Array) -> bool: return e[2].has(pair[0])):
						_spare.append([pair, r[0]])   # put in just before it was moved
				continue
			r = r.duplicate()
			r[2] = r[2].filter(func(pair: Array) -> bool: return not held.has(pair[0]))
		out["rows"].append(r)
	return out


# The needles both sides know of in the socket of a machine there.
func needles_at(at: Vector3) -> Array:
	var r := clock_row(at)
	return r[2] if not r.is_empty() else []


func clock_row(at: Vector3) -> Array:
	for r in _on_spots(_rows(_agreed.get("clocks"), "rows"), [at]):
		if _is_clock(r):
			return r
	return []


# Somebody took this machine down before they heard of a needle our player had put in: back to the cabinet with it.
# Returns the others.
func bank_unsaid(machine: Node3D, needles: Array) -> Array:
	var t := _table("clocks")
	var known := needles_at(machine.global_position)
	var out: Array = []
	for pair in needles:
		if known.has(pair) or t == null or not t.has_method("_bank"):
			out.append(pair)
		else:
			t.call("_bank", [pair], machine.global_position)
	return out


# Two put a socket on one machine at the same moment, or took it off, and both paid or were paid. The host settles it. It
# never hears of a guest who had not said it yet when the host's own word came: that guest does it.
func _settle_sockets(was: Dictionary, ours: Dictionary, theirs: Dictionary) -> void:
	var sets: Array = [was, ours, theirs].map(func(d: Dictionary) -> Dictionary: return _rows_by_place(_rows(d, "rows")))
	var places := {}
	for by in sets:
		places.merge(by)
	for k in places:
		var had: Array = sets.map(func(by: Dictionary) -> bool: return _is_clock(by.get(k)) and by[k][3] != null)
		if not had[0] and had[1] and had[2]:
			mp.world_sync._give_back(float(sets[2 if mp.is_host else 1][k][4]))
		# (a machine that was taken down, moved or put back in the meantime lost its row without anybody at the socket)
		elif had[0] and not had[1] and not had[2] and not mp.world_sync.touched_lately(sets[0][k][0]) \
		and not _standing_clocks({"rows": [sets[0][k]]})["rows"].is_empty():
			if not SaveManager.sandbox_run():
				GameState.money -= float(sets[0][k][4])
				GameState.money_changed.emit(GameState.money)
			for pair in sets[0][k][2]:
				GameState._hold(GameState.type_of(int(pair[0])), -1)


# Depots are named by where they stand, to 0.1 m.
func _depot_on_spot(key: String, spots: Array) -> bool:
	var at := key.split_floats(",")
	return at.size() == 3 and _on_spot(Vector3(at[0], at[1], at[2]), spots, 0.15)


# What a table says apart from the machines on these spots, in no order: to see whether somebody changed it.
func _besides(d: Variant, spots: Array) -> Variant:
	var out := {}
	if d is Dictionary:
		for k in d:
			# (the power tags' levels follow from their members)
			if k != "priority" and not (k is String and _depot_on_spot(k, spots)):
				out[k] = _besides(d[k], spots)
		return out
	if not d is Array:
		return d
	for i in d.size():
		var r: Variant = d[i]
		if r is Dictionary and r.has("id"):
			var g: Dictionary = _besides(r, spots)
			if g.get("members") is Dictionary and g["members"].is_empty():
				continue
			out[r["id"]] = g
			continue
		var at: Variant = _place_of(r)
		if at is Vector3:
			if not _on_spot(at, spots) and not (r is Array and r.size() > 1 and _on_spot(r[1], spots)):
				out[[at, r[0] if r is Array and r[0] is String else ""]] = r
		else:
			out[i] = r
	return out


# Where a row's machine stands. A group's rows start with what stands there.
func _place_of(row: Variant) -> Variant:
	if row is Array and row.size() == 2 and row[0] is String:
		return row[1]
	return row[0] if row is Array and not row.is_empty() else row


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
		_agree_on(name, d)


# Both sides have the table like this now.
func _agree_on(name: String, d: Dictionary) -> void:
	_hash[name] = d.hash()
	_agreed[name] = d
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


# base: from a guest the hash of the table it changed, from the host that of our word it answers
func on_table(sender: int, name: String, data: Dictionary, base := 0) -> void:
	if not TABLES.has(name):
		return
	if not mp.is_host and sender != 1:
		return  # guests only take tables from the host
	if mp.is_host and HOST_ONLY.has(name):
		return  # the host's market is the real one
	if _buildings_loading():
		if not mp.is_host:
			_waiting.erase(name)   # older than this one
		_waiting.get_or_add(name, []).append([sender, data, base])
		return
	if mp.is_host and _waiting.has(name):   # what came before this one first
		var words: Array = _waiting[name]
		_waiting.erase(name)
		for w in words:
			on_table(int(w[0]), name, w[1], int(w[2]))
	var word := data.hash()
	if not mp.is_host:
		_waiting.erase(name)
		if _own_sent.has(name):
			var own := int(_own_sent[name][0])
			if word != own and base != own:
				_held_back[name] = [sender, data]
				return
			_own_sent.erase(name)
			_held_back.erase(name)
		_said[name] = word
	var known := int(_hash.get(name, 0))
	if _from_host.erase(name):
		var ours_now: Variant = _dict_of(name)
		known = ours_now.hash() if ours_now is Dictionary else 0
		_hash[name] = known
	if word == known:
		if mp.is_host and sender != 1:
			# both did the very same
			var before: Variant = _past.get(name, {}).get(base)
			if name == "clocks" and base != word and before is Dictionary:
				_settle_sockets(before, data, data)
			_tell_guests(name, data, sender, word)   # it waits for this
		return
	var theirs: Variant = null
	var ours: Variant = _dict_of(name) if not HOST_ONLY.has(name) else null
	if mp.is_host and sender != 1 and ours is Dictionary:
		# The guest changed the table as it was when it last heard of it. What anybody else changed since stays.
		var past: Dictionary = _past.get_or_add(name, {})
		var was: Variant = past.get(base, _agreed.get(name))
		_keep_past(name, data)
		if was is Dictionary and was.hash() != ours.hash():
			if name == "clocks":
				_settle_sockets(was, ours, data)
			data = _merge(was, ours, data)
	elif ours is Dictionary and ours.hash() != known and _agreed.has(name):
		# changed here too, and not said yet
		theirs = data
		if name == "clocks":
			_settle_sockets(_agreed[name], ours, data)
		data = _merge(_agreed[name], ours, data)
	_note_table("from %d" % sender, name, data)
	if _apply_special(name, data):
		_settle(sender, name, data, theirs, word)
		return
	var t := _table(name)
	if t == null:
		return
	# start from empty so removed entries go too; never for clocks, whose
	# reset can hand inserted needles back out (that would duplicate them)
	if name != "clocks" and t.has_method("reset"):
		t.call("reset")
	var gone: Array = _clock_gone(data) if name == "clocks" else []
	if name == "clocks":
		data = _without_moved(data) if mp.is_host else data
		t.call("from_dict", data if mp.is_host else _standing_clocks(data))
	else:
		t.call("from_dict", data)
	if t.has_method("resolve"):
		t.call("resolve")
	if name == "clocks":
		_empty_sockets(t, data, gone)
		_match_clocks(t, gone + _plain_clocks(data))
		_show_needles(t)
		if t.has_method("_bank"):
			for e in _spare:
				t.call("_bank", [e[0]], e[1])
		_spare.clear()
	if name == "plugs" and builds.has_method("_rewire_now"):
		builds.call("_rewire_now")
	# paint has to be put back on every machine it now names (and taken off
	# the ones it no longer does)
	if name == "machine_paint" and t.has_method("reapply"):
		for m in _machines():
			t.call("reapply", m)
	if t.has_signal("changed"):
		t.emit_signal("changed")
	_settle(sender, name, data, theirs, word)


# The game draws a socket's needles only where they are put in or taken out by hand.
func _show_needles(t: Object) -> void:
	if not t.has_method("socket_of") or not t.has_method("count_of"):
		return
	for m in _machines():
		if m is Node3D and m.is_inside_tree() and bool(t.call("clockable", m)):
			var socket: Variant = t.call("socket_of", m)
			var n := int(t.call("count_of", m))
			if is_instance_valid(socket) and socket.has_method("set_count") and int(socket.get("count")) != n:
				socket.call("set_count", n)


# Two changes to one table: what we changed since we last agreed, on top of theirs. A row belongs to the machine at
# its place.
func _merge(base: Variant, ours: Variant, theirs: Variant) -> Variant:
	if ours is Dictionary and theirs is Dictionary:
		var was: Dictionary = base if base is Dictionary else {}
		var out: Dictionary = theirs.duplicate(true)
		for k in ours:
			if not was.has(k) or was[k] != ours[k]:
				if SETS.has(k) and ours[k] is Array and theirs.get(k) is Array:
					out[k] = _merge_set(was.get(k, []), ours[k], theirs[k])
				else:
					out[k] = _merge(was.get(k), ours[k], theirs[k]) if theirs.has(k) else ours[k]
		for k in was:
			if not ours.has(k):
				out.erase(k)
		return out
	if ours is Array and theirs is Array and base is Array and _by_place(ours) and _by_place(theirs) and _by_place(base):
		var was := _rows_by_place(base)
		var mine := _rows_by_place(ours)
		var out := _rows_by_place(theirs)
		for k in mine:
			if was.has(k) and was[k] != mine[k] and not out.has(k) and _is_clock(mine[k]):
				# its socket was taken off there, with the needles: the clock is all that is left to say
				for pair in mine[k][2]:
					if not (was[k][2] if _is_clock(was[k]) else []).has(pair):
						_spare.append([pair, mine[k][0]])   # put in here meanwhile
				if absf(float(mine[k][1]) - 1.0) > CLOCK_EPS and float(mine[k][1]) < 1.0:
					out[k] = [mine[k][0], mine[k][1], [], null, 0.0]
			elif not was.has(k) or was[k] != mine[k]:
				out[k] = _merge_row(was.get(k), mine[k], out.get(k))
		for k in was:
			if not mine.has(k):
				for pair in out[k][2] if out.has(k) and _is_clock(out[k]) and _is_clock(was[k]) else []:
					if not was[k][2].has(pair):
						_spare.append([pair, out[k][0]])   # we took the socket off, they had just put it in
				out.erase(k)
		return out.values()
	if ours is Array and theirs is Array and base is Array and _by_id(ours) and _by_id(theirs) and _by_id(base):
		return _merge_groups(base, ours, theirs)
	if ours is Array and theirs is Array and base is Array and ours.size() == theirs.size() and ours.size() == base.size():
		var out: Array = theirs.duplicate(true)
		for i in ours.size():
			if ours[i] != base[i]:
				out[i] = ours[i]
		return out
	return ours if ours != base else theirs


# One machine's row changed on both sides: a clock here, its needles there.
func _merge_row(was: Variant, mine: Variant, theirs: Variant) -> Variant:
	if not (was is Array and mine is Array and theirs is Array) or was.size() != mine.size() or theirs.size() != mine.size():
		return mine
	var out: Array = theirs.duplicate(true)
	for i in mine.size():
		if i == 2 and _is_clock(mine):
			out[i] = _merge_set(was[i], mine[i], theirs[i])
			while out[i].size() > CLOCK_SLOTS:
				_spare.append([out[i].pop_back(), mine[0]])
		elif mine[i] != was[i]:
			out[i] = mine[i]
	if _is_clock(mine) and out[2].size() > maxi(mine[2].size(), theirs[2].size()):
		out[1] = maxf(out[1], maxf(mine[1], theirs[1]))
	return out


const CLOCK_SLOTS := 3   # the game's MachineClocks.SLOTS

# [where, clock, [[needle, out of the cabinet], ...], its socket or null, what that cost]
func _is_clock(row: Variant) -> bool:
	return row is Array and row.size() == 5 and row[2] is Array


# Lists whose order says nothing: what we put in or took out, on top of theirs.
const SETS := ["r", "list", "members"]
var _spare: Array = []   # [needle, where]: two put in one each and there was room for one

func _merge_set(was: Array, ours: Array, theirs: Array) -> Array:
	var out: Array = theirs.filter(func(e: Variant) -> bool: return ours.has(e) or not was.has(e))
	for e in ours:
		if not was.has(e) and not out.has(e):
			out.append(e)
	return out


func _by_id(rows: Array) -> bool:
	return rows.all(func(r: Variant) -> bool: return r is Dictionary and r.has("id"))


# Blueprint groups. Each PC numbers its own, so two new ones can have one number: a group is that and its place.
func _merge_groups(base: Array, ours: Array, theirs: Array) -> Array:
	var sets: Array = [base, ours, theirs].map(func(rows: Array) -> Dictionary:
		var by := {}
		for r in rows:
			by[[int(r["id"]), r.get("at")]] = r
		return by)
	var out: Dictionary = sets[2].duplicate(true)
	for k in sets[1]:
		if not sets[0].has(k) or not out.has(k):
			if sets[0].get(k) != sets[1][k]:
				out[k] = sets[1][k].duplicate(true)
		elif sets[0][k] != sets[1][k]:
			out[k] = _merge(sets[0][k], sets[1][k], out[k])
	for k in sets[0]:
		if not sets[1].has(k):
			out.erase(k)
	var next := 1
	for k in out:
		next = maxi(next, k[0] + 1)
	var taken := {}
	for k in out:
		if taken.has(k[0]):
			out[k]["id"] = next
			next += 1
		taken[out[k]["id"]] = true
	return out.values()


func _by_place(rows: Array) -> bool:
	return rows.all(func(r: Variant) -> bool: return r is Vector3 or (r is Array and not r.is_empty() and r[0] is Vector3))


func _rows_by_place(rows: Array) -> Dictionary:
	var out := {}
	for r in rows:
		var at: Vector3 = r if r is Vector3 else r[0]
		out["%.2f,%.2f,%.2f" % [at.x + 0.0, at.y + 0.0, at.z + 0.0]] = r
	return out


# resolve() puts needles and sockets in and never takes any out. Whoever took these out has them.
func _empty_sockets(t: Object, data: Dictionary, gone: Array) -> void:
	if not t.has_method("socket_of") or not t.has_method("remove_socket"):
		return
	var no_needles: Array = gone.duplicate()
	var no_socket: Array = gone.duplicate()
	for r in _rows(data, "rows") if data.get("rows") is Array else []:
		if r is Array and r.size() > 3 and r[0] is Vector3:
			if r[2] is Array and r[2].is_empty():
				no_needles.append(r[0])
			if r[3] == null:
				no_socket.append(r[0])
	if no_needles.is_empty() and no_socket.is_empty():
		return
	for m in _machines():
		if not (m is Node3D) or not m.is_inside_tree() or not bool(t.call("clockable", m)):
			continue
		if m.has_meta("clock_needles") and _on_spot(m.global_position, no_needles, CLOCK_AT):
			m.remove_meta("clock_needles")
			if t.has_method("_reapply"):
				t.call("_reapply", m)
			if t.has_method("clock_of") and t.has_method("set_clock") and float(t.call("clock_of", m)) > 1.0:
				t.call("set_clock", m, 1.0)
		if _on_spot(m.global_position, no_socket, CLOCK_AT):
			var socket: Variant = t.call("socket_of", m)
			if is_instance_valid(socket):
				t.call("remove_socket", socket)


# What the table holds now, after the game's own tidying, is the agreed state: remember it so it
# is not sent straight back. The host passes a guest's edit on to everybody, that guest included.
# theirs: what came, when ours went on top of it: a guest still has to say so. word: the hash of what came.
func _settle(sender: int, name: String, data: Dictionary, theirs: Variant, word: int) -> void:
	var now: Variant = _dict_of(name)
	if theirs is Dictionary:
		_agree_on(name, theirs)
	elif now is Dictionary:
		_agree_on(name, now)
	else:
		_hash[name] = data.hash()
	if mp.is_host and sender != 1:
		_tell_guests(name, now if now is Dictionary else data, 0, word)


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


# Machines at 100% that have a row all the same, for their socket: resolve() leaves the clock of these as it was.
func _plain_clocks(data: Dictionary) -> Array:
	var out: Array = []
	for r in _rows(data, "rows") if data.get("rows") is Array else []:
		if r is Array and r.size() > 1 and r[0] is Vector3 and absf(float(r[1]) - 1.0) <= CLOCK_EPS:
			out.append(r[0])
	return out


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
