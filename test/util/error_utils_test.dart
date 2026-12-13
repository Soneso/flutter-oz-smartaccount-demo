import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/util/error_utils.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  // ---------------------------------------------------------------------------
  // DemoError
  // ---------------------------------------------------------------------------

  group('DemoError', () {
    test('toString includes category and message', () {
      const err = DemoError(
        message: 'test message',
        category: DemoErrorCategory.network,
      );
      expect(err.toString(), contains('network'));
      expect(err.toString(), contains('test message'));
    });
  });

  // ---------------------------------------------------------------------------
  // classifyError — cancel keywords
  // ---------------------------------------------------------------------------

  group('classifyError — user cancellation', () {
    test('typed WebAuthnCancelled is classified as userCancelled', () {
      const err = WebAuthnCancelled(message: 'User cancelled passkey ceremony');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.userCancelled));
      expect(result.message, contains('Cancelled'));
    });

    test('context prefix is prepended to WebAuthnCancelled message', () {
      const err = WebAuthnCancelled(message: 'User dismissed the sheet');
      final result = classifyError(err, context: 'Passkey registration');
      expect(result.message, startsWith('Passkey registration:'));
    });

    // The typed check is the only signal for cancellation. Plain exceptions
    // that happen to contain "cancel", "abort", or "not allowed" in their
    // message are NOT classified as userCancelled — they fall through to
    // network or unexpected. This prevents an adversarial relayer response
    // from silently downgrading a hard error.
    test(
      'plain exception containing "cancel" is NOT classified as userCancelled',
      () {
        final err = Exception('User cancelled the operation');
        final result = classifyError(err);
        expect(result.category, isNot(equals(DemoErrorCategory.userCancelled)));
      },
    );

    test(
      'plain exception containing "not allowed" is NOT classified as userCancelled',
      () {
        final err = Exception('NotAllowedError: The operation is not allowed');
        final result = classifyError(err);
        expect(result.category, isNot(equals(DemoErrorCategory.userCancelled)));
      },
    );

    test(
      'plain exception containing "abort" is NOT classified as userCancelled',
      () {
        final err = Exception('AbortError from platform');
        final result = classifyError(err);
        expect(result.category, isNot(equals(DemoErrorCategory.userCancelled)));
      },
    );
  });

  // ---------------------------------------------------------------------------
  // classifyError — network keywords
  // ---------------------------------------------------------------------------

  group('classifyError — network error', () {
    test('exception containing "socket" is classified as network', () {
      final err = Exception('SocketException: connection refused');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.network));
      expect(result.message, contains('Network error'));
    });

    test('exception containing "timeout" is classified as network', () {
      final err = Exception('Request timeout after 30s');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.network));
    });

    test('exception containing "host lookup" is classified as network', () {
      final err = Exception('Failed host lookup: soroban-testnet.stellar.org');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.network));
    });

    test('exception containing "connection" is classified as network', () {
      final err = Exception('Connection reset by peer');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.network));
    });

    test('exception containing "unreachable" is classified as network', () {
      final err = Exception('Network unreachable');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.network));
    });
  });

  // ---------------------------------------------------------------------------
  // classifyError — DemoError passthrough
  // ---------------------------------------------------------------------------

  group('classifyError — DemoError passthrough', () {
    test('DemoError is returned unchanged', () {
      const original = DemoError(
        message: 'On-chain failure',
        category: DemoErrorCategory.onChain,
      );
      final result = classifyError(original);
      expect(result, same(original));
    });
  });

  // ---------------------------------------------------------------------------
  // classifyError — unexpected fallback
  // ---------------------------------------------------------------------------

  group('classifyError — unexpected', () {
    test('unknown exception is classified as unexpected', () {
      final err = Exception('Some internal error with no keyword');
      final result = classifyError(err);
      expect(result.category, equals(DemoErrorCategory.unexpected));
      // The fallback now surfaces the underlying error's toString() so demo
      // developers can diagnose unknown failures.
      expect(result.message, startsWith('Unexpected error: '));
      expect(result.message, contains('Some internal error with no keyword'));
    });

    test('unexpected error cause is preserved', () {
      final cause = Exception('raw cause');
      final result = classifyError(cause);
      expect(result.cause, same(cause));
    });

    test('context is prepended to unexpected message', () {
      final err = Exception('mystery');
      final result = classifyError(err, context: 'Deploy');
      expect(result.message, startsWith('Deploy:'));
    });
  });

  // ---------------------------------------------------------------------------
  // withReadableRuleErrors and ContextRuleSelectionException
  // ---------------------------------------------------------------------------

  group('withReadableRuleErrors', () {
    test('wraps ambiguous contextRuleIds SmartAccountInvalidInput with exact '
        'message and preserved cause', () async {
      final sdkError = SmartAccountValidationException.invalidInput(
        'contextRuleIds',
        'multiple context rules match signers [1, 2]; pass contextRuleIds',
      );

      ContextRuleSelectionException? caught;
      try {
        await withReadableRuleErrors<void>(() async => throw sdkError);
      } on ContextRuleSelectionException catch (e) {
        caught = e;
      }

      expect(caught, isNotNull);
      expect(
        caught!.message,
        equals(
          'The SDK could not select one context rule for this operation. '
          'This transaction was not submitted. '
          'Invalid input for contextRuleIds: '
          'multiple context rules match signers [1, 2]; pass contextRuleIds',
        ),
      );
      expect(caught.cause, same(sdkError));
    });

    test(
      'wraps missing-rule contextRuleIds SmartAccountInvalidInput',
      () async {
        final sdkError = SmartAccountValidationException.invalidInput(
          'contextRuleIds',
          'no matching context rule found for operation',
        );

        ContextRuleSelectionException? caught;
        try {
          await withReadableRuleErrors<void>(() async => throw sdkError);
        } on ContextRuleSelectionException catch (e) {
          caught = e;
        }

        expect(caught, isNotNull);
        expect(
          caught!.message,
          equals(
            'The SDK could not select one context rule for this operation. '
            'This transaction was not submitted. '
            'Invalid input for contextRuleIds: '
            'no matching context rule found for operation',
          ),
        );
        expect(caught.cause, same(sdkError));
      },
    );

    test(
      'rethrows unrelated SmartAccountInvalidInput unchanged with stack',
      () async {
        final sdkError = SmartAccountValidationException.invalidInput(
          'amount',
          'must be positive',
        );

        Object? caught;
        StackTrace? originalStack;
        StackTrace? caughtStack;
        try {
          await withReadableRuleErrors<void>(() async {
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(sdkError, originalStack!);
          });
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(caught, same(sdkError));
        expect(caughtStack, same(originalStack));
      },
    );

    test(
      'rethrows unrelated exception with matching prefix text unchanged',
      () async {
        final other = Exception(
          'Invalid input for contextRuleIds: plain exception not from SDK',
        );

        Object? caught;
        StackTrace? originalStack;
        StackTrace? caughtStack;
        try {
          await withReadableRuleErrors<void>(() async {
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(other, originalStack!);
          });
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(caught, same(other));
        expect(caughtStack, same(originalStack));
      },
    );

    test(
      'rethrows WebAuthnCancelled unchanged with original identity and stack',
      () async {
        const cancel = WebAuthnCancelled(message: 'User cancelled');

        Object? caught;
        StackTrace? originalStack;
        StackTrace? caughtStack;
        try {
          await withReadableRuleErrors<void>(() async {
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(cancel, originalStack!);
          });
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(caught, same(cancel));
        expect(caughtStack, same(originalStack));
      },
    );
  });

  group('classifyError: ContextRuleSelectionException', () {
    test('classifies as onChain before network heuristics and 240-char '
        'truncation, preserving full message, context, and cause', () async {
      // Deliberately includes network-like words ("socket", "connection",
      // "timeout", "unreachable") AND cancellation-like words ("cancel") AND
      // exceeds the 240-character unexpected fallback cap.
      final longReason =
          'socket connection timeout unreachable cancel '
          '${'candidate-rule-detail-' * 16}';
      final sdkError = SmartAccountValidationException.invalidInput(
        'contextRuleIds',
        longReason,
      );

      ContextRuleSelectionException? wrapped;
      try {
        await withReadableRuleErrors<void>(() async => throw sdkError);
      } on ContextRuleSelectionException catch (e) {
        wrapped = e;
      }

      final classified = classifyError(wrapped!);
      expect(classified.category, DemoErrorCategory.onChain);
      expect(classified.category, isNot(DemoErrorCategory.network));
      expect(classified.category, isNot(DemoErrorCategory.userCancelled));
      expect(classified.message, equals(wrapped.message));
      expect(classified.message.length, greaterThan(300));
      expect(classified.cause, same(wrapped));

      final withContext = classifyError(wrapped, context: 'Transfer failed');
      expect(withContext.category, DemoErrorCategory.onChain);
      expect(
        withContext.message,
        equals('Transfer failed: ${wrapped.message}'),
      );
      expect(withContext.cause, same(wrapped));
    });
  });

  group('classifyError: unverified wallet provenance', () {
    const contractId =
        'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';

    test('an indexer reason adds that a later attempt can succeed', () {
      final error = SmartAccountWalletException.provenanceUnverified(
        contractId: contractId,
        reason: SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
        details: 'The indexer does not hold its complete creation.',
      );

      expect(
        classifyError(error).message,
        'Wallet $contractId has unverified birth provenance. The indexer '
        'does not hold its complete creation. A later attempt can succeed. '
        'Try connecting again later.',
      );
    });

    test('only the indexer reasons add the suffix; every other reason keeps '
        'the SDK message', () {
      const indexerReasons = {
        SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
        SmartAccountWalletProvenanceReason.indexerReducerErrors,
        SmartAccountWalletProvenanceReason.indexerMalformed,
      };
      for (final reason in SmartAccountWalletProvenanceReason.values) {
        final error = SmartAccountWalletException.provenanceUnverified(
          contractId: contractId,
          reason: reason,
          details: 'Details.',
        );
        final expected = indexerReasons.contains(reason)
            ? '${error.message} A later attempt can succeed. '
                  'Try connecting again later.'
            : error.message;
        expect(classifyError(error).message, expected, reason: reason.name);
      }
    });

    test('the indexer-behind error keeps the SDK message', () {
      final error = SmartAccountWalletException.indexerBehind(
        contractId: contractId,
        indexedThroughLedger: 100,
        latestLedger: 120,
      );

      expect(classifyError(error).message, error.message);
    });
  });

  group('classifyError: contract error 3002', () {
    SmartAccountTransactionSimulationFailed simulationFailure(String header) =>
        SmartAccountTransactionSimulationFailed.withSimulationData(
          'Transaction simulation failed: $header',
          diagnosticEventsXdr: const <String>[],
          reportedContractError: SimulateTransactionResponse.fromJson({
            'result': {'error': header},
          }).reportedContractError(),
        );

    test('explains UnvalidatedContext without the contract code', () {
      final classified = classifyError(
        simulationFailure('HostError: Error(Contract, #3002)'),
        context: 'Edit failed',
      );

      expect(
        classified.message,
        'Edit failed: The account did not accept the signatures. A rule '
        'without policies needs a signature from each of its signers, and a '
        'rule with policies needs the signatures its policies require.',
      );
      expect(classified.category, DemoErrorCategory.onChain);
    });

    test('keeps the SDK message for another contract code', () {
      final error = simulationFailure('HostError: Error(Contract, #3006)');

      expect(classifyError(error).message, error.message);
    });
  });
}
