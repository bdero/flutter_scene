part of '_webgl.dart';

/// `COMPLETION_STATUS_KHR` from `KHR_parallel_shader_compile`.
const int _completionStatusKhr = 0x91B1;

/// A linked WebGL program built from a vertex + fragment shader pair, plus
/// cached reflection state used by RenderPass when binding resources.
///
/// Construction only issues the link. Its result, the info logs, and the
/// uniform caches are read at the first bind ([_ensureLinked]), so pipelines
/// created together compile and link in parallel where the context supports
/// `KHR_parallel_shader_compile`.
final class WebGlRenderPipeline extends RenderPipeline {
  WebGlRenderPipeline._(
    this._gpuContext,
    this.vertexShader,
    this.fragmentShader, {
    VertexLayout? vertexLayout,
  }) : _vertexLayout = vertexLayout {
    _link();
    _gpuContext._livePipelines.add(this);
  }

  /// Links again on a restored context.
  void _revive() {
    _linkChecked = false;
    _linkError = null;
    _defaultBlockBuffer = null;
    _yFlipLocation = null;
    _memberLocations.clear();
    _structLocations.clear();
    _structBlockBindings.clear();
    _structBlockBindSizes.clear();
    _samplerUnits.clear();
    _link();
  }

  void _link() {
    final gl = _gpuContext._gl;
    final program = gl.createProgram();
    if (program == null) {
      // Native flutter_gpu reports a pipeline it cannot build as an
      // Exception, and the renderer's guard is scoped to that, so a failure
      // here must not be an Error or it blanks the frame on WebGL2 alone.
      throw Exception('Failed to create WebGL program');
    }
    _program = program;

    final vs = vertexShader._glShader;
    final fs = fragmentShader._glShader;
    if (vs == null || fs == null) {
      throw Exception('Shader objects were not compiled before linking');
    }
    _linkedVertex = vs;
    _linkedFragment = fs;
    gl.attachShader(program, vs);
    gl.attachShader(program, fs);

    // Bind attribute locations from the vertex shader's reflected inputs so
    // the layout is deterministic. Inline pipelines have no reflection data;
    // there the linker assigns locations and bindVertexBuffer looks them up
    // with getAttribLocation.
    for (final input in vertexShader.vertexInputs) {
      gl.bindAttribLocation(program, input.location, input.name);
    }

    gl.linkProgram(program);
  }

  final WebGlContext _gpuContext;
  static int _nextId = 0;

  /// Identifies this pipeline in VAO cache keys; never reused.
  final int _id = ++_nextId;

  @override
  final WebGlShader vertexShader;
  @override
  final WebGlShader fragmentShader;
  // ignore: unused_field
  final VertexLayout? _vertexLayout;

  /// The explicit vertex layout this pipeline was created with, or null for
  /// the default reflection-derived single-buffer layout.
  VertexLayout? get vertexLayout => _vertexLayout;
  late web.WebGLProgram _program;

  /// GL uniform locations keyed by "structName.memberName".
  final Map<String, web.WebGLUniformLocation?> _memberLocations = {};

  /// Member locations per struct type name, parallel to the struct's member
  /// list, so the per-draw uniform bind avoids building lookup strings.
  final Map<String, List<web.WebGLUniformLocation?>> _structLocations = {};

  /// Uniform-block binding point per struct type name. Populated when the
  /// linked program exposes the struct as a real uniform block (GLSL ES
  /// 3.00 bundles), in which case the per-draw bind uses bindBufferRange
  /// instead of per-member glUniform calls.
  final Map<String, int> _structBlockBindings = {};

  /// Minimum bind size per block, the larger of the reflected std140 size and
  /// the linker-reported UNIFORM_BLOCK_DATA_SIZE. Drivers may pad the block
  /// beyond the reflected size (Mesa rounds up to a vec4 multiple); binding a
  /// smaller range than the driver reports makes WebGL2 reject the draw.
  final Map<String, int> _structBlockBindSizes = {};

  /// The largest block bind size, used to size the zero fallback buffer bound
  /// to every block binding point.
  int _maxBlockSizeBytes = 0;

