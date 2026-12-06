import 'package:duanju_app/source_modules.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/modules/modules_page.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/theme/operation_skin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _ModuleRepository extends FakeRepository {
  @override
  Future<List<SourceModule>> modules() async => const [
    SourceModule(id: 'hongguo', name: '已安装测试源', installed: true),
  ];
}

void main() {
  testWidgets('batch controls are split and only in the installed tab', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: _ModuleRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(home: ModulesPage(store: store)),
      ),
    );
    await tester.pumpAndSettle();
    final batch = find.byTooltip('批量操作');
    expect(
      find.ancestor(of: batch, matching: find.byType(AppBar)),
      findsOneWidget,
    );
    await tester.tap(batch);
    await tester.pumpAndSettle();
    final select = find.widgetWithText(TextButton, '全选当前筛选');
    final enable = find.widgetWithText(OutlinedButton, '启用');
    expect(
      tester.getTopLeft(enable).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(select).dy),
    );

    await tester.tap(find.text('模块仓库'));
    await tester.pumpAndSettle();
    final add = find.byTooltip('添加仓库');
    final refresh = find.byTooltip('刷新');
    expect(tester.getCenter(add).dx, lessThan(tester.getCenter(refresh).dx));
    expect(find.byTooltip('退出批量操作'), findsNothing);
    expect(batch, findsNothing);
    await tester.tap(find.text('已安装'));
    await tester.pumpAndSettle();
    expect(batch, findsOneWidget);
    expect(select, findsNothing);
  });

  testWidgets('frosted navigation and Me show independent history controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await openStore();
    await tester.pumpWidget(
      AppScope(
        repository: FakeRepository(),
        formFactor: FormFactor.phone,
        child: MaterialApp(
          theme: ThemeData(extensions: const [OperationSkin(frosted: true)]),
          home: AppShell(store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final nav = find.byType(NavigationBar);
    expect(
      find.ancestor(of: nav, matching: find.byType(FrostedSurface)),
      findsOneWidget,
    );
    expect(
      tester.widget<NavigationBar>(nav).backgroundColor,
      Colors.transparent,
    );
    await tester.tap(find.byKey(const ValueKey('nav-mine')));
    await tester.pumpAndSettle();
    expect(find.text('最近观看'), findsNothing);

    await tester.runAsync(() => store.setMineHistory(true));
    await tester.pumpAndSettle();
    expect(find.text('最近观看'), findsOneWidget);

    await tester.runAsync(() => store.setHistoryTab(false));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('nav-history')), findsNothing);
    expect(find.text('最近观看'), findsOneWidget);

    await tester.runAsync(() => store.setMineHistory(false));
    await tester.pumpAndSettle();
    expect(find.text('最近观看'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
