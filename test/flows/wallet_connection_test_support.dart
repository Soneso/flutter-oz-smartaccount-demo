/// Shared test support for [WalletConnectionFlow] tests.
///
/// Provides fake kit-connection state and mock implementations of
/// [WalletConnectionOperationsType] and [CredentialOperationsType], fixture
/// data builders, and helper functions for assembling test dependencies.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/wallet_connection_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/state/saved_wallet_store.dart';
import 'package:smart_account_demo/token/demo_token_service.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'wallet_creation_test_support.dart' show FakeKitConnection;

export 'wallet_creation_test_support.dart' show FakeKitConnection;

// ---------------------------------------------------------------------------
// MockWalletConnectionOperations
// ---------------------------------------------------------------------------

/// Configurable mock for [WalletConnectionOperationsType].
///
/// Mutates [kitConnection] inside SDK calls so tests verify real kit
/// reconciliation independently of [DemoStateNotifier].
final class MockWalletConnectionOperations
    implements WalletConnectionOperationsType {
  MockWalletConnectionOperations({FakeKitConnection? kitConnection})
    : kitConnection = kitConnection ?? FakeKitConnection();

  final FakeKitConnection kitConnection;

  OZConnectWalletResult? connectResult;
  Object? connectError;
  bool clearConnectionOnConnect = false;
  Future<OZConnectWalletResult?> Function(OZConnectWalletOptions options)?
  onConnectWallet;

  Object? connectToContractError;
  Future<OZConnectToContractResult> Function(String contractId)?
  onConnectToContract;

  OZDeployPendingResult? deployResult;
  Object? deployError;
  KitConnectionSnapshot? connectBeforeDeployThrow;
  Future<OZDeployPendingResult> Function({
    required String credentialId,
    required bool autoFund,
    String? nativeTokenContract,
  })?
  onDeployPending;

  int connectCallCount = 0;
  int connectToContractCallCount = 0;
  int deployCallCount = 0;

  OZConnectWalletOptions? lastConnectOptions;
  String? lastDeployCredentialId;
  bool? lastDeployAutoFund;
  String? lastDeployNativeTokenContract;

  @override
  Future<OZConnectWalletResult?> connectWallet({
    required OZConnectWalletOptions options,
  }) async {
    connectCallCount++;
    lastConnectOptions = options;
    final hook = onConnectWallet;
    if (hook != null) return hook(options);
    if (clearConnectionOnConnect) {
      kitConnection.clear();
    }
    final e = connectError;
    if (e != null) throw e;
    final r = connectResult;
    if (r is OZConnectWalletConnected) {
      kitConnection.setConnected(r.contractId, r.credentialId);
    }
    return r;
  }

  /// Connects [contractId] headlessly (no credential) unless
  /// [connectToContractError] is set.
  @override
  Future<OZConnectToContractResult> connectToContract(String contractId) async {
    connectToContractCallCount++;
    final hook = onConnectToContract;
    if (hook != null) return hook(contractId);
    final e = connectToContractError;
    if (e != null) throw e;
    kitConnection.setConnected(contractId, null);
    return OZConnectToContractResult(contractId: contractId);
  }

  @override
  Future<OZDeployPendingResult> deployPendingCredential({
    required String credentialId,
    bool autoFund = false,
    String? nativeTokenContract,
  }) async {
    deployCallCount++;
    lastDeployCredentialId = credentialId;
    lastDeployAutoFund = autoFund;
    lastDeployNativeTokenContract = nativeTokenContract;
    final hook = onDeployPending;
    if (hook != null) {
      return hook(
        credentialId: credentialId,
        autoFund: autoFund,
        nativeTokenContract: nativeTokenContract,
      );
    }
    final preThrow = connectBeforeDeployThrow;
    if (preThrow != null && preThrow.contractId != null) {
      kitConnection.setConnected(preThrow.contractId!, preThrow.credentialId);
    }
    final e = deployError;
    if (e != null) throw e;
    final r = deployResult;
    if (r == null) {
      throw StateError(
        'MockWalletConnectionOperations: neither deployResult nor deployError '
        'configured.',
      );
    }
    kitConnection.setConnected(r.contractId, credentialId);
    return r;
  }
}

// ---------------------------------------------------------------------------
// MockCredentialOperations
// ---------------------------------------------------------------------------

/// Configurable mock for [CredentialOperationsType].
final class MockCredentialOperations implements CredentialOperationsType {
  List<OZStoredCredential> pendingCredentials = const [];
  Object? pendingError;

  Object? deleteError;
  bool deleteResult = true;

  int getPendingCallCount = 0;
  int deleteCallCount = 0;

  String? lastDeletedCredentialId;

  @override
  Future<List<OZStoredCredential>> getPendingCredentials() async {
    getPendingCallCount++;
    final e = pendingError;
    if (e != null) throw e;
    return pendingCredentials;
  }

  @override
  Future<void> deleteCredential({required String credentialId}) async {
    deleteCallCount++;
    lastDeletedCredentialId = credentialId;
    final e = deleteError;
    if (e != null) throw e;
  }
}

// ---------------------------------------------------------------------------
// InMemorySavedWalletStore
// ---------------------------------------------------------------------------

/// In-memory [SavedWalletStore] with switchable failures.
final class InMemorySavedWalletStore implements SavedWalletStore {
  InMemorySavedWalletStore([this.wallet]);

  SavedWallet? wallet;
  int writes = 0;
  Object? readError;
  Object? writeError;
  Object? removeError;
  Completer<void>? writeGate;

  @override
  Future<SavedWallet?> read() async {
    if (readError case final Object e) throw e;
    return wallet;
  }

  @override
  Future<void> write(SavedWallet wallet) async {
    writes++;
    await writeGate?.future;
    if (writeError case final Object e) throw e;
    this.wallet = wallet;
  }

