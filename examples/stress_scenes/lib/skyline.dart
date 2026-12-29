import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/gpu.dart' as batch;
import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'column_field.dart' show fieldFlight;

const _width = 960, _height = 540, _depth = 3;
const _side = 512, _meshes = 256, _lots = _side * _side;
const _capacity = _lots ~/ _meshes, _buckets = _meshes * 3;

enum SkylinePath { direct, loop, fixed, counted }

// Vary footprint, orientation, taper and floor plan independently. Each
// progressively simpler LOD has its own range in the same pair of buffers.
batch.IndexedGeometry _geometry() {
  final builder = batch.IndexedGeometryBuilder(vertexStride: 16);
  for (var lod = 0; lod < 3; lod++) {
    for (var i = 0; i < _meshes; i++) {
      final vertices = <double>[];
      final indices = <int>[];
      final sides = [8 + i % 5, 6, 4][lod];
      final tiers = 3 - lod;
      final width = .33 + (i % 16) * .007;
      final depth = .33 + (i ~/ 16) * .007;
      for (var t = 0; t < tiers; t++) {
        final bottom = t / tiers, top = (t + 1) / tiers;
        void vertex(int side, double y, double shade) {
          final a = side * 2 * math.pi / sides + i * .17;
          final scale = 1 - t * (.1 + .02 * (i % 4));
          vertices.addAll([
            width * scale * math.cos(a),
            y,
            depth * scale * math.sin(a),
            shade,
          ]);
        }

        for (var j = 0; j < sides; j++) {
          final base = vertices.length ~/ 4;
          final light = .64 + .3 * math.cos(j * 2 * math.pi / sides + i * .17);
          vertex(j, bottom, light);
          vertex(j + 1, bottom, light);
          vertex(j, top, light);
          vertex(j + 1, top, light);
          vertex(j, top, 1);
          vertex(j + 1, top, 1);
          vertices.addAll([0, top, 0, 1]);
          for (final k in const [0, 2, 1, 1, 2, 3, 4, 6, 5]) {
            indices.add(base + k);
          }
        }
      }
      builder.add(Float32List.fromList(vertices), indices);
    }
  }
  return builder.build();
}

Float32List _buildings() {
  final random = math.Random(790);
  final data = Float32List(_lots * 4);
  for (var id = 0; id < _lots; id++) {
    final x = id % _side - _side ~/ 2, z = id ~/ _side - _side ~/ 2;
    data[4 * id] = x + (x ~/ 10) * .8;
    data[4 * id + 1] = z + (z ~/ 10) * .8;
    data[4 * id + 2] = .8 + 9.5 * math.pow(random.nextDouble(), 2);
    data[4 * id + 3] = random.nextInt(32).toDouble();
  }
  return data;
}

Float32List _camera(int frame) {
  final f = fieldFlight(frame / 30, city: true);
  final matrix = makePerspectiveMatrix(1.02, _width / _height, .5, 300)
    ..multiply(makeViewMatrix(f.eye, f.target, f.up));
  final frustum = Frustum.matrix(matrix);
  matrix.setRow(2, (matrix.getRow(2) + matrix.getRow(3)) * .5);
  final data = Float32List(44)
    ..setAll(0, matrix.storage)
    ..setAll(40, f.eye.storage);
  var offset = 16;
  for (final p in [
    frustum.plane0,
    frustum.plane1,
    frustum.plane2,
    frustum.plane3,
    frustum.plane4,
    frustum.plane5,
  ]) {
    data.setAll(offset, p.normal.storage);
    data[offset + 3] = p.constant;
    offset += 4;
  }
  return data;
}

gpu.BufferView _whole(gpu.DeviceBuffer buffer) =>
    gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: buffer.sizeInBytes);

