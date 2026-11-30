# Blender headless: decimate raw models, render 4 preview views, export light .glb
import bpy, sys, os, math, mathutils
argv = sys.argv[sys.argv.index("--") + 1:]
src, out_glb, out_png_prefix, target = argv[0], argv[1], argv[2], int(argv[3])
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
objs = [o for o in bpy.context.scene.objects if o.type == "MESH"]
tris = sum(len(o.data.polygons) for o in objs)
for o in objs:
    bpy.context.view_layer.objects.active = o
    m = o.modifiers.new("dec", "DECIMATE")
    m.ratio = min(1.0, target / max(1, tris))
    bpy.ops.object.modifier_apply(modifier="dec")
after = sum(len(o.data.polygons) for o in objs)
# bounds
mn = mathutils.Vector((1e9,)*3); mx = mathutils.Vector((-1e9,)*3)
for o in objs:
    for c in o.bound_box:
        w = o.matrix_world @ mathutils.Vector(c)
        mn = mathutils.Vector(map(min, mn, w)); mx = mathutils.Vector(map(max, mx, w))
ctr = (mn + mx) / 2; size = (mx - mn).length
print("DECIMATED", os.path.basename(src), tris, "->", after, "bounds", tuple(round(v,3) for v in mn), tuple(round(v,3) for v in mx))
# export (jpeg textures, smaller)
bpy.ops.export_scene.gltf(filepath=out_glb, export_format="GLB", export_image_format="JPEG", export_jpeg_quality=85, use_selection=False)
# render previews with workbench, texture colours
sc = bpy.context.scene
sc.render.engine = "BLENDER_WORKBENCH"
sc.display.shading.color_type = "TEXTURE"
sc.display.shading.light = "STUDIO"
sc.render.resolution_x = 420; sc.render.resolution_y = 420
sc.render.film_transparent = False
world = bpy.data.worlds.new("w"); sc.world = world; world.color = (0.2, 0.22, 0.28)
cam_data = bpy.data.cameras.new("cam"); cam = bpy.data.objects.new("cam", cam_data); sc.collection.objects.link(cam); sc.camera = cam
cam_data.type = "ORTHO"; cam_data.ortho_scale = size * 1.05
# glTF axes -> Blender: glTF +X = B +X, glTF +Y = B +Z, glTF +Z = B -Y
views = {"gltf_+Z": (0, -1, 0.35), "gltf_-Z": (0, 1, 0.35), "gltf_+X": (1, 0, 0.35), "gltf_-X": (-1, 0, 0.35)}
for name, d in views.items():
    dv = mathutils.Vector(d).normalized()
    cam.location = ctr + dv * size * 2
    cam.rotation_euler = (ctr - cam.location).to_track_quat("-Z", "Y").to_euler()
    sc.render.filepath = f"{out_png_prefix}_{name}.png"
    bpy.ops.render.render(write_still=True)
