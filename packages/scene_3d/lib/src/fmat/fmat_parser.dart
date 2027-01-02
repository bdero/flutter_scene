// Parser for the `.fmat` custom-material format.
//
// A `.fmat` file has two top-level blocks: a `material { ... }` metadata block
// in a small JSON-like dialect, and a `fragment { ... }` block of verbatim
// GLSL. This file extracts the two blocks (brace-matching while skipping
// comments), lexes and parses the metadata dialect into a generic value tree,
// then builds and validates an [FmatDocument].

import 'package:scene_3d/src/fmat/fmat_ast.dart';
import 'package:scene_3d/src/fmat/fmat_emitter.dart'
    show engineFragmentSamplerCount;

/// Parses [source] into a validated [FmatDocument]. Throws [FmatException] on
/// any syntax or validation error.
FmatDocument parseFmat(String source, {String? fileName}) {
  final blocks = _extractBlocks(source, fileName);

  final material = blocks['material'];
  if (material == null) {
    throw FmatException(
      'Missing required `material { ... }` block.',
      fileName: fileName,
    );
  }
  // Exactly one code block: `fragment` for a surface material, `sky` for a
  // sky, `canvas` for a 2D material.
  final fragment = blocks['fragment'];
  final sky = blocks['sky'];
  final canvas = blocks['canvas'];
  final bodies = [fragment, sky, canvas].nonNulls.toList();
  if (bodies.isEmpty) {
    throw FmatException(
      'Missing required `fragment { ... }`, `sky { ... }` or '
      '`canvas { ... }` block.',
      fileName: fileName,
    );
  }
  if (bodies.length > 1) {
    throw FmatException(
      'A `.fmat` has one of a `fragment`, a `sky` or a `canvas` block.',
      fileName: fileName,
      line: bodies[1].startLine,
    );
  }
  final domain = sky != null
      ? FmatDomain.sky
      : canvas != null
      ? FmatDomain.canvas
      : FmatDomain.surface;
  final body = bodies.single;

  // The optional `vertex { }` block customizes the vertex stage. It is only
  // meaningful for a surface material (a sky owns its own vertex shader).
  final vertex = blocks['vertex'];
  if (vertex != null && domain == FmatDomain.canvas) {
    // TODO(canvas-material-vertex): a vertex hook limited to an offset, uv
    // and color in item space, run for the previous frame too.
    throw FmatException(
      'A `canvas` material cannot declare a `vertex { }` block yet.',
      fileName: fileName,
      line: vertex.startLine,
    );
  }
  if (vertex != null && domain == FmatDomain.sky) {
    throw FmatException(
      'A `sky` material cannot declare a `vertex { }` block; the engine owns '
      'the sky vertex shader.',
      fileName: fileName,
      line: vertex.startLine,
    );
  }

  final tokens = _Lexer(
    material.content,
    fileName,
    material.startLine,
  ).tokenize();
  final tree = _ValueParser(tokens, fileName).parseObjectBody();

  return _build(tree, domain, body, vertex, fileName);
}

// ---------------------------------------------------------------------------
// Block extraction.
// ---------------------------------------------------------------------------

class _Block {
  _Block(this.content, this.startLine);
  final String content;
  final int startLine;
}

/// Walks the top level of [source], returning each `keyword { ... }` block by
/// keyword. Brace matching skips `//` and `/* */` comments so braces inside
/// GLSL comments do not throw off the count.
Map<String, _Block> _extractBlocks(String source, String? fileName) {
  final blocks = <String, _Block>{};
  var i = 0;
  var line = 1;

  ({int i, int line}) skipTrivia(int i, int line) {
    while (i < source.length) {
      final c = source[i];
      if (c == '\n') {
        line++;
        i++;
      } else if (c == ' ' || c == '\t' || c == '\r') {
        i++;
      } else if (c == '/' && i + 1 < source.length && source[i + 1] == '/') {
        while (i < source.length && source[i] != '\n') {
          i++;
        }
      } else if (c == '/' && i + 1 < source.length && source[i + 1] == '*') {
        i += 2;
        while (i + 1 < source.length &&
            !(source[i] == '*' && source[i + 1] == '/')) {
          if (source[i] == '\n') line++;
          i++;
        }
        i += 2;
      } else {
        break;
      }
    }
    return (i: i, line: line);
  }

  while (true) {
    final t = skipTrivia(i, line);
    i = t.i;
    line = t.line;
    if (i >= source.length) break;

    // Read a keyword identifier.
    final keywordStart = i;
    while (i < source.length && _isIdentChar(source[i])) {
      i++;
    }
    if (i == keywordStart) {
      throw FmatException(
        'Expected a top-level block keyword (`material`, `fragment`, or '
        '`sky`).',
        fileName: fileName,
        line: line,
      );
    }
    final keyword = source.substring(keywordStart, i);

    final t2 = skipTrivia(i, line);
    i = t2.i;
    line = t2.line;
    if (i >= source.length || source[i] != '{') {
      throw FmatException(
        'Expected `{` after `$keyword`.',
        fileName: fileName,
        line: line,
      );
    }

    // Capture the brace-matched content.
    i++; // past '{'
    final contentStartLine = line;
    final contentStart = i;
    var depth = 1;
    while (i < source.length && depth > 0) {
      final c = source[i];
      if (c == '\n') {
        line++;
        i++;
      } else if (c == '/' && i + 1 < source.length && source[i + 1] == '/') {
        while (i < source.length && source[i] != '\n') {
          i++;
        }
      } else if (c == '/' && i + 1 < source.length && source[i + 1] == '*') {
        i += 2;
        while (i + 1 < source.length &&
            !(source[i] == '*' && source[i + 1] == '/')) {
          if (source[i] == '\n') line++;
          i++;
        }
        i += 2;
      } else {
        if (c == '{') depth++;
        if (c == '}') depth--;
        i++;
      }
    }
    if (depth != 0) {
      throw FmatException(
        'Unterminated `$keyword { ... }` block.',
        fileName: fileName,
        line: contentStartLine,
      );
    }
    final content = source.substring(contentStart, i - 1);
    if (blocks.containsKey(keyword)) {
      throw FmatException(
        'Duplicate `$keyword` block.',
        fileName: fileName,
        line: contentStartLine,
      );
    }
    blocks[keyword] = _Block(content, contentStartLine);
  }

  return blocks;
}

bool _isIdentChar(String c) {
  final u = c.codeUnitAt(0);
  return (u >= 0x30 && u <= 0x39) || // 0-9
      (u >= 0x41 && u <= 0x5A) || // A-Z
      (u >= 0x61 && u <= 0x7A) || // a-z
      u == 0x5F; // _
}

