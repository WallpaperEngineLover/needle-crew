extends Node

# Loose straw.
#
# The peer that made a straw sends where it is; everyone else keeps a copy of it, made from the game's
# own "visual only" straws, still and solid only for the aim ray (_solid). Nothing is sent about
# straws too far from anyone else to see.

const SCAN_TICK := 0.1
const MOVE_TICK := 0.1
const CENSUS_TICK := 5.0
const RANGE := 26.0        # what a remote player could see, Cfg.STRAND_DESPAWN_DIST
const MOVE_EPS := 0.004
const ADD_BUDGET := 80
const MOVE_BUDGET := 120
const MOVE_PACKET := 30
const MINE_CAP := 400      # never track more of our own than this; the others' copies count against the game's limit
const MINE_LEAST := 80

var mp: Node
var world: Node
var live: Node

var _mine := {}      # sid -> body we own
var _ghost := {}     # sid -> our copy of somebody else's straw
var _sent := {}      # sid -> last transform broadcast
var _owner := {}     # sid -> peer, for ghosts
var _goal := {}      # sid -> where a copy is heading, eased so it does not jump
var _next := 0
var _watched := {}   # instance id -> true, bodies whose tree_exiting we listen to
var _scan_t := 0.0
var _move_t := 0.0
var _census_t := 0.0


func start(mp_node: Node, world_node: Node) -> void:
	mp = mp_node
	world = world_node
	live = world.get("live")
	if live != null and not mp.is_host:
		live.child_exiting_tree.connect(_on_straw_out)


func shutdown() -> void:
	if is_instance_valid(live) and live.child_exiting_tree.is_connected(_on_straw_out):
		live.child_exiting_tree.disconnect(_on_straw_out)
	# copies of the keys: each straw takes itself off the lists as it goes (_on_body_left)
	for sid in _ghost.keys():
		_drop_ghost(sid)
	for pid in _hands.keys():
		set_hand(pid, 0)
	_hands.clear()
	_mine.clear()
	_sent.clear()
	_owner.clear()


func _mine_cap() -> int:
	return maxi(MINE_LEAST, MINE_CAP / maxi(1, mp.players.size() - 1))


func _me() -> int:
	return multiplayer.get_unique_id()


# The game keeps its straw bodies in a pool: a used up straw leaves the tree and the same body comes
# back later as some other straw. Handing it back again while a belt or a hand has it crashes the
# game, so let go of a body the moment it leaves, whoever took it.
func _watch(b: Node) -> void:
	var id := b.get_instance_id()
	if _watched.has(id):
		return
	_watched[id] = true
	b.tree_exiting.connect(_on_body_left.bind(b))


func _on_body_left(b: Node) -> void:
	var gid := int(b.get_meta("mp_gid", 0))
	if gid != 0 and _ghost.get(gid) == b:
		_forget_ghost(gid)
	if b.has_meta("mp_caught"):
		var c: Array = b.get_meta("mp_caught")
		b.remove_meta("mp_caught")
		if _caught_left(b, c):
			return
	if b.has_meta("mp_stand"):
		b.remove_meta("mp_stand")
		if _stand_left(b):
			return
	var sid := int(b.get_meta("mp_sid", 0))
	if sid != 0 and _mine.get(sid) == b:
		_mine.erase(sid)
		_sent.erase(sid)
		if mp.active() and multiplayer.multiplayer_peer != null:
			# Guest: it left over the sell stand's belt without a catch (_caught_left has those). It goes
			# to the host if that belt counts it: one a player scooped off must stay gone, or the hay
			# exists twice.
			var belt: Object = _belt_under(b) if not mp.is_host and b.is_inside_tree() else null
			if belt != null and belt.has_method("sell_loose_strand"):
				_stand_check.append([sid, b.global_position, float(mp.world_sync.stand_hay_for_straws()), true, null, -1.0])
			elif belt != null and belt.has_method("strand_load"):
				_await_belt(sid, b.global_position, belt, float(belt.call("strand_load")))
			elif not _into_covered(b, sid):
				if _left_now.is_empty():
					_say_left.call_deferred()
				_left_now.append(sid)
	elif sid == 0:   # (the body was watched as another straw before)
		_unheard_left(b)
	for pid in _hands:
		_hands[pid].erase(b)
	# the pool does not clear what we put on it, and the next straw made from
	# this body is nobody's copy
	for key in ["mp_ghost", "mp_gid", "mp_sid"]:
		if b.has_meta(key):
			b.remove_meta(key)


# Not at once: when the whole yard goes (EXIT TO TITLE, QUICK LOAD) the straw is still there for the others.
var _left_now := PackedInt64Array()

func _say_left() -> void:
	var gone := _left_now
	_left_now = PackedInt64Array()
	if mp.active() and multiplayer.multiplayer_peer != null and mp.world_sync != null and not mp.world_sync.is_going():
		mp._rx_straw_del.rpc(gone)


# Guest: straw that falls into the open end of a covered conveyor is taken without a word. Nearly the same as with
# the stand's belt: it goes to the host if the hay in that end is more once the straw is gone.
var _covered: Array = []   # belts with such an end