  /// A zero-filled uniform buffer bound to every active block binding point
  /// when this pipeline is bound (see [_bindDefaultUniformBlocks]). Created
  /// lazily on first pipeline bind.
  web.WebGLBuffer? _defaultBlockBuffer;

  /// Texture unit assigned to each reflected sampler name.
  final Map<String, int> _samplerUnits = {};

  web.WebGLProgram get glProgram => _program;

  // The shader objects linked, kept for the failure report since a hot
  // reload can replace a shader's object before the first bind.
  late web.WebGLShader _linkedVertex;
  late web.WebGLShader _linkedFragment;

  bool _linkChecked = false;

  /// Why the program failed to compile or link, once [_ensureLinked] has
  /// found that it did. A render pass bound to it throws this at the draw,
  /// where the renderer skips draws the backend refuses.
  Exception? _linkError;

  /// Whether the link has finished, so the first bind will not wait on it.
  /// Always true without `KHR_parallel_shader_compile`, where the status
  /// cannot be polled.
  bool get isLinkComplete {
    if (_linkChecked || !_gpuContext._parallelShaderCompile) return true;
    return (_gpuContext._gl.getProgramParameter(_program, _completionStatusKhr)
                as JSBoolean?)
            ?.toDart ??
        true;
  }

  /// Reads the link result on first use, waiting for it if it is still
  /// running, then builds the uniform caches or records [_linkError].
  void _ensureLinked() {
    if (_linkChecked) return;
    final gl = _gpuContext._gl;
    // A lost context has no result to read. The restored one links again.
    if (gl.isContextLost()) return;
    _linkChecked = true;
    final ok =
        (gl.getProgramParameter(
                  _program,
                  web.WebGL2RenderingContext.LINK_STATUS,
                )
                as JSBoolean?)
            ?.toDart ??
        false;
    if (ok) {
      _buildUniformCaches();
      return;
    }
    // A compile failure also fails the link; report the compile log, which
    // names the cause, over the link log.
    final message =
        _compileErrorOf(gl, _linkedVertex, ShaderStage.vertex) ??
        _compileErrorOf(gl, _linkedFragment, ShaderStage.fragment) ??
        'Failed to link program: '
            '${gl.getProgramInfoLog(_program) ?? '<no info log>'}';
    _linkError = Exception(message);
    gl.deleteProgram(_program);
    // Sampler units come from reflection, so texture binds ahead of the
    // refused draw still resolve rather than throw.
    var nextUnit = 0;
    for (final shader in [vertexShader, fragmentShader]) {
      for (final tex in shader.textureBindings) {
        _samplerUnits.putIfAbsent(tex.name, () => nextUnit++);
      }
    }
  }

  /// Internal: the clip-space Y flip uniform, or null when the program has
  /// none (a shader with no vertex position output).
  web.WebGLUniformLocation? _yFlipLocation;

