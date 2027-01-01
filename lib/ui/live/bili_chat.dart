import 'dart:convert';
import 'dart:typed_data';

Uint8List biliChatPacket(int operation, String payload) {
  final body = utf8.encode(payload);
  final bytes = Uint8List(16 + body.length);
  ByteData.sublistView(bytes)
    ..setUint32(0, bytes.length)
    ..setUint16(4, 16)
    ..setUint16(6, 1)
    ..setUint32(8, operation)
    ..setUint32(12, 1);
  bytes.setRange(16, bytes.length, body);
  return bytes;
}

Iterable<({String user, String text})> biliChatMessages(Uint8List bytes) sync* {
  if (bytes.length > 1024 * 1024) return;
  final data = ByteData.sublistView(bytes);
  var offset = 0;
  while (offset + 16 <= bytes.length) {
    final length = data.getUint32(offset);
    final header = data.getUint16(offset + 4);
    if (header < 16 || length < header || length > bytes.length - offset) {
      return;
    }
    final operation = data.getUint32(offset + 8);
    final version = data.getUint16(offset + 6);
    final start = offset + header;
    offset += length;
    if (operation != 5 || version > 1) continue;
    try {
      final message = jsonDecode(utf8.decode(bytes.sublist(start, offset)));
      if (message case {
        'cmd': final String cmd,
        'info': [_, final String text, [_, final String user, ...], ...],
      } when cmd.split(':').first == 'DANMU_MSG') {
        yield (user: user, text: text);
      }
    } on FormatException {
      continue;
    }
  }
}
