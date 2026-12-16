import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuraku/app/core/mac_video_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Finder files queued at launch and while running are delivered once', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final files = MacVideoFiles();
    addTearDown(() {
      MacVideoFiles.channel.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(MacVideoFiles.channel, null);
      files.dispose();
    });
    messenger.setMockMethodCallHandler(MacVideoFiles.channel, (call) async {
      expect(call.method, 'listen');
      return ['/tmp/start here.MP4', '/tmp/ignore.txt', '/tmp/start here.MP4'];
    });

    await files.connect();
    expect(files.hasPending, isTrue);
    expect(files.takePending(), ['/tmp/start here.MP4']);
    expect(files.hasPending, isFalse);

    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(MacVideoFiles.channel.name,
      codec.encodeMethodCall(const MethodCall('open', ['/tmp/a.mkv', '/tmp/b.mov'])), null);
    expect(files.takePending(), ['/tmp/a.mkv', '/tmp/b.mov']);
    expect(files.takePending(), isEmpty);
  });
}
