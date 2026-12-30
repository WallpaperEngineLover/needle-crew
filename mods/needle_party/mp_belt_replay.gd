extends Node

# The guest's ROW TABLE: the rows the player SEES on belts while replaying the host's (mp_belt_show.gd
# draws them). The game's own belt core cannot be stopped from a script, so it keeps running underneath
# for pick-up and machines; mp_belts keeps its rows the host's by number and near the drawn spot.
#
# mp_belts (_sw_apply / _sw_belt) puts each host word in when its time comes on the display clock
# _sw_disp(). Each row is carried on per frame as the host's drawer does it: s = s0 + min(v x dt, room),
# dt from t0 up to `until`, then it stands.
# A row lives in one belt's list only: a word that puts it on belt B takes it off A in that frame; a word
# that takes it off A near A's end keeps it drawn (TRANSIT_MS), along B's path past A's end, until B's
# word comes, so a row over a joint is never on neither or on both belts.
# A row our player takes is gone here at once (taken()); our own catches are put in as standing rows
# until the host's row comes (mp_belts _sw_local).
#
# Created by mp_belts (guest only). Only plain calls on the belt's run object by name, every one checked
# first (mp_belts ST_API_SCRIPT): the demo build lacks some game functions.

const Motion = preload("mp_belt_motion.gd")
const EASE_MAX := 0.20       # m: a correction this small glides
const EASE_MIN := 0.002
const EASE_MS := 80.0
const TRANSIT_MS := 300.0    # a row taken off near a belt's end waits this long for the next belt's word
const TRANSIT_END_M := 0.8   # ... when it is drawn this close to the end (else it is gone at once)
const GEO_MS := 2000         # a belt's shape read again this often (building can change it)
const SWEEP_MS := 1000
const LOCAL_SEQ := 1500000000   # mp_belts ST_LOCAL_SEQ: our own catches

var bs: Node = null          # mp_belts
var fault := ""              # non-empty: the table got data it cannot use (mp_belts' health watch falls back)

class Rec:
	var path: Node = null
	var pid := 0
	var run: Variant = null
	var key := ""
	var fed := false          # a word for it came
	var ver := 0              # +1 on any change of its rows, spots, clock, glide, transit list or shape (the
	                          # drawer skips a belt whose ver it has drawn; one Rec per belt for its whole life)
	var ok := false           # its shape is read
	var geo_at := -100000
	var line := PackedVector3Array()
	var cum := PackedFloat64Array()
	var bases: Array[Basis] = []
	var straight := true
	var basis0 := Basis()
	var length := 0.0
	var mid := Vector3.ZERO
	var rad := 0.0
	var down_id := 0          # the next belt (path instance id), 0 none
	var down_s0 := NAN        # where this belt's end is on the next belt (its s); NAN not known yet (_down_s0)
	# the rows of the last word, front first as the host has them; one step clock for all
	var seq := PackedInt32Array()
	var kind := PackedInt32Array()
	var strands := PackedInt32Array()
	var side := PackedFloat32Array()
	var lift := PackedFloat32Array()
	var s0 := PackedFloat32Array()
	var v := PackedFloat32Array()
	var room := PackedFloat32Array()
	var e0 := PackedFloat32Array()
	var t0 := 0.0             # display ms the rows were at s0
	var until := 0.0          # display ms they are carried on up to
	var et := 0.0             # display ms the glides started
	# rows a word took off near the end, until the next belt's word has them:
	# [seq, kind, strands, side, lift, s0, v, room, t0, until, e0, et, gone]
	var tr: Array = []

var _recs := {}              # path instance id -> Rec
var _where := {}             # row seq -> Rec it is on (in its rows or its transit list)
var _tr_recs := {}           # path instance id -> Rec with transit rows
var _sweep_at := 0
# counters
var eased := 0
var snapped := 0
var transit_lost := 0        # rows waiting at a joint that timed out
var _chg := {}               # path instance id -> Rec changed (ver) since the drawer last asked (changed_take)
var _way := PackedFloat32Array()   # what Motion.way() says of one row
var snap_log: Array = []     # the first rows put somewhere at once (test tools): what was known then

