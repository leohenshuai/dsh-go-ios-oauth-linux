import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../shell/page_frame.dart';

/// App-owned native consent; never sends a path or bookmark to a host client.
class ExternalFoldersPage extends StatefulWidget {
  const ExternalFoldersPage({super.key});

  @override
  State<ExternalFoldersPage> createState() => _ExternalFoldersPageState();
}

class _ExternalFoldersPageState extends State<ExternalFoldersPage> {
  static const _channel = MethodChannel('dsh/external-folders');
  List<({String id, String name})> _folders = [];
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_update());
  }

  Future<void> _update({String? method, String? id}) async {
    if (method != null && _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (method != null) {
        await _channel.invokeMethod<void>(method, id == null ? null : {'id': id});
      }
      final rows = await _channel.invokeListMethod<Object?>('list') ?? [];
      final folders = <({String id, String name})>[
        for (final row in rows)
          if (row case {'id': final String id, 'name': final String name})
            (id: id, name: name),
      ];
      if (mounted) setState(() => _folders = folders);
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.code);
    } on MissingPluginException {
      if (mounted) setState(() => _error = 'unavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = switch (_error) {
      null => null,
      'engine_busy' => l10n.externalFoldersEngineBusy,
      'limit' => l10n.externalFoldersLimit,
      _ => l10n.externalFoldersFailed,
    };
    return AppPage.list(
      title: l10n.externalFoldersTitle,
      subtitle: Text(l10n.externalFoldersSubtitle),
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (error != null) ListTile(title: Text(error)),
        if (!_busy && error == null && _folders.isEmpty)
          ListTile(title: Text(l10n.externalFoldersEmpty)),
        for (final folder in _folders)
          ListTile(
            key: ValueKey(folder.id),
            leading: const Icon(Icons.folder_outlined),
            title: Text(folder.name),
            onTap: _busy
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => _ExternalFolderBrowser(id: folder.id, title: folder.name),
                    ),
                  ),
            trailing: IconButton(
              tooltip: l10n.externalFoldersRemove,
              onPressed: _busy ? null : () => _update(method: 'remove', id: folder.id),
              icon: const Icon(Icons.link_off),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.create_new_folder_outlined),
          title: Text(l10n.externalFoldersAdd),
          onTap: _busy ? null : () => _update(method: 'pick'),
        ),
      ],
    );
  }
}

class _ExternalFolderBrowser extends StatefulWidget {
  const _ExternalFolderBrowser({required this.id, required this.title, this.components = const []});

  final String id;
  final String title;
  final List<String> components;

  @override
  State<_ExternalFolderBrowser> createState() => _ExternalFolderBrowserState();
}

class _ExternalFolderBrowserState extends State<_ExternalFolderBrowser> {
  static const _channel = MethodChannel('dsh/external-folders');
  List<({String name, bool isDirectory})> _entries = [];
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final rows = await _channel.invokeListMethod<Object?>('browse', {
        'id': widget.id,
        'components': widget.components,
      }) ?? [];
      if (!mounted) return;
      setState(() {
        _entries = [
          for (final row in rows)
            if (row case {'name': final String name, 'isDirectory': final bool isDirectory})
              (name: name, isDirectory: isDirectory),
        ];
      });
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.code);
    } on MissingPluginException {
      if (mounted) setState(() => _error = 'unavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = switch (_error) {
      null => null,
      'engine_busy' => l10n.externalFoldersEngineBusy,
      _ => l10n.externalFoldersFailed,
    };
    return AppPage.list(
      title: widget.title,
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (error != null)
          ListTile(
            title: Text(error),
            trailing: IconButton(
              onPressed: _busy ? null : _load,
              tooltip: l10n.externalFoldersRetry,
              icon: const Icon(Icons.refresh),
            ),
          ),
        if (!_busy && error == null && _entries.isEmpty)
          ListTile(title: Text(l10n.externalFoldersNoEntries)),
        if (error == null)
          for (final entry in _entries)
            ListTile(
              leading: Icon(entry.isDirectory ? Icons.folder_outlined : Icons.description_outlined),
              title: Text(entry.name),
              onTap: _busy || !entry.isDirectory || widget.components.length >= 32
                  ? null
                  : () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => _ExternalFolderBrowser(
                          id: widget.id,
                          title: entry.name,
                          components: [...widget.components, entry.name],
                        ),
                      ),
                    ),
            ),
      ],
    );
  }
}
