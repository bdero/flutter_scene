/// Runs the reference shaping tests and the system-font corpus against the
/// shaping engine.
///
///   python3 tool/fetch_hb_tests.py     # once, fetches the reference tests
///   python3 tool/make_shape_corpus.py  # once, shapes the system-font corpus
///   dart run tool/hb_shape_tests.dart [--only <substring>] [--failures <n>]
///       [--list-deferred] [files...]
///
/// With no files it runs every `.tests` file under `tool/hb_tests/data` and
/// `tool/hb_tests/corpus`. Exits 1 when any case fails; deferred cases (a
/// script shaper or table family a later stage adds) and skipped cases
/// (backends and options the reference tests target elsewhere) are counted
/// but do not fail.
library;

import 'dart:io';

import 'hb_tests/engine_adapter.dart';
import 'hb_tests/harness.dart';

void main(List<String> args) => exit(runSuite(args, EngineAdapter()));
