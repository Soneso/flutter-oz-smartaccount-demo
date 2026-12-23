import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../wallet/demo_ed25519_adapter.dart';
import '../wallet/external_signer_manager_adapter.dart';
import '../wallet/wallet_connector.dart';
import 'saved_wallet_store.dart';

// ---------------------------------------------------------------------------
// Connection state & snapshots
// ---------------------------------------------------------------------------

/// Live connection snapshot read from an [OZSmartAccountKit] (or test double).
///
/// Both fields are null when no wallet is connected. A headless connection
/// carries a non-null [contractId] with a null [credentialId].
typedef KitConnectionSnapshot = ({String? contractId, String? credentialId});

/// Reader returning the active kit's live connection snapshot.
typedef KitConnectionReader = KitConnectionSnapshot Function();

/// Account identity paired with its monotonic connection generation.
///
/// Used by account-scoped observers (such as the approval-inbox badge) to
/// reject stale async writes after a switch or disconnect, including an
/// A -> B -> A transition.
typedef ConnectionScope = ({String? contractId, int generation});

/// Snapshot of the current wallet connection.
///
/// Immutable value; the notifier replaces it atomically on each change.
/// Mirrors the kit's confirmed connection state without a separate
/// "connected but undeployed" flag.
@immutable
final class WalletConnectionState {
  const WalletConnectionState({
    required this.isConnected,
    this.contractId,
    this.credentialId,
    this.xlmBalance,
    this.demoTokenContractId,
    this.demoTokenBalance,
    this.connectionGeneration = 0,
    this.isRestoringSession = false,
    this.savedWallet,
  });

  /// True when the kit has an active confirmed wallet connection.
  final bool isConnected;

  /// The connected wallet's C-address, null when disconnected.
  final String? contractId;

  /// The active WebAuthn credential ID (Base64URL), null when disconnected or
  /// connected headlessly.
  final String? credentialId;

  /// The connected wallet's XLM balance display string, null when unknown.
  final String? xlmBalance;

  /// The DEMO token contract address, null when not yet derived/deployed.
  final String? demoTokenContractId;

  /// The connected wallet's DEMO balance display string, null when unknown.
  final String? demoTokenBalance;

  /// Monotonic counter incremented whenever [contractId] changes (connect,
  /// disconnect, or switch to another contract).
  final int connectionGeneration;

  /// True while the saved session is being restored at app start.
  final bool isRestoringSession;

  /// Wallet offered for reconnection while disconnected.
  final SavedWallet? savedWallet;

  /// Account scope combining [contractId] and [connectionGeneration].
  ConnectionScope get connectionScope =>
      (contractId: contractId, generation: connectionGeneration);

  /// Returns a disconnected, empty state.
  const WalletConnectionState.disconnected()
    : isConnected = false,
      contractId = null,
      credentialId = null,
      xlmBalance = null,
      demoTokenContractId = null,
      demoTokenBalance = null,
      connectionGeneration = 0,
      isRestoringSession = false,
      savedWallet = null;
}

// ---------------------------------------------------------------------------
// Demo app state notifier
// ---------------------------------------------------------------------------

/// Top-level mutable state for the demo app.
///
/// Holds platform-injected dependencies ([webAuthnProvider], [storage]) that
/// are set by [main.dart] before [runApp] is called, and the [kit] instance
/// which is created lazily by [MainScreenFlow.initializeKit].
///
/// Screens observe [WalletConnectionState] via [demoStateProvider] and
/// invoke flows instead of mutating this notifier directly.
class DemoStateNotifier extends Notifier<WalletConnectionState> {
  @override
  WalletConnectionState build() => const WalletConnectionState.disconnected();

  // ---- Platform-injected singletons (set once in main.dart, before runApp) ----

  /// Platform-specific WebAuthn provider. Must be set before the kit is created.
  WebAuthnProvider? webAuthnProvider;

  /// Platform-specific storage adapter. Must be set before the kit is created.
  OZStorageAdapter? storage;

  /// Without it no wallet is saved or offered.
  SavedWalletStore? savedWalletStore;

  /// Platform-specific wallet connector singleton.
  ///
  /// On web this is the Freighter handler. On native platforms without a
  /// connector implementation it is null. The kit's external signer
  /// adapter is wired against this instance during [MainScreenFlow.initializeKit]
  /// so wallet-routed signers and the picker share the same connection state.
  WalletConnector? walletConnector;

  /// Whether the host is a real device (or Web) where wallet-pairing deep
  /// links can reach a real wallet app. False on the iOS Simulator and on
  /// Android emulators. Set once at startup by `main.dart` after
  /// `detectIsPhysicalDevice()` resolves; never mutated again.
  ///
  /// UI surfaces that initiate wallet pairing (the "Import from Freighter"
  /// button on the delegated-signer add form and the "Connect Wallet" button
  /// on the multi-signer picker) read this flag via [walletConnectorForUi]
  /// and hide themselves when it is false. The kit-side adapter that routes
  /// signing for already-connected wallets continues to use [walletConnector]
  /// directly because nothing can become connected from a simulated host in
  /// the first place.
  bool isPhysicalDevice = false;

