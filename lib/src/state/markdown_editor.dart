import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../models/models.dart';
import '../widgets/markdown_controller.dart';
import 'editors.dart';
import 'session.dart';

/// A Markdown file open in the "Editor" tab. One per document.
class MarkdownFile {
  final String uuid;
  final String title;
  final String documentType;
  final String fileName;
  final MarkdownEditingController controller;

  /// The file has Windows line ends; the editor works with `\n` only.
  final bool _crlf;

  /// The version the text is based on, and its checksum on the server.
  int versionNumber;
  String checksum;
  String savedText;
  bool saving = false;
  EditingAnnouncement? _announcement;

  MarkdownFile._(Document doc, DocumentVersion v, String source)
    : this._withText(
        doc,
        v,
        shortenEmbeddedImages(source.replaceAll('\r\n', '\n')),
        source.contains('\r\n'),
      );

  MarkdownFile._withText(
    Document doc,
    DocumentVersion v,
    this.savedText,
    this._crlf,
  ) : uuid = doc.uuid,
      title = doc.title,
      documentType = doc.documentType,
      fileName = v.originalFilename,
      versionNumber = v.number,
      checksum = v.checksumSha256,
      controller = MarkdownEditingController(text: savedText);

  bool get isChanged => controller.text != savedText;

  List<int> _encode(String text) {
    final source = restoreEmbeddedImages(text);
    return utf8.encode(_crlf ? source.replaceAll('\n', '\r\n') : source);
  }
}

class MarkdownEditorState {
  final List<MarkdownFile> files;
  final String? activeUuid;

  const MarkdownEditorState([this.files = const [], this.activeUuid]);

  MarkdownFile? file(String uuid) =>
      files.where((f) => f.uuid == uuid).firstOrNull;
}

/// The open files. They survive the loss of the session (an expired token
/// must not destroy unsaved text) and are dropped only when a different
/// user logs in; a regular logout closes them after a confirmation.
class MarkdownEditor extends Notifier<MarkdownEditorState> {
  String? _account;

  static String _accountOf(Session s) => '${s.user.username} ${s.api.baseUrl}';

  @override
  MarkdownEditorState build() {
    ref.listen(sessionProvider, (_, next) {
      for (final f in state.files) {
        f._announcement?.cancel();
      }
      final session = next.session;
      if (session == null) return;
      if (_accountOf(session) != _account) {
        state = const MarkdownEditorState();
      }
      for (final f in state.files) {
        f._announcement = EditingAnnouncement(session.api, f.uuid);
      }
    });
    return const MarkdownEditorState();
  }

  /// Opens version [v] and makes it the active file. Returns false when the
  /// document is already open with unsaved changes: that file is shown
  /// instead of [v].
  Future<bool> open(Document doc, DocumentVersion v) async {
    final session = ref.read(sessionProvider).session!;
    if (state.file(doc.uuid)?.isChanged ?? false) {
      activate(doc.uuid);
      return false;
    }
    final bytes = await session.api.downloadVersion(doc.uuid, v.number);
    // Throws FormatException if not UTF-8: saving would damage such a file.
    final file = MarkdownFile._(doc, v, utf8.decode(bytes));
    close(doc.uuid);
    _account = _accountOf(session);
    file._announcement = EditingAnnouncement(session.api, doc.uuid);
    state = MarkdownEditorState([...state.files, file], doc.uuid);
    return true;
  }

  void activate(String uuid) => state = MarkdownEditorState(state.files, uuid);

  void close(String uuid) {
    final i = state.files.indexWhere((f) => f.uuid == uuid);
    if (i < 0) return;
    final files = [...state.files];
    files.removeAt(i)._announcement?.stop();
    state = MarkdownEditorState(
      files,
      state.activeUuid != uuid
          ? state.activeUuid
          : files.isEmpty
          ? null
          : files[i.clamp(0, files.length - 1)].uuid,
    );
  }

  void closeAll() {
    for (final f in state.files) {
      f._announcement?.stop();
    }
    state = const MarkdownEditorState();
  }

  /// Uploads the text as a new version, or with [overwrite] into the version
  /// it is based on. As in the external round trip, identical bytes stored
  /// elsewhere (409 duplicate_file) do not stop an explicit save.
  Future<DocumentVersion> save(MarkdownFile f, {required bool overwrite}) async {
    final api = ref.read(apiProvider);
    final text = f.controller.text;
    final bytes = f._encode(text);
    Future<DocumentVersion> send({bool force = false}) {
      final part = MultipartFile.fromBytes(bytes, filename: f.fileName);
      return overwrite
          ? api.replaceVersionFile(f.uuid, f.versionNumber, part, force: force)
          : api.uploadVersion(f.uuid, part, force: force);
    }

    DocumentVersion saved;
    try {
      saved = await send();
    } on ApiException catch (e) {
      if (!e.isDuplicateFile) rethrow;
      saved = await send(force: true);
    }
    f.savedText = text; // not the current text: typing may have continued
    f.versionNumber = saved.number;
    f.checksum = saved.checksumSha256;
    _notify();
    return saved;
  }

  void setSaving(MarkdownFile f, bool saving) {
    f.saving = saving;
    _notify();
  }

  /// Files are mutable; a new state object tells the listeners.
  void _notify() => state = MarkdownEditorState(state.files, state.activeUuid);
}

final markdownEditorProvider =
    NotifierProvider<MarkdownEditor, MarkdownEditorState>(MarkdownEditor.new);
