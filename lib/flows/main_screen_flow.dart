/// Business logic for the main dashboard screen.
///
/// [MainScreenFlow] is the single entry point for kit initialisation, balance
/// refresh, and session teardown on the main screen. The [MainScreen] widget
/// delegates every SDK interaction here, except the connect of the saved
/// wallet, which [WalletConnectionFlow] runs; screens must not call into the
/// SDK directly.
///
/// Concurrency:
/// All public methods are `async`. Callers await them from widget callbacks.
/// Mutations to [DemoStateNotifier] are applied directly on the notifier
/// instance, which Riverpod routes safely to the build scheduler.
///
/// Re-entrancy guard:
/// [initializeKit] uses a boolean flag to prevent a second concurrent call
/// from constructing a duplicate kit instance. Any call that arrives while an
/// init is already in flight returns immediately.
///
/// Failure modes (per method):
/// - [initializeKit] — sets [DemoStateNotifier.bootstrapError] on failure;
///   logs to the activity log; never throws to the caller (the screen
///   observes [bootstrapError] via the provider).
/// - [refreshBalances]: cancellation ([WebAuthnCancelled]) propagates while
///   other refresh errors are caught and logged; stale balance labels remain
///   visible while the error is shown in the log.
/// - [restoreSession]: reconnects the saved session without a passkey
///   prompt; a failed restore goes to the activity log and leaves the app
///   disconnected.
/// - [disconnect]: calls SDK disconnect under the shared connection lock and
///   reconciles [DemoStateNotifier] with the kit's actual connection state.
///   Logs "Wallet disconnected." only after a normal completion whose
///   reconciled state is disconnected; a failed teardown preserves any
///   surviving kit connection.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../config/demo_config.dart' as config;
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../state/saved_wallet_store.dart';
import '../token/demo_token_service.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../util/sac_balance_fetcher.dart';
import '../wallet/demo_ed25519_adapter.dart';
import '../wallet/external_signer_manager_adapter.dart';
import '../wallet/wallet_operations_adapter.dart';
import 'connection_lifecycle.dart';

export 'connection_lifecycle.dart' show DeployAndProvisionResult;

/// Function signature for fetching a SAC token balance in stroops.
typedef BalanceFetcher =
    Future<BigInt> Function({
      required String contract,
      required String account,
      required String rpcUrl,
    });

/// Function signature for deploying a pending credential via the SDK.
typedef DeployPendingCall =
    Future<OZDeployPendingResult> Function({
      required String credentialId,
      required bool autoFund,
      required String nativeTokenContract,
    });

/// Function signature for disconnecting the kit session.
typedef DisconnectCall = Future<void> Function();

/// Function signature for connecting a wallet via the SDK.
typedef ConnectWalletCall =
    Future<OZConnectWalletResult?> Function(OZConnectWalletOptions options);

/// Builds the demo's [OZSmartAccountConfig] with explicit accepted builds and
/// auth-digest mappings while preserving the upgraded-auth compatibility flags.
OZSmartAccountConfig buildDemoKitConfig({
  WebAuthnProvider? webauthnProvider,
  OZStorageAdapter? storage,
  OZExternalWalletAdapter? externalWallet,
  OZExternalEd25519SignerAdapter? externalEd25519Adapter,
}) {
  return OZSmartAccountConfig(
    rpcUrl: config.rpcUrl,
    networkPassphrase: config.networkPassphrase,
    accountWasmHash: config.accountWasmHash,
    acceptedWasmHashes: config.acceptedWasmHashes,
    authDigestSchemes: config.authDigestSchemes,
    webauthnVerifierAddress: config.webauthnVerifierAddress,
    // Empty URLs pass `null`. Without a relayer, deployment submissions and
    // wallet transactions fail (see `defaultRelayerUrl`); an empty
    // indexer URL selects the SDK's testnet default.
    relayerUrl: config.defaultRelayerUrl.isEmpty
        ? null
        : config.defaultRelayerUrl,
    indexerUrl: config.defaultIndexerUrl.isEmpty
        ? null
        : config.defaultIndexerUrl,
    webauthnProvider: webauthnProvider,
    storage: storage,
    externalWallet: externalWallet,
    externalEd25519Adapter: externalEd25519Adapter,
    maxContextRuleScanId: config.maxContextRuleScanId,
    // Older wallet extension builds sign only the legacy
    // ENVELOPE_TYPE_SOROBAN_AUTHORIZATION preimage; keeping the legacy
    // ADDRESS arm means the demo requires no minimum extension version
    // (Freighter signs the address-bound form from 5.42.0). Flip to the
    // SDK default (true) to require such a build.
    useUpgradedAuthForWalletSigners: false,
    // The relayer chain the demo submits through (OpenZeppelin Relayer
    // Channels) parses the submitted auth XDR with a pre-protocol-27 schema
    // and rejects ADDRESS_V2 entries. Legacy ADDRESS entries stay valid
    // on-chain, so the kit requests and builds those instead. Remove this
    // override once the relayer parses protocol-27 XDR.
    useUpgradedAuth: false,
  );
}