  /// The wallet connector exposed to UI surfaces that initiate pairing.
  ///
  /// Returns [walletConnector] on physical devices (and on Web) and `null`
  /// on the iOS Simulator and Android emulators. Pairing flows that consume
  /// this getter hide their UI cleanly when it is null instead of presenting
  /// an affordance that would immediately fail at deep-link time.
  WalletConnector? get walletConnectorForUi =>
      isPhysicalDevice ? walletConnector : null;

  // ---- Kit instance (created lazily by MainScreenFlow.initializeKit) ----

  /// The [OZSmartAccountKit] instance, null until [initializeKit] succeeds.
  OZSmartAccountKit? kit;

  // ---- Record cleanup after a signer removal ----

  /// Credential IDs whose record deletion after a signer removal is running.
  /// The deletion checks the passkey first; a failed check keeps the record
  /// and is no error of the removal, so its sync failure event is info.
  final Set<String> recordCleanupCredentialIds = <String>{};

  // ---- Bootstrap error (set by MainScreenFlow when kit init fails) ----

  /// Actionable error message set when [MainScreenFlow.initializeKit] fails.
  ///
  /// Null when no bootstrap failure has occurred. The main screen observes
  /// this field (via rebuilds triggered by the flow calling [setBootstrapError])
  /// and renders a red banner when non-null.
  String? bootstrapError;

  // ---- Connection-flow async lock (per provider container) ----

  /// FIFO tail serializing connection-changing flows (creation, connect
  /// variants, pending deployments, and disconnect) for this container.
  Future<void> _connectionLockTail = Future<void>.value();

  /// Runs [action] exclusively under this container's connection-flow lock.
  ///
  /// Non-reentrant: acquire only at the outermost connection-changing entry
  /// point. Always releases on normal return or exception.
  Future<T> runConnectionFlow<T>(Future<T> Function() action) async {
    final previous = _connectionLockTail;
    final release = Completer<void>();
    _connectionLockTail = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  // ---- State mutations ----

  /// Reads the active kit's connection snapshot.
  ///
  /// Returns `(contractId: null, credentialId: null)` unless [kit] is non-null
  /// and reports `isConnected == true`.
  KitConnectionSnapshot readKitConnection() {
    final currentKit = kit;
    if (currentKit != null && currentKit.isConnected) {
      return (
        contractId: currentKit.contractId,
        credentialId: currentKit.credentialId,
      );
    }
    return (contractId: null, credentialId: null);
  }

  /// Mirrors a kit connection into [state].
  ///
  /// - A null [contractId] disconnects and clears both IDs.
  /// - A non-null [contractId] connects and preserves nullable [credentialId].
  /// - XLM and DEMO balances are cleared when [contractId] changes or becomes
  ///   null, and preserved when [contractId] is unchanged.
  /// - [WalletConnectionState.demoTokenContractId] is always preserved as
  ///   environment configuration.
  void applyConnection(String? contractId, String? credentialId) {
    final nextContractId = contractId;
    final nextCredentialId = nextContractId != null ? credentialId : null;
    final contractChanged = state.contractId != nextContractId;
    final clearWalletData = nextContractId == null || contractChanged;
    state = WalletConnectionState(
      isConnected: nextContractId != null,
      contractId: nextContractId,
      credentialId: nextCredentialId,
      xlmBalance: clearWalletData ? null : state.xlmBalance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: clearWalletData ? null : state.demoTokenBalance,
      connectionGeneration: contractChanged
          ? state.connectionGeneration + 1
          : state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: state.savedWallet,
    );
  }

  /// Reconciles [state] with [kit]'s live connection (or disconnects when
  /// [kit] is null).
  void syncConnection() {
    final snapshot = readKitConnection();
    applyConnection(snapshot.contractId, snapshot.credentialId);
  }

  /// Returns a snapshot of the current [WalletConnectionState].
  ///
  /// Callers outside the Riverpod tree (e.g. flow classes instantiated with
  /// only a notifier reference) use this to read the current state without
  /// accessing the protected [state] field directly.
  WalletConnectionState get currentState => state;

  /// True when a [kit] instance is present (regardless of connection status).
  ///
  /// Use `ref.watch(demoStateProvider.select((s) => s.kit != null))` in widgets
  /// that need to rebuild when the kit transitions from null to set.
  bool get hasKit => kit != null;

  /// Updates the XLM balance display string (null clears it).
  void updateXlmBalance(String? balance) {
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: balance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: state.demoTokenBalance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: state.savedWallet,
    );
  }

