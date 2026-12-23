/// Tests for [WalletCreationFlow].
///
/// Covers username validation, auto-deploy and build-only creation (while
/// disconnected and while already connected), confirmed funding/key-format
/// failures, unchanged older-connection failures, WebAuthn cancellation
/// reconciliation and propagation (including balance refresh and DEMO mint),
/// DEMO token minting, shared connection-lock ownership, fast-fail concurrent
/// creation guard, and formatting.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/config/demo_config.dart' as config;
import 'package:smart_account_demo/flows/wallet_creation_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'wallet_creation_test_support.dart';

void main() {
  // -------------------------------------------------------------------------
  // Username validation
  // -------------------------------------------------------------------------

  group('WalletCreationFlow — username validation', () {
    test('empty username throws invalidUsername, SDK never called', () async {
      final ops = MockWalletOperations();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      await expectLater(
        flow.createWallet(username: '', autoSubmit: true),
        throwsA(isA<WalletCreationError>()),
      );
      expect(ops.callCount, equals(0));
    });

    test(
      'whitespace-only username throws invalidUsername, SDK never called',
      () async {
        final ops = MockWalletOperations();
        final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

        await expectLater(
          flow.createWallet(username: '   ', autoSubmit: true),
          throwsA(isA<WalletCreationError>()),
        );
        expect(ops.callCount, equals(0));
      },
    );

    test('whitespace-only username error is invalidUsername variant', () async {
      final ops = MockWalletOperations();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      WalletCreationError? thrown;
      try {
        await flow.createWallet(username: '   ', autoSubmit: true);
      } on WalletCreationError catch (e) {
        thrown = e;
      }
      expect(thrown, isA<WalletCreationError>());
      expect(thrown!.actionableMessage, contains('must not be empty'));
    });

    test('username is trimmed before passing to SDK', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      await flow.createWallet(username: '  Alice  ', autoSubmit: true);

      expect(ops.lastUserName, equals('Alice'));
    });

    test('username with special ASCII characters passes unchanged', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      await flow.createWallet(username: 'user_123', autoSubmit: true);

      expect(ops.lastUserName, equals('user_123'));
    });
  });

  // -------------------------------------------------------------------------
  // Happy path and build-only creation
  // -------------------------------------------------------------------------

  group('WalletCreationFlow — happy path', () {
    test('autoSubmit=true: DemoState reconciled from kit, transactionHash '
        'returned, autoFund passed to SDK', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      final result = await deps.flow.createWallet(
        username: 'TestUser',
        autoSubmit: true,
      );

      expect(result.transactionHash, equals('abc123txhash'));
      expect(result.laterStepError, isNull);
      expect(result.contractAddress, WalletCreationFixtures.defaultContractId);
      expect(result.credentialId, WalletCreationFixtures.defaultCredentialId);
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletCreationFixtures.defaultContractId);
      expect(
        deps.state.credentialId,
        WalletCreationFixtures.defaultCredentialId,
      );
      expect(ops.lastAutoSubmit, isTrue);
      expect(ops.lastAutoFund, isTrue);
      expect(ops.lastNativeTokenContract, isNotNull);
      expect(
        deps.logEntries.any(
          (e) =>
              e.level == LogLevel.success &&
              e.message.toLowerCase().contains('deployed'),
        ),
        isTrue,
      );
    });

    test('autoSubmit=false while disconnected: remains disconnected, skips '
        'balance refresh and mint, returns pending result', () async {
      var balanceFetchCount = 0;
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult(deployed: false);
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        tokenService: tokenSvc,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              balanceFetchCount++;
              return BigInt.from(100000000);
            },
      );

      final result = await deps.flow.createWallet(
        username: 'Pending User',
        autoSubmit: false,
      );

      expect(result.contractAddress, WalletCreationFixtures.defaultContractId);
      expect(result.credentialId, WalletCreationFixtures.defaultCredentialId);
      expect(result.transactionHash, isNull);
      expect(result.laterStepError, isNull);
      expect(result.xlmBalance, isNull);
      expect(result.demoTokenBalance, isNull);
      expect(deps.state.isConnected, isFalse);
      expect(deps.state.contractId, isNull);
      expect(ops.lastAutoFund, isFalse);
      expect(ops.lastNativeTokenContract, isNull);
      expect(balanceFetchCount, 0);
      expect(tokenSvc.callCount, 0);
    });

    test('autoSubmit=false while already connected: preserves existing wallet '
        'and balances, does not copy them into pending result', () async {
      var balanceFetchCount = 0;
      final ops = MockWalletOperations()
        ..kitConnection.setConnected(
          WalletCreationFixtures.altContractId,
          WalletCreationFixtures.altCredentialId,
        )
        ..result = WalletCreationFixtures.validSdkResult(deployed: false);
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        tokenService: tokenSvc,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              balanceFetchCount++;
              return BigInt.from(100000000);
            },
      );
      deps.demoState.applyConnection(
        WalletCreationFixtures.altContractId,
        WalletCreationFixtures.altCredentialId,
      );
      deps.demoState.updateXlmBalance('99.0');
      deps.demoState.updateDemoTokenBalance('5000.0');

      final result = await deps.flow.createWallet(
        username: 'Second Pending',
        autoSubmit: false,
      );

      // Existing connection and balances are untouched.
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletCreationFixtures.altContractId);
      expect(deps.state.credentialId, WalletCreationFixtures.altCredentialId);
      expect(deps.state.xlmBalance, '99.0');
      expect(deps.state.demoTokenBalance, '5000.0');
      // Pending result has no balances copied from the older wallet.
      expect(result.contractAddress, WalletCreationFixtures.defaultContractId);
      expect(result.transactionHash, isNull);
      expect(result.laterStepError, isNull);
      expect(result.xlmBalance, isNull);
      expect(result.demoTokenBalance, isNull);
      expect(balanceFetchCount, 0);
      expect(tokenSvc.callCount, 0);
    });

    test(
      'returned result alone does not fabricate connection if kit did not connect',
      () async {
        final ops = MockWalletOperations()
          ..connectOnAutoSubmit = false
          ..result = WalletCreationFixtures.validSdkResult();
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        await deps.flow.createWallet(username: 'NoConnect', autoSubmit: true);

        expect(deps.state.isConnected, isFalse);
        expect(deps.state.contractId, isNull);
      },
    );

    test('autoSubmit=false: nativeTokenContract not passed to SDK', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult(deployed: false);
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      await flow.createWallet(username: 'Bob', autoSubmit: false);

      expect(ops.lastNativeTokenContract, isNull);
    });

    test('autoSubmit=true: nativeTokenContract passed to SDK', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      await flow.createWallet(username: 'Funded', autoSubmit: true);

      expect(ops.lastNativeTokenContract, isNotNull);
      expect(ops.lastNativeTokenContract, isNotEmpty);
    });

    test('success logs at success level and contains address', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      await deps.flow.createWallet(username: 'Karl', autoSubmit: true);

      expect(deps.logEntries.any((e) => e.level == LogLevel.success), isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // DEMO token mint
  // -------------------------------------------------------------------------

  group('WalletCreationFlow — DEMO token mint', () {
    test('autoSubmit=true with service: mint is attempted', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        tokenService: tokenSvc,
      );

      await deps.flow.createWallet(username: 'Carol', autoSubmit: true);

      expect(tokenSvc.callCount, equals(1));
      expect(
        deps.state.demoTokenContractId,
        equals(WalletCreationFixtures.tokenContractId),
      );
    });

    test('autoSubmit=false with service: mint is not attempted', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult(deployed: false);
      final tokenSvc = MockDemoTokenService()
        ..result = WalletCreationFixtures.tokenResult();
      final flow = WalletCreationFixtures.makeFlow(
        walletOps: ops,
        tokenService: tokenSvc,
      );

      await flow.createWallet(username: 'Dave', autoSubmit: false);

      expect(tokenSvc.callCount, equals(0));
    });

    test('no service: flow succeeds without mint', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      final result = await flow.createWallet(
        username: 'NoMint',
        autoSubmit: true,
      );

      expect(result.contractAddress, isNotEmpty);
    });

    test(
      'mint failure is non-fatal: flow returns result and logs error',
      () async {
        final ops = MockWalletOperations()
          ..result = WalletCreationFixtures.validSdkResult();
        final tokenSvc = MockDemoTokenService()..error = MockMintError();
        final deps = WalletCreationFixtures.makeFlowWithDeps(
          walletOps: ops,
          tokenService: tokenSvc,
        );

        final result = await deps.flow.createWallet(
          username: 'MintFail',
          autoSubmit: true,
        );

        expect(result.contractAddress, isNotEmpty);
        expect(result.transactionHash, equals('abc123txhash'));
        expect(result.laterStepError, isNull);
        expect(result.demoTokenBalance, isNull);
        expect(deps.state.isConnected, isTrue);
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isTrue);
      },
    );
  });

  // -------------------------------------------------------------------------
  // Confirmed later failures
  // -------------------------------------------------------------------------

  group('WalletCreationFlow: confirmed later failures', () {
    test(
      'failed fundResult returns laterStepError with the wallet IDs, '
      '0.0 XLM, null DEMO/txHash, one error log, the balance read, and no mint',
      () async {
        final ops = MockWalletOperations()
          ..result = WalletCreationFixtures.validSdkResult(
            fundResult: OZFundWalletResult(
              success: false,
              error: SmartAccountTransactionException.submissionFailed(
                'Friendbot funding failed',
              ),
            ),
          );
        final tokenSvc = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();
        var fetchCalls = 0;
        final deps = WalletCreationFixtures.makeFlowWithDeps(
          walletOps: ops,
          tokenService: tokenSvc,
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

        final result = await deps.flow.createWallet(
          username: 'FundedFail',
          autoSubmit: true,
        );

        expect(
          result.contractAddress,
          WalletCreationFixtures.defaultContractId,
        );
        expect(result.credentialId, WalletCreationFixtures.defaultCredentialId);
        expect(result.transactionHash, isNull);
        expect(result.xlmBalance, '0.0');
        expect(result.demoTokenBalance, isNull);
        expect(
          result.laterStepError,
          'Deployment confirmed. A later step failed: '
          'Transaction submission failed: Friendbot funding failed',
        );
        expect(deps.state.isConnected, isTrue);
        expect(deps.state.contractId, WalletCreationFixtures.defaultContractId);
        expect(fetchCalls, 1);
        expect(deps.state.xlmBalance, '10');
        expect(tokenSvc.callCount, 0);
        expect(
          deps.logEntries.any((e) => e.level == LogLevel.success),
          isFalse,
        );
        final errorLogs = deps.logEntries
            .where((e) => e.level == LogLevel.error)
            .toList();
        expect(errorLogs, hasLength(1));
        expect(errorLogs.single.message, equals(result.laterStepError));
      },
    );

    test('failed balance read after a failed fundResult is logged and leaves '
        'the funding failure', () async {
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: MockWalletOperations()
          ..result = WalletCreationFixtures.validSdkResult(
            fundResult: const OZFundWalletResult(success: false),
          ),
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async => throw MockNetworkError(),
      );

      final result = await deps.flow.createWallet(
        username: 'FundedFail',
        autoSubmit: true,
      );

      expect(
        result.laterStepError,
        'Deployment confirmed. A later step failed: Wallet funding failed.',
      );
      expect(deps.state.xlmBalance, isNull);
      expect(
        deps.logEntries
            .where((e) => e.level == LogLevel.error)
            .map((e) => e.message),
        unorderedEquals([
          result.laterStepError,
          startsWith('Failed to refresh balance: '),
        ]),
      );
    });

    test(
      'failure preserving an unchanged older wallet is NOT classified as '
      'confirmed; throws creationFailed and preserves older connection',
      () async {
        final ops = MockWalletOperations()
          ..kitConnection.setConnected(
            WalletCreationFixtures.altContractId,
            WalletCreationFixtures.altCredentialId,
          )
          ..error = MockNetworkError();
        final deps = WalletCreationFixtures.makeFlowWithDeps(
          walletOps: ops,
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async => BigInt.from(100000000),
        );
        deps.demoState.applyConnection(
          WalletCreationFixtures.altContractId,
          WalletCreationFixtures.altCredentialId,
        );
        deps.demoState.updateXlmBalance('75.0');

        WalletCreationError? thrown;
        try {
          await deps.flow.createWallet(username: 'FailOld', autoSubmit: true);
        } on WalletCreationError catch (e) {
          thrown = e;
        }

        expect(thrown, isNotNull);
        expect(thrown!.isUserCanceled, isFalse);
        expect(deps.state.isConnected, isTrue);
        expect(deps.state.contractId, WalletCreationFixtures.altContractId);
        expect(deps.state.xlmBalance, '75.0');
        expect(
          deps.logEntries.any(
            (e) => e.message.contains('Deployment confirmed'),
          ),
          isFalse,
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // Error paths and cancellation
  // -------------------------------------------------------------------------

  group('WalletCreationFlow: error paths and cancellation', () {
    test(
      'user cancels passkey: userCanceled error, neutral log entry',
      () async {
        final ops = MockWalletOperations()..error = makeCancelledError();
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        WalletCreationError? thrownError;
        try {
          await deps.flow.createWallet(username: 'Frank', autoSubmit: true);
        } on WalletCreationError catch (e) {
          thrownError = e;
        }

        expect(thrownError, isA<WalletCreationError>());
        expect(thrownError!.isUserCanceled, isTrue);
        expect(
          deps.logEntries.any(
            (e) =>
                e.message.toLowerCase().contains('cancel') &&
                e.level == LogLevel.info,
          ),
          isTrue,
        );
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
      },
    );

    test('WebAuthnCancelled after fake confirmation reconciles first, maps to '
        'userCanceled, and logs no error', () async {
      final ops = MockWalletOperations()
        ..connectBeforeThrow = (
          contractId: WalletCreationFixtures.defaultContractId,
          credentialId: WalletCreationFixtures.defaultCredentialId,
        )
        ..error = makeCancelledError();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      WalletCreationError? thrownError;
      try {
        await deps.flow.createWallet(
          username: 'CancelAfterConfirm',
          autoSubmit: true,
        );
      } on WalletCreationError catch (e) {
        thrownError = e;
      }

      expect(thrownError, isNotNull);
      expect(thrownError!.isUserCanceled, isTrue);
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.contractId, WalletCreationFixtures.defaultContractId);
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });

    test('WebAuthnCancelled during balance refresh is not swallowed', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async {
              throw makeCancelledError();
            },
      );

      WalletCreationError? thrownError;
      try {
        await deps.flow.createWallet(
          username: 'CancelBalance',
          autoSubmit: true,
        );
      } on WalletCreationError catch (e) {
        thrownError = e;
      }

      expect(thrownError, isNotNull);
      expect(thrownError!.isUserCanceled, isTrue);
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });

    test('WebAuthnCancelled during DEMO mint is not swallowed', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final tokenSvc = MockDemoTokenService()..error = makeCancelledError();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        tokenService: tokenSvc,
      );

      WalletCreationError? thrownError;
      try {
        await deps.flow.createWallet(username: 'CancelMint', autoSubmit: true);
      } on WalletCreationError catch (e) {
        thrownError = e;
      }

      expect(thrownError, isNotNull);
      expect(thrownError!.isUserCanceled, isTrue);
      expect(deps.logEntries.any((e) => e.level == LogLevel.error), isFalse);
    });

    test(
      'SDK network error: creationFailed wraps error, error logged',
      () async {
        final ops = MockWalletOperations()..error = MockNetworkError();
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        WalletCreationError? thrownError;
        try {
          await deps.flow.createWallet(username: 'Grace', autoSubmit: true);
        } on WalletCreationError catch (e) {
          thrownError = e;
        }

        expect(thrownError, isA<WalletCreationError>());
        expect(thrownError!.actionableMessage, isNotEmpty);
        expect(deps.state.isConnected, isFalse);
        expect(deps.logEntries.any((e) => e.level == LogLevel.error), isTrue);
      },
    );

    test('concurrent createWallet call throws creationFailed with '
        '"already in progress" immediately outside the lock', () async {
      final completer = Completer<OZCreateWalletResult>();
      final ops = MockSlowWalletOperations(completer: completer);
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      WalletCreationError? secondCallError;

      final firstFuture = flow.createWallet(
        username: 'Alice',
        autoSubmit: true,
      );
      await Future<void>.microtask(() {});

      try {
        await flow.createWallet(username: 'Bob', autoSubmit: true);
      } on WalletCreationError catch (e) {
        secondCallError = e;
      }

      expect(secondCallError, isA<WalletCreationError>());
      expect(
        secondCallError!.actionableMessage,
        contains('already in progress'),
      );

      completer.complete(WalletCreationFixtures.validSdkResult());
      await firstFuture;
    });

    test(
      'createWallet holds the shared connection lock across SDK creation and '
      'DEMO token provisioning ahead of disconnect',
      () async {
        final createEntered = Completer<void>();
        final createGate = Completer<void>();
        final mintEntered = Completer<void>();
        final mintGate = Completer<void>();
        var disconnectEntered = false;

        final ops = MockWalletOperations();
        ops.onCreateWallet =
            ({
              required String userName,
              required bool autoSubmit,
              required bool autoFund,
              String? nativeTokenContract,
            }) async {
              createEntered.complete();
              await createGate.future;
              final res = WalletCreationFixtures.validSdkResult();
              ops.kitConnection.setConnected(res.contractId, res.credentialId);
              return res;
            };

        final tokenSvc = MockDemoTokenService()
          ..onEnsureAndMint = (_) async {
            mintEntered.complete();
            await mintGate.future;
            return WalletCreationFixtures.tokenResult();
          };

        final deps = WalletCreationFixtures.makeFlowWithDeps(
          walletOps: ops,
          tokenService: tokenSvc,
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                if (contract == config.nativeTokenContract) {
                  return BigInt.from(1000000000); // 100 XLM
                }
                return BigInt.from(5000000000); // 500 DEMO
              },
          disconnectKit: () async {
            disconnectEntered = true;
            ops.kitConnection.clear();
          },
        );

        final createFuture = deps.flow.createWallet(
          username: 'LockOwner',
          autoSubmit: true,
        );
        await createEntered.future;

        // Disconnect queues behind createWallet while the SDK call runs.
        final disconnectFuture = deps.mainScreenFlow!.disconnect();
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(disconnectEntered, isFalse);

        // Complete creation: lock must remain held through DEMO provisioning.
        createGate.complete();
        await mintEntered.future;
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(disconnectEntered, isFalse);
        expect(deps.state.isConnected, isTrue);

        // Complete provisioning: createWallet finishes with provisioned
        // balances before disconnect runs and clears DemoState.
        mintGate.complete();
        final result = await createFuture;
        expect(
          result.contractAddress,
          WalletCreationFixtures.defaultContractId,
        );
        expect(result.xlmBalance, '100');
        expect(result.demoTokenBalance, '500');

        await disconnectFuture;
        expect(disconnectEntered, isTrue);
        expect(deps.state.isConnected, isFalse);
      },
    );
  });

  // -------------------------------------------------------------------------
  // SF-4-1 regression: typed-only cancel detection
  // -------------------------------------------------------------------------

  group('WalletCreationFlow: typed-only cancel detection', () {
    test(
      'SDK error with "operation not allowed" substring maps to creationFailed '
      '(not userCanceled)',
      () async {
        final ops = MockWalletOperations()
          ..error = Exception('operation not allowed by policy');
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        WalletCreationError? thrownError;
        try {
          await deps.flow.createWallet(username: 'ZeroDay', autoSubmit: true);
        } on WalletCreationError catch (e) {
          thrownError = e;
        }

        expect(thrownError, isA<WalletCreationError>());
        expect(thrownError!.isUserCanceled, isFalse);
        expect(thrownError.actionableMessage, isNot(contains('cancel')));
      },
    );

    test(
      'SDK error with "transaction aborted" substring maps to creationFailed '
      '(not userCanceled)',
      () async {
        final ops = MockWalletOperations()
          ..error = Exception('transaction aborted by RPC node');
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        WalletCreationError? thrownError;
        try {
          await deps.flow.createWallet(username: 'RpcFail', autoSubmit: true);
        } on WalletCreationError catch (e) {
          thrownError = e;
        }

        expect(thrownError, isA<WalletCreationError>());
        expect(thrownError!.isUserCanceled, isFalse);
      },
    );

    test('only typed WebAuthnCancelled maps to userCanceled', () async {
      final ops = MockWalletOperations()..error = makeCancelledError();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      WalletCreationError? thrownError;
      try {
        await deps.flow.createWallet(username: 'CancelUser', autoSubmit: true);
      } on WalletCreationError catch (e) {
        thrownError = e;
      }

      expect(thrownError, isA<WalletCreationError>());
      expect(thrownError!.isUserCanceled, isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // WebAuthn key format verification (with and without confirmation)
  // -------------------------------------------------------------------------

  group('WalletCreationFlow — credential key format verification', () {
    test('32-byte publicKey without confirmation throws '
        'webAuthnKeyFormatInvalid and logs once', () async {
      final ops = MockWalletOperations()
        ..connectOnAutoSubmit = false
        ..result = WalletCreationFixtures.invalidKeyResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      WalletCreationError? thrownError;
      try {
        await deps.flow.createWallet(username: 'Heidi', autoSubmit: true);
      } on WalletCreationError catch (e) {
        thrownError = e;
      }

      expect(thrownError, isA<WalletCreationError>());
      expect(thrownError!.actionableMessage, contains('key format invalid'));
      expect(deps.state.isConnected, isFalse);
      final errorLogs = deps.logEntries
          .where((e) => e.level == LogLevel.error)
          .toList();
      expect(errorLogs, hasLength(1));
    });

    test('32-byte publicKey AFTER this attempt connected a new wallet returns '
        'confirmed-failure result and logs that exact message once', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.invalidKeyResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(
        walletOps: ops,
        fetchBalance:
            ({
              required String contract,
              required String account,
              required String rpcUrl,
            }) async => BigInt.from(100000000),
      );

      final result = await deps.flow.createWallet(
        username: 'HeidiConfirmed',
        autoSubmit: true,
      );

      expect(result.contractAddress, WalletCreationFixtures.defaultContractId);
      expect(result.credentialId, WalletCreationFixtures.defaultCredentialId);
      expect(result.transactionHash, isNull);
      expect(result.xlmBalance, '0.0');
      expect(result.demoTokenBalance, isNull);
      expect(
        result.laterStepError,
        startsWith(
          'Deployment confirmed. A later step failed: '
          'Passkey key format invalid:',
        ),
      );
      expect(deps.state.isConnected, isTrue);
      expect(deps.state.xlmBalance, '10');
      final errorLogs = deps.logEntries
          .where((e) => e.level == LogLevel.error)
          .toList();
      expect(errorLogs, hasLength(1));
      expect(errorLogs.single.message, equals(result.laterStepError));
    });

    test('valid 65-byte publicKey (0x04) passes verification', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

      final result = await deps.flow.createWallet(
        username: 'Ivan',
        autoSubmit: true,
      );

      expect(result.contractAddress, isNotEmpty);
      expect(deps.state.isConnected, isTrue);
    });

    test(
      '65-byte key with 0x02 prefix triggers webAuthnKeyFormatInvalid',
      () async {
        final ops = MockWalletOperations()
          ..result = WalletCreationFixtures.wrongPrefixKeyResult();
        final deps = WalletCreationFixtures.makeFlowWithDeps(walletOps: ops);

        WalletCreationError? thrownError;
        try {
          await deps.flow.createWallet(username: 'Judy', autoSubmit: false);
        } on WalletCreationError catch (e) {
          thrownError = e;
        }

        expect(thrownError, isA<WalletCreationError>());
        expect(thrownError!.actionableMessage, contains('key format invalid'));
        expect(deps.state.isConnected, isFalse);
      },
    );
  });

  // -------------------------------------------------------------------------
  // safeUserNameForLog
  // -------------------------------------------------------------------------

  group('WalletCreationFlow.safeUserNameForLog', () {
    test('names under 32 chars pass through (ASCII)', () {
      expect(WalletCreationFlow.safeUserNameForLog('Alice'), equals('Alice'));
    });

    test('names longer than 32 chars are truncated before processing', () {
      final longName = 'BcDeFgHiJk' * 4;
      final result = WalletCreationFlow.safeUserNameForLog(longName);
      expect(result.length, lessThanOrEqualTo(32));
    });

    test('non-ASCII characters are stripped', () {
      const withNonAscii = 'useréname';
      final result = WalletCreationFlow.safeUserNameForLog(withNonAscii);
      expect(result, equals('username'));
    });

    test('newlines are stripped', () {
      const withNewline = 'user\nname';
      final result = WalletCreationFlow.safeUserNameForLog(withNewline);
      expect(result.contains('\n'), isFalse);
    });
  });

  // -------------------------------------------------------------------------
  // WalletCreationError.actionableMessage formatting
  // -------------------------------------------------------------------------

  group('WalletCreationError.actionableMessage', () {
    test('invalidUsername includes the reason', () {
      const err = WalletCreationError.invalidUsername('must not be empty');
      expect(err.actionableMessage, contains('must not be empty'));
    });

    test('userCanceled returns a friendly message', () {
      const err = WalletCreationError.userCanceled();
      expect(err.actionableMessage.toLowerCase(), contains('cancel'));
    });

    test('webAuthnKeyFormatInvalid includes the reason', () {
      const err = WalletCreationError.webAuthnKeyFormatInvalid('bad size');
      expect(err.actionableMessage, contains('bad size'));
    });

    test('creationFailed includes the reason', () {
      const err = WalletCreationError.creationFailed('network timeout');
      expect(err.actionableMessage, contains('network timeout'));
    });
  });

  // -------------------------------------------------------------------------
  // WalletCreationResult structure
  // -------------------------------------------------------------------------

  group('WalletCreationResult', () {
    test('fields reflect the SDK result', () async {
      final ops = MockWalletOperations()
        ..result = WalletCreationFixtures.validSdkResult();
      final flow = WalletCreationFixtures.makeFlow(walletOps: ops);

      final result = await flow.createWallet(
        username: 'Test',
        autoSubmit: true,
      );

      expect(
        result.contractAddress,
        equals(WalletCreationFixtures.defaultContractId),
      );
      expect(
        result.credentialId,
        equals(WalletCreationFixtures.defaultCredentialId),
      );
      expect(result.transactionHash, equals('abc123txhash'));
      expect(result.laterStepError, isNull);
      expect(result.xlmBalance, isNull);
      expect(result.demoTokenBalance, isNull);
    });
  });
}
