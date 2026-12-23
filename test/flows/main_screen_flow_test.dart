/// Tests for [MainScreenFlow].
///
/// Strategy:
/// - [initializeKit] is tested via failure paths (nil provider → bootstrapError
///   set + error log entry) and idempotency guard.
/// - [refreshBalances] covers guard conditions: disconnected state exits early,
///   nil kit exits early. Live network is NOT required.
/// - [restoreSession] restores silently, logs the outcome, disables the
///   entries while it runs, runs once, and offers the saved wallet.
/// - [disconnect] verifies the connection state is cleared and a log entry is
///   added.
/// - [describeKitEvent] maps each [OZSmartAccountEvent] type to the expected
///   [LogLevel] and message pattern.
/// - Screens-never-call-SDK guard reads every file in [lib/screens/] and
///   asserts none contain SDK type or accessor patterns, anchored via an
///   absolute path so the guard cannot pass vacuously on a missing directory.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/util/error_utils.dart';
import 'package:smart_account_demo/util/format_utils.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'context_rule_test_support.dart' show MockWebAuthnProvider;
import 'wallet_connection_test_support.dart';

// ---------------------------------------------------------------------------
// Project-root locator
// ---------------------------------------------------------------------------

/// Walks up the directory tree from [Platform.script] until a directory
/// containing a `pubspec.yaml` sibling is found, then returns that directory
/// as the project root.
///
/// This is resilient to non-standard test runners, IDE workspace roots, and
/// future monorepo reorganisations. Fails the test immediately if no
/// `pubspec.yaml` ancestor can be located.
Directory _projectRoot() {
  var dir = File.fromUri(Platform.script).parent;
  while (dir.path != dir.parent.path) {
    if (File('${dir.path}${Platform.pathSeparator}pubspec.yaml').existsSync()) {
      return dir;
    }
    dir = dir.parent;
  }
  fail(
    'Could not locate pubspec.yaml walking up from ${Platform.script}. '
    'The guard test cannot anchor the screens directory.',
  );
}

// ---------------------------------------------------------------------------
// Top-level helpers (not test functions — no group/test nesting required)
// ---------------------------------------------------------------------------

/// Returns a ([ProviderContainer], [DemoStateNotifier], [ActivityLogNotifier]).
///
/// The container is disposed in [addTearDown] so each test starts clean.
(ProviderContainer, DemoStateNotifier, ActivityLogNotifier) makeTestSetup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return (
    container,
    container.read(demoStateProvider.notifier),
    container.read(activityLogProvider.notifier),
  );
}

/// Builds a minimal [OZSmartAccountKit] using [OZInMemoryStorageAdapter].
/// No network or Keychain access required.
OZSmartAccountKit buildMinimalKit() {
  return OZSmartAccountKit.create(
    config: buildDemoKitConfig(storage: OZInMemoryStorageAdapter()),
  );
}

const _sessionWallet = (
  credentialId: WalletConnectionFixtures.defaultCredentialId,
  contractId: WalletConnectionFixtures.defaultContractId,
);
const _earlierWallet = (
  credentialId: WalletConnectionFixtures.altCredentialId,
  contractId: WalletConnectionFixtures.altContractId,
);
const _wait = Duration(seconds: 5);

/// Storage that holds the session of [_sessionWallet], expiring [validFor]
/// from now, with a session read that can fail or wait.
class _SessionStorage extends OZInMemoryStorageAdapter {
  _SessionStorage([Duration validFor = const Duration(days: 1)]) {
    final now = DateTime.now().millisecondsSinceEpoch;
    saveSession(
      OZStoredSession(
        credentialId: _sessionWallet.credentialId,
        contractId: _sessionWallet.contractId,
        connectedAt: now,
        expiresAt: now + validFor.inMilliseconds,
      ),
    );
  }

  Object? readError;
  int reads = 0;
  final secondRead = Completer<void>();
  final secondReadGate = Completer<void>();

  @override
  Future<OZStoredSession?> getSession() async {
    if (readError case final Object e) throw e;
    if (++reads == 2) {
      secondRead.complete();
      await secondReadGate.future;
    }
    return super.getSession();
  }
}