func _into_covered(b: Node, sid: int) -> bool:
	if mp.is_host or _covered.is_empty() or not (b is Node3D) or not b.is_inside_tree():
		return false
	var at: Vector3 = b.global_position
	for p in _covered:
		if not is_instance_valid(p) or not p.is_inside_tree() or at.distance_squared_to(p.call("_point_at", 0.0)) > 4.0:
			continue
		if float(p.call("_nearest", at)["s"]) <= float(p.loose_mouth):
			_covered_took.call_deferred(p, _hay_in_end(p), sid, at)
			return true
	return false


func _hay_in_end(p: Object) -> int:
	var run: Variant = p.run
	var sum := 0
	for i in range(int(run.first()), int(run.first()) + int(run.count())):
		if float(run.s_of(i)) < float(p.loose_mouth) + 1.5:
			sum += int(run.strands_of(i))
	return sum


func _covered_took(p: Variant, before: int, sid: int, at: Vector3) -> void:
	if not mp.active() or mp.is_host or multiplayer.multiplayer_peer == null or mp.world_sync == null or mp.world_sync.is_going():
		return
	if is_instance_valid(p) and _hay_in_end(p) > before:
		mp._rx_straw_board.rpc_id(1, sid if sid != 0 else _new_sid(), at)
	elif sid != 0:
		mp._rx_straw_del.rpc(PackedInt64Array([sid]))


# Straw the host has never heard of is not watched one by one.
func _on_straw_out(b: Node) -> void:
	if not _watched.has(b.get_instance_id()):
		_unheard_left(b)


func _unheard_left(b: Node) -> void:
	if mp.is_host or not mp.active() or not _plain_straw(b) or not b.is_inside_tree() or _into_covered(b, 0):
		return
	# one that finds no place on the stand's belt is sold where it lies
	var stand: Node = mp.world_sync.sell_stand()
	if stand != null and b.global_position.distance_squared_to(stand.global_position) < 100.0:
		var belt := _belt_under(b)
		if belt != null and belt.has_method("sell_loose_strand"):
			_stand_check.append([_new_sid(), b.global_position, float(mp.world_sync.stand_hay_for_straws()), false, null, -1.0])


# Every straw this mod takes or makes goes through these two. The factory step has to be done first:
# taking a straw would run it inside the straw's removal from the tree, where belts cannot take others.
func _consume(b: Variant) -> void:
	mp.factory_join()
	live.consume(b)


func _spawn(at: Vector3, basis: Basis, color: Variant, visual: bool) -> Variant:
	mp.factory_join()
	return live.call("spawn", at, basis, Vector3.ZERO, color, visual)


func _new_sid() -> int:
	_next += 1
	return (_me() << 31) | (_next & 0x7FFFFFFF)


# ------------------------------------------------------------------ ticks

# stopwatch: anything over 4 ms in one frame goes into mp_trace.log by name
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_inner(delta)
	mp.perf("straw", Time.get_ticks_usec() - t0)


func _process_inner(delta: float) -> void:
	if not is_instance_valid(live):
		return
	# keeps following the fist even if the link hiccups
	_park_hands()
	_ease(delta)
	_watch_hand()
	if not mp.active() or not mp.linked():
		return
	_check_belt_takes()
	_hook_stand()
	_check_stand_takes()
	_scan_t += delta
	if _scan_t >= SCAN_TICK:
		_scan_t = 0.0
		_scan()
	_move_t += delta
	if _move_t >= MOVE_TICK:
		_move_t = 0.0
		_send_moves()
	_census_t += delta
	if _census_t >= CENSUS_TICK:
		_census_t = 0.0
		_census()


const SCAN_SLICE := 500   # new straws are looked for in a slice of the pile per tick
var _scan_at := 0

# Guest: straw at a machine's mouth is told to the host at any distance and past MINE_CAP, or its
# machine gets nothing while nobody else is near.
const MOUTH_R := 2.5
const MOUTH_REACH := 14.0   # only mouths this near to our own player
const MOUTH_EXTRA := 200
var _mouths: Array = []     # the mouths near our player now
var _mouth_at := 0


func _mouths_here() -> Array:
	var ws: Node = mp.world_sync
	if mp.is_host or not is_instance_valid(ws.player) or not ws.player.is_inside_tree():
		return []
	var me: Vector3 = ws.player.global_position
	return ws.mouth_spots.filter(func(m: Vector3) -> bool: return me.distance_squared_to(m) < MOUTH_REACH * MOUTH_REACH)


func _at_mouth(at: Vector3) -> bool:
	return mp.near_any(at, _mouths, MOUTH_R)


# Straw at a mouth that _scan leaves out, also one slice of the pile per tick.
func _scan_mouths(active: Array, adds: Array) -> void:
	var n := active.size()
	if _mouths.is_empty() or n == 0:
		return
	var count := mini(n, SCAN_SLICE)
	for i in count:
		if _mine.size() >= _mine_cap() + MOUTH_EXTRA or adds.size() >= ADD_BUDGET * 2:
			count = i
			break
		var b: Variant = active[(_mouth_at + i) % n]
		if not is_instance_valid(b) or not b.is_inside_tree() or not _at_mouth(b.global_position):
			continue
		if b.has_meta("mp_ghost") or b.has_meta("needle_index") or b.get_meta("protected", false) \
				or _mine.get(int(b.get_meta("mp_sid", 0))) == b:
			continue
		_take_on(b, adds)
	_mouth_at = (_mouth_at + count) % n


