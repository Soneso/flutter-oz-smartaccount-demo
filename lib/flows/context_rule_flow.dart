/// Business logic for the context-rules screen.
///
/// [ContextRuleFlow] is the single entry point for all context-rule
/// read, modification, and edit operations. The [ContextRulesScreen] and
/// [ContextRuleBuilderScreen] delegate every SDK interaction here; screens
/// must not call into the SDK directly.
///
/// Operations:
/// - [listContextRules]            — fetch all on-chain context rules.
/// - [removeContextRule]           — remove one rule (single- or multi-signer).
/// - [loadAvailableSigners]        — extract signers for the removal picker.
/// - [isSinglePasskeyRemoval]      — decide single vs multi-signer removal path.
/// - [registerDelegatedKeypairs]   — register delegated key material.
/// - [registerEd25519Keypairs]     — register Ed25519 secret material.
/// - [buildSelectedSigners]        — convert [SignerInfo] choices to SDK types.
/// - [classifyRemovalError]        — map raw exceptions to user-facing strings.
/// - [addContextRule]              — submit a new context rule.
/// - [loadAvailablePasskeySigners] — discover reusable passkey signers.
/// - [registerPasskeySigner]       — drive WebAuthn registration ceremony.
/// - [resolveAbsoluteLedger]       — convert a ledger offset to an absolute number.
/// - [loadParsedContextRule]       — load a single on-chain rule for editing.
/// - [readPolicyParams]            — read on-chain policy parameters.
/// - [resolveEditDiffExpiry]       — resolve edit-diff expiry offset to absolute.
/// - [submitContextRuleEdits]      — apply an [ContextRuleEditDiff] sequentially.
/// - [confirmPasskey]:             let an offered passkey connect on this device.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../config/demo_config.dart' as config;
import '../state/activity_log_state.dart';
import '../state/demo_state.dart';
import '../util/error_utils.dart';
import '../util/format_utils.dart';
import '../util/keypair_registration.dart';
import '../util/policy_params_decoder.dart';
import '../util/policy_type.dart';
import '../util/recording_webauthn_provider.dart';
import '../util/selected_signer_builder.dart' show SelectedSignerBuilder;
import 'context_rule_builder_types.dart'
    show ContextRuleResult, FlowPolicyEntry, PasskeyConfirmOffer;
import 'context_rule_edit_types.dart';
import 'context_rule_edit_types.dart' as edit_types;
import 'context_rule_flow_adapters.dart';
import 'multi_signer_registrar.dart';
import 'passkey_confirmation.dart';
import 'signer_info.dart'
    show
        Ed25519SignerIdentity,
        extractSignerInfos,
        loadSignerRequirement,
        LoadAvailableSignersResult,
        SignerInfo,
        SignerRequirement,
        SigningPath,
        needsPasskeyConnection,
        signingPathFor;
import 'transfer_flow.dart' show TransferFlow;

export 'context_rule_edit_types.dart';
export 'context_rule_flow_adapters.dart';
export 'signer_info.dart' show LoadAvailableSignersResult;

part 'context_rule_edit_orchestrator.dart';

// ---------------------------------------------------------------------------
// ContextRuleFlow
// ---------------------------------------------------------------------------

/// Business logic for the context-rules screen.
///
/// Construct once per screen instance. The [ContextRulesScreen] holds one
/// [ContextRuleFlow] for its lifetime.
///
/// Thread safety:
/// [_isRemoving] guards against concurrent in-flight removal calls.
final class ContextRuleFlow with MultiSignerRegistrar {
  /// Constructs a flow with injected dependencies.
  ///
  /// [environment] is required for builder-screen flow methods that need to
  /// reach kit-level singletons (WebAuthn provider, verifier addresses,
  /// Soroban server). Tests that only exercise the read / removal paths may
  /// leave it null.
  ///
  /// [passkeyConfirmation] offers the passkeys a creation or edit leaves
  /// without a record on this device and deletes the records of removed
  /// passkeys. Without it no offer is made and no record is touched.
  ContextRuleFlow({
    required DemoStateNotifier demoState,
    required ActivityLogNotifier activityLog,
    required ContextRuleFlowManagerType contextRuleManager,
    ContextRuleBuilderEnvironmentType? environment,
    PasskeyConfirmation? passkeyConfirmation,
    Random? secureRandom,
  }) : _demoState = demoState,
       _activityLog = activityLog,
       _contextRuleManager = contextRuleManager,
       _environment = environment,
       _passkeyConfirmation = passkeyConfirmation,
       _secureRandom = secureRandom ?? Random.secure();

  final DemoStateNotifier _demoState;
  final ActivityLogNotifier _activityLog;
  final ContextRuleFlowManagerType _contextRuleManager;
  final ContextRuleBuilderEnvironmentType? _environment;
  final PasskeyConfirmation? _passkeyConfirmation;
  final Random _secureRandom;

  // ---- MultiSignerRegistrar ----

  @override
  DemoStateNotifier get registrarDemoState => _demoState;

  // ---- Re-entrancy guard ----

  bool _isRemoving = false;
  bool _isSubmittingRule = false;
  bool _isSubmittingEdits = false;

  // -------------------------------------------------------------------------
  // Public: listContextRules
  // -------------------------------------------------------------------------

  /// Fetches all active on-chain context rules for the connected account.
  ///
  /// Logs progress and result. Returns an empty list when the wallet is not
  /// connected.
  ///
  /// Throws any SDK exception on network or on-chain failure.
  Future<List<OZParsedContextRule>> listContextRules() async {
    if (!_demoState.currentState.isConnected) {
      return const <OZParsedContextRule>[];
    }

    _activityLog.info('Loading context rules...');
    final rules = await _contextRuleManager.listContextRules();
    final sorted = List<OZParsedContextRule>.from(rules)
      ..sort((a, b) => a.id.compareTo(b.id));
    _activityLog.success('${sorted.length} context rule(s) loaded');
    return sorted;
  }

