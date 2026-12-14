/// Test helpers for flows that name the passkey which failed to sign.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/util/format_utils.dart'
    show truncateCredentialId;
import 'package:smart_account_demo/util/recording_webauthn_provider.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// A WebAuthn passkey signer whose credential id is 20 bytes from [seed].
OZExternalSigner testPasskey({int seed = 0x30}) => OZExternalSigner.webAuthn(
  verifierAddress: 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  publicKey: Uint8List.fromList([
    0x04,
    for (var i = 1; i < 65; i++) (seed + i) & 0xFF,
  ]),
  credentialId: Uint8List.fromList([for (var i = 0; i < 20; i++) seed + i]),
);

/// The label the demo shows for [passkey].
String passkeyLabel(OZExternalSigner passkey) => truncateCredentialId(
  OZSmartAccountBuilders.getCredentialIdStringFromSigner(passkey)!,
);

/// Returns a [RecordingWebAuthnProvider] whose last authentication, for
/// [passkey], failed.
Future<RecordingWebAuthnProvider> recorderAfterFailedAuthentication(
  OZExternalSigner passkey,
) => _recorderAfter(
  passkey,
  const WebAuthnAuthenticationFailed('Authenticator not available'),
);

/// Returns a [RecordingWebAuthnProvider] whose last authentication, for
/// [passkey], was cancelled by the user.
Future<RecordingWebAuthnProvider> recorderAfterCancelledAuthentication(
  OZExternalSigner passkey,
) => _recorderAfter(passkey, const WebAuthnCancelled());

Future<RecordingWebAuthnProvider> _recorderAfter(
  OZExternalSigner passkey,
  WebAuthnException failure,
) async {
  final recorder = RecordingWebAuthnProvider(_FailingWebAuthnProvider(failure));
  await expectLater(
    recorder.authenticate(
      challenge: Uint8List(32),
      allowCredentials: [
        WebAuthnAllowCredential(
          id: OZSmartAccountBuilders.getCredentialIdFromSigner(passkey)!,
        ),
      ],
    ),
    throwsA(same(failure)),
  );
  return recorder;
}

/// [WebAuthnProvider] whose every ceremony ends with [failure].
final class _FailingWebAuthnProvider extends WebAuthnProvider {
  _FailingWebAuthnProvider(this.failure);

  final WebAuthnException failure;

  @override
  Future<WebAuthnRegistrationResult> register({
    required Uint8List challenge,
    required Uint8List userId,
    required String userName,
  }) async => throw failure;

  @override
  Future<WebAuthnAuthenticationResult> authenticate({
    required Uint8List challenge,
    List<WebAuthnAllowCredential>? allowCredentials,
  }) async => throw failure;
}
