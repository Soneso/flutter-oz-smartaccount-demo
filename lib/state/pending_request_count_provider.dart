/// Riverpod provider exposing the number of pending agent escalations.
///
/// Drives the badge on the main screen's approval-inbox bell.
/// [PendingRequestCountNotifier.refresh] is called when the main screen first
/// builds, after every approve/reject action in the inbox, on pull-to-refresh,
/// and on a short periodic tick the main screen runs while it is visible. The
/// provider itself owns no timer — the main screen owns the periodic refresh
/// and cancels it on dispose — so the provider never leaks a background poll.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'approval_inbox_flow_provider.dart';
import 'demo_state.dart';

/// Notifier holding the pending-escalation count for the inbox bell badge.
///
/// The initial value is `0` (no badge). Account-scoped independently of
/// dashboard mounting: any change to the connected contract (switch or
/// disconnect) immediately resets the badge to zero, while updates for the
/// same contract preserve it. Stale writes from in-flight fetches or inbox
/// actions whose captured [ConnectionScope] no longer matches the current
/// connection are rejected.
///
/// A failed refresh (for example when the coordination server is unreachable)
/// leaves the previous count in place rather than flashing the badge to zero,
/// so a transient outage does not hide escalations the user has already seen.
class PendingRequestCountNotifier extends Notifier<int> {
  @override
  int build() {
    ref.listen<ConnectionScope>(
      demoStateProvider.select((s) => s.connectionScope),
      (previous, next) {
        if (previous?.contractId != next.contractId ||
            next.contractId == null ||
            previous?.generation != next.generation) {
          state = 0;
        }
      },
    );
    return 0;
  }

  /// Reloads the pending count from the coordination server for the currently
  /// connected account.
  ///
  /// Captures the current [ConnectionScope] before awaiting the network call
  /// and discards the result if the account changed or disconnected while the
  /// request was in flight (including an A -> B -> A transition). Swallows all
  /// failures: the badge is a best-effort hint and must never surface an error.
  Future<void> refresh() async {
    final scope = ref.read(demoStateProvider).connectionScope;
    final account = scope.contractId;
    if (account == null) {
      set(0, scope: scope);
      return;
    }
    final int count;
    try {
      count = await ref
          .read(approvalInboxFlowProvider)
          .pendingCountForAccount(account);
    } catch (_) {
      return;
    }
    set(count, scope: scope);
  }

  /// Sets the badge to [count] directly, without a network call.
  ///
  /// Callers that already hold the account-scoped pending length (for example
  /// the inbox screen right after loading or resolving a request) pass the
  /// [scope] captured before their asynchronous work so stale writes after an
  /// account switch or disconnect are rejected. Negative values are clamped to
  /// zero; when disconnected the badge stays at zero. Safe to call after the
  /// container is disposed.
  void set(int count, {ConnectionScope? scope}) {
    try {
      final currentScope = ref.read(demoStateProvider).connectionScope;
      if (scope != null && scope != currentScope) {
        return;
      }
      if (currentScope.contractId == null) {
        state = 0;
        return;
      }
      state = count < 0 ? 0 : count;
    } catch (_) {
      // The provider container was disposed while the load was in flight
      // (for example a widget test tore down between pumps); ignore.
    }
  }

  /// Resets the badge to zero (no badge).
  ///
  /// Safe to call after the container is disposed.
  void reset() {
    try {
      state = 0;
    } catch (_) {
      // Container disposed; ignore.
    }
  }
}

/// Provider for the pending-escalation count.
final pendingRequestCountProvider =
    NotifierProvider<PendingRequestCountNotifier, int>(
      PendingRequestCountNotifier.new,
    );
