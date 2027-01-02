import 'package:scene3d/src/viewer/ar_model.dart';
import 'package:web/web.dart' as web;

/// The augmented reality viewer the phone showing this page has, or null on
/// anything else.
/// {@category Widgets}
ArViewer? browserArViewer() {
  final link = web.document.createElement('a') as web.HTMLAnchorElement;
  if (link.relList.supports('ar')) return ArViewer.quickLook;
  if (web.window.navigator.userAgent.contains('Android')) {
    return ArViewer.sceneViewer;
  }
  return null;
}

/// Opens [model] in the phone's augmented reality viewer, and returns whether
/// there was one that could take it. Call it from the handler of a tap, which
/// a browser requires.
/// {@category Widgets}
bool openInBrowserAr(ArModel model) {
  final viewer = browserArViewer();
  if (viewer == null) return false;
  final address = model.addressFor(
    viewer,
    inBrowser: true,
    fallback: Uri.parse(web.window.location.href),
  );
  if (address == null) return false;
  final link = web.document.createElement('a') as web.HTMLAnchorElement
    ..href = '$address';
  if (viewer == ArViewer.quickLook) {
    // Safari opens Quick Look only from a link marked this way that holds
    // one image.
    link
      ..rel = 'ar'
      ..append(web.document.createElement('img'));
  }
  link.click();
  return true;
}
