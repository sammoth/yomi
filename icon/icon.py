"""Yomi's icon: the underworld, in glitter.

    blender --background --factory-startup --python icon/icon.py -- <file.png>

Builds a dead silver tree on purple hills, all of it covered in metal flakes,
renders that with Cycles, and paints some stars over it. 1024 px and full
bleed: the system rounds the corners.
"""
import math
import os
import random
import sys

import bpy
import numpy as np
from mathutils import Euler, Vector, noise

SIZE = 1024
SAMPLES = 256

# How many flakes fit across the icon.
FLAKES = 300

# Other numbers make other hills and trees.
HILLS = 12
TREE = 17
# Thick, so it shows when the icon is small.
THICKNESS = 3.1
# Degrees, to its best side.
TURN = 20


# MARK: Glitter

def glitter(name, color, spread, metallic, lit):
    """Metal flakes, each with its own tilt and lightness. The share `lit` of
    them shines, for the glare to make small stars of. Without a color, it's
    the mesh's own."""
    material = bpy.data.materials.new(name)
    material.use_nodes = True
    nodes, links = material.node_tree.nodes, material.node_tree.links
    shader = nodes["Principled BSDF"]

    def node(kind, operation=None, *inputs):
        made = nodes.new("ShaderNode" + kind)
        if operation:
            made.operation = operation
        for socket, value in zip(made.inputs, inputs):
            if isinstance(value, bpy.types.NodeSocket):
                links.new(value, socket)
            else:
                socket.default_value = value
        return made

    # As seen on the icon, so they're the same size near and far.
    cells = node("TexVoronoi")
    cells.voronoi_dimensions = "2D"
    cells.inputs["Scale"].default_value = FLAKES
    links.new(node("TexCoord").outputs["Window"], cells.inputs["Vector"])
    # Three random numbers for each flake.
    chance = cells.outputs["Color"]
    one = node("SeparateColor", None, chance)

    tilt = node("VectorMath", "SUBTRACT", chance, (0.5, 0.5, 0.5))
    tilt = node("VectorMath", "MULTIPLY", tilt.outputs[0], (spread * 2,) * 3)
    normal = node("VectorMath", "ADD", node("NewGeometry").outputs["Normal"], tilt.outputs[0])
    links.new(node("VectorMath", "NORMALIZE", normal.outputs[0]).outputs[0], shader.inputs["Normal"])

    if color:
        base = node("RGB").outputs[0]
        base.default_value = (*color, 1)
    else:
        own = node("VertexColor")
        own.layer_name = "Col"
        base = own.outputs["Color"]
    lightness = node("Math", "MULTIPLY_ADD", one.outputs["Blue"], 0.9, 0.45)
    shade = node("VectorMath", "SCALE", base)
    links.new(lightness.outputs[0], shade.inputs["Scale"])
    links.new(shade.outputs[0], shader.inputs["Base Color"])

    shines = node("Math", "GREATER_THAN", one.outputs["Red"], 1 - lit)
    links.new(node("Math", "MULTIPLY", shines.outputs[0], 30).outputs[0], shader.inputs["Emission Strength"])
    shader.inputs["Emission Color"].default_value = (0.90, 0.84, 1.0, 1)
    shader.inputs["Metallic"].default_value = metallic
    shader.inputs["Roughness"].default_value = 0.25

    if not color:
        # That shader's metal is white when seen from the side, as the far
        # hills are. This one keeps its colour.
        metal, glow, both = (node(kind) for kind in ("BsdfAnisotropic", "Emission", "AddShader"))
        metal.inputs["Roughness"].default_value = 0.25
        glow.inputs["Color"].default_value = shader.inputs["Emission Color"].default_value
        links.new(shade.outputs[0], metal.inputs["Color"])
        links.new(shader.inputs["Normal"].links[0].from_socket, metal.inputs["Normal"])
        links.new(shader.inputs["Emission Strength"].links[0].from_socket, glow.inputs["Strength"])
        links.new(metal.outputs[0], both.inputs[0])
        links.new(glow.outputs[0], both.inputs[1])
        links.new(both.outputs[0], nodes["Material Output"].inputs["Surface"])
        nodes.remove(shader)
    return material


# MARK: Terrain

