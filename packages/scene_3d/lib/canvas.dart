/// Retained and immediate 2D for Flutter Scene.
///
/// - [Node2D] places content on its parent's XY plane, ordered by z index,
///   y-sort and tree order.
/// - [CanvasLayer] groups a subtree into one layer, drawn over the 3D view
///   or standing in the 3D world, viewed through a [Camera2D].
/// - [Sprite2D] draws a texture region or a [SpriteFrame] from a
///   [SpriteAtlas], whole, sliced or tiled, [Text2D] a text layout, and
///   [DrawList2DComponent] an immediate [DrawList2D] of quads, shapes,
///   paths ([CanvasPath]), layers and text.
/// - [Material2D] is a `.fmat` material any 2D draw takes, a sprite, a
///   shape, a path or text.
/// - [ScenePick2D] finds the 2D content under a point.
/// - [CanvasRenderer] renders a [DrawList2D] into an image for the host to
///   draw.
library;

export 'package:scene_3d/src/canvas/canvas_gradient.dart' show CanvasGradient;
export 'package:scene_3d/src/canvas/canvas_path.dart' show CanvasPath;
export 'package:scene_3d/src/canvas/canvas_layer.dart'
    show Camera2D, CanvasBillboard, CanvasDrawable, CanvasLayer, CanvasSpace;
export 'package:scene_3d/src/canvas/canvas_pick.dart'
    show CanvasHit, ScenePick2D;
export 'package:scene_core/src/base/geometry.dart'
    show Rect2D, Rgba, SamplingQuality, Size2D;
export 'package:scene_3d/src/canvas/canvas_types.dart'
    show
        BlendMode2D,
        EdgeInsets2D,
        PathFillType2D,
        RRect2D,
        StrokeCap2D,
        StrokeJoin2D,
        TileMode2D;
export 'package:scene_3d/src/canvas/canvas_renderer.dart' show CanvasRenderer;
export 'package:scene_3d/src/canvas/debug_draw_2d.dart' show DebugDraw2D;
export 'package:scene_3d/src/canvas/material_2d.dart' show Material2D;
export 'package:scene_3d/src/fmat/material_registry.dart'
    show loadFmatMaterial2D;
export 'package:scene_core/src/fmat/fmat_definition.dart'
    show FmatDefinition, FmatFeature, FmatSource;
export 'package:scene_3d/src/material/material_parameters.dart'
    show MaterialParameters;
export 'package:scene_3d/src/canvas/draw_list_2d.dart'
    show DrawList2D, TextLane;
export 'package:scene_3d/src/canvas/draw_list_2d_component.dart'
    show DrawList2DComponent, Text2D;
export 'package:scene_3d/src/canvas/node_2d.dart' show Node2D;
export 'package:scene_3d/src/canvas/quad_records.dart' show CanvasFilter;
export 'package:scene_3d/src/canvas/sprite_2d.dart'
    show AlphaMask, Sprite2D, SpriteDrawMode, SpriteFrame;
export 'package:scene_3d/src/canvas/sprite_atlas.dart' show SpriteAtlas;