bool _isIdentStart(String c) {
  final u = c.codeUnitAt(0);
  return (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || u == 0x5F;
}

// ---------------------------------------------------------------------------
// Lexer for the metadata dialect.
// ---------------------------------------------------------------------------

enum _Tok {
  lbrace,
  rbrace,
  lbracket,
  rbracket,
  lparen,
  rparen,
  colon,
  comma,
  ident,
  number,
  string,
  eof,
}

class _Token {
  _Token(this.type, this.value, this.line);
  final _Tok type;
  final Object? value;
  final int line;
}

class _Lexer {
  _Lexer(this.source, this.fileName, this.baseLine);
  final String source;
  final String? fileName;
  final int baseLine;

  int _i = 0;
  int _line = 0; // newlines seen within the content

  int get _reportLine => baseLine + _line;

  List<_Token> tokenize() {
    final tokens = <_Token>[];
    while (true) {
      _skipTrivia();
      if (_i >= source.length) {
        tokens.add(_Token(_Tok.eof, null, _reportLine));
        return tokens;
      }
      final c = source[_i];
      final single = _singleCharToken(c);
      if (single != null) {
        tokens.add(_Token(single, c, _reportLine));
        _i++;
      } else if (c == '"') {
        tokens.add(_lexString());
      } else if (c == '-' || _isDigit(c)) {
        tokens.add(_lexNumber());
      } else if (_isIdentStart(c)) {
        tokens.add(_lexIdent());
      } else {
        throw FmatException(
          'Unexpected character `$c`.',
          fileName: fileName,
          line: _reportLine,
        );
      }
    }
  }

  _Tok? _singleCharToken(String c) => switch (c) {
    '{' => _Tok.lbrace,
    '}' => _Tok.rbrace,
    '[' => _Tok.lbracket,
    ']' => _Tok.rbracket,
    '(' => _Tok.lparen,
    ')' => _Tok.rparen,
    ':' => _Tok.colon,
    ',' => _Tok.comma,
    _ => null,
  };

  void _skipTrivia() {
    while (_i < source.length) {
      final c = source[_i];
      if (c == '\n') {
        _line++;
        _i++;
      } else if (c == ' ' || c == '\t' || c == '\r') {
        _i++;
      } else if (c == '/' && _i + 1 < source.length && source[_i + 1] == '/') {
        while (_i < source.length && source[_i] != '\n') {
          _i++;
        }
      } else if (c == '/' && _i + 1 < source.length && source[_i + 1] == '*') {
        _i += 2;
        while (_i + 1 < source.length &&
            !(source[_i] == '*' && source[_i + 1] == '/')) {
          if (source[_i] == '\n') _line++;
          _i++;
        }
        _i += 2;
      } else {
        break;
      }
    }
  }

  _Token _lexString() {
    final startLine = _reportLine;
    _i++; // opening quote
    final sb = StringBuffer();
    while (_i < source.length && source[_i] != '"') {
      if (source[_i] == '\n') {
        throw FmatException(
          'Unterminated string.',
          fileName: fileName,
          line: startLine,
        );
      }
      sb.write(source[_i]);
      _i++;
    }
    if (_i >= source.length) {
      throw FmatException(
        'Unterminated string.',
        fileName: fileName,
        line: startLine,
      );
    }
    _i++; // closing quote
    return _Token(_Tok.string, sb.toString(), startLine);
  }

  _Token _lexNumber() {
    final startLine = _reportLine;
    final start = _i;
    if (source[_i] == '-') _i++;
    while (_i < source.length && _isDigit(source[_i])) {
      _i++;
    }
    var isDouble = false;
    if (_i < source.length && source[_i] == '.') {
      isDouble = true;
      _i++;
      while (_i < source.length && _isDigit(source[_i])) {
        _i++;
      }
    }
    final text = source.substring(start, _i);
    final num value = isDouble ? double.parse(text) : int.parse(text);
    return _Token(_Tok.number, value, startLine);
  }

  _Token _lexIdent() {
    final startLine = _reportLine;
    final start = _i;
    while (_i < source.length && _isIdentChar(source[_i])) {
      _i++;
    }
    return _Token(_Tok.ident, source.substring(start, _i), startLine);
  }

  bool _isDigit(String c) {
    final u = c.codeUnitAt(0);
    return u >= 0x30 && u <= 0x39;
  }
}

// ---------------------------------------------------------------------------
// Generic value tree.
// ---------------------------------------------------------------------------

/// A bare identifier in the metadata dialect (an enum value or a type name).
class _Ident {
  _Ident(this.name, this.line);
  final String name;
  final int line;
}

/// A function-call value, e.g. `range(0, 1, 0.01)`.
class _Call {
  _Call(this.name, this.args, this.line);
  final String name;
  final List<Object?> args;
  final int line;
}

class _ValueParser {
  _ValueParser(this.tokens, this.fileName);
  final List<_Token> tokens;
  final String? fileName;
  int _p = 0;

  _Token get _cur => tokens[_p];
  _Token _advance() => tokens[_p++];

  _Token _expect(_Tok type, String what) {
    if (_cur.type != type) {
      throw FmatException(
        'Expected $what.',
        fileName: fileName,
        line: _cur.line,
      );
    }
    return _advance();
  }

  /// Parses the body of an object (no surrounding braces): `key : value`
  /// pairs separated by commas, with an optional trailing comma. Used for the
  /// top-level material block content.
  Map<String, Object?> parseObjectBody() {
    final map = _parsePairsUntil(_Tok.eof);
    _expect(_Tok.eof, 'end of the material block');
    return map;
  }

  Map<String, Object?> _parsePairsUntil(_Tok terminator) {
    final map = <String, Object?>{};
    while (_cur.type != terminator) {
      if (_cur.type != _Tok.ident && _cur.type != _Tok.string) {
        throw FmatException(
          'Expected a key.',
          fileName: fileName,
          line: _cur.line,
        );
      }
      final key = _advance().value as String;
      if (map.containsKey(key)) {
        throw FmatException(
          'Duplicate key `$key`.',
          fileName: fileName,
          line: _cur.line,
        );
      }
      _expect(_Tok.colon, '`:` after `$key`');
      map[key] = _parseValue();
      if (_cur.type == _Tok.comma) {
        _advance();
      } else {
        break;
      }
    }
    return map;
  }

  Object? _parseValue() {
    final t = _cur;
    switch (t.type) {
      case _Tok.string:
        _advance();
        return t.value;
      case _Tok.number:
        _advance();
        return t.value;
      case _Tok.lbrace:
        _advance();
        final map = _parsePairsUntil(_Tok.rbrace);
        _expect(_Tok.rbrace, '`}`');
        return map;
      case _Tok.lbracket:
        return _parseArray();
      case _Tok.ident:
        _advance();
        if (t.value == 'true') return true;
        if (t.value == 'false') return false;
        if (_cur.type == _Tok.lparen) {
          return _parseCall(t.value as String, t.line);
        }
        return _Ident(t.value as String, t.line);
      default:
        throw FmatException(
          'Expected a value.',
          fileName: fileName,
          line: t.line,
        );
    }
  }

  List<Object?> _parseArray() {
    _expect(_Tok.lbracket, '`[`');
    final list = <Object?>[];
    while (_cur.type != _Tok.rbracket) {
      list.add(_parseValue());
      if (_cur.type == _Tok.comma) {
        _advance();
      } else {
        break;
      }
    }
    _expect(_Tok.rbracket, '`]`');
    return list;
  }

  _Call _parseCall(String name, int line) {
    _expect(_Tok.lparen, '`(`');
    final args = <Object?>[];
    while (_cur.type != _Tok.rparen) {
      args.add(_parseValue());
      if (_cur.type == _Tok.comma) {
        _advance();
      } else {
        break;
      }
    }
    _expect(_Tok.rparen, '`)`');
    return _Call(name, args, line);
  }
}

// ---------------------------------------------------------------------------
// AST builder + validation.
// ---------------------------------------------------------------------------

const _reservedNames = <String>{
  'glyph_data',
  'frag_info',
  'FragInfo',
  'frag_color',
  'v_position',
  'v_normal',
  'v_viewvector',
  'v_texture_coords',
  'v_texture_coords_1',
  'v_color',
  'v_ray',
  'Sky',
  'prefiltered_radiance',
  'brdf_lut',
  'shadow_map',
  'MaterialInputs',
  'VertexInputs',
  'vertex',
  'material',
  'material_params',
  'MaterialParams',
  'Surface',
  'Vertex',
  'frame_info',
  'FrameInfo',
  'VertexKeepAlive',
  'vertex_keep_alive',
  'keep_alive',
  'EvaluateLighting',
  'InitMaterialInputs',
  'PrepareMaterial',
  'GetWorldPosition',
  'GetWorldNormal',
  'GetViewDirection',
  'GetUV0',
  'GetVertexColor',
  'main',
};

FmatDocument _build(
  Map<String, Object?> tree,
  FmatDomain domain,
  _Block body,
  _Block? vertex,
  String? fileName,
) {
  const knownKeys = {
    'name',
    'shading_model',
    'blending',
    'blend_equation',
    'culling',
    'depth_write',
    'effects_depth',
    'depth_test',
    'depth_layer',
    'render_order',
    'parameters',
    'varyings',
    'attributes',
    'instance_attributes',
    'requires',
    'engine_inputs',
    'scene_color_reach',
    'environment_lighting',
    'directional_light',
    'alpha_to_coverage',
    'alpha_hash',
    'writes_depth_override',
    'depth_normal_surface',
    'vertex_displaces_position',
    'text',
    'features',
    'draws',
    'world_passes',
  };
  for (final key in tree.keys) {
    if (!knownKeys.contains(key)) {
      throw FmatException('Unknown material key `$key`.', fileName: fileName);
    }
    if (domain == FmatDomain.canvas && !_canvasKeys.contains(key)) {
      throw FmatException(
        '`$key` does not apply to a `canvas` material, which takes '
        '${_canvasKeys.map((k) => '`$k`').join(', ')}.',
        fileName: fileName,
      );
    }
  }

  final name = tree['name'];
  if (name is! String || name.isEmpty) {
    throw FmatException(
      '`name` is required and must be a non-empty string.',
      fileName: fileName,
    );
  }

  final shadingModel = _enum<FmatShadingModel>(
    tree['shading_model'],
    FmatShadingModel.values,
    'shading_model',
    defaultValue: FmatShadingModel.lit,
    fileName: fileName,
  );
  final blending = _enum<FmatBlending>(
    tree['blending'],
    FmatBlending.values,
    'blending',
    defaultValue: FmatBlending.opaque,
    fileName: fileName,
  );
  final blendEquation = _parseBlendEquation(
    tree['blend_equation'],
    blending,
    fileName: fileName,
  );
  final culling = _enum<FmatCulling>(
    tree['culling'],
    FmatCulling.values,
    'culling',
    defaultValue: FmatCulling.back,
    fileName: fileName,
  );
  final depthWriteValue = tree['depth_write'];
  if (depthWriteValue != null && depthWriteValue is! bool) {
    throw FmatException('`depth_write` must be a boolean.', fileName: fileName);
  }
  final depthWrite = depthWriteValue as bool? ?? false;
  final effectsDepthValue = tree['effects_depth'];
  if (effectsDepthValue != null && effectsDepthValue is! bool) {
    throw FmatException(
      '`effects_depth` must be a boolean.',
      fileName: fileName,
    );
  }
  final effectsDepth = effectsDepthValue as bool? ?? false;
  if (effectsDepth && blending == FmatBlending.opaque) {
    throw FmatException(
      '`effects_depth` is for translucent materials; opaque ones already '
      'write depth.',
      fileName: fileName,
    );
  }

  final environmentLightingValue = tree['environment_lighting'];
  if (environmentLightingValue != null && environmentLightingValue is! bool) {
    throw FmatException(
      '`environment_lighting` must be a boolean.',
      fileName: fileName,
    );
  }
  final environmentLighting = environmentLightingValue as bool? ?? true;
  if (!environmentLighting && shadingModel != FmatShadingModel.lit) {
    throw FmatException(
      '`environment_lighting: false` is only supported with '
      '`shading_model: lit`.',
      fileName: fileName,
    );
  }

  final alphaToCoverageValue = tree['alpha_to_coverage'];
  if (alphaToCoverageValue != null && alphaToCoverageValue is! bool) {
    throw FmatException(
      '`alpha_to_coverage` must be a boolean.',
      fileName: fileName,
    );
  }
  final alphaToCoverage = alphaToCoverageValue as bool? ?? false;
  if (alphaToCoverage &&
      (blending != FmatBlending.opaque ||
          shadingModel == FmatShadingModel.shadowCatcher)) {
    throw FmatException(
      '`alpha_to_coverage` needs `blending: opaque`; blended materials '
      'already use their alpha.',
      fileName: fileName,
    );
  }

  final alphaHashValue = tree['alpha_hash'];
  if (alphaHashValue != null && alphaHashValue is! bool) {
    throw FmatException('`alpha_hash` must be a boolean.', fileName: fileName);
  }
  final alphaHash = alphaHashValue as bool? ?? false;
  if (alphaHash &&
      (blending != FmatBlending.opaque ||
          shadingModel == FmatShadingModel.shadowCatcher)) {
    throw FmatException(
      '`alpha_hash` needs `blending: opaque`; blended materials '
      'already use their alpha.',
      fileName: fileName,
    );
  }
  if (alphaHash && alphaToCoverage) {
    throw FmatException(
      '`alpha_hash` and `alpha_to_coverage` cannot both be true.',
      fileName: fileName,
    );
  }

  final writesDepthOverrideValue = tree['writes_depth_override'];
  if (writesDepthOverrideValue != null && writesDepthOverrideValue is! bool) {
    throw FmatException(
      '`writes_depth_override` must be a boolean.',
      fileName: fileName,
    );
  }
  final writesDepthOverride = writesDepthOverrideValue as bool? ?? false;

  final depthNormalSurfaceValue = tree['depth_normal_surface'];
  if (depthNormalSurfaceValue != null && depthNormalSurfaceValue is! bool) {
    throw FmatException(
      '`depth_normal_surface` must be a boolean.',
      fileName: fileName,
    );
  }
  final depthNormalSurface = depthNormalSurfaceValue as bool? ?? false;

  final vertexDisplacesPositionValue = tree['vertex_displaces_position'];
  if (vertexDisplacesPositionValue != null &&
      vertexDisplacesPositionValue is! bool) {
    throw FmatException(
      '`vertex_displaces_position` must be a boolean.',
      fileName: fileName,
    );
  }
  final vertexDisplacesPosition =
      vertexDisplacesPositionValue as bool? ?? (vertex != null);

  final textValue = tree['text'];
  if (textValue != null && textValue is! bool) {
    throw FmatException('`text` must be a boolean.', fileName: fileName);
  }
  final text = textValue as bool? ?? false;
  if (text) {
    if (domain != FmatDomain.surface ||
        shadingModel == FmatShadingModel.shadowCatcher) {
      throw FmatException(
        '`text` needs a surface material that is `lit`, `physical` or '
        '`unlit`.',
        fileName: fileName,
      );
    }
    // TODO(text-fmat-vertex): a text vertex stage for `vertex { }` blocks,
    // custom varyings and attributes, which glyph quads cannot feed today.
    if (vertex != null ||
        tree['varyings'] != null ||
        tree['attributes'] != null ||
        tree['instance_attributes'] != null) {
      throw FmatException(
        '`text` materials cannot declare a `vertex` block, `varyings`, '
        '`attributes` or `instance_attributes` yet, since glyph quads draw '
        'through the engine\'s text vertex stage.',
        fileName: fileName,
      );
    }
  }

  final directionalLightValue = tree['directional_light'];
  if (directionalLightValue != null && directionalLightValue is! bool) {
    throw FmatException(
      '`directional_light` must be a boolean.',
      fileName: fileName,
    );
  }
  final directionalLight = directionalLightValue as bool? ?? true;
  if (!directionalLight && shadingModel != FmatShadingModel.lit) {
    throw FmatException(
      '`directional_light: false` is only supported with '
      '`shading_model: lit`.',
      fileName: fileName,
    );
  }

  // `depth_test` picks the translucent pass's depth comparison. `always` is for
  // a projection volume whose own faces sit behind the surface it shades.
  final depthTestValue = tree['depth_test'];
  var depthTest = FmatDepthTest.lessEqual;
  if (depthTestValue != null) {
    final ident = depthTestValue is _Ident ? depthTestValue : null;
    final parsed = ident == null ? null : FmatDepthTest.fromToken(ident.name);
    if (parsed == null) {
      throw FmatException(
        '`depth_test` must be `less_equal` or `always`.',
        fileName: fileName,
        line: ident?.line,
      );
    }
    depthTest = parsed;
  }
  if (depthTest != FmatDepthTest.lessEqual && blending == FmatBlending.opaque) {
    throw FmatException(
      '`depth_test` applies to the translucent pass, so it needs '
      'a non-opaque `blending` mode.',
      fileName: fileName,
    );
  }

  // `depth_layer` orders this surface against coplanar ones (see
  // `Material.depthLayer`).
  final depthLayerValue = tree['depth_layer'];
  var depthLayer = 0;
  if (depthLayerValue != null) {
    if (depthLayerValue is! num ||
        depthLayerValue != depthLayerValue.roundToDouble() ||
        depthLayerValue.abs() > 8) {
      throw FmatException(
        '`depth_layer` must be a whole number from -8 to 8.',
        fileName: fileName,
      );
    }
    depthLayer = depthLayerValue.toInt();
  }

  // `render_order` sorts this material's draws within their pass (see
  // `Material.renderOrder`).
  final renderOrderValue = tree['render_order'];
  var renderOrder = 0.0;
  if (renderOrderValue != null) {
    if (renderOrderValue is! num || !renderOrderValue.isFinite) {
      throw FmatException(
        '`render_order` must be a number.',
        fileName: fileName,
      );
    }
    renderOrder = renderOrderValue.toDouble();
  }

  final features = _buildFeatures(tree['features'], fileName);
  final canvasDraws = _buildCanvasDraws(tree['draws'], domain, fileName);
  final worldPassesValue = tree['world_passes'];
  if (worldPassesValue != null &&
      (worldPassesValue is! bool || domain != FmatDomain.canvas)) {
    throw FmatException(
      '`world_passes` must be a boolean, on a `canvas` material.',
      fileName: fileName,
    );
  }
  final parameters = [
    ..._buildParameters(tree['parameters'], fileName),
    // Last, so adding a feature never moves a declared parameter.
    for (final feature in features)
      FmatParameter(
        type: FmatType.float_,
        name: featureParameterName(feature),
        defaultValue: 0.0,
      ),
  ];
  final varyings = _buildVaryings(tree['varyings'], parameters, fileName);
  final attributes = _buildAttributes(
    tree['attributes'],
    parameters,
    varyings,
    fileName,
  );
  var instanceAttributes = _buildInstanceAttributes(
    tree['instance_attributes'],
    parameters,
    varyings,
    attributes,
    fileName,
  );
  if (domain == FmatDomain.canvas) {
    instanceAttributes = _packCanvasItemAttributes(
      instanceAttributes,
      fileName,
    );
  }

  // `requires` lists engine-provided resources the shader uses. The only
  // supported entry is `environment` (the prefiltered-radiance atlas), and
  // only for skies; a lit surface material already receives the environment.
  var useEnvironment = false;
  final requires = tree['requires'];
  if (requires != null) {
    if (requires is! List) {
      throw FmatException('`requires` must be a list.', fileName: fileName);
    }
    for (final entry in requires) {
      if (entry is _Ident && entry.name == 'environment') {
        useEnvironment = true;
      } else {
        throw FmatException(
          'Unknown `requires` entry; supported: `environment`.',
          fileName: fileName,
          line: entry is _Ident ? entry.line : null,
        );
      }
    }
    if (useEnvironment && domain != FmatDomain.sky) {
      throw FmatException(
        '`requires: [environment]` is only supported in sky materials; a '
        'lit surface material already receives the environment.',
        fileName: fileName,
      );
    }
  }

  // `engine_inputs` lists per-frame engine textures the shader samples:
  // `scene_color` (the accumulated background), `filtered_scene_color` (its
  // roughness-filtered atlas), `scene_depth` (the opaque linear depth), and
  // `planar_reflection` (a PlanarReflectorComponent's mirrored capture).
  // Surface materials only; a sky draws before any of them exist.
  final engineInputs = <String>[];
  final engineInputsRaw = tree['engine_inputs'];
  if (engineInputsRaw != null) {
    if (engineInputsRaw is! List) {
      throw FmatException(
        '`engine_inputs` must be a list.',
        fileName: fileName,
      );
    }
    for (final entry in engineInputsRaw) {
      if (entry is _Ident &&
          (entry.name == 'scene_color' ||
              entry.name == 'filtered_scene_color' ||
              entry.name == 'scene_depth' ||
              entry.name == 'planar_reflection')) {
        if (!engineInputs.contains(entry.name)) engineInputs.add(entry.name);
      } else {
        throw FmatException(
          'Unknown `engine_inputs` entry; supported: `scene_color`, '
          '`filtered_scene_color`, `scene_depth`, `planar_reflection`.',
          fileName: fileName,
          line: entry is _Ident ? entry.line : null,
        );
      }
    }
    if (engineInputs.contains('filtered_scene_color') &&
        !engineInputs.contains('scene_color')) {
      throw FmatException(
        '`filtered_scene_color` requires `scene_color`.',
        fileName: fileName,
      );
    }
    if (engineInputs.isNotEmpty && domain != FmatDomain.surface) {
      throw FmatException(
        '`engine_inputs` is only supported in surface materials.',
        fileName: fileName,
      );
    }
    // The planar capture binds through the lit engine bind set; the screen
    // inputs above ride the FragInfo block, which unlit shaders also carry.
    if (engineInputs.contains('planar_reflection') &&
        shadingModel == FmatShadingModel.unlit) {
      throw FmatException(
        '`planar_reflection` requires a lit shading model.',
        fileName: fileName,
      );
    }
  }

  // `scene_color_reach` is how far past its own surface the shader samples the
  // scene color, in local units. Omitting it means unbounded, so the draw can
  // never share a scene-color capture with another reader.
  final reachValue = tree['scene_color_reach'];
  if (reachValue != null && reachValue is! num) {
    throw FmatException(
      '`scene_color_reach` must be a number.',
      fileName: fileName,
    );
  }
  final sceneColorReach = (reachValue as num?)?.toDouble();
  if (sceneColorReach != null && sceneColorReach < 0) {
    throw FmatException(
      '`scene_color_reach` must not be negative.',
      fileName: fileName,
    );
  }
  if (sceneColorReach != null && engineInputs.isEmpty) {
    throw FmatException(
      '`scene_color_reach` requires `engine_inputs`.',
      fileName: fileName,
    );
  }

  // Loose check: the code block must define the expected entry function. We do
  // not fully parse GLSL; this catches the common omission with a clear
  // message.
  if (domain == FmatDomain.canvas) {
    if (!RegExp(r'\bvoid\s+Canvas\s*\(').hasMatch(body.content)) {
      throw FmatException(
        'The `canvas` block must define '
        '`void Canvas(inout CanvasInputs canvas)`.',
        fileName: fileName,
        line: body.startLine,
      );
    }
    final samplers = parameters.where((p) => p.isSampler).toList();
    if (samplers.length > kMaxCanvasMaterialSamplers) {
      throw FmatException(
        'A `canvas` material declares at most $kMaxCanvasMaterialSamplers '
        'samplers.',
        fileName: fileName,
      );
    }
    if (samplers.any((p) => p.vertexStage)) {
      throw FmatException(
        'A `canvas` material has no vertex stage to sample in.',
        fileName: fileName,
      );
    }
  } else if (domain == FmatDomain.sky) {
    if (!RegExp(r'\bvec3\s+Sky\s*\(').hasMatch(body.content)) {
      throw FmatException(
        'The `sky` block must define `vec3 Sky(vec3 direction)`.',
        fileName: fileName,
        line: body.startLine,
      );
    }
  } else {
    if (!RegExp(r'\bvoid\s+Surface\s*\(').hasMatch(body.content)) {
      throw FmatException(
        'The `fragment` block must define '
        '`void Surface(inout MaterialInputs material)`.',
        fileName: fileName,
        line: body.startLine,
      );
    }
  }

  // A `vertex { }` block must define the `Vertex()` hook. Same loose check as
  // `Surface()`: catches the common omission without fully parsing GLSL.
  if (vertex != null &&
      !RegExp(r'\bvoid\s+Vertex\s*\(').hasMatch(vertex.content)) {
    throw FmatException(
      'The `vertex` block must define '
      '`void Vertex(inout VertexInputs vertex)`.',
      fileName: fileName,
      line: vertex.startLine,
    );
  }

  // A custom varying is written in `Vertex()`, so it needs a vertex block.
  if (varyings.isNotEmpty && vertex == null) {
    throw FmatException(
      'A material with `varyings` must declare a `vertex { }` block that '
      'writes them.',
      fileName: fileName,
    );
  }

  // A custom attribute is read in `Vertex()`, so it needs a vertex block.
  if (attributes.isNotEmpty && vertex == null) {
    throw FmatException(
      'A material with `attributes` must declare a `vertex { }` block that '
      'reads them.',
      fileName: fileName,
    );
  }

  // A vertex-stage sampler is declared only in the generated vertex variants.
  final vertexSamplers = parameters.where((p) => p.vertexStage).toList();
  if (vertexSamplers.isNotEmpty && vertex == null) {
    throw FmatException(
      'Sampler `${vertexSamplers.first.name}` is `stage: vertex`, so the '
      'material must declare a `vertex { }` block that reads it.',
      fileName: fileName,
    );
  }
  if (depthNormalSurface &&
      (domain != FmatDomain.surface ||
          blending != FmatBlending.opaque ||
          (shadingModel != FmatShadingModel.lit &&
              shadingModel != FmatShadingModel.physical) ||
          engineInputs.isNotEmpty)) {
    throw FmatException(
      '`depth_normal_surface: true` only applies to opaque lit or physical '
      'surface materials with no `engine_inputs`.',
      fileName: fileName,
    );
  }

  // Fragment samplers (engine + user) must stay within the 15-unit budget
  // (leaving 1 unit for skinned joints_texture against the 16-unit Metal/GLES
  // limit), and combined vertex + fragment samplers within 16 while Flutter
  // 3.47 (pre-flutter/flutter#189332) is supported.
  final fragmentSamplers = parameters
      .where((p) => p.isSampler && !p.vertexStage)
      .length;
  final engineFragmentSamplers = engineFragmentSamplerCount(
    domain: domain,
    shadingModel: shadingModel,
    blending: blending,
    engineInputs: engineInputs,
    environmentLighting: environmentLighting,
    useEnvironment: useEnvironment,
  );
  final totalFragmentSamplers = engineFragmentSamplers + fragmentSamplers;
  if (totalFragmentSamplers > 15) {
    throw FmatException(
      'Material uses $totalFragmentSamplers fragment samplers '
      '($engineFragmentSamplers engine + $fragmentSamplers user), exceeding '
      'the 15-sampler fragment budget.',
      fileName: fileName,
    );
  }
  final totalCombinedSamplers = totalFragmentSamplers + vertexSamplers.length;
  if (totalCombinedSamplers > 16) {
    throw FmatException(
      'Material uses $totalCombinedSamplers combined vertex and fragment '
      'samplers (${vertexSamplers.length} vertex + $totalFragmentSamplers '
      'fragment), exceeding the 16-sampler combined budget.',
      fileName: fileName,
    );
  }

  if (instanceAttributes.isNotEmpty && domain == FmatDomain.sky) {
    throw FmatException(
      '`instance_attributes` is only supported in surface and canvas '
      'materials.',
      fileName: fileName,
    );
  }

  // A surface's per-instance attribute reaches the shader only through the
  // generated vertex variants, which exist only for a material with a vertex
  // stage. A canvas material's ride the engine's own vertex stages.
  if (instanceAttributes.isNotEmpty &&
      domain == FmatDomain.surface &&
      vertex == null) {
    throw FmatException(
      'A material with `instance_attributes` must declare a `vertex { }` '
      'block; the attributes are bound to its generated vertex variants.',
      fileName: fileName,
    );
  }

  return FmatDocument(
    name: name,
    domain: domain,
    useEnvironment: useEnvironment,
    shadingModel: shadingModel,
    blending: blending,
    blendEquation: blendEquation,
    culling: culling,
    depthWrite: depthWrite,
    effectsDepth: effectsDepth,
    depthTest: depthTest,
    depthLayer: depthLayer,
    renderOrder: renderOrder,
    parameters: parameters,
    fragmentSource: body.content,
    fragmentSourceLine: body.startLine,
    vertexSource: vertex?.content,
    vertexSourceLine: vertex?.startLine ?? 0,
    varyings: varyings,
    attributes: attributes,
    instanceAttributes: instanceAttributes,
    engineInputs: engineInputs,
    sceneColorReach: sceneColorReach,
    environmentLighting: environmentLighting,
    directionalLight: directionalLight,
    alphaToCoverage: alphaToCoverage,
    alphaHash: alphaHash,
    writesDepthOverride: writesDepthOverride,
    depthNormalSurface: depthNormalSurface,
    vertexDisplacesPosition: vertexDisplacesPosition,
    text: text,
    features: features,
    canvasDraws: canvasDraws,
    canvasWorldPasses: worldPassesValue as bool? ?? false,
  );
}

// The material keys a canvas material takes.
const Set<String> _canvasKeys = {
  'name',
  'blending',
  'blend_equation',
  'parameters',
  'features',
  'draws',
  'world_passes',
  'instance_attributes',
};

// Places a canvas material's per-item values in its item record, each
// within one of the record's vec4s, in declared order.
List<FmatInstanceAttribute> _packCanvasItemAttributes(
  List<FmatInstanceAttribute> attributes,
  String? fileName,
) {
  final packed = <FmatInstanceAttribute>[];
  var offset = 0;
  for (final attribute in attributes) {
    final floats = attribute.packedFloats;
    // One that would straddle two vec4s starts the next.
    if (offset % 4 + floats > 4) offset += 4 - offset % 4;
    if (offset + floats > kCanvasItemFloats) {
      throw FmatException(
        'The `instance_attributes` of a `canvas` material fit in '
        '$kCanvasItemFloats floats, each within a vec4, and '
        '`${attribute.name}` does not fit. Reorder them, or move a value '
        'every item shares into `parameters`.',
        fileName: fileName,
      );
    }
    packed.add(
      FmatInstanceAttribute(
        type: attribute.type,
        name: attribute.name,
        byteOffset: offset * 4,
      ),
    );
    offset += floats;
  }
  return packed;
}

Set<FmatCanvasDraw> _buildCanvasDraws(
  Object? raw,
  FmatDomain domain,
  String? fileName,
) {
  if (raw == null) return const {};
  final names = FmatCanvasDraw.values.map((d) => '`${d.token}`').join(', ');
  if (domain != FmatDomain.canvas) {
    throw FmatException(
      '`draws` applies to a `canvas` material only.',
      fileName: fileName,
    );
  }
  if (raw is! List) {
    throw FmatException(
      '`draws` must be a list of $names.',
      fileName: fileName,
    );
  }
  final draws = <FmatCanvasDraw>{};
  for (final entry in raw) {
    final draw = entry is _Ident
        ? FmatCanvasDraw.values.where((d) => d.token == entry.name).firstOrNull
        : null;
    if (draw == null) {
      throw FmatException(
        'Each of `draws` must be one of $names.',
        fileName: fileName,
        line: entry is _Ident ? entry.line : null,
      );
    }
    if (!draws.add(draw)) {
      throw FmatException(
        '`${draw.token}` is listed twice in `draws`.',
        fileName: fileName,
        line: (entry as _Ident).line,
      );
    }
  }
  return draws;
}

List<String> _buildFeatures(Object? raw, String? fileName) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FmatException('`features` must be a list.', fileName: fileName);
  }
  final features = <String>[];
  for (final entry in raw) {
    if (entry is! _Ident) {
      throw FmatException(
        'Each feature must be a name, as in `features: [rim, pulse]`.',
        fileName: fileName,
      );
    }
    if (features.contains(entry.name)) {
      throw FmatException(
        'Feature `${entry.name}` is listed twice.',
        fileName: fileName,
        line: entry.line,
      );
    }
    features.add(entry.name);
  }
  if (features.length > kMaxMaterialFeatures) {
    throw FmatException(
      'A material declares at most $kMaxMaterialFeatures features.',
      fileName: fileName,
    );
  }
  return features;
}

