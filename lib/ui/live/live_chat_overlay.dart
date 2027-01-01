import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../catalog_sort.dart';
import '../../danmaku_controller.dart';
import '../../danmaku_models.dart';
import '../../danmaku_style.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../player/danmaku_overlay.dart';
import 'bili_chat.dart';
import 'douyin_chat.dart';
import 'douyu_chat.dart';
import 'huya_chat.dart';
import 'kuaishou_chat.dart';
import 'picarto_chat.dart';
import 'chzzk_chat.dart';
import 'live_panel_avoidance.dart';

class LiveChatOverlay extends StatefulWidget {
  const LiveChatOverlay({
    super.key,
    required this.chat,
    required this.store,
    required this.video,
    this.lift = const AlwaysStoppedAnimation<double>(0),
    this.canLift = true,
  });
  final LiveChat chat;
  final LocalStore store;
  final Size? video;
  final ValueListenable<double> lift;
  final bool canLift;

  @override
  State<LiveChatOverlay> createState() => _LiveChatOverlayState();
}

class _LiveChatOverlayState extends State<LiveChatOverlay> {
  WebSocket? _socket;
  Timer? _heartbeat;
  HttpClient? _client;
  StreamSubscription<dynamic>? _subscription;
  Timer? _retryTimer;
  Timer? _stableTimer;
  Timer? _pollTimer;
  Completer<void>? _pollWait;
  final _timeline = _LiveDanmakuTimeline();
  String _status = '正在连接直播弹幕';
  int _retries = 0;
  bool _manualRetry = false;

  bool get _polling => widget.chat.protocol == 'kuaishou-feed';
  bool get _picarto => widget.chat.protocol == 'picarto-json';
  bool get _chzzk => widget.chat.protocol == 'chzzk-json';

