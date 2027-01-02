/// The stylized built-in materials, which are cel shading with its outline,
/// material capture, and the normal and depth debug looks.
library;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/generated_assets/material_features.dart';
import 'package:scene_3d/src/material/fmat_material.dart';
import 'package:scene_3d/src/material/parallax_shaders.dart'
    show materialFeatureCompiledOut;
import 'package:scene_3d/src/shader_variants/engine_sources.dart';

bool _warnedNotBuilt = false;

// Says once why a stylized material draws nothing in a build without them.
void _warnIfNotBuilt() {
  if (_warnedNotBuilt ||
      !materialFeatureCompiledOut(MaterialFeature.stylized)) {
    return;
  }
  _warnedNotBuilt = true;
  debugPrint(
    'flutter_scene: this build left the stylized materials out '
    '(material_features: stylized: false), so they draw nothing.',
  );
}

final gpu.SamplerOptions _clampLinear = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// A cel shaded surface, lit by the scene's lights in flat tones.
///
/// Each light's diffuse term is cut into [bandCount] tones, or looked up in
/// [rampTexture] when one is set, so the terminator and every shadow edge
/// land on a hard line. A stepped highlight ([specularColor]) and a rim light
/// ([rimStrength]) sit on top. Light color, falloff and shadows come from the
/// scene, so the material moves with the lighting around it.
///
/// Pair it with a [ToonOutlineMaterial] on the same geometry for an ink line.
///
/// ```dart
/// final toon = ToonMaterial(baseColor: const Rgba(0.9, 0.3, 0.2))
///   ..bandCount = 3
///   ..rimStrength = 0.6;
/// node.addComponent(MeshComponent(Mesh(geometry, toon)));
/// ```
///
/// The shaders load on first use, and the material draws nothing until they
/// arrive. `await material.whenLoaded` waits for them.
/// {@category Materials}
class ToonMaterial extends FmatMaterial {
  /// Creates a cel shaded material. Every value can be reassigned later.
  ToonMaterial({
    Rgba baseColor = Rgba.white,
    gpu.Texture? baseColorTexture,
    gpu.Texture? rampTexture,
    int bandCount = 3,
    double bandSoftness = 0.02,
    Rgba specularColor = Rgba.black,
    double specularSize = 0.15,
    Rgba rimColor = Rgba.white,
    double rimStrength = 0.0,
    double rimWidth = 0.3,
    double ambientStrength = 1.0,
    double reflectionStrength = 0.0,
  }) : _baseColor = baseColor,
       _baseColorTexture = baseColorTexture,
       _rampTexture = rampTexture,
       _bandCount = bandCount,
       _bandSoftness = bandSoftness,
       _specularColor = specularColor,
       _specularSize = specularSize,
       _rimColor = rimColor,
       _rimStrength = rimStrength,
       _rimWidth = rimWidth,
       _ambientStrength = ambientStrength,
       _reflectionStrength = reflectionStrength,
       super(_definition) {
    _warnIfNotBuilt();
    parameters
      ..setColor('base_color', baseColor)
      ..setFloat('band_count', bandCount.toDouble())
      ..setFloat('band_softness', bandSoftness)
      ..setColor('specular_color', specularColor)
      ..setFloat('specular_size', specularSize)
      ..setColor('rim_color', rimColor)
      ..setFloat('rim_strength', rimStrength)
      ..setFloat('rim_width', rimWidth)
      ..setFloat('ambient_strength', ambientStrength)
      ..setFloat('reflection_strength', reflectionStrength)
      ..setFloat('ramp_mix', rampTexture == null ? 0.0 : 1.0);
    if (baseColorTexture != null) {
      parameters.setTexture('base_color_texture', baseColorTexture);
    }
    if (rampTexture != null) {
      parameters.setTexture('ramp_texture', rampTexture, sampler: _clampLinear);
    }
  }

  static final FmatDefinition<FmatFeature> _definition = FmatMaterial.define(
    const FmatSource<FmatFeature>(toonSourcePath),
  );

  Rgba _baseColor;
  gpu.Texture? _baseColorTexture;
  gpu.Texture? _rampTexture;
  int _bandCount;
  double _bandSoftness;
  Rgba _specularColor;
  double _specularSize;
  Rgba _rimColor;
  double _rimStrength;
  double _rimWidth;
  double _ambientStrength;
  double _reflectionStrength;

  /// The surface color, multiplied by [baseColorTexture] and the vertex
  /// color.
  Rgba get baseColor => _baseColor;
  set baseColor(Rgba value) {
    _baseColor = value;
    parameters.setColor('base_color', value);
  }

  /// An sRGB color texture multiplied into [baseColor], or null for none.
  gpu.Texture? get baseColorTexture => _baseColorTexture;
  set baseColorTexture(gpu.Texture? value) {
    _baseColorTexture = value;
    if (value == null) {
      parameters.clearTexture('base_color_texture');
    } else {
      parameters.setTexture('base_color_texture', value);
    }
  }

