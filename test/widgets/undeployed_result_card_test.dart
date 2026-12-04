/// Widget tests for [UndeployedResultCard].
///
/// Verifies:
/// - Pending state: title, fields, banner, Deploy Now, Go to Main Screen.
/// - Deploying state: button label, fixed "Deploying contract..." text, and
///   "Go to Main Screen" disabled while in flight.
/// - Unconfirmed failure & cancellation: inline error / silence, no
///   onDeploySucceeded, and real retry on a subsequent tap.
/// - Confirmed-deployment failure (initial and post-tap transition):
///   "Deployment Confirmed" header/semantics, "Contract Address" label,
///   verbatim confirmed-deployment failure message, no Deploy Now or
///   redeployment guidance.
/// - Success: fires onDeploySucceeded with the returned result.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/connection_lifecycle.dart'
    show DeployAndProvisionResult;
import 'package:smart_account_demo/flows/wallet_creation_flow.dart';
import 'package:smart_account_demo/widgets/undeployed_result_card.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

const _pendingResult = WalletCreationResult(
  contractAddress: 'CABC1234567890123456789012345678901234567890123456789012',
  credentialId: 'dGVzdC1jcmVkZW50aWFsLWlkLWZpeHR1cmU',
);

const _confirmedFailureMessage =
    'Deployment confirmed. A later step failed: Friendbot timed out';

const _confirmedFailureResult = WalletCreationResult(
  contractAddress: 'CABC1234567890123456789012345678901234567890123456789012',
  credentialId: 'dGVzdC1jcmVkZW50aWFsLWlkLWZpeHR1cmU',
  laterStepError: _confirmedFailureMessage,
);

const _successDeploy = DeployAndProvisionResult(
  success: true,
  deploymentConfirmed: true,
  xlmBalance: '10000.0',
  demoTokenBalance: '500.0',
);

