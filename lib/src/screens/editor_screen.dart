import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';
import '../models/models.dart';
import '../state/deep_links.dart';
import '../state/edit_sessions.dart';
import '../state/markdown_editor.dart';
import '../state/permissions.dart';
import '../state/session.dart';
import '../util/embedded_image.dart';
import '../widgets/common.dart';
import '../widgets/editors_banner.dart';

/// Asks before unsaved work is lost (logout, update, end of the app). True
/// when there is none or the user discards it. Files changed in an external
/// program but not uploaded count as well.
Future<bool> confirmDiscardChanges(BuildContext context, WidgetRef ref) async {
  final names = [
    for (final f in ref.read(markdownEditorProvider).files)
      if (f.isChanged) f.title,
    for (final s in ref.read(editSessionsProvider).values)
      if (s.phase != EditPhase.watching) s.fileName,
  ];
  if (names.isEmpty) return true;
  final discard = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Nicht gespeicherte Änderungen'),
      content: Text(
        'Diese Änderungen gehen verloren:\n\n'
        '${names.map((n) => '• $n').join('\n')}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Abbrechen'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Änderungen verwerfen'),
        ),
      ],
    ),
  );
  return discard ?? false;
}

Future<void> confirmLogout(BuildContext context, WidgetRef ref) async {
  final editor = ref.read(markdownEditorProvider.notifier);
  final session = ref.read(sessionProvider.notifier);
  if (!await confirmDiscardChanges(context, ref)) return;
  editor.closeAll();
  await session.logout();
}

