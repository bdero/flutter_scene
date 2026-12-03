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
/// - [ScenePick2D] finds the 2D content under a point.
/// - [SceneCanvas] runs existing `dart:ui` [Canvas] code on the GPU, and
///   [CanvasRenderer] draws a [DrawList2D] into one.
library;

import 'dart:ui' show Canvas;

export 'package:flutter_scene_3d/canvas.dart';
