extends Node

# Belt contents. The host decides what is riding on the belts. Two ways to a guest:
#
# The plain words: four times a second the rides of the belts near a player that changed, every two
# seconds every belt. A guest puts each belt's rides back as the host has them (the same id (seq),
# position, gap and speed). Between words the guest's own belts keep turning; their ends are held, so a
# ride crosses to the next belt (or into a machine) only with the host's word.
# The belt stream (see "belt replay" below), which a guest with smooth belts asks for.
#
# Adopted from xRangerDE's "Multiplayer Enhanced" (mp_belts.gd / mp_belt_routes.gd, 0.19.6-xRangerDE.80), a
# fork of AleDev11's FindTheNeedle-Coop-Mod, MIT licence, see LICENSE; the matching of belts by their two
# ends and the rest is ours.
#
# Machines that eat from a belt are switched off on guests, or both sides would turn the same hay into
# two bales.

const TICK := 0.25           # near belts that changed go out this often
const FULL_TICK := 2.0       # every belt goes out this often, changed or not
const NEAR_M := 40.0         # "near": within this of any player
const APPLY_BUDGET_US := 2500  # guest: belt work per frame
const FrameSlots = preload("mp_frame_slots.gd")
const Motion = preload("mp_belt_motion.gd")

var mp: Node
var world: Node
var _t := 0.0
var _since := 0.0
var _send_slot := FrameSlots.new()
var _apply_slot := FrameSlots.new()
var _sent := {}        # host: belt key -> its rows as bytes, last sent
var _keys := {}        # a -> b -> key: making these strings 300 times a tick added up
var _paths := {}       # guest: belt key -> the belt's node
var _paths_n := -1
var _queue := {}       # guest: belt key -> rows waiting to go on (newest wins)
var _order: Array = [] # guest: in which order they came
var _pending: Array = []  # guest: messages not unpacked yet
# counters (COUNTERS)
var applied := 0
var full_seen := 0


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	if mp.trace != null:
		mp.trace.add_counters(self, COUNTERS)


# on the trace's tick line: how many since the last tick
const COUNTERS := {"aliased": "aliased", "boarded": "boarded", "removed": "removed", "nudged": "nudged",
	"board_refused": "board_refused", "board_forced": "board_forced", "board_slid": "board_slid",
	"crossed": "crossed", "waited": "waited", "kept_seam": "kept_seam",
	"fork_picked": "fork_picked", "wrongmove": "fork_wrong_moved", "fork_steered": "fork_steered",
	"fork_fallback": "fork_fallback", "fork_rehold": "fork_rehold", "fork_stuck": "fork_stuck",
	"phase_clash": "phase_clash", "stride_miss": "stride_miss", "phased": "phased", "phase_set": "phase_set",
	"dup_rows": "dup_rows", "dup_caught": "dup_caught", "remove_short": "remove_short", "board_extra": "board_extra",
	"words": "applied", "full_words": "full_seen", "outlet_held": "outlet_held_set", "fast_words": "fast_words",
	"sw_words": "sw_words", "sw_inserted": "sw_inserted", "sw_removed": "sw_removed", "sw_reput": "sw_reput",
	"sw_rebuilt": "sw_rebuilt", "sw_nostat": "sw_nostat", "sw_lost": "sw_lost", "sw_old": "sw_old",
	"sw_shown": "sw_shown", "sw_local": "sw_local"}


# a belt's short name in the logs: the same on every PC (from its key)
func belt_id(path: Node) -> String:
	return "b%06x" % (_key_of(path).hash() & 0xffffff)


# One line per belt word into the trace's 30 s ring; into the trace itself when something is off (a lag
# spike, a stride the host's belt does not have here).
const BELTW_LAG_MS := 400
var _lag_base := INF   # guest: the quickest a word has come lately (local ms - host ms)

func _beltw(k: String, e: Dictionary, lag: int, path: Variant) -> void:
	if mp.trace == null:
		return
	var rows: Array = e.get("r", [])
	var seq0 := int((rows[0] as Dictionary).get("seq", -1)) if not rows.is_empty() and rows[0] is Dictionary else -1
	var seq1 := int((rows.back() as Dictionary).get("seq", -1)) if not rows.is_empty() and rows.back() is Dictionary else -1
	var phv: Variant = e.get("ph")
	var ph: Array = phv if phv is Array else [0, 0]
	var stride := int(ph[1]) if ph.size() > 1 else 0
	var bid := "b%06x" % (k.hash() & 0xffffff)
	var odd := lag >= BELTW_LAG_MS
	if is_instance_valid(path) and stride > 0 and int(path.run.stride_ticks) != stride:
		odd = true
	mp.trace.beltw(bid, "beltw belt=%s rows=%d seq0=%d seq1=%d phase=%d stride=%d lag_ms=%d" % [bid, rows.size(), seq0, seq1,
		int(ph[0]) if ph.size() > 0 else 0, stride, lag], odd)