func _take_on(b: Node3D, adds: Array) -> void:
	var sid := _new_sid()
	b.set_meta("mp_sid", sid)
	_mine[sid] = b
	_watch(b)
	_sent[sid] = b.global_transform
	adds.append([sid, b.global_transform, b.get_meta("tint", Color(1, 1, 1))])


# Pick up straws that are ours and close enough to somebody else to matter,
# and let go of the ones that are gone or out of everyone's sight.
func _scan() -> void:
	var watchers: Array = mp.world_sync.watcher_spots()
	var active: Variant = live.get("_active")
	if not (active is Array):
		return
	var adds: Array = []
	var drop := PackedInt64Array()
	_mouths = _mouths_here()
	# ours: keep what is still loose and in sight, let go of the rest
	for sid in _mine.keys():
		var b: Variant = _mine[sid]
		var keep: bool = not watchers.is_empty() and is_instance_valid(b) \
			and b.is_inside_tree() and not bool(b.get_meta("protected", false)) \
			and (mp.near_any(b.global_position, watchers, RANGE) or _at_mouth(b.global_position))
		if keep:
			continue
		_mine.erase(sid)
		_sent.erase(sid)
		if is_instance_valid(b) and b.has_meta("mp_sid"):
			b.remove_meta("mp_sid")
		drop.append(sid)
	# new ones: one slice of the pile per tick, never past the cap
	var n: int = active.size()
	if not watchers.is_empty() and n > 0 and _mine.size() < _mine_cap():
		var count := mini(n, SCAN_SLICE)
		var looked := count
		for i in count:
			if _mine.size() >= _mine_cap() or adds.size() >= ADD_BUDGET:
				looked = i  # the rest get their turn next tick
				break
			var b: Variant = active[(_scan_at + i) % n]
			if not is_instance_valid(b):
				continue
			if b.has_meta("mp_ghost") or b.has_meta("needle_index"):
				continue
			if b.has_meta("mp_sid") and _mine.get(int(b.get_meta("mp_sid"))) == b:
				continue  # tracked already
			# straw in a hand, a bucket or on a tool travels with whatever
			# holds it, so it is not ours to scatter on the floor
			if bool(b.get_meta("protected", false)):
				continue
			var body := b as Node3D
			if not body.is_inside_tree() or not mp.near_any(body.global_position, watchers, RANGE):
				continue
			_take_on(body, adds)
		_scan_at = (_scan_at + looked) % n
	if not watchers.is_empty():
		_scan_mouths(active, adds)
	if not adds.is_empty():
		mp._rx_straw_add.rpc(adds)
	if drop.size() > 0:
		mp._rx_straw_del.rpc(drop)


var _move_at := 0   # by turns, or the straws after the first MOVE_BUDGET moving ones hang in the air

func _send_moves() -> void:
	if _mine.is_empty():
		return
	var ids := PackedInt64Array()
	var rows := PackedFloat32Array()
	var sids: Array = _mine.keys()
	var start := _move_at % sids.size()
	for n in sids.size():
		var sid: int = sids[(start + n) % sids.size()]
		_move_at = start + n + 1
		var b: Variant = _mine[sid]
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		var xf: Transform3D = b.global_transform
		var was: Variant = _sent.get(sid)
		if was != null and was.origin.distance_squared_to(xf.origin) < MOVE_EPS * MOVE_EPS:
			continue
		_sent[sid] = xf
		_moving[sid] = true
		ids.append(sid)
		rows.append_array(_row_of(xf))
		if ids.size() >= MOVE_BUDGET:
			break
	var now := Time.get_ticks_msec()
	for i in range(0, ids.size(), MOVE_PACKET):
		mp._rx_straw_move.rpc(now, ids.slice(i, i + MOVE_PACKET), rows.slice(i * 7, (i + MOVE_PACKET) * 7))


func _row_of(xf: Transform3D) -> PackedFloat32Array:
	var q := xf.basis.get_rotation_quaternion()
	return PackedFloat32Array([xf.origin.x, xf.origin.y, xf.origin.z, q.x, q.y, q.z, q.w])


var _last_stamp := {}  # peer id -> stamp of its newest moves

func in_order(sender: int, stamp: int) -> bool:
	if stamp < int(_last_stamp.get(sender, stamp)):
		return false
	_last_stamp[sender] = stamp
	return true


func _census() -> void:
	_send_rests()
	var ids := PackedInt64Array()
	for sid in _mine:
		if is_instance_valid(_mine[sid]):
			ids.append(sid)
	mp._rx_straw_census.rpc(ids)


# Moves can get lost and nothing would ever correct the last one: a straw that
# came to rest says where it lies once more, reliably.
var _moving := {}  # sid -> true: it moved since we last said where it rests

