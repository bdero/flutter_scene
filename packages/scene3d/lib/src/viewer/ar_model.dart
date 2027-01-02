import 'package:scene_core/src/base/foundation.dart' show immutable;

/// An augmented reality viewer a phone opens a model in.
/// {@category Widgets}
enum ArViewer {
  /// Quick Look on iOS, which takes a `.usdz`.
  quickLook,

  /// Scene Viewer on Android, which takes a `.glb` or `.gltf` at an https
  /// address it can reach.
  sceneViewer,
}

/// A model to hand to the phone's own augmented reality viewer, and how it is
/// shown there.
///
/// The viewer downloads the files itself, so each is an address and not
/// bytes. A viewer with no file of its kind is not offered.
/// {@category Widgets}
@immutable
final class ArModel {
  /// Names the files for each viewer.
  const ArModel({
    this.glb,
    this.usdz,
    this.title,
    this.link,
    this.resizable = true,
    this.onWalls = false,
  });

  /// The absolute https address of a `.glb` or `.gltf`, for
  /// [ArViewer.sceneViewer].
  final Uri? glb;

  /// The address of a `.usdz`, for [ArViewer.quickLook].
  final Uri? usdz;

  /// The model's name, shown by [ArViewer.sceneViewer].
  final String? title;

  /// A web page about the model, which [ArViewer.sceneViewer] links to.
  final Uri? link;

  /// Whether the user can change the model's size. Off keeps it at its real
  /// size.
  final bool resizable;

  /// Whether [ArViewer.sceneViewer] also places the model on walls.
  final bool onWalls;

  /// Whether there is a file [viewer] can open.
  bool supports(ArViewer viewer) => switch (viewer) {
    ArViewer.quickLook => usdz != null,
    ArViewer.sceneViewer => glb?.scheme == 'https',
  };

  /// The address that opens the model in [viewer], or null when [supports]
  /// is false.
  ///
  /// An app opens it with its own URL launcher. A web page follows it from a
  /// link, which on Android has to be an intent. [inBrowser] asks for that,
  /// with [fallback] as the page to show where the viewer is missing.
  Uri? addressFor(ArViewer viewer, {bool inBrowser = false, Uri? fallback}) {
    if (!supports(viewer)) return null;
    switch (viewer) {
      case ArViewer.quickLook:
        final usdz = this.usdz!;
        if (resizable) return usdz;
        final options = usdz.hasFragment ? '${usdz.fragment}&' : '';
        return usdz.replace(fragment: '${options}allowsContentScaling=0');
      case ArViewer.sceneViewer:
        final query = [
          ('file', '$glb'),
          ('mode', 'ar_preferred'),
          if (title != null) ('title', title!),
          if (link != null) ('link', '$link'),
          if (!resizable) ('resizable', 'false'),
          if (onWalls) ('enable_vertical_placement', 'true'),
        ].map((p) => '${p.$1}=${Uri.encodeComponent(p.$2)}').join('&');
        final address = 'arvr.google.com/scene-viewer/1.1?$query';
        if (!inBrowser) return Uri.parse('https://$address');
        final otherwise = fallback ?? link ?? glb!;
        return Uri.parse(
          'intent://$address#Intent;scheme=https;'
          'package=com.google.android.googlequicksearchbox;'
          'action=android.intent.action.VIEW;'
          'S.browser_fallback_url=${Uri.encodeComponent('$otherwise')};end;',
        );
    }
  }
}
