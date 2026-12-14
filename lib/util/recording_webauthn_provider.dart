/// WebAuthn provider decorator that records which passkey a failed
/// authentication asked for.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'format_utils.dart' show truncateCredentialId;

/// Delegates to another [WebAuthnProvider] and remembers the credential id
/// of the last failed authentication, so a failed multi-signer operation
/// can name the passkey that did not sign.
final class RecordingWebAuthnProvider extends WebAuthnProvider {
  /// Wraps [inner].
  RecordingWebAuthnProvider(this._inner);

  final WebAuthnProvider _inner;
  Uint8List? _failedCredentialId;

  /// Returns the credential id of the last authentication when it failed
  /// with a WebAuthn failure other than a cancellation and named exactly one
  /// credential, then forgets it. Returns null after a success, a
  /// cancellation, a registration, or an earlier call.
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
    } on WebAuthnException catch (e) {
      // A cancellation is the user's choice, not a passkey that failed to
      // sign, so it leaves nothing to name.
      if (e is! WebAuthnCancelled &&
          allowCredentials != null &&
          allowCredentials.length == 1) {
        _failedCredentialId = allowCredentials.single.id;
      }
      rethrow;
    }
  }
}

/// Returns a message that names the passkey whose authentication failed for
/// [error], or null when [error] is not a WebAuthn failure, [provider] does
/// not record failures, or it recorded none.
///
/// Reading the recorded failure clears it, so each failure is named once.
String? describePasskeyFailure(Object error, WebAuthnProvider? provider) {
  if (error is! WebAuthnException) return null;
  if (provider is! RecordingWebAuthnProvider) return null;
  final credentialId = provider.takeFailedCredentialId();
  if (credentialId == null) return null;
  final label = truncateCredentialId(
    base64Url.encode(credentialId).replaceAll('=', ''),
  );
  return 'Passkey $label did not sign: ${error.message}';
}
