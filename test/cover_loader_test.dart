import 'dart:async';

import 'package:duanju_app/cover_loader.dart';
import 'package:duanju_app/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CoverRepository extends FakeRepository {
  final started = <String>[];
  final pending = <String, Completer<String>>{};

  @override
  Future<String> cover(Drama drama, {bool force = false}) {
    started.add(drama.id);
    return (pending[drama.id] = Completer<String>()).future;
  }
}

String _id(int index) => 'hongguo:$index';

void main() {
  testWidgets('four eager covers start early and remain cancellable', (
    tester,
  ) async {
    final repository = _CoverRepository();
    final requests = [
      for (var index = 0; index < 7; index++)
        CoverLoader.request(repository, drama('$index'), eager: true),
    ];
    requests.first.cancel();
    await tester.pump(Duration.zero);
    expect(repository.started, [_id(1), _id(2), _id(3), _id(4)]);
    requests.last.cancel();
    await tester.pump(const Duration(milliseconds: 149));
    expect(repository.started, hasLength(4));
    await tester.pump(const Duration(milliseconds: 1));
    expect(repository.started.last, _id(5));
    expect(repository.started, hasLength(5));
    for (final completer in repository.pending.values) {
      completer.complete('');
    }
    await tester.pump();
  });

  testWidgets('covers wait briefly, run six at a time, newest first', (
    tester,
  ) async {
    final repository = _CoverRepository();
    CoverRequest request(int index) =>
        CoverLoader.request(repository, drama('$index'));
    final requests = {
      for (var index = 0; index < 8; index++) index: request(index),
    };

    await tester.pump(const Duration(milliseconds: 100));
    expect(repository.started, isEmpty);
    requests[7]!.cancel();
    await tester.pump(const Duration(milliseconds: 60));
    expect(repository.started, [
      for (var index = 0; index < 6; index++) _id(index),
    ]);

    requests[8] = request(8);
    requests[9] = request(9);
    await tester.pump(const Duration(milliseconds: 160));
    expect(repository.started, hasLength(6));

    repository.pending[_id(0)]!.complete('/covers/0.jpg');
    expect(await requests[0]!.file, '/covers/0.jpg');
    await tester.pump();
    expect(repository.started.last, _id(9));

    requests[8]!.cancel();
    repository.pending[_id(1)]!.completeError(StateError('失败'));
    await expectLater(requests[1]!.file, throwsStateError);
    await tester.pump();
    expect(repository.started.last, _id(6));

    repository.pending[_id(2)]!.complete('/covers/2.jpg');
    await tester.pump();
    expect(repository.started, hasLength(8));
    expect(repository.started, isNot(contains(_id(7))));
    expect(repository.started, isNot(contains(_id(8))));

    for (final completer in repository.pending.values) {
      if (!completer.isCompleted) completer.complete('');
    }
    await tester.pump();
  });
}
