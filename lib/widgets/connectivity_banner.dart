import 'dart:async';

import 'package:flutter/material.dart';
import 'package:novelux/config/network.dart';

/// A small pill at the top of every screen: "You're offline" when the
/// connection drops, "Back online" when it returns. It fades away on its own
/// and never blocks taps. Sits in GetMaterialApp's builder.
class ConnectivityBanner extends StatefulWidget {
  const ConnectivityBanner({super.key});

  @override
  State<ConnectivityBanner> createState() => _ConnectivityBannerState();
}

class _ConnectivityBannerState extends State<ConnectivityBanner> {
  bool _visible = false;
  bool _offline = false;
  bool _wasOffline = false;
  Timer? _hide, _confirm;

  @override
  void initState() {
    super.initState();
    NetworkStatus.online.addListener(_changed);
    if (!NetworkStatus.online.value) _changed();
  }

  @override
  void dispose() {
    NetworkStatus.online.removeListener(_changed);
    _hide?.cancel();
    _confirm?.cancel();
    super.dispose();
  }

  void _changed() {
    _confirm?.cancel();
    // Wait a moment so a quick Wi-Fi → mobile data switch doesn't flash a notice
    _confirm = Timer(const Duration(milliseconds: 1200), () {
      final online = NetworkStatus.online.value;
      if (!online) {
        _wasOffline = true;
        _show(offline: true, for_: const Duration(seconds: 4));
      } else if (_wasOffline) {
        _wasOffline = false;
        _show(offline: false, for_: const Duration(milliseconds: 2500));
      }
    });
  }

  void _show({required bool offline, required Duration for_}) {
    if (!mounted) return;
    _hide?.cancel();
    setState(() {
      _offline = offline;
      _visible = true;
    });
    _hide = Timer(for_, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top + 8;
    return Positioned(
      top: top,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: AnimatedSlide(
          offset: _visible ? Offset.zero : const Offset(0, -2),
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          child: AnimatedOpacity(
            opacity: _visible ? 1 : 0,
            duration: const Duration(milliseconds: 250),
            child: Center(
              child: Material(
                color: _offline ? const Color(0xFF2B2B2E) : const Color(0xFF2E7D4F),
                borderRadius: BorderRadius.circular(20),
                elevation: 4,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(_offline ? Icons.wifi_off_rounded : Icons.wifi_rounded, color: Colors.white, size: 16),
                      const SizedBox(width: 8),
                      Text(
                        _offline ? "You're offline" : 'Back online',
                        style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
