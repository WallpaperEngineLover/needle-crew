extends "res://mods/needle_party/mp_testlib.gd"
# A guest's pitchfork load onto a belt (owner's report 2026-12-07, 1.0.5 over Steam: the guest
# forked hay onto a conveyor and each load sold for about one strand). Uses the game's own
# Pitchfork: equip it, scoop() at the heap's flank, look at the middle of a belt, dump().
# Rounds: guest_near (host ~3 m from the stand's belt), guest_far (host far off), host (baseline).
# Fresh Day-0 game: the loads go onto the sell stand's belt. With MP_FORK_SAVE=1 the host loads
# save slot 1 instead (copy a save with a conveyor to the stand there) and the loads go onto the
# longest placed belt.
# Per round both sides log the stand's own sales (`sold`), shared hay_sold, the strand counters,
# the piles, and (for 25 s after the dump) every signal of the target belt and the stand's belt,
# their rows per physics frame, and what became of each straw a belt caught.
# Pass: a guest load sells about what the host's own load sells (shared hay_sold), every straw
# the guest's belt caught reaches the host (guest mp_trace with DIAG: "on the host now"), and the
# piles beside the belt are the same on both sides.
# Out: MP_SYNC/fork_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each (run_duo.bat).


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func stand() -> Node:
	var wd: Variant = world()
	var builds: Variant = wd.get("builds") if wd != null else null
	return builds.get("stand") if builds != null else null


func player() -> Node:
	return mp.world_sync.player


# wait_for, writing the stand belt's rows whenever they change
func wait_rows(r: String, word: String, limit: float) -> void:
	var t := 0.0
	var last := ""
	while t < limit and not has_line(r, word):
		var b: Variant = stand().get("_belt")
		var run: Variant = b.get("run") if b != null else null
		var sig := ""
		if run != null:
			for i in range(int(run.first()), int(run.first()) + int(run.count())):
				sig += "k%d st%d " % [int(run.kind_of(i)), int(run.strands_of(i))]
		if sig != last:
			w("%s rows now: [%s]" % [role, sig])
			last = sig
		await sleep(0.25)
		t += 0.25


# ------------------------------------------------------------------ the heap

var heap_top := Vector3.ZERO

func find_heap() -> void:
	var field: Node = world().get("field")
	var c: Vector3 = (field as Node3D).global_position
	var best := -1.0
	var at := c
	for i in range(-60, 61):
		for j in range(-60, 61):
			var x := c.x + i * 2.0
			var z := c.z + j * 2.0
			var h := float(field.call("height_at", x, z))
			if h > best:
				best = h
				at = Vector3(x, h, z)
	heap_top = at
	w("%s heap top %s (field at %s)" % [role, at.snapped(Vector3.ONE * 0.01), c.snapped(Vector3.ONE * 0.01)])


# A spot on the heap's flank on the stand's side, about 1 m high, and where to stand before it.
func flank() -> Array:
	var field: Node = world().get("field")
	var s := stand() as Node3D
	var dir2 := (s.global_position - heap_top)
	dir2.y = 0.0
	dir2 = dir2.normalized()
	var p := heap_top
	for k in 400:
		p = heap_top + dir2 * (k * 0.25)
		if float(field.call("height_at", p.x, p.z)) < 1.0:
			break
	var h := float(field.call("height_at", p.x, p.z))
	var target := Vector3(p.x, h, p.z) - dir2 * 0.6
	target.y = float(field.call("height_at", target.x, target.z))
	var feet := p + dir2 * 1.2
	feet.y = 0.0
	return [target, feet]


func stand_at(feet: Vector3) -> void:
	var ws: Node = mp.world_sync
	var spot: Variant = ws.call("_safe_spot", feet, 0) if ws.has_method("_safe_spot") else null
	var p := player() as Node3D
	p.global_position = spot if spot != null else feet + Vector3(0, 0.5, 0)
	(p as CharacterBody3D).velocity = Vector3.ZERO
	await frames(6)


func look_at_point(target: Vector3) -> void:
	var p := player()
	var eye: Vector3 = p.call("eye_position")
	var d := target - eye
	var yaw := atan2(-d.x, -d.z)
	var pitch := atan2(d.y, Vector2(d.x, d.z).length())
	p.call("set_look", yaw, pitch)
	await frames(4)
	var look: Vector3 = p.call("look_direction")
	if look.dot(d.normalized()) < 0.9:
		# the other pitch sign
		p.call("set_look", yaw, -pitch)
		await frames(4)
		look = p.call("look_direction")
	w("%s look %s at %s: dot=%.3f" % [role, look.snapped(Vector3.ONE * 0.001), target.snapped(Vector3.ONE * 0.01),
		look.dot(d.normalized())])


