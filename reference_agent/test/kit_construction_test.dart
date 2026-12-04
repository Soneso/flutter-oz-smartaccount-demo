// Copyright 2026 Soneso. Reference agent for the OZ smart-account demo.
//
// Proves the agent compiles and builds against the Stellar Flutter SDK in the
// chosen run mechanism: an OZSmartAccountKit is constructed headlessly under
// `flutter test`, with in-memory storage, no WebAuthn provider, explicit
// accepted builds / auth digest schemes, and the agent's Ed25519 adapter,
// exactly as the production agent wires it. No network is touched.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:reference_agent/reference_agent.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const String _currentHash =
    'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1';
const String _legacyHash =
    '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28';
// SDK built-in stellar-accounts 0.7.3 hash (known to the SDK digest table).
const String _sdkKnownAdditionalHash =
    '203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f';
const String _unknownHash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

void main() {
  group('buildAgentAcceptedWasmHashes', () {
    test(
      'returns the two demo builds for the default hash without duplication',
      () {
        expect(
          buildAgentAcceptedWasmHashes(AgentDefaults.accountWasmHash),
          equals(<String>[_currentHash, _legacyHash]),
        );
      },
    );

    test('lowercases an uppercase legacy hash without duplicating it', () {
      expect(
        buildAgentAcceptedWasmHashes(_legacyHash.toUpperCase()),
        equals(<String>[_currentHash, _legacyHash]),
      );
    });

    test('prepends a custom hash in lowercase before the defaults', () {
      expect(
        buildAgentAcceptedWasmHashes(_sdkKnownAdditionalHash.toUpperCase()),
        equals(<String>[_sdkKnownAdditionalHash, _currentHash, _legacyHash]),
      );
    });
  });

  group('buildAgentKitConfig', () {
    test('defaults accept the current v0.8.0 and legacy v0.7.0 builds', () {
      final config = buildAgentKitConfig(const AgentConfig());

      expect(
        config.acceptedWasmHashes,
        equals(<String>[_currentHash, _legacyHash]),
      );
      expect(
        config.authDigestSchemes,
        equals(<String, OZAuthDigestScheme>{
          _legacyHash: OZAuthDigestScheme.legacyConcat,
        }),
      );
      expect(config.useUpgradedAuth, isFalse);
      expect(config.useUpgradedAuthForWalletSigners, isFalse);
    });

    test('uppercase legacy hash does not duplicate in resolved config', () {
      final config = buildAgentKitConfig(
        AgentConfig(accountWasmHash: _legacyHash.toUpperCase()),
      );

      expect(
        config.acceptedWasmHashes,
        equals(<String>[_currentHash, _legacyHash]),
      );
    });

    test('known additional hash is accepted first in resolved config', () {
      final config = buildAgentKitConfig(
        AgentConfig(accountWasmHash: _sdkKnownAdditionalHash.toUpperCase()),
      );

      expect(
        config.acceptedWasmHashes,
        equals(<String>[_sdkKnownAdditionalHash, _currentHash, _legacyHash]),
      );
    });

    test(
      'unknown hash without a digest mapping fails with authDigestSchemes',
      () {
        expect(
          () => buildAgentKitConfig(
            const AgentConfig(accountWasmHash: _unknownHash),
          ),
          throwsA(
            isA<SmartAccountConfigurationException>().having(
              (e) => e.message,
              'message',
              contains('authDigestSchemes'),
            ),
          ),
        );
      },
    );
  });

  test(
    'kit constructs headlessly with in-memory storage and Ed25519 adapter',
    () {
      final adapter = AgentEd25519SignerAdapter();
      final config = buildAgentKitConfig(
        const AgentConfig(),
        signerAdapter: adapter,
      );

      final kit = OZSmartAccountKit.create(config: config);
      addTearDown(() async => kit.close());

      // The kit is constructed but not connected (no passkey, no session).
      expect(kit.isConnected, isFalse);
      expect(kit.contractId, isNull);
      // The unified external-signer manager is available immediately.
      expect(kit.externalSigners, isNotNull);
      // The adapter is wired in and registers/clears the agent keypair.
      final keypair = KeyPair.random();
      adapter.add(AgentDefaults.ed25519VerifierAddress, keypair);
      expect(
        adapter.canSignFor(
          AgentDefaults.ed25519VerifierAddress,
          Uint8List.fromList(keypair.publicKey),
        ),
        isTrue,
      );
      adapter.clearAll();
      expect(
        adapter.canSignFor(
          AgentDefaults.ed25519VerifierAddress,
          Uint8List.fromList(keypair.publicKey),
        ),
        isFalse,
      );
    },
  );

  test(
    'agent Ed25519 adapter signs the auth digest with the registered key',
    () async {
      final adapter = AgentEd25519SignerAdapter();
      final keypair = KeyPair.random();
      adapter.add(AgentDefaults.ed25519VerifierAddress, keypair);

      final digest = Uint8List.fromList(List<int>.generate(32, (i) => i));
      final signature = await adapter.signAuthDigest(
        digest,
        Uint8List.fromList(keypair.publicKey),
      );

      expect(signature, hasLength(64));
      // The signature verifies against the registered public key.
      expect(keypair.verify(digest, signature), isTrue);
    },
  );

  test('adapter rejects a public-only keypair', () {
    final adapter = AgentEd25519SignerAdapter();
    final publicOnly = KeyPair.fromAccountId(KeyPair.random().accountId);
    expect(
      () => adapter.add(AgentDefaults.ed25519VerifierAddress, publicOnly),
      throwsA(isA<ArgumentError>()),
    );
  });
}
