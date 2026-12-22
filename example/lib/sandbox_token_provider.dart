import 'dart:convert';

import 'package:http/http.dart' as http;

/// Образец tokenProvider ТЕСТОВОЙ сборки: токен тестового профиля выдаёт
/// песочница. В боевой сборке токен выпускает бэкенд вашего приложения.
Future<String?> Function() sandboxTokenProvider({
  required Uri serverUrl,
  required String channelKey,
  required String sandboxKey,
  required String? Function() profile, // null — гость
}) {
  return () async {
    final p = profile();
    if (p == null) return null;
    final res = await http.post(
      serverUrl.replace(path: '/partner/v1/test-tokens'),
      headers: {
        'X-Channel-Key': channelKey,
        'X-Sandbox-Key': sandboxKey,
        'Content-Type': 'application/json'
      },
      body: jsonEncode({'profile': p, 'ttl_s': 900}),
    );
    if (res.statusCode != 200)
      throw Exception('test-tokens: ${res.statusCode}');
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  };
}