func _snap_note(r: Rec, q: int, prev: float, ns: float, nv: float, nr: float, t0: float, now: float, aim: float, to: float) -> void:
	if snap_log.size() < 400:
		snap_log.append("%s q=%d len=%.1f drawn=%.2f host=%.2f v=%.2f room=%.2f state=%.0fms ago aim=%.2f in %.0fms last word %.0fms ago" % [
			r.key, q, r.length, prev, ns, nv, nr, now - t0, aim, to - now, now - r.t0])


func _ready() -> void:
	_way.resize(5)


func clear() -> void:
	fault = ""
	# the records stay (the drawer may hold them): emptied, not fed until a word comes again
	for pid in _recs:
		var r: Rec = _recs[pid]
		r.fed = false
		r.seq = PackedInt32Array()
		r.kind = PackedInt32Array()
		r.strands = PackedInt32Array()
		r.side = PackedFloat32Array()
		r.lift = PackedFloat32Array()
		r.s0 = PackedFloat32Array()
		r.v = PackedFloat32Array()
		r.room = PackedFloat32Array()
		r.e0 = PackedFloat32Array()
		r.tr = []
		_bump(r)
	_where.clear()
	_tr_recs.clear()


# ------------------------------------------------------------------ geometry

func _rec_for(path: Node) -> Rec:
	var pid := path.get_instance_id()
	var r: Rec = _recs.get(pid)
	if r == null:
		r = Rec.new()
		r.path = path
		r.pid = pid
		if bs != null and bs.has_method("_key_of"):
			r.key = bs._key_of(path)
		_recs[pid] = r
	var now := Time.get_ticks_msec()
	if not r.ok or now - r.geo_at >= GEO_MS:
		r.geo_at = now
		_geo_read(r)
	return r


# This belt has a new number: turned round or built anew. Its line is read again with its next word.
func reshape(path: Node) -> void:
	var r: Rec = _recs.get(path.get_instance_id())
	if r != null:
		r.geo_at = -GEO_MS
		if bs != null and bs.has_method("_key_of"):
			r.key = bs._key_of(path)


func _geo_read(r: Rec) -> void:
	var run: Variant = r.path.get("run") if is_instance_valid(r.path) else null
	if run == null or not (run is Object) or not is_instance_valid(run):
		r.ok = false
		return
	r.run = run
	var lv: Variant = run.call("line")
	if not (lv is PackedVector3Array) or (lv as PackedVector3Array).size() < 2:
		r.ok = false
		return
	var line: PackedVector3Array = lv
	var len0 := float(run.call("length"))
	var dn0: Variant = r.path.get("downstream")
	var did := (dn0 as Node).get_instance_id() if dn0 != null and dn0 is Node and is_instance_valid(dn0) and dn0 != r.path else 0
	if r.ok and r.line == line and r.length == len0 and r.down_id == did:
		r.down_s0 = NAN   # found again when needed (the next belt's own shape may have changed)
		return   # the same shape as read last time
	var cv: Variant = run.call("cum")
	var bv: Variant = run.call("seg_bases")
	if not (bv is Array):
		r.ok = false
		return
	var cum := PackedFloat64Array()
	if cv is PackedFloat32Array or cv is PackedFloat64Array or cv is Array:
		for x in cv:
			cum.append(float(x))
	if cum.size() != line.size():
		r.ok = false
		return
	var bases: Array[Basis] = []
	for b in bv:
		if b is Basis:
			bases.append(b)
	if bases.size() < line.size() - 1:
		r.ok = false
		return
	_bump(r)
	r.line = line
	r.cum = cum
	r.bases = bases
	r.straight = bool(run.call("is_straight"))
	var b0: Variant = run.call("basis_at_start")
	r.basis0 = b0 if b0 is Basis else bases[0]
	r.length = len0
	var mv: Variant = r.path.get("_mid")
	var m := Vector3.ZERO
	if mv is Vector3:
		m = mv
	else:
		for p in line:
			m += p
		m /= float(line.size())
	r.mid = m
	var rad := 0.0
	for p in line:
		rad = maxf(rad, p.distance_to(m))
	r.rad = rad
	r.down_id = did
	r.down_s0 = NAN   # found when first needed (_down_s0), from the next belt's record: no recursion
	r.ok = true


