import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

/// Base64 pictures taken out of Markdown sources: reference → original data
/// URI and decoded bytes. The reference is a content hash, so a picture
/// copied from one open file to another stays correct.
final _embeddedImages = <String, ({String uri, Uint8List bytes})>{};

/// Replaces every inline base64 picture (up to ~150 KB each) by a short
/// `bild:<hash>` reference. As text it would make the editor slow and the
/// line unreadable. [restoreEmbeddedImages] puts the data back.
String shortenEmbeddedImages(String source) => source.replaceAllMapped(
  RegExp(r'data:image/[\w.+-]+;base64,([A-Za-z0-9+/=]+)'),
  (m) {
    try {
      final bytes = base64.decode(m[1]!);
      final hash = sha256.convert(utf8.encode(m[0]!)).toString();
      final reference = 'bild:${hash.substring(0, 12)}';
      _embeddedImages[reference] = (uri: m[0]!, bytes: bytes);
      return reference;
    } on FormatException {
      return m[0]!; // damaged data stays as it is
    }
  },
);

String restoreEmbeddedImages(String text) => text.replaceAllMapped(
  RegExp(r'bild:[0-9a-f]{12}'),
  (m) => _embeddedImages[m[0]]?.uri ?? m[0]!,
);

/// A Markdown picture. Relative paths have no meaning here (the file lives
/// on the server), so only web and embedded pictures are shown; anything
/// else shows its alt text.
Widget markdownImage(String source, String? alt) {
  final placeholder = _ImagePlaceholder(alt: alt);
  if (_embeddedImages[source] case final image?) {
    return Image.memory(image.bytes, errorBuilder: (_, _, _) => placeholder);
  }
  if (source.startsWith('http://') || source.startsWith('https://')) {
    return Image.network(source, errorBuilder: (_, _, _) => placeholder);
  }
  return placeholder;
}

class _ImagePlaceholder extends StatelessWidget {
  final String? alt;

  const _ImagePlaceholder({this.alt});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.image_not_supported_outlined, size: 18, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            (alt ?? '').isEmpty ? 'Bild' : alt!,
            style: TextStyle(color: color),
          ),
        ),
      ],
    );
  }
}

/// Shows Markdown source as styled text. The markup symbols are visible only
/// in the line that holds the cursor.
///
/// The text field maps cursor positions one to one onto the displayed
/// characters, so symbols are never removed: they are drawn at almost zero
/// size, or replaced by the same number of characters (a widget counts as
/// one).
// ponytail: styles and lays out the whole text on each change; split the
// document into blocks if files of many thousand lines become slow.
class MarkdownEditingController extends TextEditingController {
  MarkdownEditingController({super.text});

  /// Inserts a picture (data URI) at the cursor, in a line of its own. The
  /// cursor goes to the next line, so that the picture shows at once.
  void insertPicture(String uri, String fileName) {
    final range = selection.isValid
        ? selection
        : TextSelection.collapsed(offset: text.length);
    final dot = fileName.lastIndexOf('.');
    final alt = (dot > 0 ? fileName.substring(0, dot) : fileName).replaceAll(
      RegExp(r'[\[\]]'),
      '',
    );
    final newLine = range.start > 0 && text[range.start - 1] != '\n';
    final inserted =
        '${newLine ? '\n' : ''}![$alt](${shortenEmbeddedImages(uri)})\n';
    value = TextEditingValue(
      text: text.replaceRange(range.start, range.end, inserted),
      selection: TextSelection.collapsed(
        offset: range.start + inserted.length,
      ),
    );
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = style ?? const TextStyle();
    final cursor = selection.isValid ? selection.extentOffset : -1;
    final builder = _SpanBuilder(Theme.of(context).colorScheme, base);
    var offset = 0;
    for (final line in text.split('\n')) {
      if (offset > 0) builder.add('\n', base);
      builder.showMarkup = cursor >= offset && cursor <= offset + line.length;
      builder.addLine(line);
      offset += line.length + 1;
    }
    return TextSpan(style: base, children: builder.spans);
  }
}

