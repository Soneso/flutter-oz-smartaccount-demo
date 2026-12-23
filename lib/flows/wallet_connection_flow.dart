/// Business logic for connecting to an existing smart account wallet.
///
/// [WalletConnectionFlow] is the single entry point for all wallet connection
/// strategies. The [WalletConnectionScreen] delegates every SDK interaction
/// here; screens must not call into the SDK directly.
///
/// Connection strategies:
/// - [connectWithPasskey]: session restore with WebAuthn fallback.
/// - [openWalletByAddress]: connect a contract address without a passkey.
/// - [finalizeAmbiguous]: resolve picker selection after Ambiguous result.
/// - [connectSavedWallet]: connect the wallet the app saved.
/// - [retryPendingDeploy]: deploy a pending credential and provision tokens.
/// - [deletePendingCredential] — remove a pending credential from storage.
/// - [loadPendingCredentials] — list pending (undeployed) credentials.
///
/// Screens-never-call-SDK rule:
/// This file and its callers must not reference kit manager accessors directly.
/// Only flows call into the SDK; screens call only flow methods.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../config/demo_config.dart' as config;
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import 'connection_lifecycle.dart';
import 'main_screen_flow.dart';

export 'connection_lifecycle.dart' show DeployAndProvisionResult;

// ---------------------------------------------------------------------------
// ConnectionResult
// ---------------------------------------------------------------------------

/// Outcome of a [WalletConnectionFlow] connect call.
sealed class ConnectionResult {
  const ConnectionResult();
}

/// The connection resolved to a single deployed, accepted contract.
final class ConnectionResultConnected extends ConnectionResult {
  /// Constructs a connected result.
  const ConnectionResultConnected({
    required this.credentialId,
    required this.contractId,
    required this.restoredFromSession,
  });

  /// Base64URL-encoded WebAuthn credential ID.
  final String credentialId;

  /// Smart account contract address (C-address).
  final String contractId;

  /// Whether the connection was restored from a saved session.
  final bool restoredFromSession;
}

/// The passkey reaches more than one contract; user must pick one.
final class ConnectionResultAmbiguous extends ConnectionResult {
  /// Constructs an ambiguous result with a list of candidate contract addresses.
  const ConnectionResultAmbiguous({
    required this.credentialId,
    required this.candidates,
  });

  /// Base64URL-encoded WebAuthn credential ID.
  final String credentialId;

  /// Candidate contract addresses (C-addresses) the passkey reaches.
  final List<String> candidates;
}

/// A wallet opened by its contract address, without a passkey.
final class AddressConnectionResult {
  /// Constructs a result for [contractId].
  const AddressConnectionResult({required this.contractId});

  /// Smart account contract address (C-address).
  final String contractId;
}

// ---------------------------------------------------------------------------
// WalletConnectionSection
// ---------------------------------------------------------------------------

/// Identifies which connection section is in-flight in the screen.
enum ConnectionSection {
  /// Connect with Passkey.
  passkey,

  /// Open Wallet by Address.
  address,

  /// Pending deployment action.
  pending,
}

// ---------------------------------------------------------------------------
// CredentialOperationsType
// ---------------------------------------------------------------------------

/// Abstraction over credential manager operations.
///
/// Separates testable credential operations from [WalletConnectionFlow] so
/// tests can inject mocks without a live kit.
abstract interface class CredentialOperationsType {
  /// Returns all credentials that are still pending on-chain deployment.
  Future<List<OZStoredCredential>> getPendingCredentials();

  /// Permanently deletes [credentialId] from local storage.
  Future<void> deleteCredential({required String credentialId});
}

// ---------------------------------------------------------------------------
// CredentialOperationsAdapter
// ---------------------------------------------------------------------------

/// Production adapter that forwards [CredentialOperationsType] calls to the
/// underlying [OZCredentialManager].
final class CredentialOperationsAdapter implements CredentialOperationsType {
  /// Constructs an adapter from a live kit.
  const CredentialOperationsAdapter(this._kit);

  final OZSmartAccountKit _kit;

  @override
  Future<List<OZStoredCredential>> getPendingCredentials() =>
      _kit.credentialManager.getPendingCredentials();

  @override
  Future<void> deleteCredential({required String credentialId}) =>
      _kit.credentialManager.deleteCredential(credentialId: credentialId);
}