# where this belt's end is on the next belt (its s); NAN while the next belt has no record yet
func _down_s0(r: Rec) -> float:
	if not is_nan(r.down_s0) or r.down_id == 0:
		return r.down_s0
	var d: Rec = _recs.get(r.down_id)
	if d == null or not d.ok or r.line.is_empty():
		return NAN
	r.down_s0 = _closest_s(d, r.line[r.line.size() - 1])
	return r.down_s0


# the s on belt d closest to point p
func _closest_s(d: Rec, p: Vector3) -> float:
	var best := INF
	var bs_ := 0.0
	for k in d.line.size() - 1:
		var a := d.line[k]
		var ab := d.line[k + 1] - a
		var l2 := ab.length_squared()
		var t := 0.0 if l2 <= 1e-9 else clampf((p - a).dot(ab) / l2, 0.0, 1.0)
		var dd := (a + ab * t).distance_squared_to(p)
		if dd < best:
			best = dd
			bs_ = d.cum[k] + (d.cum[k + 1] - d.cum[k]) * t
	return bs_


# a row's pose at s on belt r (no rest, no scale): straight belts from the start, bent ones by
# segment; before the start and past the end along the first / last segment
func _xf_on(r: Rec, s: float, side: float, lift: float) -> Transform3D:
	if r.straight:
		var b := r.basis0
		return Transform3D(b, r.line[0] + b.x * side + b.y * lift + b.z * s)
	var last := r.line.size() - 2
	var k := 0
	while k < last and s > r.cum[k + 1]:
		k += 1
	var b2: Basis = r.bases[k]
	var span: float = r.cum[k + 1] - r.cum[k]
	var t := 0.0 if span <= 1e-9 else (s - r.cum[k]) / span
	if k > 0:
		t = maxf(t, 0.0)
	if k < last:
		t = minf(t, 1.0)
	return Transform3D(b2, r.line[k].lerp(r.line[k + 1], t) + b2.x * side + b2.y * lift)


# past the end: on the next belt's path (the seam stays where the next belt has it)
func _xf(r: Rec, s: float, side: float, lift: float) -> Transform3D:
	if s > r.length and r.down_id != 0:
		var d: Rec = _recs.get(r.down_id)
		var d0 := _down_s0(r)
		if d != null and d.ok and not is_nan(d0):
			return _xf_on(d, d0 + s - r.length, side, lift)
	return _xf_on(r, s, side, lift)


# ------------------------------------------------------------------ the rows

# how much of a glide begun at `et` is left now: 1 to 0
static func _ease_left(now: float, et: float) -> float:
	var p := (now - et) / EASE_MS
	if p >= 1.0:
		return 0.0
	p = maxf(p, 0.0)
	return 1.0 - p * p * (3.0 - 2.0 * p)


static func _drawn(s0: float, v: float, room: float, e0: float, t0: float, until: float, et: float, now: float) -> float:
	var x := s0
	if v > 0.0:
		var lead := maxf((minf(now, until) - t0) * 0.001, 0.0)
		x += minf(v * lead, maxf(room, 0.0))
	if e0 != 0.0:
		x += e0 * _ease_left(now, et)
	return x


func _row_s(r: Rec, i: int, now: float) -> float:
	return _drawn(r.s0[i], r.v[i], r.room[i], r.e0[i], r.t0, r.until, r.et, now)


static func _tr_s(e: Array, now: float) -> float:
	return _drawn(float(e[5]), float(e[6]), float(e[7]), float(e[10]), float(e[8]), float(e[9]), float(e[11]), now)


