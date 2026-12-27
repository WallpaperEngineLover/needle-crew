extends "res://mods/needle_party/mp_testlib.gd"
# Issue #6: "the host could not magnet items while the member was standing nearby" (1.0.6,
# 2026-12-08, over Steam). The magnet is the game's Forcetron (player.forcetron).
# Two leads: (a) the host marks every item within KEEP_M (12 m) of another player as "on hold"
# (mp_props._keep_near_players, meta hold_until, so the floor clean-up spares it), and the
# Forcetron may pass over items on hold; (b) the member claims items near it (prop_claim
# bursts in the host's trace), and the host's Forcetron may pass over items the member owns.
# Rounds (fresh Day-0 game, 6 buckets each, the host 5 m away pulling for 3 s):
#   host_alone   guest far off, the host spawns the buckets     (baseline: should pull)
#   guest_near   guest 1.2 m beyond the buckets, host's buckets (the report)
#   guest_nohold as guest_near, the host's keep tick stopped and hold_until wiped (lead a)
#   guest_owned  the guest spawns the buckets next to itself    (lead b)
# The Forcetron does not take buckets (pulls_kind): the test uses the first kind it takes
# (hay_bale on game 19.17). Per round the host logs each item (owner, frozen, hold left, the
# Forcetron's own pulls/_keeps, moved towards it, in targets) and the Forcetron's counters.
# Found on 1.0.7 before the fix (runs\mag5): host_alone 6/6, guest_near 0/6 (_keeps false,
# hold_until set by mp_props._keep_near_players), guest_nohold 6/6, guest_owned 6/6.
# Pass: every round pulls 6 of 6.
# Out: MP_SYNC/mag_<role>.txt. Run as mods/needle_party/mp_selftest.gd with
# MP_SELFTEST=host|guest and a separate APPDATA each (run_duo.bat).
const N := 6


func frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func player() -> Node:
	return mp.world_sync.player


func psync() -> Node:
	return mp.world_sync.props_sync


func ground(at: Vector3) -> Vector3:
	var space := (player() as Node3D).get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.create(at + Vector3(0, 30, 0), at - Vector3(0, 30, 0))
	var hit := space.intersect_ray(q)
	return hit["position"] if not hit.is_empty() else Vector3(at.x, 0.0, at.z)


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
		p.call("set_look", yaw, -pitch)
		await frames(4)
		look = p.call("look_direction")
	w("%s look dot=%.3f" % [role, look.dot(d.normalized())])


# ------------------------------------------------------------------ spots
# Shared by both sides: the stand's position (same on both) plus fixed offsets.
func base() -> Vector3:
	var builds: Variant = world().get("builds")
	var s: Variant = builds.get("stand") if builds != null else null
	var c: Vector3 = (s as Node3D).global_position if s != null else Vector3.ZERO
	return c + Vector3(0, 0, 14)


func spot(i: int) -> Vector3:
	return ground(base() + Vector3(8.0 * (i + 1), 0, 0))


# ------------------------------------------------------------------ the Forcetron

var _tools_logged := false

func ft_state(t: Variant) -> String:
	if t == null:
		return "-"
	var out := []
	for k in ["_active", "_pulling", "reach", "only_kind", "_miss_until", "_aim_kind", "_retarget", "_room", "_squeeze"]:
		out.append("%s=%s" % [k, str(t.get(k)).left(30)])
	return " ".join(out)


func ft() -> Variant:
	var p := player()
	var t: Variant = p.get("forcetron") if "forcetron" in p else null
	return t if t != null and is_instance_valid(t) else null


func get_ft() -> Variant:
	var p := player()
	var tools: Dictionary = p.get_script().get_script_constant_map().get("Tool", {})
	if not _tools_logged:
		_tools_logged = true
		w("%s Tool map %s" % [role, tools])
	var want := -1
	for k in tools:
		if String(k).contains("FORCE") or String(k).contains("MAGNET"):
			want = int(tools[k])
	var unlocks: Dictionary = p.get_script().get_script_constant_map().get("TOOL_UNLOCKS", {})
	if want >= 0 and p.has_method("is_tool_unlocked") and not bool(p.call("is_tool_unlocked", want)):
		var id: Variant = unlocks.get(want)
		if id != null and GameState.has_method("grant_tool"):
			GameState.call("grant_tool", String(id))
		if p.has_method("tool_unlock") and not bool(p.call("is_tool_unlocked", want)):
			p.call("tool_unlock", want)
		await frames(10)
		w("%s unlocks %s: forcetron id=%s unlocked now=%s" % [role, unlocks, id, p.call("is_tool_unlocked", want)])
	if want >= 0 and int(p.get("current_tool")) != want:
		for tries in 5:
			p.call("_set_tool", want, true)
			await frames(10)
			if int(p.get("current_tool")) == want:
				break
			await sleep(0.5)
	w("%s current_tool=%s (want %s)" % [role, p.get("current_tool"), want])
	for tries in 6:
		if ft() != null:
			break
		if GameState.has_method("grant_tool"):
			for id in ["forcetron", "force", "magnet"]:
				if GameState.has_method("has_tool") and not bool(GameState.call("has_tool", id)):
					GameState.call("grant_tool", id)
		await sleep(1.0)
	w("%s forcetron=%s" % [role, ft()])
	return ft()


