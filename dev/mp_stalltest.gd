extends "res://mods/needle_party/mp_testlib.gd"
# A guest whose game stands still for MP_STALL s while it loads the host's yard, then a host that vanishes.
# Pass: "in: ... 1 peers, 5 poles" on both, then the guest's "host gone noticed after": under 40 s, after a long stall 30 s more than the load took.
var stalled := false


func _process(_d: float) -> void:
	if role == "guest" and not stalled and mp.phase == mp.Phase.LOADING and mp._mp_world_load:
		stalled = true
		OS.delay_msec(int(OS.get_environment("MP_STALL")) * 1000)


func _ready() -> void:
	log_name = "stall"
	await enter(7835, "@up;", 100.0)
	await meet("up", 120.0)
	if role == "host":
		for i in 5:
			builds().call("add_power_pole", Vector3(120, 0, 60 + i * 3), 0.0)
	await sleep(4.0)
	w("in: phase %s, %d peers, %d poles" % [mp.Phase.keys()[int(mp.phase)], mp.multiplayer.get_peers().size(), builds().get("power_poles").size() if mp.world_sync != null else -1])
	await sleep(10.0)
	await meet("seen")
	await sleep(1.0)
	if role == "host":
		OS.kill(OS.get_process_id())
	var t := 0.0
	while mp.active() and t < 90.0:
		await sleep(0.5)
		t += 0.5
	w("host gone noticed after %.1f s" % t)
	quit()
