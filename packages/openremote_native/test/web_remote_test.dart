// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:openremote_native/src/web_remote.dart';

void main() {
  test('browser caps native resolution without changing session options', () {
    final message = webJoinMessage({
      'profile': 'high',
      'mode': 'view',
      'target': 'desktop',
      'relayOnly': true,
      'allowNativeVideo': true,
    });
    expect(message, {
      'kind': 'join',
      'profile': 'uhd',
      'mode': 'view',
      'target': 'desktop',
      'relayOnly': true,
    });
  });

  test('browser preserves explicit lower resolutions and UHD', () {
    for (final profile in ['low', 'smooth', 'balanced', 'uhd']) {
      expect(webJoinMessage({'profile': profile})['profile'], profile);
    }
  });
}
