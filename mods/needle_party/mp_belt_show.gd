extends Node

# The guest's own drawing of the host's belt rows. The guest's belt core steps its belts by itself, so
# the rows the player sees come from the row table (mp_belt_replay.gd, filled by mp_belts):
#   - every fed belt of the table within R_IN of the player is taken out of the game's belt drawer
#     (unwatch) and given back (watch) beyond R_OUT, when it is no longer fed, on set_active(false) and
#     at the end. A rebuild can give a run back to the game's drawer: looked at again every CHECK_MS.
#   - our own MultiMeshes with the game's meshes, asked from its drawer: one per item kind, level of
#     detail, shadow on/off and mesh part. A row has the same slot in all parts of its group. Per frame
#     only belts in view that move or changed are worked on, and each changed part is sent once.
# Game classes are found by name and every method is checked first. Something missing, or script errors in
# our frame, sets `fault`: everything is given back and nothing is drawn.
#
# What the frame loop reads lives in flat arrays by belt index (bi) and row id (ri), so that it reads no
# fields of other objects. Headless: groups without meshes, the rows are still worked out.

const R_IN := 40.0
const R_OUT := 45.0
const CHECK_MS := 500
const VIEW_SLACK := 6.0       # m: a belt this far outside the view still counts (the view turns)
const VIS_PAD := 2.0          # m: more room in the view list; it is kept while the camera moved less than this covers
const VIS_MOVE := 0.25        # m of camera move (the rest of VIS_PAD is for turning)
const COST_N := 600
const ERR_MAX := 3            # our frames that did not finish before it is a fault
const INITIAL := 64           # slots of a new group
const BATCH_API := ["watch", "unwatch"]
# per belt flags (_bfl)
const F_STILL := 1            # rows stand and are written: nothing to do until the rec changes
const F_SEEN := 2             # in view in the last drawn frame
const F_STRAIGHT := 4
const F_DOWN := 8             # has a next belt (rows past the end go on its path)
const F_FAST := 16            # the rec's spot arrays matched its rows when taken (s worked out here)
const F_TAKE := 32            # take the rec's rows at the next frame it is in view
const F_FAR := 64             # FAR_M or more from the camera: worked on every other frame
const NEAR_M := 13.0          # m (x/z) from the player: worked on every frame, in view or not (shadows)
const FAR_M := 30.0           # m from the camera: a row's step of two frames there is far below a pixel
const F_MID := 128            # MID_M or more from the camera
const MID_M := 16.0           # ... worked on every other frame only at MID_DT (180 fps and more), and its
                              # table changes may wait a frame or two in a burst (TAKE_BUDGET)
const MID_DT := 0.0056
const TAKE_BUDGET := 24       # takes a frame of belts MID_M+ away (nearer ones always at once)
const TAKE_URGENT_MS := 8.0   # ... unless their rows' carry ends this soon (a word extends it)
const F_CHG := 256            # the table changed its rec since our take (changed_take; stays set while the take waits)


# One item kind at one level of detail, shadow on or off: one MultiMesh per mesh part, a row has
# the same slot in each. The numbers live in our _buf (one region per part, `off`).
class Group:
	var gi := 0                  # index in _order (and in the flat group arrays)
	var key := 0
	var kind := 0
	var parts: Array = []        # [{mesh, local (part local, no rest/scale), shape: bool, idx: part in its level}]
	var np := 0
	var mms: Array[MultiMesh] = []
	var nodes: Array[MultiMeshInstance3D] = []
	var off := PackedInt32Array()
	var cap := 0
	var n := 0
	var shown := -1
	var owner := PackedInt32Array()   # slot -> row id


# A hidden belt: what the slow paths (check round, row list changes) need. The frame loop
# reads the flat arrays at `bi`.
class Belt:
	var bi := -1
	var pid := 0
	var path: Node = null
	var run: Object = null       # the run we took out of the game's drawer
	var rec: Object = null
	var was_watched := false     # the game drew it when we took it (we give it back only then)
	var lvls := {}               # kind -> level of detail
	var sh := false
	var d := 0.0                 # distance to the camera (the game's measure)
	var in_cell := false
	var cell := Vector2i.ZERO
	var geo: Variant = null      # rec.geo_at when its shape was copied here (null: copy)
	var kver := 0                # rec.ver when its kinds were last checked (kok)
	var kok := false
	var mid := Vector3.ZERO
	var rad := 0.0
	var line := PackedVector3Array()
	var ja := Vector3.ZERO       # the line's first point and first-to-last (level of detail distance)
	var jab := Vector3.ZERO
	var straight := true
	var basis0 := Basis()
	var seq_last := PackedInt32Array()
	var str_last := PackedInt32Array()
	var trs := PackedInt32Array()   # row ids in transit past the end (rec.tr)


# The hidden belts in 16 m cells (x/z): the view test per cell first, per belt only on a cell's edge.
class Cell:
	var mid := Vector3.ZERO
	var rad := 0.0
	var lo := Vector3.ZERO       # box of its belts with room for what is on them (our MultiMeshes' bounds)
	var hi := Vector3.ZERO
	var seen := true
	var dirty := true
	var bis := PackedInt32Array()


var mp: Node
var active := false
var fault := ""
var table: Node = null
var bs: Node = null

var _batch: Variant = null       # game classes (scripts), found by name
var _pool: Variant = null
var _shadow: Variant = null
var _cfg: Node = null
var _size_gain := 0.0
var _hold := 1.0
var _cargo_r := 0.45
var _far_cut := 0.6
var _ease_ms := 80.0
var _headless := false

var _belts := {}                 # path instance id -> Belt (hidden)
var _groups := {}                # group key -> Group
var _order: Array[Group] = []
var _kd_why := {}                # kind -> why its picture is not there (its belts stay with the game's drawer)
var _kd_at := {}
var _active_at := 0
var _drawn_ok := false           # at least one kind could be drawn
var _kds := {}                   # kind -> [levels, cuts, base_scale, exact_cuts, rest, shadow_part, by_strands]
var _locs := {}                  # group key * 4096 + strands -> Array[Transform3D]
var _scales := {}                # kind * 65536 + strands -> scale of a by-strands kind
var _tuft_poses := {}            # kind * 65536 + strands -> the game's poses_for (a pile's parts)
var _buf := PackedFloat32Array()
var _host: Object = null
var _check_at := -100000
const CHECK_BUDGET_US := 40       # our check round's time a frame at most (the rest the next frames)
var _scan: Array = []
var _scanv: Array = []
var _scan_i := -1
var _scan_recs: Dictionary = {}
var _p0 := Vector3.ZERO
var _round := 0
var _gate := 0.0                 # the shadow distance, read once a check round
var _wd: Array = []              # the game drawers' run lists, read once a check round

# per belt, by bi
var _bcap := 0
var _bn := 0
var _bfree := PackedInt32Array()
var _nbfree := 0
var _bobj: Array[Belt] = []
var _brec: Array = []
var _bfl := PackedInt32Array()
var _bver := PackedInt64Array()
var _bmark := PackedInt32Array()
var _bmid := PackedVector3Array()
var _brad := PackedFloat64Array()
var _bt0 := PackedFloat64Array()
var _buntil := PackedFloat64Array()
var _bet := PackedFloat64Array()
var _blen := PackedFloat64Array()
var _bl0 := PackedVector3Array()
var _bbz := PackedVector3Array()
var _bb0: Array = []             # basis at the start (read only when a row's basis is written)
var _bline: Array = []           # bent belts: line, cum, segment bases
var _bcum: Array = []
var _bbases: Array = []
var _brids: Array = []           # PackedInt32Array of row ids, front first (as rec.seq)
var _bnr := PackedInt32Array()   # rows (list + transit)
var _btrn := PackedInt32Array()  # the rec's transit rows when taken
var _bntr := PackedInt32Array()  # our transit rows

# per row, by ri
var _rcap := 0
var _rn := 0
var _rfree := PackedInt32Array()
var _nrfree := 0
var _rseq := PackedInt32Array()
var _rkind := PackedInt32Array()
var _rstr := PackedInt32Array()
var _rside := PackedFloat32Array()
var _rlift := PackedFloat32Array()
var _rg := PackedInt32Array()    # group index or -1 (not seated)
var _rslot := PackedInt32Array()
var _rs := PackedFloat64Array()  # the s last written (NAN: write it)
var _rk := PackedInt32Array()    # segment of the basis written (straight: 0); -1 none, -2 full write
var _bs0: Array = []             # per belt: the rec's spot arrays as taken (shared, not copied: the table lets
var _bva: Array = []             # go of an array before it writes one in place, so ours keep the numbers taken)
var _brma: Array = []
var _be0a: Array = []
var _ro := PackedVector3Array()  # stride _mp: per part the origin part that does not change with s
var _rlocs: Array = []           # per part of its group: rest x scale x part local

