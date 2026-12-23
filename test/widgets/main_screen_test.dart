/// Widget tests for [MainScreen] state branches.
///
/// Verifies:
/// - Not Connected: shows "No wallet connected", Create/Connect CTAs; no
///   balance, no nav grid, no Disconnect.
/// - Startup: one automatic session restore per flow, Create/Connect disabled
///   while it runs, its connected, null and error outcomes, the balance
///   refresh after it, and a late balance after a wallet change.
/// - Saved wallet: address, line and button in place of Create Wallet, and what
///   the button shows.
/// - Connected: shows [WalletStatusCard] with balances, nav grid, and
///   Disconnect; never renders "Wallet Not Deployed" or "Deploy Now".
/// - AppBar title is "Stellar Smart Account Demo" with "Testnet" subtitle.
/// - Inbox bell badge wiring refreshes on connect, resets on disconnect, and
///   picks up late arrivals via the periodic refresh.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/wallet_connection_flow.dart';
import 'package:smart_account_demo/screens/main_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/coordination_client_provider.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/state/main_screen_flow_provider.dart';
import 'package:smart_account_demo/state/pending_request_count_provider.dart';
import 'package:smart_account_demo/state/wallet_connection_flow_provider.dart';
import 'package:smart_account_demo/util/error_utils.dart';
import 'package:smart_account_demo/widgets/inline_error_banner.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../flows/approval_inbox_test_support.dart';
import '../flows/wallet_connection_test_support.dart';

// ---------------------------------------------------------------------------
// Test helpers
// ---------------------------------------------------------------------------

/// A [MainScreenFlow] subclass that makes all SDK operations no-ops so widget
/// tests can render [MainScreen] without a live kit or network connection.
class _NoOpMainScreenFlow extends MainScreenFlow {
  _NoOpMainScreenFlow({required super.demoState, required super.activityLog});

  @override
  Future<void> initializeKit() async {}

  @override
  Future<void> refreshBalances() async {}

  @override
  Future<void> disconnect() async {}
}

Widget _wrap(WalletConnectionState initialState) {
  final container = ProviderContainer(
    overrides: [
      demoStateProvider.overrideWith(
        () => _FixedDemoStateNotifier(initialState),
      ),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
      mainScreenFlowProvider.overrideWithValue(
        _NoOpMainScreenFlow(
          demoState: DemoStateNotifier(),
          activityLog: ActivityLogNotifier(),
        ),
      ),
      coordinationClientProvider.overrideWithValue(FakeCoordinationClient()),
    ],
  );
  addTearDown(container.dispose);

  // A minimal GoRouter so context.go calls do not throw.
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (context, state) => const MainScreen()),
      GoRoute(
        path: '/wallet-creation',
        builder: (context, state) =>
            const Scaffold(body: Text('Create Wallet Screen')),
      ),
      GoRoute(
        path: '/wallet-connection',
        builder: (context, state) =>
            const Scaffold(body: Text('Connect Wallet Screen')),
      ),
      GoRoute(
        path: '/context-rules',
        builder: (context, state) =>
            const Scaffold(body: Text('Context Rules Screen')),
      ),
      GoRoute(
        path: '/transfer',
        builder: (context, state) =>
            const Scaffold(body: Text('Transfer Screen')),
      ),
      GoRoute(
        path: '/approve',
        builder: (context, state) =>
            const Scaffold(body: Text('Approve Screen')),
      ),
      GoRoute(
        path: '/account-signers',
        builder: (context, state) =>
            const Scaffold(body: Text('Account Signers Screen')),
      ),
    ],
  );

  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      theme: ThemeData.light(useMaterial3: true),
      routerConfig: router,
    ),
  );
}

class _FixedDemoStateNotifier extends DemoStateNotifier {
  _FixedDemoStateNotifier(this._fixed);
  final WalletConnectionState _fixed;

  @override
  WalletConnectionState build() => _fixed;
}

const _disconnected = WalletConnectionState.disconnected();

/// A [MainScreenFlow] whose kit initialisation is a no-op and whose SDK
/// connect, balance fetch and disconnect are test fakes on the provider
/// state the screen observes.
class _StartupFlow extends MainScreenFlow {
  _StartupFlow({
    required super.demoState,
    required super.activityLog,
    required super.connectWallet,
    required super.fetchBalance,
    required super.disconnectKit,
    required super.readConnection,
  });

  @override
  Future<void> initializeKit() async {}
}