// ---------------------------------------------------------------------------
// MainScreenFlow
// ---------------------------------------------------------------------------

/// Business logic for the main dashboard screen.
///
/// Construct once per screen instance, passing the Riverpod notifiers as
/// direct dependencies. This makes the flow fully unit-testable without
/// requiring a widget environment.
///
/// ```dart
/// // In ConsumerState.initState:
/// _flow = MainScreenFlow(
///   demoState: ref.read(demoStateProvider.notifier),
///   activityLog: ref.read(activityLogProvider.notifier),
/// );
/// ```
class MainScreenFlow {
  /// Constructs a flow with injected dependencies.
  ///
  /// [demoState] is the Riverpod notifier that holds kit, providers, and
  /// connection state. [activityLog] is the notifier that the flow appends
  /// entries to on every significant event.
  ///
  /// The flow does not perform any SDK work at construction time. Call
  /// [initializeKit] from the main screen's [State.initState] to start kit
  /// creation.
  MainScreenFlow({
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
    DemoTokenServiceType? demoTokenService,
    BalanceFetcher? fetchBalance,
    DeployPendingCall? deployPending,
    DisconnectCall? disconnectKit,
    ConnectWalletCall? connectWallet,
    KitConnectionReader? readConnection,
  }) : _demoState = demoState,
       _activityLog = activityLog,
       _demoTokenService = demoTokenService,
       _customFetchBalance = fetchBalance,
       _deployPending = deployPending,
       _disconnectKit = disconnectKit,
       _connectWallet = connectWallet,
       _readConnection = readConnection ?? demoState.readKitConnection;

  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;

  /// Optional service used by [deployPendingAndProvision] to provision the
  /// DEMO token after the smart-account contract is deployed. When null the
  /// pending-deploy path completes XLM funding but skips DEMO token deploy +
  /// mint. Tests typically leave this null; the production provider wires the
  /// shared [demoTokenServiceProvider].
  final DemoTokenServiceType? _demoTokenService;

  final BalanceFetcher? _customFetchBalance;
  final DeployPendingCall? _deployPending;
  final DisconnectCall? _disconnectKit;
  final ConnectWalletCall? _connectWallet;
  final KitConnectionReader _readConnection;

  /// Exposes the injected token service so other flows can share the same
  /// instance (e.g. [WalletCreationFlow] reads it via the [MainScreenFlow]
  /// it receives from the wallet-creation screen factory).
  DemoTokenServiceType? get demoTokenService => _demoTokenService;

  // ---- Re-entrancy guard ----

  /// True while [initializeKit] is executing.
  ///
  /// Prevents a second call (e.g. from a re-mount after a hot reload) from
  /// constructing a duplicate kit or racing against an in-flight init.
  bool _isInitializing = false;

  /// True once [restoreSession] has started, so a remounted main screen does
  /// not restore again.
  bool _restoreStarted = false;

  // -------------------------------------------------------------------------
  // Kit initialisation
  // -------------------------------------------------------------------------

