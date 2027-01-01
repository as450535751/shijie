import 'dart:convert';

import 'package:duanju_app/ui/live/chzzk_chat.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('chzzkChatMessages 按真实帧夹具产出消息', () {
    final frames = [
      {
        'name': 'join_ack_ignored',
        'input': {
          'cmd': 10100,
          'bdy': {'accTkn': null, 'auth': 'READ', 'uuid': 'u1'},
        },
        'expect': <Map<String, dynamic>>[],
      },
      {
        'name': 'chat_batch',
        'input': {
          'cmd': 93101,
          'bdy': [
            {
              'msg': '캬',
              'msgTypeCode': 1,
              'msgStatusType': 'NORMAL',
              'profile': {'nickname': '법대로하자'},
            },
            {
              'msg': 'ㅋㅋㅋㅋㅋㅋ',
              'msgTypeCode': 1,
              'msgStatusType': 'NORMAL',
              'profile': '{"nickname":"순수흰둥이"}',
            },
            {'msg': 'blocked', 'msgTypeCode': 1, 'msgStatusType': 'HIDDEN'},
          ],
        },
        'expect': [
          {'user': '법대로하자', 'text': '캬'},
          {'user': '순수흰둥이', 'text': 'ㅋㅋㅋㅋㅋㅋ'},
        ],
      },
      {
        'name': 'donation_anonymous',
        'input': {
          'cmd': 93102,
          'bdy': [
            {
              'msg': '응원합니다',
              'msgTypeCode': 10,
              'msgStatusType': 'NORMAL',
              'profile': null,
            },
          ],
        },
        'expect': [
          {'user': '', 'text': '응원합니다'},
        ],
      },
    ];

    for (final frame in frames) {
      final name = frame['name'] as String;
      final got = chzzkChatMessages(
        jsonEncode(frame['input']),
      ).map((m) => {'user': m.user, 'text': m.text}).toList();
      expect(got, frame['expect'], reason: name);
    }
  });
}
