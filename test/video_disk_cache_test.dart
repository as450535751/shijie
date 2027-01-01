import 'package:duanju_app/app_language.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _CacheAccess extends Fake implements LocalStore {
  _CacheAccess(this.locked);

  @override
  final bool locked;

  @override
  LocalProfile get profile => locked
      ? const LocalProfile.defaultAdmin()
      : const LocalProfile(id: 'guest', name: 'guest');
}

void main() {
  test('repositories without native cache retain safe defaults', () async {
    final repository = FakeRepository();
    expect(await repository.videoCache(), isNull);
    await expectLater(
      repository.setVideoCacheCapacity(0),
      throwsA(isA<AppFailure>()),
    );
  });

  test('only an unlocked admin can change the disk budget', () async {
    for (final locked in [false, true]) {
      final repository = NativeRepository()..access = _CacheAccess(locked);
      await expectLater(
        repository.setVideoCacheCapacity(16 << 30),
        throwsA(
          isA<AppFailure>().having(
            (e) => e.rawMessage == tr('仅管理员可修改本机资源设置'),
            'admin permission',
            isTrue,
          ),
        ),
      );
    }
  });
}
