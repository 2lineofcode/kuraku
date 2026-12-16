import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kuraku/app/modules/widgets/widget_base_layout.dart';

void main() {
  testWidgets('macOS title bar sends double-clicks before and after window expansion', (tester) async {
    const channel = MethodChannel('kuraku/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(tester.view.resetPhysicalSize);
    var actionTaps = 0;
    await tester.pumpWidget(MaterialApp(home: MyLayout(
      appBarTitle: const Text('Settings'),
      isShowAppBarLeading: false,
      appBarAction: IconButton(icon: const Icon(Icons.search), onPressed: () => actionTaps++),
      sideMenuContent: const SizedBox.shrink(),
      bodyContent: const SizedBox.shrink(),
      footerContent: const SizedBox.shrink(),
    )));

    Future<void> doubleClick(Offset position) async {
      await tester.tapAt(position);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(position);
      await tester.pumpAndSettle();
    }

    await doubleClick(tester.getCenter(find.byType(AppBar)));
    expect(calls, ['titleBarDoubleClick']);

    tester.view.physicalSize *= 1.5;
    await tester.pumpAndSettle();
    await doubleClick(tester.getCenter(find.byType(AppBar)));
    expect(calls, ['titleBarDoubleClick', 'titleBarDoubleClick']);

    await doubleClick(tester.getCenter(find.byIcon(Icons.search)));
    expect(actionTaps, 2);
    expect(calls, hasLength(2));
  }, skip: !Platform.isMacOS);
}
