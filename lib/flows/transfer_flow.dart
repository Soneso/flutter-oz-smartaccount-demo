/// Business logic for token transfers from a smart account.
///
/// [TransferFlow] is the single entry point for all transfer operations.
/// The [TransferScreen] delegates every SDK interaction here; screens must
/// not call into the SDK directly.
///
/// Three transfer variants:
/// - Single-signer simple ([transfer]): one passkey, direct SDK call.
/// - Single-signer smart-account auth ([transfer]): same API; context rules
///   handled transparently by the SDK.
/// - Multi-signer ([multiSignerTransfer]): explicit signer list; caller must
///   register delegated keypairs beforehand via [registerDelegatedKeypairs].
///
/// Signer discovery:
/// [loadAvailableSigners] fetches context rules and extracts signers and the
/// signer requirement so the screen can decide between the single-signer and
/// multi-signer paths.
library;

import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../config/demo_config.dart' as config;
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../util/keypair_registration.dart';
import '../util/recording_webauthn_provider.dart';
import '../util/selected_signer_builder.dart' show SelectedSignerBuilder;
import 'main_screen_flow.dart';
import 'multi_signer_registrar.dart';
import 'signer_info.dart';

export 'signer_info.dart';

// ---------------------------------------------------------------------------
// TransferResult
// ---------------------------------------------------------------------------

/// Outcome of a [TransferFlow.transfer] or [TransferFlow.multiSignerTransfer] call.
final class TransferResult {
  /// Constructs a transfer result.
  const TransferResult({
    required this.transactionHash,
    required this.amount,
    required this.tokenLabel,
    required this.recipient,
  });

  /// On-chain transaction hash.
  final String transactionHash;

  /// Amount transferred, as the human-readable decimal string supplied by the user.
  final String amount;

  /// Token ticker ("XLM" or "DEMO").
  final String tokenLabel;

  /// Recipient address.
  final String recipient;
}

// ---------------------------------------------------------------------------
// TransactionOperationsType
// ---------------------------------------------------------------------------

/// Abstraction over [OZTransactionOperations.transfer] used by
/// [TransferFlow].
///
/// Allows unit tests to inject a mock without running real network operations.
abstract interface class TransactionOperationsType {
  /// Transfers tokens; triggers a WebAuthn ceremony.
  ///
  /// [decimals] selects the amount scale: the known native decimals for the
  /// native token (skipping the on-chain `decimals()` read), or null to let
  /// the SDK fetch the token's own decimals.
  Future<OZTransactionResult> transfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    int? decimals,
  });
}

/// Default production adapter backed by [OZTransactionOperations].
final class TransactionOperationsAdapter implements TransactionOperationsType {
  /// Constructs the adapter from the live [OZTransactionOperations] instance.
  const TransactionOperationsAdapter(this._ops);

  final OZTransactionOperations _ops;

  @override
  Future<OZTransactionResult> transfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    int? decimals,
  }) {
    return _ops.transfer(
      tokenContract: tokenContract,
      recipient: recipient,
      amount: amount,
      decimals: decimals,
    );
  }
}

// ---------------------------------------------------------------------------
// MultiSignerManagerType
// ---------------------------------------------------------------------------

/// Abstraction over [OZMultiSignerManager.multiSignerTransfer] used by
/// [TransferFlow].
abstract interface class MultiSignerManagerType {
  /// Transfers tokens signed by the explicit [selectedSigners] list.
  ///
  /// [decimals] selects the amount scale: the known native decimals for the
  /// native token (skipping the on-chain `decimals()` read), or null to let
  /// the SDK fetch the token's own decimals.
  Future<OZTransactionResult> multiSignerTransfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    required List<OZSelectedSigner> selectedSigners,
    int? decimals,
  });
}

/// Default production adapter backed by [OZMultiSignerManager].
final class MultiSignerManagerAdapter implements MultiSignerManagerType {
  /// Constructs the adapter from the live [OZMultiSignerManager] instance.
  const MultiSignerManagerAdapter(this._manager);

