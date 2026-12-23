"""Yomi's icon: the underworld, as a demo from around 2000 would have shown it.

    blender --background --factory-startup --python icon/icon.py -- <file.png>

Builds a dead silver tree on purple hills, renders it with Cycles, draws that
in big pixels from a small palette with ordered dithering, and shows it as on
an old screen. 1024 px and full bleed: the system rounds the corners.

Everything is coarse, to still be there when the icon is the size it has in
the Dock: 1/64 of the width is 2 pixels then.
"""
import math
import os
import random
import sys

import bpy
import numpy as np
from mathutils import Euler, Vector, noise

SIZE = 1024
PIXELS = 48

# Dark to light. Before the screen, pixels only ever have one of these colours.
PURPLES = ["000000", "2a0b52", "6a1fc4", "c468ff"]
SILVERS = ["6d7390", "c3c8da", "ffffff"]
DITHER = 0.7

# Other numbers make other hills and trees.
HILLS = 12
TREE = 17
# Thick, so it shows when the icon is small.
THICKNESS = 2.7
# Degrees, to its best side.
TURN = 20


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
    low, high = Vector((0.10, 0.016, 0.34)), Vector((0.62, 0.20, 1.0))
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

    material = bpy.data.materials.new("ground")
    material.use_nodes = True
    nodes, links = material.node_tree.nodes, material.node_tree.links
    nodes.clear()
    color, shader, out = (nodes.new("ShaderNode" + kind) for kind in ("VertexColor", "BsdfDiffuse", "OutputMaterial"))
    color.layer_name = "Col"
    links.new(color.outputs["Color"], shader.inputs["Color"])
    links.new(shader.outputs[0], out.inputs["Surface"])
    mesh.materials.append(material)
    bpy.context.collection.objects.link(bpy.data.objects.new("terrain", mesh))


# MARK: Tree

def tree(base):
    """Dead: crooked, bare, and thin at the ends. Returns its material."""
    rng = random.Random(TREE)
    curve = bpy.data.curves.new("tree", "CURVE")
    curve.dimensions, curve.bevel_depth, curve.bevel_resolution = "3D", 1.0, 2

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
        line(points)

    def line(points):
        spline = curve.splines.new("POLY")
        spline.points.add(len(points) - 1)
        for point, (at, r) in zip(spline.points, points):
            point.co, point.radius = (*at, 1), r

    branch(Vector((0, 0, base - 0.25)), Vector((0.06, 0, 1)), 2.7, 0.125 * THICKNESS, 0)
    # Roots.
    for k in range(5):
        a = k * 1.26 + rng.uniform(-0.3, 0.3)
        out = Vector((math.cos(a), math.sin(a), 0)) * THICKNESS ** 0.5
        line([(out * d + Vector((0, 0, base + z)), r * THICKNESS) for d, z, r in ((0, 0.12, 0.10), (0.22, 0.0, 0.06), (0.5, -0.16, 0.02))])

    silver = bpy.data.materials.new("silver")
    silver.use_nodes = True
    shader = silver.node_tree.nodes["Principled BSDF"]
    shader.inputs["Base Color"].default_value = (0.80, 0.82, 0.88, 1)
    shader.inputs["Metallic"].default_value = 0.35
    shader.inputs["Roughness"].default_value = 0.4
    curve.materials.append(silver)
    obj = bpy.data.objects.new("tree", curve)
    obj.rotation_euler.z = math.radians(TURN)
    bpy.context.collection.objects.link(obj)
    return silver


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

    world = bpy.data.worlds.new("black")
    world.use_nodes = True
    world.node_tree.nodes["Background"].inputs["Strength"].default_value = 0
    scene.world = world

    scene.render.engine = "CYCLES"
    scene.cycles.device, scene.cycles.samples, scene.cycles.seed = "CPU", 96, 1
    scene.cycles.use_denoising = False
    scene.cycles.max_bounces = 3
    scene.cycles.filter_width = 0.8
    scene.render.resolution_x = scene.render.resolution_y = PIXELS
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.view_settings.view_transform = "Standard"


