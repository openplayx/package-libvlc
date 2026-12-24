import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_playback/playback.dart';

void main() {
  List<(int, String?)> read(List<(int, String?)> chapters) => [
    for (final chapter in vlcChapters([
      for (final (start, name) in chapters)
        (start: Duration(seconds: start), name: name),
    ]))
      (chapter.start.inSeconds, chapter.name),
  ];

  test('names are trimmed and may be missing', () {
    expect(read([(0, ' Opening'), (5, ''), (9, null)]), [
      (0, 'Opening'),
      (5, null),
      (9, null),
    ]);
    expect(read([(0, null)]), [(0, null)]);
    expect(read([]), isEmpty);
  });

  test('a start is not before the chapter', () {
    const cut = Duration(milliseconds: 752333);
    expect(
      vlcChapters([(start: cut, name: null)]).single.start,
      greaterThan(const Duration(microseconds: 752333333)),
    );
  });

  test('the submenus of a DVD are no chapters', () {
    expect(read([(0, 'Resume'), (0, 'Root'), (0, 'Title')]), isEmpty);
  });
}