# per group, by gi
var _mp := 4                     # stride of the per part arrays (most parts of any group)
var _gdirty := PackedByteArray()
var _gnp := PackedInt32Array()
var _goff := PackedInt32Array()  # stride _mp: buffer offset of each part

# view
var _cells: Array[Cell] = []
var _cellmap := {}               # Vector2i -> Cell
const CELL_M := 16.0
var _vis := PackedInt32Array()   # belts in view (bi), _nvis of them
var _nvis := 0
var _vis_ok := false
var _vis_cam := false
var _vis_xf := Transform3D()
var _vis_fov := -1.0
var _vis_size := Vector2.ZERO
var _vis_turn := 0.0             # basis change that VIS_PAD still covers (from the farthest belt)
var _planes: Array[Plane] = []
var _eye := Vector3.ZERO
var _range_m := 0.0
var _box := AABB()

var _cost := PackedInt32Array()
var _cost_i := 0
var _runs_started := 0
var _runs_done := 0
var rewatched := 0               # hidden runs the game took back (and we took out again)
var rows_written := 0
var takes := 0                   # belts whose rows were taken from the table again (count)
var frame_now := 0.0             # the display ms (the table's clock) this frame's rows were worked out for
var _fpar := 0                   # frame parity: which half of the far belts is worked on
var _dt := 1.0                   # this frame's delta (s)
const FAR_DT := 0.0105           # far belts at half rate only while frames are shorter (about 95 fps and more)
var _chg_on := false             # the F_CHG flags are up to date
var _act := PackedInt32Array()   # belts in view to visit this frame (moving, F_TAKE or F_CHG), _nact of them
var _nact := 0
var _bact := PackedByteArray()   # per belt: in _act
var _act_ok := false             # _act made from _vis since it last changed


func _ready() -> void:
	process_priority = 1001   # after the game's belt drawers (100) and mp_belt_draw.gd (1000)
	_cost.resize(COST_N)
	_headless = DisplayServer.get_name() == "headless"


func _exit_tree() -> void:
	_release_all()


# ------------------------------------------------------------------ interface

func set_active(on: bool, tab: Node) -> void:
	if not on:
		_release_all()
		return
	if fault != "":
		return
	if active and tab == table:
		return
	_release_all()
	var why := _resolve()
	if why != "":
		_set_fault(why)
		_release_all()
		return
	table = tab
	bs = tab.get("bs") if tab != null else null
	_chg_on = false
	_act_ok = false
	_ease_ms = tab.EASE_MS if tab != null else 80.0
	active = tab != null
	_active_at = Time.get_ticks_msec()
	_runs_started = 0
	_runs_done = 0


func is_hidden(path: Node) -> bool:
	return active and path != null and _belts.has(path.get_instance_id())


# For the tests: our rows as drawn this frame [[belt key, seq, kind, world spot, s], ...]. The rows of a belt
# out of view are not worked on: they come from the table for this frame's display ms and end in "u".
func drawn_rows(center: Vector3, radius: float) -> Array:
	var out: Array = []
	var c2 := Vector2(center.x, center.z)
	for bi in _bn:
		var b: Belt = _bobj[bi]
		if b == null or b.rec == null:
			continue
		var r: Variant = b.rec
		var key := String(r.key)
		if (_bfl[bi] & F_SEEN) == 0:
			if table == null or not is_instance_valid(table):
				continue
			for i in r.seq.size():
				var s: float = table._row_s(r, i, frame_now)
				var at := _spot(r, s)
				if Vector2(at.x, at.z).distance_to(c2) <= radius:
					out.append([key, r.seq[i], r.kind[i], at, s, "u"])
			for e in r.tr:
				var s: float = table._tr_s(e, frame_now)
				var at := _spot(r, s)
				if Vector2(at.x, at.z).distance_to(c2) <= radius:
					out.append([key, int(e[0]), int(e[1]), at, s, "u"])
			continue
		for ri in _brids[bi] + b.trs:
			if _rg[ri] < 0 or is_nan(_rs[ri]):
				continue
			var at := _spot(r, _rs[ri])
			if Vector2(at.x, at.z).distance_to(c2) <= radius:
				out.append([key, _rseq[ri], _rkind[ri], at, _rs[ri]])
	return out


func stats() -> Dictionary:
	var c := _cost.slice(0, mini(_cost_i, COST_N))
	c.sort()
	var slots := 0
	for g in _order:
		slots += g.n
	var nd := 0
	var nf := 0
	for j in _nvis:
		nd += _bnr[_vis[j]]
		if (_bfl[_vis[j]] & F_FAR) != 0:
			nf += 1
	return {"active": active, "fault": fault, "belts_hidden": _belts.size(),
		"belts_drawn": _nvis, "rows_drawn": nd, "rows_written": rows_written, "slots": slots,
		"groups": _order.size(), "rewatched": rewatched, "bad_kinds": _kd_why.duplicate(), "frames": _cost_i,
		"drawer": _drawer_name(),
		"headless": _headless, "takes": takes, "belts_far": nf, "chg_on": _chg_on, "belts_act": _nact,
		"ms_p50": _pct(c, 0.5), "ms_p99": _pct(c, 0.99), "ms_max": _pct(c, 1.0)}


func _pct(c: PackedInt32Array, q: float) -> float:
	if c.is_empty():
		return 0.0
	return float(c[mini(c.size() - 1, int(c.size() * q))]) / 1000.0


# ------------------------------------------------------------------ the frame

func _process(_d: float) -> void:
	if fault != "" and (active or not _belts.is_empty()):
		_release_all()
		return
	if not active:
		return
	if table == null or not is_instance_valid(table):
		_release_all()
		return
	if mp.in_ending():
		set_active(false, null)   # the show takes the yard away and builds it up again: with the game's own rows
		return
	if _runs_started - _runs_done >= ERR_MAX:
		_set_fault("frame errors")
		return
	var t0 := Time.get_ticks_usec()
	_runs_started += 1
	_dt = _d
	var now_ms := Time.get_ticks_msec()
	_check(now_ms)
	if not active or fault != "":
		return
	if not _frame_draw():   # an error in there ends it early
		return
	_runs_done += 1
	var us := Time.get_ticks_usec() - t0
	_cost[_cost_i % COST_N] = us
	_cost_i += 1
	if mp != null and is_instance_valid(mp) and mp.has_method("perf"):
		mp.perf("belt_show", us)


# Which belts are ours (hide / give back), their level of detail and shadow; runs the game took back.
# One round every CHECK_MS, at most CHECK_BUDGET_US of it a frame (no hitch with hundreds of belts near).
func _check(now_ms: int) -> void:
	if _scan_i < 0:
		if now_ms - _check_at < CHECK_MS:
			return
		var me := _player()
		if me == null:
			return
		_check_at = now_ms
		_p0 = me.global_position
		if not _cam():
			_eye = _p0   # no camera (headless): distances (level of detail, F_FAR) from the player
		var rm := float(_cfg.call("machine_distance_metres")) if _cfg != null and _cfg.has_method("machine_distance_metres") else 0.0
		if rm != _range_m:
			_range_m = rm
			_vis_ok = false
		_round += 1
		_round_prep()
		_scan_recs = table._recs
		_scan = _scan_recs.keys()
		_scanv = _scan_recs.values()
		_scan_i = 0
	var c2 := Vector2(_p0.x, _p0.z)
	var end := _scan.size()
	var tq := Time.get_ticks_usec()
	var done := 0
	while _scan_i < end:
		done += 1
		if done % 2 == 0 and Time.get_ticks_usec() - tq > CHECK_BUDGET_US:
			break
		var pid: Variant = _scan[_scan_i]
		var r: Variant = _scanv[_scan_i]
		_scan_i += 1
		if r == null:
			continue
		var b: Belt = _belts.get(pid)
		if b == null:
			# not ours: the distance first (most of the table is far)
			var mid0: Vector3 = r.mid
			if maxf(Vector2(mid0.x, mid0.z).distance_to(c2) - float(r.rad), 0.0) > R_IN:
				continue
			if not bool(r.fed) or not bool(r.ok):
				continue
			var path: Variant = r.path
			if path == null or not is_instance_valid(path):
				continue
			if not _can_draw(r):
				continue
			var run: Variant = (path as Node).get("run")
			if run == null or not is_instance_valid(run):
				continue
			# inside a tunnel or a covered belt the game draws nothing either
			if not _no_screen and not _watched(run, _wd):
				continue
			b = _belt_new(pid, path, r)
			b.kver = r.ver
			b.kok = true
			_hide(b, run)
			_bmark[b.bi] = _round
			continue
		if not bool(r.fed) or not bool(r.ok):
			continue
		var path2: Variant = r.path
		if path2 == null or not is_instance_valid(path2):
			continue
		if not is_same(r, b.rec):
			# another record for the same path: all from it again
			b.rec = r
			_brec[b.bi] = r
			b.geo = null
			b.kok = false
			_bfl[b.bi] |= F_TAKE
			_bfl[b.bi] &= ~F_STILL
			_wake(b.bi)
		_cull_data(b)
		if maxf(Vector2(b.mid.x, b.mid.z).distance_to(c2) - b.rad, 0.0) > R_OUT:
			continue
		if not b.kok or r.ver != b.kver:
			if not _can_draw(r):
				continue
			b.kver = r.ver
			b.kok = true
		var run2: Variant = b.path.get("run")
		if run2 != b.run:
			# the belt was built again: a new run (the old one is gone)
			_unseat_all(b)
			if run2 == null or not is_instance_valid(run2):
				continue
			_hide(b, run2)
		elif _watched(run2, _wd):
			rewatched += 1
			_hide(b, run2)
		else:
			_judge(b)
		_bmark[b.bi] = _round
	if _scan_i < _scan.size():
		return
	_scan_i = -1
	_scan = []
	_scanv = []
	_scan_recs = {}
	for bi in _bn:
		var b: Belt = _bobj[bi]
		if b != null and _bmark[bi] != _round:
			_show(b)
			_belts.erase(b.pid)
			_belt_free(b)
	_bounds()
	if not _drawn_ok and not _kd_why.is_empty() and Time.get_ticks_msec() - _active_at > 5000:
		var k0: Variant = _kd_why.keys()[0]
		_set_fault("no picture (kind %s: %s)" % [k0, _kd_why[k0]])


