extends Node3D
## Cat Run — prototype runner.
## Everything is built in code so the project opens cleanly on any Godot 4 editor.
## Drop your own models into res://assets/ with these names and they replace the placeholders:
##   player.glb         rigged player (Run, Jump, Slide, Idle); without it the dog model in models/ is used
##   fish.glb           collectible fish
##   obstacle_low.glb   jump-over barrier   (~2m wide, ~1m tall)
##   obstacle_high.glb  slide-under bar     (~2m wide, bar from 1.2m up)
##   obstacle_full.glb  block / truck / train (~2m wide, ~3m tall, 8m long, front at z=0, extends to -Z)
##   segment.glb        one 40m piece of street (road + sidewalks + walls), front at z=0, extends to -Z

const LANE_W := 2.2
const ROAD_W := 7.42      # road.png width in metres (lane centres line up with LANE_W)
const SW_W := 2.6         # sidewalk width
const TEX_DIR := "res://assets/textures/"
const SEG_LEN := 40.0
const SEG_COUNT := 6
const ASSET_DIR := "res://assets/"
const GRAVITY := 40.0
const PLAYER_H := 1.05     # dog height in metres
const TRUCK_W := 2.3
const RAMP_L := 5.0
const MOVING_V := 9.0
const JUMP_V := 13.5
const SLIDE_TIME := 0.75

const START_SPEED := 13.0
const MAX_SPEED := 30.0
const ACCEL := 0.22

var speed := START_SPEED
var running := false
var dead := false
var distance := 0.0
var fish_count := 0
var best := 0

var player: Node3D
var body: Node3D          # pivot for lean / squash of the player model
var grounded := true
var ground_y := 0.0
var prev_lane := 0
var stumble_t := 0.0
var shake := 0.0
var land_t := 0.0
var anim_t := 0.0
var lane_hist: Array = []
var anim: AnimationPlayer
var cam: Camera3D
var lane := 0
var py := 0.0
var vy := 0.0
var slide_t := 0.0

var segments: Array = []
var next_seg_z := 20.0
var obstacles: Array = []   # {node, x, z, len, kind}
var fishes: Array = []      # {node, x, z, y}
var next_row_z := -35.0
var rng := RandomNumberGenerator.new()
var mats := {}
var scenes := {}
var texs := {}
var building_texs: Array = []
var backdrop: Node3D
var models := {}          # res://assets/models/*.glb (user's 3D models)
var model_fit := {}
var run_t := 0.0

var lbl_score: Label
var lbl_fish: Label
var lbl_best: Label
var start_panel: Control
var over_panel: Control
var lbl_over: Label
var touch_start := Vector2.ZERO
var touching := false
var swiped := false


func _ready() -> void:
	rng.randomize()
	_load_best()
	for n in ["player.glb", "fish.glb", "obstacle_low.glb", "obstacle_high.glb", "obstacle_full.glb", "segment.glb"]:
		var p: String = ASSET_DIR + n
		scenes[n] = load(p) if ResourceLoader.exists(p) else null
	for t in ["road", "sidewalk", "wall", "sky", "skyline_far", "skyline_near", "barrier_low", "barrier_high", "truck_back", "truck_side", "truck_top"]:
		var tp: String = TEX_DIR + t + ".png"
		texs[t] = load(tp) if ResourceLoader.exists(tp) else null
	for i in 64:
		var bp: String = TEX_DIR + "buildings/b%02d.png" % i
		if ResourceLoader.exists(bp):
			building_texs.append(load(bp))
	for m in ["barrier_low", "truck", "building_1", "dog"]:
		var mp: String = ASSET_DIR + "models/" + m + ".glb"
		models[m] = load(mp) if ResourceLoader.exists(mp) else null
	_setup_environment()
	_setup_player()
	_setup_camera()
	for i in SEG_COUNT:
		_spawn_segment()
	_setup_ui()
	_play("Idle", 0.0)


# ---------------------------------------------------------------- helpers
func _mat(c: Color, rough := 0.85, metal := 0.0, emit := 0.0) -> StandardMaterial3D:
	var key := "%s_%s_%s_%s" % [c.to_html(), rough, metal, emit]
	if mats.has(key):
		return mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_color = c
	m.roughness = rough
	m.metallic = metal
	if emit > 0.0:
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = emit
	mats[key] = m
	return m


func _box(parent: Node3D, size: Vector3, pos: Vector3, c: Color, rough := 0.85) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	bm.material = _mat(c, rough)
	mi.mesh = bm
	mi.position = pos
	parent.add_child(mi)
	return mi


