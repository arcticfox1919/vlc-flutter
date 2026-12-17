part of 'player.dart';

// The mobile VLC builds can demux RTMP but cannot open RTMPS. Keep the
// existing RTMP implementation and wrap its byte stream in authenticated TLS.
// Each listener is bound to loopback and one fixed destination only.
class _RtmpsRelay {
  _RtmpsRelay._(this._server, this._target) {
    _server.listen(_forward, onError: (Object _) => close());
  }

  final ServerSocket _server;
  final Uri _target;
  Socket? _client;
  SecureSocket? _upstream;
  bool _closed = false;

  static Future<_RtmpsRelay> bind(Uri target) async {
    if (target.host.isEmpty ||
        target.hasFragment ||
        target.port > 65535 ||
        (target.hasPort && target.port == 0)) {
      throw ArgumentError('Invalid RTMPS address');
    }
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _RtmpsRelay._(server, target);
  }

  String get location => _target
      .replace(
        scheme: 'rtmp',
        host: _server.address.address,
        port: _server.port,
      )
      .toString();

  Future<void> _forward(Socket client) async {
    if (_closed || _client != null) {
      client.destroy();
      return;
    }
    _client = client;
    SecureSocket? upstream;
    try {
      upstream = await SecureSocket.connect(
        _target.host,
        _target.hasPort ? _target.port : 443,
        timeout: const Duration(seconds: 10),
      );
      if (_closed) return;
      _upstream = upstream;
      await Future.any([
        upstream.addStream(client),
        client.addStream(upstream),
      ]);
    } on IOException {
      // Closing the local connection signals an input failure to VLC.
    } finally {
      client.destroy();
      upstream?.destroy();
      _client = null;
      _upstream = null;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client?.destroy();
    _upstream?.destroy();
    await _server.close();
  }
}
