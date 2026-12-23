/// Business logic for the wallet creation screen.
///
/// [WalletCreationFlow] is the single entry point for wallet creation. The
/// [WalletCreationScreen] delegates every SDK interaction here; screens must
/// not call into the SDK directly.
///
/// Re-entrancy:
/// [createWallet] uses a synchronous [_isCreating] check outside the shared
/// connection-flow lock so a concurrent second call fails immediately with
/// [WalletCreationError.creationFailed] instead of queuing. The connection-
/// changing body runs inside [DemoStateNotifier.runConnectionFlow].
///
/// Failure modes (see [WalletCreationError]):
/// - [WalletCreationError.invalidUsername]: before any SDK call.
/// - [WalletCreationError.userCanceled]: passkey sheet dismissed by user.
/// - [WalletCreationError.webAuthnKeyFormatInvalid]: structural key check
///   when deployment is not confirmed.
/// - [WalletCreationError.creationFailed]: SDK or network error when
///   deployment is not confirmed, or reentrancy.
///
/// When deployment is confirmed on-chain and a later step (such as funding or
/// the post-call key format check) fails, [createWallet] returns a
/// [WalletCreationResult] carrying [WalletCreationResult.laterStepError]
/// instead of throwing.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../config/demo_config.dart' as config;
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../token/demo_token_service.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../wallet/wallet_operations_adapter.dart';
import 'connection_lifecycle.dart';
import 'main_screen_flow.dart';
import 'wallet_creation_error.dart';

export 'wallet_creation_error.dart';

// ---------------------------------------------------------------------------
// WalletCreationResult
// ---------------------------------------------------------------------------

/// Outcome of a [WalletCreationFlow.createWallet] call: passkey registration
/// (pending deployment), confirmed deployment, or confirmed deployment with a
/// later failure ([laterStepError]).
///
/// When `autoSubmit` was false, the passkey is registered and deployment is
/// signed without submitting or connecting; [transactionHash] and
/// [laterStepError] are null and the user can deploy from the creation result
/// or Connect Wallet -> Pending Deployments.
final class WalletCreationResult {
  /// Constructs a wallet-creation result.
  const WalletCreationResult({
    required this.contractAddress,
    required this.credentialId,
    this.xlmBalance,
    this.demoTokenBalance,
    this.demoMintError,
    this.transactionHash,
    this.laterStepError,
  });

  /// Smart account contract address (C-address) of the newly created wallet
  /// (derived when pending, confirmed when deployed).
  final String contractAddress;

  /// Base64URL-encoded WebAuthn credential identifier.
  final String credentialId;

  /// XLM balance string after creation, `'0.0'` on confirmed later failure,
  /// or null when pending or unavailable.
  final String? xlmBalance;

  /// DEMO token balance string after minting, or null when pending, not
  /// minted, or balance unavailable.
  final String? demoTokenBalance;

  /// The readable DEMO mint failure when the wallet deployed but the mint
  /// failed, null otherwise.
  final String? demoMintError;

  /// On-chain transaction hash for the deploy transaction, or null when
  /// deployment is pending, confirmed with a later failure, or the SDK did
  /// not surface a hash.
  final String? transactionHash;

  /// Non-null only when deployment confirmed on-chain and a later step failed;
  /// carries the verbatim confirmed-deployment failure message.
  final String? laterStepError;
}

// ---------------------------------------------------------------------------
// WalletCreationFlow
// ---------------------------------------------------------------------------

/// Business logic for the wallet creation screen.
///
/// Construct once per screen instance, passing the Riverpod notifiers and
/// required SDK adapter as direct dependencies. This makes the flow fully
/// unit-testable without requiring a widget environment.
final class WalletCreationFlow {
  /// Constructs a flow with injected dependencies.
  WalletCreationFlow({
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
    required WalletOperationsType walletOperations,
    DemoTokenServiceType? demoTokenService,
    MainScreenFlow? mainScreenFlow,
    KitConnectionReader? readConnection,
  }) : _demoState = demoState,
       _activityLog = activityLog,
       _walletOperations = walletOperations,
       _demoTokenService = demoTokenService,
       _mainScreenFlow = mainScreenFlow,
       _readConnection = readConnection ?? demoState.readKitConnection;

  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;
  final WalletOperationsType _walletOperations;
  final DemoTokenServiceType? _demoTokenService;
  final MainScreenFlow? _mainScreenFlow;
  final KitConnectionReader _readConnection;

  // ---- Re-entrancy guard ----

  /// True while [createWallet] is executing.
  ///
  /// Checked synchronously outside [DemoStateNotifier.runConnectionFlow] so a
  /// concurrent second creation call fails immediately instead of queuing.
  bool _isCreating = false;

  // -------------------------------------------------------------------------
  // Public: createWallet
  // -------------------------------------------------------------------------

