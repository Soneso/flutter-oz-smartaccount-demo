/// Widget tests for [WalletConnectionScreen].
///
/// Strategy:
/// - Sections A to C always visible with updated descriptions; Section D
///   conditional on pending list.
/// - Auto Connect: success → pop, ambiguous → ContractPickerSheet continuation
///   → pop, no-result → inline error, cancellation → silent.
/// - Connect via Indexer: no-result → inline error, cancellation → silent.
/// - Connect with Address: valid address → proceeds to flow.
/// - Section D (Pending Deployments):
///   - Per-row progress ("Deploying..." → "Deploying contract..." →
///     "Deploying demo token...") retained through provisioning even after kit
///     reconciliation marks that credential as connected.
///   - Cross-row and cross-section blocking while deploying or while delete
///     confirmation dialog is open; Delete never shows deployment progress.
///   - Connected-row Retry Deploy suppression, including live wallet-to-wallet
///     transitions where isConnected stays true.
///   - Confirmed retry failure stays on screen with verbatim confirmed-
///     deployment failure message and suppresses Retry Deploy once idle;
///     unconfirmed failure and cancellation clean up busy/progress state cleanly.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/wallet_connection_flow.dart';
import 'package:smart_account_demo/navigation/routes.dart';
import 'package:smart_account_demo/screens/wallet_connection_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/token/demo_token_service.dart';
import 'package:smart_account_demo/widgets/contract_picker_sheet.dart';
import 'package:smart_account_demo/widgets/pending_credential_card.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../flows/wallet_connection_test_support.dart';
import '../flows/wallet_creation_test_support.dart'
    show MockDemoTokenService, WalletCreationFixtures;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const String _mainMarker = 'main-marker';

GoRouter _buildTestRouter(WalletConnectionFlow flow) {
  return GoRouter(
    initialLocation: AppRoutes.walletConnection,
    routes: [
      GoRoute(
        path: AppRoutes.main,
        builder: (context, state) => const Scaffold(body: Text(_mainMarker)),
      ),
      GoRoute(
        path: AppRoutes.walletConnection,
        builder: (context, state) => WalletConnectionScreen(flow: flow),
      ),
    ],
  );
}

