import 'package:scene3d/scene.dart';
import 'package:scene_input/scene_input.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  test('the fly camera driver moves and turns the camera', () {
    final system = InputSystem();
    final player = system.defaultPlayer;
    player.contexts.push(DefaultActions.flyCamera);
    final camera = Node();
    final controller = FlyCameraController(
      position: Vector3.zero(),
      speed: 4,
      smoothing: 0,
      movementSmoothing: 0,
    );
    final driver = FlyCameraInputDriver(
      move: DefaultActions.move,
      look: DefaultActions.look,
    )..player = player;
    camera
      ..addComponent(controller)
      ..addComponent(driver);

    player
      ..inject(Keys.keyW, 1)
      ..inject(MouseControl.right, 1)
      ..injectDelta(MouseControl.delta, 100, 0);
    player.advanceFrame(0.05);
    driver.update(0.05);
    controller.update(0.05);

    // Forward at speed 4 for a twentieth of a second.
    expect(camera.globalTransform.getTranslation().length, closeTo(0.2, 1e-4));
    // The driver turns exactly as a drag 100 pixels to the right would.
    final dragged = FlyCameraController(position: Vector3.zero(), smoothing: 0);
    Node().addComponent(dragged);
    dragged
      ..look(Vector2(100, 0))
      ..update(0.05);
    expect((controller.forward - dragged.forward).length, lessThan(1e-6));
    expect(controller.forward.x, isNot(closeTo(0, 1e-3)));
  });

  test('the orbit camera driver turns and zooms the camera', () {
    final system = InputSystem();
    final player = system.defaultPlayer;
    player.contexts.push(DefaultActions.orbitCamera);
    final controller = OrbitCameraController(smoothing: 0);
    final driver = OrbitCameraInputDriver(
      orbit: DefaultActions.orbit,
      zoom: DefaultActions.zoom,
    )..player = player;
    Node()
      ..addComponent(CameraComponent())
      ..addComponent(controller)
      ..addComponent(driver);
    final azimuth = controller.azimuthGoal;
    final distance = controller.distanceGoal;

    // A drag only orbits while the button is held.
    player.injectDelta(MouseControl.delta, 100, 0);
    player.advanceFrame(0.05);
    driver.update(0.05);
    expect(controller.azimuthGoal, azimuth);

    player
      ..inject(MouseControl.left, 1)
      ..injectDelta(MouseControl.delta, 100, 0)
      ..injectDelta(MouseControl.scroll, 0, 120);
    player.advanceFrame(0.05);
    driver.update(0.05);
    expect(controller.azimuthGoal, closeTo(azimuth - 0.5, 1e-9));
    expect(controller.distanceGoal, lessThan(distance));
  });
}
