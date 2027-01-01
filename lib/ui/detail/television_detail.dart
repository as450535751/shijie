import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../drama_details.dart';
import '../../episode_routes.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import '../downloads/download_actions.dart';
import '../theme/app_theme.dart';
import '../theme/isle_theme.dart';
import '../theme/motion.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/cover_image.dart';
import '../widgets/episode_layout_button.dart';
import 'poster_glow.dart';
import 'tv_download_selection.dart';

const _background = Color(0xFF101015);
const _accent = Color(0xFF8C7BFF);
const _focusText = Color(0xFF121216);
const _scoreColor = Color(0xFFF5C451);
const _inset = 48.0;
const _maxColumns = 10;
const _cellHeight = 48.0;
const _rowGap = 10.0;
const _rowExtent = _cellHeight + _rowGap;
const _focusShadow = [
  BoxShadow(color: Color(0x80000000), blurRadius: 22, offset: Offset(0, 8)),
];
final _arrows = {
  LogicalKeyboardKey.arrowUp,
  LogicalKeyboardKey.arrowDown,
  LogicalKeyboardKey.arrowLeft,
  LogicalKeyboardKey.arrowRight,
};

ColorScheme? _detailColors(BuildContext context) {
  final theme = Theme.of(context);
  return OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme)
      ? theme.colorScheme
      : null;
}

TextStyle _text(
  double size,
  double line,
  Color color, [
  FontWeight weight = FontWeight.w400,
]) => TextStyle(
  fontSize: size,
  height: line / size,
  color: color,
  fontWeight: weight,
);

(List<double>, List<Color>) _eased(Color color, List<(double, double)> keys) {
  const steps = 8;
  final stops = <double>[];
  final colors = <Color>[];
  for (var i = 0; i + 1 < keys.length; i++) {
    final (from, fromAlpha) = keys[i];
    final (to, toAlpha) = keys[i + 1];
    for (var step = 0; step < steps; step++) {
      final t = step / steps;
      stops.add(from + (to - from) * t);
      colors.add(
        color.withValues(
          alpha: fromAlpha + (toAlpha - fromAlpha) * t * t * (3 - 2 * t),
        ),
      );
    }
  }
  final (last, lastAlpha) = keys.last;
  stops.add(last);
  colors.add(color.withValues(alpha: lastAlpha));
  return (stops, colors);
}

enum _Row { actions, tabs, layout, ranges, grid }

enum _DetailAction {
  play,
  follow,
  otherFollows,
  search,
  description,
  download,
  cancel,
  selectAll,
  submit,
}

class TelevisionDetail extends StatefulWidget {
  const TelevisionDetail({
    super.key,
    required this.details,
    required this.store,
    required this.status,
    required this.onResume,
    required this.onEpisode,
    required this.onSeason,
    required this.onDescription,
    this.downloadDetail,
    this.onSearch,
    this.onOtherFollows,
  });
  final DramaDetails details;
  final DramaDetail? downloadDetail;
  final LocalStore store;
  final Widget status;
  final VoidCallback? onResume;
  final ValueChanged<int> onEpisode;
  final ValueChanged<DramaSeason> onSeason;
  final VoidCallback onDescription;
  final VoidCallback? onSearch;
  final VoidCallback? onOtherFollows;

  @override
  State<TelevisionDetail> createState() => TelevisionDetailState();
}

class TelevisionDetailState extends State<TelevisionDetail> {
  final _focus = FocusNode();
  final _statusFocus = FocusNode(canRequestFocus: false, skipTraversal: true);
  final _statusKey = GlobalKey();
  final _rowKeys = {for (final row in _Row.values) row: GlobalKey()};
  final _actionKeys = {
    for (final item in _DetailAction.values) item: GlobalKey(),
  };
  final _tabKeys = <GlobalKey>[];
  final _rangeKeys = <GlobalKey>[];
  _Row _row = _Row.actions;
  _DetailAction _action = _DetailAction.play;
  TvDownloadSelection? _selection;
  int _playAnchor = 0;
  int? _tab;
  int _range = 0;
  bool _episodesSingleColumn = false;
  int _gridColumns = _maxColumns;
  int _top = 0;
  int? _cell;
  Episode? _lastPlayed;
  Object? _located;
  bool _revealScheduled = false;
  Timer? _repeat;
  LogicalKeyboardKey? _held;

  DramaDetails get _details => widget.details;
  List<Episode> get _episodes => _selection?.episodes ?? _details.episodes;
  bool get _canDownload =>
      TvDownloadSelection.available(_details, widget.downloadDetail) &&
      identical(widget.store, _details.store) &&
      identical(AppScope.of(context).repository, _details.repository);
  bool get _seasoned => _details.seasons.length > 1;
  int get _tabCount => _selection?.routes.length ?? _details.seasons.length;
  bool get _hasTabs => _tabCount > 1;
  bool get _ranged => _episodes.length > 40;
  double get _pageInset => OperationSkin.isIsle(Theme.of(context))
      ? IsleTheme.televisionInset
      : _inset;
  double get _columnGap => OperationSkin.isIsle(Theme.of(context)) ? 16 : 8;
  Size get _target => OperationSkin.isPictorial(Theme.of(context))
      ? PictorialTheme.televisionTarget
      : IsleTheme.televisionTarget;

  int get _rangeSize => tvEpisodeRangeSize(_episodes.length);
  int get _rangeCount => (_episodes.length / _rangeSize).ceil();
  int get _start => _range * _rangeSize;
  int get _end => math.min(_start + _rangeSize, _episodes.length);
  int get _columns => _episodesSingleColumn ? 1 : _gridColumns;
  int get _rows => ((_end - _start) / _columns).ceil();
  int get _maxTop => math.max(0, _rows - 2);