  final OZMultiSignerManager _manager;

  @override
  Future<OZTransactionResult> multiSignerTransfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    required List<OZSelectedSigner> selectedSigners,
    int? decimals,
  }) {
    return _manager.multiSignerTransfer(
      tokenContract: tokenContract,
      recipient: recipient,
      amount: amount,
      selectedSigners: selectedSigners,
      decimals: decimals,
    );
  }
}

// ---------------------------------------------------------------------------
// ContextRuleManagerType
// ---------------------------------------------------------------------------

/// Abstraction over [OZContextRuleManager.listContextRules] used by
/// [TransferFlow.loadAvailableSigners].
abstract interface class ContextRuleManagerType {
  /// Returns all active parsed context rules for the connected contract.
  Future<List<OZParsedContextRule>> listContextRules();
}

/// Default production adapter backed by [OZContextRuleManager].
final class ContextRuleManagerAdapter implements ContextRuleManagerType {
  /// Constructs the adapter from the live [OZContextRuleManager] instance.
  const ContextRuleManagerAdapter(this._manager);

  final OZContextRuleManager _manager;

  @override
  Future<List<OZParsedContextRule>> listContextRules() =>
      _manager.listContextRules();
}

// ---------------------------------------------------------------------------
// TransferFlow
// ---------------------------------------------------------------------------

/// Business logic for the token-transfer screen.
///
/// Construct once per screen instance, passing the Riverpod notifiers and
/// SDK adapters as direct dependencies. The [TransferScreen] holds one
/// [TransferFlow] for its lifetime.
///
/// Thread safety:
/// All public methods are `async`. [_isTransferring] guards against
/// concurrent in-flight transfer calls. The screen's [LoadingButton]
/// provides the primary re-entrancy guard; this flag is an additional
/// safeguard for callers outside the button.
final class TransferFlow with MultiSignerRegistrar {
  /// Constructs a flow with injected dependencies.
  ///
  /// [demoState] and [activityLog] are the Riverpod notifiers.
  /// [transactionOperations] is the SDK adapter for single-signer transfers.
  /// [multiSignerManager] is the SDK adapter for multi-signer transfers.
  /// [contextRuleManager] is the SDK adapter for loading signers.
  /// [mainScreenFlow] is used for balance refresh after a successful transfer;
  /// when null the refresh is skipped (unit-test mode).
  TransferFlow({
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
    required TransactionOperationsType transactionOperations,
    required MultiSignerManagerType multiSignerManager,
    required ContextRuleManagerType contextRuleManager,
    MainScreenFlow? mainScreenFlow,
    Future<int> Function()? latestLedger,
  }) : _demoState = demoState,
       _activityLog = activityLog,
       _transactionOperations = transactionOperations,
       _multiSignerManager = multiSignerManager,
       _contextRuleManager = contextRuleManager,
       _mainScreenFlow = mainScreenFlow,
       _latestLedger = latestLedger;

  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;
  final TransactionOperationsType _transactionOperations;
  final MultiSignerManagerType _multiSignerManager;
  final ContextRuleManagerType _contextRuleManager;
  final MainScreenFlow? _mainScreenFlow;

  /// Reads the latest ledger, against which rule expiry is judged.
  final Future<int> Function()? _latestLedger;

  // ---- MultiSignerRegistrar ----

  @override
  DemoStateNotifier get registrarDemoState => _demoState;

  // ---- Re-entrancy guard ----

  /// True while a transfer is executing.
  bool _isTransferring = false;

  // -------------------------------------------------------------------------
  // Public: loadAvailableSigners
  // -------------------------------------------------------------------------

