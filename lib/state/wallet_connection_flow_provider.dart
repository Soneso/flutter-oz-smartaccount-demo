/// Riverpod provider for the [WalletConnectionFlow] of the main screen.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../flows/wallet_connection_flow.dart';
import 'activity_log_state.dart';
import 'demo_state.dart';
import 'main_screen_flow_provider.dart';

/// Built at the first read and kept, so read it only once the kit is present.
final walletConnectionFlowProvider = Provider<WalletConnectionFlow?>((ref) {
  return buildWalletConnectionFlow(
    demoState: ref.read(demoStateProvider.notifier),
    activityLog: ref.read(activityLogProvider.notifier),
    mainScreenFlow: ref.read(mainScreenFlowProvider),
  );
});
