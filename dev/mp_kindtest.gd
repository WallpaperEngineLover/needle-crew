extends "res://mods/needle_party/mp_itemflytest.gd"
# Every kind of machine, put up by the guest and by the host: is it written the same way on both? One that is not
# makes the two lists differ for good, and the building repair takes it down and puts it up again and again.
# Fresh Day-0 game, two copies over 127.0.0.1, about 60 s.
# Out: MP_SYNC/fly_<role>.txt. Pass: no "only here" line, on either side.
# Run as mods/needle_party/mp_selftest.gd, with mp_itemflytest.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each. MP_PORT for two pairs side by side.

const KINDS := ["add_robotic_arm", "add_scanner", "add_compressor", "add_sugar_cooker", "add_pulper", "add_paper", "add_panel_press",
	"add_fabricator", "add_briquette", "add_assembler", "add_bioplastic_reactor", "add_carbon_kiln", "add_wrapper", "add_depot",
	"add_silo", "add_piston_rake", "add_smelter", "add_pelletizer", "add_hay_stairs", "add_generator", "add_gas_plant", "add_digester",
	"add_borehole", "add_tube_launcher", "add_dump_hatch", "add_hay_drone", "add_depot_drone", "add_splitter", "add_joiner",
	"add_u_splitter", "add_t_splitter", "add_compact_splitter", "add_u_joiner", "add_compact_joiner", "add_cabinet",
	"add_needle_radar", "add_hay_excavator", "add_paint_board", "add_switch_box", "add_work_lamp", "add_power_pole", "add_water_splitter"]

# half a turn is PI on one PC and can be -PI on the other
const TURNS := [PI, -PI, -PI / 2, PI * 1.5, PI / 2]


func _process(_d: float) -> void:
	pass


func save_keys(tag: String) -> void:
	var f := FileAccess.open(dir + "/" + role + "_" + tag + ".txt", FileAccess.WRITE)
	var keys := build_keys()
	f.store_string("\n".join(keys))
	f.close()
	await meet(tag, 40.0)
	await sleep(0.3)
	var theirs := FileAccess.get_file_as_string(dir + "/" + other + "_" + tag + ".txt").split("\n")
	var n := 0
	for k in keys:
		if not theirs.has(k):
			n += 1
			w("%s: only here: %s" % [tag, k])
	w("%s: %d buildings, %d only here" % [tag, keys.size(), n])


func put(z: float, turn: int) -> void:
	var b: Node = mp.world_sync.builds
	for i in KINDS.size():
		if not b.has_method(KINDS[i]):
			w("no %s in this game" % KINDS[i])
			continue
		b.call(KINDS[i], Vector3(-100.05 + (i % 14) * 14.05, 0, z + (i / 14) * 16.15), TURNS[(i + turn) % TURNS.size()])
		await sleep(0.1)


func _ready() -> void:
	await enter(7812, "@up;")
	await meet("up")
	await sleep(3.0)
	await put(70.0 if role == "guest" else 130.0, 0)
	await put(-110.0 if role == "guest" else -170.0, 2)
	await sleep(3.0)
	await save_keys("built")
	await sleep(16.0)
	await save_keys("later")
	await sleep(1.0)
	get_tree().quit()
