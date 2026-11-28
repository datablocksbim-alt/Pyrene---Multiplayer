"""Run with Blender --background --python tools/build_city_terrain.py."""
import bpy
import math
from pathlib import Path

root = Path(__file__).resolve().parents[1]
output = root / 'assets' / 'terrain'
output.mkdir(parents=True, exist_ok=True)
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete(use_global=False)
vertices = []
faces = []
for y in range(97):
    for x in range(97):
        px, py = x - 48, y - 48
        edge = max(0.0, (max(abs(px), abs(py)) - 32) / 16)
        height = edge * (0.35 + 0.3 * math.sin(px * 0.22) * math.cos(py * 0.19))
        vertices.append((px, py, height - 0.02))
for y in range(96):
    for x in range(96):
        i = y * 97 + x
        faces.append((i, i + 1, i + 98, i + 97))
mesh = bpy.data.meshes.new('CityTerrain')
mesh.from_pydata(vertices, [], faces)
mesh.update()
terrain = bpy.data.objects.new('CityTerrain', mesh)
bpy.context.collection.objects.link(terrain)
material = bpy.data.materials.new('Weathered soil')
material.diffuse_color = (0.28, 0.25, 0.17, 1)
material.use_nodes = True
shader = material.node_tree.nodes.get('Principled BSDF')
shader.inputs['Base Color'].default_value = material.diffuse_color
shader.inputs['Roughness'].default_value = 0.95
terrain.data.materials.append(material)
bpy.context.scene.unit_settings.system = 'METRIC'
bpy.ops.wm.save_as_mainfile(filepath=str(output / 'city_terrain.blend'))
bpy.ops.export_scene.gltf(filepath=str(output / 'city_terrain.glb'), export_format='GLB')
