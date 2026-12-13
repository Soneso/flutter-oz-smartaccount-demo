/// WebAuthn provider decorator that records which passkey a failed
/// authentication asked for.
library;

import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Delegates to another [WebAuthnProvider] and remembers the credential id
/// of the last failed authentication, so a failed multi-signer operation
/// can name the passkey that did not sign.
final class RecordingWebAuthnProvider extends WebAuthnProvider {
  /// Wraps [inner].
  RecordingWebAuthnProvider(this._inner);

  final WebAuthnProvider _inner;
  Uint8List? _failedCredentialId;

  /// Returns the credential id of the last authentication when it failed
  /// and named exactly one credential, then forgets it. Returns null after
  /// a success, a registration, or an earlier call.
  Uint8List? takeFailedCredentialId() {
    final id = _failedCredentialId;
    _failedCredentialId = null;
    return id;
  }

  @override
  Future<WebAuthnRegistrationResult> register({
    required Uint8List challenge,
    required Uint8List userId,
    required String userName,
  }) {
    _failedCredentialId = null;
    return _inner.register(
      challenge: challenge,
      userId: userId,
      userName: userName,
    );
  }

  @override
  Future<WebAuthnAuthenticationResult> authenticate({
    required Uint8List challenge,
    List<WebAuthnAllowCredential>? allowCredentials,
  }) async {
    _failedCredentialId = null;
    try {
      return await _inner.authenticate(
        challenge: challenge,
        allowCredentials: allowCredentials,
      );
    } catch (_) {
      if (allowCredentials != null && allowCredentials.length == 1) {
        _failedCredentialId = allowCredentials.single.id;
      }
      rethrow;
    }
  }
}