  bool _active(HttpClient client) => mounted && identical(_client, client);

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    if (!mounted || _client != null) return;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    _client = client;
    try {
      if (_polling) {
        _subscription =
            kuaishouMessages(
              client,
              widget.chat.subscribe,
              active: () => _active(client),
              wait: _waitToPoll,
              onHealthChanged: (healthy) {
                if (!_active(client)) return;
                setState(() => _status = healthy ? '' : '正在重连直播弹幕');
              },
            ).listen(
              (message) => _message(
                jsonEncode({'user': message.user, 'text': message.text}),
              ),
              onError: (Object _) => _closed(client),
              onDone: () => _closed(client),
            );
        return;
      }
      final WebSocket socket;
      String Function()? chzzkPing;
      if (_picarto) {
        socket = await connectPicartoChat(
          client,
          widget.chat.subscribe,
        ).timeout(const Duration(seconds: 10));
      } else if (_chzzk) {
        final open = await openChzzkChat(
          client,
          widget.chat.subscribe,
        ).timeout(const Duration(seconds: 10));
        socket = open.socket;
        chzzkPing = open.ping;
        socket.add(open.join);
      } else {
        socket = await WebSocket.connect(
          widget.chat.url,
          customClient: client,
        ).timeout(const Duration(seconds: 10));
      }
      if (!_active(client)) {
        await socket.close();
        return;
      }
      _socket = socket;
      socket.pingInterval = const Duration(seconds: 25);
      if (widget.chat.protocol == 'bilibili-v1') {
        socket.add(biliChatPacket(7, widget.chat.subscribe));
        _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) {
          if (socket.readyState == WebSocket.open) {
            socket.add(biliChatPacket(2, ''));
          }
        });
      } else if (widget.chat.protocol == 'huya-tars') {
        socket.add(huyaCommand(widget.chat.subscribe));
        _heartbeat = Timer.periodic(const Duration(seconds: 60), (_) {
          if (socket.readyState == WebSocket.open) {
            socket.add(huyaCommand(widget.chat.subscribe, heartbeat: true));
          }
        });
      } else if (widget.chat.protocol == 'douyin-protobuf') {
        socket.add(douyinHeartbeat());
        _heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
          if (socket.readyState == WebSocket.open) {
            socket.add(douyinHeartbeat());
          }
        });
      } else if (widget.chat.protocol == 'douyu-stt') {
        final id = widget.chat.subscribe;
        if (!RegExp(r'^\d+$').hasMatch(id)) throw const FormatException();
        socket.add(douyuPacket('type@=loginreq/roomid@=$id/'));
        socket.add(douyuPacket('type@=joingroup/rid@=$id/gid@=-9999/'));
        _heartbeat = Timer.periodic(const Duration(seconds: 45), (_) {
          if (socket.readyState == WebSocket.open) {
            socket.add(douyuPacket('type@=mrkl/'));
          }
        });
      } else if (_picarto) {
        // 已由 connectPicartoChat 完成握手，不发送订阅包。
      } else if (_chzzk) {
        final ping = chzzkPing!;
        _heartbeat = Timer.periodic(const Duration(seconds: 20), (_) {
          if (socket.readyState == WebSocket.open) {
            socket.add(ping());
          }
        });
      } else if (widget.chat.subscribe.isNotEmpty) {
        socket.add(widget.chat.subscribe);
      }
      _subscription = socket.listen(
        _message,
        onError: (Object _) => _closed(client),
        onDone: () => _closed(client),
      );
      _stableTimer = Timer(const Duration(seconds: 30), () => _retries = 0);
      setState(() => _status = '');
    } catch (_) {
      _closed(client);
    }
  }

  void _message(dynamic frame) {
    if (!mounted) return;
    if (_picarto) {
      readPicartoChatFrame(
        frame,
        message: _pushMessage,
        tokenRejected: () {
          final client = _client;
          if (client != null) _closed(client);
        },
      );
      return;
    }
    if (_chzzk && frame is String) {
      for (final message in chzzkChatMessages(frame)) {
        _pushMessage(message.user, message.text);
      }
      return;
    }
    if (frame is Uint8List && widget.chat.protocol == 'douyin-protobuf') {
      readDouyinFrame(
        frame,
        reply: (bytes) {
          if (_socket?.readyState == WebSocket.open) _socket?.add(bytes);
        },
        message: _pushMessage,
      );
      return;
    }
    if (frame is Uint8List) {
      final messages = switch (widget.chat.protocol) {
        'bilibili-v1' => biliChatMessages(frame),
        'huya-tars' => huyaChatMessages(frame),
        'douyu-stt' => douyuMessages(frame, widget.chat.subscribe),
        _ => const <({String user, String text})>[],
      };
      for (final message in messages) {
        _pushMessage(message.user, message.text);
      }
      return;
    }
    if (frame is! String || frame.length > 8192) return;
    try {
      final data = jsonDecode(frame);
      if (data case {'text': final String text} when text.trim().isNotEmpty) {
        final user = data['user'];
        _pushMessage(user is String ? user : '', text);
      }
    } on FormatException {
      // A server can send non-chat control frames on the same connection.
    }
  }

  void _pushMessage(String user, String text) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    final prefix = user.trim().isNotEmpty ? '${user.trim()}：' : '';
    final message = (prefix + clean).runes.take(180);
    _timeline.push(String.fromCharCodes(message));
  }

  Future<void> _waitToPoll(Duration duration) {
    final wait = Completer<void>();
    _pollWait = wait;
    _pollTimer = Timer(duration, () {
      _pollWait = null;
      wait.complete();
    });
    return wait.future;
  }

  void _stopConnection() {
    final client = _client;
    _client = null;
    _heartbeat?.cancel();
    _stableTimer?.cancel();
    _pollTimer?.cancel();
    _pollWait?.complete();
    _pollWait = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_socket?.close());
    _socket = null;
    client?.close(force: true);
  }

  void _closed(HttpClient client) {
    if (!_active(client)) return;
    _stopConnection();
    if (_polling || _retries >= 3) {
      setState(() => _manualRetry = true);
      return;
    }
    final delay = Duration(seconds: 2 << _retries++);
    setState(() => _status = '正在重连直播弹幕');
    _retryTimer = Timer(delay, () => unawaited(_connect()));
  }

  void _reconnect() {
    _retries = 0;
    setState(() {
      _manualRetry = false;
      _status = '正在连接直播弹幕';
    });
    unawaited(_connect());
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _stopConnection();
    _timeline.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      LivePanelTranslation(
        lift: widget.lift,
        enabled: widget.canLift,
        child: ListenableBuilder(
          listenable: widget.store,
          builder: (context, _) => DanmakuOverlay(
            controller: _timeline,
            video: widget.video ?? MediaQuery.sizeOf(context),
            style: DanmakuStyle.of(widget.store.playbackPreferences),
          ),
        ),
      ),
      if (_manualRetry || _status.isNotEmpty)
        SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 52),
              child: Material(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(12),
                child: _manualRetry
                    ? TextButton(
                        onPressed: _reconnect,
                        child: Text(
                          tr('弹幕已断开，点此重连'),
                          style: const TextStyle(color: Colors.white),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Text(
                          tr(_status),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
    ],
  );
}

class _LiveDanmakuTimeline extends ChangeNotifier implements DanmakuTimeline {
  final _messages = <DanmakuItem>[];
  final _clock = Stopwatch()..start();
  int _dataRevision = 0;
  int _lastMessage = -100;
  List<String> _blocked = const [];

  @override
  List<DanmakuItem> get items => _messages;

  @override
  bool get visible => true;

  @override
  bool get moving => true;

  @override
  int get positionMs => _clock.elapsedMilliseconds;

  @override
  double get rate => 1;

  @override
  int get motionRevision => 0;

  @override
  int get dataRevision => _dataRevision;

  void setBlockedWords(List<String> words) {
    _blocked = words
        .map(normalizedSearchText)
        .where((word) => word.isNotEmpty)
        .toList();
  }

  void push(String text) {
    final now = positionMs;
    if (now - _lastMessage < 100) return;
    final clean = text
        .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]'), ' ')
        .trim();
    if (clean.isEmpty) return;
    final normalized = normalizedSearchText(clean);
    if (_blocked.any(normalized.contains)) return;
    _lastMessage = now;
    _messages.removeWhere((item) => item.timeMs < now - danmakuWindowMs);
    _messages.add(
      DanmakuItem(id: '${++_dataRevision}', text: clean, timeMs: now),
    );
    notifyListeners();
  }
}
