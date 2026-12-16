/// Widget tests for [EditSuccessCard].
///
/// Covers:
/// 1. Full-success variant renders "All Changes Applied", the hash list,
///    and the Done button.
/// 2. Partial-success variant renders "Partial Update", the auth-guard
///    message, and no Done button.
/// 3. Failure variant renders "Update Failed", the error message, the
///    failed-step descriptor, and no Done button.
/// 4. Passkey confirmation offers render on a failed result, run on tap,
///    and show a failed confirmation's message.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/flows/context_rule_builder_types.dart'
    show PasskeyConfirmOffer;
import 'package:smart_account_demo/flows/context_rule_edit_types.dart';
import 'package:smart_account_demo/util/format_utils.dart' show redactId;
import 'package:smart_account_demo/widgets/edit_success_card.dart';

Future<String?> _noConfirm(PasskeyConfirmOffer offer) =>
    throw StateError('No offer is shown.');

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  testWidgets('full success: title, hash list, Done button', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var doneTapped = false;
    const result = ContextRuleEditResult(
      success: true,
      completedOperations: 2,
      totalOperations: 2,
      partialDueToAuthGuard: false,
      authGuardMessage: null,
      error: null,
      failedStep: null,
      transactionHashes: ['hash-a', 'hash-b'],
    );
    await tester.pumpWidget(_wrap(EditSuccessCard(
      result: result,
      onDone: () => doneTapped = true,
      confirmOffers: const [],
      onConfirmOffer: _noConfirm,
    )));
    await tester.pump();

    expect(find.text('All Changes Applied'), findsOneWidget);
    expect(find.text('2 of 2 operation(s) completed'), findsOneWidget);
    expect(find.text('Transaction Hashes'), findsOneWidget);
    expect(find.text('hash-a'), findsOneWidget);
    expect(find.text('hash-b'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);

    await tester.tap(find.text('Done'));
    expect(doneTapped, isTrue);
  });

  testWidgets('full success: Done is its own tappable button node',
      (tester) async {
    final semantics = tester.ensureSemantics();
    var doneTapped = false;
    await tester.pumpWidget(_wrap(EditSuccessCard(
      result: const ContextRuleEditResult(
        success: true,
        completedOperations: 2,
        totalOperations: 2,
        partialDueToAuthGuard: false,
        authGuardMessage: null,
        error: null,
        failedStep: null,
        transactionHashes: ['hash-a', 'hash-b'],
      ),
      onDone: () => doneTapped = true,
      confirmOffers: const [],
      onConfirmOffer: _noConfirm,
    )));
    await tester.pump();

    final done = find.bySemanticsLabel('Done. Close edit context rule screen.');
    expect(
      tester.getSemantics(done),
      matchesSemantics(
        label: 'Done. Close edit context rule screen.',
        isButton: true,
        hasTapAction: true,
      ),
    );
    tester.semantics.tap(find.semantics.byLabel(
      'Done. Close edit context rule screen.',
    ));
    expect(doneTapped, isTrue);
    semantics.dispose();
  });

  testWidgets('partial success: blue card + auth-guard message + no Done',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const result = ContextRuleEditResult(
      success: true,
      completedOperations: 1,
      totalOperations: 3,
      partialDueToAuthGuard: true,
      authGuardMessage: 'Signers changed; reload and retry.',
      error: null,
      failedStep: null,
      transactionHashes: ['hash-a'],
    );
    await tester.pumpWidget(_wrap(EditSuccessCard(
      result: result,
      onDone: () {},
      confirmOffers: const [],
      onConfirmOffer: _noConfirm,
    )));
    await tester.pump();

    expect(find.text('Partial Update'), findsOneWidget);
    expect(find.text('1 of 3 operation(s) completed'), findsOneWidget);
    expect(find.text('Signers changed; reload and retry.'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
  });

  testWidgets('failure: red card + Failed at: step + no Done', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    const result = ContextRuleEditResult(
      success: false,
      completedOperations: 0,
      totalOperations: 2,
      partialDueToAuthGuard: false,
      authGuardMessage: null,
      error: 'rejected by contract',
      failedStep: 'Updating rule name',
    );
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_wrap(EditSuccessCard(
      result: result,
      onDone: () {},
      confirmOffers: const [],
      onConfirmOffer: _noConfirm,
    )));
    await tester.pump();

    expect(find.bySemanticsLabel(RegExp('rejected by contract')), findsOneWidget);
    semantics.dispose();
    expect(find.text('Update Failed'), findsOneWidget);
    expect(find.text('0 of 2 operation(s) completed'), findsOneWidget);
    expect(find.text('rejected by contract'), findsOneWidget);
    expect(find.text('Failed at: Updating rule name'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
  });

  testWidgets('offers: rows on a failed result run the confirmation and show '
      'its error', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const added = 'QEFCQ0RFRkdISUpLTE1OT1BRUlM';
    const removed = 'YGFiY2RlZmdoaWprbG1ub3BxcnM';
    final tapped = <PasskeyConfirmOffer>[];
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(_wrap(EditSuccessCard(
      result: const ContextRuleEditResult(
        success: false,
        completedOperations: 1,
        totalOperations: 2,
        partialDueToAuthGuard: false,
        authGuardMessage: null,
        error: 'boom',
        failedStep: 'Adding signer 2 of 2',
      ),
      onDone: () {},
      confirmOffers: const [
        PasskeyConfirmOffer(credentialId: added),
        PasskeyConfirmOffer(credentialId: removed, stillSignerOf: 3),
      ],
      onConfirmOffer: (offer) async {
        tapped.add(offer);
        return 'Passkey authentication cancelled';
      },
    )));
    await tester.pump();

    expect(find.text('This asks for the new passkey once.'), findsOneWidget);
    expect(
      find.text(
        'This passkey is still a signer of rule #3. Let it connect on this '
        'device.',
      ),
      findsOneWidget,
    );
    const button = 'Let this passkey connect on this device';
    expect(find.text(button), findsNWidgets(2));
    expect(
      find.bySemanticsLabel('Passkey ${redactId(removed)}\n$button'),
      findsOneWidget,
    );
    for (final node in find.text(button).evaluate()) {
      expect(
        tester.getSemantics(find.byWidget(node.widget)),
        matchesSemantics(
          label: button,
          isButton: true,
          hasTapAction: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
    }

    await tester.tap(find.text(button).last);
    await tester.pumpAndSettle();

    expect(tapped.map((o) => o.credentialId), [removed]);
    expect(find.text('Passkey authentication cancelled'), findsOneWidget);
    semantics.dispose();
  });
}