/// Vertex inputs the engine's instance-rate slot already carries, so a
/// declared attribute may not derive one of these names.
const _reservedInstanceInputs = <String>{
  'instance_color',
  'instance_model_transform_0',
  'instance_model_transform_1',
  'instance_model_transform_2',
  'instance_model_transform_3',
};

List<FmatInstanceAttribute> _buildInstanceAttributes(
  Object? raw,
  List<FmatParameter> parameters,
  List<FmatVarying> varyings,
  List<FmatAttribute> attributes,
  String? fileName,
) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FmatException(
      '`instance_attributes` must be a list.',
      fileName: fileName,
    );
  }
  final taken = {
    for (final p in parameters) p.name,
    for (final v in varyings) v.name,
    for (final a in attributes) a.name,
  };
  final result = <FmatInstanceAttribute>[];
  final seen = <String>{};
  final accessors = <String>{};
  var offset = kInstanceRecordBaseBytes;
  for (final entry in raw) {
    if (entry is! Map<String, Object?>) {
      throw FmatException(
        'Each instance attribute must be an object.',
        fileName: fileName,
      );
    }
    for (final key in entry.keys) {
      if (key != 'type' && key != 'name') {
        throw FmatException(
          'Unknown instance attribute key `$key`.',
          fileName: fileName,
        );
      }
    }

    final typeTok = entry['type'];
    if (typeTok is! _Ident) {
      throw FmatException(
        'Instance attribute `type` is required.',
        fileName: fileName,
      );
    }
    // Matrix instance attributes would each need several vertex input slots
    // and a packing rule of their own; reject them the way `mat3` parameters
    // are rejected rather than emitting something the layout cannot describe.
    if (typeTok.name == 'mat3' || typeTok.name == 'mat4') {
      throw FmatException(
        '`${typeTok.name}` instance attributes are not supported because a '
        'matrix spans several instance-rate inputs; pass its columns as '
        'separate `vec4` attributes.',
        fileName: fileName,
        line: typeTok.line,
      );
    }
    final type = FmatType.fromToken(typeTok.name);
    if (type == null || !_varyingTypes.contains(type)) {
      throw FmatException(
        'Instance attribute `${typeTok.name}` must be one of float, vec2, '
        'vec3, vec4.',
        fileName: fileName,
        line: typeTok.line,
      );
    }

    final nameVal = entry['name'];
    final name = switch (nameVal) {
      String s => s,
      _Ident id => id.name,
      _ => throw FmatException(
        'Instance attribute `name` is required.',
        fileName: fileName,
      ),
    };
    _validateParamName(name, fileName);
    if (!seen.add(name)) {
      throw FmatException(
        'Duplicate instance attribute name `$name`.',
        fileName: fileName,
      );
    }
    if (taken.contains(name)) {
      throw FmatException(
        'Instance attribute `$name` collides with a parameter, varying, or '
        'vertex attribute of the same name.',
        fileName: fileName,
      );
    }

    final attribute = FmatInstanceAttribute(
      type: type,
      name: name,
      byteOffset: offset,
    );
    if (_reservedInstanceInputs.contains(attribute.inputName)) {
      throw FmatException(
        'Instance attribute `$name` derives the reserved vertex input '
        '`${attribute.inputName}`.',
        fileName: fileName,
      );
    }
    if (!accessors.add(attribute.accessorName)) {
      throw FmatException(
        'Instance attribute `$name` derives the accessor '
        '`${attribute.accessorName}()`, which another attribute already uses.',
        fileName: fileName,
      );
    }
    result.add(attribute);
    offset += attribute.packedFloats * 4;
  }
  return result;
}

