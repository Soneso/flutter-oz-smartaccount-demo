/// Plain-data types used by the Context Rule Builder screen and its flow.
///
/// These types are produced and consumed at the screen / widget layer when
/// staging a context rule before submission. They are intentionally
/// SDK-free so the screen layer never has to construct or hold raw SDK
/// values directly.
///
/// - [StagedSigner]: a single signer the user has added in the builder.
///   The flow converts the wrapped [signer] into an SCVal at submit time.
/// - [StagedPolicy]: a single policy the user has attached in the builder.
///   The [scVal] is computed at add-time and passed through verbatim when
///   the rule is submitted.
/// - [FlowPolicyEntry]: the (address, scVal) tuple the flow layer accepts
///   when building the context-rule install call.
///
/// The file also re-exports the SDK signer / selected-signer / SCVal types
/// the builder UI needs as typedefs so the screen and widget layers can
/// import this single file instead of pulling in the full Stellar SDK
/// surface. This keeps the SDK-import boundary at the flow layer.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart' as sdk;

import '../config/demo_config.dart' show PolicyInfo;

// ---------------------------------------------------------------------------
// SDK type re-exports
// ---------------------------------------------------------------------------

/// Re-export of the SDK context-type hierarchy root so the builder screen
/// can hold and pass around OZContextRuleType instances returned from flow
/// builder methods without importing `package:stellar_flutter_sdk`.
typedef OZContextRuleType = sdk.OZContextRuleType;

/// Re-export of the `Default` context-type variant.
typedef OZContextRuleTypeDefault = sdk.OZContextRuleTypeDefault;

/// Re-export of the `CallContract` context-type variant. Used in edit-mode
/// to pre-populate the contract field from a loaded rule.
typedef OZContextRuleTypeCallContract = sdk.OZContextRuleTypeCallContract;

/// Re-export of the `CreateContract` context-type variant. Used in
/// edit-mode to pre-populate the WASM hash field from a loaded rule.
typedef OZContextRuleTypeCreateContract = sdk.OZContextRuleTypeCreateContract;

/// Re-export of the `CreateContractExternalRef` context-type variant. Used in
/// edit-mode to pre-populate the executable owner and tag fields from a
/// loaded rule.
typedef OZContextRuleTypeCreateContractExternalRef
    = sdk.OZContextRuleTypeCreateContractExternalRef;

/// Re-export of the [OZParsedContextRule] shape returned by the SDK's
/// context-rule manager. Held on the builder screen during edit-mode to
/// drive form pre-population.
typedef OZParsedContextRule = sdk.OZParsedContextRule;

/// Re-export of the SDK signer hierarchy root so widgets / screens can hold
/// staged signers without importing `package:stellar_flutter_sdk`.
typedef OZSmartAccountSigner = sdk.OZSmartAccountSigner;

/// Re-export of the delegated (G-address) signer constructor type.
typedef OZDelegatedSigner = sdk.OZDelegatedSigner;

/// Re-export of the external signer type used for both Ed25519 and
/// WebAuthn signers in the builder.
typedef OZExternalSigner = sdk.OZExternalSigner;

/// Re-export of the abstract selected-signer marker used by multi-signer
/// pickers.
typedef OZSelectedSigner = sdk.OZSelectedSigner;

/// Re-export of the passkey selected-signer variant.
typedef OZSelectedSignerPasskey = sdk.OZSelectedSignerPasskey;

/// Re-export of the wallet (G-address) selected-signer variant.
typedef OZSelectedSignerWallet = sdk.OZSelectedSignerWallet;

/// Re-export of the Soroban SCVal type. The builder layer holds policy
/// install parameters as typed [OZPolicyInstallParams] and only encodes
/// them to an SCVal at the flow boundary, but a handful of call sites
/// still pass an SCVal through directly (e.g. read-side void placeholders).
typedef XdrSCVal = sdk.XdrSCVal;

/// Re-export of the sealed policy install-parameter hierarchy. Add-forms
/// construct a concrete variant; the flow layer encodes it to an SCVal via
/// [OZPolicyInstallParams.toScVal] at submit time.
typedef OZPolicyInstallParams = sdk.OZPolicyInstallParams;

