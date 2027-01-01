import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../app_build.dart';
import '../app_device.dart';
import '../app_language.dart';
import '../background_downloads.dart';
import '../background_playback.dart';
import '../core_bridge.dart';
import '../interface_skin.dart';
import '../local_store.dart';
import '../theme_color.dart';
import '../webdav_sync.dart';
import 'app_scope.dart';
import 'cover_blur.dart';
import 'live/directory_integration/live_directory_host.dart';
import 'player/player_input.dart';
import 'shell/app_shell.dart';
import 'terms_page.dart';
import 'theme/app_theme.dart';
import 'theme/motion.dart';
import 'theme/system_color.dart';
import 'users/unlock_page.dart';
import 'widgets/app_logo.dart';
import 'widgets/focus_ring.dart';
import 'widgets/frame_refresh.dart';

class DuanjuApp extends StatefulWidget {
  const DuanjuApp({
    super.key,
    required this.repository,
    this.store,
    this.bootstrapError,
    this.onRetry,
    this.television = false,
    this.version = '',
  });
  final AppRepository repository;
  final LocalStore? store;
  final String? bootstrapError;
  final VoidCallback? onRetry;
  final bool television;
  final String version;

  @override
  State<DuanjuApp> createState() => _DuanjuAppState();
}

class _DuanjuAppState extends State<DuanjuApp> with WidgetsBindingObserver {
  var _navigator = GlobalKey<NavigatorState>();
  Color? _systemColor;
  int? _profileEpoch;
  var _displayMode = 'auto';
  var _television = false;
  var _phone = false;
  int? _windowBackdrop;
  (Color, bool, bool, InterfaceSkin)? _themeKey;
  late (ThemeData, ThemeData) _themes;
  WebDavSyncController? _webDavSync;
  Timer? _healthTimer;
  final _backgroundPlayback = BackgroundPlaybackController();
  String? _syncedLanguage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance
      ..addEarlyKeyEventHandler(_handleKeyboard)
      ..addEarlyKeyEventHandler(_leaveTextField)
      ..addLateKeyEventHandler(_escape);
    if (widget.store case final store?) {
      _webDavSync = WebDavSyncController(store);
      _startHealthChecks();
    }
    _loadSystemColor();
  }

  @override
  void didUpdateWidget(DuanjuApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      _webDavSync?.dispose();
      _webDavSync = widget.store == null
          ? null
          : WebDavSyncController(widget.store!);
      _startHealthChecks();
    }
  }

  void _startHealthChecks() {
    _healthTimer?.cancel();
    if (widget.store == null) return;
    unawaited(_prewarmSources());
    unawaited(_checkSources());
    _healthTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(_checkSources());
    });
  }

  Future<void> _prewarmSources() async {
    final store = widget.store;
    if (store == null || store.locked) return;
    try {
      await widget.repository.prewarmNetwork(
        {
          if (store.allowsSource(store.source)) store.source,
          ...store.sources.take(3).map((source) => source.id),
        }.toList(),
      );
    } catch (_) {}
  }

  Future<void> _checkSources() async {
    final store = widget.store;
    if (store == null || store.locked) return;
    try {
      await widget.repository.probeModules([
        for (final source in store.sources) source.id,
      ]);
    } catch (_) {}
  }

  @override
  void dispose() {
    _healthTimer?.cancel();
    _backgroundPlayback.dispose();
    _webDavSync?.dispose();
    FocusManager.instance
      ..removeEarlyKeyEventHandler(_handleKeyboard)
      ..removeEarlyKeyEventHandler(_leaveTextField);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _backgroundPlayback.syncAppLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      _loadSystemColor();
      _webDavSync?.onResumed();
      unawaited(_checkSources());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _webDavSync?.onPaused();
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) => setState(() {});

  void _rebuildAll() {
    void rebuild(Element element) {
      element.markNeedsBuild();
      element.visitChildren(rebuild);
    }

    if (mounted) (context as Element).visitChildren(rebuild);
  }

  Future<void> _loadSystemColor() async {
    final color = await readSystemColor();
    if (mounted && color != _systemColor) {
      setState(() => _systemColor = color);
    }
  }

  static final _focusKeys = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  };

  KeyEventResult _handleKeyboard(KeyEvent event) {
    if (PlayerKeyClaim.isClaimed(event)) return KeyEventResult.handled;
    if (_television) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab) return KeyEventResult.handled;
    if (focusedTextField() != null || keyboardControlsFocused(event)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyUpEvent && _scrollPage(key)) {
      return KeyEventResult.handled;
    }
    return _focusKeys.contains(key)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  KeyEventResult _leaveTextField(KeyEvent event) {
    if (!_television || event is KeyUpEvent) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null ||
        focusedTextField() == null ||
        textFieldKeepsKey(event.logicalKey)) {
      return KeyEventResult.ignored;
    }
    final direction = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      _ => null,
    };
    return direction != null && focus.focusInDirection(direction)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  bool _scrollPage(LogicalKeyboardKey key) {
    final down = switch (key) {
      LogicalKeyboardKey.pageUp => false,
      LogicalKeyboardKey.pageDown => true,
      LogicalKeyboardKey.arrowUp ||
      LogicalKeyboardKey.home when desktopPlatform => false,
      LogicalKeyboardKey.arrowDown ||
      LogicalKeyboardKey.end when desktopPlatform => true,
      _ => null,
    };
    final keyboard = HardwareKeyboard.instance;
    if (down == null ||
        keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return false;
    }
    final position = _centerScrollPosition();
    if (position == null) return false;
    final forward = down != (position.axisDirection == AxisDirection.up);
    final min = position.minScrollExtent;
    final max = position.maxScrollExtent;
    final double target;
    if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
      target = forward ? max : min;
      if (!target.isFinite) return false;
    } else {
      final step =
          key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.pageDown
          ? 0.8 * position.viewportDimension
          : 120.0;
      target = (position.pixels + (forward ? step : -step)).clamp(min, max);
    }
    position.moveTo(
      target,
      duration: Motion.of(context, Motion.short),
      curve: Curves.easeOut,
    );
    return true;
  }

  static ScrollPosition? _centerScrollPosition() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return null;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      result,
      view.physicalSize.center(Offset.zero) / view.devicePixelRatio,
      view.viewId,
    );
    for (final entry in result.path) {
      final position = switch (entry.target) {
        RenderViewportBase(offset: final ScrollPosition offset) => offset,
        RenderMetaData(metaData: final ScrollController controller) =>
          controller.positions.singleOrNull,
        _ => null,
      };
      if (position != null &&
          position.axis == Axis.vertical &&
          position.hasContentDimensions &&
          position.maxScrollExtent > position.minScrollExtent) {
        return position;
      }
    }
    return null;
  }

  KeyEventResult _escape(KeyEvent event) {
    if (event is! KeyDownEvent ||
        PlayerKeyClaim.isClaimed(event) ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    return _navigateBack() ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  void _pointerDown(PointerDownEvent event) {
    if (!desktopPlatform ||
        event.buttons != kBackMouseButton ||
        PlayerPointerClaim.isClaimed(event)) {
      return;
    }
    _navigateBack();
  }

  bool _navigateBack() {
    final context =
        focusedTextField()?.context ??
        FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    const intent = DismissIntent();
    final action = Actions.maybeFind<DismissIntent>(context, intent: intent);
    if (action != null &&
        Actions.of(context).invokeActionIfEnabled(action, intent, context).$1) {
      return true;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator == null || !navigator.canPop()) {
      return false;
    }
    navigator.maybePop();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListenableBuilder(
      listenable: Listenable.merge([?store]),
      builder: (_, _) => _application(store),
    );
  }

  void _resetRoutes(LocalStore? store) {
    final displayMode = store?.displayMode ?? 'auto';
    if (displayMode != _displayMode) {
      _displayMode = displayMode;
      _navigator = GlobalKey<NavigatorState>();
      _profileEpoch = store?.profileEpoch;
      return;
    }
    final epoch = store?.profileEpoch;
    if (epoch == _profileEpoch) return;
    final previous = _profileEpoch;
    _profileEpoch = epoch;
    if (previous == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _navigator.currentState?.popUntil((route) => route.isFirst);
      unawaited(_prewarmSources());
    });
  }

  Widget _application(LocalStore? store) {
    final language = store?.language ?? 'zh';
    if (applyLanguage(language)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _rebuildAll());
    }
    final effectiveLanguage = appLocale.languageCode;
    if (store != null && effectiveLanguage != _syncedLanguage) {
      _syncedLanguage = effectiveLanguage;
      unawaited(AppDevice.syncLanguage());
      unawaited(BackgroundDownloads.syncLanguage(effectiveLanguage));
    }
    _resetRoutes(store);
    final formFactor = switch (_displayMode) {
      'television' => FormFactor.television,
      'phone' => FormFactor.phone,
      'pad' => FormFactor.pad,
      'window' => desktopPlatform ? FormFactor.window : FormFactor.pad,
      _ => widget.television ? FormFactor.television : null,
    };
    final television = formFactor == FormFactor.television;
    if (television != _television) {
      unawaited(AppDevice.setTelevisionMode(television));
    }
    _television = television;
    if (_backgroundPlayback.active) {
      final locked =
          store == null || store.locked || store.acceptedTerms < termsVersion;
      final profileEpoch = store?.profileEpoch;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _backgroundPlayback.syncEnvironment(
          locked: locked,
          television: television,
          profileEpoch: profileEpoch,
        ),
      );
    }
    final coverBlur = store == null
        ? CoverBlur.off
        : CoverBlur.values.byName(store.coverBlurMode);
    final systemColor = (store?.followSystemColor ?? true)
        ? _systemColor
        : null;
    final seed =
        systemColor ?? Color((store?.themeColor ?? ThemeColor.orange).seed);
    final choice = store?.themeChoice ?? ThemeChoice.system;
    final pureBlack = choice.pureBlack;
    final skin = store?.interfaceSkin ?? InterfaceSkin.defaultSkin;
    final themeKey = (seed, television, pureBlack, skin);
    if (themeKey != _themeKey) {
      _themeKey = themeKey;
      _themes = (
        AppTheme.build(
          seed,
          Brightness.light,
          television: television,
          pureBlack: pureBlack,
          skin: skin,
        ),
        AppTheme.build(
          seed,
          Brightness.dark,
          television: television,
          pureBlack: pureBlack,
          skin: skin,
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FocusManager.instance.highlightStrategy = television
          ? FocusHighlightStrategy.alwaysTraditional
          : skin == InterfaceSkin.pictorial
          ? FocusHighlightStrategy.automatic
          : FocusHighlightStrategy.alwaysTouch,
    );
    return MaterialApp(
      key: ValueKey(_displayMode),
      navigatorKey: _navigator,
      title: appName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const FocusOutlineScrollBehavior(),
      locale: appLocale,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _themes.$1,
      darkTheme: _themes.$2,
      themeMode: AppTheme.mode(choice.mode),
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: AppTheme.systemBars(Theme.of(context).brightness),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerDown,
          child: Shortcuts(
            shortcuts: const {
              SingleActivator(LogicalKeyboardKey.select, includeRepeats: false):
                  ActivateIntent(),
              SingleActivator(
                LogicalKeyboardKey.gameButtonA,
                includeRepeats: false,
              ): ActivateIntent(),
            },
            child: AppScope(
              repository: widget.repository,
              webDavSync: _webDavSync,
              backgroundPlayback: _backgroundPlayback,
              formFactor: formFactor,
              desktopCardSize:
                  store?.desktopCardSize ?? DesktopCardSize.standard,
              systemColorAvailable: _systemColor != null,
              version: widget.version,
              child: CoverBlurScope(
                mode: coverBlur,
                enabled: !television && (store?.blurCoversButton ?? false),
                everywhere: store?.blurAllCovers ?? false,
                onToggle: store?.toggleCoverBlur,
                child: Builder(
                  builder: (context) {
                    if (defaultTargetPlatform == TargetPlatform.windows) {
                      final rgb =
                          Theme.of(context).scaffoldBackgroundColor.toARGB32() &
                          0xffffff;
                      if (rgb != _windowBackdrop) {
                        _windowBackdrop = rgb;
                        unawaited(AppDevice.setWindowBackdrop(rgb));
                      }
                    }
                    final phone =
                        AppScope.formFactorOf(context) == FormFactor.phone;
                    if (phone != _phone) {
                      _phone = phone;
                      unawaited(AppDevice.setPhoneMode(phone));
                    }
                    return FocusOutlineMotion(
                      child: FocusOutlineLayer(
                        child: FocusTraversalGroup(
                          policy: ReadingOrderTraversalPolicy(
                            requestFocusCallback: revealFocus,
                          ),
                          child: FrameRefresh(
                            enabled: store?.frameKeepAlive ?? false,
                            child: LiveDirectoryHost(
                              store: store,
                              repository: widget.repository,
                              termsVersion: termsVersion,
                              child: child!,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
      themeAnimationDuration: Motion.of(
        context,
        const Duration(milliseconds: 180),
      ),
      themeAnimationCurve: Motion.standard,
      home: switch (store) {
        null => _BootScreen(
          error: widget.bootstrapError,
          onRetry: widget.onRetry,
        ),
        LocalStore(locked: true) => UnlockPage(store: store),
        _ => AppShell(key: ValueKey(store.profileEpoch), store: store),
      },
    );
  }
}

class _BootScreen extends StatelessWidget {
  const _BootScreen({this.error, this.onRetry});
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 24,
          children: [
            if (error == null) const AppLogo(size: 72),
            Text(
              error ?? tr('正在打开{0}', [appName]),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (error == null)
              const SizedBox(width: 128, child: LinearProgressIndicator()),
            if (error != null && onRetry != null)
              FilledButton(onPressed: onRetry, child: Text(tr('重新打开'))),
          ],
        ),
      ),
    ),
  );
}