/// Runs one start whose restore is [connect].
Future<(DemoStateNotifier, List<LogEntry>)> _start(
  InMemorySavedWalletStore store, {
  OZStorageAdapter? storage,
  Future<OZConnectWalletResult?> Function()? connect,
}) async {
  final (container, demoState, activityLog) = makeTestSetup();
  demoState
    ..storage = storage
    ..savedWalletStore = store;
  final kitConnection = FakeKitConnection();
  await MainScreenFlow(
    demoState: demoState,
    activityLog: activityLog,
    readConnection: kitConnection.read,
    connectWallet: (_) async {
      final result = await connect?.call();
      if (result is OZConnectWalletConnected) {
        kitConnection.setConnected(result.contractId, result.credentialId);
      }
      return result;
    },
  ).restoreSession().timeout(_wait);
  return (demoState, container.read(activityLogProvider));
}

// ---------------------------------------------------------------------------
// Test suite entry point
// ---------------------------------------------------------------------------

void main() {
  // -------------------------------------------------------------------------
  // initializeKit — failure paths
  // -------------------------------------------------------------------------

  group('MainScreenFlow.initializeKit', () {
    test('sets bootstrapError when WebAuthn provider is nil', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      // Storage present, WebAuthn provider absent.
      demoState.storage = OZInMemoryStorageAdapter();

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await flow.initializeKit();

      expect(demoState.bootstrapError, isNotNull);
      expect(
        demoState.bootstrapError,
        anyOf(contains('WebAuthn'), contains('provider')),
      );
      final logEntries = container.read(activityLogProvider);
      expect(
        logEntries.any((e) => e.level == LogLevel.error),
        isTrue,
        reason: 'Expected at least one error log entry',
      );
    });

    test('sets bootstrapError when storage is nil', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      // Neither provider nor storage injected.

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await flow.initializeKit();

      expect(demoState.bootstrapError, isNotNull);
      final logEntries = container.read(activityLogProvider);
      expect(logEntries.any((e) => e.level == LogLevel.error), isTrue);
    });

    test('is idempotent when kit is already initialised', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      demoState.storage = OZInMemoryStorageAdapter();

      // Pre-populate the kit so the guard fires immediately.
      final existingKit = buildMinimalKit();
      demoState.kit = existingKit;

      final initialCount = container.read(activityLogProvider).length;

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await flow.initializeKit();

      // No additional log entries should be added.
      expect(
        container.read(activityLogProvider).length,
        equals(initialCount),
        reason: 'No log entries should be added when kit is already present',
      );
      // The kit reference must be unchanged.
      expect(demoState.kit, same(existingKit));
    });
  });

  // -------------------------------------------------------------------------
  // restoreSession
  // -------------------------------------------------------------------------

  group('MainScreenFlow.restoreSession', () {
    const contractId =
        'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF';
    const credId = 'cred-restored';

    test('a saved session connects without a prompt, logs "Restored from '
        'saved session", and clears the restoring flag', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      var kit = (contractId: null as String?, credentialId: null as String?);
      final options = <OZConnectWalletOptions>[];
      final gate = Completer<void>();
      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: () => kit,
        connectWallet: (o) async {
          options.add(o);
          await gate.future;
          kit = (contractId: contractId, credentialId: credId);
          return const OZConnectWalletConnected(
            credentialId: credId,
            contractId: contractId,
            restoredFromSession: true,
          );
        },
      );

      final restore = flow.restoreSession();
      expect(demoState.currentState.isRestoringSession, isTrue);
      gate.complete();
      await restore;

      expect(options, hasLength(1));
      expect(options.single.prompt, isFalse);
      expect(options.single.fresh, isFalse);
      expect(options.single.credentialId, isNull);
      expect(options.single.contractId, isNull);
      expect(demoState.currentState.isRestoringSession, isFalse);
      expect(demoState.currentState.contractId, contractId);
      expect(demoState.currentState.credentialId, credId);
      expect(
        container.read(activityLogProvider).map((e) => e.message),
        ['Restored from saved session'],
      );
    });

    test('no saved session stays disconnected and logs nothing', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: () => (contractId: null, credentialId: null),
        connectWallet: (_) async => null,
      );

      await flow.restoreSession();

      expect(demoState.currentState.isConnected, isFalse);
      expect(demoState.currentState.isRestoringSession, isFalse);
      expect(container.read(activityLogProvider), isEmpty);
    });

    test('an error logs one line with the reason and stays disconnected', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: () => (contractId: null, credentialId: null),
        connectWallet: (_) async =>
            throw const DemoError(
              message: 'Storage unavailable.',
              category: DemoErrorCategory.unexpected,
            ),
      );

      await flow.restoreSession();

      expect(demoState.currentState.isConnected, isFalse);
      expect(demoState.currentState.isRestoringSession, isFalse);
      final entries = container.read(activityLogProvider);
      expect(entries, hasLength(1));
      expect(entries.single.level, LogLevel.error);
      expect(
        entries.single.message,
        'Session restore failed: Storage unavailable.',
      );
    });

    test('runs once per flow and holds the connection lock', () async {
      final (_, demoState, activityLog) = makeTestSetup();
      var calls = 0;
      final gate = Completer<void>();
      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        readConnection: () => (contractId: null, credentialId: null),
        connectWallet: (_) async {
          calls++;
          await gate.future;
          return null;
        },
      );

      final restore = flow.restoreSession();
      var lockEntered = false;
      final locked = demoState.runConnectionFlow(() async {
        lockEntered = true;
      });
      await Future<void>.microtask(() {});
      expect(lockEntered, isFalse);

      gate.complete();
      await restore;
      await locked;
      expect(lockEntered, isTrue);

      await flow.restoreSession();
      expect(calls, 1);
    });
  });

  group('MainScreenFlow.restoreSession: the saved wallet', () {
    for (final (session, days) in [('a valid', 1), ('an expired', -1)]) {
      test('copies $session session of 3.14.0 to the store', () async {
        final (_, demoState, activityLog) = makeTestSetup();
        final webauthn = MockWebAuthnProvider();
        final storage = _SessionStorage(Duration(days: days));
        final store = InMemorySavedWalletStore();
        demoState
          ..storage = storage
          ..savedWalletStore = store
          ..kit = OZSmartAccountKit.create(
            config: buildDemoKitConfig(
              storage: storage,
              webauthnProvider: webauthn,
            ),
          );

        final restore = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
        ).restoreSession();
        await storage.secondRead.future.timeout(_wait);
        expect(demoState.currentState.isRestoringSession, isTrue);
        storage.secondReadGate.complete();
        await restore.timeout(_wait);

        expect(demoState.currentState.savedWallet, _sessionWallet);
        expect(store.wallet, _sessionWallet);
        final stored = (await storage.getSession())!;
        expect((
          credentialId: stored.credentialId,
          contractId: stored.contractId,
        ), _sessionWallet);
        expect(webauthn.authenticateCallCount, 0);
      });
    }

    test(
      'without a session shows the earlier wallet, store untouched',
      () async {
        final store = InMemorySavedWalletStore(_earlierWallet);
        final (demoState, log) = await _start(
          store,
          storage: OZInMemoryStorageAdapter(),
        );

        expect(demoState.currentState.savedWallet, _earlierWallet);
        expect(store.wallet, _earlierWallet);
        expect(store.writes, 0);
        expect(log, isEmpty);
      },
    );

    const failure = DemoError(
      message: 'Unavailable.',
      category: DemoErrorCategory.unexpected,
    );

    for (final (step, store, storage, shown, line) in [
      (
        'session read',
        InMemorySavedWalletStore(_earlierWallet),
        _SessionStorage()..readError = failure,
        _earlierWallet,
        'Reading the stored session failed',
      ),
      (
        'write',
        InMemorySavedWalletStore(_earlierWallet)..writeError = failure,
        _SessionStorage(),
        _sessionWallet,
        'Saving the wallet failed',
      ),
      (
        'load',
        InMemorySavedWalletStore(_earlierWallet)..readError = failure,
        null,
        null,
        'Loading the saved wallet failed',
      ),
    ]) {
      test('a failed $step logs one line and the start ends', () async {
        final (demoState, log) = await _start(store, storage: storage);

        expect(demoState.currentState.savedWallet, shown);
        expect(demoState.currentState.isRestoringSession, isFalse);
        expect(store.wallet, _earlierWallet);
        expect(log.single.message, '$line: Unavailable.');
      });
    }

    test('a restore that throws copies nothing', () async {
      final store = InMemorySavedWalletStore(_earlierWallet);
      final (demoState, log) = await _start(
        store,
        storage: _SessionStorage(),
        connect: () async => throw failure,
      );

      expect(demoState.currentState.savedWallet, _earlierWallet);
      expect(store.writes, 0);
      expect(log.single.message, 'Session restore failed: Unavailable.');
    });

    for (final (outcome, contractId, kept) in [
      ('another wallet keeps', _sessionWallet.contractId, _earlierWallet),
      ('the saved wallet removes', _earlierWallet.contractId, null),
    ]) {
      test('a restore that connects $outcome the pair', () async {
        final store = InMemorySavedWalletStore(_earlierWallet);
        final (demoState, _) = await _start(
          store,
          storage: _SessionStorage(),
          connect: () async => WalletConnectionFixtures.connectedResult(
            contractId: contractId,
            restoredFromSession: true,
          ),
        );

        expect(demoState.currentState.contractId, contractId);
        expect(demoState.currentState.savedWallet, kept);
        expect(store.wallet, kept);
        expect(store.writes, 0);
      });
    }
  });

  // -------------------------------------------------------------------------
  // disconnect
  // -------------------------------------------------------------------------

  group('MainScreenFlow.disconnect', () {
    test(
      'clears connection state, preserves kit, logs an info entry',
      () async {
        final (container, demoState, activityLog) = makeTestSetup();

        final kit = buildMinimalKit();
        demoState.kit = kit;
        demoState.applyConnection(
          'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
          'dummyCredentialId',
        );
        demoState.updateXlmBalance('10.0');
        demoState.updateDemoTokenBalance('500.0');

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
        );

        await flow.disconnect();

        expect(
          demoState.kit,
          same(kit),
          reason:
              'Kit instance must survive disconnect so the user can '
              'immediately reconnect without paying SDK init cost again',
        );
        expect(
          demoState.currentState.isConnected,
          isFalse,
          reason: 'Should be disconnected after disconnect',
        );
        expect(
          demoState.currentState.xlmBalance,
          isNull,
          reason: 'XLM balance should be null after disconnect',
        );
        expect(
          demoState.currentState.demoTokenBalance,
          isNull,
          reason: 'DEMO balance should be null after disconnect',
        );

        final logEntries = container.read(activityLogProvider);
        expect(
          logEntries.any(
            (e) =>
                e.level == LogLevel.info &&
                e.message.toLowerCase().contains('disconnect'),
          ),
          isTrue,
          reason: 'Expected a disconnect log entry',
        );
      },
    );

    test('disconnect from disconnected state logs without error', () async {
      final (container, demoState, activityLog) = makeTestSetup();

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      await flow.disconnect();

      final logEntries = container.read(activityLogProvider);
      expect(
        logEntries.any((e) => e.level == LogLevel.error),
        isFalse,
        reason: 'Disconnect from disconnected state must not log an error',
      );
    });

    test('failed teardown preserves surviving kit connection and omits '
        'disconnected log', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      const contractId =
          'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF';
      const credId = 'cred-surviving';
      demoState.applyConnection(contractId, credId);
      demoState.updateXlmBalance('42.0');
      demoState.updateDemoTokenBalance('100.0');

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
        disconnectKit: () async => throw StateError('teardown boom'),
        readConnection: () => (contractId: contractId, credentialId: credId),
      );

      await flow.disconnect();

      expect(demoState.currentState.isConnected, isTrue);
      expect(demoState.currentState.contractId, contractId);
      expect(demoState.currentState.credentialId, credId);
      expect(demoState.currentState.xlmBalance, '42.0');
      expect(demoState.currentState.demoTokenBalance, '100.0');

      final logEntries = container.read(activityLogProvider);
      expect(logEntries.any((e) => e.level == LogLevel.error), isTrue);
      expect(
        logEntries.any((e) => e.message == 'Wallet disconnected.'),
        isFalse,
      );
    });

    test(
      'no-kit disconnect reconciles stale DemoState to disconnected',
      () async {
        final (container, demoState, activityLog) = makeTestSetup();
        demoState.applyConnection(
          'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
          'cred-stale',
        );
        demoState.updateXlmBalance('10.0');

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
        );

        await flow.disconnect();

        expect(demoState.currentState.isConnected, isFalse);
        expect(demoState.currentState.contractId, isNull);
        expect(demoState.currentState.xlmBalance, isNull);
        final logEntries = container.read(activityLogProvider);
        expect(
          logEntries.any(
            (e) =>
                e.level == LogLevel.info && e.message == 'Wallet disconnected.',
          ),
          isTrue,
        );
      },
    );

    test(
      'reconciles and rethrows WebAuthnCancelled unchanged with stack',
      () async {
        final (container, demoState, activityLog) = makeTestSetup();
        const contractId =
            'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF';
        const credId = 'cred-cancel';
        demoState.applyConnection(contractId, credId);
        demoState.updateXlmBalance('15.0');

        const cancelled = WebAuthnCancelled(
          message: 'cancelled during teardown',
        );
        StackTrace? thrownStack;

        final flow = MainScreenFlow(
          demoState: demoState,
          activityLog: activityLog,
          disconnectKit: () async {
            try {
              throw cancelled;
            } catch (_, st) {
              thrownStack = st;
              rethrow;
            }
          },
          readConnection: () => (contractId: contractId, credentialId: credId),
        );

        Object? caught;
        StackTrace? caughtStack;
        try {
          await flow.disconnect();
        } catch (e, st) {
          caught = e;
          caughtStack = st;
        }

        expect(identical(caught, cancelled), isTrue);
        expect(caughtStack.toString(), thrownStack.toString());
        expect(demoState.currentState.isConnected, isTrue);
        expect(demoState.currentState.contractId, contractId);
        expect(demoState.currentState.xlmBalance, '15.0');
        expect(container.read(activityLogProvider), isEmpty);
      },
    );
  });

  // -------------------------------------------------------------------------
  // refreshBalances — guard paths
  // -------------------------------------------------------------------------

  group('MainScreenFlow.refreshBalances', () {
    test('exits early when wallet is not connected', () async {
      final (container, demoState, activityLog) = makeTestSetup();

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      final countBefore = container.read(activityLogProvider).length;
      await flow.refreshBalances();

      expect(
        container.read(activityLogProvider).length,
        equals(countBefore),
        reason: 'refreshBalances should not log when disconnected',
      );
    });

    test('exits early when kit is nil but connected state is set', () async {
      final (container, demoState, activityLog) = makeTestSetup();
      demoState.applyConnection(
        'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        'cred',
      );
      // Kit deliberately left null.

      final flow = MainScreenFlow(
        demoState: demoState,
        activityLog: activityLog,
      );

      final countBefore = container.read(activityLogProvider).length;
      await flow.refreshBalances();

      expect(container.read(activityLogProvider).length, equals(countBefore));
    });
  });

  // -------------------------------------------------------------------------
  // BootstrapError
  // -------------------------------------------------------------------------

  group('BootstrapError', () {
    test('has an actionable toString', () {
      const err = BootstrapError('WebAuthn provider was not injected.');
      final desc = err.toString();
      expect(desc, contains('provider'));
      expect(desc, contains('not injected'));
    });
  });

  // -------------------------------------------------------------------------
  // describeKitEvent — mapping tests for each OZSmartAccountEvent subtype
  // -------------------------------------------------------------------------

  group('MainScreenFlow.describeKitEvent', () {
    test('WalletConnected → success level, contains address and cred', () {
      const event = OZSmartAccountEventWalletConnected(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        credentialId: 'abcdef1234567890abcdef1234567890',
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.success);
      expect(message.toLowerCase(), contains('connected'));
      expect(message, contains('cred:'));
    });

    test('HeadlessConnected → info level naming the address', () {
      const contractId =
          'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF';
      const event = OZSmartAccountEventHeadlessConnected(
        contractId: contractId,
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.info);
      expect(message, 'Connected headlessly to ${truncateAddress(contractId)}');
    });

    test('WalletDisconnected → info level', () {
      const event = OZSmartAccountEventWalletDisconnected(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.info);
      expect(message.toLowerCase(), contains('disconnect'));
    });

    test('CredentialCreated → success level', () {
      final credential = OZStoredCredential(
        credentialId: 'abcdef1234567890abcdef1234567890',
        publicKey: Uint8List(65),
      );
      final event = OZSmartAccountEventCredentialCreated(
        credential: credential,
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.success);
      expect(message, contains('Credential registered'));
    });

    test('CredentialDeleted → info level', () {
      const event = OZSmartAccountEventCredentialDeleted(
        credentialId: 'abcdef1234567890abcdef1234567890',
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.info);
      expect(message.toLowerCase(), contains('removed'));
    });

    test('SessionExpired → error level with reconnect hint', () {
      const event = OZSmartAccountEventSessionExpired(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        credentialId: 'abcdef1234567890abcdef1234567890',
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.error);
      expect(message.toLowerCase(), contains('expired'));
      expect(message.toLowerCase(), contains('reconnect'));
    });

    test('TransactionSigned with credentialId → info level', () {
      const event = OZSmartAccountEventTransactionSigned(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        credentialId: 'abcdef1234567890abcdef1234567890',
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.info);
      expect(message.toLowerCase(), contains('signed'));
    });

    test('TransactionSigned without credentialId → "external" in message', () {
      const event = OZSmartAccountEventTransactionSigned(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        credentialId: null,
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.info);
      expect(message, contains('external'));
    });

    test('TransactionSubmitted success → success level', () {
      const event = OZSmartAccountEventTransactionSubmitted(
        hash: 'abc123def456abc123def456abc123de',
        success: true,
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.success);
      expect(message.toLowerCase(), contains('submitted'));
    });

    test('TransactionSubmitted failure → error level', () {
      const event = OZSmartAccountEventTransactionSubmitted(
        hash: 'abc123def456abc123def456abc123de',
        success: false,
      );
      final (level, message) = MainScreenFlow.describeKitEvent(event);
      expect(level, LogLevel.error);
      expect(message.toLowerCase(), contains('failed'));
    });

    test('CredentialSyncFailed → error level', () {
      final event = OZSmartAccountEventCredentialSyncFailed(
        credentialId: 'abcdef1234567890abcdef1234567890',
        error: Exception('RPC timeout'),
      );
      final (level, message) = MainScreenFlow.describeKitEvent(
        event,
        recordCleanupCredentialIds: {'another1234567890another1234567890'},
      );
      expect(level, LogLevel.error);
      expect(message.toLowerCase(), contains('sync failed'));
    });

    test('long credential IDs are truncated with ellipsis', () {
      const longCredId = 'abcdef1234567890ABCDEF1234567890extraextralong';
      const event = OZSmartAccountEventWalletConnected(
        contractId: 'CDUMMYCONTRACTADDRESS123456789012345678901234567890ABCDEF',
        credentialId: longCredId,
      );
      final (_, message) = MainScreenFlow.describeKitEvent(event);
      // The full credential ID must not appear verbatim.
      expect(message.contains(longCredId), isFalse);
      // The truncated form with '...' must appear.
      expect(message, contains('...'));
    });
  });

  // -------------------------------------------------------------------------
  // Screens-never-call-SDK guard
  // -------------------------------------------------------------------------

  group('Architecture', () {
    test(
      'screen files contain no direct SDK calls or accessor reach-through',
      () {
        // Anchor the screens directory via [_projectRoot()], which walks up from
        // [Platform.script] (the compiled test binary) until it finds a sibling
        // pubspec.yaml. This is robust to non-standard runners, IDE workspace
        // roots, and future monorepo moves, unlike [Directory.current], which
        // only coincidentally equals the package root under `flutter test`.
        final screensDir = Directory(
          '${_projectRoot().path}${Platform.pathSeparator}lib'
          '${Platform.pathSeparator}screens',
        );

        // Fail explicitly when the path is wrong so the guard is never vacuous.
        expect(
          screensDir.existsSync(),
          isTrue,
          reason:
              'Guard test setup broken: screens directory not found at '
              '${screensDir.path}. Fix path arithmetic in this test.',
        );

        // Deny-list: type names + property-accessor reach-through.
        // Note: '.walletOperations' (no trailing dot) catches both
        // '.walletOperations.' and '.walletOperations)' so no screen can
        // dereference the manager directly regardless of how the call is closed.
        const forbiddenPatterns = <String>[
          'OZSmartAccountKit',
          'OZWalletOperations',
          'OZTransactionOperations',
          'OZContextRuleManager',
          'OZPolicyManager',
          'OZSignerManager',
          'OZCredentialManager',
          'OZMultiSignerManager',
          'OZExternalSignerManager',
          'SorobanServer',
          '.walletOperations',
          '.transactionOperations.',
          '.contextRuleManager.',
          '.policyManager.',
          '.signerManager.',
          '.credentialManager.',
          '.multiSignerManager.',
          '.externalSignerManager.',
        ];

        final violations = <String>[];
        final entities = screensDir.listSync(recursive: true);
        for (final entity in entities) {
          if (entity is! File) continue;
          if (!entity.path.endsWith('.dart')) continue;

          final contents = entity.readAsStringSync();
          for (final pattern in forbiddenPatterns) {
            if (contents.contains(pattern)) {
              violations.add(
                '${entity.path} contains forbidden pattern: "$pattern"',
              );
            }
          }
        }

        expect(
          violations,
          isEmpty,
          reason: 'Architecture violations found:\n${violations.join('\n')}',
        );
      },
    );
  });
} // end main()
