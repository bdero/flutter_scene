/// The entry point of the engine's decode worker, a script a web page runs
/// in a worker so that loading a model does not stall its frames.
///
/// Compile it with `dart run flutter_scene:decode_worker`, serve the result
/// beside the page, and call `enableDecodeWorkers` at startup.
library;

import 'src/workers/decode_worker_main_stub.dart'
    if (dart.library.js_interop) 'src/workers/decode_worker_main_web.dart';

void main() => runDecodeWorker();