def render(path):
    bpy.context.scene.render.filepath = path
    bpy.ops.render.render(write_still=True)
    image = bpy.data.images.load(path)
    pixels = np.empty(PIXELS * PIXELS * 4, dtype=np.float32)
    image.pixels.foreach_get(pixels)
    bpy.data.images.remove(image)
    os.remove(path)
    return pixels.reshape(PIXELS, PIXELS, 4)[::-1, :, :3]


def render_only(material, path):
    """How much of each pixel has that material."""
    for other in bpy.data.materials:
        nodes = other.node_tree.nodes
        nodes.clear()
        glow, out = nodes.new("ShaderNodeEmission"), nodes.new("ShaderNodeOutputMaterial")
        glow.inputs["Color"].default_value = (1, 1, 1, 1) if other == material else (0, 0, 0, 1)
        other.node_tree.links.new(glow.outputs[0], out.inputs["Surface"])
    return render(path)[..., 0]


# MARK: Pixels and screen

BAYER = np.array([[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]) / 16 + 1 / 32


def pixelated(picture, mask):
    """Each pixel takes a shade by its lightness, dithered between two."""
    threshold = (np.tile(BAYER, (PIXELS // 4 + 1, PIXELS // 4 + 1))[:PIXELS, :PIXELS] - 0.5) * DITHER + 0.5
    light = (picture @ np.array([0.30, 0.40, 0.30], dtype=np.float32)) ** 1.35

    def shade(values, names):
        ramp = np.array([[int(name[i:i + 2], 16) / 255 for i in (0, 2, 4)] for name in names], dtype=np.float32)
        steps = np.floor(np.clip(values, 0, 1) * (len(ramp) - 1) + threshold).astype(int)
        return ramp[np.clip(steps, 0, len(ramp) - 1)]

    # What's thin still gets whole pixels.
    return np.where((mask > 0.30)[..., None], shade(light * 1.25, SILVERS), shade(light * 1.8, PURPLES))


def blurred(picture, radius):
    """By about a Gaussian."""
    n = picture.shape[0]
    f = np.fft.fftfreq(n)[:, None] ** 2 + np.fft.rfftfreq(n)[None, :] ** 2
    kernel = np.exp(-2 * (math.pi * radius) ** 2 * f)[..., None]
    return np.fft.irfft2(np.fft.rfft2(picture, axes=(0, 1)) * kernel, s=(n, n), axes=(0, 1)).astype(np.float32)


def edges():
    """How light each point is: less towards the border, as on a curved screen.
    Follows the corners as the system rounds them."""
    corner, width, dark = 0.225, 0.17, 0.5
    at = np.abs((np.arange(SIZE) + 0.5) / SIZE - 0.5) - (0.5 - corner)
    x, y = at[None, :], at[:, None]
    inside = corner - np.hypot(np.maximum(x, 0), np.maximum(y, 0)) - np.minimum(np.maximum(x, y), 0)
    return (1 - dark * np.clip(1 - inside / width, 0, 1) ** 2)[..., None]


def screen(picture):
    """Red and blue are half a pixel apart, every second row has a dark line,
    what's bright glows, and it's a little darker at the borders."""
    at, d = np.arange(SIZE), round(SIZE / PIXELS / 2)
    out = np.dstack([picture[:, np.clip(at + by, 0, SIZE - 1), i] for i, by in enumerate((d, 0, -d))])

    dark = 0.45
    wave = 0.5 - 0.5 * np.cos((at + 0.5) / SIZE * PIXELS / 2 * 2 * math.pi)
    out = out * (1 - dark + dark * np.clip(wave * 1.7, 0, 1))[:, None, None] * (1 + dark * 0.35)

    bright = np.clip(out, 0, 1) ** 1.3
    out = out + 0.45 * (0.6 * blurred(bright, SIZE * 0.012) + 0.55 * blurred(bright, SIZE * 0.04))
    # What's too bright keeps its colour.
    return np.clip(out / np.maximum(out.max(axis=2, keepdims=True), 1), 0, 1) * edges()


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
    silver = tree(base)
    set_up(base)
    picture = render(path)
    small = pixelated(picture, render_only(silver, path))
    each = np.arange(SIZE) * PIXELS // SIZE
    save(screen(small[each][:, each]), path)
