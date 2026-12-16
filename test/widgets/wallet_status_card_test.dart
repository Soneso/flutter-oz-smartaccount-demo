/// Widget tests for [WalletStatusCard].
///
/// Verifies the connected dashboard card:
/// - Address rows, truncation, and Copy snackbar text.
/// - A wallet opened by address shows "Passkey: none" and the unverified
///   note in place of the credential row.
/// - Balance section, Refresh button, navigation grid, and Disconnect always
///   render when connected.
/// - Undeployed warning / Deploy Now never appear on the dashboard card.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/widgets/wallet_status_card.dart';

// ---------------------------------------------------------------------------
// Test helpers
// ---------------------------------------------------------------------------

WalletConnectionState _connected({
  String contractId =
      'CDUMMYCONTRACT000000000000000000000000000000000000000000',
  String? credentialId = 'cred123',
  String? xlmBalance = '10.0',
  String? demoBalance,
}) {
  return WalletConnectionState(
    isConnected: true,
    contractId: contractId,
    credentialId: credentialId,
    xlmBalance: xlmBalance,
    demoTokenBalance: demoBalance,
  );
}

Widget _wrap(WalletConnectionState state) {
  final container = ProviderContainer(
    overrides: [
      demoStateProvider.overrideWith(() => _FixedDemoStateNotifier(state)),
    ],
  );
  addTearDown(container.dispose);

  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: ThemeData.light(useMaterial3: true),
      home: Scaffold(
        body: SingleChildScrollView(
          child: WalletStatusCard(
            onRefresh: () async {},
            onDisconnect: () async {},
          ),
        ),
      ),
    ),
  );
}

class _FixedDemoStateNotifier extends DemoStateNotifier {
  _FixedDemoStateNotifier(this._fixed);
  final WalletConnectionState _fixed;

  @override
  WalletConnectionState build() => _fixed;
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('WalletStatusCard — card header', () {
    testWidgets('shows "Wallet Status" title', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.text('Wallet Status'), findsOneWidget);
    });
  });

  group('WalletStatusCard — address rows', () {
    testWidgets('shows "Contract Address:" label', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.text('Contract Address:'), findsOneWidget);
    });

    testWidgets('a passkey connection shows "Credential ID:" without the '
        'opened-by-address rows', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.text('Credential ID:'), findsOneWidget);
      expect(find.text('cred123'), findsOneWidget);
      expect(find.text('Passkey:'), findsNothing);
      expect(find.textContaining('not verified'), findsNothing);
    });

    testWidgets('a wallet opened by address shows "Passkey: none, opened by '
        'address" and the note in place of the credential row', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_connected(credentialId: null)));
      expect(find.text('Credential ID:'), findsNothing);
      expect(find.text('Passkey:'), findsOneWidget);
      expect(find.text('none, opened by address'), findsOneWidget);
      expect(
        find.text(
          'Opened by its address and not verified. Check the address. '
          'Every action asks for its signers.',
        ),
        findsOneWidget,
      );
      expect(find.text('Contract Address:'), findsOneWidget);
      expect(find.byTooltip('Copy contract address'), findsOneWidget);
    });

    testWidgets('shows Copy contract address icon button', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.byTooltip('Copy contract address'), findsOneWidget);
    });

    testWidgets('tapping Copy shows "Contract address copied" snackbar', (
      tester,
    ) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') return null;
            if (call.method == 'Clipboard.getData') return {'text': ''};
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(_wrap(_connected()));
      await tester.tap(find.byTooltip('Copy contract address'));
      await tester.pumpAndSettle();
      expect(find.text('Contract address copied'), findsOneWidget);
    });
  });

  group('WalletStatusCard: connected dashboard', () {
    testWidgets('shows balance section', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.text('Balance:'), findsOneWidget);
    });

    testWidgets('shows Refresh balances icon button', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.byTooltip('Refresh balances'), findsOneWidget);
    });

    testWidgets('shows XLM balance when provided', (tester) async {
      await tester.pumpWidget(_wrap(_connected(xlmBalance: '42.5')));
      expect(find.text('42.5 XLM'), findsOneWidget);
    });

    testWidgets('shows "Loading..." when xlmBalance is null', (tester) async {
      await tester.pumpWidget(_wrap(_connected(xlmBalance: null)));
      expect(find.text('Loading... XLM'), findsOneWidget);
    });

    testWidgets('navigation grid is always present when connected', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(_connected(xlmBalance: null)));
      expect(find.text('Context Rules'), findsOneWidget);
      expect(find.text('Transfer'), findsOneWidget);
      expect(find.text('Approve'), findsOneWidget);
      expect(find.text('Account Signers'), findsOneWidget);
    });

    testWidgets('undeployed warning and Deploy Now are always absent', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(_connected(credentialId: null, xlmBalance: null)),
      );
      expect(find.text('Wallet Not Deployed'), findsNothing);
      expect(find.text('Deploy Now'), findsNothing);
      expect(find.textContaining('not been deployed'), findsNothing);
      expect(find.text('Balance:'), findsOneWidget);
      expect(find.text('Context Rules'), findsOneWidget);
    });

    testWidgets('shows outlined Disconnect button', (tester) async {
      await tester.pumpWidget(_wrap(_connected()));
      expect(find.text('Disconnect'), findsOneWidget);
    });
  });
}
