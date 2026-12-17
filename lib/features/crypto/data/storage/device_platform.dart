export 'device_platform_stub.dart'
    if (dart.library.io) 'device_platform_io.dart'
    if (dart.library.js_interop) 'device_platform_web.dart';
