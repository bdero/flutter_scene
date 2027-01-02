import 'package:scene3d/src/browser/browser_ar.dart';
import 'package:scene3d/src/viewer/ar_model.dart';

/// The augmented reality viewer the page's device has, or null.
ArViewer? pageArViewer() => browserArViewer();

/// Opens [model] from the page, and returns whether it did.
bool openOnPage(ArModel model) => openInBrowserAr(model);
