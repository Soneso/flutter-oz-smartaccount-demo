/// Tests for [MainScreenFlow.deployPendingAndProvision] and error wording.
///
/// Covers:
/// - Missing kit throws [StateError] and logs exactly one error entry.
/// - Network-free success path with progress reporting, balance refreshes,
///   DEMO token minting, and [DemoStateNotifier] reconciliation.
/// - Confirmed-deployment later failure (verbatim confirmed-deployment failure
///   message, single log, zeroed/null result balances, reconciled new
///   connection).
/// - Unconfirmed failure preserving any older connection and its balances.
/// - Wrong-credential connection after failure treated as unconfirmed.
/// - [WebAuthnCancelled] propagation (before confirm, after confirm, during
///   XLM refresh, during DEMO mint, during post-mint refresh) preserving exact
///   instance + stack trace after reconciliation with zero error logs.
/// - Error message wording checks for initializeKit, refreshBalances, and
///   disconnect.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/config/demo_config.dart' as config;
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'wallet_creation_test_support.dart'
    show FakeKitConnection, MockDemoTokenService, WalletCreationFixtures;

// ---------------------------------------------------------------------------
// Setup helpers
// ---------------------------------------------------------------------------

(ProviderContainer, DemoStateNotifier, ActivityLogNotifier) makeSetup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return (
    container,
    container.read(demoStateProvider.notifier),
    container.read(activityLogProvider.notifier),
  );
}

const String _existingContractId =
    'CEXISTING123456789012345678901234567890123456789012345678';
const String _existingCredId = 'cred-existing';
const String _pendingContractId =
    'CPENDING1234567890123456789012345678901234567890123456789';
