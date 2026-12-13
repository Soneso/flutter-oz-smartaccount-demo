/// Widget tests for [WalletCreationScreen].
///
/// Verifies:
/// - "Passkey Name" label appears exactly once (from StyledTextField).
/// - Initial submitted creation (`autoSubmit: true`) selects
///   [DeployedResultCard] with the creation result's transaction hash and
///   provisioned balances.
/// - Pending creation while another wallet is already connected renders
///   [UndeployedResultCard] without disturbing the connected wallet or leaking
///   its balances.
/// - Unconfirmed deploy failure through real [MainScreenFlow] orchestration
///   retains real retry; a second SDK-seam attempt that succeeds swaps to
///   [DeployedResultCard] with the provisioned balances.
/// - Confirmed creation failure (`laterStepError != null`) shows "Deployment
///   Confirmed" and the complete failure message with no Deploy Now or
///   redeployment guidance.
/// - Deploy Now unconfirmed failure followed by a second SDK-seam attempt that
///   confirms on-chain and reports failed funding transitions through real
///   [MainScreenFlow] orchestration to "Deployment Confirmed" with the
///   complete failure message and no Deploy Now or redeployment guidance.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/config/demo_config.dart' as config;
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/wallet_creation_flow.dart';
import 'package:smart_account_demo/screens/wallet_creation_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/token/demo_token_service.dart';
import 'package:smart_account_demo/widgets/deployed_result_card.dart';
import 'package:smart_account_demo/widgets/undeployed_result_card.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../flows/wallet_creation_test_support.dart'
    show
        FakeKitConnection,
        MockDemoTokenService,
        MockWalletOperations,
        WalletCreationFixtures;
import '../token/fake_soroban_server.dart';

// ---------------------------------------------------------------------------
// Widget builders
// ---------------------------------------------------------------------------

Widget _wrapForm() {
  final container = ProviderContainer(
    overrides: [
      demoStateProvider.overrideWith(DemoStateNotifier.new),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
    ],
  );
  addTearDown(container.dispose);

  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      home: const WalletCreationScreen(),
    ),
  );
}

