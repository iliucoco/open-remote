// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_app/mock.dart';
import 'package:openremote_app/session_window.dart';
import 'package:openremote_app/state.dart';
import 'package:openremote_client/openremote_client.dart';
import 'package:openremote_native/openremote_native.dart';
import 'package:openremote_ui/openremote_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
