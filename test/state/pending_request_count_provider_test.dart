/// Unit tests for [pendingRequestCountProvider] — the inbox bell badge count.
///
/// Covers initial zero value, account-scoped refresh, error preservation,
/// immediate reset on contract change/disconnect without a mounted dashboard,
/// same-contract preservation, and stale-write rejection across switch,
/// disconnect, and A -> B -> A transitions.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_account_demo/services/coordination_client.dart';
import 'package:smart_account_demo/state/coordination_client_provider.dart';
import 'package:smart_account_demo/state/demo_state.dart';
import 'package:smart_account_demo/state/pending_request_count_provider.dart';

import '../flows/approval_inbox_test_support.dart';

const String _accountA = fixtureSmartAccount;
const String _accountB = fixtureTarget;

/// A [CoordinationClient] whose [listPending] completes on a test-controlled
/// [Completer] queue so tests can interleave account changes mid-flight.
final class _ControlledCoordinationClient implements CoordinationClient {
  final List<Completer<List<CoordinationRequest>>> pendingCompleters =
      <Completer<List<CoordinationRequest>>>[];
  int listCount = 0;

  @override
  Future<List<CoordinationRequest>> listPending() {
    listCount++;
    final completer = Completer<List<CoordinationRequest>>();
    pendingCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<CoordinationRequest> getRequest(String id) =>
      throw UnimplementedError();

  @override
  Future<CoordinationRequest> approve(
    String id, {
    required String resultHash,
  }) => throw UnimplementedError();

  @override
  Future<CoordinationRequest> reject(String id, {String? note}) =>
      throw UnimplementedError();

  @override
  Future<void> close() async {}
}

ProviderContainer _container(
  CoordinationClient client, {
  String? account = _accountA,
  String? credentialId = 'cred-a',
}) {
  final container = ProviderContainer(
    overrides: [coordinationClientProvider.overrideWithValue(client)],
  );
  addTearDown(container.dispose);
  if (account != null) {
    container
        .read(demoStateProvider.notifier)
        .applyConnection(account, credentialId);
  }
  return container;
}

void main() {
  test('starts at zero so no badge is shown', () {
    final container = _container(FakeCoordinationClient());
    expect(container.read(pendingRequestCountProvider), 0);
  });

  test(
    'refresh reflects the number of pending escalations for the account',
    () async {
      final fake = FakeCoordinationClient(
        pending: <CoordinationRequest>[
          buildRequest(id: 'a'),
          buildRequest(id: 'b'),
          buildRequest(id: 'c'),
        ],
      );
      final container = _container(fake);

      await container.read(pendingRequestCountProvider.notifier).refresh();

      expect(container.read(pendingRequestCountProvider), 3);
    },
  );

  test('refresh counts only escalations for the connected account', () async {
    final fake = FakeCoordinationClient(
      pending: <CoordinationRequest>[
        buildRequest(id: 'mine'),
        buildRequest(id: 'other', smartAccount: _accountB),
      ],
    );
    final container = _container(fake);

    await container.read(pendingRequestCountProvider.notifier).refresh();

    expect(container.read(pendingRequestCountProvider), 1);
  });

  test('refresh is zero when disconnected (no account to scope to)', () async {
    final fake = FakeCoordinationClient(
      pending: <CoordinationRequest>[buildRequest(id: 'a')],
    );
    final container = _container(fake, account: null);

    await container.read(pendingRequestCountProvider.notifier).refresh();

    expect(container.read(pendingRequestCountProvider), 0);
  });

  test('a failed refresh leaves the previous count in place', () async {
    final fake = FakeCoordinationClient(
      pending: <CoordinationRequest>[buildRequest(id: 'a')],
    );
    final container = _container(fake);

    await container.read(pendingRequestCountProvider.notifier).refresh();
    expect(container.read(pendingRequestCountProvider), 1);

    fake.listError = const CoordinationException('down');
    await container.read(pendingRequestCountProvider.notifier).refresh();
    expect(container.read(pendingRequestCountProvider), 1);
  });

  test('set updates the badge without a network call', () {
    final fake = FakeCoordinationClient(
      pending: <CoordinationRequest>[
        buildRequest(id: 'a'),
        buildRequest(id: 'b'),
      ],
    );
    final container = _container(fake);

    container.read(pendingRequestCountProvider.notifier).set(5);

    expect(container.read(pendingRequestCountProvider), 5);
    expect(fake.listCount, 0);
  });

  test('set clamps negative values to zero', () {
    final container = _container(FakeCoordinationClient());
    container.read(pendingRequestCountProvider.notifier).set(-3);
    expect(container.read(pendingRequestCountProvider), 0);
  });

  test('reset returns the badge to zero', () {
    final container = _container(FakeCoordinationClient());
    final notifier = container.read(pendingRequestCountProvider.notifier);

    notifier.set(4);
    expect(container.read(pendingRequestCountProvider), 4);

    notifier.reset();
    expect(container.read(pendingRequestCountProvider), 0);
  });

  group('account-scoped reset and stale-write rejection', () {
    test('resets immediately on contract switch and disconnect without a '
        'mounted dashboard, and preserves count for the same contract', () {
      final container = _container(FakeCoordinationClient());
      final demo = container.read(demoStateProvider.notifier);
      final badge = container.read(pendingRequestCountProvider.notifier);

      badge.set(4);
      expect(container.read(pendingRequestCountProvider), 4);

      // Same contract with updated credential preserves the badge.
      demo.applyConnection(_accountA, 'cred-a-updated');
      expect(container.read(pendingRequestCountProvider), 4);

      // Switching to another contract resets immediately without any UI mounted.
      demo.applyConnection(_accountB, 'cred-b');
      expect(container.read(pendingRequestCountProvider), 0);

      badge.set(2);
      expect(container.read(pendingRequestCountProvider), 2);

      // Disconnect resets immediately.
      demo.applyConnection(null, null);
      expect(container.read(pendingRequestCountProvider), 0);
    });

    test(
      'rejects stale in-flight refresh after switching from A to B',
      () async {
        final client = _ControlledCoordinationClient();
        final container = _container(client);
        final demo = container.read(demoStateProvider.notifier);
        final badge = container.read(pendingRequestCountProvider.notifier);

        final refreshA = badge.refresh();
        expect(client.pendingCompleters, hasLength(1));

        // Switch to B while A's fetch is still in flight.
        demo.applyConnection(_accountB, 'cred-b');
        expect(container.read(pendingRequestCountProvider), 0);

        // A's stale fetch resolves with items for both A and B.
        client.pendingCompleters.single.complete(<CoordinationRequest>[
          buildRequest(id: 'a1'),
          buildRequest(id: 'b1', smartAccount: _accountB),
          buildRequest(id: 'b2', smartAccount: _accountB),
        ]);
        await refreshA;

        // Rejected: must not write A's count or tag A's fetch as B's count.
        expect(container.read(pendingRequestCountProvider), 0);
      },
    );

    test('rejects stale in-flight refresh after disconnect', () async {
      final client = _ControlledCoordinationClient();
      final container = _container(client);
      final demo = container.read(demoStateProvider.notifier);
      final badge = container.read(pendingRequestCountProvider.notifier);

      final refreshA = badge.refresh();
      demo.applyConnection(null, null);

      client.pendingCompleters.single.complete(<CoordinationRequest>[
        buildRequest(id: 'a1'),
      ]);
      await refreshA;

      expect(container.read(pendingRequestCountProvider), 0);
    });

    test(
      'rejects stale in-flight refresh across an A -> B -> A transition',
      () async {
        final client = _ControlledCoordinationClient();
        final container = _container(client);
        final demo = container.read(demoStateProvider.notifier);
        final badge = container.read(pendingRequestCountProvider.notifier);

        // Start refresh on A (generation 1).
        final staleRefreshA = badge.refresh();
        expect(client.pendingCompleters, hasLength(1));

        // Switch A -> B (gen 2) -> A (gen 3).
        demo.applyConnection(_accountB, 'cred-b');
        demo.applyConnection(_accountA, 'cred-a');
        expect(container.read(pendingRequestCountProvider), 0);

        // Stale generation-1 fetch completes with 3 items for A.
        client.pendingCompleters.single.complete(<CoordinationRequest>[
          buildRequest(id: 'a1'),
          buildRequest(id: 'a2'),
          buildRequest(id: 'a3'),
        ]);
        await staleRefreshA;

        // Generation changed (1 -> 3), so stale write is rejected.
        expect(container.read(pendingRequestCountProvider), 0);
      },
    );

    test('rejects stale scoped set() after A -> B -> A transition', () {
      final container = _container(FakeCoordinationClient());
      final demo = container.read(demoStateProvider.notifier);
      final badge = container.read(pendingRequestCountProvider.notifier);

      final staleScope = demo.currentState.connectionScope;
      demo.applyConnection(_accountB, 'cred-b');
      demo.applyConnection(_accountA, 'cred-a');

      badge.set(7, scope: staleScope);
      expect(container.read(pendingRequestCountProvider), 0);
    });
  });
}