  /// A horizontal sRGB gradient giving the tone for each diffuse term, unlit
  /// at its left edge and facing the light at its right. Replaces the bands
  /// of [bandCount] when set, and can tint the shadows as well as cut them.
  gpu.Texture? get rampTexture => _rampTexture;
  set rampTexture(gpu.Texture? value) {
    _rampTexture = value;
    parameters.setFloat('ramp_mix', value == null ? 0.0 : 1.0);
    if (value == null) {
      parameters.clearTexture('ramp_texture');
    } else {
      parameters.setTexture('ramp_texture', value, sampler: _clampLinear);
    }
  }

  /// How many flat tones each light is cut into, 2 to 8. Two gives one lit
  /// and one shadow tone.
  int get bandCount => _bandCount;
  set bandCount(int value) {
    _bandCount = value;
    parameters.setFloat('band_count', value.toDouble());
  }

  /// The width of the blend between two tones, as a fraction of the whole
  /// diffuse range. 0 is a hard line.
  double get bandSoftness => _bandSoftness;
  set bandSoftness(double value) {
    _bandSoftness = value;
    parameters.setFloat('band_softness', value);
  }

  /// The color of the stepped highlight. Black, the default, draws none.
  Rgba get specularColor => _specularColor;
  set specularColor(Rgba value) {
    _specularColor = value;
    parameters.setColor('specular_color', value);
  }

  /// The size of the highlight, 0 to 1.
  double get specularSize => _specularSize;
  set specularSize(double value) {
    _specularSize = value;
    parameters.setFloat('specular_size', value);
  }

  /// The color of the rim light at grazing view angles.
  Rgba get rimColor => _rimColor;
  set rimColor(Rgba value) {
    _rimColor = value;
    parameters.setColor('rim_color', value);
  }

  /// The brightness of the rim light. 0, the default, draws none.
  double get rimStrength => _rimStrength;
  set rimStrength(double value) {
    _rimStrength = value;
    parameters.setFloat('rim_strength', value);
  }

  /// How far the rim light reaches in from the silhouette, 0 to 1.
  double get rimWidth => _rimWidth;
  set rimWidth(double value) {
    _rimWidth = value;
    parameters.setFloat('rim_width', value);
  }

  /// Scales the environment's diffuse light, which fills the shadow tones.
  double get ambientStrength => _ambientStrength;
  set ambientStrength(double value) {
    _ambientStrength = value;
    parameters.setFloat('ambient_strength', value);
  }

  /// Scales the environment's reflection. 0, the default, keeps the surface
  /// flat.
  double get reflectionStrength => _reflectionStrength;
  set reflectionStrength(double value) {
    _reflectionStrength = value;
    parameters.setFloat('reflection_strength', value);
  }
}

/// An ink outline around the silhouette of the geometry it is drawn on.
///
/// Add it as a second mesh primitive over the same geometry as the surface
/// it outlines. It pushes each vertex out along its normal and draws only
/// the faces pointing away from the camera, so the geometry needs smooth
/// normals to keep the line unbroken at hard edges.
///
/// ```dart
/// node.addComponent(
///   MeshComponent(
///     Mesh.primitives(
///       primitives: [
///         MeshPrimitive(geometry, ToonMaterial()),
///         MeshPrimitive(geometry, ToonOutlineMaterial(width: 0.005)),
///       ],
///     ),
///   ),
/// );
/// ```
///
/// The outline casts no shadow and stays out of the depth the screen-space
/// effects read.
/// {@category Materials}
class ToonOutlineMaterial extends FmatMaterial {
  /// Creates an outline. Every value can be reassigned later.
  ToonOutlineMaterial({
    Rgba color = Rgba.black,
    double width = 0.004,
    bool screenSpace = true,
  }) : _color = color,
       _width = width,
       _screenSpace = screenSpace,
       super(_definition) {
    _warnIfNotBuilt();
    parameters
      ..setColor('color', color)
      ..setFloat('width', width)
      ..setFloat('screen_space', screenSpace ? 1.0 : 0.0);
  }

  static final FmatDefinition<FmatFeature> _definition = FmatMaterial.define(
    const FmatSource<FmatFeature>(toonOutlineSourcePath),
  );

  Rgba _color;
  double _width;
  bool _screenSpace;

  /// The line color.
  Rgba get color => _color;
  set color(Rgba value) {
    _color = value;
    parameters.setColor('color', value);
  }

  /// The line width. With [screenSpace] it is a fraction of the distance to
  /// the camera, which holds the line at one width on screen. Without, it is
  /// a length in world units.
  double get width => _width;
  set width(double value) {
    _width = value;
    parameters.setFloat('width', value);
  }

  /// Whether [width] scales with the distance to the camera.
  bool get screenSpace => _screenSpace;
  set screenSpace(bool value) {
    _screenSpace = value;
    parameters.setFloat('screen_space', value ? 1.0 : 0.0);
  }

  @override
  bool get depthPrepassParticipates => false;

  @override
  bool get supportsShadowCasting => false;
}

