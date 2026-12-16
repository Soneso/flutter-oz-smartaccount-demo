/// Edit-mode result card.
///
/// Renders one of three variants based on the [ContextRuleEditResult]:
///
/// - Full success — `successBackground` container, `All Changes Applied`
///   title, per-hash copy rows, a `Done` button that pops the route.
/// - Partial success (auth-guard pause) — `partialBackground` container,
///   `Partial Update` title, hash rows, and the auth-guard message. No
///   `Done` button — the user resubmits the remaining diff on the same
///   screen.
/// - Failure — error container, `Update Failed` title, sanitised error
///   message, and the failed-step description. No `Done` button.
///
/// The hash rows expose a per-hash `Copy` button that copies the full
/// hash and posts a `Hash copied` snackbar.
///
/// Every variant lists the result's passkey confirmation offers through
/// [PasskeyConfirmOffers], which the create-mode result card shares.
library;

import 'package:flutter/material.dart';

import '../flows/context_rule_builder_types.dart' show PasskeyConfirmOffer;
import '../flows/context_rule_edit_types.dart';
import '../theme/spacing.dart';
import '../util/format_utils.dart' show redactId, truncateCredentialId;
import '../util/semantic_colors.dart';
import 'copyable_hash_row.dart';
import 'loading_button.dart';

// ---------------------------------------------------------------------------
// EditSuccessCard
// ---------------------------------------------------------------------------

/// Edit-mode result card.
class EditSuccessCard extends StatelessWidget {
  /// Creates an edit result card.
  const EditSuccessCard({
    required this.result,
    required this.onDone,
    required this.confirmOffers,
    required this.onConfirmOffer,
    super.key,
  });

  /// The result to render.
  final ContextRuleEditResult result;

  /// Called when the user taps `Done` (full-success variant only).
  final VoidCallback onDone;

  /// The result's passkey confirmation offers that are still open.
  final List<PasskeyConfirmOffer> confirmOffers;

  /// Runs the confirmation of an offer; see [PasskeyConfirmOffers.onConfirm].
  final Future<String?> Function(PasskeyConfirmOffer offer) onConfirmOffer;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final isFullSuccess = result.success && !result.partialDueToAuthGuard;
    final isPartial = result.success && result.partialDueToAuthGuard;

    final Color background;
    final Color titleColor;
    final Color bodyColor;
    final String title;

    if (isFullSuccess) {
      background = colorScheme.successBackground;
      titleColor = colorScheme.successForeground;
      bodyColor = colorScheme.successForeground;
      title = 'All Changes Applied';
    } else if (isPartial) {
      background = colorScheme.partialBackground;
      titleColor = colorScheme.partialForeground;
      bodyColor = colorScheme.partialForeground;
      title = 'Partial Update';
    } else {
      background = colorScheme.errorContainer;
      titleColor = colorScheme.onErrorContainer;
      bodyColor = colorScheme.onErrorContainer;
      title = 'Update Failed';
    }

    return Container(
      width: double.infinity,
      padding: kCardPadding,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
      ),
      // The outer Semantics is a [liveRegion] so the card content is announced
      // as soon as it appears after the edit submission resolves.
      child: Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: titleColor,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${result.completedOperations} of ${result.totalOperations} '
              'operation(s) completed',
              style: textTheme.bodySmall?.copyWith(color: bodyColor),
            ),
            if (result.transactionHashes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'Transaction Hashes',
                style: textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: bodyColor,
                ),
              ),
              const SizedBox(height: 6),
              for (final hash in result.transactionHashes)
                CopyableHashRow(
                  hash: hash,
                  color: bodyColor,
                  snackbarMessage: 'Hash copied',
                ),
            ],
            if (confirmOffers.isNotEmpty)
              PasskeyConfirmOffers(
                offers: confirmOffers,
                onConfirm: onConfirmOffer,
                color: bodyColor,
              ),
            if (result.authGuardMessage != null) ...[
              const SizedBox(height: 12),
              Text(
                result.authGuardMessage!,
                style: textTheme.bodySmall?.copyWith(color: bodyColor),
              ),
            ],
            if (result.error != null) ...[
              const SizedBox(height: 12),
              // Text, not SelectableText, so the message reaches the
              // semantics tree as a label.
              SelectionArea(
                child: Text(
                  result.error!,
                  style: textTheme.bodySmall
                      ?.copyWith(color: colorScheme.onErrorContainer),
                ),
              ),
            ],
            if (result.failedStep != null) ...[
              const SizedBox(height: 6),
              Text(
                'Failed at: ${result.failedStep}',
                style: textTheme.bodySmall
                    ?.copyWith(color: colorScheme.onErrorContainer),
              ),
            ],
            if (isFullSuccess) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: Semantics(
                  container: true,
                  button: true,
                  label: 'Done. Close edit context rule screen.',
                  excludeSemantics: true,
                  onTap: onDone,
                  child: FilledButton(
                    onPressed: onDone,
                    child: const Text('Done'),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// PasskeyConfirmOffers
// ---------------------------------------------------------------------------

/// The confirmation offers of a context-rule result card.
class PasskeyConfirmOffers extends StatelessWidget {
  /// Creates the offer rows.
  const PasskeyConfirmOffers({
    required this.offers,
    required this.onConfirm,
    required this.color,
    super.key,
  });

  /// The passkeys to offer, in display order.
  final List<PasskeyConfirmOffer> offers;

  /// Runs the confirmation of an offer; resolves to null on success,
  /// otherwise to the message for display.
  final Future<String?> Function(PasskeyConfirmOffer offer) onConfirm;

  /// Text color matching the surrounding card.
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final offer in offers)
          _OfferRow(
            key: ValueKey<String>(offer.credentialId),
            offer: offer,
            onConfirm: onConfirm,
            color: color,
          ),
      ],
    );
  }
}

class _OfferRow extends StatefulWidget {
  const _OfferRow({
    required this.offer,
    required this.onConfirm,
    required this.color,
    super.key,
  });

  final PasskeyConfirmOffer offer;
  final Future<String?> Function(PasskeyConfirmOffer offer) onConfirm;
  final Color color;

  @override
  State<_OfferRow> createState() => _OfferRowState();
}

class _OfferRowState extends State<_OfferRow> {
  String? _error;

  Future<void> _confirm() async {
    setState(() => _error = null);
    final error = await widget.onConfirm(widget.offer);
    if (!mounted) return;
    setState(() => _error = error);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final offer = widget.offer;
    final ruleId = offer.stillSignerOf;
    final sentence = ruleId == null
        ? 'This asks for the new passkey once.'
        : 'This passkey is still a signer of rule #$ruleId. Let it connect '
              'on this device.';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Passkey ${truncateCredentialId(offer.credentialId)}',
            style: textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              color: widget.color,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            sentence,
            style: textTheme.bodySmall?.copyWith(color: widget.color),
          ),
          const SizedBox(height: 6),
          // The container names the passkey the button confirms.
          Semantics(
            container: true,
            label: 'Passkey ${redactId(offer.credentialId)}',
            child: LoadingButton(
              label: 'Let this passkey connect on this device',
              loadingLabel: 'Waiting for the passkey...',
              style: LoadingButtonStyle.outlined,
              action: _confirm,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                style: textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
