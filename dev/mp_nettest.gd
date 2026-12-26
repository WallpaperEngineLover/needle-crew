extends "res://mods/needle_party/mp_testlib.gd"
# What fills the line, by kind of message. Fresh Day-0 game, two copies over 127.0.0.1, about 65 s: a yard with
# belts carrying hay, machines, drones, poles, 300 buckets lying about, 60 of them on the move, and straw in the air.
# Needs a copy of the mod run through dev/count_bytes.py (adds mp.nb), or it only has the totals.
# Out: MP_SYNC/fly_<role>.txt: bytes and messages a second that reached each side, and the
# milliseconds a second each part of the mod took there. Compare two versions; there is no pass mark.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT for two pairs side by side.

const SECS := 20.0


func _process(delta: float) -> void:
	clock += delta
	for i in busy.size():
		if is_instance_valid(busy[i]):
			busy[i].global_position = Vector3(20 + (i % 10), 3.0 + sin(clock * 3.0 + i) * 0.4, 40 + (i / 10))


func yard() -> void:
	var b: Node = mp.world_sync.builds
	for r in 5:
		for i in 8:
			b.call("add_conveyor", Vector3(i * 4, 1, 22 + r * 2), Vector3(i * 4 + 4, 1, 22 + r * 2))
	for i in 10:
		b.call("add_scanner", Vector3(-10 - i * 4, 0, 30), 0.0)
		b.call("add_compressor", Vector3(-10 - i * 4, 0, 40), 0.0)
		b.call("add_silo", Vector3(-10 - i * 5, 0, 50), 0.0)
	for i in 8:
		b.call("add_hay_drone", Vector3(i * 4, 0, 50), 0.0)
	for i in 300:
		b.call("add_power_pole", Vector3(-60 - (i % 20) * 3, 0, -60 - (i / 20) * 3), 0.0)
	for i in 240:
		props().call("spawn", "bucket", Transform3D(Basis(), Vector3(45 + (i % 20), 0.3, 20 + (i / 20))), {})
	for i in 60:
		var it: RigidBody3D = props().call("spawn", "bucket", Transform3D(Basis(), Vector3(20 + (i % 10), 3, 40 + (i / 10))), {})
		it.freeze = true
		busy.append(it)


func feed() -> void:
	while true:
		for r in 5:
			props().call("spawn", "hay_tuft", Transform3D(Basis(), Vector3(0.8, 1.6, 22 + r * 2)), {"strands": 40})
		for i in 6:
			mp.world_sync.world.get("live").call("spawn", Vector3(12 + i, 4, 36), Basis(), Vector3(0, 3, 0), Color(0.86, 0.74, 0.4), false)
		await sleep(0.5)


func table(tag: String, d: Dictionary, line: Callable) -> void:
	var keys: Array = d.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return line.call(d[a])[0] > line.call(d[b])[0])
	for k in keys.slice(0, 22):
		var v: Array = line.call(d[k])
		if v[0] > 0.0:
			w("%s %-24s %s" % [tag, k, v[1]])


var busy: Array = []
var clock := 0.0
var link: ENetConnection
var frames := 0

func count_from_here() -> void:
	if "nb" in mp:
		mp.nb.clear()
	mp.perf_sum = {}
	link = mp.multiplayer.multiplayer_peer.host
	link.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA)
	link.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA)
	frames = Engine.get_process_frames()


func rates(secs: float) -> void:
	w("in %.1f KB/s, out %.1f KB/s, %.0f fps" % [link.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA) / 1024.0 / secs,
		link.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA) / 1024.0 / secs, (Engine.get_process_frames() - frames) / secs])


func tables(secs: float) -> void:
	if "nb" in mp:
		table("net", mp.nb.duplicate(true), func(e: Array) -> Array: return [e[0], "%8.2f KB/s %7.1f a second, %d bytes each" % [e[0] / 1024.0 / secs, e[1] / secs, e[0] / e[1]]])
	table("cpu", mp.perf_sum.duplicate(), func(us: int) -> Array: return [us, "%8.2f ms/s" % (us / 1000.0 / secs)])


func _ready() -> void:
	await enter(7810, "ready")
	if role == "host":
		yard()
		await sleep(1.0)
	mp.world_sync.world.get("player").global_position = Vector3(14 if role == "guest" else 10, 1, 34)
	w("ready")
	await wait_for(other, "ready", 60.0)
	if role == "host":
		feed()
	await sleep(8.0)
	count_from_here()
	await sleep(SECS)
	rates(SECS)
	tables(SECS)
	w("end")
	await wait_for(other, "end", 15.0)
	await sleep(0.5)
	get_tree().quit()
