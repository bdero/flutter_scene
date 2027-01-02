import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/external_render_target.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render_texture.dart';
import 'package:scene3d/src/scene.dart' show AntiAliasingMode, Scene;
import 'package:scene3d/src/skybox.dart';
import 'package:vector_math/vector_math.dart' show Frustum, Plane, Vector4;

/// One view of a `Scene`: a [camera] plus where and how its image is drawn.
///
/// A scene can be rendered as a list of views (split-screen, picture-in-
/// picture, and more). Each view binds a camera to a [target] (an offscreen
/// [RenderTexture], or null for the screen), a [viewport] sub-rectangle of
/// the target, a [layerMask] selecting which nodes it sees, an [order]
/// controlling how overlapping views composite, and an optional
/// [antiAliasingMode] override.
/// {@category Rendering}
class RenderView {
  /// Creates a render view for [camera].
  RenderView({
    required this.camera,
    this.target,
    this.viewport,
    this.layerMask = kRenderLayerAll,
    this.order = 0,
    this.antiAliasingMode,
    this.renderScale,
    this.filterQuality,
    this.skybox,
    this.clearColor,
    this.includeSkybox = true,
    this.reversedDepth,
    this.fitNearPlane,
    this.cullingPlanes = const [],
    this.cullingFrustum,
    this.externalTarget,
  }) : assert(
         renderScale == null || (renderScale.isFinite && renderScale > 0.0),
         'renderScale must be a positive, finite number.',
       );

  /// The camera whose view and projection this view renders.
  Camera camera;

  /// The offscreen texture this view renders into, or null to render to
  /// the screen.
  ///
  /// A view with a target renders whenever the owning scene renders,
  /// subject to the target's `RenderTexture.update` policy. Add such views
  /// to `Scene.views` so they render without being passed to every
  /// `Scene.renderViews` call.
  RenderTexture? target;

  /// The sub-rectangle of the render target this view draws into, in
  /// normalized coordinates (`0..1`, with a top-left origin). `null` fills
  /// the whole target.
  ///
  /// Honored on the screen and on an [externalTarget] (two eyes side by side
  /// in one swapchain image). Ignored when [target] is set; a view renders
  /// the full extent of its render texture.
  // TODO(rendertarget): support viewport sub-rects on texture targets
  // (requires compositing multiple views into one texture).
  Rect2D? viewport;

  /// A caller-owned color target this view renders into through
  /// `Scene.renderViewsToTargets`, or null for a view drawn to the screen or
  /// to [target].
  ///
  /// [viewport] selects the region of it this view fills; [renderScale]
  /// still applies on top of the region's pixel size, and [filterQuality]
  /// chooses how a region smaller than the view's render size is resampled.
  ExternalRenderTarget? externalTarget;

  /// What this view's frame-to-frame state (anti-aliasing and denoiser
  /// history, the previous camera, adapted exposure) is kept under.
  ///
  /// Null keeps it by the view's place among the views drawn, which two
  /// renders of the same scene would share. A view that draws beside the
  /// scene's own, as a capture does, sets an object of its own here and
  /// hands it to [Scene.discardViewHistory] when it is done.
  @internal
  Object? historyScope;

  /// A bitmask selecting which `Node` layers this view renders. A node is
  /// drawn only when `node.layers & layerMask != 0`. Defaults to
  /// [kRenderLayerAll] (every layer).
  int layerMask;

  /// The compositing order among views sharing a target: a lower [order]
  /// renders first, a higher one draws on top.
  int order;

  /// The anti-aliasing strategy for this view, or null (the default) to
  /// inherit the scene's `Scene.antiAliasingMode`.
  ///
  /// Resolution against backend support follows the same rules as the
  /// scene-level setting (an unsupported [AntiAliasingMode.msaa] renders
  /// with FXAA); check [Scene.isAntiAliasingModeSupported] up front.
  AntiAliasingMode? antiAliasingMode;

  /// Scales the resolution this view renders at relative to the display's
  /// native resolution, or null (the default) to inherit the scene's
  /// `Scene.renderScale`.
  ///
  /// Ignored when [target] is set; a render texture's resolution is its
  /// explicit size.
  double? renderScale;

  /// The sampling quality this view's image is composited onto the canvas
  /// with, or null (the default) to inherit the scene's
  /// `Scene.filterQuality` (which documents how the values map to
  /// concrete sampling modes per backend).
  ///
  /// Ignored when [target] is set; display filtering of a render texture
  /// belongs to its consumer (for example `RenderTextureView`).
  SamplingQuality? filterQuality;

