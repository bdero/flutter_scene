import 'package:flutter_scene_3d/src/canvas/frame_balance.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the bias follows build over raster time, clamped', () {
    final balance = FrameBalance();
    expect(balance.bias, 1);
    balance.add(2000, 1000);
    expect(balance.bias, 2);
    // Raster bound frames pull it down, a fifth of the way each.
    for (var i = 0; i < 40; i++) {
      balance.add(500, 4000);
    }
    expect(balance.bias, 0.25);
    final ui = FrameBalance()..add(16000, 1000);
    expect(ui.bias, 4);
  });
}