  Map<_DetailAction, VoidCallback?> get _actionHandlers {
    if (_selection case final selection?) {
      return {
        _DetailAction.cancel: selection.submitting ? null : _endDownload,
        _DetailAction.selectAll: selection.canToggleAll
            ? () => setState(selection.toggleAll)
            : null,
        _DetailAction.submit: selection.canSubmit ? _submitDownload : null,
      };
    }
    return {
      _DetailAction.play: widget.onResume,
      if (_details.drama.source != linkSourceId)
        _DetailAction.follow: _toggleFollow,
      if (widget.onOtherFollows != null && widget.store.canManageOtherFollows)
        _DetailAction.otherFollows: widget.onOtherFollows,
      if (widget.onSearch != null) _DetailAction.search: widget.onSearch,
      if (_details.drama.description.isNotEmpty)
        _DetailAction.description: widget.onDescription,
      if (_canDownload) _DetailAction.download: _startDownload,
    };
  }

  List<_DetailAction> get _enabledActions => [
    for (final entry in _actionHandlers.entries)
      if (entry.value != null) entry.key,
  ];

  int get _selectedSeason => _details.seasons.indexWhere(
    (season) => season.drama.id == _details.drama.id,
  );

  int get _tabIndex =>
      _tab ?? _selection?.routeIndex ?? math.max(0, _selectedSeason);

  List<_Row> get _available => [
    _Row.actions,
    if (_hasTabs) _Row.tabs,
    if (_episodes.isNotEmpty) _Row.layout,
    if (_ranged) _Row.ranges,
    if (_episodes.isNotEmpty) _Row.grid,
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width = MediaQuery.sizeOf(context).width - 2 * _pageInset;
    final columns = ((width + _columnGap) ~/ (_target.width + _columnGap))
        .clamp(1, _maxColumns);
    if (_gridColumns != columns) {
      final anchor = _visibleAnchor();
      _gridColumns = columns;
      _keep(anchor);
    }
    _reveal();
  }

  @override
  void dispose() {
    _stopRepeat();
    _disposeSelection();
    _focus.dispose();
    _statusFocus.dispose();
    super.dispose();
  }

  void focusPlay() {
    if (_selection != null) return;
    _stopRepeat();
    _move(() {
      _row = _Row.actions;
      _action = _DetailAction.play;
    });
  }

  void focusEpisode(int globalIndex) {
    if (_selection != null) return;
    _locate();
    if (globalIndex < 0 || globalIndex >= _episodes.length) return;
    _stopRepeat();
    _move(() {
      _row = _Row.grid;
      _lastPlayed = _episodes[globalIndex];
      _show(globalIndex);
      _cell = globalIndex;
    });
  }

  void _locate() {
    if (_selection != null) return;
    final key = (_details.drama.id, _episodes);
    if (key == _located) return;
    _stopRepeat();
    _located = key;
    _lastPlayed = null;
    final index = _details.currentGlobalIndex ?? 0;
    _cell = _row == _Row.grid && _episodes.isNotEmpty ? index : null;
    _tab = null;
    _show(index);
    _reveal();
  }

  void _show(int index) {
    _range = index ~/ _rangeSize;
    _keep(index);
  }

  void _keep(int index) {
    final row = (index - _start) ~/ _columns;
    _top =
        (row < _top
                ? row
                : row > _top + 1
                ? row - 1
                : _top)
            .clamp(0, _maxTop);
  }

  bool _visible(int index) {
    if (index < _start || index >= _end) return false;
    final row = (index - _start) ~/ _columns;
    return row == _top || row == _top + 1;
  }

  int _visibleAnchor() {
    if (_cell case final cell? when _visible(cell)) return cell;
    final current = _selection == null ? _details.currentGlobalIndex : null;
    return current != null && _visible(current)
        ? current
        : _start + _top * _columns;
  }

  void _move(VoidCallback change) {
    setState(change);
    _focus.requestFocus();
    _reveal();
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
    _held = null;
  }

  KeyEventResult _onKey(KeyEvent event) {
    final key = event.logicalKey;
    if (!_focus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (event is KeyRepeatEvent &&
        (_selection != null || _action == _DetailAction.download) &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.gameButtonA)) {
      return KeyEventResult.handled;
    }
    if (!_arrows.contains(key)) {
      return KeyEventResult.ignored;
    }
    if (_selection?.busy == true) return KeyEventResult.handled;
    if (event is KeyUpEvent) {
      if (key == _held) _stopRepeat();
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) {
      return key == _held ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    _stopRepeat();
    if (!_step(key)) return KeyEventResult.ignored;
    _held = key;
    _repeat = Timer(
      const Duration(milliseconds: 400),
      () => _accelerate(key, 0),
    );
    return KeyEventResult.handled;
  }

  void _accelerate(LogicalKeyboardKey key, int count) {
    if (!mounted || !_focus.hasPrimaryFocus || !_step(key)) {
      _stopRepeat();
      return;
    }
    _repeat = Timer(
      Duration(milliseconds: math.max(50, 150 - count * 10)),
      () => _accelerate(key, count + 1),
    );
  }

  bool _step(LogicalKeyboardKey key) {
    if (!_available.contains(_row) || _selection?.busy == true) return false;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final down = key == LogicalKeyboardKey.arrowDown;
      if (_row != _Row.grid || !_gridStep(down ? _columns : -_columns)) {
        final rows = _available;
        final next = rows.indexOf(_row) + (down ? 1 : -1);
        if (next >= rows.length) {
          if (_episodes.isEmpty) {
            _statusFocus.descendants
                .where((node) => node.canRequestFocus && !node.skipTraversal)
                .firstOrNull
                ?.requestFocus();
          }
          return true;
        }
        if (next < 0) return true;
        _enter(rows[next]);
      }
    } else {
      _sideStep(key == LogicalKeyboardKey.arrowRight ? 1 : -1);
    }
    _move(() {});
    return true;
  }