# what a check round reads once, not per belt
func _round_prep() -> void:
	var gv: Variant = _cfg.get("yard_shadow_distance") if _cfg != null else null
	_gate = float(gv) if gv is float or gv is int else 0.0
	_wd = _run_lists()
	# the farthest point of a hidden belt from the player: how far the camera may turn before the
	# view list's VIS_PAD no longer covers it
	var far := R_OUT + 30.0
	for c in _cells:
		if c.dirty:
			_cell_fix(c)
		far = maxf(far, Vector2(c.mid.x - _p0.x, c.mid.z - _p0.z).length() + c.rad + 10.0)
	_vis_turn = (VIS_PAD - VIS_MOVE) / far


# the rec's shape, copied here when it was read again (rec.geo_at)
func _cull_data(b: Belt) -> void:
	var r: Variant = b.rec
	if b.geo != null and r.geo_at == b.geo:
		return
	b.geo = r.geo_at
	var bi := b.bi
	var m: Vector3 = r.mid
	var rd := float(r.rad)
	var line: PackedVector3Array = r.line
	var straight := bool(r.straight)
	var b0: Basis = r.basis0
	var shape_new := line != b.line or straight != b.straight or b0 != b.basis0
	b.line = line
	b.straight = straight
	b.basis0 = b0
	b.ja = line[0] if line.size() > 0 else Vector3.ZERO
	b.jab = (line[line.size() - 1] - b.ja) if line.size() > 1 else Vector3.ZERO
	var fl := _bfl[bi]
	fl = (fl | F_STRAIGHT) if straight else (fl & ~F_STRAIGHT)
	fl = (fl | F_DOWN) if int(r.down_id) != 0 else (fl & ~F_DOWN)
	_blen[bi] = float(r.length)
	_bl0[bi] = b.ja
	_bbz[bi] = b0.z
	_bb0[bi] = b0
	_bline[bi] = line
	_bcum[bi] = r.cum
	_bbases[bi] = r.bases
	if shape_new and _bnr[bi] > 0:
		# its rows' bases and spots again
		for ri in _brids[bi]:
			_rk[ri] = -1
			_rs[ri] = NAN
		fl &= ~F_STILL
	_bfl[bi] = fl
	_wake(bi)
	if m != b.mid or rd != b.rad or not b.in_cell:
		b.mid = m
		b.rad = rd
		_bmid[bi] = m
		_brad[bi] = rd
		_cell_move(b)


# every kind on the belt can be drawn by us (else the game's drawer keeps it)
func _can_draw(r: Variant) -> bool:
	var kinds: Variant = r.get("kind")
	if not (kinds is PackedInt32Array):
		return false
	var last := -1
	for k in kinds:
		if k == last or _kds.has(k):
			last = k
			continue
		if _kd(k).is_empty():
			return false
		last = k
	return true


# one box around every hidden belt (with room for what is on it) for our MultiMeshes
func _bounds() -> void:
	var first := true
	var lo := Vector3.ZERO
	var hi := Vector3.ZERO
	for c in _cells:
		if c.dirty:
			_cell_fix(c)
		if first:
			lo = c.lo
			hi = c.hi
			first = false
		else:
			lo = lo.min(c.lo)
			hi = hi.max(c.hi)
	if first:
		return
	var box := AABB(lo, hi - lo)
	if box.is_equal_approx(_box):
		return
	_box = box
	for g in _order:
		for mm in g.mms:
			mm.custom_aabb = box


func _hide(b: Belt, run: Object) -> void:
	b.was_watched = _watched(run, _run_lists()) or b.was_watched
	b.run = run
	_batch.call("unwatch", run)
	_bfl[b.bi] &= ~F_STILL
	_wake(b.bi)
	if mp != null and mp.get("belt_draw") != null and mp.belt_draw.has_method("forget_path"):
		mp.belt_draw.forget_path(b.path)
	_judge(b)


func _show(b: Belt) -> void:
	_unseat_all(b)
	if b.run != null and is_instance_valid(b.run) and b.was_watched and is_instance_valid(b.path) \
			and b.path.is_inside_tree() and b.path.get("run") == b.run:
		_batch.call("watch", b.run)
	if mp != null and mp.get("belt_draw") != null and mp.belt_draw.has_method("forget_path") and is_instance_valid(b.path):
		mp.belt_draw.forget_path(b.path)


func _drawer_name() -> String:
	if _batch == null:
		return ""
	if not (_batch as Script).has_script_method("pool_wanted"):
		return "native"
	return "pool" if bool(_batch.call("pool_wanted")) else "batch"


func _watched(run: Object, lists: Array) -> bool:
	for d in lists:
		if d.has(run):
			return true
	return false


# the runs the game's drawers draw (the batch's list is _frame_runs in newer game builds)
var _no_screen := DisplayServer.get_name() == "headless"   # the game's drawer lists no belt there

func _run_lists() -> Array:
	var out: Array = []
	var inst: Variant = _batch.get("instance")
	if is_instance_valid(inst):
		var d: Variant = inst.get("_by_run")
		if not (d is Dictionary):
			d = inst.get("_frame_runs")
		if d is Dictionary:
			out.append(d)
	if _pool != null:
		var pi: Variant = _pool.get("instance")
		if is_instance_valid(pi) and pi.get("_by_run") is Dictionary:
			out.append(pi.get("_by_run"))
	return out


# level of detail per kind and shadow on/off by the distance from the camera to the belt's line
func _judge(b: Belt) -> void:
	if b.line.size() < 2:
		return
	var a := b.ja
	var ab := b.jab
	var l2 := ab.length_squared()
	var t := 0.0 if l2 < 1e-8 else clampf((_eye - a).dot(ab) / l2, 0.0, 1.0)
	b.d = _eye.distance_to(a + ab * t)
	var gate := _gate
	var reach := (gate + _cargo_r * _size_gain) * (_hold if b.sh else 1.0)
	var sh := gate > 0.0 and b.d <= reach
	var changed := sh != b.sh
	b.sh = sh
	for kind in b.lvls:
		var l := _lvl_for(int(kind), b.d)
		if l != int(b.lvls[kind]):
			b.lvls[kind] = l
			changed = true
	if changed:
		for ri in _brids[b.bi]:
			_seat(b, ri)
		for ri in b.trs:
			_seat(b, ri)
		_bfl[b.bi] &= ~F_STILL
		_bfl[b.bi] |= F_TAKE   # worked on the next frame even if far (the reseated rows are written then)
		_wake(b.bi)
	if b.d > FAR_M:
		_bfl[b.bi] |= F_FAR
	else:
		_bfl[b.bi] &= ~F_FAR
	if b.d > MID_M:
		_bfl[b.bi] |= F_MID
	else:
		_bfl[b.bi] &= ~F_MID


func _lvl_for(kind: int, d: float) -> int:
	var kd: Array = _kd(kind)
	if kd.is_empty():
		return 0
	var cuts: PackedFloat32Array = kd[1]
	var bsc: float = kd[2]
	var n := cuts.size()
	for i in n:
		var end := cuts[i] * bsc
		if i == n - 2 and end > 0.0 and not bool(kd[3]):
			end = maxf(end * _far_cut, cuts[i - 1] * bsc if i > 0 else 0.0)
		if end > 0.0 and d < end:
			return i
	return maxi(n - 1, 0)