func _tmat(key: String, tex: Texture2D, unshaded := false, alpha := false) -> StandardMaterial3D:
	if mats.has(key):
		return mats[key]
	var m := StandardMaterial3D.new()
	m.albedo_texture = tex
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	m.roughness = 1.0
	if unshaded:
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	if alpha:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		m.alpha_scissor_threshold = 0.5
	mats[key] = m
	return m


## Textured quad. Corners a,b,c,d go round the quad; uv per corner.
func _quad(parent: Node3D, a: Vector3, b: Vector3, c: Vector3, d: Vector3, ua: Vector2, ub: Vector2, uc: Vector2, ud: Vector2, mat: Material, n: Vector3, shadows := true) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for pair in [[a, ua], [b, ub], [c, uc], [a, ua], [c, uc], [d, ud]]:
		st.set_normal(n)
		st.set_uv(pair[1])
		st.add_vertex(pair[0])
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = mat
	if not shadows:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(mi)
	return mi


## Upright picture facing +Z (towards the player), bottom-centre at pos.
func _billboard(parent: Node3D, key: String, tex: Texture2D, pos: Vector3, w: float, h: float, unshaded := true) -> MeshInstance3D:
	var x0 := pos.x - w / 2.0
	var x1 := pos.x + w / 2.0
	return _quad(parent, Vector3(x0, pos.y, pos.z), Vector3(x1, pos.y, pos.z), Vector3(x1, pos.y + h, pos.z), Vector3(x0, pos.y + h, pos.z),
		Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0), _tmat(key, tex, unshaded, true), Vector3(0, 0, 1))


func _instance(name: String) -> Node3D:
	if scenes.get(name) != null:
		return scenes[name].instantiate()
	return null


# ---------------------------------------------------------------- world
func _collect_aabb(n: Node, xf: Transform3D, acc: Dictionary) -> void:
	var t := xf
	if n is Node3D:
		t = xf * (n as Node3D).transform
	if n is MeshInstance3D and (n as MeshInstance3D).mesh:
		var b: AABB = t * (n as MeshInstance3D).mesh.get_aabb()
		acc["box"] = b if not acc.has("box") else (acc["box"] as AABB).merge(b)
	for c in n.get_children():
		_collect_aabb(c, t, acc)


## Places one of the user's models, scaled so its size along `axis` (0=x,1=y,2=z) equals `size`,
## turned by `rot_deg` around Y, standing on y=0, centred on x/z (or with its front at z=0).
## Returns {node, size: Vector3} or {} if the model is missing.
func _place_model(m: String, parent: Node3D, axis: int, size: float, rot_deg := 0.0, front_at_zero := false) -> Dictionary:
	if models.get(m) == null:
		return {}
	return _place_packed(models[m], m, parent, axis, size, rot_deg, front_at_zero)


func _place_packed(ps: PackedScene, m: String, parent: Node3D, axis: int, size: float, rot_deg := 0.0, front_at_zero := false) -> Dictionary:
	var inst: Node3D = ps.instantiate()
	var key := "%s|%d|%.2f|%.0f" % [m, axis, size, rot_deg]
	if not model_fit.has(key):
		var acc := {}
		var rot := Transform3D(Basis(Vector3.UP, deg_to_rad(rot_deg)), Vector3.ZERO)
		_collect_aabb(inst, rot * inst.transform.affine_inverse(), acc)
		var box: AABB = acc.get("box", AABB(Vector3(-0.5, 0, -0.5), Vector3.ONE))
		var sc: float = size / maxf(box.size[axis], 0.001)
		model_fit[key] = {"sc": sc, "box": box}
	var f: Dictionary = model_fit[key]
	var sc2: float = f.sc
	var b2: AABB = f.box
	var ctr := b2.get_center()
	var off := Vector3(-ctr.x, -b2.position.y, -ctr.z) * sc2
	if front_at_zero:
		off.z = -(b2.position.z + b2.size.z) * sc2
	var holder := Node3D.new()
	parent.add_child(holder)
	holder.add_child(inst)
	inst.transform = Transform3D(Basis(Vector3.UP, deg_to_rad(rot_deg)).scaled(Vector3.ONE * sc2), off) * inst.transform
	return {"node": holder, "size": b2.size * sc2}