// ---------------------------------------------------------------------------
// WalletConnectionOperationsType
// ---------------------------------------------------------------------------

/// Abstraction over wallet operations used by [WalletConnectionFlow].
///
/// Exposes only the subset of [OZWalletOperations] that the flow requires.
/// Tests inject a mock; production code uses [WalletConnectionOperationsAdapter].
abstract interface class WalletConnectionOperationsType {
  /// Connects to a wallet using the supplied options.
  Future<OZConnectWalletResult?> connectWallet({
    required OZConnectWalletOptions options,
  });

  /// Connects [contractId] without a passkey credential.
  Future<OZConnectToContractResult> connectToContract(String contractId);

  /// Deploys a pending credential (retry or deferred deploy).
  Future<OZDeployPendingResult> deployPendingCredential({
    required String credentialId,
    bool autoFund = false,
    String? nativeTokenContract,
  });
}

// ---------------------------------------------------------------------------
// WalletConnectionOperationsAdapter
// ---------------------------------------------------------------------------

/// Production adapter that forwards [WalletConnectionOperationsType] calls to
/// the underlying [OZWalletOperations].
final class WalletConnectionOperationsAdapter
    implements WalletConnectionOperationsType {
  /// Constructs an adapter wrapping [inner].
  const WalletConnectionOperationsAdapter(this._inner);

  final OZWalletOperations _inner;

  @override
  Future<OZConnectWalletResult?> connectWallet({
    required OZConnectWalletOptions options,
  }) => _inner.connectWallet(options: options);

  @override
  Future<OZConnectToContractResult> connectToContract(String contractId) =>
      _inner.connectToContract(contractId);

  @override
  Future<OZDeployPendingResult> deployPendingCredential({
    required String credentialId,
    bool autoFund = false,
    String? nativeTokenContract,
  }) => _inner.deployPendingCredential(
    credentialId: credentialId,
    autoFund: autoFund,
    nativeTokenContract: nativeTokenContract,
  );
}

// ---------------------------------------------------------------------------
// WalletConnectionFlow
// ---------------------------------------------------------------------------

/// Business logic for the wallet connection screen and the main screen's
/// connect of the saved wallet.
///
/// Construct with the Riverpod notifiers and required SDK adapters. This makes
/// the flow fully unit-testable without requiring a widget environment.
final class WalletConnectionFlow {
  /// Constructs a flow with injected dependencies.
  WalletConnectionFlow({
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
    required WalletConnectionOperationsType walletOperations,
    required CredentialOperationsType credentialOperations,
    MainScreenFlow? mainScreenFlow,
    KitConnectionReader? readConnection,
  }) : _demoState = demoState,
       _activityLog = activityLog,
       _walletOperations = walletOperations,
       _credentialOperations = credentialOperations,
       _mainScreenFlow = mainScreenFlow,
       _readConnection = readConnection ?? demoState.readKitConnection;

  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;
  final WalletConnectionOperationsType _walletOperations;
  final CredentialOperationsType _credentialOperations;
  final MainScreenFlow? _mainScreenFlow;
  final KitConnectionReader _readConnection;

  // -------------------------------------------------------------------------
  // Public: connectWithPasskey
  // -------------------------------------------------------------------------

  /// Connects using a saved session or triggers WebAuthn if none exists.
  ///
  /// Acquires the shared connection lock and calls
  /// `connectWallet(prompt: true)`, reconciling [DemoStateNotifier] with the
  /// kit's live connection in `finally` on every outcome (including null,
  /// ambiguity, refusal, or cancellation).
  Future<ConnectionResult?> connectWithPasskey() {
    return _demoState.runConnectionFlow(() async {
      _activityLog.info('Connecting with a passkey...');
      try {
        final sdkResult = await reconcileConnection(
          demoState: _demoState,
          readConnection: _readConnection,
          block: () => _walletOperations.connectWallet(
            options: const OZConnectWalletOptions(prompt: true),
          ),
        );
        if (sdkResult == null) {
          _activityLog.info('No wallet found for this passkey.');
          return null;
        }
        return await _handleConnectResult(sdkResult);
      } on WebAuthnCancelled {
        _activityLog.info('Passkey authentication cancelled');
        rethrow;
      } catch (e) {
        final classified = classifyError(e);
        _activityLog.error('Passkey connect failed: ${classified.message}');
        rethrow;
      }
    });
  }