func _frame_draw() -> bool:
	var cam_ok := _cam()
	var now := 0.0
	if bs != null and is_instance_valid(bs) and bs.has_method("_sw_disp"):
		now = bs._sw_disp()
	frame_now = now
	if not _vis_ok or cam_ok != _vis_cam:
		_vis_make(cam_ok)
	var nw := 0
	# at a high frame rate belts FAR_M away (at a very high one MID_M) are worked on every other frame
	var par := _fpar if _dt < FAR_DT else -1
	var tier := F_FAR if _dt >= MID_DT else F_FAR | F_MID
	_fpar ^= 1
	var budget := TAKE_BUDGET
	_chg_intake(not _chg_on)   # the first time from every belt's ver
	if not _chg_on:
		_chg_on = true
		_act_ok = false
	# only the belts in view that move, are to be taken or changed (still ones leave the list)
	if not _act_ok:
		_act_make()
	var wi := 0
	var j := 0
	while j < _nact:
		var bi := _act[j]
		j += 1
		var fl := _bfl[bi]
		var skip := (fl & F_TAKE) == 0 and (fl & tier) != 0 and (bi & 1) == par
		var draw := true
		if (fl & F_TAKE) != 0:
			fl = _take(bi, fl)
		elif (fl & F_CHG) != 0:
			# at once when near or when its rows moved (a row is never on two belts or on none), else when its
			# rows' carry ends soon or within the frame's budget; else it waits, carried on as taken
			if (fl & (F_MID | F_FAR)) == 0 or _rows_moved(bi):
				fl = _take(bi, fl)
			elif not skip and (budget > 0 or now + TAKE_URGENT_MS >= _buntil[bi]):
				budget -= 1
				fl = _take(bi, fl)
			else:
				draw = not skip and (fl & F_STILL) == 0
		else:
			draw = not skip and (fl & F_STILL) == 0
		if draw:
			nw += _rows(bi, fl, now)
		if (_bfl[bi] & (F_STILL | F_TAKE | F_CHG)) == F_STILL:
			_bact[bi] = 0
		else:
			_act[wi] = bi
			wi += 1
	_nact = wi
	for g in _order:
		if g.n != g.shown:
			for mm in g.mms:
				mm.visible_instance_count = g.n
			g.shown = g.n
		if _gdirty[g.gi] != 0:
			_gdirty[g.gi] = 0
			var span := g.cap * 12
			for p in g.np:
				RenderingServer.multimesh_set_buffer(g.mms[p].get_rid(), _buf.slice(g.off[p], g.off[p] + span))
	rows_written = nw
	return true


# The belts in view (the frustum's side planes with VIEW_SLACK + VIS_PAD room), by cells; made
# again when the camera moved or turned more than VIS_PAD covers, or the hidden belts changed.
func _vis_make(cam_ok: bool) -> void:
	_vis_ok = true
	_act_ok = false
	_vis_cam = cam_ok
	var pa := Plane()
	var pb := Plane()
	var pc := Plane()
	var pd := Plane()
	if cam_ok:
		var vp := get_viewport()
		var cam := vp.get_camera_3d() if vp != null else null
		if cam == null:
			cam_ok = false
		else:
			_vis_xf = cam.global_transform
			_vis_fov = cam.fov
			_vis_size = vp.get_visible_rect().size
			var f := cam.get_frustum()
			_planes.clear()
			for i in range(2, f.size()):   # left, top, right, bottom (near and far add nothing here)
				_planes.append(f[i])
			cam_ok = _planes.size() == 4
	if cam_ok:
		pa = _planes[0]
		pb = _planes[1]
		pc = _planes[2]
		pd = _planes[3]
	var r_far := _range_m + RANGE_MARGIN_M if _range_m > 0.0 else INF
	var room := VIEW_SLACK + VIS_PAD
	# belts near the player are in the list in view or not (NEAR_M; the list is made again when the
	# camera, and with it the player, moved VIS_MOVE)
	var pn := Vector2(INF, INF)
	if cam_ok:
		var me := _player()
		if me != null:
			pn = Vector2(me.global_position.x, me.global_position.z)
	if _vis.size() < _bcap:
		_vis.resize(_bcap)
	_nvis = 0
	for c in _cells:
		if c.dirty:
			_cell_fix(c)
		var whole := true   # the whole cell in view: no test per belt
		if cam_ok:
			var cm := c.mid
			var cl := c.rad + room
			var da := pa.distance_to(cm)
			var db := pb.distance_to(cm)
			var dc := pc.distance_to(cm)
			var dd := pd.distance_to(cm)
			if da > cl or db > cl or dc > cl or dd > cl:
				# the whole cell out of view (and none of it near the player)
				if Vector2(cm.x, cm.z).distance_to(pn) - c.rad > NEAR_M:
					if c.seen:
						c.seen = false
						for bi in c.bis:
							_bfl[bi] &= ~F_SEEN
					continue
				whole = false
			else:
				whole = da < -c.rad and db < -c.rad and dc < -c.rad and dd < -c.rad
		c.seen = true
		for bi in c.bis:
			var mid := _bmid[bi]
			var rad := _brad[bi]
			var seen := true
			if not whole:
				var lim := rad + room
				if pa.distance_to(mid) > lim or pb.distance_to(mid) > lim or pc.distance_to(mid) > lim or pd.distance_to(mid) > lim:
					seen = Vector2(mid.x, mid.z).distance_to(pn) - rad <= NEAR_M
			if seen and r_far < INF and cam_ok and _eye.distance_to(mid) > r_far + 2.0 * rad:
				_out_of_range(bi)
				continue
			if not seen:
				_bfl[bi] &= ~F_SEEN
				continue
			if (_bfl[bi] & F_SEEN) == 0:
				_bfl[bi] |= F_SEEN | F_TAKE   # comes into view: worked on this frame (far or not)
			_vis[_nvis] = bi
			_nvis += 1


const RANGE_MARGIN_M := 4.0


# the game's drawer does not draw a belt beyond the machine distance (+ its size): it is in view, so
# its rows go out of our buffers (not only left as they were)
func _out_of_range(bi: int) -> void:
	if _bnr[bi] > 0:
		_unseat_all(_bobj[bi])
	_bfl[bi] &= ~F_SEEN


func _cell_move(b: Belt) -> void:
	if b.in_cell:
		_cell_rm(b)
	var k := Vector2i(floori(b.mid.x / CELL_M), floori(b.mid.z / CELL_M))
	var c: Cell = _cellmap.get(k)
	if c == null:
		c = Cell.new()
		_cellmap[k] = c
		_cells.append(c)
	c.bis.append(b.bi)
	c.dirty = true
	b.cell = k
	b.in_cell = true
	_vis_ok = false


func _cell_rm(b: Belt) -> void:
	if not b.in_cell:
		return
	b.in_cell = false
	_vis_ok = false
	var c: Cell = _cellmap.get(b.cell)
	if c == null:
		return
	var i := c.bis.find(b.bi)
	if i >= 0:
		c.bis.remove_at(i)
	c.dirty = true
	if c.bis.is_empty():
		_cellmap.erase(b.cell)
		_cells.erase(c)


func _cell_fix(c: Cell) -> void:
	var lo := Vector3(INF, INF, INF)
	var hi := -lo
	var blo := lo
	var bhi := hi
	for bi in c.bis:
		var m := _bmid[bi]
		lo = lo.min(m)
		hi = hi.max(m)
		var rr := float(_brad[bi]) + 3.0
		var rv := Vector3(rr, rr, rr)
		blo = blo.min(m - rv)
		bhi = bhi.max(m + rv)
	c.mid = (lo + hi) * 0.5
	var r := 0.0
	for bi in c.bis:
		r = maxf(r, c.mid.distance_to(_bmid[bi]) + _brad[bi])
	c.rad = r
	c.lo = blo
	c.hi = bhi
	c.dirty = false


# a belt in view that may have work again (F_TAKE set or F_STILL cleared): into this frame's or the
# next frame's visit list (changed_take mode)
func _wake(bi: int) -> void:
	if not _chg_on or not _act_ok or (_bfl[bi] & F_SEEN) == 0 or bi >= _bact.size() or _bact[bi] != 0:
		return
	_bact[bi] = 1
	if _nact >= _act.size():
		_act.resize(maxi(64, _act.size() * 2))
	_act[_nact] = bi
	_nact += 1


# the visit list from the belts in view: the ones that move, are to be taken or changed
func _act_make() -> void:
	_act_ok = true
	if _bact.size() < _bcap:
		_bact.resize(_bcap)
	_bact.fill(0)
	if _act.size() < _nvis:
		_act.resize(maxi(_nvis, 64))
	_nact = 0
	for j in _nvis:
		var bi := _vis[j]
		if (_bfl[bi] & (F_STILL | F_TAKE | F_CHG)) != F_STILL:
			_bact[bi] = 1
			_act[_nact] = bi
			_nact += 1


