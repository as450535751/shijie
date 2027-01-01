import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/modules/module_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _EditorRepository extends FakeRepository {
  @override
  Future<Map<String, String>> moduleRead(String id) async => {
    'code': 'const host = "example"; // example',
    'manifest': '{"name":"example"}',
  };
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

TextEditingController _source(WidgetTester tester) => tester
    .widget<TextField>(
      find.byWidgetPredicate((widget) => widget is TextField && widget.expands),
    )
    .controller!;

void main() {
  testWidgets(
    'find, replace, and retain independent undo histories across files',
    (tester) async {
      await tester.pumpWidget(
        AppScope(
          repository: _EditorRepository(),
          child: const MaterialApp(home: ModuleEditorPage(moduleId: 'test')),
        ),
      );
      await tester.pumpAndSettle();
      const original = 'const host = "example"; // example';
      final code = _source(tester);
      expect(code.text, original);
      await tester.tap(find.byTooltip('查找和替换'));
      await tester.pumpAndSettle();
      await tester.enterText(_field('查找'), 'example');
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      await tester.tap(find.byTooltip('下一个'));
      await tester.pumpAndSettle();
      expect(code.selection.start, original.lastIndexOf('example'));
      expect(find.text('2/2'), findsOneWidget);

      await tester.enterText(_field('替换为'), 'newhost');
      await tester.tap(find.text('全部替换'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(code.text, 'const host = "newhost"; // newhost');

      await tester.tap(find.text('manifest.json'));
      await tester.pumpAndSettle();
      final manifest = _source(tester);
      expect(find.text('1/1'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '替换'));
      await tester.pump(const Duration(milliseconds: 700));
      expect(manifest.text, '{"name":"newhost"}');

      await tester.tap(find.text('main.js •'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('撤销'));
      await tester.pumpAndSettle();
      expect(code.text, original);
      expect(manifest.text, '{"name":"newhost"}');
      expect(find.text('main.js'), findsOneWidget);

      await tester.tap(find.byTooltip('重做'));
      await tester.pumpAndSettle();
      expect(code.text, 'const host = "newhost"; // newhost');
    },
  );
  testWidgets('compact editor keeps find and replace visible', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      AppScope(
        repository: _EditorRepository(),
        child: const MaterialApp(home: ModuleEditorPage(moduleId: 'test')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('查找和替换'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('查找'), 'example');
    await tester.pumpAndSettle();

    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('全部替换').hitTestable(), findsOneWidget);
    expect(find.text('第 1 行 · 第 22 列'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