  /// A skybox drawn for this view, or null (the default) to use
  /// [Scene.skybox].
  ///
  /// Use this for a backdrop that belongs to one view, such as a [Skybox]
  /// with an [ImageSkySource]. Auxiliary views keep using the scene skybox or
  /// none. Ignored when [includeSkybox] is false.
  Skybox? skybox;

  /// The color this view's scene color is cleared to before anything draws,
  /// or null (the default) to clear transparent.
  ///
  /// Linear, premultiplied by its alpha, and scene-referred, so exposure, tone
  /// mapping, and every custom pass apply to it like any drawn surface. An
  /// alpha below 1 lets what is behind the view show through. The skybox
  /// covers it wherever the skybox is opaque; transparent pixels of an
  /// [ImageSkySource] show it, so set [includeSkybox] false to keep it visible
  /// on a scene with a skybox.
  Vector4? clearColor;

  /// Whether a skybox draws in this view. Defaults to true.
  ///
  /// Draws [skybox] when set, otherwise `Scene.skybox`. Set false on a view
  /// that should keep a transparent or [clearColor] background while other
  /// views show a sky, a minimap or an auxiliary capture say.
  bool includeSkybox;

  /// Whether this view's camera passes store depth reversed, 1 at the near
  /// plane and 0 at the far plane, or null (the default) to inherit
  /// [Scene.reversedDepth].
  ///
  /// Set false on a custom offscreen view (a shadow map or auxiliary capture)
  /// whose material writes clip-space depth assuming the standard mapping,
  /// without changing the convention the main view renders with. Only the
  /// view's own passes change; shadow maps keep their standard mapping.
  bool? reversedDepth;

  /// Whether this view fits a perspective raster near plane to the content
  /// it draws each frame, or null (the default) to inherit
  /// [Scene.fitNearPlane].
  ///
  /// Set false on a custom offscreen view whose material or pass compares
  /// `gl_FragCoord.z` with its own authored projection matrix, so the
  /// projection's near plane is the one rasterized. Other views in the same
  /// scene keep fitting theirs.
  bool? fitNearPlane;

  /// Extra world-space planes used to reject bounded objects before drawing.
  ///
  /// The visible half-space satisfies `normal.dot(point) + constant >= 0`.
  /// This supports horizon, portal, and application-defined occlusion culling.
  /// Objects with frustum culling disabled ignore these planes.
  List<Plane> cullingPlanes;

  /// The frustum objects are culled against instead of the camera's own, or
  /// null to cull against the camera.
  ///
  /// A view that shares its culling with others (both eyes of a stereo pair)
  /// sets a frustum containing every view here, so an object visible to a
  /// sibling but outside this camera is still processed consistently. The
  /// frustum is in world space. [cullingPlanes] still apply on top. A
  /// [RenderViewGroup] supplies one automatically.
  Frustum? cullingFrustum;
}

/// Resolves [view]'s reversed-depth setting against [sceneDefault], the
/// owning scene's `Scene.reversedDepth`.
@internal
bool reversedDepthForView(RenderView view, {required bool sceneDefault}) =>
    view.reversedDepth ?? sceneDefault;

/// Resolves [view]'s near-plane fit setting against [sceneDefault], the
/// owning scene's `Scene.fitNearPlane`.
@internal
bool fitNearPlaneForView(RenderView view, {required bool sceneDefault}) =>
    view.fitNearPlane ?? sceneDefault;

/// Views of one scene rendered together, sharing the work that does not
/// depend on which view looks.
///
/// A stereo pair is the common case. Its two views are 6 cm apart and see
/// almost the same world, so the group culls against one frustum containing
/// both ([sharedCulling], see [RenderView.cullingFrustum]), and fits the
/// directional shadow cascades once from the same combined volume and renders
/// the shadow atlas once ([sharedShadows]), which also keeps the shadows
/// identical between the eyes. Everything per view (post-processing, temporal
/// history, the depth fit) stays per view. Views whose orientations differ by
/// more than a few degrees fall back to per-view culling and shadows, since
/// one frustum would then be far larger than either.
///
/// A plain list of views passed to `Scene.renderViews` is one group per
/// view, which is the split-screen behavior.
/// {@category Rendering}
class RenderViewGroup {
  /// Groups [views], at least one.
  RenderViewGroup(
    this.views, {
    this.sharedCulling = true,
    this.sharedShadows = true,
  }) : assert(views.isNotEmpty, 'A RenderViewGroup needs at least one view');

  /// The views, in the order they render.
  final List<RenderView> views;

  /// Whether every view culls against one frustum containing them all.
  final bool sharedCulling;

  /// Whether the group's shadows are fitted and rendered once, by its first
  /// view, and sampled by the rest.
  ///
  /// A material that displaces shadow casters relative to the camera sees
  /// the first view's camera in every view's shadows.
  final bool sharedShadows;
}
