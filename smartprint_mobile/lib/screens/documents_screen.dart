import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';

import '../models/document_item.dart';
import '../providers/app_state.dart';
import 'print_settings_screen.dart';

class DocumentsScreen extends StatefulWidget {
  const DocumentsScreen({super.key});

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  bool _favoritesOnly = false;
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final docs = state.documents.where((d) {
      if (_favoritesOnly && !d.isFavorite) return false;
      if (_search.isNotEmpty &&
          !d.name.toLowerCase().contains(_search.toLowerCase())) {
        return false;
      }
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Quick Print', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: 'Favorites only',
            icon: Icon(_favoritesOnly ? Icons.star : Icons.star_border),
            onPressed: () => setState(() => _favoritesOnly = !_favoritesOnly),
          ),
          IconButton(
            tooltip: 'Add files',
            icon: const Icon(Icons.add),
            onPressed: () => state.pickAndImportDocuments(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search PDF, JPG, PNG, DOCX, TXT...',
              ),
              onChanged: (v) => setState(() => _search = v),
            ),
          ),
          Expanded(
            child: docs.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_open, size: 52, color: Colors.grey),
                        const SizedBox(height: 10),
                        const Text('No documents found'),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          onPressed: () => state.pickAndImportDocuments(),
                          icon: const Icon(Icons.upload_file),
                          label: const Text('Select Documents'),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: docs.length,
                    itemBuilder: (_, idx) => _docTile(context, state, docs[idx]),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => state.pickAndImportDocuments(),
        icon: const Icon(Icons.add),
        label: const Text('Import'),
      ),
    );
  }

  Widget _docTile(BuildContext context, AppState state, DocumentItem doc) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: doc.isImage
            ? ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.file(
                  File(doc.path),
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Icon(Icons.image),
                ),
              )
            : Icon(
                doc.isPdf ? Icons.picture_as_pdf : Icons.description,
                size: 32,
                color: Theme.of(context).colorScheme.primary,
              ),
        title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text('${doc.extension.toUpperCase()} • ${doc.formattedSize}'),
        onTap: () => _previewDocument(context, state, doc),
        trailing: PopupMenuButton<String>(
          onSelected: (action) async {
            if (action == 'print') {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PrintSettingsScreen(document: doc),
                ),
              );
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
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PrintSettingsScreen(document: doc),
                  ),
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
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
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
