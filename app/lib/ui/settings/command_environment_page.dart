import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';

class CommandEnvironmentPage extends StatefulWidget {
  const CommandEnvironmentPage({super.key});

  @override
  State<CommandEnvironmentPage> createState() => _CommandEnvironmentPageState();
}

typedef _Variable = ({String name, bool enabled});

class _CommandEnvironmentPageState extends State<CommandEnvironmentPage> {
  static const _channel = MethodChannel('dsh/command-environment');
  final _search = TextEditingController();
  List<_Variable> _variables = [];
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh([Future<void> Function()? mutation]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await mutation?.call();
      final rows = await _channel.invokeListMethod<Object?>('list') ?? [];
      if (!mounted) return;
      setState(() {
        _variables = [
          for (final row in rows)
            if (row case {'name': final String name, 'enabled': final bool enabled})
              (name: name, enabled: enabled),
        ];
      });
    } on PlatformException {
      if (mounted) setState(() => _failed = true);
    } on MissingPluginException {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([_Variable? variable]) async {
    final entry = await showDialog<({String name, String value})>(
      context: context,
      builder: (_) => _VariableEditor(variable: variable),
    );
    if (!mounted || entry == null) return;
    if (variable == null && _variables.any((row) => row.name == entry.name)) {
      setState(() => _failed = true);
      return;
    }
    await _refresh(() => _channel.invokeMethod<void>('save', {
      'name': entry.name,
      'value': entry.value,
      'enabled': variable?.enabled ?? true,
    }));
  }

  Future<void> _reveal(_Variable variable) async {
    try {
      final value = await _channel.invokeMethod<String>('reveal', {'name': variable.name});
      if (!mounted || value == null) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(variable.name),
          content: SingleChildScrollView(child: SelectableText(value)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(MaterialLocalizations.of(dialogContext).closeButtonLabel),
            ),
          ],
        ),
      );
    } on PlatformException {
      if (mounted) setState(() => _failed = true);
    } on MissingPluginException {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _delete(_Variable variable) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.iosCommandEnvDelete),
        content: Text(variable.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(MaterialLocalizations.of(dialogContext).cancelButtonLabel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.iosCommandEnvDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _refresh(() => _channel.invokeMethod<void>('delete', {'name': variable.name}));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final query = _search.text.trim().toLowerCase();
    final matches = _variables
        .where((variable) => variable.name.toLowerCase().contains(query))
        .toList();
    return AppPage.list(
      title: l10n.iosCommandEnvTitle,
      subtitle: Text(l10n.iosCommandEnvSubtitle),
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_failed) ListTile(title: Text(l10n.iosCommandEnvFailed)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: TextField(
            controller: _search,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: l10n.iosCommandEnvSearch,
              prefixIcon: const Icon(AppIcons.search),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      onPressed: () => setState(_search.clear),
                      tooltip: l10n.iosCommandEnvClearSearch,
                      icon: const Icon(AppIcons.close),
                    ),
            ),
          ),
        ),
        if (!_busy && !_failed && matches.isEmpty)
          ListTile(
            title: Text(
              _variables.isEmpty
                  ? l10n.iosCommandEnvEmpty
                  : l10n.iosCommandEnvNoMatches,
            ),
          ),
        for (final variable in matches)
          ListTile(
            key: ValueKey(variable.name),
            title: Text(variable.name),
            subtitle: const Text('••••••••'),
            onTap: _busy ? null : () => _edit(variable),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: _busy ? null : () => _reveal(variable),
                  tooltip: l10n.iosCommandEnvReveal,
                  icon: const Icon(AppIcons.showSecret),
                ),
                Switch(
                  value: variable.enabled,
                  onChanged: _busy
                      ? null
                      : (enabled) => _refresh(() => _channel.invokeMethod<void>('save', {
                          'name': variable.name,
                          'enabled': enabled,
                        })),
                ),
                IconButton(
                  onPressed: _busy ? null : () => _delete(variable),
                  tooltip: l10n.iosCommandEnvDelete,
                  icon: const Icon(AppIcons.delete),
                ),
              ],
            ),
          ),
        ListTile(
          leading: const Icon(AppIcons.add),
          title: Text(l10n.iosCommandEnvAdd),
          onTap: _busy ? null : () => _edit(),
        ),
      ],
    );
  }
}

class _VariableEditor extends StatefulWidget {
  const _VariableEditor({this.variable});

  final _Variable? variable;

  @override
  State<_VariableEditor> createState() => _VariableEditorState();
}

class _VariableEditorState extends State<_VariableEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.variable?.name);
  final _value = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.variable?.name ?? l10n.iosCommandEnvAdd),
      content: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.variable == null)
                TextFormField(
                  controller: _name,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(labelText: l10n.iosCommandEnvName),
                  validator: (value) => RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(value?.trim() ?? '')
                      ? null
                      : l10n.iosCommandEnvFailed,
                ),
              TextFormField(
                controller: _value,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(labelText: l10n.iosCommandEnvValue),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        TextButton(
          onPressed: () {
            if (_form.currentState?.validate() != true) return;
            Navigator.pop(context, (name: _name.text.trim(), value: _value.text));
          },
          child: Text(l10n.iosCommandEnvSave),
        ),
      ],
    );
  }
}
