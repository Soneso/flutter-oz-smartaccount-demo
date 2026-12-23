# OpenZeppelin smart account demo for the Flutter Stellar SDK

A Flutter application for testing the OpenZeppelin smart-account support in the Flutter Stellar SDK with WebAuthn passkey authentication on Stellar testnet. The app covers wallet creation, token transfers, multi-signer authorization, on-chain context rule management, and an agent-signer flow that delegates scoped, spend-capped authority to an autonomous agent with human approval for over-limit calls.

The primary purpose of this app is to test and validate the SDK's smart-account support. It is not intended as a production application template.

## Features

The demo includes 10 screens:

### 1. Main Dashboard

Wallet status display with XLM and DEMO token balances, navigation to all other screens, activity log showing SDK operations in real time, balance refresh, and wallet disconnect.

### 2. Wallet Creation

Collects a username, registers a passkey with the platform's WebAuthn provider, deploys a smart account contract to testnet, funds the wallet with XLM from Friendbot, and mints 10,000 DEMO tokens. Displays the credential ID, contract address, transaction hash, and initial balances on completion. When the mint fails, the wallet is still created and the result shows "DEMO mint failed:" with the reason in place of a DEMO balance. With auto-deploy disabled, creation registers the passkey and signs deployment without submitting or connecting: an existing connection is preserved and a disconnected app stays disconnected. Deploy the pending wallet from its creation result or Connect Wallet -> Pending Deployments. A confirmed deployment with a later failure shows that error without a Deploy action.

### 3. Wallet Connection

At start the app restores the saved session without a passkey prompt; Create Wallet and Connect Wallet wait until the restore ends. If the saved session's wallet needs its passkey first, as after an update from an earlier version, the disconnected app offers it with Connect to Your Wallet in place of Create Wallet until the app connects to it with its passkey. After Disconnect the next start opens without a wallet. Every passkey connect checks that the wallet runs an accepted build (OpenZeppelin stellar-contracts v0.8.0 or v0.7.0; other wallets do not connect) and that a rule still holds the passkey, using this device's record or verifying the wallet's creation history. A record on this device is the approval the app stores when a passkey creates or connects to its wallet here, or after Confirm on this device. The Connect Wallet screen offers:
- **Connect with Passkey** -- choose a passkey; it opens the wallet the passkey created, or the wallet this device approved it for.
- **Open Wallet by Address** -- opens the wallet at the contract address you enter without a passkey. The app checks only that the address runs an accepted build, so check the address yourself. Every signing action asks which signers sign; approving inbox requests needs a connection with a passkey.
- **Pending Deployments** -- deploys credentials where the passkey was registered but on-chain deployment did not complete; a confirmed wallet is connected even if subsequent funding fails.

### 4. Transfer

Send XLM or DEMO tokens from the connected smart account to a G or C address other than the wallet itself. When the account has multiple signers (from context rules), a signer picker allows selecting which signers co-authorize the transaction. Supports both single-passkey and multi-signer transfer paths. Signing with a passkey signer triggers a WebAuthn authentication ceremony to sign the Soroban authorization entry.

### 5. Context Rules

Lists the account's authorization rules with IDs 0 to 24 (the scan limit `maxContextRuleScanId`). Each rule card shows its ID, name, context type (Default, CallContract, CreateContract, CreateContractExternalRef), signers, policies, and expiry. Supports expanding rules for detail view, removing rules (with a safety check preventing removal of the last rule), and navigating to the rule builder for creating or editing rules.

### 6. Context Rule Builder

Form for creating or editing a context rule. Configure the context type, rule name, optional expiry (as a ledger offset converted to an absolute ledger number), signers (passkey, delegated G-address, raw Ed25519), and policy contracts (threshold, spending limit, weighted threshold) with their parameters. In edit mode, you can rename the rule, change its expiry, add or remove signers, and add, remove, or modify policies. Edits use separate transactions, sometimes two per policy change; completed transactions remain after a failure. When an edit adds signers, the demo applies its policy and expiry changes only on the next edit: edit the rule again to apply them. The result card offers to let each passkey registered in that submission connect on this device. Removing a passkey signer or its rule removes its record on this device unless the passkey can still connect.

