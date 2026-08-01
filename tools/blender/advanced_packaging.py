"""Build an advanced-package exploded view in Blender.

From the repository root:
    blender --background --python tools/blender/advanced_packaging.py

Render the complete camera animation:
    blender --background --python tools/blender/advanced_packaging.py -- --render-animation
"""

import argparse
import math
import os
import sys

import bpy
from mathutils import Vector


COLORS = {
    "background": (0.018, 0.018, 0.022, 1.0),
    "floor": (0.035, 0.04, 0.05, 1.0),
    "pcb": (0.015, 0.25, 0.29, 1.0),
    "abf": (0.7, 0.46, 0.12, 1.0),
    "interposer": (0.38, 0.42, 0.48, 1.0),
    "chip": (0.012, 0.016, 0.025, 1.0),
    "hbm": (0.13, 0.16, 0.22, 1.0),
    "copper": (0.95, 0.38, 0.055, 1.0),
    "lid": (0.73, 0.75, 0.76, 1.0),
}


def principled_node(mat):
    return next(
        (node for node in mat.node_tree.nodes if node.bl_idname == "ShaderNodeBsdfPrincipled"),
        None,
    )


def material(name, color, metallic=0.0, roughness=0.45):
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = color
    mat.use_nodes = True
    principled = principled_node(mat)
    if principled is None:
        raise RuntimeError("Blender could not create a Principled BSDF node")
    principled.inputs["Base Color"].default_value = color
    principled.inputs["Metallic"].default_value = metallic
    principled.inputs["Roughness"].default_value = roughness
    return mat


def layer_group(name, exploded_y):
    bpy.ops.object.empty_add(type="PLAIN_AXES", location=(0, 0, 0))
    obj = bpy.context.object
    obj.name = name
    obj.empty_display_size = 0.18
    obj.keyframe_insert(data_path="location", frame=1)
    obj.keyframe_insert(data_path="location", frame=22)
    obj.location.y = exploded_y
    obj.keyframe_insert(data_path="location", frame=64)
    return obj


def parent_to(obj, parent):
    obj.parent = parent
    return obj


def cube(name, size, location, mat, parent=None, bevel=0.05):
    bpy.ops.mesh.primitive_cube_add(location=location)
    obj = bpy.context.object
    obj.name = name
    obj.dimensions = size
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    obj.data.materials.append(mat)
    if bevel:
        modifier = obj.modifiers.new("edge bevel", "BEVEL")
        modifier.width = bevel
        modifier.segments = 3
    if parent:
        parent_to(obj, parent)
    return obj


def cylinder(name, radius, depth, location, mat, parent=None):
    # Blender cylinders are Z-aligned by default. Rotate them to use Y as the stack axis.
    bpy.ops.mesh.primitive_cylinder_add(
        vertices=24,
        radius=radius,
        depth=depth,
        location=location,
        rotation=(math.pi / 2, 0, 0),
    )
    obj = bpy.context.object
    obj.name = name
    obj.data.materials.append(mat)
    if parent:
        parent_to(obj, parent)
    return obj


def trace(name, points, mat, parent=None, bevel=0.026):
    curve = bpy.data.curves.new(name, "CURVE")
    curve.dimensions = "3D"
    curve.bevel_depth = bevel
    curve.bevel_resolution = 3
    spline = curve.splines.new("POLY")
    spline.points.add(len(points) - 1)
    for point, co in zip(spline.points, points):
        point.co = (*co, 1.0)
    obj = bpy.data.objects.new(name, curve)
    bpy.context.collection.objects.link(obj)
    obj.data.materials.append(mat)
    if parent:
        parent_to(obj, parent)
    return obj


def look_at(obj, target):
    obj.rotation_euler = (Vector(target) - obj.location).to_track_quat("-Z", "Y").to_euler()


def animate_camera(camera, frame, position, target):
    camera.location = position
    look_at(camera, target)
    camera.keyframe_insert(data_path="location", frame=frame)
    camera.keyframe_insert(data_path="rotation_euler", frame=frame)


def configure_world(scene):
    world = scene.world
    world.use_nodes = True
    background = next(
        (node for node in world.node_tree.nodes if node.bl_idname == "ShaderNodeBackground"),
        None,
    )
    if background:
        background.inputs["Color"].default_value = COLORS["background"]
        background.inputs["Strength"].default_value = 0.3


