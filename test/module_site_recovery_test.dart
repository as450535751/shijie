import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/local_profiles.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/modules/module_install.dart';
import 'package:flutter_test/flutter_test.dart';

const _id = 'demo';
const _policy = 'demo-v1';
const _pages = ['https://one.invalid/list', 'https://two.invalid/'];
const _origin = 'https://site.invalid';
const _guest = LocalProfile(id: 'guest', name: 'Guest');

Map<String, dynamic> _recovery({
  bool enabled = false,
  bool pinned = false,
  String active = '',
  String policy = _policy,
  List<String> pages = _pages,
}) => {
  'publishPages': pages,
  'policyId': policy,
  'enabled': enabled,
  'pinned': pinned,
  'activeSite': active,
};

Map<String, dynamic> _status({
  bool enabled = false,
  bool pinned = false,
  String active = '',
  String policy = _policy,
  List<String> pages = _pages,
}) => {
  'site': pinned ? _origin : active,
  'publishPage': pages.first,
  'autoSiteRecovery': _recovery(
    enabled: enabled,
    pinned: pinned,
    active: active,
    policy: policy,
    pages: pages,
  ),
};

Map<String, dynamic> _preview({bool update = false}) => {
  'id': _id,
  'name': 'Demo',
  'installed': update,
  'token': 'demo',
  'autoSiteRecovery': _recovery(enabled: true),
};

class _Store extends Fake implements LocalStore {
  @override
  bool locked = false;
  @override
  int profileEpoch = 1;
  @override
  LocalProfile profile = const LocalProfile.defaultAdmin();
  int enabled = 0;
  void Function()? afterEnable;

  @override
  void sourcesChanged() {}

  @override
  Future<void> setSourceEnabled(String source, bool value) async {
    if (value && source == _id) enabled++;
    afterEnable?.call();
  }
}

class _Legacy extends AppRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Core {
  final store = _Store();
  late final repo = NativeRepository.withRequest(send)..access = store;
  final sent = <Map<String, dynamic>>[];
  String installedId = _id;
  String fail = '';
  bool devices = false;
  Map<String, dynamic> status = _status();
  Map<String, dynamic>? reply;
  void Function(String)? waiting;
  void Function(String)? responding;

  int count(String action) =>
      sent.where((input) => input['action'] == action).length;
  int get writes => count('moduleSiteRecovery');

  Future<Map<String, dynamic>> send(
    String body, {
    void Function()? beforeSend,
  }) async {
    final input = jsonDecode(body) as Map<String, dynamic>;
    final action = input['action'] as String;
    waiting?.call(action);
    beforeSend?.call();
    sent.add(input);
    responding?.call(action);
    if (fail == action) return {'ok': false, 'error': 'demo'};
    final data = switch (action) {
      'prepareModule' => {
        'modules': [_preview(), _preview()..remove('token')],
      },
      'modules' => {
        'items': [
          {
            'id': _id,
            'name': 'Demo',
            'autoSiteRecovery': _recovery(enabled: true),
          },
        ],
      },
      'installModule' => {
        'source': installedId,
        'sources': [
          {
            'id': installedId,
            'name': 'Demo',
            'available': true,
            'siteRotation': true,
            'devices': devices,
          },
        ],
      },
      'sourceDevices' => {'ready': false},
      'moduleWrite' || 'moduleRestore' => {'sources': <Object>[]},
      'customAction' => status,
      'moduleSiteRecovery' =>
        reply ?? _status(enabled: input['command'] == 'enable'),
      _ => throw UnsupportedError('Unexpected action'),
    };
    return {'ok': true, 'data': data};
  }

  Future<String?> install({bool allow = true, bool update = false}) =>
      applyModuleInstall(
        repo,
        store,
        SourceModule.fromJson(_preview(update: update)),
        allowSiteRecovery: allow,
      );
}

Future<Map<String, dynamic>> _set(
  AppRepository repository, {
  String id = _id,
  bool enabled = true,
  String policy = _policy,
}) => repository.setModuleSiteRecovery(id, enabled: enabled, policyId: policy);

Future<void> _rejected(Future<Object?> action) async {
  var rejected = false;
  try {
    await action;
  } on AppFailure {
    rejected = true;
  }
  expect(rejected, isTrue);
}