# the table's changed records since the last frame: F_CHG on our belts with that rec (and a ver we did
# not take), into the visit list when in view. `all`: no list known yet, every belt's ver read once.
func _chg_intake(all: bool) -> void:
	var ch: Array = table.call("changed_take")
	if all:
		for bi in _bn:
			var r0: Variant = _brec[bi]
			if r0 != null and _bobj[bi] != null and int(r0.ver) != _bver[bi]:
				_bfl[bi] |= F_CHG
		return
	for r in ch:
		if r == null:
			continue
		var b: Belt = _belts.get(r.pid)
		if b == null or not is_same(b.rec, r):
			continue   # not ours, or another record for the path (the check round takes it all again)
		var bi := b.bi
		if (_bfl[bi] & F_CHG) != 0 or int(r.ver) == _bver[bi]:
			continue
		if bool(r.ok) and r.line != b.line:
			_cull_data(b)   # turned round: its rows count from the other end from this word on
		_bfl[bi] |= F_CHG
		_wake(bi)


# the rec's rows (its list or its transit list) are not the ones we have: such a change is never left
# for later (a row would be on two belts, or on none, for a frame)
func _rows_moved(bi: int) -> bool:
	var r: Variant = _brec[bi]
	var seq: PackedInt32Array = r.seq
	return seq != _bobj[bi].seq_last or r.strands != _bobj[bi].str_last or (r.tr as Array).size() != _btrn[bi]


# The rec's rows into ours: the list (rows in the same order), the step clock, every row's spot numbers.
func _take(bi: int, fl: int) -> int:
	takes += 1
	var b: Belt = _bobj[bi]
	var r: Variant = _brec[bi]
	var seq: PackedInt32Array = r.seq
	if seq != b.seq_last or r.strands != b.str_last:
		_sync_rows(b, r, seq)
		b.str_last = r.strands
	_bt0[bi] = r.t0
	_buntil[bi] = float(r.until)
	_bet[bi] = float(r.et)
	var s0a: PackedFloat32Array = r.s0
	var va: PackedFloat32Array = r.v
	var rma: PackedFloat32Array = r.room
	var e0a: PackedFloat32Array = r.e0
	var rids: PackedInt32Array = _brids[bi]
	var n := rids.size()
	fl &= ~(F_STILL | F_TAKE | F_FAST | F_CHG)
	if s0a.size() == n and va.size() == n and rma.size() == n and e0a.size() == n:
		fl |= F_FAST
		_bs0[bi] = s0a
		_bva[bi] = va
		_brma[bi] = rma
		_be0a[bi] = e0a
	_btrn[bi] = r.tr.size()
	_bver[bi] = r.ver
	_bfl[bi] = fl
	return fl


# This belt's rows into our buffer (the rows' spots as taken, carried on to `now`); returns the rows written.
func _rows(bi: int, fl: int, now: float) -> int:
	var rids: PackedInt32Array = _brids[bi]
	var n := rids.size()
	var t0 := _bt0[bi]
	var until := _buntil[bi]
	var et := _bet[bi]
	# the table's row spot (its _row_s) worked out here: per belt once, per row a few steps
	var lead := maxf((minf(now, until) - t0) * 0.001, 0.0)
	var ep := (now - et) / _ease_ms
	var ef := 0.0
	if ep < 1.0:
		ep = maxf(ep, 0.0)
		ef = 1.0 - ep * ep * (3.0 - 2.0 * ep)
	var fast := (fl & F_FAST) != 0
	var go_on := not fast   # the table's _row_s per row: not known which rows move, never still by rows
	# (always arrays: set when the belt is made and at every take; read only when fast)
	var s0a: PackedFloat32Array = _bs0[bi]
	var va: PackedFloat32Array = _bva[bi]
	var rma: PackedFloat32Array = _brma[bi]
	var e0a: PackedFloat32Array = _be0a[bi]
	var length := _blen[bi]
	var down := (fl & F_DOWN) != 0
	var w := 0
	if (fl & F_STRAIGHT) != 0:
		var bz := _bbz[bi]
		var l0 := _bl0[bi]
		for i in n:
			var ri := rids[i]
			var gi := _rg[ri]
			if gi < 0:
				continue
			var s: float
			if fast:
				s = s0a[i]
				var vi := va[i]
				if vi > 0.0:
					var go := vi * lead
					var rm := maxf(rma[i], 0.0)
					if go < rm:
						go_on = true   # this row still has room: it moves on next frame
						s += go
					else:
						s += rm
				if ef != 0.0:
					s += e0a[i] * ef
			else:
				s = table._row_s(_brec[bi], i, now)
			if s == _rs[ri]:
				continue
			if s > length and down:
				_put_full(ri, table._xf(_brec[bi], s, _rside[ri], _rlift[ri]))
				_rs[ri] = s
				_rk[ri] = -2
				w += 1
				continue
			if _rk[ri] != 0:
				_basis_straight(ri, _bb0[bi])
			_rs[ri] = s
			var base := l0 + bz * s
			var gb := gi * _mp
			var rb := ri * _mp
			var j := _rslot[ri] * 12
			for p in _gnp[gi]:
				var o := base + _ro[rb + p]
				var x := _goff[gb + p] + j
				_buf[x + 3] = o.x
				_buf[x + 7] = o.y
				_buf[x + 11] = o.z
			_gdirty[gi] = 1
			w += 1
	else:
		var line: PackedVector3Array = _bline[bi]
		var cum: PackedFloat64Array = _bcum[bi]
		var bases: Array = _bbases[bi]
		var last := line.size() - 2
		for i in n:
			var ri := rids[i]
			var gi := _rg[ri]
			if gi < 0:
				continue
			var s: float
			if fast:
				s = s0a[i]
				var vi := va[i]
				if vi > 0.0:
					var go := vi * lead
					var rm := maxf(rma[i], 0.0)
					if go < rm:
						go_on = true   # this row still has room: it moves on next frame
						s += go
					else:
						s += rm
				if ef != 0.0:
					s += e0a[i] * ef
			else:
				s = table._row_s(_brec[bi], i, now)
			if s == _rs[ri]:
				continue
			if s > length and down:
				_put_full(ri, table._xf(_brec[bi], s, _rside[ri], _rlift[ri]))
				_rs[ri] = s
				_rk[ri] = -2
				w += 1
				continue
			var k0 := _rk[ri]
			var k := k0 if k0 >= 0 else 0
			while k < last and s > cum[k + 1]:
				k += 1
			while k > 0 and s <= cum[k]:
				k -= 1
			if k != k0:
				_basis_straight(ri, bases[k])
				_rk[ri] = k
			_rs[ri] = s
			var span: float = cum[k + 1] - cum[k]
			var tt := 0.0 if span <= 1e-9 else (s - cum[k]) / span
			if k > 0:
				tt = maxf(tt, 0.0)
			if k < last:
				tt = minf(tt, 1.0)
			var base := line[k].lerp(line[k + 1], tt)
			var gb := gi * _mp
			var rb := ri * _mp
			var j := _rslot[ri] * 12
			for p in _gnp[gi]:
				var o := base + _ro[rb + p]
				var x := _goff[gb + p] + j
				_buf[x + 3] = o.x
				_buf[x + 7] = o.y
				_buf[x + 11] = o.z
			_gdirty[gi] = 1
			w += 1
	# rows in transit past the end (few): the table's pose (on the next belt's path)
	var trn := _btrn[bi]
	if trn > 0 or _bntr[bi] > 0:
		w += _transit_rows(_bobj[bi], _brec[bi], now)
	# still: no row can move on (all at their room or not moving, no glide) or the step is over
	if trn == 0 and now >= et + _ease_ms and (now >= until or not go_on):
		_bfl[bi] |= F_STILL
	return w


func _transit_rows(b: Belt, r: Variant, now: float) -> int:
	var tr: Array = r.tr
	var keep := PackedInt32Array()
	var w := 0
	for e in tr:
		if not (e is Array) or (e as Array).size() < 12:
			continue
		var q := int(e[0])
		var ri := -1
		for x in b.trs:
			if _rseq[x] == q:
				ri = x
				break
		if ri < 0:
			ri = _row_new(q, int(e[1]), int(e[2]), float(e[3]), float(e[4]))
			_seat(b, ri)
		keep.append(ri)
		var s: float = table._tr_s(e, now)
		if s != _rs[ri] and _rg[ri] >= 0:
			_put_full(ri, table._xf(r, s, _rside[ri], _rlift[ri]))
			_rs[ri] = s
			_rk[ri] = -2
			w += 1
	for x in b.trs:
		if not keep.has(x):
			_row_free(x)
	b.trs = keep
	_bntr[b.bi] = keep.size()
	_bnr[b.bi] = (_brids[b.bi] as PackedInt32Array).size() + keep.size()
	return w