# Where row q is drawn now, in belt `to`'s s (its own belt, or the belt before it); NAN if unknown.
# Takes it off the list it is on.
func _take_prev(q: int, to: Rec, now: float) -> float:
	var r: Rec = _where.get(q)
	if r == null:
		return NAN
	_where.erase(q)
	var s := NAN
	var i := r.seq.find(q)
	if i >= 0:
		s = _row_s(r, i, now)
		_rm_row(r, i)
	else:
		for j in r.tr.size():
			if int(r.tr[j][0]) == q:
				s = _tr_s(r.tr[j], now)
				r.tr.remove_at(j)
				_bump(r)
				if r.tr.is_empty():
					_tr_recs.erase(r.pid)
				break
	if is_nan(s) or r == to:
		return s
	if r.down_id == to.pid:
		var d0 := _down_s0(r)
		return NAN if is_nan(d0) else d0 + s - r.length   # past r's end: on `to` from where r's end is on it
	# a splitter's other way out
	if r.ok and to.ok and not r.line.is_empty():
		var end := r.line[r.line.size() - 1]
		var at := _closest_s(to, end)
		if _xf_on(to, at, 0.0, 0.0).origin.distance_to(end) < FORK_M:
			return at + s - r.length
	return NAN


const FORK_M := 0.6   # m from a belt's end to one that takes its rows on


func _rm_row(r: Rec, i: int) -> void:
	_bump(r)
	r.seq.remove_at(i)
	r.kind.remove_at(i)
	r.strands.remove_at(i)
	r.side.remove_at(i)
	r.lift.remove_at(i)
	r.s0.remove_at(i)
	r.v.remove_at(i)
	r.room.remove_at(i)
	r.e0.remove_at(i)


