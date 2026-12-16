/// Confirmation of added passkeys on this device.
///
/// A passkey connects to a wallet only when it created the wallet or when
/// this device holds a record that approves it for the wallet. A passkey
/// added to a context rule gets no such record. [PasskeyConfirmation]
/// decides which passkey signers this device can confirm, runs the SDK's
/// confirmation, and deletes the records of passkeys a removal took away.
/// The Account Signers screen and the context-rule flows share it.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart' show redactId;

// ---------------------------------------------------------------------------
// PasskeyRecordsType
// ---------------------------------------------------------------------------

/// The kit operations [PasskeyConfirmation] needs: record lookup,
/// confirmation, deletion, and the values that derive the address of the
/// wallet a passkey creates.
abstract interface class PasskeyRecordsType {
  /// The configured WebAuthn verifier C-address.
  String get webauthnVerifierAddress;

  /// The network passphrase of the kit.
  String get networkPassphrase;

  /// The account ID of the deployer the kit derives wallet addresses with.
  Future<String> deployerAccountId();

  /// Returns the stored record of [credentialId], or null when none exists.
  Future<OZStoredCredential?> getCredential(String credentialId);

  /// Confirms [credentialId] on this device for the connected wallet and
  /// returns the saved record.
  Future<OZStoredCredential> confirmPasskeySigner(String credentialId);

  /// Deletes the record of [credentialId] when its passkey no longer
  /// controls its wallet; throws otherwise.
  Future<void> deleteCredential(String credentialId);
}

/// Production [PasskeyRecordsType] backed by a live [OZSmartAccountKit].
final class PasskeyRecordsAdapter implements PasskeyRecordsType {
  /// Constructs the adapter from a live kit.
  const PasskeyRecordsAdapter(this._kit);

  final OZSmartAccountKit _kit;

  @override
  String get webauthnVerifierAddress => _kit.config.webauthnVerifierAddress;

  @override
  String get networkPassphrase => _kit.config.networkPassphrase;

  @override
  Future<String> deployerAccountId() async =>
      (await _kit.getDeployer()).accountId;

  @override
  Future<OZStoredCredential?> getCredential(String credentialId) =>
      _kit.credentialManager.getCredential(credentialId);

  @override
  Future<OZStoredCredential> confirmPasskeySigner(String credentialId) =>
      _kit.signerManager.confirmPasskeySigner(credentialId: credentialId);

  @override
  Future<void> deleteCredential(String credentialId) =>
      _kit.credentialManager.deleteCredential(credentialId: credentialId);
}

// ---------------------------------------------------------------------------
// PasskeyConfirmation
// ---------------------------------------------------------------------------

/// Decides which passkey signers this device can confirm, confirms them, and
/// cleans up the records of removed passkeys.
final class PasskeyConfirmation {
  /// Constructs the helper.
  PasskeyConfirmation({
    required PasskeyRecordsType records,
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
  }) : _records = records,
       _demoState = demoState,
       _activityLog = activityLog;

  final PasskeyRecordsType _records;
  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;

  bool _isConfirming = false;

