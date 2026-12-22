// Copyright 2026 Sungako Technologies
// SPDX-License-Identifier: Apache-2.0

/// Flutter (any platform) or a browser: refused. An API secret inside an app
/// can be extracted by anyone who installs it, and it can move money.
void ensureServerSide() {
  throw UnsupportedError(
    'SungakoPay: this SDK must run on your server, never in a Flutter or web app. '
    'Your app should call your own backend, and your backend calls SungakoPay. '
    'See https://sungakopay.com/developers/integration-guide.md#flutter-and-mobile-apps',
  );
}