func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sm := ProceduralSkyMaterial.new()
	sm.sky_top_color = Color(0.12, 0.42, 0.9)
	sm.sky_horizon_color = Color(0.55, 0.78, 0.97)
	sm.ground_horizon_color = Color(0.72, 0.87, 0.98)
	sm.ground_bottom_color = Color(0.35, 0.4, 0.48)
	sky.sky_material = sm
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = 0.4
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.adjustment_enabled = true
	env.adjustment_saturation = 1.1
	env.adjustment_contrast = 1.05
	env.fog_enabled = true
	env.fog_light_color = Color(0.6, 0.8, 0.97)
	env.fog_density = 0.0035
	env.glow_enabled = true
	env.glow_intensity = 0.25
	env.glow_hdr_threshold = 1.2
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	# far backdrop: sky + two skyline layers, follows the player
	backdrop = Node3D.new()
	add_child(backdrop)
	if texs.sky:
		var sm2 := _tmat("sky", texs.sky, true, false)
		sm2.set("disable_fog", true)
		_quad(backdrop, Vector3(-260, -40, -200), Vector3(260, -40, -200), Vector3(260, 220, -200), Vector3(-260, 220, -200),
			Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0), sm2, Vector3(0, 0, 1), false)
	# [name, z, tile height, bottom y]  — tiled 3x side by side
	for L in [["skyline_far", -190.0, 18.0, -1.0], ["skyline_near", -170.0, 22.0, -2.0]]:
		var t: Texture2D = texs.get(L[0])
		if t:
			var h: float = L[2]
			var w: float = h * t.get_width() / t.get_height()
			for k in [-1, 0, 1]:
				var mi := _billboard(backdrop, L[0], t, Vector3(k * w, L[3], L[1]), w, h)
				mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				(mi.material_override as StandardMaterial3D).set("disable_fog", true)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-52, 28, 0)
	sun.light_energy = 1.0
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 55.0
	add_child(sun)


func _spawn_segment() -> void:
	var seg := Node3D.new()
	seg.position.z = next_seg_z
	add_child(seg)
	var custom := _instance("segment.glb")
	if custom:
		seg.add_child(custom)
	elif texs.road:
		_build_textured_segment(seg)
	segments.append(seg)
	next_seg_z -= SEG_LEN


func _build_textured_segment(seg: Node3D) -> void:
	var L := SEG_LEN
	var rh := ROAD_W / 2.0
	# road: 3 texture repeats per segment
	_quad(seg, Vector3(-rh, 0, 0), Vector3(rh, 0, 0), Vector3(rh, 0, -L), Vector3(-rh, 0, -L),
		Vector2(0, 3), Vector2(1, 3), Vector2(1, 0), Vector2(0, 0), _tmat("road", texs.road), Vector3.UP)
	for sd in [-1.0, 1.0]:
		var xi: float = sd * rh
		var xo: float = sd * (rh + SW_W)
		# sidewalk: image x runs along the street
		if texs.sidewalk:
			var rep := 15.0
			_quad(seg, Vector3(xi, 0.02, 0), Vector3(xo, 0.02, 0), Vector3(xo, 0.02, -L), Vector3(xi, 0.02, -L),
				Vector2(0, 0), Vector2(0, 1), Vector2(rep, 1), Vector2(rep, 0), _tmat("sidewalk", texs.sidewalk), Vector3.UP)
		# buildings along the outer edge, gaps filled with brick wall
		var z := -rng.randf_range(0.0, 1.5)
		while z > -L + 2.0 and (building_texs.size() > 0 or models.get("building_1")):
			if models.get("building_1") and (building_texs.size() == 0 or rng.randf() < 0.4):
				# 3D shop: its front (model +X) faces the road
				var bh := 7.0
				var probe := _place_model("building_1", seg, 1, bh, 0.0 if sd < 0 else 180.0)
				var bnode: Node3D = probe.node
				var bs: Vector3 = probe.size
				if z - bs.z < -L:
					bnode.queue_free()
					break
				bnode.position = Vector3(sd * (rh + SW_W + bs.x / 2.0 - 0.3), 0, z - bs.z / 2.0)
				z -= bs.z + rng.randf_range(0.3, 1.2)
				continue
			if building_texs.size() == 0:
				break
			var t: Texture2D = building_texs[rng.randi_range(0, building_texs.size() - 1)]
			var h := rng.randf_range(6.5, 8.5) * clampf(float(t.get_height()) / float(t.get_width()), 0.85, 1.3) * 0.8
			var w := h * t.get_width() / t.get_height()
			if z - w < -L:
				break
			var z0 := z
			var z1 := z - w
			# u must read left-to-right as seen from the road
			var ua := 0.0 if sd < 0 else 1.0
			var ub := 1.0 - ua
			_quad(seg, Vector3(xo, 0, z0), Vector3(xo, 0, z1), Vector3(xo, h, z1), Vector3(xo, h, z0),
				Vector2(ua, 1), Vector2(ub, 1), Vector2(ub, 0), Vector2(ua, 0),
				_tmat("b%d" % t.get_rid().get_id(), t, true, true), Vector3(-sd, 0, 0))
			var gap := rng.randf_range(0.2, 2.2)
			if texs.wall and gap > 0.6:
				var wh := 2.4
				_quad(seg, Vector3(xo, 0, z1), Vector3(xo, 0, z1 - gap), Vector3(xo, wh, z1 - gap), Vector3(xo, wh, z1),
					Vector2(0, 1), Vector2(gap / wh, 1), Vector2(gap / wh, 0), Vector2(0, 0), _tmat("wall", texs.wall, true), Vector3(-sd, 0, 0))
			z = z1 - gap


