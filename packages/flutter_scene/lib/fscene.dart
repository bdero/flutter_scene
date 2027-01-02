/// The `.fscene` serialized scene format: an in-memory document model, JSON
/// read/write, and realization to and from a live `Node` graph.
///
/// Load a scene with [loadFsceneAsset] (or build a [SceneDocument] in code,
/// write it with [writeFscene], and read it back with [readFscene]). Realize
/// a document into a node graph with [realizeScene], or serialize a live
/// graph back with [serializeScene]. Register app-defined component types
/// with a [FsceneComponentRegistry].
library;

export 'package:scene_3d/fscene.dart';
export 'package:scene/scene.dart'
    show writeFsceneb, readFsceneb, kFscenebVersion, FscenebFormatException;
export 'package:scene/scene.dart'
    show
        applyPrefabOverride,
        composeScene,
        composeSceneAsync,
        PrefabResolver,
        AsyncPrefabLoader;
export 'package:scene/scene.dart'
    show DocumentId, LocalId, IdAllocator, encodeBase32, decodeBase32;
export 'package:scene/scene.dart'
    show
        writeFscene,
        readFscene,
        currentFsceneVersion,
        supportedFeatures,
        FsceneFormatException,
        FsceneVersionException,
        FsceneUnsupportedFeatureException;
export 'package:scene/scene.dart'
    show
        AssetRef,
        BoolValue,
        ColorValue,
        DoubleValue,
        IntValue,
        ListValue,
        MapValue,
        Matrix4Value,
        NodeRefValue,
        PropertyValue,
        UnknownValue,
        QuaternionValue,
        ResourceRefValue,
        StringValue,
        Vec2Value,
        Vec3Value,
        Vec4Value;
export 'src/fscene/realize/ui_codecs.dart'
    show WidgetSlotBuilder, registerWidgetSlot, widgetSlotBuilder;
export 'package:scene/scene.dart' show diffScene, SceneDiff, NodeChange;
export 'package:scene/scene.dart' show SceneDocument;
export 'package:scene/scene.dart'
    show
        Attachment,
        AnimationClipResource,
        AnimationStateMachineResource,
        AnimationCurveLane,
        AnimationEventKey,
        AnimationInterpolation,
        AnimationKeyInterp,
        AnimationLoopMode,
        AnimationTrackData,
        AnimationTrackProperties,
        AnimationTrackSpec,
        AssetEnvironment,
        BoneMapResource,
        DiscreteCurveLane,
        DiscreteKey,
        FrameRate,
        KeyframedTrackData,
        KeyTangent,
        MachineCondition,
        MachineParameter,
        MachineState,
        MachineTransition,
        RotationCurveLane,
        RotationKey,
        SampledTrackData,
        ScalarCurveLane,
        ScalarKey,
        SequenceAnchorException,
        SequenceBlock,
        SequenceBlockKinds,
        SequenceBlockLoop,
        SequenceBlockTrack,
        SequenceCue,
        SequenceCurveTrack,
        SequenceMarker,
        SequenceMarkerKind,
        SequenceOutput,
        SequenceResource,
        SequenceRole,
        SequenceRoleKinds,
        SequenceSkipPolicy,
        SequenceTime,
        SequenceTrack,
        SequenceWord,
        resolveSequenceTimes,
        sequenceContentEnd,
        sequenceDuration,
        validateSequence,
        BoundsSpec,
        ComponentSpec,
        ConstantEnvironment,
        CuboidGeometrySpec,
        EmptyEnvironment,
        EnvironmentResource,
        EnvironmentSkySpec,
        EnvironmentSpec,
        FmatSkySpec,
        GeometryResource,
        GradientSkySpec,
        IcosphereGeometrySpec,
        LoadPolicy,
        MaterialResource,
        MatrixTransform,
        NodeSpec,
        PayloadEncoding,
        PayloadSpec,
        PhysicalSkySpec,
        PlaneGeometrySpec,
        PrefabInstanceSpec,
        ProceduralGeometry,
        PropertyOverride,
        RenderTextureResource,
        RenderViewSpec,
        ResourceSpec,
        SkinSpec,
        SkyEnvironmentSpec,
        SkySourceSpec,
        SkyboxSpec,
        SphereGeometrySpec,
        StageMetadata,
        StudioEnvironment,
        SunLightSpec,
        TextureResource,
        TorusGeometrySpec,
        TransformSpec,
        TrsTransform;