  /// Initialises the [OZSmartAccountKit] and registers it in [DemoStateNotifier].
  ///
  /// The method is idempotent: if the kit is already present in
  /// [DemoStateNotifier.kit] or if another call is currently in flight, it
  /// returns immediately.
  ///
  /// On success:
  /// - [DemoStateNotifier.kit] is set to the new kit.
  /// - [DemoStateNotifier.externalAdapter] is set to the shared wallet adapter.
  /// - A global event listener is registered on [kit.events].
  /// - An info entry is appended to the activity log.
  ///
  /// On failure:
  /// - [DemoStateNotifier.bootstrapError] is set to an actionable message.
  /// - An error entry is appended to the activity log.
  /// - The error is not re-thrown (the screen observes [bootstrapError] via
  ///   the provider).
  Future<void> initializeKit() async {
    // Guard: already initialized.
    if (_demoState.kit != null) return;

    // Guard: re-entrancy.
    if (_isInitializing) return;
    _isInitializing = true;

    try {
      // The wallet adapter bridges the active WalletConnector session to the
      // kit's external signer manager. The kit constructs the manager
      // internally from config, so a single shared adapter instance is enough.
      final sharedAdapter = ExternalSignerManagerAdapter()
        ..walletConnector = _demoState.walletConnector;

      // The Ed25519 adapter handles the out-of-process signing path. Keys
      // registered on-demand via kit.externalSigners.addEd25519FromRawKey use
      // the manager's in-process registry and bypass this adapter entirely, so
      // DemoEd25519Adapter.canSignFor returns false for them.
      final demoAdapter = DemoEd25519Adapter();

      final kit = _buildKit(
        externalAdapter: sharedAdapter,
        ed25519Adapter: demoAdapter,
      );

      // Subscribe to kit events BEFORE registering the kit in DemoState so no
      // event emitted synchronously during kit registration is missed.
      _subscribeToKitEvents(kit);

      _demoState.kit = kit;
      _demoState.setExternalAdapter(sharedAdapter);
      _demoState.storeEd25519Adapter(demoAdapter);

      // DEMO token C-address is deterministic (admin keypair + salt are
      // pure constants); deriving it once at init time makes it available
      // to every screen across the kit's lifetime.
      _demoState.updateDemoTokenContract(
        DemoTokenService.deriveContractAddress(),
      );

      _activityLog.success('Smart account kit initialised.');

      // Log which services have an explicit URL.
      if (config.defaultRelayerUrl.isNotEmpty) {
        _activityLog.info('Relayer fee sponsoring enabled');
      }
      if (config.defaultIndexerUrl.isNotEmpty) {
        _activityLog.info('Indexer lookup enabled');
      }
    } catch (e) {
      final message = _actionableMessage(e);
      _demoState.setBootstrapError(message);
      _activityLog.error('Failed to initialize SDK: $message');
    } finally {
      _isInitializing = false;
    }
  }

  // -------------------------------------------------------------------------
  // Session restore
  // -------------------------------------------------------------------------

  /// Reconnects the saved session once per app run, without a passkey prompt.
  ///
  /// Runs under [DemoStateNotifier.runConnectionFlow] and reconciles
  /// [DemoStateNotifier] with the kit's live connection.
  /// [WalletConnectionState.isRestoringSession] is true from the call until
  /// this method ends. The restore logs "Restored from saved session" for a
  /// restored wallet, nothing without a saved session, and one line with the
  /// reason for an error, which leaves the app disconnected. Does nothing
  /// without a kit.
  ///
  /// After the restore, the saved wallet goes into the state, and is removed if
  /// the restore connected it. A failed read, write or removal of the saved
  /// wallet logs its own line, and the start goes on.
  Future<void> restoreSession() async {
    if (_restoreStarted) return;
    final customConnect = _connectWallet;
    final kit = _demoState.kit;
    if (customConnect == null && kit == null) return;
    _restoreStarted = true;
    _demoState.setRestoringSession(true);
    try {
      await _demoState.runConnectionFlow(() async {
        OZConnectWalletResult? result;
        var restoreReturnedNull = false;
        try {
          result = await reconcileConnection(
            demoState: _demoState,
            readConnection: _readConnection,
            // Default options: restore only, never a passkey prompt.
            block: () => customConnect != null
                ? customConnect(const OZConnectWalletOptions())
                : kit!.walletOperations.connectWallet(),
          );
          restoreReturnedNull = result == null;
          if (result is OZConnectWalletConnected) {
            _activityLog.success('Restored from saved session');
          }
        } catch (e) {
          _activityLog.error(
            'Session restore failed: ${classifyError(e).message}',
          );
        }
        await _showSavedWallet(readSession: restoreReturnedNull);
        if (result is OZConnectWalletConnected) {
          await removeSavedWallet(
            connectedContractId: result.contractId,
            demoState: _demoState,
            activityLog: _activityLog,
          );
        }
      });
    } finally {
      _demoState.setRestoringSession(false);
    }
  }