func fork() -> Node:
	return player().get("pitchfork")


func equip_fork() -> void:
	var p := player()
	var tools: Dictionary = p.get_script().get_script_constant_map().get("Tool", {})
	var t := int(tools.get("PITCHFORK", 2))
	for tries in 10:
		if GameState.has_method("grant_tool") and not bool(GameState.call("has_tool", "pitchfork")):
			GameState.call("grant_tool", "pitchfork")
		p.call("_set_tool", t, true)
		await frames(10)
		if int(p.get("current_tool")) == t:
			break
		await sleep(1.0)
	if int(p.get("current_tool")) != t and fork() != null:
		fork().call("set_active", true)  # last resort
	w("%s has pitchfork=%s unlocked=%s" % [role, GameState.call("has_tool", "pitchfork"), p.call("is_tool_unlocked", t)])
	w("%s tool=%s fork=%s active=%s" % [role, p.get("current_tool"), fork(), fork().get("_active") if fork() != null else "-"])


func carried() -> int:
	var f := fork()
	return int(f.call("carried_strands")) if f != null and f.has_method("carried_strands") else -1


# One full fork load from the heap's flank.
func scoop() -> int:
	await equip_fork()
	var fl := flank()
	await stand_at(fl[1])
	for tries in 4:
		await look_at_point(fl[0])
		fork().call("scoop")
		await sleep(1.2)
		if carried() >= 30:
			break
	w("%s scooped: fork carries %d strands" % [role, carried()])
	return carried()


# Dump the load onto the stand's belt entry, standing 1.7 m beside it.
func dump_on(at: Vector3, side: Vector3) -> void:
	await stand_at(at + side * 1.7)
	await look_at_point(at + Vector3(0, 0.05, 0))
	var before := carried()
	fork().call("dump")
	await sleep(0.2)
	w("%s dumped at %s: carried %d -> %d (0.2 s)" % [role, at.snapped(Vector3.ONE * 0.01), before, carried()])
	await sleep(3.0)
	w("%s after 3 s: fork carries %d" % [role, carried()])


# ------------------------------------------------------------------ state

var own_strands := 0.0
var own_amount := 0.0
var own_sales := 0

func _on_sold(strands: Variant, amount: Variant) -> void:
	own_sales += 1
	own_strands += float(strands)
	own_amount += float(amount)


func state(tag: String) -> void:
	var ws: Node = mp.world_sync
	var ss: Node = ws.get("strands_sync")
	var ms: Variant = ws.get("machines_sync")
	var s := stand()
	w("%s %s: own stand sold %d times, %s strands, $%.4f (taken back here: %s); shared hay_sold=%s money=%.4f returned=%.0f" % [
		role, tag, own_sales, own_strands, own_amount, ms.get("guest_sales_undone") if ms != null else "?",
		GameState.get("hay_sold"), float(GameState.money), GameState.hay_returned])
	var keys := ["fork_boards", "fork_glides", "glide_sent", "glide_strands", "caught_boards", "belt_check_took", "belt_check_gone"]
	var cs := []
	for k in keys:
		if ss != null and ss.get(k) != null:
			cs.append("%s=%s" % [k, ss.get(k)])
	w("%s %s: strands counters %s tracked=%s belt_load=%s" % [role, tag, " ".join(cs),
		(ss.get("_mine") as Dictionary).size() if ss != null else "?",
		s.get("_belt").call("strand_load") if s.get("_belt") != null else "?"])
	var live: Node = world().get("live")
	w("%s %s: live active=%s gliding=%s tufts=%s clumps=%s" % [role, tag,
		(live.get("_active") as Array).size(), live.call("gliding_count") if live.has_method("gliding_count") else "?",
		live.call("tuft_sizes") if live.has_method("tuft_sizes") else "?",
		live.call("clump_sizes") if live.has_method("clump_sizes") else "?"])
	belt_rows(tag)


func belt_rows(tag: String) -> void:
	var s := stand()
	var b: Variant = s.get("_belt")
	if b == null:
		return
	var run: Variant = b.get("run")
	if run == null:
		return
	var n := int(run.count())
	var f := int(run.first())
	var parts := []
	var sum := 0
	for i in range(f, f + n):
		sum += int(run.strands_of(i))
		if parts.size() < 30:
			parts.append("k%d st%d" % [int(run.kind_of(i)), int(run.strands_of(i))])
	w("%s %s: stand belt rows=%d strands=%d [%s]" % [role, tag, n, sum, ", ".join(parts)])