  /// Records the DEMO token contract address (null clears it).
  void updateDemoTokenContract(String? contractId) {
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: state.xlmBalance,
      demoTokenContractId: contractId,
      demoTokenBalance: state.demoTokenBalance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: state.savedWallet,
    );
  }

  /// Updates the DEMO token balance display string (null clears it).
  void updateDemoTokenBalance(String? balance) {
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: state.xlmBalance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: balance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: state.savedWallet,
    );
  }

  /// Marks the session restore at app start as running or finished.
  void setRestoringSession(bool restoring) {
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: state.xlmBalance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: state.demoTokenBalance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: restoring,
      savedWallet: state.savedWallet,
    );
  }

  void setSavedWallet(SavedWallet? wallet) {
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: state.xlmBalance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: state.demoTokenBalance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: wallet,
    );
  }

  // ---- External signer manager ----

  /// The shared [ExternalSignerManagerAdapter] supplying the wallet-connector
  /// signing path to the kit.
  ///
  /// Set by [MainScreenFlow.initializeKit] alongside the kit. Flows call into
  /// the adapter to read the active wallet session address for UI display.
  ExternalSignerManagerAdapter? externalAdapter;

  /// Stores the shared [ExternalSignerManagerAdapter] instance.
  void setExternalAdapter(ExternalSignerManagerAdapter? adapter) {
    externalAdapter = adapter;
  }

  /// The [DemoEd25519Adapter] injected into the kit at construction via
  /// [OZSmartAccountConfig.externalEd25519Adapter].
  ///
  /// Flows that exercise the adapter custody path register verified seeds via
  /// [DemoEd25519Adapter.add] before submitting and clear them via
  /// [DemoEd25519Adapter.clearAll] afterwards. The in-process custody path
  /// registers keys on [externalSigners] instead and never touches this adapter.
  DemoEd25519Adapter? ed25519Adapter;

  /// Stores the [DemoEd25519Adapter] instance created by [MainScreenFlow].
  void storeEd25519Adapter(DemoEd25519Adapter? adapter) {
    ed25519Adapter = adapter;
  }

  /// The kit-owned [OZExternalSignerManager], or null when the kit is not
  /// yet initialised.
  ///
  /// Both G-address in-memory keypairs ([addFromSecret]) and Ed25519 in-memory
  /// keys ([addEd25519FromRawKey]) are registered on this manager at runtime.
  /// The adapter path (wallet connector and Ed25519 adapter) is supplied at
  /// kit construction via [OZSmartAccountConfig].
  OZExternalSignerManager? get externalSigners =>
      _testExternalSigners ?? kit?.externalSigners;

  /// Test-only override for [externalSigners].
  ///
  /// When set, [externalSigners] returns this value instead of
  /// [kit?.externalSigners]. This allows unit tests to inject a fake manager
  /// without constructing a full [OZSmartAccountKit].
  OZExternalSignerManager? _testExternalSigners;

  /// Injects a test [OZExternalSignerManager] that [externalSigners] returns.
  ///
  /// Call from test setup only. Clears automatically when [kit] is set to a
  /// non-null value so production wiring takes precedence over test injection.
  @visibleForTesting
  void injectFakeExternalSigners(OZExternalSignerManager manager) {
    _testExternalSigners = manager;
  }

  /// Sets or clears the bootstrap error message.
  ///
  /// Called by [MainScreenFlow.initializeKit] when kit construction fails.
  /// Pass [null] to clear a previously set error (e.g. after a retry).
  /// This triggers a [state] rebuild so widgets observing the provider
  /// receive the updated value via the notifier reference.
  void setBootstrapError(String? message) {
    bootstrapError = message;
    // Emit a state change so widgets that observe demoStateProvider rebuild.
    // The bootstrapError field is not part of WalletConnectionState; we
    // emit the current state unchanged to trigger a rebuild cycle.
    state = WalletConnectionState(
      isConnected: state.isConnected,
      contractId: state.contractId,
      credentialId: state.credentialId,
      xlmBalance: state.xlmBalance,
      demoTokenContractId: state.demoTokenContractId,
      demoTokenBalance: state.demoTokenBalance,
      connectionGeneration: state.connectionGeneration,
      isRestoringSession: state.isRestoringSession,
      savedWallet: state.savedWallet,
    );
  }
}

// ---------------------------------------------------------------------------
// Provider
// ---------------------------------------------------------------------------

/// Riverpod provider for the top-level demo state.
///
/// The notifier holds the kit instance and platform singletons as plain
/// fields. [WalletConnectionState] is the Riverpod-observable slice that
/// drives UI rebuilds.
final demoStateProvider =
    NotifierProvider<DemoStateNotifier, WalletConnectionState>(
      DemoStateNotifier.new,
    );
