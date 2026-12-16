/// Shared signer descriptor types used by the transfer, context-rule, and
/// approve flows, and by widgets that pick signers.
///
/// Kept in a standalone file so `transfer_flow.dart` and
/// `selected_signer_builder.dart` can both depend on these types without a
/// mutual import.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../util/error_utils.dart' show DemoError;
import '../util/format_utils.dart' show bytesToHex, truncateAddress, truncateCredentialId;
import '../util/signer_type_label.dart';

export 'ed25519_signer_identity.dart';

// ---------------------------------------------------------------------------
// SignerKind — categorization of signer types
// ---------------------------------------------------------------------------

/// Categorization of the signer represented by a [SignerInfo].
///
/// Determines the section the signer is rendered in within the signer picker
/// and the auth path used when the transaction is submitted.
enum SignerKind {
  /// WebAuthn passkey signer (an [OZExternalSigner] whose [keyData] contains
  /// a credential ID).
  passkey,

  /// Stellar account ("delegated") signer authorized by a G-address keypair.
  delegated,

  /// Ed25519 external signer (an [OZExternalSigner] without a WebAuthn
  /// credential ID).
  ed25519,
}

// ---------------------------------------------------------------------------
// SignerInfo — signer descriptor used by the transfer and context-rule flows
// ---------------------------------------------------------------------------

/// Describes a signer on the connected smart account, returned by
/// [TransferFlow.loadAvailableSigners] and
/// [ContextRuleFlow.loadAvailableSigners].
final class SignerInfo {
  /// Constructs a signer info record.
  const SignerInfo({
    required this.displayLabel,
    required this.address,
    required this.kind,
    required this.isConnectedCredential,
    this.credentialId,
    this.rawSigner,
  });

  /// Human-readable label (e.g. passkey credential ID snippet, G-address).
  final String displayLabel;

  /// Stellar address (G-address for delegated signers, empty otherwise).
  final String address;

  /// Category of this signer; controls how the picker groups and authorizes
  /// it.
  final SignerKind kind;

  /// True when this passkey matches the currently connected credential.
  ///
  /// Only meaningful when [kind] is [SignerKind.passkey].
  final bool isConnectedCredential;

  /// Base64URL credential ID for passkey signers, null for delegated and
  /// Ed25519 signers.
  final String? credentialId;

  /// The underlying SDK signer this entry was extracted from.
  ///
  /// Carries the on-chain `keyData` required by
  /// [OZMultiSignerManager.submitWithMultipleSigners] for rule resolution.
  /// May be null when the entry was constructed by a widget test that does
  /// not exercise multi-signer submission.
  final OZSmartAccountSigner? rawSigner;

  /// Short name of the signer kind for messages, such as "Passkey".
  String get kindLabel => switch (kind) {
    SignerKind.passkey => SignerTypeLabel.passkeyShort,
    SignerKind.delegated => SignerTypeLabel.stellarAccount,
    SignerKind.ed25519 => SignerTypeLabel.ed25519,
  };
}

// ---------------------------------------------------------------------------
// extractSignerInfos — deduplicated signer list from context rules
// ---------------------------------------------------------------------------

/// Extracts deduplicated [SignerInfo] entries from [rules].
///
/// Each [OZParsedContextRule]'s signers are inspected:
///
/// - [OZExternalSigner] with a WebAuthn credential ID in [keyData] →
///   [SignerKind.passkey]. The entry is flagged [SignerInfo.isConnectedCredential]
///   when its credential ID matches [connectedCredentialId].
/// - [OZExternalSigner] without a credential ID → [SignerKind.ed25519] with
///   a short hex preview of [keyData].
/// - [OZDelegatedSigner] → [SignerKind.delegated].
///
/// Signers with the same [OZSmartAccountSigner.uniqueKey] across multiple
/// rules are deduplicated — each unique signer appears once.
List<SignerInfo> extractSignerInfos(
  List<OZParsedContextRule> rules, {
  String? connectedCredentialId,
}) {
  final seen = <String>{};
  final signers = <SignerInfo>[];

  for (final rule in rules) {
    for (final signer in rule.signers) {
      final key = signer.uniqueKey;
      if (!seen.add(key)) continue;

      if (signer is OZExternalSigner) {
        final credentialId =
            OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer);
        if (credentialId != null) {
          final isConnected = connectedCredentialId != null &&
              credentialId == connectedCredentialId;
          signers.add(SignerInfo(
            displayLabel: truncateCredentialId(credentialId),
            address: '',
            kind: SignerKind.passkey,
            isConnectedCredential: isConnected,
            credentialId: credentialId,
            rawSigner: signer,
          ));
        } else {
          // Ed25519 signers are identified by their public key, not the
          // verifier contract address. Show a short hex preview of keyData.
          final keyHex = bytesToHex(signer.keyData);
          final keyPreview =
              keyHex.length > 8 ? keyHex.substring(0, 8) : keyHex;
          signers.add(SignerInfo(
            displayLabel: 'key:$keyPreview...',
            address: signer.verifierAddress,
            kind: SignerKind.ed25519,
            isConnectedCredential: false,
            rawSigner: signer,
          ));
        }
      } else if (signer is OZDelegatedSigner) {
        final address = signer.address;
        signers.add(SignerInfo(
          displayLabel: truncateAddress(address),
          address: address,
          kind: SignerKind.delegated,
          isConnectedCredential: false,
          rawSigner: signer,
        ));
      }
    }
  }

  return signers;
}

/// How an action signs, from [signingPathFor].
enum SigningPath {
  /// The connected passkey signs alone, without the signer picker.
  connectedPasskey,

  /// The user chooses the signers in the signer picker.
  picker,

  /// Nothing can sign: no passkey is connected and [signers] is empty.
  none,
}

