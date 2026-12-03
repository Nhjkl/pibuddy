export 'sse_unsupported.dart'
    if (dart.library.io) 'sse_io.dart'
    if (dart.library.html) 'sse_web.dart';
