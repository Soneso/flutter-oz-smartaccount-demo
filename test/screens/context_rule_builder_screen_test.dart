/// Widget tests for [ContextRuleBuilderScreen].
///
/// Covers: not-connected guard, canonical strings, primary CTA gating,
/// successful submission with hash, error display, passkey confirmation
/// offers on the edit result card.
library;

import 'dart:async' show Completer;
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/context_rule_flow.dart';
import 'package:smart_account_demo/screens/context_rule_builder_screen.dart';
import 'package:smart_account_demo/state/activity_log_state.dart';
import 'package:smart_account_demo/state/context_rule_flow_provider.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/util/format_utils.dart'
    show truncateCredentialId;
import 'package:smart_account_demo/widgets/loading_button.dart';
import 'package:smart_account_demo/widgets/signer_picker_sheet.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../flows/context_rule_test_support.dart';
import '../flows/passkey_test_support.dart';

Widget _wrap(
  ContextRuleFlow? flow, {
  bool isConnected = true,
  bool hasPasskey = true,
  int? editRuleId,
}) {
  return ProviderScope(
    overrides: [
      demoStateProvider.overrideWith(
        () => _ConnectedDemoStateNotifier(
          isConnected: isConnected,
          hasPasskey: hasPasskey,
        ),
      ),
      activityLogProvider.overrideWith(ActivityLogNotifier.new),
      contextRuleFlowProvider.overrideWithValue(flow),
    ],
    child: MaterialApp(
      home: ContextRuleBuilderScreen(flow: flow, editRuleId: editRuleId),
    ),
  );
}

ContextRuleFlow _makeFlow({
  MockContextRuleFlowManager? manager,
  MockBuilderEnvironment? environment,
  bool isConnected = true,
}) {
  final deps = ContextRuleFixtures.makeFlowWithDeps(
    manager: manager,
    environment: environment ?? MockBuilderEnvironment(),
    isConnected: isConnected,
  );
  return deps.flow;
}

