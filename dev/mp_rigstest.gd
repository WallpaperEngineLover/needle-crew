extends "res://mods/needle_party/mp_testlib.gd"
# A crane, an excavator, a launcher, a lift and a radar, built at the pile of a fresh game. First the guest works all
# their controls, then the host: masts, zones, aims, the lift's way, the crane driven through one bite. Then both want
# the crane's seat, and the launcher throws each farmer. ~75 s.
# Out: MP_SYNC/rigs_<role>.txt. Pass: every "STATE" line is the same on both sides, both drives dug 15000, "in the seat"
# says the host both times, after the hitch the guest is not in the seat, both throws end over 10 m away, and "heard" on the guest has launcher_fire and radar_*.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
const LISTS := ["skyline_cranes", "hay_excavators", "tube_launchers", "hay_lifts", "needle_radars"]
var ready_to_run := false
var last := {}
var heard := {}
var first := true


func one(list: String) -> Node:
	var a: Array = builds().get(list)
	return a.back() if not a.is_empty() else null


func add(d: Dictionary) -> void:
	mp.send_builds(0, [d], [])
	await mp.world_sync.on_builds([d], [])


func _process(_d: float) -> void:
	if not ready_to_run:
		return
	for l in LISTS:   # no poles here
		var n := one(l)
		if n != null and n.has_method("set_power"):
			n.set_power_blocked(false)
			n.set_power_line(MachinePower.LINE_OK)
			if absf(float(n.line_power) - 1.0) > 0.01:
				n.set_power(1.0)
	var lp: Dictionary = Audio.get("_last_play")
	for k in lp:
		if last.get(k) != lp[k]:
			last[k] = lp[k]
			if not first:
				heard[k] = heard.get(k, 0) + 1
	first = false


func state(tag: String) -> void:
	await sleep(2.0)
	await meet(tag)
	mp.factory_join()
	var c := one("skyline_cranes")
	var x := one("hay_excavators")
	var l := one("tube_launchers")
	var h := one("hay_lifts")
	w("STATE %s crane: sections %d, parts %s, zone %s %.1f, feed %.0f %s, dug %d" % [tag, c.sections, c.paid_extra,
		c.zone_at.snapped(Vector3.ONE * 0.1), c.zone_radius, c.feed_rate, c.feed_full, c.dug])
	w("STATE %s excavator: %.1f %.1f %.1f, throws %.1f, turret %.1f" % [tag, x.aim_yaw, x.aim_pitch, x.aim_intake,
		x.throw_distance, x._controls["turret_yaw"]])
	w("STATE %s launcher: aim %.2f, power %.2f, tilt %.0f | lift: down %s, turn %s | radar: %s" % [tag, l.aim, l.power,
		l.tilt_now(), h.down, h.head_turn, one("needle_radars").last_found])
	x._draw_cargo()
	w("%s on the excavator's belt: %d, drawn %d" % [tag, x.riders.size(), x._cargo.multimesh.visible_instance_count])


# A hitch longer than the host waits: it must say no, not leave the guest to its own copy.
func lost_seat() -> void:
	var seat: Node = world().crane_drive
	if role == "guest":
		seat.begin_for(one("skyline_cranes"))
		await sleep(0.5)
		mp.world_sync.rigs_sync.set_process(false)
		await sleep(4.0)
		mp.world_sync.rigs_sync.set_process(true)
		await sleep(1.0)
		w("after a hitch, in the seat: %s" % seat.is_active())
		seat.end()
	await meet("hitch over", 30.0)


func work(who: String) -> void:
	if role == who:
		var guest := who == "guest"
		var c := one("skyline_cranes")
		var x := one("hay_excavators")
		w("climb '%s'" % c.climb())
		c.set_zone(Vector3(3.0 if guest else -3.0, 0, 0), 5.0)
		c.feed_full = false
		c.feed_rate = 6000.0 if guest else 9000.0
		one("tube_launchers").aim = 0.3 if guest else 0.8
		one("tube_launchers").power = 0.5 if guest else 0.6
		for i in 24:
			var at: Vector3 = x.global_position + Vector3(0, 0.6, 0) \
				- x.global_basis.z.rotated(Vector3.UP, deg_to_rad((i % 8 - 4) * 6.0 + (3.0 if guest else 0.0))) * (8.0 + i / 8)
			if x.tube_refusal(at) == "":
				x.set_tube(at)
				break
		x.set_throw_distance(2.5 if guest else 3.5)
		if guest:
			w("radar '%s'" % one("needle_radars").activate())
		w("lift '%s'" % builds().reshape_hay_lift(one("hay_lifts"), guest, 0)["error"])
	await state("after " + who)


