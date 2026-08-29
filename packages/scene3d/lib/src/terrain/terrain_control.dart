/// The terrain control map, one packed uint32 per sample.
///
/// The packing follows the field order below, chosen so a texel always
/// carries a valid base layer. "No layer" is unrepresentable, which removes
/// the unpainted-renders-black failure class outright; an unpainted texel is
/// a valid autoshaded texel instead.
///
/// Bits, low to high.
/// - 0..4    base layer id (0..31)
/// - 5..9    overlay layer id (0..31)
/// - 10..17  blend, the overlay's weight (0 = all base, 255 = all overlay)
/// - 18..21  uv rotation step (16 steps of a quarter turn each way)
/// - 22..24  uv scale step (8 steps)
/// - 25      hole
/// - 26      autoshader (slope/height rules pick the layers, paint clears it)
/// - 27..31  reserved
library;

const int _kBaseShift = 0;
const int _kOverlayShift = 5;
const int _kBlendShift = 10;
const int _kUvRotationShift = 18;
const int _kUvScaleShift = 22;
const int _kHoleBit = 1 << 25;
const int _kAutoshaderBit = 1 << 26;

const int _kLayerMask = 0x1f;
const int _kBlendMask = 0xff;
const int _kUvRotationMask = 0xf;
const int _kUvScaleMask = 0x7;

/// The value an untouched control texel holds, layer 0 with the autoshader
/// deciding what actually renders there.
/// {@category Terrain}
const int kDefaultControl = _kAutoshaderBit;

/// Packs a control texel.
/// {@category Terrain}
int encodeControl({
  int base = 0,
  int overlay = 0,
  int blend = 0,
  int uvRotation = 0,
  int uvScale = 0,
  bool hole = false,
  bool autoshader = false,
}) =>
    ((base & _kLayerMask) << _kBaseShift) |
    ((overlay & _kLayerMask) << _kOverlayShift) |
    ((blend & _kBlendMask) << _kBlendShift) |
    ((uvRotation & _kUvRotationMask) << _kUvRotationShift) |
    ((uvScale & _kUvScaleMask) << _kUvScaleShift) |
    (hole ? _kHoleBit : 0) |
    (autoshader ? _kAutoshaderBit : 0);

/// The base layer id of [control].
/// {@category Terrain}
int controlBase(int control) => (control >> _kBaseShift) & _kLayerMask;

/// The overlay layer id of [control].
/// {@category Terrain}
int controlOverlay(int control) => (control >> _kOverlayShift) & _kLayerMask;

/// The overlay weight of [control], 0 (all base) to 255 (all overlay).
/// {@category Terrain}
int controlBlend(int control) => (control >> _kBlendShift) & _kBlendMask;

/// The uv rotation step of [control].
/// {@category Terrain}
int controlUvRotation(int control) =>
    (control >> _kUvRotationShift) & _kUvRotationMask;

/// The uv scale step of [control].
/// {@category Terrain}
int controlUvScale(int control) => (control >> _kUvScaleShift) & _kUvScaleMask;

/// Whether [control] is a hole.
/// {@category Terrain}
bool controlHole(int control) => control & _kHoleBit != 0;

/// Whether the autoshader picks this texel's layers.
/// {@category Terrain}
bool controlAutoshader(int control) => control & _kAutoshaderBit != 0;

/// [control] with its base layer id replaced.
/// {@category Terrain}
int controlWithBase(int control, int base) =>
    (control & ~(_kLayerMask << _kBaseShift)) |
    ((base & _kLayerMask) << _kBaseShift);

/// [control] with its overlay layer id replaced.
/// {@category Terrain}
int controlWithOverlay(int control, int overlay) =>
    (control & ~(_kLayerMask << _kOverlayShift)) |
    ((overlay & _kLayerMask) << _kOverlayShift);

/// [control] with its blend replaced.
/// {@category Terrain}
int controlWithBlend(int control, int blend) =>
    (control & ~(_kBlendMask << _kBlendShift)) |
    ((blend.clamp(0, 255)) << _kBlendShift);

/// [control] with its uv rotation step replaced.
/// {@category Terrain}
int controlWithUvRotation(int control, int step) =>
    (control & ~(_kUvRotationMask << _kUvRotationShift)) |
    ((step & _kUvRotationMask) << _kUvRotationShift);

/// [control] with its uv scale step replaced.
/// {@category Terrain}
int controlWithUvScale(int control, int step) =>
    (control & ~(_kUvScaleMask << _kUvScaleShift)) |
    ((step & _kUvScaleMask) << _kUvScaleShift);

/// [control] with the hole bit set or cleared.
/// {@category Terrain}
int controlWithHole(int control, bool hole) =>
    hole ? control | _kHoleBit : control & ~_kHoleBit;

/// [control] with the autoshader bit set or cleared.
/// {@category Terrain}
int controlWithAutoshader(int control, bool autoshader) =>
    autoshader ? control | _kAutoshaderBit : control & ~_kAutoshaderBit;

/// The weight of [layer] in [control], 0..255 across base and overlay.
/// {@category Terrain}
int controlLayerWeight(int control, int layer) {
  var weight = 0;
  if (controlBase(control) == layer) weight += 255 - controlBlend(control);
  if (controlOverlay(control) == layer) weight += controlBlend(control);
  return weight;
}