class _SpanBuilder {
  final ColorScheme scheme;
  final TextStyle base;
  final spans = <InlineSpan>[];

  /// The current line holds the cursor.
  bool showMarkup = false;

  /// Opening fence of the code block the current line is in.
  String? _fence;

  _SpanBuilder(this.scheme, this.base);

  static const _hidden = TextStyle(
    fontSize: 0.01,
    letterSpacing: 0,
    color: Colors.transparent,
  );
  static const _headingScale = [1.8, 1.5, 1.3, 1.15, 1.05, 1.0];

  static final _fencePattern = RegExp(r'^\s*(`{3,}|~{3,})');
  static final _heading = RegExp(r'^ {0,3}(#{1,6})\s+');
  static final _rule = RegExp(r'^ {0,3}([-*_])(?:\s*\1){2,}\s*$');
  static final _quote = RegExp(r'^\s*>\s?');
  static final _bullet = RegExp(r'^(\s*)([-*+])(\s+)(?:(\[[ xX]\])(?=\s))?');
  static final _number = RegExp(r'^\s*\d+[.)]\s+');
  static final _table = RegExp(r'^\s*\|');

  static final _inline = RegExp(
    [
      r'\\(?<escaped>[!-/:-@\[-`{-~])',
      r'(?<ticks>`+)(?<code>.+?)(?<!`)\k<ticks>(?!`)',
      r'!\[(?<alt>[^\]]*)\]\((?<source>[^)\s]+)[^)]*\)',
      r'(?<!!)\[(?<label>[^\[\]]+)\]\((?<target>[^)]*)\)',
      r'(?<url>https?://[^\s<>)\]]+)',
      r'\*\*\*(?=\S)(?<strongEmphasis>.+?)(?<=\S)\*\*\*',
      r'\*\*(?=\S)(?<strong>.+?)(?<=\S)\*\*(?!\*)',
      r'\*(?![\s*])(?<emphasis>(?:\*\*.+?\*\*|[^*])+?)(?<!\s)\*(?!\*)',
      r'(?<!\w)__(?=\S)(?<strong2>.+?)(?<=\S)__(?!\w)',
      r'(?<!\w)_(?![\s_])(?<emphasis2>.+?)(?<!\s)_(?!\w)',
      r'~~(?=\S)(?<deleted>.+?)(?<=\S)~~',
    ].join('|'),
  );

  TextStyle get _markup => base.copyWith(color: scheme.onSurfaceVariant);

  TextStyle _code(TextStyle style) => style.copyWith(
    fontFamily: 'monospace',
    backgroundColor: scheme.surfaceContainerHighest,
  );

  void add(String text, TextStyle style) {
    if (text.isNotEmpty) spans.add(TextSpan(text: text, style: style));
  }

  void _addMarkup(String text) => add(text, showMarkup ? _markup : _hidden);

  /// Shows [widget] in place of [text].
  void _addWidget(String text, Widget widget) {
    spans.add(
      WidgetSpan(alignment: PlaceholderAlignment.middle, child: widget),
    );
    add(text.substring(1), _hidden);
  }

  void addLine(String line) {
    final fence = _fencePattern.firstMatch(line)?[1];
    if (_fence case final open?) {
      // A block ends at a fence of the same kind, at least as long.
      if (fence != null &&
          fence.startsWith(open) &&
          line.trim() == fence) {
        _fence = null;
        _addMarkup(line);
      } else {
        add(line, _code(base));
      }
    } else if (fence != null) {
      _fence = fence;
      _addMarkup(line);
    } else {
      _addBlock(line, base);
    }
  }

