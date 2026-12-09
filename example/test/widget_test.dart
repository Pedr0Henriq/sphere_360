import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360_example/main.dart';

void main() {
  testWidgets('Galeria abre o fluxo de captura em vídeo', (tester) async {
    const channel = MethodChannel('sphere_360');
    final messenger = TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'requestCameraPermission');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const Sphere360Demo());
    await tester.pump();

    expect(find.text('Sua galeria panorâmica'), findsOneWidget);
    final capture = find.text('Nova panorâmica');
    expect(capture, findsOneWidget);
    await tester.tap(capture);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Captura em vídeo'), findsOneWidget);
  });
}