  bool _gridStep(int delta) {
    final cell = _cell!;
    final row = (cell - _start) ~/ _columns;
    if (delta < 0) {
      if (row == 0) return false;
      _cell = cell + delta;
    } else if (row + 1 < _rows) {
      _cell = math.min(cell + delta, _end - 1);
    } else if (_range + 1 < _rangeCount) {
      final column = (cell - _start) % _columns;
      _range++;
      _top = 0;
      _cell = math.min(_start + column, _end - 1);
    }
    _keep(_cell!);
    return true;
  }

  void _sideStep(int delta) {
    switch (_row) {
      case _Row.actions:
        final items = _enabledActions;
        if (items.isNotEmpty) {
          _action =
              items[(items.indexOf(_action) + delta).clamp(
                0,
                items.length - 1,
              )];
        }
      case _Row.tabs:
        _tab = (_tabIndex + delta).clamp(0, _tabCount - 1);
      case _Row.layout:
        break;
      case _Row.ranges:
        final range = (_range + delta).clamp(0, _rangeCount - 1);
        if (range != _range) {
          _range = range;
          _top = 0;
        }
      case _Row.grid:
        final cell = (_cell! + delta).clamp(0, _episodes.length - 1);
        final range = cell ~/ _rangeSize;
        if (range != _range) {
          _range = range;
          _top = delta > 0 ? 0 : _maxTop;
        }
        _cell = cell;
        _keep(cell);
    }
  }

  void _enter(_Row row) {
    _row = row;
    if (_selection != null && row != _Row.tabs) _tab = null;
    if (row == _Row.grid) _cell = _visibleAnchor();
  }

  void _activate() {
    _stopRepeat();
    final selection = _selection;
    if (selection != null && (!selection.current || !_canDownload)) {
      _endDownload();
      return;
    }
    if (selection?.submitting == true) return;
    if (!_details.allowed || !_available.contains(_row)) return;
    switch (_row) {
      case _Row.actions:
        _actionHandlers[_action]?.call();
      case _Row.tabs:
        if (_tabIndex < 0 || _tabIndex >= _tabCount) return;
        if (selection == null) {
          widget.onSeason(_details.seasons[_tabIndex]);
        } else {
          _move(() {
            if (_tabIndex == selection.routeIndex) {
              _enter(_Row.grid);
              return;
            }
            selection.selectRoute(_tabIndex);
            _focusDownloadGrid(selection, 0);
          });
        }
      case _Row.layout:
        _toggleEpisodeLayout();
      case _Row.ranges:
        _move(() => _enter(_Row.grid));
      case _Row.grid:
        if (_cell case final index? when index < _episodes.length) {
          if (selection == null) {
            widget.onEpisode(index);
          } else {
            setState(() {
              selection.toggle(index);
              _focusDownloadAction(selection);
            });
          }
        }
    }
  }

  void _toggleEpisodeLayout() => _move(() {
    final anchor = _visibleAnchor();
    _row = _Row.layout;
    _episodesSingleColumn = !_episodesSingleColumn;
    _top = ((anchor - _start) ~/ _columns).clamp(0, _maxTop);
  });

  VoidCallback? _tap(_Row row, int index) {
    final selection = _selection;
    if (row != _Row.actions && selection?.busy == true) return null;
    final episodes = _episodes;
    return () {
      if (!mounted ||
          selection != _selection ||
          !identical(episodes, _episodes) ||
          !_available.contains(row) ||
          (row == _Row.grid && (index < _start || index >= _end)) ||
          selection?.submitting == true) {
        return;
      }
      _move(() {
        _row = row;
        switch (row) {
          case _Row.actions:
            _action = _DetailAction.values[index];
          case _Row.tabs:
            _tab = index;
          case _Row.layout:
            break;
          case _Row.ranges:
            _range = index;
            _top = 0;
          case _Row.grid:
            _cell = index;
            _keep(index);
        }
      });
      _activate();
    };
  }

  void _focusDownloadAction(TvDownloadSelection selection) {
    _action = selection.canSubmit
        ? _DetailAction.submit
        : selection.canToggleAll
        ? _DetailAction.selectAll
        : _DetailAction.cancel;
  }

  void _focusDownloadGrid(TvDownloadSelection selection, int start) {
    final index = selection.availableIndex(start);
    _focusDownloadAction(selection);
    _cell = index ?? 0;
    _show(_cell!);
    if (index != null) _enter(_Row.grid);
  }