# One belt of a host word (mp_belts _sw_belt): `want` the host's rows we show (front first), each
# at word index want_k[j] in ss / vs / rs from offset b; t0 / until on the display clock; `locals`
# our own catches on it: [seq, s, kind, strands, side, lift, (speed, room)] (s at t0, like the
# host's). Replaces the belt's rows.
func put(path: Node, want: PackedInt32Array, want_k: PackedInt32Array, ss: PackedFloat32Array, vs: PackedFloat32Array,
		rs: PackedFloat32Array, b: int, t0: float, until: float, now: float, locals: Array, aims: Variant = null) -> void:
	var n := want.size()
	if want_k.size() != n:
		fault = "word rows and indexes differ"
		return
	for j in n:
		var kk := b + want_k[j]
		if kk < 0 or kk >= ss.size() or kk >= vs.size() or kk >= rs.size():
			fault = "word index out of range"
			return
	for e in locals:
		if not (e is Array) or (e as Array).size() < 6:
			fault = "bad local row"
			return
	var r := _rec_for(path)
	r.fed = true
	if locals.is_empty() and want == r.seq and r.s0.size() == n and r.v.size() == n and r.room.size() == n and r.e0.size() == n:
		_put_same(r, want_k, ss, vs, rs, b, t0, until, now, aims)
		return
	var nl := locals.size()
	var nseq := want
	if nl > 0:
		nseq = want.duplicate()
		for e in locals:
			nseq.append(int(e[0]))
	var same := nseq == r.seq
	var kind := PackedInt32Array()
	var strands := PackedInt32Array()
	var side := PackedFloat32Array()
	var lift := PackedFloat32Array()
	var s0 := PackedFloat32Array()
	var v := PackedFloat32Array()
	var room := PackedFloat32Array()
	var e0 := PackedFloat32Array()
	var m := n + nl
	s0.resize(m)
	v.resize(m)
	room.resize(m)
	e0.resize(m)
	var old_i := {}
	if same:
		kind = r.kind
		strands = r.strands
		side = r.side
		lift = r.lift
	else:
		kind.resize(m)
		strands.resize(m)
		side.resize(m)
		lift.resize(m)
		for i in r.seq.size():
			old_i[r.seq[i]] = i
	# aims: what Motion.future() found ([] nothing), null = small corrections glide, no aiming ahead
	var glide := aims is Array
	var ahead: Array = aims if glide else []
	var known := not ahead.is_empty()
	var to := float(ahead[0]) if known else now + Motion.GUESS_MS
	var aim_s: PackedFloat32Array = ahead[1] if known else PackedFloat32Array()
	var aim_m: PackedFloat32Array = ahead[2] if known else PackedFloat32Array()
	# the old rows' clock and glide, and the new word's, once for all rows (as _drawn works it out)
	var lead_o := maxf((minf(now, r.until) - r.t0) * 0.001, 0.0)
	var ease_o := _ease_left(now, r.et)
	var lead_n := maxf((minf(now, until) - t0) * 0.001, 0.0)
	var o_s0 := r.s0
	var o_v := r.v
	var o_room := r.room
	var o_e0 := r.e0
	for j in m:
		var q := nseq[j]
		var ns: float
		var nv: float
		var nr: float
		if j < n:
			var k := b + want_k[j]
			ns = ss[k]
			nv = vs[k]
			nr = rs[k]
		else:
			var le: Array = locals[j - n]
			ns = float(le[1])
			nv = float(le[6]) if le.size() >= 8 else 0.0
			nr = float(le[7]) if le.size() >= 8 else 0.0
		s0[j] = ns
		v[j] = nv
		room[j] = nr
		# where it is drawn now: this belt's last word, or the belt before it (the same frame)
		var prev := NAN
		if same:
			prev = o_s0[j] + o_e0[j] * ease_o
			var ov := o_v[j]
			if ov > 0.0:
				prev += minf(ov * lead_o, maxf(o_room[j], 0.0))
		else:
			var oi: Variant = old_i.get(q)
			if oi != null:
				var o := int(oi)
				prev = _row_s(r, o, now)
				kind[j] = r.kind[o]
				strands[j] = r.strands[o]
				side[j] = r.side[o]
				lift[j] = r.lift[o]
			else:
				var from: Rec = _where.get(q)
				var fi := from.seq.find(q) if from != null and from != r else -1
				if fi >= 0:
					kind[j] = from.kind[fi]
					strands[j] = from.strands[fi]
					side[j] = from.side[fi]
					lift[j] = from.lift[fi]
				else:
					_fields(j, q, kind, strands, side, lift, locals, n, r.run)
				prev = _take_prev(q, r, now)
		if glide:
			var kk := want_k[j] if j < n else -1
			var has := known and kk >= 0
			Motion.way(ns, nv, nr, t0, now, prev, aim_s[kk] if has else NAN, aim_m[kk] if has else 0.0, to, _way)
			s0[j] = _way[0]
			v[j] = _way[1]
			room[j] = _way[2]
			e0[j] = _way[3]
			if _way[4] > 0.0:
				snapped += 1
				_snap_note(r, nseq[j], prev, ns, nv, nr, t0, now, aim_s[kk] if has else NAN, to)
			else:
				eased += 1
		elif not is_nan(prev):
			var d := prev - ns - (minf(nv * lead_n, maxf(nr, 0.0)) if nv > 0.0 else 0.0)
			var a := absf(d)
			if a > EASE_MIN and a < EASE_MAX:
				e0[j] = d
				eased += 1
			elif a >= EASE_MAX:
				snapped += 1
	if not same:
		# rows this word took off: near the end (the next belt's word may come later) they wait
		var nset := {}
		for q in nseq:
			nset[q] = true
		var taken: Dictionary = bs._taken if bs != null else {}
		var tnow := Time.get_ticks_msec()
		for i in r.seq.size():
			var q := r.seq[i]
			if nset.has(q):
				continue
			if _where.get(q) == r:
				_where.erase(q)
			var gone_taken := taken.has(q) and tnow - int(taken[q]) < 1500
			if gone_taken or r.down_id == 0 or q >= LOCAL_SEQ:
				continue
			var sd := _row_s(r, i, now)
			if sd < r.length - TRANSIT_END_M:
				continue
			r.tr.append([q, r.kind[i], r.strands[i], r.side[i], r.lift[i], r.s0[i], r.v[i], r.room[i], r.t0, r.until,
				r.e0[i], r.et, now])
			_where[q] = r
			_tr_recs[r.pid] = r
		for q in nseq:
			_where[q] = r
	r.seq = nseq
	r.kind = kind
	r.strands = strands
	r.side = side
	r.lift = lift
	r.s0 = s0
	r.v = v
	r.room = room
	r.e0 = e0
	r.t0 = now if glide else t0
	r.until = to + Motion.GRACE_MS if glide else until
	r.et = now
	_bump(r)


