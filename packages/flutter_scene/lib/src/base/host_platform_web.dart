import 'package:web/web.dart' as web;

import 'foundation.dart';

final HostPlatform _detected = _detect();

/// The system under the browser, from what the navigator reports.
HostPlatform detectHostPlatform() => _detected;

HostPlatform _detect() {
  final navigator = web.window.navigator;
  final platform = navigator.platform.toLowerCase();
  final agent = navigator.userAgent.toLowerCase();
  if (platform.startsWith('mac')) {
    // An iPad asking for the desktop site reports a Mac with a touch screen.
    return navigator.maxTouchPoints > 2 ? HostPlatform.iOS : HostPlatform.macOS;
  }
  if (platform.contains('iphone') ||
      platform.contains('ipad') ||
      platform.contains('ipod')) {
    return HostPlatform.iOS;
  }
  if (agent.contains('android')) return HostPlatform.android;
  if (platform.startsWith('linux')) return HostPlatform.linux;
  if (platform.startsWith('win')) return HostPlatform.windows;
  return HostPlatform.android;
}
