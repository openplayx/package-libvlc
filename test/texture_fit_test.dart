import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vlc_player/vlc_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('vlc_player');
  const events = MethodChannel('vlc_player/events/1');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          methods,
          (call) async =>
              call.method == 'create' ? {'viewId': 1, 'textureId': 99} : null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, (_) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(events, null);
  });
  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    for (final source in [const Size(320, 160), const Size(160, 320)]) {
      testWidgets('$platform contain scales $source into the video viewport', (
        tester,
      ) async {
        final controller = VlcPlayerController();
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: 640,
                height: 480,
                child: VlcPlayer(controller: controller),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(Texture), findsNothing);
        controller.value = VlcPlayerValue(videoSize: source);
        await tester.pump();
        final viewport = tester.getRect(find.byType(VlcPlayer));
        final texture = tester.getRect(find.byType(Texture));
        final expected = source.width > source.height
            ? const Size(640, 320)
            : const Size(240, 480);
        expect(texture.size, expected);
        expect(texture.center, viewport.center);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        controller.dispose();
      }, variant: TargetPlatformVariant({platform}));
    }
  }
}