def height(x, y):
    """A knoll in the middle, in front of ridges that rise with the distance."""
    p = Vector((x * 0.17 + HILLS * 13.7, y * 0.17 - HILLS * 7.1, HILLS * 3.3))
    ridges = noise.ridged_multi_fractal(p, 1.0, 2.1, 5, 1.0, 2.0)
    bumps = noise.fractal(p * 3.1, 1.0, 2.0, 4)
    r = math.hypot(x, y)
    away = min(1, max(0, (r - 2.2) / 7)) ** 1.3
    knoll = 1.15 * math.exp(-(r / 2.1) ** 2)
    behind = max(0, y - 3) * 0.10
    return knoll + away * (ridges * 1.15 - 1.5 + behind) + bumps * (0.10 + 0.16 * away)


def purple(x, y, z):
    """By height, going dark with the distance."""
    t = min(1, max(0, (z + 1.6) / 4.2))
    low, high = Vector((0.10, 0.012, 0.38)), Vector((0.50, 0.12, 1.0))
    fade = min(1, max(0, 1 - (y - 4) / 15))
    side = min(1, max(0, 1.35 - abs(x) / 13))
    return (*(low.lerp(high, t) * fade * side), 1)


def terrain():
    """Flat triangles, on a grid that's shaken a little."""
    size, shake = 0.62, 0.28 * 0.62
    columns, rows = range(-24, 25), range(-16, 40)
    rng = random.Random(HILLS)
    verts, faces, at = [], [], {}
    for j in rows:
        for i in columns:
            x, y = i * size + rng.uniform(-shake, shake), j * size + rng.uniform(-shake, shake)
            at[i, j] = len(verts)
            verts.append((x, y, height(x, y)))
    for j in rows[:-1]:
        for i in columns[:-1]:
            a, b, c, d = at[i, j], at[i + 1, j], at[i + 1, j + 1], at[i, j + 1]
            faces += [(a, b, c), (a, c, d)] if (i + j) % 2 else [(a, b, d), (b, c, d)]

    mesh = bpy.data.meshes.new("terrain")
    mesh.from_pydata(verts, [], faces)
    colors = mesh.color_attributes.new("Col", "FLOAT_COLOR", "CORNER")
    for polygon, face in zip(mesh.polygons, faces):
        color = purple(*(sum((Vector(verts[k]) for k in face), Vector()) / 3))
        for i in polygon.loop_indices:
            colors.data[i].color = color

    mesh.materials.append(glitter("ground", None, spread=0.6, metallic=1, lit=0.0015))
    bpy.context.collection.objects.link(bpy.data.objects.new("terrain", mesh))


# MARK: Tree

def tree(base):
    """Dead: crooked, bare, and thin at the ends."""
    rng = random.Random(TREE)
    curve = bpy.data.curves.new("tree", "CURVE")
    curve.dimensions, curve.bevel_depth, curve.bevel_resolution = "3D", 1.0, 6
    curve.use_fill_caps = True

    def branch(start, way, length, radius, depth):
        points, p, way = [(start, radius)], start.copy(), way.normalized()
        steps = 6 if depth == 0 else 5
        for k in range(1, steps + 1):
            jitter = 0.16 if depth == 0 else 0.30
            way = (way + Vector([rng.gauss(0, jitter) for _ in range(3)]) + Vector((0, 0, 0.06))).normalized()
            p = p + way * (length / steps)
            r = max(0.012 * THICKNESS ** 1.5, radius * (1 - (0.45 if depth == 0 else 0.7) * k / steps))
            points.append((p.copy(), r))
            if depth < 3 and k >= (3 if depth == 0 else 2) and (depth == 0 or rng.random() < 0.62):
                side = way.cross(Vector((rng.gauss(0, 0.45), -1, rng.gauss(0, 0.3)))).normalized() * (1 if (k + depth) % 2 else -1)
                branch(p.copy(), way * 0.62 + side * rng.uniform(0.7, 1.15), length * rng.uniform(0.48, 0.72), r * 0.7, depth + 1)
        # To a point.
        points[-1] = (p, points[-1][1] * 0.4)
        line(points)

    def line(points):
        spline = curve.splines.new("BEZIER")
        spline.bezier_points.add(len(points) - 1)
        for point, (at, r) in zip(spline.bezier_points, points):
            point.co, point.radius = at, r
            point.handle_left_type = point.handle_right_type = "AUTO"

    branch(Vector((0, 0, base - 0.25)), Vector((0.06, 0, 1)), 2.7, 0.125 * THICKNESS, 0)
    # Roots.
    for k in range(5):
        a = k * 1.26 + rng.uniform(-0.3, 0.3)
        out = Vector((math.cos(a), math.sin(a), 0)) * THICKNESS ** 0.5
        line([(out * d + Vector((0, 0, base + z)), r * THICKNESS) for d, z, r in ((0, 0.12, 0.10), (0.22, 0.0, 0.06), (0.5, -0.16, 0.02))])

    curve.materials.append(glitter("silver", (1.0, 1.0, 1.0), spread=0.35, metallic=0.4, lit=0.005))
    obj = bpy.data.objects.new("tree", curve)
    obj.rotation_euler.z = math.radians(TURN)
    bpy.context.collection.objects.link(obj)


