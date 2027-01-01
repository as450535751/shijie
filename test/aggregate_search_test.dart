import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/search/search_page.dart';
import 'package:duanju_app/ui/widgets/search_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _SearchRepository extends FakeRepository {
  bool cancelledOldQuery = false;
  final requests = <(String, String, int)>[];

  @override
  Future<CatalogPage> searchCatalogPage(
    String source,
    String query,
    int page,
    Future<void> cancelled,
  ) async {
    requests.add((source, query, page));
    if (source != 'hongguo') return CatalogPage([]);
    if (query == '旧查询') {
      await cancelled;
      cancelledOldQuery = true;
      return CatalogPage([]);
    }
    return CatalogPage(
      [drama('page-$page', title: '结果第$page页')],
      hasMore: page == 1,
      page: page,
    );
  }
}

void main() {
  testWidgets(
    'local search merges favorites, history and completed downloads',
    (tester) async {
      final store = await openStore();
      final favorite = drama('favorite', title: '本地剧名 １');
      final history = drama('history', title: '本地剧名 ２');
      final downloaded = drama('downloaded', title: '本地剧名 ３');
      final pending = drama('pending', title: '本地剧名 ４');
      await tester.runAsync(() async {
        await store.toggleFavorite(favorite);
        await store.saveWatch(watching(history));
      });
      final repository = _SearchRepository()
        ..jobs = [
          DownloadJob(
            id: 'complete',
            drama: downloaded,
            episode: Episode({}, 1),
            state: 'completed',
          ),
          DownloadJob(
            id: 'pending',
            drama: pending,
            episode: Episode({}, 1),
            state: 'queued',
          ),
        ];
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          child: MaterialApp(
            home: SearchPage(
              store: store,
              source: SourceSite.byId('hongguo'),
              startLocal: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(favorite.title), findsOneWidget);
      expect(find.text(history.title), findsOneWidget);
      expect(find.text(downloaded.title), findsOneWidget);
      expect(find.text(pending.title), findsNothing);

      final field = tester.widget<SearchField>(find.byType(SearchField).first);
      field.onChanged!.call('本地剧名3');
      await tester.pumpAndSettle();
      expect(find.text(downloaded.title), findsOneWidget);
      expect(find.text(favorite.title), findsNothing);
      expect(repository.catalogRequests, isEmpty);
      expect(repository.requests, isEmpty);
    },
  );

  testWidgets(
    'aggregate search cancels old requests and loads a source next page',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = await openStore();
      final repository = _SearchRepository();
      await tester.pumpWidget(
        AppScope(
          repository: repository,
          child: MaterialApp(
            home: SearchPage(store: store, source: SourceSite.byId('hongguo')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('全网聚合').first);
      await tester.pumpAndSettle();

      final field = tester.widget<SearchField>(find.byType(SearchField).first);
      field.onSubmitted('旧查询');
      await tester.pump();
      field.onSubmitted('新查询');
      await tester.pumpAndSettle();

      expect(repository.cancelledOldQuery, isTrue);
      expect(find.text('结果第1页'), findsOneWidget);
      await tester.ensureVisible(find.text('加载更多'));
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      expect(repository.requests, contains(('hongguo', '新查询', 2)));
      expect(find.text('结果第2页'), findsOneWidget);
      expect(find.text('加载更多'), findsNothing);
    },
  );
}
