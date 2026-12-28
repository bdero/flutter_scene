import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// The same camera, bounds, geometry and depth state for both field paths.
abstract class ColumnField {
  ColumnField(
    this.backend,
    int width,
    int height,
    gpu.ShaderLibrary library,
    this.side, {
    gpu.VertexLayout? layout,
    this.city = false,
  }) : columns = backend.context.createRenderPipeline(
         library[city ? 'City' : 'Column']!,
         library[city ? 'Lights' : 'Shade']!,
         vertexLayout: layout,
       ),
       depth = backend.context.createTexture(
         .devicePrivate,
         width,
         height,
         format: .d32FloatS8UInt,
         enableShaderReadUsage: false,
       ) {
    // Six cap triangles and two triangles per side. The vertex shader
    // reconstructs positions from the index and the compacted instance.
    final mesh = <int>[];
    for (var i = 0; i < 6; i++) {
      final b = 7 + 4 * i;
      mesh.addAll([6, i, (i + 1) % 6, b, b + 1, b + 2, b + 2, b + 1, b + 3]);
    }
    // A second, narrower hexagonal prism forms the upper storeys.
    if (city) mesh.addAll([for (final index in mesh) index + 31]);
    indices = upload(Uint16List.fromList(mesh));
  }

  final gpu.GpuBackend backend;
  final int side;
  final bool city;
  int get count => side * side;
  final gpu.RenderPipeline columns;
  final gpu.Texture depth;
  late final gpu.BufferView indices;
  final _cameras = <gpu.BufferView>[];

  Float32List gridData() {
    final grid = Float32List(count * 4);
    for (var i = 0; i < count; i++) {
      final row = i ~/ side;
      grid[4 * i] = i % side - (side - 1) / 2 + (row & 1) * .5;
      grid[4 * i + 2] = (row - (side - 1) / 2) * .8660254;
      // Include the full wave or the entire tower, even at maximum height.
      grid[4 * i + 1] = city ? 5 : 0;
      grid[4 * i + 3] = city ? 6.05 : 3.06;
    }
    return grid;
  }

  gpu.BufferView whole(gpu.DeviceBuffer buffer) => gpu.BufferView(
    buffer,
    offsetInBytes: 0,
    lengthInBytes: buffer.sizeInBytes,
  );

  gpu.BufferView upload(TypedData data) => whole(
    backend.context.createDeviceBufferWithCopy(ByteData.sublistView(data)),
  );

  /// Fly a continuous banking path across the field instead of orbiting it.
  bool fly = false;

  Matrix4 viewProjection(double seconds) {
    if (fly || city) {
      final flight = fieldFlight(seconds, city: city);
      return makePerspectiveMatrix(
        1.02,
        depth.width / depth.height,
        .5,
        flight.far,
      )..multiply(makeViewMatrix(flight.eye, flight.target, flight.up));
    }

    final angle = seconds * .17 + .46;
    final eye = Vector3(22 * math.sin(angle), 15, 22 * math.cos(angle));
    return makePerspectiveMatrix(.86, depth.width / depth.height, .5, 81)
      ..multiply(makeViewMatrix(eye, Vector3.zero(), Vector3(0, 1, 0)));
  }

  Float32List cameraData(double seconds) {
    final matrix = viewProjection(seconds);
    final f = Frustum.matrix(matrix);
    // Extract the planes before mapping clip depth from [-w, w] to [0, w].
    matrix.setRow(2, (matrix.getRow(2) + matrix.getRow(3)) * .5);
    final data = Float32List(
      columns.vertexShader.getUniformSlot('Camera').sizeInBytes! ~/ 4,
    );
    data.setAll(0, matrix.storage);
    var offset = 16;
    for (final p in [
      f.plane0,
      f.plane1,
      f.plane2,
      f.plane3,
      f.plane4,
      f.plane5,
    ]) {
      data.setAll(offset, p.normal.storage);
      data[offset + 3] = p.constant;
      offset += 4;
    }
    data[40] = seconds;
    data[41] = count.toDouble();
    data[42] = (indices.lengthInBytes ~/ 2).toDouble();
    return data;
  }

  gpu.BufferView _camera(Float32List data) {
    if (_cameras.isEmpty) return upload(data);
    final view = _cameras.removeLast();
    view.buffer.overwrite(ByteData.sublistView(data));
    return view;
  }