func _recycle_segments() -> void:
	for seg in segments:
		if seg.position.z - SEG_LEN > player.position.z + 25.0:
			seg.position.z = next_seg_z
			next_seg_z -= SEG_LEN


# ---------------------------------------------------------------- player
func _setup_player() -> void:
	player = Node3D.new()
	add_child(player)
	body = Node3D.new()
	player.add_child(body)
	# player model: rigged assets/player.glb if present, else the dog model
	var ps: PackedScene = scenes.get("player.glb")
	if ps == null:
		ps = models.get("dog")
	if ps:
		var placed := _place_packed(ps, "player", body, 1, PLAYER_H, 180.0)
		var found := (placed.node as Node).find_children("*", "AnimationPlayer", true, false)
		if found.size() > 0:
			anim = found[0]
			for n in anim.get_animation_list():
				if n.ends_with("Run") or n.ends_with("Idle"):
					anim.get_animation(n).loop_mode = Animation.LOOP_LINEAR
	else:
		var mi := MeshInstance3D.new()
		var cap := CapsuleMesh.new()
		cap.radius = 0.3
		cap.height = PLAYER_H
		cap.material = _mat(Color(0.95, 0.5, 0.15))
		mi.mesh = cap
		mi.position.y = PLAYER_H / 2.0
		body.add_child(mi)
	body.rotation.y = PI   # faces the camera on the start screen


func _anim_name(base: String) -> String:
	if anim == null:
		return ""
	for n in anim.get_animation_list():
		if n == base or n.ends_with("/" + base) or n.to_lower() == base.to_lower():
			return n
	return ""


func _play(base: String, blend := 0.15, spd := 1.0) -> void:
	var n := _anim_name(base)
	if n != "":
		anim.play(n, blend, spd)


func _setup_camera() -> void:
	cam = Camera3D.new()
	cam.fov = 62.0
	cam.far = 260.0
	add_child(cam)
	_update_camera(1.0)


func _update_camera(t: float) -> void:
	var target := Vector3(player.position.x * 0.6, 2.75 + py * 0.75, player.position.z + 4.9)
	cam.position = cam.position.lerp(target, t)
	cam.look_at(Vector3(player.position.x * 0.4, 0.8 + py * 0.75, player.position.z - 8.0), Vector3.UP)
	if shake > 0.0:
		cam.position += Vector3(rng.randf_range(-1, 1), rng.randf_range(-1, 1), 0) * shake * 0.25


# ---------------------------------------------------------------- controls
func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventScreenTouch:
		if e.pressed:
			touching = true
			swiped = false
			touch_start = e.position
			if not running and not dead:
				_start_game()
		else:
			touching = false
	elif e is InputEventScreenDrag and touching and not swiped:
		var d: Vector2 = e.position - touch_start
		if d.length() > 45.0:
			swiped = true
			if absf(d.x) > absf(d.y):
				_change_lane(1 if d.x > 0 else -1)
			elif d.y < 0:
				_jump()
			else:
				_slide()
	elif e is InputEventKey and e.pressed and not e.echo:
		if not running and not dead:
			_start_game()
			return
		match e.keycode:
			KEY_LEFT, KEY_A:
				_change_lane(-1)
			KEY_RIGHT, KEY_D:
				_change_lane(1)
			KEY_UP, KEY_W, KEY_SPACE:
				_jump()
			KEY_DOWN, KEY_S:
				_slide()


func _change_lane(dir: int) -> void:
	if not running:
		return
	var nl := clampi(lane + dir, -1, 1)
	if nl != lane:
		prev_lane = lane
		lane = nl


func _jump() -> void:
	if not running or not grounded:
		return
	vy = JUMP_V
	grounded = false
	slide_t = 0.0
	body.scale = Vector3(0.85, 1.2, 0.85)   # stretch on take-off
	_play("Jump", 0.08, 1.15)


func _slide() -> void:
	if not running:
		return
	if not grounded:
		vy = -JUMP_V * 1.6   # fast fall, then slide
	slide_t = SLIDE_TIME
	_play("Slide", 0.08)


func _start_game() -> void:
	running = true
	start_panel.visible = false
	create_tween().tween_property(body, "rotation:y", 0.0, 0.3)
	_play("Run", 0.2)


# ---------------------------------------------------------------- spawning
func _spawn_rows() -> void:
	while next_row_z > player.position.z - 130.0:
		_spawn_row(next_row_z)
		next_row_z -= rng.randf_range(16.0, 24.0) * clampf(speed / START_SPEED, 1.0, 1.6)