class _Skyline {
  _Skyline(
    this.backend,
    gpu.ShaderLibrary library,
    this.path,
    gpu.ShaderLibrary? compute,
  ) {
    pipeline = backend.context.createRenderPipeline(
      library['Skyline']!,
      library['Facade']!,
      vertexLayout: const gpu.VertexLayout(
        buffers: [
          gpu.VertexBuffer(
            strideInBytes: 16,
            attributes: [
              gpu.VertexAttribute(name: 'position', format: .float32x4),
            ],
          ),
          gpu.VertexBuffer(
            strideInBytes: 16,
            stepMode: .instance,
            attributes: [
              gpu.VertexAttribute(name: 'instanceData', format: .float32x4),
            ],
          ),
        ],
      ),
    );
    final mesh = _geometry();
    geometry = mesh.upload(backend: backend);
    palette = batch.MaterialTable(
      Float32List.fromList([
        for (var i = 0; i < 32; i++) ...[
          .18 + .1 * (i % 4),
          .28 + .07 * (i % 5),
          .44 + .04 * (i % 7),
          .12 + .11 * (i % 8),
        ],
      ]),
    ).upload(backend: backend);
    if (path != .direct) {
      reset = backend.createComputePipeline(compute!['SkylineReset']!);
      cull = backend.createComputePipeline(compute['SkylineCull']!);
      compact = backend.createComputePipeline(compute['Compact']!);
      candidates = upload(lots);
      templates = upload(mesh.drawTemplates(_capacity));
      config = upload(Uint32List.fromList([_buckets, 0, 0, 0]));
      counts = storage(_buckets * 4);
      drawCount = storage(4);
      draws = storage(_buckets * gpu.IndexedDrawList.stride);
      visible = storage(_buckets * _capacity * 16);
      if (path != .loop) {
        multi = backend.createIndexedMultiDraw(
          gpu.IndexedDrawList(
            indices: geometry.indices,
            arguments: draws,
            count: path == .counted ? drawCount : null,
          ),
        );
      }
    }
  }

  final gpu.GpuBackend backend;
  final SkylinePath path;
  final lots = _buildings();
  late final gpu.RenderPipeline pipeline;
  late final batch.GpuIndexedGeometry geometry;
  late final batch.GpuMaterialTable palette;
  late final gpu.GpuComputePipeline reset, cull, compact;
  late final gpu.BufferView candidates,
      templates,
      config,
      counts,
      drawCount,
      draws,
      visible;
  gpu.GpuIndexedMultiDraw? multi;
  final _buffers = <gpu.DeviceBuffer>[];
  gpu.BufferView keep(gpu.DeviceBuffer b) {
    _buffers.add(b);
    return _whole(b);
  }

  gpu.BufferView upload(TypedData data) => keep(
    backend.context.createDeviceBufferWithCopy(ByteData.sublistView(data)),
  );
  gpu.BufferView storage(int bytes) =>
      keep(backend.createStorageDeviceBuffer(.devicePrivate, bytes));
  // Shader reflection includes the tail padding of the camera block.
  late final cameras = List.generate(
    _depth,
    (_) => upload(
      Float32List(
        pipeline.vertexShader.getUniformSlot('Camera').sizeInBytes! ~/ 4,
      ),
    ),
  );
  late final streams = List.generate(
    _depth,
    (_) => keep(backend.context.createDeviceBuffer(.hostVisible, _lots * 16)),
  );
  final sizes = Uint32List(_buckets);
  late final groups = Float32List(_buckets * _capacity * 4);
  late final packed = Float32List(_lots * 4);

  void cpuCull(Float32List camera) {
    sizes.fillRange(0, _buckets, 0);
    final output = groups;
    buildings:
    for (var id = 0; id < _lots; id++) {
      final i = id * 4;
      final x = lots[i], z = lots[i + 1], y = lots[i + 2] * .5;
      for (var j = 16; j < 40; j += 4) {
        if (x * camera[j] +
                y * camera[j + 1] +
                z * camera[j + 2] +
                camera[j + 3] <
            -y - .7) {
          continue buildings;
        }
      }
      final dx = x - camera[40], dz = z - camera[42];
      final d = dx * dx + dz * dz;
      final lod = d < 1024 ? 0 : (d < 9216 ? 1 : 2);
      // Four styles per district. Every style occurs exactly 1024 times.
      final district = ((id >> 4) & 15) | ((id >> 9) & 240);
      final bucket = (district * 73 + (id & 3) * 17) % _meshes + _meshes * lod;
      final dst = (bucket * _capacity + sizes[bucket]++) * 4;
      output[dst] = x;
      output[dst + 1] = z;
      output[dst + 2] = lots[i + 2];
      output[dst + 3] = lots[i + 3];
    }
  }