  Future<void> draw(gpu.Texture color, Duration elapsed) async {
    final data = cameraData(elapsed.inMicroseconds / 1e6);
    final camera = _camera(data);
    try {
      final commands = backend.context.createCommandBuffer();
      prepare(commands, camera, data);
      final pass =
          commands.createRenderPass(
              gpu.RenderTarget.singleColor(
                gpu.ColorAttachment(
                  texture: color,
                  clearValue: city
                      ? Vector4(.18, .105, .31, 1)
                      : fly
                      ? Vector4(.025, .035, .105, 1)
                      : null,
                ),
                depthStencilAttachment: gpu.DepthStencilAttachment(
                  texture: depth,
                  depthClearValue: 1,
                ),
              ),
            )
            ..bindPipeline(columns)
            ..setDepthWriteEnable(true)
            ..setDepthCompareOperation(.less)
            ..bindUniform(columns.vertexShader.getUniformSlot('Camera'), camera)
            ..bindIndexBuffer(indices, .int16);
      drawInstances(pass);
      final done = Completer<gpu.CompletionStatus>();
      commands.submit(completionCallback: done.complete);
      if (await done.future != .successful) {
        throw StateError('Field frame failed');
      }
    } finally {
      // The window can have several submissions in flight.
      _cameras.add(camera);
    }
  }

  void prepare(
    gpu.CommandBuffer commands,
    gpu.BufferView camera,
    Float32List data,
  );
  void drawInstances(gpu.RenderPass pass);
  void dispose() {
    for (final view in [indices, ..._cameras]) {
      backend.host.releaseBuffer(view.buffer);
    }
    backend.host.releaseTexture(depth);
  }
}

/// A linear Dart cull. Pack only survivors into a per-instance vertex stream.
/// Use the same six planes and wave function as cull.comp.
class CpuField extends ColumnField {
  CpuField(
    super.backend,
    super.width,
    super.height,
    super.library,
    super.side, {
    super.city,
  }) : super(
         layout: const gpu.VertexLayout(
           buffers: [
             gpu.VertexBuffer(
               strideInBytes: 16,
               stepMode: .instance,
               attributes: [
                 gpu.VertexAttribute(name: 'instanceData', format: .float32x4),
               ],
             ),
           ],
         ),
       ) {
    grid = gridData();
    packed = Float32List(grid.length);
  }

  late final Float32List grid, packed;
  int survivors = 0;
  final _streams = <gpu.DeviceBuffer>[];
  int _next = 0;
  late gpu.BufferView _stream;

  int compact(Float32List camera) {
    final time = camera[40];
    var n = 0;
    final bounds = grid;
    final out = packed;
    columns:
    for (var j = 0; j < bounds.length; j += 4) {
      final x = bounds[j],
          y = bounds[j + 1],
          z = bounds[j + 2],
          r = bounds[j + 3];
      for (var k = 16; k < 40; k += 4) {
        if (x * camera[k] +
                y * camera[k + 1] +
                z * camera[k + 2] +
                camera[k + 3] <
            -r) {
          continue columns;
        }
      }
      final wave =
          math.sin(.38 * math.sqrt(x * x + z * z) - time * 1.7) +
          .62 * math.cos(x * .22 + time) * math.sin(z * .27 - time);
      out[n++] = x;
      out[n++] = z;
      out[n++] = .5 + .30 * wave;
      out[n++] = (j ~/ 4).toDouble();
    }
    return n ~/ 4;
  }

  @override
  void prepare(
    gpu.CommandBuffer commands,
    gpu.BufferView camera,
    Float32List data,
  ) {
    survivors = compact(data);
    if (survivors == 0) return;
    final bytes = survivors * 16;
    // The benchmark drains each slot before submitting its next frame.
    if (_next == _streams.length) {
      _streams.add(backend.context.createDeviceBuffer(.hostVisible, bytes * 2));
    }
    if (_streams[_next].sizeInBytes < bytes) {
      backend.host.releaseBuffer(_streams[_next]);
      _streams[_next] = backend.context.createDeviceBuffer(
        .hostVisible,
        bytes * 2,
      );
    }
    final buffer = _streams[_next];
    _next = (_next + 1) % fieldDepth;
    if (!buffer.overwrite(ByteData.sublistView(packed, 0, survivors * 4))) {
      throw StateError('Instance upload failed');
    }
    buffer.flush(lengthInBytes: bytes);
    _stream = gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: bytes);
  }

  @override
  void drawInstances(gpu.RenderPass pass) {
    if (survivors == 0) return;
    pass.bindVertexBuffer(_stream);
    pass.drawIndexed(indices.lengthInBytes ~/ 2, instanceCount: survivors);
  }

  @override
  void dispose() {
    for (final buffer in _streams) {
      backend.host.releaseBuffer(buffer);
    }
    super.dispose();
  }
}

const fieldWidth = 1280, fieldHeight = 720, fieldSide = 2000, fieldDepth = 3;

// Shared by the two release hosts launched by compare_field.py.
final benchmarkCity = Platform.environment['SCENE_CITY'] == '1';
int get benchmarkWidth => benchmarkCity ? 640 : fieldWidth;
int get benchmarkHeight => benchmarkCity ? 480 : fieldHeight;