# The rows of the rec changed (a word with other rows): ours again in the same order.
func _sync_rows(b: Belt, r: Variant, seq: PackedInt32Array) -> void:
	var kinds: PackedInt32Array = r.kind
	var strands: PackedInt32Array = r.strands
	var sides: PackedFloat32Array = r.side
	var lifts: PackedFloat32Array = r.lift
	var nn := seq.size()
	# most changes: rows gone at the front (onto the next belt) and/or new rows at the back, the rows
	# kept with the same fields: no lookup table
	var old := b.seq_last
	var rids0: PackedInt32Array = _brids[b.bi]
	var no := old.size()
	if no > 0 and nn > 0 and no == rids0.size() and kinds.size() == nn and strands.size() == nn \
			and sides.size() == nn and lifts.size() == nn:
		var k := old.find(seq[0])
		if k >= 0 and no - k <= nn:
			var m := no - k
			var same := true
			for i in m:
				var ri0 := rids0[k + i]
				if old[k + i] != seq[i] or _rkind[ri0] != kinds[i] or _rstr[ri0] != strands[i] \
						or _rside[ri0] != sides[i] or _rlift[ri0] != lifts[i]:
					same = false
					break
			if same:
				for i in k:
					_row_free(rids0[i])
				var keep := rids0.slice(k)
				keep.resize(nn)
				for i in range(m, nn):
					var rn := _row_new(seq[i], kinds[i], strands[i], sides[i], lifts[i])
					_seat(b, rn)
					keep[i] = rn
				_brids[b.bi] = keep
				_bnr[b.bi] = nn + _bntr[b.bi]
				b.seq_last = seq.duplicate()   # a copy: the table can change its array in place (shared, not copied)
				return
	var by := {}
	for ri in _brids[b.bi]:
		by[_rseq[ri]] = ri
	var out := PackedInt32Array()
	out.resize(seq.size())
	for i in seq.size():
		var q := seq[i]
		var e: Variant = by.get(q)
		var ri := -1
		if e != null:
			ri = int(e)
			by.erase(q)
			if _rkind[ri] != kinds[i] or _rstr[ri] != strands[i]:
				_unseat(ri)
				_rkind[ri] = kinds[i]
				_rstr[ri] = strands[i]
				_rside[ri] = sides[i]
				_rlift[ri] = lifts[i]
				_seat(b, ri)
			elif _rside[ri] != sides[i] or _rlift[ri] != lifts[i]:
				_rside[ri] = sides[i]
				_rlift[ri] = lifts[i]
				_rk[ri] = -1
				_rs[ri] = NAN
		else:
			ri = _row_new(q, kinds[i], strands[i], sides[i], lifts[i])
			_seat(b, ri)
		out[i] = ri
	for q in by:
		_row_free(int(by[q]))
	_brids[b.bi] = out
	_bnr[b.bi] = out.size() + _bntr[b.bi]
	b.seq_last = seq.duplicate()   # a copy: the table can change its array in place (shared, not copied)


func _unseat_all(b: Belt) -> void:
	var bi := b.bi
	for ri in _brids[bi]:
		_row_free(ri)
	for ri in b.trs:
		_row_free(ri)
	_brids[bi] = PackedInt32Array()
	b.trs = PackedInt32Array()
	b.seq_last = PackedInt32Array()
	_bnr[bi] = 0
	_bntr[bi] = 0
	_bfl[bi] = (_bfl[bi] & ~F_STILL) | F_TAKE
	_wake(bi)


# ------------------------------------------------------------------ belts and rows (flat arrays)

func _belt_new(pid: int, path: Node, r: Variant) -> Belt:
	var bi := -1
	if _nbfree > 0:
		_nbfree -= 1
		bi = _bfree[_nbfree]
	else:
		if _bn >= _bcap:
			_belt_grow()
		bi = _bn
		_bn += 1
	var b := Belt.new()
	b.bi = bi
	b.pid = pid
	b.path = path
	b.rec = r
	_bobj[bi] = b
	_brec[bi] = r
	_bfl[bi] = F_TAKE
	_bver[bi] = 0
	_bmark[bi] = _round
	_brids[bi] = PackedInt32Array()
	_bnr[bi] = 0
	_btrn[bi] = 0
	_bntr[bi] = 0
	_bs0[bi] = PackedFloat32Array()
	_bva[bi] = PackedFloat32Array()
	_brma[bi] = PackedFloat32Array()
	_be0a[bi] = PackedFloat32Array()
	_belts[pid] = b
	_cull_data(b)
	return b


func _belt_free(b: Belt) -> void:
	var bi := b.bi
	_cell_rm(b)
	_act_ok = false   # not in the visit list any more
	_bobj[bi] = null
	_brec[bi] = null
	_bb0[bi] = null
	_bline[bi] = null
	_bcum[bi] = null
	_bbases[bi] = null
	_brids[bi] = PackedInt32Array()
	_bs0[bi] = PackedFloat32Array()
	_bva[bi] = PackedFloat32Array()
	_brma[bi] = PackedFloat32Array()
	_be0a[bi] = PackedFloat32Array()
	_bfl[bi] = 0
	_bnr[bi] = 0
	if _nbfree >= _bfree.size():
		_bfree.resize(maxi(64, _bfree.size() * 2))
	_bfree[_nbfree] = bi
	_nbfree += 1
	b.bi = -1


func _belt_grow() -> void:
	var cap := maxi(256, _bcap * 2)
	_bobj.resize(cap)
	_brec.resize(cap)
	_bfl.resize(cap)
	_bver.resize(cap)
	_bmark.resize(cap)
	_bmid.resize(cap)
	_brad.resize(cap)
	_bt0.resize(cap)
	_buntil.resize(cap)
	_bet.resize(cap)
	_blen.resize(cap)
	_bl0.resize(cap)
	_bbz.resize(cap)
	_bb0.resize(cap)
	_bline.resize(cap)
	_bcum.resize(cap)
	_bbases.resize(cap)
	_brids.resize(cap)
	_bnr.resize(cap)
	_btrn.resize(cap)
	_bntr.resize(cap)
	_bs0.resize(cap)
	_bva.resize(cap)
	_brma.resize(cap)
	_be0a.resize(cap)
	_vis.resize(cap)
	_bcap = cap


func _row_new(q: int, kind: int, strands: int, side: float, lift: float) -> int:
	var ri := -1
	if _nrfree > 0:
		_nrfree -= 1
		ri = _rfree[_nrfree]
	else:
		if _rn >= _rcap:
			_row_grow()
		ri = _rn
		_rn += 1
	_rseq[ri] = q
	_rkind[ri] = kind
	_rstr[ri] = strands
	_rside[ri] = side
	_rlift[ri] = lift
	_rg[ri] = -1
	_rslot[ri] = -1
	_rs[ri] = NAN
	_rk[ri] = -1
	_rlocs[ri] = null
	return ri


func _row_free(ri: int) -> void:
	_unseat(ri)
	_rlocs[ri] = null
	if _nrfree >= _rfree.size():
		_rfree.resize(maxi(256, _rfree.size() * 2))
	_rfree[_nrfree] = ri
	_nrfree += 1


func _row_grow() -> void:
	var cap := maxi(1024, _rcap * 2)
	_rseq.resize(cap)
	_rkind.resize(cap)
	_rstr.resize(cap)
	_rside.resize(cap)
	_rlift.resize(cap)
	_rg.resize(cap)
	_rslot.resize(cap)
	_rs.resize(cap)
	_rk.resize(cap)
	_ro.resize(cap * _mp)
	_rlocs.resize(cap)
	_rcap = cap


# more room per row and group for parts (a group with more mesh parts than any before; rare)
func _set_mp(np: int) -> void:
	if np <= _mp:
		return
	var nm := np
	var ro := PackedVector3Array()
	ro.resize(_rcap * nm)
	for ri in _rn:
		for p in _mp:
			ro[ri * nm + p] = _ro[ri * _mp + p]
	_ro = ro
	var go := PackedInt32Array()
	go.resize(_gnp.size() * nm)
	for gi in _gnp.size():
		for p in _mp:
			go[gi * nm + p] = _goff[gi * _mp + p]
	_goff = go
	_mp = nm


# ------------------------------------------------------------------ slots and poses

# the row into the group its kind, the belt's level of detail and shadow say (no change: nothing)
func _seat(b: Belt, ri: int) -> void:
	var kind := _rkind[ri]
	if not b.lvls.has(kind):
		b.lvls[kind] = _lvl_for(kind, b.d)
	var g := _group(kind, int(b.lvls[kind]), b.sh)
	var gi := g.gi if g != null else -1
	if gi == _rg[ri]:
		return
	_unseat(ri)
	if g == null:
		return
	if g.n >= g.cap:
		_grow(g)
	var slot := g.n
	_rg[ri] = gi
	_rslot[ri] = slot
	g.owner[slot] = ri
	g.n += 1
	var strands := _rstr[ri]
	var lk := g.key * 4096 + (strands if strands >= 0 and strands < 4096 else 0)
	var locs: Variant = _locs.get(lk)
	if locs == null:
		locs = _locals_for(g, strands)
		_locs[lk] = locs
	_rlocs[ri] = locs
	var rb := ri * _mp
	var gb := gi * _mp
	for p in g.np:
		_ro[rb + p] = Vector3.ZERO
		# nothing drawn in the slot until the row is written (the slot can hold an old row's numbers)
		var x := _goff[gb + p] + slot * 12
		for c in 12:
			_buf[x + c] = 0.0
	_rk[ri] = -1
	_rs[ri] = NAN
	_gdirty[gi] = 1