void main() {
  late _Core core;
  setUp(() {
    final sites = SourceSite.allValues;
    addTearDown(() => SourceSite.install(sites));
    core = _Core();
  });

  group('site metadata', () {
    test('old status and previews retain manual data only', () {
      final status = ModuleSiteStatus.fromJson({
        'site': _origin,
        'publishPage': _pages.first,
      });
      expect(
        status.site == _origin && status.publishPage == _pages.first,
        isTrue,
      );
      expect(status.autoSiteRecovery == null, isTrue);
      final old = SourceModule.fromJson({'id': _id, 'name': 'Demo'});
      expect(old.autoSiteRecovery == null, isTrue);
    });

    test('manifest support and malformed metadata never grant consent', () {
      for (final invalid in <Object?>[
        null,
        true,
        {'enabled': true, 'publishPages': _pages},
        _recovery(policy: ' '),
        _recovery(pages: []),
        _recovery(pages: [..._pages, ..._pages]),
        _recovery(pages: [_pages.first, _pages.first]),
        _recovery(pages: ['http://one.invalid']),
        _recovery(pages: ['$_origin?test']),
        _recovery(pages: ['$_origin#part']),
        _recovery(pages: ['$_origin:443']),
        _recovery(pages: ['$_origin/head/../sites']),
        _recovery(pages: ['$_origin//sites']),
        _recovery(pages: ['https://127.0.0.1']),
        _recovery()..['publishPages'] = [true],
        _recovery()..['pinned'] = 1,
        _recovery()..['enabled'] = 'true',
        _recovery(active: _pages.first),
      ]) {
        expect(ModuleSiteRecovery.tryParse(invalid) == null, isTrue);
      }
    });

    test('omitted flags default to off and ordered pages are copied', () {
      final pages = [..._pages];
      final recovery = ModuleSiteRecovery.tryParse({
        'publishPages': pages,
        'policyId': _policy,
      })!;
      pages.clear();
      expect(!recovery.pinned && !recovery.enabled, isTrue);
      expect(recovery.activeSite.isEmpty, isTrue);
      expect(recovery.publishPages.length, 2);
      expect(recovery.publishPages.first == _pages.first, isTrue);
    });

    test(
      'preview ignores consent even for updates; installed state survives',
      () async {
        final previews = await core.repo.prepareModule(indexed: _id);
        expect(previews.length, 2);
        expect(
          previews.every((p) => p.autoSiteRecovery?.enabled == false),
          isTrue,
        );
        final update = SourceModule.fromJson(_preview(update: true));
        expect(update.installed && !update.autoSiteRecovery!.enabled, isTrue);
        final installed = (await core.repo.modules()).single;
        expect(installed.autoSiteRecovery?.enabled == true, isTrue);
      },
    );

    test('automatic, fixed and reset statuses remain distinct', () {
      final active = ModuleSiteStatus.fromJson(
        _status(enabled: true, active: _origin),
      );
      final fixed = ModuleSiteStatus.fromJson(_status(pinned: true));
      final reset = ModuleSiteStatus.fromJson(_status());
      expect(
        active.site == _origin &&
            active.autoSiteRecovery!.activeSite == _origin,
        isTrue,
      );
      expect(
        active.autoSiteRecovery!.enabled && !active.autoSiteRecovery!.pinned,
        isTrue,
      );
      expect(fixed.autoSiteRecovery!.pinned && fixed.site == _origin, isTrue);
      expect(reset.site.isEmpty && !reset.autoSiteRecovery!.enabled, isTrue);
    });

    test(
      'confirmation is bound to the entire displayed policy and command',
      () {
        final shown = ModuleSiteRecovery.tryParse(_recovery())!;
        final enabled = ModuleSiteRecovery.tryParse(_recovery(enabled: true))!;
        final reordered = ModuleSiteRecovery.tryParse(
          _recovery(enabled: true, pages: _pages.reversed.toList()),
        )!;
        expect(enabled.confirms(shown, requested: true), isTrue);
        expect(enabled.confirms(shown, requested: false), isFalse);
        expect(reordered.confirms(shown, requested: true), isFalse);
        expect(shown.confirms(enabled, requested: false), isTrue);
      },
    );
  });

  group('management bridge', () {
    test('repository default rejects the new action', () async {
      await _rejected(_set(_Legacy()));
    });

    test('enable and disable use only the four management fields', () async {
      for (final enabled in [true, false]) {
        final data = await _set(core.repo, enabled: enabled);
        final input = core.sent.last;
        expect(input.length, 4);
        expect(input['action'] == 'moduleSiteRecovery', isTrue);
        expect(input['source'] == _id && input['message'] == _policy, isTrue);
        expect(input['command'] == (enabled ? 'enable' : 'disable'), isTrue);
        expect(
          ModuleSiteStatus.fromJson(data).autoSiteRecovery?.enabled == enabled,
          isTrue,
        );
      }
      expect(core.writes, 2);
      expect(core.repo.catalogUpdates.detailRevision, 2);
    });

    test('absent access, background, locked and guest cannot send', () async {
      await _rejected(_set(NativeRepository.withRequest(core.send)));
      final background = NativeRepository.withRequest(
        core.send,
        background: true,
      )..access = core.store;
      await _rejected(_set(background));
      core.store.locked = true;
      await _rejected(_set(core.repo));
      core.store.locked = false;
      core.store.profile = _guest;
      await _rejected(_set(core.repo));
      await _rejected(_set(core.repo, enabled: false));
      expect(core.sent.length, 0);
    });

    test('missing policy and invalid source cannot send', () async {
      await _rejected(_set(core.repo, policy: ' '));
      await _rejected(_set(core.repo, id: ''));
      expect(core.sent.length, 0);
    });

    test(
      'queued work checks epoch, role, lock and store again at dispatch',
      () async {
        for (final change in <void Function()>[
          () => core.store.profileEpoch++,
          () => core.store.profile = _guest,
          () => core.store.locked = true,
          () => core.repo.access = _Store(),
        ]) {
          core = _Core();
          core.waiting = (_) => change();
          await _rejected(_set(core.repo));
          expect(core.writes, 0);
        }
      },
    );

    test('late results after profile change or lock are discarded', () async {
      for (final change in <void Function()>[
        () => core.store.profileEpoch++,
        () => core.store.locked = true,
        () => core.repo.access = _Store(),
      ]) {
        core = _Core();
        core.responding = (_) => change();
        await _rejected(_set(core.repo));
        expect(core.writes, 1);
        expect(core.repo.catalogUpdates.detailRevision, 0);
      }
    });

    test(
      'old, pinned, mismatched and negative replies cannot confirm',
      () async {
        for (final reply in [
          <String, dynamic>{},
          _status(enabled: true)..remove('site'),
          _status(enabled: true, pinned: true),
          _status(enabled: true, policy: 'other'),
          _status(),
          _status(enabled: true)..['error'] = 'demo',
        ]) {
          core.reply = reply;
          await _rejected(_set(core.repo));
        }
        expect(core.repo.catalogUpdates.detailRevision, 0);
      },
    );

    test(
      'legacy commands and custom actions never use the management action',
      () async {
        for (final command in [
          'siteStatus',
          'sitePublication',
          'siteProbe',
          'siteActivate',
          'siteReset',
        ]) {
          await core.repo.moduleSite(_id, command);
        }
        await core.repo.customActionRun(_id, 'moduleSiteRecovery');
        expect(core.count('customAction'), 6);
        expect(core.writes, 0);
      },
    );

    test('editing or restoring a module never issues a grant', () async {
      await core.repo.moduleWrite(_id, code: '', manifest: '{}');
      await core.repo.moduleRestore(_id);
      expect(core.count('moduleWrite'), 1);
      expect(core.count('moduleRestore'), 1);
      expect(core.writes, 0);
    });
  });

  group('explicit installation consent', () {
    test(
      'single install and update grant only after checking installed status',
      () async {
        for (final update in [false, true]) {
          core = _Core();
          final notice = await core.install(update: update);
          expect(notice == null, isTrue);
          expect(core.store.enabled, update ? 0 : 1);
          expect(core.sent.length, 3);
          expect(core.sent.first['action'] == 'installModule', isTrue);
          expect(core.sent[1]['command'] == 'siteStatus', isTrue);
          expect(core.sent.last['message'] == _policy, isTrue);
          expect(core.writes, 1);
        }
      },
    );

    test(
      'unchecked choice and ordinary calls do not consult or grant recovery',
      () async {
        await core.install(allow: false);
        await applyModuleInstall(
          core.repo,
          core.store,
          SourceModule.fromJson(_preview(update: true)),
        );
        expect(core.count('installModule'), 2);
        expect(core.sent.length, 2);
      },
    );

    test('indexed batches and backup restores never opt in', () async {
      for (final enable in [true, false]) {
        await installIndexedModules(core.repo, core.store, const [
          ModuleIndexEntry(id: _id, name: 'Demo', version: '1.0.0'),
        ], enable: enable);
      }
      expect(core.count('installModule'), 2);
      expect(core.count('customAction'), 0);
      expect(core.store.enabled, 1);
      expect(core.writes, 0);
    });

    test('failed installation sends no follow-up request', () async {
      core.fail = 'installModule';
      await _rejected(core.install());
      expect(core.sent.length, 1);
      expect(core.writes, 0);
    });

    test(
      'different installed ID cannot receive permission or be enabled',
      () async {
        core.installedId = 'other';
        expect((await core.install()) != null, isTrue);
        expect(core.sent.length, 1);
        expect(core.writes, 0);
      },
    );

    test(
      'a different repository user cannot accept the displayed preview',
      () async {
        core.repo.access = _Store();
        await _rejected(core.install());
        expect(core.sent.length, 0);
      },
    );

    test(
      'the installation reply cannot authorize after a role change',
      () async {
        core.responding = (action) {
          if (action == 'installModule') core.store.profile = _guest;
        };
        expect((await core.install()) != null, isTrue);
        expect(core.store.enabled, 0);
        expect(core.sent.length, 1);
      },
    );

    test(
      'a lock during local enablement ends work after installation',
      () async {
        core.store.afterEnable = () {
          core.store.locked = true;
          throw StateError('Locked');
        };
        expect((await core.install()) != null, isTrue);
        expect(core.count('installModule'), 1);
        expect(core.writes, 0);
      },
    );

    test(
      'stale, missing, changed and pinned policies do not send grants',
      () async {
        for (final status in [
          <String, dynamic>{'site': ''},
          _status()..['error'] = 'demo',
          _status()..remove('site'),
          _status(policy: 'new'),
          _status(pages: _pages.reversed.toList()),
          _status(pinned: true),
        ]) {
          core.status = status;
          expect((await core.install()) != null, isTrue);
        }
        expect(core.writes, 0);
      },
    );

    test('already enabled identical policy does not reauthorize', () async {
      core.status = _status(enabled: true);
      expect((await core.install()) == null, isTrue);
      expect(core.writes, 0);
    });

    test(
      'role, profile, epoch and lock are rechecked after source activation',
      () async {
        for (final change in <void Function()>[
          () => core.store.profile = _guest,
          () => core.store.profile = const LocalProfile(
            id: 'other',
            name: 'Demo',
            admin: true,
          ),
          () => core.store.profileEpoch++,
          () => core.store.locked = true,
        ]) {
          core = _Core();
          core.store.afterEnable = change;
          expect((await core.install()) != null, isTrue);
          expect(core.writes, 0);
        }
      },
    );

    test('admin switch while reading status prevents a grant', () async {
      core.responding = (action) {
        if (action == 'customAction') core.store.profileEpoch++;
      };
      expect((await core.install()) != null, isTrue);
      expect(core.writes, 0);
    });

    test(
      'admin switch while dispatching a grant keeps installation success',
      () async {
        core.waiting = (action) {
          if (action == 'moduleSiteRecovery') core.store.profileEpoch++;
        };
        expect((await core.install()) != null, isTrue);
        expect(core.count('installModule'), 1);
        expect(core.writes, 0);
      },
    );

    test('an unconfirmed installation grant never retries itself', () async {
      core.reply = _status(enabled: true, pages: _pages.reversed.toList());
      expect((await core.install()) != null, isTrue);
      expect(core.writes, 1);
    });

    test(
      'failure after installation returns a notice without retrying',
      () async {
        for (final action in ['customAction', 'moduleSiteRecovery']) {
          core = _Core()..fail = action;
          expect((await core.install()) != null, isTrue);
          expect(core.count('installModule'), 1);
          expect(core.store.enabled, 1);
          expect(core.writes, action == 'customAction' ? 0 : 1);
        }
      },
    );

    test('registration and permission notices both survive', () async {
      core.devices = true;
      core.fail = 'moduleSiteRecovery';
      final notice = await core.install();
      expect(notice?.split('\n').length, 2);
      expect(core.count('sourceDevices'), 2);
      expect(core.writes, 1);
    });
  });
}