/// Measure completed frames on the flat sections of the draw-distance ramp.
/// Use one target and wait for each submission, with no presentation or readback.
Future<void> _benchmarkCity(ColumnField field) async {
  final target = field.backend.context.createTexture(
    .devicePrivate,
    benchmarkWidth,
    benchmarkHeight,
    format: .r8g8b8a8UNormInt,
  );
  try {
    const preroll = Duration(seconds: 1);
    for (var i = 0; i < 35; i++) {
      await field.draw(target, -preroll);
    }
    final times = <(int, int)>[];
    final clock = Stopwatch()..start();
    while (true) {
      final start = clock.elapsed - preroll;
      await field.draw(target, start);
      final end = clock.elapsed - preroll;
      if (end.inSeconds >= 16) break;
      times.add((end.inMicroseconds, (end - start).inMicroseconds));
    }
    for (final (start, end) in [
      (0, 3000),
      (4500, 7000),
      (8500, 11000),
      (12500, 16000),
    ]) {
      var count = 0, total = 0;
      for (final (completion, us) in times) {
        if (completion >= start * 1000 && completion < end * 1000) {
          count++;
          total += us;
        }
      }
      final fps = count * 1000 / (end - start);
      final ms = count == 0 ? 'n/a' : (total / count / 1000).toStringAsFixed(2);
      stdout.writeln(
        'CITY ${start / 1000}–${end / 1000}s ${fps.toStringAsFixed(1)} fps, $ms ms',
      );
    }
  } finally {
    field.backend.host.releaseTexture(target);
    field.dispose();
  }
}

Future<void> benchmarkField(ColumnField field) async {
  if (field.city) return _benchmarkCity(field);
  final targets = List.generate(
    fieldDepth,
    (_) => field.backend.context.createTexture(
      .devicePrivate,
      fieldWidth,
      fieldHeight,
      format: .r8g8b8a8UNormInt,
    ),
  );
  final pending = <Future<void>>[];
  Future<void> batch(int count) async {
    for (var i = 0; i < count; i++) {
      if (pending.length == fieldDepth) await pending.removeAt(0);
      pending.add(
        field.draw(
          targets[i % fieldDepth],
          Duration(microseconds: i * 1000000 ~/ 60),
        ),
      );
    }
    await Future.wait(pending);
    pending.clear();
  }

  try {
    await batch(30);
    const samples = 120;
    final timer = Stopwatch()..start();
    await batch(samples);
    timer.stop();
    stdout.writeln(
      'FIELD ${field.count} candidates, $samples frames, ${timer.elapsedMicroseconds} us, ${(samples * 1e6 / timer.elapsedMicroseconds).toStringAsFixed(1)} fps',
    );
  } finally {
    for (final target in targets) {
      field.backend.host.releaseTexture(target);
    }
    field.dispose();
  }
}

// Extend the city in three smooth steps, then retrace the same steps on
// the return half of the 40-second flight. Time, not FPS, drives the load.
double _cityFar(double seconds) {
  final t = 20 - (seconds % 40 - 20).abs();
  double ramp(double start) {
    final u = ((t - start) / 1.5).clamp(0.0, 1.0);
    return u * u * (3 - 2 * u);
  }

  return 100 + 260 * ramp(3) + 300 * ramp(7) + 390 * ramp(11);
}

/// The same banking camera and draw-distance ramp for the shader benchmark
/// and the Scene InstancedMesh version.
({Vector3 eye, Vector3 target, Vector3 up, double far}) fieldFlight(
  double seconds, {
  required bool city,
}) {
  // A looping route fits inside both the small and the stress grid.
  final phase = seconds * math.pi / 20;
  final turn = 4 * phase - .85;
  final altitude = .5 + .5 * math.cos(5 * phase + .6);
  final eye = Vector3(
    19 * math.sin(turn) + 32 * math.cos(phase) - 12,
    city ? 11 + 10 * altitude : 5.2 + 13 * altitude,
    86 * math.cos(phase) - 32 * math.sin(phase),
  );
  final ahead = Vector3(
    76 * math.cos(turn) - 32 * math.sin(phase),
    0,
    -86 * math.sin(phase) - 32 * math.cos(phase),
  )..normalize();
  final up = Vector3(0, 1, 0)
    ..addScaled(
      ahead.cross(Vector3(0, 1, 0)),
      (city ? -.06 : -.15) * math.sin(turn),
    );
  // Look out over the rooftops so a long strip of the city stays in view.
  ahead.y = city ? -.44 - .11 * altitude : -.47 - .60 * altitude;
  return (
    eye: eye,
    target: eye + ahead,
    up: up,
    far: city ? _cityFar(seconds) : 81,
  );
}
