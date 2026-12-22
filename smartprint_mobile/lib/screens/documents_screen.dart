import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/document_item.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import 'print_settings_screen.dart';

enum _DocFilter { all, scanned, pdfs, images, studio, favorites }
enum _DocSort { newest, name, size }

class DocumentsScreen extends StatefulWidget {
  const DocumentsScreen({super.key});

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  _DocFilter _filter = _DocFilter.all;
  _DocSort _sort = _DocSort.newest;
  String _search = '';

  List<DocumentItem> _filteredAndSorted(List<DocumentItem> all) {
    final q = _search.trim().toLowerCase();
    final filtered = all.where((d) {
      if (q.isNotEmpty && !d.name.toLowerCase().contains(q)) return false;
      switch (_filter) {
        case _DocFilter.all:
          return true;
        case _DocFilter.scanned:
          return d.isScanned;
        case _DocFilter.pdfs:
          return d.isPdf;
        case _DocFilter.images:
          return d.isImage;
        case _DocFilter.studio:
          return d.isPhotoStudio || d.category == 'collage' || d.category == 'aadhaar';
        case _DocFilter.favorites:
          return d.isFavorite;
      }
    }).toList();

    switch (_sort) {
      case _DocSort.newest:
        filtered.sort((a, b) => b.addedAt.compareTo(a.addedAt));
        break;
      case _DocSort.name:
        filtered.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        break;
      case _DocSort.size:
        filtered.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
        break;
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final docs = _filteredAndSorted(state.documents);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Documents'),
        actions: [
          PopupMenuButton<_DocSort>(
            tooltip: 'Sort documents',
            icon: const Icon(Icons.sort_rounded),
            initialValue: _sort,
            onSelected: (s) => setState(() => _sort = s),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _DocSort.newest, child: Text('Sort: Newest')),
              PopupMenuItem(value: _DocSort.name, child: Text('Sort: Name (A-Z)')),
              PopupMenuItem(value: _DocSort.size, child: Text('Sort: Size (Largest)')),
            ],
          ),
          IconButton(
            tooltip: 'Import files',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => state.pickAndImportDocuments(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search_rounded),
                hintText: 'Search documents, scans, PDFs, photos...',
                suffixIcon: _search.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => setState(() => _search = ''),
                      )
                    : null,
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              scrollDirection: Axis.horizontal,
              children: [
                _chip(_DocFilter.all, 'All (${state.documents.length})'),
                _chip(_DocFilter.scanned, 'Scanned'),
                _chip(_DocFilter.pdfs, 'PDFs'),
                _chip(_DocFilter.images, 'Images'),
                _chip(_DocFilter.studio, 'Studio / ID'),
                _chip(_DocFilter.favorites, 'Favorites'),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: docs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.folder_open_rounded,
                              size: 52, color: Theme.of(context).colorScheme.outline),
                          const SizedBox(height: 10),
                          const Text('No documents here',
                              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                          const SizedBox(height: 6),
                          Text(
                            _filter == _DocFilter.all
                                ? 'Import PDFs, photos, DOCX, or TXT files to print and manage.'
                                : 'Try another filter or clear your search query.',
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          if (_filter == _DocFilter.all) ...[
                            const SizedBox(height: 14),
                            FilledButton.icon(
                              onPressed: () => state.pickAndImportDocuments(),
                              icon: const Icon(Icons.upload_file_rounded, size: 18),
                              label: const Text('Select Documents'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 84),
                    itemCount: docs.length,
                    itemBuilder: (_, idx) => _docTile(context, state, docs[idx]),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => state.pickAndImportDocuments(),
        icon: const Icon(Icons.upload_file_rounded),
        label: const Text('Import'),
      ),
    );
  }

  Widget _chip(_DocFilter f, String label) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: _filter == f,
        onSelected: (_) => setState(() => _filter = f),
      ),
    );
  }

  Widget _docTile(BuildContext context, AppState state, DocumentItem doc) {
    final dateStr = DateFormat('MMM d').format(doc.addedAt);
    return Card(
      margin: const EdgeInsets.only(bottom: 9),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: doc.isImage
            ? ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.file(
                  File(doc.path),
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Icon(Icons.image_rounded),
                ),
              )
            : Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  doc.isPdf ? Icons.picture_as_pdf_rounded : Icons.description_rounded,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                doc.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
            ),
            if (doc.isFavorite)
              const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Icons.star_rounded, size: 15, color: AppTheme.warning),
              ),
          ],
        ),
        subtitle: Text(
          '${doc.categoryLabel} • ${doc.formattedSize} • $dateStr',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        onTap: () => _previewDocument(context, state, doc),
        trailing: PopupMenuButton<String>(
          onSelected: (action) async {
            if (action == 'print') {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
              );
            } else if (action == 'share') {
              await Share.shareXFiles([XFile(doc.path)], text: doc.name);
            } else if (action == 'fav') {
              await state.toggleFavoriteDoc(doc);
            } else if (action == 'rename') {
              _showRenameDialog(context, state, doc);
            } else if (action == 'delete') {
              await state.deleteDoc(doc);
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'print', child: Text('Print')),
            const PopupMenuItem(value: 'share', child: Text('Share')),
            PopupMenuItem(
              value: 'fav',
              child: Text(doc.isFavorite ? 'Remove Favorite' : 'Add Favorite'),
            ),
            const PopupMenuItem(value: 'rename', child: Text('Rename')),
            const PopupMenuItem(value: 'delete', child: Text('Delete')),
          ],
        ),
      ),
    );
  }

  Future<void> _previewDocument(
    BuildContext context,
    AppState state,
    DocumentItem doc,
  ) async {
    if (doc.isDocx || doc.isText) {
      final text = await state.docService.extractText(doc);
      if (!context.mounted) return;
      showDialog(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: SingleChildScrollView(
              child: Text(text.isEmpty ? '(Empty document)' : text),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
                );
              },
              child: const Text('Print as PDF'),
            ),
          ],
        ),
      );
      return;
    }
    await OpenFilex.open(doc.path);
  }

  void _showRenameDialog(
    BuildContext context,
    AppState state,
    DocumentItem doc,
  ) {
    final controller = TextEditingController(text: doc.name);
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Rename Document'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              await state.renameDoc(doc, controller.text);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
