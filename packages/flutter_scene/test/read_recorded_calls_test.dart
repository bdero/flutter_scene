// The reader pulls in the usage report parser, which needs dart:io.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:record_use/record_use.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/read_recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/shader_plan.dart';

// The report a release build of a lit cube under a directional light with
// ambient occlusion on handed this package's link hook (Dart 3.15 dev).
const _report = r'''
{
  "constants": [
    {
      "type": "string",
      "value": "ambient_occlusion"
    },
    {
      "type": "string",
      "value": "directional_light"
    },
    {
      "type": "string",
      "value": "normal_map"
    },
    {
      "type": "string",
      "value": "packages/scene3d/assets/materials/physically_based.fmat"
    },
    {
      "type": "set",
      "value": [
        2
      ]
    }
  ],
  "definitions": [
    {
      "path": [
        {
          "kind": "class",
          "name": "FmatMaterial"
        },
        {
          "disambiguators": [
            "static"
          ],
          "kind": "method",
          "name": "define"
        }
      ],
      "uri": "package:scene3d/src/material/fmat_material.dart"
    },
    {
      "path": [
        {
          "disambiguators": [
            "static"
          ],
          "kind": "method",
          "name": "markSceneEntryPoint"
        }
      ],
      "uri": "package:scene3d/src/shader_variants/scene_entry_points.dart"
    }
  ],
  "loading_units": [
    {
      "name": "1"
    }
  ],
  "uses": {
    "static_calls": [
      {
        "definition_index": 0,
        "uses": [
          {
            "loading_unit_index": 0,
            "named": {
              "features": 4
            },
            "positional": [
              3
            ],
            "type": "with_arguments"
          }
        ]
      },
      {
        "definition_index": 1,
        "uses": [
          {
            "loading_unit_index": 0,
            "positional": [
              0
            ],
            "type": "with_arguments"
          },
          {
            "loading_unit_index": 0,
            "positional": [
              1
            ],
            "type": "with_arguments"
          }
        ]
      }
    ]
  }
}''';

void main() {
  test('a build with no report has no calls', () {
    expect(readRecordedCalls(null), isEmpty);
  });

  test('reads each call with its constant arguments', () {
    final calls = readRecordedCalls(
      Recordings.fromJson((jsonDecode(_report) as Map).cast<String, Object?>()),
    );
    expect(calls, hasLength(3));

    final define = calls.singleWhere((call) => call.name == 'define');
    expect(define.scope, 'FmatMaterial');
    expect(define.library, 'package:scene3d/src/material/fmat_material.dart');
    expect(
      define.stringAt(0),
      'packages/scene3d/assets/materials/physically_based.fmat',
    );
    expect(define.stringsNamed('features'), ['normal_map']);
    expect(define.stringsNamed('absent', fallback: const []), isEmpty);

    final markers = calls.where((call) => call.name == 'markSceneEntryPoint');
    expect(markers.every((call) => call.scope == null), isTrue);
    expect(
      {for (final call in markers) call.stringAt(0)},
      {'ambient_occlusion', 'directional_light'},
    );
  });

  test('the calls of a real report plan the variants of that app', () {
    final plan = planShaders3D(
      readRecordedCalls(
        Recordings.fromJson(
          (jsonDecode(_report) as Map).cast<String, Object?>(),
        ),
      ),
    );
    expect(plan.entryPoints, ['ambient_occlusion', 'directional_light']);
    expect(
      [for (final variant in plan.variants) variant.entry],
      // Each loops over the punctual lights, which a second directional
      // light would shade in, and the ones that sample the shadow atlas carry
      // the sun's shadow paths, the last two with its cascades cross-faded.
      [
        'Standard_0003c420',
        'Standard_0003c430',
        'Standard_00020400',
        'Standard_00020410',
        'Standard_0203c420',
        'Standard_0203c430',
      ],
    );
  });

  test('an argument that is not a constant reads as such', () {
    final call = RecordedCall(
      library: 'package:a/a.dart',
      scope: null,
      name: 'f',
      positional: const [notConstant, 3],
      named: const {
        'mixed': ['a', 1],
        'dynamic': notConstant,
      },
    );
    expect(call.stringAt(0), isNull);
    expect(call.stringAt(1), isNull);
    expect(call.stringAt(5), isNull);
    expect(call.stringsNamed('mixed'), isNull);
    expect(call.stringsNamed('dynamic', fallback: const []), isNull);
  });
}
