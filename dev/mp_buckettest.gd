extends "res://mods/needle_party/mp_haylib.gd"
# Hay a guest throws into a bucket, by every way of throwing. Two copies over 127.0.0.1, fresh
# Day-0 game. The host puts a bucket down; the guest, 1.6 m away, throws into it with real mouse
# clicks (60 ms): a handful of straw, a wad, a small pile, a fork load, each twice.
# Both sides log the bucket's count, the number shown over it and who owns it whenever one of them
# changes. Pass: after each throw the same number on both sides, and the shown one is the count.
# Out: MP_SYNC/bucket_<role>.txt. Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd and mp_haylib.gd beside it,
# MP_SELFTEST=host|guest and a separate APPDATA each.
var bucket: Node3D = null
var _last := ""


func seen() -> String:
	if not is_instance_valid(bucket):
		for it in world().get("props").items:
			if is_instance_valid(it) and String(it.item_id) == "bucket":
				bucket = it
	if not is_instance_valid(bucket):
		return "no bucket"
	var id := int(bucket.get_meta("mp_id", 0))
	var ps: Node = mp.world_sync.props_sync
	var c: Node = bucket.get_node_or_null("FillCount")
	var label: Variant = c.get("_label") if c != null else null
	return "stored=%s shown='%s' visible=%s owner=%s mine=%s copy=%s ticks=%s" % [bucket.get("stored"), label.text if label != null else "-", label.visible if label != null else "-",
		(ps.get("_owner") as Dictionary).get(id, "?"), ps.call("_mine", id), bucket.has_meta("mp_copy"), bucket.is_physics_processing()]


func _process(_d: float) -> void:
	if o == null or mp.world_sync == null or mp.world_sync.world == null or mp.world_sync.props_sync == null:
		return
	var s := seen()
	if s != _last:
		_last = s
		w("  bucket " + s)


func use_hand() -> void:
	player().call("_set_tool", Player.Tool.HAND, true)
	await frames(20)


func aim() -> void:
	await stand_at(bucket.global_position + Vector3(1.6, 0, 0))
	await look_at_point(bucket.call("pour_point"))


func throw_straws() -> void:
	await use_hand()
	await aim()
	var hand: Node = player().get("hand")
	var live: Node = world().get("live")
	for i in 5:
		var rb: Variant = live.call("spawn", player().call("eye_position") + player().call("look_direction") * 0.5, Basis(), Vector3.ZERO, Color.WHITE)
		if rb is RigidBody3D:
			hand.call("_grab", rb)
	await sleep(0.8)
	w("in hand: %s" % hand.call("count"))
	await click("secondary", 60)


func throw_item(kind: String, n: int) -> void:
	await use_hand()
	await aim()
	var it: Node = world().get("props").call("spawn", kind, Transform3D(Basis(), player().call("eye_position") + Vector3(0.4, 0, 0)), {"strands": n})
	var ok: Variant = player().get("carry").call("take", it)
	await sleep(1.0)
	w("carrying %s: %s, pour target %s" % [kind, ok, player().get("carry").call("pour_target")])
	await click("secondary", 60)


func throw_fork() -> void:
	await scoop()
	await aim()
	await sleep(0.5)
	w("fork carries %d, pour target %s" % [carried(), fork().call("pour_target")])
	await click("secondary", 60)


func _ready() -> void:
	log_name = "bucket"
	await enter(7798, "ready", 200.0)
	while stand() == null:
		await sleep(0.5)
	w("ready")
	if role == "host":
		await wait_for("guest", "ready", 200.0)
		await sleep(4.0)
		Tech.grant_everything()
		var at: Vector3 = (player() as Node3D).global_position + Vector3(4, 0.3, 0)
		bucket = world().get("props").call("spawn", "bucket", Transform3D(Basis(), at), {})
		await sleep(2.0)
		w("bucket set at %s" % bucket.global_position)
		await wait_for("guest", "all done", 200.0)
	else:
		await wait_for("host", "bucket set", 200.0)
		await sleep(1.0)
		find_heap()
		for turn in 2:
			for way in ["straws", "hay_wad", "hay_tuft", "fork"]:
				w("== %s %d" % [way, turn])
				match way:
					"straws": await throw_straws()
					"fork": await throw_fork()
					_: await throw_item(way, 10)
				await sleep(4.5)
				w("after %s %d: %s" % [way, turn, seen()])
		w("all done")
	await sleep(2.0)
	get_tree().quit()
