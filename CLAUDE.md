# DMS Flutter Client

Flutter client for the company DMS server (Django/DRF). The contract is
`client-specification.md` + `client-api-schema.yml` — read the spec before
changing API-facing code.

## Run

```sh
flutter run -d linux          # dev server default: http://localhost:8000/api/v1
flutter test
flutter analyze
```

The server URL is entered on the login screen and persisted (with the Knox
token) in flutter_secure_storage.

## Structure

- `lib/src/api/api_client.dart` — hand-written Dio client, one method per
  endpoint; maps domain errors (`compliance_locked`, `duplicate_file`,
  `invalid_metadata`) to `ApiException`; any 401 triggers `onUnauthorized`
  (session drop → login screen).
- `lib/src/models/models.dart` — wire models, parsed tolerantly
  (`archived`/booleans may arrive as strings). `mergedMetadataFields` walks
  `parent_slug` to build the inherited metadata field set per type.
- `lib/src/state/session.dart` — Riverpod session (login/restore/logout),
  `documentTypesProvider` (fetched once per session).
- `lib/src/state/notifications.dart` + `state/watches.dart` — unread inbox
  count polled every 45 s (no push channel exists) and the session-cached
  watch set with optimistic document/type toggles.
- `lib/src/state/document_feed.dart` — live document feed: one SSE
  connection to `/events/` per session (`parseDocumentFeed` in
  `api_client.dart`), reconnect after 5 s, then a `DocumentChange.resync`
  (uuid null) because the server keeps no history. Detail screen reloads on
  its uuid (500 ms debounce), the list reloads its page on any change (1 s).
  Extraction polling stays as the fallback while disconnected.
- `lib/src/state/editors.dart` — editing notices: `EditingAnnouncement`
  (PUT `…/editing/` now + every 30 s, DELETE on stop) runs while the
  metadata edit screen is open and for the life of a round-trip edit
  session; `documentEditorsProvider` collects other users'
  `document_editing` events (dropped after `expires_in` unless repeated),
  shown by `widgets/editors_banner.dart` on detail + edit screens. Notice
  only — the server does not lock.
- `lib/src/state/markdown_editor.dart` — the open Markdown files
  (`MarkdownFile`: text controller, base version + checksum, saved text), one
  per document, shown as tabs by `screens/editor_screen.dart` in the "Editor"
  tab (always in the rail; in the bottom bar only while files are open).
  Saving reloads the document, then offers new version / overwrite with the
  rules of the round-trip banner and warns when the base version is outdated.
  New files: arrow next to "Hochladen" → `UploadScreen(newMarkdown: true)`
  uploads `# <title>` as version 1 and opens it.
  Files survive an expired session (same user logs in again → still open).
  `confirmDiscardChanges` guards logout, self-update and window close
  (`AppLifecycleListener.onExitRequested` in `main.dart`, desktop only).
- `lib/src/widgets/markdown_controller.dart` — live styling: a
  `TextEditingController` whose `buildTextSpan` draws markup at almost zero
  size except in the line of the cursor. The spans must keep exactly the
  length of the text (a `WidgetSpan` counts as one character). Inline base64
  pictures are swapped for `bild:<hash>` on load and restored on save.
  "Bild einfügen" converts a file with `util/embedded_image.dart` (JPEG, at
  most 1200 px wide, target 150 KB; small PNG/JPEG/GIF stay unchanged).
- `lib/src/state/deep_links.dart` — `luvi-dms://doc/<uuid>` and
  `luvi-dms://<tab>` links via `app_links`; `HomeScreen` switches tab / pushes
  the detail (a link received before login waits). Linux: the runner is single
  instance (a second launch forwards its link and raises the window), the
  scheme is registered by `linux/packaging/install.sh`. Android: intent filter
  in the manifest. Server notification emails carry these links.
- `lib/src/state/app_update.dart` — once per run, asks the GitHub API for
  the latest release (repo must be public, no token) and compares with
  `package_info_plus`; a newer tag shows a banner in the home shell that
  opens the release page. Failures are silent.
- `lib/src/screens/` — login, home shell (rail ≥700px / bottom nav),
  document list (compact search field + type dropdown, type tree as an
  inline collapsible sidebar ≥760px content width / overlay drawer below,
  Active/All/Archived, date range, metadata filters, sort control, infinite
  scroll — a non-empty query feeds the same card grid from `/search/`
  instead, and hides the date/metadata chips that endpoint cannot apply;
  headlines are discarded), document detail (in-app PDF viewer with server-image pager
  fallback, metadata card, versions, comments
  card — affordances driven by server-resolved `can_edit`/`can_delete`, composer
  shown optimistically and dropped per type on 403 — timeline, download & open,
  archive, extraction polling), index browser (drill nodes → leaf document
  list), notification inbox (unread filter, mark read / read-all,
  email-preference dialog; rows render from `payload`, tap deep-links to the
  document unless it was deleted).
