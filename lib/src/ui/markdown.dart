import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../core/link_handler.dart';

/// Кусок строки: обычный, жирный или ссылка.
class InlineSeg {
  const InlineSeg(this.text, {this.bold = false, this.url});
  final String text;
  final bool bold;
  final String? url;
}

/// Блок текста: абзац, маркированный или нумерованный элемент.
class MdBlock {
  const MdBlock(this.segs, {this.bullet});

  final List<InlineSeg> segs;

  /// `null` — абзац; `•` или `1.` — элемент списка.
  final String? bullet;
}

final RegExp _bulletRe = RegExp(r'^\s*[-*•]\s+(.*)$');
final RegExp _numberRe = RegExp(r'^\s*(\d{1,3})[.)]\s+(.*)$');
final RegExp _inlineRe = RegExp(
  r'\*\*(.+?)\*\*|\[([^\]]+)\]\(([^)\s]+)\)|(https://[^\s<>()]+|tel:\+?[0-9]{5,16})',
);

/// HTML не исполняется: теги остаются обычным текстом.
List<InlineSeg> parseInline(String text) {
  final out = <InlineSeg>[];
  var pos = 0;
  for (final m in _inlineRe.allMatches(text)) {
    if (m.start > pos) out.add(InlineSeg(text.substring(pos, m.start)));
    if (m.group(1) != null) {
      out.add(InlineSeg(m.group(1)!, bold: true));
    } else if (m.group(2) != null) {
      final url = m.group(3)!;
      // Небезопасные схемы остаются просто текстом.
      out.add(InlineSeg(m.group(2)!, url: isAllowedUrl(url) ? url : null));
    } else {
      final url = m.group(4)!;
      out.add(InlineSeg(url, url: isAllowedUrl(url) ? url : null));
    }
    pos = m.end;
  }
  if (pos < text.length) out.add(InlineSeg(text.substring(pos)));
  return out;
}

/// Подмножество Markdown: абзацы, **жирный**, списки.
List<MdBlock> parseMarkdown(String text) {
  final blocks = <MdBlock>[];
  final para = <String>[];

  void flush() {
    if (para.isNotEmpty) {
      blocks.add(MdBlock(parseInline(para.join('\n'))));
      para.clear();
    }
  }

  for (final raw in text.replaceAll('\r\n', '\n').split('\n')) {
    final bullet = _bulletRe.firstMatch(raw);
    final number = _numberRe.firstMatch(raw);
    if (raw.trim().isEmpty) {
      flush();
    } else if (bullet != null) {
      flush();
      blocks.add(MdBlock(parseInline(bullet.group(1)!), bullet: '•'));
    } else if (number != null) {
      flush();
      blocks.add(MdBlock(parseInline(number.group(2)!),
          bullet: '${number.group(1)}.'));
    } else {
      para.add(raw);
    }
  }
  flush();
  return blocks;
}

/// Текст сообщения. Ссылки кликабельны только для `https:` и `tel:`.
class MarkdownText extends StatefulWidget {
  const MarkdownText({
    super.key,
    required this.text,
    required this.style,
    required this.linkColor,
    required this.onLink,
  });

  final String text;
  final TextStyle style;
  final Color linkColor;
  final void Function(String url) onLink;

  @override
  State<MarkdownText> createState() => _MarkdownTextState();
}

class _MarkdownTextState extends State<MarkdownText> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  TextSpan _span(List<InlineSeg> segs) {
    return TextSpan(
      children: <InlineSpan>[
        for (final s in segs)
          TextSpan(
            text: s.text,
            style: s.url != null
                ? TextStyle(
                    color: widget.linkColor,
                    decoration: TextDecoration.underline,
                  )
                : (s.bold
                    ? const TextStyle(fontWeight: FontWeight.bold)
                    : null),
            recognizer: s.url == null ? null : _recognizer(s.url!),
          ),
      ],
    );
  }

  TapGestureRecognizer _recognizer(String url) {
    final r = TapGestureRecognizer()..onTap = () => widget.onLink(url);
    _recognizers.add(r);
    return r;
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();
    final blocks = parseMarkdown(widget.text);
    if (blocks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (var i = 0; i < blocks.length; i++)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
            child: blocks[i].bullet == null
                ? Text.rich(_span(blocks[i].segs), style: widget.style)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 24,
                        child: Text(blocks[i].bullet!, style: widget.style),
                      ),
                      Expanded(
                        child: Text.rich(_span(blocks[i].segs),
                            style: widget.style),
                      ),
                    ],
                  ),
          ),
      ],
    );
  }
}
