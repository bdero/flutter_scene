# Third-party notices

## Draco

The Draco mesh decompression support under
`lib/src/importer/src/gltf/draco/` is a Dart port structurally derived from
[draco.js](https://github.com/mrdoob/draco.js), licensed under the Apache
License, Version 2.0, itself a port of
[Draco](https://github.com/google/draco), Copyright 2016 The Draco Authors,
licensed under the same terms. You may obtain a copy of the license at
<http://www.apache.org/licenses/LICENSE-2.0>.

## Basis Universal

The Basis Universal (UASTC/ETC1S) decoding and transcoding support under
`lib/src/texture/basisu/` is a Dart port of tables and unpacking and block
conversion logic, and the ETC1S encoder under `lib/src/texture/basisu/encode/`
follows its bitstream writer, codebook ordering, quality scale and
rate-distortion thresholds, from
[basis_universal](https://github.com/BinomialLLC/basis_universal),
Copyright (C) 2019-2024 Binomial LLC, licensed under the Apache License,
Version 2.0. You may obtain a copy of the license at
<http://www.apache.org/licenses/LICENSE-2.0>.

## Glyph curve encoding

The curve lane's glyph encoding (`lib/src/text/glyph_curves.dart`: row
bands, the descending and ascending curve lists, the split that minimizes the
longer walk, and curves packed with shared endpoints) and the half-pixel
dilation in `shaders/flutter_scene_canvas_glyph.vert` are ported from
HarfBuzz's GPU glyph renderer (`libharfbuzz-gpu`, `src/hb-gpu-draw.cc` and
`src/hb-gpu-vertex.glsl`, release 14.6.0), Copyright (C) 2026 Behdad
Esfahbod, under these terms:

> Permission is hereby granted, without written agreement and without
> license or royalty fees, to use, copy, modify, and distribute this
> software and its documentation for any purpose, provided that the
> above copyright notice and the following two paragraphs appear in
> all copies of this software.
>
> IN NO EVENT SHALL THE COPYRIGHT HOLDER BE LIABLE TO ANY PARTY FOR
> DIRECT, INDIRECT, SPECIAL, INCIDENTAL, OR CONSEQUENTIAL DAMAGES
> ARISING OUT OF THE USE OF THIS SOFTWARE AND ITS DOCUMENTATION, EVEN
> IF THE COPYRIGHT HOLDER HAS BEEN ADVISED OF THE POSSIBILITY OF SUCH
> DAMAGE.
>
> THE COPYRIGHT HOLDER SPECIFICALLY DISCLAIMS ANY WARRANTIES, INCLUDING,
> BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
> FITNESS FOR A PARTICULAR PURPOSE.  THE SOFTWARE PROVIDED HEREUNDER IS
> ON AN "AS IS" BASIS, AND THE COPYRIGHT HOLDER HAS NO OBLIGATION TO
> PROVIDE MAINTENANCE, SUPPORT, UPDATES, ENHANCEMENTS, OR MODIFICATIONS.

That encoding implements the band structure of the Slug algorithm by Eric
Lengyel ("GPU-Centered Font Rendering Directly from Glyph Outlines",
Journal of Computer Graphics Techniques, 2017;
<https://github.com/EricLengyel/Slug>). The coverage in
`shaders/flutter_scene_canvas_glyph.frag` integrates each curve's area over
the pixel's footprint in closed form, the box-filtered winding number of
Matt DesLauriers' Windfoil (arXiv 2610.02468, 2026).

## Color glyph painting

The color glyph program (`lib/src/text/color_glyphs.dart`: one op stream per
glyph of solid and gradient layers clipped by glyph outlines and of group
pushes and pops, interpreted per pixel by
`shaders/flutter_scene_canvas_color_glyph.frag` with a fixed-depth group
stack) follows HarfBuzz's GPU paint renderer (`src/hb-gpu-paint.hh`,
`src/hb-gpu-paint.cc` and `src/hb-gpu-paint-fragment.glsl`, release 14.6.0),
and its composite modes and premultiplied color-line evaluation follow
HarfBuzz's rasterizer (`src/hb-raster-image.cc` and `src/hb-raster-paint.cc`),
Copyright (C) 2026 Behdad Esfahbod, under the terms quoted in Glyph curve
encoding above.

## Exact-area accumulator

The signed-area accumulator in `lib/src/text/glyph_raster.dart` is ported
from [font-rs](https://github.com/raphlinus/font-rs) (`src/raster.rs`),
Copyright 2015 Google Inc., licensed under the Apache License, Version 2.0.
You may obtain a copy of the license at
<http://www.apache.org/licenses/LICENSE-2.0>.

## Polygon triangulation

`lib/src/canvas/earcut.dart` is ported from
[earcut](https://github.com/mapbox/earcut) 2.2.4, Copyright (c) 2016,
Mapbox, under the ISC License:

> Permission to use, copy, modify, and/or distribute this software for any
> purpose with or without fee is hereby granted, provided that the above
> copyright notice and this permission notice appear in all copies.
>
> THE SOFTWARE IS PROVIDED "AS IS" AND ISC DISCLAIMS ALL WARRANTIES WITH
> REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY
> AND FITNESS. IN NO EVENT SHALL ISC BE LIABLE FOR ANY SPECIAL, DIRECT,
> INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM
> LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE
> OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR
> PERFORMANCE OF THIS SOFTWARE.

## Text gamma

The coverage correction in `shaders/text_gamma.glsl` follows the
luminance-keyed text gamma model of [Skia](https://skia.org)
(`src/core/SkMaskGamma.cpp`): coverage remapped so a blend in encoded
color matches the linear-light blend against a background of the opposite
luminance, with a contrast term that tapers as the text nears white. Skia is
Copyright 2011 Google Inc., licensed under the BSD 3-Clause License.
