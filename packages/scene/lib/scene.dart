/// The engine-agnostic scene document core.
///
/// The `.fscene` document model with stable ids, JSON and binary
/// serialization, prefab composition, and structural diffing. Pure Dart,
/// renderers (flutter_scene), editors, and servers all build on it; nothing
/// here touches a GPU or the Flutter SDK.
library;

export 'src/id.dart'
    show decodeBase32, DocumentId, encodeBase32, IdAllocator, LocalId;
export 'src/specs.dart'
    show
        AnimationClipResource,
        AnimationCurveLane,
        AnimationEventKey,
        AnimationInterpolation,
        AnimationKeyInterp,
        AnimationLoopMode,
        AnimationTrackData,
        AnimationTrackProperties,
        AnimationTrackSpec,
        AnimationStateMachineResource,
        AssetEnvironment,
        Attachment,
        BoneMapResource,
        BoundsSpec,
        ComponentSpec,
        ConstantEnvironment,
        CuboidGeometrySpec,
        DiscreteCurveLane,
        DiscreteKey,
        EmptyEnvironment,
        EnvironmentEffectsSpec,
        EnvironmentResource,
        EnvironmentSkySpec,
        EnvironmentSpec,
        FmatSkySpec,
        FrameRate,
        GeometryResource,
        GradientSkySpec,
        IcosphereGeometrySpec,
        KeyframedTrackData,
        KeyTangent,
        LoadPolicy,
        MachineCondition,
        MachineParameter,
        MachineState,
        MachineTransition,
        MaterialResource,
        MatrixTransform,
        MorphTargetsSpec,
        NodeSpec,
        EditorCameraSpec,
        EditorStateSpec,
        PayloadEncoding,
        PayloadEnvironment,
        PayloadSpec,
        PhysicalSkySpec,
        PlaneGeometrySpec,
        MemberComponent,
        PrefabInstanceSpec,
        ProceduralGeometry,
        PropertyOverride,
        remapAnimationClip,
        remapStateMachine,
        RenderTextureResource,
        RenderViewSpec,
        ResourceSpec,
        RotationCurveLane,
        RotationKey,
        SampledTrackData,
        ScalarCurveLane,
        ScalarKey,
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
        SkinSpec,
        SkyboxSpec,
        SkyEnvironmentSpec,
        SkySourceSpec,
        SphereGeometrySpec,
        StageMetadata,
        StudioEnvironment,
        SunLightSpec,
        TextureResource,
        TorusGeometrySpec,
        TransformSpec,
        TrsTransform;
export 'src/scene_document.dart'
    show SceneDocument, UnknownChunk, currentFsceneVersion;
export 'src/sequence.dart'
    show
        SequenceAnchorException,
        remapSequence,
        resolveSequenceTimes,
        sequenceContentEnd,
        sequenceDuration,
        validateSequence;
export 'src/property_value.dart'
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
export 'src/diff.dart' show diffScene, NodeChange, SceneDiff;
export 'src/log.dart' show sceneLog;
export 'src/mesh_grid_split.dart'
    show
        MeshGridCell,
        applyMeshSplitHints,
        countResourceReferences,
        documentWorldMatrix,
        isPayloadReferenced,
        splitTriangleMeshByGrid,
        splittableVertexLayouts;
export 'src/binary/fsceneb.dart'
    show
        FscenebFormatException,
        kFscenebVersion,
        readFsceneb,
        readFscenebDeferred,
        writeFsceneb;
export 'src/json/fscene_json.dart'
    show
        decodeDocument,
        decodeSequence,
        encodeDocument,
        encodeSequence,
        encodeNode,
        encodeResource,
        encodeSkySource,
        encodeStage,
        FsceneFormatException,
        FsceneMigration,
        FsceneUnsupportedFeatureException,
        FsceneVersionException,
        migrateFscene,
        readFscene,
        supportedFeatures,
        writeFscene;
export 'src/json/canonical.dart' show canonicalJson, FsceneEncodeException;
export 'src/json/jsonc.dart' show stripJsonc;
export 'src/json/property_json.dart'
    show decodePropertyValue, encodePropertyValue, IdTokenResolver;
export 'src/compose/compose.dart'
    show
        applyPrefabOverride,
        AsyncPrefabLoader,
        buildExternalClipRef,
        composeScene,
        composeSceneAsync,
        externalClipRef,
        PrefabMemberOrigin,
        PrefabOverrideAspect,
        prefabOverrideAspect,
        PrefabResolver;

// Physics is an optional contract, exported from `package:scene/physics.dart`.
