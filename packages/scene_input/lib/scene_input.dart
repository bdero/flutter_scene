/// Rebindable input actions for the Scene engine, with no Flutter.
///
/// Games read typed actions (`move`, `jump`, `look`) instead of keys. An
/// [ActionSet] binds each action to physical controls through named slots,
/// a [PlayerInput] evaluates the sets on its [ContextStack], and read windows
/// give frame and fixed-step code consistent values and edges.
///
/// A host publishes device state through an [InputSource]. This library
/// connects none itself.
library;

export 'src/core/action_set.dart' show ActionSet;
export 'src/core/actions.dart'
    show
        AxisAction,
        AxisRange,
        ButtonAction,
        DeltaAction,
        DerivedButtonAction,
        HoldAction,
        InputAction,
        MultiTapAction,
        TapAction,
        VectorAction;
export 'src/core/bindings.dart'
    show
        AxisBinding,
        AxisPairBinding,
        Binding,
        ButtonBinding,
        ChordBinding,
        DeltaBinding,
        DpadBinding,
        DpadMode,
        GatedBinding,
        StickBinding;
export 'src/core/controls.dart'
    show
        Control,
        ControlKind,
        DeviceKind,
        GamepadControl,
        GamepadLayoutStyle,
        KeyControl,
        MouseControl;
export 'src/core/display.dart'
    show BindingDisplay, BindingDisplays, ControlLabel;
export 'src/core/input_system.dart'
    show
        InputClock,
        InputDevice,
        InputSink,
        InputSource,
        InputSystem,
        StopwatchInputClock;
export 'src/core/keys.g.dart' show Keys;
export 'src/core/overrides.dart'
    show BindingLocation, OverrideRecord, PlayerOverrides;
export 'src/core/player_input.dart'
    show ButtonState, ContextEntry, ContextStack, InputWindow, PlayerInput;
export 'src/core/processors.dart'
    show
        Deadzone,
        DeadzoneShape,
        Invert,
        PerSecond,
        Processor,
        ResponseCurve,
        Scale,
        SwapAxes;
export 'src/core/rebind.dart'
    show
        BindingConflict,
        ConflictResolution,
        RebindOperation,
        RebindResult,
        RebindStatus,
        Rebinding;
export 'src/scene/default_actions.dart' show DefaultActions;
export 'src/scene/drivers.dart'
    show
        CharacterInputDriver,
        FlyCameraControllerInput,
        FlyCameraInputDriver,
        FollowCameraControllerInput,
        FollowCameraInputDriver,
        InputDriver,
        OrbitCameraControllerInput,
        OrbitCameraInputDriver,
        ThirdPersonControllerInput;
export 'src/scene/input_host.dart'
    show InputHost, InputRoot, NodeInput, PlayerBinding;