List<FmatAttribute> _buildAttributes(
  Object? raw,
  List<FmatParameter> parameters,
  List<FmatVarying> varyings,
  String? fileName,
) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FmatException('`attributes` must be a list.', fileName: fileName);
  }
  final taken = {
    for (final p in parameters) p.name,
    for (final v in varyings) v.name,
  };
  final attributes = <FmatAttribute>[];
  final seen = <String>{};
  for (final entry in raw) {
    if (entry is! Map<String, Object?>) {
      throw FmatException(
        'Each attribute must be an object.',
        fileName: fileName,
      );
    }
    for (final key in entry.keys) {
      if (key != 'type' && key != 'name') {
        throw FmatException(
          'Unknown attribute key `$key`.',
          fileName: fileName,
        );
      }
    }

    final typeTok = entry['type'];
    if (typeTok is! _Ident) {
      throw FmatException('Attribute `type` is required.', fileName: fileName);
    }
    final type = FmatType.fromToken(typeTok.name);
    if (type == null || !_varyingTypes.contains(type)) {
      throw FmatException(
        'Attribute `${typeTok.name}` must be one of float, vec2, vec3, vec4.',
        fileName: fileName,
        line: typeTok.line,
      );
    }

    final nameVal = entry['name'];
    final name = switch (nameVal) {
      String s => s,
      _Ident id => id.name,
      _ => throw FmatException(
        'Attribute `name` is required.',
        fileName: fileName,
      ),
    };
    _validateParamName(name, fileName);
    if (!seen.add(name)) {
      throw FmatException(
        'Duplicate attribute name `$name`.',
        fileName: fileName,
      );
    }
    if (taken.contains(name)) {
      throw FmatException(
        'Attribute `$name` collides with a parameter or varying of the same '
        'name.',
        fileName: fileName,
      );
    }

    attributes.add(FmatAttribute(type: type, name: name));
  }
  return attributes;
}

