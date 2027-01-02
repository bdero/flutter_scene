/// High-level gameplay, camera, character, environment, audio, and debug utilities for Flutter Scene.
///
/// Import this barrel to access ready-to-use game components:
/// - [SpringArmComponent] and [CameraShake] for camera rigs.
/// - [ThirdPersonControllerComponent] and [Steering] for character motion.
/// - [DayNightCycleComponent] and [WaterSurfaceComponent] for atmospheric environments.
/// - [SoundManager], [AudioTakes] and [SurfaceFootstepAudio] for game sound.
/// - [NodePool] and [PoissonDiscSampler] for object recycling and spawning.
/// - [DebugDraw] and [PerformanceOverlay3D] for immediate-mode visualization.
library;

export 'package:scene_3d/kit.dart';
export 'src/kit/camera/virtual_joystick.dart'
    show JoystickCallback, VirtualJoystick;
export 'src/kit/debug/performance_overlay_3d.dart' show PerformanceOverlay3D;