func item_line(tag: String, it: Node, eye: Vector3, was_d: float) -> String:
	var ps := psync()
	var id := int(it.get_meta("mp_id", -1))
	var owner: Variant = (ps.get("_owner") as Dictionary).get(id, "?")
	var held: Variant = (ps.get("_held") as Dictionary).get(id, false)
	var hold_left := float(it.get_meta("hold_until", 0.0)) - float(ps.call("_yard_now"))
	var t: Variant = ft()
	var in_t := false
	if t != null:
		var tg: Variant = t.get("_targets")
		in_t = tg is Array and (tg as Array).has(it)
	var d := (it as Node3D).global_position.distance_to(eye)
	var gates := []
	if t != null:
		for m in ["pulls", "is_charged", "_keeps"]:
			if t.has_method(m):
				gates.append("%s=%s" % [m, str(t.call(m, it)).left(20)])
		if t.has_method("pulls_kind"):
			gates.append("pulls_kind=%s" % str(t.call("pulls_kind", String(it.get("item_id")))).left(20))
	return "%s %s: %s id=%d owner=%s held=%s frozen=%s hold_left=%.2f in_targets=%s dist %.2f -> %.2f metas=%s" % [
		role, tag, " ".join(gates), id, owner, held, (it as RigidBody3D).freeze, hold_left, in_t, was_d, d, ",".join(PackedStringArray(it.get_meta_list()))]


# Host: pull at the buckets near `at` for 3 s; log each bucket before and after.
func pull_round(tag: String, at: Vector3, items: Array, strip_hold := false) -> void:
	var t: Variant = await get_ft()
	await stand_at(at + Vector3(-5.0, 0, 0))
	await look_at_point(at + Vector3(0, 0.3, 0))
	var eye: Vector3 = player().call("eye_position")
	var dist := {}
	for it in items:
		if is_instance_valid(it):
			dist[it] = (it as Node3D).global_position.distance_to(eye)
			w(item_line(tag + " before", it, eye, dist[it]))
	if t == null:
		w("%s %s: no forcetron, round skipped" % [role, tag])
		return
	var pulled0: Variant = t.get("pulled_ids")
	var ref0: Variant = t.get("refusals")
	if not bool(t.call("is_active")):
		t.call("set_active", true)
	await frames(3)
	w("%s %s: ft before %s" % [role, tag, ft_state(t)])
	Input.action_press("primary")
	t.call("set_pulling", true)
	var tm := 0.0
	var logged := false
	while tm < 3.0:
		if not logged and tm > 0.5:
			logged = true
			w("%s %s: ft at 0.5 s %s aimed()=%s" % [role, tag, ft_state(t), str(t.call("_aimed")).left(80) if t.has_method("_aimed") else "?"])
			if t.has_method("_choose"):
				var r: Variant = t.call("_choose")
				w("%s %s: _choose() -> %s, targets now %s" % [role, tag, str(r).left(80), str(t.get("_targets")).left(120)])
		if strip_hold:
			for it in items:
				if is_instance_valid(it) and it.has_meta("hold_until"):
					it.remove_meta("hold_until")
		await frames(1)
		tm += get_physics_process_delta_time()
	var tg: Variant = t.get("_targets")
	var moved := 0
	for it in items:
		if not is_instance_valid(it):
			w("%s %s: an item is gone" % [role, tag])
			continue
		var d := (it as Node3D).global_position.distance_to(eye)
		if d < float(dist.get(it, d)) - 1.0 or (tg is Array and (tg as Array).has(it)):
			moved += 1
		w(item_line(tag + " pulling", it, eye, float(dist.get(it, d))))
	w("%s %s: PULLED %d of %d (targets %s, pulled_ids %s -> %s, refusals %s -> %s, missing=%s aimed=%s) keep_spared=%s" % [
		role, tag, moved, items.size(), (tg as Array).size() if tg is Array else "?",
		str(pulled0).left(40), str(t.get("pulled_ids")).left(40), str(ref0), str(t.get("refusals")),
		t.call("is_missing") if t.has_method("is_missing") else "?", t.call("aimed_kind") if t.has_method("aimed_kind") else "?", psync().get("keep_spared")])
	Input.action_release("primary")
	t.call("set_pulling", false)
	await frames(3)
	await sleep(1.0)


const CANDIDATES := ["hay_bale", "foiled_bale", "eco_brick", "hay_wad", "scrap", "silo_ball", "briquette",
	"pellet", "paper", "tin_can", "bottle", "rock", "hay_tuft", "bucket"]
var kind := ""