  void _buildUniformCaches() {
    final gl = _gpuContext._gl;
    gl.useProgram(_program);
    final yFlipLocation = gl.getUniformLocation(_program, '_impeller_y_flip');
    _yFlipLocation = yFlipLocation;
    if (yFlipLocation != null) {
      // Impeller's generated GLES shaders multiply gl_Position.y by this
      // backend uniform. The web shim does not use Impeller's runtime uniform
      // binding layer, so set the value that stores FBO render targets
      // top-down, matching Flutter GPU's render-to-texture convention. A
      // pass drawing into an external, bottom-up target sets it to one
      // for the duration of the pass (see WebGlRenderPass.bindPipeline).
      gl.uniform1f(yFlipLocation, -1.0);
    }
    var nextUnit = 0;
    var nextBlockBinding = 0;
    for (final shader in [vertexShader, fragmentShader]) {
      for (final struct in shader.uniformStructs) {
        if (_structBlockBindings.containsKey(struct.name) ||
            _structLocations.containsKey(struct.name)) {
          continue; // already resolved via the other stage
        }
        // GLSL ES 3.00 bundles emit uniform structs as std140 uniform
        // blocks (named by type). Assign each block a binding point once;
        // the per-draw bind attaches the data with bindBufferRange.
        final blockIndex = gl.getUniformBlockIndex(_program, struct.name);
        if (blockIndex != web.WebGL2RenderingContext.INVALID_INDEX) {
          final binding = nextBlockBinding++;
          gl.uniformBlockBinding(_program, blockIndex, binding);
          _structBlockBindings[struct.name] = binding;
          final dataSize =
              (gl.getActiveUniformBlockParameter(
                        _program,
                        blockIndex,
                        web.WebGL2RenderingContext.UNIFORM_BLOCK_DATA_SIZE,
                      )
                      as JSNumber?)
                  ?.toDartInt ??
              struct.sizeInBytes;
          final bindSize = dataSize > struct.sizeInBytes
              ? dataSize
              : struct.sizeInBytes;
          _structBlockBindSizes[struct.name] = bindSize;
          if (bindSize > _maxBlockSizeBytes) {
            _maxBlockSizeBytes = bindSize;
          }
          continue;
        }
        // GLSL ES 1.00 bundles flatten the struct to plain uniforms. GL
        // uniform names use the struct's instance name; reflection and
        // callers use its type name. Look up via instance, key by type.
        final instance =
            shader._structInstanceNames[struct.name] ?? struct.name;
        final locations = <web.WebGLUniformLocation?>[];
        for (final m in struct.members) {
          final glName = '$instance.${m.name}';
          final loc =
              gl.getUniformLocation(_program, glName) ??
              gl.getUniformLocation(_program, '$glName[0]');
          _memberLocations['${struct.name}.${m.name}'] = loc;
          locations.add(loc);
        }
        _structLocations[struct.name] = locations;
      }
      for (final tex in shader.textureBindings) {
        if (_samplerUnits.containsKey(tex.name)) continue;
        final unit = nextUnit++;
        _samplerUnits[tex.name] = unit;
        final loc = gl.getUniformLocation(_program, tex.name);
        if (loc != null) {
          // Bind the sampler uniform to its texture unit once at link time.
          gl.uniform1i(loc, unit);
        }
      }
    }
  }

  /// Binds a zero-filled fallback buffer to every active uniform block binding
  /// point. Called when this pipeline is bound, before the caller binds its
  /// own uniforms.
  ///
  /// A block that the linker keeps active but the caller never binds (for
  /// example the framework's `RadianceLayoutInfo`, which an unlit custom
  /// material's shader includes but never binds) is a used-but-unbound uniform
  /// buffer. Impeller tolerates that; WebGL2 raises an error and drops the
  /// draw. Pre-binding a zero buffer makes the unbound block read zeros
  /// instead. Explicit [RenderPass.bindUniform] calls override the binding
  /// points they set.
  void _bindDefaultUniformBlocks() {
    if (_structBlockBindings.isEmpty) return;
    final gl = _gpuContext._gl;
    var buffer = _defaultBlockBuffer;
    if (buffer == null) {
      // std140 blocks round up to 16 bytes; keep a floor so the buffer is
      // never zero-sized, and size it to the largest block so the range is
      // always big enough for any binding point it is attached to.
      final size = _maxBlockSizeBytes < 16
          ? 16
          : (_maxBlockSizeBytes + 15) & ~15;
      buffer = gl.createBuffer();
      if (buffer == null) {
        throw StateError('Failed to create WebGL buffer');
      }
      gl.bindBuffer(web.WebGL2RenderingContext.UNIFORM_BUFFER, buffer);
      gl.bufferData(
        web.WebGL2RenderingContext.UNIFORM_BUFFER,
        Uint8List(size).toJS,
        web.WebGL2RenderingContext.STATIC_DRAW,
      );
      _defaultBlockBuffer = buffer;
    }
    for (final binding in _structBlockBindings.values) {
      gl.bindBufferBase(
        web.WebGL2RenderingContext.UNIFORM_BUFFER,
        binding,
        buffer,
      );
    }
  }
}