({
  Widget widget,
  ProviderContainer container,
  DemoStateNotifier demoState,
  MockWalletOperations walletOps,
  FakeKitConnection kitConn,
  MainScreenFlow mainFlow,
})
_buildScreenHarness({
  DeployPendingCall? deployPending,
  BalanceFetcher? fetchBalance,
  DemoTokenServiceType? demoTokenService,
  bool defaultDeployedResult = false,
}) {
  final container = ProviderContainer(
    overrides: [
      demoStateProvider.overrideWith(DemoStateNotifier.new),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
    ],
  );
  addTearDown(container.dispose);

  final demoState = container.read(demoStateProvider.notifier);
  final activityLog = container.read(activityLogProvider.notifier);
  final kitConn = FakeKitConnection();
  final walletOps = MockWalletOperations(kitConnection: kitConn)
    ..result = WalletCreationFixtures.validSdkResult(
      deployed: defaultDeployedResult,
    );

  final mainFlow = MainScreenFlow(
    demoState: demoState,
    activityLog: activityLog,
    demoTokenService: demoTokenService,
    fetchBalance: fetchBalance,
    deployPending: deployPending,
    readConnection: kitConn.read,
  );

  final walletCreationFlow = WalletCreationFlow(
    demoState: demoState,
    activityLog: activityLog,
    walletOperations: walletOps,
    demoTokenService: demoTokenService,
    mainScreenFlow: mainFlow,
    readConnection: kitConn.read,
  );

  final widget = UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      home: WalletCreationScreen(
        walletCreationFlow: walletCreationFlow,
        mainScreenFlow: mainFlow,
      ),
    ),
  );

  return (
    widget: widget,
    container: container,
    demoState: demoState,
    walletOps: walletOps,
    kitConn: kitConn,
    mainFlow: mainFlow,
  );
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
  });

  group('WalletCreationScreen: form labels', () {
    testWidgets('"Passkey Name" label appears exactly once', (tester) async {
      await tester.pumpWidget(_wrapForm());
      expect(find.text('Passkey Name'), findsOneWidget);
    });
  });

  group('WalletCreationScreen: initial card selection and retry', () {
    testWidgets(
      'submitted creation selects DeployedResultCard with transaction hash '
      'and provisioned balances',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final tokenService = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();
        final h = _buildScreenHarness(
          defaultDeployedResult: true,
          demoTokenService: tokenService,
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
        );

        await tester.pumpWidget(h.widget);

        await tester.enterText(find.byType(TextField), 'DeployedWallet');
        await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
        await tester.pumpAndSettle();

        expect(find.byType(DeployedResultCard), findsOneWidget);
        expect(find.byType(UndeployedResultCard), findsNothing);
        expect(find.text('Wallet Created Successfully'), findsOneWidget);
        expect(find.text('Passkey Registered'), findsNothing);
        expect(find.text('Deploy Now'), findsNothing);
        expect(find.text('abc123txhash'), findsOneWidget);
        expect(find.text('100 XLM'), findsOneWidget);
        expect(find.text('500 DEMO'), findsOneWidget);
        expect(h.demoState.currentState.isConnected, isTrue);
        expect(
          h.demoState.currentState.contractId,
          WalletCreationFixtures.defaultContractId,
        );
      },
    );

    testWidgets(
      'a mint that fails twice with insufficient_refundable_fee shows the '
      'mint failure on the result card of the created wallet',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        final server = FakeSorobanServer([
          FakeSorobanServer.failed(insufficientRefundableFeeXdr),
          FakeSorobanServer.failed(insufficientRefundableFeeXdr),
        ]);
        final h = _buildScreenHarness(
          defaultDeployedResult: true,
          demoTokenService: DemoTokenServiceAdapter(
            DemoTokenService(
              rpcUrl: config.rpcUrl,
              networkPassphrase: config.networkPassphrase,
              server: server,
              pollInterval: Duration.zero,
            ),
          ),
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async => BigInt.from(1000000000),
        );
        // The mint encodes the recipient, so it needs a valid C-address.
        h.walletOps.result = WalletCreationFixtures.validSdkResult(
          contractId: fakeMintRecipient,
        );

        await tester.pumpWidget(h.widget);

        await tester.enterText(find.byType(TextField), 'MintFailWallet');
        await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
        await tester.pumpAndSettle();

        expect(find.byType(DeployedResultCard), findsOneWidget);
        expect(find.text('Wallet Created Successfully'), findsOneWidget);
        expect(
          find.text(
            'DEMO mint failed: Transaction hash-2 failed on-chain: '
            'insufficient refundable fee.',
          ),
          findsOneWidget,
        );
        expect(server.sent, hasLength(2));
      },
    );

    testWidgets('pending creation while another wallet is connected shows '
        'UndeployedResultCard and preserves existing connection and balances', (
      tester,
    ) async {
      final h = _buildScreenHarness();
      h.kitConn.setConnected(
        WalletCreationFixtures.altContractId,
        WalletCreationFixtures.altCredentialId,
      );
      h.demoState.applyConnection(
        WalletCreationFixtures.altContractId,
        WalletCreationFixtures.altCredentialId,
      );
      h.demoState.updateXlmBalance('999.0');
      h.demoState.updateDemoTokenBalance('888.0');

      await tester.pumpWidget(h.widget);

      await tester.enterText(find.byType(TextField), 'PendingWallet');
      await tester.tap(find.byType(Switch));
      await tester.pump();

      await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
      await tester.pumpAndSettle();

      expect(find.byType(UndeployedResultCard), findsOneWidget);
      expect(find.byType(DeployedResultCard), findsNothing);
      expect(find.text('Passkey Registered'), findsOneWidget);
      expect(find.text('Deploy Now'), findsOneWidget);
      expect(find.text('Wallet Created Successfully'), findsNothing);
      expect(find.textContaining('999.0'), findsNothing);

      // Existing wallet stays connected with untouched balances.
      expect(
        h.demoState.currentState.contractId,
        WalletCreationFixtures.altContractId,
      );
      expect(h.demoState.currentState.xlmBalance, '999.0');
      expect(h.demoState.currentState.demoTokenBalance, '888.0');
    });

    testWidgets(
      'unconfirmed deploy failure retries through real MainScreenFlow '
      'orchestration and swaps to DeployedResultCard on second SDK attempt',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        var sdkDeployCalls = 0;
        late final FakeKitConnection kitConnRef;
        final tokenService = MockDemoTokenService()
          ..result = WalletCreationFixtures.tokenResult();

        final h = _buildScreenHarness(
          demoTokenService: tokenService,
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                sdkDeployCalls++;
                expect(
                  credentialId,
                  WalletCreationFixtures.defaultCredentialId,
                );
                expect(autoFund, isTrue);
                expect(nativeTokenContract, config.nativeTokenContract);
                if (sdkDeployCalls == 1) {
                  throw SmartAccountTransactionException.submissionFailed(
                    'Temporary RPC failure',
                  );
                }
                kitConnRef.setConnected(
                  WalletCreationFixtures.defaultContractId,
                  credentialId,
                );
                return const OZDeployPendingResult(
                  contractId: WalletCreationFixtures.defaultContractId,
                  signedTransactionXdr: 'placeholder_xdr',
                  transactionHash: 'retry-tx-hash',
                );
              },
          fetchBalance:
              ({
                required String contract,
                required String account,
                required String rpcUrl,
              }) async {
                expect(account, WalletCreationFixtures.defaultContractId);
                if (contract == config.nativeTokenContract) {
                  return BigInt.from(1234000000); // 123.4 XLM
                }
                return BigInt.from(567000000); // 56.7 DEMO
              },
        );
        kitConnRef = h.kitConn;

        // Pre-connect another wallet with distinct balances to prove the
        // unconfirmed failure preserves it and the succeeding retry reconciles
        // and provisions the new wallet's own balances.
        h.kitConn.setConnected(
          WalletCreationFixtures.altContractId,
          WalletCreationFixtures.altCredentialId,
        );
        h.demoState.applyConnection(
          WalletCreationFixtures.altContractId,
          WalletCreationFixtures.altCredentialId,
        );
        h.demoState.updateXlmBalance('9999.0');
        h.demoState.updateDemoTokenBalance('8888.0');

        await tester.pumpWidget(h.widget);

        await tester.enterText(find.byType(TextField), 'Alice');
        await tester.tap(find.byType(Switch));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
        await tester.pumpAndSettle();

        // First Deploy Now fails unconfirmed at the SDK seam.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(sdkDeployCalls, 1);
        expect(
          find.text('Transaction submission failed: Temporary RPC failure'),
          findsOneWidget,
        );
        expect(find.text('Wallet Created Successfully'), findsNothing);
        expect(
          h.demoState.currentState.contractId,
          WalletCreationFixtures.altContractId,
        );

        // Second Deploy Now runs a second SDK-seam attempt and succeeds.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(sdkDeployCalls, 2);
        expect(tokenService.callCount, 1);
        expect(find.byType(DeployedResultCard), findsOneWidget);
        expect(find.byType(UndeployedResultCard), findsNothing);
        expect(find.text('Wallet Created Successfully'), findsOneWidget);
        expect(find.text('Passkey Registered'), findsNothing);
        expect(find.text('123.4 XLM'), findsOneWidget);
        expect(find.text('56.7 DEMO'), findsOneWidget);
        expect(find.textContaining('9999.0'), findsNothing);
        expect(
          h.demoState.currentState.contractId,
          WalletCreationFixtures.defaultContractId,
        );
      },
    );
  });

  group('WalletCreationScreen: confirmed-deployment later failures', () {
    testWidgets('creation failure after on-chain confirmation shows Deployment '
        'Confirmed with the complete failure message and no Deploy Now', (
      tester,
    ) async {
      const expectedMessage =
          'Deployment confirmed. A later step failed: '
          'Transaction submission failed: Friendbot funding failed';

      final h = _buildScreenHarness();
      h.walletOps.result = WalletCreationFixtures.validSdkResult(
        fundResult: OZFundWalletResult(
          success: false,
          error: SmartAccountTransactionException.submissionFailed(
            'Friendbot funding failed',
          ),
        ),
      );

      await tester.pumpWidget(h.widget);

      await tester.enterText(find.byType(TextField), 'Bob');
      await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
      await tester.pumpAndSettle();

      expect(find.text('Deployment Confirmed'), findsOneWidget);
      expect(find.text('Contract Address'), findsOneWidget);
      expect(find.text(expectedMessage), findsOneWidget);
      expect(find.text('Wallet Created Successfully'), findsNothing);
      expect(find.text('Passkey Registered'), findsNothing);
      expect(find.text('Deploy Now'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(UndeployedResultCard),
          matching: find.textContaining('Pending Deployments'),
        ),
        findsNothing,
      );
    });

    testWidgets(
      'Deploy Now unconfirmed failure followed by confirmed later failure '
      'runs two SDK calls through real MainScreenFlow and shows complete '
      'confirmed-failure message with no Deploy Now',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.reset());

        const expectedUnconfirmed =
            'Transaction submission failed: Temporary relayer outage';
        const expectedConfirmed =
            'Deployment confirmed. A later step failed: '
            'Transaction submission failed: auto-fund failed';

        var sdkDeployCalls = 0;
        late final FakeKitConnection kitConnRef;
        final h = _buildScreenHarness(
          deployPending:
              ({
                required String credentialId,
                required bool autoFund,
                required String nativeTokenContract,
              }) async {
                sdkDeployCalls++;
                if (sdkDeployCalls == 1) {
                  throw SmartAccountTransactionException.submissionFailed(
                    'Temporary relayer outage',
                  );
                }
                kitConnRef.setConnected(
                  WalletCreationFixtures.defaultContractId,
                  credentialId,
                );
                return OZDeployPendingResult(
                  contractId: WalletCreationFixtures.defaultContractId,
                  signedTransactionXdr: 'placeholder_xdr',
                  transactionHash: 'deploy-tx-hash',
                  fundResult: OZFundWalletResult(
                    success: false,
                    error: SmartAccountTransactionException.submissionFailed(
                      'auto-fund failed',
                    ),
                  ),
                );
              },
        );
        kitConnRef = h.kitConn;

        await tester.pumpWidget(h.widget);

        await tester.enterText(find.byType(TextField), 'Carol');
        await tester.tap(find.byType(Switch));
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, 'Create Wallet'));
        await tester.pumpAndSettle();

        expect(find.text('Passkey Registered'), findsOneWidget);

        // Attempt 1: fails unconfirmed at the SDK seam; Deploy Now remains live.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(sdkDeployCalls, 1);
        expect(find.text(expectedUnconfirmed), findsOneWidget);
        expect(find.text('Passkey Registered'), findsOneWidget);
        expect(find.text('Deploy Now'), findsOneWidget);
        expect(h.demoState.currentState.isConnected, isFalse);

        // Attempt 2: confirms on-chain and reports failed funding; real
        // MainScreenFlow reconciles and classifies the confirmed failure.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(sdkDeployCalls, 2);
        expect(find.text('Deployment Confirmed'), findsOneWidget);
        expect(find.text('Contract Address'), findsOneWidget);
        expect(find.text(expectedConfirmed), findsOneWidget);
        expect(find.text('Deploy Now'), findsNothing);
        expect(find.text('Wallet Created Successfully'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(UndeployedResultCard),
            matching: find.textContaining('Pending Deployments'),
          ),
          findsNothing,
        );
        expect(h.demoState.currentState.isConnected, isTrue);
        expect(
          h.demoState.currentState.contractId,
          WalletCreationFixtures.defaultContractId,
        );
      },
    );
  });
}