  /// Returns the credential ID of [signer] when it is a passkey signer: an
  /// External signer of the configured WebAuthn verifier. Null otherwise.
  String? passkeyCredentialId(OZSmartAccountSigner signer) {
    if (signer is! OZExternalSigner) return null;
    if (signer.verifierAddress != _records.webauthnVerifierAddress) {
      return null;
    }
    return OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer);
  }

  /// Returns the credential ID of [signer] when this device can confirm it
  /// for the connected wallet, null otherwise.
  ///
  /// That holds for a passkey signer while a passkey is connected, when the
  /// signer is not the connected passkey, did not create the connected
  /// wallet, and has no record that approves the connected wallet. A failed
  /// record or deployer read is logged and yields null.
  Future<String?> confirmableCredentialId(OZSmartAccountSigner signer) async {
    final state = _demoState.currentState;
    final contractId = state.contractId;
    final connectedCredentialId = state.credentialId;
    if (!state.isConnected ||
        contractId == null ||
        connectedCredentialId == null) {
      return null;
    }
    final credentialId = passkeyCredentialId(signer);
    if (credentialId == null || credentialId == connectedCredentialId) {
      return null;
    }
    try {
      final record = await _records.getCredential(credentialId);
      if (record != null && _approves(record, contractId)) return null;
      final created = SmartAccountUtils.deriveContractAddress(
        credentialId: OZSmartAccountBuilders.getCredentialIdFromSigner(signer)!,
        deployerPublicKey: await _records.deployerAccountId(),
        networkPassphrase: _records.networkPassphrase,
      );
      if (created == contractId) return null;
    } on WebAuthnCancelled {
      rethrow;
    } catch (e) {
      _activityLog.info(
        'Could not check passkey ${redactId(credentialId)} on this device: '
        '${classifyError(e).message}',
      );
      return null;
    }
    return credentialId;
  }

  /// Confirms [credentialId] on this device for the connected wallet.
  ///
  /// The SDK prompts the passkey once and sends no transaction. Logs the
  /// result or the error and returns null on success, otherwise the
  /// message for display.
  Future<String?> confirm(String credentialId) async {
    if (_isConfirming) {
      _activityLog.error('A passkey confirmation is already in progress');
      return 'A passkey confirmation is already in progress. Please wait.';
    }
    _isConfirming = true;
    final safeId = redactId(credentialId);
    try {
      _activityLog.info('Confirming passkey $safeId on this device...');
      final record = await _records.confirmPasskeySigner(credentialId);
      _activityLog.success(
        'Passkey $safeId can now connect on this device '
        '(context rule #${record.contextRuleId}).',
      );
      return null;
    } catch (e) {
      return classifyActionError(
        e,
        _activityLog,
        prefix: 'Passkey confirmation failed',
        noun: 'A passkey confirmation',
      );
    } finally {
      _isConfirming = false;
    }
  }

  /// Deletes the records of the passkeys among [removedSigners] that hold a
  /// record for the connected wallet, and returns the signers whose record
  /// was deleted.
  ///
  /// The SDK deletes a record only when its passkey no longer controls the
  /// wallet. When the lookup or the deletion throws, the record stays and
  /// the SDK's message goes to the activity log as info; a cancellation
  /// propagates and ends the cleanup. While a deletion runs its credential
  /// ID is in [DemoStateNotifier.recordCleanupCredentialIds], so the kit's
  /// sync failure event for it is logged as info.
  Future<List<OZSmartAccountSigner>> deleteRecordsOfRemoved(
    Iterable<OZSmartAccountSigner> removedSigners,
  ) async {
    final contractId = _demoState.currentState.contractId;
    final deleted = <OZSmartAccountSigner>[];
    if (contractId == null) return deleted;
    for (final signer in removedSigners) {
      final credentialId = passkeyCredentialId(signer);
      if (credentialId == null) continue;
      final safeId = redactId(credentialId);
      try {
        final record = await _records.getCredential(credentialId);
        if (record == null || record.contractId != contractId) continue;
        final cleanups = _demoState.recordCleanupCredentialIds
          ..add(credentialId);
        try {
          await _records.deleteCredential(credentialId);
        } finally {
          cleanups.remove(credentialId);
        }
        _activityLog.info('Deleted the record of passkey $safeId.');
        deleted.add(signer);
      } on WebAuthnCancelled {
        rethrow;
      } catch (e) {
        final message = e is SmartAccountException
            ? e.message
            : classifyError(e).message;
        _activityLog.info('Kept the record of passkey $safeId: $message');
      }
    }
    return deleted;
  }

  /// Whether [record] approves wallet [contractId] on this device.
  static bool _approves(OZStoredCredential record, String contractId) =>
      record.deploymentStatus == OZCredentialDeploymentStatus.deployed &&
      record.birthWasmHash != null &&
      record.contractId == contractId;
}
