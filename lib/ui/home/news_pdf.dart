import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../models/news_item.dart';
import '../components/app_back_button.dart';

const newsPdfLimit = 20 * 1024 * 1024;

String? validateNewsPdf(String name, Uint8List bytes) {
  if (!name.toLowerCase().endsWith('.pdf') ||
      bytes.length < 5 ||
      String.fromCharCodes(bytes.take(5)) != '%PDF-') {
    return 'Kies een geldig PDF-bestand.';
  }
  if (bytes.length > newsPdfLimit) return 'De PDF mag maximaal 20 MB zijn.';
  return null;
}

class NewsPdfUploadButton extends StatefulWidget {
  const NewsPdfUploadButton({
    super.key,
    required this.onAdded,
    required this.onBusy,
  });
  final ValueChanged<NewsLink> onAdded;
  final ValueChanged<bool> onBusy;

  @override
  State<NewsPdfUploadButton> createState() => _NewsPdfUploadButtonState();
}

class _NewsPdfUploadButtonState extends State<NewsPdfUploadButton> {
  bool _busy = false;
  String? _error;

  Future<void> _pick() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    widget.onBusy(true);
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        withData: true,
      );
      if (result == null || !mounted) return;
      final file = result.files.single;
      final bytes = file.bytes;
      if (bytes == null) throw StateError('Bestand kon niet worden gelezen.');
      final error = validateNewsPdf(file.name, bytes);
      if (error != null) {
        setState(() => _error = error);
        return;
      }
      final client = Supabase.instance.client;
      final user = client.auth.currentUser;
      if (user == null) throw StateError('Log opnieuw in.');
      final path = '${user.id}/${DateTime.now().microsecondsSinceEpoch}.pdf';
      await client.storage
          .from('news-documents')
          .uploadBinary(
            path,
            bytes,
            fileOptions: const FileOptions(contentType: 'application/pdf'),
          )
          .timeout(const Duration(seconds: 60));
      if (!mounted) return;
      widget.onAdded(
        NewsLink(
          url: client.storage.from('news-documents').getPublicUrl(path),
          label: file.name,
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'PDF uploaden mislukt. Controleer je verbinding en probeer opnieuw.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        widget.onBusy(false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OutlinedButton.icon(
        onPressed: _busy ? null : _pick,
        icon: _busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.picture_as_pdf_outlined),
        label: Text(_busy ? 'PDF uploaden...' : 'PDF toevoegen'),
      ),
      if (_error != null)
        Text(
          _error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ],
  );
}

class NewsPdfPage extends StatefulWidget {
  const NewsPdfPage({super.key, required this.url});
  final String url;
  @override
  State<NewsPdfPage> createState() => _NewsPdfPageState();
}

class _NewsPdfPageState extends State<NewsPdfPage> {
  late Future<Uri> _uri = _resolve();

  Future<Uri> _resolve() async {
    final uri = Uri.parse(widget.url);
    final bucket = Supabase.instance.client.storage.from('news-documents');
    final prefix = bucket.getPublicUrl('');
    if (widget.url.startsWith(prefix)) {
      final path = Uri.decodeComponent(widget.url.substring(prefix.length));
      return Uri.parse(await bucket.createSignedUrl(path, 3600));
    }
    if (uri.scheme != 'https') throw StateError('Ongeldige PDF-link');
    return uri;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      automaticallyImplyLeading: false,
      leadingWidth: 100,
      leading: AppBackButton(onPressed: () => Navigator.of(context).pop()),
      title: const Text('Wedstrijdverslag'),
    ),
    body: FutureBuilder<Uri>(
      future: _uri,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: () => setState(() {
                _uri = _resolve();
              }),
              child: const Text('PDF niet beschikbaar. Opnieuw proberen'),
            ),
          );
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        return PdfViewer.uri(
          snapshot.data!,
          key: ValueKey(_uri),
          params: PdfViewerParams(
            errorBannerBuilder: (context, error, stack, document) => Center(
              child: TextButton(
                onPressed: () => setState(() {
                  _uri = _resolve();
                }),
                child: const Text(
                  'PDF kon niet worden geopend. Opnieuw proberen',
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
