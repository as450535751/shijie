import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

enum BackupDecodeException implements FormatException {
  empty('备份文件为空'),
  damaged('备份文件损坏'),
  tooLarge('备份文件过大');

  const BackupDecodeException(this.message);

  @override
  final String message;

  @override
  int? get offset => null;

  @override
  Object? get source => null;

  @override
  String toString() => message;
}

String decodeBackupBytes(List<int> bytes, {required int maxBytes}) {
  if (bytes.length > maxBytes) throw BackupDecodeException.tooLarge;
  if (bytes is! Uint8List && bytes.any((byte) => byte < 0 || byte > 255)) {
    throw BackupDecodeException.damaged;
  }
  final String content;
  try {
    final compressed = bytes.isNotEmpty && bytes.first == 0x1f;
    content = utf8.decode(compressed ? _decompress(bytes, maxBytes) : bytes);
  } on BackupDecodeException {
    rethrow;
  } on FormatException {
    throw BackupDecodeException.damaged;
  }
  if (content.trim().isEmpty) throw BackupDecodeException.empty;
  return content;
}

Uint8List _decompress(List<int> bytes, int maxBytes) {
  if (bytes.length < 18 || bytes[1] != 0x8b) {
    throw BackupDecodeException.damaged;
  }
  final output = _BackupBuffer(maxBytes);
  gzip.decoder
      .startChunkedConversion(output)
      .addSlice(bytes, 0, bytes.length, true);
  final size = Uint8List.fromList(bytes.sublist(bytes.length - 4));
  if (ByteData.sublistView(size).getUint32(0, Endian.little) !=
      output.bytes.length) {
    throw BackupDecodeException.damaged;
  }
  return output.bytes.takeBytes();
}

class _BackupBuffer implements Sink<List<int>> {
  _BackupBuffer(this.maxBytes);

  final int maxBytes;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> chunk) {
    if (bytes.length + chunk.length > maxBytes) {
      throw BackupDecodeException.tooLarge;
    }
    bytes.add(chunk);
  }

  @override
  void close() {}
}
