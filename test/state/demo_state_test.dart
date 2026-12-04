/// Unit tests for [DemoStateNotifier], [WalletConnectionState], kit-connection
/// reconciliation, and the per-container async connection-flow lock.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const String _contractA =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABSC4';
const String _contractB =
    'CAAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQC526';
const String _demoToken =
    'CDEMOTOKEN12345678901234567890123456789012345678901234567';

(ProviderContainer, DemoStateNotifier) _makeContainer() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return (container, container.read(demoStateProvider.notifier));
}

OZSmartAccountKit _makeKit() {
  final kit = OZSmartAccountKit.create(
    config: buildDemoKitConfig(storage: OZInMemoryStorageAdapter()),
  );
  addTearDown(() async => kit.close());
  return kit;
}

void main() {
  group('DemoStateNotifier.applyConnection', () {
    test('starts disconnected with generation 0', () {
      final (_, notifier) = _makeContainer();
      expect(notifier.currentState.isConnected, isFalse);
      expect(notifier.currentState.contractId, isNull);
      expect(notifier.currentState.credentialId, isNull);
      expect(notifier.currentState.connectionGeneration, 0);
    });

    test('connects with contract and credential and increments generation', () {
      final (_, notifier) = _makeContainer();
      notifier.applyConnection(_contractA, 'cred-a');

      final state = notifier.currentState;
      expect(state.isConnected, isTrue);
      expect(state.contractId, _contractA);
      expect(state.credentialId, 'cred-a');
      expect(state.connectionGeneration, 1);
    });

    test('allows a nullable credential for headless connections', () {
      final (_, notifier) = _makeContainer();
      notifier.applyConnection(_contractA, null);

      final state = notifier.currentState;
      expect(state.isConnected, isTrue);
      expect(state.contractId, _contractA);
      expect(state.credentialId, isNull);
    });

    test('preserves balances, demoTokenContractId, and generation on same '
        'contract', () {
      final (_, notifier) = _makeContainer();
      notifier.updateDemoTokenContract(_demoToken);
      notifier.applyConnection(_contractA, 'cred-a1');
      notifier.updateXlmBalance('42.5');
      notifier.updateDemoTokenBalance('1000.0');
      final genBefore = notifier.currentState.connectionGeneration;

      notifier.applyConnection(_contractA, 'cred-a2');

      final state = notifier.currentState;
      expect(state.isConnected, isTrue);
      expect(state.contractId, _contractA);
      expect(state.credentialId, 'cred-a2');
      expect(state.xlmBalance, '42.5');
      expect(state.demoTokenBalance, '1000.0');
      expect(state.demoTokenContractId, _demoToken);
      expect(state.connectionGeneration, genBefore);
    });

    test(
      'clears wallet balances, preserves demoTokenContractId, and increments '
      'generation when switching contracts',
      () {
        final (_, notifier) = _makeContainer();
        notifier.updateDemoTokenContract(_demoToken);
        notifier.applyConnection(_contractA, 'cred-a');
        notifier.updateXlmBalance('42.5');
        notifier.updateDemoTokenBalance('1000.0');
        final genBefore = notifier.currentState.connectionGeneration;

        notifier.applyConnection(_contractB, 'cred-b');

        final state = notifier.currentState;
        expect(state.isConnected, isTrue);
        expect(state.contractId, _contractB);
        expect(state.credentialId, 'cred-b');
        expect(state.xlmBalance, isNull);
        expect(state.demoTokenBalance, isNull);
        expect(state.demoTokenContractId, _demoToken);
        expect(state.connectionGeneration, genBefore + 1);
      },
    );

    test('null contract clears both IDs and balances while preserving '
        'demoTokenContractId', () {
      final (_, notifier) = _makeContainer();
      notifier.updateDemoTokenContract(_demoToken);
      notifier.applyConnection(_contractA, 'cred-a');
      notifier.updateXlmBalance('10.0');
      notifier.updateDemoTokenBalance('500.0');
      final genBefore = notifier.currentState.connectionGeneration;

      // Even if a non-null credential is supplied with a null contract, both
      // IDs must be cleared.
      notifier.applyConnection(null, 'stale-cred');

      final state = notifier.currentState;
      expect(state.isConnected, isFalse);
      expect(state.contractId, isNull);
      expect(state.credentialId, isNull);
      expect(state.xlmBalance, isNull);
      expect(state.demoTokenBalance, isNull);
      expect(state.demoTokenContractId, _demoToken);
      expect(state.connectionGeneration, genBefore + 1);
    });

    test('nullable setters explicitly clear balances and token contract', () {
      final (_, notifier) = _makeContainer();
      notifier.updateDemoTokenContract(_demoToken);
      notifier.applyConnection(_contractA, 'cred-a');
      notifier.updateXlmBalance('10.0');
      notifier.updateDemoTokenBalance('25.0');

      notifier.updateXlmBalance(null);
      notifier.updateDemoTokenBalance(null);
      notifier.updateDemoTokenContract(null);

      final state = notifier.currentState;
      expect(state.xlmBalance, isNull);
      expect(state.demoTokenBalance, isNull);
      expect(state.demoTokenContractId, isNull);
    });
  });

  group('DemoStateNotifier.readKitConnection and syncConnection', () {
    test(
      'no-kit sync returns two nulls and disconnects while preserving token',
      () {
        final (_, notifier) = _makeContainer();
        notifier.updateDemoTokenContract(_demoToken);
        notifier.applyConnection(_contractA, 'cred-a');
        notifier.updateXlmBalance('5.0');

        expect(notifier.readKitConnection(), (
          contractId: null,
          credentialId: null,
        ));

        notifier.syncConnection();

        expect(notifier.currentState.isConnected, isFalse);
        expect(notifier.currentState.contractId, isNull);
        expect(notifier.currentState.credentialId, isNull);
        expect(notifier.currentState.xlmBalance, isNull);
        expect(notifier.currentState.demoTokenContractId, _demoToken);
      },
    );

    test(
      'reads and syncs passkey and headless kit connections accurately',
      () async {
        final (_, notifier) = _makeContainer();
        final kit = _makeKit();
        notifier.kit = kit;

        // Initially disconnected kit.
        expect(notifier.readKitConnection(), (
          contractId: null,
          credentialId: null,
        ));

        // Passkey connection on kit.
        await kit.setConnectedState(
          credentialId: 'cred-1',
          contractId: _contractA,
        );
        expect(notifier.readKitConnection(), (
          contractId: _contractA,
          credentialId: 'cred-1',
        ));
        notifier.syncConnection();
        expect(notifier.currentState.isConnected, isTrue);
        expect(notifier.currentState.contractId, _contractA);
        expect(notifier.currentState.credentialId, 'cred-1');

        // Headless connection on kit.
        await kit.setHeadlessConnectedState(contractId: _contractB);
        expect(notifier.readKitConnection(), (
          contractId: _contractB,
          credentialId: null,
        ));
        notifier.syncConnection();
        expect(notifier.currentState.isConnected, isTrue);
        expect(notifier.currentState.contractId, _contractB);
        expect(notifier.currentState.credentialId, isNull);

        // Disconnected kit clears state.
        await kit.disconnect();
        notifier.syncConnection();
        expect(notifier.currentState.isConnected, isFalse);
        expect(notifier.currentState.contractId, isNull);
        expect(notifier.currentState.credentialId, isNull);
      },
    );
  });

  group('DemoStateNotifier.runConnectionFlow', () {
    test(
      'serializes concurrent flows within the same container and releases on error',
      () async {
        final (_, notifier) = _makeContainer();
        final firstGate = Completer<void>();
        final firstEntered = Completer<void>();
        var secondEntered = false;

        final first = notifier.runConnectionFlow(() async {
          firstEntered.complete();
          await firstGate.future;
          throw StateError('boom');
        });

        await firstEntered.future;

        final second = notifier.runConnectionFlow(() async {
          secondEntered = true;
          return 42;
        });

        // Flush microtasks: second must still be blocked behind first.
        await Future<void>.microtask(() {});
        await Future<void>.microtask(() {});
        expect(secondEntered, isFalse);

        firstGate.complete();
        await expectLater(first, throwsA(isA<StateError>()));
        expect(await second, 42);
        expect(secondEntered, isTrue);
      },
    );

    test('independent provider containers do not block each other', () async {
      final (_, notifierA) = _makeContainer();
      final (_, notifierB) = _makeContainer();

      final gateA = Completer<void>();
      final enteredA = Completer<void>();
      final futureA = notifierA.runConnectionFlow(() async {
        enteredA.complete();
        await gateA.future;
      });

      await enteredA.future;

      // Container B runs immediately while Container A is still holding its lock.
      final resultB = await notifierB.runConnectionFlow(() async => 'ok');
      expect(resultB, 'ok');

      gateA.complete();
      await futureA;
    });
  });
}
