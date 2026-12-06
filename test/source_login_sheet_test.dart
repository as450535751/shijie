import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/custom_action_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _AccountRepository extends FakeRepository {
  _AccountRepository({this.fields});

  final List<Map<String, Object>>? fields;
  final sources = <String>[];
  bool signedIn = false;
  Map<String, dynamic>? loginPayload;

  @override
  Future<Map<String, dynamic>> sourceAccount(
    String source,
    String command, {
    Map<String, dynamic>? payload,
  }) async {
    sources.add(source);
    if (command == 'login') {
      signedIn = true;
      loginPayload = Map.of(payload ?? const {});
      return {'close': true};
    }
    return {'loggedIn': signedIn, 'fields': ?fields};
  }
}

void main() {
  testWidgets('declared account form fields preserve multiline input', (
    tester,
  ) async {
    final repository = _AccountRepository(
      fields: const [
        {'key': 'token', 'label': '访问令牌', 'type': 'multiline', 'maxLength': 60},
      ],
    );
    await tester.pumpWidget(
      AppScope(
        repository: repository,
        child: MaterialApp(
          home: Scaffold(
            body: CustomActionSheet(
              source: 'another-module',
              title: '登录',
              account: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    expect(
      tester.widget<TextField>(field).keyboardType,
      TextInputType.multiline,
    );
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(find.text('请填写访问令牌'), findsOneWidget);
    expect(repository.loginPayload, isNull);
    await tester.enterText(field, '凭据一\n凭据二');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(repository.loginPayload, {'token': '凭据一\n凭据二'});
  });

  testWidgets(
    'playback login waits for the selected source to confirm success',
    (tester) async {
      final repository = _AccountRepository();
      bool? loginResult;
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  return TextButton(
                    onPressed: () async {
                      loginResult = await CustomActionSheet.show(
                        context,
                        source: 'another-module',
                        title: '站源登录',
                        account: true,
                        finishOnLogin: true,
                      );
                    },
                    child: const Text('打开'),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(loginResult, isNull);
      await tester.tap(find.text('登录'));
      await tester.pumpAndSettle();
      expect(loginResult, isTrue);
      expect(repository.sources, [
        'another-module',
        'another-module',
        'another-module',
      ]);
    },
  );
}
