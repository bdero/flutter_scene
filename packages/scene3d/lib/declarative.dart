/// The retained half of a declarative scene layer, with no UI framework.
///
/// A UI framework binding describes a scene as a tree of its own elements
/// (widgets, components) and forwards each element's lifecycle to a binding
/// here, which owns the engine [Node] and writes only what changed. The
/// Flutter widgets in `package:flutter_scene` are built this way, and a
/// binding for another framework needs nothing else from the engine.
///
/// The props and sources an app passes to those elements
/// ([SceneAnimationSpec], [SceneModelSource], [SceneNodeController]) are
/// also exported from `scene.dart`.
library;

import 'src/node.dart' show Node;

export 'src/declarative/scene_model_binding.dart'
    show
        AssetModelSource,
        MemoryModelSource,
        SceneAnimationSpec,
        SceneModelBinding,
        SceneModelProps,
        SceneModelSource;
export 'src/view/anchor_placement.dart' show isAnchorOccluded, placeAnchor;
export 'src/view/view_placement.dart' show ViewPlacement;
export 'src/declarative/stage_binding.dart'
    show StageBackdrop, StageBinding, StageProps;
export 'src/declarative/scene_node_binding.dart'
    show
        SceneNodeBinding,
        SceneNodeController,
        SceneNodeHostBinding,
        SceneNodeProps;