func _send_rests() -> void:
	var ids := PackedInt64Array()
	var rows := PackedFloat32Array()
	for sid in _moving.keys():
		var b: Variant = _mine.get(sid)
		var was: Variant = _sent.get(sid)
		if was == null or not is_instance_valid(b) or not b.is_inside_tree():
			_moving.erase(sid)
			continue
		var xf: Transform3D = b.global_transform
		if was.origin.distance_squared_to(xf.origin) >= MOVE_EPS * MOVE_EPS:
			continue  # still on its way
		_moving.erase(sid)
		ids.append(sid)
		rows.append_array(_row_of(xf))
		if ids.size() >= MOVE_BUDGET:
			break
	if ids.size() > 0:
		mp._rx_straw_rest.rpc(ids, rows)


# They lack these (came in late, or their pool was empty when we announced them).
func on_want(sender: int, ids: PackedInt64Array) -> void:
	var adds: Array = []
	for sid in ids:
		var b: Variant = _mine.get(sid)
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		adds.append([sid, b.global_transform, b.get_meta("tint", Color(1, 1, 1))])
	if not adds.is_empty():
		mp._rx_straw_add.rpc_id(sender, adds)


# ------------------------------------------------------------------ from the net

func on_add(sender: int, adds: Array) -> void:
	if not is_instance_valid(live):
		return
	for row in adds:
		if not (row is Array) or row.size() < 3:
			continue
		var sid: int = row[0]
		if _ghost.has(sid) or _mine.has(sid):
			continue
		var xf: Transform3D = row[1]
		var b: Variant = _spawn(xf.origin, xf.basis, row[2], true)
		if b == null:
			continue
		b.set_meta("mp_ghost", true)
		b.set_meta("mp_gid", sid)
		_solid(b)
		_place(b, xf)
		_ghost[sid] = b
		_owner[sid] = sender
		_watch(b)


func on_move(ids: PackedInt64Array, rows: PackedFloat32Array) -> void:
	for i in ids.size():
		var b: Variant = _ghost.get(ids[i])
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		var k := i * 7
		if k + 6 >= rows.size():
			return
		var to := Transform3D(
			Basis(Quaternion(rows[k + 3], rows[k + 4], rows[k + 5], rows[k + 6])),
			Vector3(rows[k], rows[k + 1], rows[k + 2]))
		var from: Transform3D = b.global_transform
		_goal[ids[i]] = [from.origin, to.origin, 0.0,
			from.basis.get_rotation_quaternion(), to.basis.get_rotation_quaternion()]


func on_del(ids: PackedInt64Array) -> void:
	for sid in ids:
		_drop_ghost(sid)


func on_census(sender: int, ids: PackedInt64Array) -> void:
	var theirs := {}
	for sid in ids:
		theirs[sid] = true
	var gone: Array = []
	for sid in _ghost:
		if int(_owner.get(sid, 0)) == sender and not theirs.has(sid):
			gone.append(sid)
	for sid in gone:
		_drop_ghost(sid)
	var missing := PackedInt64Array()
	for sid in ids:
		if not _ghost.has(sid) and not _mine.has(sid):
			missing.append(sid)
			if missing.size() >= ADD_BUDGET:
				break
	if missing.size() > 0:
		mp._rx_straw_want.rpc_id(sender, missing)


func _drop_ghost(sid: int) -> void:
	var b: Variant = _ghost.get(sid)
	_forget_ghost(sid)
	if is_instance_valid(b) and live != null:
		_revive(b)
		_consume(b)


func _forget_ghost(sid: int) -> void:
	_ghost.erase(sid)
	_goal.erase(sid)
	_owner.erase(sid)


# A "visual only" straw is out of the physics world. Put it back before it goes to the pool, or the
# next straw made from this body falls through the floor.
func _revive(b: Node) -> void:
	var body := b as Node3D
	if body == null or not body.is_inside_tree():
		return
	PhysicsServer3D.body_set_space(b.get_rid(), body.get_world_3d().space)
	PhysicsServer3D.body_set_state(b.get_rid(),
		PhysicsServer3D.BODY_STATE_TRANSFORM, body.global_transform)
	body.force_update_transform()


# also when its yard loads anew. Its hay is off the pile already: the host's from here on
func peer_gone(pid: int) -> void:
	var gone: Array = []
	for sid in _owner:
		if int(_owner[sid]) == pid:
			gone.append(sid)
	for sid in gone:
		if not host_take(_ghost.get(sid)):
			_drop_ghost(sid)
		_took.erase(sid)   # after a RESYNC it counts from 1 again


# ------------------------------------------------------------------ in the hand

# Straw a remote player is holding. Their own game parks the real bodies in
# front of their camera; here we put copies in their farmer's hand so the
# others can see them carry it.

const HAND_FAN := 0.05
# the hand node hangs down the arm: a short step along -Z is the fist itself
const HAND_REACH := 0.13
const HAND_DROP := -0.03

var _hands := {}     # peer -> Array of straw bodies we keep for them


func set_hand(pid: int, count: int) -> void:
	if not is_instance_valid(live):
		return
	var held: Array = _hands.get(pid, [])
	count = clampi(count, 0, 12)
	while held.size() > count:
		var b: Variant = held.pop_back()
		if is_instance_valid(b):
			_revive(b)
			_consume(b)
	while held.size() < count:
		var b: Variant = _spawn(Vector3.ZERO, Basis(), Color(0.86, 0.74, 0.4), true)
		if b == null:
			break
		b.set_meta("mp_ghost", true)
		held.append(b)
		_watch(b)
	if held.is_empty():
		_hands.erase(pid)
	else:
		_hands[pid] = held


