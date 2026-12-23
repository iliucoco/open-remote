// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

@TestOn('browser')
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/mock.dart';
import 'package:openremote_app/pages/remote_screen.dart';
import 'package:openremote_app/session_window.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('browser context menu', () {
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            SystemChannels.contextMenu,
            (_) async => null,
          );
    });

    const picture = Center(
      child: WebRemoteControlRegion(child: SizedBox(width: 320, height: 180)),
    );

    testWidgets('secondary clicks reach the picture without a browser menu', (
      tester,
    ) async {
      final buttons = <int>[];
      await tester.pumpWidget(
        Listener(
          onPointerDown: (event) => buttons.add(event.buttons),
          onPointerUp: (event) => buttons.add(event.buttons),
          child: picture,
        ),
      );
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      final center = tester.getCenter(find.byType(WebRemoteControlRegion));
      await mouse.addPointer(location: Offset.zero);
      expect(BrowserContextMenu.enabled, isTrue);
      await mouse.moveTo(center);
      await tester.pump();
      expect(BrowserContextMenu.enabled, isFalse);
      await mouse.down(center);
      await mouse.up();
      expect(buttons, [kSecondaryButton, 0]);
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(BrowserContextMenu.enabled, isTrue);

      await mouse.moveTo(center);
      await tester.pump();
      expect(BrowserContextMenu.enabled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(BrowserContextMenu.enabled, isTrue);
      await mouse.removePointer();
    });

    testWidgets('leaving a picture preserves an already disabled menu', (
      tester,
    ) async {
      await BrowserContextMenu.disableContextMenu();
      addTearDown(BrowserContextMenu.enableContextMenu);
      await tester.pumpWidget(picture);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: tester.getCenter(find.byType(WebRemoteControlRegion)),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(BrowserContextMenu.enabled, isFalse);
      await mouse.removePointer();
    });
  });

  test(
    'browser can target a signed-in account desktop without hosting',
    () async {
      final state = AppState(appearance: ORAppearance());
      addTearDown(state.dispose);
      final client = state.client
        ..setServer(Uri.base.origin)
        ..device = LocalDevice(id: 'a' * 32, name: 'Browser', platform: 'web');
      final device = MockDevice.fromRemote(
        RemoteDevice(
          id: 'b' * 32,
          name: 'Desktop',
          platform: 'macos',
          online: true,
          busy: false,
          accepts: true,
        ),
      );

      expect(ORRemote.supported, isFalse);
      expect(state.supportsLan, isFalse);
      expect(ORRemote.viewerSupported, isTrue);
      expect((await ORRemote.available()).helper, isTrue);
      expect(remoteTargetFor(state, device), isNull);
      expect(
        client.restoreSession(
          StoredSession(
            server: client.server.toString(),
            user: 'viewer@example.com',
            token: 'e' * 64,
            expires: DateTime.now().millisecondsSinceEpoch ~/ 1000 + 60,
          ),
        ),
        isTrue,
      );
      final target = remoteTargetFor(state, device)!;
      expect(target.target, device.id);
      expect(target.mode, 'control');
      expect(target.source, client.device!.id);
      expect(target.unlockOwner, isNull);
      expect(remoteTargetFor(state, device, view: true)!.mode, 'view');
    },
  );

  test(
    'cancelling a pending viewer closes its stream without joining',
    () async {
      final viewer = await ORRemoteViewer.start(
        server: Uri.base.origin,
        token: 'e' * 64,
        source: 'a' * 32,
        target: 'b' * 32,
      );
      await viewer.stop();
      expect((await viewer.events.single)['kind'], 'ended');
    },
  );

  test('browser refuses a different origin and terminates once', () async {
    final viewer = await ORRemoteViewer.start(
      server: 'https://other.invalid',
      token: 'e' * 64,
      source: 'a' * 32,
      target: 'b' * 32,
    );
    final events = await viewer.events.toList();
    expect(events.map((e) => e['kind']), ['error', 'ended']);
    expect(events.first['error'], contains('从远控服务器的网页'));
    await viewer.stop();
  });
}
