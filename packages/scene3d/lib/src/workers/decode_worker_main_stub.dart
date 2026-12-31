/// A decode worker is a web worker, so there is nothing to run elsewhere.
void runDecodeWorker() =>
    throw UnsupportedError('A decode worker runs in a web worker only.');