# put() when the word has the same rows in the same order (most words): the spots and the clock
# change, glides as put() works them out, the arrays written in place
func _put_same(r: Rec, want_k: PackedInt32Array, ss: PackedFloat32Array, vs: PackedFloat32Array, rs: PackedFloat32Array,
		b: int, t0: float, until: float, now: float, aims: Variant) -> void:
	var lead_o := maxf((minf(now, r.until) - r.t0) * 0.001, 0.0)
	var ease_o := _ease_left(now, r.et)
	var glide := aims is Array
	var ahead: Array = aims if glide else []
	var known := not ahead.is_empty()
	var to := float(ahead[0]) if known else now + Motion.GUESS_MS
	var aim_s: PackedFloat32Array = ahead[1] if known else PackedFloat32Array()
	var aim_m: PackedFloat32Array = ahead[2] if known else PackedFloat32Array()
	# every row stands, and stands where the table has it: the drawer need not take the belt again
	if (not known or _aims_stand(want_k, ss, b, aim_s)) and _all_stand(r, want_k, ss, vs, rs, b, lead_o, ease_o):
		return
	var lead_n := maxf((minf(now, until) - t0) * 0.001, 0.0)
	# copies: the drawer holds the old ones until it takes this belt again
	var s0 := r.s0.duplicate()
	var v := r.v.duplicate()
	var room := r.room.duplicate()
	var e0 := r.e0.duplicate()
	for j in want_k.size():
		var k := b + want_k[j]
		var ns := ss[k]
		var nv := vs[k]
		var nr := rs[k]
		var prev := s0[j] + e0[j] * ease_o
		var ov := v[j]
		if ov > 0.0:
			prev += minf(ov * lead_o, maxf(room[j], 0.0))
		if glide:
			var kk := want_k[j]
			Motion.way(ns, nv, nr, t0, now, prev, aim_s[kk] if known else NAN, aim_m[kk] if known else 0.0, to, _way)
			s0[j] = _way[0]
			v[j] = _way[1]
			room[j] = _way[2]
			e0[j] = _way[3]
			if _way[4] > 0.0:
				snapped += 1
				_snap_note(r, r.seq[j], prev, ns, nv, nr, t0, now, aim_s[kk] if known else NAN, to)
			else:
				eased += 1
			continue
		var d := prev - ns - (minf(nv * lead_n, maxf(nr, 0.0)) if nv > 0.0 else 0.0)
		var a := absf(d)
		var ne := 0.0
		if a > EASE_MIN and a < EASE_MAX:
			ne = d
			eased += 1
		elif a >= EASE_MAX:
			snapped += 1
		s0[j] = ns
		v[j] = nv
		room[j] = nr
		e0[j] = ne
	r.s0 = s0
	r.v = v
	r.room = room
	r.e0 = e0
	r.t0 = now if glide else t0
	r.until = to + Motion.GRACE_MS if glide else until
	r.et = now
	_bump(r)


# The host sends nothing of a belt that stands as it stood. A row it lets go again (a splitter's mouth, a
# queue that moves up) would only be seen here when the word came on: it stood too long and then leapt after
# the host's. So a word is looked at `gap_ms` before its time, and belts of it that stand here by then start
# for its spots, on time.
# queue: [[due, word], ...]; path_of(belt number) -> Node or null; downs_of(belt number) -> as for Motion.future.
func look_ahead(queue: Array, now: float, gap_ms: float, path_of: Callable, downs_of: Callable) -> void:
	for w in queue:
		if float(w[0]) > now + gap_ms:
			return
		var d: Dictionary = w[1]
		if d.has("seen") or not d.has("ix"):
			continue
		d["seen"] = true
		for kid in (d["ix"] as Dictionary):
			var p: Variant = path_of.call(kid)
			if not is_instance_valid(p):
				continue
			var r: Rec = _recs.get((p as Node).get_instance_id())
			if r == null or not r.fed or r.seq.is_empty():
				continue
			# still under way to a spot of a word before this one: that word's successor is this one
			if now < r.until - Motion.GRACE_MS and r.v.count(0.0) < r.v.size():
				continue
			_set_off(r, Motion.future(queue, kid, r.seq, now, downs_of.call(kid)), now)


