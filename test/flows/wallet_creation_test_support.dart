/// Shared test support for [WalletCreationFlow] tests.
///
/// Provides fake kit-connection state and mock implementations of
/// [WalletOperationsType] and [DemoTokenServiceType], error stubs, fixture
/// data builders, and helper functions for assembling test dependencies.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/wallet_creation_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/token/demo_token_service.dart';
import 'package:smart_account_demo/wallet/wallet_operations_adapter.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// ---------------------------------------------------------------------------
// FakeKitConnection
// ---------------------------------------------------------------------------

/// Mutable fake kit connection state, independent of [DemoStateNotifier].
///
/// SDK-call fakes mutate this holder directly so tests verify real
/// reconciliation through [DemoStateNotifier.applyConnection] rather than
/// fabricating state from return values.
final class FakeKitConnection {
  String? contractId;
  String? credentialId;

  void setConnected(String contract, String? credential) {
    contractId = contract;
    credentialId = credential;
  }

  void clear() {
    contractId = null;
    credentialId = null;
  }

  KitConnectionSnapshot read() =>
      (contractId: contractId, credentialId: credentialId);
}

// ---------------------------------------------------------------------------
// MockWalletOperations
// ---------------------------------------------------------------------------

/// Configurable mock for [WalletOperationsType].
///
/// Mutates [kitConnection] inside [createWallet] to mirror real SDK behavior:
/// - `autoSubmit == true` connects the new wallet on success when
///   [connectOnAutoSubmit] is true.
/// - `autoSubmit == false` leaves [kitConnection] unchanged.
/// - [connectBeforeThrow] simulates a confirmed deployment followed by a
///   thrown [error].
final class MockWalletOperations implements WalletOperationsType {
  MockWalletOperations({FakeKitConnection? kitConnection})
    : kitConnection = kitConnection ?? FakeKitConnection();

  final FakeKitConnection kitConnection;

  OZCreateWalletResult? result;
  Object? error;
  bool connectOnAutoSubmit = true;
  KitConnectionSnapshot? connectBeforeThrow;
  Future<OZCreateWalletResult> Function({
    required String userName,
    required bool autoSubmit,
    required bool autoFund,
    String? nativeTokenContract,
  })?
  onCreateWallet;

  String? lastUserName;
  bool? lastAutoSubmit;
  bool? lastAutoFund;
  String? lastNativeTokenContract;
  int callCount = 0;

  @override
  Future<OZCreateWalletResult> createWallet({
    required String userName,
    required bool autoSubmit,
    required bool autoFund,
    String? nativeTokenContract,
  }) async {
    callCount++;
    lastUserName = userName;
    lastAutoSubmit = autoSubmit;
    lastAutoFund = autoFund;
    lastNativeTokenContract = nativeTokenContract;
    final hook = onCreateWallet;
    if (hook != null) {
      return hook(
        userName: userName,
        autoSubmit: autoSubmit,
        autoFund: autoFund,
        nativeTokenContract: nativeTokenContract,
      );
    }
    final preThrow = connectBeforeThrow;
    if (preThrow != null && preThrow.contractId != null) {
      kitConnection.setConnected(preThrow.contractId!, preThrow.credentialId);
    }
    final e = error;
    if (e != null) throw e;
    final r = result;
    if (r == null) {
      throw StateError(
        'MockWalletOperations: neither result nor error configured.',
      );
    }
    if (autoSubmit && connectOnAutoSubmit) {
      kitConnection.setConnected(r.contractId, r.credentialId);
    }
    return r;
  }
}

// ---------------------------------------------------------------------------
// MockSlowWalletOperations
// ---------------------------------------------------------------------------

/// A wallet operations mock that suspends until an external [Completer] is
/// completed.
final class MockSlowWalletOperations implements WalletOperationsType {
  MockSlowWalletOperations({
    required this.completer,
    FakeKitConnection? kitConnection,
  }) : kitConnection = kitConnection ?? FakeKitConnection();

