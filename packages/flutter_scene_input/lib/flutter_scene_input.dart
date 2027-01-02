/// Rebindable input actions for Flutter Scene games.
///
/// Games read typed actions (`move`, `jump`, `look`) instead of keys. An
/// [ActionSet] binds each action to physical controls through named slots,
/// a [PlayerInput] evaluates the sets on its [ContextStack], and read windows
/// give frame and fixed-step code consistent values and edges.
library;

export 'package:scene_input/scene_input.dart'
    show
        ActionSet,
        AxisAction,
        AxisBinding,
        AxisPairBinding,
        AxisRange,
        Binding,
        BindingConflict,
        BindingDisplay,
        BindingDisplays,
        BindingLocation,
        ButtonAction,
        ButtonBinding,
        ButtonState,
        CharacterInputDriver,
        ChordBinding,
        ConflictResolution,
        ContextEntry,
        ContextStack,
        Control,
        ControlKind,
        ControlLabel,
        Deadzone,
        DeadzoneShape,
        DefaultActions,
        DeltaAction,
        DeltaBinding,
        DerivedButtonAction,
        DeviceKind,
        DpadBinding,
        DpadMode,
        GamepadControl,
        GamepadLayoutStyle,
        GatedBinding,
        HoldAction,
        InputAction,
        InputClock,
        InputDevice,
        InputDriver,
        InputHost,
        InputRoot,
        InputSink,
        InputSource,
        InputSystem,
        InputWindow,
        Invert,
        KeyControl,
        Keys,
        MouseControl,
        MultiTapAction,
        NodeInput,
        OverrideRecord,
        PerSecond,
        PlayerBinding,
        PlayerInput,
        PlayerOverrides,
        Processor,
        RebindOperation,
        RebindResult,
        RebindStatus,
        Rebinding,
        ResponseCurve,
        Scale,
        StickBinding,
        StopwatchInputClock,
        SwapAxes,
        TapAction,
        ThirdPersonControllerInput,
        VectorAction;
export 'src/pointer_lock/pointer_lock.dart' show PointerLock;
export 'src/pointer_lock/pointer_lock_backend.dart' show PointerLockLoss;
export 'src/scene/drivers.dart'
    show
        FlyCameraControllerInput,
        FlyCameraInputDriver,
        FollowCameraControllerInput,
        FollowCameraInputDriver,
        OrbitCameraControllerInput,
        OrbitCameraInputDriver;
export 'src/scene/scene_input.dart' show SceneInput;
export 'src/sources/flutter_input.dart' show FlutterInputSources;
export 'src/sources/gamepad_source.dart'
    show GamepadBackend, GamepadSource, GamepadsPackageBackend, JoinHelper;
export 'src/sources/keyboard_source.dart'
    show KeyboardSource, PhysicalKeyControl;
export 'src/sources/mouse_source.dart' show MouseSource;
export 'src/widgets/input_debug_overlay.dart' show InputDebugOverlay;
export 'src/widgets/input_listener.dart'
    show InputListener, InputScope, PointerLockPolicy;
