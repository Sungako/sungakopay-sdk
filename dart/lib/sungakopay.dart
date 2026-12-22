// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

/// Official SungakoPay SDK for server-side Dart. Not for Flutter apps: your
/// app calls your backend, and your backend calls SungakoPay.
library;

export 'src/client.dart';
export 'src/core.dart' hide uuid4;
export 'src/generated/contract.dart';
export 'src/version.dart';