  final Completer<OZCreateWalletResult> completer;
  final FakeKitConnection kitConnection;

  Object? error;

  @override
  Future<OZCreateWalletResult> createWallet({
    required String userName,
    required bool autoSubmit,
    required bool autoFund,
    String? nativeTokenContract,
  }) async {
    final e = error;
    if (e != null) throw e;
    final r = await completer.future;
    if (autoSubmit) {
      kitConnection.setConnected(r.contractId, r.credentialId);
    }
    return r;
  }
}

// ---------------------------------------------------------------------------
// MockDemoTokenService
// ---------------------------------------------------------------------------

/// Configurable mock for [DemoTokenServiceType].
final class MockDemoTokenService implements DemoTokenServiceType {
  DemoTokenResult? result;
  Object? error;
  Future<DemoTokenResult> Function(String recipientContractId)? onEnsureAndMint;

  String? lastRecipientContractId;
  int callCount = 0;

  @override
  Future<DemoTokenResult> ensureTokenAndMint({
    required String recipientContractId,
  }) async {
    callCount++;
    lastRecipientContractId = recipientContractId;
    final hook = onEnsureAndMint;
    if (hook != null) return hook(recipientContractId);
    final e = error;
    if (e != null) throw e;
    final r = result;
    if (r == null) {
      throw StateError(
        'MockDemoTokenService: neither result nor error configured.',
      );
    }
    return r;
  }
}

// ---------------------------------------------------------------------------
// Error stubs
// ---------------------------------------------------------------------------

/// Simulates a user-cancellation error.
WebAuthnCancelled makeCancelledError() =>
    const WebAuthnCancelled(message: 'User cancelled the passkey ceremony.');

/// Simulates a network error thrown by the SDK.
final class MockNetworkError implements Exception {
  @override
  String toString() => 'Network unreachable: connection timeout.';
}

/// Simulates a mint-layer error thrown by the token service.
final class MockMintError implements Exception {
  @override
  String toString() => 'Mint operation failed: insufficient allowance.';
}

// ---------------------------------------------------------------------------
// WalletCreationFixtures
// ---------------------------------------------------------------------------

/// Shared test-fixture builders for wallet creation tests.
final class WalletCreationFixtures {
  WalletCreationFixtures._();

  static const String defaultContractId =
      'CABC1234567890123456789012345678901234567890123456789012';
  static const String altContractId =
      'CALT1234567890123456789012345678901234567890123456789012';
  static const String defaultCredentialId =
      'dGVzdC1jcmVkZW50aWFsLWlkLWZpeHR1cmU';
  static const String altCredentialId = 'YWx0LWNyZWRlbnRpYWwtaWQtZml4dHVyZQ';
  static const String tokenContractId =
      'CDEMOTOKEN12345678901234567890123456789012345678901234567';

  /// A valid 65-byte secp256r1 uncompressed key (0x04 prefix + 64 zero bytes).
  static Uint8List get validPublicKey {
    final key = Uint8List(65);
    key[0] = 0x04;
    return key;
  }

  /// Returns a [OZCreateWalletResult] with a valid secp256r1 public key.
  static OZCreateWalletResult validSdkResult({
    String contractId = defaultContractId,
    String credentialId = defaultCredentialId,
    bool deployed = true,
    OZFundWalletResult? fundResult,
  }) {
    return OZCreateWalletResult(
      credentialId: credentialId,
      contractId: contractId,
      publicKey: validPublicKey,
      signedTransactionXdr: 'placeholder_xdr',
      transactionHash: deployed ? 'abc123txhash' : null,
      fundResult: fundResult,
    );
  }

  /// Returns a [OZCreateWalletResult] whose 32-byte key fails the secp256r1 check.
  static OZCreateWalletResult invalidKeyResult({
    String contractId = defaultContractId,
    String credentialId = defaultCredentialId,
  }) {
    return OZCreateWalletResult(
      credentialId: credentialId,
      contractId: contractId,
      publicKey: Uint8List(32),
      signedTransactionXdr: 'placeholder_xdr',
    );
  }