/// Interpolant types allowed for a `varyings` entry (int/mat/sampler are not
/// interpolatable across the rasterizer without a `flat` qualifier).
const _varyingTypes = <FmatType>{
  FmatType.float_,
  FmatType.vec2,
  FmatType.vec3,
  FmatType.vec4,
};

List<FmatVarying> _buildVaryings(
  Object? raw,
  List<FmatParameter> parameters,
  String? fileName,
) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FmatException('`varyings` must be a list.', fileName: fileName);
  }
  final paramNames = {for (final p in parameters) p.name};
  final varyings = <FmatVarying>[];
  final seen = <String>{};
  for (final entry in raw) {
    if (entry is! Map<String, Object?>) {
      throw FmatException(
        'Each varying must be an object.',
        fileName: fileName,
      );
    }
    for (final key in entry.keys) {
      if (key != 'type' && key != 'name') {
        throw FmatException('Unknown varying key `$key`.', fileName: fileName);
      }
    }

    final typeTok = entry['type'];
    if (typeTok is! _Ident) {
      throw FmatException('Varying `type` is required.', fileName: fileName);
    }
    final type = FmatType.fromToken(typeTok.name);
    if (type == null || !_varyingTypes.contains(type)) {
      throw FmatException(
        'Varying `${typeTok.name}` must be one of float, vec2, vec3, vec4.',
        fileName: fileName,
        line: typeTok.line,
      );
    }

    final nameVal = entry['name'];
    final name = switch (nameVal) {
      String s => s,
      _Ident id => id.name,
      _ => throw FmatException(
        'Varying `name` is required.',
        fileName: fileName,
      ),
    };
    _validateParamName(name, fileName);
    if (!seen.add(name)) {
      throw FmatException(
        'Duplicate varying name `$name`.',
        fileName: fileName,
      );
    }
    if (paramNames.contains(name)) {
      throw FmatException(
        'Varying `$name` collides with a parameter of the same name.',
        fileName: fileName,
      );
    }

    varyings.add(FmatVarying(type: type, name: name));
  }
  return varyings;
}