  void _startDownload() {
    if (_selection != null ||
        !_canDownload ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    _playAnchor = _visibleAnchor();
    final index = _cell == null ? _details.currentGlobalIndex : _playAnchor;
    final selection = TvDownloadSelection(
      _details,
      widget.downloadDetail!,
      initialIndex: index,
    );
    _move(() {
      _selection = selection;
      _action = _DetailAction.cancel;
      _tab = null;
      _cell = math.max(0, selection.localIndex(index ?? _playAnchor));
      _show(_cell!);
    });
    _details.repository.addDownloadListener(_refreshDownload);
    unawaited(_refreshDownload());
  }

  Future<void> _refreshDownload() async {
    final selection = _selection;
    if (selection == null || selection.submitting) return;
    final entering = selection.loading;
    final bool refreshed;
    try {
      refreshed = await selection.refresh();
    } catch (_) {
      if (!mounted || selection != _selection) return;
      _endDownload();
      if (ModalRoute.isCurrentOf(context) == true) {
        showMessage(context, tr('读取失败，请重试'));
      }
      return;
    }
    if (!mounted || selection != _selection) return;
    if (!selection.current || !_canDownload) {
      _endDownload();
      return;
    }
    if (!refreshed) return;
    setState(() {
      if (entering) _focusDownloadGrid(selection, _cell ?? 0);
    });
    if (entering) _reveal();
  }

  void _disposeSelection() {
    final selection = _selection;
    if (selection == null) return;
    selection.details.repository.removeDownloadListener(_refreshDownload);
    selection.dispose();
    _selection = null;
  }

  void _resetDownload() {
    _stopRepeat();
    _disposeSelection();
    _row = _Row.actions;
    _action = _canDownload ? _DetailAction.download : _DetailAction.play;
    _tab = null;
    _cell = _playAnchor < _episodes.length ? _playAnchor : null;
    _show(_cell ?? 0);
    _reveal();
  }

  void _endDownload() {
    setState(_resetDownload);
    if (ModalRoute.isCurrentOf(context) == true) _focus.requestFocus();
  }

  Future<void> _submitDownload() async {
    final selection = _selection;
    if (selection == null ||
        !selection.canSubmit ||
        !_canDownload ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final submission = selection.submit(
      (access, episodes) =>
          downloadEpisodes(context, access, widget.downloadDetail!, episodes),
    );
    setState(() {});
    final added = await submission;
    if (!mounted || selection != _selection) return;
    if (added || !selection.current || !_canDownload) {
      _endDownload();
    } else {
      setState(() {});
      unawaited(_refreshDownload());
    }
  }

  void _toggleFollow() => unawaited(
    widget.store.toggleFavorite(_details.drama).catchError((Object failure) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$failure')));
      }
    }),
  );