# fanned out in front of the fist, the way the game holds them
func _park_hands() -> void:
	if _hands.is_empty():
		return
	for pid in _hands.keys():
		var av: Variant = mp.world_sync.avatars.get(pid)
		if not is_instance_valid(av) or not av.has_method("hand_xform"):
			set_hand(int(pid), 0)
			continue
		var base: Transform3D = av.hand_xform()
		var held: Array = _hands[pid]
		for i in held.size():
			var b: Variant = held[i]
			if not is_instance_valid(b) or not b.is_inside_tree():
				continue
			var side := (float(i) - float(held.size() - 1) * 0.5) * HAND_FAN
			b.global_transform = base * Transform3D(Basis(Vector3.UP, side * 1.6),
				Vector3(side, HAND_DROP, -HAND_REACH))


func drop_hand(pid: int) -> void:
	set_hand(pid, 0)


# ------------------------------------------------------------------ picking up

# A copy starts outside the physics world, where the aim ray goes through it. Put it back in as a
# still body that collides with nothing itself: it neither falls nor pushes anyone.
func _solid(b: Node) -> void:
	_revive(b)
	b.collision_layer = Cfg.L_STRAND
	b.collision_mask = 0
	b.freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
	b.freeze = true
	b.continuous_cd = false


func _place(b: Node, xf: Transform3D) -> void:
	PhysicsServer3D.body_set_state(b.get_rid(),
		PhysicsServer3D.BODY_STATE_TRANSFORM, xf)
	if b.is_inside_tree():
		b.global_transform = xf


# Picking somebody else's straw out of the yard takes it over: they drop
# theirs, we keep ours, and the straw stays one straw.
func _watch_hand() -> void:
	if _ghost.is_empty():
		return
	var pl: Variant = world.get("player")
	if not is_instance_valid(pl):
		return
	_take_in_reach(pl)
	for load in _blade_loads(pl):
		for id in load:
			var b := instance_from_id(id) as Node
			var sid := int(b.get_meta("mp_gid", 0)) if b != null and b.has_meta("mp_ghost") else 0
			if sid != 0 and _ghost.has(sid):
				b.freeze = false
				_make_ours(sid, b)   # and it lies on the ground again once it is dumped
	var hand: Variant = pl.get("hand")
	if not is_instance_valid(hand) or not hand.has_method("held_bodies"):
		return
	for b in hand.held_bodies():
		if not is_instance_valid(b) or not b.has_meta("mp_ghost"):
			continue
		var sid := int(b.get_meta("mp_gid", 0))
		if sid == 0 or not _ghost.has(sid):
			continue
		_make_ours(sid, b)


# Our vac passes over a straw that is a copy, and a broom cannot push one.
const TAKE_AT_ONCE := 30

func _take_in_reach(pl: Object) -> void:
	var vac: Variant = pl.get("yard_vac")
	var broom: Variant = pl.get("broom")
	var spots: Array = []   # [where, how far around]
	if is_instance_valid(broom) and broom.has_method("is_sweeping") and bool(broom.is_sweeping()):
		spots.append([broom.head_position(), 0.9])
	elif is_instance_valid(vac) and vac.has_method("mouth_position") and vac.get("_active") == true and Input.is_action_pressed("primary"):
		spots.append([vac.get("_bite") if vac.get("_has_bite") == true else vac.mouth_position(), float(Tech.vac_pull_radius()) + 0.3])
	# a fire of ours, or our lighter's flame along the crosshair
	var lighter: Variant = pl.get("lighter")
	var ray := Vector3.INF
	if is_instance_valid(lighter) and lighter.has_method("current_fire"):
		var fire: Variant = lighter.current_fire()
		if is_instance_valid(fire) and bool(fire.is_burning()):
			spots.append([fire.centre, float(fire.radius()) + 0.3])
		elif lighter.has_method("state_name") and lighter.state_name() in ["STRIKING", "LIT"]:
			ray = pl.eye_position()
	if spots.is_empty() and ray == Vector3.INF:
		return
	var look: Vector3 = pl.look_direction()
	var n := 0
	for sid in _ghost.keys():
		var b: Variant = _ghost[sid]
		if n >= TAKE_AT_ONCE:
			return
		if not is_instance_valid(b) or not b.is_inside_tree():
			continue
		var near: bool = spots.any(func(s: Array) -> bool: return b.global_position.distance_to(s[0]) < s[1])
		if not near and ray != Vector3.INF:
			var along := clampf((b.global_position - ray).dot(look), 0.0, Cfg.LIGHTER_REACH)
			near = b.global_position.distance_to(ray + look * along) < 0.35
		if near:
			b.set_meta(LiveStrandManager.META_PROTECTED, false)
			b.freeze = false
			b.sleeping = false
			_make_ours(sid, b)
			n += 1


