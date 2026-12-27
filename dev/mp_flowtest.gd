extends "res://mods/needle_party/mp_testlib.gd"
# How smoothly belt rows are drawn, on the host by the game and on a guest by mp_belt_show.gd.
# Fresh Day-0 game, two copies over 127.0.0.1: 8 belts in a row near the start, a tuft on the
# first one every 0.45 s. Every frame each row's drawn spot against the frame before.
# Out: MP_SYNC/flow_<role>.txt. Pass: 0 jumps and 0 back on both, the guest draws the 8 belts
# itself (hidden 9 with the stand's) with no fault, and "game drawer" is within 3 cm of our own sum
# (it is off by up to a step when lead_seconds gets the wrong clock, see mp.belt_tick).
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest and a separate APPDATA each.
const N := 8
const Z := 22.0
const SPEED := 0.7
var paths: Array = []
var last := {}
var last_us := 0
var on := false
var rows := 0
var jumps := 0
var back := 0
var off_max := 0.0
var held := 0
var st := PackedFloat64Array([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])


# row seq -> how far along the line it is drawn
func drawn_by_game() -> Dictionary:
	var out := {}
	var base := 0.0
	var lib := "BeltFrameDraw"
	for p in paths:
		var run: Object = p.get("run")
		run.call("draw_into", st)
		var lead := float(run.call("lead_seconds", Engine.get_physics_interpolation_fraction(), mp.belt_tick()))
		var first := int(run.call("first"))
		for i in range(first, first + int(run.call("count"))):
			var q := int(run.call("seq_of", i))
			var got: Variant = ClassDB.class_call_static(lib, "debug_drawn", run, q)
			if got.size() < 2 or got[1] < 0.0:
				continue
			out[q] = base + float(got[0])
			var jam := i - first < int(st[6]) + int(st[7])
			var go := st[4] * lead if jam else st[1] * lead
			var room := st[5] if jam else st[2]
			off_max = maxf(off_max, absf(float(run.call("s_of", i)) + minf(go, room) - float(got[0])))
			if not jam and go > room + 0.001:
				held += 1
		base += float(run.call("length"))
	return out


func drawn_by_us() -> Dictionary:
	var out := {}
	for r in mp.belt_show.call("drawn_rows", Vector3(N * 2, 0, Z), 40.0):
		out[r[1]] = (r[3] as Vector3).x
	return out


func _process(_d: float) -> void:
	if not on:
		return
	var now := Time.get_ticks_usec()
	var dt := (now - last_us) / 1000000.0
	last_us = now
	var seen := drawn_by_game() if role == "host" else drawn_by_us()
	for q in seen:
		if last.has(q) and dt < 0.1:
			var d: float = seen[q] - last[q]
			rows += 1
			if d > SPEED * dt + 0.05:
				jumps += 1
			elif d < -0.02:
				back += 1
	last = seen


func _ready() -> void:
	process_priority = 2000
	log_name = "flow"
	plain = true
	(BeltRunBatch as Script).set("draw_headless", true)
	OS.set_environment("NP_GAME_BUILD", "flowtest")
	var t := await enter(7795, "ready", 100.0)
	w("ready after %ss" % t)
	if role == "host":
		await wait_for("guest", "ready", 100.0)
		for i in N:
			mp.world_sync.builds.call("add_conveyor", Vector3(i * 4, 1, Z), Vector3(i * 4 + 4, 1, Z))
		w("placed")
	await wait_for("host", "placed", 60.0)
	await sleep(2.0)
	for p in BeltPath._live:
		if is_instance_valid(p) and p.get("run") != null and p.is_inside_tree() and absf((p.get("_mid") as Vector3).z - Z) < 0.6:
			paths.append(p)
	paths.sort_custom(func(a, b): return a.get("_mid").x < b.get("_mid").x)
	if role == "host":
		feed()
	await sleep(8.0)
	last_us = Time.get_ticks_usec()
	on = true
	await sleep(8.0)
	on = false
	w("%s: belts=%d rows x frames=%d jumps=%d back=%d" % [role, paths.size(), rows, jumps, back])
	if role == "host":
		w("game drawer: off our sum by %.3f m at most, held at its room %d times" % [off_max, held])
	else:
		var s: Dictionary = mp.belt_show.call("stats")
		w("guest drawer: active=%s fault='%s' hidden=%d rows=%d drawer=%s" % [s["active"], s["fault"], s["belts_hidden"], s["rows_drawn"], s["drawer"]])
	w("smooth: %s, panel: %s" % [mp.belt_draw.call("smooth_text"), mp.belt_draw.call("panel_state")])
	w("end")
	await wait_for("guest" if role == "host" else "host", "end", 40.0)
	await sleep(1.0)
	get_tree().quit()


func feed() -> void:
	while true:
		mp.world_sync.world.get("props").call("spawn", "hay_tuft", Transform3D(Basis(), Vector3(0.8, 1.6, Z)), {"strands": 40})
		await sleep(0.45)