### 7. Account Signers

Displays the unique signers of the rules Context Rules lists, each with its type (passkey, delegated G-address, raw Ed25519), identifier, and the rules it belongs to. An added passkey without a record on this device, for example one added on another device, gets "Confirm on this device", which lets it connect here. The button needs a connection with a passkey that has a record here; it asks the added passkey once and sends no transaction.

### 8. Approve

Grants an allowance on the DEMO token to another address and reads the allowance back. This screen demonstrates an arbitrary contract call: unlike Transfer (which uses the dedicated transfer helper), Approve invokes the token's `approve` function through the generic contract-call path, with both single-signer and multi-signer support.

### 9. Delegate to an Agent

Opens from Context Rules (Delegate to Agent). Registers an autonomous agent as a scoped Ed25519 signer in a single context rule: one token contract, a spending cap per rolling ledger window, and an expiry. The agent can then sign calls to that token, up to the cap, until the rule expires. The result card shows the agent key, token contract, and transaction hash for the reference agent.

### 10. Approval Inbox

Opens from the dashboard bell, which counts pending requests. Lists the policy-rejected calls the agent escalated to the coordination server, scoped to the connected account. Each card shows the decoded call (recipient and on-chain amount) and lets the user approve or reject it; on approval, the owner's passkey signs the call and the agent learns the outcome. If the SDK cannot select one authorizing rule (error 7003), nothing is submitted and the request stays pending. The inbox signs with the owner's passkey only, so a rule without policies must hold only that passkey. "Retry report" appears when the call succeeded but notifying the agent failed: it resends the report without repeating the call. See [documentation/agent-flow.md](documentation/agent-flow.md) for the end-to-end runbook.

## Architecture

SDK integration starts in `lib/flows/`.

## Prerequisites

- Flutter `>=3.35.0`
- Dart SDK `>=3.8.0 <4.0.0`
- iOS: Xcode 15.0+, iOS 16.0+ deployment target
- Android: API 28+ (`minSdk = 28`) and Google Play services on the device or emulator for passkeys
- Web: a Flutter-supported browser with WebAuthn
- Passkey (WebAuthn) features require the Associated Domains / Digital Asset Links configuration in [PASSKEY_SETUP.md](PASSKEY_SETUP.md). The demo is preconfigured for the `soneso.com` relying party.

## Building and Running

### iOS simulator

```bash
flutter run -d "iPhone 16"
```

### Android emulator (API 28+)

```bash
flutter run -d emulator-5554
```

### Web (Chrome) for interactive development

```bash
flutter run -d chrome --dart-define=RP_ID=localhost
```

### Web dev server (release bundle)

```bash
# Start (RP_ID=localhost)
./tool/run_web_dev.sh
# Stop the background server
./tool/run_web_dev.sh stop
# Override RP ID
RP_ID=demo.example.com ./tool/run_web_dev.sh
```

The script builds a release bundle and serves it at `http://localhost:5173`; use that address, since `127.0.0.1` does not match the RP ID `localhost`. For the local agent flow, start it with `WEB_BUILD_MODE=debug`: a release build refuses the development coordination token and HTTP URL.

### Production web builds

The build command is:

```bash
flutter build web --release --pwa-strategy=none --dart-define=RP_ID=<your-rp-id>
```

Whoever hosts the output is responsible for serving Content-Security-Policy and Permissions-Policy response headers. See [PASSKEY_SETUP.md](PASSKEY_SETUP.md) for the recommended header values.

### Physical device signing

The iOS build does not pin an Apple Developer Team. To build or run on a physical iOS device, select your team in Xcode (Runner target → Signing & Capabilities → Team), or pass `DEVELOPMENT_TEAM=<id>` to `flutter build`.

## Passkey / WebAuthn Configuration

Passkeys are bound to a Relying Party (RP) ID. Each platform requires a domain association to link the app to the RP domain.

