/// Widget tests for [MainScreen] state branches.
///
/// Verifies:
/// - Not Connected: shows "No wallet connected", Create/Connect CTAs; no
///   balance, no nav grid, no Disconnect.
/// - Connected: shows [WalletStatusCard] with balances, nav grid, and
///   Disconnect; never renders "Wallet Not Deployed" or "Deploy Now".
/// - AppBar title is "Stellar Smart Account Demo" with "Testnet" subtitle.
/// - Inbox bell badge wiring refreshes on connect, resets on disconnect, and
///   picks up late arrivals via the periodic refresh.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/screens/main_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/coordination_client_provider.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/state/main_screen_flow_provider.dart';
import 'package:smart_account_demo/state/pending_request_count_provider.dart';

import '../flows/approval_inbox_test_support.dart';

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