  void cpuUpload(gpu.BufferView stream) {
    var end = 0;
    for (var i = 0; i < _buckets; i++) {
      final length = sizes[i] * 4;
      if (length == 0) continue;
      packed.setRange(end, end + length, groups, i * _capacity * 4);
      end += length;
    }
    if (end == 0) return;
    if (!stream.buffer.overwrite(ByteData.sublistView(packed, 0, end))) {
      throw StateError('Instance upload failed');
    }
    stream.buffer.flush(lengthInBytes: end * 4);
  }

  void gpuCull(gpu.CommandBuffer commands, gpu.BufferView camera) {
    final slot = backend.getStorageBufferSlot;
    backend.createComputePass(commands)
      ..bindPipeline(reset)
      ..bindStorageBuffer(slot(reset.shader, 'Counts'), counts)
      ..bindStorageBuffer(slot(reset.shader, 'DrawCount'), drawCount)
      ..bindStorageBuffer(slot(reset.shader, 'Draws'), draws)
      ..dispatch(_buckets ~/ 64)
      ..bindPipeline(cull)
      ..bindStorageBuffer(slot(cull.shader, 'Candidates'), candidates)
      ..bindStorageBuffer(slot(cull.shader, 'Visible'), visible)
      ..bindStorageBuffer(slot(cull.shader, 'Counts'), counts)
      ..bindUniform(cull.shader.getUniformSlot('Camera'), camera)
      ..dispatch(_lots ~/ 64)
      ..bindPipeline(compact)
      ..bindStorageBuffer(slot(compact.shader, 'Templates'), templates)
      ..bindStorageBuffer(slot(compact.shader, 'Counts'), counts)
      ..bindStorageBuffer(slot(compact.shader, 'Draws'), draws)
      ..bindStorageBuffer(slot(compact.shader, 'DrawCount'), drawCount)
      ..bindUniform(compact.shader.getUniformSlot('DrawConfig'), config)
      ..dispatch(_buckets ~/ 64)
      ..end();
    multi?.prepare(commands);
  }

  late final colors = List.generate(
    _depth,
    (_) => backend.context.createTexture(
      .devicePrivate,
      _width,
      _height,
      format: .r8g8b8a8UNormInt,
    ),
  );
  late final depth = backend.context.createTexture(
    .devicePrivate,
    _width,
    _height,
    format: .d32FloatS8UInt,
    enableShaderReadUsage: false,
  );

  Future<void> draw(int frame) async {
    final slot = frame % _depth;
    final camera = cameras[slot];
    final data = _camera(frame);
    if (!camera.buffer.overwrite(ByteData.sublistView(data))) {
      throw StateError('Camera upload failed');
    }
    camera.buffer.flush();
    final commands = backend.context.createCommandBuffer();
    if (path == .direct) {
      cpuCull(data);
      cpuUpload(streams[slot]);
    } else {
      gpuCull(commands, camera);
    }
    final pass =
        commands.createRenderPass(
            gpu.RenderTarget.singleColor(
              gpu.ColorAttachment(
                texture: colors[slot],
                clearValue: Vector4(.05, .07, .15, 1),
              ),
              depthStencilAttachment: gpu.DepthStencilAttachment(
                texture: depth,
                depthClearValue: 1,
              ),
            ),
          )
          ..bindPipeline(pipeline)
          ..setDepthWriteEnable(true)
          ..setDepthCompareOperation(.less)
          ..bindUniform(pipeline.vertexShader.getUniformSlot('Camera'), camera)
          ..bindUniform(
            pipeline.vertexShader.getUniformSlot('Palette'),
            palette.view,
          )
          ..bindVertexBuffer(geometry.vertices);
    if (path == .direct) {
      var offset = 0;
      for (var i = 0; i < _buckets; i++) {
        final n = sizes[i];
        if (n == 0) continue;
        pass.bindVertexBuffer(
          gpu.BufferView(
            streams[slot].buffer,
            offsetInBytes: offset,
            lengthInBytes: n * 16,
          ),
          slot: 1,
        );
        geometry.draw(pass, i, instanceCount: n);
        offset += n * 16;
      }
    } else {
      pass.bindVertexBuffer(visible, slot: 1);
      if (path == .loop) {
        pass.bindIndexBuffer(geometry.indices, .int32);
        for (var i = 0; i < _buckets; i++) {
          backend.drawIndexedIndirectPass(
            pass,
            draws.buffer,
            offsetInBytes: i * gpu.IndexedDrawList.stride,
          );
        }
      } else {
        multi!.execute(pass);
      }
    }
    final done = Completer<gpu.CompletionStatus>();
    commands.submit(completionCallback: done.complete);
    if (await done.future != .successful) throw StateError('Failed submission');
  }

