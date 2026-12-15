import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Map<String, dynamic> body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  test('HubConfig.parse trims, strips trailing slash and rejects invalid values', () {
    final cfg = HubConfig.parse(rawUrl: ' https://hub.example.co.ke/ ', rawApiKey: ' dk_abc ');
    expect((cfg.url, cfg.apiKey), ('https://hub.example.co.ke', 'dk_abc'));

    expect(() => HubConfig.parse(rawUrl: '', rawApiKey: 'dk_abc'), throwsA(isA<UserInputException>()));
    expect(() => HubConfig.parse(rawUrl: 'hub.example.co.ke', rawApiKey: 'dk_abc'), throwsA(isA<UserInputException>()));
    expect(() => HubConfig.parse(rawUrl: 'https://hub.example.co.ke', rawApiKey: '  '), throwsA(isA<UserInputException>()));
  });

  test('normaliseKenyanPhone accepts 07/01/7/1/+254 and rejects barcodes or landlines', () {
    expect(normaliseKenyanPhone('0712 051 960'), '254712051960');
    expect(normaliseKenyanPhone('+254712051960'), '254712051960');
    expect(normaliseKenyanPhone('0112345678'), '254112345678');
    expect(normaliseKenyanPhone('712051960'), '254712051960');
    expect(normaliseKenyanPhone('6001111000017'), isNull); // EAN-13 barcode
    expect(normaliseKenyanPhone('0812345678'), isNull);
    expect(normaliseKenyanPhone('07123'), isNull);
  });

  test('DioHubClient sends X-Api-Key and parses shop info, push, status and errors', () async {
    const cfg = HubConfig(url: 'https://hub.example.test', apiKey: 'dk_secret');
    late ResponseBody nextResponse;
    final adapter = _StubAdapter((_) => nextResponse);
    final dio = Dio()..httpClientAdapter = adapter;
    final client = DioHubClient(dio);

    nextResponse = _json(200, {'shop_id': 1, 'name': 'Mama Njeri', 'mpesa_ready': true});
    final info = await client.checkConnection(cfg);
    expect((info.shopId, info.name, info.mpesaReady), (1, 'Mama Njeri', true));
    expect(adapter.lastOptions!.headers['X-Api-Key'], 'dk_secret');

    nextResponse = _json(201, {
      'request_id': 42,
      'sale_ref': 'S-7',
      'amount': 650,
      'phone': '254712051960',
      'status': 'pending',
      'customer_message': 'Success',
    });
    final pushed = await client.startStkPush(cfg, saleRef: 'S-7', amount: 650, phone: '254712051960');
    expect((pushed.requestId, pushed.status, pushed.customerMessage), (42, StkPushStatus.pending, 'Success'));

    nextResponse = _json(200, {
      'request_id': 42,
      'sale_ref': 'S-7',
      'amount': 650,
      'phone': '254712051960',
      'status': 'paid',
      'result_code': 0,
      'mpesa_receipt': 'ULE2U6A2ZJ',
      'paid_amount': 650,
    });
    final paid = await client.getStkStatus(cfg, 42);
    expect((paid.status, paid.mpesaReceipt, paid.paidAmount), (StkPushStatus.paid, 'ULE2U6A2ZJ', 650));

    nextResponse = _json(401, {'detail': 'Invalid API key'});
    await expectLater(
      client.checkConnection(cfg),
      throwsA(isA<UserInputException>().having((e) => e.message, 'msg', contains('API key'))),
    );

    nextResponse = _json(502, {'detail': 'Could not reach M-Pesa. Try again.'});
    await expectLater(
      client.startStkPush(cfg, saleRef: 'S-7', amount: 650, phone: '254712051960'),
      throwsA(isA<UserInputException>().having((e) => e.message, 'msg', 'Could not reach M-Pesa. Try again.')),
    );
  });
}
