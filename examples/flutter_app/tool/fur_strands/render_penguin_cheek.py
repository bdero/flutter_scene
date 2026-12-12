"""Render the Flutter Scene cheek fixture with Cycles' native hair shader."""
import json
import sys
from pathlib import Path

import bpy
import numpy as np
from mathutils import Vector

HERE = Path(__file__).resolve().parent
output = Path(sys.argv[sys.argv.index('--') + 1]).resolve()
fixture = json.loads((output / 'fixture.json').read_text())

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene


def blender_space(points):
    """Rotate Flutter Scene's Y-up frame into Blender's Z-up frame."""
    xyz = np.asarray(points, dtype=np.float32).reshape(-1, 3)
    return np.column_stack((xyz[:, 0], -xyz[:, 2], xyz[:, 1]))


def material(name, shader_type):
    mat = bpy.data.materials.new(name)
    mat.use_nodes = True
    nodes = mat.node_tree.nodes
    nodes.clear()
    shader = nodes.new(shader_type)
    pigment = nodes.new('ShaderNodeAttribute')
    pigment.attribute_name = 'pigment'
    surface = nodes.new('ShaderNodeOutputMaterial')
    mat.node_tree.links.new(shader.outputs[0], surface.inputs['Surface'])
    mat.node_tree.links.new(pigment.outputs['Color'], shader.inputs[0])
    return mat, shader


base, diffuse = material('Matte coat substrate', 'ShaderNodeBsdfDiffuse')
diffuse.inputs['Roughness'].default_value = .35
for name in ('skin', 'undercoat'):
    data = fixture[name]
    mesh = bpy.data.meshes.new(name)
    indices = np.asarray(data['indices']).reshape(-1, 3)
    mesh.from_pydata(blender_space(data['points']).tolist(), [], indices.tolist())
    mesh.normals_split_custom_set_from_vertices(blender_space(data['normals']))
    mesh.polygons.foreach_set('use_smooth', np.ones(len(mesh.polygons), dtype=bool))
    colors = mesh.color_attributes.new(name='pigment', type='FLOAT_COLOR', domain='POINT')
    colors.data.foreach_set('color', np.asarray(data['colors'], dtype=np.float32))
    mesh.materials.append(base)
    scene.collection.objects.link(bpy.data.objects.new(name, mesh))

data = fixture['curves']
points = blender_space(data['points'])
radii = np.asarray(data['radii'], dtype=np.float32)
pigments = np.asarray(data['pigments'], dtype=np.float32).reshape(-1, 4)
assert len(points) == len(radii) == len(pigments) * 5

groom = bpy.data.hair_curves.new('Pip down')
groom.add_curves([5] * len(pigments))
groom.attributes['position'].data.foreach_set('vector', points.ravel())
width = groom.attributes.new('radius', 'FLOAT', 'POINT')
width.data.foreach_set('value', radii)
colors = groom.attributes.new('pigment', 'FLOAT_COLOR', 'CURVE')
colors.data.foreach_set('color', pigments.ravel())

readback = np.empty(points.size, dtype=np.float32)
groom.attributes['position'].data.foreach_get('vector', readback)
np.testing.assert_array_equal(readback, points.ravel())
readback = np.empty_like(radii)
width.data.foreach_get('value', readback)
np.testing.assert_array_equal(readback, radii)
print(f'Verified {len(pigments):,} curves and {len(points):,} positions and radii', flush=True)

fiber, hair = material('Pip down', 'ShaderNodeBsdfHairPrincipled')
hair.parametrization = 'COLOR'
hair.inputs['Roughness'].default_value = .53
hair.inputs['Radial Roughness'].default_value = .61
groom.materials.append(fiber)
scene.collection.objects.link(bpy.data.objects.new(groom.name, groom))

world = bpy.data.worlds.new('Matched HDR studio')
world.use_nodes = True
texture = world.node_tree.nodes.new('ShaderNodeTexEnvironment')
texture.image = bpy.data.images.load(str(HERE.parent.parent / fixture['studio']))
world.node_tree.links.new(texture.outputs['Color'], world.node_tree.nodes['Background'].inputs['Color'])
scene.world = world

eye, target = map(Vector, blender_space([fixture['eye'], fixture['target']]))
bpy.ops.object.camera_add(location=eye)
camera = bpy.context.object
camera.data.type = 'ORTHO'
camera.data.ortho_scale = fixture['framing']
camera.rotation_euler = (target - eye).to_track_quat('-Z', 'Y').to_euler()
scene.camera = camera

scene.render.engine = 'CYCLES'
scene.cycles.samples = 64
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 8
scene.cycles.diffuse_bounces = 6
scene.cycles.glossy_bounces = 6
scene.cycles.transmission_bounces = 8
scene.render.resolution_x = scene.render.resolution_y = fixture['resolution']
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = 'PNG'
scene.render.image_settings.color_mode = 'RGBA'
scene.render.film_transparent = True
scene.view_settings.view_transform = 'Standard'
scene.view_settings.look = 'None'
scene.render.filepath = str(output / 'cycles.png')
bpy.ops.render.render(write_still=True)