  /// The stored session's wallet goes into the state even when it cannot be
  /// saved. Without one, or without [readSession], the saved wallet does.
  Future<void> _showSavedWallet({required bool readSession}) async {
    final store = _demoState.savedWalletStore;
    if (store == null) return;
    final sessionWallet = readSession ? await _readSessionWallet() : null;
    if (sessionWallet == null) {
      try {
        _demoState.setSavedWallet(await store.read());
      } catch (e) {
        _activityLog.error(
          'Loading the saved wallet failed: ${classifyError(e).message}',
        );
      }
      return;
    }
    _demoState.setSavedWallet(sessionWallet);
    try {
      await store.write(sessionWallet);
    } catch (e) {
      _activityLog.error(
        'Saving the wallet failed: ${classifyError(e).message}',
      );
    }
  }

  /// Null without a stored session and when reading it fails.
  Future<SavedWallet?> _readSessionWallet() async {
    try {
      final session = await _demoState.storage?.getSession();
      return session == null
          ? null
          : (
              credentialId: session.credentialId,
              contractId: session.contractId,
            );
    } catch (e) {
      _activityLog.error(
        'Reading the stored session failed: ${classifyError(e).message}',
      );
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // Balance refresh
  // -------------------------------------------------------------------------

  /// Fetches XLM and DEMO token balances for the connected wallet and updates
  /// [DemoStateNotifier].
  ///
  /// Silently exits when no wallet is connected or no kit is present.
  ///
  /// XLM balance is fetched from the native SAC address
  /// ([config.nativeTokenContract]) via a short-lived [SorobanServer].
  ///
  /// DEMO token balance is only fetched when
  /// [WalletConnectionState.demoTokenContractId] is non-null.
  ///
  /// Cancellation ([WebAuthnCancelled]) propagates to the caller, while other
  /// refresh errors are caught and logged to the activity log at error level.
  /// Stale balance labels remain visible.
  ///
  /// The refresh may run outside the connection lock, so a balance that
  /// arrives after the connection changed (disconnect, another wallet) is
  /// dropped and the refresh ends.
  Future<void> refreshBalances() async {
    final state = _demoState.currentState;
    if (!state.isConnected) return;
    final contractId = state.contractId;
    if (contractId == null) return;
    final scope = state.connectionScope;
    bool connectionChanged() =>
        _demoState.currentState.connectionScope != scope;
    final fetcher = _customFetchBalance;
    if (_demoState.kit == null && fetcher == null) return;
    final fetchBalance = fetcher ?? SACBalanceFetcher.fetchBalance;

    _activityLog.info('Refreshing balances...');

    try {
      final xlm = await fetchBalance(
        contract: config.nativeTokenContract,
        account: contractId,
        rpcUrl: config.rpcUrl,
      );
      if (connectionChanged()) return;
      _demoState.updateXlmBalance(formatStroopsBigIntAsXlm(xlm));
    } on WebAuthnCancelled {
      rethrow;
    } catch (e) {
      _activityLog.error('Failed to refresh balance: ${_actionableMessage(e)}');
    }

    final demoTokenContractId = _demoState.currentState.demoTokenContractId;
    if (demoTokenContractId != null) {
      try {
        final demo = await fetchBalance(
          contract: demoTokenContractId,
          account: contractId,
          rpcUrl: config.rpcUrl,
        );
        if (connectionChanged()) return;
        _demoState.updateDemoTokenBalance(formatStroopsBigIntAsXlm(demo));
      } on WebAuthnCancelled {
        rethrow;
      } catch (e) {
        _activityLog.error(
          'Failed to refresh balance: ${_actionableMessage(e)}',
        );
      }
    }

    _activityLog.info('Balances refreshed.');
  }

  // -------------------------------------------------------------------------
  // Disconnect
  // -------------------------------------------------------------------------

  /// Disconnects the current session, leaving the kit available for reuse.
  ///
  /// Runs under [DemoStateNotifier.runConnectionFlow], invokes
  /// [OZSmartAccountKit.disconnect] when a kit is present, and reconciles
  /// [DemoStateNotifier] with the kit's live connection in `finally`
  /// (including no-kit sync). Logs `'Wallet disconnected.'` only after a
  /// normal completion whose reconciled state is disconnected.
  ///
  /// Rethrows [WebAuthnCancelled] unchanged with its stack after
  /// reconciliation. Other SDK teardown errors are logged and preserve any
  /// surviving kit connection.
  Future<void> disconnect() {
    return _demoState.runConnectionFlow(() async {
      final customDisconnect = _disconnectKit;
      final kit = _demoState.kit;
      var teardownFailed = false;
      try {
        await reconcileConnection(
          demoState: _demoState,
          readConnection: _readConnection,
          block: () async {
            if (customDisconnect != null) {
              await customDisconnect();
            } else if (kit != null) {
              await kit.disconnect();
            }
          },
        );
      } on WebAuthnCancelled {
        rethrow;
      } catch (e) {
        teardownFailed = true;
        _activityLog.error('Disconnect failed: ${_actionableMessage(e)}');
      }

      if (!teardownFailed && !_demoState.currentState.isConnected) {
        _activityLog.info('Wallet disconnected.');
      }
    });
  }

  // -------------------------------------------------------------------------
  // Deploy pending
  // -------------------------------------------------------------------------

  /// Deploys a pending smart account contract for [credentialId], reconciles
  /// [DemoStateNotifier] with the kit's live connection, and provisions XLM
  /// and DEMO balances.
  ///
  /// Used by the creation-result Deploy Now path (and shares its core
  /// orchestration with Connect Wallet -> Pending Deployments).
  ///
  /// Throws [StateError] (logging once) if no kit is initialised. Propagates
  /// [WebAuthnCancelled] unchanged after reconciliation without returning a
  /// result or logging a deployment failure. All other outcomes are returned
  /// in [DeployAndProvisionResult].
  Future<DeployAndProvisionResult> deployPendingAndProvision({
    required String credentialId,
    void Function(String)? onProgress,
  }) async {
    final customDeploy = _deployPending;
    final kit = _demoState.kit;
    if (customDeploy == null && kit == null) {
      _activityLog.error('Deployment failed: kit has not been initialised.');
      throw StateError('Cannot deploy: kit has not been initialised.');
    }

    return deployPendingWalletAndProvision(
      credentialId: credentialId,
      demoState: _demoState,
      activityLog: _activityLog,
      sdkCall: () => customDeploy != null
          ? customDeploy(
              credentialId: credentialId,
              autoFund: true,
              nativeTokenContract: config.nativeTokenContract,
            )
          : kit!.walletOperations.deployPendingCredential(
              credentialId: credentialId,
              autoFund: true,
              nativeTokenContract: config.nativeTokenContract,
            ),
      readConnection: _readConnection,
      refreshBalances: refreshBalances,
      demoTokenService: _demoTokenService,
      startLogMessage: 'Deploying pending contract...',
      onProgress: onProgress,
    );
  }

  // -------------------------------------------------------------------------
  // WalletOperations factory
  // -------------------------------------------------------------------------

  /// Constructs a [WalletOperationsAdapter] wrapping the active kit's wallet
  /// operations manager.
  ///
  /// Returns null when no kit is present in [DemoStateNotifier]. The caller
  /// is responsible for handling the null case (typically by showing an error
  /// and aborting the creation flow).
  ///
  /// Centralising construction here keeps kit manager accessors out of screen
  /// files and satisfies the screens-never-call-SDK architecture rule.
  WalletOperationsAdapter? buildWalletOperations() {
    final kit = _demoState.kit;
    if (kit == null) return null;
    return WalletOperationsAdapter(kit.walletOperations);
  }

  // -------------------------------------------------------------------------
  // Private: kit construction
  // -------------------------------------------------------------------------

  /// Builds the [OZSmartAccountConfig] and kit from [config] and the
  /// platform providers that were injected at app startup.
  ///
  /// [externalAdapter] is the wallet-connector bridge for signing requests
  /// that must be routed to Freighter (web) or a Reown-compatible wallet
  /// (native). The kit injects it into its owned [OZExternalSignerManager].
  ///
  /// [ed25519Adapter] is the out-of-process Ed25519 signing bridge. The kit
  /// injects it into its owned manager as [OZSmartAccountConfig.externalEd25519Adapter].
  /// In-memory Ed25519 keys registered at runtime via
  /// [OZExternalSignerManager.addEd25519FromRawKey] bypass this adapter
  /// (the manager's in-process registry handles them) — [ed25519Adapter]
  /// only handles keys that the demo intentionally keeps out-of-process.
  ///
  /// Throws [BootstrapError] when the App entry point did not inject the
  /// providers. Throws [SmartAccountConfigurationException] when [config] constants are
  /// invalid.
  OZSmartAccountKit _buildKit({
    required ExternalSignerManagerAdapter externalAdapter,
    required DemoEd25519Adapter ed25519Adapter,
  }) {
    final webAuthnProvider = _demoState.webAuthnProvider;
    if (webAuthnProvider == null) {
      throw const BootstrapError(
        'WebAuthn provider was not injected. Check main.dart.',
      );
    }
    final storage = _demoState.storage;
    if (storage == null) {
      throw const BootstrapError(
        'Storage adapter was not injected. Check main.dart.',
      );
    }

    final kitConfig = buildDemoKitConfig(
      webauthnProvider: webAuthnProvider,
      storage: storage,
      externalWallet: externalAdapter,
      externalEd25519Adapter: ed25519Adapter,
    );

    return OZSmartAccountKit.create(config: kitConfig);
  }

  // -------------------------------------------------------------------------
  // Private: kit event subscription
  // -------------------------------------------------------------------------

  /// Registers a global listener on [kit.events] that pipes each emitted
  /// event into the activity log. Each event is converted to a human-readable
  /// entry at appropriate severity. Sensitive values (credential IDs) are
  /// redacted via [redactId].
  void _subscribeToKitEvents(OZSmartAccountKit kit) {
    kit.events.addListener((event) {
      final (level, message) = describeKitEvent(
        event,
        recordCleanupCredentialIds: _demoState.recordCleanupCredentialIds,
      );
      _activityLog.addEntry(message, level: level);
    });
  }

  // -------------------------------------------------------------------------
  // Kit event description (pure, static — testable without a flow instance)
  // -------------------------------------------------------------------------

  /// Converts a [OZSmartAccountEvent] to a [(LogLevel, String)] pair.
  ///
  /// Extracted as a pure static method so tests can verify each mapping
  /// independently without setting up a full kit or flow instance.
  ///
  /// Credential IDs are truncated via [redactId].
  /// Transaction hashes are allowed in full (public on-chain identifiers).
  ///
  /// A sync failure of a credential in [recordCleanupCredentialIds] is info
  /// with the SDK's message: the record cleanup after a signer removal keeps
  /// the record and reports no error.
  static (LogLevel, String) describeKitEvent(
    OZSmartAccountEvent event, {
    Set<String> recordCleanupCredentialIds = const <String>{},
  }) {
    if (event is OZSmartAccountEventWalletConnected) {
      final safeCredId = redactId(event.credentialId);
      return (
        LogLevel.success,
        'Wallet connected: ${truncateAddress(event.contractId)} '
            '(cred: $safeCredId)',
      );
    }
    if (event is OZSmartAccountEventHeadlessConnected) {
      return (
        LogLevel.info,
        'Connected headlessly to ${truncateAddress(event.contractId)}',
      );
    }
    if (event is OZSmartAccountEventWalletDisconnected) {
      return (
        LogLevel.info,
        'Wallet disconnected: ${truncateAddress(event.contractId)}',
      );
    }
    if (event is OZSmartAccountEventCredentialCreated) {
      final safeCredId = redactId(event.credential.credentialId);
      return (LogLevel.success, 'Credential registered: $safeCredId');
    }
    if (event is OZSmartAccountEventCredentialDeleted) {
      final safeCredId = redactId(event.credentialId);
      return (LogLevel.info, 'Credential removed: $safeCredId');
    }
    if (event is OZSmartAccountEventSessionExpired) {
      final safeCredId = redactId(event.credentialId);
      return (
        LogLevel.error,
        'Session expired for ${truncateAddress(event.contractId)} '
            '(cred: $safeCredId). Please reconnect.',
      );
    }
    if (event is OZSmartAccountEventTransactionSigned) {
      final credDesc = event.credentialId != null
          ? redactId(event.credentialId!)
          : 'external';
      return (
        LogLevel.info,
        'Transaction signed for ${truncateAddress(event.contractId)} '
            'via $credDesc',
      );
    }
    if (event is OZSmartAccountEventTransactionSubmitted) {
      // Transaction hashes are public on-chain identifiers — no redaction.
      final level = event.success ? LogLevel.success : LogLevel.error;
      final prefix = event.hash.length > 16
          ? '${event.hash.substring(0, 16)}...'
          : event.hash;
      final msg = event.success
          ? 'Transaction submitted: $prefix'
          : 'Transaction submission failed: $prefix';
      return (level, msg);
    }
    if (event is OZSmartAccountEventCredentialSyncFailed) {
      final safeCredId = redactId(event.credentialId);
      if (recordCleanupCredentialIds.contains(event.credentialId)) {
        final error = event.error;
        return (
          LogLevel.info,
          'Credential check for $safeCredId failed: '
              '${error is SmartAccountException ? error.message : error}',
        );
      }
      return (
        LogLevel.error,
        'Credential sync failed for $safeCredId: '
            '${_actionableMessage(event.error)}',
      );
    }
    // Fallback for any future event types added to the SDK.
    return (LogLevel.info, 'Kit event: ${event.eventTypeName}');
  }

  // -------------------------------------------------------------------------
  // Private: helpers
  // -------------------------------------------------------------------------

  /// Converts any exception to a short, actionable message safe for the UI.
  static String _actionableMessage(Object error) {
    if (error is BootstrapError) return error.message;
    if (error is SACBalanceFetcherError) return error.message;
    if (error is SmartAccountConfigurationException) {
      return 'Configuration error: ${error.message}';
    }
    // Avoid surfacing raw SDK exception messages (may contain XDR/RPC payload
    // fragments). Use a category-level description instead.
    final raw = error.toString().toLowerCase();
    if (raw.contains('network') ||
        raw.contains('socket') ||
        raw.contains('timeout')) {
      return 'Network error. Check your connection and try again.';
    }
    return 'An unexpected error occurred. Please try again.';
  }
}

// ---------------------------------------------------------------------------
// BootstrapError
// ---------------------------------------------------------------------------

/// Thrown by [MainScreenFlow._buildKit] when a required platform provider was
/// not injected before kit initialisation was attempted.
///
/// This is a programming error that occurs when the [main.dart] entry point
/// does not set [DemoStateNotifier.webAuthnProvider] or
/// [DemoStateNotifier.storage] before the first frame renders. It surfaces via
/// [DemoStateNotifier.bootstrapError] rather than propagating to caller code.
final class BootstrapError implements Exception {
  /// Constructs a bootstrap error with an actionable [message].
  const BootstrapError(this.message);

  /// Short, actionable description of why initialisation failed.
  final String message;

  @override
  String toString() => 'BootstrapError: $message';
}