func _unseat(ri: int) -> void:
	var gi := _rg[ri]
	if gi < 0:
		return
	var g: Group = _order[gi]
	var j := _rslot[ri]
	var last := g.n - 1
	if j != last:
		var mv := g.owner[last]
		for p in g.np:
			var a := g.off[p] + last * 12
			var z := g.off[p] + j * 12
			for c in 12:
				_buf[z + c] = _buf[a + c]
		g.owner[j] = mv
		_rslot[mv] = j
	g.owner[last] = -1
	g.n = last
	_gdirty[gi] = 1
	_rg[ri] = -1
	_rslot[ri] = -1
	_rs[ri] = NAN


func _basis_straight(ri: int, bb: Basis) -> void:
	var gi := _rg[ri]
	var lat := bb * Vector3(_rside[ri], _rlift[ri], 0.0)
	var j := _rslot[ri] * 12
	var rb := ri * _mp
	var gb := gi * _mp
	var locs: Array = _rlocs[ri]
	for p in _gnp[gi]:
		var loc: Transform3D = locs[p]
		_ro[rb + p] = lat + bb * loc.origin
		_put_basis(_goff[gb + p] + j, bb * loc.basis)
	_rk[ri] = 0


func _put_basis(x: int, m: Basis) -> void:
	_buf[x] = m.x.x
	_buf[x + 1] = m.y.x
	_buf[x + 2] = m.z.x
	_buf[x + 4] = m.x.y
	_buf[x + 5] = m.y.y
	_buf[x + 6] = m.z.y
	_buf[x + 8] = m.x.z
	_buf[x + 9] = m.y.z
	_buf[x + 10] = m.z.z


func _put_full(ri: int, xf: Transform3D) -> void:
	var gi := _rg[ri]
	var j := _rslot[ri] * 12
	var gb := gi * _mp
	var locs: Array = _rlocs[ri]
	for p in _gnp[gi]:
		var t: Transform3D = xf * (locs[p] as Transform3D)
		var x := _goff[gb + p] + j
		_put_basis(x, t.basis)
		_buf[x + 3] = t.origin.x
		_buf[x + 7] = t.origin.y
		_buf[x + 11] = t.origin.z
	_gdirty[gi] = 1


# the row's spot in the middle of its belt, as the fast path places it
func _spot(r: Variant, s: float) -> Vector3:
	if s > r.length and r.down_id != 0:
		return table._xf(r, s, 0.0, 0.0).origin
	return table._xf_on(r, s, 0.0, 0.0).origin


# ------------------------------------------------------------------ groups (game meshes)

# The game drawer's own picture of a kind (meshes with their materials, levels of detail, the
# shadow shape part), asked at runtime: [levels, cuts, base_scale, exact_cuts, rest, shadow_part, by_strands]
func _kd(kind: int) -> Array:
	var have: Variant = _kds.get(kind)
	if have != null:
		return have
	if _kd_why.has(kind) and Time.get_ticks_msec() - int(_kd_at.get(kind, 0)) < 2000:
		return []   # asked a moment ago without an answer: not every frame
	var out: Array = []
	var why := ""
	var host := _drawer_host()
	if host == null:
		why = "no drawer"
	elif not host.has_method("_kind_draw"):
		why = "no _kind_draw"
	else:
		var kd: Variant = host.call("_kind_draw", kind)
		var lv: Variant = kd.get("levels") if kd is Object else null
		var cuts := PackedFloat32Array()
		var cv: Variant = kd.get("cuts") if kd is Object else null
		if cv is PackedFloat32Array or cv is PackedFloat64Array or cv is Array:
			for x in cv:
				cuts.append(float(x))
		if not (kd is Object):
			why = "no kind draw"
		elif not (lv is Array) or (lv as Array).is_empty():
			why = "no levels"
		else:
			if cuts.is_empty():
				cuts.append(0.0)
			var rest: Variant = kd.get("rest")
			out = [lv, cuts, _num(kd.get("base_scale"), 1.0), _num(kd.get("exact_cuts"), 0.0) != 0.0,
				rest if rest is Basis else Basis.IDENTITY, int(_num(kd.get("shadow_part"), -1.0)),
				_num(kd.get("by_strands"), 0.0) != 0.0, kd]
	if out.is_empty():
		# only the plain picture (level 0) when the drawer's kind list is not there
		var parts: Variant = _batch.call("picture_of", kind, 50, true)
		if parts is Array and not (parts as Array).is_empty():
			var lvl0: Array = []
			var shape := -1
			for p in parts:
				if p is Dictionary:
					if bool(p.get("shadow", false)):
						shape = lvl0.size()
					lvl0.append({"mesh": p.get("mesh"), "local": p.get("local")})
			# picture_of's local has the rest and the scale for 50 strands in it already
			out = [[lvl0], PackedFloat32Array([0.0]), 1.0, true, Basis.IDENTITY, shape, false, null]
		elif _headless and host == null:
			# headless without any game drawer (nothing is drawn on this PC): a kind without meshes,
			# so the rows are still worked out (drawn_rows, the metrics) and nothing is left to a drawer
			out = [[[]], PackedFloat32Array([0.0]), 1.0, true, Basis.IDENTITY, -1, false, null]
		else:
			why += ", picture_of empty"
	if out.is_empty():
		_kd_why[kind] = why
		_kd_at[kind] = Time.get_ticks_msec()
		return out
	_kd_why.erase(kind)
	_kds[kind] = out
	return out


func _num(v: Variant, fallback: float) -> float:
	if v is float or v is int or v is bool:
		return float(v)
	return fallback


func _drawer_host() -> Object:
	if _host != null and is_instance_valid(_host):
		return _host
	var inst: Variant = _batch.get("instance")
	if inst != null and is_instance_valid(inst):
		_host = inst
	elif _pool != null:
		var pi: Variant = _pool.get("instance")
		if pi != null and is_instance_valid(pi):
			_host = pi
	return _host


func _group(kind: int, lvl: int, sh: bool) -> Group:
	var key := kind * 256 + lvl * 2 + (1 if sh else 0)
	var g: Group = _groups.get(key)
	if g != null:
		return g
	var kd := _kd(kind)
	if kd.is_empty():
		return null   # this kind cannot be drawn: belts carrying it go back to the game's drawer (_check)
	var levels: Array = kd[0]
	if lvl >= levels.size():
		lvl = levels.size() - 1
	var level: Array = levels[lvl] if lvl >= 0 else []
	var shape: int = kd[5]
	g = Group.new()
	g.key = key
	g.kind = kind
	for p in level.size():
		var part: Variant = level[p]
		if not (part is Dictionary) or not (part.get("mesh") is Mesh):
			continue
		if p == shape and not sh:
			continue   # no shadow for this belt: the shape part draws nothing
		g.parts.append({"mesh": part["mesh"], "local": part.get("local", Transform3D()), "shape": p == shape, "idx": p})
	g.np = g.parts.size()
	var holder := _holder()
	for p in g.np:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = g.parts[p]["mesh"]
		mm.custom_aabb = _box if _box.has_volume() else AABB(Vector3(-1e4, -1e3, -1e4), Vector3(2e4, 2e3, 2e4))
		var node := MultiMeshInstance3D.new()
		node.name = "K%dL%dS%dP%d" % [kind, lvl, 1 if sh else 0, p]
		node.multimesh = mm
		node.top_level = true
		node.lod_bias = float(kd[2])
		if shape >= 0:
			if bool(g.parts[p]["shape"]):
				node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
				if _shadow != null and _shadow.has_script_method("cast_bin"):
					_shadow.call("cast_bin", node, true, true)
			else:
				node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		else:
			node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if sh else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		holder.add_child(node)
		g.mms.append(mm)
		g.nodes.append(node)
	var offs := PackedInt32Array()
	offs.resize(g.np)
	g.off = offs
	_set_mp(g.np)
	g.gi = _order.size()
	_groups[key] = g
	_order.append(g)
	_gdirty.append(1)
	_gnp.append(g.np)
	_goff.resize(_order.size() * _mp)
	_grow(g)
	_drawn_ok = true
	return g


