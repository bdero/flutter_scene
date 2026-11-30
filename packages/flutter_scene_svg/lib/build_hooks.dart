/// Compiles an app's SVG files in its build hook, see [buildSvgs].
library;

// Hooks run on the host; the web resolves to a stub so dart:io stays off its
// dependency graph.
export 'src/build_svgs.dart'
    if (dart.library.js_interop) 'src/build_svgs_unsupported.dart'
    show buildSvgs;
