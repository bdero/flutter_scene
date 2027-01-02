// Covers what the orbit controller offers a viewer, readable poses, settable
// goals, azimuth limits, eased and instant moves, change notifications,
// auto-rotation, a fit that reads the lens and the aspect ratio, and a
// continuous-tick request that ends when the camera settles.

import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

const _dt = 1 / 60;

({Node node, OrbitCameraController orbit}) _mount(OrbitCameraController orbit) {
  final node = Node()..addComponent(orbit);
  return (node: node, orbit: orbit);
}

int _settle(OrbitCameraController orbit, {int limit = 2000}) {
  var frames = 0;
  while (orbit.requiresContinuousTick && frames < limit) {
    orbit.update(_dt);
    frames++;
  }
  return frames;
}

// A controller reads where the key sits, so the key it types is left alone.
KeyDownEvent _down(PhysicalKeyboardKey key) => KeyDownEvent(
  physicalKey: key,
  logicalKey: LogicalKeyboardKey.space,
  timeStamp: Duration.zero,
);

void main() {
  group('pose and goals', () {
    test('reads the eased pose and where it is heading', () {
      final orbit = _mount(
        OrbitCameraController(
          azimuth: 0.4,
          polar: 0.2,
          distance: 5.0,
          target: Vector3(1, 2, 3),
        ),
      ).orbit;
      expect(orbit.azimuth, 0.4);
      expect(orbit.polar, 0.2);
      expect(orbit.distance, 5.0);
      expect(orbit.target, Vector3(1, 2, 3));
      expect(orbit.azimuthGoal, 0.4);
      expect(orbit.polarGoal, 0.2);
      expect(orbit.distanceGoal, 5.0);
      expect(orbit.targetGoal, Vector3(1, 2, 3));
      expect(orbit.isSettled, isTrue);
    });

    test('a goal moves the pose only as the camera eases', () {
      final orbit = _mount(OrbitCameraController(distance: 5.0)).orbit;
      orbit
        ..azimuthGoal = 1.0
        ..polarGoal = 0.5
        ..distanceGoal = 8.0
        ..targetGoal = Vector3(0, 1, 0);
      expect(orbit.azimuth, 0.0);
      expect(orbit.distance, 5.0);
      expect(orbit.isSettled, isFalse);

      orbit.update(_dt);
      expect(orbit.azimuth, inExclusiveRange(0.0, 1.0));
      expect(orbit.distance, inExclusiveRange(5.0, 8.0));

      _settle(orbit);
      expect(orbit.azimuth, 1.0);
      expect(orbit.polar, 0.5);
      expect(orbit.distance, 8.0);
      expect(orbit.target, Vector3(0, 1, 0));
      expect(orbit.isSettled, isTrue);
    });

    test('goals clamp to the limits', () {
      final orbit = _mount(
        OrbitCameraController(
          distance: 5.0,
          minDistance: 2.0,
          maxDistance: 9.0,
          minPolar: -0.2,
          maxPolar: 0.6,
          minAzimuth: -1.0,
          maxAzimuth: 1.0,
        ),
      ).orbit;
      orbit
        ..azimuthGoal = 5.0
        ..polarGoal = 2.0
        ..distanceGoal = 100.0;
      expect(orbit.azimuthGoal, 1.0);
      expect(orbit.polarGoal, 0.6);
      expect(orbit.distanceGoal, 9.0);
      orbit
        ..azimuthGoal = -5.0
        ..polarGoal = -2.0
        ..distanceGoal = 0.01;
      expect(orbit.azimuthGoal, -1.0);
      expect(orbit.polarGoal, -0.2);
      expect(orbit.distanceGoal, 2.0);
    });

    test('the node follows the pose', () {
      final mounted = _mount(
        OrbitCameraController(distance: 4.0, polar: 0.0, smoothing: 0.0),
      );
      mounted.orbit.jumpTo(azimuth: math.pi / 2);
      mounted.orbit.update(_dt);
      final eye = mounted.node.globalTransform.getTranslation();
      expect(eye.x, closeTo(4.0, 1e-5));
      expect(eye.z, closeTo(0.0, 1e-5));
    });
  });

  group('azimuth limits', () {
    test('clamp a drag and the starting angle', () {
      final orbit = _mount(
        OrbitCameraController(azimuth: 3.0, minAzimuth: -0.5, maxAzimuth: 0.5),
      ).orbit;
      expect(orbit.azimuth, 0.5);
      orbit.orbitBy(-4.0, 0.0);
      expect(orbit.azimuthGoal, -0.5);
      orbit.orbitBy(0.2, 0.0);
      expect(orbit.azimuthGoal, closeTo(-0.3, 1e-12));
    });

    test('one side can be left free', () {
      final orbit = _mount(OrbitCameraController(minAzimuth: 0.0)).orbit;
      orbit.orbitBy(-1.0, 0.0);
      expect(orbit.azimuthGoal, 0.0);
      orbit.orbitBy(50.0, 0.0);
      expect(orbit.azimuthGoal, 50.0);
    });

    test('with none the orbit turns all the way around', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit.orbitBy(7.0, 0.0);
      expect(orbit.azimuthGoal, 7.0);
    });
  });

  group('moveTo and jumpTo', () {
    test('moveTo eases to the pose, the short way around', () {
      final orbit = _mount(OrbitCameraController(azimuth: 0.2)).orbit;
      orbit.moveTo(azimuth: 2 * math.pi - 0.2, polar: 0.4, distance: 3.0);
      expect(orbit.azimuthGoal, closeTo(-0.2, 1e-12));
      expect(orbit.azimuth, 0.2);
      _settle(orbit);
      expect(orbit.azimuth, closeTo(-0.2, 1e-12));
      expect(orbit.polar, 0.4);
      expect(orbit.distance, 3.0);
    });

    test('moveTo keeps what it is not given', () {
      final orbit = _mount(
        OrbitCameraController(azimuth: 0.3, polar: 0.1, distance: 5.0),
      ).orbit;
      orbit.moveTo(target: Vector3(1, 0, 0));
      expect(orbit.azimuthGoal, 0.3);
      expect(orbit.polarGoal, 0.1);
      expect(orbit.distanceGoal, 5.0);
      expect(orbit.targetGoal, Vector3(1, 0, 0));
    });

    test('moveTo goes straight to an angle inside azimuth limits', () {
      final orbit = _mount(
        OrbitCameraController(azimuth: -2.0, minAzimuth: -3.0, maxAzimuth: 3.0),
      ).orbit;
      // The short way would leave the limits.
      orbit.moveTo(azimuth: 2.5);
      expect(orbit.azimuthGoal, 2.5);
      orbit.moveTo(azimuth: 9.0);
      expect(orbit.azimuthGoal, 3.0);
    });

    test('a duration sets how long the move takes to settle', () {
      int framesFor(Duration? duration) {
        final orbit = _mount(OrbitCameraController()).orbit;
        orbit.moveTo(azimuth: 1.0, duration: duration);
        return _settle(orbit);
      }

      final usual = framesFor(null);
      final slow = framesFor(const Duration(seconds: 2));
      final quick = framesFor(const Duration(milliseconds: 60));
      expect(slow, greaterThan(usual * 5));
      expect(quick, lessThan(usual));
      // Within 1% of the goal by the duration, and arrived soon after.
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit.moveTo(azimuth: 1.0, duration: const Duration(seconds: 1));
      for (var i = 0; i < 60; i++) {
        orbit.update(_dt);
      }
      expect(orbit.azimuth, closeTo(1.0, 0.011));
    });

    test('the settle time of a move ends with it', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit.moveTo(azimuth: 1.0, duration: const Duration(seconds: 3));
      _settle(orbit);
      orbit.orbitBy(1.0, 0.0);
      // Back on the usual damping.
      expect(_settle(orbit), lessThan(40));
    });

    test('a touch stops a move where it is', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit.moveTo(azimuth: 2.0, polar: 0.8, distance: 12.0);
      for (var i = 0; i < 3; i++) {
        orbit.update(_dt);
      }
      final azimuth = orbit.azimuth;
      expect(azimuth, inExclusiveRange(0.0, 2.0));
      orbit.handleInteractionStart();
      expect(orbit.azimuthGoal, azimuth);
      expect(orbit.polarGoal, orbit.polar);
      expect(orbit.distanceGoal, orbit.distance);
      expect(orbit.isSettled, isTrue);
    });

    test('jumpTo lands at once and keeps what it is not given', () {
      final orbit = _mount(
        OrbitCameraController(azimuth: 0.3, polar: 0.1, distance: 5.0),
      ).orbit;
      orbit.jumpTo(azimuth: 2.0, distance: 7.0, target: Vector3(0, 1, 0));
      expect(orbit.azimuth, 2.0);
      expect(orbit.azimuthGoal, 2.0);
      expect(orbit.polar, 0.1);
      expect(orbit.distance, 7.0);
      expect(orbit.target, Vector3(0, 1, 0));
      expect(orbit.isSettled, isTrue);
    });
  });

  group('change notifications', () {
    test('fire on every goal change', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      var changes = 0;
      orbit.changes.addListener(() => changes++);
      orbit.orbitBy(0.1, 0.0);
      orbit.dollyBy(1.0);
      orbit.panBy(Vector2(0.1, 0.0));
      orbit.azimuthGoal = 1.0;
      orbit.moveTo(polar: 0.2);
      orbit.jumpTo(distance: 3.0);
      orbit.target = Vector3(1, 0, 0);
      orbit.frame(Aabb3.minMax(Vector3.all(-1), Vector3.all(1)));
      expect(changes, 8);
    });

    test('fire each frame the camera eases, and stop when it settles', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit.orbitBy(1.0, 0.0);
      var changes = 0;
      orbit.changes.addListener(() => changes++);
      orbit.update(_dt);
      orbit.update(_dt);
      expect(changes, 2);

      _settle(orbit);
      final settled = changes;
      for (var i = 0; i < 20; i++) {
        orbit.update(_dt);
      }
      expect(changes, settled);
    });

    test('input notifies, and input a setting turns off does not', () {
      final orbit = _mount(
        OrbitCameraController(panEnabled: false, zoomEnabled: false),
      ).orbit..viewportSize = const Size2D(400, 300);
      var changes = 0;
      orbit.changes.addListener(() => changes++);
      orbit.handleDragUpdate(Vector2(10, 0));
      expect(changes, 1);
      expect(orbit.azimuthGoal, isNot(0.0));

      orbit.handleScroll(120);
      orbit.handleScaleUpdate(1.2, Vector2(5, 5));
      orbit.handleSecondaryDragUpdate(Vector2(5, 5));
      expect(changes, 1);
      expect(orbit.distanceGoal, 6.0);
      expect(orbit.targetGoal, Vector3.zero());

      orbit
        ..orbitEnabled = false
        ..handleDragUpdate(Vector2(10, 0));
      expect(changes, 1);
      // The intent methods still work.
      orbit.dollyBy(1.0);
      expect(orbit.distanceGoal, lessThan(6.0));
    });
  });

  group('continuous ticking', () {
    test('is asked for while unsettled and dropped once settled', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      expect(orbit.requiresContinuousTick, isFalse);
      orbit.orbitBy(1.0, 0.3);
      expect(orbit.requiresContinuousTick, isTrue);
      final frames = _settle(orbit);
      expect(frames, inExclusiveRange(5, 60));
      expect(orbit.requiresContinuousTick, isFalse);
      // Exactly on the goal, not a hair short of it.
      expect(orbit.azimuth, orbit.azimuthGoal);
      expect(orbit.polar, orbit.polarGoal);
    });

    test('a disabled controller asks for nothing', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      orbit
        ..orbitBy(1.0, 0.0)
        ..enabled = false;
      expect(orbit.requiresContinuousTick, isFalse);
    });

    test('a settled camera leaves its node alone', () {
      final mounted = _mount(OrbitCameraController());
      mounted.orbit.update(_dt);
      final written = mounted.node.localTransform.clone();
      // In place, so only a write by the controller would undo it.
      mounted.node.localTransform.setTranslationRaw(9.0, 9.0, 9.0);
      mounted.node.markTransformDirty();
      mounted.orbit.update(_dt);
      // Moved by something else, the node is put back.
      expect(mounted.node.localTransform, written);

      final scene = _SceneChanges(mounted.node);
      mounted.orbit.update(_dt);
      mounted.orbit.update(_dt);
      expect(scene.transformWrites, 0);
      mounted.orbit.orbitBy(0.5, 0.0);
      mounted.orbit.update(_dt);
      expect(scene.transformWrites, 1);
    });
  });

  group('auto-rotate', () {
    late DateTime now;
    void advance(Duration duration) => now = now.add(duration);
    T timed<T>(T Function() body) => withClock(Clock(() => now), body);

    setUp(() => now = DateTime(2026));

    test('turns the orbit once the user has been idle for the delay', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateSpeed: 1.0,
            autoRotateDelay: const Duration(seconds: 3),
          ),
        ).orbit;
        expect(orbit.isAutoRotating, isFalse);
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 3));
        expect(orbit.requiresContinuousTick, isFalse);
        orbit.update(_dt);
        expect(orbit.azimuth, 0.0);

        advance(const Duration(seconds: 2));
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 1));
        advance(const Duration(seconds: 1));
        expect(orbit.isAutoRotating, isTrue);
        expect(orbit.autoRotateResumesIn, isNull);
        expect(orbit.requiresContinuousTick, isTrue);

        // Ramps up, then holds the speed.
        for (var i = 0; i < 300; i++) {
          orbit.update(_dt);
        }
        final before = orbit.azimuth;
        for (var i = 0; i < 60; i++) {
          orbit.update(_dt);
        }
        expect(orbit.azimuth - before, closeTo(1.0, 1e-3));
        expect(orbit.requiresContinuousTick, isTrue);
      });
    });

    test('stops the moment the user touches, and waits again after', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateDelay: const Duration(seconds: 3),
          ),
        ).orbit..viewportSize = const Size2D(400, 300);
        advance(const Duration(seconds: 4));
        for (var i = 0; i < 120; i++) {
          orbit.update(_dt);
        }
        expect(orbit.isAutoRotating, isTrue);

        orbit.handleInteractionStart();
        expect(orbit.isAutoRotating, isFalse);
        expect(orbit.autoRotateResumesIn, isNull);
        final held = orbit.azimuth;
        orbit.update(_dt);
        expect(orbit.azimuth, held);

        // Held down for a long while, it stays put.
        advance(const Duration(seconds: 30));
        expect(orbit.isAutoRotating, isFalse);

        orbit.handleInteractionEnd();
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 3));
        advance(const Duration(seconds: 3));
        expect(orbit.isAutoRotating, isTrue);
      });
    });

    test('any input restarts the delay', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateDelay: const Duration(seconds: 3),
          ),
        ).orbit..viewportSize = const Size2D(400, 300);
        advance(const Duration(seconds: 2));
        orbit.handleScroll(120);
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 3));
        advance(const Duration(seconds: 2));
        orbit.handleDragUpdate(Vector2(4, 0));
        advance(const Duration(seconds: 2));
        expect(orbit.isAutoRotating, isFalse);
        advance(const Duration(seconds: 1));
        expect(orbit.isAutoRotating, isTrue);
      });
    });

    test('switching it on starts the delay, and off stops the turn', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(autoRotateDelay: const Duration(seconds: 1)),
        ).orbit;
        advance(const Duration(minutes: 5));
        expect(orbit.isAutoRotating, isFalse);
        expect(orbit.autoRotateResumesIn, isNull);

        var changes = 0;
        orbit.changes.addListener(() => changes++);
        orbit.autoRotate = true;
        expect(changes, 1);
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 1));
        advance(const Duration(seconds: 1));
        expect(orbit.isAutoRotating, isTrue);

        orbit.autoRotate = false;
        expect(orbit.isAutoRotating, isFalse);
        expect(orbit.requiresContinuousTick, isFalse);
      });
    });

    test('waits for a move to land', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateDelay: const Duration(seconds: 1),
          ),
        ).orbit;
        advance(const Duration(seconds: 5));
        expect(orbit.isAutoRotating, isTrue);
        orbit.moveTo(azimuth: 1.0);
        expect(orbit.isAutoRotating, isFalse);
        _settle(orbit);
        expect(orbit.azimuth, 1.0);
        expect(orbit.autoRotateResumesIn, const Duration(seconds: 1));
      });
    });

    test('turns back at an azimuth limit', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateSpeed: 2.0,
            autoRotateDelay: Duration.zero,
            minAzimuth: -0.5,
            maxAzimuth: 0.5,
          ),
        ).orbit;
        var lowest = 0.0;
        var highest = 0.0;
        for (var i = 0; i < 600; i++) {
          orbit.update(_dt);
          lowest = math.min(lowest, orbit.azimuth);
          highest = math.max(highest, orbit.azimuth);
        }
        expect(highest, closeTo(0.5, 1e-9));
        expect(lowest, closeTo(-0.5, 1e-9));
      });
    });

    test('hours of turning keep the angle small', () {
      timed(() {
        final orbit = _mount(
          OrbitCameraController(
            autoRotate: true,
            autoRotateSpeed: 50.0,
            autoRotateDelay: Duration.zero,
          ),
        ).orbit;
        for (var i = 0; i < 2000; i++) {
          orbit.update(_dt);
        }
        expect(orbit.azimuth.abs(), lessThan(5 * math.pi));
        expect(orbit.isSettled, isTrue);
      });
    });
  });

  group('frameToFit', () {
    final bounds = Aabb3.minMax(Vector3(-3, -1, -1), Vector3(5, 1, 1));
    final radius = (bounds.max - bounds.min).length / 2;

    OrbitCameraController withLens(double fov, Size2D viewport) {
      final orbit = OrbitCameraController(maxDistance: 1e6)
        ..viewportSize = viewport;
      Node()
        ..addComponent(
          CameraComponent(projection: PerspectiveProjection(fovRadiansY: fov)),
        )
        ..addComponent(orbit);
      return orbit;
    }

    test('fits the sphere to the vertical field of view when wide', () {
      final orbit = withLens(math.pi / 3, const Size2D(800, 400));
      final fit = orbit.frameToFit(bounds, margin: 1.0);
      expect(fit, closeTo(radius / math.sin(math.pi / 6), 1e-9));
      expect(orbit.distanceGoal, fit);
      expect(orbit.targetGoal, Vector3(1, 0, 0));
    });

    test('fits the narrower horizontal field of view when tall', () {
      final orbit = withLens(math.pi / 3, const Size2D(200, 400));
      final fit = orbit.frameToFit(bounds, margin: 1.0);
      final halfHorizontal = math.atan(math.tan(math.pi / 6) * 0.5);
      expect(fit, closeTo(radius / math.sin(halfHorizontal), 1e-9));
      expect(fit, greaterThan(radius / math.sin(math.pi / 6)));
    });

    test('a longer lens frames from farther, and margin pads', () {
      final wide = withLens(1.2, const Size2D(400, 400)).frameToFit(bounds);
      final long = withLens(0.3, const Size2D(400, 400)).frameToFit(bounds);
      expect(long, greaterThan(wide * 3));
      final padded = withLens(
        0.3,
        const Size2D(400, 400),
      ).frameToFit(bounds, margin: 1.5);
      expect(padded, closeTo(long / 1.05 * 1.5, 1e-9));
    });

    test('an explicit aspect ratio overrides the viewport', () {
      final orbit = withLens(math.pi / 3, const Size2D(800, 400));
      final fit = orbit.frameToFit(bounds, aspectRatio: 0.5, margin: 1.0);
      final halfHorizontal = math.atan(math.tan(math.pi / 6) * 0.5);
      expect(fit, closeTo(radius / math.sin(halfHorizontal), 1e-9));
    });

    test('reports the fit even when the limits clamp the goal', () {
      final orbit = OrbitCameraController(maxDistance: 2.0);
      Node()
        ..addComponent(CameraComponent())
        ..addComponent(orbit);
      final fit = orbit.frameToFit(bounds);
      expect(fit, greaterThan(2.0));
      expect(orbit.distanceGoal, 2.0);
    });

    test('frame keeps its lens-blind rule', () {
      final orbit = withLens(0.3, const Size2D(200, 400));
      orbit.frame(bounds);
      expect(orbit.distanceGoal, closeTo(radius * 2 * 1.5, 1e-9));
    });

    test('fitDistance is the tangent distance of the narrower angle', () {
      expect(
        OrbitCameraController.fitDistance(
          radius: 2.0,
          fovRadiansY: math.pi / 2,
          aspectRatio: 1.0,
        ),
        closeTo(2.0 / math.sin(math.pi / 4), 1e-12),
      );
      expect(
        OrbitCameraController.fitDistance(
          radius: 2.0,
          fovRadiansY: math.pi / 2,
          aspectRatio: 3.0,
          margin: 1.1,
        ),
        closeTo(2.0 / math.sin(math.pi / 4) * 1.1, 1e-12),
      );
    });
  });

  group('keyboard', () {
    test('is off by default', () {
      final orbit = _mount(OrbitCameraController()).orbit;
      expect(
        orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowLeft)),
        isFalse,
      );
      expect(orbit.azimuthGoal, 0.0);
    });

    test('arrows orbit by a step and plus and minus dolly', () {
      final orbit = _mount(
        OrbitCameraController(keyboardEnabled: true, keyOrbitStep: 0.25),
      ).orbit;
      expect(
        orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowRight)),
        isTrue,
      );
      expect(orbit.azimuthGoal, 0.25);
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowLeft));
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowLeft));
      expect(orbit.azimuthGoal, -0.25);
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowUp));
      expect(orbit.polarGoal, closeTo(0.55, 1e-12));
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowDown));
      expect(orbit.polarGoal, closeTo(0.3, 1e-12));

      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.equal));
      expect(orbit.distanceGoal, lessThan(6.0));
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.minus));
      orbit.handleKeyEvent(_down(PhysicalKeyboardKey.numpadSubtract));
      expect(orbit.distanceGoal, greaterThan(6.0));
    });

    test('leaves other keys, and the keys of what is switched off', () {
      final orbit = _mount(
        OrbitCameraController(keyboardEnabled: true, zoomEnabled: false),
      ).orbit;
      expect(orbit.handleKeyEvent(_down(PhysicalKeyboardKey.keyW)), isFalse);
      expect(orbit.handleKeyEvent(_down(PhysicalKeyboardKey.minus)), isFalse);
      expect(orbit.distanceGoal, 6.0);
      orbit.orbitEnabled = false;
      expect(orbit.handleKeyEvent(_down(PhysicalKeyboardKey.arrowUp)), isFalse);
    });
  });
}

/// Counts the transform writes a node sees, by its world transform version.
class _SceneChanges {
  _SceneChanges(this.node) : _version = node.worldTransformVersion;

  final Node node;
  int _version;

  int get transformWrites {
    final current = node.worldTransformVersion;
    final writes = current - _version;
    _version = current;
    return writes;
  }
}
