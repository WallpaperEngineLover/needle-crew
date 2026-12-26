extends "res://mods/needle_party/mp_itemflytest.gd"
# What a guest builds or takes down must stay that way when a list the host wrote earlier comes in late.

func _process(_d: float) -> void:
	pass


func bl() -> Node:
	return mp.world_sync.builds


func pieces() -> String:
	var out := []
	for d in bl().to_array():
		if d is Dictionary and str(d.get("type")) in ["conveyor", "water_main"]:
			out.append("%s@%d" % [d.type, int(d.a.x)])
	out.sort()
	return ", ".join(out)


func lay(x: float) -> void:
	bl().call("add_conveyor", Vector3(x, 1, 60), Vector3(x + 6, 1, 60), bl().call("new_line_id"))
	bl().call("add_water_main", Vector3(x + 10, 1, 60), Vector3(x + 16, 1, 60), bl().call("new_line_id"))


func _ready() -> void:
	await enter(7801, "@up")
	w("@up")
	if role == "host":
		await wait_for("guest", "@done", 60.0)
		w("host has: " + pieces())
		w("@end")
		await sleep(1.0)
		get_tree().quit()
		return
	await sleep(3.0)
	var ws: Node = mp.world_sync
	lay(80.0)
	await sleep(1.0)
	var old_builds: Array = bl().to_array()
	var old_keys := PackedStringArray(ws._scan_builds().keys())
	ws.set("_sync_due", true)
	bl().demolish(bl().conveyors.filter(func(c: Node) -> bool: return is_equal_approx(c.a.x, 80.0))[0])
	lay(40.0)
	await sleep(0.6)
	bl().call("add_water_main", Vector3(65, 1, 60), Vector3(71, 1, 60), bl().call("new_line_id"))
	w("before: " + pieces())
	await ws.on_full_sync(ws.field.heights.duplicate(), old_builds, Tech.to_dict())
	w("after a late full sync: " + pieces())
	ws.set("_list_due", true)
	ws.set("_asked_at", ws.get("_flushed_at") - 1)
	await sleep(5.5)
	ws.on_builds_list(old_keys)
	await sleep(0.5)
	w("after a late list: " + pieces())
	await sleep(14.0)
	w("guest has: " + pieces())
	w("@done")
	await wait_for("host", "@end", 20.0)
	get_tree().quit()
