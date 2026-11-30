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
	_sim(main, 75)
	await process_frame
	_save("res://shots/2_run.png")
	# put a ramp truck right ahead and run up onto its roof
	var lz = main.player.position.z
	for o in main.obstacles:
		if absf(o.x - main.lane * 2.2) < 1.0 and o.z < lz and o.z > lz - 40: o.x = 99.0; o.node.visible = false
	main._add_obstacle("ramp", main.lane * 2.2, lz - 12.0)
	_sim(main, 22, false)
	await process_frame
	_save("res://shots/3_ramp.png")
	_sim(main, 9, false)
	await process_frame
	_save("res://shots/4_roof.png")
	print("ROOF py=", main.py, " dead=", main.dead)
	main._jump()
	_sim(main, 7, false)
	await process_frame
	_save("res://shots/5_jump.png")
	main._die()
	for i in 4: await process_frame
	await create_timer(0.8).timeout
	await process_frame
	_save("res://shots/6_over.png")
	print("SHOT_OK dead=", main.dead, " dist=", main.distance)
	quit(0)


## advance the game without rendering every step (software rendering in CI is very slow)
func _sim(main, steps: int, dodge := true) -> void:
	for i in steps:
		if dodge: _dodge(main)
		main._process(1.0 / 30.0)


func _dodge(main) -> void:
	for o in main.obstacles:
		var dz = main.player.position.z - o.z
		if dz > 0 and dz < 6 and absf(o.x - main.player.position.x) < 1.0:
			if o.kind == "low": main._jump()
			elif o.kind == "high": main._slide()
			elif o.ramp == 0.0: main._change_lane(1 if main.lane < 1 else -1)


func _save(p: String) -> void:
	root.get_texture().get_image().save_png(p)
