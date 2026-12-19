/// The largest side a search asks for.
const int kTextureSizeSearchMax = 8192;

/// The smallest side a search asks for. A backend that refuses even this is
/// refusing something other than the size.
const int kTextureSizeSearchMin = 2048;

/// What a search's result is rounded down to.
const int kTextureSizeSearchStep = 256;

/// Finds the largest texture side a backend takes by trying sizes, for a
/// backend that does not report it. [accepts] says whether a texture of that
/// side can be made.
///
/// Asks once where [kTextureSizeSearchMax] is accepted, and answers that for
/// anything larger. Below it the answer is rounded down, so it is always a
/// side that was accepted, except that [kTextureSizeSearchMax] stands where
/// [kTextureSizeSearchMin] is refused.
int searchMaxTextureSize(bool Function(int side) accepts) {
  if (accepts(kTextureSizeSearchMax) || !accepts(kTextureSizeSearchMin)) {
    return kTextureSizeSearchMax;
  }
  var accepted = kTextureSizeSearchMin ~/ kTextureSizeSearchStep;
  var refused = kTextureSizeSearchMax ~/ kTextureSizeSearchStep;
  while (refused - accepted > 1) {
    final middle = (accepted + refused) ~/ 2;
    if (accepts(middle * kTextureSizeSearchStep)) {
      accepted = middle;
    } else {
      refused = middle;
    }
  }
  return accepted * kTextureSizeSearchStep;
}