func _spawn_row(z: float) -> void:
	var kinds := []
	for l in 3:
		var r := rng.randf()
		if r < 0.36:
			kinds.append("none")
		elif r < 0.54:
			kinds.append("low")
		elif r < 0.66:
			kinds.append("high")
		elif r < 0.80:
			kinds.append("ramp")
		elif r < 0.92:
			kinds.append("full")
		else:
			kinds.append("moving")
	# a moving truck needs its lane empty in the rows in front of it
	for l in 3:
		if kinds[l] == "moving":
			for h in lane_hist:
				if h[l] != "none":
					kinds[l] = "full"
	# always leave a way through
	var blocked := 0
	for k in kinds:
		if k == "full" or k == "moving":
			blocked += 1
	if blocked == 3 or (blocked == 2 and not kinds.has("none") and not kinds.has("ramp")):
		kinds[rng.randi_range(0, 2)] = "none"
	lane_hist.push_front(kinds.duplicate())
	if lane_hist.size() > 3:
		lane_hist.pop_back()
	for l in 3:
		var x := (l - 1) * LANE_W
		match kinds[l]:
			"low":
				_add_obstacle("low", x, z)
				_add_fish_arc(x, z)
			"high":
				_add_obstacle("high", x, z)
			"full", "ramp", "moving":
				_add_obstacle(kinds[l], x, z)
			"none":
				if rng.randf() < 0.55:
					_add_fish_line(x, z + 4.0, 6)


func _add_obstacle(kind: String, x: float, z: float) -> void:
	var n := Node3D.new()
	n.position = Vector3(x, 0, z)
	add_child(n)
	var length := 0.5
	var custom := _instance("obstacle_%s.glb" % kind)
	var placed := {}
	var top := 0.0
	var ramp := 0.0
	var vz := 0.0
	if kind == "low":
		placed = _place_model("barrier_low", n, 0, 2.1)
	elif kind in ["full", "ramp", "moving"]:
		# parked trucks show their back (you can climb them from a ramp), moving ones drive at you
		var rot := 180.0
		if kind == "moving" or (kind == "full" and rng.randf() < 0.5):
			rot = 0.0
		placed = _place_model("truck", n, 0, TRUCK_W, rot, true)
		if placed:
			var sz: Vector3 = placed.size
			length = sz.z
			top = sz.y * 0.93
		else:
			length = 7.0
			top = 2.8
			_box(n, Vector3(2.0, 2.8, length), Vector3(0, 1.4, -length / 2.0), Color(0.85, 0.5, 0.12), 0.6)
		if kind == "ramp":
			ramp = RAMP_L
			_build_ramp(n, top)
			_add_fish_line(x, z - 0.6, int(length / 2.0) + 1, top + 0.55)
		elif kind == "moving":
			vz = MOVING_V
		kind = "truck"
	if placed or kind == "truck":
		pass
	elif custom:
		n.add_child(custom)
		if kind == "full":
			length = 7.0
	elif kind == "low" and texs.barrier_low:
		_billboard(n, "barrier_low", texs.barrier_low, Vector3.ZERO, 2.1, 2.1 * 409.0 / 1023.0, false)
	elif kind == "high" and texs.barrier_high:
		_billboard(n, "barrier_high", texs.barrier_high, Vector3.ZERO, 2.1, 2.45, false)
	elif kind == "full" and texs.truck_back:
		length = 7.0
		var tw := 2.0
		var th := 2.9
		_box(n, Vector3(tw * 0.92, th * 0.8, length * 0.97), Vector3(0, th * 0.48, -length / 2.0), Color(0.85, 0.5, 0.12), 0.6)
		var mb := _tmat("truck_back", texs.truck_back, false, true)
		var ms := _tmat("truck_side", texs.truck_side, false, true)
		var mt := _tmat("truck_top", texs.truck_top, false, true)
		var hw := tw / 2.0
		_quad(n, Vector3(-hw, 0, 0.02), Vector3(hw, 0, 0.02), Vector3(hw, th, 0.02), Vector3(-hw, th, 0.02),
			Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0), mb, Vector3(0, 0, 1))
		# sides: cab at the far end (-Z)
		_quad(n, Vector3(-hw - 0.02, 0, -length), Vector3(-hw - 0.02, 0, 0), Vector3(-hw - 0.02, th, 0), Vector3(-hw - 0.02, th, -length),
			Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), Vector2(0, 0), ms, Vector3(-1, 0, 0))
		_quad(n, Vector3(hw + 0.02, 0, 0), Vector3(hw + 0.02, 0, -length), Vector3(hw + 0.02, th, -length), Vector3(hw + 0.02, th, 0),
			Vector2(1, 1), Vector2(0, 1), Vector2(0, 0), Vector2(1, 0), ms, Vector3(1, 0, 0))
		_quad(n, Vector3(-hw, th + 0.01, -length), Vector3(hw, th + 0.01, -length), Vector3(hw, th + 0.01, 0), Vector3(-hw, th + 0.01, 0),
			Vector2(0, 0), Vector2(0, 1), Vector2(1, 1), Vector2(1, 0), mt, Vector3.UP)
	else:
		match kind:
			"low":
				for px in [-0.85, 0.85]:
					_box(n, Vector3(0.14, 1.0, 0.14), Vector3(px, 0.5, 0), Color(0.9, 0.9, 0.9))
				for k in 5:
					_box(n, Vector3(0.36, 0.34, 0.12), Vector3(-0.8 + k * 0.4, 0.8, 0), Color(0.9, 0.15, 0.15) if k % 2 == 0 else Color(1, 1, 1), 0.5)
			"high":
				for px in [-0.95, 0.95]:
					_box(n, Vector3(0.16, 2.4, 0.16), Vector3(px, 1.2, 0), Color(0.95, 0.75, 0.1), 0.5)
				_box(n, Vector3(2.0, 0.7, 0.2), Vector3(0, 1.85, 0), Color(0.95, 0.75, 0.1), 0.5)
				_box(n, Vector3(1.6, 0.25, 0.22), Vector3(0, 1.85, 0), Color(0.15, 0.15, 0.15))
			"full":
				length = 7.0
				var c: Color = [Color(0.2, 0.45, 0.85), Color(0.85, 0.25, 0.2), Color(0.2, 0.6, 0.35)][rng.randi_range(0, 2)]
				_box(n, Vector3(2.0, 2.8, length), Vector3(0, 1.6, -length / 2.0), c, 0.45)
				_box(n, Vector3(1.6, 0.9, 0.05), Vector3(0, 2.2, 0.01), Color(0.6, 0.85, 1.0), 0.15)
				for wz in [-1.5, -6.5]:
					for wx in [-0.9, 0.9]:
						var w := MeshInstance3D.new()
						var cy := CylinderMesh.new()
						cy.top_radius = 0.38
						cy.bottom_radius = 0.38
						cy.height = 0.3
						cy.material = _mat(Color(0.08, 0.08, 0.08))
						w.mesh = cy
						w.rotation_degrees.z = 90
						w.position = Vector3(wx, 0.38, wz)
						n.add_child(w)
	obstacles.append({"node": n, "x": x, "z": z, "len": length, "kind": kind, "top": top, "ramp": ramp, "vz": vz})


