/// Shared connection-lifecycle helpers for creation, connection, pending
/// deployment, and disconnect flows.
///
/// Centralizes:
/// - [reconcileConnection]: mirrors the kit's live connection into
///   [DemoStateNotifier] in `finally` on every outcome (success, null,
///   ambiguity, cancellation, or error), propagating [WebAuthnCancelled]
///   unchanged with its stack trace.
/// - [removeSavedWallet]: drops the saved wallet once it has connected.
/// - [DeployAndProvisionResult]: explicit outcome returned by both pending
///   deployment entry points ([MainScreenFlow.deployPendingAndProvision] and
///   [WalletConnectionFlow.retryPendingDeploy]).
/// - [deployPendingWalletAndProvision]: shared lock, snapshot, reconciliation,
///   confirmed-deployment later-failure classification, balance refresh,
///   progress, and DEMO token provisioning.
library;

import 'package:meta/meta.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../token/demo_token_service.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import 'wallet_creation_error.dart';

// ---------------------------------------------------------------------------
// DeployAndProvisionResult
// ---------------------------------------------------------------------------

/// Result of deploying a pending credential and provisioning it with tokens.
///
/// Shared by both pending-deployment entry points (the creation result card
/// and Connect Wallet -> Pending Deployments).
///
/// - Ordinary success: [success] is true, [deploymentConfirmed] is true,
///   [error] is null, and balances reflect this attempt's refresh.
/// - Confirmed deployment with a later failure: [success] is false,
///   [deploymentConfirmed] is true, [xlmBalance] is `'0.0'`,
///   [demoTokenBalance] is null, and [error] carries the verbatim
///   confirmed-deployment failure message.
/// - Unconfirmed failure: [success] is false, [deploymentConfirmed] is false,
///   [xlmBalance] is `'0.0'`, [demoTokenBalance] is null, and [error] carries
///   the classified failure message.
@immutable
final class DeployAndProvisionResult {
  /// Constructs a pending-deployment outcome.
  const DeployAndProvisionResult({
    required this.success,
    required this.deploymentConfirmed,
    required this.xlmBalance,
    this.demoTokenBalance,
    this.demoMintError,
    this.error,
  });

  /// True when deployment and XLM funding succeeded.
  final bool success;

  /// True on success or when deployment confirmed on-chain before a later
  /// step failed; false when deployment confirmation was not proven.
  final bool deploymentConfirmed;

  /// Refreshed XLM balance on success, or `'0.0'` on failure.
  final String xlmBalance;

  /// Refreshed DEMO token balance after minting, or null when minting was
  /// skipped, failed (non-fatal), or deployment failed.
  final String? demoTokenBalance;

  /// The readable DEMO mint failure on a successful deployment whose mint
  /// failed, null otherwise.
  final String? demoMintError;

  /// Display-ready failure message (including the verbatim confirmed-deployment
  /// failure message when [deploymentConfirmed] is true and [success] is
  /// false), or null on success.
  final String? error;
}

// ---------------------------------------------------------------------------
// Reconciliation & confirmed-deployment failure formatting
// ---------------------------------------------------------------------------

/// Executes [block] and mirrors the kit's live connection into [demoState] in
/// `finally`, before any balance refresh or provisioning runs.
///
/// Reconciles on every outcome: normal return, null, ambiguity,
/// [WebAuthnCancelled], and arbitrary errors. Rethrows exceptions (including
/// [WebAuthnCancelled]) unchanged with their original stack trace.
///
/// Callers must hold [DemoStateNotifier.runConnectionFlow].
Future<T> reconcileConnection<T>({
  required DemoStateNotifier demoState,
  required KitConnectionReader readConnection,
  required Future<T> Function() block,
}) async {
  try {
    return await block();
  } finally {
    final snapshot = readConnection();
    demoState.applyConnection(snapshot.contractId, snapshot.credentialId);
  }
}

/// Drops the saved wallet once [connectedContractId] is its contract. A failed
/// removal is logged, and the state drops it anyway.
Future<void> removeSavedWallet({
  required String connectedContractId,
  required DemoStateNotifier demoState,
  required ActivityLogNotifier activityLog,
}) async {
  final saved = demoState.currentState.savedWallet;
  if (saved?.contractId != connectedContractId) return;
  try {
    await demoState.savedWalletStore!.remove();
  } catch (e) {
    activityLog.error(
      'Removing the saved wallet failed: ${classifyError(e).message}',
    );
  }
  demoState.setSavedWallet(null);
}

/// Formats the `<error>` portion of a confirmed-deployment failure message.
///
/// Uses [WalletCreationError.actionableMessage] for that type, and
/// [classifyError] for everything else.
String formatLaterStepErrorDetail(Object error) {
  if (error is WalletCreationError) {
    return error.actionableMessage;
  }
  return classifyError(error).message;
}

