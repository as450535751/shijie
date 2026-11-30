import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'bili_chat.dart';
import 'huya_chat.dart';
import 'douyu_chat.dart';
import 'douyin_chat.dart';
import 'kuaishou_chat.dart';

import 'package:flutter/material.dart';

import '../../models.dart';

class LiveChatOverlay extends StatefulWidget {
  const LiveChatOverlay({super.key, required this.chat});
  final LiveChat chat;

  @override
  State<LiveChatOverlay> createState() => _LiveChatOverlayState();
}

class _LiveChatOverlayState extends State<LiveChatOverlay> {
  WebSocket? _socket;
  Timer? _heartbeat;
  HttpClient? _pollClient;
  StreamSubscription<dynamic>? _subscription;
  final _messages = <String>[];
  String _status = '正在连接直播弹幕';
  bool _connecting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_connect());
  }

  Future<void> _connect() async {
    if (_connecting) return;
    _connecting = true;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      if (widget.chat.protocol == 'kuaishou-feed') {
        _pollClient = client;
        setState(() => _status = '');
        await for (final message in kuaishouMessages(
          client,
          widget.chat.subscribe,
          () => mounted && _pollClient != null,
        )) {
          _message(jsonEncode({'user': message.user, 'text': message.text}));
        }
        return;
      }
      final socket = await WebSocket.connect(
        widget.chat.url,
        customClient: client,
      ).timeout(const Duration(seconds: 10));
      if (!mounted) {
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
      } else if (widget.chat.subscribe.isNotEmpty) {
        socket.add(widget.chat.subscribe);
      }
      _subscription = socket.listen(
        _message,
        onError: (Object _) => _closed(),
        onDone: _closed,
      );
      setState(() => _status = '');
    } catch (_) {
      _closed();
    } finally {
      _connecting = false;
      client.close(force: _socket == null);
    }
  }

  void _message(dynamic frame) {
    if (!mounted) return;
    if (frame is Uint8List && widget.chat.protocol == 'douyin-protobuf') {
      readDouyinFrame(
        frame,
        reply: (bytes) {
          if (_socket?.readyState == WebSocket.open) _socket?.add(bytes);
        },
        message: (user, text) =>
            _message(jsonEncode({'user': user, 'text': text})),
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
        _message(jsonEncode({'user': message.user, 'text': message.text}));
      }
      return;
    }
    if (frame is! String || frame.length > 8192) return;
    try {
      final data = jsonDecode(frame);
      if (data case {'text': final String text} when text.trim().isNotEmpty) {
        final user = data['user'];
        final prefix = user is String && user.isNotEmpty ? '$user：' : '';
        final message = (prefix + text.trim()).runes.take(180);
        setState(() {
          _messages.add(String.fromCharCodes(message));
          if (_messages.length > 3) _messages.removeAt(0);
        });
      }
    } on FormatException {
      // A server can send non-chat control frames on the same connection.
    }
  }

  void _closed() {
    _heartbeat?.cancel();
    if (mounted) setState(() => _status = '直播弹幕已断开');
  }

  @override
  void dispose() {
    _pollClient?.close(force: true);
    _pollClient = null;
    _heartbeat?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_socket?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.all(8),
      color: Colors.black54,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_status.isNotEmpty) _line(_status),
          for (final message in _messages) _line(message),
        ],
      ),
    ),
  );

  Widget _line(String value) => Text(
    value,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(color: Colors.white),
  );
}