| Platform | Association Mechanism | Dev Configuration |
|----------|----------------------|-------------------|
| Web | Origin-based (automatic) | Use `localhost` locally; hosted origins may use a subdomain of the RP ID |
| Android | Digital Asset Links (`assetlinks.json`) | Requires a hosted domain |
| iOS | Associated Domains entitlement + `apple-app-site-association` | `?mode=developer` suffix (simulator / local device) |

Demo defaults:

- **RP ID**: `soneso.com` (`defaultRpId` in `lib/config/demo_config.dart`; override at build time with `--dart-define=RP_ID=<value>`)
- **RP name**: `Smart Account Kit Demo`
- **iOS entitlement**: `webcredentials:soneso.com?mode=developer` (keep it for Debug builds; remove it before a Release build, which a Podfile check otherwise fails)
- **AASA**: hosted at `https://soneso.com/.well-known/apple-app-site-association`

See [PASSKEY_SETUP.md](PASSKEY_SETUP.md) for full configuration including custom domain setup.

## Configuration

All configuration lives in `lib/config/demo_config.dart`.

| Setting | Description |
|---------|-------------|
| `rpcUrl` | Soroban RPC endpoint |
| `networkPassphrase` | Stellar testnet passphrase |
| `defaultRelayerUrl` | Relayer for fee-sponsored submission. Keep it configured: without it the demo cannot submit wallet deployments or wallet transactions (error 5003). |
| `defaultIndexerUrl` | Credential-to-contract lookup service. An empty string uses the SDK's default testnet indexer. |
| `defaultRpId` | WebAuthn Relying Party ID (`soneso.com`). Override with `--dart-define=RP_ID=<value>`. |
| `rpName` | Display name for passkey prompts |
| `reownProjectId` | Reown project ID for external-wallet connect on mobile; see [Reown Project ID](#reown-project-id). |
| `maxContextRuleScanId` | The SDK scans rule IDs from 0 up to one less than this value (default `25`: IDs 0 to 24) |
| `coordinationServerUrl` | Coordination server of the agent-signer flow (`http://localhost:8787`); override with `--dart-define=COORDINATION_URL`; to start it, see [documentation/agent-flow.md](documentation/agent-flow.md) |
| `coordinationToken` | Its access token; override with `--dart-define=COORDINATION_TOKEN` |

By default, the app and the reference agent accept the two pinned account hashes (v0.8.0 and v0.7.0); other wallets fail with `SmartAccountWalletCodeNotAccepted` (2005).

DEMO token settings (`demoToken*`) deploy and mint the test token; its admin seed is public on purpose, since the demo runs on testnet only.

The demo signs legacy `ADDRESS` authorization, not `ADDRESS_V2`, because the relayer it submits through does not parse the newer format yet and older wallet extensions sign only the legacy form.

## External Wallet Connection

The demo supports connecting an external Stellar wallet (Freighter) as a delegated signer, as an alternative to entering a secret key manually.

| Platform | Method | Requirement |
|----------|--------|-------------|
| Web | Freighter browser extension | Install from [freighter.app](https://www.freighter.app/) |
| iOS | WalletConnect v2 (Reown) | Freighter Mobile on the same device |
| Android | WalletConnect v2 (Reown) | Freighter Mobile on the same device |

- The app hides wallet connection buttons on simulators and emulators because WalletConnect requires the wallet app on a real device.

### Reown Project ID

External-wallet connect on mobile requires your own Reown (WalletConnect) project ID; the demo does not ship one. Register a free project ID at [cloud.reown.com](https://cloud.reown.com), add the bundle ID `com.soneso.stellar.smartaccount.demo.flutter` (one ID covers both iOS and Android) to its allowlist, and set `reownProjectId` in `lib/config/demo_config.dart`. While it is unset, mobile hides the connect and import-from-wallet UI; Freighter on web works without it.

### iOS App Group

On iOS, register the App Group `group.com.soneso.stellar.smartaccount.demo.flutter` at [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list/applicationGroup) and refresh the App Group capability in Xcode (Signing & Capabilities → App Groups → refresh).

## License

Copyright 2026 Soneso

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE).
