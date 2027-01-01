import 'dart:async';

import 'package:flutter/foundation.dart';

import 'app_language.dart';
import 'core_bridge.dart';
import 'models.dart';
import 'source_modules.dart';

enum ModuleStep {
  categories('分类'),
  catalog('列表'),
  search('搜索'),
  pagination('分页对比'),
  detail('详情'),
  resolve('取流');

  const ModuleStep(this._label);
  final String _label;
  String get label => tr(_label);
}

enum ModuleOutcome {
  passed('通过'),
  warning('注意'),
  failed('失败');

  const ModuleOutcome(this._label);
  final String _label;
  String get label => tr(_label);
}

class ModuleTestResult {
  const ModuleTestResult({
    required this.step,
    required this.time,
    required this.elapsedMs,
    required this.outcome,
    required this.message,
    this.httpStatus,
  });

  final ModuleStep step;
  final DateTime time;
  final int elapsedMs;
  final ModuleOutcome outcome;
  final String message;
  final int? httpStatus;

  String get summary => [
    step.label,
    outcome.label,
    '$elapsedMs ms',
    if (httpStatus != null) 'HTTP $httpStatus',
  ].join(' · ');
}

class ModuleEvent {
  ModuleEvent(Map<String, dynamic> data)
    : time = DateTime.tryParse(data['time'] as String? ?? '')?.toLocal(),
      name = data['event'] as String? ?? '',
      failed =
          data['level'] == 'error' ||
          intValue(data['httpStatus']) >= 400 ||
          data['blocked'] == true ||
          data['oversized'] == true ||
          data['backoff'] == true,
      detail = [
        data['host'],
        data['message'],
        if (data['httpStatus'] != null) 'HTTP ${data['httpStatus']}',
        data['code'],
        data['client'],
        data['protocol'],
        data['responseType'],
        if (data['elapsedMs'] != null) '${data['elapsedMs']} ms',
        for (final flag in ['blocked', 'oversized', 'backoff'])
          if (data[flag] == true) flag,
      ].whereType<String>().where((value) => value.isNotEmpty).join(' · ');

  final DateTime? time;
  final String name;
  final bool failed;
  final String detail;
  String get text =>
      [if (time != null) time!.toIso8601String(), name, detail].join('\n');
}

typedef _Observation = ({String message, bool warning});
typedef _Check = (ModuleStep, Future<_Observation> Function());

_Observation _report(String message, {bool warning = false}) =>
    (message: message, warning: warning);

class ModuleDebugSession extends ChangeNotifier {
  ModuleDebugSession(this.repository, this.module, {bool? live})
    : live = live ?? module.capabilities.contains('live');

  final AppRepository repository;
  final SourceModule module;
  final bool live;
  String get source => module.id;

  List<CatalogCategory> categories = const [];
  String? categoryId;
  CatalogPage? catalog;
  List<LiveRoom>? rooms;
  DramaDetail? detail;
  Episode? episode;
  LiveRoom? room;
  PlaybackPlan? playback;
  int requestedQuality = 0;
  String query = '';
  int get itemCount => catalog?.items.length ?? rooms?.length ?? 0;
  bool get hasResults => catalog != null || rooms != null;

  final history = <ModuleTestResult>[];
  final results = <ModuleTestResult>[];
  List<_Check> _checks = const [];
  Iterable<ModuleStep> get steps => _checks.map((check) => check.$1);
  ModuleStep? running;
  DateTime? started;
  DateTime? finished;
  bool busy = false;
  bool stopping = false;
  bool _closed = false;
  bool get canRetry =>
      !busy && results.lastOrNull?.outcome == ModuleOutcome.failed;
  bool get canStop =>
      running != null && !stopping && results.length + 1 < _checks.length;

  Map<String, dynamic> diagnostics = const {};
  List<ModuleEvent> events = const [];
  String diagnosticError = '';
  int _revision = 0;
  bool _refreshing = false;
  bool _tracing = false;
  Timer? _timer;