const String _pendingCredId = 'cred-pending';

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('MainScreenFlow.deployPendingAndProvision', () {
    test('throws StateError when kit is not initialised', () async {
      final (_, demoState, activityLog) = makeSetup();

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await expectLater(
        flow.deployPendingAndProvision(credentialId: 'test-cred-id'),
        throwsA(isA<StateError>()),
      );
    });

    test(
      'logs exactly one error entry and rethrows when kit is absent',
      () async {
        final (container, demoState, activityLog) = makeSetup();

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
        );

        try {
          await flow.deployPendingAndProvision(credentialId: 'test-cred-id');
        } catch (_) {}

        final errorEntries = container
            .read(activityLogProvider)
            .where((e) => e.level == LogLevel.error)
            .toList();
        expect(errorEntries, hasLength(1));
      },
    );

    test(
      'succeeds, reports progress, reconciles state, and provisions DEMO',
      () async {
        final (container, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection();
        final tokenService = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();

        var xlmFetchCount = 0;
        var demoFetchCount = 0;
        final progressSteps = <String>[];

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          demoTokenService: tokenService,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                expect(credentialId, _pendingCredId);
                expect(autoFund, isTrue);
                expect(nativeTokenContract, config.nativeTokenContract);
                kitConn.setConnected(_pendingContractId, credentialId);
                return const OZDeployPendingResult(
                  contractId: _pendingContractId,
                  signedTransactionXdr: 'placeholder_xdr',
                  transactionHash: 'deploy-tx-hash',
                );
              },
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                expect(account, _pendingContractId);
                if (contract == config.nativeTokenContract) {
                  xlmFetchCount++;
                  return BigInt.from(100000000000); // 10000.0 XLM
                }
                demoFetchCount++;
                return BigInt.from(100000000000); // 10000.0 DEMO
              },
        );

        final result = await flow.deployPendingAndProvision(
          credentialId: _pendingCredId,
          onProgress: progressSteps.add,
        );

        expect(result.success, isTrue);
        expect(result.deploymentConfirmed, isTrue);
        expect(result.error, isNull);
        expect(result.xlmBalance, '10000');
        expect(result.demoTokenBalance, '10000');
        expect(progressSteps, <String>[
          'Deploying contract...',
          'Deploying demo token...',
        ]);
        // Initial refresh before mint + post-mint refresh.
        expect(xlmFetchCount, 2);
        expect(demoFetchCount, 1);
        expect(tokenService.callCount, 1);
        expect(tokenService.lastRecipientContractId, _pendingContractId);

        // DemoState reconciled to the newly deployed wallet.
        expect(demoState.currentState.isConnected, isTrue);
        expect(demoState.currentState.contractId, _pendingContractId);
        expect(demoState.currentState.credentialId, _pendingCredId);
        expect(demoState.currentState.xlmBalance, '10000');
        expect(demoState.currentState.demoTokenBalance, '10000');

        final entries = container.read(activityLogProvider);
        expect(
          entries.any(
            (e) =>
                e.level == LogLevel.success &&
                e.message.contains('Deployment succeeded'),
          ),
          isTrue,
        );
        expect(entries.any((e) => e.level == LogLevel.error), isFalse);
      },
    );

    test('classifies confirmed deployment with later failure once', () async {
      final (container, demoState, activityLog) = makeSetup();
      final kitConn = FakeKitConnection()
        ..setConnected(_existingContractId, _existingCredId);
      demoState.applyConnection(_existingContractId, _existingCredId);
      demoState.updateXlmBalance('50.0');
      demoState.updateDemoTokenBalance('25.0');

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: kitConn.read,
        deployPending:
            ({
              required String credentialId,
              required bool autoFund,
              required String nativeTokenContract,
            }) async {
              kitConn.setConnected(_pendingContractId, credentialId);
              throw Exception('Network timeout after the wallet connected');
            },
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async => BigInt.from(100000000),
      );

      final result = await flow.deployPendingAndProvision(
        credentialId: _pendingCredId,
      );

      expect(result.success, isFalse);
      expect(result.deploymentConfirmed, isTrue);
      expect(result.xlmBalance, '0.0');
      expect(result.demoTokenBalance, isNull);
      expect(
        result.error,
        startsWith('Deployment confirmed. A later step failed: '),
      );

      // Reconciled to the new deployed contract; its XLM balance is read and
      // the old DEMO balance cleared.
      expect(demoState.currentState.isConnected, isTrue);
      expect(demoState.currentState.contractId, _pendingContractId);
      expect(demoState.currentState.credentialId, _pendingCredId);
      expect(demoState.currentState.xlmBalance, '10');
      expect(demoState.currentState.demoTokenBalance, isNull);

      final errorEntries = container
          .read(activityLogProvider)
          .where((e) => e.level == LogLevel.error)
          .toList();
      expect(errorEntries, hasLength(1));
      expect(errorEntries.single.message, result.error);
    });

    test(
      'unconfirmed failure preserves previous wallet and its balances',
      () async {
        final (container, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection()
          ..setConnected(_existingContractId, _existingCredId);
        demoState.applyConnection(_existingContractId, _existingCredId);
        demoState.updateXlmBalance('75.0');
        demoState.updateDemoTokenBalance('12.5');

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                throw Exception('RPC simulation failed');
              },
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async => BigInt.from(100000000),
        );

        final result = await flow.deployPendingAndProvision(
          credentialId: _pendingCredId,
        );

        expect(result.success, isFalse);
        expect(result.deploymentConfirmed, isFalse);
        expect(result.xlmBalance, '0.0');
        expect(result.demoTokenBalance, isNull);
        expect(result.error, isNotNull);
        expect(result.error, isNot(startsWith('Deployment confirmed.')));

        // Previous wallet and balances survive untouched.
        expect(demoState.currentState.isConnected, isTrue);
        expect(demoState.currentState.contractId, _existingContractId);
        expect(demoState.currentState.credentialId, _existingCredId);
        expect(demoState.currentState.xlmBalance, '75.0');
        expect(demoState.currentState.demoTokenBalance, '12.5');

        final errorEntries = container
            .read(activityLogProvider)
            .where((e) => e.level == LogLevel.error)
            .toList();
        expect(errorEntries, hasLength(1));
        expect(errorEntries.single.message, startsWith('Deployment failed: '));
      },
    );

    test(
      'failure leaving a different credential connected is not confirmed',
      () async {
        final (_, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection();

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                // Different credential became connected, not the attempted one.
                kitConn.setConnected(_pendingContractId, 'other-credential');
                throw Exception('RPC error');
              },
        );

        final result = await flow.deployPendingAndProvision(
          credentialId: _pendingCredId,
        );

        expect(result.success, isFalse);
        expect(result.deploymentConfirmed, isFalse);
        // Still reconciled to the kit's actual connection.
        expect(demoState.currentState.contractId, _pendingContractId);
        expect(demoState.currentState.credentialId, 'other-credential');
      },
    );

    test(
      'propagates WebAuthnCancelled unchanged before confirmation',
      () async {
        final (container, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection()
          ..setConnected(_existingContractId, _existingCredId);
        demoState.applyConnection(_existingContractId, _existingCredId);
        demoState.updateXlmBalance('30.0');

        const cancelled = WebAuthnCancelled(message: 'cancelled before deploy');
        StackTrace? thrownStack;

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                try {
                  throw cancelled;
                } catch (_, st) {
                  thrownStack = st;
                  rethrow;
                }
              },
        );

        Object? caught;
        StackTrace? caughtStack;
        try {
          await flow.deployPendingAndProvision(credentialId: _pendingCredId);
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(identical(caught, cancelled), isTrue);
        expect(caughtStack.toString(), thrownStack.toString());
        expect(demoState.currentState.contractId, _existingContractId);
        expect(demoState.currentState.xlmBalance, '30.0');
        expect(
          container
              .read(activityLogProvider)
              .any((e) => e.level == LogLevel.error),
          isFalse,
        );
      },
    );

    test('propagates WebAuthnCancelled unchanged after confirmation', () async {
      final (container, demoState, activityLog) = makeSetup();
      final kitConn = FakeKitConnection();
      const cancelled = WebAuthnCancelled(message: 'cancelled after confirm');
      StackTrace? thrownStack;

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: kitConn.read,
        deployPending:
            ({
              required String credentialId,
              required bool autoFund,
              required String nativeTokenContract,
            }) async {
              kitConn.setConnected(_pendingContractId, credentialId);
              try {
                throw cancelled;
              } catch (_, st) {
                thrownStack = st;
                rethrow;
              }
            },
      );

      Object? caught;
      StackTrace? caughtStack;
      try {
        await flow.deployPendingAndProvision(credentialId: _pendingCredId);
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }

      expect(identical(caught, cancelled), isTrue);
      expect(caughtStack.toString(), thrownStack.toString());
      // Reconciled before rethrowing.
      expect(demoState.currentState.contractId, _pendingContractId);
      expect(demoState.currentState.credentialId, _pendingCredId);
      expect(
        container
            .read(activityLogProvider)
            .any((e) => e.level == LogLevel.error),
        isFalse,
      );
    });

    test(
      'propagates WebAuthnCancelled unchanged during initial balance refresh',
      () async {
        final (container, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection();
        const cancelled = WebAuthnCancelled(
          message: 'cancelled during refresh',
        );
        StackTrace? thrownStack;

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                kitConn.setConnected(_pendingContractId, credentialId);
                return const OZDeployPendingResult(
                  contractId: _pendingContractId,
                  signedTransactionXdr: 'placeholder_xdr',
                  transactionHash: 'tx-1',
                );
              },
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                try {
                  throw cancelled;
                } catch (_, st) {
                  thrownStack = st;
                  rethrow;
                }
              },
        );

        Object? caught;
        StackTrace? caughtStack;
        try {
          await flow.deployPendingAndProvision(credentialId: _pendingCredId);
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(identical(caught, cancelled), isTrue);
        expect(caughtStack.toString(), thrownStack.toString());
        expect(demoState.currentState.contractId, _pendingContractId);
        expect(
          container
              .read(activityLogProvider)
              .any((e) => e.level == LogLevel.error),
          isFalse,
        );
      },
    );

    test('propagates WebAuthnCancelled unchanged during DEMO mint', () async {
      final (container, demoState, activityLog) = makeSetup();
      final kitConn = FakeKitConnection();
      const cancelled = WebAuthnCancelled(message: 'cancelled during mint');
      StackTrace? thrownStack;

      final tokenService = MockDemoTokenService()
        ..onEnsureAndMint = (_) async {
          try {
            throw cancelled;
          } catch (_, st) {
            thrownStack = st;
            rethrow;
          }
        };

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        demoTokenService: tokenService,
        readConnection: kitConn.read,
        deployPending:
            ({
              required String credentialId,
              required bool autoFund,
              required String nativeTokenContract,
            }) async {
              kitConn.setConnected(_pendingContractId, credentialId);
              return const OZDeployPendingResult(
                contractId: _pendingContractId,
                signedTransactionXdr: 'placeholder_xdr',
                transactionHash: 'tx-2',
              );
            },
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async => BigInt.from(100000000),
      );

      Object? caught;
      StackTrace? caughtStack;
      try {
        await flow.deployPendingAndProvision(credentialId: _pendingCredId);
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }

      expect(identical(caught, cancelled), isTrue);
      expect(caughtStack.toString(), thrownStack.toString());
      expect(demoState.currentState.contractId, _pendingContractId);
      expect(
        container
            .read(activityLogProvider)
            .any((e) => e.level == LogLevel.error),
        isFalse,
      );
    });

    test(
      'propagates WebAuthnCancelled unchanged during post-mint refresh',
      () async {
        final (container, demoState, activityLog) = makeSetup();
        final kitConn = FakeKitConnection();
        const cancelled = WebAuthnCancelled(
          message: 'cancelled during post-mint refresh',
        );
        StackTrace? thrownStack;

        final tokenService = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();

        var fetchCalls = 0;
        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          demoTokenService: tokenService,
          readConnection: kitConn.read,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                kitConn.setConnected(_pendingContractId, credentialId);
                return const OZDeployPendingResult(
                  contractId: _pendingContractId,
                  signedTransactionXdr: 'placeholder_xdr',
                  transactionHash: 'tx-3',
                );
              },
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                fetchCalls++;
                if (fetchCalls == 1) return BigInt.from(100000000);
                try {
                  throw cancelled;
                } catch (_, st) {
                  thrownStack = st;
                  rethrow;
                }
              },
        );

        Object? caught;
        StackTrace? caughtStack;
        try {
          await flow.deployPendingAndProvision(credentialId: _pendingCredId);
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(identical(caught, cancelled), isTrue);
        expect(caughtStack.toString(), thrownStack.toString());
        expect(demoState.currentState.contractId, _pendingContractId);
        expect(
          container
              .read(activityLogProvider)
              .any((e) => e.level == LogLevel.error),
          isFalse,
        );
      },
    );
  });

  group('MainScreenFlow error message wording', () {
    test(
      'initializeKit logs "Failed to initialize SDK:" on bootstrap failure',
      () async {
        final (container, demoState, activityLog) = makeSetup();

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
        );
        await flow.initializeKit();

        final entries = container.read(activityLogProvider);
        expect(
          entries.any(
            (e) =>
                e.level == LogLevel.error &&
                e.message.contains('Failed to initialize SDK:'),
          ),
          isTrue,
          reason:
              'Expected error log entry prefixed "Failed to initialize SDK:"',
        );
      },
    );

    test('refreshBalances exits early when kit is null', () async {
      final (container, demoState, activityLog) = makeSetup();

      demoState.applyConnection(
        'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        'cred',
      );

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      final countBefore = container.read(activityLogProvider).length;
      await flow.refreshBalances();
      final countAfter = container.read(activityLogProvider).length;

      expect(countAfter, equals(countBefore));
    });
  });

  group('MainScreenFlow.disconnect error message', () {
    test('does not use deprecated "Disconnect error:" phrasing', () async {
      final (container, demoState, activityLog) = makeSetup();

      final kit = OZSmartAccountKit.create(
        config: buildDemoKitConfig(storage: OZInMemoryStorageAdapter()),
      );
      demoState.kit = kit;
      demoState.applyConnection(
        'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        'cred',
      );

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await flow.disconnect();

      final entries = container.read(activityLogProvider);
      final hasDeprecated = entries.any(
        (e) => e.message.contains('Disconnect error:'),
      );
      expect(
        hasDeprecated,
        isFalse,
        reason:
            'Log entries must not use deprecated "Disconnect error:" phrasing',
      );
    });
  });
}