/// Builds and logs the confirmed-deployment failure message exactly once:
/// `Deployment confirmed. A later step failed: <error>`.
String logDeploymentConfirmedError(
  Object error,
  ActivityLogNotifier activityLog,
) {
  final detail = formatLaterStepErrorDetail(error);
  final message = 'Deployment confirmed. A later step failed: $detail';
  activityLog.error(message);
  return message;
}

/// Returns the error of a failed `autoFund` outcome, or null when funding
/// succeeded or did not run.
///
/// The SDK returns the created, connected wallet when only its funding
/// failed, so a non-null value ends the flow as a step that failed after the
/// confirmed deployment.
Object? failedFundingError(OZFundWalletResult? fundResult) {
  if (fundResult == null || fundResult.success) return null;
  // The SDK type leaves `error` nullable; a failed outcome without one still
  // reads as a funding failure.
  return fundResult.error ??
      const DemoError(
        message: 'Wallet funding failed.',
        category: DemoErrorCategory.onChain,
      );
}

// ---------------------------------------------------------------------------
// Shared pending-deployment orchestration
// ---------------------------------------------------------------------------

/// Deploys a pending credential and provisions XLM / DEMO balances under
/// [demoState]'s shared connection-flow lock.
///
/// Emits `'Deploying contract...'` before the SDK deploy call and
/// `'Deploying demo token...'` before DEMO provisioning.
///
/// Reconciles first and rethrows [WebAuthnCancelled] unchanged with its
/// original stack trace (returning no result and logging no deployment
/// failure). All other SDK failures are classified against the pre-call
/// connection snapshot: confirmation requires a non-null contract that differs
/// from the pre-call contract AND a connected credential matching
/// [credentialId]. A returned deployment whose `fundResult` reports a failure
/// is a confirmed deployment with a later failure. After every confirmed
/// deployment with a later failure, balances are refreshed and DEMO
/// provisioning is skipped; an unconfirmed failure refreshes nothing.
Future<DeployAndProvisionResult> deployPendingWalletAndProvision({
  required String credentialId,
  required DemoStateNotifier demoState,
  required ActivityLogNotifier activityLog,
  required Future<OZDeployPendingResult> Function() sdkCall,
  required KitConnectionReader readConnection,
  required Future<void> Function() refreshBalances,
  required DemoTokenServiceType? demoTokenService,
  required String startLogMessage,
  void Function(String)? onProgress,
}) {
  return demoState.runConnectionFlow(() async {
    final previousContract = readConnection().contractId;
    activityLog.info(startLogMessage);
    onProgress?.call('Deploying contract...');

    final OZDeployPendingResult deployResult;
    try {
      deployResult = await reconcileConnection(
        demoState: demoState,
        readConnection: readConnection,
        block: sdkCall,
      );
    } on WebAuthnCancelled {
      // Already reconciled by reconcileConnection's finally; propagate
      // unchanged with original stack, no result, and no failure log.
      rethrow;
    } catch (e) {
      final state = demoState.currentState;
      final contract = state.contractId;
      final connectedCredential = state.credentialId;
      final confirmed =
          contract != null &&
          contract != previousContract &&
          connectedCredential == credentialId;
      if (confirmed) {
        return _confirmedLaterStepFailure(e, activityLog, refreshBalances);
      }
      final errorMessage = formatLaterStepErrorDetail(e);
      activityLog.error('Deployment failed: $errorMessage');
      return DeployAndProvisionResult(
        success: false,
        deploymentConfirmed: false,
        xlmBalance: '0.0',
        error: errorMessage,
      );
    }

    final fundingError = failedFundingError(deployResult.fundResult);
    if (fundingError != null) {
      return _confirmedLaterStepFailure(
        fundingError,
        activityLog,
        refreshBalances,
      );
    }

    activityLog.success(
      'Deployment succeeded: ${truncateAddress(deployResult.contractId)}',
    );
    await refreshBalances();

    final recipientContractId =
        demoState.currentState.contractId ?? deployResult.contractId;
    onProgress?.call('Deploying demo token...');
    final provisioning = await provisionDemoTokens(
      service: demoTokenService,
      demoState: demoState,
      activityLog: activityLog,
      onRefreshBalances: refreshBalances,
      recipientContractId: recipientContractId,
    );

    final xlmBalance = demoState.currentState.xlmBalance ?? '0.0';
    return DeployAndProvisionResult(
      success: true,
      deploymentConfirmed: true,
      xlmBalance: xlmBalance,
      demoTokenBalance: provisioning.balance,
      demoMintError: provisioning.mintError,
    );
  });
}

/// Logs [error] once as a step that failed after the confirmed deployment,
/// refreshes the balances in the state, and returns the matching
/// confirmed-failure result.
Future<DeployAndProvisionResult> _confirmedLaterStepFailure(
  Object error,
  ActivityLogNotifier activityLog,
  Future<void> Function() refreshBalances,
) async {
  final message = logDeploymentConfirmedError(error, activityLog);
  await refreshBalances();
  return DeployAndProvisionResult(
    success: false,
    deploymentConfirmed: true,
    xlmBalance: '0.0',
    error: message,
  );
}
