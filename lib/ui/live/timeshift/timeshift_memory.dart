import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final class _MemoryStatus extends Struct {
  @Uint32()
  external int length;
  @Uint32()
  external int load;
  @Uint64()
  external int totalPhysical;
  @Uint64()
  external int availablePhysical;
  @Uint64()
  external int totalPageFile;
  @Uint64()
  external int availablePageFile;
  @Uint64()
  external int totalVirtual;
  @Uint64()
  external int availableVirtual;
  @Uint64()
  external int availableExtendedVirtual;
}

final _memoryStatus = DynamicLibrary.open('kernel32.dll')
    .lookupFunction<
      Int32 Function(Pointer<_MemoryStatus>),
      int Function(Pointer<_MemoryStatus>)
    >('GlobalMemoryStatusEx');
final _appleMemory = DynamicLibrary.process()
    .lookupFunction<UintPtr Function(), int Function()>(
      'os_proc_available_memory',
    );

int timeshiftMemAvailable(String info) {
  final match = RegExp(
    r'^MemAvailable:[ \t]+(\d+)[ \t]+kB$',
    multiLine: true,
  ).firstMatch(info);
  final kib = int.tryParse(match?[1] ?? '');
  return kib != null && kib > 0 && kib <= 1 << 50 ? kib * 1024 : 0;
}

Future<int> timeshiftAvailableBytes() async {
  try {
    if (Platform.isWindows) {
      return using<int>((arena) {
        final status = arena<_MemoryStatus>();
        status.ref.length = sizeOf<_MemoryStatus>();
        return _memoryStatus(status) != 0 ? status.ref.availablePhysical : 0;
      });
    }
    if (Platform.isLinux || Platform.isAndroid) {
      return timeshiftMemAvailable(await File('/proc/meminfo').readAsString());
    }
    if (Platform.isIOS || Platform.isMacOS) return _appleMemory();
  } catch (_) {
    return 0;
  }
  return 0;
}