func _build_ramp(n: Node3D, top: float) -> void:
	# wooden ramp from the road up onto the truck roof (towards the player, +Z)
	var ramp_len := sqrt(RAMP_L * RAMP_L + top * top)
	var ang := atan2(top, RAMP_L)
	var pivot := Node3D.new()
	pivot.position = Vector3(0, top / 2.0, RAMP_L / 2.0)
	pivot.rotation.x = -ang
	n.add_child(pivot)
	_box(pivot, Vector3(TRUCK_W * 0.9, 0.12, ramp_len), Vector3.ZERO, Color(0.62, 0.42, 0.24), 0.9)
	for k in int(ramp_len / 0.6):
		_box(pivot, Vector3(TRUCK_W * 0.9, 0.03, 0.08), Vector3(0, 0.07, -ramp_len / 2.0 + 0.3 + k * 0.6), Color(0.42, 0.27, 0.14), 0.9)
	for sx in [-1.0, 1.0]:
		_box(pivot, Vector3(0.1, 0.18, ramp_len), Vector3(sx * TRUCK_W * 0.45, 0.06, 0), Color(0.95, 0.75, 0.1), 0.6)


func _ground_at(x: float, z: float) -> float:
	var g := 0.0
	for o in obstacles:
		if o.top <= 0.0 or absf(o.x - x) > 1.0:
			continue
		if z <= o.z and z >= o.z - o.len:
			g = maxf(g, o.top)
		elif o.ramp > 0.0 and z > o.z and z <= o.z + o.ramp:
			g = maxf(g, o.top * (1.0 - (z - o.z) / o.ramp))
	return g


func _stumble() -> void:
	shake = 1.0
	speed = maxf(START_SPEED, speed * 0.85)
	if stumble_t > 0.0:
		_die()
		return
	stumble_t = 4.0
	var tw := create_tween()
	tw.tween_property(body, "rotation:x", 0.5, 0.1)
	tw.tween_property(body, "rotation:x", 0.0, 0.25)


