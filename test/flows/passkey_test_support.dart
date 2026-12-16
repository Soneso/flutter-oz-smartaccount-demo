/// Test helpers for flows that name the passkey which failed to sign.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/passkey_confirmation.dart';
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

/// The credential ID of [passkey].
String passkeyId(OZExternalSigner passkey) =>
    OZSmartAccountBuilders.getCredentialIdStringFromSigner(passkey)!;

/// A record of [passkey] that approves wallet [contractId] on this device.
OZStoredCredential approvedRecord(
  OZExternalSigner passkey,
  String contractId, {
  int? contextRuleId = 1,
}) => OZStoredCredential(
  credentialId: passkeyId(passkey),
  publicKey: OZSmartAccountBuilders.getPublicKeyFromSigner(passkey)!,
  contractId: contractId,
  deploymentStatus: OZCredentialDeploymentStatus.deployed,
  contextRuleId: contextRuleId,
  birthWasmHash: 'ab' * 32,
);

/// In-memory [PasskeyRecordsType] that records every call.
final class FakePasskeyRecords implements PasskeyRecordsType {
  /// The deployer account ID the fake reports.
  static const String deployer =
      'GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5';

  @override
  String webauthnVerifierAddress =
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY';

  @override
  String get networkPassphrase => Network.TESTNET.networkPassphrase;

  /// Stored records keyed by credential ID.
  final Map<String, OZStoredCredential> records =
      <String, OZStoredCredential>{};

  /// Errors [getCredential] throws, keyed by credential ID.
  final Map<String, Object> getErrors = <String, Object>{};

  /// Errors [deleteCredential] throws, keyed by credential ID.
  final Map<String, Object> deleteErrors = <String, Object>{};

  /// Error [confirmPasskeySigner] throws when set.
  Object? confirmError;

  /// When set, [confirmPasskeySigner] waits for it before answering.
  Completer<void>? confirmGate;

  /// Context rule ID of the record [confirmPasskeySigner] saves.
  int confirmedRuleId = 2;

  /// The connected wallet the record [confirmPasskeySigner] saves approves.
  String connectedWallet =
      'CAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQTCQKRMFYYDENBWHA5DYPSBFLM';

  /// When set, a failing [deleteCredential] passes it the sync failure
  /// event the SDK's check emits to the kit's listeners before it throws.
  void Function(OZSmartAccountEvent event)? emitEvent;

  final List<String> getCalls = <String>[];
  final List<String> confirmCalls = <String>[];
  final List<String> deleteCalls = <String>[];

  /// The wallet address [passkey] creates with [deployer] on testnet.
  static String walletCreatedBy(OZExternalSigner passkey) =>
      SmartAccountUtils.deriveContractAddress(
        credentialId: OZSmartAccountBuilders.getCredentialIdFromSigner(
          passkey,
        )!,
        deployerPublicKey: deployer,
        networkPassphrase: Network.TESTNET.networkPassphrase,
      );

  @override
  Future<String> deployerAccountId() async => deployer;

  @override
  Future<OZStoredCredential?> getCredential(String credentialId) async {
    getCalls.add(credentialId);
    final e = getErrors[credentialId];
    if (e != null) throw e;
    return records[credentialId];
  }

  @override
  Future<OZStoredCredential> confirmPasskeySigner(String credentialId) async {
    confirmCalls.add(credentialId);
    await confirmGate?.future;
    final e = confirmError;
    if (e != null) throw e;
    final record = OZStoredCredential(
      credentialId: credentialId,
      publicKey: Uint8List(65)..[0] = 0x04,
      contractId: connectedWallet,
      deploymentStatus: OZCredentialDeploymentStatus.deployed,
      contextRuleId: confirmedRuleId,
      birthWasmHash: 'ab' * 32,
    );
    records[credentialId] = record;
    return record;
  }

  @override
  Future<void> deleteCredential(String credentialId) async {
    deleteCalls.add(credentialId);
    final e = deleteErrors[credentialId];
    if (e != null) {
      if (e is Exception) {
        emitEvent?.call(
          OZSmartAccountEventCredentialSyncFailed(
            credentialId: credentialId,
            error: e,
          ),
        );
      }
      throw e;
    }
    records.remove(credentialId);
  }
}
