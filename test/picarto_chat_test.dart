import 'dart:convert';

import 'package:duanju_app/ui/live/picarto_chat.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final frames = [
    {
      'name': 'viewers',
      'input': {
        'type': 'stream',
        'messages': {'viewers': 12},
      },
      'expect': <Map<String, dynamic>>[],
    },
    {
      'name': 'chat_batch',
      'input': {
        'type': 'c',
        'messages': [
          {'t': 'c', 'n': 'BooruGuru', 'm': 'yuji :smile_cat:'},
          {'t': 'c', 'n': 'yujipo', 'm': 'boogoo~'},
          {'t': 'c', 'n': 'yujipo', 'm': 'first stream in weeks'},
        ],
      },
      'expect': [
        {'user': 'BooruGuru', 'text': 'yuji :smile_cat:'},
        {'user': 'yujipo', 'text': 'boogoo~'},
        {'user': 'yujipo', 'text': 'first stream in weeks'},
      ],
    },
    {
      'name': 'jwt_refused',
      'input': {'success': false, 'code': 'JWT_TOKEN'},
      'expect': 'rejected',
    },
    {
      'name': 'system_notice',
      'input': {
        'type': 'system',
        'messages': [
          {'t': 'system', 'm': '{icon} someone subscribed', 'n': ''},
        ],
      },
      'expect': [
        {'user': '', 'text': '{icon} someone subscribed'},
      ],
    },
  ];

  test('readPicartoChatFrame 按真实帧夹具产出消息', () {
    for (final frame in frames) {
      final name = frame['name'] as String;
      final expectRejected = frame['expect'] == 'rejected';
      final messages = <({String user, String text})>[];
      var rejected = false;
      readPicartoChatFrame(
        jsonEncode(frame['input']),
        message: (user, text) => messages.add((user: user, text: text)),
        tokenRejected: () => rejected = true,
      );
      if (expectRejected) {
        expect(rejected, isTrue, reason: '$name 应触发 tokenRejected');
      } else {
        expect(rejected, isFalse, reason: '$name 不应触发 tokenRejected');
        final expected = ((frame['expect'] as List?) ?? const [])
            .cast<Map<String, dynamic>>();
        final got = messages
            .map((m) => {'user': m.user, 'text': m.text})
            .toList();
        expect(got, expected, reason: name);
      }
    }
  });
}