T _enum<T extends Enum>(
  Object? value,
  List<T> values,
  String key, {
  required T defaultValue,
  String? fileName,
}) {
  if (value == null) return defaultValue;
  if (value is! _Ident) {
    throw FmatException(
      '`$key` must be one of ${values.map((v) => v.name)}.',
      fileName: fileName,
    );
  }
  for (final v in values) {
    if (v.name == value.name) return v;
  }
  throw FmatException(
    '`$key` is `${value.name}`, expected one of ${values.map((v) => v.name)}.',
    fileName: fileName,
    line: value.line,
  );
}

List<FmatParameter> _buildParameters(Object? raw, String? fileName) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FmatException('`parameters` must be a list.', fileName: fileName);
  }
  final params = <FmatParameter>[];
  final seen = <String>{};
  for (final entry in raw) {
    if (entry is! Map<String, Object?>) {
      throw FmatException(
        'Each parameter must be an object.',
        fileName: fileName,
      );
    }
    for (final key in entry.keys) {
      if (!{'type', 'name', 'hint', 'default', 'stage'}.contains(key)) {
        throw FmatException(
          'Unknown parameter key `$key`.',
          fileName: fileName,
        );
      }
    }

    final typeTok = entry['type'];
    if (typeTok is! _Ident) {
      throw FmatException('Parameter `type` is required.', fileName: fileName);
    }
    if (typeTok.name == 'mat3') {
      throw FmatException(
        '`mat3` parameters are not supported because of a GLES std140 '
        'layout bug; use `mat4`.',
        fileName: fileName,
        line: typeTok.line,
      );
    }
    final type = FmatType.fromToken(typeTok.name);
    if (type == null) {
      throw FmatException(
        'Unknown parameter type `${typeTok.name}`.',
        fileName: fileName,
        line: typeTok.line,
      );
    }

    final nameVal = entry['name'];
    final pname = switch (nameVal) {
      String s => s,
      _Ident id => id.name,
      _ => throw FmatException(
        'Parameter `name` is required.',
        fileName: fileName,
      ),
    };
    _validateParamName(pname, fileName);
    if (pname.startsWith(kFeatureParameterPrefix)) {
      throw FmatException(
        'Parameter names starting with `$kFeatureParameterPrefix` are '
        'reserved for the material\'s features.',
        fileName: fileName,
      );
    }
    if (!seen.add(pname)) {
      throw FmatException(
        'Duplicate parameter name `$pname`.',
        fileName: fileName,
      );
    }

    final hint = _buildHint(entry['hint'], type, pname, fileName);
    final defaultValue = _buildDefault(entry['default'], type, pname, fileName);
    final vertexStage = _buildStage(entry['stage'], type, pname, fileName);

    params.add(
      FmatParameter(
        type: type,
        name: pname,
        hint: hint,
        defaultValue: defaultValue,
        vertexStage: vertexStage,
      ),
    );
  }
  return params;
}

