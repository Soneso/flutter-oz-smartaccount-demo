/// Tests for [SharedPreferencesSavedWalletStore] on a mocked platform channel.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_account_demo/state/saved_wallet_store.dart';
import 'package:smart_account_demo/util/error_utils.dart';

const _channel = MethodChannel('plugins.flutter.io/shared_preferences');

/// Gives the next read a platform that holds the list [saved] and answers
/// writes and removals with [accepts].
void _mockPlatform({List<String>? saved, bool accepts = true}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method != 'getAll') return accepts;
    return <String, Object>{'flutter.saved_wallet': ?saved};
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  SharedPreferences.resetStatic();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const store = SharedPreferencesSavedWalletStore();
  const wallet = (credentialId: 'cred', contractId: 'CCONTRACT');

  test('a write or removal the platform refuses throws a DemoError', () async {
    _mockPlatform(accepts: false);

    await expectLater(store.write(wallet), throwsA(isA<DemoError>()));
    await expectLater(store.remove(), throwsA(isA<DemoError>()));
  });

  test('reads what was written, and nothing after the removal', () async {
    _mockPlatform();

    expect(await store.read(), isNull);
    await store.write(wallet);
    expect(await store.read(), wallet);
    await store.remove();
    expect(await store.read(), isNull);
  });

  test('reads only a list of two non-empty values', () async {
    _mockPlatform(saved: ['cred', 'CCONTRACT']);
    expect(await store.read(), wallet);

    for (final values in [
      <String>[],
      ['cred'],
      ['cred', ''],
      ['', 'CCONTRACT'],
      ['cred', 'CCONTRACT', 'more'],
    ]) {
      _mockPlatform(saved: values);
      expect(await store.read(), isNull, reason: '$values');
    }
  });
}
