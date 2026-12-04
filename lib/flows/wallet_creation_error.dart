/// Typed error hierarchy for [WalletCreationFlow.createWallet].
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show WebAuthnCancelled;

/// Errors thrown by [WalletCreationFlow.createWallet].
///
/// Each variant carries an [actionableMessage] suitable for displaying in an
/// error banner or the activity log. Cases are ordered from most-recoverable
/// (user action needed) to least-recoverable (SDK/network failure).
sealed class WalletCreationError implements Exception {
  const WalletCreationError._();

  // ---- Variants ----

  /// The username field failed local validation before any SDK call.
  ///
  /// Trigger: username is empty or whitespace-only.
  /// Recovery: user corrects the input and retries.
  const factory WalletCreationError.invalidUsername(String reason) =
      _InvalidUsernameError;

  /// The user dismissed the passkey ceremony sheet before completing it.
  ///
  /// Trigger: [WebAuthnCancelled] thrown by the platform authenticator.
  /// Recovery: show a neutral "cancelled" message; re-enable Create button.
  const factory WalletCreationError.userCanceled() = _UserCanceledError;

  /// The demo-layer credential public key format check failed.
  ///
  /// Trigger: the public key returned by the SDK is not a valid 65-byte
  /// uncompressed secp256r1 key with the required 0x04 prefix. This indicates
  /// malformed attestation data or an unexpected key format from the passkey
  /// ceremony. The platform authenticator and the SDK independently enforce
  /// origin/type/crossOrigin and COSE key validity before this check runs.
  ///
  /// Recovery: surfaced as an error banner; user may retry when unconfirmed.
  const factory WalletCreationError.webAuthnKeyFormatInvalid(String reason) =
      _WebAuthnKeyFormatInvalidError;

  /// The SDK `createWallet` call threw an error unrelated to user cancellation
  /// or credential format. Also thrown by the reentrancy guard.
  ///
  /// Trigger: network error, RPC failure, storage failure, deploy failure, or
  /// a concurrent `createWallet` call while creation is already in flight.
  /// Recovery: show [actionableMessage] in error banner; user may retry.
  const factory WalletCreationError.creationFailed(String reason) =
      _CreationFailedError;

  // ---- Common interface ----

  /// Short, actionable message suitable for display in an error banner or log.
  String get actionableMessage;

  /// True when this error represents a user-initiated cancellation.
  ///
  /// Screens use this to show a neutral "cancelled" banner rather than an error
  /// banner. All other [WalletCreationError] variants show an error banner.
  bool get isUserCanceled => false;

  /// True when this error is a local input validation failure.
  ///
  /// Screens may use this to focus the offending field or show an inline hint.
  bool get isInvalidUsername => false;

  /// The bare reason string, without any error-category prefix.
  ///
  /// For [invalidUsername], this is the raw validation message (e.g. "Username
  /// must not be empty."). For all other variants it equals [actionableMessage].
  String get reason => actionableMessage;
}

final class _InvalidUsernameError extends WalletCreationError {
  const _InvalidUsernameError(this._rawReason) : super._();
  final String _rawReason;

  @override
  bool get isInvalidUsername => true;

  @override
  String get reason => _rawReason;

  @override
  String get actionableMessage => 'Invalid username: $_rawReason';

  @override
  String toString() => 'WalletCreationError.invalidUsername($_rawReason)';
}

final class _UserCanceledError extends WalletCreationError {
  const _UserCanceledError() : super._();

  @override
  bool get isUserCanceled => true;

  @override
  String get actionableMessage => 'Wallet creation was cancelled.';

  @override
  String toString() => 'WalletCreationError.userCanceled';
}

final class _WebAuthnKeyFormatInvalidError extends WalletCreationError {
  const _WebAuthnKeyFormatInvalidError(this._reason) : super._();
  final String _reason;

  @override
  String get reason => _reason;

  @override
  String get actionableMessage => 'Passkey key format invalid: $_reason';

  @override
  String toString() => 'WalletCreationError.webAuthnKeyFormatInvalid($_reason)';
}

final class _CreationFailedError extends WalletCreationError {
  const _CreationFailedError(this._reason) : super._();
  final String _reason;

  @override
  String get reason => _reason;

  @override
  String get actionableMessage => _reason;

  @override
  String toString() => 'WalletCreationError.creationFailed($_reason)';
}