/// Re-export of the simple-threshold policy parameter type.
typedef OZSimpleThresholdPolicyParams = sdk.OZSimpleThresholdPolicyParams;

/// Re-export of the weighted-threshold policy parameter type.
typedef OZWeightedThresholdPolicyParams = sdk.OZWeightedThresholdPolicyParams;

/// Re-export of the spending-limit policy parameter type. Its
/// `spendingLimit` field is a [BigInt] in the token's base units.
typedef OZSpendingLimitPolicyParams = sdk.OZSpendingLimitPolicyParams;

/// Re-export of [OZTransactionOperations] so the builder layer can call its
/// static `amountToBaseUnits` converter and the `maxTokenDecimals` cap when
/// scaling a spending-limit amount to base units.
typedef OZTransactionOperations = sdk.OZTransactionOperations;

/// Re-export of the WebAuthn cancellation marker exception raised by the
/// passkey provider when the user dismisses the platform prompt. Widgets
/// catch this to distinguish a user cancellation from a real failure.
typedef WebAuthnCancelled = sdk.WebAuthnCancelled;

/// Re-export of the SDK amount/input validation exception. Add-forms catch
/// it to surface the SDK's field-level reason when converting an amount to
/// base units fails (excess fractional digits, non-positive, out of range).
typedef SmartAccountValidationException = sdk.SmartAccountValidationException;

/// Re-export of the SDK credential storage record. Used by the wallet
/// connection screen to type its pending-credential list without importing
/// the full SDK surface.
typedef OZStoredCredential = sdk.OZStoredCredential;

/// Re-export of the SDK credential status. Used by the wallet connection
/// screen to mark an occupied pending credential.
typedef OZCredentialDeploymentStatus = sdk.OZCredentialDeploymentStatus;

// ---------------------------------------------------------------------------
// Builder-layer constants and helpers
// ---------------------------------------------------------------------------

/// Static constants and helpers consumed by the builder UI. Exposing
/// these here lets widget code avoid a direct dependency on the SDK's
/// `OZConstants` / `OZSmartAccountBuilders` symbols.
abstract final class ContextRuleBuilderLimits {
  /// Maximum number of signers permitted on a single context rule.
  static const int maxSigners = sdk.OZConstants.maxSigners;

  /// Maximum number of policies permitted on a single context rule.
  static const int maxPolicies = sdk.OZConstants.maxPolicies;

  /// Maximum number of bytes allowed for a context rule name.
  ///
  /// Enforced on-chain by the OpenZeppelin smart-account contract via
  /// `SmartAccountError::NameTooLong` (error code 3015). Hardcoded here
  /// because the SDK's [sdk.OZConstants] does not expose this value;
  /// without client-side validation the user would only learn of the
  /// rejection after completing the passkey ceremony and triggering a
  /// simulation, which is poor UX.
  static const int maxRuleNameBytes = 20;
}

/// Returns true when [a] and [b] denote the same on-chain signer identity.
///
/// Wraps the SDK comparator so widgets that need a duplicate-detection
/// check do not need to import `OZSmartAccountBuilders` directly.
bool signersEqual(OZSmartAccountSigner a, OZSmartAccountSigner b) =>
    sdk.OZSmartAccountBuilders.signersEqual(a, b);

/// Returns the Base64URL credential ID string for a WebAuthn-backed signer,
/// or null when [signer] is not a WebAuthn external signer.
///
/// Wraps the SDK helper for the same import-boundary reason as
/// [signersEqual].
String? getCredentialIdStringFromSigner(OZSmartAccountSigner signer) =>
    sdk.OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer);

/// Returns the canonical uniqueness key for a signer.
String getSignerKey(OZSmartAccountSigner signer) =>
    sdk.OZSmartAccountBuilders.getSignerKey(signer);

// ---------------------------------------------------------------------------
// Staged signer
// ---------------------------------------------------------------------------

/// Identifies how a staged signer was added in the builder.
enum StagedSignerType {
  /// Delegated (Stellar G-address) signer.
  delegated,

  /// Ed25519 external signer.
  ed25519,

