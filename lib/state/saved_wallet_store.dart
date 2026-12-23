/// The app's own copy of a wallet's passkey credential and contract.
library;

import 'package:shared_preferences/shared_preferences.dart';

import '../util/error_utils.dart';
import '../util/format_utils.dart';

/// One key holds both values, so they are written and removed as a whole.
const String _kSavedWalletKey = 'saved_wallet';

typedef SavedWallet = ({String credentialId, String contractId});

/// Keeps one [SavedWallet]. A write or removal that the platform answers with
/// false throws a [DemoError]; a platform exception passes unchanged.
abstract interface class SavedWalletStore {
  Future<SavedWallet?> read();

  Future<void> write(SavedWallet wallet);

  Future<void> remove();
}

final class SharedPreferencesSavedWalletStore implements SavedWalletStore {
  const SharedPreferencesSavedWalletStore();

  @override
  Future<SavedWallet?> read() async {
    final prefs = await SharedPreferences.getInstance();
    return switch (prefs.getStringList(_kSavedWalletKey)) {
      [final credentialId, final contractId]
          when credentialId.isNotEmpty && contractId.isNotEmpty =>
        (credentialId: credentialId, contractId: contractId),
      _ => null,
    };
  }

  @override
  Future<void> write(SavedWallet wallet) async {
    final prefs = await SharedPreferences.getInstance();
    final stored = await prefs.setStringList(_kSavedWalletKey, [
      wallet.credentialId,
      wallet.contractId,
    ]);
    if (!stored) {
      throw DemoError(
        message:
            'Could not save wallet ${truncateAddress(wallet.contractId)} on '
            'this device.',
        category: DemoErrorCategory.unexpected,
      );
    }
  }

  @override
  Future<void> remove() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_kSavedWalletKey)) {
      throw const DemoError(
        message: 'Could not remove the saved wallet from this device.',
        category: DemoErrorCategory.unexpected,
      );
    }
  }
}