# What lies on our spade, fork or toy shovel, each {instance id: ...}.
func _blade_loads(pl: Object) -> Array:
	var carry: Variant = pl.get("carry")
	var toy: Variant = carry.call("held") if is_instance_valid(carry) and carry.has_method("held") else null   # a shovel, but an item
	return [pl.get("shovel"), pl.get("pitchfork"), toy].map(func(blade: Variant) -> Variant:
		return blade.get("_riding") if is_instance_valid(blade) else null).filter(func(load: Variant) -> bool: return load is Dictionary)


# a real straw again: it can fall, be carried and be put in a bucket
func _make_ours(sid: int, b: Node) -> void:
	_forget_ghost(sid)
	if live != null and live.has_method("set_local_visual"):
		live.set_local_visual(b, false)
	b.remove_meta("mp_ghost")
	b.remove_meta("mp_gid")
	b.collision_mask = LiveStrandManager.STRAND_MASK
	b.continuous_cd = true
	mp._rx_straw_claim.rpc(sid)


# Host only. A guest's straw landed in one of our machines' mouths. Our copy is
# frozen and a machine will not eat a frozen straw, so make it a real straw of
# ours, the way picking one up does, and the guest drops theirs. The machine
# takes it on its own tick and it burns once, here.
func host_take(b: Variant) -> bool:
	if not mp.is_host or not is_instance_valid(b):
		return false
	var sid := int(b.get_meta("mp_gid", 0))
	if sid == 0 or _ghost.get(sid) != b:
		return false
	# a copy is made as a protected, visual only straw; this one is loose hay
	b.set_meta(LiveStrandManager.META_PROTECTED, false)
	b.freeze = false
	b.sleeping = false
	_make_ours(sid, b)
	if _took.size() > 2000:
		var now := Time.get_ticks_msec()
		for k in _took.keys():
			if now - int(_took[k]) > TOOK_MS:
				_took.erase(k)
	_took[sid] = Time.get_ticks_msec()
	return true


const TOOK_MS := 5000
var _took := {}   # host: a guest's straw -> when we took it over (msec)


# The belt under this straw right now, if any. Asked as it leaves the tree.
func _belt_under(b: Node) -> Object:
	if not is_instance_valid(live) or not live.has_method("_stand_belt_under"):
		return null
	var belt: Variant = live.call("_stand_belt_under", b)
	return belt if belt is Object and is_instance_valid(belt) else null


# Guest: straws of ours that left the tree on top of a belt. The game glides a straw onto a belt and
# counts it a while later, so wait up to BELT_WAIT_MS for the belt's straw count to go up. Each rise
# is handed to one straw only (_belt_credit), so a straw scooped off the belt while another boards is
# not made again on the host.
# [sid, where, belt, count before, msec it left, credit then, highest count seen]
const BELT_WAIT_MS := 1000
const BELT_RISE_EPS := 0.00001
const DIAG := false  # true: each straw a guest's belt caught goes into mp_trace
var _belt_check: Array = []
var _belt_credit := {}   # belt instance id -> straws boarded so far
var _belts_hooked := {}  # belt instance id -> true

func _await_belt(sid: int, at: Vector3, belt: Object, load0: float) -> void:
	_belt_check.append([sid, at, belt, load0, Time.get_ticks_msec(),
		int(_belt_credit.get(belt.get_instance_id(), 0)), load0])


func _check_belt_takes() -> void:
	_hook_belts()
	if _belt_check.is_empty():
		return
	var now := Time.get_ticks_msec()
	var keep: Array = []
	var gone := PackedInt64Array()
	for e in _belt_check:
		var belt: Variant = e[2]
		var ok := is_instance_valid(belt)
		var now_load := float(belt.call("strand_load")) if ok else -1.0
		e[6] = maxf(e[6], now_load)
		var bid: int = belt.get_instance_id() if ok else 0
		var credited := int(_belt_credit.get(bid, 0)) - int(e[5])
		# strand_load is a fraction (0.2258 on a fresh stand): a straw is some small part of 1
		if ok and float(e[6]) - float(e[3]) > BELT_RISE_EPS * (credited + 1):
			_belt_credit[bid] = int(_belt_credit.get(bid, 0)) + 1
			mp.to_host(&"_rx_straw_board", [e[0], e[1]])
		elif not ok or now - int(e[4]) >= BELT_WAIT_MS:
			gone.append(e[0])
		else:
			keep.append(e)
	_belt_check = keep
	if gone.size() > 0:
		mp._rx_straw_del.rpc(gone)


# Guest: listen to every belt's `caught`, so a straw of ours that a placed conveyor
# caught is known as it leaves (the stand's belt is also found by _stand_belt_under).
var _belts_n := -1

func _hook_belts() -> void:
	if mp.is_host or (Engine.get_process_frames() % 30 != 0 and BeltPath._live.size() == _belts_n):
		return
	_belts_n = BeltPath._live.size()
	_covered.clear()
	for p in BeltPath._live:
		if not is_instance_valid(p) or not p.has_signal("caught"):
			continue
		if p.get("record_only") == true and float(p.get("loose_mouth")) > 0.0 and is_finite(float(p.get("loose_mouth"))):
			_covered.append(p)
		var id: int = p.get_instance_id()
		if _belts_hooked.has(id):
			continue
		_belts_hooked[id] = true
		p.connect("caught", _on_belt_caught.bind(p))