/// Parses a parameter's `stage:` (`vertex` or `fragment`, default fragment).
/// Only samplers take one, since the uniform block is bound to both stages.
bool _buildStage(Object? raw, FmatType type, String name, String? fileName) {
  if (raw == null) return false;
  if (raw is! _Ident || (raw.name != 'vertex' && raw.name != 'fragment')) {
    throw FmatException(
      'Parameter `$name` has an invalid `stage`; use `vertex` or `fragment`.',
      fileName: fileName,
    );
  }
  if (!type.isSampler) {
    throw FmatException(
      'Only sampler parameters take a `stage`; `$name` is readable in both '
      'stages already.',
      fileName: fileName,
      line: raw.line,
    );
  }
  return raw.name == 'vertex';
}

void _validateParamName(String name, String? fileName) {
  if (name.isEmpty ||
      !_isIdentStart(name[0]) ||
      !name.split('').every(_isIdentChar)) {
    throw FmatException(
      '`$name` is not a valid identifier.',
      fileName: fileName,
    );
  }
  if (name.startsWith('gl_')) {
    throw FmatException(
      'Parameter names may not start with `gl_`.',
      fileName: fileName,
    );
  }
  if (_reservedNames.contains(name)) {
    throw FmatException(
      '`$name` collides with an engine-reserved identifier.',
      fileName: fileName,
    );
  }
}

