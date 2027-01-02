import 'dart:typed_data';

import 'package:scene3d/src/fmat/fmat_bytes_library.dart';
import 'package:scene3d/src/fmat/page/page_material_build.dart'
    deferred as build;
import 'package:scene3d/src/fmat/page/shader_tools.dart';
import 'package:scene3d/src/material/fmat_material.dart';
import 'package:scene3d/src/material/preprocessed_sky.dart';

/// Compiles `.fmat` materials in the page, from source text.
///
/// For tools that edit a material while it draws. A page that ships its
/// materials compiles them in its build, which costs its visitors nothing.
///
/// The compilers are WebAssembly modules published beside the page by
/// `dart run scene3d:shader_tools`. They run in workers, and nothing of them
/// is fetched until the first [compile], about 1.1 MB compressed on WebGL2
/// and 2 MB on WebGPU. What they compile is kept in the browser, so the same
/// source compiles once.
///
/// A material goes through the checks a build makes, and like in a build one
/// whose own depth passes fail draws with the engine's.
/// {@category Materials}
final class PageMaterialCompiler {
  /// Compiles with the tools served from [tools], `shader_tools/` beside the
  /// page by default.
  PageMaterialCompiler({Uri? tools, this.useCache = true})
    : _tools = ShaderTools(tools ?? Uri.base.resolve('shader_tools/'));

  final ShaderTools _tools;

  /// Whether compiled materials are kept between visits.
  final bool useCache;

  /// Compiles [source]. [fileName] labels its errors.
  ///
  /// Throws an `FmatException` for an error in the source, an
  /// `FmatCompileException` for one in its GLSL, and a [ShaderToolsException]
  /// when the tools cannot be fetched.
  Future<PageMaterial> compile(String source, {String? fileName}) async {
    final (name, isSky, bytes, sidecar) = await _build(source, fileName);
    return PageMaterial._(
      this,
      name,
      isSky,
      await FmatBytesLibrary.load(ByteData.sublistView(bytes), sidecar),
    );
  }

  Future<(String, bool, Uint8List, Map<String, Object?>)> _build(
    String source,
    String? fileName,
  ) async {
    await build.loadLibrary();
    final built = await build.buildPageMaterial(
      source,
      _tools,
      fileName: fileName,
      useCache: useCache,
    );
    return (built.name, built.isSky, built.bytes, built.sidecar);
  }

  /// Stops the workers. Materials already compiled keep drawing.
  void dispose() => _tools.dispose();
}

/// A `.fmat` a [PageMaterialCompiler] compiled, which materials or skies are
/// made from.
/// {@category Materials}
final class PageMaterial {
  PageMaterial._(this._compiler, this.name, this.isSky, this._library);

  final PageMaterialCompiler _compiler;
  final FmatBytesLibrary _library;
  int _generation = 0;

  /// The name the source gives the material.
  final String name;

  /// Whether the source declares a sky, which [createSky] makes, and not a
  /// surface.
  final bool isSky;

  /// A new material drawing with this source. Throws a [StateError] when
  /// [isSky].
  FmatMaterial createMaterial() => _library.createMaterial(name);

  /// A new sky drawing with this source. Throws a [StateError] unless
  /// [isSky].
  PreprocessedSky createSky() => _library.createSky(name);

  /// Compiles [source] and swaps it into every material and sky made here,
  /// which keep the parameters set on them.
  ///
  /// Throws as [PageMaterialCompiler.compile] does and leaves what was
  /// drawing in place. Returns false when a later call took over, and throws
  /// an [ArgumentError] when [source] names another material or kind, which
  /// has to be compiled as one of its own.
  Future<bool> update(String source, {String? fileName}) async {
    final generation = ++_generation;
    final (newName, newIsSky, bytes, sidecar) = await _compiler._build(
      source,
      fileName,
    );
    if (generation != _generation) return false;
    if (newName != name || newIsSky != isSky) {
      throw ArgumentError.value(
        newName,
        'source',
        'is not the material "$name"',
      );
    }
    final error = await _library.refresh(ByteData.sublistView(bytes), sidecar);
    if (error != null) throw StateError(error);
    return true;
  }
}
