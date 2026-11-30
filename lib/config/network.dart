import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Whether the phone has a network connection, kept up to date from
/// connectivity_plus. Start once in main(); the ConnectivityBanner listens to
/// [online] to show the small "You're offline" / "Back online" notice.
class NetworkStatus {
  NetworkStatus._();

  static final ValueNotifier<bool> online = ValueNotifier(true);
  static StreamSubscription<List<ConnectivityResult>>? _sub;

  static bool _isOnline(List<ConnectivityResult> r) => r.any((c) => c != ConnectivityResult.none);

  static Future<void> start() async {
    if (_sub != null) return;
    try {
      online.value = _isOnline(await Connectivity().checkConnectivity());
    } catch (_) {}
    _sub = Connectivity().onConnectivityChanged.listen((r) => online.value = _isOnline(r));
  }
}

/// Friendly messages for requests that fail, instead of raw exceptions with
/// the API address in them.
class NetErrors {
  NetErrors._();

  static const offline = "You're offline. Check your internet connection and try again.";
  static const timeout = 'This is taking longer than usual. Please try again.';
  static const unreachable = "We couldn't connect to the server. Please try again in a moment.";
  static const server = 'Something went wrong on our side. Please try again shortly.';
  static const busy = 'The server is busy right now. Please try again in a moment.';
  static const tooMany = "You're going a bit fast. Please wait a moment and try again.";
  static const unknown = 'Something went wrong. Please try again.';

  /// A request threw (no response at all, or a response we couldn't read).
  static String forException(Object e) {
    if (!NetworkStatus.online.value) return offline;
    if (e is TimeoutException) return timeout;
    if (e is SocketException || e is HandshakeException || e is http.ClientException) {
      final m = e.toString().toLowerCase();
      if (m.contains('failed host lookup') || m.contains('network is unreachable') || m.contains('no address')) {
        return offline;
      }
      return unreachable;
    }
    if (e is FormatException) return server; // e.g. an HTML error page instead of JSON
    return unknown;
  }

  /// The server answered with an error code. Returns null when the server's
  /// own message should be shown (e.g. "Wrong password").
  static String? forStatus(int status) {
    if (status == 429) return tooMany;
    if (status == 502 || status == 503 || status == 504) return busy;
    if (status >= 500) return server;
    return null;
  }

  /// "offline" | "timeout" | "server" | "network" — for screens that want
  /// to pick an icon.
  static String kind(String message) => switch (message) {
    offline => 'offline',
    timeout => 'timeout',
    server || busy => 'server',
    _ => 'network',
  };
}