FmatHint? _buildHint(
  Object? raw,
  FmatType type,
  String pname,
  String? fileName,
) {
  if (raw == null) return null;

  FmatHint colorHint(int line) {
    if (type != FmatType.vec3 && type != FmatType.vec4) {
      throw FmatException(
        '`source_color` on `$pname` requires a vec3 or vec4.',
        fileName: fileName,
        line: line,
      );
    }
    return const FmatHint(FmatHintKind.sourceColor);
  }

  FmatHint samplerDefault(FmatHintKind kind, int line) {
    if (!type.isSampler) {
      throw FmatException(
        'A sampler-default hint on `$pname` requires a sampler type.',
        fileName: fileName,
        line: line,
      );
    }
    return FmatHint(kind);
  }

  if (raw is _Ident) {
    return switch (raw.name) {
      'source_color' => colorHint(raw.line),
      'default_white' => samplerDefault(FmatHintKind.defaultWhite, raw.line),
      'default_black' => samplerDefault(FmatHintKind.defaultBlack, raw.line),
      'default_normal' => samplerDefault(FmatHintKind.defaultNormal, raw.line),
      'default_transparent' => samplerDefault(
        FmatHintKind.defaultTransparent,
        raw.line,
      ),
      _ => throw FmatException(
        'Unknown hint `${raw.name}` on `$pname`.',
        fileName: fileName,
        line: raw.line,
      ),
    };
  }
  if (raw is _Call && raw.name == 'range') {
    if (type != FmatType.float_ && type != FmatType.int_) {
      throw FmatException(
        '`range` on `$pname` requires a float or int.',
        fileName: fileName,
        line: raw.line,
      );
    }
    if (raw.args.length != 3 || raw.args.any((a) => a is! num)) {
      throw FmatException(
        '`range` takes three numbers: range(min, max, step).',
        fileName: fileName,
        line: raw.line,
      );
    }
    return FmatHint(
      FmatHintKind.range,
      rangeMin: (raw.args[0] as num).toDouble(),
      rangeMax: (raw.args[1] as num).toDouble(),
      rangeStep: (raw.args[2] as num).toDouble(),
    );
  }
  throw FmatException('Invalid hint on `$pname`.', fileName: fileName);
}

Object? _buildDefault(
  Object? raw,
  FmatType type,
  String pname,
  String? fileName,
) {
  if (raw == null) return null;
  if (type.isSampler) {
    throw FmatException(
      'Samplers take a placeholder via `hint`, not `default` (`$pname`).',
      fileName: fileName,
    );
  }
  if (type == FmatType.float_) {
    if (raw is! num) {
      throw FmatException(
        '`default` for `$pname` must be a number.',
        fileName: fileName,
      );
    }
    return raw.toDouble();
  }
  if (type == FmatType.int_) {
    if (raw is! num || raw != raw.toInt()) {
      throw FmatException(
        '`default` for `$pname` must be an integer.',
        fileName: fileName,
      );
    }
    return raw.toInt();
  }
  // Vector / matrix.
  if (raw is! List || raw.any((e) => e is! num)) {
    throw FmatException(
      '`default` for `$pname` must be a list of ${type.componentCount} '
      'numbers.',
      fileName: fileName,
    );
  }
  if (raw.length != type.componentCount) {
    throw FmatException(
      '`default` for `$pname` has ${raw.length} components, '
      'expected ${type.componentCount}.',
      fileName: fileName,
    );
  }
  return raw.map((e) => (e as num).toDouble()).toList();
}

const Set<String> _validBlendOps = {
  'add',
  'subtract',
  'reverse_subtract',
  'min',
  'max',
};

const Set<String> _validBlendFactors = {
  'zero',
  'one',
  'src_color',
  'one_minus_src_color',
  'src_alpha',
  'one_minus_src_alpha',
  'dst_color',
  'one_minus_dst_color',
  'dst_alpha',
  'one_minus_dst_alpha',
  'src_alpha_saturated',
};

FmatBlendEquation? _parseBlendEquation(
  Object? raw,
  FmatBlending blending, {
  String? fileName,
}) {
  if (raw == null) return null;
  if (blending == FmatBlending.opaque) {
    throw FmatException(
      '`blend_equation` applies to the translucent pass, so it needs a '
      'non-opaque `blending` mode.',
      fileName: fileName,
    );
  }
  if (raw is! Map<String, Object?>) {
    throw FmatException(
      '`blend_equation` must be an object `{ color_op, alpha_op, src_color, '
      'dst_color, src_alpha, dst_alpha }`.',
      fileName: fileName,
    );
  }
  const knownKeys = {
    'color_op',
    'alpha_op',
    'src_color',
    'dst_color',
    'src_alpha',
    'dst_alpha',
  };
  for (final key in raw.keys) {
    if (!knownKeys.contains(key)) {
      throw FmatException(
        'Unknown `blend_equation` key `$key`.',
        fileName: fileName,
      );
    }
  }
  String readToken(String key, Set<String> allowed, String fallback) {
    final value = raw[key];
    if (value == null) return fallback;
    final token = switch (value) {
      _Ident(:final name) => name,
      String s => s,
      _ => null,
    };
    if (token == null || !allowed.contains(token)) {
      throw FmatException(
        'Invalid `blend_equation.$key` value `$value`; expected one of '
        '${allowed.join(', ')}.',
        fileName: fileName,
        line: value is _Ident ? value.line : null,
      );
    }
    return token;
  }

  return FmatBlendEquation(
    colorOp: readToken('color_op', _validBlendOps, 'add'),
    alphaOp: readToken('alpha_op', _validBlendOps, 'add'),
    srcColor: readToken('src_color', _validBlendFactors, 'one'),
    dstColor: readToken('dst_color', _validBlendFactors, 'one_minus_src_alpha'),
    srcAlpha: readToken('src_alpha', _validBlendFactors, 'one'),
    dstAlpha: readToken('dst_alpha', _validBlendFactors, 'one_minus_src_alpha'),
  );
}
