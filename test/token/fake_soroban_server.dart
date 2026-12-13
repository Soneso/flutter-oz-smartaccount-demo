/// Offline Soroban RPC answers for DemoTokenService mint tests.
library;

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Result of testnet transaction
/// 09cce7e2cc19ba797c88fc7fffc4ca1c4c9b3868f2608844a012e1e3f7f49518 (ledger
/// 6229840): tx_failed with the invoke host function code
/// insufficient_refundable_fee.
const String insufficientRefundableFeeXdr =
    'AAAAAAAADcv/////AAAAAQAAAAAAAAAY////+wAAAAA=';

/// Contract address that receives the minted DEMO in the tests.
const String fakeMintRecipient =
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';

/// Offline [SorobanServer] that answers the calls of one mint run. Each sent
/// transaction takes the next answer of [_outcomes] for all of its status
/// polls; without one it stays pending.
final class FakeSorobanServer extends SorobanServer {
  FakeSorobanServer(this._outcomes) : super('http://127.0.0.1:1');

  static GetTransactionResponse success() => GetTransactionResponse.fromJson({
    'result': {'status': GetTransactionResponse.STATUS_SUCCESS},
  });

  static GetTransactionResponse failed(String resultXdr) =>
      GetTransactionResponse.fromJson({
        'result': {
          'status': GetTransactionResponse.STATUS_FAILED,
          'resultXdr': resultXdr,
        },
      });

  final List<GetTransactionResponse> _outcomes;
  final List<Transaction> sent = [];
  int simulateCalls = 0;
  BigInt _sequence = BigInt.from(100);

  @override
  Future<Account?> getAccount(String accountId) async {
    _sequence += BigInt.one;
    return Account(accountId, _sequence);
  }

  @override
  Future<LedgerEntry?> getContractData(
    String contractId,
    XdrSCVal key,
    XdrContractDataDurability durability,
  ) async => LedgerEntry('key', 'xdr', 1, null, null);

  @override
  Future<SimulateTransactionResponse> simulateTransaction(
    SimulateTransactionRequest request,
  ) async {
    simulateCalls++;
    return SimulateTransactionResponse.fromJson({
      'result': {'minResourceFee': '100', 'latestLedger': 1},
    });
  }

  @override
  Future<SendTransactionResponse> sendTransaction(
    Transaction transaction,
  ) async {
    sent.add(transaction);
    return SendTransactionResponse.fromJson({
      'result': {
        'hash': 'hash-${sent.length}',
        'status': SendTransactionResponse.STATUS_PENDING,
      },
    });
  }

  @override
  Future<GetTransactionResponse> getTransaction(String transactionHash) async {
    final index = int.parse(transactionHash.substring('hash-'.length)) - 1;
    if (index < _outcomes.length) return _outcomes[index];
    return GetTransactionResponse.fromJson({
      'result': {'status': GetTransactionResponse.STATUS_NOT_FOUND},
    });
  }
}