def build_scene():
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete(use_global=False)

    scene = bpy.context.scene
    configure_world(scene)
    mats = {
        "floor": material("Studio floor", COLORS["floor"], metallic=0.05, roughness=0.34),
        "pcb": material("PCB teal", COLORS["pcb"], metallic=0.18, roughness=0.31),
        "abf": material("ABF amber", COLORS["abf"], metallic=0.1, roughness=0.34),
        "interposer": material("Silicon interposer", COLORS["interposer"], metallic=0.12, roughness=0.24),
        "chip": material("Chip graphite", COLORS["chip"], metallic=0.65, roughness=0.22),
        "hbm": material("HBM memory", COLORS["hbm"], metallic=0.42, roughness=0.26),
        "copper": material("Copper", COLORS["copper"], metallic=0.88, roughness=0.2),
        "lid": material("Heat spreader", COLORS["lid"], metallic=0.78, roughness=0.18),
    }

    cube("Studio floor", (18, 0.1, 18), (0, -2.05, 0), mats["floor"], bevel=0)

    pcb = layer_group("PCB substrate", -1.35)
    abf = layer_group("ABF build-up film", -0.62)
    interposer = layer_group("Silicon interposer", 0.15)
    compute = layer_group("Chiplets and HBM", 1.05)
    lid = layer_group("Heat spreader", 2.0)

    cube("PCB", (5.4, 0.22, 3.8), (0, 0, 0), mats["pcb"], pcb)
    cube("ABF", (4.7, 0.1, 3.16), (0, 0, 0), mats["abf"], abf)
    cube("Interposer", (3.82, 0.14, 2.58), (0, 0, 0), mats["interposer"], interposer)
    cube("Compute carrier", (3.22, 0.16, 2.22), (0, 0, 0), mats["chip"], compute)
    cube("Thermal interface", (3.05, 0.06, 2.36), (0, 0, 0), mats["copper"], lid, bevel=0.02)
    cube("Heat spreader", (3.58, 0.22, 2.64), (0, 0.12, 0), mats["lid"], lid)

    for x in (-0.74, 0.74):
        cube("Compute chiplet", (1.16, 0.24, 1.5), (x, 0.2, 0), mats["chip"], compute)
    for x in (-1.3, 1.3):
        for z in (-0.58, 0.58):
            cube("HBM stack", (0.42, 0.23, 0.5), (x, 0.2, z), mats["hbm"], compute)

    trace_paths = [
        [(-2.1, 0.13, -1.22), (-0.9, 0.13, -1.22), (-0.3, 0.13, -0.65)],
        [(-1.7, 0.13, 0.95), (-0.3, 0.13, 0.95), (0.5, 0.13, 0.38)],
        [(0.65, 0.13, -1.2), (1.86, 0.13, -1.2), (2.08, 0.13, -0.55)],
        [(0.82, 0.13, 1.02), (1.65, 0.13, 1.02), (2.08, 0.13, 0.58)],
    ]
    for index, points in enumerate(trace_paths):
        trace(f"PCB copper trace {index + 1}", points, mats["copper"], pcb)

    for x in (-1.2, -0.4, 0.4, 1.2):
        cylinder("TSV", 0.09, 0.54, (x, 0.05, -0.92), mats["copper"], interposer)
    for x in (-1.05, -0.7, -0.35, 0, 0.35, 0.7, 1.05):
        for z in (-0.75, -0.45, -0.15, 0.15, 0.45, 0.75):
            cylinder("Micro bump", 0.052, 0.18, (x, 0.13, z), mats["copper"], interposer)

    # Soft studio lighting creates the restrained product-render appearance of the reference.
    bpy.ops.object.light_add(type="AREA", location=(4.5, 6.5, 7.5))
    key = bpy.context.object
    key.name = "Key softbox"
    key.data.energy = 1200
    key.data.shape = "DISK"
    key.data.size = 5.5
    look_at(key, (0, 0.4, 0))
    bpy.ops.object.light_add(type="AREA", location=(-5.5, 2.5, 4.5))
    fill = bpy.context.object
    fill.name = "Fill softbox"
    fill.data.energy = 520
    fill.data.size = 4.5
    look_at(fill, (0, 0.2, 0))
    bpy.ops.object.light_add(type="AREA", location=(0, 3, -6))
    rim = bpy.context.object
    rim.name = "Copper rim light"
    rim.data.energy = 350
    rim.data.color = (1.0, 0.45, 0.16)
    rim.data.size = 3
    look_at(rim, (0, 0.5, 0))

    bpy.ops.object.camera_add()
    camera = bpy.context.object
    camera.data.lens = 50
    camera.data.dof.use_dof = True
    camera.data.dof.focus_object = compute
    camera.data.dof.aperture_fstop = 8
    animate_camera(camera, 1, (9.2, 6.8, 10.8), (0, 0, 0))
    animate_camera(camera, 64, (8.9, 6.2, 10.1), (0, 0.4, 0))
    animate_camera(camera, 120, (4.9, 3.5, 6.3), (0, 0.9, 0))
    scene.camera = camera

    scene.render.engine = "BLENDER_EEVEE"
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 720
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.film_transparent = False
    scene.frame_start = 1
    scene.frame_end = 120
    scene.render.fps = 30
    scene.frame_set(64)
    return scene


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output-dir", default=os.environ.get("TEMP", "."))
    parser.add_argument("--render-animation", action="store_true")
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1 :] if "--" in sys.argv else [])
    output_dir = os.path.abspath(args.output_dir)
    os.makedirs(output_dir, exist_ok=True)

    scene = build_scene()
    bpy.ops.wm.save_as_mainfile(filepath=os.path.join(output_dir, "advanced-packaging.blend"))

    if args.render_animation:
        scene.render.image_settings.file_format = "FFMPEG"
        scene.render.ffmpeg.format = "MPEG4"
        scene.render.ffmpeg.codec = "H264"
        scene.render.filepath = os.path.join(output_dir, "advanced-packaging.mp4")
        bpy.ops.render.render(animation=True)
    else:
        scene.render.image_settings.file_format = "PNG"
        scene.render.filepath = os.path.join(output_dir, "advanced-packaging.png")
        bpy.ops.render.render(write_still=True)

    print(f"Saved Blender scene to {output_dir}")


if __name__ == "__main__":
    main()
