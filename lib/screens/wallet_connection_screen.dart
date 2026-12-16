/// Wallet connection screen.
///
/// Guides the user through connecting to an existing smart account wallet
/// with a passkey or by its address, or deploying a pending wallet. All SDK interaction is delegated to
/// [WalletConnectionFlow]; this widget only manages form state and the UI
/// response to flow outcomes.
///
/// Screens-never-call-SDK rule:
/// This file must not reference SDK kit classes or manager accessors directly.
/// Only [WalletConnectionFlow] calls into the SDK.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../flows/context_rule_builder_types.dart'
    show OZCredentialDeploymentStatus, OZStoredCredential, WebAuthnCancelled;
import '../flows/wallet_connection_flow.dart';
import '../navigation/routes.dart';
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../state/main_screen_flow_provider.dart';
import '../theme/spacing.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../util/semantic_colors.dart';
import '../widgets/contract_picker_sheet.dart';
import '../widgets/inline_error_banner.dart';
import '../widgets/loading_button.dart';
import '../widgets/pending_credential_card.dart';
import '../widgets/styled_text_field.dart';

// ---------------------------------------------------------------------------
// WalletConnectionScreen
// ---------------------------------------------------------------------------

/// Screen for connecting to an existing smart account wallet.
///
/// The screen drives [WalletConnectionFlow], which owns all SDK interactions.
/// This widget reads from [DemoStateNotifier] and [ActivityLogNotifier] via
/// Riverpod and never calls the SDK directly.
///
/// Sections (stacked):
/// - Connect with Passkey (session restore with WebAuthn fallback).
/// - Open Wallet by Address (contract address, no passkey).
/// - Pending Deployments (shown when the list is non-empty).
///
/// State:
/// - [_activeSection] tracks which section is in-flight (only one at a time).
/// - Every handler checks and sets [_activeSection] synchronously before
///   async work, including reserving it before opening the delete dialog.
/// - Contract-picker finalization continues the passkey section.
/// - Every action is disabled while the saved session is restored at start.
class WalletConnectionScreen extends ConsumerStatefulWidget {
  /// Creates a [WalletConnectionScreen].
  ///
  /// [flow] is the optional injected flow. When null (production), the screen
  /// resolves a flow from the active kit at action time.
  const WalletConnectionScreen({this.flow, super.key});

  /// Optional injected [WalletConnectionFlow] for testing.
  final WalletConnectionFlow? flow;

  @override
  ConsumerState<WalletConnectionScreen> createState() =>
      _WalletConnectionScreenState();
}

