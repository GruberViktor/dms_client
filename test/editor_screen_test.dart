import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dms_client/src/api/api_client.dart';
import 'package:dms_client/src/models/models.dart';
import 'package:dms_client/src/screens/editor_screen.dart';
import 'package:dms_client/src/state/markdown_editor.dart';
import 'package:dms_client/src/state/session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Document _document(String uuid, List<int> versions) => Document.fromJson({
  'uuid': uuid,
  'title': 'Dokument $uuid',
  'document_type': 'notes',
  'date_added': '2026-01-01T00:00:00Z',
  'versions': [for (final n in versions) _versionJson(n)],
});

Map<String, dynamic> _versionJson(int number) => {
  'number': number,
  'original_filename': 'notiz.md',
  'mime_type': 'text/markdown',
  'checksum_sha256': 'c$number',
  'uploaded_at': '2026-01-01T00:00:00Z',
};

class _Api extends ApiClient {
  final uploads = <String>[];

  _Api() : super('http://localhost');

  Future<void> _record(String kind, MultipartFile file) async {
    final bytes = await file.finalize().expand((b) => b).toList();
    uploads.add('$kind ${file.filename} ${utf8.decode(bytes)}');
  }

  @override
  Future<Uint8List> downloadVersion(String uuid, int number) async =>
      utf8.encode('eins\r\nzwei');

  @override
  Future<Document> document(String uuid) async => _document(uuid, [1]);

  @override
  Future<DocumentVersion> uploadVersion(
    String uuid,
    MultipartFile file, {
    bool force = false,
  }) async {
    await _record('new', file);
    return DocumentVersion.fromJson(_versionJson(2));
  }

  @override
  Future<DocumentVersion> replaceVersionFile(
    String uuid,
    int number,
    MultipartFile file, {
    bool force = false,
  }) async {
    await _record('replace $number', file);
    return DocumentVersion.fromJson(_versionJson(number));
  }

  @override
  Future<void> setEditing(String uuid, bool editing) async {}

  @override
  Future<List<DocumentType>> documentTypes() async => [];

  @override
  Future<Stream<FeedEvent>> documentFeed() async =>
      Stream.fromFuture(Future.any([]));
}

class _Session extends SessionNotifier {
  final ApiClient api;

  _Session(this.api);

  SessionState _of(String user) => SessionState(
    session: Session(api, CurrentUser.fromJson({'id': 1, 'username': user})),
  );

  @override
  SessionState build() => _of('anna');

  void expire() => state = const SessionState();
  void loginAs(String user) => state = _of(user);
}

void main() {
  late _Api api;
  late ProviderContainer container;
  late MarkdownEditor editor;

  Future<void> start(WidgetTester tester) async {
    api = _Api();
    container = ProviderContainer(
      overrides: [sessionProvider.overrideWith(() => _Session(api))],
    );
    addTearDown(container.dispose);
    container.listen(markdownEditorProvider, (_, _) {});
    editor = container.read(markdownEditorProvider.notifier);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: EditorScreen()),
      ),
    );
  }

  Future<void> open(WidgetTester tester, String uuid) async {
    final doc = _document(uuid, [1]);
    expect(await editor.open(doc, doc.versions.first), isTrue);
    await tester.pumpAndSettle();
  }

  List<MarkdownFile> files() => container.read(markdownEditorProvider).files;

  testWidgets('saves as new version, keeps line ends', (tester) async {
    await start(tester);
    await open(tester, 'a');
    expect(files().single.isChanged, isFalse);

    await tester.enterText(find.byType(TextField), 'eins\ndrei');
    await tester.pump();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Als Version 2 speichern'));
    await tester.pumpAndSettle();
    expect(api.uploads, ['new notiz.md eins\r\ndrei']);
    expect(files().single.versionNumber, 2);
    expect(files().single.isChanged, isFalse);
    expect(files().single.saving, isFalse);
    editor.closeAll();
  });

  testWidgets('overwrites the version in place', (tester) async {
    await start(tester);
    await open(tester, 'a');
    await tester.enterText(find.byType(TextField), 'neu');
    await tester.pump();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Version 1 überschreiben'));
    await tester.pumpAndSettle();
    expect(api.uploads, ['replace 1 notiz.md neu']);
    editor.closeAll();
  });

  testWidgets('closing a changed file asks first', (tester) async {
    await start(tester);
    await open(tester, 'a');
    await open(tester, 'b');
    await tester.enterText(find.byType(TextField), 'neu');
    await tester.pump();

    await tester.tap(find.byTooltip('Schließen').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(files(), hasLength(2));

    await tester.tap(find.byTooltip('Schließen').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verwerfen'));
    await tester.pumpAndSettle();
    expect(files().single.uuid, 'a');

    await tester.tap(find.byTooltip('Schließen'));
    await tester.pumpAndSettle();
    expect(files(), isEmpty);
  });

  testWidgets('text survives an expired session of the same user', (
    tester,
  ) async {
    await start(tester);
    await open(tester, 'a');
    files().single.controller.text = 'neu';
    final session = container.read(sessionProvider.notifier) as _Session;
    session.expire();
    await tester.pump();
    session.loginAs('anna');
    await tester.pump();
    expect(files().single.controller.text, 'neu');
    session.expire();
    await tester.pump();
    session.loginAs('bernd');
    await tester.pump();
    expect(files(), isEmpty);
  });
}
