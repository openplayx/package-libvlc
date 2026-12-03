import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_playback/cdda.dart';
import 'package:openplayx_playback/media_input_error.dart';

void main() {
  Uint8List reference() {
    final data = ByteData(44);
    void text(int at, String value) => data.buffer.asUint8List().setRange(
      at,
      at + value.length,
      value.codeUnits,
    );
    text(0, 'RIFF');
    text(8, 'CDDAfmt ');
    data.setUint32(4, 36, Endian.little);
    data.setUint32(16, 24, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 3, Endian.little);
    data.setUint32(24, 1234, Endian.little);
    data.setUint32(28, 150, Endian.little);
    data.setUint32(32, 450, Endian.little);
    return data.buffer.asUint8List();
  }

  test('CDDA reads track metadata and selects the optical-drive track, not reference bytes', () {
    final track = CdaTrack.parse(reference());
    expect(track.number, 3);
    expect(track.discId, 1234);
    expect(track.startFrames, 150);
    expect(track.lengthFrames, 450);
    expect(
      track.optionsFor(
        Uri.parse('file:///D:/Track03.cda'),
        windows: true,
        driveType: 5,
      ),
      [':cd-audio=D:', ':cdda-track=3'],
    );
  });
  test('copied pointers, network locations and non-optical drives cannot open another disc', () {
    final track = CdaTrack.parse(reference());
    for (final uri in [
      Uri.parse('file:///D:/Downloads/Track03.cda'),
      Uri.parse('file://server/share/Track03.cda'),
      Uri.parse('https://host/Track03.cda'),
    ]) {
      expect(
        () => track.optionsFor(uri, windows: true, driveType: 5),
        throwsA(isA<MediaInputUnsupported>()),
      );
    }
    expect(
      () => track.optionsFor(
        Uri.parse('file:///C:/Track03.cda'),
        windows: true,
        driveType: 3,
      ),
      throwsA(isA<MediaInputUnsupported>()),
    );
    expect(
      () => track.optionsFor(
        Uri.parse('file:///D:/Track03.cda'),
        windows: false,
        driveType: 5,
      ),
      throwsA(isA<MediaInputUnsupported>()),
    );
    expect(() => CdaTrack.parse(Uint8List(44)), throwsFormatException);
  });
}