  // -------------------------------------------------------------------------
  // Public: removeContextRule
  // -------------------------------------------------------------------------

  /// Removes the context rule with [ruleId].
  ///
  /// [selectedSigners] is empty for the single-signer (passkey) path, or
  /// populated from the signer picker for the multi-signer path.
  ///
  /// [currentRuleCount] is the number of rules the caller currently
  /// observes; when it is `<= 1` the flow refuses to remove (defense in
  /// depth against a stale screen-level guard) and throws a
  /// [DemoError] tagged [DemoErrorCategory.validation].
  ///
  /// [ruleSigners] are the signers of the rule as the caller loaded it.
  /// After the removal, the records this device holds for its passkeys are
  /// deleted where the SDK allows it.
  ///
  /// On success, returns the [OZTransactionResult] from the SDK so the screen
  /// can display the hash. On failure, throws a [DemoError] whose
  /// [DemoError.message] is sanitised for UI display; the raw underlying
  /// error is retained in [DemoError.cause] for diagnostics only.
  ///
  /// Throws [StateError] when a removal is already in progress.
  Future<OZTransactionResult> removeContextRule({
    required int ruleId,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    int? currentRuleCount,
    List<OZSmartAccountSigner> ruleSigners = const <OZSmartAccountSigner>[],
  }) async {
    if (currentRuleCount != null && currentRuleCount <= 1) {
      throw const DemoError(
        message: 'Cannot remove the last context rule.',
        category: DemoErrorCategory.validation,
      );
    }
    if (_isRemoving) {
      throw StateError('A removal is already in progress.');
    }
    _isRemoving = true;
    try {
      _activityLog.info('Removing context rule (requires authorization)...');
      final result = await withReadableRuleErrors(
        () => _contextRuleManager.removeContextRule(
          id: ruleId,
          selectedSigners: selectedSigners,
        ),
      );
      if (!result.success) {
        // Surface the SDK error verbatim. The simulation re-error and the
        // diagnostic event log it carries are the only signal the user has
        // for why the on-chain authorization rejected the removal.
        throw DemoError(
          message: result.error ?? 'Unknown error',
          category: DemoErrorCategory.onChain,
          cause: result.error,
        );
      }
      final hash = result.hash ?? '';
      _activityLog.success(
        'Context rule removed. Hash: ${truncateAddress(hash)}',
      );
      await _passkeyConfirmation?.deleteRecordsOfRemoved(ruleSigners);
      return result;
    } finally {
      _isRemoving = false;
    }
  }

  // -------------------------------------------------------------------------
  // Public: loadAvailableSigners
  // -------------------------------------------------------------------------

