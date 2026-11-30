import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _limit = 2 * 1024 * 1024;

class _Buffer implements Sink<List<int>> {
  final data = BytesBuilder(copy: false);
  @override
  void add(List<int> chunk) {
    if (data.length + chunk.length > _limit) {
      throw const FormatException('frame too large');
    }
    data.add(chunk);
  }

  @override
  void close() {}
}

Iterable<(int, Object)> _fields(Uint8List bytes) sync* {
  var offset = 0;
  int integer() {
    var value = 0;
    for (var shift = 0; shift < 64 && offset < bytes.length; shift += 7) {
      final byte = bytes[offset++];
      value |= (byte & 127) << shift;
      if (byte < 128) return value;
    }
    throw const FormatException('invalid varint');
  }

  while (offset < bytes.length) {
    final tag = integer();
    final wire = tag & 7;
    if (wire == 0) {
      yield (tag >> 3, integer());
    } else {
      final size = switch (wire) {
        1 => 8,
        2 => integer(),
        5 => 4,
        _ => throw const FormatException('invalid wire type'),
      };
      if (size < 0 || size > bytes.length - offset) {
        throw const FormatException('invalid length');
      }
      if (wire == 2) {
        yield (tag >> 3, Uint8List.sublistView(bytes, offset, offset + size));
      }
      offset += size;
    }
  }
}

List<int> _varint(int value) {
  final result = <int>[];
  while ((value & ~127) != 0) {
    result.add(128 | (value & 127));
    value = value >>> 7;
  }
  return [...result, value];
}

List<int> _blob(int tag, List<int> bytes) => [
  tag * 8 + 2,
  ..._varint(bytes.length),
  ...bytes,
];
Uint8List douyinHeartbeat() => Uint8List.fromList(_blob(7, ascii.encode('hb')));

void readDouyinFrame(
  Uint8List frame, {
  required void Function(List<int>) reply,
  required void Function(String, String) message,
}) {
  if (frame.length > _limit) return;
  try {
    final push = Map.fromEntries(
      _fields(frame).map((f) => MapEntry(f.$1, f.$2)),
    );
    final body = push[8];
    if (body is! Uint8List || body.isEmpty) return;
    var payload = body;
    if (body.length >= 2 && body[0] == 31 && body[1] == 139) {
      final output = _Buffer();
      gzip.decoder
          .startChunkedConversion(output)
          .addSlice(body, 0, body.length, true);
      payload = output.data.takeBytes();
    }
    var needsAck = false;
    var ext = Uint8List(0);
    for (final (tag, value) in _fields(payload)) {
      if (tag == 9) needsAck = value == 1;
      if (tag == 5 && value is Uint8List) ext = value;
      if (tag != 1 || value is! Uint8List) continue;
      final envelope = Map.fromEntries(
        _fields(value).map((f) => MapEntry(f.$1, f.$2)),
      );
      if (envelope[1] case final Uint8List method
          when utf8.decode(method, allowMalformed: true) ==
              'WebcastChatMessage') {
        if (envelope[2] case final Uint8List chat) {
          String user = '', text = '';
          for (final (field, entry) in _fields(chat)) {
            if (entry is! Uint8List) continue;
            if (field == 3) text = utf8.decode(entry, allowMalformed: true);
            if (field == 2) {
              for (final (key, data) in _fields(entry)) {
                if (key == 3 && data is Uint8List) {
                  user = utf8.decode(data, allowMalformed: true);
                }
              }
            }
          }
          if (text.isNotEmpty) message(user, text);
        }
      }
    }
    if (needsAck) {
      reply(
        Uint8List.fromList([
          16,
          ..._varint(push[2] is int ? push[2] as int : 0),
          ..._blob(7, ascii.encode('ack')),
          ..._blob(8, ext),
        ]),
      );
    }
  } on FormatException {
    return;
  }
}