# MARK: Rendering

def light(name, energy, angle, color, size=0.05):
    data = bpy.data.lights.new(name, "SUN")
    data.energy, data.color, data.angle = energy, color, size
    obj = bpy.data.objects.new(name, data)
    obj.rotation_euler = Euler([math.radians(a) for a in angle])
    bpy.context.collection.objects.link(obj)


def set_up(base):
    scene = bpy.context.scene
    light("moon", 4.0, (58, 0, -62), (0.92, 0.88, 1.0))
    light("rim", 1.6, (-68, 0, 28), (0.75, 0.55, 1.0))
    light("fill", 0.35, (70, 0, 10), (0.8, 0.7, 1.0), 1.5)

    # A little to the left, as the tree leans that way.
    camera = bpy.data.objects.new("camera", bpy.data.cameras.new("camera"))
    scene.collection.objects.link(camera)
    scene.camera, camera.data.lens = camera, 56
    camera.location = Vector((-0.35, -11, 3.1 + base))
    target = Vector((-0.35, 0, 1.42 + base))
    camera.rotation_euler = (target - camera.location).to_track_quat("-Z", "Y").to_euler()

    # Something for the metal to reflect: light above, dark below. The sky
    # itself is black.
    world = bpy.data.worlds.new("sky")
    world.use_nodes = True
    nodes, links = world.node_tree.nodes, world.node_tree.links
    where, up, ramp, path, only = (nodes.new("ShaderNode" + kind) for kind in ("TexCoord", "SeparateXYZ", "ValToRGB", "LightPath", "Math"))
    links.new(where.outputs["Generated"], up.inputs[0])
    links.new(up.outputs["Z"], ramp.inputs[0])
    low, high = ramp.color_ramp.elements
    low.position, low.color = 0.1, (0.02, 0.01, 0.04, 1)
    high.position, high.color = 0.95, (0.95, 0.88, 1.0, 1)
    only.operation = "SUBTRACT"
    only.inputs[0].default_value = 1
    links.new(path.outputs["Is Camera Ray"], only.inputs[1])
    links.new(ramp.outputs[0], nodes["Background"].inputs["Color"])
    links.new(only.outputs[0], nodes["Background"].inputs["Strength"])
    scene.world = world

    scene.render.engine = "CYCLES"
    scene.cycles.device, scene.cycles.samples, scene.cycles.seed = "CPU", SAMPLES, 1
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = 3
    scene.cycles.filter_width = 1.2
    scene.render.resolution_x = scene.render.resolution_y = SIZE
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.view_settings.view_transform = "Standard"

    # Flakes that shine get four thin rays.
    group = bpy.data.node_groups.new("glare", "CompositorNodeTree")
    group.interface.new_socket("Image", in_out="OUTPUT", socket_type="NodeSocketColor")
    picture, glare, out = (group.nodes.new(kind) for kind in ("CompositorNodeRLayers", "CompositorNodeGlare", "NodeGroupOutput"))
    for name, value in {"Type": "Streaks", "Quality": "High", "Threshold": 5, "Streaks": 4, "Streaks Angle": math.radians(45),
                        "Fade": 0.88, "Strength": 0.5}.items():
        glare.inputs[name].default_value = value
    group.links.new(picture.outputs["Image"], glare.inputs["Image"])
    group.links.new(glare.outputs["Image"], out.inputs[0])
    scene.compositing_node_group = group