  // -------------------------------------------------------------------------
  // Public: openWalletByAddress
  // -------------------------------------------------------------------------

  /// Connects [contractAddress] without a passkey under the shared connection
  /// lock, then refreshes balances.
  ///
  /// The SDK checks only that a contract with accepted code is at the
  /// address. The kit's headless-connected event writes the activity log
  /// line of a successful connect; a failure logs its reason and rethrows.
  Future<AddressConnectionResult> openWalletByAddress(String contractAddress) {
    return _demoState.runConnectionFlow(() async {
      final OZConnectToContractResult sdkResult;
      try {
        sdkResult = await reconcileConnection(
          demoState: _demoState,
          readConnection: _readConnection,
          block: () => _walletOperations.connectToContract(contractAddress),
        );
      } catch (e) {
        final classified = classifyError(e);
        _activityLog.error(
          'Opening ${truncateAddress(contractAddress)} failed: '
          '${classified.message}',
        );
        rethrow;
      }
      await _mainScreenFlow?.refreshBalances();
      return AddressConnectionResult(contractId: sdkResult.contractId);
    });
  }

  // -------------------------------------------------------------------------
  // Public: finalizeAmbiguous
  // -------------------------------------------------------------------------

  /// Connects to the address picked after an Ambiguous result, or to the saved
  /// wallet's.
  ///
  /// Runs under the shared connection lock. The SDK can prompt for the passkey
  /// after it has checked the wallet.
  Future<ConnectionResultConnected?> finalizeAmbiguous({
    required String credentialId,
    required String contractAddress,
  }) {
    return _demoState.runConnectionFlow(() async {
      _activityLog.info(
        'Finalizing wallet selection: ${truncateAddress(contractAddress)}...',
      );
      try {
        final sdkResult = await reconcileConnection(
          demoState: _demoState,
          readConnection: _readConnection,
          block: () => _walletOperations.connectWallet(
            options: OZConnectWalletOptions(
              credentialId: credentialId,
              contractId: contractAddress,
            ),
          ),
        );
        if (sdkResult == null) {
          _activityLog.info('Selected contract not found.');
          return null;
        }
        final result = await _handleConnectResult(sdkResult);
        if (result is ConnectionResultConnected) return result;
        return null;
      } on WebAuthnCancelled {
        _activityLog.info('Passkey authentication cancelled');
        rethrow;
      } catch (e) {
        final classified = classifyError(e);
        _activityLog.error('Wallet selection failed: ${classified.message}');
        rethrow;
      }
    });
  }

  // -------------------------------------------------------------------------
  // Public: connectSavedWallet
  // -------------------------------------------------------------------------

  /// Requires [WalletConnectionState.savedWallet].
  Future<ConnectionResultConnected?> connectSavedWallet() {
    final wallet = _demoState.currentState.savedWallet!;
    return finalizeAmbiguous(
      credentialId: wallet.credentialId,
      contractAddress: wallet.contractId,
    );
  }

  // -------------------------------------------------------------------------
  // Public: retryPendingDeploy
  // -------------------------------------------------------------------------

  /// Retries the on-chain deployment for a pending credential and provisions
  /// XLM and DEMO tokens.
  ///
  /// Path D: delegates to [deployPendingWalletAndProvision], sharing the exact
  /// lock, reconciliation, confirmed-deployment later-failure classification,
  /// progress reporting, and DEMO provisioning contract with the
  /// creation-result deployment entry point.
  ///
  /// Propagates [WebAuthnCancelled] unchanged after reconciliation without
  /// returning a result or logging a deployment failure. All other outcomes
  /// are returned in [DeployAndProvisionResult].
  Future<DeployAndProvisionResult> retryPendingDeploy({
    required String credentialId,
    void Function(String)? onProgress,
  }) {
    final safeCredId = redactId(credentialId);
    return deployPendingWalletAndProvision(
      credentialId: credentialId,
      demoState: _demoState,
      activityLog: _activityLog,
      sdkCall: () => _walletOperations.deployPendingCredential(
        credentialId: credentialId,
        autoFund: true,
        nativeTokenContract: config.nativeTokenContract,
      ),
      readConnection: _readConnection,
      refreshBalances: () async =>
          _mainScreenFlow?.refreshBalances() ?? Future<void>.value(),
      demoTokenService: _mainScreenFlow?.demoTokenService,
      startLogMessage: 'Retrying deployment for credential $safeCredId...',
      onProgress: onProgress,
    );
  }

