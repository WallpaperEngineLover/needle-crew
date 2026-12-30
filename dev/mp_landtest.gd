extends "res://mods/needle_party/mp_testlib.gd"
# Do both hear what the other one throws? Fresh game: the guest, then the host throws ten items, hay wads and eco
# bricks by turns, and both count the sounds. ~55 s. Out: MP_SYNC/land_<role>.txt.
# Pass: wad_land and brick_land at least 4 each on both sides for both throwers, and nobody hears more than 3 above
# the other.
# Run as mods/needle_party/mp_selftest.gd, with mp_testlib.gd beside it, MP_SELFTEST=host|guest
# and a separate APPDATA each.
var heard := {}
var last := {}
var on := false


func _process(_d: float) -> void:
	var lp: Dictionary = Audio.get("_last_play")
	for k in lp:
		if last.get(k) != lp[k]:
			last[k] = lp[k]
			if on:
				heard[k] = heard.get(k, 0) + 1


func _ready() -> void:
	log_name = "land"
	await enter(7863, "@up;", 90.0)
	await meet("up", 90.0)
	var pl: Node3D = mp.world_sync.player
	await sleep(2.0)
	for who in ["guest", "host"]:
		await meet("go " + who)
		heard.clear()
		on = true
		for i in 10:
			if role == "host":
				var by: Vector3 = (pl.global_position if who == "host" else mp.world_sync.avatar_positions().values()[0]) + Vector3(0, 1.0, 1.5)
				props().spawn("hay_wad" if i % 2 == 0 else "eco_brick", Transform3D(Basis(), by), {"strands": 60} if i % 2 == 0 else {})
			await sleep(0.7)
			if role == who:
				var best: Variant = null
				for it in items_of("hay_wad" if i % 2 == 0 else "eco_brick"):
					if best == null or it.global_position.distance_to(pl.global_position) < best.global_position.distance_to(pl.global_position):
						best = it
				var took: Variant = pl.carry.take(best) if best != null else null
				await sleep(0.4)
				pl.carry.throw()
				w("threw %s %s" % [best.item_id if best != null else "nothing", took])
			else:
				await sleep(0.4)
			await sleep(1.0)
		await sleep(1.5)
		on = false
		w("%s threw, heard %s" % [who, heard])
	await finish(20.0)