/// The "Editor" tab: the open Markdown files, one tab each.
class EditorScreen extends ConsumerWidget {
  const EditorScreen({super.key});

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    MarkdownFile file,
  ) async {
    if (file.saving || !file.isChanged) return;
    // Read now: this screen is gone if the session expires while saving.
    final editor = ref.read(markdownEditorProvider.notifier);
    editor.setSaving(file, true);
    try {
      // Current state: someone may have added, replaced or released a
      // version since the file was opened.
      final doc = await ref.read(apiProvider).document(file.uuid);
      if (!context.mounted) return;
      final overwrite = await showDialog<bool>(
        context: context,
        builder: (_) => _SaveDialog(
          file: file,
          document: doc,
          approvalGated:
              effectiveApprovalMode(
                ref.read(documentTypesBySlugProvider),
                doc.documentType,
              ) !=
              'none',
        ),
      );
      if (overwrite == null) return;
      final saved = await editor.save(file, overwrite: overwrite);
      if (context.mounted) {
        showSnack(
          context,
          'Version ${saved.number} gespeichert'
          '${saved.isPending ? ' — wartet auf Freigabe.' : '.'}',
        );
      }
    } on ApiException catch (e) {
      if (!context.mounted) return;
      if (e.isForbidden) {
        ref
            .read(deniedActionsProvider.notifier)
            .deny(file.documentType, 'upload_version');
      }
      showSnack(context, 'Nicht gespeichert: ${e.detail}');
    } finally {
      editor.setSaving(file, false);
    }
  }

  Future<void> _close(
    BuildContext context,
    WidgetRef ref,
    MarkdownFile file,
  ) async {
    if (file.saving) return;
    if (file.isChanged) {
      final save = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Änderungen speichern?'),
          content: Text('„${file.title}“ hat nicht gespeicherte Änderungen.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Abbrechen'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Verwerfen'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Speichern…'),
            ),
          ],
        ),
      );
      if (save == null || !context.mounted) return;
      if (save) {
        await _save(context, ref, file);
        if (file.isChanged || !context.mounted) return;
      }
    }
    ref.read(markdownEditorProvider.notifier).close(file.uuid);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(markdownEditorProvider);
    if (state.files.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Editor')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Keine Datei geöffnet. Markdown-Dateien öffnen Sie im Dokument '
              'unter „Versionen“ mit „Bearbeiten“. Neue Dateien erstellen Sie '
              'in „Dokumente“ über den Pfeil neben „Hochladen“.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Material(
              color: Theme.of(context).colorScheme.surfaceContainer,
              child: SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final f in state.files)
                      _FileTab(
                        file: f,
                        active: f.uuid == state.activeUuid,
                        onTap: () => ref
                            .read(markdownEditorProvider.notifier)
                            .activate(f.uuid),
                        onClose: () => _close(context, ref, f),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(),
            Expanded(
              // All files stay mounted: each keeps its scroll position and
              // undo history.
              child: IndexedStack(
                index: state.files.indexWhere(
                  (f) => f.uuid == state.activeUuid,
                ),
                children: [
                  for (final f in state.files)
                    ExcludeFocus(
                      // key: a document closed and opened again is a new file
                      key: ObjectKey(f),
                      excluding: f.uuid != state.activeUuid,
                      child: _FileEditor(
                        file: f,
                        onSave: () => _save(context, ref, f),
                        onShowDocument: () => ref
                            .read(pendingDeepLinkProvider.notifier)
                            .open(Uri.parse('luvi-dms://doc/${f.uuid}')),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FileTab extends StatelessWidget {
  final MarkdownFile file;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClose;

  const _FileTab({
    required this.file,
    required this.active,
    required this.onTap,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.only(left: 12, right: 4),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? scheme.primary : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Row(
          children: [
            ListenableBuilder(
              listenable: file.controller,
              builder: (_, _) => file.isChanged
                  ? Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.circle,
                        size: 9,
                        color: scheme.tertiary,
                        semanticLabel: 'Nicht gespeichert',
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 200),
              child: Text(file.title, overflow: TextOverflow.ellipsis),
            ),
            IconButton(
              tooltip: 'Schließen',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 16),
              onPressed: file.saving ? null : onClose,
            ),
          ],
        ),
      ),
    );
  }
}

class _FileEditor extends StatelessWidget {
  final MarkdownFile file;
  final VoidCallback onSave;
  final VoidCallback onShowDocument;

  const _FileEditor({
    required this.file,
    required this.onSave,
    required this.onShowDocument,
  });

  Future<void> _insertPicture(BuildContext context) async {
    final result = await FilePicker.pickFiles(
      type: FileType.image,
      withData: true,
    );
    final picked = result?.files.firstOrNull;
    final bytes = picked?.bytes;
    if (picked == null || bytes == null) return;
    final uri = await embeddedImageUri(bytes);
    if (uri != null) {
      file.controller.insertPicture(uri, picked.name);
    } else if (context.mounted) {
      showSnack(context, 'Dieses Bildformat wird nicht unterstützt.');
    }
  }

  /// Tab indents instead of leaving the text field.
  void _insertIndent() {
    final value = file.controller.value;
    if (!value.selection.isValid) return;
    final start = value.selection.start;
    file.controller.value = value
        .replaced(value.selection, '    ')
        .copyWith(selection: TextSelection.collapsed(offset: start + 4));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): onSave,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true): onSave,
        const SingleActivator(LogicalKeyboardKey.tab): _insertIndent,
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'v${file.versionNumber} · ${file.fileName}',
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Bild einfügen',
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  onPressed: () => _insertPicture(context),
                ),
                IconButton(
                  tooltip: 'Zum Dokument',
                  icon: const Icon(Icons.description_outlined),
                  onPressed: onShowDocument,
                ),
                const SizedBox(width: 8),
                ListenableBuilder(
                  listenable: file.controller,
                  builder: (_, _) => FilledButton.icon(
                    onPressed: file.saving || !file.isChanged ? null : onSave,
                    icon: const Icon(Icons.save_outlined, size: 18),
                    label: Text(file.saving ? 'Speichert…' : 'Speichern'),
                  ),
                ),
              ],
            ),
          ),
          EditorsBanner(
            uuid: file.uuid,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final margin = (constraints.maxWidth - 800) / 2;
                return TextField(
                  controller: file.controller,
                  expands: true,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textAlignVertical: TextAlignVertical.top,
                  style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
                  // The default strut would force one height on all lines and
                  // cut off headings and pictures.
                  strutStyle: StrutStyle.disabled,
                  decoration: InputDecoration(
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: margin < 20 ? 20 : margin,
                      vertical: 16,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// New version or overwrite, with the same rules as for files edited in an
/// external program. Pops true for overwrite, false for a new version.
class _SaveDialog extends StatelessWidget {
  final MarkdownFile file;
  final Document document;
  // Approvals may apply to this type (client-side resolved, warning only).
  final bool approvalGated;

  const _SaveDialog({
    required this.file,
    required this.document,
    required this.approvalGated,
  });

  @override
  Widget build(BuildContext context) {
    final base = file.versionNumber;
    final pending = document.latestPendingVersion?.number;
    final latest = document.versions.fold(
      base,
      (n, v) => v.number > n ? v.number : n,
    );
    final stored = document.versions.where((v) => v.number == base).firstOrNull;
    final canOverwrite =
        pending == null && !document.inComplianceMode && stored != null;

    final warnings = [
      if (latest > base)
        'Version $latest ist neuer als die bearbeitete Version $base. Deren '
            'Änderungen sind in Ihrem Text nicht enthalten.',
      if (stored != null && stored.checksumSha256 != file.checksum)
        'Die Datei der Version $base wurde seit dem Öffnen von jemandem '
            'ersetzt. Deren Änderungen sind in Ihrem Text nicht enthalten.',
    ];
    final notes = [
      if (pending != null)
        'Version $pending wartet auf Freigabe: Die Änderung ersetzt deren '
            'Datei, eine weitere Version ist bis zur Freigabe nicht möglich.'
      else if (document.inComplianceMode)
        'Dieses Dokument unterliegt der Aufbewahrungspflicht: Die Änderung '
            'kann nur als neue Version gespeichert werden.'
      else if (canOverwrite)
        'Als neue Version speichern oder Version $base direkt überschreiben? '
            'Beim Überschreiben geht der bisherige Inhalt der Version $base '
            'verloren.',
      if (pending == null && approvalGated)
        'Dieser Typ erfordert eine Freigabe — das Ergebnis wartet auf '
            'Freigabe, bevor es zum Dokument wird.',
    ];

    return AlertDialog(
      title: const Text('Änderungen speichern'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(w)),
                  ],
                ),
              ),
            Text(notes.join('\n\n')),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Abbrechen'),
        ),
        if (canOverwrite)
          OutlinedButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Version $base überschreiben'),
          ),
        // The server routes this upload into a pending version.
        FilledButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(
            pending != null
                ? 'Version $pending ersetzen'
                : 'Als Version ${latest + 1} speichern',
          ),
        ),
      ],
    );
  }
}