  /// Creates a new smart account wallet.
  ///
  /// Happy path:
  /// 1. Validates [username] (non-empty, non-whitespace-only).
  /// 2. Acquires [DemoStateNotifier.runConnectionFlow], snapshots the existing
  ///    kit connection, calls [WalletOperationsType.createWallet], and
  ///    reconciles [DemoStateNotifier] with the kit's live connection in
  ///    `finally` before any validation, refresh, or provisioning.
  /// 3. Runs the demo-layer credential public key format check on the returned
  ///    public key (verifies 65-byte uncompressed secp256r1 format with 0x04
  ///    prefix).
  /// 4. When [autoSubmit] is true, refreshes balances via
  ///    [MainScreenFlow.refreshBalances] and attempts DEMO token minting via
  ///    [provisionDemoTokens] (mint failure is non-fatal; cancellation is
  ///    re-mapped to [WalletCreationError.userCanceled]).
  /// 5. When [autoSubmit] is false (build-only), preserves any existing
  ///    connection (or stays disconnected) and skips balance refresh and
  ///    minting without copying an older wallet's balances.
  ///
  /// If the SDK result reports failed funding, or deployment confirmed
  /// on-chain (the reconciled kit connected a new contract distinct from the
  /// pre-call contract with both IDs non-null) and a later step threw, logs
  /// and returns a [WalletCreationResult] carrying
  /// [WalletCreationResult.laterStepError], after a balance refresh and
  /// without the success log and minting. Otherwise throws
  /// [WalletCreationError] without a balance refresh.
  Future<WalletCreationResult> createWallet({
    required String username,
    required bool autoSubmit,
    Function(String)? onProgress,
  }) async {
    if (_isCreating) {
      throw const WalletCreationError.creationFailed('already in progress');
    }
    _isCreating = true;
    try {
      final trimmed = _validateUsername(username);
      // autoFund mirrors autoSubmit: funding only applies when the contract
      // is deployed immediately.
      final autoFund = autoSubmit;
      onProgress?.call('Creating wallet...');

      return await _demoState.runConnectionFlow(() async {
        try {
          return await _createWithinLock(
            userName: trimmed,
            autoSubmit: autoSubmit,
            autoFund: autoFund,
            onProgress: onProgress,
          );
        } on WebAuthnCancelled {
          _activityLog.info('Wallet creation cancelled by user.');
          throw const WalletCreationError.userCanceled();
        } on WalletCreationError catch (e) {
          _activityLog.error('Wallet creation failed: ${e.actionableMessage}');
          rethrow;
        } catch (e) {
          final classified = classifyError(e);
          _activityLog.error('Wallet creation failed: ${classified.message}');
          throw WalletCreationError.creationFailed(classified.message);
        }
      });
    } finally {
      _isCreating = false;
    }
  }

  // -------------------------------------------------------------------------
  // Private: createWallet sub-steps
  // -------------------------------------------------------------------------

  /// Runs the SDK creation call, reconciliation, key-format check,
  /// confirmed-deployment later-failure classification (thrown errors and a
  /// failed `fundResult`), and optional post-deploy provisioning under the
  /// shared connection lock.
  ///
  /// Rethrows [WebAuthnCancelled] unchanged with its original stack trace
  /// after reconciliation; outer [createWallet] maps it to
  /// [WalletCreationError.userCanceled].
  Future<WalletCreationResult> _createWithinLock({
    required String userName,
    required bool autoSubmit,
    required bool autoFund,
    Function(String)? onProgress,
  }) async {
    final previousContract = _readConnection().contractId;
    final safeName = safeUserNameForLog(userName);
    _activityLog.info('Creating wallet for "$safeName"...');

    final OZCreateWalletResult sdkResult;
    try {
      sdkResult = await reconcileConnection(
        demoState: _demoState,
        readConnection: _readConnection,
        block: () => _walletOperations.createWallet(
          userName: userName,
          autoSubmit: autoSubmit,
          autoFund: autoFund,
          nativeTokenContract: autoFund ? config.nativeTokenContract : null,
        ),
      );
      _verifyCredentialPublicKey(sdkResult);
    } on WebAuthnCancelled {
      // Already reconciled by reconcileConnection's finally; propagate
      // unchanged to outer presentation without confirmed-failure classification.
      rethrow;
    } catch (e) {
      final state = _demoState.currentState;
      final confirmedContract = state.contractId;
      final confirmedCredential = state.credentialId;
      final confirmed =
          confirmedContract != null &&
          confirmedCredential != null &&
          confirmedContract != previousContract;
      if (confirmed) {
        return _laterStepFailure(
          contractAddress: confirmedContract,
          credentialId: confirmedCredential,
          error: e,
        );
      }
      rethrow;
    }

    final fundingError = failedFundingError(sdkResult.fundResult);
    if (fundingError != null) {
      return _laterStepFailure(
        contractAddress: sdkResult.contractId,
        credentialId: sdkResult.credentialId,
        error: fundingError,
      );
    }

    _logCreationSuccess(sdkResult: sdkResult, autoSubmit: autoSubmit);

    if (!autoSubmit) {
      // Build-only: kit did not connect the new pending wallet. Skip balance
      // refresh and minting, and never copy an older wallet's balances.
      return WalletCreationResult(
        contractAddress: sdkResult.contractId,
        credentialId: sdkResult.credentialId,
        transactionHash: sdkResult.transactionHash,
      );
    }

    await _refreshBalancesIfPossible();
    final xlmBalance = _demoState.currentState.xlmBalance;
    onProgress?.call('Deploying demo token...');
    final provisioning = await _attemptMint(sdkResult: sdkResult);

    return WalletCreationResult(
      contractAddress: sdkResult.contractId,
      credentialId: sdkResult.credentialId,
      xlmBalance: xlmBalance,
      demoTokenBalance: provisioning.balance,
      demoMintError: provisioning.mintError,
      transactionHash: sdkResult.transactionHash,
    );
  }

