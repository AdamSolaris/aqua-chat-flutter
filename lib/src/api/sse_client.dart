import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../core/basics.dart';
import '../models.dart';
import 'transport.dart';

/// Одно событие потока.
class SseEvent {
  const SseEvent({this.id, required this.event, required this.data});
  final String? id;
  final String event;
  final String data;

  int? get numericId => id == null ? null : int.tryParse(id!);
}

class _SseLineState {
  String? id;
  String? event;
  final List<String> data = <String>[];

  /// Возвращает событие, если пустая строка завершила блок.
  SseEvent? feed(String line) {
    if (line.isEmpty) {
      SseEvent? out;
      if (data.isNotEmpty || event != null) {
        out =
            SseEvent(id: id, event: event ?? 'message', data: data.join('\n'));
      }
      id = null;
      event = null;
      data.clear();
      return out;
    }
    if (line.startsWith(':')) return null; // комментарий, пульс
    final colon = line.indexOf(':');
    String field;
    String value;
    if (colon < 0) {
      field = line;
      value = '';
    } else {
      field = line.substring(0, colon);
      value = line.substring(colon + 1);
      if (value.startsWith(' ')) value = value.substring(1);
    }
    switch (field) {
      case 'id':
        if (!value.contains('\u0000')) id = value;
        break;
      case 'event':
        event = value;
        break;
      case 'data':
        data.add(value);
        break;
      default:
        break; // retry и незнакомые поля игнорируем
    }
    return null;
  }
}

/// Разбор потока SSE (собственный, без зависимостей).
class SseParser {
  const SseParser._();

  static Stream<SseEvent> parse(Stream<List<int>> bytes) async* {
    final state = _SseLineState();
    var buffer = '';
    await for (final chunk
        in const Utf8Decoder(allowMalformed: true).bind(bytes)) {
      buffer += chunk;
      var start = 0;
      var i = 0;
      while (i < buffer.length) {
        final c = buffer.codeUnitAt(i);
        if (c == 10 || c == 13) {
          if (c == 13 && i + 1 >= buffer.length) break; // ждём возможный \n
          final next =
              (c == 13 && buffer.codeUnitAt(i + 1) == 10) ? i + 2 : i + 1;
          final ev = state.feed(buffer.substring(start, i));
          start = next;
          i = next;
          if (ev != null) yield ev;
        } else {
          i++;
        }
      }
      buffer = buffer.substring(start);
    }
  }
}

/// Событие канала, уже разобранное.
class RealtimeEvent {
  const RealtimeEvent(this.id, this.event, this.data);
  final int? id;
  final String event;
  final Map<String, dynamic> data;
}

enum ChannelMode { sse, poll }

enum _End { closed, error, silent, noBytes, terminal, stopped }

/// Реальное время: SSE с переподключением, запасной режим опроса.
class RealtimeChannel {
  RealtimeChannel({
    required this.transport,
    required this.log,
    this.onEvent,
    this.onError,
    this.pulseTimeout = const Duration(seconds: 45),
    this.firstByteTimeout = const Duration(seconds: 20),
    this.shortLived = const Duration(seconds: 5),
    this.pollInterval = const Duration(seconds: 3),
    this.sseRetryInterval = const Duration(minutes: 5),
    this.backoffBase = const Duration(seconds: 1),
    this.backoffMax = const Duration(seconds: 30),
    Random? random,
  }) : _random = random ?? Random();

  final Transport transport;
  final AquaLog log;
  final void Function(RealtimeEvent event)? onEvent;
  final void Function(AquaChatApiException error)? onError;
  final Duration pulseTimeout;
  final Duration firstByteTimeout;
  final Duration shortLived;
  final Duration pollInterval;
  final Duration sseRetryInterval;
  final Duration backoffBase;
  final Duration backoffMax;
  final Random _random;

  int _lastEventId = 0;
  int _gen = 0;
  ChannelMode _mode = ChannelMode.sse;
  void Function()? _cancelCurrent;
  bool _running = false;

  int get lastEventId => _lastEventId;
  ChannelMode get mode => _mode;
  bool get isRunning => _running;

  /// Запуск (или перезапуск) с номера [lastEventId].
  void start(int lastEventId) {
    stop();
    _lastEventId = lastEventId;
    _mode = ChannelMode.sse;
    _running = true;
    final gen = ++_gen;
    unawaited(_run(gen));
  }

  void stop() {
    _gen++;
    _running = false;
    final c = _cancelCurrent;
    _cancelCurrent = null;
    c?.call();
  }

  bool _active(int gen) => gen == _gen;

  Duration _backoff(int attempt) {
    final ms = min(
        backoffBase.inMilliseconds * pow(2, min(attempt, 10)).toInt(),
        backoffMax.inMilliseconds);
    final jitter = 0.8 + _random.nextDouble() * 0.4;
    return Duration(milliseconds: max(1, (ms * jitter).round()));
  }

  Future<void> _sleep(Duration d, int gen) {
    final c = Completer<void>();
    final t = Timer(d, () {
      if (!c.isCompleted) c.complete();
    });
    _cancelCurrent = () {
      t.cancel();
      if (!c.isCompleted) c.complete();
    };
    return c.future.whenComplete(() {
      t.cancel();
      if (_active(gen)) _cancelCurrent = null;
    });
  }

