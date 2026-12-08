import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';

/// App-owned native consent; never sends a path or bookmark to a host client.
class ExternalFoldersPage extends StatefulWidget {
  const ExternalFoldersPage({super.key});

  @override
  State<ExternalFoldersPage> createState() => _ExternalFoldersPageState();
}

typedef _ExternalFolder = ({
  String id,
  String name,
  String? alias,
  String? guestPath,
  bool? writable,
});

class _ExternalFoldersPageState extends State<ExternalFoldersPage> {
  static const _channel = MethodChannel('dsh/external-folders');
  static final _mountAlias = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$');
  List<_ExternalFolder> _folders = [];
  bool _busy = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_update());
  }

  Future<void> _revoke(String id) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return AlertDialog(
          title: Text(l10n.externalFoldersRemove),
          content: Text(l10n.externalFoldersRevokeBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(MaterialLocalizations.of(dialogContext).cancelButtonLabel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.externalFoldersRemove),
            ),
          ],
        );
      },
    );
    if (mounted && accepted == true) {
      await _update(method: 'remove', arguments: {'id': id});
    }
  }

  Future<void> _configureMount(_ExternalFolder folder) async {
    var alias = folder.alias ?? '';
    var writable = folder.writable ?? false;
    final arguments = await showDialog<Map<String, Object>>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final normalized = alias.trim();
            final validAlias = _mountAlias.hasMatch(normalized);
            final duplicate = _folders.any(
              (other) => other.id != folder.id &&
                  other.alias?.toLowerCase() == normalized.toLowerCase(),
            );
            return AlertDialog(
              scrollable: true,
              title: Text(l10n.externalFoldersMountConfigure),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(folder.name, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  Text(l10n.externalFoldersMountScope),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: folder.alias,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (value) => setDialogState(() => alias = value),
                    decoration: InputDecoration(
                      labelText: l10n.externalFoldersMountAlias,
                      helperText: l10n.externalFoldersMountAliasRules,
                      helperMaxLines: 3,
                      errorText: duplicate ? l10n.externalFoldersMountAliasTaken : null,
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l10n.externalFoldersMountAllowWrites),
                    value: writable,
                    onChanged: (value) => setDialogState(() => writable = value),
                  ),
                  Text(l10n.externalFoldersMountWriteback),
                  if (folder.alias != null) ...[
                    const SizedBox(height: 8),
                    Text(l10n.externalFoldersMountDisableBody),
                  ],
                ],
              ),
              actions: [
                if (folder.alias != null)
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, <String, Object>{
                      'id': folder.id,
                      'enabled': false,
                    }),
                    child: Text(l10n.externalFoldersMountDisable),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: Text(MaterialLocalizations.of(dialogContext).cancelButtonLabel),
                ),
                FilledButton(
                  onPressed: validAlias && !duplicate
                      ? () => Navigator.pop(dialogContext, <String, Object>{
                          'id': folder.id,
                          'enabled': true,
                          'alias': normalized,
                          'writable': writable,
                        })
                      : null,
                  child: Text(l10n.externalFoldersMountSave),
                ),
              ],
            );
          },
        );
      },
    );
    if (mounted && arguments != null) {
      await _update(method: 'configureMount', arguments: arguments);
    }
  }

  Future<void> _update({String? method, Map<String, Object>? arguments}) async {
    if (method != null && _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (method != null) {
        await _channel.invokeMethod<void>(method, arguments);
      }
      final rows = await _channel.invokeListMethod<Object?>('list') ?? [];
      final folders = <_ExternalFolder>[];
      for (final row in rows) {
        if (row is! Map<Object?, Object?>) continue;
        if (row case {'id': final String id, 'name': final String name}) {
          final alias = row['alias'];
          final guestPath = row['guestPath'];
          final writable = row['writable'];
          folders.add((
            id: id,
            name: name,
            alias: alias is String ? alias : null,
            guestPath: guestPath is String ? guestPath : null,
            writable: writable is bool ? writable : null,
          ));
        }
      }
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
            leading: const Icon(AppIcons.files),
            title: Text(folder.name),
            subtitle: folder.guestPath == null
                ? null
                : Text(l10n.externalFoldersMountPath(folder.guestPath!)),
            onTap: _busy
                ? null
                : () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => _ExternalFolderBrowser(id: folder.id, title: folder.name),
                    ),
                  ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: l10n.externalFoldersMountConfigure,
                  onPressed: _busy ? null : () => _configureMount(folder),
                  icon: const Icon(AppIcons.settings),
                ),
                IconButton(
                  tooltip: l10n.externalFoldersRemove,
                  onPressed: _busy ? null : () => _revoke(folder.id),
                  icon: const Icon(AppIcons.stopSharing),
                ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(AppIcons.newFolder),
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

  Future<void> _copy(String name) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return AlertDialog(
          title: Text(l10n.externalFoldersCopy),
          content: Text(l10n.externalFoldersCopyBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(MaterialLocalizations.of(dialogContext).cancelButtonLabel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(l10n.externalFoldersCopy),
            ),
          ],
        );
      },
    );
    if (!mounted || accepted != true || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? relativePath;
    try {
      relativePath = await _channel.invokeMethod<String>('copyIntoWorkspace', {
        'id': widget.id,
        'components': [...widget.components, name],
      });
      if (relativePath == null && mounted) setState(() => _error = 'unavailable');
    } on PlatformException catch (error) {
      if (mounted) setState(() => _error = error.code);
    } on MissingPluginException {
      if (mounted) setState(() => _error = 'unavailable');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    final copiedPath = relativePath;
    if (!mounted || copiedPath == null) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.externalFoldersCopied),
        content: SelectableText(copiedPath),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(MaterialLocalizations.of(dialogContext).closeButtonLabel),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = switch (_error) {
      null => null,
      'engine_busy' => l10n.externalFoldersEngineBusy,
      'file_too_large' => l10n.externalFoldersFileTooLarge,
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
              icon: const Icon(AppIcons.retry),
            ),
          ),
        if (!_busy && error == null && _entries.isEmpty)
          ListTile(title: Text(l10n.externalFoldersNoEntries)),
        if (error == null)
          for (final entry in _entries)
            ListTile(
              leading: Icon(entry.isDirectory ? AppIcons.files : AppIcons.shareFile),
              title: Text(entry.name),
              onTap: _busy || widget.components.length >= 32
                  ? null
                  : !entry.isDirectory
                  ? () => _copy(entry.name)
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