  Future<Map<String, int>> verify(int frame) async {
    await draw(frame);
    if (path != .direct) {
      cpuCull(_camera(frame));
      Future<Uint32List> read(gpu.BufferView v) async => Uint32List.sublistView(
        await backend.readBufferAsync(v.buffer, lengthInBytes: v.lengthInBytes),
      );
      final n = (await read(drawCount)).single;
      final words = await read(draws);
      final seen = <int>{};
      if (n != sizes.where((s) => s > 0).length) {
        throw StateError('Unexpected draw count $n');
      }
      for (var i = 0; i < n; i++) {
        final j = i * 5, b = words[j + 4] ~/ _capacity;
        final range = geometry.ranges[b];
        if (!seen.add(b) ||
            words[j] != range.indexCount ||
            words[j + 1] != sizes[b] ||
            words[j + 2] != range.firstIndex ||
            words[j + 3] != 0 ||
            words[j + 4] != b * _capacity) {
          throw StateError('Incorrect range $b at frame $frame');
        }
      }
    }
    final pixels = await backend.readTextureAsync(colors[frame % _depth]);
    final prefix = Platform.environment['SKYLINE_CAPTURE'];
    if (prefix != null) await File('$prefix-$frame.rgba').writeAsBytes(pixels);
    var triangles = 0, instances = 0;
    for (var i = 0; i < _buckets; i++) {
      instances += sizes[i];
      triangles += sizes[i] * geometry.ranges[i].indexCount ~/ 3;
    }
    return {
      'frame': frame,
      'draws': sizes.where((s) => s > 0).length,
      'instances': instances,
      'triangles': triangles,
    };
  }

  void dispose() {
    multi?.dispose();
    for (final b in _buffers) {
      backend.host.releaseBuffer(b);
    }
    for (final t in [...colors, depth]) {
      backend.host.releaseTexture(t);
    }
    geometry.dispose();
    palette.dispose();
  }
}

/// The three GPU paths consume the same compacted records. The loop
/// submits all slots and the counted ICB executes only the active prefix.
Future<void> benchmarkSkyline(
  gpu.GpuBackend backend,
  gpu.ShaderLibrary library, {
  SkylinePath path = SkylinePath.direct,
  gpu.ShaderLibrary? compute,
}) async {
  final scene = _Skyline(backend, library, path, compute);
  Future<void> run(int frames) async {
    final pending = <Future<void>>[];
    for (var i = 0; i < frames; i++) {
      if (pending.length == _depth) await pending.removeAt(0);
      pending.add(scene.draw(i));
    }
    await Future.wait(pending);
  }

  try {
    const samples = 180;
    await run(30);
    final timer = Stopwatch()..start();
    await run(samples);
    timer.stop();
    final checks = [
      for (final i in [0, 89, 179]) await scene.verify(i),
    ];
    stdout.writeln(
      'SKYLINE ${jsonEncode({'path': path.name, 'frames': samples, 'us': timer.elapsedMicroseconds, 'checks': checks})}',
    );
  } finally {
    scene.dispose();
  }
}