  void _reveal() {
    if (_revealScheduled) return;
    _revealScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealScheduled = false;
      if (!mounted) return;
      final duration = Motion.of(context, Motion.short);
      void reveal(GlobalKey key, Axis axis, double alignment) {
        final target = key.currentContext;
        final box = target?.findRenderObject();
        if (target == null || box == null || !box.attached) return;
        unawaited(
          Scrollable.maybeOf(target, axis: axis)?.position.ensureVisible(
            box,
            alignment: alignment,
            duration: duration,
          ),
        );
      }

      if (_row == _Row.actions) {
        reveal(_actionKeys[_action]!, Axis.horizontal, .5);
      }
      if (_hasTabs) {
        reveal(_key(_tabKeys, _tabIndex), Axis.horizontal, .5);
      }
      if (_ranged) reveal(_key(_rangeKeys, _range), Axis.horizontal, .5);
      if (_statusFocus.hasFocus) {
        reveal(_statusKey, Axis.vertical, 1);
      } else {
        reveal(_rowKeys[_row]!, Axis.vertical, _row == _Row.actions ? 1 : .5);
      }
    });
  }

  GlobalKey _key(List<GlobalKey> keys, int index) {
    while (keys.length <= index) {
      keys.add(GlobalKey());
    }
    return keys[index];
  }

  bool _focused(_Row row) => _focus.hasPrimaryFocus && _row == row;

  @override
  Widget build(BuildContext context) {
    final selection = _selection;
    if (selection != null &&
        (selection.details != _details ||
            !selection.current ||
            !_canDownload)) {
      _resetDownload();
    }
    _locate();
    final colors = _detailColors(context);
    if (!_available.contains(_row) || (_row == _Row.grid && _cell == null)) {
      _row = _Row.actions;
    }
    final actions = _enabledActions;
    if (!actions.contains(_action) && _selection?.submitting != true) {
      _action =
          actions.where((item) => item.index > _action.index).firstOrNull ??
          actions.lastOrNull ??
          _DetailAction.play;
      _reveal();
    }
    if (_tab != null && _hasTabs) {
      _tab = _tab!.clamp(0, _tabCount - 1);
    }
    return PopScope(
      canPop:
          _selection == null &&
          (widget.onResume == null ||
              (_row == _Row.actions && _action == _DetailAction.play)),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || _selection?.submitting == true) return;
        if (_selection != null) {
          _endDownload();
        } else {
          focusPlay();
        }
      },
      child: Actions(
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              if (_focus.hasPrimaryFocus) _activate();
              return null;
            },
          ),
        },
        child: Focus(
          focusNode: _focus,
          onFocusChange: (focused) {
            if (focused) {
              _reveal();
            } else {
              _stopRepeat();
            }
            setState(() {});
          },
          onKeyEvent: (_, event) => _onKey(event),
          child: ColoredBox(
            color: colors?.surface ?? _background,
            child: Stack(
              children: [
                if (colors == null) ..._backdrop(),
                Positioned.fill(
                  key: const ValueKey('tv-detail-content'),
                  child: SingleChildScrollView(
                    physics: const NeverScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(top: 36, bottom: 16),
                    child: _content(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _backdrop() {
    final (sideStops, sideColors) = _eased(_background, const [
      (0, 1),
      (.3, 1),
      (.62, .72),
      (1, .5),
    ]);
    final (bottomStops, bottomColors) = _eased(_background, const [
      (0, 1),
      (.55, 1),
      (1, 0),
    ]);
    return [
      Positioned(
        right: -40,
        top: -40,
        width: 640,
        height: 460,
        child: PosterGlow(drama: _details.drama, background: _background),
      ),
      Positioned.fill(
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(stops: sideStops, colors: sideColors),
            ),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 300,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                stops: bottomStops,
                colors: bottomColors,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  ThemeData _statusTheme() {
    final theme = Theme.of(context);
    if (_detailColors(context) != null || theme.brightness == Brightness.dark) {
      return theme;
    }
    final operation = OperationSkin.of(theme);
    return AppTheme.build(
      operation.seed ?? theme.colorScheme.primary,
      Brightness.dark,
      television: true,
      skin: operation.skin,
      pureBlack: operation.pureBlack,
    );
  }

  Widget _content() {
    final inset = _pageInset;
    final themed = _detailColors(context) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: _header(),
        ),
        if (_selection case final selection?)
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 18, inset, 0),
            child: _downloadLegend(selection),
          ),
        if (_hasTabs)
          Padding(
            key: _rowKeys[_Row.tabs],
            padding: EdgeInsets.only(top: _selection == null ? 26 : 12),
            child: _tabs(),
          ),
        if (_episodes.isEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 24, inset, 0),
            child: ConstrainedBox(
              key: _statusKey,
              constraints: const BoxConstraints(minHeight: 220),
              child: Theme(
                data: _statusTheme(),
                child: Focus(
                  focusNode: _statusFocus,
                  onFocusChange: (focused) {
                    if (focused) _reveal();
                    setState(() {});
                  },
                  onKeyEvent: (_, event) {
                    if (event is! KeyDownEvent ||
                        event.logicalKey != LogicalKeyboardKey.arrowUp) {
                      return KeyEventResult.ignored;
                    }
                    _move(() => _row = _available.last);
                    return KeyEventResult.handled;
                  },
                  child: widget.status,
                ),
              ),
            ),
          )
        else ...[
          Padding(
            key: _rowKeys[_Row.layout],
            padding: EdgeInsets.fromLTRB(inset, themed ? 16 : 6, inset, 0),
            child: _episodeHeader(),
          ),
          if (_ranged)
            Padding(
              key: _rowKeys[_Row.ranges],
              padding: EdgeInsets.only(top: themed ? 10 : 0),
              child: _rangeTabs(),
            ),
          Padding(
            key: _rowKeys[_Row.grid],
            padding: EdgeInsets.fromLTRB(inset, themed ? 16 : 12, inset, 0),
            child: _grid(),
          ),
        ],
      ],
    );
  }

  Widget _header() {
    final colors = _detailColors(context);
    final isle = OperationSkin.isIsle(Theme.of(context));
    final height = isle ? 264.0 : 225.0;
    final radius = isle ? IsleTheme.bannerRadius : 10.0;
    final tagSize = isle ? 14.0 : 12.0;
    final drama = _details.drama;
    final count = _episodes.isNotEmpty ? _episodes.length : drama.episodes;
    final year = RegExp(r'^\d{4}').stringMatch(drama.onlineDate);
    final status = [
      if (drama.releaseStatus.isNotEmpty && drama.releaseStatus != 'unknown')
        drama.releaseLabel,
      if (count > 0) tr('共 {0} 集', [count]),
    ].join(' · ');
    final meta = [
      if (drama.score.isNotEmpty)
        TextSpan(
          text: tr('{0} 分', [drama.score]),
          style: TextStyle(
            color: colors?.primary ?? _scoreColor,
            fontWeight: FontWeight.w700,
          ),
        ),
      if (year != null) TextSpan(text: year),
      if (status.isNotEmpty) TextSpan(text: status),
      TextSpan(text: SourceSite.byId(drama.source).name),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: isle ? 30 : 24,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: colors != null
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x73000000),
                      blurRadius: 30,
                      offset: Offset(0, 10),
                    ),
                  ],
          ),
          child: SizedBox(
            width: height * 2 / 3,
            height: height,
            child: DramaCover(drama: drama, radius: radius, details: false),
          ),
        ),
        Expanded(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      drama.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _text(
                        isle ? 35 : 32,
                        isle ? 44 : 40,
                        colors?.onSurface ?? Colors.white,
                        FontWeight.w700,
                      ).copyWith(letterSpacing: isle ? 0 : 1),
                    ),
                    const SizedBox(height: 6),
                    Text.rich(
                      TextSpan(
                        children: [
                          for (final (index, span) in meta.indexed) ...[
                            if (index > 0)
                              const WidgetSpan(child: SizedBox(width: 10)),
                            span,
                          ],
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _text(
                        isle ? 17 : 14,
                        isle ? 24 : 20,
                        colors?.onSurfaceVariant ?? const Color(0xFFA9A9B6),
                      ),
                    ),
                    if (drama.tags.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      SizedBox(
                        height:
                            4 +
                            MediaQuery.textScalerOf(context).scale(tagSize) *
                                20 /
                                tagSize,
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          clipBehavior: Clip.hardEdge,
                          children: [
                            for (final tag in drama.tags.take(12))
                              DecoratedBox(
                                decoration: BoxDecoration(
                                  color:
                                      colors?.surfaceContainerHigh ??
                                      Colors.white.withValues(alpha: .08),
                                  borderRadius: BorderRadius.circular(
                                    isle ? 6 : 4,
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 2,
                                  ),
                                  child: Text(
                                    tag,
                                    style: _text(
                                      tagSize,
                                      20,
                                      colors?.onSurface ??
                                          const Color(0xFFC9C9D3),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (drama.description.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: isle ? 780 : 600),
                        child: Text(
                          drama.description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: _text(
                            isle ? 18 : 14,
                            isle ? 29 : 22,
                            colors?.onSurfaceVariant ?? const Color(0xFFB9B9C4),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                Padding(
                  key: _rowKeys[_Row.actions],
                  padding: EdgeInsets.only(
                    top: isle ? 16 : 8,
                    bottom: isle ? 4 : 0,
                  ),
                  child: _actions(),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String get _playLabel {
    if (_episodes.isEmpty) return tr('播放');
    final episode = _episodes[_details.resumeIndex].number;
    return _details.hasResume
        ? tr('继续播放 第 {0} 集', [episode])
        : tr('播放 第 {0} 集', [episode]);
  }

  Widget _actions() {
    final buttons = _actionHandlers;
    final selection = _selection;
    final followed = widget.store.isFavorite(_details.drama.id);
    final colors = _detailColors(context);
    final themed = colors != null;
    return _tabStrip(
      height: themed ? 58 : 40,
      lead: themed ? 6 : 0,
      trail: themed ? 6 : 0,
      spacing: themed ? 16 : 12,
      children: [
        for (final item in buttons.keys)
          Builder(
            key: _actionKeys[item],
            builder: (context) {
              final (icon, label) = switch (item) {
                _DetailAction.play => (Icons.play_arrow_outlined, _playLabel),
                _DetailAction.follow => (
                  followed
                      ? Icons.bookmark_rounded
                      : Icons.bookmark_border_rounded,
                  followed ? tr('已追剧') : tr('追剧'),
                ),
                _DetailAction.otherFollows => (
                  Icons.group_add_outlined,
                  tr('为其他用户追剧'),
                ),
                _DetailAction.search => (Icons.search_rounded, tr('搜索')),
                _DetailAction.description => (Icons.notes_rounded, tr('简介')),
                _DetailAction.download => (Icons.download_rounded, tr('下载')),
                _DetailAction.cancel => (Icons.close_rounded, tr('取消')),
                _DetailAction.selectAll =>
                  selection!.allSelected
                      ? (Icons.deselect_rounded, tr('取消全选'))
                      : (Icons.select_all_rounded, tr('全选')),
                _DetailAction.submit => (
                  Icons.download_rounded,
                  selection!.busy
                      ? tr('正在处理')
                      : selection.count == 0
                      ? tr('下载')
                      : tr('下载 {0} 集', [selection.count]),
                ),
              };
              final focused = _focused(_Row.actions) && _action == item;
              final enabled = buttons[item] != null;
              final primary =
                  item == _DetailAction.play || item == _DetailAction.submit;
              final following = item == _DetailAction.follow && followed;
              final (fill, color) = switch (colors) {
                null when !enabled => (
                  Colors.white.withValues(alpha: .07),
                  focused ? Colors.black45 : Colors.white38,
                ),
                null => (
                  Colors.white.withValues(alpha: .12),
                  focused ? _focusText : const Color(0xFFF2F2F5),
                ),
                final c when !enabled => (
                  c.surfaceContainerHigh,
                  c.onSurfaceVariant,
                ),
                final c when primary => (c.primaryFixed, c.onPrimaryFixed),
                final c when following => (
                  c.primaryContainer,
                  c.onPrimaryContainer,
                ),
                final c => (c.surfaceContainerHigh, c.onSurface),
              };
              return _Surface(
                focused: focused,
                scale: 1.06,
                selected: item == _DetailAction.follow ? followed : null,
                color: fill,
                radius: themed ? IsleTheme.groupRadius : 20,
                height: themed ? 58 : 40,
                padding: primary ? 22 : 20,
                onTap: enabled ? _tap(_Row.actions, item.index) : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Icon(icon, size: themed ? 22 : 16, color: color),
                    Text(
                      label,
                      style: _text(
                        themed ? 19 : 15,
                        themed ? 26 : 20,
                        color,
                        primary ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _tabStrip({
    required double height,
    required double lead,
    required double spacing,
    required List<Widget> children,
    double? trail,
  }) => ClipRect(
    clipper: const _BleedClip(),
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.only(left: lead, right: trail ?? _pageInset),
        child: Row(spacing: spacing, children: children),
      ),
    ),
  );

  Widget _downloadLegend(TvDownloadSelection selection) {
    final colors = _detailColors(context);
    final color = colors?.onSurfaceVariant ?? const Color(0xFFC9C9D3);
    final style = _text(colors == null ? 14 : 16, 22, color);
    Widget mark(IconData icon, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Icon(icon, color: color, size: 18),
        Text(label, style: style),
      ],
    );
    return Wrap(
      spacing: 16,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_seasoned && _selectedSeason >= 0)
          Text(_details.seasons[_selectedSeason].label, style: style),
        mark(Icons.download_done_rounded, tr('已下载')),
        mark(Icons.arrow_downward_rounded, tr('已在队列')),
        if (selection.hasVip)
          Text(
            tr('VIP 集可能只包含试看内容'),
            style: style.copyWith(color: colors?.tertiary ?? _scoreColor),
          ),
      ],
    );
  }

  Widget _tabs() {
    final selection = _selection;
    final focusedRow = _focused(_Row.tabs);
    final current = selection?.routeIndex ?? _selectedSeason;
    final colors = _detailColors(context);
    final themed = colors != null;
    final tabs = _tabStrip(
      height: themed ? _target.height : 36,
      lead: themed ? _pageInset : _inset - 12,
      spacing: themed ? 12 : 6,
      children: [
        for (var index = 0; index < _tabCount; index++)
          Builder(
            key: _key(_tabKeys, index),
            builder: (context) {
              final focused = focusedRow && _tabIndex == index;
              final selected = index == current;
              return _Surface(
                focused: focused,
                selected: selected,
                scale: 1.06,
                color: selected && themed
                    ? colors.primaryContainer
                    : Colors.transparent,
                radius: themed ? IsleTheme.thumbnailRadius : 17,
                height: 34,
                padding: 14,
                onTap: _tap(_Row.tabs, index),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 3,
                  children: [
                    Text(
                      selection?.routes[index].name ??
                          _details.seasons[index].label,
                      style: _text(
                        themed ? 19 : 16,
                        themed ? 24 : 20,
                        themed
                            ? selected
                                  ? colors.onPrimaryContainer
                                  : colors.onSurface
                            : focused
                            ? _focusText
                            : selected
                            ? Colors.white
                            : Colors.white.withValues(alpha: .6),
                        selected ? FontWeight.w700 : FontWeight.w400,
                      ),
                    ),
                    Container(
                      width: themed ? 24 : 16,
                      height: 3,
                      decoration: BoxDecoration(
                        color: selected
                            ? colors?.primary ?? _accent
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
    if (themed) return tabs;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        stops: [0, .86, 1],
        colors: [Colors.white, Colors.white, Colors.transparent],
      ).createShader(bounds),
      child: tabs,
    );
  }

  Widget _episodeHeader() {
    final focused = _focused(_Row.layout);
    final colors = _detailColors(context);
    final selection = _selection;
    final title = colors == null
        ? _text(16, 20, Colors.white)
        : _text(22, 28, colors.onSurface, FontWeight.w700);
    return Row(
      children: [
        Expanded(
          child: Text(
            selection == null
                ? tr('选集')
                : [
                    tr('下载选集'),
                    if (!selection.loading) tr('已选 {0} 集', [selection.count]),
                  ].join(' · '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OperationSkin.isPictorial(Theme.of(context))
                ? PictorialTheme.heading(title)
                : title,
          ),
        ),
        Tooltip(
          message: episodeLayoutTooltip(_episodesSingleColumn),
          child: _Surface(
            focused: focused,
            scale: 1.06,
            color: colors?.surfaceContainerHigh ?? Colors.transparent,
            radius: 12,
            height: 28,
            padding: 10,
            onTap: _tap(_Row.layout, 0),
            child: Icon(
              episodeLayoutIcon(_episodesSingleColumn),
              size: colors == null ? 20 : 24,
              color: colors?.onSurface ?? (focused ? _focusText : Colors.white),
            ),
          ),
        ),
      ],
    );
  }

  Widget _rangeTabs() {
    final focusedRow = _focused(_Row.ranges);
    final colors = _detailColors(context);
    final themed = colors != null;
    final wide = _episodes.length > 200;
    final first = _start + _top * _columns;
    final last = math.min(_start + (_top + 2) * _columns, _end) - 1;
    final hint = _text(
      themed ? 15 : 12,
      themed ? 20 : 16,
      colors?.onSurfaceVariant ?? const Color(0xFF9A9AAA),
    );
    Widget arrow(String glyph, bool active) => Opacity(
      opacity: active ? 1 : .25,
      child: Text(glyph, style: hint.copyWith(fontSize: 10)),
    );
    return Row(
      children: [
        Expanded(
          child: _tabStrip(
            height: themed ? _target.height : 28,
            lead: themed ? _pageInset : _inset - 10,
            spacing: themed ? 12 : 4,
            trail: 12,
            children: [
              for (var range = 0; range < _rangeCount; range++)
                Builder(
                  key: _key(_rangeKeys, range),
                  builder: (context) {
                    final focused = focusedRow && _range == range;
                    final selected = _range == range;
                    final start = range * _rangeSize;
                    final end =
                        math.min(start + _rangeSize, _episodes.length) - 1;
                    return _Surface(
                      focused: focused,
                      selected: selected,
                      scale: 1.06,
                      color: selected
                          ? colors?.primaryContainer ??
                                Colors.white.withValues(alpha: .14)
                          : Colors.transparent,
                      radius: themed ? IsleTheme.thumbnailRadius : 14,
                      height: 28,
                      padding: wide ? 9 : 12,
                      onTap: _tap(_Row.ranges, range),
                      child: Text(
                        '${_episodes[start].number}-${_episodes[end].number}',
                        style: _text(
                          themed ? 17 : 13,
                          themed ? 22 : 16,
                          themed
                              ? selected
                                    ? colors.onPrimaryContainer
                                    : colors.onSurfaceVariant
                              : focused
                              ? _focusText
                              : selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: .6),
                          selected ? FontWeight.w700 : FontWeight.w400,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(right: _pageInset),
          child: Row(
            spacing: 4,
            children: [
              arrow('▲', _top > 0),
              Text(
                '${_episodes[first].number}-${_episodes[last].number}',
                style: hint,
              ),
              arrow('▼', _top < _maxTop),
            ],
          ),
        ),
      ],
    );
  }

  double _rowOpacity(double position) {
    if (position < 0) return (1 + position).clamp(0, 1);
    if (position <= 1) return 1;
    if (position <= 2) return 1 - .7 * (position - 1);
    return (.3 * (3 - position)).clamp(0, 1);
  }

  Widget _grid() {
    final selection = _selection;
    final watch = selection == null ? _details.watch : null;
    final played = _lastPlayed;
    final lastIndex = played != null && played.number == watch?.episode
        ? _episodes.indexOf(played)
        : -1;
    final current = selection != null
        ? null
        : lastIndex >= 0
        ? lastIndex
        : _details.currentGlobalIndex;
    final progress =
        watch != null &&
            watch.duration > 0 &&
            current != null &&
            watch.episode == _episodes[current].number
        ? (watch.position / watch.duration).clamp(0.0, 1.0)
        : null;
    final focusedRow = _focused(_Row.grid);
    final gap = _columnGap;
    final routeLabels = {
      if (selection == null)
        for (final route in _details.routes)
          for (final entry in route.entries) entry.index: entry.label,
    };
    final episodes = _episodes;
    return SizedBox(
      height: _cellHeight * 3 + _rowGap * 2,
      child: TweenAnimationBuilder<double>(
        key: ValueKey((episodes, _range, _episodesSingleColumn)),
        tween: Tween(end: _top.toDouble()),
        duration: Motion.of(context, Motion.short),
        curve: Curves.easeOut,
        builder: (context, offset, _) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (
              var row = math.max(0, offset.floor() - 1);
              row < math.min(_rows, offset.ceil() + 4);
              row++
            )
              Positioned(
                left: 0,
                right: 0,
                top: (row - offset) * _rowExtent,
                height: _cellHeight,
                child: Opacity(
                  opacity: _rowOpacity(row - offset),
                  child: Row(
                    spacing: gap,
                    children: [
                      for (var column = 0; column < _columns; column++)
                        Expanded(
                          child: switch (_start + row * _columns + column) {
                            final index when index < _end => _EpisodeTile(
                              episode: episodes[index],
                              label:
                                  selection?.labelAt(index) ??
                                  routeLabels[index] ??
                                  episodeLabelWithoutRoute(
                                    episodes[index].title,
                                    episodes[index].number,
                                  ),
                              singleColumn: _episodesSingleColumn,
                              focused: focusedRow && _cell == index,
                              current: index == current,
                              progress: index == current ? progress : null,
                              watched: current != null && index < current,
                              mark: selection?.markAt(index),
                              onTap: _tap(_Row.grid, index),
                            ),
                            _ => const SizedBox.shrink(),
                          },
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BleedClip extends CustomClipper<Rect> {
  const _BleedClip();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, -40, size.width, size.height + 40);

  @override
  bool shouldReclip(_BleedClip oldClipper) => false;
}

class _Surface extends StatelessWidget {
  const _Surface({
    required this.focused,
    required this.scale,
    required this.color,
    required this.radius,
    required this.height,
    required this.onTap,
    required this.child,
    this.padding = 0,
    this.selected,
  });
  final bool focused;
  final bool? selected;
  final double scale;
  final Color color;
  final double radius;
  final double height;
  final double padding;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = _detailColors(context);
    final legacyFocus = focused && colors == null;
    final pictorial = OperationSkin.isPictorial(Theme.of(context));
    final target = pictorial
        ? PictorialTheme.televisionTarget
        : IsleTheme.televisionTarget;
    return Semantics(
      button: true,
      focused: onTap == null ? null : focused,
      enabled: onTap != null,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedScale(
          scale: legacyFocus ? scale : 1,
          duration: Motion.of(context, Motion.short),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: legacyFocus ? Colors.white : color,
              borderRadius: BorderRadius.circular(
                pictorial ? PictorialTheme.controlRadius : radius,
              ),
              border: focused && colors != null
                  ? Border.all(
                      color: colors.onSurface,
                      width: 3,
                      strokeAlign: BorderSide.strokeAlignOutside,
                    )
                  : null,
              boxShadow: legacyFocus ? _focusShadow : null,
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: colors == null ? 0 : target.width,
                minHeight: colors == null
                    ? height
                    : math.max(height, target.height),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                child: Center(widthFactor: 1, heightFactor: 1, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EpisodeTile extends StatelessWidget {
  const _EpisodeTile({
    required this.episode,
    required this.label,
    required this.singleColumn,
    required this.focused,
    required this.current,
    required this.progress,
    required this.watched,
    required this.mark,
    required this.onTap,
  });
  final Episode episode;
  final String label;
  final bool singleColumn;
  final bool focused;
  final bool current;
  final double? progress;
  final bool watched;
  final TvDownloadMark? mark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = _detailColors(context);
    final themed = colors != null;
    final selected = mark == TvDownloadMark.selected;
    final locked =
        mark == TvDownloadMark.downloaded || mark == TvDownloadMark.queued;
    final foreground = switch (colors) {
      final c? when current || selected => c.onPrimaryContainer,
      final c? => watched || locked ? c.onSurfaceVariant : c.onSurface,
      null when focused => _focusText,
      null when current || selected => Colors.white,
      null when watched || locked => const Color(0xFF85859A),
      null => const Color(0xFFD2D2DC),
    };
    return _Surface(
      focused: focused,
      selected: current || selected,
      scale: singleColumn ? 1.025 : 1.1,
      color: themed
          ? current || selected
                ? colors.primaryContainer
                : colors.surfaceContainerHigh
          : selected
          ? _accent.withValues(alpha: .42)
          : Colors.white.withValues(alpha: .07),
      radius: themed ? IsleTheme.thumbnailRadius : 8,
      height: _cellHeight,
      onTap: locked ? null : onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Align(
            alignment: singleColumn ? Alignment.centerLeft : Alignment.center,
            child: Padding(
              padding: singleColumn
                  ? EdgeInsets.fromLTRB(
                      episode.vip ? 34 : 14,
                      0,
                      mark != null || current && themed ? 36 : 16,
                      0,
                    )
                  : mark == null
                  ? EdgeInsets.zero
                  : const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                episodePanelLabel(
                  label,
                  episode.number,
                  singleColumn: singleColumn,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _text(
                  17,
                  22,
                  foreground,
                  current || selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
          if (mark case final status?)
            Positioned(
              top: singleColumn ? 14 : 2,
              right: singleColumn ? 10 : 3,
              child: Icon(
                switch (status) {
                  TvDownloadMark.available =>
                    Icons.check_box_outline_blank_rounded,
                  TvDownloadMark.selected => Icons.check_box_rounded,
                  TvDownloadMark.downloaded => Icons.download_done_rounded,
                  TvDownloadMark.queued => Icons.arrow_downward_rounded,
                },
                size: singleColumn ? 20 : 14,
                color: foreground,
                semanticLabel: switch (status) {
                  TvDownloadMark.downloaded => tr('已下载'),
                  TvDownloadMark.queued => tr('已在队列'),
                  _ => null,
                },
              ),
            )
          else if (current && themed) ...[
            Positioned(
              top: singleColumn ? 14 : 2,
              right: singleColumn ? 10 : 3,
              child: Icon(
                Icons.play_arrow_rounded,
                color: foreground,
                size: singleColumn ? 20 : 14,
              ),
            ),
            if (progress != null)
              Positioned(
                left: 8,
                right: 8,
                bottom: 4,
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 3,
                  borderRadius: BorderRadius.circular(2),
                  color: foreground,
                  backgroundColor: foreground.withValues(alpha: .2),
                ),
              ),
          ] else if (current)
            const Positioned(
              top: 6,
              right: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _accent,
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(dimension: 6),
              ),
            ),
          if (episode.vip)
            Positioned(
              top: 4,
              left: 6,
              child: Text(
                'VIP',
                style: _text(
                  9,
                  12,
                  colors?.brightness == Brightness.light
                      ? onVipGold
                      : _scoreColor,
                  FontWeight.w800,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
