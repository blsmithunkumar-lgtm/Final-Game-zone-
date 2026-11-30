extends SceneTree
## Renders the game and saves screenshots to res://shots/ (run with --fixed-fps 30)
func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://shots"))
	root.size = Vector2i(720, 1280)
	var main = load("res://main.tscn").instantiate()
	root.add_child(main)
	for i in 30: await process_frame
	_save("res://shots/1_start.png")
	main._start_game()
	for i in 70:
		_dodge(main)
		if i == 40: _save("res://shots/2_run.png")
		await process_frame
	# put a ramp truck right ahead and run up onto its roof
	var lz = main.player.position.z
	for o in main.obstacles:
		if absf(o.x - main.lane * 2.2) < 1.0 and o.z < lz and o.z > lz - 40: o.x = 99.0; o.node.visible = false
	main._add_obstacle("ramp", main.lane * 2.2, lz - 12.0)
	for i in 60:
		if i == 24: _save("res://shots/3_ramp.png")
		await process_frame
	_save("res://shots/4_roof.png")
	print("ROOF py=", main.py, " dead=", main.dead)
	main._jump()
	for i in 8: await process_frame
	_save("res://shots/5_jump.png")
	main._die()
	for i in 25: await process_frame
	_save("res://shots/6_over.png")
	print("SHOT_OK dead=", main.dead, " dist=", main.distance)
	quit(0)


func _dodge(main) -> void:
	for o in main.obstacles:
		var dz = main.player.position.z - o.z
		if dz > 0 and dz < 6 and absf(o.x - main.player.position.x) < 1.0:
			if o.kind == "low": main._jump()
			elif o.kind == "high": main._slide()
			elif o.ramp == 0.0: main._change_lane(1 if main.lane < 1 else -1)


func _save(p: String) -> void:
	root.get_texture().get_image().save_png(p)
