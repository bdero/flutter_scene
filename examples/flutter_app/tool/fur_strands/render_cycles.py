"""Render the imported fixture under the HDR studio used by the Scene example."""
import argparse
import sys
from pathlib import Path

import bpy

HERE = Path(__file__).parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parents[4] / 'packages/scene_groom/tool'))
from convert_alembic import import_groom

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('output', type=Path)
parser.add_argument('--density-study', action='store_true')
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
OUTPUT = args.output.resolve()
OUTPUT.mkdir(parents=True, exist_ok=True)
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
groom = import_groom(HERE / 'silver-down.abc')

material = bpy.data.materials.new('Silver down')
material.use_nodes = True
nodes = material.node_tree.nodes
nodes.clear()
hair = nodes.new('ShaderNodeBsdfHairPrincipled')
hair.inputs['Color'].default_value = (.53, .54, .56, 1)
hair.inputs['Roughness'].default_value = .53
hair.inputs['Radial Roughness'].default_value = .61
hair.inputs['Random Roughness'].default_value = .15
output = nodes.new('ShaderNodeOutputMaterial')
material.node_tree.links.new(hair.outputs['BSDF'], output.inputs['Surface'])
groom.data.materials.append(material)

bpy.ops.mesh.primitive_uv_sphere_add(radius=.9, segments=112, ring_count=80)
base = bpy.context.object
for face in base.data.polygons:
    face.use_smooth = True
matte = bpy.data.materials.new('Neutral substrate')
matte.use_nodes = True
pbr = matte.node_tree.nodes['Principled BSDF']
pbr.inputs['Base Color'].default_value = (.31, .315, .32, 1)
pbr.inputs['Roughness'].default_value = .97
pbr.inputs['Specular IOR Level'].default_value = 0
base.data.materials.append(matte)

world = bpy.data.worlds.new('Matched HDR studio')
world.use_nodes = True
texture = world.node_tree.nodes.new('ShaderNodeTexEnvironment')
texture.image = bpy.data.images.load(str(HERE / '../../assets/fur_strands/studio.exr'))
world.node_tree.links.new(texture.outputs['Color'], world.node_tree.nodes['Background'].inputs['Color'])
scene.world = world

bpy.ops.object.camera_add(location=(1.75, -5.1, .62))
camera = bpy.context.object
camera.data.type = 'ORTHO'
camera.data.ortho_scale = 2.45
camera.rotation_euler = (-camera.location).to_track_quat('-Z', 'Y').to_euler()
scene.camera = camera

scene.render.engine = 'CYCLES'
scene.cycles.samples = 48
scene.cycles.use_denoising = True
scene.cycles.max_bounces = 8
scene.cycles.diffuse_bounces = 6
scene.cycles.glossy_bounces = 6
scene.cycles.transmission_bounces = 8
scene.render.resolution_x = 880
scene.render.resolution_y = 880
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = 'PNG'
scene.render.image_settings.color_mode = 'RGBA'
scene.render.film_transparent = True
scene.view_settings.view_transform = 'Standard'
scene.view_settings.look = 'None'

if args.density_study:
    # Same stable prefix ordering as StrandGeometry.adjustableDensity.
    def key(index):
        return int(f'{index:032b}'[::-1], 2)

    original = groom.data
    order = sorted(range(len(original.curves)), key=key)
    scene.cycles.samples = 32
    scene.render.resolution_x = 540
    scene.render.resolution_y = 540
    for fraction in (1 / 3, 1 / 2, 1):
        count = round(len(order) * fraction)
        if count == len(order):
            groom.data = original
        else:
            density = original.copy()
            density.remove_curves(indices=sorted(order[count:]))
            groom.data = density
        scene.render.filepath = str(OUTPUT / f'cycles-{count}.png')
        bpy.ops.render.render(write_still=True)
else:
    for bare in (False, True):
        groom.hide_render = bare
        scene.cycles.samples = 24 if bare else 48
        scene.render.filepath = str(OUTPUT / ('cycles-bare.png' if bare else 'cycles.png'))
        bpy.ops.render.render(write_still=True)