func entry() -> Vector3:
	return stand().call("belt_entry_point")


func entry_side() -> Vector3:
	var s := stand() as Node3D
	var fwd: Variant = s.call("intake_forward") if s.has_method("intake_forward") else null
	var f: Vector3 = (fwd as Vector3) if fwd is Vector3 else s.global_basis.z
	f.y = 0.0
	return f.normalized().cross(Vector3.UP).normalized()


# The middle of the stand's belt and the way across it (the fork goes over the belt, not its end).
var tb: Node3D = null
var from_save := false

func list_belts() -> void:
	var sb: Variant = stand().get("_belt")
	var best := 1e9
	for p in BeltPath._live:
		if p == null or not is_instance_valid(p) or p == sb:
			continue
		var m: Variant = p.get("_mid")
		var mv: Vector3 = m if m is Vector3 else (p as Node3D).global_position
		var es: Variant = p.get("end_stand")
		var dn: Variant = p.get("downstream")
		w("%s belt %s mid %s half %s stand_belt=%s end_stand=%s downstream=%s drive=%s" % [role, p, mv.snapped(Vector3.ONE * 0.01),
			p.get("_half_len"), p.get("stand_belt"), es, dn, p.get("drive_speed")])
		var d := -float(p.get("_half_len"))  # the longest placed belt
		if d < best:
			best = d
			tb = p
	if tb == null or not from_save:
		tb = sb
	w("%s target belt %s" % [role, tb])


func belt_mid() -> Array:
	var b: Node3D = tb
	var mid: Variant = b.get("_mid")
	# _mid is already a world point (the stand's belt hangs off the world root)
	var m: Vector3 = (mid as Vector3) if mid is Vector3 else b.global_position
	var along := m - entry()
	along.y = 0.0
	if along.length() < 0.3:
		along = -entry_side().cross(Vector3.UP)
	along = along.normalized()
	# the deck's height there: a ray down onto the belt
	var space := b.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(m + Vector3(0, 1.5, 0), m - Vector3(0, 1.5, 0))
	var hit := space.intersect_ray(q)
	if not hit.is_empty():
		m = hit["position"]
	w("%s belt mid %s (local %s) along %s, entry %s" % [role, m.snapped(Vector3.ONE * 0.01), mid, along.snapped(Vector3.ONE * 0.01),
		entry().snapped(Vector3.ONE * 0.01)])
	return [m, along.cross(Vector3.UP).normalized()]


func one_round(tag: String) -> void:
	await state(tag + " before")
	var n := await scoop()
	_caught_bodies.clear()
	_watch_until = Time.get_ticks_msec() + 25000
	w("%s %s: load %d" % [role, tag, n])
	var bm := belt_mid()
	await dump_on(bm[0], bm[1])
	for i in 10:
		belt_rows("%s +%.1fs" % [tag, 3.2 + 0.5 * i])
		await sleep(0.5)
	await sleep(15.0)
	await state(tag + " after")
	w("%s did %s" % [role, tag])


func _ready() -> void:
	log_name = "fork"
	from_save = OS.get_environment("MP_FORK_SAVE") == "1"
	var t := await enter(7797, "ready", 100.0, 1 if from_save else 0)
	while stand() == null:
		await sleep(0.1)
	w("ready after %ss" % t)
	stand().connect("sold", _on_sold)
	hook_watch()
	await sleep(3.0)
	find_heap()
	await equip_fork()
	if role == "host":
		# near: 3 m from the belt entry, on the other side
		await stand_at(entry() - entry_side() * 3.0)
		w("host near")
		await wait_rows("guest", "did guest_near", 300.0)
		await sleep(5.0)
		await state("guest_near after")
		# far: at the heap's other side
		var away := heap_top + (heap_top - (stand() as Node3D).global_position).normalized() * 25.0
		away.y = 0.0
		await stand_at(away)
		w("host far")
		await wait_rows("guest", "did guest_far", 300.0)
		await sleep(5.0)
		await state("guest_far after")
		await one_round("host")
		await wait_for("guest", "host seen", 120.0)
	else:
		await wait_for("host", "host near", 240.0)
		await sleep(2.0)
		await one_round("guest_near")
		await wait_for("host", "host far", 240.0)
		await sleep(3.0)
		await one_round("guest_far")
		await wait_for("host", "did host", 300.0)
		await sleep(5.0)
		await state("host after (guest)")
		w("host seen")
	await sleep(3.0)
	quit()


