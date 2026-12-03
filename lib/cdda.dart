import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'media_input_error.dart';

/// Windows RIFF/CDDA track reference; contains no audio samples.
class CdaTrack {
  const CdaTrack(this.number, this.discId, this.startFrames, this.lengthFrames);
  final int number, discId, startFrames, lengthFrames;

  factory CdaTrack.parse(Uint8List bytes) {
    if (bytes.length != 44 ||
        String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(bytes.sublist(8, 16)) != 'CDDAfmt ') {
      throw const FormatException('Not a RIFF CDDA reference');
    }
    final data = ByteData.sublistView(bytes);
    final track = data.getUint16(22, Endian.little);
    final length = data.getUint32(32, Endian.little);
    if (data.getUint32(4, Endian.little) != 36 ||
        data.getUint32(16, Endian.little) != 24 ||
        track < 1 ||
        track > 99 ||
        length == 0) {
      throw const FormatException('Invalid CDA track reference');
    }
    return CdaTrack(
      track,
      data.getUint32(24, Endian.little),
      data.getUint32(28, Endian.little),
      length,
    );
  }

  /// Only root-level references on an actual optical Windows drive are valid.
  /// A copied pointer in Downloads must not silently play an unrelated disc.
  List<String> optionsFor(
    Uri source, {
    required bool windows,
    required int driveType,
  }) {
    final drive = cdaDrive(source);
    if (!windows || driveType != 5 || drive == null) {
      throw const MediaInputUnsupported(MediaInputProblem.audioDiscRequired);
    }
    return [':cd-audio=$drive', ':cdda-track=$number'];
  }
}

String? cdaDrive(Uri source) {
  final segments = source.pathSegments;
  if (!source.isScheme('file') ||
      source.host.isNotEmpty ||
      segments.length != 2 ||
      !segments.last.toLowerCase().endsWith('.cda')) {
    return null;
  }
  final drive = segments.first;
  if (drive.length != 2 ||
      drive[1] != ':' ||
      !RegExp('^[A-Za-z]').hasMatch(drive)) {
    return null;
  }
  return drive;
}

int opticalDriveType(Uri source) {
  if (!Platform.isWindows || !source.isScheme('file')) return 0;
  final drive = cdaDrive(source);
  if (drive == null) return 0;
  final kernel = DynamicLibrary.open('kernel32.dll');
  final allocate = kernel
      .lookupFunction<
        Pointer<Void> Function(Uint32, UintPtr),
        Pointer<Void> Function(int, int)
      >('LocalAlloc');
  final release = kernel
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  final type = kernel
      .lookupFunction<
        Uint32 Function(Pointer<Uint16>),
        int Function(Pointer<Uint16>)
      >('GetDriveTypeW');
  final pointer = allocate(0x40, 8).cast<Uint16>();
  if (pointer == nullptr) return 0;
  try {
    pointer.asTypedList(4).setAll(0, [drive.codeUnitAt(0), 58, 92, 0]);
    return type(pointer);
  } finally {
    release(pointer.cast());
  }
}
