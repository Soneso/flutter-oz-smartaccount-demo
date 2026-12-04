/// Card displayed after a wallet creation that either left deployment pending
/// (`autoSubmit` was false) or confirmed deployment before a later step failed
/// (`laterStepError != null`).
library;

import 'package:flutter/material.dart';

import '../flows/connection_lifecycle.dart' show DeployAndProvisionResult;
import '../flows/context_rule_builder_types.dart' show WebAuthnCancelled;
import '../flows/wallet_creation_flow.dart';
import '../theme/spacing.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../util/semantic_colors.dart';
import 'loading_button.dart';
import 'result_field.dart';

// ---------------------------------------------------------------------------
// UndeployedResultCard
// ---------------------------------------------------------------------------

/// Displays the outcome of a wallet creation that is either pending on-chain
/// deployment or confirmed on-chain with a later failure.
///
/// Pending outcome (`result.laterStepError == null`):
/// - Header: "Passkey Registered", contract label: "Contract Address (derived)"
/// - Pending banner + "Deploy Now" button (retains real retry after an
///   unconfirmed failure or cancellation; fixed "Deploying contract..." text
///   while deploying; disables "Go to Main Screen" during deploy).
/// - On ordinary success (`deployResult.success`), notifies [onDeploySucceeded]
///   so the parent swaps to [DeployedResultCard] using the deployment result's
///   balances.
/// - On confirmed deployment with a later failure
///   (`!deployResult.success && deployResult.deploymentConfirmed`), transitions
///   to the confirmed-failure presentation and notifies
///   [onDeploymentConfirmedError].
///
/// Confirmed-failure outcome (`result.laterStepError != null`):
/// - Header: "Deployment Confirmed", contract label: "Contract Address"
/// - Displays the verbatim `laterStepError` message in place of the pending
///   banner and omits "Deploy Now" and redeployment guidance.
class UndeployedResultCard extends StatefulWidget {
  /// Creates an [UndeployedResultCard].
  const UndeployedResultCard({
    required this.result,
    required this.onDeployNow,
    required this.onGoToMainScreen,
    this.onDeploySucceeded,
    this.onDeploymentConfirmedError,
    super.key,
  });

  /// The creation result (pending or confirmed with [WalletCreationResult.laterStepError]).
  final WalletCreationResult result;

  /// Called when the user taps "Deploy Now".
  ///
  /// Receives an `onProgress` callback and returns the explicit
  /// [DeployAndProvisionResult] from [MainScreenFlow.deployPendingAndProvision].
  final Future<DeployAndProvisionResult> Function(
    void Function(String progress) onProgress,
  )
  onDeployNow;

  /// Called when the user taps "Go to Main Screen".
  final VoidCallback onGoToMainScreen;

  /// Called only when [onDeployNow] completes with `success == true`.
  final void Function(DeployAndProvisionResult deployResult)? onDeploySucceeded;

  /// Called when [onDeployNow] completes with `success == false` and
  /// `deploymentConfirmed == true`, passing the verbatim confirmed-deployment
  /// failure message.
  final void Function(String laterStepError)? onDeploymentConfirmedError;

  @override
  State<UndeployedResultCard> createState() => _UndeployedResultCardState();
}

class _UndeployedResultCardState extends State<UndeployedResultCard> {
  bool _isDeploying = false;
  String? _deployError;
  String? _confirmedLaterStepError;

  String? get _effectiveLaterStepError =>
      widget.result.laterStepError ?? _confirmedLaterStepError;

  Future<void> _handleDeployNow() async {
    if (_isDeploying || _effectiveLaterStepError != null) return;
    setState(() {
      _isDeploying = true;
      _deployError = null;
    });
    try {
      final deployResult = await widget.onDeployNow((_) {});
      if (!mounted) return;
      if (deployResult.success) {
        widget.onDeploySucceeded?.call(deployResult);
      } else if (deployResult.deploymentConfirmed) {
        final message =
            deployResult.error ?? 'Deployment confirmed. A later step failed.';
        setState(() {
          _confirmedLaterStepError = message;
          _deployError = null;
        });
        widget.onDeploymentConfirmedError?.call(message);
      } else {
        setState(() {
          _deployError = deployResult.error ?? 'Deployment failed.';
        });
      }
    } on WebAuthnCancelled {
      // Cancellation: no error shown, no success callback, retain real retry.
    } catch (e) {
      if (mounted) {
        setState(() {
          _deployError = classifyError(e).message;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isDeploying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final laterStepError = _effectiveLaterStepError;
    final isConfirmedFailure = laterStepError != null;
    final deployFailed = !isConfirmedFailure && _deployError != null;

    final headerText = isConfirmedFailure
        ? 'Deployment Confirmed'
        : 'Passkey Registered';
    final contractLabel = isConfirmedFailure
        ? 'Contract Address'
        : 'Contract Address (derived)';
    final bannerText =
        laterStepError ??
        'The wallet contract has not been deployed to the network yet. '
            'Deploy it now or later from the Connect Wallet screen.';

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: kCardPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              label: headerText,
              child: Text(
                headerText,
                style: textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 16),
            ResultField(
              label: 'Credential ID',
              value: widget.result.credentialId,
              semanticValue: redactId(widget.result.credentialId),
            ),
            const SizedBox(height: 8),
            ResultField(
              label: contractLabel,
              value: widget.result.contractAddress,
            ),
            const SizedBox(height: 12),
            // Pending or confirmed-later-failure banner
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.warningContainer,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colorScheme.onWarningContainer.withAlpha(80),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    color: colorScheme.onWarningContainer,
                    size: 16,
                    semanticLabel: '',
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      bannerText,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onWarningContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!isConfirmedFailure) ...[
              const SizedBox(height: 16),
              LoadingButton(
                label: 'Deploy Now',
                loadingLabel: 'Deploying...',
                enabled: !_isDeploying,
                isLoading: _isDeploying,
                action: _handleDeployNow,
              ),
              Semantics(
                liveRegion: true,
                label: 'Deploying contract',
                enabled: _isDeploying,
                child: _isDeploying
                    ? Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Center(
                          child: Text(
                            'Deploying contract...',
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurface.withAlpha(160),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              Semantics(
                liveRegion: true,
                label: deployFailed ? (_deployError ?? '') : 'Deploy error',
                enabled: deployFailed,
                child: deployFailed
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const SizedBox(height: 8),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: colorScheme.errorContainer.withAlpha(180),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: colorScheme.error.withAlpha(120),
                              ),
                            ),
                            child: Text(
                              _deployError!,
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onErrorContainer,
                              ),
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Try Deploy Now again or retry from Connect '
                            'Wallet -> Pending Deployments.',
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
            ],
            const SizedBox(height: 16),
            LoadingButton(
              label: 'Go to Main Screen',
              style: LoadingButtonStyle.outlined,
              enabled: !_isDeploying,
              action: () async => widget.onGoToMainScreen(),
            ),
          ],
        ),
      ),
    );
  }
}