# Guest. A belt caught a straw of ours. Noted here; it goes to the host as it leaves the tree
# (_caught_left): with the row taken off while the straw is still in the tree, the belt catches it
# again and again.
const CAUGHT_LEAVES_MS := 1000  # a caught straw leaves the tree at once; later is something else

func _on_belt_caught(body: Variant, belt: Object) -> void:
	if not (body is Node) or not is_instance_valid(body) or not mp.active() or mp.is_host:
		return
	var n := body as Node
	if n.has_meta("mp_caught"):
		return
	var sid := int(n.get_meta("mp_sid", 0))
	if not _tracked(n):
		# only straws within RANGE of another player are tracked, this one the host has never heard of
		if not _plain_straw(n):
			return
		sid = _new_sid()
		_watch(n)
	var run: Variant = belt.get("run") if is_instance_valid(belt) else null
	# the row made for it is still empty. Any other is one it joins, or the last that came from the belt before
	var q := -1
	if run is Object and int(run.count()) > 0:
		for i in range(int(run.first()) + int(run.count()) - 1, int(run.first()) - 1, -1):
			if int(run.seq_of(i)) == int(run.last_seq):
				q = int(run.last_seq) if int(run.strands_of(i)) == 0 else -1
				break
	n.set_meta("mp_caught", [belt, q, sid, Time.get_ticks_msec()])
	if belt.get("stand_belt") != true:
		_hand_riding.call_deferred(n)


# Guest. A machine's feed deck carries straw as it is, and ours stands still: it would lie there for good. So it goes to
# the host at once.
func _hand_riding(b: Variant) -> void:
	if not is_instance_valid(b) or not b.is_inside_tree() or not b.has_meta("mp_caught") or not mp.world_sync.props_sync._is_rider(b) \
	or not mp.active() or mp.is_host or not is_instance_valid(live):
		return
	var sid := int(b.get_meta("mp_caught")[2])
	b.remove_meta("mp_caught")
	_let_go(b, sid)
	mp._rx_straw_board.rpc_id(1, sid, b.global_position)
	mp.factory_join()
	mp.world_sync.props_sync._release_rider(b)
	_consume(b)


func _tracked(b: Node) -> bool:
	return _mine.get(int(b.get_meta("mp_sid", 0))) == b


# Straw of the pile: not a copy, an item, a needle or a visual only straw. `protected` does not
# count: a load a pitchfork has just let go of still is, and a belt catches it all the same.
func _plain_straw(n: Node) -> bool:
	if n.has_meta("mp_ghost") or n.has_meta("mp_gid") or n.has_meta("mp_id") or n.has_meta("needle_index") \
			or bool(n.get_meta(LiveStrandManager.META_LOCAL_VISUAL, false)) or not (n is Node3D):
		return false
	return live != null and n.get_parent() == live


# Our stand's hay sales are taken back (mp_machines), so a straw it ate must go to the host's
# stand or nobody is paid. Only when its hay count rose: a straw scooped there must stay gone.
# [sid, where, the hay our stand had taken then (mp_world.stand_hay_for_straws), tracked,
#  the stand under it (_belt_under) or null, that stand's strand_load then]
var _stand_check: Array = []
var _stand_hooked: Object = null

func _hook_stand() -> void:
	if mp.is_host or Engine.get_process_frames() % 30 != 0:
		return
	var s: Node = mp.world_sync.sell_stand()
	if s == _stand_hooked:
		return
	_stand_hooked = s
	if s == null:
		return
	for area in ["_payout_area", "_skirt_area"]:
		var a: Variant = s.get(area)
		if a is Area3D and not a.body_entered.is_connected(_on_stand_entered):
			a.body_entered.connect(_on_stand_entered)


func _on_stand_entered(body: Node3D) -> void:
	if mp.is_host or not mp.active():
		return
	if not _tracked(body) and not _plain_straw(body):
		return
	body.set_meta("mp_stand", true)
	_watch(body)


func _stand_left(b: Node) -> bool:
	if not mp.active() or mp.is_host or not b.is_inside_tree():
		return false
	var ws: Node = mp.world_sync
	var at: Vector3 = b.global_position
	if not is_instance_valid(ws) or not ws.at_sell_stand(at):
		return false
	var tracked := _tracked(b)
	var sid := int(b.get_meta("mp_sid")) if tracked else _new_sid()
	var belt: Object = _belt_under(b)
	var load0 := float(belt.call("strand_load")) if belt != null and belt.has_method("strand_load") else -1.0
	_let_go(b, sid)
	_stand_check.append([sid, at, float(ws.stand_hay_for_straws()), tracked, belt, load0])
	return true


func _let_go(b: Node, sid: int) -> void:
	if int(b.get_meta("mp_sid", 0)) == sid:
		_mine.erase(sid)
		_sent.erase(sid)
	for key in ["mp_sid", "mp_gid", "mp_ghost", "mp_stand"]:
		if b.has_meta(key):
			b.remove_meta(key)
	for pid in _hands:
		_hands[pid].erase(b)