- `lib/src/widgets/sort_control.dart` — the `ordering` parameter as a filter-bar
  chip (key menu) plus a direction toggle. Both defaults are sent explicitly
  (`-date_added` browsing, `-rank` searching) and swap when a query is
  entered/cleared unless the user picked a sort themselves; metadata keys
  (`metadata__<key>`) come from the selected type's merged field set. Server
  400 `invalid_ordering` falls back to the default instead of erroring out.
- `lib/src/widgets/file_drag.dart` — `FileDragSource` (super_drag_and_drop):
  drag a file out to mail drafts/file managers (desktop only). The drag
  starts at once and the download (via the *download* route, audited — also
  for cancelled drags) starts with it in the background. Files land in the
  XDG Downloads folder, not /tmp — snap/flatpak Thunderbird has a private
  /tmp and attaches 0 bytes; existing files there are never overwritten; the `file://` URI is a *lazy* value the target's data
  request awaits. That future must never throw (native side blocks on it).
  Every drag (`dragSpecFor`) hands out the PDF rendition where the server
  has one (`canDownloadAsPdf` mirrors its `CONVERTED_MIMES`), else the
  original. Used by document cards (current = newest
  released version) and the version rows' download/PDF buttons. Drags carry
  `fileDragLocalData` so the upload `DropRegion`s (list, inbox) ignore them —
  don't reintroduce desktop_drop, its GTK handlers collide with
  super_native_extensions' on the same view.
- `lib/src/widgets/timeline.dart` — the §6 vertical timeline: version anchor
  cards, grouped view/download events, collapsed ±N diff chips, hidden
  versions struck through, comment nodes (soft-deleted ones stay, struck
  through with "removed by" hint; `comment_*` audit rows are suppressed as
  duplicates of the nodes), `replace_diff` events (what an in-place file
  replacement changed, timestamped at re-extraction, no actor) reusing the
  same diff chips.

## Conventions

- **The UI is German.** Strings are hardcoded German in place — there is no
  ARB/gen-l10n setup and no second locale. New user-facing text goes in
  German directly. `main()` pins `Intl.defaultLocale = 'de_DE'` and
  `MaterialApp` ships `flutter_localizations` with `locale: de_DE`, so stock
  Material widgets (date picker, text-selection menu) and every `DateFormat`
  in `util/format.dart` are German too. `intl` is pinned to `^0.20.2` by
  `flutter_localizations` — do not raise it. Wire vocabulary stays English:
  enum names, audit action codes, ACL permission codes, `ordering` keys,
  metadata keys. Where such a code is shown to the user, translate it at the
  display site (`FieldTypeLabel.label`, `aclPermissionLabel`, the audit label
  maps in `widgets/timeline.dart` and `screens/notifications_screen.dart`).
  Server-produced error `detail` strings pass through untranslated.
- Monetary metadata values are decimal **strings** on the wire — never parse
  to double (use `decimal` when arithmetic is needed).
- Multipart uploads: `metadata` must be a JSON-encoded *string* form field.
- View vs. download are separate server routes with separate audit actions and
  permissions. Anything rendered *inside* the app fetches
  `…/versions/{n}/view/pdf` (needs only `view`, logged as a view, seek Ranges
  deduped server-side); only an explicit Download/open-externally action may
  call `…/download` or `…/download/pdf` (needs `download`, logged as one).
  Exception: the Markdown editor loads the source through `…/download`.
- Detail-screen preview: PDFs (and odt/ods/docx/xlsx/drawio/md via `…/view/pdf`) render
  in-app with pdfrx/pdfium — real text layer, select/copy. Markdown likewise:
  the server renders it with its `md-template` document and 404s without it,
  or when the stored mime type is still `text/plain` (files stored before the
  server knew `text/markdown`). Other formats, and PDF fetch failures, use the server preview
  images (`/preview/?size=thumb|preview&page=N`, token header); 404 →
  mime-type icon fallback. List thumbnails always use the server previews.
  Preview URLs never change across edits (server sends no-cache + ETag), so
  when a detail reload shows a changed `Document.previewRevision` it lands in
  `ApiClient.previewRevisions` → `&r=` on every preview URL of that uuid and
  a `view/pdf` refetch.
- Compliance mode: hide delete/replace-file actions, show the lock badge;
  archive stays available.