func _make_fish() -> Node3D:
	var custom := _instance("fish.glb")
	if custom:
		return custom
	var f := Node3D.new()
	var body := MeshInstance3D.new()
	var sp := SphereMesh.new()
	sp.radius = 0.3
	sp.height = 0.6
	sp.material = _mat(Color(1.0, 0.68, 0.1), 0.3, 0.3, 0.35)
	body.mesh = sp
	body.scale = Vector3(1.2, 0.75, 0.45)
	f.add_child(body)
	var tail := MeshInstance3D.new()
	var pm := PrismMesh.new()
	pm.size = Vector3(0.45, 0.4, 0.08)
	pm.material = sp.material
	tail.mesh = pm
	tail.rotation_degrees.z = 90
	tail.position.x = 0.45
	f.add_child(tail)
	return f


func _add_fish(x: float, y: float, z: float) -> void:
	var f := _make_fish()
	f.position = Vector3(x, y, z)
	add_child(f)
	fishes.append({"node": f, "x": x, "z": z, "y": y})


func _add_fish_line(x: float, z: float, count: int, y := 0.6) -> void:
	for i in count:
		_add_fish(x, y, z - i * 2.0)


func _add_fish_arc(x: float, z: float) -> void:
	for i in 5:
		var t := float(i) / 4.0
		_add_fish(x, 0.6 + sin(t * PI) * 1.9, z + 4.0 - i * 2.0)


# ---------------------------------------------------------------- loop
func _process(delta: float) -> void:
	for f in fishes:
		f.node.rotate_y(delta * 3.0)
	if backdrop and player:
		backdrop.position = Vector3(player.position.x * 0.3, 0, player.position.z)
	anim_t += delta
	if not running:
		if not dead:
			body.position.y = absf(sin(anim_t * 3.0)) * 0.05
			_update_camera(1.0)
		return
	run_t += delta
	speed = minf(MAX_SPEED, speed + ACCEL * delta)
	var step := speed * delta
	var prev_x := player.position.x
	player.position.z -= step
	distance += step
	stumble_t = maxf(0.0, stumble_t - delta)
	shake = maxf(0.0, shake - delta * 3.0)

	# moving trucks drive towards the player
	for o in obstacles:
		if o.vz > 0.0:
			o.z += o.vz * delta
			o.node.position.z = o.z

	# lanes
	var tx := lane * LANE_W
	player.position.x = lerpf(player.position.x, tx, clampf(delta * 14.0, 0.0, 1.0))
	var vx := (player.position.x - prev_x) / maxf(delta, 0.001)

	if _check_hits(prev_x):
		return

	# vertical: gravity, ramps and truck roofs
	ground_y = _ground_at(player.position.x, player.position.z)
	if grounded and ground_y < py - 0.05:
		grounded = false   # ran off a roof
	if not grounded:
		var g := GRAVITY * (0.55 if absf(vy) < 3.5 else 1.0)   # a little hang time at the top
		vy -= g * delta
		py += vy * delta
		if py <= ground_y and vy <= 0.0:
			py = ground_y
			vy = 0.0
			grounded = true
			land_t = 0.12
			if slide_t <= 0.0:
				_play("Run", 0.12)
	else:
		py = ground_y
	if slide_t > 0.0:
		slide_t -= delta
		if slide_t <= 0.0 and grounded:
			_play("Run", 0.15)
	player.position.y = py

	# body feel: lean into lane changes, squash on landing, procedural run if no animations
	var target_scale := Vector3.ONE
	if slide_t > 0.0 and grounded:
		target_scale = Vector3(1.15, 0.55, 1.15)
	elif land_t > 0.0:
		land_t -= delta
		target_scale = Vector3(1.2, 0.75, 1.2)
	body.scale = body.scale.lerp(target_scale, clampf(delta * 16.0, 0.0, 1.0))
	body.rotation.z = lerpf(body.rotation.z, clampf(-vx * 0.03, -0.4, 0.4), clampf(delta * 12.0, 0.0, 1.0))
	body.rotation.y = lerpf(body.rotation.y, clampf(-vx * 0.02, -0.35, 0.35), clampf(delta * 12.0, 0.0, 1.0))
	if anim == null:
		if grounded and slide_t <= 0.0:
			body.position.y = absf(sin(anim_t * 15.0)) * 0.12
			body.rotation.x = sin(anim_t * 15.0) * 0.08
		elif not grounded:
			body.position.y = 0.0
			body.rotation.x = lerpf(body.rotation.x, -0.35 * clampf(vy / JUMP_V, -1.0, 1.0), clampf(delta * 10.0, 0.0, 1.0))
		else:
			body.position.y = 0.0
			body.rotation.x = lerpf(body.rotation.x, -0.3, clampf(delta * 12.0, 0.0, 1.0))

	_recycle_segments()
	_spawn_rows()
	_collect_and_cleanup()
	_update_camera(clampf(delta * 8.0, 0.0, 1.0))
	lbl_score.text = "%d m" % int(distance)
	lbl_fish.text = "FISH  %d" % fish_count