/// A surface whose whole look comes from one image of a lit sphere.
///
/// [texture] is a material capture, a picture of a sphere under the lighting
/// and finish to reproduce. Each fragment looks its color up by the direction
/// its normal faces as the viewer sees it, so the result is lit and shaded
/// with no light in the scene and no lighting cost.
///
/// ```dart
/// final clay = MatcapMaterial(texture: await gpuTextureFromAsset('clay.png'));
/// ```
///
/// The capture stays upright against [up]. A camera that looks straight along
/// it, a top-down view say, should set [up] to the camera's own up direction.
/// {@category Materials}
// TODO(matcap-camera-basis): read the camera's axes from the engine in place
// of `up` once an unlit material can ask for them without a scene input.
class MatcapMaterial extends FmatMaterial {
  /// Creates a material capture surface. Every value can be reassigned
  /// later.
  MatcapMaterial({
    gpu.Texture? texture,
    Rgba tint = Rgba.white,
    double intensity = 1.0,
    Vector3? up,
  }) : _texture = texture,
       _tint = tint,
       _intensity = intensity,
       _up = up ?? Vector3(0, 1, 0),
       super(_definition) {
    _warnIfNotBuilt();
    parameters
      ..setColor('tint', tint)
      ..setFloat('intensity', intensity)
      ..setVec3('up', _up);
    if (texture != null) {
      parameters.setTexture('matcap_texture', texture, sampler: _clampLinear);
    }
  }

  static final FmatDefinition<FmatFeature> _definition = FmatMaterial.define(
    const FmatSource<FmatFeature>(matcapSourcePath),
  );

  gpu.Texture? _texture;
  Rgba _tint;
  double _intensity;
  Vector3 _up;

  /// The sRGB image of a lit sphere, or null for plain white.
  gpu.Texture? get texture => _texture;
  set texture(gpu.Texture? value) {
    _texture = value;
    if (value == null) {
      parameters.clearTexture('matcap_texture');
    } else {
      parameters.setTexture('matcap_texture', value, sampler: _clampLinear);
    }
  }

  /// A color multiplied into the capture.
  Rgba get tint => _tint;
  set tint(Rgba value) {
    _tint = value;
    parameters.setColor('tint', value);
  }

  /// Scales the capture's brightness.
  double get intensity => _intensity;
  set intensity(double value) {
    _intensity = value;
    parameters.setFloat('intensity', value);
  }

  /// The world direction the top of the capture points along.
  Vector3 get up => _up;
  set up(Vector3 value) {
    _up = value;
    parameters.setVec3('up', value);
  }
}

/// Shows the world-space surface normal as a color, for checking geometry.
///
/// Each axis maps from -1..1 to 0..1, so a normal along +X is red, +Y green
/// and +Z blue. The color goes through the scene's exposure and tone mapping
/// like any other, so read exact values with `ToneMappingMode.linear`.
/// {@category Materials}
class NormalDebugMaterial extends FmatMaterial {
  /// Creates a normal debug material.
  NormalDebugMaterial() : super(_definition) {
    _warnIfNotBuilt();
  }

  static final FmatDefinition<FmatFeature> _definition = FmatMaterial.define(
    const FmatSource<FmatFeature>(normalDebugSourcePath),
  );
}

/// Shows the distance from the camera as a gradient, [nearColor] at
/// [near] and [farColor] at [far].
/// {@category Materials}
class DepthDebugMaterial extends FmatMaterial {
  /// Creates a depth debug material. Every value can be reassigned later.
  DepthDebugMaterial({
    double near = 0.1,
    double far = 20.0,
    Rgba nearColor = Rgba.white,
    Rgba farColor = Rgba.black,
  }) : _near = near,
       _far = far,
       _nearColor = nearColor,
       _farColor = farColor,
       super(_definition) {
    _warnIfNotBuilt();
    parameters
      ..setFloat('near_distance', near)
      ..setFloat('far_distance', far)
      ..setColor('near_color', nearColor)
      ..setColor('far_color', farColor);
  }

  static final FmatDefinition<FmatFeature> _definition = FmatMaterial.define(
    const FmatSource<FmatFeature>(depthDebugSourcePath),
  );

  double _near;
  double _far;
  Rgba _nearColor;
  Rgba _farColor;

  /// The distance from the camera, in world units, drawn as [nearColor].
  double get near => _near;
  set near(double value) {
    _near = value;
    parameters.setFloat('near_distance', value);
  }

  /// The distance from the camera, in world units, drawn as [farColor].
  double get far => _far;
  set far(double value) {
    _far = value;
    parameters.setFloat('far_distance', value);
  }

  /// The color at [near] and closer.
  Rgba get nearColor => _nearColor;
  set nearColor(Rgba value) {
    _nearColor = value;
    parameters.setColor('near_color', value);
  }

  /// The color at [far] and beyond.
  Rgba get farColor => _farColor;
  set farColor(Rgba value) {
    _farColor = value;
    parameters.setColor('far_color', value);
  }
}