  /// Loads the signers of the connected smart account and the signers that a
  /// transfer or an approval on [tokenContract] must carry, from one read of
  /// the context rules.
  ///
  /// The connected credential ID from [DemoStateNotifier] marks the matching
  /// passkey entry with [SignerInfo.isConnectedCredential]. Returns an empty
  /// success when the wallet is not connected, and a failure carrying the
  /// classified error when the rules do not load.
  Future<LoadAvailableSignersResult> loadAvailableSigners({
    required String tokenContract,
  }) async {
    final state = _demoState.currentState;
    if (!state.isConnected) {
      return const LoadAvailableSignersResult.success(<SignerInfo>[]);
    }
    try {
      final rules = await _contextRuleManager.listContextRules();
      final signers = _extractSigners(
        rules,
        connectedCredentialId: state.credentialId,
      );
      // The SDK authorizes the token call as a call to the token contract.
      final choice = await loadSignerRequirement(
        rules: rules,
        context: OZContextRuleTypeCallContract(tokenContract),
        availableSigners: signers,
        latestLedger: _latestLedger,
        storage: _demoState.storage,
      );
      return LoadAvailableSignersResult.success(
        signers,
        requirement: choice.requirement,
        storedCredentialIds: choice.storedCredentialIds,
      );
    } catch (e) {
      final classified = classifyError(
        e,
        context: 'Failed to load available signers',
      );
      _activityLog.error(classified.message);
      return LoadAvailableSignersResult.failure(classified);
    }
  }

  // -------------------------------------------------------------------------
  // Public: transfer (single-signer)
  // -------------------------------------------------------------------------