  void _addBlock(String line, TextStyle style) {
    if (_heading.firstMatch(line) case final m?) {
      _addMarkup(m[0]!);
      _addInline(
        line.substring(m.end),
        style.copyWith(
          fontSize:
              (style.fontSize ?? 14) * _headingScale[m[1]!.length - 1],
          fontWeight: FontWeight.w700,
        ),
      );
    } else if (_rule.hasMatch(line)) {
      showMarkup
          ? add(line, _markup)
          : _addWidget(line, const Divider(height: 16));
    } else if (_quote.firstMatch(line) case final m?) {
      add(
        showMarkup ? m[0]! : m[0]!.replaceFirst('>', '▎'),
        style.copyWith(color: scheme.primary),
      );
      _addBlock(
        line.substring(m.end),
        style.copyWith(
          color: scheme.onSurfaceVariant,
          fontStyle: FontStyle.italic,
        ),
      );
    } else if (_bullet.firstMatch(line) case final m?) {
      add(m[1]!, style);
      final box = m[4];
      if (showMarkup) {
        add('${m[2]}${m[3]}${box ?? ''}', _markup);
      } else if (box == null) {
        add('•${m[3]}', style.copyWith(color: scheme.primary));
      } else {
        add('${m[2]}${m[3]}', _hidden);
        _addWidget(
          box,
          Icon(
            box == '[ ]'
                ? Icons.check_box_outline_blank
                : Icons.check_box_outlined,
            size: 18,
            color: scheme.primary,
          ),
        );
      }
      _addInline(line.substring(m.end), style);
    } else if (_number.firstMatch(line) case final m?) {
      add(m[0]!, style.copyWith(color: scheme.primary));
      _addInline(line.substring(m.end), style);
    } else if (_table.hasMatch(line)) {
      // Fixed width and visible markup keep the columns aligned.
      add(line, style.copyWith(fontFamily: 'monospace'));
    } else {
      _addInline(line, style);
    }
  }

  void _addInline(String text, TextStyle style) {
    final link = style.copyWith(
      color: scheme.primary,
      decoration: TextDecoration.underline,
    );
    var end = 0;
    for (final m in _inline.allMatches(text)) {
      add(text.substring(end, m.start), style);
      end = m.end;
      final all = m[0]!;

      // [content] between its opening and closing symbols.
      void enclosed(String content, int openLength, TextStyle inner) {
        _addMarkup(all.substring(0, openLength));
        _addInline(content, inner);
        _addMarkup(all.substring(openLength + content.length));
      }

      if (m.namedGroup('escaped') case final s?) {
        _addMarkup(r'\');
        add(s, style);
      } else if (m.namedGroup('code') case final s?) {
        final ticks = m.namedGroup('ticks')!;
        _addMarkup(ticks);
        add(s, _code(style));
        _addMarkup(ticks);
      } else if (m.namedGroup('source') case final s?) {
        showMarkup
            ? add(all, _markup)
            : _addWidget(
                all,
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 400),
                  child: markdownImage(s, m.namedGroup('alt')),
                ),
              );
      } else if (m.namedGroup('label') case final s?) {
        enclosed(s, 1, link);
      } else if (m.namedGroup('url') != null) {
        add(all, link);
      } else if (m.namedGroup('strongEmphasis') case final s?) {
        enclosed(
          s,
          3,
          style.copyWith(
            fontWeight: FontWeight.w700,
            fontStyle: FontStyle.italic,
          ),
        );
      } else if (m.namedGroup('strong') ?? m.namedGroup('strong2')
          case final s?) {
        enclosed(s, 2, style.copyWith(fontWeight: FontWeight.w700));
      } else if (m.namedGroup('emphasis') ?? m.namedGroup('emphasis2')
          case final s?) {
        enclosed(s, 1, style.copyWith(fontStyle: FontStyle.italic));
      } else if (m.namedGroup('deleted') case final s?) {
        enclosed(
          s,
          2,
          style.copyWith(decoration: TextDecoration.lineThrough),
        );
      }
    }
    add(text.substring(end), style);
  }
}