/// Returns how an action signs with [signers] while [connectedCredentialId]
/// is the connected passkey, null for a wallet opened by its address.
///
/// The connected passkey signs alone when [signers] is empty or holds only
/// that passkey. A single delegated or Ed25519 signer goes through the
/// picker, where the user pairs the wallet or enters the secret key. Without
/// a connected passkey every signer is chosen in the picker.
SigningPath signingPathFor(
  List<SignerInfo> signers, {
  required String? connectedCredentialId,
}) {
  if (connectedCredentialId == null) {
    return signers.isEmpty ? SigningPath.none : SigningPath.picker;
  }
  if (signers.isEmpty) return SigningPath.connectedPasskey;
  if (signers.length != 1) return SigningPath.picker;
  final signer = signers.single;
  return signer.kind == SignerKind.passkey && signer.isConnectedCredential
      ? SigningPath.connectedPasskey
      : SigningPath.picker;
}

/// The message for an [action] that cannot sign without a connected passkey,
/// such as "Transferring".
String needsPasskeyConnection(String action) =>
    '$action needs a connection with a passkey.';

// ---------------------------------------------------------------------------
// SignerRequirement: signers a policy-free authorizing rule needs
// ---------------------------------------------------------------------------

/// The signers an operation must carry because the rule that authorizes it
/// has no policies.
///
/// A rule without policies authorizes only when every one of its signers
/// signs.
final class SignerRequirement {
  /// Constructs a requirement for the rule [ruleName] and its [signers].
  const SignerRequirement({required this.ruleName, required this.signers});

  /// Name of the authorizing rule.
  final String ruleName;

  /// Every signer of the authorizing rule, as entries of the signer list the
  /// requirement was built from.
  final List<SignerInfo> signers;
}

/// Returns the signers that an operation in [context] must carry, or null
/// when the authorizing rule is not known before the signers are chosen or
/// has policies.
///
/// The SDK authorizes with the only rule that matches [context] whatever
/// signers are selected, so that rule is the authorizing rule. Rules whose
/// `validUntil` lies before [latestLedger] do not match. [availableSigners]
/// is the list from [extractSignerInfos] over the same [rules].
SignerRequirement? signerRequirementFor({
  required List<OZParsedContextRule> rules,
  required OZContextRuleType context,
  required List<SignerInfo> availableSigners,
  int? latestLedger,
}) {
  final candidates = rules.where((rule) {
    final validUntil = rule.validUntil;
    if (latestLedger != null && validUntil != null && validUntil < latestLedger) {
      return false;
    }
    return rule.contextType is OZContextRuleTypeDefault ||
        rule.contextType == context;
  }).toList(growable: false);
  if (candidates.length != 1) return null;

  final rule = candidates.single;
  if (rule.policies.isNotEmpty || rule.signers.isEmpty) return null;

  final ruleKeys = {for (final signer in rule.signers) signer.uniqueKey};
  return SignerRequirement(
    ruleName: rule.name,
    signers: availableSigners
        .where((info) => ruleKeys.contains(info.rawSigner?.uniqueKey))
        .toList(growable: false),
  );
}

/// Builds the [signerRequirementFor] an operation in [context] and returns it
/// with the credential ids of its passkeys that [storage] holds.
///
/// [latestLedger] supplies the ledger the rule expiry is judged against; a
/// failure of it propagates, because an expired rule counted as a candidate
/// would hide the requirement. Without [latestLedger] no rule counts as
/// expired.
Future<({SignerRequirement? requirement, Set<String> storedCredentialIds})>
loadSignerRequirement({
  required List<OZParsedContextRule> rules,
  required OZContextRuleType context,
  required List<SignerInfo> availableSigners,
  required Future<int> Function()? latestLedger,
  required OZStorageAdapter? storage,
}) async {
  final ledger = await latestLedger?.call();
  final requirement = signerRequirementFor(
    rules: rules,
    context: context,
    availableSigners: availableSigners,
    latestLedger: ledger,
  );
  final stored = <String>{};
  if (requirement != null && storage != null) {
    for (final signer in requirement.signers) {
      final credentialId = signer.credentialId;
      if (credentialId == null) continue;
      try {
        if (await storage.get(credentialId) != null) stored.add(credentialId);
      } catch (_) {
        // An unreadable entry counts as not stored; the user selects it.
      }
    }
  }
  return (requirement: requirement, storedCredentialIds: stored);
}

/// Result of loading the signer list, with the requirement of the rule that
/// authorizes the operation, from one read of the context rules.
///
/// The flow distinguishes "no signers available" (legitimate, empty list)
/// from "failed to load signers" (network or parse error) so the screen can
/// surface an error card instead of silently falling back to the
/// single-signer path.
final class LoadAvailableSignersResult {
  /// Constructs a successful result with the loaded [signers] list.
  const LoadAvailableSignersResult.success(
    this.signers, {
    this.requirement,
    this.storedCredentialIds = const <String>{},
  }) : error = null,
       isSuccess = true;

  /// Constructs a failure result carrying the classified [error].
  const LoadAvailableSignersResult.failure(this.error)
    : signers = const <SignerInfo>[],
      requirement = null,
      storedCredentialIds = const <String>{},
      isSuccess = false;

  /// True when the signers list was loaded successfully.
  final bool isSuccess;

  /// The signers list. Empty when [isSuccess] is false.
  final List<SignerInfo> signers;

  /// The signers the operation must carry, or null when no such requirement
  /// is known.
  final SignerRequirement? requirement;

  /// Credential ids of the passkeys in [requirement] that this device has
  /// stored.
  final Set<String> storedCredentialIds;

  /// The classified error. Null when [isSuccess] is true.
  final DemoError? error;
}