  /// Returns a [OZCreateWalletResult] with a 65-byte key starting with 0x02.
  static OZCreateWalletResult wrongPrefixKeyResult() {
    final badKey = Uint8List(65);
    badKey[0] = 0x02;
    return OZCreateWalletResult(
      credentialId: defaultCredentialId,
      contractId: defaultContractId,
      publicKey: badKey,
      signedTransactionXdr: 'placeholder_xdr',
    );
  }

  /// Returns a [DemoTokenResult] with the fixture token contract ID.
  static DemoTokenResult tokenResult({
    String contractId = tokenContractId,
    int amountMinted = 100000000000,
    bool alreadyExisted = false,
  }) => DemoTokenResult(
    tokenContractId: contractId,
    amountMinted: amountMinted,
    alreadyExisted: alreadyExisted,
  );

  static KitConnectionReader _readerFor(
    WalletOperationsType walletOps,
    KitConnectionReader? explicitReader,
  ) {
    if (explicitReader != null) return explicitReader;
    if (walletOps is MockWalletOperations) return walletOps.kitConnection.read;
    if (walletOps is MockSlowWalletOperations) {
      return walletOps.kitConnection.read;
    }
    return () => (contractId: null, credentialId: null);
  }

  /// Builds a [WalletCreationFlow] with no associated state/log references.
  static WalletCreationFlow makeFlow({
    required WalletOperationsType walletOps,
    MockDemoTokenService? tokenService,
    MainScreenFlow? mainScreenFlow,
    KitConnectionReader? readConnection,
  }) {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final demoState = container.read(demoStateProvider.notifier);
    final activityLog = container.read(activityLogProvider.notifier);
    return WalletCreationFlow(
      demoState: demoState,
      activityLog: activityLog,
      walletOperations: walletOps,
      demoTokenService: tokenService,
      mainScreenFlow: mainScreenFlow,
      readConnection: _readerFor(walletOps, readConnection),
    );
  }

  /// Builds a flow with its [DemoStateNotifier] and [ActivityLogNotifier]
  /// exposed so tests can assert on them.
  static FlowTestDeps makeFlowWithDeps({
    required WalletOperationsType walletOps,
    MockDemoTokenService? tokenService,
    BalanceFetcher? fetchBalance,
    DisconnectCall? disconnectKit,
    KitConnectionReader? readConnection,
  }) {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final demoState = container.read(demoStateProvider.notifier);
    final activityLog = container.read(activityLogProvider.notifier);
    final reader = _readerFor(walletOps, readConnection);
    final mainFlow = (fetchBalance != null || disconnectKit != null)
        ? MainScreenFlow(
            demoState: demoState,
            activityLog: activityLog,
            demoTokenService: tokenService,
            fetchBalance: fetchBalance,
            disconnectKit: disconnectKit,
            readConnection: reader,
          )
        : null;
    final flow = WalletCreationFlow(
      demoState: demoState,
      activityLog: activityLog,
      walletOperations: walletOps,
      demoTokenService: tokenService,
      mainScreenFlow: mainFlow,
      readConnection: reader,
    );
    return FlowTestDeps(
      flow: flow,
      demoState: demoState,
      activityLog: activityLog,
      container: container,
      mainScreenFlow: mainFlow,
    );
  }
}

// ---------------------------------------------------------------------------
// FlowTestDeps
// ---------------------------------------------------------------------------

/// Dependencies returned by [WalletCreationFixtures.makeFlowWithDeps].
final class FlowTestDeps {
  const FlowTestDeps({
    required this.flow,
    required this.demoState,
    required this.activityLog,
    required this.container,
    this.mainScreenFlow,
  });

  final WalletCreationFlow flow;
  final DemoStateNotifier demoState;
  final ActivityLogNotifier activityLog;
  final ProviderContainer container;
  final MainScreenFlow? mainScreenFlow;

  WalletConnectionState get state => demoState.currentState;
  List<LogEntry> get logEntries => container.read(activityLogProvider);
}
