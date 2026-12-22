// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:sungakopay/sungakopay.dart';

Future<void> main() async {
  final sungako = SungakoPay(
    apiKey: Platform.environment['SUNGAKOPAY_API_KEY']!,
    apiSecret: Platform.environment['SUNGAKOPAY_API_SECRET']!,
    environment: Environment.sandbox,
  );
  final rail = (await sungako.paymentRails.list(category: 'mobile_money')).first;
  final tx = await sungako.transactions.collect({
    'amount': '250.00', // decimal string, never a double
    'currencyCode': 'ZMW',
    'paymentRailId': rail.id,
    'partyIdentifier': '260977123456',
    'reference': 'ORDER-10042', // unique; reuse it when retrying
  });
  print('${tx.id} ${tx.status}');
  sungako.close();
}