  @override
  Future<void> remove() async {
    if (removeError case final Object e) throw e;
    wallet = null;
  }
}

// ---------------------------------------------------------------------------
// WalletConnectionFixtures
// ---------------------------------------------------------------------------

/// Shared fixture builders for wallet connection tests.
final class WalletConnectionFixtures {
  WalletConnectionFixtures._();

  static const String defaultCredentialId =
      'dGVzdC1jcmVkZW50aWFsLWlkLWZpeHR1cmU';
  static const String altCredentialId = 'YWx0LWNyZWRlbnRpYWwtaWQtZml4dHVyZQ';
  static const String defaultContractId =
      'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABSC4';
  static const String altContractId =
      'CAAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQC526';

  /// A valid 65-byte secp256r1 uncompressed public key (0x04 prefix + 64 zeros).
  static Uint8List get validPublicKey {
    final key = Uint8List(65);
    key[0] = 0x04;
    return key;
  }

  /// Returns an [OZConnectWalletConnected] result with fixture data.
  static OZConnectWalletConnected connectedResult({
    String credentialId = defaultCredentialId,
    String contractId = defaultContractId,
    bool restoredFromSession = false,
  }) => OZConnectWalletConnected(
    credentialId: credentialId,
    contractId: contractId,
    restoredFromSession: restoredFromSession,
  );

  /// Returns an [OZConnectWalletAmbiguous] result with two fixture candidates.
  static OZConnectWalletAmbiguous ambiguousResult({
    String credentialId = defaultCredentialId,
    List<String>? candidates,
  }) => OZConnectWalletAmbiguous(
    credentialId: credentialId,
    candidates: candidates ?? [defaultContractId, altContractId],
  );

  /// Returns a [OZDeployPendingResult] with fixture data.
  static OZDeployPendingResult deployPendingResult({
    String contractId = defaultContractId,
    OZFundWalletResult? fundResult,
  }) => OZDeployPendingResult(
    contractId: contractId,
    signedTransactionXdr: 'placeholder_xdr',
    transactionHash: 'abc123txhash',
    fundResult: fundResult,
  );

  /// Returns a [OZStoredCredential] with fixture data.
  static OZStoredCredential storedCredential({
    String credentialId = defaultCredentialId,
    String? contractId = defaultContractId,
    String? nickname,
    OZCredentialDeploymentStatus deploymentStatus =
        OZCredentialDeploymentStatus.pending,
  }) => OZStoredCredential(
    credentialId: credentialId,
    contractId: contractId,
    publicKey: validPublicKey,
    nickname: nickname,
    deploymentStatus: deploymentStatus,
  );

  /// Builds a [WalletConnectionFlow] with injected fakes and shared
  /// [FakeKitConnection].
  static WalletConnectionFlowDeps makeFlow({
    MockWalletConnectionOperations? walletOps,
    MockCredentialOperations? credentialOps,
    DemoTokenServiceType? demoTokenService,
    BalanceFetcher? fetchBalance,
    DisconnectCall? disconnectKit,
  }) {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final demoState = container.read(demoStateProvider.notifier);
    final activityLog = container.read(activityLogProvider.notifier);
    final ops = walletOps ?? MockWalletConnectionOperations();
    final creds = credentialOps ?? MockCredentialOperations();
    final mainFlow =
        (demoTokenService != null ||
            fetchBalance != null ||
            disconnectKit != null)
        ? MainScreenFlow(
            demoState: demoState,
            activityLog: activityLog,
            demoTokenService: demoTokenService,
            fetchBalance: fetchBalance,
            disconnectKit: disconnectKit,
            readConnection: ops.kitConnection.read,
          )
        : null;
    final flow = WalletConnectionFlow(
      demoState: demoState,
      activityLog: activityLog,
      walletOperations: ops,
      credentialOperations: creds,
      mainScreenFlow: mainFlow,
      readConnection: ops.kitConnection.read,
    );
    return WalletConnectionFlowDeps(
      flow: flow,
      demoState: demoState,
      activityLog: activityLog,
      container: container,
      walletOps: ops,
      credentialOps: creds,
      mainScreenFlow: mainFlow,
    );
  }
}

// ---------------------------------------------------------------------------
// WalletConnectionFlowDeps
// ---------------------------------------------------------------------------

/// Dependencies returned by [WalletConnectionFixtures.makeFlow].
final class WalletConnectionFlowDeps {
  const WalletConnectionFlowDeps({
    required this.flow,
    required this.demoState,
    required this.activityLog,
    required this.container,
    required this.walletOps,
    required this.credentialOps,
    this.mainScreenFlow,
  });

  final WalletConnectionFlow flow;
  final DemoStateNotifier demoState;
  final ActivityLogNotifier activityLog;
  final ProviderContainer container;
  final MockWalletConnectionOperations walletOps;
  final MockCredentialOperations credentialOps;
  final MainScreenFlow? mainScreenFlow;

  FakeKitConnection get kitConnection => walletOps.kitConnection;
  WalletConnectionState get state => demoState.currentState;
  List<LogEntry> get logEntries => container.read(activityLogProvider);
}

// ---------------------------------------------------------------------------
// Error stubs
// ---------------------------------------------------------------------------

/// Simulates a user-cancellation from a passkey ceremony.
WebAuthnCancelled makeCancelledError() =>
    const WebAuthnCancelled(message: 'User cancelled the passkey ceremony.');

/// Simulates a generic network error.
final class MockNetworkError implements Exception {
  @override
  String toString() => 'Network unreachable: socket exception.';
}

/// Simulates a contract-not-found RPC error.
final class MockRpcError implements Exception {
  @override
  String toString() => 'RPC error: contract not found.';
}