func drive(who: String) -> void:
	if role == who:
		var c := one("skyline_cranes")
		var seat: Node = world().crane_drive
		var dug: int = c.dug
		seat.begin_for(c)
		seat.set_process(false)
		var step := 0
		var rest := 0.0
		var till := Time.get_ticks_msec() + 30000
		while step < 6 and Time.get_ticks_msec() < till:
			await get_tree().process_frame
			var dt := get_process_delta_time()
			var home: Dictionary = c.dump_pose()
			var want := Vector3.ZERO
			rest -= dt
			match step:
				0:
					want = Vector3(clampf(-c._at.swing, -1, 1), clampf(17.0 - c._at.s, -1, 1), 0)
					step += int(absf(c._at.s - 17.0) < 0.6 and absf(c._at.swing) < 1.5)
				1:
					want.z = 1
					if c._at.drop >= c._lowest_drop(c._at.swing, c._at.s) - 0.1:
						w("bite '%s'" % c.drive_claw())
						rest = 3.0
						step += 1
				2:
					step += int(rest < 0)
				3:
					want.z = -1
					step += int(c._at.drop < 0.3)
				4:
					want = Vector3(clampf(home.swing - c._at.swing, -1, 1), clampf(home.s - c._at.s, -1, 1), 0)
					if absf(home.s - c._at.s) < 0.2 and absf(home.swing - c._at.swing) < 0.5:
						w("let go '%s'" % c.drive_claw())
						rest = 3.0
						step += 1
				5:
					step += int(rest < 0)
			c.drive(want, true, dt)
		await sleep(0.6)
		w("drive of the %s: dug %d, hopper %d" % [who, c.dug - dug, c.hopper])
		seat.end()
	await state("driven by " + who)


func _ready() -> void:
	log_name = "rigs"
	await enter(7861, "@up;", 90.0)
	await meet("up", 90.0)
	var r: float = Cfg.PILE_RADIUS
	if role == "host":
		GameState.depot_refund({"reinforced_panel": 40, "hay_rod": 40})
		await add({"type": "skyline_crane", "position": Vector3(0, 0, -r - 6), "yaw": 0.0, "paid": 1.0, "sections": 4,
			"span": 2 * r + 14, "rail": [-20.0, 20.0], "full": true})
		await add({"type": "hay_excavator", "position": Vector3(r + 7, 0, 0), "yaw": PI / 2, "paid": 1.0})
		await add({"type": "tube_launcher", "position": Vector3(-r - 8, 0, -r), "yaw": PI, "paid": 1.0})
		await add({"type": "hay_lift", "position": Vector3(-r - 12, 0, r), "yaw": PI, "sections": 3})
		await add({"type": "needle_radar", "position": Vector3(r + 2, 0, -r - 2), "yaw": 0.0, "cool": 0.0, "tier": 1, "paid": 1.0})
	await sleep(3.0)
	var home := Vector3(-3 if role == "host" else 3, 1.5, -r - 11)
	mp.world_sync.player.global_position = home
	ready_to_run = true
	await state("start")
	for who in ["guest", "host"]:
		await work(who)
		if role == "host":
			var l := one("tube_launchers")
			props().spawn("hay_wad", Transform3D(Basis(), l.port_in() + Vector3(0, 0.45, 0) - l.forward() * 0.35), {"strands": 20})
		await drive(who)
	await lost_seat()
	var seat: Node = world().crane_drive
	for who in ["host", "guest"]:
		await meet("first " + who)
		if role == who:
			seat.begin_for(one("skyline_cranes"))
		await sleep(1.0)
		await meet("second " + who)
		if role != who:
			seat.begin_for(one("skyline_cranes"))
		await sleep(1.0)
		w("%s first, in the seat: %s" % [who, seat.is_active()])
		await meet("seen " + who)
		seat.end()
		await sleep(0.5)
	for who in ["host", "guest"]:
		await meet("throw " + who)
		if role == who:
			var l := one("tube_launchers")
			var pl: Node3D = mp.world_sync.player
			pl.global_position = l.port_in() - l.forward() * 0.4 + Vector3(0, 0.1, 0)
			await sleep(2.5)
			w("thrown %.1f m" % pl.global_position.distance_to(l.global_position))
			pl.global_position = home
	w("heard %s" % heard)
	await finish(30.0)
