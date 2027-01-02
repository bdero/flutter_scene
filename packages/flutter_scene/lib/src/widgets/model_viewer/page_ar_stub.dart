import 'package:scene3d/src/viewer/ar_model.dart';

/// The augmented reality viewer the page's device has, or null off the web.
ArViewer? pageArViewer() => null;

/// Opens [model] from the page. Never does off the web.
bool openOnPage(ArModel model) => false;
