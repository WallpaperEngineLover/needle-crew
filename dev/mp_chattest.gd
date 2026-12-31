extends "res://mods/needle_party/mp_testlib.gd"
# The chat box and the game's keys. Fresh Day-0 game, ~45 s. Out: MP_SYNC/chat_<role>.txt.
# Enter opens it, a click beside it closes it and the player looks around again, it closes when the game takes the mouse,
# it does not open over a window of the game, a crane and photo mode wait while somebody types, the wheel leaves it open,
# and without the game's HUD there are no names and cards of ours either.
# Pass: every line that starts with SAME says "ok", 13 for each.


func key(k: int) -> void:
	for down in [true, false]:
		var e := InputEventKey.new()
		e.keycode = k
		e.physical_keycode = k
		e.pressed = down
		Input.parse_input_event(e)
		await get_tree().process_frame
		await get_tree().process_frame

func _ready() -> void:
	log_name = "chat"
	plain = true
	await enter(7907, "@up;", 90.0)
	await meet("up", 90.0)
	var pl: Node = world().get("player")
	var ui: Node = mp.ui
	await sleep(3.0)
	pl.capture_mouse(true)
	await sleep(0.3)
	await key(KEY_ENTER)
	w("SAME opens %s" % ["ok" if ui._chat_box.visible and not pl.is_mouse_captured() else "WRONG"])
	var c := InputEventMouseButton.new()
	c.button_index = MOUSE_BUTTON_LEFT
	c.pressed = true
	c.position = Vector2(5, 5)
	Input.parse_input_event(c)
	await sleep(0.3)
	w("SAME click closes %s %s" % ["ok" if not ui._chat_box.visible and pl.is_mouse_captured() else "WRONG", [ui._chat_box.visible, pl.is_mouse_captured()]])
	await key(KEY_ENTER)
	pl.capture_mouse(true)
	await sleep(0.3)
	w("SAME captured closes %s" % ["ok" if not ui._chat_box.visible else "WRONG"])
	pl.capture_mouse(false)
	await key(KEY_ENTER)
	w("SAME not over a window %s" % ["ok" if not ui._chat_box.visible else "WRONG"])
	world().crane_drive._active = true
	await key(KEY_ENTER)
	w("SAME crane waits %s %s" % ["ok" if ui._chat_box.visible and not world().crane_drive.is_processing() else "WRONG", world().crane_drive.is_processing()])
	ui._close_chat()
	w("SAME crane goes on %s" % ["ok" if world().crane_drive.is_processing() else "WRONG"])
	world().crane_drive._active = false
	pl.capture_mouse(true)
	await key(KEY_ENTER)
	for b in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_XBUTTON1]:
		var e := InputEventMouseButton.new()
		e.button_index = b
		e.pressed = true
		e.position = Vector2(5, 5)
		Input.parse_input_event(e)
	await sleep(0.3)
	w("SAME wheel leaves it %s" % ["ok" if ui._chat_box.visible else "WRONG"])
	ui._close_chat()
	pl.photo._open = true
	await key(KEY_ENTER)
	w("SAME photo waits %s" % ["ok" if ui._chat_box.visible and not pl.photo.is_processing() else "WRONG"])
	ui._close_chat()
	pl.photo._open = false
	while ui._feed.get_child_count() > 0:
		await sleep(0.2)
	Cfg.no_hud = true
	await sleep(0.5)
	ui.notify("while the picture is taken")
	var friend: int = mp.world_sync.avatars.keys()[0]
	mp.world_sync.on_emote(friend, "wave")
	await sleep(0.4)
	var bubble: Node3D = mp.world_sync.avatars[friend].get_node_or_null("MPEmote")
	w("SAME no bubble %s" % ["ok" if bubble != null and not bubble.visible else "WRONG"])
	await sleep(9.0)
	w("SAME no names %s" % ["ok" if not ui._feed.visible and not ui._roster_box.visible and not mp.world_sync.avatars.values()[0]._label.visible else "WRONG"])
	Cfg.no_hud = false
	await sleep(0.5)
	w("SAME names again %s" % ["ok" if ui._feed.visible and mp.world_sync.avatars.values()[0]._label.visible else "WRONG"])
	w("SAME still to read %s" % ["ok" if ui._feed.get_child_count() == 1 else "WRONG"])
	var body: Node = pl.get_node_or_null("Body")
	w("SAME one body %s %s" % ["ok" if body != null and not mp.world_sync._me.visible else "WRONG", [body, body.legs.size() if body != null else -1]])
	await finish(20.0)
	quit()