  /// Passkey (WebAuthn) external signer.
  passkey,
}

/// A signer added to the in-progress context rule.
///
/// [type] drives the type-badge colour and label.
/// [identifier] is the short display string (truncated address or
/// credential-ID snippet).
/// [signer] is the underlying SDK signer that gets passed to
/// `addContextRule` at submit time.
final class StagedSigner {
  /// Constructs a staged signer record.
  const StagedSigner({
    required this.type,
    required this.identifier,
    required this.signer,
    this.registeredInForm = false,
  });

  /// The signer type as the user added it.
  final StagedSignerType type;

  /// Short display identifier for badges and remove rows.
  final String identifier;

  /// The underlying SDK signer.
  final OZSmartAccountSigner signer;

  /// True for a passkey the form registered, false for a signer picked from
  /// the existing signers or entered by address or key.
  final bool registeredInForm;

  /// Unique key for deduplication checks.
  String get uniqueKey => signer.uniqueKey;
}

// ---------------------------------------------------------------------------
// Staged policy
// ---------------------------------------------------------------------------

/// A policy attached to the in-progress context rule.
///
/// [info] is the canonical metadata (name, type, contract address).
/// [label] is the human-readable summary shown on the policy card.
/// [installParams] is the typed install parameters configured by the
/// add-form; the flow layer encodes it to an SCVal at submit time.
final class StagedPolicy {
  /// Constructs a staged policy record.
  const StagedPolicy({
    required this.info,
    required this.label,
    required this.installParams,
  });

  /// Policy metadata (type, name, contract address).
  final PolicyInfo info;

  /// Short human-readable description of the configured policy.
  final String label;

  /// Typed install parameters configured for this policy.
  final OZPolicyInstallParams installParams;

  /// Policy contract address shortcut.
  String get address => info.address;
}

// ---------------------------------------------------------------------------
// Flow policy entry
// ---------------------------------------------------------------------------

/// (address, SCVal) tuple consumed by
/// [ContextRuleFlow.addContextRule]. Mirrors the OZ SDK map shape using a
/// list so the flow can preserve the user's add-order before the
/// underlying manager sorts entries deterministically for hashing.
final class FlowPolicyEntry {
  /// Constructs a flow policy entry.
  const FlowPolicyEntry({
    required this.address,
    required this.installParams,
  });

  /// Policy contract C-address.
  final String address;

  /// Typed install parameters. Null entries are rejected by
  /// [ContextRuleFlow.addContextRule]; non-null entries are encoded to an
  /// SCVal via [OZPolicyInstallParams.toScVal] at submit time.
  final OZPolicyInstallParams? installParams;
}

// ---------------------------------------------------------------------------
// Add context rule result
// ---------------------------------------------------------------------------

/// Outcome of an [ContextRuleFlow.addContextRule] call.
///
/// [success] indicates whether the on-chain transaction was confirmed.
/// [hash] is populated when [success] is true.
/// [error] carries a sanitised user-facing message when [success] is false.
final class ContextRuleResult {
  /// Constructs a context-rule submission result.
  const ContextRuleResult({
    required this.success,
    this.hash,
    this.error,
    this.confirmOffers = const <PasskeyConfirmOffer>[],
  });

  /// True on confirmed on-chain submission.
  final bool success;

  /// On-chain transaction hash on success.
  final String? hash;

  /// Sanitised error message on failure.
  final String? error;

  /// The passkeys the form registered for the new rule that this device can
  /// confirm for the connected wallet.
  final List<PasskeyConfirmOffer> confirmOffers;
}

// ---------------------------------------------------------------------------
// Passkey confirmation offer
// ---------------------------------------------------------------------------

/// A passkey a result card offers to let connect on this device.
final class PasskeyConfirmOffer {
  /// Constructs an offer.
  const PasskeyConfirmOffer({required this.credentialId, this.stillSignerOf});

  /// The passkey's Base64URL credential ID.
  final String credentialId;

  /// For a passkey an edit removed: the lowest unexpired context rule that
  /// still holds it exactly once. Null for a passkey the form registered.
  final int? stillSignerOf;
}