# runs after the physics step the straw left in, so the stand has counted it by now.
# Newest first: a straw only has the rise since it left, less what the straws after it took,
# so one scooped there in the same step as one sold stays gone.
func _check_stand_takes() -> void:
	if _stand_check.is_empty():
		return
	var ws: Node = mp.world_sync
	var s: Node = ws.sell_stand()
	var total := float(ws.stand_hay_for_straws()) if s != null else 0.0
	var taken := 0
	var gone := PackedInt64Array()
	for i in range(_stand_check.size() - 1, -1, -1):
		var e: Array = _stand_check[i]
		var took := s != null and total - float(e[2]) - taken >= 0.5
		if took:
			taken += 1
			mp._rx_straw_board.rpc_id(1, e[0], e[1])
		elif is_instance_valid(e[4]) and e[5] >= 0.0:
			# the stand's belt counts a straw it took only later
			_await_belt(e[0], e[1], e[4], e[5])
		elif e[3]:
			gone.append(e[0])
	_stand_check.clear()
	if gone.size() > 0:
		mp._rx_straw_del.rpc(gone)


func stand_straws_waiting() -> int:
	return _stand_check.size()


# Guest: a straw a belt caught leaves the tree. Hand it to the host (its belt carries it and its row
# comes here like any other) and take our own row of it off the next frame, or our stand sells it as
# well. c: see _on_belt_caught. True when it was handled here.
func _caught_left(b: Node, c: Array) -> bool:
	if not mp.active() or mp.is_host:
		return false
	if Time.get_ticks_msec() - int(c[3]) > CAUGHT_LEAVES_MS or not b.is_inside_tree():
		return false
	var sid := int(c[2])
	_let_go(b, sid)
	mp._rx_straw_board.rpc_id(1, sid, b.global_position)
	call_deferred("_drop_row", c[0], int(c[1]), sid)
	return true


func _drop_row(belt: Variant, q: int, sid: int) -> void:
	var gone := false
	var run: Variant = belt.get("run") if belt is Object and is_instance_valid(belt) else null
	if q >= 0 and run is Object and run.has_method("remove_at"):
		mp.factory_join()
		var f := int(run.first())
		for i in range(f + int(run.count()) - 1, f - 1, -1):
			if int(run.seq_of(i)) == q:
				run.remove_at(i)
				gone = true
				break
	if DIAG:
		mp.trace.note("straw %d caught by %s: on the host now, own row %d removed=%s" % [sid, belt, q, gone])


# Host only. A guest's belt took one of the guest's straws at
# `at`. Make our copy of it a real straw there (or a new one if we never had
# a copy) and let our own belt catch it; everyone sees it on our belt.
func on_board(sender: int, sid: int, at: Vector3) -> void:
	if not mp.is_host or not is_instance_valid(live):
		return
	var b: Variant = _ghost.get(sid)
	if is_instance_valid(b) and b.is_inside_tree() and int(_owner.get(sid, sender)) == sender and host_take(b):
		_place(b, Transform3D(b.global_transform.basis, at + Vector3.UP * 0.05))
		b.linear_velocity = Vector3.ZERO
		return
	if Time.get_ticks_msec() - int(_took.get(sid, -TOOK_MS)) < TOOK_MS:
		return   # a machine of ours has had it already
	# no copy here (it never came near us): a fresh straw of ours at that spot
	if live.has_method("spawn"):
		_spawn(at + Vector3.UP * 0.05, Basis(), Color(0.86, 0.74, 0.4), false)


func on_claim(sender: int, sid: int) -> void:
	if sender == _me():
		return
	var mine: Variant = _mine.get(sid)
	if mine != null:
		_mine.erase(sid)
		_sent.erase(sid)
		if is_instance_valid(mine) and live != null:
			for key in ["mp_sid", "mp_caught"]:   # nor is it to go to the host's belt as it leaves
				if mine.has_meta(key):
					mine.remove_meta(key)
			# not one in our own hand or on our spade, the game would go on holding it: a straw too many is the lesser evil
			var pl: Variant = world.get("player")
			var hand: Variant = pl.get("hand") if is_instance_valid(pl) else null
			var held: bool = is_instance_valid(hand) and hand.has_method("held_bodies") and hand.held_bodies().has(mine)
			if not held and is_instance_valid(pl):
				held = _blade_loads(pl).any(func(load: Dictionary) -> bool: return load.has(mine.get_instance_id()))
			if not held:
				_consume(mine)
		return
	_drop_ghost(sid)


# A thrown straw moves fast and we only hear about it ten times a second, so
# slide the copy towards where it was last seen instead of teleporting it.
func _ease(delta: float) -> void:
	if _goal.is_empty():
		return
	var step_t := delta / MOVE_TICK
	var done: Array = []
	for sid in _goal:
		var b: Variant = _ghost.get(sid)
		if not is_instance_valid(b) or not b.is_inside_tree():
			done.append(sid)
			continue
		var walk: Array = _goal[sid]
		var t: float = minf(1.0, float(walk[2]) + step_t)
		walk[2] = t
		_place(b, Transform3D(Basis(walk[3].slerp(walk[4], t)),
			walk[0].lerp(walk[1], t)))
		if t >= 1.0:
			done.append(sid)
	for sid in done:
		_goal.erase(sid)
