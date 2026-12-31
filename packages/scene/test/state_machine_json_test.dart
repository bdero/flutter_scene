// Covers the state machine's own data version in the document format.

import 'dart:convert';

import 'package:scene/scene.dart';
import 'package:test/test.dart';

void main() {
  SceneDocument withMachine() {
    final doc = SceneDocument();
    doc.createNode(name: 'root', root: true);
    doc.addResource(
      AnimationStateMachineResource(
        doc.newId(),
        name: 'doors',
        states: [MachineState('closed'), MachineState('open')],
        transitions: [MachineTransition(from: 'closed', to: 'open')],
      ),
    );
    return doc;
  }

  Map<String, dynamic> machineOf(Map<String, dynamic> json) =>
      (json['resources'] as Map).values.single as Map<String, dynamic>;

  test('a machine records the data version it was written with', () {
    final json = jsonDecode(writeFscene(withMachine())) as Map<String, dynamic>;
    expect(
      machineOf(json)['version'],
      AnimationStateMachineResource.dataVersion,
    );
  });

  test('a machine with no version reads as the first', () {
    final json = jsonDecode(writeFscene(withMachine())) as Map<String, dynamic>;
    machineOf(json).remove('version');
    final machine = readFscene(
      jsonEncode(json),
    ).resources.values.whereType<AnimationStateMachineResource>().single;
    expect(machine.states.map((s) => s.name), ['closed', 'open']);
  });

  test('a machine from a later engine is refused, not misread', () {
    final json = jsonDecode(writeFscene(withMachine())) as Map<String, dynamic>;
    machineOf(json)['version'] = AnimationStateMachineResource.dataVersion + 1;
    expect(
      () => readFscene(jsonEncode(json)),
      throwsA(isA<FsceneVersionException>()),
    );
  });
}