  bool inCurrentRun(ModuleEvent event) {
    final time = event.time;
    final start = started;
    if (time == null || start == null || time.isBefore(start)) return false;
    return finished == null || !time.isAfter(finished!);
  }

  void _updateDiagnostics(Map<String, dynamic> data) {
    diagnostics = data;
    events = (data['items'] as List? ?? const []).reversed
        .whereType<Map<String, dynamic>>()
        .map(ModuleEvent.new)
        .toList();
    diagnosticError = '';
  }

  String get summary => [
    tr('模块调试'),
    if (RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(source)) source,
    if (RegExp(r'^v?\d+(?:\.\d+){0,4}$').hasMatch(module.version))
      module.version,
    if (started != null) started!.toIso8601String(),
    for (final result in results) result.summary,
    if (stopping) tr('已停止'),
  ].join('\n');

  void _notify() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    _timer?.cancel();
    unawaited(_stopTrace());
    _dropPlayback();
    super.dispose();
  }

  void _release(PlaybackPlan? plan) {
    final id = plan?.session;
    if (id != null && id.isNotEmpty) {
      unawaited(repository.release(id).catchError((Object _) {}));
    }
  }

  void _dropPlayback() {
    _release(playback);
    playback = null;
    requestedQuality = 0;
    episode = null;
    room = null;
  }

  void _resetList() {
    _dropPlayback();
    catalog = null;
    rooms = null;
    detail = null;
    query = '';
  }

  void _resetRun() {
    _checks = const [];
    results.clear();
    started = null;
    finished = null;
    stopping = false;
  }

  void selectCategory(String value) {
    if (busy || categoryId == value) return;
    categoryId = value;
    _resetRun();
    _resetList();
    _notify();
  }

  Future<void> refreshDiagnostics({bool periodic = false}) async {
    if (_closed || (periodic && _refreshing)) return;
    final revision = ++_revision;
    _refreshing = true;
    try {
      final data = await repository.moduleDiagnostics(source);
      if (_closed || revision != _revision) return;
      _updateDiagnostics(data);
    } catch (error) {
      if (_closed || revision != _revision) return;
      diagnosticError = '$error';
    } finally {
      if (revision == _revision) {
        _refreshing = false;
        _notify();
      }
    }
  }

  Future<void> clearState() async {
    if (_closed || busy) return;
    busy = true;
    _revision++;
    _refreshing = false;
    _notify();
    try {
      _updateDiagnostics(
        await repository.moduleDiagnostics(source, command: 'clearState'),
      );
      _resetRun();
      _resetList();
      categories = const [];
      categoryId = null;
    } finally {
      busy = false;
      _notify();
    }
  }

  void clearHistory() {
    history.clear();
    _notify();
  }

  void stopAfterStep() {
    if (!canStop) return;
    stopping = true;
    _notify();
  }

  Future<void> retry() async {
    if (_closed || !canRetry) return;
    results.removeLast();
    await _execute();
  }

  Future<void> _run(List<_Check> checks) async {
    if (busy || _closed) return;
    _resetRun();
    _checks = checks;
    started = DateTime.now();
    await _execute();
  }

  Future<void> _stopTrace() async {
    if (!_tracing) return;
    _tracing = false;
    try {
      await repository.moduleDiagnostics(source, command: 'stop');
    } catch (error) {
      diagnosticError = '$error';
    }
  }

  Future<void> _execute() async {
    busy = true;
    stopping = false;
    finished = null;
    running = _checks[results.length].$1;
    _notify();
    try {
      try {
        await repository.moduleDiagnostics(source, command: 'start');
        _tracing = true;
      } catch (error) {
        diagnosticError = '$error';
      }
      if (_closed) return;
      _timer = Timer.periodic(const Duration(seconds: 2), (_) {
        unawaited(refreshDiagnostics(periodic: true));
      });
      for (final (step, action) in _checks.skip(results.length)) {
        if (_closed || stopping) break;
        running = step;
        _notify();
        final time = DateTime.now();
        final clock = Stopwatch()..start();
        String message;
        int? status;
        ModuleOutcome outcome;
        try {
          final report = await action();
          message = report.message;
          outcome = report.warning
              ? ModuleOutcome.warning
              : ModuleOutcome.passed;
        } catch (error) {
          outcome = ModuleOutcome.failed;
          if (error is AppFailure) {
            status = error.status;
            message = [
              error.message,
              if (error.code.isNotEmpty) error.code,
              if (status != null) 'HTTP $status',
            ].join(' · ');
          } else {
            message = '$error';
          }
        }
        if (_closed) return;
        final result = ModuleTestResult(
          step: step,
          time: time,
          elapsedMs: clock.elapsedMilliseconds,
          outcome: outcome,
          message: message,
          httpStatus: status,
        );
        results.add(result);
        history.insert(0, result);
        if (history.length > 100) history.removeLast();
        if (outcome == ModuleOutcome.failed) break;
      }
    } finally {
      _timer?.cancel();
      running = null;
      finished = DateTime.now();
      _notify();
      await _stopTrace();
      if (!_closed) await refreshDiagnostics();
      busy = false;
      _notify();
    }
  }

  Future<void> checkAll(String input) {
    final word = input.trim();
    return _run([
      if (word.isEmpty) (ModuleStep.categories, _loadCategories),
      (
        word.isEmpty ? ModuleStep.catalog : ModuleStep.search,
        () => _loadList(word),
      ),
      if (!live) (ModuleStep.detail, () => _loadDetail(catalog!.items.first)),
      (
        ModuleStep.resolve,
        () {
          if (live) {
            final target = rooms!
                .where((item) => item.liveStatus != false)
                .firstOrNull;
            if (target == null) throw AppFailure(tr('当前列表没有开播的房间'));
            return _resolveRoom(target);
          }
          final episodes = detail!.episodes;
          return _resolve(
            episodes.where((item) => !item.vip).firstOrNull ?? episodes.first,
          );
        },
      ),
    ]);
  }

  Future<void> testCategories() =>
      _run([(ModuleStep.categories, _loadCategories)]);
  Future<void> testCatalog() =>
      _run([(ModuleStep.catalog, () => _loadList(''))]);
  Future<void> testSearch(String input) => _run([
    (
      ModuleStep.search,
      () {
        final word = input.trim();
        if (word.isEmpty) throw AppFailure(tr('输入搜索关键词'));
        return _loadList(word);
      },
    ),
  ]);
  Future<void> testDetail(Drama drama) =>
      _run([(ModuleStep.detail, () => _loadDetail(drama))]);
  Future<void> testEpisode(Episode item, {int quality = 0}) =>
      _run([(ModuleStep.resolve, () => _resolve(item, quality: quality))]);
  Future<void> testRoom(LiveRoom item) =>
      _run([(ModuleStep.resolve, () => _resolveRoom(item))]);
  Future<void> comparePages() => _run([(ModuleStep.pagination, _compare)]);

  Future<_Observation> _loadCategories() async {
    _resetList();
    final previous = categoryId;
    final items = live
        ? _liveCategories(await repository.liveCategories(source))
        : await repository.categories(source, force: true);
    final unique = {for (final item in items) item.id: item};
    categories = unique.values.toList();
    categoryId = unique.containsKey(previous)
        ? previous
        : categories.firstOrNull?.id;
    if (categories.isEmpty) return _report(tr('未返回分类，使用默认列表'), warning: true);
    return _report(
      '${tr('共 {0} 个分类', [categories.length])} · ${categories.map((item) => item.name).join('、')}',
    );
  }

  List<CatalogCategory> _liveCategories(List<LiveCategory> items) => [
    for (final item in items)
      if (item.children.isEmpty)
        CatalogCategory(item.id, item.name)
      else
        ..._liveCategories(item.children),
  ];

  Future<CatalogPage> _page(int page, {String word = ''}) => repository.catalog(
    source,
    page: page,
    query: word,
    category: word.isEmpty ? categoryId ?? '' : '',
    force: true,
  );

  Future<_Observation> _loadList(String word) async {
    _resetList();
    query = word;
    if (live) {
      final page = await repository.liveDirectory(
        source,
        category: word.isEmpty ? categoryId ?? '' : '',
        query: word,
      );
      if (!page.supported) throw AppFailure(tr('当前模块不支持此操作'));
      rooms = page.rooms;
    } else {
      catalog = await _page(1, word: word);
    }
    final warning = catalog?.warning ?? '';
    if (itemCount == 0) {
      throw AppFailure(warning.isNotEmpty ? warning : tr('没有结果，请换分类或关键词'));
    }
    return _report(
      [
        tr('共 {0} 条', [itemCount]),
        if (word.isNotEmpty) '「$word」',
        if (catalog != null) catalog!.items.first.title,
        if (rooms != null) rooms!.first.name,
        if (warning.isNotEmpty) warning,
      ].join(' · '),
      warning: warning.isNotEmpty,
    );
  }

  Future<_Observation> _loadDetail(Drama drama) async {
    _dropPlayback();
    detail = null;
    final value = await repository.detail(drama);
    detail = value;
    if (value.episodes.isEmpty) {
      throw AppFailure(value.warning.isNotEmpty ? value.warning : tr('未返回分集'));
    }
    final other = value.drama.source != source;
    return _report(
      [
        value.drama.title,
        tr('共 {0} 集', [value.episodes.length]),
        value.episodes.take(3).map((item) => item.label).join('、'),
        if (other) tr('实际站源：{0}', [value.drama.source]),
        if (value.warning.isNotEmpty) value.warning,
      ].join(' · '),
      warning: other || value.warning.isNotEmpty,
    );
  }

  Future<_Observation> _resolve(Episode item, {int quality = 0}) async {
    _dropPlayback();
    episode = item;
    requestedQuality = quality;
    final plan = await repository.resolveOnline(
      detail!.drama,
      item,
      quality: quality,
    );
    if (_closed || plan.url.trim().isEmpty) {
      _release(plan);
      throw AppFailure(tr('站源未返回播放地址，请重试'));
    }
    playback = plan;
    return _report(
      '${item.title} · ${plan.quality > 0 ? '${plan.quality}P' : tr('自动')}',
    );
  }

  Future<_Observation> _resolveRoom(LiveRoom item) async {
    _dropPlayback();
    room = item;
    final media = await repository.livePlayback(source, item.id);
    if (media.url.trim().isEmpty) throw AppFailure(tr('站源未返回播放地址，请重试'));
    playback = PlaybackPlan(url: media.url, quality: media.quality);
    return _report(
      [
        item.name,
        if (media.qualityLabel.isNotEmpty) media.qualityLabel,
      ].join(' · '),
    );
  }

  Future<_Observation> _compare() async {
    final first = await _page(1);
    if (first.items.isEmpty) throw AppFailure(tr('第 1 页没有结果'));
    if (_closed) return _report('');
    final second = await _page(2);
    if (second.items.isEmpty) {
      return _report(tr('第 2 页没有结果'), warning: first.hasMore);
    }
    final ids = first.items.map((item) => item.id).toSet();
    final next = second.items.map((item) => item.id).toSet();
    final overlap = next.intersection(ids).length;
    final added = next.length - overlap;
    return _report(
      [
        tr('第 1 页 {0} 条，第 2 页 {1} 条', [
          first.items.length,
          second.items.length,
        ]),
        tr('跨页重复 {0} 条，新增 {1} 条', [overlap, added]),
        if (added == 0) tr('第二页没有新条目，请检查分页参数'),
      ].join('\n'),
      warning: overlap > 0,
    );
  }
}
