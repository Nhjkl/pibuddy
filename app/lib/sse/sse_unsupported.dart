({Stream<Map<String, dynamic>> events, Future<void> Function() cancel})
connectSse(
  String url,
  String token, {
  Duration idleTimeout = const Duration(seconds: 45),
}) =>
    throw UnsupportedError('platform not supported');
