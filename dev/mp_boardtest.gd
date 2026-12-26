extends "res://mods/needle_party/mp_itemflytest.gd"
# Paint boards and input doors. Fresh Day-0 game, two copies over 127.0.0.1, about 45 s.
#  host:  the host draws on a board
#  both:  both draw on it at the same moment, in different places
#  held:  the host draws while the guest's pen is down
#  wiped: the guest wipes it
#  door:  the host says that a bucket waits on a belt, a little further on, and gone again
# Out: MP_SYNC/fly_<role>.txt. Pass: "ok" in every line, on both.
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT for two pairs side by side.

const INK := Color8(200, 30, 30)
const SPOTS := {"host": Vector2i(8, 8), "both_host": Vector2i(40, 8), "both_guest": Vector2i(80, 8), "held": Vector2i(8, 40)}


func _process(_d: float) -> void:
	pass


func board() -> Node:
	return mp.world_sync.builds.paint_boards.back()


func draw(spot: String) -> void:
	var b := board()
	var im := Image.new()
	im.copy_from(b.picture)
	im.fill_rect(Rect2i(SPOTS[spot], Vector2i(16, 16)), INK)
	show_on(b, im, false)


func show_on(b: Node, im: Image, blank: bool) -> void:
	b.set("picture", im)
	b.set("blank", blank)
	b.set("drafting", not blank)
	b.drawing_changed.emit()


func inked() -> Array:
	return SPOTS.keys().filter(func(k: String) -> bool:
		return board().picture.get_pixelv(SPOTS[k] + Vector2i(4, 4)).is_equal_approx(INK))


func check(tag: String, want: Array) -> void:
	await sleep(4.0)
	var here := inked()
	var file := "%s/%s_" % [dir, tag]
	var f := FileAccess.open(file + role, FileAccess.WRITE)
	f.store_string(str(hash(board().picture.get_data())))
	f.close()
	await meet(tag)
	await sleep(0.3)
	var same := FileAccess.get_file_as_string(file + role) == FileAccess.get_file_as_string(file + other)
	w("%s: %s, drawn: %s, same picture: %s" % [tag, "ok" if here == want and same else "WRONG", here, same])


func stands(belt: Node) -> Array:
	return belt._riders.filter(func(r: Variant) -> bool: return r.get("body") != null and r.body.name.begins_with("NPDoorStand"))


# the belt carries the stand-in on a little until the next word
func near(got: Array, row: Array) -> bool:
	return got.size() == 7 and absf(got[2] - row[2]) < 1.0 and got.slice(0, 2) + got.slice(3) == row.slice(0, 2) + row.slice(3)


func door() -> void:
	var b: Node = mp.world_sync.builds
	if role == "host":
		b.add_conveyor(Vector3(60, 1, 60), Vector3(68, 1, 60), b.new_line_id())
	await sleep(3.0)
	await meet("belt")
	var belt: Node = b.conveyors.filter(func(c: Node) -> bool: return absf(c.a.z - 60.0) < 0.5)[0]
	var key: String = mp.world_sync.belts_sync._key_of(belt)
	var doors: Node = mp.world_sync.doors_sync
	if role == "host":
		doors.set_process(false)   # its own, empty list goes out every 5 s
	for s in [2.0, 3.0, -1.0]:
		var row := [key, "bucket", s, 0.25, 0.3, 4, -1]
		if role == "host":
			mp._rx_port_items.rpc([row] if s > 0.0 else [])
			w("door %.0f: ok, sent" % s)
		else:
			await sleep(0.8)
			var on := stands(belt)
			var good: bool = on.is_empty() if s < 0.0 else on.size() == 1 and near(doors._entry(on[0].body, mp.world_sync.belts_sync), row)
			w("door %.0f: %s, on the belt: %s" % [s, "ok" if good else "WRONG", on.map(func(r: Variant) -> Array: return doors._entry(r.body, mp.world_sync.belts_sync))])
		await meet("door%d" % s)


func _ready() -> void:
	await enter(7813, "@up;")
	await meet("up")
	await sleep(3.0)
	if role == "host":
		mp.world_sync.builds.add_paint_board(Vector3(60, 0, 80), 0.0)
	await sleep(4.0)
	await meet("board")
	if role == "host":
		draw("host")
	await check("host", ["host"])
	draw("both_" + role)
	await check("both", ["host", "both_host", "both_guest"])
	if role == "host":
		draw("held")
	else:
		board().set("_busy", true)
		await sleep(1.5)
		w("pen down: %s" % ("ok" if not inked().has("held") else "WRONG"))
		board().set("_busy", false)
	await check("held", SPOTS.keys())
	if role == "guest":
		var im := Image.new()
		im.copy_from(board().blank_image())
		show_on(board(), im, true)
	await check("wiped", [])
	await door()
	await sleep(1.0)
	get_tree().quit()
