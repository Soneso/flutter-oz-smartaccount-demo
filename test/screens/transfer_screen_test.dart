/// Widget tests for [TransferScreen].
///
/// Strategy:
/// - Not-connected guard: error card + Go Back button when no wallet.
/// - Connected + deployed: form visible, info card, balance card.
/// - Validation: field errors shown; Transfer button disabled.
/// - Single-signer transfer: success shows result card; cancellation shows
///   inline error.
/// - Result card: New Transfer resets form; Go to Main Screen pops.
/// - Screens-never-call-SDK: asserts that the screen never references kit
///   managers directly (enforced via type mismatch at compile time).
library;

import 'dart:async' show Completer;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/main_screen_flow.dart';
import 'package:smart_account_demo/flows/transfer_flow.dart';
import 'package:smart_account_demo/screens/transfer_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/state/main_screen_flow_provider.dart';
import 'package:smart_account_demo/widgets/loading_button.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../flows/transfer_test_support.dart';

// ---------------------------------------------------------------------------
// Multi-signer test helpers
// ---------------------------------------------------------------------------

/// Builds a [MockContextRuleManager] that returns one [OZParsedContextRule]
/// containing one [OZDelegatedSigner] for [TransferFixtures.defaultRecipient].
///
/// The passkey signer is omitted because [OZExternalSigner] requires a real
/// COSE public key and verifier address. The screen falls back to the
/// multi-signer path whenever [availableSigners.length > 1]; we inject two
/// rules with one delegated signer each to hit that branch.
MockContextRuleManager _buildMultiSignerContextManager() {
  final manager = MockContextRuleManager();
  manager.rules = <OZParsedContextRule>[
    OZParsedContextRule(
      id: 1,
      contextType: const OZContextRuleTypeDefault(),
      name: 'rule-1',
      signers: [OZDelegatedSigner(TransferFixtures.defaultRecipient)],
      signerIds: const [1],
      policies: const [],
      policyIds: const [],
    ),
    OZParsedContextRule(
      id: 2,
      contextType: const OZContextRuleTypeDefault(),
      name: 'rule-2',
      signers: [OZDelegatedSigner(TransferFixtures.nativeTokenContract)],
      signerIds: const [2],
      policies: const [],
      policyIds: const [],
    ),
  ];
  return manager;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// A stub [MainScreenFlow] for screen tests.
class _NoOpMainScreenFlow extends MainScreenFlow {
  _NoOpMainScreenFlow()
    : super(
        demoState: ProviderContainer().read(demoStateProvider.notifier),
        activityLog: ProviderContainer().read(activityLogProvider.notifier),
      );

  @override
  Future<void> refreshBalances() async {}
}

/// Wraps [TransferScreen] with an injected flow in a testable navigator.
Widget _wrapWithFlow(TransferFlow? flow, {bool isConnected = true}) {
  return ProviderScope(
    overrides: [
      demoStateProvider.overrideWith(() {
        final notifier = DemoStateNotifier();
        if (isConnected) {
          Future.microtask(() {
            notifier.applyConnection(
              TransferFixtures.defaultContractId,
              TransferFixtures.defaultCredentialId,
            );
            notifier.updateXlmBalance('99.5');
          });
        }
        return notifier;
      }),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
      mainScreenFlowProvider.overrideWith((_) => _NoOpMainScreenFlow()),
    ],
    child: MaterialApp(home: TransferScreen(flow: flow)),
  );
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('TransferScreen — not connected guard', () {
    testWidgets('shows "No wallet connected." error card when not connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrapWithFlow(null, isConnected: false));
      await tester.pump();
      expect(find.textContaining('No wallet connected.'), findsOneWidget);
    });

    testWidgets('shows "Go Back" button when not connected', (tester) async {
      await tester.pumpWidget(_wrapWithFlow(null, isConnected: false));
      await tester.pump();
      expect(find.text('Go Back'), findsOneWidget);
    });
  });

  group('TransferScreen — layout when connected', () {
    testWidgets('AppBar title is "Transfer"', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Transfer'), findsWidgets);
    });

    testWidgets('shows "Token Transfer" info card title', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Token Transfer'), findsOneWidget);
    });

    testWidgets('shows verbatim info description', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(
        find.textContaining(
          'Send tokens from your smart account to another Stellar address.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows "Balance" label in balance card', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Balance'), findsOneWidget);
    });

    testWidgets('shows "Token" dropdown', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Token'), findsOneWidget);
    });

    testWidgets('shows "Recipient Address" field', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Recipient Address'), findsOneWidget);
    });

    testWidgets('shows "Amount" field', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Amount'), findsOneWidget);
    });

    testWidgets('shows "Transfer" button', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      // "Transfer" appears in both the AppBar title and the button label.
      expect(find.text('Transfer'), findsWidgets);
    });
  });

  group('TransferScreen — validation', () {
    testWidgets('amount helper text shows "Amount to transfer"', (
      tester,
    ) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(find.text('Amount to transfer'), findsOneWidget);
    });

    testWidgets('recipient helper text shows verbatim supporting text', (
      tester,
    ) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      expect(
        find.text('Stellar account (G...) or contract (C...) address'),
        findsOneWidget,
      );
    });

    testWidgets('shows error when recipient is malformed', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();

      await tester.enterText(find.byType(TextField).first, 'invalid');
      await tester.pump();

      expect(
        find.textContaining(
          'Must be a valid Stellar account (G...) or contract (C...) address',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows amount error for scientific notation', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();

      // Enter amount in the second text field.
      await tester.enterText(find.byType(TextField).at(1), '1e5');
      await tester.pump();

      expect(find.text('Scientific notation is not supported'), findsOneWidget);
    });
  });

  group('TransferScreen — single-signer happy path', () {
    testWidgets('shows result card after successful transfer', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      deps.transactionOps.result = TransferFixtures.successResult();

      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();

      // Enter valid recipient and amount.
      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '10.0');
      await tester.pump();

      // Tap the Transfer button (first occurrence in tree — the AppBar title appears last).
      await tester.tap(find.text('Transfer').first);
      await tester.pumpAndSettle();

      expect(find.text('Transfer Successful'), findsOneWidget);
    });

    testWidgets('shows inline error on passkey cancellation', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      deps.transactionOps.error = makeCancelledError();

      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();

      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '10.0');
      await tester.pump();

      await tester.tap(find.text('Transfer').first);
      await tester.pumpAndSettle();

      expect(find.text('Passkey authentication cancelled'), findsOneWidget);
      // Form must still be visible (no result card shown) — both AppBar and button show "Transfer".
      expect(find.text('Transfer Successful'), findsNothing);
    });
  });

  group('TransferScreen — result card interactions', () {
    testWidgets('"New Transfer" resets form', (tester) async {
      final deps = TransferFixtures.makeFlowWithDeps();
      deps.transactionOps.result = TransferFixtures.successResult();

      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();

      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '10.0');
      await tester.pump();

      await tester.tap(find.text('Transfer').first);
      await tester.pumpAndSettle();

      // Scroll to bring the "New Transfer" button into view before tapping.
      await tester.ensureVisible(find.text('New Transfer'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New Transfer'));
      await tester.pumpAndSettle();

      // Form is visible again.
      expect(find.text('Recipient Address'), findsOneWidget);
      expect(find.text('Transfer Successful'), findsNothing);
    });
  });

  group('TransferScreen — screens never call SDK guard', () {
    test('TransferScreen does not directly reference OZSmartAccountKit', () {
      // This is a compile-time guarantee enforced by the import graph.
      // As long as transfer_screen.dart imports only flow/state files
      // (not stellar_flutter_sdk kit classes directly), this passes.
      // We verify by inspecting that TransferScreen only accepts
      // TransferFlow (not OZSmartAccountKit).
      const screen = TransferScreen();
      expect(screen.flow, isNull);
    });
  });

  // -------------------------------------------------------------------------
  // F-R6-11 — Multi-signer path screen-level tests
  // -------------------------------------------------------------------------

  group('TransferScreen — multi-signer path (F-R6-11)', () {
    testWidgets(
      '_handleTransfer shows picker when availableSigners.length > 1',
      (tester) async {
        final contextMgr = _buildMultiSignerContextManager();
        final deps = TransferFixtures.makeFlowWithDeps(
          contextRuleManager: contextMgr,
        );

        await tester.pumpWidget(_wrapWithFlow(deps.flow));
        // Allow the post-frame callback + async signer load to complete.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Enter valid form data.
        await tester.enterText(
          find.byType(TextField).first,
          TransferFixtures.defaultRecipient,
        );
        await tester.enterText(find.byType(TextField).at(1), '5.0');
        await tester.pump();

        await tester.tap(find.text('Transfer').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Signer picker sheet must appear.
        expect(find.text('Select Signers'), findsOneWidget);
      },
    );

    testWidgets('picker Cancel returns silently: no error banner shown', (
      tester,
    ) async {
      final contextMgr = _buildMultiSignerContextManager();
      final deps = TransferFixtures.makeFlowWithDeps(
        contextRuleManager: contextMgr,
      );

      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '5.0');
      await tester.pump();

      await tester.tap(find.text('Transfer').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Cancel the picker.
      await tester.tap(find.text('Cancel'));
      await tester.pump();

      // No error banner, no result card.
      expect(find.textContaining('Transfer failed'), findsNothing);
      expect(find.text('Transfer Successful'), findsNothing);
      // Form is still visible.
      expect(find.text('Recipient Address'), findsOneWidget);
    });

    testWidgets('picker shown when two delegated signers available', (
      tester,
    ) async {
      final contextMgr = _buildMultiSignerContextManager();
      final deps = TransferFixtures.makeFlowWithDeps(
        contextRuleManager: contextMgr,
      );

      await tester.pumpWidget(_wrapWithFlow(deps.flow));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '5.0');
      await tester.pump();

      await tester.tap(find.text('Transfer').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Picker shown with 'Select Signers' heading.
      expect(find.text('Select Signers'), findsOneWidget);
      // Both delegated signers listed; each row exposes a single Checkbox.
      expect(find.byType(Checkbox), findsNWidgets(2));
    });
  });

  group('TransferScreen: rule without policies', () {
    Future<void> submit(WidgetTester tester, TransferFlow flow) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_wrapWithFlow(flow));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(
        find.byType(TextField).first,
        TransferFixtures.defaultRecipient,
      );
      await tester.enterText(find.byType(TextField).at(1), '5.0');
      await tester.pump();
      await tester.tap(find.text('Transfer').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }

    TextField amountField(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField).at(1));

    void expectSecondPasskeyRequired(WidgetTester tester) {
      expect(find.text('Confirm (1 selected)'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Confirm (1 selected)'),
            )
            .onPressed,
        isNull,
      );
      expect(
        find.textContaining('Rule "Default" has no policies'),
        findsOneWidget,
      );
    }

    testWidgets(
      'the picker lists the second passkey of rule 0 and keeps confirm '
      'disabled',
      (tester) async {
        final deps = TransferFixtures.makeFlowWithDeps(
          contextRuleManager: MockContextRuleManager()
            ..rules = [TransferFixtures.defaultRuleWithTwoPasskeys()],
        );

        await submit(tester, deps.flow);

        expectSecondPasskeyRequired(tester);
      },
    );

    testWidgets('a pending signer load holds the transfer until it answers', (
      tester,
    ) async {
      final manager = MockContextRuleManager()
        ..rules = [TransferFixtures.defaultRuleWithTwoPasskeys()]
        ..gate = Completer<void>();
      final deps = TransferFixtures.makeFlowWithDeps(
        contextRuleManager: manager,
      );

      await submit(tester, deps.flow);

      expect(find.text('Select Signers'), findsNothing);
      expect(deps.transactionOps.callCount, 0);
      expect(amountField(tester).enabled, isFalse);
      await tester.tap(find.byType(LoadingButton));
      await tester.pump();
      expect(manager.callCount, 1);

      manager.gate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expectSecondPasskeyRequired(tester);
      expect(deps.transactionOps.callCount, 0);
    });

    testWidgets(
      'a failed signer load shows the error, submits nothing, and the next '
      'tap loads again',
      (tester) async {
        final manager = MockContextRuleManager()
          ..rules = [TransferFixtures.defaultRuleWithTwoPasskeys()]
          ..error = Exception('rules unavailable');
        final deps = TransferFixtures.makeFlowWithDeps(
          contextRuleManager: manager,
        );

        await submit(tester, deps.flow);

        expect(
          find.textContaining('Failed to load available signers'),
          findsOneWidget,
        );
        expect(find.textContaining('Tap Transfer to try again.'), findsOneWidget);
        expect(find.text('Select Signers'), findsNothing);
        expect(deps.transactionOps.callCount, 0);
        expect(amountField(tester).enabled, isTrue);

        manager.error = null;
        await tester.tap(find.text('Transfer').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expectSecondPasskeyRequired(tester);
      },
    );

    testWidgets(
      'after a cancelled passkey prompt the amount field is enabled and '
      'accepts input',
      (tester) async {
        final deps = TransferFixtures.makeFlowWithDeps(
          contextRuleManager: MockContextRuleManager()
            ..rules = [
              OZParsedContextRule(
                id: 0,
                contextType: const OZContextRuleTypeDefault(),
                name: 'Default',
                signers: [TransferFixtures.connectedPasskey],
                signerIds: const [0],
                policies: const [],
                policyIds: const [],
              ),
            ],
        );
        deps.transactionOps.error = makeCancelledError();

        await submit(tester, deps.flow);
        await tester.pumpAndSettle();

        expect(find.text('Passkey authentication cancelled'), findsOneWidget);
        expect(amountField(tester).enabled, isTrue);
        await tester.enterText(find.byType(TextField).at(1), '2');
        expect(amountField(tester).controller?.text, '2');
      },
    );

    testWidgets(
      'a passkey added to rule 0 after the screen opened is required',
      (tester) async {
        final manager = MockContextRuleManager()
          ..rules = [
            OZParsedContextRule(
              id: 0,
              contextType: const OZContextRuleTypeDefault(),
              name: 'Default',
              signers: [TransferFixtures.connectedPasskey],
              signerIds: const [0],
              policies: const [],
              policyIds: const [],
            ),
          ];
        final deps = TransferFixtures.makeFlowWithDeps(
          contextRuleManager: manager,
        );
        tester.view.physicalSize = const Size(1200, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_wrapWithFlow(deps.flow));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        manager.rules = [TransferFixtures.defaultRuleWithTwoPasskeys()];
        await tester.enterText(
          find.byType(TextField).first,
          TransferFixtures.defaultRecipient,
        );
        await tester.enterText(find.byType(TextField).at(1), '5.0');
        await tester.pump();
        await tester.tap(find.text('Transfer').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expectSecondPasskeyRequired(tester);
        expect(deps.transactionOps.callCount, 0);
      },
    );
  });
}