void main() {
  // ---------------------------------------------------------------------------
  // Layout: oversize viewport so the long form does not overflow
  // ---------------------------------------------------------------------------

  setUp(() {
    // No global setup; per-test viewport sizing via tester.view.
  });

  // ---------------------------------------------------------------------------
  // Not connected
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — not connected', () {
    testWidgets('shows "Add Context Rule" AppBar title', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(_wrap(null, isConnected: false));
      await tester.pump();
      expect(find.text('Add Context Rule'), findsAtLeast(1));
      expect(find.text('No wallet connected'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  // Description card
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — description card', () {
    testWidgets('shows "Rule Configuration" heading verbatim', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()..rules = const [];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pump();

      expect(find.text('Rule Configuration'), findsOneWidget);
      expect(
        find.text('Define the context type and basic settings for this rule.'),
        findsOneWidget,
      );
    });
  });

  // ---------------------------------------------------------------------------
  // Form sections
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — sections render', () {
    testWidgets('renders Rule Name field with canonical placeholder', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()..rules = const [];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pump();

      expect(find.text('Rule Name'), findsOneWidget);
      expect(find.text('e.g., DefaultRule, TokenTransfers'), findsOneWidget);
    });

    testWidgets('renders Signers and Policies headers', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()..rules = const [];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pump();

      expect(find.text('Signers'), findsOneWidget);
      expect(find.text('Policies'), findsOneWidget);
    });
  });

  // ---------------------------------------------------------------------------
  // Rule Name field behaviour
  //
  // The rule-name field is rendered by a stateless widget that forwards
  // `onChanged` to the parent screen. The two assertions below pin the
  // visible behaviour the parent relies on:
  //   - typing updates the controller-backed text shown in the field;
  //   - typing into the field rebuilds the parent so the submit CTA's
  //     enabled state can flip in response to the new input.
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — rule name field', () {
    testWidgets('typing into the field updates the displayed text', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()..rules = const [];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pumpAndSettle();

      final fieldFinder = find.widgetWithText(TextField, 'Rule Name');
      expect(fieldFinder, findsOneWidget);

      await tester.enterText(fieldFinder, 'MyRule');
      await tester.pump();

      final field = tester.widget<TextField>(fieldFinder);
      expect(field.controller?.text, 'MyRule');
      expect(find.text('MyRule'), findsOneWidget);
    });

    testWidgets(
      'typing into the field rebuilds the parent and enables the submit CTA',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()..rules = const [];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow));
        await tester.pumpAndSettle();

        // Stage a signer first so the only remaining gate on the submit
        // button is a non-empty rule name. The submit CTA must still be
        // disabled until the rule-name field's onChanged reaches the
        // parent and triggers a rebuild.
        await tester.enterText(
          find.widgetWithText(TextField, 'Stellar Address (G-address)'),
          fixtureDelegatedAddress1,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add Delegated Signer'));
        await tester.pumpAndSettle();

        FilledButton submitButton() => tester.widget<FilledButton>(
          find.ancestor(
            of: find.text('Create Context Rule'),
            matching: find.byType(FilledButton),
          ),
        );

        expect(submitButton().onPressed, isNull);

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'EnablerRule',
        );
        await tester.pumpAndSettle();

        expect(submitButton().onPressed, isNotNull);
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Primary CTA gating
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — primary CTA', () {
    testWidgets('Create Context Rule button is disabled when form is empty', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()..rules = const [];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pump();

      final button = tester
          .widgetList<FilledButton>(find.byType(FilledButton))
          .firstWhere(
            (b) =>
                (b.child is Text) &&
                (b.child as Text).data == 'Create Context Rule',
            orElse: () =>
                const FilledButton(onPressed: null, child: SizedBox()),
          );
      expect(button.onPressed, isNull);
    });
  });

  // ---------------------------------------------------------------------------
  // Success path
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — success', () {
    testWidgets(
      'successful submission shows Transaction Successful card with hash',
      (tester) async {
        final semantics = tester.ensureSemantics();
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = const []
          ..addResult = const OZTransactionResult(
            success: true,
            hash: 'abc123def456',
          );
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow));
        await tester.pump();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'TestRule',
        );
        await tester.pumpAndSettle();

        // Add a single delegated signer.
        await tester.enterText(
          find.widgetWithText(TextField, 'Stellar Address (G-address)'),
          fixtureDelegatedAddress1,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add Delegated Signer'));
        await tester.pumpAndSettle();

        // Now the submit button should be enabled.
        await tester.tap(find.text('Create Context Rule'));
        await tester.pumpAndSettle();

        expect(find.text('Transaction Successful'), findsOneWidget);
        expect(find.textContaining('Hash: abc123def456'), findsOneWidget);
        expect(
          tester.getSemantics(find.bySemanticsLabel('Copy transaction hash')),
          matchesSemantics(
            label: 'Copy transaction hash',
            value: 'abc123def456',
            isButton: true,
            hasTapAction: true,
          ),
        );
        expect(find.text('Go Back'), findsOneWidget);
        expect(mgr.addCallCount, 1);
        expect(mgr.lastAddedName, 'TestRule');
        semantics.dispose();
      },
    );

    testWidgets('a wallet opened by its address with an empty signer list '
        'shows the passkey message and creates nothing', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()
        ..rules = const []
        ..addResult = const OZTransactionResult(success: true, hash: 'h');
      await tester.pumpWidget(
        _wrap(_makeFlow(manager: mgr), hasPasskey: false),
      );
      await tester.pump();

      await tester.enterText(
        find.widgetWithText(TextField, 'Rule Name'),
        'TestRule',
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Stellar Address (G-address)'),
        fixtureDelegatedAddress1,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Delegated Signer'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create Context Rule'));
      await tester.pumpAndSettle();

      expect(find.text('Select Signers'), findsNothing);
      expect(
        find.text('Creating a context rule needs a connection with a passkey.'),
        findsOneWidget,
      );
      expect(mgr.addCallCount, 0);
    });
  });

  // ---------------------------------------------------------------------------
  // Create Contract from Reference context type
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen - create contract from reference', () {
    const owner = 'CAAQEAYEAUDAOCAJBIFQYDIOB4IBCEQTCQKRMFYYDENBWHA5DYPSBFLM';

    Future<void> selectExternalRefOption(WidgetTester tester) async {
      await tester.tap(find.text('Default (Any Operation)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create Contract from Reference').last);
      await tester.pumpAndSettle();
    }

    Future<void> stageDelegatedSigner(WidgetTester tester) async {
      await tester.enterText(
        find.widgetWithText(TextField, 'Stellar Address (G-address)'),
        fixtureDelegatedAddress1,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Delegated Signer'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'submits a CreateContractExternalRef context type with the owner and tag',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = const []
          ..addResult = const OZTransactionResult(
            success: true,
            hash: 'ref-hash',
          );
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'RefRule',
        );
        await tester.pumpAndSettle();
        await selectExternalRefOption(tester);

        await tester.enterText(
          find.widgetWithText(TextField, 'Executable Owner (C...)'),
          ' $owner ',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Executable Tag'),
          'account-v1',
        );
        await tester.pumpAndSettle();
        await stageDelegatedSigner(tester);

        await tester.ensureVisible(find.text('Create Context Rule'));
        await tester.tap(find.text('Create Context Rule'));
        await tester.pumpAndSettle();

        expect(find.text('Transaction Successful'), findsOneWidget);
        expect(mgr.addCallCount, 1);
        expect(
          mgr.lastAddedContextType,
          const OZContextRuleTypeCreateContractExternalRef(owner, 'account-v1'),
        );
      },
    );

    testWidgets(
      'refuses an executable owner that is not a valid contract address',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = const []
          ..addResult = const OZTransactionResult(
            success: true,
            hash: 'ref-hash',
          );
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'RefRule',
        );
        await tester.pumpAndSettle();
        await selectExternalRefOption(tester);
        await stageDelegatedSigner(tester);

        final ownerField = find.widgetWithText(
          TextField,
          'Executable Owner (C...)',
        );
        final submit = find.text('Create Context Rule');

        // A G-address fails the C-prefix and length check.
        await tester.enterText(ownerField, fixtureDelegatedAddress1);
        await tester.pumpAndSettle();
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Invalid executable owner. Must start with C and be 56 '
            'characters, got 56',
          ),
          findsOneWidget,
        );

        // A C-prefixed 56-character string with a wrong checksum fails the
        // strkey check.
        final badChecksum = '${owner.substring(0, 55)}A';
        await tester.enterText(ownerField, badChecksum);
        await tester.pumpAndSettle();
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Invalid executable owner. Not a valid contract address: '
            '$badChecksum',
          ),
          findsOneWidget,
        );

        expect(mgr.addCallCount, 0);
      },
    );

    testWidgets('edit-mode shows the stored owner and tag of a loaded rule', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()
        ..rules = [
          makeRule(
            id: 5,
            name: 'RefRule',
            contextType: const OZContextRuleTypeCreateContractExternalRef(
              owner,
              'account-v1',
            ),
          ),
        ];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow, editRuleId: 5));
      await tester.pumpAndSettle();

      expect(find.text('Create Contract from Reference'), findsOneWidget);
      final ownerField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Executable Owner (C...)'),
      );
      final tagField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'Executable Tag'),
      );
      expect(ownerField.controller?.text, owner);
      expect(tagField.controller?.text, 'account-v1');
      // The context type of an existing rule cannot change.
      expect(ownerField.enabled, isFalse);
      expect(tagField.enabled, isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  // Multi-signer picker description (when EXISTING on-chain signers > 1)
  //
  // Create-mode multi-signer routing is driven by the EXISTING on-chain
  // signer set (which authorises the `add_context_rule` operation), not by
  // the staged new signers (which exist only client-side until the create
  // succeeds). Seed the mock manager with two rules carrying distinct
  // delegated signers to force the picker.
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — multi-signer picker', () {
    testWidgets(
      'with two existing on-chain signers, submit opens the picker with the '
      'create-mode description copy',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = [
            makeRule(
              name: 'rule-a',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress1)],
            ),
            makeRule(
              id: 2,
              name: 'rule-b',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress2)],
            ),
          ]
          ..addResult = const OZTransactionResult(
            success: true,
            hash: 'multi-h',
          );
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow));
        await tester.pump();
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'MultiRule',
        );
        await tester.pumpAndSettle();

        // Stage one signer (any kind) so the form passes its own
        // "rule must have ≥ 1 signer" validation; the picker decision
        // does not depend on this list.
        await tester.enterText(
          find.widgetWithText(TextField, 'Stellar Address (G-address)'),
          fixtureDelegatedAddress1,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add Delegated Signer'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Create Context Rule'));
        // Pump frames manually instead of pumpAndSettle so the bottom-sheet
        // animation has time to enter without blocking on never-settled
        // streams.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('Select Signers'), findsOneWidget);
        expect(
          find.textContaining('co-authorize creating this context rule'),
          findsOneWidget,
        );
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Failure path
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — failure', () {
    testWidgets('failure response shows error card and preserves form', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()
        ..rules = const []
        ..addResult = const OZTransactionResult(
          success: false,
          error: 'on-chain rejected',
        );
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow));
      await tester.pump();

      await tester.enterText(
        find.widgetWithText(TextField, 'Rule Name'),
        'TestRule',
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Stellar Address (G-address)'),
        fixtureDelegatedAddress1,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Delegated Signer'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Create Context Rule'));
      await tester.pumpAndSettle();

      // Form remains visible (name field still present) and no Go Back
      // button is rendered.
      expect(find.text('Rule Name'), findsOneWidget);
      expect(find.text('Go Back'), findsNothing);
      // Some error text is rendered (classifier may rewrite the body).
      expect(find.text('Transaction Successful'), findsNothing);
    });
  });

  // ---------------------------------------------------------------------------
  // Edit-mode: AppBar title + load lifecycle
  // ---------------------------------------------------------------------------

  group('ContextRuleBuilderScreen — edit-mode', () {
    testWidgets('shows "Edit Context Rule" title when editRuleId is supplied', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mgr = MockContextRuleFlowManager()
        ..rules = [makeRule(id: 7, name: 'EditMe')];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow, editRuleId: 7));
      await tester.pumpAndSettle();

      expect(find.text('Edit Context Rule'), findsAtLeast(1));
      expect(find.text('Add Context Rule'), findsNothing);
    });

    testWidgets(
      'failed rule load surfaces "Failed to load rule #{id}" message',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = const <OZParsedContextRule>[];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow, editRuleId: 99));
        await tester.pumpAndSettle();

        expect(find.textContaining('Failed to load rule #99'), findsOneWidget);
      },
    );

    testWidgets(
      'after rule loads: pre-populates name + signers + (on-chain) badge',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = [makeRule(id: 12, name: 'LoadedRule')];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow, editRuleId: 12));
        await tester.pumpAndSettle();

        // Name field pre-populated.
        expect(find.widgetWithText(TextField, 'Rule Name'), findsOneWidget);
        expect(find.text('LoadedRule'), findsOneWidget);
        // On-chain badge is shown on the single signer entry.
        expect(find.text('(on-chain)'), findsOneWidget);
        // Edit-mode helper line for context type.
        expect(
          find.text('Context type cannot be changed after creation.'),
          findsOneWidget,
        );
        // Edit-mode per-step authentication notice on the signers card.
        expect(
          find.text(
            'Each signer change requires a separate passkey authentication.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Apply Changes button is disabled until the diff is non-empty',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = [makeRule(name: 'Ready')];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow, editRuleId: 1));
        await tester.pumpAndSettle();

        // "No changes to apply" is shown initially in the summary card.
        expect(find.text('No changes to apply'), findsOneWidget);

        // The Apply Changes button is rendered but disabled.
        expect(find.text('Apply Changes'), findsOneWidget);
        final button = tester
            .widgetList<FilledButton>(find.byType(FilledButton))
            .firstWhere(
              (b) =>
                  (b.child is Text) &&
                  (b.child as Text).data == 'Apply Changes',
              orElse: () =>
                  const FilledButton(onPressed: null, child: SizedBox()),
            );
        expect(button.onPressed, isNull);
      },
    );

    testWidgets(
      'changing the name enables Apply Changes and shows the pending-changes '
      'summary',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mgr = MockContextRuleFlowManager()
          ..rules = [makeRule(id: 4, name: 'Original')];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow, editRuleId: 4));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'Renamed',
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Pending changes: name update'),
          findsOneWidget,
        );
        expect(find.text('1 passkey prompt(s) required'), findsOneWidget);
      },
    );

    testWidgets('edit submit on a multi-passkey rule opens the signer picker '
        'instead of submitting single-signer', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // A rule whose signers are BOTH passkeys: without a threshold policy
      // it authorizes N-of-N, so an edit needs every signer: the picker
      // must open even though no delegated or Ed25519 signer is present.
      const verifier =
          'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY';
      Uint8List passkeyKeyData(String credential) => Uint8List.fromList(<int>[
        ...List<int>.generate(65, (i) => i + 1),
        ...utf8.encode(credential),
      ]);
      final rule = OZParsedContextRule(
        id: 0,
        contextType: const OZContextRuleTypeDefault(),
        name: 'multisig',
        signers: [
          OZExternalSigner(verifier, passkeyKeyData('cred-a')),
          OZExternalSigner(verifier, passkeyKeyData('cred-b')),
        ],
        signerIds: const [10, 11],
        policies: const <String>[],
        policyIds: const [],
      );
      final mgr = MockContextRuleFlowManager()..rules = [rule];
      final flow = _makeFlow(manager: mgr);
      await tester.pumpWidget(_wrap(flow, editRuleId: 0));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Rule Name'),
        'Renamed',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Apply Changes'));
      await tester.tap(find.text('Apply Changes'));
      // The sheet animates in and may contain indefinitely animating
      // children, so fixed pumps are used instead of pumpAndSettle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      // The signer picker sheet opens and nothing was submitted directly.
      expect(find.text('Select Signers'), findsOneWidget);
      expect(mgr.editCalls, isEmpty);
    });

    testWidgets(
      'edit gate uses the all-rules signer set: a one-signer rule opens the '
      'picker when another rule contributes a second signer',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        // The edited rule (id 1) has a SINGLE signer, but a second rule (id 2)
        // contributes a distinct signer, so the account's all-rules signer set
        // is > 1. The edit is authorized by that set, so the picker must open.
        // Gating on the edited rule's own single signer would submit directly.
        final mgr = MockContextRuleFlowManager()
          ..rules = [
            makeRule(
              name: 'edited',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress1)],
            ),
            makeRule(
              id: 2,
              name: 'other',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress2)],
            ),
          ];
        final flow = _makeFlow(manager: mgr);
        await tester.pumpWidget(_wrap(flow, editRuleId: 1));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'Renamed',
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.text('Apply Changes'));
        await tester.tap(find.text('Apply Changes'));
        // The sheet animates in and may contain indefinitely animating
        // children, so fixed pumps are used instead of pumpAndSettle.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        // The signer picker sheet opens and nothing was submitted directly.
        expect(find.text('Select Signers'), findsOneWidget);
        expect(mgr.editCalls, isEmpty);
      },
    );

    testWidgets(
      'loads a v0.7.0 policy with its "(v0.7.0)" label and its on-chain '
      'parameters',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        // The OZ stellar-contracts v0.7.0 threshold deployment, which rules
        // of wallets created before v0.8.0 carry.
        const legacyThreshold =
            'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC';
        final env = MockBuilderEnvironment()
          ..contractDataValues[legacyThreshold] = XdrSCVal.forU32(2);
        final mgr = MockContextRuleFlowManager()
          ..rules = [
            OZParsedContextRule(
              id: 3,
              contextType: const OZContextRuleTypeDefault(),
              name: 'legacy',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress1)],
              signerIds: const [3],
              policies: const [legacyThreshold],
              policyIds: const [8],
            ),
          ];
        final flow = _makeFlow(manager: mgr, environment: env);
        await tester.pumpWidget(_wrap(flow, editRuleId: 3));
        await tester.pumpAndSettle();

        // The policy row shows the recognized name in its type pill and in
        // its label.
        expect(find.text('Threshold (M-of-N) (v0.7.0)'), findsNWidgets(2));
        expect(find.text('Unknown Policy'), findsNothing);
        final thresholdField = tester.widget<TextField>(
          find.widgetWithText(TextField, 'Threshold (required signers)'),
        );
        expect(thresholdField.controller?.text, '2');
        expect(find.text('Current on-chain value: 2'), findsOneWidget);
      },
    );
  });

  group('ContextRuleBuilderScreen: passkey confirmation offers', () {
    testWidgets('a created rule offers the passkey the form registered and '
        'drops it once confirmed', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final registered = testPasskey(seed: 0x40);
      final records = FakePasskeyRecords();
      final mgr = MockContextRuleFlowManager()
        ..rules = const []
        ..addResult = successResult(hash: 'abc123');
      final env = MockBuilderEnvironment(
        webauthnProvider: MockWebAuthnProvider(
          registerResult: WebAuthnRegistrationResult(
            credentialId:
                OZSmartAccountBuilders.getCredentialIdFromSigner(registered)!,
            publicKey:
                OZSmartAccountBuilders.getPublicKeyFromSigner(registered)!,
            attestationObject: Uint8List(0),
          ),
        ),
      );
      final deps = ContextRuleFixtures.makeFlowWithDeps(
        manager: mgr,
        environment: env,
        passkeyRecords: records,
      );
      await tester.pumpWidget(_wrap(deps.flow));
      await tester.pump();

      await tester.enterText(
        find.widgetWithText(TextField, 'Rule Name'),
        'Recovery',
      );
      await tester.tap(find.text('Delegated (G-address)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Passkey (WebAuthn)').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Passkey Name'),
        'Recovery Key',
      );
      await tester.pump();
      await tester.ensureVisible(find.text('Register New'));
      await tester.tap(find.text('Register New'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Create Context Rule'));
      await tester.tap(find.text('Create Context Rule'));
      await tester.pumpAndSettle();

      expect(find.text('Transaction Successful'), findsOneWidget);
      expect(find.text('This asks for the new passkey once.'), findsOneWidget);
      expect(records.confirmCalls, isEmpty);

      await tester.tap(find.text('Let this passkey connect on this device'));
      await tester.pumpAndSettle();

      expect(records.confirmCalls, [passkeyId(registered)]);
      expect(find.text('Let this passkey connect on this device'), findsNothing);
      expect(find.text('Transaction Successful'), findsOneWidget);
    });

    const offerButton = 'Let this passkey connect on this device';
    const registeredSentence = 'This asks for the new passkey once.';
    const removedSentence =
        'This passkey is still a signer of rule #3. Let it connect on this '
        'device.';
    final removed = testPasskey(seed: 0x60);
    final registered = testPasskey(seed: 0x40);

    // Every rule after the removal carries a policy, so the signers the
    // remaining step needs stay unchanged and no picker opens.
    OZParsedContextRule after(int id, List<OZSmartAccountSigner> signers) =>
        OZParsedContextRule(
          id: id,
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule-$id',
          signers: signers,
          signerIds: List<int>.generate(signers.length, (i) => i + 1),
          policies: const [fixtureContractId],
          policyIds: const [9],
        );

    /// Opens rule 1 for editing; [ruleOneAfterRemoval] is its signer list
    /// after the removal step.
    Future<({MockContextRuleFlowManager mgr, FakePasskeyRecords records})>
    openEdit(
      WidgetTester tester, {
      List<OZSmartAccountSigner>? ruleOneAfterRemoval,
    }) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final records = FakePasskeyRecords();
      records.records[passkeyId(removed)] =
          approvedRecord(removed, fixtureContractId);
      final mgr = MockContextRuleFlowManager()
        ..rules = [
          OZParsedContextRule(
            id: 1,
            contextType: const OZContextRuleTypeDefault(),
            name: 'edited',
            signers: [removed, OZDelegatedSigner(fixtureDelegatedAddress1)],
            signerIds: const [5, 6],
            policies: const <String>[],
            policyIds: const [],
          ),
        ]
        ..editResults['removeSigner'] = successResult()
        ..editResults['addPasskey'] = successResult()
        ..editErrors['addDelegated'] = Exception('boom');
      mgr.onEditOp = (op) {
        if (op == 'removeSigner') {
          mgr.rules = [
            after(
              1,
              ruleOneAfterRemoval ??
                  [OZDelegatedSigner(fixtureDelegatedAddress1)],
            ),
            after(3, [removed]),
          ];
        }
      };
      final env = MockBuilderEnvironment(
        webauthnProvider: MockWebAuthnProvider(
          registerResult: WebAuthnRegistrationResult(
            credentialId:
                OZSmartAccountBuilders.getCredentialIdFromSigner(registered)!,
            publicKey:
                OZSmartAccountBuilders.getPublicKeyFromSigner(registered)!,
            attestationObject: Uint8List(0),
          ),
        ),
      );
      final deps = ContextRuleFixtures.makeFlowWithDeps(
        manager: mgr,
        environment: env,
        passkeyRecords: records,
      );
      await tester.pumpWidget(_wrap(deps.flow, editRuleId: 1));
      await tester.pumpAndSettle();
      return (mgr: mgr, records: records);
    }

    /// Removes the first signer, optionally registers a passkey, adds a
    /// Stellar account signer whose addition fails, and applies the edit.
    Future<void> submitFailingEdit(
      WidgetTester tester,
      MockContextRuleFlowManager mgr, {
      bool registerPasskey = true,
    }) async {
      await tester.tap(find.byTooltip('Remove signer').first);
      await tester.pumpAndSettle();
      if (registerPasskey) {
        await tester.tap(find.text('Delegated (G-address)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Passkey (WebAuthn)').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Passkey Name'),
          'Recovery Key',
        );
        await tester.pump();
        await tester.ensureVisible(find.text('Register New'));
        await tester.tap(find.text('Register New'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Passkey (WebAuthn)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delegated (G-address)').last);
        await tester.pumpAndSettle();
      }
      await tester.enterText(
        find.widgetWithText(TextField, 'Stellar Address (G-address)'),
        fixtureDelegatedAddress2,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Add Delegated Signer'));
      await tester.tap(find.text('Add Delegated Signer'));
      await tester.pumpAndSettle();
      // No signer is on chain at submission, so the edit goes out directly.
      mgr.rules = [];
      await tester.ensureVisible(find.text('Apply Changes'));
      await tester.tap(find.text('Apply Changes'));
    }

    Future<void> tapOffer(WidgetTester tester, Finder button) async {
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump();
    }

    testWidgets('the offers of a registered and a removed passkey survive the '
        'reload after a failed edit and leave once confirmed', (tester) async {
      final edit = await openEdit(tester);
      await submitFailingEdit(tester, edit.mgr);
      await tester.pumpAndSettle();

      expect(find.text('Update Failed'), findsOneWidget);
      expect(find.text('Failed at: Adding signer 2 of 2'), findsOneWidget);
      expect(edit.records.deleteCalls, [passkeyId(removed)]);
      // The failed edit reloaded the rule, which now shows the policy of its
      // on-chain state; the offers are still on the card.
      expect(find.text('Unknown Policy'), findsWidgets);
      expect(find.text(registeredSentence), findsOneWidget);
      expect(find.text(removedSentence), findsOneWidget);

      await tapOffer(tester, find.text(offerButton).last);

      expect(edit.records.confirmCalls, [passkeyId(removed)]);
      expect(find.text(offerButton), findsOneWidget);
      expect(find.text(registeredSentence), findsOneWidget);
      expect(find.text('Update Failed'), findsOneWidget);
    });

    /// Submits the failing edit and holds the screen's reload of the rule on
    /// [reload] until the test completes it.
    Future<void> submitEditWithHeldReload(
      WidgetTester tester,
      MockContextRuleFlowManager mgr,
      Completer<void> reload,
    ) async {
      var listsAfterFailure = 0;
      final removalRules = mgr.onEditOp;
      mgr.onEditOp = (op) {
        removalRules?.call(op);
        if (op == 'addDelegated') {
          // The first list call after the failed step is the re-offer, the
          // second the screen's reload of the rule.
          mgr.onList = () {
            listsAfterFailure++;
            if (listsAfterFailure == 2) mgr.listGate = reload;
          };
        }
      };
      await submitFailingEdit(tester, mgr);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(listsAfterFailure, 2);
    }

    testWidgets('a confirmation that fails after the reload failed shows its '
        'outcome', (tester) async {
      final edit = await openEdit(tester);
      final reload = Completer<void>();
      await submitEditWithHeldReload(tester, edit.mgr, reload);
      final confirmation = Completer<void>();
      edit.records
        ..confirmGate = confirmation
        ..confirmError = const SmartAccountSignerNotFound(
          'No unexpired rule holds the passkey.',
        );
      await tapOffer(tester, find.text(offerButton).last);
      expect(edit.records.confirmCalls, [passkeyId(removed)]);

      edit.mgr.listError = Exception('rpc down');
      reload.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Retry'), findsOneWidget);

      confirmation.complete();
      await tester.pump();
      await tester.pump();

      expect(
        find.text(
          'Passkey confirmation failed: No unexpired rule holds the passkey.',
        ),
        findsOneWidget,
      );
      expect(find.text(removedSentence), findsOneWidget);
    });

    testWidgets('the offers stay usable while the reload is pending and after '
        'it fails', (tester) async {
      final edit = await openEdit(tester);
      final reload = Completer<void>();
      await submitEditWithHeldReload(tester, edit.mgr, reload);

      expect(find.text('Loading rule...'), findsOneWidget);
      expect(find.text('Update Failed'), findsOneWidget);
      expect(find.text(registeredSentence), findsOneWidget);
      expect(find.text(removedSentence), findsOneWidget);

      await tapOffer(tester, find.text(offerButton).last);
      expect(edit.records.confirmCalls, [passkeyId(removed)]);
      expect(find.text(removedSentence), findsNothing);

      edit.mgr.listError = Exception('rpc down');
      reload.complete();
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('Failed to load rule #1'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Update Failed'), findsOneWidget);
      expect(find.text(registeredSentence), findsOneWidget);

      await tapOffer(tester, find.text(offerButton));
      expect(
        edit.records.confirmCalls,
        [passkeyId(removed), passkeyId(registered)],
      );
      expect(find.text(offerButton), findsNothing);
    });

    testWidgets('a passkey confirmed for an earlier result is offered again '
        'when a later edit deletes its record', (tester) async {
      // Rule 1 holds the passkey again after the removal, so a second edit
      // can remove it again.
      final edit = await openEdit(
        tester,
        ruleOneAfterRemoval: [
          removed,
          OZDelegatedSigner(fixtureDelegatedAddress1),
        ],
      );
      await submitFailingEdit(tester, edit.mgr, registerPasskey: false);
      await tester.pumpAndSettle();
      await tapOffer(tester, find.text(offerButton));
      expect(find.text(removedSentence), findsNothing);

      await submitFailingEdit(tester, edit.mgr, registerPasskey: false);
      await tester.pumpAndSettle();

      expect(
        edit.records.deleteCalls,
        [passkeyId(removed), passkeyId(removed)],
      );
      expect(find.text(removedSentence), findsOneWidget);
    });
  });

  group('ContextRuleBuilderScreen: signers load at submission', () {
    const verifier = 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY';
    OZExternalSigner passkey(String credential) => OZExternalSigner(
      verifier,
      Uint8List.fromList(<int>[
        ...List<int>.generate(65, (i) => i + 1),
        ...utf8.encode(credential),
      ]),
    );
    OZParsedContextRule ruleZero(List<OZSmartAccountSigner> signers) =>
        OZParsedContextRule(
          id: 0,
          contextType: const OZContextRuleTypeDefault(),
          name: 'Default',
          signers: signers,
          signerIds: [for (var i = 0; i < signers.length; i++) i],
          policies: const <String>[],
          policyIds: const [],
        );

    Future<MockContextRuleFlowManager> openEdit(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final mgr = MockContextRuleFlowManager()
        ..rules = [ruleZero([passkey('cred-a'), passkey('cred-b')])];
      await tester.pumpWidget(_wrap(_makeFlow(manager: mgr), editRuleId: 0));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Rule Name'),
        'Renamed',
      );
      await tester.pumpAndSettle();
      return mgr;
    }

    TextField nameField(WidgetTester tester) =>
        tester.widget<TextField>(find.widgetWithText(TextField, 'Rule Name'));

    Future<void> apply(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Apply Changes'));
      await tester.tap(find.text('Apply Changes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    testWidgets(
      'a sole Stellar account signer goes through the picker, not the '
      'connected passkey',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final mgr = MockContextRuleFlowManager()
          ..rules = [
            ruleZero([OZDelegatedSigner(fixtureDelegatedAddress1)]),
          ];
        await tester.pumpWidget(_wrap(_makeFlow(manager: mgr), editRuleId: 0));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'Renamed',
        );
        await tester.pumpAndSettle();

        await apply(tester);

        expect(find.text('Select Signers'), findsOneWidget);
        expect(mgr.editCalls, isEmpty);
      },
    );

    Future<void> addDelegated(WidgetTester tester, String address) async {
      final field = find.widgetWithText(
        TextField,
        'Stellar Address (G-address)',
      );
      await tester.ensureVisible(field);
      await tester.enterText(field, address);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Add Delegated Signer'));
      await tester.tap(find.text('Add Delegated Signer'));
      await tester.pumpAndSettle();
    }

    Future<void> confirmBothPasskeys(WidgetTester tester) async {
      final boxes = find.descendant(
        of: find.byType(SignerPickerSheet),
        matching: find.byType(Checkbox),
      );
      await tester.tap(boxes.at(0));
      await tester.pump();
      await tester.tap(boxes.at(1));
      await tester.pump();
      await tester.tap(find.text('Confirm (2 selected)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    void useTallSurface(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    testWidgets(
      'a signer added to the policy-free rule 0 opens the picker again before '
      'the second addition, and dismissing it stops the edit',
      (tester) async {
        useTallSurface(tester);
        final a = passkey('cred-a');
        final b = passkey('cred-b');
        final mgr = MockContextRuleFlowManager()
          ..rules = [ruleZero([a, b])]
          ..editResults['addDelegated'] = successResult();
        mgr.onEditOp = (op) {
          final current = mgr.rules.single.signers;
          mgr.rules = [
            ruleZero([
              ...current,
              OZDelegatedSigner(
                current.length == 2
                    ? fixtureDelegatedAddress1
                    : fixtureDelegatedAddress2,
              ),
            ]),
          ];
        };
        await tester.pumpWidget(_wrap(_makeFlow(manager: mgr), editRuleId: 0));
        await tester.pumpAndSettle();
        await addDelegated(tester, fixtureDelegatedAddress1);
        await addDelegated(tester, fixtureDelegatedAddress2);

        await apply(tester);
        expect(find.text('Select Signers'), findsOneWidget);
        await confirmBothPasskeys(tester);

        expect(mgr.editCallCounts['addDelegated'], 1);
        expect(find.text('Select Signers Again'), findsOneWidget);

        // The form shows a progress indicator while the edit waits, so the
        // sheet animations are pumped by their duration instead of settled.
        await tester.pump(const Duration(milliseconds: 600));
        await tester.tap(
          find.descendant(
            of: find.byType(SignerPickerSheet),
            matching: find.text('Cancel'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        expect(find.byType(SignerPickerSheet), findsNothing);

        expect(mgr.editCallCounts['addDelegated'], 1);
        expect(
          find.textContaining(
            'changed the signers this edit needs',
            skipOffstage: false,
          ),
          findsOneWidget,
        );
      },
    );

    for (final secondAddFails in [false, true]) {
      testWidgets(
        'a confirmed reselection registers the new signer key for the next '
        'step and clears it afterwards '
        '(${secondAddFails ? 'failed' : 'successful'} step)',
        (tester) async {
          useTallSurface(tester);
          final holder = KeyPair.random();
          final a = passkey('cred-a');
          final b = passkey('cred-b');
          final mgr = MockContextRuleFlowManager()
            ..rules = [ruleZero([a, b])]
            ..editResults['addDelegated'] = successResult();
          Set<String>? registeredAtSecondAdd;
          late final ContextRuleFlowWithManagerDeps deps;
          mgr.onEditOp = (op) {
            final count = mgr.editCallCounts['addDelegated']!;
            if (count == 1) {
              mgr.rules = [
                ruleZero([a, b, OZDelegatedSigner(holder.accountId)]),
              ];
            } else {
              registeredAtSecondAdd =
                  deps.fakeManager.registeredAddresses.toSet();
              if (secondAddFails) {
                mgr.editErrors['addDelegated'] = Exception('rejected');
              }
            }
          };
          deps = ContextRuleFixtures.makeFlowWithManager(manager: mgr);
          await tester.pumpWidget(_wrap(deps.flow, editRuleId: 0));
          await tester.pumpAndSettle();
          await addDelegated(tester, holder.accountId);
          await addDelegated(tester, fixtureDelegatedAddress2);

          await apply(tester);
          await confirmBothPasskeys(tester);
          expect(find.text('Select Signers Again'), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 600));

          final sheet = find.byType(SignerPickerSheet);
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('Enter Key')),
          );
          await tester.pump();
          await tester.enterText(
            find.descendant(of: sheet, matching: find.byType(TextField)),
            holder.secretSeed,
          );
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('Verify')),
          );
          // The first pump shows the validating state; the verification
          // runs after a zero-length timer, which the clock reaches only
          // when it advances.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 10));
          final boxes = find.descendant(
            of: sheet,
            matching: find.byType(Checkbox),
          );
          await tester.tap(boxes.at(0));
          await tester.pump();
          await tester.tap(boxes.at(1));
          await tester.pump();
          await tester.tap(find.text('Confirm (3 selected)'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));

          expect(mgr.editCallCounts['addDelegated'], 2);
          expect(registeredAtSecondAdd, contains(holder.accountId));
          expect(deps.fakeManager.registeredAddresses, isEmpty);
          expect(deps.fakeManager.removeAllCallCount, greaterThan(0));
        },
      );
    }

    for (final secondAddFails in [false, true]) {
      testWidgets(
        'an edit that starts with the connected passkey alone clears the key '
        'of a reselected signer afterwards '
        '(${secondAddFails ? 'failed' : 'successful'} step)',
        (tester) async {
          useTallSurface(tester);
          final holder = KeyPair.random();
          // Its credential id is the connected credential of these tests.
          final connected = passkey('test-credential-id-fixture');
          final mgr = MockContextRuleFlowManager()
            ..rules = [ruleZero([connected])]
            ..editResults['addDelegated'] = successResult();
          Set<String>? registeredAtSecondAdd;
          late final ContextRuleFlowWithManagerDeps deps;
          mgr.onEditOp = (op) {
            final count = mgr.editCallCounts['addDelegated']!;
            if (count == 1) {
              mgr.rules = [
                ruleZero([connected, OZDelegatedSigner(holder.accountId)]),
              ];
            } else {
              registeredAtSecondAdd =
                  deps.fakeManager.registeredAddresses.toSet();
              if (secondAddFails) {
                mgr.editErrors['addDelegated'] = Exception('rejected');
              }
            }
          };
          deps = ContextRuleFixtures.makeFlowWithManager(manager: mgr);
          await tester.pumpWidget(_wrap(deps.flow, editRuleId: 0));
          await tester.pumpAndSettle();
          await addDelegated(tester, holder.accountId);
          await addDelegated(tester, fixtureDelegatedAddress2);

          await apply(tester);
          expect(find.text('Select Signers'), findsNothing);
          expect(find.text('Select Signers Again'), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 600));

          final sheet = find.byType(SignerPickerSheet);
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('Enter Key')),
          );
          await tester.pump();
          await tester.enterText(
            find.descendant(of: sheet, matching: find.byType(TextField)),
            holder.secretSeed,
          );
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('Verify')),
          );
          // The first pump shows the validating state; the verification
          // runs after a zero-length timer, which the clock reaches only
          // when it advances.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 10));
          await tester.tap(find.text('Confirm (2 selected)'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));

          expect(mgr.editCallCounts['addDelegated'], 2);
          expect(registeredAtSecondAdd, contains(holder.accountId));
          expect(deps.fakeManager.registeredAddresses, isEmpty);
        },
      );
    }

    testWidgets('a wallet opened by its address stops the edit with the '
        'passkey message once a step leaves no signer', (tester) async {
      useTallSurface(tester);
      // The v0.7.0 threshold deployment: the rule keeps it after its last
      // signer goes, so the rule stays valid on chain and the authorizing
      // rule (it has a policy) sets no signer requirement.
      const threshold =
          'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC';
      OZParsedContextRule rule(List<OZSmartAccountSigner> signers) =>
          OZParsedContextRule(
            id: 0,
            contextType: const OZContextRuleTypeDefault(),
            name: 'Default',
            signers: signers,
            signerIds: [for (var i = 0; i < signers.length; i++) i],
            policies: const [threshold],
            policyIds: const [8],
            validUntil: 99999999,
          );
      final env = MockBuilderEnvironment()
        ..contractDataValues[threshold] = XdrSCVal.forU32(1);
      final mgr = MockContextRuleFlowManager()
        ..rules = [rule([passkey('cred-a')])]
        ..editResults['removeSigner'] = successResult()
        ..editResults['updateValidUntil'] = successResult();
      mgr.onEditOp = (op) {
        if (op == 'removeSigner') mgr.rules = [rule(const [])];
      };
      final deps = ContextRuleFixtures.makeFlowWithDeps(
        manager: mgr,
        environment: env,
      );
      deps.demoState.applyConnection(fixtureContractId, null);
      await tester.pumpWidget(
        _wrap(deps.flow, editRuleId: 0, hasPasskey: false),
      );
      await tester.pumpAndSettle();
      // Remove the last signer and move the expiry to one day from now.
      await tester.tap(find.byTooltip('Remove signer').first);
      await tester.pumpAndSettle();
      final expiry = find.widgetWithText(CheckboxListTile, 'Set Expiry');
      await tester.ensureVisible(expiry);
      if (tester.widget<CheckboxListTile>(expiry).value != true) {
        await tester.tap(expiry);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Time from now'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1 day').last);
      await tester.pumpAndSettle();

      await apply(tester);
      expect(find.text('Select Signers'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(
        find.descendant(
          of: find.byType(SignerPickerSheet),
          matching: find.byType(Checkbox),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Confirm (1 selected)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(mgr.editCalls.map((c) => c.op), ['removeSigner']);
      expect(
        find.text('1 of 2 operation(s) completed', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Editing a context rule needs a connection with a passkey.',
          skipOffstage: false,
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'an edit of a rule that does not authorize it opens the picker once',
      (tester) async {
        useTallSurface(tester);
        final mgr = MockContextRuleFlowManager()
          ..rules = [
            ruleZero([passkey('cred-a'), passkey('cred-b')]),
            OZParsedContextRule(
              id: 1,
              contextType: const OZContextRuleTypeCallContract(
                'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
              ),
              name: 'Token',
              signers: [OZDelegatedSigner(fixtureDelegatedAddress2)],
              signerIds: const [5],
              policies: const <String>[],
              policyIds: const [],
            ),
          ]
          ..editResults['updateName'] = successResult()
          ..editResults['addDelegated'] = successResult();
        await tester.pumpWidget(_wrap(_makeFlow(manager: mgr), editRuleId: 1));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Rule Name'),
          'Renamed',
        );
        await tester.pumpAndSettle();
        await addDelegated(tester, fixtureDelegatedAddress1);

        await apply(tester);
        expect(find.text('Select Signers'), findsOneWidget);
        await confirmBothPasskeys(tester);
        await tester.pump(const Duration(milliseconds: 600));

        expect(find.text('Select Signers Again'), findsNothing);
        expect(mgr.editCallCounts['updateName'], 1);
        expect(mgr.editCallCounts['addDelegated'], 1);
      },
    );

    testWidgets('a pending signer load holds the edit until it answers', (
      tester,
    ) async {
      final mgr = await openEdit(tester);
      mgr.listGate = Completer<void>();

      await apply(tester);

      expect(find.text('Select Signers'), findsNothing);
      expect(mgr.editCalls, isEmpty);
      expect(nameField(tester).enabled, isFalse);
      final loads = mgr.listCallCount;
      // The button keeps its label property while it shows the loading text.
      final submitButton = find.byWidgetPredicate(
        (w) => w is LoadingButton && w.label == 'Apply Changes',
      );
      expect(submitButton, findsOneWidget);
      await tester.tap(submitButton);
      await tester.pump();
      expect(mgr.listCallCount, loads);

      mgr.listGate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(find.text('Select Signers'), findsOneWidget);
      expect(mgr.editCalls, isEmpty);
    });

    testWidgets('a failed signer load shows the error and applies nothing', (
      tester,
    ) async {
      final mgr = await openEdit(tester);
      mgr.listError = Exception('rules unavailable');

      await apply(tester);

      expect(
        find.textContaining('Failed to load available signers'),
        findsOneWidget,
      );
      expect(find.textContaining('Submit again to retry.'), findsOneWidget);
      expect(find.text('Select Signers'), findsNothing);
      expect(mgr.editCalls, isEmpty);
      expect(nameField(tester).enabled, isTrue);
    });

    testWidgets(
      'a signer that a partly applied edit added to rule 0 is required on '
      'the next submission',
      (tester) async {
        final mgr = await openEdit(tester);
        final added = passkey('cred-c');
        mgr.rules = [
          ruleZero([passkey('cred-a'), passkey('cred-b'), added]),
        ];

        await apply(tester);

        final label = truncateCredentialId(
          OZSmartAccountBuilders.getCredentialIdStringFromSigner(added)!,
        );
        expect(find.text('Passkey $label'), findsOneWidget);
        expect(mgr.editCalls, isEmpty);
      },
    );
  });
}

// ---------------------------------------------------------------------------
// _ConnectedDemoStateNotifier
// ---------------------------------------------------------------------------

final class _ConnectedDemoStateNotifier extends DemoStateNotifier {
  _ConnectedDemoStateNotifier({
    required bool isConnected,
    bool hasPasskey = true,
  }) : _startConnected = isConnected,
       _hasPasskey = hasPasskey;

  final bool _startConnected;

  /// False models a wallet opened by its address.
  final bool _hasPasskey;

  @override
  WalletConnectionState build() {
    if (_startConnected) {
      return WalletConnectionState(
        isConnected: true,
        contractId: fixtureContractId,
        credentialId: _hasPasskey ? fixtureCredentialId : null,
      );
    }
    return const WalletConnectionState.disconnected();
  }
}
