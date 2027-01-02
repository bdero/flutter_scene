/// Shows a scene on a plain web page, with no Flutter.
///
/// Web only. It imports `dart:js_interop`.
library;

export 'package:scene_core/browser.dart';

export 'src/browser/browser_ar.dart' show browserArViewer, openInBrowserAr;
export 'src/browser/browser_camera_input.dart' show BrowserCameraInput;
export 'src/browser/browser_model_viewer.dart' show BrowserModelViewer;
export 'src/browser/browser_scene_picker.dart' show BrowserScenePicker;
export 'src/browser/browser_scene_view.dart' show BrowserSceneView;
export 'src/fmat/fmat_ast.dart' show FmatException;
export 'src/fmat/fmat_bundle_build.dart' show FmatCompileException;
export 'src/fmat/page/page_material_compiler.dart'
    show PageMaterial, PageMaterialCompiler;
export 'src/fmat/page/shader_tools.dart' show ShaderToolsException;
export 'src/view/view_placement.dart' show ViewPlacement;