# ------------------------------------------------------------------ watch (test 5)
# Every belt signal of the stand's belt, its rows each physics frame (seq kind strands s), and
# what becomes of each straw the belt caught (in the tree, in live._active, metas) for 4 s.
var _watch_until := 0
var _caught_bodies: Array = []  # [body, msec, name]

func hook_watch() -> void:
	list_belts()
	var bs: Array = [stand().get("_belt")]
	if tb != bs[0]:
		bs.append(tb)
	for b in bs:
		var nm := "stand" if b == bs[0] else "target"
		for sg in ["caught", "handed_on"]:
			b.connect(sg, func(body): _on_sig(nm + " " + sg, body))
		for sg in ["caught_record", "handed_on_record"]:
			b.connect(sg, func(q, k, st): w("%s SIG %s %s seq=%s kind=%s strands=%s" % [role, nm, sg, q, k, st]))
	_rows_loop()

func _on_sig(sg: String, body: Variant) -> void:
	var nm := str(body)
	var extra := ""
	if body is Node and is_instance_valid(body):
		extra = " %s at %s metas=%s" % [(body as Node).get_class(), (body as Node3D).global_position.snapped(Vector3.ONE * 0.01) if body is Node3D else "", _metas(body)]
		if sg.ends_with(" caught"):
			_caught_bodies.append([body, Time.get_ticks_msec(), nm])
			(body as Node).tree_exiting.connect(func(): w("%s caught body %s LEAVES tree after %d ms metas=%s" % [role, nm, Time.get_ticks_msec() - int(_first_seen(body)), _metas(body)]))
	var run: Variant = tb.get("run")
	w("%s SIG %s %s%s last_seq=%s" % [role, sg, nm, extra, run.get("last_seq") if run != null else "?"])

func _first_seen(body) -> int:
	for e in _caught_bodies:
		if e[0] == body:
			return int(e[1])
	return Time.get_ticks_msec()

func _metas(n: Variant) -> String:
	if not (n is Object) or not is_instance_valid(n):
		return "gone"
	var out := []
	for k in (n as Object).get_meta_list():
		out.append("%s=%s" % [k, str((n as Object).get_meta(k)).left(40)])
	return ",".join(out)

func _rows_loop() -> void:
	var last := ""
	while true:
		await get_tree().physics_frame
		if Time.get_ticks_msec() > _watch_until:
			continue
		var sig := ""
		var sb: Node = stand().get("_belt")
		for bb in ([tb, sb] if tb != sb else [tb]):
			var run: Variant = bb.get("run")
			sig += "[%s] " % ("T" if bb == tb else "S")
			if run != null:
				for i in range(int(run.first()), int(run.first()) + int(run.count())):
					sig += "q%d k%d st%d s%.2f | " % [int(run.seq_of(i)), int(run.kind_of(i)), int(run.strands_of(i)), float(run.s_of(i))]
		var b: Node = tb
		var riders: Variant = b.get("_riders")
		var perched: Variant = b.get("_perched")
		var live: Node = world().get("live")
		var bg: Variant = live.get("_belt_gliding")
		sig += " riders=%s perched=%s belt_gliding=%s" % [(riders as Array).size() if riders is Array else str(riders).left(30),
			(perched as Array).size() if perched is Array else str(perched).left(60),
			(bg as Dictionary).size() if bg is Dictionary else ((bg as Array).size() if bg is Array else str(bg).left(30))]
		if sig != last:
			w("%s ROWS %s" % [role, sig])
			last = sig
		for e in _caught_bodies:
			var age := Time.get_ticks_msec() - int(e[1])
			var bd: Variant = e[0]
			if e.size() < 4:
				e.append(-1)
			for mark in [100, 500, 1000, 2000, 4000]:
				if age >= mark and int(e[3]) < mark:
					e[3] = mark
					var ok: bool = bd != null and is_instance_valid(bd)
					w("%s caught %s +%dms: valid=%s in_tree=%s in_active=%s at=%s metas=%s" % [role, e[2], mark, ok,
						ok and (bd as Node).is_inside_tree(), ok and (live.get("_active") as Array).has(bd),
						(bd as Node3D).global_position.snapped(Vector3.ONE * 0.01) if ok and (bd as Node).is_inside_tree() else "-", _metas(bd)])