({
  ProviderContainer container,
  DemoStateNotifier demoState,
  MockWalletConnectionOperations walletOps,
  MockCredentialOperations credentialOps,
  WalletConnectionFlow flow,
  Widget widget,
})
_buildHarness({
  MockWalletConnectionOperations? walletOps,
  MockCredentialOperations? credentialOps,
  DemoTokenServiceType? demoTokenService,
  BalanceFetcher? fetchBalance,
  bool withRouter = false,
}) {
  final ops = walletOps ?? MockWalletConnectionOperations();
  final creds = credentialOps ?? MockCredentialOperations();

  final container = ProviderContainer(
    overrides: [
      demoStateProvider.overrideWith(DemoStateNotifier.new),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
    ],
  );
  addTearDown(container.dispose);

  final demoState = container.read(demoStateProvider.notifier);
  final activityLog = container.read(activityLogProvider.notifier);

  final mainFlow = MainScreenFlow(
    demoState: demoState,
    activityLog: activityLog,
    demoTokenService: demoTokenService,
    fetchBalance:
        fetchBalance ??
        ({
          required String contract,
          required String account,
          required String rpcUrl,
        }) async => BigInt.from(100000000),
    readConnection: ops.kitConnection.read,
  );

  final flow = WalletConnectionFlow(
    demoState: demoState,
    activityLog: activityLog,
    walletOperations: ops,
    credentialOperations: creds,
    mainScreenFlow: mainFlow,
    readConnection: ops.kitConnection.read,
  );

  // Share the container with UncontrolledProviderScope so the screen observes
  // the same DemoStateNotifier that the injected flow reconciles.
  final app = withRouter
      ? MaterialApp.router(routerConfig: _buildTestRouter(flow))
      : MaterialApp(home: WalletConnectionScreen(flow: flow));

  final widget = UncontrolledProviderScope(container: container, child: app);

  return (
    container: container,
    demoState: demoState,
    walletOps: ops,
    credentialOps: creds,
    flow: flow,
    widget: widget,
  );
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('WalletConnectionScreen — layout', () {
    testWidgets('AppBar title is "Connect Wallet"', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.text('Connect Wallet'), findsOneWidget);
    });

    testWidgets('shows Section A title "Auto Connect"', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.text('Auto Connect'), findsAtLeastNWidgets(1));
    });

    testWidgets('shows Section B title "Connect via Indexer"', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.text('Connect via Indexer'), findsAtLeastNWidgets(1));
    });

    testWidgets('shows Section C title "Connect with Address"', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.text('Connect with Address'), findsOneWidget);
    });

    testWidgets('Section D hidden when pending list is empty', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      await tester.pumpAndSettle();
      expect(find.textContaining('Pending Deployments'), findsNothing);
    });

    testWidgets(
      'Section A description notes restore verifies deployment and code',
      (tester) async {
        final h = _buildHarness();
        await tester.pumpWidget(h.widget);
        expect(
          find.textContaining('Restores the last connected session'),
          findsOneWidget,
        );
        expect(
          find.textContaining('verifies deployment and accepted code'),
          findsAtLeastNWidgets(1),
        );
      },
    );

    testWidgets('Section B description notes indexer lookup and verification', (
      tester,
    ) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.textContaining('indexer service to look up'), findsOneWidget);
    });

    testWidgets(
      'Section C description notes recovery signer and verification',
      (tester) async {
        final h = _buildHarness();
        await tester.pumpWidget(h.widget);
        expect(
          find.textContaining('reconnect with a recovery signer'),
          findsOneWidget,
        );
      },
    );

    testWidgets('Section C shows "Contract Address" input', (tester) async {
      final h = _buildHarness();
      await tester.pumpWidget(h.widget);
      expect(find.text('Contract Address'), findsOneWidget);
    });
  });

  group('WalletConnectionScreen — Section A (Auto Connect)', () {
    testWidgets('auto connect success navigates back to main', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final walletOps = MockWalletConnectionOperations()
        ..connectResult = WalletConnectionFixtures.connectedResult();
      final h = _buildHarness(walletOps: walletOps, withRouter: true);

      await tester.pumpWidget(h.widget);
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Auto Connect'));
      await tester.pumpAndSettle();

      expect(find.text(_mainMarker), findsOneWidget);
    });

    testWidgets(
      'ambiguous auto connect opens contract picker and finalizes under '
      'owning section without tripping busy guard',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        var callIndex = 0;
        late MockWalletConnectionOperations walletOps;
        walletOps = MockWalletConnectionOperations()
          ..onConnectWallet = (options) async {
            callIndex++;
            if (callIndex == 1) {
              return WalletConnectionFixtures.ambiguousResult(
                candidates: const [
                  WalletConnectionFixtures.defaultContractId,
                  WalletConnectionFixtures.altContractId,
                ],
              );
            }
            expect(options.contractId, WalletConnectionFixtures.altContractId);
            expect(
              options.credentialId,
              WalletConnectionFixtures.defaultCredentialId,
            );
            walletOps.kitConnection.setConnected(
              WalletConnectionFixtures.altContractId,
              WalletConnectionFixtures.defaultCredentialId,
            );
            return WalletConnectionFixtures.connectedResult(
              contractId: WalletConnectionFixtures.altContractId,
            );
          };

        final h = _buildHarness(walletOps: walletOps, withRouter: true);

        await tester.pumpWidget(h.widget);
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(FilledButton, 'Auto Connect'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Picker sheet is open with both candidate addresses.
        expect(find.text('Select Wallet'), findsOneWidget);
        await tester.tap(find.byType(RadioListTile<String>).at(1));
        await tester.pump();
        await tester.tap(
          find.descendant(
            of: find.byType(ContractPickerSheet),
            matching: find.widgetWithText(FilledButton, 'Connect'),
          ),
        );
        await tester.pumpAndSettle();

        expect(callIndex, 2);
        expect(find.text(_mainMarker), findsOneWidget);
        expect(
          h.demoState.currentState.contractId,
          WalletConnectionFixtures.altContractId,
        );
      },
    );

    testWidgets('auto connect no-result shows inline error', (tester) async {
      final walletOps = MockWalletConnectionOperations()..connectResult = null;
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.tap(find.widgetWithText(FilledButton, 'Auto Connect'));
      await tester.pumpAndSettle();

      expect(find.text('No wallet found for this passkey'), findsOneWidget);
    });

    testWidgets('cancellation does not show error', (tester) async {
      final walletOps = MockWalletConnectionOperations()
        ..connectError = makeCancelledError();
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.tap(find.widgetWithText(FilledButton, 'Auto Connect'));
      await tester.pumpAndSettle();

      expect(find.text('No wallet found for this passkey'), findsNothing);
    });
  });

  group('WalletConnectionScreen — Section B (Connect via Indexer)', () {
    testWidgets('no indexer result shows inline error', (tester) async {
      final walletOps = MockWalletConnectionOperations()
        ..authenticateResult = WalletConnectionFixtures.authenticateResult()
        ..connectResult = null;
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Connect via Indexer'),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('No contract found for this credential'),
        findsOneWidget,
      );
    });

    testWidgets('cancellation does not show error', (tester) async {
      final walletOps = MockWalletConnectionOperations()
        ..authenticateError = makeCancelledError();
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Connect via Indexer'),
      );
      await tester.pumpAndSettle();

      expect(find.text('No contract found for this credential'), findsNothing);
    });

    testWidgets(
      'refusal while the indexer lags behind the wallet says a later '
      'attempt can succeed',
      (tester) async {
        final refusal = SmartAccountWalletException.provenanceUnverified(
          contractId: WalletConnectionFixtures.defaultContractId,
          reason: SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
          details: 'The indexer does not hold its complete creation.',
        );
        final walletOps = MockWalletConnectionOperations()
          ..authenticateResult = WalletConnectionFixtures.authenticateResult()
          ..connectError = refusal;
        final h = _buildHarness(walletOps: walletOps);

        await tester.pumpWidget(h.widget);
        await tester.tap(
          find.widgetWithText(FilledButton, 'Connect via Indexer'),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            '${refusal.message} A later attempt can succeed. '
            'Try connecting again later.',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('WalletConnectionScreen — Section C (Connect with Address)', () {
    testWidgets('Connect button disabled when address field is empty', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final h = _buildHarness();
      await tester.pumpWidget(h.widget);

      final connectButton = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Connect'),
      );
      expect(connectButton.onPressed, isNull);
    });

    testWidgets(
      'Connect button disabled when address field has invalid value',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final h = _buildHarness();
        await tester.pumpWidget(h.widget);

        await tester.enterText(find.byType(TextField), 'NOT_A_VALID_ADDRESS');
        await tester.pump();

        final connectButton = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Connect'),
        );
        expect(connectButton.onPressed, isNull);
      },
    );

    testWidgets('connect with valid address that returns null shows error', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final walletOps = MockWalletConnectionOperations()
        ..authenticateResult = WalletConnectionFixtures.authenticateResult()
        ..connectResult = null;
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.enterText(
        find.byType(TextField),
        WalletConnectionFixtures.defaultContractId,
      );
      await tester.pump();

      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();

      expect(
        find.text('Could not connect to the provided contract address'),
        findsOneWidget,
      );
    });

    testWidgets('cancellation does not show error', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final walletOps = MockWalletConnectionOperations()
        ..authenticateError = makeCancelledError();
      final h = _buildHarness(walletOps: walletOps);

      await tester.pumpWidget(h.widget);
      await tester.enterText(
        find.byType(TextField),
        WalletConnectionFixtures.defaultContractId,
      );
      await tester.pump();

      await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
      await tester.pumpAndSettle();

      expect(
        find.text('Could not connect to the provided contract address'),
        findsNothing,
      );
    });
  });

  group('WalletConnectionScreen: Section D (Pending Deployments)', () {
    testWidgets('shows Section D when pending list is non-empty', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final credentialOps = MockCredentialOperations()
        ..pendingCredentials = [WalletConnectionFixtures.storedCredential()];
      final h = _buildHarness(credentialOps: credentialOps);

      await tester.pumpWidget(h.widget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('Pending Deployments'), findsOneWidget);
    });

    testWidgets('occupied credential shows "Address taken" without Retry '
        'Deploy; a pending one keeps Retry Deploy', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final credentialOps = MockCredentialOperations()
        ..pendingCredentials = [
          WalletConnectionFixtures.storedCredential(
            nickname: 'Row 1',
            deploymentStatus: OZCredentialDeploymentStatus.occupied,
          ),
          WalletConnectionFixtures.storedCredential(
            credentialId: WalletConnectionFixtures.altCredentialId,
            contractId: WalletConnectionFixtures.altContractId,
            nickname: 'Row 2',
          ),
        ];
      final h = _buildHarness(credentialOps: credentialOps);

      await tester.pumpWidget(h.widget);
      await tester.pumpAndSettle();

      final row1 = find.byType(PendingCredentialCard).at(0);
      final row2 = find.byType(PendingCredentialCard).at(1);
      expect(
        find.descendant(of: row1, matching: find.text('Address taken')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row1, matching: find.text('Retry Deploy')),
        findsNothing,
      );
      expect(
        find.descendant(of: row1, matching: find.text('Delete')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row2, matching: find.text('Address taken')),
        findsNothing,
      );
      expect(
        find.descendant(of: row2, matching: find.text('Retry Deploy')),
        findsOneWidget,
      );
    });

    testWidgets('delete success removes card from list', (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final credentialOps = MockCredentialOperations()
        ..pendingCredentials = [WalletConnectionFixtures.storedCredential()];
      final h = _buildHarness(credentialOps: credentialOps);

      await tester.pumpWidget(h.widget);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('Pending Deployments'), findsOneWidget);

      credentialOps.pendingCredentials = const [];

      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Delete pending credential?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('Pending Deployments'), findsNothing);
    });

    testWidgets('retry deploy retains per-row progress through provisioning after '
        'reconciliation and blocks other sections & rows', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final deployCompleter = Completer<OZDeployPendingResult>();
      final mintCompleter = Completer<DemoTokenResult>();

      late MockWalletConnectionOperations walletOps;
      walletOps = MockWalletConnectionOperations()
        ..onDeployPending =
            ({
              required String credentialId,
              required bool autoFund,
              String? nativeTokenContract,
            }) async {
              final res = await deployCompleter.future;
              // Mirror real SDK: kit connects this credential BEFORE provisioning.
              walletOps.kitConnection.setConnected(
                res.contractId,
                credentialId,
              );
              return res;
            };

      final tokenService = MockDemoTokenService()
        ..onEnsureAndMint = (_) => mintCompleter.future;

      final credentialOps = MockCredentialOperations()
        ..pendingCredentials = [
          WalletConnectionFixtures.storedCredential(nickname: 'Row 1'),
          WalletConnectionFixtures.storedCredential(
            credentialId: WalletConnectionFixtures.altCredentialId,
            contractId: WalletConnectionFixtures.altContractId,
            nickname: 'Row 2',
          ),
        ];

      final h = _buildHarness(
        walletOps: walletOps,
        credentialOps: credentialOps,
        demoTokenService: tokenService,
        withRouter: true,
      );

      await tester.pumpWidget(h.widget);
      await tester.pumpAndSettle();

      // Tap Retry Deploy on Row 1.
      await tester.tap(find.text('Retry Deploy').first);
      await tester.pump();

      // Phase 1: deploying contract; cross-section & row 2 buttons disabled.
      expect(find.text('Deploying contract...'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Auto Connect'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Connect via Indexer'),
            )
            .onPressed,
        isNull,
      );
      // Row 2's Retry Deploy and Delete are disabled.
      final row2Card = find.byType(PendingCredentialCard).at(1);
      expect(
        tester
            .widget<FilledButton>(
              find.descendant(
                of: row2Card,
                matching: find.byType(FilledButton),
              ),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.descendant(
                of: row2Card,
                matching: find.byType(OutlinedButton),
              ),
            )
            .onPressed,
        isNull,
      );

      // Complete contract deploy -> kit reconciles DemoState to Row 1's
      // credentialId BEFORE DEMO provisioning finishes.
      deployCompleter.complete(WalletConnectionFixtures.deployPendingResult());
      await tester.pump();
      await tester.pump();

      // Row 1 is now connected in DemoState, YET its Retry Deploy button MUST
      // remain visible showing "Deploying demo token..." until provisioning finishes!
      expect(
        h.demoState.currentState.credentialId,
        WalletConnectionFixtures.defaultCredentialId,
      );
      expect(find.text('Deploying demo token...'), findsOneWidget);

      // Complete DEMO mint -> flow finishes and pops to main.
      credentialOps.pendingCredentials = [
        WalletConnectionFixtures.storedCredential(
          credentialId: WalletConnectionFixtures.altCredentialId,
          contractId: WalletConnectionFixtures.altContractId,
          nickname: 'Row 2',
        ),
      ];
      mintCompleter.complete(WalletCreationFixtures.tokenResult());
      await tester.pumpAndSettle();

      expect(find.text(_mainMarker), findsOneWidget);
    });

    testWidgets(
      'delete dialog reserves busy state across sections and rows without '
      'showing deployment progress, and cancelling restores controls',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final credentialOps = MockCredentialOperations()
          ..pendingCredentials = [
            WalletConnectionFixtures.storedCredential(nickname: 'Row 1'),
            WalletConnectionFixtures.storedCredential(
              credentialId: WalletConnectionFixtures.altCredentialId,
              nickname: 'Row 2',
            ),
          ];
        final h = _buildHarness(credentialOps: credentialOps);

        await tester.pumpWidget(h.widget);
        await tester.pumpAndSettle();

        // Open Delete dialog on Row 1.
        await tester.tap(find.text('Delete').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Delete pending credential?'), findsOneWidget);
        // Delete must NEVER show deployment progress.
        expect(find.text('Deploying...'), findsNothing);
        expect(find.text('Deploying contract...'), findsNothing);
        // Connect buttons & Row 2 buttons are disabled while dialog is open.
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Auto Connect'),
              )
              .onPressed,
          isNull,
        );
        final row2Card = find.byType(PendingCredentialCard).at(1);
        expect(
          tester
              .widget<FilledButton>(
                find.descendant(
                  of: row2Card,
                  matching: find.byType(FilledButton),
                ),
              )
              .onPressed,
          isNull,
        );

        // Cancel dialog -> all controls re-enable cleanly.
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Auto Connect'),
              )
              .onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.descendant(
                  of: row2Card,
                  matching: find.byType(FilledButton),
                ),
              )
              .onPressed,
          isNotNull,
        );
        expect(credentialOps.deleteCallCount, 0);
      },
    );

    testWidgets(
      'connected-row Retry Deploy suppression tracks credentialId across '
      'wallet-to-wallet switches while isConnected stays true',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final credentialOps = MockCredentialOperations()
          ..pendingCredentials = [
            WalletConnectionFixtures.storedCredential(nickname: 'Row 1'),
            WalletConnectionFixtures.storedCredential(
              credentialId: WalletConnectionFixtures.altCredentialId,
              contractId: WalletConnectionFixtures.altContractId,
              nickname: 'Row 2',
            ),
          ];
        final h = _buildHarness(credentialOps: credentialOps);
        h.demoState.applyConnection(
          WalletConnectionFixtures.defaultContractId,
          WalletConnectionFixtures.defaultCredentialId,
        );

        await tester.pumpWidget(h.widget);
        await tester.pumpAndSettle();

        final row1 = find.byType(PendingCredentialCard).at(0);
        final row2 = find.byType(PendingCredentialCard).at(1);

        // Row 1 matches connected credential -> Retry Deploy hidden; Row 2 shown.
        expect(
          find.descendant(of: row1, matching: find.text('Retry Deploy')),
          findsNothing,
        );
        expect(
          find.descendant(of: row1, matching: find.text('Delete')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row2, matching: find.text('Retry Deploy')),
          findsOneWidget,
        );

        // Switch directly to Row 2's wallet while staying connected (isConnected
        // remains true throughout).
        h.demoState.applyConnection(
          WalletConnectionFixtures.altContractId,
          WalletConnectionFixtures.altCredentialId,
        );
        await tester.pump();

        expect(
          find.descendant(of: row1, matching: find.text('Retry Deploy')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: row2, matching: find.text('Retry Deploy')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'confirmed retry failure stays on screen with verbatim confirmed-deployment '
      'failure message and suppresses Retry Deploy on that row once idle',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final credentialOps = MockCredentialOperations()
          ..pendingCredentials = [WalletConnectionFixtures.storedCredential()];
        final walletOps = MockWalletConnectionOperations()
          ..deployResult = WalletConnectionFixtures.deployPendingResult(
            fundResult: OZFundWalletResult(
              success: false,
              error: SmartAccountTransactionException.submissionFailed(
                'auto-fund failed',
              ),
            ),
          );

        final h = _buildHarness(
          walletOps: walletOps,
          credentialOps: credentialOps,
          withRouter: true,
        );

        await tester.pumpWidget(h.widget);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Retry Deploy'));
        await tester.pumpAndSettle();

        // Must NOT navigate away; shows verbatim confirmed-deployment failure
        // message and hides Retry Deploy because the row's credential is now
        // connected.
        expect(find.text(_mainMarker), findsNothing);
        expect(
          find.text(
            'Deployment confirmed. A later step failed: '
            'Transaction submission failed: auto-fund failed',
          ),
          findsOneWidget,
        );
        expect(find.text('Retry Deploy'), findsNothing);
        expect(find.text('Delete'), findsOneWidget);
      },
    );

    testWidgets('unconfirmed retry failure and cancellation clean up busy state '
        'and allow retry', (tester) async {
      tester.view.physicalSize = const Size(800, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.reset());

      final credentialOps = MockCredentialOperations()
        ..pendingCredentials = [WalletConnectionFixtures.storedCredential()];
      final walletOps = MockWalletConnectionOperations()
        ..deployError = MockRpcError();

      final h = _buildHarness(
        walletOps: walletOps,
        credentialOps: credentialOps,
        withRouter: true,
      );

      await tester.pumpWidget(h.widget);
      await tester.pumpAndSettle();

      // First tap fails unconfirmed -> shows error, re-enables Retry Deploy.
      await tester.tap(find.text('Retry Deploy'));
      await tester.pumpAndSettle();

      expect(find.textContaining('contract not found'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Retry Deploy'),
            )
            .onPressed,
        isNotNull,
      );

      // Second tap is cancelled -> clears old error, shows no error, stays idle.
      walletOps.deployError = makeCancelledError();
      await tester.tap(find.text('Retry Deploy'));
      await tester.pumpAndSettle();

      expect(find.textContaining('contract not found'), findsNothing);
      expect(find.text('Retry Deploy'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Auto Connect'),
            )
            .onPressed,
        isNotNull,
      );
    });

    testWidgets(
      'a second retry starts with a fresh progress phase rather than retaining '
      'the prior attempt progress text',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        var deployAttempt = 0;
        final deploy1 = Completer<OZDeployPendingResult>();
        final deploy2 = Completer<OZDeployPendingResult>();
        var mintAttempt = 0;
        final mint1 = Completer<DemoTokenResult>();
        final mint2 = Completer<DemoTokenResult>();

        late MockWalletConnectionOperations walletOps;
        walletOps = MockWalletConnectionOperations()
          ..onDeployPending =
              ({
                required String credentialId,
                required bool autoFund,
                String? nativeTokenContract,
              }) async {
                deployAttempt++;
                final res = await (deployAttempt == 1
                    ? deploy1.future
                    : deploy2.future);
                walletOps.kitConnection.setConnected(
                  res.contractId,
                  credentialId,
                );
                return res;
              };

        final tokenService = MockDemoTokenService()
          ..onEnsureAndMint = (_) {
            mintAttempt++;
            return mintAttempt == 1 ? mint1.future : mint2.future;
          };

        final credentialOps = MockCredentialOperations()
          ..pendingCredentials = [
            WalletConnectionFixtures.storedCredential(nickname: 'Row 1'),
          ];

        final h = _buildHarness(
          walletOps: walletOps,
          credentialOps: credentialOps,
          demoTokenService: tokenService,
          withRouter: true,
        );

        await tester.pumpWidget(h.widget);
        await tester.pumpAndSettle();

        // Attempt 1 advances all the way to "Deploying demo token...", then
        // cancels during DEMO minting.
        await tester.tap(find.text('Retry Deploy'));
        await tester.pump();
        expect(find.text('Deploying contract...'), findsOneWidget);

        deploy1.complete(WalletConnectionFixtures.deployPendingResult());
        await tester.pump();
        await tester.pump();
        expect(find.text('Deploying demo token...'), findsOneWidget);

        mint1.completeError(makeCancelledError());
        await tester.pumpAndSettle();

        // Disconnect so Retry Deploy is offered again on the same row.
        h.walletOps.kitConnection.clear();
        h.demoState.applyConnection(null, null);
        await tester.pump();
        expect(find.text('Retry Deploy'), findsOneWidget);

        // Hold the shared connection lock briefly so Attempt 2 renders its
        // initial "Deploying..." phase before the flow's first onProgress runs.
        final lockEntered = Completer<void>();
        final lockGate = Completer<void>();
        final holdLock = h.demoState.runConnectionFlow(() async {
          lockEntered.complete();
          await lockGate.future;
        });
        await lockEntered.future;

        await tester.tap(find.text('Retry Deploy'));
        await tester.pump();

        expect(find.text('Deploying...'), findsOneWidget);
        expect(find.text('Deploying contract...'), findsNothing);
        expect(find.text('Deploying demo token...'), findsNothing);

        // Release the lock: Attempt 2 advances cleanly to "Deploying contract..."
        // without showing the prior attempt's "Deploying demo token..." text.
        lockGate.complete();
        await holdLock;
        await tester.pump();
        await tester.pump();

        expect(find.text('Deploying contract...'), findsOneWidget);
        expect(find.text('Deploying demo token...'), findsNothing);

        // Complete Attempt 2 through DEMO minting and navigation to main.
        deploy2.complete(WalletConnectionFixtures.deployPendingResult());
        await tester.pump();
        await tester.pump();
        expect(find.text('Deploying demo token...'), findsOneWidget);

        credentialOps.pendingCredentials = const [];
        mint2.complete(WalletCreationFixtures.tokenResult());
        await tester.pumpAndSettle();

        expect(deployAttempt, 2);
        expect(find.text(_mainMarker), findsOneWidget);
      },
    );
  });
}
