import 'dart:async';

import 'package:aqua_chat/aqua_chat.dart';
import 'package:flutter/material.dart';

import 'look.dart';
import 'sandbox_token_provider.dart';

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'aqua_chat: песочница',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.blue),
      darkTheme: ThemeData(
          useMaterial3: true,
          colorSchemeSeed: Colors.blue,
          brightness: Brightness.dark),
      home: const SandboxScreen(),
    );
  }
}

const List<String> kProfiles = <String>[
  'guest',
  'p1_in_delivery',
  'p2_window_passed',
  'p3_route_delayed',
  'p4_tomorrow',
  'p5_no_orders',
];

class SandboxScreen extends StatefulWidget {
  const SandboxScreen({super.key});

  @override
  State<SandboxScreen> createState() => _SandboxScreenState();
}

class _SandboxScreenState extends State<SandboxScreen> {
  final _server = TextEditingController();
  final _channelKey = TextEditingController();
  final _sandboxKey = TextEditingController();
  final _orderId = TextEditingController(text: 'ORD-984120');
  final List<String> _log = <String>[];
  StreamSubscription<AquaChatEvent>? _sub;

  String _profile = 'guest';
  bool _signedIn = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _sub = AquaChat.events.listen((e) {
      setState(() => _log.insert(0, '${e.name} ${e.params}'));
    });
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  /// Профиль для tokenProvider: «Гость» или пока не вошли — null.
  String? _currentProfile() =>
      (_signedIn && _profile != 'guest') ? _profile : null;

  Future<void> _startUp() async {
    final server = Uri.tryParse(_server.text.trim());
    if (server == null || !server.hasScheme) {
      _snack('Укажите адрес сервера (https://…)');
      return;
    }
    await AquaChat.startUp(
      channelKey: _channelKey.text.trim(),
      serverUrl: server,
      appVersion: '0.2.0+1',
      theme: supportTheme, // вид «чат поддержки в один экран» (look.dart)
      texts: supportTexts,
      debugLog: true,
      tokenProvider: sandboxTokenProvider(
        serverUrl: server,
        channelKey: _channelKey.text.trim(),
        sandboxKey: _sandboxKey.text.trim(),
        profile: _currentProfile,
      ),
      onLink: (link) {
        _snack('onLink: ${link.type} ${link.target} ${link.params}');
        return link.type == 'deeplink'; // phone и url пакет откроет сам
      },
    );
    setState(() => _started = true);
  }

  Future<void> _signInOut() async {
    if (_signedIn) {
      // Сначала сессия приложения: tokenProvider больше не должен отдавать
      // токен клиента. Только потом logout() пакета.
      setState(() => _signedIn = false);
      await AquaChat.logout();
    } else {
      setState(() => _signedIn = _profile != 'guest');
      await _startUp(); // повторный startUp переводит гостя в режим клиента
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Песочница aqua_chat')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          TextField(
            controller: _server,
            decoration: const InputDecoration(
                labelText: 'serverUrl', hintText: 'https://…'),
            keyboardType: TextInputType.url,
          ),
          TextField(
              controller: _channelKey,
              decoration: const InputDecoration(labelText: 'Ключ канала')),
          TextField(
            controller: _sandboxKey,
            decoration: const InputDecoration(labelText: 'Ключ песочницы'),
            obscureText: true,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            // ignore: deprecated_member_use — initialValue нет во Flutter < 3.35, пакет поддерживает от 3.19
            value: _profile,
            decoration: const InputDecoration(labelText: 'Профиль'),
            items: <DropdownMenuItem<String>>[
              for (final p in kProfiles)
                DropdownMenuItem<String>(
                    value: p, child: Text(p == 'guest' ? 'Гость' : p)),
            ],
            onChanged: (v) => setState(() => _profile = v ?? 'guest'),
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _startUp, child: const Text('startUp')),
          const Divider(height: 32),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              ElevatedButton(
                onPressed: _started ? () => AquaChat.open(context) : null,
                child: const Text('Поддержка'),
              ),
              ElevatedButton(
                onPressed: _started
                    ? () =>
                        AquaChat.open(context, orderId: _orderId.text.trim())
                    : null,
                child: Text('Открыть из заказа ${_orderId.text.trim()}'),
              ),
              OutlinedButton(
                onPressed: _started ? _signInOut : null,
                child: Text(_signedIn ? 'Выйти' : 'Войти'),
              ),
              OutlinedButton(
                onPressed: _started
                    ? () async =>
                        _snack('isAvailable: ${await AquaChat.isAvailable()}')
                    : null,
                child: const Text('isAvailable'),
              ),
            ],
          ),
          TextField(
              controller: _orderId,
              decoration: const InputDecoration(labelText: 'Номер заказа')),
          const SizedBox(height: 12),
          ValueListenableBuilder<int>(
            valueListenable: AquaChat.unreadCount,
            builder: (_, n, __) => Text('Непрочитанных: $n'),
          ),
          const Divider(height: 32),
          const Text('События аналитики',
              style: TextStyle(fontWeight: FontWeight.bold)),
          for (final line in _log.take(20)) Text(line),
        ],
      ),
    );
  }
}
