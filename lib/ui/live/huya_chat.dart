import 'dart:convert';
import 'dart:typed_data';

Uint8List huyaCommand(String uid, {bool heartbeat = false}) {
  if (!RegExp(r'^\d{1,20}$').hasMatch(uid)) {
    throw const FormatException('主播 ID 无效');
  }
  final body = <int>[];
  if (!heartbeat) {
    body.addAll([9, 0, 2]);
    for (final group in ['live:$uid', 'chat:$uid']) {
      body.addAll([6, group.length, ...ascii.encode(group)]);
    }
    body.addAll([0x16, 0]);
  }
  return Uint8List.fromList([
    0,
    heartbeat ? 20 : 16,
    0x1d,
    0,
    0,
    body.length,
    ...body,
  ]);
}

class _Reader {
  _Reader(this.bytes) : data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData data;
  int offset = 0;

  int take(int count) {
    final start = offset;
    if (count < 0 || count > bytes.length - offset) {
      throw const FormatException();
    }
    offset += count;
    return start;
  }

  int byte() => bytes[take(1)];

  (int, int) header() {
    final value = byte();
    return (value >> 4 == 15 ? byte() : value >> 4, value & 15);
  }

  int length() {
    final (_, kind) = header();
    if (![0, 1, 2, 12].contains(kind)) throw const FormatException();
    final result = field(kind, 0);
    if (result is! int || result < 0 || result > bytes.length) {
      throw const FormatException();
    }
    return result;
  }

  Object field(int kind, int depth) {
    if (depth > 20) throw const FormatException();
    switch (kind) {
      case 0:
        return data.getInt8(take(1));
      case 1:
        return data.getInt16(take(2));
      case 2:
        return data.getInt32(take(4));
      case 3:
        return data.getInt64(take(8));
      case 4:
        return data.getFloat32(take(4));
      case 5:
        return data.getFloat64(take(8));
      case 6:
      case 7:
        final size = kind == 6 ? byte() : data.getUint32(take(4));
        final start = take(size);
        return utf8.decode(bytes.sublist(start, offset), allowMalformed: true);
      case 8:
      case 9:
        final count = length() * (kind == 8 ? 2 : 1);
        if (count > 10000) throw const FormatException();
        return [for (var i = 0; i < count; i++) field(header().$2, depth + 1)];
      case 10:
        return fields(depth + 1);
      case 12:
        return 0;
      case 13:
        if (header().$2 != 0) throw const FormatException();
        final size = length();
        final start = take(size);
        return Uint8List.sublistView(bytes, start, offset);
      default:
        throw const FormatException();
    }
  }

  Map<int, Object> fields([int depth = 0]) {
    final result = <int, Object>{};
    while (offset < bytes.length) {
      final (tag, kind) = header();
      if (kind == 11) break;
      result[tag] = field(kind, depth);
    }
    return result;
  }
}

Iterable<({String user, String text})> huyaChatMessages(Uint8List frame) sync* {
  if (frame.length > 512 * 1024) return;
  try {
    final outer = _Reader(frame).fields();
    if (outer[1] case final Uint8List body) {
      final push = _Reader(body).fields();
      final entries = switch (outer[0]) {
        7 => [
          {0: push[1], 1: push[2]},
        ],
        22 when push[1] is List => push[1] as List,
        _ => const [],
      };
      for (final entry in entries) {
        if (entry case {0: 1400, 1: final Uint8List payload}) {
          final notice = _Reader(payload).fields();
          if (notice case {0: {2: final String user}, 3: final String text}) {
            yield (user: user, text: text);
          }
        }
      }
    }
  } on FormatException {
    return;
  }
}