  /// Loads all available signers from the connected account's context rules,
  /// with the signers a change to those rules requires.
  ///
  /// Returns a [LoadAvailableSignersResult] so callers can distinguish "no
  /// signers found" (a legitimate empty list) from "load failed" (network
  /// or parse error). On error, the failure result carries a sanitised
  /// [DemoError] suitable for display.
  Future<LoadAvailableSignersResult> loadAvailableSigners() async {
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
      final contractId = state.contractId;
      if (contractId == null) {
        return LoadAvailableSignersResult.success(signers);
      }
      // A change to the context rules is a call to the account itself.
      final choice = await loadSignerRequirement(
        rules: rules,
        context: OZContextRuleTypeCallContract(contractId),
        availableSigners: signers,
        latestLedger: _environment?.getCurrentLedger,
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
  // Public: isSinglePasskeyRemoval
  // -------------------------------------------------------------------------

  /// Returns true when [selectedSigners] represents a single connected
  /// passkey, which routes the removal to the fast single-signer path
  /// (passkey only, no explicit signer list) versus the multi-signer path.
  bool isSinglePasskeyRemoval(List<OZSelectedSigner> selectedSigners) {
    if (selectedSigners.length != 1) return false;
    final first = selectedSigners.first;
    if (first is! OZSelectedSignerPasskey) return false;
    return first.credentialIdBytes == null;
  }

  // -------------------------------------------------------------------------
  // Public: registerEd25519Keypairs (in-process custody path)
  // -------------------------------------------------------------------------

  /// Registers Ed25519 signer keypairs into the kit-owned manager's in-process
  /// registry so the multi-signer pipeline can sign with them.
  ///
  /// The keys are kept entirely in-process; [DemoEd25519Adapter] is NOT
  /// consulted for keys registered here. This is the in-process custody path.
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
  // Public: buildSelectedSigners
  // -------------------------------------------------------------------------

  /// Converts [SignerInfo] choices into [OZSelectedSigner] entries.
  ///
  /// Delegates to [SelectedSignerBuilder.fromInfos], threading the kit's
  /// storage adapter so passkey signers carry their stored authenticator
  /// transports (enabling cross-device authentication).
  Future<List<OZSelectedSigner>> buildSelectedSigners(
    List<SignerInfo> signers,
  ) => SelectedSignerBuilder.fromInfos(signers, storage: _demoState.storage);

  // -------------------------------------------------------------------------
  // Public: validateDelegatedSecret
  // -------------------------------------------------------------------------

  /// Validates a delegated signer secret seed against its registered address.
  ///
  /// Returns null when valid. Returns an error string on failure.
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
        return "Secret key does not match this signer's address.";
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
  /// Delegates to [TransferFlow.validateEd25519Secret] so the identical
  /// validation logic is not duplicated across flows.
  static ({Uint8List? rawSeed, String? error}) validateEd25519Secret(
    Uint8List expectedPublicKey,
    String hexInput,
  ) => TransferFlow.validateEd25519Secret(expectedPublicKey, hexInput);

  // -------------------------------------------------------------------------
  // Public: classifyRemovalError
  // -------------------------------------------------------------------------

  /// Maps a raw exception to a user-facing error message.
  ///
  /// Delegates to [classifyActionError] with the `'Removal failed'` verb.
  String classifyRemovalError(Object error) {
    return _namedPasskeyFailure(error) ??
        classifyActionError(
          error,
          _activityLog,
          prefix: 'Removal failed',
          noun: 'A removal',
        );
  }

  // -------------------------------------------------------------------------
  // Public: addContextRule (builder submission)
  // -------------------------------------------------------------------------

  /// Submits a new context rule with the supplied configuration.
  ///
  /// Converts the staged signer/policy lists into the manager's accepted
  /// shape and routes through either the single-passkey path
  /// ([selectedSigners] empty) or the multi-signer path
  /// ([selectedSigners] non-empty).
  ///
  /// Returns a [ContextRuleResult] whose [ContextRuleResult.success] is
  /// true when the transaction is confirmed. On failure, [error] carries
  /// a sanitised user-facing string suitable for direct display.
  ///
  /// [registeredPasskeys] are the signers among [signers] that the form
  /// registered. After a confirmed creation the result offers those this
  /// device can confirm for the connected wallet.
  ///
  /// Throws [StateError] when another submission is already in flight.
  Future<ContextRuleResult> addContextRule({
    required OZContextRuleType contextType,
    required String name,
    int? validUntil,
    required List<OZSmartAccountSigner> signers,
    required List<FlowPolicyEntry> policies,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    List<OZSmartAccountSigner> registeredPasskeys =
        const <OZSmartAccountSigner>[],
  }) async {
    if (_isSubmittingRule) {
      throw StateError('A context-rule submission is already in progress.');
    }
    _isSubmittingRule = true;

    try {
      _activityLog.info('Submitting new context rule...');

      // Build the {address: install-params} map the manager accepts.
      // Entries with null install params are unreachable in the builder
      // (every add-form configures params up front), but we skip them
      // defensively.
      final policiesMap = <String, OZPolicyInstallParams>{};
      for (final entry in policies) {
        final params = entry.installParams;
        if (params != null) {
          policiesMap[entry.address] = params;
        }
      }

      final OZTransactionResult result;
      try {
        result = await withReadableRuleErrors(
          () => _contextRuleManager.addContextRule(
            contextType: contextType,
            name: name,
            validUntil: validUntil,
            signers: signers,
            policies: policiesMap,
            selectedSigners: selectedSigners,
          ),
        );
      } on WebAuthnCancelled {
        _activityLog.info('Passkey authentication cancelled');
        return const ContextRuleResult(
          success: false,
          error: 'Passkey authentication cancelled',
        );
      } catch (e) {
        final named = _namedPasskeyFailure(e);
        if (named != null) return ContextRuleResult(success: false, error: named);
        final classified = classifyError(
          e,
          context: 'Failed to create context rule',
        );
        _activityLog.error(classified.message);
        return ContextRuleResult(success: false, error: classified.message);
      }

      if (!result.success) {
        final message =
            'Failed to create context rule: ${result.error ?? "Unknown error"}';
        _activityLog.error(message);
        return ContextRuleResult(success: false, error: message);
      }

      final hash = result.hash ?? '';
      _activityLog.success(
        'Context rule created successfully. Hash: ${truncateAddress(hash)}',
      );
      return ContextRuleResult(
        success: true,
        hash: hash,
        confirmOffers: await _offersForAdded(registeredPasskeys),
      );
    } finally {
      _isSubmittingRule = false;
    }
  }

  // -------------------------------------------------------------------------
  // Public: loadAvailablePasskeySigners
  // -------------------------------------------------------------------------

  /// Loads passkey ([OZExternalSigner]) entries from every existing context
  /// rule on the connected account, deduplicated by signer identity.
  ///
  /// [excludeCredentialId] filters out the entry whose Base64URL credential
  /// ID matches, typically the wallet owner's own passkey, which is already
  /// registered on the wallet's initial Default rule and is omitted here so
  /// this picker lists additional passkeys rather than repeating the owner's
  /// passkey in new rules.
  ///
  /// Only WebAuthn signers whose verifier address matches the configured
  /// WebAuthn verifier are returned; Ed25519 / generic external signers
  /// are not surfaced through this picker.
  Future<List<OZExternalSigner>> loadAvailablePasskeySigners({
    String? excludeCredentialId,
  }) async {
    final env = _requireEnvironment('loadAvailablePasskeySigners');
    final rules = await _contextRuleManager.listContextRules();
    final webauthnVerifier = env.webauthnVerifierAddress;

    final seen = <String>{};
    final passkeys = <OZExternalSigner>[];
    for (final rule in rules) {
      for (final signer in rule.signers) {
        if (signer is! OZExternalSigner) continue;
        if (signer.verifierAddress != webauthnVerifier) continue;

        final credentialId =
            OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer);
        if (excludeCredentialId != null &&
            credentialId != null &&
            credentialId == excludeCredentialId) {
          continue;
        }

        if (!seen.add(signer.uniqueKey)) continue;
        passkeys.add(signer);
      }
    }
    return passkeys;
  }

  // -------------------------------------------------------------------------
  // Public: registerPasskeySigner
  // -------------------------------------------------------------------------

  /// Drives a WebAuthn registration ceremony for the given [name] and
  /// returns a constructed [OZExternalSigner] (WebAuthn) ready for use in
  /// `addContextRule`.
  ///
  /// Throws [WebAuthnCancelled] when the user dismisses the platform
  /// prompt. Throws [DemoError] (category [DemoErrorCategory.unexpected])
  /// when no WebAuthn provider is configured on the kit.
  Future<OZSmartAccountSigner> registerPasskeySigner(String name) async {
    final env = _requireEnvironment('registerPasskeySigner');
    final provider = env.webauthnProvider;
    if (provider == null) {
      throw const DemoError(
        message: 'No passkey provider is available on this device.',
        category: DemoErrorCategory.unexpected,
      );
    }

    final challenge = _randomBytes(32);
    final userId = _randomBytes(16);

    _activityLog.info('Starting passkey registration...');

    final registration = await provider.register(
      challenge: challenge,
      userId: userId,
      userName: name,
    );

    return OZExternalSigner.webAuthn(
      verifierAddress: env.webauthnVerifierAddress,
      publicKey: registration.publicKey,
      credentialId: registration.credentialId,
    );
  }

  // -------------------------------------------------------------------------
  // Public: buildDelegatedSigner / buildEd25519Signer
  // -------------------------------------------------------------------------

  /// Constructs an [OZDelegatedSigner] from a Stellar G-address.
  ///
  /// Throws [SmartAccountValidationException] when the address is not a valid
  /// G-address or C-address. Callers should validate the surface format
  /// (`G` + 56-char base32) before invoking so the user-visible error
  /// message remains friendly.
  OZSmartAccountSigner buildDelegatedSigner(String address) {
    return OZDelegatedSigner(address);
  }

  /// Constructs an Ed25519 [OZExternalSigner] from a 32-byte public key.
  ///
  /// Throws [SmartAccountValidationException] when [publicKey] is not exactly 32
  /// bytes. The verifier address is taken from the builder environment.
  OZSmartAccountSigner buildEd25519Signer(Uint8List publicKey) {
    final env = _requireEnvironment('buildEd25519Signer');
    return OZExternalSigner.ed25519(
      verifierAddress: env.ed25519VerifierAddress,
      publicKey: publicKey,
    );
  }

  // -------------------------------------------------------------------------
  // Public: context-type builders
  // -------------------------------------------------------------------------

  /// Builds the `Default` context-type marker. Matches any operation; within
  /// a signer-matching tier a specific rule wins over Default, and a lone
  /// candidate is chosen regardless of its signers.
  OZContextRuleType buildDefaultContextType() =>
      const OZContextRuleTypeDefault();

  /// Builds a `CallContract` context type targeting [contractAddress].
  ///
  /// The address is trimmed of surrounding whitespace before construction.
  /// Caller-side input validation should run before invoking this method.
  OZContextRuleType buildCallContractContextType(String contractAddress) {
    return OZContextRuleTypeCallContract(contractAddress.trim());
  }

  /// Builds a `CreateContract` context type targeting deployments that use
  /// [wasmHash] as the WASM source hash.
  OZContextRuleType buildCreateContractContextType(Uint8List wasmHash) {
    return OZContextRuleTypeCreateContract(wasmHash);
  }

  /// Builds a `CreateContractExternalRef` context type targeting deployments
  /// from the executable reference that the contract [owner] stores under
  /// [tag].
  ///
  /// The owner is trimmed of surrounding whitespace before construction.
  /// Throws [SmartAccountValidationException] when [owner] is not a valid
  /// contract address.
  OZContextRuleType buildCreateContractExternalRefContextType(
    String owner,
    String tag,
  ) {
    return OZBuilders.createCreateContractExternalRefContextType(
      owner.trim(),
      tag,
    );
  }

  // -------------------------------------------------------------------------
  // Public: resolveAbsoluteLedger
  // -------------------------------------------------------------------------

  /// Converts a ledger [offset] (number of ledgers in the future) to an
  /// absolute ledger sequence by reading the current ledger from the
  /// Soroban RPC and adding [offset].
  ///
  /// Returns null when [offset] is zero (no expiry). Throws on RPC
  /// failure or when the network does not report a current ledger.
  Future<int?> resolveAbsoluteLedger(int offset) async {
    if (offset <= 0) return null;
    final env = _requireEnvironment('resolveAbsoluteLedger');
    final current = await env.getCurrentLedger();
    return current + offset;
  }

  // -------------------------------------------------------------------------
  // Public: resolveSpendingLimitDecimals
  // -------------------------------------------------------------------------

  /// Resolves the decimal scale for a spending-limit policy's guarded token.
  ///
  /// A spending-limit policy applies to the rule's call-contract target, so
  /// [guardedToken] is that contract address, or null for default /
  /// create-contract rules. The native token and non-token rules resolve to
  /// [nativeTokenDecimals] without a network call; a custom guarded token's
  /// `decimals()` value is fetched on-chain.
  ///
  /// A malformed address is reported by the existing field validation; this
  /// method returns [nativeTokenDecimals] for it so a later valid entry
  /// re-triggers resolution. Throws when the on-chain `decimals()` read
  /// fails so the caller can disable the spending-limit Add button rather
  /// than scaling an amount with the wrong precision.
  Future<int> resolveSpendingLimitDecimals(String? guardedToken) async {
    final trimmed = guardedToken?.trim();
    if (trimmed == null ||
        trimmed.isEmpty ||
        trimmed == config.nativeTokenContract ||
        !isValidContractAddress(trimmed)) {
      return nativeTokenDecimals;
    }
    final env = _requireEnvironment('resolveSpendingLimitDecimals');
    return env.fetchTokenDecimals(trimmed);
  }

  // -------------------------------------------------------------------------
  // Public: ed25519VerifierAddress
  // -------------------------------------------------------------------------

  /// Returns the configured Ed25519 verifier C-address.
  ///
  /// Used by the builder UI to show the truncated verifier in the
  /// Ed25519 add-form helper text. Returns null when no kit / no
  /// environment is configured.
  String? get ed25519VerifierAddress => _environment?.ed25519VerifierAddress;

  /// Returns the configured WebAuthn verifier C-address. Null when no
  /// environment is configured.
  String? get webauthnVerifierAddress => _environment?.webauthnVerifierAddress;

  // -------------------------------------------------------------------------
  // Public: classifyAddRuleError
  // -------------------------------------------------------------------------

  /// Maps a raw exception from the add-rule pipeline to a user-facing
  /// message and emits the matching activity-log entry.
  ///
  /// Delegates to [classifyActionError] with the `'Transaction failed'` verb.
  String classifyAddRuleError(Object error) {
    return _namedPasskeyFailure(error) ??
        classifyActionError(
          error,
          _activityLog,
          prefix: 'Transaction failed',
          noun: 'A submission',
        );
  }

  // -------------------------------------------------------------------------
  // Public: loadParsedContextRule
  // -------------------------------------------------------------------------

  /// Loads a single context rule by [ruleId].
  ///
  /// Fetches all on-chain rules and returns the entry whose ID matches.
  /// Throws [DemoError] (category [DemoErrorCategory.validation]) when no
  /// rule with that ID exists.
  Future<OZParsedContextRule> loadParsedContextRule(int ruleId) async {
    final rules = await _contextRuleManager.listContextRules();
    for (final rule in rules) {
      if (rule.id == ruleId) return rule;
    }
    throw DemoError(
      message: 'Context rule #$ruleId not found.',
      category: DemoErrorCategory.validation,
    );
  }

  // -------------------------------------------------------------------------
  // Public: readPolicyParams
  // -------------------------------------------------------------------------

  /// Reads the on-chain installation parameters for a policy entry.
  ///
  /// The policy stores per-(account, rule) parameters under the storage key
  /// `Vec([Symbol("AccountContext"), Address(account), U32(ruleId)])`. The
  /// returned [PolicyParams] is shaped per the policy type discovered from
  /// [policyAddress].
  ///
  /// [guardedToken] is the call-contract target of the rule, or null for
  /// default / create-contract rules. For spending-limit policies the guarded
  /// token's decimal scale is resolved and used to format the stored base-units
  /// amount back to a human decimal string. A failed decimal resolution returns
  /// null so the screen omits the inline editor rather than pre-populating
  /// with a mis-scaled value — mirror iOS behaviour.
  ///
  /// Returns null when the entry is missing or cannot be parsed. Errors are
  /// logged at info level so the screen can continue and show empty
  /// pre-populated form fields rather than failing the entire edit load.
  Future<PolicyParams?> readPolicyParams({
    required String policyAddress,
    required int ruleId,
    String? guardedToken,
  }) async {
    final state = _demoState.currentState;
    final smartAccount = state.contractId;
    if (smartAccount == null) return null;

    final env = _requireEnvironment('readPolicyParams');
    final known = config.recognizedPolicies.where(
      (p) => p.address == policyAddress,
    );
    if (known.isEmpty) return null;
    final policyType = known.first.type;

    try {
      final storageKey = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('AccountContext'),
        XdrSCVal.forAddress(Address.forContractId(smartAccount).toXdr()),
        XdrSCVal.forU32(ruleId),
      ]);

      final value = await env.readContractDataValue(
        contractAddress: policyAddress,
        storageKey: storageKey,
      );
      if (value == null) return null;

      switch (policyType) {
        case PolicyType.threshold:
          return parseThresholdParams(value);
        case PolicyType.spendingLimit:
          // Resolve the guarded token's decimals before formatting the stored
          // base-units value. A failed resolution returns null so the inline
          // editor is omitted rather than pre-populating with a wrong scale.
          final int decimals;
          try {
            decimals = await resolveSpendingLimitDecimals(guardedToken);
          } catch (e) {
            _activityLog.info(
              'Could not resolve token decimals for spending-limit policy: '
              '${classifyError(e).message}',
            );
            return null;
          }
          return parseSpendingLimitParams(value, decimals: decimals);
        case PolicyType.weightedThreshold:
          return parseWeightedThresholdParams(value);
        default:
          return null;
      }
    } catch (e) {
      _activityLog.info(
        'Could not read $policyType policy params: ${classifyError(e).message}',
      );
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // Public: resolveEditDiffExpiry
  // -------------------------------------------------------------------------

  /// Resolves the [ContextRuleEditDiff] expiry field from a ledger offset
  /// into an absolute ledger sequence.
  ///
  /// The screen records the user's selected duration as an offset; the
  /// flow converts it to an absolute ledger by adding the current ledger
  /// sequence so the on-chain `update_context_rule_valid_until` call
  /// receives a value the contract accepts. A `null` or non-positive
  /// offset is treated as "clear expiry".
  ///
  /// When the diff has no expiry change ([ContextRuleEditDiff.expiryChanged]
  /// is false), the diff is returned unchanged.
  Future<ContextRuleEditDiff> resolveEditDiffExpiry(
    ContextRuleEditDiff diff,
  ) async {
    if (!diff.expiryChanged) return diff;
    final offset = diff.newExpiry;
    if (offset == null || offset <= 0) {
      return diff.copyWith(clearNewExpiry: true);
    }
    final absolute = await resolveAbsoluteLedger(offset);
    return diff.copyWith(newExpiry: absolute);
  }

  // -------------------------------------------------------------------------
  // Public: submitContextRuleEdits
  // -------------------------------------------------------------------------

  /// Applies an [ContextRuleEditDiff] sequentially to on-chain state.
  ///
  /// Each diff member translates to one (or two, for non-threshold policy
  /// modifications) on-chain transactions. The orchestrator runs them in
  /// the canonical edit order:
  ///
  ///   1. name update
  ///   2. removed signers
  ///   3. new signers
  ///   4. (auth-context guard) if new signers were added and there are
  ///      pending policy or expiry changes, the remaining operations are
  ///      skipped and reported via [ContextRuleEditResult.partialDueToAuthGuard].
  ///   5. removed policies
  ///   6. new policies
  ///   7. modified policies (threshold-only → `set_threshold`; otherwise
  ///      `removePolicy + addPolicy`)
  ///   8. expiry update
  ///
  /// On per-step failure, execution stops and the failure is captured in
  /// the returned [ContextRuleEditResult]. [onProgress] is invoked before
  /// each step with a user-facing message; the screen typically threads
  /// this into a spinner label.
  ///
  /// [selectedSigners] were chosen for the requirement [selectedFor]. When
  /// an applied step changes that requirement, [reselect] asks for a fresh
  /// selection before the next step; a null answer, or no [reselect], stops
  /// the edit there.
  ///
  /// Every result after applied signer steps carries
  /// [ContextRuleEditResult.confirmOffers]: the added passkeys the form
  /// registered, and the removed passkeys whose record this device deleted
  /// while another unexpired rule still holds them.
  ///
  /// Throws [StateError] when another edit submission is already in
  /// flight.
  Future<ContextRuleEditResult> submitContextRuleEdits({
    required ContextRuleEditDiff diff,
    required List<OZSelectedSigner> selectedSigners,
    required void Function(String) onProgress,
    SignerRequirement? selectedFor,
    Future<List<OZSelectedSigner>?> Function(LoadAvailableSignersResult)?
    reselect,
  }) async {
    if (_isSubmittingEdits) {
      throw StateError('An edit submission is already in progress.');
    }
    _isSubmittingEdits = true;

    final ruleId = diff.ruleId;
    final totalOps = diff.totalOperations;
    final hashes = <String>[];
    var completed = 0;
    var selection = selectedSigners;
    var requirement = selectedFor;
    final addedPasskeys = <OZSmartAccountSigner>[];
    final removedSigners = <OZSmartAccountSigner>[];

    Future<ContextRuleEditResult> finish(ContextRuleEditResult result) =>
        _withPasskeyFollowUps(
          result,
          ruleId: ruleId,
          addedPasskeys: addedPasskeys,
          removedSigners: removedSigners,
        );

    void progress() => onProgress('Updating rule #$ruleId...');

    // An applied step can change the rule that authorizes the next one, for
    // example a removed last policy or a signer added to it. Before each
    // later step the requirement is loaded again; when it changed, the step
    // runs only with a fresh selection.
    Future<ContextRuleEditResult?> refreshSelection(String stepName) async {
      final signers = await loadAvailableSigners();
      if (!signers.isSuccess) {
        return _editFailure(
          completedOps: completed,
          totalOps: totalOps,
          failedStep: stepName,
          rawError:
              '${signers.error!.message} Edit the rule again to apply the '
              'remaining changes.',
          hashes: hashes,
        );
      }
      // An earlier step can remove the last signer; without a connected
      // passkey nothing can sign the remaining steps.
      final path = signingPathFor(
        signers.signers,
        connectedCredentialId: _demoState.currentState.credentialId,
      );
      if (path == SigningPath.none) {
        return _editFailure(
          completedOps: completed,
          totalOps: totalOps,
          failedStep: stepName,
          rawError: needsPasskeyConnection('Editing a context rule'),
          hashes: hashes,
        );
      }
      if (_sameRequiredSigners(signers.requirement, requirement)) return null;
      final List<OZSelectedSigner>? fresh;
      try {
        fresh = await reselect?.call(signers);
      } on WebAuthnCancelled {
        rethrow;
      } catch (e) {
        // A failed selection ends the edit like a failed step, so the
        // follow-ups of the steps already applied still run.
        return _editFailureFromException(
          completedOps: completed,
          totalOps: totalOps,
          failedStep: stepName,
          error: e,
          hashes: hashes,
        );
      }
      if (fresh == null) {
        return _editFailure(
          completedOps: completed,
          totalOps: totalOps,
          failedStep: stepName,
          rawError:
              'The earlier changes changed the signers this edit needs. Edit '
              'the rule again to apply the remaining changes.',
          hashes: hashes,
        );
      }
      selection = fresh;
      requirement = signers.requirement;
      return null;
    }

    Future<ContextRuleEditResult?> step({
      required String stepName,
      required Future<OZTransactionResult> Function() call,
      ContextRuleEditResult? Function()? precondition,
    }) async {
      if (completed > 0) {
        final stopped = await refreshSelection(stepName);
        if (stopped != null) return stopped;
      }
      progress();
      final outcome = await _runStep(
        stepName: stepName,
        totalOps: totalOps,
        priorCompleted: completed,
        hashes: hashes,
        precondition: precondition,
        call: call,
      );
      completed = outcome.completed;
      return outcome.failure;
    }

    try {
      if (diff.isEmpty) return _emptyDiffSuccessResult();

      // Step 1: name update.
      if (diff.nameChanged) {
        final f = await step(
          stepName: 'Updating rule name',
          call: () => _contextRuleManager.updateContextRuleName(
            ruleId: ruleId,
            name: diff.newName ?? '',
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
      }

      // Step 2: remove existing signers.
      for (var i = 0; i < diff.removedSigners.length; i++) {
        final entry = diff.removedSigners[i];
        final sn = 'Removing signer ${i + 1} of ${diff.removedSigners.length}';
        final f = await step(
          stepName: sn,
          precondition: () => _requireOnChainId(
            entry.onChainId,
            sn,
            'Signer is missing its on-chain ID.',
            completed: completed,
            totalOps: totalOps,
            hashes: hashes,
          ),
          call: () => _contextRuleManager.removeSignerFromRule(
            ruleId: ruleId,
            signerId: entry.onChainId!,
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
        removedSigners.add(entry.signer);
      }

      // Step 3: add new signers.
      for (var i = 0; i < diff.newSigners.length; i++) {
        final entry = diff.newSigners[i];
        final f = await step(
          stepName: 'Adding signer ${i + 1} of ${diff.newSigners.length}',
          call: () => _dispatchAddSigner(
            ruleId: ruleId,
            entry: entry,
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
        if (entry.registeredInForm) addedPasskeys.add(entry.signer);
      }

      // Step 4: auth-context guard. Adding signers invalidates the auth
      // context for subsequent policy / expiry calls, so the orchestrator
      // pauses here and reports a partial-success result. The screen reloads
      // from chain so the user can resubmit the remaining diff.
      if (diff.newSigners.isNotEmpty && _hasPolicyOrExpiryWork(diff)) {
        return await finish(
          _authGuardPartialResult(
            completed: completed,
            totalOps: totalOps,
            hashes: hashes,
          ),
        );
      }

      // Step 5: remove policies.
      for (var i = 0; i < diff.removedPolicies.length; i++) {
        final entry = diff.removedPolicies[i];
        final sn =
            'Removing policy ${i + 1} of '
            '${diff.removedPolicies.length}';
        final f = await step(
          stepName: sn,
          precondition: () => _requireOnChainId(
            entry.onChainId,
            sn,
            'Policy is missing its on-chain ID.',
            completed: completed,
            totalOps: totalOps,
            hashes: hashes,
          ),
          call: () => _contextRuleManager.removePolicyFromRule(
            ruleId: ruleId,
            policyId: entry.onChainId!,
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
      }

      // Step 6: add new policies.
      for (var i = 0; i < diff.newPolicies.length; i++) {
        final entry = diff.newPolicies[i];
        final sn = 'Adding policy ${i + 1} of ${diff.newPolicies.length}';
        final f = await step(
          stepName: sn,
          precondition: () => _requireInstallSpec(
            entry.installSpec,
            sn,
            completed: completed,
            totalOps: totalOps,
            hashes: hashes,
          ),
          call: () => _dispatchAddPolicy(
            ruleId: ruleId,
            policyAddress: entry.address,
            spec: entry.installSpec!,
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
      }

      // Step 7: modified policies. Threshold-only changes use the policy's
      // set_threshold entry point (one tx); other changes use remove + re-add
      // (two txs that share a combined pre-flight on the iteration).
      for (var i = 0; i < diff.modifiedPolicies.length; i++) {
        final entry = diff.modifiedPolicies[i];
        final base =
            'Updating policy ${i + 1} of ${diff.modifiedPolicies.length}';

        if (entry.info?.type == PolicyType.threshold) {
          final threshold = _extractThresholdFromSpec(entry.installSpec);
          final f = await step(
            stepName: base,
            precondition: () => threshold == null
                ? _editFailure(
                    completedOps: completed,
                    totalOps: totalOps,
                    failedStep: base,
                    rawError: 'Policy is missing the updated threshold value.',
                    hashes: hashes,
                  )
                : null,
            call: () => _contextRuleManager.setPolicyThreshold(
              ruleId: ruleId,
              policyAddress: entry.address,
              newThreshold: threshold!,
              selectedSigners: selection,
            ),
          );
          if (f != null) return await finish(f);
          continue;
        }

        // Non-threshold: combined pre-flight skips the whole iteration when
        // either input is null, then remove + re-add as two sequential steps.
        final removeStep = '$base (remove)';
        final readdStep = '$base (re-add)';
        final preflight = _modifiedPolicyDualPreflight(
          entry: entry,
          removeStep: removeStep,
          readdStep: readdStep,
          completed: completed,
          totalOps: totalOps,
          hashes: hashes,
        );
        if (preflight != null) return await finish(preflight);

        final fRemove = await step(
          stepName: removeStep,
          call: () => _contextRuleManager.removePolicyFromRule(
            ruleId: ruleId,
            policyId: entry.onChainId!,
            selectedSigners: selection,
          ),
        );
        if (fRemove != null) return await finish(fRemove);

        final fAdd = await step(
          stepName: readdStep,
          call: () => _dispatchAddPolicy(
            ruleId: ruleId,
            policyAddress: entry.address,
            spec: entry.installSpec!,
            selectedSigners: selection,
          ),
        );
        if (fAdd != null) return await finish(fAdd);
      }

      // Step 8: expiry update.
      if (diff.expiryChanged) {
        final f = await step(
          stepName: 'Updating expiration',
          call: () => _contextRuleManager.updateContextRuleValidUntil(
            ruleId: ruleId,
            validUntil: diff.newExpiry,
            selectedSigners: selection,
          ),
        );
        if (f != null) return await finish(f);
      }

      _activityLog.success(
        'All $completed edit operation(s) completed successfully',
      );
      return await finish(
        ContextRuleEditResult(
          success: true,
          completedOperations: completed,
          totalOperations: totalOps,
          partialDueToAuthGuard: false,
          authGuardMessage: null,
          error: null,
          failedStep: null,
          transactionHashes: List<String>.unmodifiable(hashes),
        ),
      );
    } finally {
      _isSubmittingEdits = false;
    }
  }

  // -------------------------------------------------------------------------
  // Public: classifyEditError
  // -------------------------------------------------------------------------

  /// Maps a thrown error from the edit-submission path to a user-facing
  /// message, mirroring the conventions of [classifyAddRuleError].
  ///
  /// Delegates to [classifyActionError] with the `'Edit failed'` verb.
  String classifyEditError(Object error) {
    return _namedPasskeyFailure(error) ??
        classifyActionError(
          error,
          _activityLog,
          prefix: 'Edit failed',
          noun: 'An edit submission',
        );
  }

  // -------------------------------------------------------------------------
  // Public: confirmPasskey
  // -------------------------------------------------------------------------

  /// Lets the offered passkey [credentialId] connect on this device: the SDK
  /// prompts it once and saves a record that approves the connected wallet.
  /// Logs the result or the error; returns null on success, otherwise the
  /// message for display.
  ///
  /// Throws [StateError] when the flow has no [PasskeyConfirmation].
  Future<String?> confirmPasskey(String credentialId) {
    final confirmation = _passkeyConfirmation;
    if (confirmation == null) {
      throw StateError(
        'ContextRuleFlow passkeyConfirmation is required for operation: '
        'confirmPasskey',
      );
    }
    return confirmation.confirm(credentialId);
  }

  // -------------------------------------------------------------------------
  // Private helpers
  // -------------------------------------------------------------------------

  /// The offers for [passkeys] the form registered and a step added: those
  /// this device can confirm for the connected wallet.
  Future<List<PasskeyConfirmOffer>> _offersForAdded(
    List<OZSmartAccountSigner> passkeys,
  ) async {
    final confirmation = _passkeyConfirmation;
    if (confirmation == null) return const <PasskeyConfirmOffer>[];
    final offers = <PasskeyConfirmOffer>[];
    for (final signer in passkeys) {
      final credentialId = await confirmation.confirmableCredentialId(signer);
      if (credentialId != null) {
        offers.add(PasskeyConfirmOffer(credentialId: credentialId));
      }
    }
    return offers;
  }

  /// Deletes the records of the [removedSigners] an edit of rule [ruleId]
  /// removed and returns [result] with the confirmation offers: the
  /// [addedPasskeys] this device can confirm, then each removed passkey
  /// whose record was deleted, which this device can confirm and which
  /// another unexpired rule still holds exactly once.
  Future<ContextRuleEditResult> _withPasskeyFollowUps(
    ContextRuleEditResult result, {
    required int ruleId,
    required List<OZSmartAccountSigner> addedPasskeys,
    required List<OZSmartAccountSigner> removedSigners,
  }) async {
    final confirmation = _passkeyConfirmation;
    if (confirmation == null ||
        (addedPasskeys.isEmpty && removedSigners.isEmpty)) {
      return result;
    }
    final deleted = await confirmation.deleteRecordsOfRemoved(removedSigners);
    final offers = await _offersForAdded(addedPasskeys);

    final candidates = <({OZSmartAccountSigner signer, String credentialId})>[];
    for (final signer in deleted) {
      final credentialId = await confirmation.confirmableCredentialId(signer);
      if (credentialId != null) {
        candidates.add((signer: signer, credentialId: credentialId));
      }
    }
    if (candidates.isNotEmpty) {
      try {
        final rules = await _contextRuleManager.listContextRules();
        final ledger = await _requireEnvironment(
          'submitContextRuleEdits',
        ).getCurrentLedger();
        for (final candidate in candidates) {
          final holder = _lowestRuleHoldingOnce(
            rules,
            candidate.signer,
            excludeRuleId: ruleId,
            currentLedger: ledger,
          );
          if (holder == null) {
            _activityLog.info(
              'Removed passkey ${redactId(candidate.credentialId)} is not '
              'held by another unexpired context rule.',
            );
            continue;
          }
          offers.add(
            PasskeyConfirmOffer(
              credentialId: candidate.credentialId,
              stillSignerOf: holder,
            ),
          );
        }
      } on WebAuthnCancelled {
        rethrow;
      } catch (e) {
        _activityLog.info(
          'Could not reload the context rules for the removed passkeys: '
          '${classifyError(e).message}',
        );
      }
    }
    if (offers.isEmpty) return result;
    return ContextRuleEditResult(
      success: result.success,
      completedOperations: result.completedOperations,
      totalOperations: result.totalOperations,
      partialDueToAuthGuard: result.partialDueToAuthGuard,
      authGuardMessage: result.authGuardMessage,
      error: result.error,
      failedStep: result.failedStep,
      transactionHashes: result.transactionHashes,
      confirmOffers: List<PasskeyConfirmOffer>.unmodifiable(offers),
    );
  }

  /// The lowest ID among [rules], other than [excludeRuleId], that is
  /// unexpired at [currentLedger] and holds [signer] exactly once; null when
  /// none does.
  static int? _lowestRuleHoldingOnce(
    List<OZParsedContextRule> rules,
    OZSmartAccountSigner signer, {
    required int excludeRuleId,
    required int currentLedger,
  }) {
    int? lowest;
    for (final rule in rules) {
      if (rule.id == excludeRuleId) continue;
      final validUntil = rule.validUntil;
      if (validUntil != null && validUntil < currentLedger) continue;
      final holds = rule.signers
          .where((s) => OZSmartAccountBuilders.signersEqual(s, signer))
          .length;
      if (holds != 1) continue;
      if (lowest == null || rule.id < lowest) lowest = rule.id;
    }
    return lowest;
  }

  /// Returns the bound environment or throws when it is missing.
  ContextRuleBuilderEnvironmentType _requireEnvironment(String operation) {
    final env = _environment;
    if (env == null) {
      throw StateError(
        'ContextRuleFlow environment is required for operation: $operation',
      );
    }
    return env;
  }

  /// Generates [length] cryptographically random bytes for WebAuthn
  /// challenge and user-id values. Uses [Random.secure] by default;
  /// tests may inject a seeded [Random] for determinism.
  Uint8List _randomBytes(int length) {
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return bytes;
  }

  /// True when [a] and [b] require the same signers; no requirement counts
  /// as requiring none.
  static bool _sameRequiredSigners(SignerRequirement? a, SignerRequirement? b) {
    Set<String?> keys(SignerRequirement? r) => {
      for (final signer in r?.signers ?? const <SignerInfo>[])
        signer.rawSigner?.uniqueKey,
    };
    final left = keys(a);
    final right = keys(b);
    return left.length == right.length && left.containsAll(right);
  }

  /// Returns a message that names the passkey whose authentication failed
  /// for [error], and logs it; null when [error] is not a WebAuthn failure,
  /// is the user's cancellation, or the failed request named no passkey.
  String? _namedPasskeyFailure(Object error) {
    final message = describePasskeyFailure(
      error,
      _environment?.webauthnProvider,
    );
    if (message != null) _activityLog.error(message);
    return message;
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
// Util constants
// ---------------------------------------------------------------------------

/// Average number of ledgers closed per hour on the Stellar network
/// (approximately five seconds per ledger). Mirrors
/// `Util.ledgersPerHour` from the Stellar Flutter SDK.
const int ledgersPerHour = Util.ledgersPerHour;

/// Average number of ledgers closed per day on the Stellar network
/// (approximately five seconds per ledger). Mirrors
/// `Util.ledgersPerDay` from the Stellar Flutter SDK.
const int ledgersPerDay = Util.ledgersPerDay;
