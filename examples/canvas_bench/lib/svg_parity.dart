// SVG documents for the parity checks, each 256 pixels square, and the
// bytes loader the reference renderer reads compiled drawings through.

import 'dart:typed_data';

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:vector_graphics/vector_graphics.dart' show BytesLoader;

/// Hands compiled drawing bytes to `vg.loadPicture`.
class SvgBytes extends BytesLoader {
  const SvgBytes(this.bytes);

  final Uint8List bytes;

  @override
  Future<ByteData> loadBytes(BuildContext? context) async =>
      ByteData.sublistView(bytes);
}

const String _open =
    '<svg xmlns="http://www.w3.org/2000/svg" '
    'xmlns:xlink="http://www.w3.org/1999/xlink" width="256" height="256" '
    'viewBox="0 0 256 256">';

/// Fills, strokes with each join and cap, dashes, fill rules and curves.
const String svgShapes = '''$_open
  <rect x="8" y="8" width="70" height="50" rx="10" fill="#e04040"/>
  <circle cx="128" cy="34" r="26" fill="#40a0e0" stroke="#ffffff"
    stroke-width="4"/>
  <ellipse cx="210" cy="34" rx="36" ry="20" fill="none" stroke="#f0c020"
    stroke-width="6" stroke-dasharray="14 6"/>
  <path d="M10 90 C 40 60, 80 120, 120 90 S 200 60, 240 90" fill="none"
    stroke="#80e080" stroke-width="5" stroke-linecap="round"/>
  <polyline points="10,140 40,110 70,140 100,110 130,140" fill="none"
    stroke="#c080ff" stroke-width="8"/>
  <polyline points="140,140 170,110 200,140 230,110" fill="none"
    stroke="#ff80c0" stroke-width="8" stroke-linejoin="round"
    stroke-linecap="square"/>
  <path fill-rule="evenodd" fill="#30c0a0"
    d="M20 160 h80 v80 h-80 z M40 180 h40 v40 h-40 z"/>
  <path d="M128 160 L 158 240 L 98 190 L 158 190 L 98 240 Z"
    fill="#ffa040"/>
  <path d="M180 170 Q 210 140 240 170 T 240 230" fill="none"
    stroke="#ffffff" stroke-width="1"/>
  <line x1="180" y1="250" x2="250" y2="210" stroke="#ffff00"/>
  <rect x="180" y="180" width="30" height="30" fill="#4060ff"
    fill-opacity="0.5"/>
</svg>''';

/// Linear and radial gradients in both unit spaces, a focal point, a
/// transformed and repeating radial one, and a gradient stroke.
const String svgGradients = '''$_open
  <defs>
    <linearGradient id="lin" x1="0" y1="0" x2="1" y2="0">
      <stop offset="0" stop-color="#ff0000"/>
      <stop offset="0.5" stop-color="#ffff00"/>
      <stop offset="1" stop-color="#0000ff"/>
    </linearGradient>
    <linearGradient id="reflect" gradientUnits="userSpaceOnUse" x1="140"
      y1="10" x2="170" y2="40" spreadMethod="reflect">
      <stop offset="0" stop-color="#00ff80"/>
      <stop offset="1" stop-color="#8000ff"/>
    </linearGradient>
    <radialGradient id="rad" cx="0.5" cy="0.5" r="0.5">
      <stop offset="0" stop-color="#ffffff"/>
      <stop offset="1" stop-color="#0060ff" stop-opacity="0.2"/>
    </radialGradient>
    <radialGradient id="focal" cx="0.5" cy="0.5" r="0.5" fx="0.3" fy="0.3">
      <stop offset="0" stop-color="#ffe0a0"/>
      <stop offset="1" stop-color="#a02000"/>
    </radialGradient>
    <radialGradient id="turned" gradientUnits="userSpaceOnUse" cx="194"
      cy="200" r="24" spreadMethod="repeat"
      gradientTransform="translate(194 200) rotate(25) scale(1.6 0.6) translate(-194 -200)">
      <stop offset="0" stop-color="#ff40ff"/>
      <stop offset="1" stop-color="#40ffff"/>
    </radialGradient>
  </defs>
  <rect x="8" y="8" width="120" height="60" fill="url(#lin)"/>
  <rect x="136" y="8" width="112" height="70" fill="url(#reflect)"/>
  <ellipse cx="68" cy="125" rx="60" ry="38" fill="url(#rad)"/>
  <circle cx="190" cy="125" r="42" fill="url(#focal)"/>
  <path d="M15 180 L 115 180 L 115 245 L 15 245 Z" fill="none"
    stroke="url(#lin)" stroke-width="10"/>
  <rect x="140" y="172" width="108" height="76" fill="url(#turned)"/>
</svg>''';

/// Nested clip paths, a luminance mask, translucent groups and a pattern.
const String svgLayers = '''$_open
  <defs>
    <clipPath id="circle"><circle cx="64" cy="64" r="48"/></clipPath>
    <clipPath id="triangle"><path d="M64 20 L 110 100 L 18 100 Z"/></clipPath>
    <mask id="mask">
      <rect x="136" y="8" width="112" height="112" fill="#808080"/>
      <circle cx="192" cy="64" r="40" fill="#ffffff"/>
    </mask>
    <pattern id="dots" width="16" height="16" patternUnits="userSpaceOnUse">
      <rect width="8" height="8" fill="#ffcc00"/>
      <circle cx="12" cy="12" r="3" fill="#00ccff"/>
    </pattern>
  </defs>
  <g clip-path="url(#circle)">
    <rect width="128" height="128" fill="#e04060"/>
    <g clip-path="url(#triangle)">
      <rect width="128" height="128" fill="#40e060"/>
    </g>
  </g>
  <rect x="136" y="8" width="112" height="112" fill="#2080ff"
    mask="url(#mask)"/>
  <g opacity="0.5">
    <circle cx="40" cy="170" r="34" fill="#ff4040"/>
    <circle cx="80" cy="170" r="34" fill="#4040ff"/>
  </g>
  <rect x="136" y="136" width="112" height="112" fill="url(#dots)"/>
  <g opacity="0.6">
    <rect x="10" y="215" width="110" height="32" fill="#f0f0f0"/>
  </g>
</svg>''';

/// Two placements of an embedded image, given as a PNG data URI.
String svgImage(String pngBase64) =>
    '''$_open
  <image x="16" y="16" width="96" height="96"
    xlink:href="data:image/png;base64,$pngBase64"/>
  <image x="140" y="140" width="80" height="80" transform="rotate(15 180 180)"
    xlink:href="data:image/png;base64,$pngBase64"/>
</svg>''';