- Branding: display name "LUVI Docs" (Android label, GTK/Win32 window title,
  Windows version resource, `MaterialApp.title`); the package/binary stays
  `dms_client`. Icons come from `assets/icon/` via `flutter pub run
  flutter_launcher_icons` (see the pubspec block) — Linux is wired by hand in
  `linux/runner/my_application.cc`.

## Status

M1 (read/browse), M2 (write: upload with typed metadata form + camera
capture→PDF, edit, new version/replace file, duplicate dialog, §5 permission
memory in `state/permissions.dart`), M3 (desktop round-trip editing:
`state/edit_sessions.dart` downloads to a temp dir, opens externally,
watches via `watcher`, debounces 2s + double-hash stability check, then the
detail screen shows a compliance-aware banner — new version vs replace in
place) and most of M4 (version hide/unhide with reason + re-extract,
change-type, index management UI, admin area under `screens/admin/` gated on
is_superuser: types + metadata fields + ACL editor, retention policies,
storages) implemented. Still open from M4: mobile share-sheet intake,
optional offline upload queue, global audit browser.

Notifications & watches hand-off implemented: Inbox tab with polled unread
badge, watch bells on document detail + type-tree nodes (a type watch covers
the subtree), @-mention autocomplete in the comment composer (`can_view:
false` users struck through), mention tokens styled in comment bodies.
odt/ods/docx/xlsx/drawio/md versions can be fetched as PDF
(`…/versions/{n}/download/pdf`) via the pdf icon on list cards, the detail
top bar, and version rows; PDF originals get the icon too for a uniform UI
(the route serves them as-is — `hasPdfRendition`). Note the
spec prose calling `mime_type` detail-only is outdated: the server now sends
it on document list and search rows too (null when all versions are hidden).

Version approvals hand-off implemented: types can require release of new
versions (`approval_mode`: none/required/four_eyes, null = inherit — admin
editor resolves the effective mode client-side by walking `parent_slug`).
`Document.currentVersion` now means newest visible *released* version (the
server keeps content/preview/mime_type there while a proposal is pending);
detail screen shows an amber "awaiting release" banner + per-version badges,
optimistic release buttons (`release_version` atom; plain 403 → §5 deny,
403 `approval_required` → four-eyes, button disabled with hint, tracked in
`_fourEyesBlocked`), the timeline renders the live `proposed_diff` ("what
changes if released") on pending version nodes and `version_release` audit
rows, and replace-file warns that it resets a released version to pending
(§7). Reject = the existing hide flow. List/search rows carry
`has_pending_release` (server addition, not in the spec yet) → the same
amber `PendingReleaseBadge` on the document card. No pending-approvals queue exists
server-side (§10).

Storage-binding hand-off implemented: retention policies carry a required
`storage` pk. The policy dialog picks it from `/storages/`, and with
`retention_years` filled the dropdown is filtered to object-locked S3
(`Storage.canHoldRetention`) — typing years clears an now-ineligible pick and
says so, and with no locked-S3 storage at all the years field is disabled with
a hint. The storages tab names the compliance policies bound to a storage
(the server refuses to drop its object lock while they exist; the client has
no toggle for it anyway). `DocumentType.storage` is only a *fallback* — the
type editor labels it as such and spells out the real destination, resolving
the inherited policy client-side via `effectiveRetentionPolicy` (walks
`parent_slug`, same caveat as the approval mode: display only).

ACL editor caveat: PUT acls body is `[{"group": <pk>, "permissions": [...]}]`
and there is no group listing API (spec §10) — groups are entered as raw ids.

Dev login: `claude` / `claude_password` on `http://localhost:8000`
(superuser). Server holds demo data: a "Roundtrip test" document (type
scratch, 2 versions) and a "By batch (edited)" index.

Document inbox hand-off implemented (`screens/inbox_screen.dart`): "Eingang"
tab (shown only when the `inboxAvailableProvider` probe of `GET inbox/`
succeeds — "Posteingang" stays the notification inbox), multi-file upload
by picker or drag & drop (one request), status filter chips. The list
polls every 4 s while the server reports any `processing` item (asked via
`?status=processing`, not read off the visible rows — under the "Bereit"
filter those rows are not listed). The review
screen shows the original file (`inbox/{uuid}/file/` — PDF/image; other
formats show the extracted `content`) next to a form pre-filled from
`suggestion` (marked "Vorschlag – bitte prüfen" via
`MetadataFormFields.suggestedKeys`); type change keeps same-key values;
non-empty `duplicate_of` shows a warning and accept then sends `force`.
Two accept buttons: "Übernehmen & öffnen" opens the new document,
"Übernehmen & weiter" moves to the next `ready` item (none → back to the list).
`DocumentType.description` is edited in the type editor and shown in the
inbox type picker.