## Returns true if the run ended.
func _check_hits(prev_x: float) -> bool:
	var px := player.position.x
	var pz := player.position.z
	for o in obstacles:
		if absf(o.x - px) > 1.0:
			continue
		var zmax: float = o.z + 0.3
		var zmin: float = o.z - o.len - 0.3
		if not (pz - 0.3 < zmax and pz + 0.3 > zmin):
			continue
		var hit := false
		match o.kind:
			"low":
				hit = py < 0.85
			"high":
				hit = slide_t <= 0.0 or py > 0.5
			_:
				hit = py < o.top - 0.4
		if not hit:
			continue
		if absf(o.x - prev_x) > 1.0:
			# came in from the side: bounce back to the old lane
			lane = prev_lane
			player.position.x = prev_x
			_stumble()
			return dead
		_die()
		return true
	return false


func _collect_and_cleanup() -> void:
	var px := player.position.x
	var pz := player.position.z
	var keep := []
	for f in fishes:
		var fn: Node3D = f.node
		if absf(f.x - px) < 1.0 and absf(f.z - pz) < 1.0 and absf(f.y - (py + 0.55)) < 1.1:
			fish_count += 1
			fn.queue_free()
		elif f.z > pz + 12.0:
			fn.queue_free()
		else:
			keep.append(f)
	fishes = keep
	var keep_o := []
	for o in obstacles:
		if o.z - o.len > pz + 12.0:
			o.node.queue_free()
		else:
			keep_o.append(o)
	obstacles = keep_o


func _die() -> void:
	running = false
	dead = true
	if anim:
		anim.pause()
	var tw := create_tween()
	shake = 1.2
	tw.tween_property(body, "rotation:x", 1.3, 0.35)
	tw.parallel().tween_property(player, "position:z", player.position.z + 1.2, 0.35)
	var score := int(distance) + fish_count * 10
	if score > best:
		best = score
		_save_best()
	lbl_over.text = "GAME OVER\n\nDistance  %d m\nFish  %d\nScore  %d\nBest  %d" % [int(distance), fish_count, score, best]
	await get_tree().create_timer(0.7).timeout
	over_panel.visible = true


# ---------------------------------------------------------------- UI
func _label(text: String, size: int, parent: Control) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", Color.WHITE)
	l.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.7))
	l.add_theme_constant_override("outline_size", 8)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(l)
	return l


func _vbox(parent: Control, top: float) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	v.offset_top = top
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_theme_constant_override("separation", 18)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	parent.add_child(v)
	return v


func _center_label(text: String, size: int, parent: Control) -> Label:
	var l := _label(text, size, parent)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _setup_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(root)

	var top := HBoxContainer.new()
	top.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	top.offset_left = 30
	top.offset_right = -30
	top.offset_top = 40
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(top)
	lbl_score = _label("0 m", 42, top)
	lbl_score.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl_fish = _label("FISH  0", 42, top)
	lbl_fish.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT

	start_panel = Control.new()
	start_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	start_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(start_panel)
	var sv := _vbox(start_panel, 200)
	_center_label("CAT RUN", 100, sv)
	lbl_best = _center_label("BEST  %d" % best, 38, sv)
	var hb := _vbox(start_panel, 0)
	hb.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	hb.offset_top = -420
	hb.offset_bottom = -120
	_center_label("TAP TO START", 50, hb)
	_center_label("Swipe left / right : lane\nSwipe up : jump\nSwipe down : slide", 32, hb)

	var dim := ColorRect.new()
	dim.color = Color(0.03, 0.05, 0.12, 0.72)
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.visible = false
	root.add_child(dim)
	over_panel = dim
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.add_child(center)
	var ov := VBoxContainer.new()
	ov.alignment = BoxContainer.ALIGNMENT_CENTER
	ov.add_theme_constant_override("separation", 40)
	center.add_child(ov)
	lbl_over = _center_label("", 50, ov)
	var btn := Button.new()
	btn.text = "  PLAY AGAIN  "
	btn.add_theme_font_size_override("font_size", 46)
	btn.custom_minimum_size = Vector2(440, 120)
	btn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	btn.pressed.connect(func(): get_tree().reload_current_scene())
	ov.add_child(btn)


# ---------------------------------------------------------------- save
func _load_best() -> void:
	var cf := ConfigFile.new()
	if cf.load("user://save.cfg") == OK:
		best = int(cf.get_value("game", "best", 0))


func _save_best() -> void:
	var cf := ConfigFile.new()
	cf.set_value("game", "best", best)
	cf.save("user://save.cfg")