class _WalletConnectionScreenState
    extends ConsumerState<WalletConnectionScreen> {
  // ---- Form state (Open Wallet by Address) ----

  final _addressController = TextEditingController();
  String? _addressFieldError;

  // ---- Connection section state ----

  ConnectionSection? _activeSection;

  // ---- Per-section inline errors ----

  String? _passkeyError;
  String? _addressError;

  // ---- Pending credentials ----

  List<OZStoredCredential> _pendingCredentials = const [];

  /// Per-credential deployment error keyed by credentialId.
  final Map<String, String> _pendingErrors = {};

  /// Credential ID currently being deployed (for per-card spinner & progress).
  String? _deployingCredentialId;

  /// Dynamic phase text for the currently deploying pending row.
  String? _deployProgress;

  // -------------------------------------------------------------------------
  // Lifecycle
  // -------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    _addressController.addListener(_onAddressChanged);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _loadPendingCredentials(),
    );
  }

  @override
  void dispose() {
    _addressController.removeListener(_onAddressChanged);
    _addressController.dispose();
    super.dispose();
  }

  void _onAddressChanged() {
    final v = _addressController.text;
    final err = v.isNotEmpty && !isValidContractAddress(v)
        ? 'Must be a valid Stellar contract address (C...)'
        : null;
    setState(() => _addressFieldError = err);
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // Observe both connection presence and credential identity so a
    // wallet-to-wallet transition updates pending-row retry visibility even
    // when isConnected stays true.
    final isConnected = ref.watch(
      demoStateProvider.select((s) => s.isConnected),
    );
    final connectedCredentialId = ref.watch(
      demoStateProvider.select((s) => s.credentialId),
    );
    final restoring = ref.watch(
      demoStateProvider.select((s) => s.isRestoringSession),
    );
    final kitPresent =
        !restoring &&
        (widget.flow != null ||
            isConnected ||
            ref.read(demoStateProvider.notifier).hasKit);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Connect Wallet'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back',
          onPressed: () => popOrGoMain(context),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: kCardPadding,
          children: [
            _buildPasskeySection(context, kitPresent: kitPresent),
            const SizedBox(height: 16),
            _buildAddressSection(context, kitPresent: kitPresent),
            if (_pendingCredentials.isNotEmpty) ...[
              const SizedBox(height: 16),
              _buildPendingSection(
                context,
                kitPresent: kitPresent,
                connectedCredentialId: connectedCredentialId,
              ),
            ],
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Connect with Passkey
  // -------------------------------------------------------------------------

  Widget _buildPasskeySection(BuildContext context, {required bool kitPresent}) {
    final disabled = _activeSection != null || !kitPresent;
    return _buildCard(
      context,
      title: 'Connect with Passkey',
      description:
          'Choose a passkey. Opens the wallet it created, or the wallet this '
          'device approved it for.',
      children: [
        const SizedBox(height: 12),
        Semantics(
          enabled: !disabled,
          hint: disabled && _activeSection != null
              ? 'Disabled, another connection in progress.'
              : null,
          child: LoadingButton(
            label: 'Connect with Passkey',
            loadingLabel: 'Connecting...',
            enabled: !disabled,
            isLoading: _activeSection == ConnectionSection.passkey,
            action: _handleConnectWithPasskey,
          ),
        ),
        if (_passkeyError != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            enabled: _passkeyError != null,
            child: InlineErrorBanner(message: _passkeyError!),
          ),
        ],
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Open Wallet by Address
  // -------------------------------------------------------------------------

  Widget _buildAddressSection(BuildContext context, {required bool kitPresent}) {
    final disabled = _activeSection != null || !kitPresent;
    final addressText = _addressController.text;
    final connectDisabled =
        disabled || _addressFieldError != null || addressText.isEmpty;
    return _buildCard(
      context,
      title: 'Open Wallet by Address',
      description:
          'Opens a wallet by its address without a passkey. Nothing about the '
          'wallet is verified, and every action asks which signers sign.',
      children: [
        const SizedBox(height: 12),
        StyledTextField(
          controller: _addressController,
          label: 'Contract Address',
          hint: 'C...',
          enabled: !disabled,
          validator: (v) => v.isNotEmpty && !isValidContractAddress(v)
              ? 'Must be a valid Stellar contract address (C...)'
              : null,
        ),
        const SizedBox(height: 12),
        Semantics(
          enabled: !connectDisabled,
          hint: connectDisabled && _activeSection != null
              ? 'Disabled, another connection in progress.'
              : null,
          child: LoadingButton(
            label: 'Open Wallet',
            loadingLabel: 'Opening...',
            enabled: !connectDisabled,
            isLoading: _activeSection == ConnectionSection.address,
            action: _handleOpenWalletByAddress,
          ),
        ),
        if (_addressError != null) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            enabled: _addressError != null,
            child: InlineErrorBanner(message: _addressError!),
          ),
        ],
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Pending Deployments
  // -------------------------------------------------------------------------

  Widget _buildPendingSection(
    BuildContext context, {
    required bool kitPresent,
    required String? connectedCredentialId,
  }) {
    final count = _pendingCredentials.length;
    return _buildCard(
      context,
      title: 'Pending Deployments ($count)',
      description:
          'These credentials were registered without confirmed on-chain '
          'deployment, including wallets created with auto-deploy disabled. '
          'Deploy a pending wallet here or delete the credential.',
      children: [
        for (final credential in _pendingCredentials) ...[
          PendingCredentialCard(
            credentialId: credential.credentialId,
            contractId: credential.contractId,
            nickname: credential.nickname,
            enabled: _activeSection == null && kitPresent,
            isDeploying: _deployingCredentialId == credential.credentialId,
            deployProgress: _deployingCredentialId == credential.credentialId
                ? _deployProgress
                : null,
            showRetryDeploy:
                _deployingCredentialId == credential.credentialId ||
                credential.credentialId != connectedCredentialId,
            occupied:
                credential.deploymentStatus ==
                OZCredentialDeploymentStatus.occupied,
            errorMessage: _pendingErrors[credential.credentialId],
            onRetryDeploy: () => _handleRetryDeploy(credential.credentialId),
            onDelete: () => _handleDeletePending(credential.credentialId),
          ),
        ],
      ],
    );
  }

  // -------------------------------------------------------------------------
  // Card builder
  // -------------------------------------------------------------------------

  Widget _buildCard(
    BuildContext context, {
    required String title,
    required String description,
    required List<Widget> children,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      color: colorScheme.cardBackground,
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
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Handlers
  // -------------------------------------------------------------------------

  Future<void> _handleConnectWithPasskey() async {
    if (_activeSection != null) return;
    setState(() {
      _activeSection = ConnectionSection.passkey;
      _passkeyError = null;
    });
    try {
      final flow = _resolveFlow();
      if (flow == null) {
        if (mounted) {
          setState(() => _passkeyError = 'No wallet found for this passkey');
        }
        return;
      }
      final result = await flow.connectWithPasskey();
      if (!mounted) return;
      if (result == null) {
        setState(() => _passkeyError = 'No wallet found for this passkey');
        return;
      }
      await _handleResult(result);
    } on WebAuthnCancelled {
      // No error shown on user cancellation.
    } catch (e) {
      if (mounted) {
        setState(() => _passkeyError = classifyError(e).message);
      }
    } finally {
      _activeSection = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> _handleOpenWalletByAddress() async {
    if (_activeSection != null) return;
    final address = _addressController.text.trim();
    if (!isValidContractAddress(address)) {
      setState(() {
        _addressFieldError = 'Must be a valid Stellar contract address (C...)';
      });
      return;
    }
    setState(() {
      _activeSection = ConnectionSection.address;
      _addressError = null;
    });
    try {
      final flow = _resolveFlow();
      if (flow == null) {
        if (mounted) {
          setState(
            () => _addressError =
                'Could not open the wallet at the provided address',
          );
        }
        return;
      }
      await flow.openWalletByAddress(address);
      _popToMain();
    } catch (e) {
      if (mounted) {
        setState(() => _addressError = classifyError(e).message);
      }
    } finally {
      _activeSection = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> _handleRetryDeploy(String credentialId) async {
    if (_activeSection != null) return;
    setState(() {
      _activeSection = ConnectionSection.pending;
      _deployingCredentialId = credentialId;
      _deployProgress = 'Deploying...';
      _pendingErrors.remove(credentialId);
    });
    try {
      final flow = _resolveFlow();
      if (flow == null) return;
      final result = await flow.retryPendingDeploy(
        credentialId: credentialId,
        onProgress: (msg) {
          if (mounted) {
            setState(() => _deployProgress = msg);
          }
        },
      );
      if (!mounted) return;
      if (result.success) {
        await _loadPendingCredentials();
        if (!mounted) return;
        _popToMain();
      } else if (result.deploymentConfirmed) {
        setState(() {
          _pendingErrors[credentialId] =
              result.error ?? 'Deployment confirmed. A later step failed.';
        });
      } else {
        setState(() {
          _pendingErrors[credentialId] = result.error ?? 'Deployment failed.';
        });
      }
    } on WebAuthnCancelled {
      // No error shown on user cancellation; busy state clears in finally.
    } catch (e) {
      if (mounted) {
        setState(() {
          _pendingErrors[credentialId] = classifyError(e).message;
        });
      }
    } finally {
      _activeSection = null;
      _deployingCredentialId = null;
      _deployProgress = null;
      if (mounted) setState(() {});
    }
  }

  Future<void> _handleDeletePending(String credentialId) async {
    if (_activeSection != null) return;
    // Reserve busy state synchronously before opening the confirmation dialog
    // so connect and other pending actions cannot run while awaiting user
    // confirmation. Never sets deployment progress.
    setState(() {
      _activeSection = ConnectionSection.pending;
      _pendingErrors.remove(credentialId);
    });
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Delete pending credential?'),
          content: const Text('This cannot be undone.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final flow = _resolveFlow();
      if (flow == null) return;
      final deleted = await flow.deletePendingCredential(
        credentialId: credentialId,
      );
      if (!mounted) return;
      if (deleted) {
        await _loadPendingCredentials();
      }
    } finally {
      _activeSection = null;
      if (mounted) setState(() {});
    }
  }

  // -------------------------------------------------------------------------
  // Picker / disambiguation
  // -------------------------------------------------------------------------

  /// Handles a [ConnectionResult] of Connect with Passkey.
  ///
  /// Connected -> pop. Ambiguous -> show picker while keeping the passkey
  /// section reserved, then continue through [_finalizePicker].
  Future<void> _handleResult(ConnectionResult result) async {
    if (result is ConnectionResultConnected) {
      _popToMain();
      return;
    }
    if (result is ConnectionResultAmbiguous) {
      if (!mounted) return;
      final chosen = await ContractPickerSheet.show(
        context: context,
        candidates: result.candidates,
      );
      if (!mounted) return;
      if (chosen == null) return;
      await _finalizePicker(
        credentialId: result.credentialId,
        contractAddress: chosen,
      );
    }
  }

  /// Finalizes an ambiguous connection as the continuation of the passkey
  /// section (whose busy guard already owns [_activeSection]).
  Future<void> _finalizePicker({
    required String credentialId,
    required String contractAddress,
  }) async {
    if (_activeSection != null &&
        _activeSection != ConnectionSection.passkey) {
      return;
    }
    setState(() {
      _activeSection = ConnectionSection.passkey;
      _passkeyError = null;
    });
    final flow = _resolveFlow();
    if (flow == null) return;
    final result = await flow.finalizeAmbiguous(
      credentialId: credentialId,
      contractAddress: contractAddress,
    );
    if (!mounted) return;
    if (result != null) {
      _popToMain();
    } else {
      setState(() => _passkeyError = 'No wallet found for this passkey');
    }
  }

  // -------------------------------------------------------------------------
  // Pending credentials
  // -------------------------------------------------------------------------

  Future<void> _loadPendingCredentials() async {
    final flow = _resolveFlow();
    if (flow == null) return;
    final pending = await flow.loadPendingCredentials();
    if (mounted) {
      setState(() => _pendingCredentials = pending);
    }
  }

  // -------------------------------------------------------------------------
  // Navigation
  // -------------------------------------------------------------------------

  void _popToMain() {
    if (!mounted) return;
    context.go(AppRoutes.main);
  }

  // -------------------------------------------------------------------------
  // Flow resolver
  // -------------------------------------------------------------------------

  /// Resolves the active [WalletConnectionFlow], or returns null when the kit
  /// is not yet initialised.
  WalletConnectionFlow? _resolveFlow() {
    if (widget.flow != null) return widget.flow;
    final demoState = ref.read(demoStateProvider.notifier);
    final activityLog = ref.read(activityLogProvider.notifier);
    final mainFlow = ref.read(mainScreenFlowProvider);
    return buildWalletConnectionFlow(
      demoState: demoState,
      activityLog: activityLog,
      mainScreenFlow: mainFlow,
    );
  }
}