  /// Logs [error] once as a step that failed after the confirmed deployment,
  /// refreshes the balances in the state, and returns the confirmed-failure
  /// result: no transaction hash, XLM `'0.0'`, and no DEMO balance.
  Future<WalletCreationResult> _laterStepFailure({
    required String contractAddress,
    required String credentialId,
    required Object error,
  }) async {
    final message = logDeploymentConfirmedError(error, _activityLog);
    await _refreshBalancesIfPossible();
    return WalletCreationResult(
      contractAddress: contractAddress,
      credentialId: credentialId,
      xlmBalance: '0.0',
      laterStepError: message,
    );
  }

  /// Validates the username and returns the trimmed value.
  ///
  /// Throws [WalletCreationError.invalidUsername] when empty after trimming.
  String _validateUsername(String username) {
    final trimmed = username.trim();
    if (trimmed.isEmpty) {
      throw const WalletCreationError.invalidUsername(
        'Username must not be empty.',
      );
    }
    return trimmed;
  }

  /// Verifies that the credential public key returned by the SDK is a valid
  /// 65-byte uncompressed secp256r1 key with the required 0x04 prefix.
  ///
  /// This is a post-call structural format check, not a ceremony or freshness
  /// check. The platform authenticator enforces origin binding, type, and
  /// crossOrigin at the ceremony layer; the SDK independently validates COSE
  /// key extraction before returning [OZCreateWalletResult].
  ///
  /// Does not log directly: the caller classifies the failure against the
  /// reconciled connection state so confirmed deployments produce a single
  /// confirmed-failure log entry and unconfirmed failures produce a single
  /// creation-failure log.
  void _verifyCredentialPublicKey(OZCreateWalletResult sdkResult) {
    final key = sdkResult.publicKey;
    final isValid = key.length == 65 && key[0] == 0x04;
    if (!isValid) {
      final reason =
          'Credential public key is not a valid uncompressed secp256r1 key '
          '(expected 65 bytes starting with 0x04, got ${key.length} bytes).';
      throw WalletCreationError.webAuthnKeyFormatInvalid(reason);
    }
  }

  /// Logs creation or passkey-registration success after kit reconciliation.
  void _logCreationSuccess({
    required OZCreateWalletResult sdkResult,
    required bool autoSubmit,
  }) {
    final shortAddr = truncateAddress(sdkResult.contractId);
    final safeCredId = redactId(sdkResult.credentialId);
    if (autoSubmit) {
      _activityLog.success(
        'Wallet created and deployed: $shortAddr (cred: $safeCredId)',
      );
    } else {
      _activityLog.success(
        'Passkey registered: $shortAddr (cred: $safeCredId) '
        '— deployment pending.',
      );
    }
  }

  /// Refreshes XLM and DEMO token balances by delegating to [_mainScreenFlow].
  ///
  /// When [_mainScreenFlow] is null (unit tests with no main screen) the
  /// refresh is skipped. Non-cancellation errors are logged by
  /// [MainScreenFlow] internally.
  Future<void> _refreshBalancesIfPossible() async {
    await _mainScreenFlow?.refreshBalances();
  }

  /// Attempts to mint DEMO tokens when [_demoTokenService] is non-null.
  ///
  /// Delegates to [provisionDemoTokens] so the orchestration is identical to
  /// the creation-result and Connect Wallet -> Pending Deployments deploy
  /// paths. Mint failure is non-fatal: the shared helper logs it and returns
  /// it as [DemoTokenProvisioning.mintError].
  Future<DemoTokenProvisioning> _attemptMint({required OZCreateWalletResult sdkResult}) {
    return provisionDemoTokens(
      service: _demoTokenService,
      demoState: _demoState,
      activityLog: _activityLog,
      onRefreshBalances: () async =>
          _mainScreenFlow?.refreshBalances() ?? Future<void>.value(),
      recipientContractId: sdkResult.contractId,
    );
  }

  // -------------------------------------------------------------------------
  // Helpers (pure, static — testable without a flow instance)
  // -------------------------------------------------------------------------

  /// Returns a log-safe representation of [username].
  ///
  /// Truncates to 32 characters, strips non-ASCII characters and newlines,
  /// then passes through [redactMessage].
  static String safeUserNameForLog(String username) {
    final truncated = username.length > 32
        ? username.substring(0, 32)
        : username;
    final buffer = StringBuffer();
    for (final codeUnit in truncated.codeUnits) {
      if (codeUnit >= 0x20 && codeUnit <= 0x7E) {
        buffer.writeCharCode(codeUnit);
      }
    }
    return redactMessage(buffer.toString());
  }
}