  // -------------------------------------------------------------------------
  // Public: loadPendingCredentials
  // -------------------------------------------------------------------------

  /// Loads all credentials that have a stored public key and contract ID but
  /// whose on-chain deployment has not been confirmed.
  Future<List<OZStoredCredential>> loadPendingCredentials() async {
    try {
      return await _credentialOperations.getPendingCredentials();
    } catch (e) {
      final classified = classifyError(e);
      _activityLog.error(
        'Failed to load pending credentials: ${classified.message}',
      );
      return const [];
    }
  }

  // -------------------------------------------------------------------------
  // Public: deletePendingCredential
  // -------------------------------------------------------------------------

  /// Permanently removes [credentialId] from local storage.
  ///
  /// Does not change connection state and does not acquire the connection lock.
  /// Returns true on success, false when deletion fails.
  Future<bool> deletePendingCredential({required String credentialId}) async {
    final safeCredId = redactId(credentialId);
    _activityLog.info('Deleting credential $safeCredId...');
    try {
      await _credentialOperations.deleteCredential(credentialId: credentialId);
      _activityLog.info('Credential $safeCredId deleted.');
      return true;
    } catch (e) {
      final classified = classifyError(e);
      _activityLog.error('Delete failed: ${classified.message}');
      return false;
    }
  }

  // -------------------------------------------------------------------------
  // Private: _handleConnectResult
  // -------------------------------------------------------------------------

  /// Translates a raw [OZConnectWalletResult] to a [ConnectionResult].
  ///
  /// Connection state has already been reconciled with the kit by
  /// [reconcileConnection]. For [OZConnectWalletConnected], refreshes balances
  /// and returns [ConnectionResultConnected]; successful SDK connection
  /// already confirms deployment and accepted code. For
  /// [OZConnectWalletAmbiguous], returns [ConnectionResultAmbiguous] so the
  /// caller can display the contract picker.
  Future<ConnectionResult> _handleConnectResult(
    OZConnectWalletResult sdkResult,
  ) async {
    if (sdkResult is OZConnectWalletAmbiguous) {
      _activityLog.info(
        'Multiple wallets found for this passkey. Please select one.',
      );
      return ConnectionResultAmbiguous(
        credentialId: sdkResult.credentialId,
        candidates: sdkResult.candidates,
      );
    }

    final connected = sdkResult as OZConnectWalletConnected;
    await removeSavedWallet(
      connectedContractId: connected.contractId,
      demoState: _demoState,
      activityLog: _activityLog,
    );
    await _mainScreenFlow?.refreshBalances();
    final shortAddr = truncateAddress(connected.contractId);
    final safeCredId = redactId(connected.credentialId);
    if (connected.restoredFromSession) {
      _activityLog.success('Session restored: $shortAddr (cred: $safeCredId)');
    } else {
      _activityLog.success('Wallet connected: $shortAddr (cred: $safeCredId)');
    }
    return ConnectionResultConnected(
      credentialId: connected.credentialId,
      contractId: connected.contractId,
      restoredFromSession: connected.restoredFromSession,
    );
  }
}

// ---------------------------------------------------------------------------
// WalletConnectionFlowFactory
// ---------------------------------------------------------------------------

/// Helper that builds a [WalletConnectionFlow] from the active kit in
/// [DemoStateNotifier].
///
/// Returns null when no kit is present.
WalletConnectionFlow? buildWalletConnectionFlow({
  required DemoStateNotifier demoState,
  required ActivityLogNotifier activityLog,
  MainScreenFlow? mainScreenFlow,
}) {
  final kit = demoState.kit;
  if (kit == null) return null;
  return WalletConnectionFlow(
    demoState: demoState,
    activityLog: activityLog,
    walletOperations: WalletConnectionOperationsAdapter(kit.walletOperations),
    credentialOperations: CredentialOperationsAdapter(kit),
    mainScreenFlow: mainScreenFlow,
  );
}