/// Startup harness: [MainScreen] on a real provider container whose flow
/// restores through [connect] and reads balances through [fetch]. With
/// [kitFailed] the flow has neither a kit nor a connect call, as after a
/// failed kit start.
final class _Startup {
  _Startup({
    required Future<OZConnectWalletResult?> Function() connect,
    Future<BigInt> Function(String contract, String account)? fetch,
    bool kitFailed = false,
  }) {
    container = ProviderContainer(
      overrides: [
        coordinationClientProvider.overrideWithValue(FakeCoordinationClient()),
        mainScreenFlowProvider.overrideWith(
          (ref) => _StartupFlow(
            demoState: ref.read(demoStateProvider.notifier),
            activityLog: ref.read(activityLogProvider.notifier),
            connectWallet: kitFailed
                ? null
                : (options) {
                    connectCalls.add(options);
                    return connect();
                  },
            fetchBalance:
                ({
                  required String contract,
                  required String account,
                  required String rpcUrl,
                }) =>
                    fetch?.call(contract, account) ??
                    Future.value(BigInt.from(1)),
            disconnectKit: () async => kit = (contractId: null, credentialId: null),
            readConnection: () => kit,
          ),
        ),
        walletConnectionFlowProvider.overrideWith(
          (ref) => WalletConnectionFlow(
            demoState: ref.read(demoStateProvider.notifier),
            activityLog: ref.read(activityLogProvider.notifier),
            walletOperations: walletOps,
            credentialOperations: MockCredentialOperations(),
            readConnection: () => kit,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  late final ProviderContainer container;
  final connectCalls = <OZConnectWalletOptions>[];
  final walletOps = MockWalletConnectionOperations();
  KitConnectionSnapshot kit = (contractId: null, credentialId: null);

  DemoStateNotifier get demoState => container.read(demoStateProvider.notifier);
  List<String> get log =>
      container.read(activityLogProvider).map((e) => e.message).toList();

  Widget app() => UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      routerConfig: GoRouter(
        routes: [
          GoRoute(path: '/', builder: (context, state) => const MainScreen()),
          GoRoute(
            path: '/wallet-creation',
            builder: (context, state) =>
                const Scaffold(body: Text('Create Wallet Screen')),
          ),
          GoRoute(
            path: '/wallet-connection',
            builder: (context, state) =>
                const Scaffold(body: Text('Connect Wallet Screen')),
          ),
        ],
      ),
    ),
  );
}

const _walletA = 'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABSC4';
const _walletB = 'CAAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQC526';

ButtonStyleButton _cta(WidgetTester tester, String label) =>
    tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(label),
        matching: find.bySubtype<ButtonStyleButton>(),
      ),
    );

WalletConnectionState _connected({String? xlmBalance = '10.0'}) =>
    WalletConnectionState(
      isConnected: true,
      contractId: 'CDUMMYCONTRACT000000000000000000000000000000000000000000',
      credentialId: 'cred123',
      xlmBalance: xlmBalance,
    );

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('MainScreen — AppBar', () {
    testWidgets('title is "Stellar Smart Account Demo"', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Stellar Smart Account Demo'), findsOneWidget);
    });

    testWidgets('subtitle is "Testnet"', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Testnet'), findsOneWidget);
    });
  });

  group('MainScreen — Not Connected branch', () {
    testWidgets('shows "No wallet connected" placeholder', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('No wallet connected'), findsOneWidget);
    });

    testWidgets('shows "Create Wallet" CTA button', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Create Wallet'), findsOneWidget);
    });

    testWidgets('shows "Connect Wallet" CTA button', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Connect Wallet'), findsOneWidget);
    });

    testWidgets('does not show "Disconnect" when not connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Disconnect'), findsNothing);
    });

    testWidgets('does not show "Wallet Status" when not connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Wallet Status'), findsNothing);
    });

    testWidgets('does not show nav grid when not connected', (tester) async {
      await tester.pumpWidget(_wrap(_disconnected));
      await tester.pump();
      expect(find.text('Context Rules'), findsNothing);
      expect(find.text('Transfer'), findsNothing);
      expect(find.text('Approve'), findsNothing);
      expect(find.text('Account Signers'), findsNothing);
    });
  });

  group('MainScreen: startup session restore', () {
    testWidgets('restores once without a prompt, disables Create and Connect '
        'while pending, then shows the wallet with its balance', (
      tester,
    ) async {
      final gate = Completer<void>();
      late final _Startup h;
      h = _Startup(
        connect: () async {
          await gate.future;
          h.kit = (contractId: _walletA, credentialId: 'cred-a');
          return const OZConnectWalletConnected(
            credentialId: 'cred-a',
            contractId: _walletA,
            restoredFromSession: true,
          );
        },
        fetch: (_, _) async => BigInt.from(420000000),
      );

      await tester.pumpWidget(h.app());
      await tester.pump();
      expect(h.connectCalls, hasLength(1));
      expect(h.connectCalls.single.prompt, isFalse);
      expect(_cta(tester, 'Create Wallet').onPressed, isNull);
      expect(_cta(tester, 'Connect Wallet').onPressed, isNull);
      await tester.tap(find.text('Connect Wallet'));
      await tester.pump();
      expect(find.text('Connect Wallet Screen'), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Wallet Status'), findsOneWidget);
      expect(find.text('42 XLM'), findsOneWidget);
      expect(h.log, contains('Restored from saved session'));

      // A remounted main screen shares the flow and restores no second time.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(h.connectCalls, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap on Connect Wallet in the first frame does nothing', (
      tester,
    ) async {
      final gate = Completer<void>();
      final h = _Startup(
        connect: () async {
          await gate.future;
          return null;
        },
      );

      await tester.pumpWidget(h.app());
      expect(_cta(tester, 'Connect Wallet').onPressed, isNull);
      await tester.tap(find.text('Connect Wallet'));
      await tester.pump();
      expect(find.text('Connect Wallet Screen'), findsNothing);

      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Connect Wallet Screen'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a restore that starts after the frame was built blocks the '
        'taps on its built callbacks', (tester) async {
      final h = _Startup(connect: () async => null);
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(_cta(tester, 'Connect Wallet').onPressed, isNotNull);

      h.demoState.setRestoringSession(true);
      await tester.tap(find.text('Create Wallet'));
      await tester.tap(find.text('Connect Wallet'));
      // A pushed route stays offstage in its first frame.
      await tester.pumpAndSettle();
      expect(find.text('Create Wallet Screen'), findsNothing);
      expect(find.text('Connect Wallet Screen'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failed kit start leaves Create and Connect usable', (
      tester,
    ) async {
      final h = _Startup(connect: () async => null, kitFailed: true);

      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(_cta(tester, 'Create Wallet').onPressed, isNotNull);
      await tester.tap(find.text('Connect Wallet'));
      await tester.pumpAndSettle();
      expect(find.text('Connect Wallet Screen'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('no saved session shows the disconnected view with enabled '
        'entries and no restore line', (tester) async {
      final h = _Startup(connect: () async => null);

      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();

      expect(h.connectCalls, hasLength(1));
      expect(find.text('No wallet connected'), findsOneWidget);
      expect(_cta(tester, 'Create Wallet').onPressed, isNotNull);
      expect(_cta(tester, 'Connect Wallet').onPressed, isNotNull);

      // A remount after the start settled restores no second time and
      // enables both entries again.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(h.connectCalls, hasLength(1));
      expect(_cta(tester, 'Create Wallet').onPressed, isNotNull);
      expect(_cta(tester, 'Connect Wallet').onPressed, isNotNull);
      expect(h.log, isNot(contains('Restored from saved session')));
      expect(h.log.where((m) => m.contains('restore')), isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a restore error logs one line and stays disconnected', (
      tester,
    ) async {
      final h = _Startup(
        connect: () async => throw const DemoError(
          message: 'Storage unavailable.',
          category: DemoErrorCategory.unexpected,
        ),
      );

      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();

      expect(find.text('No wallet connected'), findsOneWidget);
      expect(_cta(tester, 'Connect Wallet').onPressed, isNotNull);
      expect(h.log, ['Session restore failed: Storage unavailable.']);
      await tester.pumpWidget(const SizedBox());
    });

    const demoToken =
        'CBQHNAXSI55GX2GN6D67GK7BHVPSLJUGZQEU7WJ5LKR5PNUCGLIMAO4K';
    for (final lateBalance in ['XLM', 'DEMO']) {
      testWidgets('a $lateBalance balance that arrives after Disconnect and '
          'another wallet is not written to the new wallet', (tester) async {
        final balanceGate = Completer<void>();
        late final _Startup h;
        h = _Startup(
          connect: () async {
            h.kit = (contractId: _walletA, credentialId: 'cred-a');
            return const OZConnectWalletConnected(
              credentialId: 'cred-a',
              contractId: _walletA,
              restoredFromSession: true,
            );
          },
          fetch: (contract, account) async {
            final isLate = lateBalance == 'DEMO'
                ? contract == demoToken
                : contract != demoToken;
            if (account == _walletA && isLate) await balanceGate.future;
            return BigInt.from(420000000);
          },
        );
        h.demoState.updateDemoTokenContract(demoToken);

        await tester.pumpWidget(h.app());
        await tester.pump();
        await tester.pump();
        expect(find.text('Wallet Status'), findsOneWidget);

        await tester.tap(find.text('Disconnect'));
        await tester.pump();
        expect(find.text('No wallet connected'), findsOneWidget);
        h.kit = (contractId: _walletB, credentialId: null);
        h.demoState.applyConnection(_walletB, null);
        await tester.pump();

        balanceGate.complete();
        await tester.pumpAndSettle();
        expect(h.demoState.currentState.contractId, _walletB);
        expect(h.demoState.currentState.xlmBalance, isNull);
        expect(h.demoState.currentState.demoTokenBalance, isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('MainScreen: saved wallet', () {
    const saved = (credentialId: 'cred-saved', contractId: _walletA);
    const label = 'Connect to Your Wallet';

    Future<_Startup> pumpSaved(WidgetTester tester) async {
      final h = _Startup(connect: () async => null);
      h.demoState.savedWalletStore = InMemorySavedWalletStore(saved);
      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      return h;
    }

    testWidgets('takes the place of Create Wallet, disabled during the start', (
      tester,
    ) async {
      final writeGate = Completer<void>();
      final h = _Startup(connect: () async => null);
      final storage = OZInMemoryStorageAdapter();
      await storage.saveSession(
        OZStoredSession(
          credentialId: saved.credentialId,
          contractId: saved.contractId,
          connectedAt: 0,
          expiresAt: 0,
        ),
      );
      h.demoState
        ..storage = storage
        ..savedWalletStore = (InMemorySavedWalletStore()
          ..writeGate = writeGate);

      await tester.pumpWidget(h.app());
      await tester.pumpAndSettle();
      expect(find.text('CAAAAAAAAAAA...AAAAAAAABSC4'), findsOneWidget);
      expect(
        find.text(
          'This device has a wallet from an earlier version of the app. '
          'Connect to it.',
        ),
        findsOneWidget,
      );
      expect(find.text('Connect Wallet'), findsOneWidget);
      expect(find.text('Create Wallet'), findsNothing);
      expect(_cta(tester, label).onPressed, isNull);

      writeGate.complete();
      await tester.pumpAndSettle();
      expect(_cta(tester, label).onPressed, isNotNull);

      h.demoState.setSavedWallet(null);
      await tester.pumpAndSettle();
      expect(find.text('Create Wallet'), findsOneWidget);
      expect(find.text(label), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('connects once per tap and shows what came of it', (
      tester,
    ) async {
      final h = await pumpSaved(tester);
      late Completer<OZConnectWalletResult?> answer;
      h.walletOps.onConnectWallet = (_) => answer.future;
      Future<void> tap() async {
        answer = Completer<OZConnectWalletResult?>();
        await tester.tap(find.text(label));
        await tester.tap(find.text(label));
        await tester.pump();
      }

      await tap();
      expect(h.walletOps.connectCallCount, 1);
      answer.completeError(
        const DemoError(
          message: 'Refused.',
          category: DemoErrorCategory.onChain,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Refused.'), findsOneWidget);

      await tap();
      expect(find.text('Refused.'), findsNothing);
      answer.completeError(makeCancelledError());
      await tester.pumpAndSettle();
      expect(find.byType(InlineErrorBanner), findsNothing);

      await tap();
      answer.complete(null);
      await tester.pumpAndSettle();
      expect(find.text('No wallet found for this passkey'), findsOneWidget);
      expect(h.walletOps.connectCallCount, 3);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap after a restore has begun connects nothing', (
      tester,
    ) async {
      final h = await pumpSaved(tester);

      h.demoState.setRestoringSession(true);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();

      expect(h.walletOps.connectCallCount, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('MainScreen: Connected branch', () {
    testWidgets('shows "Wallet Status" card and balances', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      await tester.pump();
      expect(find.text('Wallet Status'), findsOneWidget);
      expect(find.text('Balance:'), findsOneWidget);
      expect(find.text('10.0 XLM'), findsOneWidget);
    });

    testWidgets('shows navigation grid with four actions', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      await tester.pump();
      expect(find.text('Context Rules'), findsOneWidget);
      expect(find.text('Transfer'), findsOneWidget);
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Account Signers'), findsOneWidget);
    });

    testWidgets('shows "Disconnect" button', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      await tester.pump();
      expect(find.text('Disconnect'), findsOneWidget);
    });

    testWidgets('does not show "No wallet connected" when connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_connected()));
      await tester.pump();
      expect(find.text('No wallet connected'), findsNothing);
    });

    testWidgets('does not show "Connect Wallet" CTA when connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_connected()));
      await tester.pump();
      expect(find.text('Connect Wallet'), findsNothing);
    });

    testWidgets(
      'never shows "Wallet Not Deployed" or "Deploy Now" on dashboard',
      (tester) async {
        await tester.pumpWidget(_wrap(_connected(xlmBalance: null)));
        await tester.pump();
        expect(find.text('Wallet Not Deployed'), findsNothing);
        expect(find.text('Deploy Now'), findsNothing);
        expect(find.textContaining('not been deployed'), findsNothing);
        expect(find.text('Balance:'), findsOneWidget);
        expect(find.text('Context Rules'), findsOneWidget);
        expect(find.text('Disconnect'), findsOneWidget);
      },
    );
  });

  group('MainScreen — inbox bell badge wiring', () {
    testWidgets('refreshes the account-scoped count on connect and resets it on '
        'disconnect', (tester) async {
      // buildRequest defaults to smartAccount == fixtureSmartAccount.
      final fake = FakeCoordinationClient(
        pending: [
          buildRequest(id: 'a'),
          buildRequest(id: 'b'),
        ],
      );
      final container = ProviderContainer(
        overrides: [
          demoStateProvider.overrideWith(DemoStateNotifier.new),
          activityLogProvider.overrideWith(ActivityLogNotifier.new),
          mainScreenFlowProvider.overrideWithValue(
            _NoOpMainScreenFlow(
              demoState: DemoStateNotifier(),
              activityLog: ActivityLogNotifier(),
            ),
          ),
          coordinationClientProvider.overrideWithValue(fake),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (context, state) => const MainScreen()),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: ThemeData.light(useMaterial3: true),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Disconnected: nothing to scope to, no badge.
      expect(container.read(pendingRequestCountProvider), 0);

      // Connect: the connectionScope listener refreshes the account-scoped count.
      container
          .read(demoStateProvider.notifier)
          .applyConnection(fixtureSmartAccount, 'cred');
      await tester.pumpAndSettle();
      expect(container.read(pendingRequestCountProvider), 2);

      // Disconnect: the listener resets the badge.
      container.read(demoStateProvider.notifier).applyConnection(null, null);
      await tester.pumpAndSettle();
      expect(container.read(pendingRequestCountProvider), 0);
    });

    testWidgets(
      'lights the badge for an escalation that arrives while the main screen '
      'is open, via the periodic refresh',
      (tester) async {
        // Starts empty: the escalation arrives only after the screen is built and
        // connected, so neither the first load nor the connect listener sees it.
        final fake = FakeCoordinationClient();
        final container = ProviderContainer(
          overrides: [
            demoStateProvider.overrideWith(DemoStateNotifier.new),
            activityLogProvider.overrideWith(ActivityLogNotifier.new),
            mainScreenFlowProvider.overrideWithValue(
              _NoOpMainScreenFlow(
                demoState: DemoStateNotifier(),
                activityLog: ActivityLogNotifier(),
              ),
            ),
            coordinationClientProvider.overrideWithValue(fake),
          ],
        );
        addTearDown(container.dispose);

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(path: '/', builder: (context, state) => const MainScreen()),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(
              theme: ThemeData.light(useMaterial3: true),
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        container
            .read(demoStateProvider.notifier)
            .applyConnection(fixtureSmartAccount, 'cred');
        await tester.pumpAndSettle();
        expect(container.read(pendingRequestCountProvider), 0);

        // The agent escalates while the user is sitting on the main screen. No
        // connect/disconnect, no inbox action, no pull-to-refresh occurs.
        fake.pending = [buildRequest(id: 'late')];
        await tester.pump();
        expect(container.read(pendingRequestCountProvider), 0);

        // The periodic refresh picks it up without any user action and lights the
        // badge. (The widget's timer is cancelled when the tree is disposed.)
        await tester.pump(const Duration(seconds: 6));
        await tester.pump();
        expect(container.read(pendingRequestCountProvider), 1);
      },
    );
  });
}