func _set_off(r: Rec, ahead: Array, now: float) -> void:
	if ahead.is_empty():
		return
	var to := float(ahead[0])
	var spots: PackedFloat32Array = ahead[1]
	var more: PackedFloat32Array = ahead[2]
	var n := r.seq.size()
	var at := PackedFloat32Array()
	at.resize(n)
	var go := false
	for i in n:
		at[i] = _row_s(r, i, now)
		if spots[i] > at[i] + 0.01:   # (NAN: no)
			go = true
	if not go:
		return
	var s0 := PackedFloat32Array()
	var v := PackedFloat32Array()
	var room := PackedFloat32Array()
	var e0 := PackedFloat32Array()
	s0.resize(n)
	v.resize(n)
	room.resize(n)
	e0.resize(n)
	for i in n:
		s0[i] = at[i]
		if is_nan(spots[i]):
			# not in a later word: on as it goes now
			v[i] = r.v[i]
			room[i] = maxf(r.room[i] - maxf(at[i] - r.s0[i], 0.0), 0.0)
			continue
		var gap := maxf(spots[i] - at[i], 0.0)
		# as in Motion.way: catching up, but never a flash
		var usual := maxf(r.v[i], more[i] / (Motion.GRACE_MS * 0.001))
		v[i] = minf(gap / maxf((to - now) * 0.001, 0.001), maxf(usual * 1.6 + 0.3, 2.0))
		room[i] = gap + more[i] if gap > 0.0 else 0.0
	r.s0 = s0
	r.v = v
	r.room = room
	r.e0 = e0
	r.t0 = now
	r.until = to + Motion.GRACE_MS
	r.et = now
	_bump(r)


func _aims_stand(want_k: PackedInt32Array, ss: PackedFloat32Array, b: int, aim_s: PackedFloat32Array) -> bool:
	for k in want_k:
		if not absf(aim_s[k] - ss[b + k]) <= EASE_MIN:   # (NAN: it goes somewhere)
			return false
	return true


func _all_stand(r: Rec, want_k: PackedInt32Array, ss: PackedFloat32Array, vs: PackedFloat32Array, rs: PackedFloat32Array,
		b: int, lead_o: float, ease_o: float) -> bool:
	for j in want_k.size():
		var k := b + want_k[j]
		if vs[k] > 0.0 and rs[k] > 0.0:
			return false   # the word's row moves
		var ov := r.v[j]
		var orm := maxf(r.room[j], 0.0)
		if ov > 0.0 and orm > 0.0 and ov * lead_o < orm:
			return false   # ours still moves (or stopped at `until`, short of its room)
		if r.e0[j] != 0.0 and ease_o > 0.0:
			return false   # gliding
		var prev := r.s0[j] + (minf(ov * lead_o, orm) if ov > 0.0 else 0.0)
		if absf(prev - ss[k]) > EASE_MIN:
			return false
	return true


func grown(q: int, strands: int) -> void:
	var r: Rec = _where.get(q)
	var i := r.seq.find(q) if r != null else -1
	if i < 0:
		return
	r.strands = r.strands.duplicate()
	r.strands[i] = strands
	_bump(r)


func _bump(r: Rec) -> void:
	r.ver += 1
	_chg[r.pid] = r


# For the drawer: the records (Rec) whose ver changed since the last call (rows, spots, clock, glide,
# transit list or shape), each once; the list is cleared. A Rec of a belt that is gone may be in it
# (check r.path). One caller only (the drawer): a second one would take the first one's changes.
func changed_take() -> Array:
	if _chg.is_empty():
		return []
	var out := _chg.values()
	_chg.clear()
	return out


func _fields(j: int, q: int, kind: PackedInt32Array, strands: PackedInt32Array, side: PackedFloat32Array,
		lift: PackedFloat32Array, locals: Array, n: int, run: Variant) -> void:
	if j >= n:
		var le: Array = locals[j - n]
		kind[j] = int(le[2])
		strands[j] = int(le[3])
		side[j] = float(le[4])
		lift[j] = float(le[5])
		return
	var st: Variant = bs._sw_stat_of(q) if bs != null else null
	if st is Array and (st as Array).size() >= 7:
		kind[j] = int(st[0])
		strands[j] = int(st[1])
		side[j] = float(st[5])
		lift[j] = float(st[6])
		return
	# fixed fields no longer cached (mp_belts clears them now and then): our core's row with that number
	if not is_instance_valid(run):
		return
	var f := int(run.call("first"))
	for i in range(f, f + int(run.call("count"))):
		if int(run.call("seq_of", i)) == q:
			kind[j] = int(run.call("kind_of", i))
			strands[j] = int(run.call("strands_of", i))
			side[j] = float(run.call("side_of", i))
			lift[j] = float(run.call("lift_of", i))
			return


