import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_playback/playback.dart';

void main() {
  test('tells hardware and software libVLC decoders apart', () {
    expect(vlcDecoding(null, null), (null, null));
    expect(vlcDecoding('', ''), (null, null));
    expect(vlcDecoding('videotoolbox', null), (true, 'videotoolbox'));
    expect(vlcDecoding('avcodec', ''), (false, null));
    expect(vlcDecoding('dav1d', null), (false, null));
    expect(vlcDecoding('avcodec', 'VA API version 1.20'), (true, 'vaapi'));
    expect(vlcDecoding('avcodec', 'D3D11VA (NVIDIA)'), (true, 'd3d11'));
    expect(vlcDecoding('avcodec', 'Something new'), (true, 'other'));
  });
}
