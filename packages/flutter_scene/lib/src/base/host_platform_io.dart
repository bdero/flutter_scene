import 'dart:io';

import 'foundation.dart';

HostPlatform detectHostPlatform() {
  if (Platform.isAndroid) return HostPlatform.android;
  if (Platform.isIOS) return HostPlatform.iOS;
  if (Platform.isMacOS) return HostPlatform.macOS;
  if (Platform.isWindows) return HostPlatform.windows;
  if (Platform.isFuchsia) return HostPlatform.fuchsia;
  return HostPlatform.linux;
}