# Our own catch (mp_belts _sw_on_caught): drawn from this frame on, at `s` now, moving at v up to `room`
# more, until the belt's next word has it among its locals. Only on a belt the host's words feed (on
# another one the game draws our core's rows, this one too).
func add_local(path: Node, q: int, s: float, kind: int, strands: int, side: float, lift: float, v: float, room: float,
		now: float) -> void:
	if not is_instance_valid(path):
		return
	var r: Rec = _recs.get(path.get_instance_id())
	if r == null or not r.fed or r.seq.has(q):
		return
	var lead := maxf((minf(now, r.until) - r.t0) * 0.001, 0.0)
	var mv := v * lead if v > 0.0 else 0.0
	r.seq.append(q)
	r.kind.append(kind)
	r.strands.append(strands)
	r.side.append(side)
	r.lift.append(lift)
	r.s0.append(s - mv)
	r.v.append(v)
	r.room.append(maxf(room, 0.0) + mv)
	r.e0.append(0.0)
	_bump(r)
	_where[q] = r


# our player took row q (or our own catch went): gone from the table now
func taken(q: int) -> void:
	var r: Rec = _where.get(q)
	if r == null:
		return
	_take_prev(q, r, 0.0)


# once a frame (mp_belts _sw_tick): rows waiting for the next belt's word time out; belts gone
func tick(now: float) -> void:
	if not _tr_recs.is_empty():
		# a late word (lag, jitter) is late for both belts: wait longer the further behind we draw
		var wait := maxf(TRANSIT_MS, float(bs.buffer_ms) * 2.0 + 150.0) if bs != null else TRANSIT_MS
		for pid in _tr_recs.keys():
			var r: Rec = _tr_recs[pid]
			var j := r.tr.size() - 1
			while j >= 0:
				if now - float(r.tr[j][12]) > wait:
					var q := int(r.tr[j][0])
					if _where.get(q) == r and r.seq.find(q) < 0:
						_where.erase(q)
					r.tr.remove_at(j)
					_bump(r)
					transit_lost += 1
				j -= 1
			if r.tr.is_empty():
				_tr_recs.erase(pid)
	var t := Time.get_ticks_msec()
	if t - _sweep_at >= SWEEP_MS:
		_sweep_at = t
		for pid in _recs.keys():
			var r: Rec = _recs[pid]
			if not is_instance_valid(r.path) or not r.path.is_inside_tree():
				for q in r.seq:
					if _where.get(q) == r:
						_where.erase(q)
				for e in r.tr:
					if _where.get(int(e[0])) == r:
						_where.erase(int(e[0]))
				_recs.erase(pid)
				_tr_recs.erase(pid)
				_chg.erase(pid)


# ------------------------------------------------------------------ for the drawer and the tools

# This belt's rows as drawn at `now_disp` (the display clock, mp_belts _sw_disp()): appends kind,
# strands and the world pose (no rest, no scale; the row's lane side / lift applied) of each;
# rows past the end are on the next belt's path. Returns how many.
func rows_into(path: Node, now_disp: float, out_kinds: PackedInt32Array, out_strands: PackedInt32Array, out_xf: Array) -> int:
	if path == null:
		return 0
	var r: Rec = _recs.get(path.get_instance_id())
	if r == null or not r.ok:
		return 0
	var n := r.seq.size()
	for i in n:
		var s := _row_s(r, i, now_disp)
		out_kinds.append(r.kind[i])
		out_strands.append(r.strands[i])
		out_xf.append(_xf(r, s, r.side[i], r.lift[i]))
	for e in r.tr:
		out_kinds.append(int(e[1]))
		out_strands.append(int(e[2]))
		out_xf.append(_xf(r, _tr_s(e, now_disp), float(e[3]), float(e[4])))
	return n + r.tr.size()


func _disp() -> float:
	return bs._sw_disp() if bs != null else 0.0