  Future<void> _run(int gen) async {
    var shortFails = 0;
    var attempt = 0;
    while (_active(gen)) {
      if (_mode == ChannelMode.poll) {
        final terminal = await _pollLoop(gen);
        if (!_active(gen)) return;
        if (terminal) {
          _running = false;
          return;
        }
        // Пробуем вернуться на SSE; один быстрый провал — снова опрос.
        _mode = ChannelMode.sse;
        shortFails = 2;
        continue;
      }
      final sw = Stopwatch()..start();
      _End end;
      try {
        final res = await transport.openStream(
          '/events',
          extraHeaders: _lastEventId > 0
              ? <String, String>{'Last-Event-ID': '$_lastEventId'}
              : null,
        );
        if (!_active(gen)) {
          unawaited(res.stream.listen((_) {}).cancel());
          return;
        }
        end = await _consume(res.stream, gen);
      } on AquaChatApiException catch (e) {
        if (!_active(gen)) return;
        onError?.call(e);
        if (e.status == 426 ||
            e.code == 'CHANNEL_KEY_INVALID' ||
            isTerminalChannelError(e)) {
          _running = false;
          return;
        }
        if (e.status == 429 || e.status == 503) {
          await _sleep(e.retryAfter ?? _backoff(attempt++), gen);
          continue;
        }
        end = _End.error;
      }
      if (!_active(gen)) return;
      if (end == _End.terminal) _running = false;
      if (end == _End.terminal || end == _End.stopped) return;
      if (end == _End.noBytes) {
        log.d('sse: no bytes, switching to polling');
        _mode = ChannelMode.poll;
        continue;
      }
      if (sw.elapsed < shortLived) {
        shortFails++;
      } else {
        shortFails = 0;
        attempt = 0;
      }
      if (shortFails >= 3) {
        log.d('sse: 3 short connections, switching to polling');
        _mode = ChannelMode.poll;
        continue;
      }
      await _sleep(_backoff(attempt++), gen);
    }
  }

  Future<_End> _consume(
    Stream<List<int>> raw,
    int gen,
  ) {
    final done = Completer<_End>();
    var gotAny = false;
    Timer? watchdog;
    // Подписка отменяется в whenComplete ниже.
    // ignore: cancel_subscriptions
    StreamSubscription<SseEvent>? sub;

    void finish(_End e) {
      if (!done.isCompleted) done.complete(e);
    }

    void arm() {
      watchdog?.cancel();
      watchdog = Timer(gotAny ? pulseTimeout : firstByteTimeout, () {
        finish(gotAny ? _End.silent : _End.noBytes);
      });
    }

    final counted = raw.map((chunk) {
      if (chunk.isNotEmpty) {
        gotAny = true;
        arm();
      }
      return chunk;
    });
    arm();
    sub = SseParser.parse(counted).listen(
      (e) {
        if (!_active(gen)) return;
        if (_handle(e)) finish(_End.terminal);
      },
      onError: (Object _) => finish(_End.error),
      onDone: () => finish(_End.closed),
      cancelOnError: true,
    );
    _cancelCurrent = () => finish(_End.stopped);
    return done.future.whenComplete(() {
      watchdog?.cancel();
      _cancelCurrent = null;
      final s = sub;
      if (s != null) unawaited(s.cancel());
    });
  }

  /// Возвращает true, если событие завершает поток (`session.ended`, `reset`).
  bool _handle(SseEvent e) {
    Map<String, dynamic> data = <String, dynamic>{};
    if (e.data.isNotEmpty) {
      try {
        final m = asJsonMap(jsonDecode(e.data));
        if (m != null) data = m;
      } catch (_) {
        log.d('sse: bad json in ${e.event}');
        return false;
      }
    }
    return _emit(e.numericId, e.event, data);
  }

  bool _emit(int? id, String event, Map<String, dynamic> data) {
    if (id != null) {
      if (id <= _lastEventId) return false; // дубль после переподключения
      _lastEventId = id;
    }
    onEvent?.call(RealtimeEvent(id, event, data));
    return event == 'session.ended' || event == 'reset';
  }

  /// Возвращает true, если поток завершён событием `session.ended`/`reset`.
  Future<bool> _pollLoop(int gen) async {
    final sw = Stopwatch()..start();
    var fails = 0;
    while (_active(gen)) {
      Duration wait = pollInterval;
      try {
        final r = await transport.send(
          'GET',
          '/events/poll',
          query: <String, String>{'after': '$_lastEventId'},
        );
        if (!_active(gen)) return false;
        final list = r['events'];
        if (list is List) {
          for (final raw in list) {
            final m = asJsonMap(raw);
            if (m == null) continue;
            final idv = m['id'];
            final id = idv is num ? idv.toInt() : int.tryParse('$idv');
            final data = asJsonMap(m['data']) ?? <String, dynamic>{};
            if (_emit(id, '${m['event']}', data)) return true;
          }
        }
        if (r['reset'] == true) {
          onEvent
              ?.call(const RealtimeEvent(null, 'reset', <String, dynamic>{}));
          return true;
        }
        fails = 0;
      } on AquaChatApiException catch (e) {
        if (!_active(gen)) return false;
        onError?.call(e);
        if (e.status == 426 ||
            e.code == 'CHANNEL_KEY_INVALID' ||
            isTerminalChannelError(e)) {
          _running = false;
          _gen++;
          return false;
        }
        // Сбой сети или сервера: пауза растёт до предела, а не бьёт каждые 3 с.
        fails++;
        final back = _backoff(fails);
        if (back > wait) wait = back;
        if (e.retryAfter != null) wait = e.retryAfter!;
      }
      if (sw.elapsed >= sseRetryInterval) return false;
      await _sleep(wait, gen);
    }
    return false;
  }
}