# What the Forcetron takes: the first candidate its pulls_kind() says yes to (logged in full).
func pick_kind() -> void:
	if kind != "":
		return
	var t: Variant = ft()
	var says := []
	for c in CANDIDATES:
		var ok: bool = t != null and t.has_method("pulls_kind") and bool(t.call("pulls_kind", c))
		says.append("%s=%s" % [c, ok])
		if ok and kind == "":
			kind = c
	if kind == "":
		kind = "hay_bale"
	w("%s pulls_kind: %s -> using %s" % [role, " ".join(says), kind])


func spawn_buckets(at: Vector3) -> Array:
	await get_ft()
	pick_kind()
	var out: Array = []
	for i in N:
		var p := at + Vector3((i % 3) * 0.7 - 0.7, 0.6 + 0.4 * (i / 3), (i / 3) * 0.7 - 0.35)
		var b: Variant = props().call("spawn", kind, Transform3D(Basis(), p), {})
		if b != null:
			out.append(b)
	w("%s spawned %d %s at %s" % [role, out.size(), kind, at.snapped(Vector3.ONE * 0.01)])
	return out


func clear_items(items: Array) -> void:
	for it in items:
		if is_instance_valid(it) and (it as Node).is_inside_tree():
			props().call("remove", it)
	await sleep(1.0)


# The guest's buckets as the host has them: the copies near `at`.
func copies_near(at: Vector3) -> Array:
	var out: Array = []
	var by: Dictionary = psync().get("_by_id")
	for id in by:
		var it: Variant = by[id]
		if it != null and is_instance_valid(it) and String(it.get("item_id")) == kind \
		and (it as Node3D).is_inside_tree() and (it as Node3D).global_position.distance_to(at) < 3.0:
			out.append(it)
	return out


func _ready() -> void:
	log_name = "mag"
	var t := await enter(7798, "ready", 100.0)
	w("ready after %ss" % t)
	await sleep(8.0)
	w("%s base %s" % [role, base().snapped(Vector3.ONE * 0.01)])
	var far := spot(0) + Vector3(0, 0, 45)
	if role == "host":
		await wait_for("guest", "guest far", 120.0)
		var a := spot(0)
		var items: Array = await spawn_buckets(a)
		await sleep(3.0)
		await pull_round("host_alone", a, items)
		await clear_items(items)
		w("host done host_alone")
		await wait_for("guest", "guest at 1", 60.0)
		var b := spot(1)
		items = await spawn_buckets(b)
		# the Forcetron put away (hand out), so our hold marks go on as in play; drawn again
		# for the pull: the marks have to come off then (keep_spared)
		player().call("_set_tool", 0, true)
		var ftb: Variant = ft()
		if ftb != null and bool(ftb.call("is_active")):
			ftb.call("set_active", false)
		# the game holds a new item for some seconds itself: wait that out, so the hold is ours
		await sleep(10.0)
		var marked := 0
		for it in items:
			if is_instance_valid(it) and float(it.get_meta("hold_until", 0.0)) > float(psync().call("_yard_now")):
				marked += 1
		var ours := 0
		for it in items:
			if is_instance_valid(it) and (psync().get("_kept") as Dictionary).has(int(it.get_meta("mp_id", -1))):
				ours += 1
		w("host guest_near: %d of %d on hold before the Forcetron is drawn (%d by us)" % [marked, items.size(), ours])
		await pull_round("guest_near", b, items)
		await clear_items(items)
		w("host done guest_near")
		await wait_for("guest", "guest at 2", 60.0)
		var c := spot(2)
		psync().set("_keep_t", -1.0e9)
		items = await spawn_buckets(c)
		await sleep(3.0)
		await pull_round("guest_nohold", c, items, true)
		await clear_items(items)
		psync().set("_keep_t", 0.0)
		w("host done guest_nohold")
		await wait_for("guest", "guest spawned 3", 60.0)
		var d := spot(3)
		await sleep(3.0)
		items = copies_near(d)
		w("host sees %d guest buckets at spot 3" % items.size())
		await pull_round("guest_owned", d, items)
		w("host done guest_owned")
		await sleep(4.0)
	else:
		await stand_at(far)
		w("guest far")
		await wait_for("host", "host done host_alone", 120.0)
		for i in [1, 2]:
			await stand_at(spot(i) + Vector3(1.2, 0, 0))
			w("guest at %d" % i)
			await wait_for("host", "host done " + ("guest_near" if i == 1 else "guest_nohold"), 90.0)
		var d := spot(3)
		await stand_at(d + Vector3(1.2, 0, 0))
		var mine: Array = await spawn_buckets(d)
		await sleep(1.0)
		w("guest spawned 3")
		await wait_for("host", "host done guest_owned", 90.0)
		for it in mine:
			if is_instance_valid(it):
				w(item_line("guest_owned after (guest)", it, (player() as Node3D).global_position, 0.0))
		await clear_items(mine)
	await sleep(3.0)
	quit()