  /// Transfers tokens using the connected passkey (single-signer path).
  ///
  /// Triggers one WebAuthn authentication ceremony, then submits the
  /// transaction. On success, refreshes XLM and DEMO balances.
  ///
  /// Throws:
  /// - [WebAuthnCancelled] when the user dismisses the passkey prompt.
  /// - Any SDK exception (e.g. [SmartAccountTransactionException]) for network or
  ///   on-chain failures.
  ///
  /// Caller must check [_isTransferring] before calling; the guard prevents
  /// concurrent calls.
  Future<TransferResult> transfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    required String tokenLabel,
  }) async {
    if (_isTransferring) {
      throw StateError('A transfer is already in progress.');
    }
    _isTransferring = true;
    try {
      final shortRecipient = truncateAddress(recipient);
      _activityLog.info(
        'Transferring $amount $tokenLabel to $shortRecipient...',
      );

      final result = await withReadableRuleErrors(
        () => _transactionOperations.transfer(
          tokenContract: tokenContract,
          recipient: recipient,
          amount: amount,
          decimals: _transferDecimals(tokenContract),
        ),
      );

      if (!result.success) {
        throw DemoError(
          message: result.error ?? 'Transfer failed',
          category: DemoErrorCategory.onChain,
        );
      }

      final hash = result.hash ?? '';
      _activityLog.success(
        'Transfer successful! Hash: ${truncateAddress(hash)}',
      );

      await _refreshBalances();

      return TransferResult(
        transactionHash: hash,
        amount: amount,
        tokenLabel: tokenLabel,
        recipient: recipient,
      );
    } finally {
      _isTransferring = false;
    }
  }

  // -------------------------------------------------------------------------
  // Public: multiSignerTransfer
  // -------------------------------------------------------------------------

  /// Transfers tokens using an explicit list of signers (multi-signer path).
  ///
  /// The caller must invoke [registerDelegatedKeypairs] before calling this
  /// method so the external signer adapter can sign auth entries for
  /// delegated Stellar account signers.
  ///
  /// On success, refreshes XLM and DEMO balances.
  ///
  /// Throws:
  /// - [WebAuthnCancelled] when the user dismisses any passkey prompt.
  /// - Any SDK exception for network or on-chain failures.
  Future<TransferResult> multiSignerTransfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    required String tokenLabel,
    required List<OZSelectedSigner> selectedSigners,
  }) async {
    if (_isTransferring) {
      throw StateError('A transfer is already in progress.');
    }
    _isTransferring = true;
    try {
      final shortRecipient = truncateAddress(recipient);
      _activityLog.info(
        'Multi-signer transfer: $amount $tokenLabel to $shortRecipient '
        '(${selectedSigners.length} signer(s))',
      );

      final result = await withReadableRuleErrors(
        () => _multiSignerManager.multiSignerTransfer(
          tokenContract: tokenContract,
          recipient: recipient,
          amount: amount,
          selectedSigners: selectedSigners,
          decimals: _transferDecimals(tokenContract),
        ),
      );

      if (!result.success) {
        throw DemoError(
          message: result.error ?? 'Transfer failed',
          category: DemoErrorCategory.onChain,
        );
      }

      final hash = result.hash ?? '';
      _activityLog.success(
        'Multi-signer transfer successful! Hash: ${truncateAddress(hash)}',
      );

      await _refreshBalances();

      return TransferResult(
        transactionHash: hash,
        amount: amount,
        tokenLabel: tokenLabel,
        recipient: recipient,
      );
    } finally {
      _isTransferring = false;
    }
  }

  // -------------------------------------------------------------------------
  // Public: registerEd25519Keypairs (in-process custody path)
  // -------------------------------------------------------------------------

  /// Registers Ed25519 signer keypairs into the kit-owned manager's in-process
  /// registry so the multi-signer pipeline can sign with them.
  ///
  /// The keys are kept entirely in-process; [DemoEd25519Adapter] is NOT
  /// consulted for keys registered here (the manager resolves them from its
  /// own in-memory registry first). This is the in-process custody path.
  ///
  /// Throws on registration failure after rolling back successfully registered
  /// entries — callers must not proceed after an error is thrown.
  Future<void> registerEd25519Keypairs(
    Map<Ed25519SignerIdentity, Uint8List> ed25519Secrets,
  ) {
    return KeypairRegistration.registerEd25519Keypairs(
      _demoState.externalSigners,
      ed25519Secrets,
    );
  }

  // -------------------------------------------------------------------------
  // Public: withMultiSignerRegistration
  // -------------------------------------------------------------------------

  /// Registers all multi-signer signing material, runs [body], then clears
  /// the registered material in a `finally`.
  ///
  /// Registers the delegated G-address keypairs via [registerDelegatedKeypairs]
  /// (from [MultiSignerRegistrar]) and the Ed25519 secrets via
  /// [registerEd25519Keypairs] (the in-process custody path), then runs [body]
  /// and returns its value. Both registrations run inside the guarded region so
  /// a failure during Ed25519 registration still clears the delegated keypairs
  /// that were registered first; nothing leaks on success, failure, or
  /// cancellation.
  ///
  /// Registration failures propagate to the caller after cleanup so the call
  /// site can classify them with its own context. [body] is invoked only when
  /// both registrations succeed.
  Future<R> withMultiSignerRegistration<R>({
    required Map<String, String> delegatedKeyPairs,
    required Map<Ed25519SignerIdentity, Uint8List> ed25519Secrets,
    required Future<R> Function() body,
  }) {
    return runWithMultiSignerRegistration(
      delegatedKeyPairs: delegatedKeyPairs,
      ed25519Secrets: ed25519Secrets,
      registerEd25519: registerEd25519Keypairs,
      body: body,
    );
  }

  // -------------------------------------------------------------------------
  // Public: isSinglePasskeyTransfer
  // -------------------------------------------------------------------------

  /// Returns true when [selectedSigners] contains only the connected passkey
  /// (i.e. one [OZSelectedSignerPasskey] with no additional signers).
  ///
  /// Used to route the confirm action in the signer-picker sheet: when true
  /// the fast [transfer] path is used instead of [multiSignerTransfer].
  bool isSinglePasskeyTransfer(List<OZSelectedSigner> selectedSigners) {
    if (selectedSigners.length != 1) return false;
    final first = selectedSigners.first;
    if (first is! OZSelectedSignerPasskey) return false;
    // When the signer has no credential ID bytes it represents the connected
    // passkey — use the fast single-signer path.
    return first.credentialIdBytes == null;
  }

  // -------------------------------------------------------------------------
  // Public: buildSelectedSigners
  // -------------------------------------------------------------------------

  /// Converts [SignerInfo] choices into [OZSelectedSigner] entries consumed by
  /// [multiSignerTransfer].
  ///
  /// Delegates to [SelectedSignerBuilder.fromInfos], threading the kit's
  /// storage adapter so passkey signers carry their stored authenticator
  /// transports (enabling cross-device authentication).
  Future<List<OZSelectedSigner>> buildSelectedSigners(
    List<SignerInfo> signers,
  ) => SelectedSignerBuilder.fromInfos(signers, storage: _demoState.storage);

  // -------------------------------------------------------------------------
  // Public: resolveTokenContract
  // -------------------------------------------------------------------------

  /// Returns the token contract address for the given [tokenKey].
  ///
  /// "xlm" maps to [config.nativeTokenContract].
  /// "demo" maps to [DemoStateNotifier.currentState.demoTokenContractId].
  /// Returns null when the DEMO token contract is not yet deployed.
  String? resolveTokenContract(String tokenKey) {
    if (tokenKey == _tokenKeyXlm) return config.nativeTokenContract;
    return _demoState.currentState.demoTokenContractId;
  }

  // -------------------------------------------------------------------------
  // Public: validateRecipient
  // -------------------------------------------------------------------------

  /// Validates the recipient address.
  ///
  /// Returns null on success, or an error string on failure.
  /// Delegates to [validateStellarAddress], threading the connected contract
  /// ID as [selfAddress] to detect self-transfers.
  String? validateRecipient(String value) {
    return validateStellarAddress(
      value,
      selfAddress: _demoState.currentState.contractId,
    );
  }

  // -------------------------------------------------------------------------
  // Public: validateDelegatedSecret
  // -------------------------------------------------------------------------

  /// Validates a delegated signer secret seed against its registered address.
  ///
  /// Returns null when [seed] is a valid Stellar secret seed whose derived
  /// public key matches [address]. Returns a non-null error string on any
  /// validation failure.
  ///
  /// Widgets must delegate to this method rather than importing the Stellar
  /// SDK directly.
  String? validateDelegatedSecret(String address, String seed) {
    if (seed.isEmpty) {
      return 'Secret key is required for this signer.';
    }
    if (!StrKey.isValidStellarSecretSeed(seed)) {
      return 'Must be a valid Stellar secret key (S...).';
    }
    try {
      final kp = KeyPair.fromSecretSeed(seed);
      if (kp.accountId != address) {
        return 'Secret key does not match this signer\'s address.';
      }
    } catch (_) {
      return 'Must be a valid Stellar secret key (S...).';
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Public: validateEd25519Secret
  // -------------------------------------------------------------------------

  /// Validates a hex-encoded Ed25519 secret seed against [expectedPublicKey].
  ///
  /// [hexInput] must be a lowercase hex string of exactly
  /// [SmartAccountConstants.ed25519SecretSeedSize] * 2 characters. The derived
  /// public key must match [expectedPublicKey] byte-for-byte.
  ///
  /// Returns a record whose [rawSeed] field carries the decoded seed bytes on
  /// success, and whose [error] field carries a user-facing message on failure.
  /// Exactly one of the two fields is non-null.
  static ({Uint8List? rawSeed, String? error}) validateEd25519Secret(
    Uint8List expectedPublicKey,
    String hexInput,
  ) {
    const seedSize = SmartAccountConstants.ed25519SecretSeedSize;
    const hexLen = seedSize * 2;
    const badSecretMessage =
        'Secret key must be $hexLen hex characters ($seedSize bytes).';

    final Uint8List rawSeed;
    final KeyPair keypair;
    try {
      if (hexInput.length != hexLen) throw const FormatException('bad length');
      rawSeed = Util.hexToBytes(hexInput);
      keypair = KeyPair.fromSecretSeedList(rawSeed);
    } catch (_) {
      return (rawSeed: null, error: badSecretMessage);
    }

    final derivedPublicKey = Uint8List.fromList(keypair.publicKey);
    if (!_bytesEqual(derivedPublicKey, expectedPublicKey)) {
      return (
        rawSeed: null,
        error: "Secret key does not match this signer's public key.",
      );
    }

    return (rawSeed: rawSeed, error: null);
  }

  // -------------------------------------------------------------------------
  // Public: validateAmount
  // -------------------------------------------------------------------------

  /// Validates the amount string.
  ///
  /// Returns null on success, or an error string on failure.
  ///
  /// [availableBalance] is the user's current token balance as a decimal
  /// string. When provided and the entered amount exceeds it, returns
  /// `'Exceeds available balance'`.
  ///
  /// A leading sign is rejected by [stellarDecimalAmountPattern] as
  /// `'Must be a valid number'`.
  static String? validateAmount(String value, {double? availableBalance}) {
    if (value.isEmpty) return null;
    if (value.toLowerCase().contains('e')) {
      return 'Scientific notation is not supported';
    }
    if (!stellarDecimalAmountPattern.hasMatch(value)) {
      return 'Must be a valid number';
    }
    final parsed = double.tryParse(value);
    if (parsed == null) {
      return 'Must be a valid number';
    }
    if (parsed <= 0) {
      return 'Must be greater than zero';
    }
    if (availableBalance != null && parsed > availableBalance) {
      return 'Exceeds available balance';
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Public: classifyTransferError
  // -------------------------------------------------------------------------

  /// Maps a raw exception to a user-facing error message.
  ///
  /// Delegates to [classifyActionError] with the `'Transfer failed'` verb.
  ///
  /// [DemoError] validation failures are surfaced verbatim, without the
  /// `'Transfer failed:'` prefix, matching the remove/add/edit classify
  /// methods.
  String classifyTransferError(Object error) {
    final named = describePasskeyFailure(error, _demoState.webAuthnProvider);
    if (named != null) {
      _activityLog.error(named);
      return named;
    }
    return classifyActionError(
      error,
      _activityLog,
      prefix: 'Transfer failed',
      noun: 'A transfer',
    );
  }

  // -------------------------------------------------------------------------
  // Token key constants
  // -------------------------------------------------------------------------

  /// Token key for XLM (native).
  static const String tokenKeyXlm = _tokenKeyXlm;

  /// Token key for Demo Token (DEMO).
  static const String tokenKeyDemo = _tokenKeyDemo;

  // -------------------------------------------------------------------------
  // Private helpers
  // -------------------------------------------------------------------------

  /// Resolves the amount scale to pass to the SDK transfer methods.
  ///
  /// Native XLM is fixed at [nativeTokenDecimals], so the demo supplies it
  /// directly to avoid an extra `decimals()` round trip. For any other token,
  /// returns null so the SDK fetches the token contract's own decimals.
  int? _transferDecimals(String tokenContract) =>
      tokenContract == config.nativeTokenContract ? nativeTokenDecimals : null;

  /// Refreshes XLM and DEMO token balances after a successful transfer.
  ///
  /// Delegates to [MainScreenFlow.refreshBalances]. Errors are non-fatal.
  Future<void> _refreshBalances() async {
    try {
      await _mainScreenFlow?.refreshBalances();
    } catch (_) {
      // Non-fatal; stale balance remains until next manual refresh.
    }
  }

  List<SignerInfo> _extractSigners(
    List<OZParsedContextRule> rules, {
    String? connectedCredentialId,
  }) {
    return extractSignerInfos(
      rules,
      connectedCredentialId: connectedCredentialId,
    );
  }
}

// ---------------------------------------------------------------------------
// Token key private constants
// ---------------------------------------------------------------------------

const String _tokenKeyXlm = 'xlm';
const String _tokenKeyDemo = 'demo';

// ---------------------------------------------------------------------------
// Byte comparison helper
// ---------------------------------------------------------------------------

/// Returns true when [a] and [b] have identical length and contents.
bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