# Hand the belt ends back, in case the world outlives the session.
func shutdown() -> void:
	mp.factory_join()
	# replay on or not: an ask can still be on its way
	if is_instance_valid(mp) and mp.is_inside_tree() and mp.active() and not mp.is_host and mp.linked():
		mp.to_host(&"_rx_belt_stream_ask", [false])
	if replay_on:
		replay_on = false
		_sw_release_all()
	# the counter outlives the world, and as a host our numbers must not look like a guest's own
	# (by its class: the belts are gone already when a session ends)
	if _seq_was >= 0 and ClassDB.class_has_method("BeltRunCore", "set_next_seq"):
		ClassDB.class_call_static("BeltRunCore", "set_next_seq", _seq_was)
	_seq_was = -1
	for item in BeltPath._live:
		if not is_instance_valid(item) or not item.is_inside_tree():
			continue
		if item.has_signal("caught_record") and item.caught_record.is_connected(_on_caught):
			item.caught_record.disconnect(_on_caught)
		if item.get_meta("np_fork_held", false):
			item.remove_meta("np_fork_held")
			item.run.set_end_held(false)
		var ko := item.get_instance_id()
		if _outlets.has(ko) and item.has_method("set_outlet_held"):
			item.call("set_outlet_held", bool(_outlets[ko]))
		if not item.get_meta("np_held", false):
			continue
		item.remove_meta("np_held")
		item.run.set_end_held(false)
		# not in every build (the demo lacks it)
		if item.has_method("_on_run_fell_off") and item.run.has_signal("fell_off") \
		and not item.run.fell_off.is_connected(item._on_run_fell_off):
			item.run.fell_off.connect(item._on_run_fell_off)


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	if is_instance_valid(mp):
		mp.perf("belts", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	if mp == null or not mp.active():
		if replay_on:
			set_replay(false)   # left the session: our belts run on their own again at once
		return
	if not mp.is_host:
		# everything below changes belt rows: not while the game's factory thread still steps
		mp.factory_join()
		if _sw_quiet and not replay_on:
			_sw_quiet_tick()   # off after a silence of the host: on again by itself
		var want_rp: bool = mp.belt_replay
		if want_rp != replay_on and (not want_rp or _sw_core != 0):
			set_replay(want_rp)
		if not _net_wait.is_empty():
			_net_take()
		if replay_on:
			_sw_tick()
			return
		var tg := Time.get_ticks_usec()
		if not _pending.is_empty() and _apply_slot.take():
			var p: Array = _pending.pop_front()
			_unpack(p[0], p[1])
			mp.perf("belts.unpack", Time.get_ticks_usec() - tg)
		tg = Time.get_ticks_usec()
		_drain()
		mp.perf("belts.drain", Time.get_ticks_usec() - tg)
		tg = Time.get_ticks_usec()
		_watch_forks()
		mp.perf("belts.forks", Time.get_ticks_usec() - tg)
		return
	if multiplayer.multiplayer_peer == null or mp.players.size() < 2:
		return
	# the belt stream goes out in a frame, where the drawer's lead and the clock agree
	if not _st_peers.is_empty() and Time.get_ticks_msec() - _st_sent_at >= ST_SEND_MS:
		_st_sent_at = Time.get_ticks_msec()
		mp.factory_join()
		_st_send_all()
	_t += delta
	_since += delta
	if _t < TICK or not _send_slot.take():
		return
	_t = 0.0
	mp.factory_join()
	send_all()


func _key(a: Variant, b: Variant) -> String:
	var row: Dictionary = _keys.get(a, {})
	var k: Variant = row.get(b)
	if k == null:
		k = "%s|%s" % [a, b]
		row[b] = k
		_keys[a] = row
	return k


func _key_of(path: Node) -> String:
	var line: Variant = path.get("_line")
	if line == null or line.size() < 2:
		return ""
	return _key(line[0], line[line.size() - 1])


# ------------------------------------------------------------------ host

# Everyone (pid 0), or one guest that just came in (pid > 0: every belt). The bytes compare
# (var_to_bytes) is only done for belts that stand still: rows that move never match the last word.
var _box := {}   # host: belt instance id -> [line point count, AABB grown by NEAR_M]
const _EMPTY := "-"
# host: the belts near a player, found again once a second (NEAR_M is 40 m, nobody walks
# that far in a second); the near words in between only walk these, not the whole yard
const NEAR_LIST_MS := 1000
var _near_list: Array = []
var _near_at := -100000

func send_all(pid: int = 0) -> void:
	# guests that take the belt stream get no words of this kind
	var to: Array = []
	if pid == 0:
		var everyone := true
		for id in mp.players:
			if int(id) == 1:
				continue
			if _st_peers.has(int(id)) or not mp.keeps_up(int(id)):
				everyone = false
			else:
				to.append(int(id))
		if everyone:
			to.clear()
		elif to.is_empty():
			return
	var t0 := Time.get_ticks_usec()
	var full := pid > 0 or _since >= FULL_TICK
	var spots := [] if full else _player_spots()
	var rows_out: Array = []
	var live := {}
	var t_rows := 0
	var counts := {}
	var walk: Array = BeltPath._live
	if not full:
		var now_ms := Time.get_ticks_msec()
		if now_ms - _near_at >= NEAR_LIST_MS or _near_list.is_empty():
			_near_at = now_ms
			_near_list.clear()
			for p in BeltPath._live:
				if is_instance_valid(p) and p.is_inside_tree() and _near(p, spots):
					_near_list.append(p)
		walk = _near_list
	for path in walk:
		if not is_instance_valid(path) or not path.is_inside_tree():
			continue
		var k := _key_of(path)
		if k == "":
			continue
		if full:
			live[k] = true
		var run: Variant = path.run
		var n := int(run.count())
		# two belts with one key: only the one with more rows (the guest has one)
		if counts.has(k):
			if n <= counts[k]:
				continue
			rows_out = rows_out.filter(func(e: Dictionary) -> bool: return e["k"] != k)
			_sent.erase(k)
		counts[k] = n
		if n == 0:
			# an empty belt: nothing to build; say so once when it empties, and in a full word
			if pid == 0:
				var was_empty: bool = _sent.get(k) is String
				_sent[k] = _EMPTY
				if was_empty:
					continue
			else:
				continue
			var ent := {"k": k, "r": []}
			# never a null "ph": _beltw and the guest read it into a typed Array, and in the
			# game's release build that null crashed the whole game (signal 11)
			var eph: Variant = _ph_of(path, run)
			if eph != null:
				ent["ph"] = eph
			rows_out.append(ent)
			continue
		var tr := Time.get_ticks_usec()
		var rows: Array = []
		var lead := _step_lead(path)
		var moving := false
		var f0 := int(run.first())
		for i in range(f0, f0 + n):
			var row: Dictionary = run.record(i)
			row["gap"] = float(run.gap_of(i))
			# where it is drawn now, not where the belt's last step (up to 66 ms ago) left it
			var v := float(row.get("speed", 0.0))
			if v > 0.0:
				moving = true
				row["s"] = float(row.get("s", 0.0)) + v * lead
			row.erase("xform")
			if not (row.get("state") is Dictionary):
				row["state"] = {}
			rows.append(row)
		t_rows += Time.get_ticks_usec() - tr
		var entry := {"k": k, "r": rows}
		# sent with the rows every time: a stale stagger is worse than none
		var ph: Variant = _ph_of(path, run)
		if ph != null:
			entry["ph"] = ph
		if pid == 0:
			if moving:
				# moving rows are never the same as last time: no bytes to compare
				_sent[k] = null
			else:
				var enc := var_to_bytes([rows, ph[0] if ph != null else 0, ph[1] if ph != null else 0])
				var prev: Variant = _sent.get(k)
				var same: bool = prev is PackedByteArray and prev == enc
				_sent[k] = enc
				if same and not full:
					continue
		rows_out.append(entry)
	mp.perf("belts.rows", t_rows)
	var tp := Time.get_ticks_usec()
	var data := {"b": rows_out, "full": full, "f": mp.belt_tick(), "pk": _picks_now(),
		"ms": Time.get_ticks_msec()}
	for e in rows_out:
		_beltw(String(e["k"]), e, 0, null)
	if full and pid == 0:
		_since = 0.0
		for k in _sent.keys():
			if not live.has(k):
				_sent.erase(k)
		if _box.size() > live.size() * 2 + 64:
			_box.clear()
	if rows_out.is_empty() and not full:
		mp.perf("belts.scan", tp - t0 - t_rows)
		return
	var p: Array = mp.pack(data)
	if pid > 0:
		mp._rx_belts.rpc_id(pid, p[0], p[1])
	elif not to.is_empty():
		for id in to:
			mp._rx_belts.rpc_id(id, p[0], p[1])
	else:
		mp._rx_belts.rpc(p[0], p[1])
	mp.perf("belts.scan", tp - t0 - t_rows)
	mp.perf("belts.pack", Time.get_ticks_usec() - tp)


# the step phase of the belt's line: [_stagger, stride, _seen_tick, _owed, stepped_tick] (see _phase)
func _ph_of(path: Node, run: Variant) -> Variant:
	if mp.belt_steps_by_frame():
		return null
	var ln: Variant = path.get("line")
	if ln is Object and "_stagger" in ln:
		return [int(ln.get("_stagger")), int(run.stride_ticks), int(ln.get("_seen_tick")), float(ln.get("_owed")), int(run.stepped_tick)]
	return null


# Host: [feeder key, head row's seq, route key] per splitter. A splitter points its feeder
# at the route it picked (feeder.downstream = route(side)) before the head gets there, and
# the core hands the head over that seam: so the route is known ahead, and the guest can
# point its own feeder there before its head row reaches the mouth (no wait there).
func _picks_now() -> Array:
	var out: Array = []
	for sp in _splitters():
		var f: Variant = sp.call("feeder")
		if not (f is Node) or not is_instance_valid(f) or int(f.run.count()) == 0:
			continue
		var d: Variant = f.get("downstream")
		if not is_instance_valid(d) or not (sp.call("routes") as Array).has(d):
			continue
		var fk := _key_of(f)
		var dk := _key_of(d)
		if fk != "" and dk != "":
			out.append([fk, int(f.run.seq_of(int(f.run.first()))), dk])
	return out


func _splitters() -> Array:
	var b: Variant = world.get("builds") if is_instance_valid(world) else null
	var sps: Variant = b.get("splitters") if is_instance_valid(b) else null
	if not (sps is Array):
		return []
	return sps.filter(func(sp: Variant) -> bool:
		return is_instance_valid(sp) and sp.has_method("feeder") and sp.has_method("routes"))


func _player_spots() -> Array:
	var ws: Node = mp.world_sync
	var out: Array = ws.watcher_spots() if is_instance_valid(ws) else []
	var me: Variant = _me_at()
	if me != null:
		out.append(me)
	return out


# where our own player is; null: nowhere
func _me_at() -> Variant:
	var me: Variant = world.get("player") if is_instance_valid(world) else null
	return (me as Node3D).global_position if is_instance_valid(me) else null


static func _line_box(line: Variant, grow: float) -> AABB:
	var box := AABB(line[0], Vector3.ZERO)
	for p in line:
		box = box.expand(p)
	return box.grow(grow)


const APPLY_NOW_M := 25.0   # guest: belt words this close to a player are applied at once

func _near(path: Node, spots: Array, reach := NEAR_M) -> bool:
	if spots.is_empty():
		return true
	var line: Variant = path.get("_line")
	if line == null or line.size() < 2:
		return true
	var id := path.get_instance_id()
	var c: Variant = _box.get(id)
	var box: AABB
	if c is Array and int(c[0]) == line.size():
		box = c[1]
	else:
		box = _line_box(line, NEAR_M)
		_box[id] = [line.size(), box]
	if reach != NEAR_M:
		box = box.grow(reach - NEAR_M)
	for at in spots:
		if box.has_point(at):
			return true
	return false


# _near(path, [at], ST_PICK_M) with the belt's box kept 2 s (a word asks it of every belt)
var _pick_box := {}   # path instance id -> [msec, box grown by ST_PICK_M] (null box: no line, always near)

func _near_pick(path: Node, at: Vector3) -> bool:
	var id := path.get_instance_id()
	var c: Variant = _pick_box.get(id)
	var now := Time.get_ticks_msec()
	if not (c is Array) or now - int(c[0]) > 2000:
		var line: Variant = path.get("_line")
		c = [now, _line_box(line, ST_PICK_M) if line != null and line.size() >= 2 else null]
		_pick_box[id] = c
		if _pick_box.size() > 20000:
			_pick_box.clear()
	return c[1] == null or (c[1] as AABB).has_point(at)


# ------------------------------------------------------------------ guest

func on_belts(packed: PackedByteArray, raw_size: int) -> void:
	_pending.append([packed, raw_size])
	if _sw_quiet:
		_sw_quiet_rx()


func _unpack(packed: PackedByteArray, raw_size: int) -> void:
	var t_dec := Time.get_ticks_usec()
	var data: Variant = mp.unpack(packed, raw_size)
	mp.perf("belts.decode", Time.get_ticks_usec() - t_dec)
	if not (data is Dictionary):
		return
	if (data as Dictionary).has("f"):
		_note_frames(int(data["f"]))
	var lag := 0
	if (data as Dictionary).has("ms"):
		var raw := float(Time.get_ticks_msec() - int(data["ms"]))
		if raw < _lag_base:
			_lag_base = raw
		else:
			_lag_base += (raw - _lag_base) * 0.002   # the way got slower: follow it slowly
		lag = roundi(raw - _lag_base)
	var t_pk := Time.get_ticks_msec()
	for pk in (data as Dictionary).get("pk", []):
		if pk is Array and (pk as Array).size() == 3:
			_picks[String(pk[0])] = [int(pk[1]), String(pk[2]), t_pk]
	if _map_due():
		_map_paths()
	_recheck_outlets()
	_guest_spots = _player_spots()
	var listed := {}
	var t_loop := Time.get_ticks_usec()
	var t_w := 0
	for e in (data as Dictionary).get("b", []):
		if not (e is Dictionary):
			continue
		var k := String(e.get("k", ""))
		listed[k] = true
		var tw := Time.get_ticks_usec()
		_beltw(k, e, lag, _paths.get(k))
		t_w += Time.get_ticks_usec() - tw
		var hs := {}
		for r in e.get("r", []):
			if r is Dictionary:
				hs[int(r.get("seq", -1))] = float(r.get("s", 0.0))
		_word_seqs[k] = hs
		var t_now := Time.get_ticks_msec()
		if _word_at.has(k):
			_word_gap[k] = clampi(t_now - int(_word_at[k]), 100, 4000)
		_word_at[k] = t_now
		if not _queue.has(k):
			_order.append(k)
		_queue[k] = e
	mp.perf("belts.beltw", t_w)
	mp.perf("belts.words", Time.get_ticks_usec() - t_loop - t_w)
	# Belts within APPLY_NOW_M of a player go all in this frame: spread over frames, a ride the host had
	# just passed from one belt to the next was briefly on both or on neither. The others follow over the
	# next frames within APPLY_BUDGET_US (the regular _drain() in _process).
	var td := Time.get_ticks_usec()
	var later: Array = []
	if not _guest_spots.is_empty():
		var now_keys: Array = []
		for k in _order:
			var p: Variant = _paths.get(k)
			if is_instance_valid(p) and (p as Node).is_inside_tree() \
			and not _near(p, _guest_spots, APPLY_NOW_M):
				later.append(k)
			else:
				now_keys.append(k)
		_order = now_keys
	_drain(true)
	_order.append_array(later)
	mp.perf("belts.apply", Time.get_ticks_usec() - td)
	if bool((data as Dictionary).get("full", false)):
		full_seen += 1
		# a belt the host has nothing on has nothing here either
		for k in _paths:
			if listed.has(k):
				continue
			var path: Variant = _paths[k]
			if is_instance_valid(path) and int(path.run.count()) > 0:
				if not _queue.has(k):
					_order.append(k)
				_queue[k] = {"r": []}
				_word_seqs[k] = {}


# Belts that meet: the core hands a row over a joint itself (run.link) and keeps its seq, on both sides. So
# a row the host shows on a belt may be one our core already moved there, or is about to. Joints are found
# by the scene (path.downstream) and by where belts start and end.
var _up := {}      # belt key -> keys of belts that hand onto it
var _down := {}    # belt key -> keys of belts it hands onto (all branches)
var _sib := {}     # belt key -> other branches of the same fork

func _map_paths() -> void:
	var tm := Time.get_ticks_usec()
	var stepped := _paths_n != -1 and not _paths.is_empty() and _map_paths_step()
	if not stepped:
		_map_paths_inner()
	if not stepped or _sw_map_touch.size() > 4000:
		_sw_map_full = true
		_sw_map_touch.clear()
		_sw_map_gone.clear()
	_live_sum = _live_sum_now()
	_live_sum_at = Time.get_ticks_msec()
	mp.perf("belts.map", Time.get_ticks_usec() - tm)


const MAP_STEP_MAX := 48  # more belts came and went than this: every belt mapped again
var _sw_map_full := true  # _sw_map has to take over every belt, else only these keys
var _sw_map_touch := {}
var _sw_map_gone := {}
var _in_map := {}    # belt instance id -> its key when it was mapped (also a belt that lost a doubled key)
var _map_dups := false   # the last whole map met two belts with one key: maps stay whole
var _by_start := {}  # first point as text -> belt keys starting there
var _by_end := {}    # last point as text -> belt keys ending there
var _key_info := {}  # belt key -> its _map_key entry
var _key_dn := {}    # belt key -> _next_id when it was linked
var _live_sum := 0   # the live belts' ids added up: a remove and an add in one frame keep the count
var _live_sum_at := 0


func _live_sum_now() -> int:
	var s := 0
	for item in BeltPath._live:
		if is_instance_valid(item):
			s += item.get_instance_id() & 0xFFFFFFF
			var line: Variant = item.get("_line")
			if line != null and not line.is_empty():
				s += (hash(line[0]) >> 4) + (hash(line[line.size() - 1]) >> 5)   # a belt turned round or cut short is the same node
	return s


# belts to map: their number changed, or (looked at once a second) not the same belts any more
func _map_due() -> bool:
	if BeltPath._live.size() != _paths_n:
		return true
	var now := Time.get_ticks_msec()
	if now - _live_sum_at < 1000:
		return false
	_live_sum_at = now
	return _live_sum_now() != _live_sum


func _list_add(d: Dictionary, at: String, k: String) -> void:
	if not d.has(at):
		d[at] = [k]
	elif not d[at].has(k):
		d[at].append(k)


func _list_drop(d: Dictionary, at: String, k: String) -> void:
	if d.has(at):
		d[at].erase(k)
		if d[at].is_empty():
			d.erase(at)


func _mark(touch: Dictionary, keys: Array) -> void:
	for k in keys:
		touch[k] = true


func _mark_forks(touch: Dictionary) -> void:
	for fk in _fork_routes:
		touch[fk] = true
		_mark(touch, _fork_routes[fk])


var _mk := {}        # belt instance id -> [first point, last point, key, first as text, last as text]
var _hold_sig := {}  # belt key -> what its holds were set from


# a belt's _mk entry, made again when its line moved; [] without a line
func _map_key(item: Node) -> Array:
	var line: Variant = item.get("_line")
	if line == null or line.size() < 2:
		return []
	var p0: Variant = line[0]
	var p1: Variant = line[line.size() - 1]
	var e: Array = _mk.get(item.get_instance_id(), [])
	if not e.is_empty() and e[0] == p0 and e[1] == p1:
		return e
	var out := [p0, p1, _key(p0, p1), str(p0), str(p1)]
	_mk[item.get_instance_id()] = out
	return out


# instance id of the belt the game linked this one on to (0: none)
func _next_id(item: Node) -> int:
	var dn: Variant = item.get("downstream")
	return dn.get_instance_id() if is_instance_valid(dn) else 0


# one belt's next belts, the ones before (in their lists) and its fork siblings, from the tables
func _relink(k: String) -> void:
	var item: Node = _paths[k]
	var e: Array = _key_info[k]
	for d in _down.get(k, []):
		_list_drop(_up, d, k)
	var down: Array = _by_start.get(e[4], []).filter(func(x): return x != k)
	_key_dn[k] = _next_id(item)
	if _key_dn[k] != 0:
		var de := _map_key(item.get("downstream"))
		if not de.is_empty() and not down.has(de[2]):
			down.append(de[2])
	_down[k] = down
	for d in down:
		_list_add(_up, d, k)
	_sib[k] = _by_start.get(e[3], []).filter(func(x): return x != k)


# Only the belts that came, went or were linked again, and their neighbours. False: the whole map
# has to decide (too many, or two belts with one key).
func _map_paths_step() -> bool:
	if _map_dups:
		return false
	var live := {}
	var added: Array = []
	var gone_ids := {}
	var touch := {}
	for item in BeltPath._live:
		if not is_instance_valid(item) or not item.is_inside_tree():
			continue
		var id: int = item.get_instance_id()
		live[id] = true
		# (not _mk: a belt is in there too once it was another belt's downstream)
		if not _in_map.has(id):
			added.append(item)
			continue
		var was: String = _in_map[id]
		var e := _map_key(item)
		if e.is_empty() or e[2] != was:
			gone_ids[id] = true   # its line moved: as gone and new
			added.append(item)
		elif _key_dn.get(was, 0) != _next_id(item):
			touch[was] = true
	for id in _in_map:
		if not live.has(id):
			gone_ids[id] = true
	if added.size() + gone_ids.size() > MAP_STEP_MAX:
		return false
	_mark_forks(touch)
	var removed := {}
	for id in gone_ids:
		var k: String = _in_map[id]
		_in_map.erase(id)
		_mk.erase(id)
		if not _paths.has(k):
			continue
		var p: Variant = _paths[k]
		if is_instance_valid(p) and p.get_instance_id() != id:
			continue   # the key is another belt's
		var e: Array = _key_info[k]
		removed[k] = true
		_paths.erase(k)
		_list_drop(_by_start, e[3], k)
		_list_drop(_by_end, e[4], k)
		_mark(touch, _by_start.get(e[3], []))
		_mark(touch, _by_end.get(e[3], []))
		_mark(touch, _up.get(k, []))
		for d in _down.get(k, []):
			touch[d] = true
			_list_drop(_up, d, k)
		for table_of in [_down, _up, _sib, _hold_sig, _key_info, _key_dn]:
			table_of.erase(k)
	for item in added:
		var e := _map_key(item)
		if e.is_empty():
			continue
		var k: String = e[2]
		var have: Variant = _paths.get(k)
		if is_instance_valid(have) and have != item:
			return false
		_paths[k] = item
		_in_map[item.get_instance_id()] = k
		_key_info[k] = e
		_list_add(_by_start, e[3], k)
		_list_add(_by_end, e[4], k)
		_mark(touch, _by_start[e[3]])
		_mark(touch, _by_end.get(e[3], []))
		_mark(touch, _by_start.get(e[4], []))
	for k in touch.keys():
		if _paths.has(k):
			_relink(k)
		else:
			touch.erase(k)
	_map_forks()
	_mark_forks(touch)
	_line_cache.clear()
	_paths_n = BeltPath._live.size()
	for k in touch:
		_hold_one(k)
	if not _sw_map_full:
		_sw_map_touch.merge(touch)
		_sw_map_gone.merge(removed)
	return true


func _map_paths_inner() -> void:
	# a reset (replay on / off, a new world) sets every belt's holds again
	if _paths_n == -1:
		_hold_sig.clear()
	_paths_n = BeltPath._live.size()
	_paths.clear()
	_line_cache.clear()
	_up.clear()
	_down.clear()
	_sib.clear()
	_key_dn.clear()
	_in_map.clear()
	_by_start.clear()
	_by_end.clear()
	_key_info.clear()
	_map_dups = false
	var mk_now := {}
	for item in BeltPath._live:
		if not is_instance_valid(item) or not item.is_inside_tree():
			continue
		var e := _map_key(item)
		if e.is_empty():
			continue
		var k: String = e[2]
		mk_now[item.get_instance_id()] = e
		_in_map[item.get_instance_id()] = k
		if _paths.has(k) and _paths[k] != item:
			# two belts with one key: the later one is mapped, the other leaves the tables
			_map_dups = true
			_list_drop(_by_start, _key_info[k][3], k)
			_list_drop(_by_end, _key_info[k][4], k)
		_paths[k] = item
		_key_info[k] = e
		_list_add(_by_start, e[3], k)
		_list_add(_by_end, e[4], k)
	_mk = mk_now   # belts that are gone drop out
	for k in _paths:
		_relink(k)
	_map_forks()
	for k in _paths:
		_hold_one(k)
	for k in _hold_sig.keys():
		if not _paths.has(k):
			_hold_sig.erase(k)


# one belt's holds, set again only when its next belts, downstream or fork changed since
func _hold_one(k: String) -> void:
	var item: Node = _paths[k]
	var down: Array = _down.get(k, [])
	var next_id := _next_id(item)
	var sig := [down.duplicate(), next_id, _fork_routes.has(k), item.get_instance_id()]
	if _hold_sig.get(k) == sig:
		return
	_hold_sig[k] = sig
	if item.get_meta("np_fork_held", false) and not _fork_routes.has(k):   # its splitter is gone
		item.remove_meta("np_fork_held")
		item.run.set_end_held(false)
		if item.has_method("_sync_run_links"):
			item.call("_sync_run_links")
	# An end with no belt after it leads into a machine, and ours are frozen: what reaches it waits
	# for the host's next word. Joints and forks are the game's own (_sync_run_links).
	if next_id == 0 and down.is_empty():
		if not item.get_meta("np_held", false):
			item.run.set_end_held(true)
			item.set_meta("np_held", true)
	elif item.get_meta("np_held", false):
		item.remove_meta("np_held")
		item.run.set_end_held(false)
	# a splitter's feeder: rows wait at the mouth until the host names their route
	if _fork_routes.has(k) and not item.get_meta("np_fork_held", false):
		item.run.set_end_held(true)
		item.set_meta("np_fork_held", true)
	if item.has_signal("caught_record") and not item.caught_record.is_connected(_on_caught):
		item.caught_record.connect(_on_caught.bind(item))
	# a ride over an open end falls on the host too and reaches us as an item: not a second one here
	if item.has_method("_on_run_fell_off") and item.run.has_signal("fell_off") \
	and item.run.fell_off.is_connected(item._on_run_fell_off):
		item.run.fell_off.disconnect(item._on_run_fell_off)
	_hold_outlet(item)


# A belt that cannot pass its rows on as rows (no belt after it, or one that only takes bodies: a machine's
# mouth, the hay stairs) turns the row at its end into an item (_after_flush -> _materialize_head). On a
# guest the machine is frozen and the host's item comes over anyway: ours would be one more, made from
# nothing. The belt's own outlet hold is what _after_flush leaves alone; our row waits at the end until the
# host's word takes it away.
var _outlets := {}   # belt instance id (its key changes when it is turned round) -> its own _outlet_held before we held it

func _hold_outlet(item: Node) -> void:
	var k := item.get_instance_id()
	if not item.has_method("set_outlet_held"):
		return
	var passes := bool(item.call("_seam_carries_records")) if item.has_method("_seam_carries_records") else false
	# a door after the joint can refuse a kind (a full machine's door, a filter): the game then turns that
	# row into an item at this end too
	if passes and not _door_after(item):
		if _outlets.has(k):
			item.call("set_outlet_held", bool(_outlets[k]))
			_outlets.erase(k)
		return
	if not _outlets.has(k):
		_outlets[k] = bool(item.get("_outlet_held"))
	if not bool(item.get("_outlet_held")):
		item.call("set_outlet_held", true)
		outlet_held_set += 1


# Guest: a belt laid or turned round this moment gets that at once. Our next look at the yard is up to two seconds away, and what our
# game has left on a belt that was cut would fall off its end here as well.
var _held_new := {}   # belt instance id -> [where it started then, the belt after it]

# (each piece of a big group that goes says so: after the first few of a frame once more at its end)
const HOLDS_A_FRAME := 3
var _holds := 0
var _holds_at := -1

func hold_new() -> void:
	var frame := Engine.get_process_frames()
	if frame != _holds_at:
		_holds_at = frame
		_holds = 0
	_holds += 1
	if _holds == HOLDS_A_FRAME + 1:
		_hold_late.call_deferred()
	elif _holds <= HOLDS_A_FRAME:
		_hold_new_now()


func _hold_late() -> void:
	_holds = 0   # a frame can still have some to come
	if mp.world_sync != null and mp.world_sync.belts_sync == self:
		_hold_new_now()


func _hold_new_now() -> void:
	var seen := {}
	for p in BeltPath._live:
		if is_instance_valid(p):
			var id: int = p.get_instance_id()
			seen[id] = [p._point_at(0.0), _next_id(p)]
			if not _held_new.has(id) or _held_new[id][1] != seen[id][1] or not seen[id][0].is_equal_approx(_held_new[id][0]):
				_hold_outlet(p)
	_held_new = seen


func _door_after(item: Node) -> bool:
	var down: Variant = item.get("downstream")
	if not (down is Node) or not is_instance_valid(down):
		return false
	var door: Variant = (down as Node).get("_door_kind")
	return door is Callable and (door as Callable).is_valid()


var outlet_held_set := 0   # counter: outlets held (again) on this side
var _outlet_t := 0
var _outlet_keys: Array = []   # the round's belt keys, OUTLET_STEP of them looked at per frame
var _outlet_i := 0
const OUTLET_STEP := 48        # all belts of a big yard in one frame are a hitch

# a machine can set its belt's hold again (its own setup, the yard's feeder bookkeeping)
func _recheck_outlets() -> void:
	if _outlet_i >= _outlet_keys.size():
		var now := Time.get_ticks_msec()
		if now - _outlet_t < 2000:
			return
		_outlet_t = now
		_outlet_keys = _paths.keys()
		_outlet_i = 0
	# every belt, not only the ones held so far: a machine sets or clears the door after its belt
	var end := mini(_outlet_i + OUTLET_STEP, _outlet_keys.size())
	for j in range(_outlet_i, end):
		var item: Variant = _paths.get(_outlet_keys[j])
		if is_instance_valid(item) and (item as Node).is_inside_tree():
			_hold_outlet(item as Node)
	_outlet_i = end


var _ts_joint := 0  # usec this frame inside _restore's long way, by part (perf list)
var _ts_keep := 0
var _ts_rename := 0
var _ts_change := 0

func _drain(all := false) -> void:
	if _order.is_empty():
		return
	var t_phase := 0
	var t_fast := 0
	var t_slow := 0
	_ts_joint = 0
	_ts_keep = 0
	_ts_rename = 0
	_ts_change = 0
	var t0 := Time.get_ticks_usec()
	var n := 0
	while n < _order.size() and (all or Time.get_ticks_usec() - t0 < APPLY_BUDGET_US):
		var k: String = _order[n]
		n += 1
		var e: Variant = _queue.get(k)
		_queue.erase(k)
		if not (e is Dictionary):
			continue
		var path: Variant = _paths.get(k)
		if not is_instance_valid(path) or not path.is_inside_tree():
			if _map_due():
				_map_paths()
			path = _paths.get(k)
			if not is_instance_valid(path) or not path.is_inside_tree():
				continue
		var tq := Time.get_ticks_usec()
		var synced := _phase(path, e.get("ph"))
		var tr := Time.get_ticks_usec()
		var fw := fast_words
		_restore(path, e.get("r", []), synced)
		var te := Time.get_ticks_usec()
		t_phase += tr - tq
		if fast_words != fw:
			t_fast += te - tr
		else:
			t_slow += te - tr
		applied += 1
	_order = _order.slice(n)
	mp.perf("belts.phase", t_phase)
	mp.perf("belts.fast", t_fast)
	mp.perf("belts.slow", t_slow)
	mp.perf("belts.s_joint", _ts_joint)
	mp.perf("belts.s_keep", _ts_keep)
	mp.perf("belts.s_rename", _ts_rename)
	mp.perf("belts.s_change", _ts_change)


# A belt line steps on the frames where (now + _stagger) % stride wraps, now being the physics frame. Host
# and guest count frames from their own start, so the host's stagger is moved by the frame offset between
# the two: the smallest (our frame - host frame) seen on arrival, less the one-way trip. With the same phase
# and stride both step at the same moment by the same dt, and moving rows need no nudge. stride can't be
# forced (run.stride_ticks is only a report), so a belt whose stride differs from the host's keeps the nudge.
var _frame_off := 0
var _frame_off_set := false
var _line_phase := {}   # line instance id -> the stagger set this message
var phased := 0         # counters
var phase_set := 0
var stride_miss := 0
var phase_clash := 0

func _note_frames(host_frame: int) -> void:
	var off: int = mp.belt_tick() - host_frame
	if not _frame_off_set or off < _frame_off:
		_frame_off = off
		_frame_off_set = true
	elif off > _frame_off + 2:
		_frame_off += 1  # the way got slower: follow it slowly
	_line_phase.clear()


func _phase(path: Node, ph: Variant) -> bool:
	if not (ph is Array) or (ph as Array).size() < 4 or not _frame_off_set or mp.belt_steps_by_frame():
		return false
	var ln: Variant = path.get("line")
	if not (ln is Object) or not ("_stagger" in ln):
		return false
	var stride := int(ph[1])
	if stride <= 0 or int(path.run.stride_ticks) != stride:
		stride_miss += 1
		return false
	var trip := roundi(float(mp.pings.get(multiplayer.get_unique_id(), 0)) / 2.0 / (1000.0 / Engine.physics_ticks_per_second))
	var d := _frame_off - trip
	var want := posmod(int(ph[0]) - d, stride)
	var id: int = (ln as Object).get_instance_id()
	if _line_phase.has(id) and int(_line_phase[id]) != want:
		phase_clash += 1   # two host lines on one of ours: the first one this message wins
		return false
	_line_phase[id] = want
	if not (ln as Object).has_meta("np_phased"):
		# first word for this line: start the counters together (not _stepped_frame,
		# a frame guard on another counter: the host's value could stop ours stepping)
		(ln as Object).set_meta("np_phased", true)
		ln.set("_seen_tick", int(ph[2]) + d)
		ln.set("_owed", float(ph[3]))
	if int(ln.get("_stagger")) != want:
		ln.set("_stagger", want)
		phase_set += 1
	phased += 1
	return true


# Reconcile, don't rebuild: our rows stay. Identity is an alias map per belt, host seq -> our seq: a host
# row we know is matched; a new host seq takes a row of ours of the same kind and speed near its place (the
# host renews a seq at a joint or a rebase); only when nothing matches is it boarded with board_record. A
# matched row more than NUDGE_M from the host's place is taken off and boarded again there (the nudge). All
# take-offs come before the boards, highest index first. Rows are indexed from run.first(), not 0.
const NUDGE_M := 0.35
# Phase-synced moving rows: nudged only this far off. Not "never": rows our ends or frozen machines held
# would stay metres off.
const FAR_M := 1.0
# A belt further than NEAR_M from every player here only gets the full word every 2 s and drifts that far in
# between: its rows are only put right when further off than this, nobody can see them.
const IDLE_NUDGE_M := 2.5
var _guest_spots: Array = []   # guest: where the players are, taken once per message
# A row the host renamed is found by kind and speed near its place. A moving row jumps a whole step at a
# time, so it gets a window that grows with the step, at least ALIAS_RUN_M; parked rows: ALIAS_M.
const ALIAS_M := 0.05
const ALIAS_RUN_M := 0.6
const ALIAS_STEPS := 4.0
var _alias := {}   # belt key -> {host seq: our seq}
var aliased := 0   # counters
var boarded := 0
var removed := 0
var nudged := 0

const SEAM_GRACE_MS := 600
var _word_seqs := {}    # belt key -> {host seq: s} in the host's latest word
var _pend_since := {}   # belt key -> {host seq: msec} waiting for our own hand-over
var _keep_since := {}   # belt key -> {our seq: msec} kept while the host has it next door
# ------------------------------------------------------------------ forks (splitters)
#
# A splitter picks a route per row and points its feeder at it (feeder.downstream = route(side)); the core
# then hands the row over that seam itself. On a guest the splitter is frozen, so every row would go down one
# route. So our feeder's end is held and its head row waits at the mouth until a route's word from the host
# carries its seq: the feeder is pointed there and let go, and when the row is across (caught_record on the
# route) the end is held again. Not named within FORK_WORDS of the fork's words (a word lost, a far fork), the
# head goes down the route the feeder points at. A row already on the wrong route is moved across (our row,
# its seq kept).
const FORK_MOUTH_M := 0.35   # a row this close to the feeder's end waits at the mouth
const FORK_WORDS := 2.0      # not named within this many of the fork's words: fallback
const FORK_LET_GO_MS := 1000  # let go and nothing came over: hold again (a picked head is let go up to PICK_AHEAD_S early)
var _fork_routes := {}  # feeder key -> [route keys]
var _fork_of := {}      # route key -> feeder key
var _fork_head := {}    # feeder key -> [our seq at the mouth, msec it got there]
var _fork_open := {}    # feeder key -> [our seq let go, msec]
var _picks := {}        # feeder key -> [host seq of its head, route key, msec]: the host's pick
const PICK_AHEAD_S := 0.5   # a picked head this close (in time) to the mouth is let go now
const PICK_OLD_MS := 2500
const MOVE_AGAIN_MS := 1000
var _moved_at := {}     # our seq -> msec it was last moved across routes
var fork_picked := 0    # counters
var fork_steered := 0
var fork_wrong_moved := 0
var fork_fallback := 0
var fork_rehold := 0
var fork_stuck := 0

func _map_forks() -> void:
	_fork_routes.clear()
	_fork_of.clear()
	_moved_at.clear()
	for sp in _splitters():
		var f: Variant = sp.call("feeder")
		if not (f is Node) or not is_instance_valid(f):
			continue
		var fk := _key_of(f)
		if fk == "" or not _paths.has(fk):
			continue
		var rks: Array = []
		for r in sp.call("routes"):
			if r is Node and is_instance_valid(r):
				var rk := _key_of(r)
				if rk != "" and _paths.has(rk) and rk != fk:
					rks.append(rk)
		if rks.size() < 2:
			continue
		_fork_routes[fk] = rks
		for rk in rks:
			_fork_of[rk] = fk
			if not (_down[fk] as Array).has(rk):
				_down[fk].append(rk)
			if not _up.has(rk):
				_up[rk] = []
			if not (_up[rk] as Array).has(fk):
				_up[rk].append(fk)
			for rk2 in rks:
				if rk2 != rk and not (_sib[rk] as Array).has(rk2):
					_sib[rk].append(rk2)


func _fork_gap(fk: String) -> int:
	var g := int(_word_gap.get(fk, 0))
	for rk in _fork_routes.get(fk, []):
		g = maxi(g, int(_word_gap.get(rk, 0)))
	return maxi(g, int(TICK * 1000.0))


# Let the head go down route rk: point the feeder there and open its end.
func _fork_let_go(fk: String, rk: String, y: int) -> void:
	var f: Variant = _paths.get(fk)
	var r: Variant = _paths.get(rk)
	if f == null or r == null or not is_instance_valid(f) or not is_instance_valid(r):
		return
	if f.get("downstream") != r:
		f.downstream = r
	# what the splitter does for its open side (_apply_catching): only that route catches;
	# frozen, it left the last one catching and the core would not hand a row to the other
	for rk2 in _fork_routes.get(fk, []):
		var r2: Variant = _paths.get(rk2)
		if is_instance_valid(r2) and r2.has_method("set_catching"):
			r2.set_catching(rk2 == rk)
	f.run.set_end_held(false)
	if f.has_method("set_outlet_held"):
		f.call("set_outlet_held", false)   # a compact splitter shuts this too
	f.run.wake()
	_fork_open[fk] = [y, Time.get_ticks_msec()]
	_fork_head.erase(fk)


func _watch_forks() -> void:
	if _fork_routes.is_empty():
		return
	var now := Time.get_ticks_msec()
	for fk in _fork_routes:
		var f: Variant = _paths.get(fk)
		if not is_instance_valid(f):
			continue
		var run: Variant = f.run
		var op: Variant = _fork_open.get(fk)
		if op != null:
			if now - int(op[1]) < FORK_LET_GO_MS:
				continue   # let go, waiting for it to come over
			_fork_open.erase(fk)
			fork_stuck += 1
		if not bool(run.end_held):
			run.set_end_held(true)
			fork_rehold += 1
		if int(run.count()) == 0:
			_fork_head.erase(fk)
			continue
		var h := int(run.first())   # rows are kept front first
		var y := int(run.seq_of(h))
		# the host's pick for this very row (by seq, through our alias): let it go now
		var pk: Variant = _picks.get(fk)
		if pk != null and now - int(pk[2]) < PICK_OLD_MS and (_fork_routes[fk] as Array).has(String(pk[1])):
			var hx := _host_seq(fk, y)
			var lead := absf(float(run.speed_of(h))) * PICK_AHEAD_S
			if int(pk[0]) == hx and float(run.s_of(h)) >= _run_len(run) - maxf(FORK_MOUTH_M, lead):
				fork_picked += 1
				_fork_let_go(fk, String(pk[1]), y)
				continue
		if float(run.s_of(h)) < _run_len(run) - FORK_MOUTH_M:
			_fork_head.erase(fk)
			continue
		var fh: Variant = _fork_head.get(fk)
		if fh == null or int(fh[0]) != y:
			_fork_head[fk] = [y, now]
			continue
		var named := _fork_named(fk, y)
		if named != "":
			fork_steered += 1
			_fork_let_go(fk, named, y)
			continue
		if now - int(fh[1]) > int(FORK_WORDS * _fork_gap(fk)):
			# not named in time: the route the feeder points at
			var rk: String = (_fork_routes[fk] as Array)[0]
			var d: Variant = f.get("downstream")
			if is_instance_valid(d) and (_fork_routes[fk] as Array).has(_key_of(d)):
				rk = _key_of(d)
			fork_fallback += 1
			_fork_let_go(fk, rk, y)


# The route the host sent our head row down, if a word shows it there or on the belt
# after (a short route on a far fork is often passed before its next word).
func _fork_named(fk: String, y: int) -> String:
	var hx := _host_seq(fk, y)
	for rk in _fork_routes[fk]:
		var ws: Dictionary = _word_seqs.get(rk, {})
		if ws.has(hx):
			return rk
		for dk in _down.get(rk, []):
			if (_word_seqs.get(dk, {}) as Dictionary).has(hx):
				return rk
	return ""


# A route's word carries host seq hx we don't have on it. Ours with that seq, at the head
# of the feeder's mouth: the route is named, let it go there. Already on the other route:
# moved across. Only a row we hold; true when it was one of those.
func _fork_pick(k: String, fk: String, hx: int, at: float, moves: Array, amap: Dictionary) -> bool:
	var f: Variant = _paths.get(fk)
	if is_instance_valid(f):
		var y := int((_alias.get(fk, {}) as Dictionary).get(hx, hx))
		var run: Variant = f.run
		if int(run.count()) > 0:
			var h := int(run.first())
			if int(run.seq_of(h)) == y and float(run.s_of(h)) > _run_len(run) - FORK_MOUTH_M:
				var op: Variant = _fork_open.get(fk)
				if op == null or int(op[0]) != y:
					_fork_let_go(fk, k, y)
					fork_steered += 1
				amap[hx] = y   # on its way over: matched when the core has handed it
				return true
		if _seq_s(run, y) >= 0.0:
			amap[hx] = y       # still behind the head: it waits its turn
			return true
	for sk in _sib.get(k, []):
		var sp: Variant = _paths.get(sk)
		if not is_instance_valid(sp):
			continue
		if (_word_seqs.get(sk, {}) as Dictionary).has(hx):
			continue   # the host lists it on that route too (a shared deck): not wrong there
		# that route's own pairing only (the feeder's can still pair our row with an older
		# host seq, and two routes then pulled the same row back and forth); and a row moved
		# across is left where it is for a while
		var y2 := int((_alias.get(sk, {}) as Dictionary).get(hx, hx))
		if Time.get_ticks_msec() - int(_moved_at.get(y2, -100000)) < MOVE_AGAIN_MS:
			continue
		if _seq_s(sp.run, y2) >= 0.0:
			_moved_at[y2] = Time.get_ticks_msec()
			moves.append([sp.run, y2, at, hx])
			amap[hx] = y2
			fork_wrong_moved += 1
			return true
	return false


# Our row `seq` off `from_run`, onto belt `to_key` at `at`, keeping its seq.
func _move_row(from_run: Variant, seq: int, to_key: String, at: float) -> bool:
	var to: Variant = _paths.get(to_key)
	if not is_instance_valid(to):
		return false
	for i in range(int(from_run.first()), int(from_run.first()) + int(from_run.count())):
		if int(from_run.seq_of(i)) == seq:
			var rec: Dictionary = from_run.record(i)
			rec.erase("xform")
			_rm_row(from_run, i)
			_board(to.run, rec, at, _run_len(to.run) if _run_len(to.run) > 0.0 else -1.0)
			from_run.wake()
			to.run.clock_live = true
			to.run.wake()
			return true
	return false


# Guest: our core handed a row over a seam onto `path`. If that belt already had a row with
# the same seq (we boarded the host's copy there when our hand-over came late), the one that
# just came over is the second body: it goes once the flush is done (not inside it).
var _dedup_due := {}
var dup_caught := 0     # counter

func _on_caught(seq: int, _kind: Variant, _strand: Variant, path: Node) -> void:
	if mp == null or mp.is_host:
		return
	if not _fork_of.is_empty():
		var fk: String = _fork_of.get(_key_of(path), "")
		var op: Variant = _fork_open.get(fk) if fk != "" else null
		if op != null and int(op[0]) == seq:
			_fork_open.erase(fk)
			_rehold.call_deferred(fk)
	if _dedup_due.is_empty():
		_dedup_seams.call_deferred()
	_dedup_due[path.get_instance_id()] = path


func _rehold(fk: String) -> void:
	mp.factory_join()
	var f: Variant = _paths.get(fk)
	if is_instance_valid(f) and not _fork_open.has(fk):
		f.run.set_end_held(true)


func _dedup_seams() -> void:
	mp.factory_join()
	var due := _dedup_due
	_dedup_due = {}
	for id in due:
		var path: Variant = due[id]
		if not is_instance_valid(path):
			continue
		var run: Variant = path.run
		var seen := {}
		var twice: Array = []
		for i in range(int(run.first()), int(run.first()) + int(run.count())):
			var q := int(run.seq_of(i))
			if seen.has(q):
				twice.append(i)
			seen[q] = true
		twice.reverse()
		for i in twice:
			_rm_row(run, i)
			dup_caught += 1


var fast_words := 0     # counter: belt words that matched as they were (see _restore)
var dup_rows := 0       # counter: a second row of ours with a seq already on the belt
var remove_short := 0   # counters: rows remove_at left on, rows a board added beyond one
var board_extra := 0
var crossed := 0        # counters
var waited := 0
var kept_seam := 0

const SEAM_M := 0.6
# A belt far from every player gets a word only with the full tick (~2 s), so a row handed over a seam there
# is always older than a flat grace when the next word comes, and has gone further than SEAM_M. The grace is
# the feeder belt's own word interval (a little over it), and off a far feeder the seam reaches further.
const SEAM_FAR_M := 1.5
# How far along the line a row of ours may be from the host's and still be the same row across belts: up to
# LINE_HOPS belts away (a short corner is passed within one word, and on ramps our rows ran a belt or two
# ahead), as far as a row goes in the time we allow, at least the seam.
const LINE_HOPS := 3
var _line_cache := {}   # belt key -> [[key, -1 before / +1 after, metres in between]]

func _line_near(k: String) -> Array:
	if _line_cache.has(k):
		return _line_cache[k]
	var out: Array = []
	for dir in [1, -1]:
		var seen := {k: true}
		var frontier: Array = [[k, 0.0]]
		for hop in LINE_HOPS:
			var nxt: Array = []
			for f in frontier:
				for d in (_down.get(f[0], []) if dir > 0 else _up.get(f[0], [])):
					if seen.has(d):
						continue
					seen[d] = true
					out.append([d, dir, f[1]])
					var dp: Variant = _paths.get(d)
					nxt.append([d, float(f[1]) + (_run_len(dp.run) if is_instance_valid(dp) else 0.0)])
			frontier = nxt
	_line_cache[k] = out
	return out


func _reach_m(k: String, nk: String, v: float, grace_ms: int) -> float:
	return maxf(maxf(_seam_m(k), _seam_m(nk)), v * float(grace_ms) / 1000.0)

var _word_at := {}    # belt key -> msec of its last word
var _word_gap := {}   # belt key -> msec between its last two words

func _grace_ms(feeder: String) -> int:
	return maxi(SEAM_GRACE_MS, int(float(_word_gap.get(feeder, 0)) * 1.25))


func _seam_m(feeder: String) -> float:
	return SEAM_FAR_M if int(_word_gap.get(feeder, 0)) > SEAM_GRACE_MS else SEAM_M


# Guest: rows our player took off a belt, by the host's number -> msec (see mp_props)
const TAKEN_MS := 1500
var _taken := {}

func note_taken(host_seq: int) -> void:
	if host_seq < 0:
		return
	var now := Time.get_ticks_msec()
	if _taken.size() > 32:
		for s in _taken.keys():
			if now - int(_taken[s]) >= TAKEN_MS:
				_taken.erase(s)
	_taken[host_seq] = now
	# not drawn any more from this frame on
	if replay_on and _sw_script and is_instance_valid(table):
		table.taken(host_seq)


# Guest: the host's number for a row of ours (rows can be renamed, see _alias).
func host_seq_for(path: Node, seq: int) -> int:
	if replay_on:
		# every row carries the host's number, but for what we threw on ourselves a moment ago
		var own: Variant = _sw_local.get(seq)
		var there: Variant = _sw_bd.get(int(own[0])) if own is Array else null
		return int(there[0]) if there is Array else seq
	return _host_seq(_key_of(path), seq)


func _host_seq(k: String, seq: int) -> int:
	var am: Dictionary = _alias.get(k, {})
	for hx in am:
		if int(am[hx]) == seq:
			return int(hx)
	return seq


func _seq_s(run: Variant, seq: int) -> float:
	for i in range(int(run.first()), int(run.first()) + int(run.count())):
		if int(run.seq_of(i)) == seq:
			return float(run.s_of(i))
	return -1.0


func _run_len(run: Variant) -> float:
	var l: Variant = run.get("_length")
	return float(l) if l != null else 0.0


func _restore(path: Node, rows: Array, synced := false) -> void:
	var run: Variant = path.run
	var k := _key_of(path)
	# the host's word is half a ping old by now: moving rides went on that far
	var late := clampf(float(mp.pings.get(multiplayer.get_unique_id(), 0)) / 2000.0, 0.0, 0.3)
	if synced:
		# the host sent where a row is drawn; our rows sit where our last step left them
		late -= _step_lead(path)
	var idle := not _guest_spots.is_empty() and not _near(path, _guest_spots)
	var mine: Array = []       # [seq, s, kind, speed, index]
	var by_seq := {}
	var dup_at: Array = []     # a second row of ours with a seq already on this belt
	for i in range(int(run.first()), int(run.first()) + int(run.count())):
		var row := [int(run.seq_of(i)), float(run.s_of(i)), int(run.kind_of(i)), float(run.speed_of(i)), i]
		if by_seq.has(row[0]):
			# two bodies of one row: our core handed it over a seam onto a belt where we
			# had boarded the host's copy. Matching by seq can't tell them apart, so the
			# second never went: the guest's extra rows. It goes now.
			dup_rows += 1
			dup_at.append(i)
			continue
		mine.append(row)
		by_seq[row[0]] = row
	var old: Dictionary = _alias.get(k, {})
	var amap := {}
	var used := {}
	var boards: Array = []     # [host row, s]
	var nudge_at: Array = []   # our indexes to take off before boarding again
	var step_s := float(maxi(int(run.stride_ticks), 1)) / float(Engine.physics_ticks_per_second)
	var rest: Array = []       # [host row, at] the host renamed or we lack
	# first every row we know by its seq (or its alias), so a rename can't take one of those
	var now_t := Time.get_ticks_msec()
	for h in rows:
		if not (h is Dictionary):
			continue
		var r: Dictionary = h
		var hs := int(r.get("seq", -1))
		# one our player just took off: the host's words still name it until it has taken
		# its own (one round trip), and boarding it again made it pop back for a moment
		if _taken.has(hs):
			if now_t - int(_taken[hs]) < TAKEN_MS:
				continue
			_taken.erase(hs)
		var v := float(r.get("speed", 0.0))
		var at := float(r.get("s", 0.0)) + (v * late if v > 0.0 else 0.0)
		var ls := int(old.get(hs, hs))
		if by_seq.has(ls) and not used.has(ls):
			used[ls] = true
			# on a phase-synced belt a moving row keeps in step by itself; only one our ends
			# or frozen machines held back (or let go) is put right, from FAR_M off
			var tol := FAR_M if synced and v > 0.0 else NUDGE_M
			if idle:
				tol = maxf(tol, IDLE_NUDGE_M)
			if absf(float(by_seq[ls][1]) - at) > tol or int(run.strands_of(int(by_seq[ls][4]))) != int(r.get("strands", run.strands_of(int(by_seq[ls][4])))):
				nudge_at.append(int(by_seq[ls][4]))
				boards.append([r, at])
			else:
				amap[hs] = ls
		else:
			rest.append([r, at])
	# The usual case: every host row matched one of ours in place, and we have no row the host lacks.
	# Everything below would find nothing to do and only cost time.
	if rest.is_empty() and nudge_at.is_empty() and dup_at.is_empty() and used.size() == mine.size():
		_pend_since[k] = {}
		_keep_since[k] = {}
		_alias[k] = amap
		fast_words += 1
		return
	var ts0 := Time.get_ticks_usec()
	# rows at a joint: the host's seq, through the alias of the belts
	# around, may name a row our core already handed onto this belt (alias it), or one it
	# still has on the belt before or already on the belt after (our step is a little
	# behind or ahead of the host's: wait for our own hand-over, don't board a second body).
	# A row on another branch of a fork is not waited for: it went the other way here.
	var near: Array = (_up.get(k, []) as Array) + (_down.get(k, []) as Array)
	var now := Time.get_ticks_msec()
	var pend_old: Dictionary = _pend_since.get(k, {})
	var pend := {}
	var rest2: Array = []
	var moves: Array = []      # [from run, our seq, at, host seq]: rows moved here, seq kept
	var fk_here: String = _fork_of.get(k, "")
	for e in rest:
		var hx := int((e[0] as Dictionary).get("seq", -1))
		var found := false
		if fk_here != "" and _fork_pick(k, fk_here, hx, float(e[1]), moves, amap):
			continue
		for nk in near + (_sib.get(k, []) as Array):
			var y := int((_alias.get(nk, {}) as Dictionary).get(hx, hx))
			if by_seq.has(y) and not used.has(y):
				amap[hx] = y
				used[y] = true
				crossed += 1
				found = true
				break
		if not found:
			var hv := absf(float((e[0] as Dictionary).get("speed", 0.0)))
			for ln in _line_near(k):
				var nk: String = ln[0]
				var np: Variant = _paths.get(nk)
				if not is_instance_valid(np):
					continue
				var y := int((_alias.get(nk, {}) as Dictionary).get(hx, hx))
				var ys := _seq_s(np.run, y)
				if ys < 0.0:
					continue
				# metres along the line between our row and the host's spot here
				var dist: float = (_run_len(np.run) - ys) + float(ln[2]) + float(e[1]) if int(ln[1]) < 0 \
						else ys + float(ln[2]) + (_run_len(run) - float(e[1]))
				var grace := maxi(_grace_ms(k), _grace_ms(nk))
				if dist <= _reach_m(k, nk, hv, grace):
					var since := int(pend_old.get(hx, now))
					if now - since < grace:
						pend[hx] = since
						amap[hx] = y
						waited += 1
						found = true
				break
		if not found:
			rest2.append(e)
	_pend_since[k] = pend
	var all_rest := rest
	rest = rest2
	var ts1 := Time.get_ticks_usec()
	_ts_joint += ts1 - ts0
	# and ours the host no longer has here but does on the belt before or after: the same
	# row a step off the host's at the joint. Kept for a short while, not dropped.
	var keep_old: Dictionary = _keep_since.get(k, {})
	var keep := {}
	var rev := {}
	for hx in old:
		rev[int(old[hx])] = int(hx)
	var my_len := _run_len(run)
	for row in mine:
		var y: int = row[0]
		if used.has(y):
			continue
		var hx := int(rev.get(y, y))
		var ys := float(row[1])
		# taken off by our player: a belt's last word can be older than the take, so it
		# would keep our copy for a moment (the item showed in the hand and on the belt)
		if _taken.has(hx) or _taken.has(y):
			continue
		# on a route: a row the host has on the other route stays (it is moved across)
		for nk in ((_sib.get(k, []) as Array) if fk_here != "" else []):
			var ws_s: Dictionary = _word_seqs.get(nk, {})
			if ws_s.has(hx) or ws_s.has(y):
				var since_s := int(keep_old.get(y, now))
				if now - since_s < _grace_ms(nk):
					keep[y] = since_s
					used[y] = true
					amap[hx] = y
					kept_seam += 1
				break
		if used.has(y):
			continue
		for ln in _line_near(k):
			var nk: String = ln[0]
			var ws: Dictionary = _word_seqs.get(nk, {})
			var hq := hx if ws.has(hx) else (y if ws.has(y) else -1)
			if hq < 0:
				continue
			var np: Variant = _paths.get(nk)
			if not is_instance_valid(np):
				break
			var hs_s := float(ws[hq])
			# metres along the line between our row here and the host's there
			var dist: float = ys + float(ln[2]) + (_run_len(np.run) - hs_s) if int(ln[1]) < 0 \
					else (my_len - ys) + float(ln[2]) + hs_s
			var grace := maxi(_grace_ms(k), _grace_ms(nk))
			if _fork_routes.has(k):
				grace = maxi(grace, int((FORK_WORDS + 0.5) * _fork_gap(k)))
			if dist <= _reach_m(k, nk, absf(float(row[3])), grace):
				var since := int(keep_old.get(y, now))
				if now - since < grace:
					keep[y] = since
					used[y] = true
					amap[hx] = y
					kept_seam += 1
			break
	_keep_since[k] = keep
	var ts2 := Time.get_ticks_usec()
	_ts_keep += ts2 - ts1
	# then the renamed ones, front to back, each on the nearest free row of ours of the same
	# kind and speed; a rename only re-points the alias, the row itself stays as it is
	rest.sort_custom(func(x, y): return float(x[1]) < float(y[1]))
	for e in rest:
		var r: Dictionary = e[0]
		var at: float = e[1]
		var v := float(r.get("speed", 0.0))
		var win := ALIAS_M
		if v > 0.0:
			win = maxf(ALIAS_RUN_M, v * (ALIAS_STEPS * step_s + absf(late)))
		var best: Variant = null
		var best_d := win
		for row in mine:
			if used.has(row[0]) or int(row[2]) != int(r.get("kind", -1)):
				continue
			if absf(float(row[3]) - v) > 0.0005 and v > 0.0 and float(row[3]) > 0.0:
				continue  # both moving, at other speeds: not the same row
			var d := absf(float(row[1]) - at)
			if d <= best_d:
				best_d = d
				best = row
		if best != null:
			amap[int(r.get("seq", -1))] = best[0]
			used[best[0]] = true
			aliased += 1
		else:
			boards.append([r, at])
	var ts3 := Time.get_ticks_usec()
	_ts_rename += ts3 - ts2
	var touched := false
	# off first: what the host no longer has and the nudged rows (the same seq goes
	# straight back on), highest index first - a board into a place a stale row still
	# holds is moved or refused by the core's boarding rules
	var drop: Array = []
	for i in range(int(run.first()), int(run.first()) + int(run.count())):
		if not used.has(int(run.seq_of(i))):
			drop.append(i)
	drop.append_array(nudge_at)
	drop.append_array(dup_at)
	# each index once: a second body of a row (dup_at) whose seq the host no longer names is also in the gone
	# list above, and a second remove_at would take the next row off instead
	var once := {}
	for i in drop:
		once[i] = true
	drop = once.keys()
	drop.sort()
	drop.reverse()
	var n_before := int(run.count())
	for i in drop:
		_rm_row(run, i)
		touched = true
	remove_short += drop.size() - (n_before - int(run.count()))
	removed += drop.size() - nudge_at.size()
	nudged += nudge_at.size()
	var n_mid := int(run.count())
	for m in moves:
		if _move_row(m[0], int(m[1]), k, float(m[2])):
			amap[int(m[3])] = int(m[1])
			touched = true
		else:
			# gone from the other route after all: the host's row, as before
			for e in all_rest:
				if int((e[0] as Dictionary).get("seq", -1)) == int(m[3]):
					boards.append(e)
	for b in boards:
		var r: Dictionary = (b[0] as Dictionary).duplicate()
		r.erase("xform")
		_board(run, r, float(b[1]), _run_len(run) if _run_len(run) > 0.0 else -1.0)
		var hs := int(r.get("seq", -1))
		amap[hs] = hs
		boarded += 1
		touched = true
	board_extra += (int(run.count()) - n_mid) - boards.size()
	_ts_change += Time.get_ticks_usec() - ts3
	_alias[k] = amap
	if touched:
		run.clock_live = true
		run.wake()
		if path.has_method("wake") and path.is_inside_tree():
			path.wake()


# board_record refuses many boards: a spot a row of ours holds (ours sit a few cm off the host's), or whole
# belts the guest's core thinks have no room or aren't catching. So the nearest free spot within
# BOARD_SLIDE_M first, and if the core still says no, the row goes in by hand.
const BOARD_SLIDE_M := 0.2
const BOARD_SLIDE_STEP := 0.02
var board_slid := 0     # counters
var board_refused := 0
var board_forced := 0

func _board(run: Variant, r: Dictionary, at: float, length: float) -> void:
	if length > 0.0:
		at = clampf(at, 0.0, length)
	var v := float(r.get("speed", 0.0))
	if bool(run.board_record(r, at, v, 0)):
		return
	var reach := float(r.get("reach", 0.0))
	var gap := float(r.get("gap", 0.0))
	var kind := int(r.get("kind", 0))
	var d := BOARD_SLIDE_STEP
	while d <= BOARD_SLIDE_M + 0.0001:
		for x in [at - d, at + d]:
			if x < 0.0 or (length > 0.0 and x > length):
				continue
			if bool(run.accepts(x, reach, gap, kind)) and bool(run.board_record(r, x, v, 0)):
				board_slid += 1
				return
		d += BOARD_SLIDE_STEP
	# the guest's core still says no (it does on belts it thinks have no room or don't catch,
	# even empty ones; the host's word is what counts here): put the row in by hand, at its
	# place in the list (front first, highest s first), and tell the core it boarded
	if run.has_method("_insert_row"):
		var f := int(run.first())
		var n := int(run.count())
		var idx := f + n
		for i in range(f, f + n):
			if at > float(run.s_of(i)):
				idx = i
				break
		run._insert_row(idx, at, reach, gap, float(r.get("side", 0.0)), float(r.get("lift", 0.0)), v,
			kind, int(r.get("strands", 0)), int(r.get("needle", -1)), int(r.get("seq", 0)),
			r.get("state", {}) if r.get("state") is Dictionary else {})
		run._ev_board(idx)
		board_forced += 1
		return
	board_refused += 1


# seconds since a belt's last step
func _step_lead(path: Variant) -> float:
	var run: Variant = path.get("run")
	if not is_instance_valid(run) or not run.has_method("lead_seconds"):
		return 0.0
	return clampf(float(run.call("lead_seconds", Engine.get_physics_interpolation_fraction(),
		mp.belt_tick())), 0.0, 0.25)


# ------------------------------------------------------------------ belt replay: the belt stream
#
# Part of SMOOTH BELTS (mp.belt_replay: smooth belts on and the test switch belt_replay_off not set). The
# host sends a guest that asked for it (stream_ask) "step words": each belt within ST_NEAR_M of that guest
# right after the host's core stepped it, with its core's own state at that step: per row its number, spot,
# speed and room (the numbers the host's drawer draws from), the time since that step, and the row's fixed
# fields (kind, size ...) in its first ST_STAT_WORDS words on a belt. Every other belt goes once in 2 s
# (ST_FAR_WORDS windows of 50 ms), as where it is drawn and how far it really gets, carried on for
# ST_KEEP_FAR.
# The guest puts a word on when the host's clock, as we draw it, reaches the time of its latest step: the
# host's clock as the quickest word shows it, less an adaptive buffer (buffer_ms).
#
# Two ways to put it on:
#   - script (_sw_script, what everybody has): the host's rows go into the row table (mp_belt_replay.gd) that
#     mp_belt_show.gd draws. The game's own belt core keeps stepping (a script cannot stop it); its rows are
#     kept the host's (by number, near the player also near the drawn spot) for aim, pick-up and machines.
#   - our own belt core (test builds only, np_stream_*): our belts never step by themselves, the core answers
#     for each row s + min(speed x time since its step, room) and the game's drawer draws that.
#
# Items: an item the host's belt took (word "bd": item id -> row number) goes in the frame its row is first
# shown (mp_props.rp_row_shown). Our own item that our belt catches stays as the row our core made until the
# host's row for it comes; a row our player takes off a belt is gone here at once and not put back
# (note_taken).
# With a game build that lacks a function this needs: one line in the log, the belts run by the plain words.
const ST_BUF_MIN := 6.0          # guest: we draw this many ms (at least) behind the host's clock ...
const ST_BUF_MAX := 250.0
const ST_BUF_MARGIN := 4.0       # ... p95 of how late the words come plus this
const ST_NEAR_M := 40.0          # host: "near" a stream guest
const ST_FAR_WORDS := 40         # host: every other belt once in this many words (2 s), spread over them
const ST_MOVING_MS := 80         # host: a belt with moving rows is looked at again at least this often
# Upload budget per guest (belt stream only). Over it, belts away from the guest go less often first
# (by distance and behind the guest), the far belts' 2 s round becomes 4 / 8 s; the nearest stay exact.
const ST_BUDGET_KBS := 120.0
const ST_SEND_MS := 50           # host: stream words at most this often (the guest goes in a straight line between)
const NO_WORDS := [0, -1]
const ST_STAT_WORDS := 1         # host: a row's fixed fields go with it in its first word on a belt (no word gets lost)
const ST_STAT_ROUNDS := 4        # ... and again once in this many 2 s rounds
const ST_ROUND := 1.0 / 1024.0   # metres: digits below nobody sees, as zeros they pack away
const ST_ONLY_STRANDS := 1000    # added to a row's kind: its state is {"strands": its strands} and stays home
const ST_BD_MS := 3000           # host: item -> row pairs wait this long for a word
# guest: near rows go on this long (s) past the host's step: words come in bursts, and with much less rows
# stood past their window and jumped on at the next burst. A row still stops at its room.
var st_slack := 0.15
const ST_KEEP_FAR := 2.6         # guest: rows of a far belt are carried on this long past its word (s)
const ST_PICK_M := 8.0           # guest: belts this close to the player keep our core's rows where they are drawn
const ST_PICK_OFF := 0.06        # ... put there again when further off than this (aim and pick-up read our core)
const ST_STALE_M := 2.0          # guest: other belts, further off than this
const ST_END_MARGIN := 0.05      # guest: our core never has a row this close to a belt's end
const ST_LOCAL_MS := 3000        # guest: our own catch waits this long for the host's row
const ST_LOCAL_SEQ := 1500000000 # guest: row numbers from here on are our own catches
# Game builds belt replay was tested on (Steam build ids). Another build whose belt library still has every
# method this needs (mp.missing_in) runs replay ON PROBATION: for the first ST_PROBATION_MS of the session
# _sw_health compares what we show with what the host sent, and on a fault switches replay off for the
# session. A missing or changed method: the plain words from the start.
const REPLAY_BUILDS := ["26646592", "26825799", "27482856", "27537364"]
const ST_BUILD_WAIT_MS := 15000  # the build id not known after this long: taken as untested
const ST_PROBATION_MS := 300000
# what replay calls on a belt core (and on the script's BeltRun), with its number of arguments
const ST_API_GUEST := {"np_stream_all": 1, "np_stream_set": 3, "np_stream_keep": 1, "np_stream_clear": 0,
	"np_raw": 1, "np_core_version": 0, "_insert_row": 12, "_ev_board": 1, "remove_at": 1, "seqs": 0,
	"first": 0, "count": 0, "set_end_held": 1, "s_of": 1, "seq_of": 1, "length": 0}
const ST_API_HOST := {"seqs": 0, "positions": 0, "first": 0, "count": 0, "draw_into": 1, "lead_seconds": 2,
	"speed_of": 1, "row_room": 1, "has_head": 0, "kind_of": 1, "strands_of": 1, "needle_of": 1, "gap_of": 1,
	"reach_of": 1, "side_of": 1, "lift_of": 1, "state_of": 1}
# health limits (per 5 s, near belts; good runs: 0 of each except picks)
const HM_NO_WORD_MS := 3000      # no word put on for this long (host sends none, or none fit)
# No word because none CAME (the host's game stood, e.g. compiling shaders) is no fault of replay: off for now
# only. Once the host's plain belt words have come again with no gap longer than HM_BACK_GAP_MS for
# HM_BACK_MS, replay goes on again by itself. Each further time waits twice as long (at most HM_BACK_MAX_MS),
# so a bad link does not flip it on and off. Every other fault keeps it off for the session.
const HM_GAP_MS := 1500          # no stream word came for this long: a silence (words come every 12-80 ms)
const HM_BACK_MS := 10000
const HM_BACK_MAX_MS := 120000
const HM_BACK_GAP_MS := 3500     # plain words: a full one every 2 s (FULL_TICK) at the least
const HM_CALM_MS := 600000       # replay ran this long since it last came on: the next pause waits HM_BACK_MS again
# A yard with few or no belts gets a stream word only every ~2 s, so a short host hitch would already count as
# silence: the silence allowed grows by the longest of the last HM_GAPS_N gaps between words (at most
# HM_GAP_ALLOW_MS).
const HM_GAPS_N := 8
const HM_GAP_ALLOW_MS := 2500
const HM_LOST := 20              # rows our core lost not by our hand (a pick-up is one)
const HM_INSERT_FAIL := 5        # rows _insert_row did not add
const HM_MISSING_PCT := 2.0      # rows the host sent and our core does not hold after a word (%, at least 30)
const HM_NOSTAT := 60            # rows we could not put in (fixed fields never came)
const ST_CORE_PROPS := ["end_held", "awake", "draw_queue", "draw_queued", "last_seq", "stepped_tick", "last_dt"]
# what script replay calls on a run, with its argument count (the stock game has all of these)
const ST_API_SCRIPT := {"_insert_row": 12, "_ev_board": 1, "remove_at": 1, "seqs": 0, "first": 0, "count": 0,
	"set_end_held": 1, "s_of": 1, "seq_of": 1, "length": 0, "speed_of": 1, "row_room": 1, "row_group": 1,
	"rel_of": 1, "draw_into": 1, "lead_seconds": 2, "positions": 0, "kind_of": 1, "strands_of": 1, "needle_of": 1, "gap_of": 1,
	"reach_of": 1, "side_of": 1, "lift_of": 1, "state_of": 1, "line": 0, "cum": 0, "seg_bases": 0,
	"is_straight": 0, "basis_at_start": 0}
const ST_PROPS_SCRIPT := ["end_held", "awake", "draw_queue", "draw_queued", "last_seq"]
const ST_SEAM_M := 1.0           # script: a row this close to a joint may be on either belt in our core
var _sw_script := false          # guest: replay runs without our core (the row table draws)
var table: Node = null           # guest, script mode: the row table (mp_belt_replay.gd)
var _sw_local_next := ST_LOCAL_SEQ   # our own catches' numbers when the game has no set_next_seq
var _sw_core_at := {}            # (script) row seq -> path instance id our core had it on at our last word
var _sw_suspect := {}            # (script) row seq -> msec it went from our core near our player (taken?)
const ST_SUSPECT_MS := 300       # ... not put back for this long (our player's pick-up is told within it)

var replay_on := false       # guest: the stream replay runs now (the switch, and the core is there)
var _sw_core := -1           # guest: -1 not checked yet, 0 the core or a function is missing, 1 fine
var _sw_missing := ""
var core_version := ""
var game_build := ""         # the build id the check saw
var _sw_build_asked := -1
var probation := false       # guest: replay runs on an untested build, watched (_sw_health)
var _sw_probation_end := 0
var _sw_on_at := 0           # msec replay went on
var _sw_word_at := 0         # msec the last word was put on
var _hm_at := 0
var _hm_ring: Array = []     # per second: [lost, insert_fail, missing, wanted, nostat]
var _hm_now := [0, 0, 0, 0, 0]
var health := ""             # why replay went off this session ("" = it did not)
var _sw_heard_at := 0        # msec the last stream word came (put on or not)
var _sw_gap_end_at := -100000   # ... msec words came again after a silence of HM_GAP_MS
var _sw_gaps := PackedInt32Array()   # ... the last HM_GAPS_N gaps between words that came (ms)
var _sw_quiet := false       # ... replay is off because the host was silent: it comes back by itself
var _sw_quiet_n := 0         # ... times this session
var _sw_quiet_need := HM_BACK_MS   # ... normal words with no gap for this long, then back on
var _sw_back_rx_at := 0      # ... msec the last normal belt word came while off
var _sw_back_from := 0       # ... msec they came again with no gap since (0: not yet)
var hm_total := [0, 0, 0, 0, 0]   # the health counters since the start (the logs' minute line)
var _probation_noted := false
var sw_blinks := 0           # rows a word took off and a later word put back within 1 s (drawn gone for a while)
var _sw_gone := {}           # row seq -> [frame, msec] it was taken off
var _st_api := -1            # host: -1 not checked, 0 the belt library lacks something, 1 fine

# ---- host
var _st_peers := {}          # guest peer id -> {"near": [[path, kid]], "far": [[...] x ST_FAR_WORDS],
                             #   "at": msec the lists were made, "known": {kid: {seq: words}}, "n": {kid: rows sent},
                             #   "sig": {kid: [seqs, spots, deck shows stopped]} of standing belts}
var _st_bd: Array = []       # [item id, row seq, msec, its number in _st_bd_n]
var _st_sent_at := -100000
var _st_kids := {}           # belt key -> its number in the words (hash; a clash gets the next free one)
var _st_kid_used := {}
var _st_buf := PackedFloat64Array()
var st_bytes := 0            # counters: bytes and words sent
var st_words := 0
var st_rate_kbs := 0.0       # last second to the last guest served
var st_level := 0            # budget level (0 = within)

# ---- guest
var _sw_pending: Array = []  # [packed, raw size, msec it came, true: it came while our frame stood (a stall)]
var _sw_queue: Array = []    # [host ms to put it on, word]
var _sw_at_last := -INF
var buffer_ms := 20.0
var _sw_q := -1
var _sw_stat := {}           # row seq -> [kind, strands, needle, gap, reach, side, lift, state]
var _sw_stat_old := {}       # the generation before, see _sw_stat_of
const ST_STAT_GEN := 20000    # rows in one generation of the field cache ...
const ST_STAT_GEN_MS := 30000 # ... which lasts at least this long: every row on a belt is looked up meanwhile
var _sw_stat_turned := 0
var _sw_hp := {}             # belt number -> path
var _sw_held := {}           # path instance id -> [path, end held before]
var _sw_local := {}          # our row seq -> [item id, path, msec]: our own item our belt caught
var _sw_bd := {}             # item id -> [host row seq, msec]
var _sw_await := {}          # host row seq -> [item id, msec]: show the row, drop the item copy
var _sw_shown_now := {}      # row seqs put in or kept by a word this frame
var _sw_ask_at := -100000
var _off_ring: Array = []
var _off_min := INF
var _sw_late := PackedFloat32Array()   # how much later than the quickest the last words came (ms)
# a word that came while our own frame stood longer than this (and 3 x our usual frame) is no sample of the
# link: nothing is drawn during our hitch, and after it the word goes on at once
const ST_STALL_US := 40000
var _sw_frame_avg := 0.0     # our usual frame (usec, slow average)
# counters (guest)
var sw_words := 0
var sw_inserted := 0
var sw_removed := 0
var sw_reput := 0
# rows put again: how far our core had them from the host's spot (ours minus the host's, m). Near our player
# only; behind = our core runs late (a slow guest's factory clock).
var sw_drift_n := 0
var sw_drift_behind := 0
var sw_drift_sum := 0.0
var sw_drift_far := 0       # ... of those more than 0.20 m off

func _sw_drift(d: float, near: bool) -> void:
	if not near:
		return
	sw_drift_n += 1
	sw_drift_sum += d
	if d < 0.0:
		sw_drift_behind += 1
	if absf(d) > 0.2:
		sw_drift_far += 1

var sw_rebuilt := 0
var sw_nostat := 0
var sw_lost := 0
var sw_old := 0
var sw_shown := 0
var sw_local := 0
var sw_eased := 0            # corrections our core glided (np_stream_counts) / put at once
var sw_snapped := 0
var _sw_eased0 := -1         # the native core counts for as long as the game runs: its numbers
var _sw_snapped0 := 0        # when this module first read them
var _sw_counts_at := 0
var _sw_after := {}          # path id -> the row numbers our core had after our last word for it
# (script replay) usec this frame per part (perf list belts.sw.*)
var _us := {"misc": 0, "lost": 0, "want": 0, "put": 0, "fix": 0, "reput": 0, "after": 0, "deck": 0, "tick": 0}
var _sw_core_last := false   # _sw_belt's last belt: its core was made the host's
var _sw_stall_us := 0       # usec of our last frame after a hitch (words of the next frame are no samples either)
var _sw_tick_us := 0


# for the minute line of the log (mp_belt_draw) and dev/mp_lagtest.gd
func replay_stats() -> Dictionary:
	var late := 0.0
	if not _sw_late.is_empty():
		var ls := _sw_late.duplicate()
		ls.sort()
		late = ls[int(ls.size() * 0.95)]
	return {"on": replay_on, "words": sw_words, "eased": sw_eased, "snapped": sw_snapped,
		"late_p95_ms": snappedf(late, 0.1), "buffer_ms": snappedf(buffer_ms, 0.1),
		"peers": _st_peers.size(), "st_bytes": st_bytes, "st_words": st_words,
		"st_rate_kbs": snappedf(st_rate_kbs, 0.1), "st_level": st_level}


# ------------------------------------------------------------------ host side

# mp._rx_belt_stream_ask: a guest wants the stream (or not any more)
func stream_ask(pid: int, on: bool) -> void:
	if not mp.is_host or pid <= 1:
		return
	if not on:
		if _st_peers.erase(pid) and mp.trace != null:
			mp.trace.note("belt stream off for a guest")
		return
	if _st_api < 0:
		var r: Variant = _any_run()
		if r == null:
			return   # the guest asks again in 5 s
		var miss: Array = mp.missing_in(r, ST_API_HOST, ["end_held", "stepped_tick", "last_dt", "last_seq"])
		_st_api = 1 if miss.is_empty() else 0
		if _st_api == 0:
			_sw_note("belt stream not served: this game's belt library differs (%s)" % ", ".join(miss))
	if _st_api != 1:
		return
	if not _st_peers.has(pid):
		_st_peers[pid] = {"sq": {}, "bd": _st_bd_n, "near": [], "far": [], "at": -100000, "known": {}, "sig": {}, "tick": {}, "mv": {},
			"last": {}, "bw": [], "lvl": 0, "lvl_at": 0, "cyc": 0, "owe": {}}
		if mp.trace != null:
			mp.trace.note("belt stream on for a guest")


const NO_SEQS: PackedInt32Array = []

func _st_kid(k: String) -> int:
	var v: Variant = _st_kids.get(k)
	if v != null:
		return int(v)
	var h := k.hash() & 0x7fffffff
	while _st_kid_used.has(h):
		h = (h + 1) & 0x7fffffff
	_st_kid_used[h] = k
	_st_kids[k] = h
	return h


# Host (mp_props: a belt took one of our items): which row it became, for the stream guests.
func note_boarded(id: int, path: Node, what: Node) -> void:
	if _st_peers.is_empty() or not is_instance_valid(path) or not ("run" in path):
		return
	var q: Variant = path.run.get("last_seq")
	if q == null or not _is_row_of(path.run, int(q), what):
		return
	_st_bd_n += 1
	_st_bd.append([id, int(q), Time.get_ticks_msec(), _st_bd_n])
	if _st_bd.size() > 64:
		_st_bd = _st_bd.slice(_st_bd.size() - 64)


# What has no row of its own (a bucket) rides as it is: the last row is then somebody else's.
func _is_row_of(run: Variant, q: int, what: Node) -> bool:
	var i := _row_of(run, q)
	var props: Node = mp.world_sync.props_sync
	return i >= 0 and (props._static_of(BeltRun, "BeltRun", "kind_of_item") == null \
		or int(run.kind_of(i)) == props._kind_of_item(String(what.item_id), what.to_state()))


var _st_bd_n := 0    # host: item -> row pairs so far
var _st_w := {}      # host: guest id -> words sent to it so far; goes on when the stream starts over

func _st_send_all() -> void:
	var t0 := Time.get_ticks_usec()
	var now := Time.get_ticks_msec()
	_st_bd = _st_bd.filter(func(e: Array) -> bool: return now - e[2] <= ST_BD_MS)
	for pid in _st_peers.keys():
		if not mp.players.has(pid):
			_st_peers.erase(pid)
			continue
		# the ask was its old world's, the new one makes its own
		# and one that is far behind gets no more on top: a word starts from what it was last sent
		if mp._is_loading(int(pid)) or not mp.keeps_up(int(pid)):
			continue
		_st_send(int(pid), _st_peers[pid], now)
	mp.perf("belts.stream", Time.get_ticks_usec() - t0)


# The near and the far belts of one guest, made again once a second in ST_LIST_SLICES pieces, one per send
# (all belts of a big yard in one frame are a hitch); the lists in use stay until the new ones are whole. A
# new guest's first lists are made whole at once.
const ST_LIST_SLICES := 5
const LIST_SOON_MS := 150

func _st_lists(pid: int, ps: Dictionary, now: int) -> void:
	if not ps.has("bld"):
		var first := int(ps["at"]) < 0
		ps["at"] = now
		ps.erase("soon")
		var at: Variant = null
		var dir := Vector3.ZERO
		var ws: Node = mp.world_sync
		if is_instance_valid(ws):
			var av: Variant = ws.avatars.get(pid)
			if is_instance_valid(av) and (av as Node3D).is_inside_tree():
				at = (av as Node3D).global_position
				dir = -(av as Node3D).global_transform.basis.z
		var slots: Array = []
		for i in ST_FAR_WORDS:
			slots.append([])
		var belts: Array = BeltPath._live.duplicate()
		ps["bld"] = {"i": 0, "near": [], "far": slots, "seen": {}, "info": {}, "spot": at, "fwd": dir, "live": belts,
			"step": belts.size() if first else ceili(float(belts.size()) / ST_LIST_SLICES)}
	var b: Dictionary = ps["bld"]
	var live: Array = b["live"]
	var spot: Variant = b["spot"]
	var fwd: Vector3 = b["fwd"]
	var near: Array = b["near"]
	var far: Array = b["far"]
	var seen: Dictionary = b["seen"]   # kid -> its list entry
	var info_now: Dictionary = b["info"]
	var i0: int = b["i"]
	var i1 := mini(live.size(), i0 + maxi(1, b["step"]))
	b["i"] = i1
	for li in range(i0, i1):
		var p: Variant = live[li]
		if not is_instance_valid(p) or not p.is_inside_tree():
			continue
		var inf := _st_belt(p)
		if inf.is_empty():
			continue
		info_now[p.get_instance_id()] = inf
		var kid: int = inf[3]
		# two belts with one key would go out under one id (the guest's belt had the rows and none in turns):
		# only the one with more rows
		var e0: Variant = seen.get(kid)
		if e0 is Array:
			var other: Variant = (e0 as Array)[0]
			if not is_instance_valid(other) or int(p.run.count()) > int(other.run.count()):
				(e0 as Array)[0] = p   # the entry is in the near or far list: the path swapped in place
			continue
		if spot == null or (inf[4] as AABB).has_point(spot):
			# distance class for the budget: 0 within 10 m, 1 within 20 m, 2 further; behind the guest +1
			var dc := 0
			if spot != null:
				var m3: Vector3 = inf[5]
				var dv: Vector3 = m3 - spot
				var dd := Vector2(dv.x, dv.z).length()
				dc = 0 if dd < 10.0 else (1 if dd < 20.0 else 2)
				if dd > 6.0 and fwd != Vector3.ZERO and Vector2(dv.x, dv.z).normalized().dot(Vector2(fwd.x, fwd.z).normalized()) < -0.3:
					dc = mini(dc + 1, 2)
			near.append([p, kid, dc])
			seen[kid] = near[near.size() - 1]
		else:
			(far[posmod(kid, ST_FAR_WORDS)] as Array).append([p, kid])
			seen[kid] = (far[posmod(kid, ST_FAR_WORDS)] as Array).back()
	if i1 < live.size():
		return
	ps.erase("bld")
	_st_info = info_now   # belts that are gone drop out
	ps["near"] = near
	ps["far"] = far


# host: [line size, first point, last point, key id, box for "near the guest", middle] of a belt, made
# again when its line changes; [] for a belt without a line
var _st_info := {}

func _st_belt(p: Node) -> Array:
	var line: Variant = p.get("_line")
	if line == null or line.size() < 2:
		return []
	var n: int = line.size()
	var e: Array = _st_info.get(p.get_instance_id(), [])
	if not e.is_empty() and e[0] == n and e[1] == line[0] and e[2] == line[n - 1]:
		return e
	var mid: Variant = p.get("_mid")
	var out := [n, line[0], line[n - 1], _st_kid(_key(line[0], line[n - 1])), _line_box(line, ST_NEAR_M),
		mid if mid is Vector3 else (p as Node3D).global_position]
	_st_info[p.get_instance_id()] = out
	return out


# host: a belt's row numbers against its last word's: some gone at the front, some new at the end
func _st_put_seqs(ints: PackedInt32Array, was: PackedInt32Array, seqs: PackedInt32Array) -> void:
	var off := was.find(seqs[0])
	var kept := was.size() - off
	if off >= 0 and kept > 3 and kept <= seqs.size() and was.slice(off) == seqs.slice(0, kept):
		ints[ints.size() - 2] |= 32
		ints.append(was.size())
		ints.append(off)
		ints.append_array(seqs.slice(kept))
	else:
		ints.append_array(seqs)


# guest: the word with its row numbers and states in full again, as _sw_apply reads it. False: we do
# not have the belt's last ones.
var _sw_seqs := {}   # belt number -> its row numbers in the newest word

func _sw_expand(d: Dictionary) -> bool:
	var iv: Variant = d.get("i")
	if not (iv is PackedInt32Array):
		return true
	var from: PackedInt32Array = iv
	var out := PackedInt32Array()
	var states: Dictionary = d["st"] if d.get("st") is Dictionary else {}
	var a := 0
	while a + 4 <= from.size():
		var kid := from[a]
		var n := from[a + 1]
		var flags := from[a + 2]
		var nst := from[a + 3]
		a += 4
		var seqs := PackedInt32Array()
		if (flags & 32) != 0:
			if a + 2 > from.size():
				return false
			var was: PackedInt32Array = _sw_seqs.get(kid, PackedInt32Array())
			var kept := was.size() - from[a + 1]
			if was.is_empty() or was.size() != from[a] or kept < 0 or kept > n or a + 2 + n - kept > from.size():
				return false
			seqs = was.slice(from[a + 1])
			seqs.append_array(from.slice(a + 2, a + 2 + n - kept))
			a += 2 + n - kept
		else:
			if n < 0 or a + n > from.size():
				return false
			seqs = from.slice(a, a + n)
			a += n
		if n == 0:
			_sw_seqs.erase(kid)
		else:
			_sw_seqs[kid] = seqs
		if nst < 0 or a + nst * 4 > from.size():
			return false
		out.append_array(PackedInt32Array([kid, n, flags & ~32, nst]))
		out.append_array(seqs)
		for j in nst:
			var kind := from[a + 1]
			if kind >= ST_ONLY_STRANDS:
				kind -= ST_ONLY_STRANDS
				if from[a] >= 0 and from[a] < n:
					states[seqs[from[a]]] = {"strands": from[a + 2]}
			out.append_array(PackedInt32Array([from[a], kind, from[a + 2], from[a + 3]]))
			a += 4
	d["i"] = out
	d["st"] = states
	return true


# guest: start the stream over. Words of the old one are still on their way then: once is enough
const ST_RESYNC_MS := 1000
var _sw_resync_at := -100000

func _sw_resync() -> void:
	var now := Time.get_ticks_msec()
	if now - _sw_resync_at < ST_RESYNC_MS:
		return
	_sw_resync_at = now
	_sw_seqs.clear()
	mp.trace.note("belt stream: started over, a belt's last rows were not here")
	mp.to_host(&"_rx_belt_stream_ask", [false])
	mp.to_host(&"_rx_belt_stream_ask", [true])


# All the strands on a belt: loose straw swept onto a pile of a queue changes nothing else.
func _st_hay(run: Variant) -> int:
	var sum := 0
	for i in range(int(run.first()), int(run.first()) + int(run.count())):
		sum += int(run.strands_of(i))
	return sum


func _st_send(pid: int, ps: Dictionary, now: int) -> void:
	# belts came, went or were turned round: not up to a second later
	var game: Variant = BeltPath   # by name, not every build has it
	var yard := [BeltPath._live.size(), game._paths_epoch if "_paths_epoch" in game else 0]
	if ps.get("yard") != yard:
		ps["yard"] = yard
		ps["soon"] = true
	if ps.has("bld") or now - int(ps["at"]) >= (LIST_SOON_MS if ps.has("soon") else NEAR_LIST_MS):
		_st_lists(pid, ps, now)
	# far belts and the 2 s refresh of each near belt go by 50 ms windows
	var win := now / 50
	# every window since the last word, not only the one we are in: else a slow host passes some over, and with
	# them their far belts, near belts' fixed fields and the 2 s list that also tells the guest we are there
	var last_win := int(ps.get("win", win - 1))
	ps["win"] = win
	var slots := {}   # window -> the 2 s round it is in: the last ones of a round can come with the first of the next
	var cyc := int(ps["cyc"])
	for wn in range(maxi(last_win + 1, win - ST_FAR_WORDS + 1), win + 1):
		var slot := posmod(wn, ST_FAR_WORDS)
		if slot == 0:
			cyc += 1
		slots[slot] = cyc
	ps["cyc"] = cyc
	var ints := PackedInt32Array()
	var ss := PackedFloat32Array()
	var vs := PackedFloat32Array()
	var rs := PackedFloat32Array()
	var gs := PackedFloat32Array()
	var ls := PackedFloat32Array()
	var states := {}
	var frac := Engine.get_physics_interpolation_fraction()
	var pf: int = mp.belt_tick()
	var known: Dictionary = ps["known"]
	var sig: Dictionary = ps["sig"]
	var ticks: Dictionary = ps["tick"]
	var movers: Dictionary = ps["mv"]
	var at_step := -INF
	if _st_buf.size() != 10:
		_st_buf.resize(10)
	var fl: Array = ps["far"]
	var lvl := int(ps["lvl"])
	var far_every := 1 if lvl == 0 else (2 if lvl < 3 else 4)   # rounds
	var far_keep := ST_KEEP_FAR if lvl == 0 else (4.6 if lvl < 3 else 8.6)
	var last: Dictionary = ps["last"]   # near belt -> msec of its last word
	var told: Dictionary = ps["sq"]   # belt -> its row numbers as last sent
	var owe: Dictionary = ps["owe"]   # near belts whose window with the fixed fields the budget skipped
	var far_now: Array = []
	for sl in slots:
		if fl.size() > sl and slots[sl] % far_every == 0:
			far_now.append_array(fl[sl])
	var lists: Array = [ps["near"], far_now]
	for li in 2:
		var far := li == 1
		for e in lists[li]:
			var p: Variant = e[0]
			if not is_instance_valid(p) or not (p as Node).is_inside_tree():
				continue
			var kid := int(e[1])
			# a near belt goes again in its own window of the 2 s round, its fixed fields once in ST_STAT_ROUNDS
			var again := far or slots.has(posmod(kid, ST_FAR_WORDS))
			var run: Variant = p.run
			var n := int(run.count())
			if n == 0:
				if again or not told.has(kid) or not told[kid].is_empty():
					ints.append_array(PackedInt32Array([kid, 0, 0, 0]))
					ls.append(0.0)
					ls.append(0.0)
					told[kid] = PackedInt32Array()
					known.erase(kid)
					sig.erase(kid)
					ticks.erase(kid)
				continue
			var dc := int(e[2]) if (e as Array).size() > 2 else 2
			# over the budget: belts away from the guest no more often than this (set changes too)
			var gap := 0
			if lvl >= 1 and dc == 2:
				gap = 100 if lvl == 1 else (175 if lvl == 2 else 300)
			elif lvl >= 2 and dc == 1:
				gap = 100 if lvl == 2 else 175
			if not far and gap > 0 and now - int(last.get(kid, -100000)) < gap:
				if again:
					owe[kid] = true
				continue
			if owe.erase(kid):
				again = true
			var tick := int(run.stepped_tick)
			# a belt whose rows moved at its last word goes again after ST_MOVING_MS at the latest,
			# step seen or not (rows a run is carried on by without a new step clock)
			var stale: bool = movers.has(kid) and now - int(movers[kid]) >= ST_MOVING_MS
			if not again and not far and not stale and tick == int(ticks.get(kid, -1)) and n == told.get(kid, NO_SEQS).size() \
			and (not sig.has(kid) or sig[kid][3] == _st_hay(run)):
				continue   # no step and nothing came, went or grew since its last word
			var seqs: PackedInt32Array = run.seqs()
			var pos: PackedFloat64Array = run.positions()
			if seqs.size() != n or pos.size() != n:
				continue
			run.draw_into(_st_buf)
			# front first: rows on their own, the jam, the free group
			var nh := int(_st_buf[6]) - int(run.first())
			var nj := int(_st_buf[7])
			var nf := int(_st_buf[8])
			var standing := nh + nj + nf >= n and (nf == 0 or _st_buf[1] <= 0.0) and (nj == 0 or _st_buf[4] <= 0.0)
			for k in (nh if standing else 0):
				standing = standing and float(run.speed_of(int(run.first()) + k)) <= 0.0
			# 16: the belt's own surface shows stopped (jammed or held by a machine): the guest's deck too.
			# A belt that stands shows stopped only 0.35 s after its last move: that change goes out as well
			var deck_held: bool = p.has_method("deck_shows_held") and bool(p.call("deck_shows_held"))
			if standing and not again and told.get(kid, NO_SEQS).size() == n:
				var was: Variant = sig.get(kid)
				if was is Array and (was as Array)[0] == seqs and (was as Array)[1] == pos and (was as Array)[2] == deck_held \
				and was[3] == _st_hay(run):
					ticks[kid] = tick
					movers.erase(kid)
					continue   # nothing moves and nothing changed: the guest has it
			if standing:
				sig[kid] = [seqs, pos, deck_held, _st_hay(run)]
				movers.erase(kid)
			else:
				sig.erase(kid)
				movers[kid] = now
			ticks[kid] = tick
			var f := int(run.first())
			var lead := float(run.lead_seconds(frac, pf))
			var cap := maxf(float(run.last_dt), lead)
			var head := bool(run.has_head()) if run.has_method("has_head") else false
			var kn: Dictionary = known.get(kid, {})
			var kn2 := {}
			var stat_k := PackedInt32Array()
			# near: the core's own state at its last step and the time since (the guest's core draws
			# s + min(speed x time since the step, room) up to the step's length, as the host's drawer
			# does); far: where it is drawn now and how far it really gets (an end that passes rows
			# on, a row ahead that moves on), carried on until the next word 2 s later
			var extra := _st_pass_room(run) if far else 0.0
			# near: the free group's room grows by what the thing in front of it clears in one step, as in the
			# host's own smooth drawing: else a queue running into a jam stands until the next word and jumps
			var near_extra := 0.0 if far else _st_near_extra(run, nj, nf)
			var pg := -1
			var pv := 0.0
			var pre := 0.0
			for k in n:
				var v: float
				var room: float
				var g := 2
				if k >= nh and k < nh + nj:
					v = _st_buf[4]
					room = _st_buf[5]
					g = 0
				elif k >= nh + nj and k < nh + nj + nf:
					v = _st_buf[1]
					room = _st_buf[2]
					g = 1
				else:
					v = float(run.speed_of(f + k))
					room = float(run.row_room(f + k))
				var s := pos[k]
				if g == 1:
					room += near_extra
				room = maxf(room, 0.0)
				if far:
					var re := room
					if k == 0:
						re = room + extra
					elif g == pg and g <= 1:
						re = pre
					elif pv > 0.0:
						re = room + pre
					pg = g
					pv = v
					pre = re
					if v > 0.0:
						var adv := minf(v * lead, re)
						s += adv
						re -= adv
					room = re
				ss.append(snappedf(s, ST_ROUND))
				vs.append(v)
				rs.append(snappedf(clampf(room, 0.0, 10000.0), ST_ROUND))
			last[kid] = now
			var stat_due: bool = again and posmod(int(slots.get(posmod(kid, ST_FAR_WORDS), cyc)) + kid, ST_STAT_ROUNDS) == 0
			for k in n:
				var q := seqs[k]
				# how many words named it, and its strands then: a pile grows on the way
				var was_c: Array = kn.get(q, NO_WORDS)
				var size := int(run.strands_of(f + k))
				if was_c[0] < ST_STAT_WORDS or was_c[1] != size or stat_due:
					stat_k.append(k)
				kn2[q] = [was_c[0] + 1, size]
			known[kid] = kn2
			if not far:
				# the word goes on at the guest when its latest step's time comes (a belt that
				# stepped longer ago is drawn from its own step's time all the same)
				at_step = maxf(at_step, float(now) - lead * 1000.0)
			ints.append(kid)
			ints.append(n)
			# flags: 1 end held, 2 far (drawn spot, carried on for the keep), 4 near (core state at the step),
			# 16 deck shows stopped, 32 row numbers against the last word's (_st_put_seqs)
			ints.append((1 if bool(run.end_held) else 0) | (2 if far else 4) | (16 if deck_held else 0))
			ints.append(stat_k.size())
			_st_put_seqs(ints, told.get(kid, NO_SEQS), seqs)
			told[kid] = seqs
			ls.append(snappedf(lead, ST_ROUND))
			# a near belt held back by the budget gets its next word up to `gap` ms later: its rows must go on
			# that long, not only the step's length
			var near_keep := maxf(cap, gap / 1000.0 + 0.1) if gap > 0 else cap
			ls.append(far_keep if far else near_keep)
			for k in stat_k:
				var i := f + k
				ints.append(k)
				var stv: Variant = run.state_of(i)
				var strands := int(run.strands_of(i))
				var plain: bool = stv is Dictionary and stv.size() == 1 and stv.get("strands") is int and stv["strands"] == strands
				ints.append(int(run.kind_of(i)) + (ST_ONLY_STRANDS if plain else 0))
				ints.append(strands)
				ints.append(int(run.needle_of(i)))
				gs.append(snappedf(float(run.gap_of(i)), ST_ROUND))
				gs.append(snappedf(float(run.reach_of(i)), ST_ROUND))
				gs.append(snappedf(float(run.side_of(i)), ST_ROUND))
				gs.append(snappedf(float(run.lift_of(i)), ST_ROUND))
				if not plain and stv is Dictionary and not stv.is_empty():
					states[seqs[k]] = stv
	var nz_due := slots.has(0)
	var bd: Array = []
	for e in _st_bd:
		if e[3] > ps["bd"]:
			bd.append(e.slice(0, 2))
	if ints.is_empty() and bd.is_empty() and not nz_due:
		return
	ps["bd"] = _st_bd_n
	var w := int(_st_w.get(pid, 0)) + 1
	_st_w[pid] = w
	var at := at_step if at_step > -INF else float(now)
	# "gp": how long a near belt can wait for its next word now (the guest stays that far behind)
	var data := {"q": w, "ms": now, "at": at, "i": ints, "s": ss, "v": vs, "r": rs, "g": gs, "l": ls,
		"gp": ST_SEND_MS + [0, 100, 175, 300][clampi(lvl, 0, 3)]}   # (words go in steps of ST_SEND_MS: up to one more)
	if not states.is_empty():
		data["st"] = states
	if not bd.is_empty():
		data["bd"] = bd
	if nz_due:
		# every belt that has rows (the guest empties any other it still shows)
		var nz := PackedInt32Array()
		for p in BeltPath._live:
			if is_instance_valid(p) and p.is_inside_tree() and int(p.run.count()) > 0:
				var inf := _st_belt(p)
				if not inf.is_empty():
					nz.append(int(inf[3]))
		data["nz"] = nz
	var packed: Array = mp.pack(data)
	st_bytes += packed[0].size()
	st_words += 1
	mp._rx_belt_stream.rpc_id(pid, packed[0], packed[1])
	_st_budget(ps, now, packed[0].size())


const ST_NOTE_MS := 60000    # the "over budget" note: once in this time per guest at the most

# bytes of the last second to this guest; the level of the budget moves at most every 500 ms
func _st_budget(ps: Dictionary, now: int, nbytes: int) -> void:
	var bw: Array = ps["bw"]
	bw.append([now, nbytes])
	var total := 0
	var keep: Array = []
	for x in bw:
		if now - int(x[0]) < 1000:
			keep.append(x)
			total += int(x[1])
	ps["bw"] = keep
	st_rate_kbs = total / 1024.0
	if now - int(ps["lvl_at"]) < 500:
		return
	ps["lvl_at"] = now
	var lvl := int(ps["lvl"])
	if st_rate_kbs > ST_BUDGET_KBS and lvl < 3:
		ps["lvl"] = lvl + 1
		if lvl == 0:
			# in huge yards the level goes 0 -> 1 -> 0 every 2 s
			ps["ups"] = int(ps.get("ups", 0)) + 1
			if now - int(ps.get("note_at", -ST_NOTE_MS)) >= ST_NOTE_MS:
				_sw_note("belt stream over budget for a guest (%.0f kB/s > %.0f, %d times since the last note): belts away from it go less often" % [st_rate_kbs, ST_BUDGET_KBS, int(ps["ups"])])
				ps["note_at"] = now
				ps["ups"] = 0
	elif st_rate_kbs < ST_BUDGET_KBS * 0.6 and lvl > 0:
		ps["lvl"] = lvl - 1
	st_level = int(ps["lvl"])


# Host, near belts: the room the free group gains in one step from what is in front of it (mp_belt_draw._step,
# same rules): a jam clears at its own speed; with no jam, the next belt takes rows on unless its end is held
# and it is full to the joint. 0 when the group cannot reach its room in this step anyway, or nothing in
# front moves.
func _st_near_extra(run: Variant, nj: int, nf: int) -> float:
	if nf <= 0:
		return 0.0
	var step := float(run.last_dt)
	var v := maxf(_st_buf[1], 0.0)
	var room := float(_st_buf[2])
	if step <= 0.0 or v <= 0.0 or is_inf(room) or is_nan(room) or v * step * 1.5 <= room:
		return 0.0
	return Motion.front_gain(run, nj, v, _st_buf[4], step)


# How far past its end a belt's front row really gets: none when the end is held (a machine, a
# door) or nothing comes after; else the room at the next belt's start (all of ST_PASS_M when its
# last row moves on too).
const ST_PASS_M := 1.0

func _st_pass_room(run: Variant) -> float:
	if bool(run.end_held):
		return 0.0
	var dn: Variant = run.get("downstream")
	if not is_instance_valid(dn) or bool(dn.get("blocked")):
		return 0.0
	var m := int(dn.count())
	if m == 0:
		return minf(float(dn.length()), ST_PASS_M)
	var bi := int(dn.first()) + m - 1
	if float(dn.speed_of(bi)) > 0.0:
		return ST_PASS_M
	return clampf(float(dn.s_of(bi)) - float(dn.gap_of(bi)), 0.0, ST_PASS_M)


# ------------------------------------------------------------------ guest side

# Everything the stream needs from the game (and our core, if there is one), asked once by name.
func _sw_check() -> bool:
	if _sw_core >= 0:
		return _sw_core == 1
	var run: Variant = _any_run()
	if run == null:
		return false   # no belt to ask yet: ask again later
	var b := str(mp.game_build())
	if b == "":
		if _sw_build_asked < 0:
			_sw_build_asked = Time.get_ticks_msec()
		if Time.get_ticks_msec() - _sw_build_asked < ST_BUILD_WAIT_MS:
			return false   # not known yet (Steam not up): ask again later
		b = "unknown"
	game_build = b
	var miss: Array = mp.missing_in(run, ST_API_GUEST, ST_CORE_PROPS)
	_sw_script = false
	if not miss.is_empty():
		# no core of ours: the row table, if the game's own belt library has what that needs
		var miss2: Array = mp.missing_in(run, ST_API_SCRIPT, ST_PROPS_SCRIPT)
		if miss2.is_empty():
			_sw_script = true
			miss = []
		else:
			miss = miss2
	_sw_core = 1 if miss.is_empty() else 0
	_sw_missing = ", ".join(miss)
	if _sw_core == 1:
		core_version = "script" if _sw_script else str(run.call("np_core_version"))
		probation = not REPLAY_BUILDS.has(b)
		if probation:
			_sw_note("belt replay on probation: game build %s not tested yet (watched for %d min)" % [b, ST_PROBATION_MS / 60000])
	else:
		if (run as Object).has_method("np_stream_clear"):
			run.call("np_stream_clear")
		var why := "the NEEDLE PARTY belt core is not installed" if miss.has("np_stream_all") else "game build %s, belt library differs: %s" % [b, _sw_missing]
		_sw_note("belt replay off: %s (belts run as before)" % why)
	return _sw_core == 1


func _sw_note(text: String) -> void:
	if is_instance_valid(mp.belt_draw):
		mp.belt_draw.event(text)   # the trace and the warning
		return
	push_warning("[NP] " + text)
	if mp.trace != null:
		mp.trace.note(text)


# The health watch, once a second (probation: the first ST_PROBATION_MS of an untested build; no
# word for HM_NO_WORD_MS: always). Off for the session on a fault.
func _sw_health(now: int) -> void:
	if now - _hm_at < 1000:
		return
	_hm_at = now
	if now % 5000 < 1000:
		_sw_depth.clear()   # belts built or turned meanwhile: the lines read again (about every 5 s)
	for i in 5:
		hm_total[i] += int(_hm_now[i])
	_hm_ring.append(_hm_now)
	_hm_now = [0, 0, 0, 0, 0]
	if _hm_ring.size() > 5:
		_hm_ring.pop_front()
	if not _sw_gone.is_empty():
		for q in _sw_gone.keys():
			if now - int(_sw_gone[q][1]) > 1000:
				_sw_gone.erase(q)
	if not _sw_suspect.is_empty():
		for q in _sw_suspect.keys():
			if now - int(_sw_suspect[q]) > 2000:
				_sw_suspect.erase(q)
	var since := maxi(_sw_word_at, _sw_on_at + 5000)   # 5 s to get the first words
	var gap_max := 0
	for g in _sw_gaps:
		gap_max = maxi(gap_max, g)
	if now - since > HM_NO_WORD_MS + mini(gap_max, HM_GAP_ALLOW_MS):
		# none came (still silent, or they came again just now after a silence: the host's game stood, or
		# ours): off for now only. A host that never served us: a fault
		var quiet := _sw_heard_at > 0 and (now - _sw_heard_at > HM_GAP_MS or now - _sw_gap_end_at < HM_NO_WORD_MS)
		_sw_bench("no belt word from the host for %d s" % ((now - maxi(_sw_word_at, _sw_on_at)) / 1000), quiet)
		return
	if _sw_script and _sw_health_script():
		return
	if probation and now > _sw_probation_end and not _probation_noted:
		_probation_noted = true
		_sw_note("belt replay probation passed: %d min without a problem (game build %s)" % [ST_PROBATION_MS / 60000, game_build])
	if not probation or now > _sw_probation_end:
		return
	var t := _hm_sum()
	var why := ""
	if t[0] > HM_LOST:
		why = "%d rows lost from our belts in 5 s" % t[0]
	elif t[1] > HM_INSERT_FAIL:
		why = "%d rows could not be put on in 5 s" % t[1]
	elif t[2] >= 30 and t[3] > 0 and 100.0 * t[2] / t[3] > HM_MISSING_PCT:
		why = "%d of %d host rows not shown in 5 s" % [t[2], t[3]]
	elif t[4] > HM_NOSTAT:
		why = "%d rows without their fields in 5 s" % t[4]
	if why != "":
		_sw_bench(why)


func _hm_sum() -> Array:
	var t := [0, 0, 0, 0, 0]
	for e in _hm_ring:
		for i in 5:
			t[i] += e[i]
	return t


# (script replay) always watched, any build: our drawer broke, the table broke, host rows not
# shown (fixed fields never came, or our core cannot hold them). True = replay went off.
func _sw_health_script() -> bool:
	var why := ""
	if is_instance_valid(mp.belt_show) and mp.belt_show.fault != "":
		why = "belt drawer: " + mp.belt_show.fault
	elif not is_instance_valid(table):
		why = "row table missing"
	elif table.fault != "":
		why = "row table: " + table.fault
	else:
		var t := _hm_sum()
		if t[2] >= 30 and t[3] > 0 and 100.0 * t[2] / t[3] > HM_MISSING_PCT:
			why = "%d of %d host rows not held in 5 s" % [t[2], t[3]]
		elif t[4] > HM_NOSTAT:
			why = "%d rows without their fields in 5 s" % t[4]
	if why == "":
		return false
	_sw_bench(why)
	return true


# Replay off for this session, now: the plain words take over.
# quiet: the host was silent, off for now only (_sw_quiet_tick turns it on again).
func _sw_bench(why: String, quiet := false) -> void:
	health = why
	var back := ""
	if quiet:
		if Time.get_ticks_msec() - _sw_on_at > HM_CALM_MS:
			_sw_quiet_n = 0   # a long calm since it last came on: a freeze now and then waits the short time
		_sw_quiet_n += 1
		_sw_quiet_need = mini(HM_BACK_MS << mini(_sw_quiet_n - 1, 4), HM_BACK_MAX_MS)
		back = "; back on after %d s of its words" % (_sw_quiet_need / 1000)
	_sw_note("belt replay off: %s, game build %s (back to the normal belts%s)" % [why, game_build, back])
	set_replay(false)
	_sw_core = 0
	_sw_missing = "health: " + why
	_sw_quiet = quiet
	_sw_back_rx_at = 0
	_sw_back_from = 0


# Replay is off because the host was silent: on again once its plain belt words have come
# with no gap longer than HM_BACK_GAP_MS for _sw_quiet_need ms (the switch decides as before).
func _sw_quiet_tick() -> void:
	var now := Time.get_ticks_msec()
	if _sw_back_from == 0 or now - _sw_back_rx_at > HM_BACK_GAP_MS or now - _sw_back_from < _sw_quiet_need:
		return
	var waited := (now - _sw_back_from) / 1000
	_sw_quiet = false
	health = ""
	_sw_missing = ""
	_sw_core = 1   # it ran before the silence: the check passed this session
	if mp.belt_replay:
		_sw_note("belt replay back on: the host's belt words came again for %d s (%d. time this session)" % [waited, _sw_quiet_n])


# a plain belt word came (replay off): counts while replay waits to come back
func _sw_quiet_rx() -> void:
	var now := Time.get_ticks_msec()
	if _sw_back_rx_at == 0 or now - _sw_back_rx_at > HM_BACK_GAP_MS:
		_sw_back_from = now   # the first, or the first after a gap: count from here
	_sw_back_rx_at = now


# belt replay's state on this PC for the panel and the logs: [state, why]
# state: serving (a host), on, probation, off, problem, wait
func replay_state() -> Array:
	if mp == null or not mp.active():
		return ["off", "no session"]
	if mp.is_host:
		return ["serving", "serves %d guest(s)" % _st_peers.size()]   # not "host": a player called Host would blank it in trace.txt
	if _sw_quiet and not replay_on:
		return ["paused", "the host was silent (%s): back on after %d s of its belt words" % [health, _sw_quiet_need / 1000]]
	if health != "":
		return ["problem", "problem found: " + health]
	if not mp.belt_smooth:
		return ["off", "smooth belts setting off"]
	if mp.belt_replay_off:
		return ["off", "test switch off"]
	if _sw_core == 0:
		if _sw_missing.contains("np_stream_all"):
			return ["off", "no belt core"]
		return ["off", "game update: belt library differs (%s)" % _sw_missing]
	if _sw_core < 0:
		return ["wait", "checking the belt core"]
	if replay_on and probation and Time.get_ticks_msec() <= _sw_probation_end:
		return ["probation", "game build %s not tested yet, %d s left" % [game_build, maxi(0, (_sw_probation_end - Time.get_ticks_msec()) / 1000)]]
	if replay_on:
		return ["on", "tested game build" if not probation else "probation passed"]
	return ["off", "not on yet"]


func _any_run() -> Variant:
	for item in BeltPath._live:
		if is_instance_valid(item) and item.get("run") != null:
			return item.get("run")
	return null


# The switch (mp.belt_replay; F9 panel; dev command belt_replay).
var _seq_was := -1   # the core's row counter before we raised it

func set_replay(on: bool) -> void:
	if on and (mp == null or mp.is_host or not mp.active() or not _sw_check()):
		on = false
	if on == replay_on:
		return
	replay_on = on
	if on:
		var run: Variant = _any_run()
		if _sw_script:
			_sw_table_on()
		if run != null:
			if not _sw_script:
				run.call("np_stream_all", true)
			if (run as Object).has_method("np_stream_ease") and not _sw_script:
				run.call("np_stream_ease", ST_EASE_MAX, ST_EASE_S)
			# rows our own belts make (our catches) get numbers far above the host's, so one of
			# ours is never taken for one of the host's
			if (run as Object).has_method("get_next_seq") and (run as Object).has_method("set_next_seq"):
				if int(run.call("get_next_seq")) < ST_LOCAL_SEQ:
					_seq_was = int(run.call("get_next_seq"))
					run.call("set_next_seq", ST_LOCAL_SEQ)
		_alias.clear()
		_pend_since.clear()
		_keep_since.clear()
		_queue.clear()
		_order.clear()
		_pending.clear()
		_fork_open.clear()
		_fork_head.clear()
		_paths_n = -1
		_sw_q = -1
		_sw_ask_at = -100000
		_sw_on_at = Time.get_ticks_msec()
		_sw_word_at = 0
		_sw_probation_end = _sw_on_at + ST_PROBATION_MS
		_hm_ring.clear()
		_hm_now = [0, 0, 0, 0, 0]
		_sw_quiet = false
	else:
		_sw_release_all()
		if mp != null and mp.active() and not mp.is_host and mp.linked():
			mp.to_host(&"_rx_belt_stream_ask", [false])
	if on:
		_sw_note("belt replay on: %s, game build %s%s" % [core_version, game_build, " (on probation)" if probation else ""])
		_probation_noted = false
	elif health == "":
		_sw_note("belt replay off: %s" % str(replay_state()[1]))   # (a health fault: _sw_bench said why)


# (script replay) the row table on, and the drawer that shows it (mp_belt_show.gd)
func _sw_table_on() -> void:
	if not is_instance_valid(table):
		var sc: Variant = load((get_script() as Script).resource_path.get_base_dir() + "/mp_belt_replay.gd")
		if not (sc is Script):
			return
		table = (sc as Script).new()
		table.name = "MPBeltTable"
		table.bs = self
		add_child(table)
	table.clear()
	_sw_show(true)


func _sw_show(on: bool) -> void:
	var sh: Variant = mp.belt_show
	if not is_instance_valid(sh):
		return
	if on:
		if is_instance_valid(table):
			sh.set_active(true, table)
	elif sh.active:
		sh.set_active(false, null)


# the game's rows of this belt are hidden by our drawer now (its run is unwatched: no draw queue,
# no event sink; nothing of the game's drawer may be called for it)
func _sw_hidden(path: Node) -> bool:
	return is_instance_valid(mp.belt_show) and mp.belt_show.is_hidden(path)


# The game's own word on a belt's end leaves a splitter's feeder open.
func _hold_again(path: Node) -> void:
	if (path.get_meta("np_held", false) or path.get_meta("np_fork_held", false)) and not bool(path.run.end_held):
		path.run.set_end_held(true)


func _sw_release_all() -> void:
	# (script replay) our drawer off first: every run it hid is watched by the game's drawer again
	_sw_show(false)
	if is_instance_valid(table):
		table.clear()
	var run: Variant = _any_run()
	if run != null and (run as Object).has_method("np_stream_clear"):
		run.call("np_stream_clear")   # every run steps on its own again, all host tables gone
	for id in _sw_held:
		var e: Array = _sw_held[id]
		var path: Variant = e[0]
		# (a yard that has gone: waking one puts it back on the game's list of running belts, and the next yard
		# crashes on it once it is freed)
		if is_instance_valid(path) and path.is_inside_tree():
			if path.has_method("_sync_run_links"):
				path.call("_sync_run_links")   # its next belt may have come or gone since
			else:
				path.run.set_end_held(bool(e[1]))
			_hold_again(path)
			if path.has_method("wake"):
				path.call("wake")
	_sw_held.clear()
	_sw_hp.clear()
	_sw_pending.clear()
	_sw_seqs.clear()
	_sw_queue.clear()
	_sw_at_last = -INF
	_sw_buf_n = 0
	_sw_late = PackedFloat32Array()   # a new start takes its own samples (not the ones of a join's hitches)
	_sw_local.clear()
	_sw_after.clear()
	_sw_bd.clear()
	_sw_await.clear()
	_sw_suspect.clear()
	_sw_core_at.clear()
	_sw_grew.clear()
	_sw_core_due.clear()
	_sw_rest = []
	_deck_ok.clear()
	_motion.clock_reset()
	_sw_q = -1
	_paths_n = -1   # _map_paths again with the next word: end holds, forks, outlets as before


# test tools only: a bad line on one PC: [jitter ms, a stall every ms, stall ms]; in order, like the real one
var st_net: Array = []
var _net_wait: Array = []
var _net_last := 0.0

func _net_take() -> void:
	while not _net_wait.is_empty() and float(_net_wait[0][0]) <= Time.get_ticks_msec():
		var e: Array = _net_wait.pop_front()
		_on_stream(e[1], e[2])


# mp._rx_belt_stream
func on_belt_stream(packed: PackedByteArray, raw_size: int) -> void:
	if st_net.is_empty() and _net_wait.is_empty():
		_on_stream(packed, raw_size)
		return
	var now := float(Time.get_ticks_msec())
	var at := now
	if not st_net.is_empty():
		at += randf() * float(st_net[0])
		if fmod(now, float(st_net[1])) < 120.0:
			at += float(st_net[2]) * randf_range(0.5, 1.0)
	_net_last = maxf(_net_last, at)
	_net_wait.append([_net_last, packed, raw_size])


func _on_stream(packed: PackedByteArray, raw_size: int) -> void:
	# noted put on or not: a silence of the host is told from words that do not fit
	var now := Time.get_ticks_msec()
	if _sw_heard_at > 0:
		if now - _sw_heard_at > HM_GAP_MS:
			_sw_gap_end_at = now
		_sw_gaps.append(now - _sw_heard_at)
		if _sw_gaps.size() > HM_GAPS_N:
			_sw_gaps.remove_at(0)
	_sw_heard_at = now
	if not replay_on:
		# paused: the words are not put on, but their rows' fixed fields are kept for when replay is back
		var dq: Variant = mp.unpack(packed, raw_size) if _sw_quiet else null
		if dq is Dictionary and _sw_expand(dq):
			_sw_keep_stats(dq)
		else:
			_sw_seqs.clear()
	else:
		var tu := Time.get_ticks_usec()
		# our own frame stood this long (a hitch here): when in it the word came is not known
		var stood := _sw_tick_us > 0 and tu - _sw_tick_us > maxf(ST_STALL_US, 3.0 * _sw_frame_avg)
		# a hitch inside the network poll itself (a message that builds things): the words that came
		# during it are handed over in the frame after
		stood = stood or (_sw_stall_us > 0 and tu - _sw_stall_us < ST_STALL_US)
		# our own frame was long (not a hitch): the word may have come early in it. Its lateness for the buffer
		# counts from a usual frame on, our slow frames are not the link's lateness
		var extra := 0.0
		if _sw_tick_us > 0 and _sw_frame_avg > 0.0:
			extra = maxf(float(tu - _sw_tick_us) - 1.5 * _sw_frame_avg, 0.0) / 1000.0
		_sw_pending.append([packed, raw_size, float(tu) / 1000.0, stood, extra])


func _sw_tick() -> void:
	var t0 := Time.get_ticks_usec()
	var dt_ms := 0.0
	if _sw_tick_us > 0:
		var fr := float(t0 - _sw_tick_us)
		dt_ms = fr / 1000.0
		if fr > maxf(ST_STALL_US, 3.0 * _sw_frame_avg):
			_sw_stall_us = t0
		# a hitch counts as at most 2 usual frames (loading after the join must not make every frame "usual")
		_sw_frame_avg = minf(fr, 33000.0) if _sw_frame_avg <= 0.0 else _sw_frame_avg + (minf(fr, 2.0 * _sw_frame_avg + 1000.0) - _sw_frame_avg) * 0.02
	_sw_tick_us = t0
	var now := Time.get_ticks_msec()
	if now - _sw_ask_at >= 5000 and mp.linked():
		_sw_ask_at = now
		mp.to_host(&"_rx_belt_stream_ask", [true])
	if _map_due():
		_map_paths()
	if _sw_map_full or not _sw_map_touch.is_empty() or not _sw_map_gone.is_empty():
		_sw_map()
	if _off_min != INF:
		_motion.clock_step(_off_min + buffer_ms, dt_ms)
	_sw_shown_now.clear()
	_pending.clear()   # words of the other kind, until the host has our ask
	while not _sw_pending.is_empty():
		var pr: Array = _sw_pending.pop_front()
		_sw_unpack(pr[0], pr[1], pr[2], pr[3], pr[4])
	if not _sw_queue.is_empty() or not _sw_rest.is_empty():
		var ta := Time.get_ticks_usec()
		_sw_apply_t0 = ta
		var disp := _sw_disp()
		# (script) one budget for all word work of the frame (the rest of a word and new words); a word goes on
		# over as many frames as it needs. Further behind than ST_LAG_OK: a bigger budget
		_sw_core_us = 0
		if _sw_script:
			var due := float(_sw_rest[6]) if not _sw_rest.is_empty() else (float(_sw_queue[0][0]) if not _sw_queue.is_empty() else disp)
			var lag := disp - due
			# fewer frames a second get a bigger budget each: the same word work per second
			var base := int(ST_APPLY_US * clampf(_sw_frame_avg / ST_FRAME_REF_US, 1.0, ST_SLOW_MAX))
			_sw_budget = base if lag <= ST_LAG_OK else int(base * minf(lag / ST_LAG_OK, 4.0))
		if not _sw_rest.is_empty():
			_sw_apply_rest(_sw_rest)
		while _sw_rest.is_empty() and not _sw_queue.is_empty() and float(_sw_queue[0][0]) <= disp:
			if _sw_script and Time.get_ticks_usec() - ta > _sw_budget:
				break   # the next frame
			var w: Array = _sw_queue.pop_front()
			_sw_apply(w[1], disp, float(w[0]))
		# still far behind (a very slow PC, a long frame): the oldest words go unread, newer ones have
		# those belts again
		var skip := 0
		while skip < _sw_queue.size() - 1 and (_sw_queue.size() - skip > 400 or float(_sw_queue[skip][0]) < disp - ST_BEHIND_MAX_MS):
			if not _sw_queue[skip][1].has("only"):   # else read before, and newer ones since
				_sw_keep_stats(_sw_queue[skip][1])
			skip += 1
		if skip > 0:
			_sw_queue = _sw_last_words(skip) + _sw_queue.slice(skip)
		mp.perf("belts.sw.apply", Time.get_ticks_usec() - ta)
	if not _sw_defer.is_empty():
		_sw_defer_tick()
	if not _sw_local.is_empty() or not _sw_bd.is_empty():
		_sw_locals_tick(now)
	if not _sw_await.is_empty():
		_sw_check_shown(now)
	if _sw_script and is_instance_valid(table):
		var tt := Time.get_ticks_usec()
		table.tick(_sw_disp())
		if st_glide:
			table.look_ahead(_sw_queue, _sw_disp(), _motion.told_gap() + 10.0, _sw_path_of, _sw_downs_of)
		_us["tick"] += Time.get_ticks_usec() - tt
	var to := Time.get_ticks_usec()
	_recheck_outlets()
	_sw_health(now)
	_us["misc"] += Time.get_ticks_usec() - to
	if _sw_script:
		for part in _us:
			mp.perf("belts.sw." + part, _us[part])
			_us[part] = 0
	if not replay_on:
		return   # the health watch just turned it off
	if now - _sw_counts_at >= 1000:
		_sw_counts_at = now
		var r0: Variant = _any_run()
		if _sw_script and is_instance_valid(table):
			sw_eased = table.eased
			sw_snapped = table.snapped
		elif r0 != null and (r0 as Object).has_method("np_stream_counts"):
			var parts := str(r0.call("np_stream_counts")).split(" ")
			if parts.size() == 2:
				if _sw_eased0 < 0:
					_sw_eased0 = int(parts[0])
					_sw_snapped0 = int(parts[1])
				sw_eased = int(parts[0]) - _sw_eased0
				sw_snapped = int(parts[1]) - _sw_snapped0
	mp.perf("belts.stream", Time.get_ticks_usec() - t0)


# A belt that came to rest is said once and then not for 2 s or more. Of the words passed over, those with the last
# news of a belt are still read, for these belts only.
func _sw_last_words(skip: int) -> Array:
	var later := {}
	for w in _sw_queue.slice(skip):
		later.merge(w[1].get("ix", {}))
	var out: Array = []
	for j in range(skip - 1, -1, -1):
		var d: Dictionary = _sw_queue[j][1]
		var only := {}
		for kid in d.get("ix", {}):
			if not later.has(kid) and (not d.has("only") or d["only"].has(kid)):
				only[kid] = true
				later[kid] = true
		if not only.is_empty():
			d["only"] = only
			out.push_front(_sw_queue[j])
	return out


func _sw_map() -> void:
	_sw_depth.clear()
	_after_belt.clear()
	var keys: Array = _paths.keys()
	if _sw_map_full:
		_sw_hp.clear()
	else:
		for k in _sw_map_gone:
			if _st_kids.has(k):
				_sw_hp.erase(_st_kid(k))
		keys = _sw_map_touch.keys()
	_sw_map_full = false
	_sw_map_touch.clear()
	_sw_map_gone.clear()
	for k in keys:
		var p: Variant = _paths.get(k)
		if not is_instance_valid(p):
			continue
		_sw_hp[_st_kid(k)] = p
		if is_instance_valid(table):
			table.reshape(p)
		# our own items our belts catch (the guest's throws)
		if p.has_signal("caught") and int((p as Node).get_meta("np_sw_watch", 0)) != get_instance_id():
			(p as Node).set_meta("np_sw_watch", get_instance_id())
			p.caught.connect(_sw_on_caught.bind(p))


# our belt caught an item of ours (only ours fly here: the host's are puppets): the row our
# core made stays, standing, until the host's row for that item comes (word "bd")
func _sw_on_caught(rb: Node, path: Node) -> void:
	if not replay_on or not is_instance_valid(rb) or not rb.has_meta("mp_id") or not is_instance_valid(path):
		return
	var q: Variant = path.run.get("last_seq")
	if q == null:
		return
	if not _is_row_of(path.run, int(q), rb):
		return
	if int(q) < ST_LOCAL_SEQ:
		# (script replay) a game without set_next_seq numbered it among the host's rows: our own number
		q = _sw_renumber(path, int(q))
		if int(q) < 0:
			return
	_sw_local[int(q)] = [int(rb.get_meta("mp_id")), path, Time.get_ticks_msec()]
	sw_local += 1
	if not _sw_hidden(path):
		_sw_wake(path.run, true, bool(path.run.awake))
	if _sw_script and is_instance_valid(table):
		# drawn from this frame on (the item is gone from the screen now)
		var run: Variant = path.run
		var i := _row_of(run, int(q))
		if i >= 0:
			table.add_local(path, int(q), float(run.s_of(i)), int(run.kind_of(i)), int(run.strands_of(i)),
				float(run.side_of(i)), float(run.lift_of(i)), maxf(float(run.speed_of(i)), 0.0),
				maxf(float(run.row_room(i)), 0.0), _sw_disp())


# Our core's row `q` (newest first) put in again with our own number from ST_LOCAL_SEQ on, same
# spot and fields; the new number, -1 if it is not there.
func _sw_renumber(path: Node, q: int) -> int:
	var run: Variant = path.run
	var i := _row_of(run, q)
	if i < 0:
		return -1
	var st := _row_fields(run, i)
	var s := float(run.s_of(i))
	var v := float(run.speed_of(i))
	_sw_local_next += 1
	_rm_row(run, i)
	_sw_put(run, i, s, v, _sw_local_next, st, not _sw_hidden(path))
	return _sw_local_next


# what _sw_stat has of a host's row, out of our core's
func _row_fields(run: Variant, i: int) -> Array:
	var stv: Variant = run.state_of(i)
	return [int(run.kind_of(i)), int(run.strands_of(i)), int(run.needle_of(i)), float(run.gap_of(i)),
		float(run.reach_of(i)), float(run.side_of(i)), float(run.lift_of(i)), stv if stv is Dictionary else {}]


# the row with number `q` on this run, looked for from the back; -1: not there
func _row_of(run: Variant, q: int) -> int:
	var f := int(run.first())
	for i in range(f + int(run.count()) - 1, f - 1, -1):
		if int(run.seq_of(i)) == q:
			return i
	return -1


func _sw_locals_tick(now: int) -> void:
	for q in _sw_local.keys():
		var e: Array = _sw_local[q]
		var gone: bool = now - int(e[2]) > ST_LOCAL_MS or not is_instance_valid(e[1])
		if not gone and _sw_bd.has(int(e[0])) and _sw_shown_now.has(int(_sw_bd[int(e[0])][0])):
			gone = true   # the host's row for it is shown now (this frame)
		if not gone and _sw_script and is_instance_valid(table):
			_sw_follow_local(int(q), e)
		if gone:
			_sw_local.erase(q)
			if _sw_script and is_instance_valid(table):
				table.taken(int(q))
			var p: Variant = e[1]
			if is_instance_valid(p):
				_rm_row(p.run, _row_of(p.run, int(q)))
	for id in _sw_bd.keys():
		if now - int(_sw_bd[id][1]) > ST_LOCAL_MS:
			_sw_bd.erase(id)


# Our core has passed one of ours on over a joint: drawn there from now on, the next belt may get no word for a while.
func _sw_follow_local(q: int, e: Array) -> void:
	var from := (e[1] as Node)
	if _row_of(from.run, q) >= 0:
		return
	for k in _down.get(_key_of(from), []):
		var p: Variant = _paths.get(k)
		var i := _row_of(p.run, q) if is_instance_valid(p) else -1
		if i < 0:
			continue
		e[1] = p
		table.taken(q)
		table.add_local(p, q, float(p.run.s_of(i)), int(p.run.kind_of(i)), int(p.run.strands_of(i)), float(p.run.side_of(i)),
			float(p.run.lift_of(i)), maxf(float(p.run.speed_of(i)), 0.0), maxf(float(p.run.row_room(i)), 0.0), _sw_disp())
		return


func _sw_check_shown(now: int) -> void:
	var ps: Variant = mp.world_sync.get("props_sync") if mp.world_sync != null else null
	for q in _sw_await.keys():
		var w: Array = _sw_await[q]
		if _sw_shown_now.has(int(q)):
			_sw_await.erase(q)
			sw_shown += 1
			if is_instance_valid(ps) and ps.has_method("rp_row_shown"):
				ps.call("rp_row_shown", int(w[0]))
		elif now - int(w[1]) > 3000:
			_sw_await.erase(q)


func _sw_clock(off: float) -> void:
	_off_ring.append(off)
	if _off_ring.size() > 120:
		_off_ring.pop_front()
	var was := _off_min
	_off_min = INF
	for o in _off_ring:
		_off_min = minf(_off_min, float(o))
	if was != INF and _off_min > was:
		_off_min = minf(_off_min, was + 1.0)   # the way got slower: follow it slowly, no jump back
		_off_ring[_off_ring.size() - 1] = maxf(off, _off_min)


# How far behind the host's clock we draw: words go on when their step's time comes, and that must be after
# they came. With st_glide Motion.behind_ms says it. Without: the lateness percentile plus a little, the
# first ST_BUF_WARM words set it, after that it moves by at most ST_BUF_UP / ST_BUF_DOWN ms per word: a jump
# up would turn our clock back (rows going backwards), a quick way down runs it fast (rows hurrying).
const ST_JITTER_MS := 30.0
const ST_EASE_MAX := 0.20    # our core glides small corrections (np_stream_ease)
const ST_EASE_S := 0.08
const ST_BUF_WARM := 60
const ST_BUF_UP := 0.05
const ST_BUF_DOWN := 0.05
const ST_BUF_FAR := 15.0     # ms over what is needed: the way down goes 3x as quick
var _sw_buf_n := 0

func _sw_buffer(late: float) -> void:
	_sw_late.append(late)
	# about 10 s of words, so a join's or a freeze's hitch is forgotten
	var most := 200 if st_glide else 600
	if _sw_late.size() > most:
		_sw_late = _sw_late.slice(_sw_late.size() - most)
	var ls := _sw_late.duplicate()
	ls.sort()
	# p99 on a jittery link (p99 - p50 over ST_JITTER_MS), else p95
	var p50 := float(ls[int(ls.size() * 0.5)])
	var p99 := float(ls[mini(ls.size() - 1, int(ls.size() * 0.99))])
	var pct := 0.99 if p99 - p50 > ST_JITTER_MS else 0.95
	var late_p := float(ls[mini(ls.size() - 1, int(ls.size() * pct))])
	if st_glide:
		# the clock itself changes softly (Motion.clock_step), so this can say at once what is needed:
		# the lateness and enough time to know the next word or two
		buffer_ms = _motion.behind_ms(late_p)
		return
	var want := clampf(late_p + ST_BUF_MARGIN, ST_BUF_MIN, ST_BUF_MAX)
	_sw_buf_n += 1
	if _sw_buf_n <= ST_BUF_WARM:
		buffer_ms = want
	else:
		# far above what is needed (a burst of late words, our own hitch): down 3x as quick
		var down := ST_BUF_DOWN * (3.0 if buffer_ms - want > ST_BUF_FAR else 1.0)
		buffer_ms += clampf(want - buffer_ms, -down, ST_BUF_UP)


# A word that came: decoded at once (when it came is the clock), put on when its time comes.
func _sw_unpack(packed: PackedByteArray, raw_size: int, arrived: float, stood: bool, extra: float) -> void:
	var t_dec := Time.get_ticks_usec()
	var data: Variant = mp.unpack(packed, raw_size)
	mp.perf("belts.decode", Time.get_ticks_usec() - t_dec)
	if not (data is Dictionary):
		return
	var d: Dictionary = data
	var q := int(d.get("q", -1)) if d.get("q") is int else -1
	var host_ms := float(d.get("ms", -1)) if d.get("ms") is int else -1.0
	if q < 0 or host_ms < 0.0:
		return
	if _sw_q >= 0 and q <= _sw_q:
		if q < _sw_q - 100000:
			_sw_q = -1   # the host started counting again (a new session on its side)
		else:
			sw_old += 1
			return       # from before the stream started over
	if not _sw_expand(d):
		_sw_resync()
		return
	if _sw_q >= 0 and q > _sw_q + 1:
		sw_lost += q - _sw_q - 1
	_sw_q = q
	_sw_clock(arrived - host_ms)
	var at := float(d.get("at", host_ms)) if (d.get("at") is float or d.get("at") is int) else host_ms
	at = clampf(at, host_ms - 1000.0, host_ms)
	at = maxf(at, _sw_at_last)   # never before a word already queued
	_sw_at_last = at
	_motion.note_gap(int(d["gp"]) if d.get("gp") is int else 0, Time.get_ticks_msec())
	if not stood:
		_sw_buffer(arrived - at - _off_min - extra)
	# what an item became: at once (the copy waits for its row, whenever that is shown)
	var tnow := Time.get_ticks_msec()
	var bdv: Variant = d.get("bd")
	if bdv is Array:
		for pair in bdv:
			if pair is Array and (pair as Array).size() == 2 and pair[0] is int and pair[1] is int:
				if not _sw_bd.has(int(pair[0])):
					_sw_bd[int(pair[0])] = [int(pair[1]), tnow]
					_sw_await[int(pair[1])] = [int(pair[0]), tnow]
	if _sw_script:
		d["ix"] = Motion.index_word(d)
	_sw_queue.append([at, d])


# A row's fixed fields (null: not here). The cache has two generations, so that it can shrink without
# rows on a belt losing theirs: one found in the old generation moves to the new.
func _sw_stat_of(q: int) -> Variant:
	var st: Variant = _sw_stat.get(q)
	if st == null:
		st = _sw_stat_old.get(q)
		if st != null:
			_sw_stat[q] = st
	return st


# A word that is not put on: its rows' fixed fields are kept all the same, they come only in a row's
# first word on a belt.
func _sw_keep_stats(d: Dictionary) -> void:
	var states: Dictionary = d["st"] if d.get("st") is Dictionary else {}
	var iv: Variant = d.get("i")
	var gv: Variant = d.get("g")
	if not (iv is PackedInt32Array and gv is PackedFloat32Array):
		return
	var ints: PackedInt32Array = iv
	var gs: PackedFloat32Array = gv
	var a := 0
	var c := 0
	while a + 4 <= ints.size():
		var n := ints[a + 1]
		var nst := ints[a + 3]
		a += 4
		if n < 0 or nst < 0 or a + n + nst * 4 > ints.size() or c + nst * 4 > gs.size():
			return
		var base := a
		a += n
		for j in nst:
			var k := ints[a]
			if k >= 0 and k < n:
				var sq := ints[base + k]
				var had: Variant = _sw_stat_of(sq)
				if had != null and had[1] != ints[a + 2] and is_instance_valid(table):
					table.grown(sq, ints[a + 2])
					_sw_grew[sq] = true
				_sw_stat[sq] = [ints[a + 1], ints[a + 2], ints[a + 3], gs[c], gs[c + 1], gs[c + 2], gs[c + 3],
					states[sq] if states.get(sq) is Dictionary else {}]
			a += 4
			c += 4


# the host's clock as we draw it (host ms)
func _sw_disp() -> float:
	if st_glide and _motion.off != INF:
		return float(Time.get_ticks_usec()) / 1000.0 - _motion.off
	return float(Time.get_ticks_usec()) / 1000.0 - _off_min - buffer_ms


# the later words' spots for this belt, null when it is not shown that way
var st_glide := true          # test tools only (dev/mp_lagtest.gd): false = no aiming ahead
var _motion := Motion.new()

func _sw_aims(path: Node, seqs: PackedInt32Array, flags: int, disp: float) -> Variant:
	if not st_glide or (flags & 4) == 0:
		return null
	var key := _key_of(path)
	return Motion.future(_sw_queue, _st_kid(key), seqs, disp, _sw_after_belt(key, path))


func _sw_path_of(kid: int) -> Variant:
	return _sw_hp.get(kid)


func _sw_downs_of(kid: int) -> Array:
	var p: Variant = _sw_hp.get(kid)
	return _sw_after_belt(_key_of(p), p) if is_instance_valid(p) else []


# the belts a row of this one can be on soon: [[number, where it starts in this belt's s], ...], nearest first
const AFTER_M := 6.0          # a row at 5 m/s goes this far in more than a second
var _after_belt := {}         # belt key -> that list (cleared with the map)

func _sw_after_belt(key: String, path: Node) -> Array:
	var got: Variant = _after_belt.get(key)
	if got is Array:
		return got
	var out: Array = []
	var seen := {key: true}
	var line: Array = [[key, float(path.run.length())]]
	var i := 0
	while i < line.size() and out.size() < 24:
		var e: Array = line[i]
		i += 1
		for k in (_down.get(e[0], []) as Array):
			if seen.has(k):
				continue
			seen[k] = true
			out.append([_st_kid(k), e[1]])
			var p: Variant = _paths.get(k)
			if is_instance_valid(p) and float(e[1]) - float(line[0][1]) < AFTER_M:
				line.append([k, float(e[1]) + float(p.run.length())])
	_after_belt[key] = out
	return out


func _sw_apply(d: Dictionary, disp: float, due: float) -> void:
	sw_words += 1
	applied += 1
	_sw_word_at = Time.get_ticks_msec()
	var host_ms := float(d.get("ms", 0))
	var stv: Variant = d.get("st")
	var states: Dictionary = stv if stv is Dictionary else {}
	var iv: Variant = d.get("i")
	var sv: Variant = d.get("s")
	var vv: Variant = d.get("v")
	var rv: Variant = d.get("r")
	var gv: Variant = d.get("g")
	var lv: Variant = d.get("l")
	if not (iv is PackedInt32Array and sv is PackedFloat32Array and vv is PackedFloat32Array \
	and rv is PackedFloat32Array and gv is PackedFloat32Array and lv is PackedFloat32Array):
		return
	var ints: PackedInt32Array = iv
	var ss: PackedFloat32Array = sv
	var vs: PackedFloat32Array = vv
	var rs: PackedFloat32Array = rv
	var gs: PackedFloat32Array = gv
	var ls: PackedFloat32Array = lv
	var me_at: Variant = _me_at()
	var a := 0     # in ints
	var b := 0     # in s / v / r
	var c := 0     # in g
	var e := 0     # in l
	var todo: Array = []   # [path, seqs, offset in s / v / r, ago, keep, flags, near our player]
	while a + 4 <= ints.size():
		var kid := ints[a]
		var n := ints[a + 1]
		var flags := ints[a + 2]
		var nst := ints[a + 3]
		a += 4
		if n < 0 or nst < 0 or a + n + nst * 4 > ints.size() or b + n > ss.size() or b + n > vs.size() \
		or b + n > rs.size() or c + nst * 4 > gs.size() or e + 2 > ls.size():
			return   # a broken word: nothing more of it
		var seqs := ints.slice(a, a + n)
		a += n
		for j in nst:
			var k := ints[a]
			if k >= 0 and k < n and not d.has("only"):
				var sq := seqs[k]
				var had: Variant = _sw_stat_of(sq)
				if had != null and had[1] != ints[a + 2] and is_instance_valid(table):
					table.grown(sq, ints[a + 2])
					_sw_grew[sq] = true
				_sw_stat[sq] = [ints[a + 1], ints[a + 2], ints[a + 3], gs[c], gs[c + 1], gs[c + 2], gs[c + 3],
					states.get(sq, {}) if states.get(sq) is Dictionary else {}]
			a += 4
			c += 4
		var lead := ls[e]
		var cap := ls[e + 1]
		e += 2
		var p: Variant = _sw_hp.get(kid) if not d.has("only") or d["only"].has(kid) else null
		if is_instance_valid(p) and (p as Node).is_inside_tree():
			var ago: float
			var keep: float
			if (flags & 4) != 0:
				# the core's state at the host's last step of this belt: drawn from that moment on,
				# at most the step's length and st_slack
				ago = maxf((disp - (host_ms - lead * 1000.0)) / 1000.0, 0.0)
				keep = cap + st_slack - ago
			else:
				ago = maxf((disp - host_ms) / 1000.0, 0.0)
				keep = cap if cap > 0.5 else ST_KEEP_FAR
			todo.append([p, seqs, b, ago, keep, flags, me_at != null and _near_pick(p, me_at)])
		b += n
	if _sw_script and todo.size() > 1:
		todo = _sw_down_first(todo)
	# rows our player took off any of these belts first: a row picked at a belt's end can be on the next belt
	# in this word (the host moved it before it heard of the pick-up)
	var tl := Time.get_ticks_usec()
	for t in todo:
		if _sw_script and not t[6]:
			# only our player takes rows, and only near it: no list kept for the others
			_sw_after.erase((t[0] as Node).get_instance_id())
			continue
		_sw_lost_rows(t[0])
	_us["lost"] += Time.get_ticks_usec() - tl
	_sw_apply_rest([todo, 0, ss, vs, rs, disp, due, d])


# The belts of a word, from todo[w[1]] on: (script) at most _sw_budget of this frame's word work, the rest the
# next frame.
# w: [todo, next index, ss, vs, rs, display clock the word was begun at, display clock it was due at, the word]
const ST_APPLY_US := 800
const ST_LAG_OK := 30.0        # ms behind the display clock that the budget stays as it is
const ST_FRAME_REF_US := 6944.0  # the frame the budget is made for (144 fps)
const ST_SLOW_MAX := 8.0         # a slow PC's budget at most this many times
const ST_BEHIND_MAX_MS := 750.0  # due words older than this go unread
const ST_CORE_FRAME_US := 250    # (script) usec a frame for cores of belts away from our player
var _sw_core_us := 0           # usec of this frame's word work on cores of belts away from our player
var _sw_budget := ST_APPLY_US  # usec of word work this frame
var _no_locals: Array = []     # (read only)
var _idents: Array = []       # n -> PackedInt32Array 0 .. n-1 (read only)

# A word's belts the last belt of each line first (by belts to the line's end): a row the host moved from A
# onto the next belt B goes from A's list to B's when B's part comes. With A first and B a frame or two later
# (the word spread over frames) the row waited at A's end in between and then jumped on.
var _sw_depth := {}           # path instance id -> belts after it to its line's end (cleared with the map)
const ST_DEPTH_MAX := 63

func _sw_depth_of(p: Node) -> int:
	var id := p.get_instance_id()
	var dv: Variant = _sw_depth.get(id)
	if dv != null:
		return int(dv)
	# walk down, then fill the walked belts (a loop of belts ends at ST_DEPTH_MAX)
	var walk: Array = [p]
	var cur: Node = p
	var base := 0
	while walk.size() <= ST_DEPTH_MAX:
		var dn: Variant = cur.get("downstream")
		if not is_instance_valid(dn) or dn == cur or not ("run" in dn):
			break
		var known: Variant = _sw_depth.get((dn as Node).get_instance_id())
		if known != null:
			base = int(known) + 1
			break
		if walk.has(dn):
			break   # a loop
		walk.append(dn)
		cur = dn
	for j in walk.size():
		_sw_depth[(walk[j] as Node).get_instance_id()] = mini(base + walk.size() - 1 - j, ST_DEPTH_MAX)
	return int(_sw_depth[id])


func _sw_down_first(todo: Array) -> Array:
	var buckets: Array = []
	buckets.resize(ST_DEPTH_MAX + 1)
	var top := 0
	for t in todo:
		var p: Variant = t[0]
		var dpt := _sw_depth_of(p) if is_instance_valid(p) else 0
		if buckets[dpt] == null:
			buckets[dpt] = []
		(buckets[dpt] as Array).append(t)
		top = maxi(top, dpt)
	var out: Array = []
	for k in top + 1:
		if buckets[k] != null:
			out.append_array(buckets[k])
	return out


func _sw_ident(n: int) -> PackedInt32Array:
	while _idents.size() <= n:
		var a := PackedInt32Array()
		a.resize(_idents.size())
		for k in a.size():
			a[k] = k
		_idents.append(a)
	return _idents[n]


var _sw_rest: Array = []      # a word not done yet (w), its belts go on before any later word
var _sw_apply_t0 := 0         # usec this frame's word work began


func _sw_apply_rest(w: Array) -> void:
	var todo: Array = w[0]
	var ss: PackedFloat32Array = w[2]
	var vs: PackedFloat32Array = w[3]
	var rs: PackedFloat32Array = w[4]
	var disp := _sw_disp()
	var i := int(w[1])
	# begun in an earlier frame: the same moments on the display clock (t0 / until stay)
	var dd := maxf((disp - float(w[5])) / 1000.0, 0.0) if i > 0 else 0.0
	var tb_ok := _sw_script and is_instance_valid(table)
	var tbv: Variant = table   # untyped: a direct call
	var now := Time.get_ticks_msec()
	while i < todo.size():
		var t: Array = todo[i]
		i += 1
		var p: Variant = t[0]
		if not is_instance_valid(p) or not (p as Node).is_inside_tree():
			continue
		var seqs: PackedInt32Array = t[1]
		var n := seqs.size()
		var near: bool = t[6]
		# a belt away from our player whose core is not due (or this frame's core work is used up and its core
		# was made the host's lately): only the table, when every row of the word is plain (fields known, not
		# taken, no catch of ours anywhere)
		var fast := tb_ok and n > 0 and not near and _sw_local.is_empty()
		if fast:
			var age := now - int(_sw_core_due.get((p as Node).get_instance_id(), -100000))
			fast = age < ST_CORE_MS or (_sw_core_us >= ST_CORE_FRAME_US and age < ST_CORE_FORCE_MS)
		if fast:
			var tk := not _taken.is_empty()
			var su := not _sw_suspect.is_empty()
			for q in seqs:
				if (not _sw_stat.has(q) and _sw_stat_of(q) == null) or (tk and _taken.has(q)) or (su and _sw_suspect.has(q)):
					fast = false
					break
		if fast:
			var tf := Time.get_ticks_usec()
			var ago := float(t[3]) + dd
			var keep := float(t[4]) - dd
			tbv.put(p, seqs, _sw_ident(n), ss, vs, rs, int(t[2]), disp - ago * 1000.0, disp + keep * 1000.0, disp, _no_locals,
				_sw_aims(p, seqs, int(t[5]), disp))
			for q in seqs:
				_sw_shown_now[q] = true
			_us["put"] += Time.get_ticks_usec() - tf
			_sw_hold_as_host(p, int(t[5]), float(p.run.length()), ss, vs, rs, int(t[2]))
		else:
			var tb := Time.get_ticks_usec()
			_sw_belt(p, seqs, ss, vs, rs, int(t[2]), float(t[3]) + dd, float(t[4]) - dd, near, int(t[5]))
			if _sw_core_last and not near:
				_sw_core_us += Time.get_ticks_usec() - tb
		var tl := Time.get_ticks_usec()
		_sw_deck(p, int(t[5]))
		_us["deck"] += Time.get_ticks_usec() - tl
		# the frame's budget used up: the rest of the word next frame (_sw_tick raises the budget when the words
		# fall behind)
		if _sw_script and i < todo.size() and tl - _sw_apply_t0 > _sw_budget:
			w[1] = i
			_sw_rest = w
			return
	_sw_rest = []
	var nzv: Variant = (w[7] as Dictionary).get("nz")
	if nzv is PackedInt32Array:
		_sw_empty_others(nzv)
	if _sw_stat.size() > ST_STAT_GEN and now - _sw_stat_turned >= ST_STAT_GEN_MS:
		_sw_stat_old = _sw_stat
		_sw_stat = {}
		_sw_stat_turned = now


# a belt the host has nothing on has nothing here either (once in ST_FAR_WORDS words)
func _sw_empty_others(nz: PackedInt32Array) -> void:
	var has := {}
	for kid in nz:
		has[kid] = true
	var empty := PackedInt32Array()
	var none := PackedFloat32Array()
	for kid in _sw_hp:
		if has.has(kid):
			continue
		var p: Variant = _sw_hp[kid]
		if is_instance_valid(p) and int(p.run.count()) > 0:
			_sw_belt(p, empty, none, none, none, 0, 0.0, ST_KEEP_FAR, false, 0)


func _sw_list(run: Variant) -> PackedInt32Array:
	return run.seqs() if int(run.count()) > 0 else PackedInt32Array()


# One belt of a word: our core's rows made the host's (by number, in the host's order), and the
# host's motion of each handed to the table (script) or our core.
func _sw_belt(path: Node, seqs: PackedInt32Array, ss: PackedFloat32Array, vs: PackedFloat32Array,
		rs: PackedFloat32Array, b: int, ago: float, keep: float, near_me: bool, flags: int,
		core_only := false) -> void:
	var run: Variant = path.run
	var id := path.get_instance_id()
	if not core_only:
		_sw_defer.erase(id)   # a newer word for this belt
	var script := _sw_script
	var tp := Time.get_ticks_usec()
	if not script:
		if not _sw_held.has(id):
			_sw_held[id] = [path, bool(run.end_held)]
		if not bool(run.end_held):
			run.set_end_held(true)   # nothing goes over an end by itself here
	var n := seqs.size()
	var now := Time.get_ticks_msec()
	# (script) our core's rows of a belt away from our player are made the host's at most every ST_CORE_MS
	# (nobody aims at them; the table draws them from every word); near it every word
	var core_now := true
	if script and not near_me and n > 0:
		var age := now - int(_sw_core_due.get(id, -100000))
		core_now = age >= ST_CORE_MS and (_sw_core_us < ST_CORE_FRAME_US or age >= ST_CORE_FORCE_MS)
		if core_now:
			_sw_core_due[id] = now
	_sw_core_last = core_now
	if not script:
		_sw_lost_rows(path)
	# our core's list, only read when it is used
	var got := core_now or not _sw_local.is_empty()
	var ours := _sw_list(run) if got else PackedInt32Array()
	# the host's rows we put in: not one our player has just taken off, not one we know nothing of
	var want := PackedInt32Array()
	var want_k := PackedInt32Array()
	for k in n:
		var q := seqs[k]
		if _taken.has(q) and now - int(_taken[q]) < TAKEN_MS:
			continue
		if script and _sw_suspect.has(q):
			if now - int(_sw_suspect[q]) < ST_SUSPECT_MS:
				continue
			_sw_suspect.erase(q)
		if not _sw_stat.has(q) and _sw_stat_of(q) == null:
			if not got:
				got = true
				ours = _sw_list(run)
			if not ours.has(q):
				sw_nostat += 1
				_hm_now[4] += 1
				continue
		want.append(q)
		want_k.append(k)
	var locals := PackedInt32Array()
	if not _sw_local.is_empty():
		for q in ours:
			if _sw_local.has(q):
				var e: Array = _sw_local[q]
				var hb: Variant = _sw_bd.get(int(e[0]))
				# it goes in the frame the host's row for it is shown, not before
				var done: bool = hb is Array and (seqs.has(int(hb[0])) or _sw_shown_now.has(int(hb[0])))
				e[1] = path   # our core may have passed it on over a joint
				if not done:
					locals.append(q)
	var length := float(run.length())
	var hi := maxf(length - ST_END_MARGIN, 0.0)
	if script and _sw_hold_as_host(path, flags, length, ss, vs, rs, b + want_k[0] if not want.is_empty() else -1):
		hi = maxf(length - 0.005, 0.0)   # held: our core passes nothing on, the front row at the host's spot
	# (script) our core's s_of is its spot at its last step, `dt0` ago (the game's drawer and the pick-up carry
	# it on from there): rows go in, and are compared, at the host's spot at that moment, else every row we put
	# in is drawn up to a step's way ahead
	var dt0 := -1.0
	if script and core_now and ours.size() + want.size() > 0:
		dt0 = maxf(float(run.lead_seconds(Engine.get_physics_interpolation_fraction(), mp.belt_tick())), 0.0)
		if dt0 > ST_STEP_MAX:
			dt0 = 0.0   # not stepping now (asleep): it stands where it is put
	var deferred := false
	if st_defer > 0 and not core_only and near_me and dt0 > ST_DEFER_DT:
		_sw_defer[id] = [path, seqs, ss, vs, rs, b, ago, keep, near_me, _sw_disp(), flags]
		deferred = true
	# where each wanted row is drawn now on the host's motion (no glide), its speed
	var tgt := PackedFloat32Array()
	var tv := PackedFloat32Array()
	# (st_ins_now) where a row goes IN: the host's spot now. A row put in moves at our core's next step only
	# from the moment it went in; compared (tgt) still at our core's last step, as s_of is
	var tin := tgt
	var ins_now := st_ins_now and dt0 > 0.0
	# (st_ins_step) a row put in skips our core's next step: in one full step ahead of the
	# host's spot at our core's last step, it is at the host's spot after that step
	var ins_step := st_ins_step and not ins_now and dt0 >= 0.0 and core_now
	var step_s := float(run.last_dt) if ins_step else 0.0
	if core_now:
		tgt.resize(want.size())
		tv.resize(want.size())
		if ins_now or ins_step:
			tin = PackedFloat32Array()
			tin.resize(want.size())
	for wj in (want.size() if core_now else 0):
		var k := want_k[wj]
		var v := vs[b + k]
		var s_host := ss[b + k]
		if v > 0.0:
			if dt0 >= 0.0:
				var room := rs[b + k]
				if room > 0.0:
					var lead0 := minf(ago, ago + keep) - dt0
					s_host += v * lead0 if lead0 < 0.0 else minf(v * lead0, room)
			else:
				s_host += minf(v * minf(ago, ago + keep), maxf(rs[b + k], 0.0))
		tgt[wj] = s_host
		tv[wj] = v
		if ins_now:
			tin[wj] = ss[b + k] + (minf(v * maxf(minf(ago, ago + keep), 0.0), maxf(rs[b + k], 0.0)) if v > 0.0 else 0.0)
		elif ins_step:
			tin[wj] = s_host + (minf(v * step_s, maxf(rs[b + k] - (s_host - ss[b + k]), 0.0)) if v > 0.0 else 0.0)
	if not ins_now and not ins_step:
		tin = tgt
	var tq := Time.get_ticks_usec()
	_us["want"] += tq - tp
	if script and not core_only and is_instance_valid(table):
		# the table first: what is drawn; an item waiting for its row goes this frame
		var disp := _sw_disp()
		var la: Array = []
		if not locals.is_empty():
			# our own catches move on our core: drawn from where it draws them now, at its speed
			var dt1 := float(run.lead_seconds(Engine.get_physics_interpolation_fraction(), mp.belt_tick()))
			var f1 := int(run.first())
			for i in range(f1, f1 + int(run.count())):
				var q := int(run.seq_of(i))
				if locals.has(q):
					var lv := maxf(float(run.speed_of(i)), 0.0)
					var lroom := maxf(float(run.row_room(i)), 0.0)
					var lmove := minf(lv * maxf(dt1, 0.0), lroom)
					la.append([q, float(run.s_of(i)) + lmove - lv * ago, int(run.kind_of(i)), int(run.strands_of(i)),
						float(run.side_of(i)), float(run.lift_of(i)), lv, lroom - lmove + lv * ago])
		var tbv: Variant = table
		tbv.put(path, want, want_k, ss, vs, rs, b, disp - ago * 1000.0, disp + keep * 1000.0, disp, la,
			_sw_aims(path, seqs, flags, disp))
	tp = Time.get_ticks_usec()
	_us["put"] += tp - tq
	for q in want:
		_sw_shown_now[q] = true
	if not core_now or (deferred and st_defer == 1):
		return
	if not script:
		run.np_raw(true)   # our core's own spots below (not the host's motion)
	var ev := not (script and _sw_hidden(path))
	var changed := false
	var refused := false
	var seam := {}
	if not (locals.is_empty() and ours == want):
		changed = true
		var rf0 := int(_hm_now[1])
		_sw_fix(path, run, want, want_k, ss, b, locals, hi, tin, tv, seam, script and not near_me)
		refused = int(_hm_now[1]) != rf0
	tq = Time.get_ticks_usec()
	_us["fix"] += tq - tp
	var held := int(run.count()) - int(seam.get("kept", 0))
	var wanted := want.size() + locals.size() - int(seam.get("skip", 0))
	_hm_now[3] += want.size()
	if held < wanted:
		_hm_now[2] += wanted - held
	# rows our core has well behind where they are drawn: put there again (near the player the aim and the
	# pick-up read our core's spot)
	var lim := ST_STALE_M
	if near_me:
		lim = st_pick_off if script else ST_PICK_OFF
	if script and not deferred:
		var rp0 := sw_reput
		if changed:
			ours = _sw_list(run)
		_sw_reput_rows(run, ours, want, tgt, tv, hi, lim, near_me, ev, tin)
		if sw_reput != rp0:
			changed = true
		# a host row our core refused one by one (an overlap with ours, in jams): the host's list whole
		if refused and near_me and _sw_host_list(path, run, want, tgt, tv, locals, hi, lim, ev):
			changed = true
	elif not script:
		var wmap := {}
		for wj in want.size():
			wmap[want[wj]] = wj
		var r := -1
		while r + 1 < int(run.count()):
			r += 1
			# by place in the list: taking the front row off moves first() on
			var i := int(run.first()) + r
			var q := int(run.seq_of(i))
			var wv: Variant = wmap.get(q)
			if wv == null:
				continue
			var s_host := clampf(tgt[int(wv)], 0.0, hi)
			var off := float(run.s_of(i)) - s_host
			if absf(off) > lim:
				var st: Variant = _sw_stat_of(q)
				if st is Array:
					_sw_drift(off, near_me)
					_rm_row(run, i)
					_sw_put(run, int(run.first()) + r, s_host, tv[int(wv)], q, st)
					sw_reput += 1
	tp = Time.get_ticks_usec()
	_us["reput"] += tp - tq
	if script:
		var aft := _sw_list(run) if changed else ours
		if near_me:
			_sw_after[id] = aft   # (only near our player, see _sw_apply)
		if _sw_core_at.size() > 60000:
			_sw_core_at.clear()
		for q in aft:
			_sw_core_at[q] = id
		var moving := false
		for wj in want.size():
			if tv[wj] > 0.0 and rs[b + want_k[wj]] > 0.0:
				moving = true
				break
		# the game's drawer of this belt (never for one our drawer hides); our core keeps its own
		# awake state, only woken for rows we put in that move
		if changed and ev:
			_sw_wake(run, true, moving or bool(run.awake))
		_us["after"] += Time.get_ticks_usec() - tp
		return
	# the host's motion of every row, from the moment the host had it
	var tab := PackedFloat64Array()
	tab.resize((want.size() + locals.size()) * 5)
	var o := 0
	var moving := false
	for wj in want.size():
		var k := want_k[wj]
		var v := vs[b + k]
		var room := rs[b + k]
		tab[o] = want[wj]
		tab[o + 1] = ss[b + k]
		tab[o + 2] = v
		tab[o + 3] = room
		tab[o + 4] = ago
		o += 5
		if v > 0.0 and room > 0.0:
			moving = true
	if not locals.is_empty():
		var f2 := int(run.first())
		for i in range(f2, f2 + int(run.count())):
			var q := int(run.seq_of(i))
			if locals.has(q):
				tab[o] = q
				tab[o + 1] = float(run.s_of(i))
				tab[o + 2] = 0.0
				tab[o + 3] = 0.0
				tab[o + 4] = 0.0
				o += 5
	_sw_after[id] = _sw_list(run)
	run.np_raw(false)
	tab.resize(o)
	run.np_stream_set(tab, keep, true)
	_sw_wake(run, changed, moving)


# test tools only (dev/mp_lagtest.gd): near our player our core's rows made the host's 0 = at once, 1 = after
# our core's next step (a row put in moves at the next step only from when it went in), 2 = re-placing only
var st_defer := 0
const ST_DEFER_DT := 0.010    # s: later than this after our core's step, the core part waits for its next step
const ST_DEFER_MAX := 120.0   # ms: done anyway after this long
var _sw_defer := {}           # path instance id -> [path, seqs, ss, vs, rs, b, ago, keep, near our player, disp, flags]

func _sw_defer_tick() -> void:
	var disp := _sw_disp()
	var frac := Engine.get_physics_interpolation_fraction()
	var pf: int = mp.belt_tick()
	for id in _sw_defer.keys():
		var e: Array = _sw_defer[id]
		var p: Variant = e[0]
		if not is_instance_valid(p) or not (p as Node).is_inside_tree():
			_sw_defer.erase(id)
			continue
		var dd := disp - float(e[9])
		var d := float((p as Node).get("run").lead_seconds(frac, pf))
		if d > ST_DEFER_DT and d <= ST_STEP_MAX and dd < ST_DEFER_MAX:
			continue   # not stepped yet
		_sw_defer.erase(id)
		_sw_belt(p, e[1], e[2], e[3], e[4], int(e[5]), float(e[6]) + dd * 0.001, float(e[7]) - dd * 0.001, e[8], int(e[10]), true)


const ST_CORE_MS := 250       # (script) our core's rows of belts away from our player: made the host's this often
# ... and made so for sure after this long, even when this frame's budget (ST_CORE_FRAME_US) is used up: a
# standing belt's word comes every 2 s, and the belts late in a word's order would never get the host's rows
const ST_CORE_FORCE_MS := 1000
# A belt away from our player: a row of ours near its end that the host's word has no more on this belt
# stays, our core hands it on by itself. The host has it on a belt after this one, whose word comes up to 2 s
# later: taken off here, it would be gone from our core until then.
const ST_END_KEEP_M := 0.3   # m before the end (and past it) that such a row stays ...
const ST_END_KEEP_S := 1.0   # ... or as far before it as the row goes in this time
const ST_END_STAND_M := 0.45 # a standing one (the front of a queue): m before the end ...
const ST_END_STAND_MS := 2500 # ... for this long at most (a far belt's word comes every 2 s)
var _sw_core_due := {}       # path instance id -> msec its core rows were last made the host's
# test tools only (dev/mp_lagtest.gd):
var st_pick_off := ST_PICK_OFF   # near our player, re-placed when further off than this
var st_ins_step := false     # rows go in one core step ahead (a row put in skips the next step)
var st_ins_now := false      # rows go IN at the host's spot now, compared at our core's last step
const ST_STEP_MAX := 0.1     # s: a run whose last step is longer ago than this does not step now


# (script) Our core hands nothing over this belt's end by itself while the host's end is held (word flag 1) or
# the host's front row (at index `at` of the word, -1 none) stands at the end: else it drains a jam the host
# has, or passes on a row the host keeps there and that row looks like picked up. Off again: the game's own
# end state. Returns whether it is held.
func _sw_hold_as_host(path: Node, flags: int, length: float, ss: PackedFloat32Array, vs: PackedFloat32Array,
		rs: PackedFloat32Array, at: int) -> bool:
	var on := (flags & 1) != 0
	if not on and at >= 0 and length > 0.0:
		on = (rs[at] <= 0.005 or vs[at] <= 0.0) and ss[at] >= length - 0.5
	var run: Variant = path.run
	var id := path.get_instance_id()
	if on:
		if not _sw_held.has(id):
			_sw_held[id] = [path, bool(run.end_held)]
		if not bool(run.end_held):
			run.set_end_held(true)
	elif _sw_held.has(id):
		var e: Array = _sw_held[id]
		_sw_held.erase(id)
		if path.has_method("_sync_run_links"):
			path.call("_sync_run_links")   # the game's own state (it may have changed meanwhile)
		elif bool(run.end_held) != bool(e[1]):
			run.set_end_held(bool(e[1]))
		_hold_again(path)
	return on


# (script) a row of ours (cur: our core's list) whose spot is further than `lim` from the host's goes there
# again (remove + insert at its place)
var _sw_grew := {}   # rows with more hay in them than our core's has: a player who picks one up gets our core's

func _sw_reput_rows(run: Variant, cur: PackedInt32Array, want: PackedInt32Array, tgt: PackedFloat32Array,
		tv: PackedFloat32Array, hi: float, lim: float, near_me: bool, ev: bool, tin: PackedFloat32Array) -> void:
	var n := int(run.count())
	if n == 0 or want.is_empty():
		return
	var pos: PackedFloat64Array = run.positions()
	if cur.size() != n or pos.size() != n:
		return
	var same := cur == want
	var wmap := {}
	if not same:
		for wj in want.size():
			wmap[want[wj]] = wj
	for r in n:
		var q := cur[r]
		var wi := r
		if not same:
			var wv: Variant = wmap.get(q)
			if wv == null:
				continue
			wi = int(wv)
		var grew: bool = _sw_grew.has(q)
		if tgt[wi] >= hi and not grew:
			continue   # at the joint: our core hands it over by itself
		var s_host := clampf(tgt[wi], 0.0, hi)
		if absf(pos[r] - s_host) <= lim and not grew:
			continue
		_sw_grew.erase(q)
		var st: Variant = _sw_stat_of(q)
		if not (st is Array):
			continue
		_sw_drift(pos[r] - s_host, near_me)
		if near_me and _sw_rebuild(run, cur, pos, same, wmap, tgt, tv, hi, ev, tin):
			sw_reput += 1
			return
		var n0 := int(run.count())
		_rm_row(run, int(run.first()) + r)
		_sw_put(run, int(run.first()) + r, clampf(tin[wi], 0.0, hi), tv[wi], q, st, ev)
		sw_reput += 1
		if int(run.count()) != n0:
			return   # it did not go back in: the places after it moved


# (script, near our player) A row put back INTO a moving group of our core's list comes out where the group's
# offset plus the spot we gave says, not at that spot. So the whole list goes in again, front first, each row
# at the host's spot (a list put in from empty keeps each spot). Rows the host does not have (our catches,
# seam rows) stay where they are. False: not done (a row's fields not known).
func _sw_rebuild(run: Variant, cur: PackedInt32Array, pos: PackedFloat64Array, same: bool, wmap: Dictionary,
		tgt: PackedFloat32Array, tv: PackedFloat32Array, hi: float, ev: bool, tin: PackedFloat32Array) -> bool:
	var n := cur.size()
	var f := int(run.first())
	var now_in := tin != tgt
	# (st_ins_now) a row kept where our core has it goes in where our core draws it now
	var dtn := 0.0
	if now_in:
		dtn = clampf(float(run.lead_seconds(Engine.get_physics_interpolation_fraction(), mp.belt_tick())), 0.0, ST_STEP_MAX)
	var to_s := PackedFloat32Array()
	var to_v := PackedFloat32Array()
	var sts: Array = []
	to_s.resize(n)
	to_v.resize(n)
	var prev := INF
	var prev_t := INF   # the host's spot of the row ahead (a host row), for the host's spacing
	for r in n:
		var q := cur[r]
		var st: Variant = _sw_stat_of(q) if not _sw_local.has(q) else _row_fields(run, f + r)
		if not (st is Array):
			return false
		sts.append(st)
		var wi := r
		if not same:
			var wv: Variant = wmap.get(q)
			wi = int(wv) if wv != null else -1
		var s: float
		var v: float
		if wi < 0 or tgt[wi] >= hi:
			# not the host's (yet), or at the joint (our core hands it over by itself): where our core has it
			s = pos[r]
			v = maxf(float(run.speed_of(f + r)), 0.0) if wi < 0 else tv[wi]
			if dtn > 0.0:
				var cv := maxf(float(run.speed_of(f + r)), 0.0)
				if cv > 0.0:
					s = minf(s + minf(cv * dtn, maxf(float(run.row_room(f + r)), 0.0)), maxf(hi, pos[r]))
		else:
			s = clampf(tin[wi], 0.0, hi)
			v = tv[wi]
		if wi >= 0:
			# never closer to the row ahead than the host has them: a row kept where our core has it at the joint,
			# behind the host's spot, and the next one at the host's spot would overlap, and our core then moves
			# the rows behind as a group past the host's standing ones
			var th := tgt[wi]
			if prev_t != INF and prev_t >= th:
				s = minf(s, prev - (prev_t - th))
			prev_t = th
		else:
			prev_t = INF
		s = minf(s, prev)   # front first: never past the row ahead
		prev = s
		to_s[r] = s
		to_v[r] = v
	for i in range(f + n - 1, f - 1, -1):
		_rm_row(run, i)
	for r in n:
		_sw_put(run, int(run.first()) + r, to_s[r], to_v[r], cur[r], sts[r], ev)
	return true


# (script, near our player) Our core's list made the HOST's in one go, for when it refused a row one by one: the
# host's rows in its order at its spots (tgt), the ones our core lacks put in, the ones the host does not have
# dropped (our catches and rows our core handed over the joint a step early stay where they are). Only when the
# list differs (rows / order) or a row is further off than `lim`; then the whole list goes out and in again
# front first. True: rebuilt.
const ST_START_S := 0.215     # the stock core does not hold a row further back than this at a belt's start

func _sw_host_list(path: Node, run: Variant, want: PackedInt32Array, tgt: PackedFloat32Array, tv: PackedFloat32Array,
		locals: PackedInt32Array, hi: float, lim: float, ev: bool) -> bool:
	var n := int(run.count())
	var cur := _sw_list(run)
	var pos: PackedFloat64Array = run.positions() if n > 0 else PackedFloat64Array()
	if cur.size() != n or pos.size() != n:
		return false
	var f := int(run.first())
	var idx := {}   # seq -> place in our list
	for r in n:
		idx[cur[r]] = r
	var wset := {}
	for q in want:
		wset[q] = true
	# rows of ours that are not the host's and stay where they are, front first
	var stay := PackedInt32Array()
	for r in n:
		var q := cur[r]
		if wset.has(q):
			continue
		if locals.has(q) or (pos[r] < ST_SEAM_M and _sw_on_up(path, q)):
			stay.append(r)
	var out_q := PackedInt32Array()
	var out_s := PackedFloat32Array()
	var out_v := PackedFloat32Array()
	var need := false
	var p := 0
	var prev := INF
	var prev_t := INF
	for wi in want.size():
		var q := want[wi]
		var s := tgt[wi]
		var rv: Variant = idx.get(q)
		var r := int(rv) if rv != null else -1
		if s >= hi:
			# at the joint: where our core has it (it hands it over by itself), unless well behind
			if r < 0:
				if _sw_on_down(path, q):   # our core has it on the next belt already: it stays there
					continue
				s = hi
			else:
				s = pos[r] if pos[r] >= hi - lim else hi
		else:
			s = maxf(s, 0.0)
		while p < stay.size() and pos[stay[p]] > s:
			out_q.append(cur[stay[p]])
			out_s.append(minf(pos[stay[p]], prev))
			out_v.append(maxf(float(run.speed_of(f + stay[p])), 0.0))
			prev = out_s[out_s.size() - 1]
			prev_t = INF
			p += 1
		if prev_t != INF and prev_t >= tgt[wi]:
			s = minf(s, prev - (prev_t - tgt[wi]))   # never closer than the host has them (_sw_rebuild)
		prev_t = tgt[wi]
		s = minf(s, prev)   # front first: never past the row ahead
		prev = s
		if r < 0 or (absf(pos[r] - s) > lim and not (s < ST_START_S and pos[r] >= s and pos[r] <= ST_START_S + 0.01)):
			need = true   # (a row at a belt's start: our core holds it at ST_START_S, put in again or not)
		out_q.append(q)
		out_s.append(s)
		out_v.append(tv[wi])
	while p < stay.size():
		out_q.append(cur[stay[p]])
		out_s.append(minf(pos[stay[p]], prev))
		out_v.append(maxf(float(run.speed_of(f + stay[p])), 0.0))
		prev = out_s[out_s.size() - 1]
		p += 1
	if not need and out_q == cur:
		return false
	var sts: Array = []
	for q in out_q:
		var st: Variant = _sw_stat_of(q) if not _sw_local.has(q) or not idx.has(q) else _row_fields(run, f + int(idx[q]))
		if not (st is Array):
			return false
		sts.append(st)
	var oset := {}
	for q in out_q:
		oset[q] = true
	for r in n:
		var q := cur[r]
		if not oset.has(q):
			sw_removed += 1
			_sw_forget(q, path)
			_sw_gone[q] = [Engine.get_process_frames(), Time.get_ticks_msec()]
	for i in range(f + n - 1, f - 1, -1):
		_rm_row(run, i)
	for j in out_q.size():
		var q := out_q[j]
		if not idx.has(q):
			_sw_take_elsewhere(path, q)
			sw_inserted += 1
			_sw_note_back(q)
		_sw_put(run, int(run.first()) + int(run.count()), out_s[j], out_v[j], q, sts[j], ev)   # at the back: front first
	return true


# row q goes in again: drawn gone in between when it was a word of an earlier frame that took it off
func _sw_note_back(q: int) -> void:
	var gone: Variant = _sw_gone.get(q)
	if gone == null:
		return
	if int(gone[0]) != Engine.get_process_frames() and Time.get_ticks_msec() - int(gone[1]) <= 1000:
		sw_blinks += 1
	_sw_gone.erase(q)


# The belt's own surface (it scrolls at the belt speed, or shows stopped while the belt is jammed or held by a
# machine): as the host's. The game's own stall check goes by our core's rows, so the host's state goes with
# each word (flag 16), and the stall clock is set so the check agrees with it until the next word.
var _deck_ok := {}            # path instance id -> -1 no deck fields, 0 held at the last word, else msec of the last write
const ST_DECK_MS := 500       # (script) a belt that is not held: its deck written at most this often

func _sw_deck(path: Node, flags: int) -> void:
	var id := path.get_instance_id()
	var okv: Variant = _deck_ok.get(id)
	if okv == null:
		okv = 0 if ("_deck_stalled" in path) and path.has_method("_refresh_deck") else -1
		_deck_ok[id] = okv
	if int(okv) < 0:
		return
	var held := (flags & 16) != 0
	var now := Time.get_ticks_msec()
	if _sw_script and not held and int(okv) > 0 and now - int(okv) < ST_DECK_MS:
		return   # not held, written a moment ago: the stall clock we set holds 5 s
	_deck_ok[id] = 0 if held else now
	path.set("_stall_time", 1.0 if held else -5.0)
	if bool(path.get("_deck_held_by_machine")):
		path.set("_deck_held_by_machine", false)
	if bool(path.get("_deck_stalled")) != held:
		path.set("_deck_stalled", held)
	path.call("_refresh_deck")


# Rows our core lost since our last word for this belt, not by our hand: our player took them (the
# carry tool takes the row, its item is noticed a moment later): not put back for TAKEN_MS.
func _sw_lost_rows(path: Node) -> void:
	var id := path.get_instance_id()
	var was: PackedInt32Array = _sw_after.get(id, PackedInt32Array())
	if was.is_empty():
		return
	var cur := _sw_list(path.run)
	if cur == was:
		return
	_sw_after[id] = cur
	var tnow := Time.get_ticks_msec()
	if _taken.size() > 64:
		for t0 in _taken.keys():
			if tnow - int(_taken[t0]) >= TAKEN_MS:
				_taken.erase(t0)
	if _sw_script:
		# our core moves rows on by itself; only our player takes rows, and only near it
		var me: Variant = _me_at()
		if me == null or not _near(path, [me], ST_PICK_M):
			return
	var dn_seqs: Variant = null   # read when first needed
	for q in was:
		if cur.has(q) or q >= ST_LOCAL_SEQ:
			continue
		if not _sw_script:
			_hm_now[0] += 1
			if not _taken.has(q):
				_taken[q] = tnow
			continue
		if _sw_gone.has(q):
			continue   # our own list sync took it off (on another belt it had gone on to)
		var at: Variant = _sw_core_at.get(q)
		if at != null and int(at) != id:
			continue   # a later word saw it on another belt of ours
		if dn_seqs == null:
			dn_seqs = _sw_down_seqs(path)
		if (dn_seqs as PackedInt32Array).has(q):
			continue   # our core handed it over the joint
		# maybe our player took it (mp_props tells note_taken a moment later): not drawn, not put back for
		# ST_SUSPECT_MS
		_sw_suspect[q] = tnow
		if is_instance_valid(table):
			table.taken(q)


# (script replay) we took row q off our core's belt `path`: the belt our last word saw it on (it
# went over a joint since) must not count it as lost
func _sw_forget(q: int, path: Node) -> void:
	var v: Variant = _sw_core_at.get(q)
	if v == null or int(v) == path.get_instance_id():
		return
	_sw_core_at.erase(q)
	var aft: Variant = _sw_after.get(int(v))
	if aft is PackedInt32Array:
		var pa: PackedInt32Array = aft
		var j := pa.find(q)
		if j >= 0:
			pa.remove_at(j)
			_sw_after[int(v)] = pa


var _sw_end_stand := {}       # seq -> [path instance id, msec it was first kept standing there]

# a row at the end of a belt away from our player that the host's word has no more: it stays until the
# next belt's word takes it over (up to 2 s later)
func _sw_stays_at_end(path: Node, run: Variant, i: int, to_end: float) -> bool:
	if to_end < -ST_END_KEEP_M:
		return false
	var v := float(run.speed_of(i))
	if v > 0.0:
		return not bool(run.end_held) and to_end <= maxf(ST_END_KEEP_M, v * ST_END_KEEP_S) \
				and not _sw_next_paths(path).is_empty()
	return to_end <= ST_END_STAND_M and not _sw_next_paths(path).is_empty() and _sw_stand_ok(path, int(run.seq_of(i)))


func _sw_stand_ok(path: Node, q: int) -> bool:
	var now := Time.get_ticks_msec()
	var pid := path.get_instance_id()
	var e: Array = _sw_end_stand.get(q, [])
	if not e.is_empty() and e[0] == pid:
		return now - e[1] <= ST_END_STAND_MS
	if _sw_end_stand.size() > 4096:
		for k in _sw_end_stand.keys():
			if now - _sw_end_stand[k][1] > 10000:
				_sw_end_stand.erase(k)
	_sw_end_stand[q] = [pid, now]
	return true


# (script replay) row q goes in on `path`: off every other belt our core has it on, from where our last
# word saw it up to ST_ELSEWHERE_HOPS belts on (the game steps far belts rarely, ours can be far behind)
const ST_ELSEWHERE_HOPS := 12

func _sw_take_elsewhere(path: Node, q: int) -> void:
	var v: Variant = _sw_core_at.get(q)
	if v == null:
		return
	var p0: Variant = instance_from_id(int(v))
	if not is_instance_valid(p0) or not (p0 is Node) or not ("run" in p0):
		return
	var reached: bool = p0 == path
	var cand: Array = [] if reached else [p0]
	var level: Array = [p0]
	var seen := {p0.get_instance_id(): true}
	for hop in ST_ELSEWHERE_HOPS:
		var nxt: Array = []
		for p in level:
			for p2 in _sw_next_paths(p):
				var id: int = p2.get_instance_id()
				if seen.has(id):
					continue
				seen[id] = true
				nxt.append(p2)
				if p2 == path:
					reached = true
				else:
					cand.append(p2)
		# not on past the belt the host has it on, but always two belts on (ours can be ahead)
		if nxt.is_empty() or (reached and hop >= 1):
			break
		level = nxt
	for p in cand:
		var r: Variant = p.run
		if int(r.count()) == 0:
			continue
		var ss: PackedInt32Array = r.seqs()
		var at := ss.rfind(q)
		if at < 0:
			continue
		while at >= 0:
			_rm_row(r, int(r.first()) + at)
			at = ss.rfind(q, at - 1) if at > 0 else -1
		var aft: Variant = _sw_after.get(p.get_instance_id())
		if aft is PackedInt32Array:
			var pa: PackedInt32Array = aft
			while pa.has(q):
				pa.remove_at(pa.find(q))
			_sw_after[p.get_instance_id()] = pa


# (script replay) the row numbers our core has on the belts after this one (two belts on)
func _sw_down_seqs(path: Node) -> PackedInt32Array:
	var out := PackedInt32Array()
	var next := _sw_next_paths(path)
	var all: Array = next.duplicate()
	for p in next:
		for p2 in _sw_next_paths(p):
			if not all.has(p2):
				all.append(p2)
	for p in all:
		if p == path:
			continue
		var r: Variant = p.run
		if r != null and int(r.count()) > 0:
			out.append_array(r.seqs())
	return out


# the belts a row of this one goes on to: the game's link, and every belt starting at its end
func _sw_next_paths(path: Node) -> Array:
	var out: Array = []
	var dn: Variant = path.get("downstream")
	if is_instance_valid(dn) and dn != path and ("run" in dn):
		out.append(dn)
	for k in (_down.get(_key_of(path), []) as Array):
		var p: Variant = _paths.get(k)
		if is_instance_valid(p) and p != path and not out.has(p):
			out.append(p)
	return out


# (script replay) our core has row q on the belt after this one, near its start (handed on by
# itself a step before the host did)
func _sw_on_down(path: Node, q: int) -> bool:
	var dn: Variant = path.get("downstream")
	if not is_instance_valid(dn) or dn == path or not ("run" in dn):
		return false
	var r: Variant = dn.run
	var n := int(r.count()) if r != null else 0
	if n == 0:
		return false
	var f := int(r.first())
	for i in range(f + n - 1, maxi(f, f + n - 8) - 1, -1):   # the back rows are the ones near the start
		if int(r.seq_of(i)) == q:
			return float(r.s_of(i)) < ST_SEAM_M
	return false


# (script replay) the host still has row q on the belt before this one (the table's last word for
# it, or a row it keeps drawn over the joint): our core handed it on a step early
func _sw_on_up(path: Node, q: int) -> bool:
	if not is_instance_valid(table):
		return false
	var wh: Variant = table.get("_where")
	if not (wh is Dictionary):
		return false
	var r: Variant = (wh as Dictionary).get(q)
	if r == null or not (r is Object):
		return false
	return int(r.get("down_id")) == path.get_instance_id() and r.get("path") != path


# our core's list made the host's: rows it does not have go, missing ones are put in at the
# host's spot, in the host's order (our own catches stay where they are)
func _sw_fix(path: Node, run: Variant, want: PackedInt32Array, want_k: PackedInt32Array, ss: PackedFloat32Array, b: int,
		locals: PackedInt32Array, hi: float, tgt: PackedFloat32Array, tv: PackedFloat32Array, seam: Dictionary,
		far: bool) -> void:
	# (script replay) tgt / tv: where each wanted row is now and its speed (our core keeps stepping);
	# seam gets "kept" / "skip": rows at a joint our core has on the other belt than the host
	# far: a belt away from our player (_sw_stays_at_end)
	var script := _sw_script
	var ev := not (script and _sw_hidden(path))
	var wset := {}
	for q in want:
		wset[q] = true
	# rows that stay where our core has them: our own catches, and (script) rows our core handed
	# over the joint into this belt a step before the host did
	var keep := {}
	for q in locals:
		keep[q] = true
	var f := int(run.first())
	var cnt := int(run.count())
	var seen := {}
	for i in range(f + cnt - 1, f - 1, -1):
		var q := int(run.seq_of(i))
		var twice := script and seen.has(q)   # one row of a number on a belt, also of the kept ones
		if not twice and ((wset.has(q) and not seen.has(q)) or keep.has(q)):
			seen[q] = true
			continue
		if script and not twice and not wset.has(q):
			var s := float(run.s_of(i))
			var stays := false
			if s < ST_SEAM_M and _sw_on_up(path, q):
				stays = true
				seam["kept"] = int(seam.get("kept", 0)) + 1
			elif far and _sw_stays_at_end(path, run, i, hi - s):
				stays = true
			if stays:
				keep[q] = true
				seen[q] = true
				continue
		_rm_row(run, i)   # not the host's (any more), or twice
		sw_removed += 1
		if script:
			_sw_forget(q, path)
		_sw_gone[q] = [Engine.get_process_frames(), Time.get_ticks_msec()]
	# what is left must be in the host's order, else it all goes and comes again
	var left := PackedInt32Array()
	f = int(run.first())
	cnt = int(run.count())
	for i in range(f, f + cnt):
		var q := int(run.seq_of(i))
		if not keep.has(q):
			left.append(q)
	var order := PackedInt32Array()
	for q in want:
		if seen.has(q) and not keep.has(q):
			order.append(q)
	if left != order:
		sw_rebuilt += 1
		for i in range(f + cnt - 1, f - 1, -1):
			if not keep.has(int(run.seq_of(i))):
				_rm_row(run, i)
				sw_removed += 1
		seen.clear()
	# put the missing ones in, front first: each right after the host row before it
	var at := int(run.first())
	for wi in want.size():
		var q := want[wi]
		var k := want_k[wi]
		var s := clampf(tgt[wi] if script else ss[b + k], 0.0, hi)
		if seen.has(q):
			while at < int(run.first()) + int(run.count()) and int(run.seq_of(at)) != q:
				at += 1
			at += 1
			continue
		if script and s >= hi - ST_SEAM_M and _sw_on_down(path, q):
			seam["skip"] = int(seam.get("skip", 0)) + 1
			continue   # our core has it on the next belt already: it stays there
		# our own catches stay where they are: a new row goes behind the ones further on
		while at < int(run.first()) + int(run.count()) and keep.has(int(run.seq_of(at))) and float(run.s_of(at)) > s:
			at += 1
		var st: Variant = _sw_stat_of(q)
		if not (st is Array):
			continue
		if script:
			_sw_take_elsewhere(path, q)
		_sw_put(run, at, s, tv[wi] if script else 0.0, q, st, ev)
		sw_inserted += 1
		_sw_note_back(q)
		at += 1


# ev: tell the game's drawer (not for a belt our drawer hides: its run has no event sink then; the
# drawer seats every row from the run again when it gets the run back)
# The core needs its rows front first, s falling from one to the next: the spot is kept between the
# two neighbours, the next word moves the row on when they are right.
func _sw_put(run: Variant, idx: int, s: float, v: float, q: int, st: Array, ev := true) -> void:
	var n0 := int(run.count())
	var f0 := int(run.first())
	idx = clampi(idx, f0, f0 + n0)
	if idx > f0:
		s = minf(s, float(run.s_of(idx - 1)))
	if idx < f0 + n0:
		s = maxf(s, float(run.s_of(idx)))
	run._insert_row(idx, s, float(st[4]), float(st[3]), float(st[5]), float(st[6]), v, int(st[0]), int(st[1]),
		int(st[2]), q, st[7] if st[7] is Dictionary else {})
	if int(run.count()) != n0 + 1:
		_hm_now[1] += 1
		return
	if ev:
		run._ev_board(idx)


# only a live row: the core takes a place before first() without a word and its sums go wrong
func _rm_row(run: Variant, i: int) -> void:
	var f := int(run.first())
	if i >= f and i < f + int(run.count()):
		run.remove_at(i)


# the game's drawer: a run with rows that move is drawn every frame (awake), one that changed once
func _sw_wake(run: Variant, draw: bool, moving: bool) -> void:
	if bool(run.awake) != moving:
		run.awake = moving
	if draw or moving:
		var dq: Variant = run.draw_queue
		if dq is Array and not bool(run.draw_queued):
			(dq as Array).append(run)
			run.draw_queued = true
