# Release 5.0.3 (72)

## Release notes

- Datums tonen nu ook de weekdag, zodat je sneller ziet wanneer iets plaatsvindt.
- Nieuwsbeheerders kunnen PDF-wedstrijdverslagen toevoegen aan nieuwsberichten.
- Open een wedstrijdverslag direct in de app, met scrollen en inzoomen.
- Nieuw gezamenlijk laadscherm met witte achtergrond, Minerva-logo en oranje
  laadcirkel terwijl de startgegevens worden opgehaald. Bij een fout kun je
  opnieuw proberen.

## Loading screen (Android and iOS)

The shared Flutter loading screen uses `assets/branding/loading_logo.png` on
a white background, with dark blue text and an orange progress indicator.
The launcher icon is unchanged. The asset directory is included in pubspec.yaml
for both platforms. The gate waits for registered startup requests, not every
detail view or PDF download. Three gate tests cover completion, retry and
timeout/stale requests; the updated screen was also rendered locally.
Rebuild both release artifacts to include this change. Check startup and retry
on Android and iOS before publication; this change has not been published.

## Required before publication

Run `supabase/news_pdf_attachments.sql` in the linked Supabase project's SQL
editor. This requires the existing `public.can_manage_home_news()` function.
The user ran the SQL. A subsequent service-role storage smoke test verified
the private bucket, 20 MB PDF-only configuration, upload, signed download,
anonymous denial and cleanup. This does not verify member/manager RLS access.

The private `news-documents` bucket accepts PDFs up to 20 MB. Only news managers
can upload, under their own user ID. Authenticated accounts can read through
short-lived signed URLs. Anonymous visitors cannot read these attachments.
The permanent reference and original filename are stored in `home_news.links`;
no signed URLs are persisted. Existing images and ordinary links are unchanged.
Removing a link does not delete its storage object, to avoid breaking other
news items referring to the same attachment. Cancelled uploads may leave
unreferenced objects; these can be cleaned up by an administrator after checking
references. Do not bulk-delete objects referenced by published news.

## Device acceptance checks

On both Android and iOS, using a news-manager account:

1. Add a short news item with a PDF from the system file picker.
2. Save, reopen the app, and confirm filename/link remain present.
3. As a regular member, tap 'Lees het wedstrijdverslag', scroll multiple pages,
   pinch to zoom, and return using the standard back button.
4. Edit the news item, remove/replace the attachment, and verify it persists.
5. Cancel the picker, select an invalid PDF, and simulate a connection failure.
6. Verify an ordinary member cannot upload to the storage bucket.

Do not publish before the storage migration and device acceptance checks pass.

## Isolated PDF tests (2026-11-21)

`flutter test --no-pub test/news_pdf_flow_test.dart` runs 16 checks across
Android and iOS TargetPlatform variants. All HTTP responses and file-picker
responses are simulated, using reserved `.invalid` hosts and fake credentials.
No production accounts, news items, notifications or storage objects are used.
PDF parsing and rendering use the actual local PDFium engine and a generated
two-page document, including a nonblank pixel check and a pinch zoom assertion.

Covered: successful upload and filename/reference retention, disabled upload
button while busy, cancellation, invalid/oversize rejection, failed upload and
retry, signed-URL generation, opening, scrolling, zooming, back navigation,
failed signing and failed download with recovery.

The tests exposed and fixed a Future-returning `setState` callback in both
PDF retry buttons. Rebuild release artifacts before publishing this fix.
These tests exercise the real Flutter widgets on the host, not native Android
or iOS binaries. Native file-picker UI, device-specific rendering and actual
authenticated manager/member permissions remain device acceptance checks.