var _hold_node: Node3D = null
func _holder() -> Node3D:
	if _hold_node == null or not is_instance_valid(_hold_node):
		_hold_node = Node3D.new()
		_hold_node.name = "MPBeltShowMeshes"
		_hold_node.top_level = true
		add_child(_hold_node)
	return _hold_node


# more slots for a group: every region is laid out again in a new buffer (rare)
func _grow(g: Group) -> void:
	var want := maxi(INITIAL, g.cap * 2)
	var nb := PackedFloat32Array()
	for x in _order:
		var cap := want if x == g else x.cap
		var offs := PackedInt32Array()
		offs.resize(x.np)
		for p in x.np:
			var at := nb.size()
			if x.cap > 0 and x.n > 0:
				var a: int = x.off[p]
				nb.append_array(_buf.slice(a, a + x.n * 12))
			nb.resize(at + cap * 12)
			offs[p] = at
			_goff[x.gi * _mp + p] = at
		x.off = offs
	_buf = nb
	if g.cap != want:
		g.owner.resize(want)
		g.cap = want
		for mm in g.mms:
			mm.instance_count = want
		g.shown = -1
	for x in _order:
		_gdirty[x.gi] = 1


# A hay pile is not one model scaled by its strands: the kind has three pile sizes and a shadow as parts,
# and the game's poses_for() shows the one that fits and the others at scale 0.
func _tuft_locals(g: Group, kd: Array, strands: int) -> Variant:
	var obj: Variant = kd[7]
	if not (obj is Object) or int(_num((obj as Object).get("tuft_parts"), 0.0)) <= 0:
		return null
	var host := _drawer_host()
	if host == null or not host.has_method("poses_for"):
		return null
	var key := g.kind * 65536 + clampi(strands, 0, 65535)
	var poses: Variant = _tuft_poses.get(key)
	if poses == null:
		poses = host.call("poses_for", obj, strands, 1.0, true)
		_tuft_poses[key] = poses
	if not (poses is Array):
		return null
	var rest := Transform3D(kd[4] as Basis, Vector3.ZERO)
	var out: Array = []
	for p in g.np:
		var idx := int(g.parts[p].get("idx", p))
		if idx >= (poses as Array).size() or not ((poses as Array)[idx] is Transform3D):
			return null
		out.append(rest * ((poses as Array)[idx] as Transform3D))
	return out


func _locals_for(g: Group, strands: int) -> Array:
	var kd := _kd(g.kind)
	var tl: Variant = _tuft_locals(g, kd, strands)
	if tl is Array:
		return tl
	var scale := 1.0
	if bool(kd[6]):
		var sk := g.kind * 65536 + clampi(strands, 0, 65535)
		var sv: Variant = _scales.get(sk)
		if sv == null:
			var host := _drawer_host()
			if host != null and host.has_method("_scale_for") and kd[7] != null:
				sv = float(host.call("_scale_for", kd[7], strands))
			else:
				sv = pow(maxf(float(strands), 1.0) / 50.0, 1.0 / 3.0) * 0.42
			_scales[sk] = sv
		scale = float(sv)
	var rest := Transform3D(kd[4] as Basis, Vector3.ZERO)
	var scaling := Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * scale), Vector3.ZERO)
	var out: Array = []
	for p in g.np:
		out.append(rest * scaling * (g.parts[p]["local"] as Transform3D))
	return out


func _free_groups() -> void:
	for g in _order:
		for node in g.nodes:
			if is_instance_valid(node):
				node.queue_free()
	_groups.clear()
	_order.clear()
	_locs.clear()
	_kds.clear()
	_scales.clear()
	_tuft_poses.clear()
	_buf = PackedFloat32Array()
	_box = AABB()
	_drawn_ok = false
	_kd_why.clear()
	_kd_at.clear()
	_host = null
	_gdirty = PackedByteArray()
	_gnp = PackedInt32Array()
	_goff = PackedInt32Array()
	if _hold_node != null and is_instance_valid(_hold_node):
		_hold_node.queue_free()
	_hold_node = null


# every flat array empty (nothing hidden, nothing seated)
func _free_flat() -> void:
	_bcap = 0
	_bn = 0
	_nbfree = 0
	_bfree = PackedInt32Array()
	_bobj.clear()
	_brec.clear()
	_bfl = PackedInt32Array()
	_bver = PackedInt64Array()
	_bmark = PackedInt32Array()
	_bmid = PackedVector3Array()
	_brad = PackedFloat64Array()
	_bt0 = PackedFloat64Array()
	_buntil = PackedFloat64Array()
	_bet = PackedFloat64Array()
	_blen = PackedFloat64Array()
	_bl0 = PackedVector3Array()
	_bbz = PackedVector3Array()
	_bb0.clear()
	_bline.clear()
	_bcum.clear()
	_bbases.clear()
	_brids.clear()
	_bs0.clear()
	_bva.clear()
	_brma.clear()
	_be0a.clear()
	_bnr = PackedInt32Array()
	_btrn = PackedInt32Array()
	_bntr = PackedInt32Array()
	_rcap = 0
	_rn = 0
	_nrfree = 0
	_rfree = PackedInt32Array()
	_rseq = PackedInt32Array()
	_rkind = PackedInt32Array()
	_rstr = PackedInt32Array()
	_rside = PackedFloat32Array()
	_rlift = PackedFloat32Array()
	_rg = PackedInt32Array()
	_rslot = PackedInt32Array()
	_rs = PackedFloat64Array()
	_rk = PackedInt32Array()
	_ro = PackedVector3Array()
	_rlocs.clear()
	_mp = 4
	_cells.clear()
	_cellmap.clear()
	_vis = PackedInt32Array()
	_nvis = 0
	_vis_ok = false
	_act = PackedInt32Array()
	_nact = 0
	_bact = PackedByteArray()
	_act_ok = false
	_chg_on = false


# ------------------------------------------------------------------ helpers

func _release_all() -> void:
	for pid in _belts:
		_show(_belts[pid])
	_belts.clear()
	rows_written = 0
	_scan_i = -1
	_scan = []
	_scanv = []
	_scan_recs = {}
	_free_groups()
	_free_flat()
	active = false
	table = null
	bs = null


func _set_fault(why: String) -> void:
	if fault == "":
		fault = why
		push_warning("[NP] belt show off: " + why)
		if mp != null and is_instance_valid(mp) and mp.get("belt_draw") != null and mp.belt_draw.has_method("event"):
			mp.belt_draw.event("belt show off: " + why)
	# given back at the next frame's start (this can come in the middle of our belt loop)


# the game classes this needs, by name; "" or the reason
func _resolve() -> String:
	_batch = mp._game_class("BeltRunBatch")
	if _batch == null:
		return "no BeltRunBatch"
	for m in BATCH_API:
		if not (_batch as Script).has_script_method(m):
			return "BeltRunBatch.%s missing" % m
	if not (_batch as Script).has_script_method("picture_of"):
		return "BeltRunBatch.picture_of missing"
	_pool = mp._game_class("BeltRecordPool")
	_shadow = mp._game_class("CargoShadow")
	_cfg = get_node_or_null("/root/Cfg")
	var sl: Variant = mp._game_class("ShadowLod")
	var cm: Dictionary = (sl as Script).get_script_constant_map() if sl != null else {}
	_size_gain = float(cm.get("SIZE_GAIN", 0.0))
	_hold = float(cm.get("HOLD", 1.0))
	var bm: Dictionary = (_batch as Script).get_script_constant_map()
	_cargo_r = float(bm.get("CARGO_RADIUS", 0.45))
	_far_cut = float(bm.get("FAR_CUT", 1.0))
	return ""


func _player() -> Node3D:
	var w: Variant = null
	if mp != null and is_instance_valid(mp) and mp.get("world_sync") != null and is_instance_valid(mp.world_sync):
		w = mp.world_sync.get("world")
	if w == null:
		w = get_tree().current_scene
	var me: Variant = w.get("player") if w != null and is_instance_valid(w) else null
	if me == null or not is_instance_valid(me) or not (me as Node3D).is_inside_tree():
		return null
	return me as Node3D


# the camera's eye; the view list is made again when the camera moved or turned more than VIS_PAD
# covers since it was made, or its fov or the window changed; false: no camera (all in view)
func _cam() -> bool:
	if _headless:
		return false
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		return false
	var xf := cam.global_transform
	_eye = xf.origin
	if _vis_ok and _vis_cam:
		var vb := _vis_xf.basis
		if xf.origin.distance_squared_to(_vis_xf.origin) > VIS_MOVE * VIS_MOVE or cam.fov != _vis_fov \
				or (xf.basis.x - vb.x).length_squared() > _vis_turn * _vis_turn \
				or (xf.basis.y - vb.y).length_squared() > _vis_turn * _vis_turn \
				or (xf.basis.z - vb.z).length_squared() > _vis_turn * _vis_turn \
				or vp.get_visible_rect().size != _vis_size:
			_vis_ok = false
	return true
