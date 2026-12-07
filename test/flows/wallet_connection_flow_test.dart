/// Tests for [WalletConnectionFlow] and [reconcileConnection].
///
/// Covers:
/// - Auto / indexer / address / finalize connect + kit reconciliation on
///   success, null, ambiguous, refused code (2005), and cancellation.
/// - Retry pending deployment: ordinary success with progress + provisioning,
///   confirmed later failure, unconfirmed failure preserving older wallet,
///   wrong-credential failure, and WebAuthnCancelled identity/stack propagation
///   (before/after fake confirmation, during balance refresh, and during mint).
/// - Shared connection-flow lock serialization across autoConnect,
///   connectViaIndexer, connectWithAddress, finalizeAmbiguous,
///   retryPendingDeploy, and disconnect.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/config/demo_config.dart' as config;
import 'package:smart_account_demo/flows/connection_lifecycle.dart';
import 'package:smart_account_demo/flows/wallet_connection_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'wallet_connection_test_support.dart';
import 'wallet_creation_test_support.dart'
    show MockDemoTokenService, WalletCreationFixtures;

void main() {
  // ---------------------------------------------------------------------------
  // Lifecycle seam: reconcileConnection
  // ---------------------------------------------------------------------------

  group('reconcileConnection', () {
    test('reconciles first and rethrows exact WebAuthnCancelled instance and '
        'stack trace without logging', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final demoState = container.read(demoStateProvider.notifier);
      final kitConn = FakeKitConnection();

      const cancel = WebAuthnCancelled(message: 'User cancelled');
      StackTrace? originalStack;
      Object? caught;
      StackTrace? caughtStack;

      try {
        await reconcileConnection<void>(
          demoState: demoState,
          readConnection: kitConn.read,
          block: () async {
            kitConn.setConnected(
              WalletConnectionFixtures.defaultContractId,
              WalletConnectionFixtures.defaultCredentialId,
            );
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(cancel, originalStack!);
          },
        );
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }

      expect(caught, same(cancel));
      expect(caughtStack, same(originalStack));
      expect(demoState.currentState.isConnected, isTrue);
      expect(
        demoState.currentState.contractId,
        WalletConnectionFixtures.defaultContractId,
      );
      expect(container.read(activityLogProvider), isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // Path A: autoConnect
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow: autoConnect', () {
    test(
      'session restore returns ConnectionResultConnected, state reconciled',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        deps.walletOps.connectResult = WalletConnectionFixtures.connectedResult(
          restoredFromSession: true,
        );

        final result = await deps.flow.autoConnect();

        expect(result, isA<ConnectionResultConnected>());
        final connected = result! as ConnectionResultConnected;
        expect(connected.restoredFromSession, isTrue);
        expect(deps.state.isConnected, isTrue);
        expect(
          deps.state.contractId,
          equals(WalletConnectionFixtures.defaultContractId),
        );
      },
    );

    test(
      'auto connect with no-result returns null and reconciles cleared session',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        // Previously connected wallet; restore drops a refused session and
        // continues to null.
        deps.kitConnection.setConnected(
          WalletConnectionFixtures.altContractId,
          WalletConnectionFixtures.altCredentialId,
        );
        deps.demoState.applyConnection(
          WalletConnectionFixtures.altContractId,
          WalletConnectionFixtures.altCredentialId,
        );
        deps.walletOps.clearConnectionOnConnect = true;
        deps.walletOps.connectResult = null;

        final result = await deps.flow.autoConnect();

        expect(result, isNull);
        expect(deps.state.isConnected, isFalse);
        expect(deps.state.contractId, isNull);
      },
    );

    test('auto connect with Ambiguous returns ConnectionResultAmbiguous and '
        'reconciles cleared refused session', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.kitConnection.setConnected(
        WalletConnectionFixtures.altContractId,
        WalletConnectionFixtures.altCredentialId,
      );
      deps.demoState.applyConnection(
        WalletConnectionFixtures.altContractId,
        WalletConnectionFixtures.altCredentialId,
      );
      deps.walletOps.clearConnectionOnConnect = true;
      deps.walletOps.connectResult = WalletConnectionFixtures.ambiguousResult();

      final result = await deps.flow.autoConnect();

      expect(result, isA<ConnectionResultAmbiguous>());
      final ambiguous = result! as ConnectionResultAmbiguous;
      expect(ambiguous.candidates.length, equals(2));
      expect(deps.state.isConnected, isFalse);
    });

    test(
      'refused connect (2005 CodeNotAccepted) reconciles and rethrows',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        deps.kitConnection.setConnected(
          WalletConnectionFixtures.altContractId,
          WalletConnectionFixtures.altCredentialId,
        );
        deps.demoState.applyConnection(
          WalletConnectionFixtures.altContractId,
          WalletConnectionFixtures.altCredentialId,
        );
        deps.walletOps.clearConnectionOnConnect = true;
        deps
            .walletOps
            .connectError = SmartAccountWalletException.codeNotAccepted(
          contractId: WalletConnectionFixtures.defaultContractId,
          actualWasmHash:
              'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef',
          acceptedWasmHashes: const <String>[
            'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
          ],
        );

        await expectLater(
          deps.flow.autoConnect(),
          throwsA(isA<SmartAccountWalletCodeNotAccepted>()),
        );
        expect(deps.state.isConnected, isFalse);
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isTrue);
      },
    );

    test(
      'user cancellation reconciles and rethrows WebAuthnCancelled',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        deps.walletOps.connectError = makeCancelledError();

        await expectLater(
          deps.flow.autoConnect(),
          throwsA(isA<WebAuthnCancelled>()),
        );
        expect(deps.state.isConnected, isFalse);
      },
    );

    test('cancellation writes info log', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.connectError = makeCancelledError();

      try {
        await deps.flow.autoConnect();
      } on WebAuthnCancelled {
        // expected
      }

      final hasCancel = deps.logEntries.any(
        (e) =>
            e.level == LogLevel.info &&
            e.message.toLowerCase().contains('cancelled'),
      );
      expect(hasCancel, isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  // Path B: connectViaIndexer
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — connectViaIndexer', () {
    test('single result returns ConnectionResultConnected', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectResult = WalletConnectionFixtures.connectedResult();

      final result = await deps.flow.connectViaIndexer();

      expect(result, isA<ConnectionResultConnected>());
      expect(deps.state.isConnected, isTrue);
      expect(deps.walletOps.authenticateCallCount, equals(1));
      expect(deps.walletOps.connectCallCount, equals(1));
    });

    test('ambiguous result returns ConnectionResultAmbiguous', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectResult = WalletConnectionFixtures.ambiguousResult();

      final result = await deps.flow.connectViaIndexer();

      expect(result, isA<ConnectionResultAmbiguous>());
      final ambiguous = result! as ConnectionResultAmbiguous;
      expect(ambiguous.candidates.length, equals(2));
      expect(deps.state.isConnected, isFalse);
    });

    test('no indexer result returns null', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectResult = null;

      final result = await deps.flow.connectViaIndexer();

      expect(result, isNull);
      expect(deps.state.isConnected, isFalse);
    });

    test(
      'user cancellation during authenticate rethrows WebAuthnCancelled',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        deps.walletOps.authenticateError = makeCancelledError();

        await expectLater(
          deps.flow.connectViaIndexer(),
          throwsA(isA<WebAuthnCancelled>()),
        );
        expect(deps.walletOps.connectCallCount, equals(0));
      },
    );

    test(
      'WebAuthnCancelled during connectWallet rethrows without error log',
      () async {
        final deps = WalletConnectionFixtures.makeFlow();
        deps.walletOps.authenticateResult =
            WalletConnectionFixtures.authenticateResult();
        final cancel = makeCancelledError();
        deps.walletOps.connectError = cancel;

        Object? caught;
        try {
          await deps.flow.connectViaIndexer();
        } catch (e) {
          caught = e;
        }

        expect(caught, same(cancel));
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Path C: connectWithAddress
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — connectWithAddress', () {
    const address = WalletConnectionFixtures.defaultContractId;

    test('connected result returned, state reconciled', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectResult = WalletConnectionFixtures.connectedResult();

      final result = await deps.flow.connectWithAddress(address);

      expect(result, isA<ConnectionResultConnected>());
      expect(deps.state.isConnected, isTrue);
      expect(deps.walletOps.lastConnectOptions?.contractId, equals(address));
    });

    test('no-result returns null', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectResult = null;

      final result = await deps.flow.connectWithAddress(address);

      expect(result, isNull);
      expect(deps.state.isConnected, isFalse);
    });

    test('user cancellation rethrows WebAuthnCancelled', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateError = makeCancelledError();

      await expectLater(
        deps.flow.connectWithAddress(address),
        throwsA(isA<WebAuthnCancelled>()),
      );
    });

    test('SDK connect error rethrows', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.authenticateResult =
          WalletConnectionFixtures.authenticateResult();
      deps.walletOps.connectError = MockRpcError();

      await expectLater(
        deps.flow.connectWithAddress(address),
        throwsA(isA<MockRpcError>()),
      );
    });
  });

  // ---------------------------------------------------------------------------
  // finalizeAmbiguous
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — finalizeAmbiguous', () {
    test('returns ConnectionResultConnected on success', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.connectResult = WalletConnectionFixtures.connectedResult();

      final result = await deps.flow.finalizeAmbiguous(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
        contractAddress: WalletConnectionFixtures.defaultContractId,
      );

      expect(result, isA<ConnectionResultConnected>());
      expect(deps.state.isConnected, isTrue);
    });

    test('returns null when connect returns null', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.connectResult = null;

      final result = await deps.flow.finalizeAmbiguous(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
        contractAddress: WalletConnectionFixtures.defaultContractId,
      );

      expect(result, isNull);
    });

    test('WebAuthnCancelled rethrows without error log', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      final cancel = makeCancelledError();
      deps.walletOps.connectError = cancel;

      Object? caught;
      try {
        await deps.flow.finalizeAmbiguous(
          credentialId: WalletConnectionFixtures.defaultCredentialId,
          contractAddress: WalletConnectionFixtures.defaultContractId,
        );
      } catch (e) {
        caught = e;
      }

      expect(caught, same(cancel));
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  // Path D: retryPendingDeploy
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — retryPendingDeploy', () {
    test('ordinary success emits progress, reconciles, refreshes balances, '
        'mints DEMO, and returns DeployAndProvisionResult', () async {
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final progress = <String>[];
      final deps = WalletConnectionFixtures.makeFlow(
        demoTokenService: tokenSvc,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              if (contract == config.nativeTokenContract) {
                return BigInt.from(1000000000); // 100.0 XLM
              }
              return BigInt.from(100000000000); // 10000.0 DEMO
            },
      );
      deps.walletOps.deployResult =
          WalletConnectionFixtures.deployPendingResult();

      final result = await deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
        onProgress: progress.add,
      );

      expect(result.success, isTrue);
      expect(result.deploymentConfirmed, isTrue);
      expect(result.error, isNull);
      expect(result.xlmBalance, '100');
      expect(result.demoTokenBalance, '10000');
      expect(progress, ['Deploying contract...', 'Deploying demo token...']);
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletConnectionFixtures.defaultContractId);
      expect(
        deps.state.credentialId,
        WalletConnectionFixtures.defaultCredentialId,
      );
    });

    test(
      'failed fundResult returns confirmed-failure DeployAndProvisionResult '
      'with 0.0 XLM, null DEMO, a single log, and no refresh or mint',
      () async {
        final tokenSvc = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();
        var fetchCalls = 0;
        final deps = WalletConnectionFixtures.makeFlow(
          demoTokenService: tokenSvc,
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                fetchCalls++;
                return BigInt.from(100000000);
              },
        );
        deps.walletOps.deployResult =
            WalletConnectionFixtures.deployPendingResult(
              fundResult: OZFundWalletResult(
                success: false,
                error: SmartAccountTransactionException.submissionFailed(
                  'Friendbot unreachable',
                ),
              ),
            );

        final result = await deps.flow.retryPendingDeploy(
          credentialId: WalletConnectionFixtures.defaultCredentialId,
        );

        expect(result.success, isFalse);
        expect(result.deploymentConfirmed, isTrue);
        expect(result.xlmBalance, '0.0');
        expect(result.demoTokenBalance, isNull);
        expect(
          result.error,
          'Deployment confirmed. A later step failed: '
          'Transaction submission failed: Friendbot unreachable',
        );
        expect(deps.state.isConnected, isTrue);
        expect(
          deps.state.contractId,
          WalletConnectionFixtures.defaultContractId,
        );
        expect(fetchCalls, 0);
        expect(tokenSvc.callCount, 0);
        expect(
          deps.logEntries.any((e) => e.level == LogLevel.success),
          isFalse,
        );
        final errorLogs = deps.logEntries
            .where((e) => e.level == LogLevel.error)
            .toList();
        expect(errorLogs, hasLength(1));
        expect(errorLogs.single.message, equals(result.error));
      },
    );

    test('failed fundResult without an error object reports '
        '"Wallet funding failed."', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.deployResult =
          WalletConnectionFixtures.deployPendingResult(
            fundResult: const OZFundWalletResult(success: false),
          );

      final result = await deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );

      expect(result.success, isFalse);
      expect(result.deploymentConfirmed, isTrue);
      expect(
        result.error,
        'Deployment confirmed. A later step failed: Wallet funding failed.',
      );
    });

    test('unconfirmed failure preserves unchanged older wallet and does not '
        'copy its balances into failure result', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.kitConnection.setConnected(
        WalletConnectionFixtures.altContractId,
        WalletConnectionFixtures.altCredentialId,
      );
      deps.demoState.applyConnection(
        WalletConnectionFixtures.altContractId,
        WalletConnectionFixtures.altCredentialId,
      );
      deps.demoState.updateXlmBalance('55.0');
      deps.demoState.updateDemoTokenBalance('250.0');
      deps.walletOps.deployError = MockNetworkError();

      final result = await deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );

      expect(result.success, isFalse);
      expect(result.deploymentConfirmed, isFalse);
      expect(result.xlmBalance, '0.0');
      expect(result.demoTokenBalance, isNull);
      expect(result.error, isNotNull);
      expect(result.error, isNot(contains('Deployment confirmed')));
      // Surviving older connection and balances stay intact.
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletConnectionFixtures.altContractId);
      expect(deps.state.xlmBalance, '55.0');
      expect(deps.state.demoTokenBalance, '250.0');
      final errorLogs = deps.logEntries
          .where((e) => e.level == LogLevel.error)
          .toList();
      expect(errorLogs, hasLength(1));
    });

    test('failure where kit connected a different credential is NOT classified '
        'as confirmed', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.connectBeforeDeployThrow = (
        contractId: WalletConnectionFixtures.defaultContractId,
        credentialId: WalletConnectionFixtures.altCredentialId,
      );
      deps.walletOps.deployError = MockNetworkError();

      final result = await deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );

      expect(result.success, isFalse);
      expect(result.deploymentConfirmed, isFalse);
      expect(result.xlmBalance, '0.0');
      expect(result.demoTokenBalance, isNull);
    });

    test('WebAuthnCancelled after fake confirmation reconciles first, rethrows '
        'exact instance + stack, returns no result, logs no error', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      const cancel = WebAuthnCancelled(message: 'Cancelled after confirm');
      StackTrace? originalStack;
      deps.walletOps.onDeployPending =
          ({
            required String credentialId,
            required bool autoFund,
            String? nativeTokenContract,
          }) async {
            deps.kitConnection.setConnected(
              WalletConnectionFixtures.defaultContractId,
              credentialId,
            );
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(cancel, originalStack!);
          };

      Object? caught;
      StackTrace? caughtStack;
      try {
        await deps.flow.retryPendingDeploy(
          credentialId: WalletConnectionFixtures.defaultCredentialId,
        );
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }

      expect(caught, same(cancel));
      expect(caughtStack, same(originalStack));
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletConnectionFixtures.defaultContractId);
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });

    test(
      'WebAuthnCancelled during DEMO mint propagates unchanged without error log',
      () async {
        const cancel = WebAuthnCancelled(message: 'Cancelled during mint');
        StackTrace? originalStack;
        final tokenSvc = MockDemoTokenService()
          ..onEnsureAndMint = (_) async {
            originalStack = StackTrace.current;
            Error.throwWithStackTrace(cancel, originalStack!);
          };
        final deps = WalletConnectionFixtures.makeFlow(
          demoTokenService: tokenSvc,
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async => BigInt.from(100000000),
        );
        deps.walletOps.deployResult =
            WalletConnectionFixtures.deployPendingResult();

        Object? caught;
        StackTrace? caughtStack;
        try {
          await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.defaultCredentialId,
          );
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(caught, same(cancel));
        expect(caughtStack, same(originalStack));
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
      },
    );

    test(
      'WebAuthnCancelled during initial balance refresh reconciles first and '
      'propagates exact instance and stack without error log',
      () async {
        const cancel = WebAuthnCancelled(
          message: 'Cancelled during retry balance refresh',
        );
        StackTrace? originalStack;
        final deps = WalletConnectionFixtures.makeFlow(
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                originalStack = StackTrace.current;
                Error.throwWithStackTrace(cancel, originalStack!);
              },
        );
        deps.walletOps.deployResult =
            WalletConnectionFixtures.deployPendingResult();

        Object? caught;
        StackTrace? caughtStack;
        try {
          await deps.flow.retryPendingDeploy(
            credentialId: WalletConnectionFixtures.defaultCredentialId,
          );
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(caught, same(cancel));
        expect(caughtStack, same(originalStack));
        expect(deps.state.isConnected, isTrue);
        expect(
          deps.state.contractId,
          WalletConnectionFixtures.defaultContractId,
        );
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
      },
    );

    test('WebAuthnCancelled during post-mint balance refresh propagates exact '
        'instance and stack without error log', () async {
      const cancel = WebAuthnCancelled(
        message: 'Cancelled during post-mint balance refresh',
      );
      StackTrace? originalStack;
      var fetchCalls = 0;
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final deps = WalletConnectionFixtures.makeFlow(
        demoTokenService: tokenSvc,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              fetchCalls++;
              if (fetchCalls == 1) {
                return BigInt.from(100000000);
              }
              originalStack = StackTrace.current;
              Error.throwWithStackTrace(cancel, originalStack!);
            },
      );
      deps.walletOps.deployResult =
          WalletConnectionFixtures.deployPendingResult();

      Object? caught;
      StackTrace? caughtStack;
      try {
        await deps.flow.retryPendingDeploy(
          credentialId: WalletConnectionFixtures.defaultCredentialId,
        );
      } catch (e, st) {
        caught = e;
        caughtStack = st;
      }

      expect(caught, same(cancel));
      expect(caughtStack, same(originalStack));
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletConnectionFixtures.defaultContractId);
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });

    test('shared lock serializes suspended retry (after fake connection) ahead '
        'of disconnect, then disconnect runs after retry classifies', () async {
      final retryEntered = Completer<void>();
      final retryGate = Completer<void>();
      var disconnectEntered = false;

      late final WalletConnectionFlowDeps deps;
      deps = WalletConnectionFixtures.makeFlow(
        disconnectKit: () async {
          disconnectEntered = true;
          deps.kitConnection.clear();
        },
      );
      deps.walletOps.onDeployPending =
          ({
            required String credentialId,
            required bool autoFund,
            String? nativeTokenContract,
          }) async {
            // Fake kit confirms & connects before funding fails.
            deps.kitConnection.setConnected(
              WalletConnectionFixtures.defaultContractId,
              credentialId,
            );
            retryEntered.complete();
            await retryGate.future;
            return WalletConnectionFixtures.deployPendingResult(
              fundResult: OZFundWalletResult(
                success: false,
                error: SmartAccountTransactionException.submissionFailed(
                  'Funding timeout',
                ),
              ),
            );
          };

      final retryFuture = deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );
      await retryEntered.future;

      // Start disconnect while retry holds the shared connection lock.
      final disconnectFuture = deps.mainScreenFlow!.disconnect();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});

      // Disconnect must NOT have entered its SDK call yet.
      expect(disconnectEntered, isFalse);

      // Release retry: it reconciles and classifies confirmed failure BEFORE
      // disconnect runs.
      retryGate.complete();
      final retryResult = await retryFuture;
      expect(retryResult.success, isFalse);
      expect(retryResult.deploymentConfirmed, isTrue);
      expect(
        retryResult.error,
        startsWith('Deployment confirmed. A later step failed:'),
      );

      // Now disconnect finishes and clears DemoState.
      await disconnectFuture;
      expect(disconnectEntered, isTrue);
      expect(deps.state.isConnected, isFalse);
    });

    test('retryPendingDeploy holds the shared lock through DEMO token '
        'provisioning ahead of disconnect', () async {
      final mintEntered = Completer<void>();
      final mintGate = Completer<void>();
      var disconnectEntered = false;

      final tokenSvc = MockDemoTokenService()
        ..onEnsureAndMint = (_) async {
          mintEntered.complete();
          await mintGate.future;
          return WalletCreationFixtures.tokenResult();
        };

      late final WalletConnectionFlowDeps deps;
      deps = WalletConnectionFixtures.makeFlow(
        demoTokenService: tokenSvc,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              if (contract == config.nativeTokenContract) {
                return BigInt.from(1000000000);
              }
              return BigInt.from(5000000000);
            },
        disconnectKit: () async {
          disconnectEntered = true;
          deps.kitConnection.clear();
        },
      );
      deps.walletOps.deployResult =
          WalletConnectionFixtures.deployPendingResult();

      final retryFuture = deps.flow.retryPendingDeploy(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );
      await mintEntered.future;

      final disconnectFuture = deps.mainScreenFlow!.disconnect();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(disconnectEntered, isFalse);

      mintGate.complete();
      final retryResult = await retryFuture;
      expect(retryResult.success, isTrue);
      expect(retryResult.xlmBalance, '100');
      expect(retryResult.demoTokenBalance, '500');

      await disconnectFuture;
      expect(disconnectEntered, isTrue);
      expect(deps.state.isConnected, isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  // Shared connection-flow lock ownership across public connect entries
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow: shared connection lock ownership', () {
    test('autoConnect holds the shared lock across connectWallet and balance '
        'refresh ahead of disconnect', () async {
      final connectEntered = Completer<void>();
      final connectGate = Completer<void>();
      final balanceEntered = Completer<void>();
      final balanceGate = Completer<void>();
      var disconnectEntered = false;

      late final WalletConnectionFlowDeps deps;
      deps = WalletConnectionFixtures.makeFlow(
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              balanceEntered.complete();
              await balanceGate.future;
              return BigInt.from(50000000);
            },
        disconnectKit: () async {
          disconnectEntered = true;
          deps.kitConnection.clear();
        },
      );
      deps.walletOps.onConnectWallet = (_) async {
        connectEntered.complete();
        await connectGate.future;
        final res = WalletConnectionFixtures.connectedResult();
        deps.kitConnection.setConnected(res.contractId, res.credentialId);
        return res;
      };

      final autoFuture = deps.flow.autoConnect();
      await connectEntered.future;

      final disconnectFuture = deps.mainScreenFlow!.disconnect();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(disconnectEntered, isFalse);

      connectGate.complete();
      await balanceEntered.future;
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(disconnectEntered, isFalse);

      balanceGate.complete();
      final result = await autoFuture;
      expect(result, isA<ConnectionResultConnected>());

      await disconnectFuture;
      expect(disconnectEntered, isTrue);
      expect(deps.state.isConnected, isFalse);
    });

    test('connectViaIndexer authenticates before the lock, then holds the lock '
        'across connectWallet and balance refresh', () async {
      final firstDisconnectEntered = Completer<void>();
      final firstDisconnectGate = Completer<void>();
      final authEntered = Completer<void>();
      final authGate = Completer<void>();
      final connectEntered = Completer<void>();
      final connectGate = Completer<void>();
      final balanceEntered = Completer<void>();
      final balanceGate = Completer<void>();
      var disconnectCalls = 0;
      var secondDisconnectEntered = false;

      late final WalletConnectionFlowDeps deps;
      deps = WalletConnectionFixtures.makeFlow(
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              balanceEntered.complete();
              await balanceGate.future;
              return BigInt.from(50000000);
            },
        disconnectKit: () async {
          disconnectCalls++;
          if (disconnectCalls == 1) {
            firstDisconnectEntered.complete();
            await firstDisconnectGate.future;
            deps.kitConnection.clear();
            return;
          }
          secondDisconnectEntered = true;
          deps.kitConnection.clear();
        },
      );
      deps.walletOps.onAuthenticatePasskey = () async {
        authEntered.complete();
        await authGate.future;
        return WalletConnectionFixtures.authenticateResult();
      };
      deps.walletOps.onConnectWallet = (_) async {
        connectEntered.complete();
        await connectGate.future;
        final res = WalletConnectionFixtures.connectedResult();
        deps.kitConnection.setConnected(res.contractId, res.credentialId);
        return res;
      };

      // Hold the shared lock in disconnect #1.
      final firstDisconnect = deps.mainScreenFlow!.disconnect();
      await firstDisconnectEntered.future;

      // authenticatePasskey must run before acquiring the lock.
      final indexerFuture = deps.flow.connectViaIndexer();
      await authEntered.future;
      authGate.complete();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(connectEntered.isCompleted, isFalse);

      // Releasing disconnect #1 allows connectViaIndexer to enter the lock.
      firstDisconnectGate.complete();
      await firstDisconnect;
      await connectEntered.future;

      // Disconnect #2 queues behind connectWallet and balance refresh.
      final secondDisconnect = deps.mainScreenFlow!.disconnect();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(secondDisconnectEntered, isFalse);

      connectGate.complete();
      await balanceEntered.future;
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(secondDisconnectEntered, isFalse);

      balanceGate.complete();
      final result = await indexerFuture;
      expect(result, isA<ConnectionResultConnected>());

      await secondDisconnect;
      expect(secondDisconnectEntered, isTrue);
      expect(deps.state.isConnected, isFalse);
    });

    test(
      'connectWithAddress authenticates before the lock, then holds the lock '
      'across connectWallet and balance refresh',
      () async {
        final firstDisconnectEntered = Completer<void>();
        final firstDisconnectGate = Completer<void>();
        final authEntered = Completer<void>();
        final authGate = Completer<void>();
        final connectEntered = Completer<void>();
        final connectGate = Completer<void>();
        final balanceEntered = Completer<void>();
        final balanceGate = Completer<void>();
        var disconnectCalls = 0;
        var secondDisconnectEntered = false;

        late final WalletConnectionFlowDeps deps;
        deps = WalletConnectionFixtures.makeFlow(
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                balanceEntered.complete();
                await balanceGate.future;
                return BigInt.from(50000000);
              },
          disconnectKit: () async {
            disconnectCalls++;
            if (disconnectCalls == 1) {
              firstDisconnectEntered.complete();
              await firstDisconnectGate.future;
              deps.kitConnection.clear();
              return;
            }
            secondDisconnectEntered = true;
            deps.kitConnection.clear();
          },
        );
        deps.walletOps.onAuthenticatePasskey = () async {
          authEntered.complete();
          await authGate.future;
          return WalletConnectionFixtures.authenticateResult();
        };
        deps.walletOps.onConnectWallet = (_) async {
          connectEntered.complete();
          await connectGate.future;
          final res = WalletConnectionFixtures.connectedResult();
          deps.kitConnection.setConnected(res.contractId, res.credentialId);
          return res;
        };

        // Hold the shared lock in disconnect #1.
        final firstDisconnect = deps.mainScreenFlow!.disconnect();
        await firstDisconnectEntered.future;

        // authenticatePasskey must run before acquiring the lock.
        final addressFuture = deps.flow.connectWithAddress(
          WalletConnectionFixtures.defaultContractId,
        );
        await authEntered.future;
        authGate.complete();
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(connectEntered.isCompleted, isFalse);

        // Releasing disconnect #1 allows connectWithAddress to enter the lock.
        firstDisconnectGate.complete();
        await firstDisconnect;
        await connectEntered.future;

        // Disconnect #2 queues behind connectWallet and balance refresh.
        final secondDisconnect = deps.mainScreenFlow!.disconnect();
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(secondDisconnectEntered, isFalse);

        connectGate.complete();
        await balanceEntered.future;
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(secondDisconnectEntered, isFalse);

        balanceGate.complete();
        final result = await addressFuture;
        expect(result, isA<ConnectionResultConnected>());

        await secondDisconnect;
        expect(secondDisconnectEntered, isTrue);
        expect(deps.state.isConnected, isFalse);
      },
    );

    test('finalizeAmbiguous holds the shared lock across connectWallet and '
        'balance refresh ahead of disconnect', () async {
      final connectEntered = Completer<void>();
      final connectGate = Completer<void>();
      final balanceEntered = Completer<void>();
      final balanceGate = Completer<void>();
      var disconnectEntered = false;

      late final WalletConnectionFlowDeps deps;
      deps = WalletConnectionFixtures.makeFlow(
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              balanceEntered.complete();
              await balanceGate.future;
              return BigInt.from(50000000);
            },
        disconnectKit: () async {
          disconnectEntered = true;
          deps.kitConnection.clear();
        },
      );
      deps.walletOps.onConnectWallet = (_) async {
        connectEntered.complete();
        await connectGate.future;
        final res = WalletConnectionFixtures.connectedResult();
        deps.kitConnection.setConnected(res.contractId, res.credentialId);
        return res;
      };

      final finalizeFuture = deps.flow.finalizeAmbiguous(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
        contractAddress: WalletConnectionFixtures.defaultContractId,
      );
      await connectEntered.future;

      final disconnectFuture = deps.mainScreenFlow!.disconnect();
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(disconnectEntered, isFalse);

      connectGate.complete();
      await balanceEntered.future;
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      expect(disconnectEntered, isFalse);

      balanceGate.complete();
      final result = await finalizeFuture;
      expect(result, isA<ConnectionResultConnected>());

      await disconnectFuture;
      expect(disconnectEntered, isTrue);
      expect(deps.state.isConnected, isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  // Path D: deletePendingCredential
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — deletePendingCredential', () {
    test('success returns true', () async {
      final deps = WalletConnectionFixtures.makeFlow();

      final ok = await deps.flow.deletePendingCredential(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );

      expect(ok, isTrue);
      expect(
        deps.credentialOps.lastDeletedCredentialId,
        equals(WalletConnectionFixtures.defaultCredentialId),
      );
    });

    test('failure returns false and logs error', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.credentialOps.deleteError = MockNetworkError();

      final ok = await deps.flow.deletePendingCredential(
        credentialId: WalletConnectionFixtures.defaultCredentialId,
      );

      expect(ok, isFalse);
      final hasError = deps.logEntries.any((e) => e.level == LogLevel.error);
      expect(hasError, isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  // loadPendingCredentials
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — loadPendingCredentials', () {
    test('returns list of pending credentials', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.credentialOps.pendingCredentials = [
        WalletConnectionFixtures.storedCredential(),
      ];

      final pending = await deps.flow.loadPendingCredentials();

      expect(pending.length, equals(1));
      expect(
        pending.first.credentialId,
        equals(WalletConnectionFixtures.defaultCredentialId),
      );
    });

    test('returns empty list when getPendingCredentials throws', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.credentialOps.pendingError = MockNetworkError();

      final pending = await deps.flow.loadPendingCredentials();

      expect(pending, isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  // Network error path
  // ---------------------------------------------------------------------------

  group('WalletConnectionFlow — network error handling', () {
    test('network error in autoConnect rethrows and logs', () async {
      final deps = WalletConnectionFixtures.makeFlow();
      deps.walletOps.connectError = MockNetworkError();

      await expectLater(
        deps.flow.autoConnect(),
        throwsA(isA<MockNetworkError>()),
      );

      final hasError = deps.logEntries.any((e) => e.level == LogLevel.error);
      expect(hasError, isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  // buildWalletConnectionFlow factory
  // ---------------------------------------------------------------------------

  group('buildWalletConnectionFlow', () {
    test('returns null when kit is not initialised', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final demoState = container.read(demoStateProvider.notifier);
      final activityLog = container.read(activityLogProvider.notifier);

      final flow = buildWalletConnectionFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      expect(flow, isNull);
    });
  });
}
