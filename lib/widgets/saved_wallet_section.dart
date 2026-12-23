/// The saved wallet and the button that connects it.
library;

import 'package:flutter/material.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show WebAuthnCancelled;

import '../flows/wallet_connection_flow.dart' show ConnectionResultConnected;
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import 'inline_error_banner.dart';
import 'loading_button.dart';

class SavedWalletSection extends StatefulWidget {
  const SavedWalletSection({
    required this.address,
    required this.isEnabled,
    required this.onConnect,
    super.key,
  });

  final String address;

  /// Asked when the button is built and again at the tap, because a built
  /// button can outlast the answer.
  final bool Function() isEnabled;

  /// Null means that no wallet was found.
  final Future<ConnectionResultConnected?> Function() onConnect;

  @override
  State<SavedWalletSection> createState() => _SavedWalletSectionState();
}

class _SavedWalletSectionState extends State<SavedWalletSection> {
  String? _error;

  Future<void> _connect() async {
    if (!widget.isEnabled()) return;
    setState(() => _error = null);
    final result = await widget.onConnect();
    if (result == null && mounted) {
      setState(() => _error = 'No wallet found for this passkey');
    }
  }

  void _showError(Object error) {
    if (error is WebAuthnCancelled || !mounted) return;
    setState(() => _error = classifyError(error).message);
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        Text(
          truncateAddress(widget.address, chars: 12),
          style: textTheme.bodyMedium?.copyWith(fontFamily: 'monospace'),
        ),
        const SizedBox(height: 8),
        Text(
          'This device has a wallet from an earlier version of the app. '
          'Connect to it.',
          textAlign: TextAlign.center,
          style: textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        LoadingButton(
          label: 'Connect to Your Wallet',
          loadingLabel: 'Connecting...',
          enabled: widget.isEnabled(),
          action: _connect,
          onError: _showError,
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: InlineErrorBanner(message: error)),
        ],
      ],
    );
  }
}
