import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:dms_client/src/api/api_client.dart';
import 'package:dms_client/src/models/models.dart';
import 'package:dms_client/src/screens/upload_screen.dart';
import 'package:dms_client/src/state/session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Api extends ApiClient {
  String? upload;

  _Api() : super('http://localhost');

  @override
  Future<Document> uploadDocument({
    required MultipartFile file,
    required String title,
    required String documentType,
    String? documentDate,
    String? notes,
    Map<String, dynamic> metadata = const {},
    bool force = false,
  }) async {
    final bytes = await file.finalize().expand((b) => b).toList();
    upload = '${file.filename} ${utf8.decode(bytes)} $documentType $force';
    throw ApiException(statusCode: 500, code: null, detail: 'Testende');
  }
}

void main() {
  testWidgets('a new Markdown file is created from its title', (tester) async {
    final api = _Api();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiProvider.overrideWithValue(api),
          documentTypesProvider.overrideWith(
            (ref) async => [
              DocumentType.fromJson({
                'slug': 'notes',
                'name': 'Notizen',
                'is_active': true,
              }),
            ],
          ),
        ],
        child: const MaterialApp(
          home: UploadScreen(newMarkdown: true, initialTypeSlug: 'notes'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Datei wählen'), findsNothing);
    await tester.enterText(find.byType(TextFormField).first, 'Plan A/B');
    await tester.tap(find.text('Erstellen & bearbeiten'));
    await tester.pumpAndSettle();
    expect(api.upload, 'Plan A_B.md # Plan A/B\n\n notes true');
    expect(find.text('Testende'), findsOneWidget);
  });
}