def render(path):
    bpy.context.scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    image = bpy.data.images.load(path)
    pixels = np.empty(SIZE * SIZE * 4, dtype=np.float32)
    image.pixels.foreach_get(pixels)
    bpy.data.images.remove(image)
    os.remove(path)
    return pixels.reshape(SIZE, SIZE, 4)[::-1, :, :3]


# MARK: Stars

# Across, down, how long the rays are, how many, and the colour. The first
# three are shares of the icon's width.
WHITE, PINK, BLUE, VIOLET = (1, 0.95, 0.9), (1, 0.62, 0.9), (0.65, 0.85, 1), (0.8, 0.6, 1)
STARS = [
    (0.80, 0.15, 0.085, 6, PINK), (0.90, 0.29, 0.050, 4, BLUE), (0.40, 0.09, 0.055, 5, VIOLET), (0.12, 0.13, 0.070, 4, BLUE),
    (0.09, 0.33, 0.045, 6, PINK), (0.78, 0.36, 0.035, 5, WHITE), (0.25, 0.10, 0.030, 4, WHITE),
    (0.16, 0.66, 0.075, 4, WHITE), (0.82, 0.62, 0.090, 6, WHITE), (0.34, 0.85, 0.060, 5, PINK), (0.70, 0.84, 0.065, 4, BLUE),
    (0.90, 0.80, 0.040, 6, VIOLET),
]


def stars():
    """Points of light with thin, tapering rays, to screen over the picture."""
    rng = random.Random(5)
    light = np.zeros((SIZE, SIZE, 3), dtype=np.float32)
    at = (np.arange(SIZE, dtype=np.float32) + 0.5) / SIZE
    for x, y, length, rays, color in STARS:
        dx, dy = at[None, :] - x, at[:, None] - y
        r = np.hypot(dx, dy)
        color = np.array(color, dtype=np.float32)
        light += 3 * np.exp(-(r / (length * 0.035)) ** 2)[..., None]
        light += 0.4 * np.exp(-r / (length * 0.08))[..., None] * color
        first = rng.uniform(0, 2 * math.pi)
        for k in range(rays):
            a = first + 2 * math.pi * (k + rng.uniform(-0.07, 0.07)) / rays
            # Every second one is shorter when there are many.
            reach = length * rng.uniform(0.85, 1.1) * (0.6 if rays >= 6 and k % 2 else 1)
            along, across = dx * math.cos(a) + dy * math.sin(a), dy * math.cos(a) - dx * math.sin(a)
            t = np.clip(along / reach, 0, 1)
            width = length * 0.026 * (1 - t) ** 1.3 + 0.0006
            ray = np.exp(-(across / width) ** 2) * (along > 0) * (1 - t) ** 1.6 / (1 + 4 * t)
            # White in the middle, coloured at the ends.
            light += 3 * ray[..., None] * (1 + (color - 1) * np.clip(t * 5, 0, 1)[..., None])
    return 1 - np.exp(-light)


def edges():
    """How light each point is: less towards the border,
    following the corners as the system rounds them."""
    corner, width, dark = 0.225, 0.15, 0.4
    at = np.abs((np.arange(SIZE) + 0.5) / SIZE - 0.5) - (0.5 - corner)
    x, y = at[None, :], at[:, None]
    inside = corner - np.hypot(np.maximum(x, 0), np.maximum(y, 0)) - np.minimum(np.maximum(x, y), 0)
    return (1 - dark * np.clip(1 - inside / width, 0, 1) ** 2)[..., None]


def save(pixels, path):
    image = bpy.data.images.new("icon", SIZE, SIZE)
    image.pixels.foreach_set(np.dstack([pixels, np.ones((SIZE, SIZE))])[::-1].astype(np.float32).ravel())
    image.filepath_raw, image.file_format = path, "PNG"
    image.save()


if __name__ == "__main__":
    path = os.path.abspath(sys.argv[sys.argv.index("--") + 1])
    bpy.ops.wm.read_factory_settings(use_empty=True)
    base = height(0, 0)
    terrain()
    tree(base)
    set_up(base)
    # This way what's white stays white.
    picture = render(path) ** (1 / edges())
    save(1 - (1 - picture) * (1 - stars()), path)