Widget _wrap({
  WalletCreationResult result = _pendingResult,
  required Future<DeployAndProvisionResult> Function(
    void Function(String progress) onProgress,
  )
  onDeployNow,
  VoidCallback? onGoToMainScreen,
  void Function(DeployAndProvisionResult)? onDeploySucceeded,
  void Function(String)? onDeploymentConfirmedError,
}) {
  return MaterialApp(
    theme: ThemeData.light(useMaterial3: true),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: UndeployedResultCard(
          result: result,
          onDeployNow: onDeployNow,
          onGoToMainScreen: onGoToMainScreen ?? () {},
          onDeploySucceeded: onDeploySucceeded,
          onDeploymentConfirmedError: onDeploymentConfirmedError,
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async => null,
        );
  });

  group('UndeployedResultCard: pending rendering', () {
    testWidgets('renders title, fields, warning banner, and buttons', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(onDeployNow: (_) async => _successDeploy));
      expect(find.text('Passkey Registered'), findsOneWidget);
      expect(find.text('Credential ID'), findsOneWidget);
      expect(find.text('Contract Address (derived)'), findsOneWidget);
      expect(
        find.textContaining(
          'The wallet contract has not been deployed to the network yet.',
        ),
        findsOneWidget,
      );
      expect(find.text('Deploy Now'), findsOneWidget);
      expect(find.text('Go to Main Screen'), findsOneWidget);
    });
  });

  group('UndeployedResultCard — Deploy Now behaviour', () {
    testWidgets(
      'shows Deploying..., fixed "Deploying contract...", and disables '
      'Go to Main Screen while in flight',
      (tester) async {
        final completer = Completer<DeployAndProvisionResult>();
        await tester.pumpWidget(
          _wrap(
            onDeployNow: (onProgress) {
              onProgress('Deploying demo token...');
              return completer.future;
            },
          ),
        );

        await tester.tap(find.text('Deploy Now'));
        await tester.pump();

        expect(find.text('Deploying...'), findsOneWidget);
        // Card keeps fixed "Deploying contract..." text regardless of callback.
        expect(find.text('Deploying contract...'), findsOneWidget);
        final mainBtn = tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Go to Main Screen'),
        );
        expect(mainBtn.onPressed, isNull);

        completer.complete(_successDeploy);
        await tester.pumpAndSettle();

        final reEnabledBtn = tester.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, 'Go to Main Screen'),
        );
        expect(reEnabledBtn.onPressed, isNotNull);
      },
    );

    testWidgets(
      'unconfirmed failure shows inline error, omits onDeploySucceeded, and '
      'retains real retry',
      (tester) async {
        var calls = 0;
        DeployAndProvisionResult? succeeded;
        await tester.pumpWidget(
          _wrap(
            onDeployNow: (_) async {
              calls++;
              if (calls == 1) {
                return const DeployAndProvisionResult(
                  success: false,
                  deploymentConfirmed: false,
                  xlmBalance: '0.0',
                  error: 'Simulation rejected',
                );
              }
              return _successDeploy;
            },
            onDeploySucceeded: (r) => succeeded = r,
          ),
        );

        // First tap fails unconfirmed.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(calls, 1);
        expect(succeeded, isNull);
        expect(find.text('Simulation rejected'), findsOneWidget);
        expect(
          find.textContaining('Connect Wallet -> Pending Deployments'),
          findsOneWidget,
        );

        // Second tap genuinely retries and succeeds.
        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(calls, 2);
        expect(succeeded, same(_successDeploy));
        expect(find.text('Simulation rejected'), findsNothing);
      },
    );

    testWidgets(
      'thrown exception shows classified error and retains real retry',
      (tester) async {
        var calls = 0;
        await tester.pumpWidget(
          _wrap(
            onDeployNow: (_) async {
              calls++;
              if (calls == 1) throw Exception('Deploy failed');
              return _successDeploy;
            },
          ),
        );

        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Unexpected error:'), findsOneWidget);
        expect(find.textContaining('Deploy failed'), findsOneWidget);

        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();
        expect(calls, 2);
      },
    );

    testWidgets(
      'WebAuthnCancelled shows no error, skips onDeploySucceeded, and '
      'retains real retry',
      (tester) async {
        var calls = 0;
        var succeeded = false;
        await tester.pumpWidget(
          _wrap(
            onDeployNow: (_) async {
              calls++;
              if (calls == 1) {
                throw const WebAuthnCancelled(message: 'User cancelled');
              }
              return _successDeploy;
            },
            onDeploySucceeded: (_) => succeeded = true,
          ),
        );

        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(calls, 1);
        expect(succeeded, isFalse);
        expect(find.textContaining('User cancelled'), findsNothing);
        expect(find.text('Deploy Now'), findsOneWidget);

        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(calls, 2);
        expect(succeeded, isTrue);
      },
    );

    testWidgets('fires onDeploySucceeded with result on success', (
      tester,
    ) async {
      DeployAndProvisionResult? received;
      await tester.pumpWidget(
        _wrap(
          onDeployNow: (_) async => _successDeploy,
          onDeploySucceeded: (r) => received = r,
        ),
      );

      await tester.tap(find.text('Deploy Now'));
      await tester.pumpAndSettle();

      expect(received, same(_successDeploy));
    });
  });

  group('UndeployedResultCard: confirmed-deployment later failure', () {
    testWidgets(
      'renders confirmed-failure layout when result.laterStepError is set',
      (tester) async {
        final semantics = tester.ensureSemantics();

        await tester.pumpWidget(
          _wrap(
            result: _confirmedFailureResult,
            onDeployNow: (_) async => _successDeploy,
          ),
        );

        expect(find.text('Deployment Confirmed'), findsOneWidget);
        expect(find.text('Passkey Registered'), findsNothing);
        expect(find.text('Contract Address'), findsOneWidget);
        expect(find.text('Contract Address (derived)'), findsNothing);
        expect(find.text(_confirmedFailureMessage), findsOneWidget);
        expect(find.text('Deploy Now'), findsNothing);
        expect(find.textContaining('Pending Deployments'), findsNothing);
        expect(find.text('Go to Main Screen'), findsOneWidget);

        semantics.dispose();
      },
    );

    testWidgets(
      'transitions to confirmed-failure card on confirmed DeployAndProvisionResult',
      (tester) async {
        var succeededCalled = false;
        String? confirmedError;

        await tester.pumpWidget(
          _wrap(
            onDeployNow: (_) async => const DeployAndProvisionResult(
              success: false,
              deploymentConfirmed: true,
              xlmBalance: '0.0',
              error: _confirmedFailureMessage,
            ),
            onDeploySucceeded: (_) => succeededCalled = true,
            onDeploymentConfirmedError: (msg) => confirmedError = msg,
          ),
        );

        await tester.tap(find.text('Deploy Now'));
        await tester.pumpAndSettle();

        expect(succeededCalled, isFalse);
        expect(confirmedError, _confirmedFailureMessage);
        expect(find.text('Deployment Confirmed'), findsOneWidget);
        expect(find.text('Contract Address'), findsOneWidget);
        expect(find.text(_confirmedFailureMessage), findsOneWidget);
        expect(find.text('Deploy Now'), findsNothing);
        expect(find.textContaining('Pending Deployments'), findsNothing);
        expect(find.text('Go to Main Screen'), findsOneWidget);
      },
    );
  });

  group('UndeployedResultCard — Go to Main Screen', () {
    testWidgets('Go to Main Screen fires callback', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        _wrap(
          onDeployNow: (_) async => _successDeploy,
          onGoToMainScreen: () => tapped = true,
        ),
      );

      await tester.tap(find.text('Go to Main Screen'));
      await tester.pumpAndSettle();

      expect(tapped, isTrue);
    });
  });
}
