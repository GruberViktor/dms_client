import 'dart:convert';

import 'package:dms_client/src/util/embedded_image.dart';
import 'package:dms_client/src/widgets/markdown_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const _png =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

const _source = '''
# Titel mit **fett**
Text *kursiv **beides** ende* und `code *x*` ~~weg~~ \\*kein\\*
> Zitat [Verweis](https://example.org/a_b_c)
- Punkt
  - [x] erledigt
1. eins
---
| a | b |
```dart
# kein Titel
```
snake_case_name ![Logo](bild.png)
Ende **offen''';

void main() {
  late BuildContext context;

  Future<void> pump(WidgetTester tester, TextEditingController c) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                context = ctx;
                return TextField(
                  controller: c,
                  maxLines: null,
                  strutStyle: StrutStyle.disabled,
                );
              },
            ),
          ),
        ),
      );

  /// Text as the user sees it: hidden characters left out, widgets as □.
  String visible(TextEditingController c) {
    final out = StringBuffer();
    c
        .buildTextSpan(
          context: context,
          style: const TextStyle(fontSize: 14),
          withComposing: false,
        )
        .visitChildren((span) {
          if (span is WidgetSpan) out.write('□');
          if (span is TextSpan && span.style?.fontSize != 0.01) {
            out.write(span.text ?? '');
          }
          return true;
        });
    return out.toString();
  }

  testWidgets('markup is hidden outside the line of the cursor', (
    tester,
  ) async {
    final c = MarkdownEditingController(text: _source);
    await pump(tester, c);
    expect(visible(c).split('\n'), [
      'Titel mit fett',
      'Text kursiv beides ende und code *x* weg *kein*',
      '▎ Zitat Verweis',
      '• Punkt',
      '  □ erledigt',
      '1. eins',
      '□',
      '| a | b |',
      '',
      '# kein Titel',
      '',
      'snake_case_name □',
      'Ende **offen',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the line of the cursor shows its source', (tester) async {
    final c = MarkdownEditingController(text: _source);
    await pump(tester, c);
    final lines = _source.split('\n');
    var offset = 0;
    for (final (i, line) in lines.indexed) {
      c.selection = TextSelection.collapsed(offset: offset);
      await tester.pump();
      expect(visible(c).split('\n')[i], line);
      // Cursor positions are valid only if both texts have equal length.
      final span = c.buildTextSpan(context: context, withComposing: false);
      expect(span.toPlainText().length, _source.length);
      offset += line.length + 1;
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a picture is inserted in its own line', (tester) async {
    final c = MarkdownEditingController(text: 'eins zwei');
    c.selection = const TextSelection.collapsed(offset: 4);
    c.insertPicture(_png, 'Logo [neu].png');
    expect(
      restoreEmbeddedImages(c.text),
      'eins\n![Logo neu]($_png)\n zwei',
    );
    await pump(tester, c);
    expect(find.byType(Image), findsOneWidget);
  });

  test('pictures are converted for embedding', () async {
    final small = base64.decode(_png.split(',').last);
    expect(await embeddedImageUri(small), _png);
    expect(await embeddedImageUri(utf8.encode('kein Bild')), isNull);

    // Noise compresses badly: forces the smaller widths.
    final noise = img.Image(width: 1500, height: 1000);
    var x = 1;
    for (final p in noise) {
      x = (x * 1103515245 + 12345) & 0x7fffffff;
      p.setRgb(x >> 8 & 255, x >> 12 & 255, x >> 16 & 255);
    }
    final uri = (await embeddedImageUri(img.encodePng(noise)))!;
    expect(uri, startsWith('data:image/jpeg;base64,'));
    final result = img.decodeJpg(base64.decode(uri.split(',').last))!;
    expect(result.width, lessThanOrEqualTo(1200));
  });

  testWidgets('embedded pictures are shortened and restored', (tester) async {
    const source = 'a ![x]($_png) b';
    final short = shortenEmbeddedImages(source);
    expect(short.length, lessThan(40));
    expect(restoreEmbeddedImages(short), source);
    final c = MarkdownEditingController(text: short);
    await pump(tester, c);
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
