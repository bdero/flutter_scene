/// What can move a sequence's playhead besides time.
library;

import 'package:scene_core/src/base/listenable.dart';

/// Moves a sequence's playhead in place of passing time.
///
/// Give one to `SequenceDirectorComponent.clock` to tie a sequence to how far
/// a page has scrolled, a slider, or anything else with a position. Its
/// listeners are told when [progress] may have changed.
/// {@category Animation}
abstract class SequenceClock extends SceneNotifier {
  /// Where the playhead belongs, from 0 at the start of the sequence to 1 at
  /// the end. Values past either are held there.
  double get progress;
}

/// A clock that stands where it is put.
/// {@category Animation}
class ManualSequenceClock extends SequenceClock {
  /// Starts at [progress].
  ManualSequenceClock([this._progress = 0]);

  double _progress;

  @override
  double get progress => _progress;
  set progress(double value) {
    if (_progress == value) return;
    _progress = value;
    notifyListeners();
  }
}
