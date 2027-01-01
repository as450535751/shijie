import 'dart:convert';
import 'dart:typed_data';

Uint8List douyuPacket(String text) {
  final body = utf8.encode(text);
  final bytes = Uint8List(body.length + 13);
  ByteData.sublistView(bytes)
    ..setUint32(0, bytes.length - 4, Endian.little)
    ..setUint32(4, bytes.length - 4, Endian.little)
    ..setUint16(8, 689, Endian.little);
  bytes.setRange(12, 12 + body.length, body);
  return bytes;
}

Iterable<({String user, String text})> douyuMessages(
  Uint8List bytes,
  String room,
) sync* {
  if (bytes.length > 1024 * 1024) return;
  final data = ByteData.sublistView(bytes);
  var offset = 0;
  while (offset + 12 <= bytes.length) {
    final size = data.getUint32(offset, Endian.little);
    final end = offset + 4 + size;
    if (size < 9 ||
        end > bytes.length ||
        data.getUint32(offset + 4, Endian.little) != size) {
      return;
    }
    final body = utf8.decode(
      bytes.sublist(offset + 12, end - 1),
      allowMalformed: true,
    );
    offset = end;
    final fields = <String, String>{};
    for (final pair in body.split('/')) {
      final split = pair.indexOf('@=');
      if (split > 0) {
        fields[pair.substring(0, split)] = pair
            .substring(split + 2)
            .replaceAll('@S', '/')
            .replaceAll('@A', '@');
      }
    }
    if (fields['type'] == 'chatmsg' &&
        (fields['rid'] ?? room) == room &&
        (fields['txt'] ?? '').isNotEmpty) {
      yield (user: fields['nn'] ?? '', text: fields['txt']!);
    }
  }
}
