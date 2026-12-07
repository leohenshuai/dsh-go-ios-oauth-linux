import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/providers_state.dart';
import '../../state/speed_tier_state.dart';
import '../providers/model_speed_field.dart';
import '../theme/app_icons.dart';

/// A host preference, deliberately not a session model/effort mutation.
class SpeedTierButton extends ConsumerWidget {
  const SpeedTierButton({super.key, this.selection});
  final ModelSelection? selection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(speedTierProvider);
    final settings = source.value;
    final backend = ref.watch(providerBackendProvider);
    final l10n = context.l10n;
    final current = !source.isLoading && !source.hasError && settings != null;
    final label = current && settings.supportsSpeedTier
        ? speedTierLabel(l10n, settings.speedTier)
        : l10n.speedTierUnavailable;
    return IconButton(
      key: const ValueKey('chat-speed-tier'),
      tooltip: '${l10n.speedTierTitle}: $label · ${l10n.speedTierHostScope}',
      padding: const EdgeInsets.all(3),
      icon: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(AppIcons.speedTier, size: 18),
          Text(
            current && settings.supportsSpeedTier ? speedTierLabel(l10n, settings.speedTier) : '—',
            maxLines: 1,
            style: const TextStyle(fontSize: 8),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      onPressed: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _SpeedTierMenu(backend: backend, selection: selection),
      ),
    );
  }
}

class _SpeedTierMenu extends ConsumerStatefulWidget {
  const _SpeedTierMenu({required this.backend, this.selection});
  final ProviderBackend? backend;
  final ModelSelection? selection;

  @override
  ConsumerState<_SpeedTierMenu> createState() => _SpeedTierMenuState();
}

class _SpeedTierMenuState extends ConsumerState<_SpeedTierMenu> {
  bool _saving = false;
  String? _error;

  Future<void> _save(ProviderSpeedTier tier, ProviderSettings settings) async {
    final backend = widget.backend;
    if (_saving || backend == null || !identical(backend, ref.read(providerBackendProvider))) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await backend.setSpeedTier(tier, expectedRevision: settings.revision);
      if (!mounted || !identical(backend, ref.read(providerBackendProvider))) return;
      // Only a new authoritative read-back may display the saved preference.
      ref.invalidate(speedTierProvider);
    } catch (error) {
      if (mounted && identical(backend, ref.read(providerBackendProvider))) {
        setState(() => _error = describeProviderError(error));
        ref.invalidate(speedTierProvider);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = ref.watch(speedTierProvider);
    final backend = ref.watch(providerBackendProvider);
    final active = backend != null && identical(backend, widget.backend);
    final settings = active && !source.isLoading && !source.hasError ? source.value : null;
    final enabled = !_saving && settings?.supportsSpeedTier == true && settings?.writable == true;
    final selection = widget.selection;
    final model = settings == null || selection == null ? null : speedModelSettings(settings, selection);
    final notice = settings?.supportsSpeedTier == true && selection != null
        ? speedModelNotice(settings!, selection)
        : null;
    final warning = switch (notice) {
      SpeedModelNotice.gptFallback => l10n.speedTierGptFallback,
      SpeedModelNotice.xaiFallback => l10n.speedTierXaiFallback,
      SpeedModelNotice.unsupported => l10n.speedTierUnsupportedModel,
      _ => null,
    };
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.speedTierTitle, style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text('${backend?.hostLabel ?? l10n.speedTierUnavailable} · ${l10n.speedTierHostScope}'),
                  if (model?.override != null) Text(l10n.speedTierOverrideShort),
                  if (warning != null)
                    Text(switch (notice) {
                      SpeedModelNotice.gptFallback || SpeedModelNotice.xaiFallback => l10n.speedTierFallbackShort,
                      _ => l10n.speedTierUnsupportedShort,
                    }, key: const ValueKey('speed-model-result')),
                  if (source.isLoading || _saving) const LinearProgressIndicator(),
                  if (!active || (!source.isLoading && !source.hasError && settings?.supportsSpeedTier != true))
                    Text(l10n.speedTierUnavailable),
                  if (source.hasError) Text(describeProviderError(source.error!)),
                  if (settings != null && !settings.writable) Text(l10n.speedTierReadOnly),
                ],
              ),
            ),
            for (final tier in ProviderSpeedTier.values)
              ListTile(
                enabled: enabled,
                title: Text(speedTierLabel(l10n, tier), maxLines: 1),
                subtitle: Text(switch (tier) {
                  ProviderSpeedTier.standard => l10n.speedTierStandardShort,
                  ProviderSpeedTier.fast => l10n.speedTierFastShort,
                  ProviderSpeedTier.ultrafast => l10n.speedTierUltraShort,
                }),
                trailing: settings?.speedTier == tier ? const Icon(AppIcons.selected) : null,
                onTap: enabled ? () => _save(tier, settings!) : null,
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.speedTierBillingShort, key: const ValueKey('speed-billing-notice')),
                  if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  if (source.hasError)
                    TextButton(onPressed: () => ref.invalidate(speedTierProvider), child: Text(l10n.speedTierRetry)),
                ],
              ),
            ),
            ExpansionTile(
              key: const ValueKey('speed-tier-details'),
              title: Text(l10n.speedTierDetails),
              tilePadding: const EdgeInsets.symmetric(horizontal: 24),
              childrenPadding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.speedTierHostHint),
                const SizedBox(height: 8),
                Text(l10n.speedTierUltraHint),
                const SizedBox(height: 8),
                Text(l10n.speedTierModelHint),
                if (selection?.provider == 'openai-siwc') Text(l10n.speedTierSiwcScope),
                if (model?.override != null) Text(l10n.speedTierOverrideActive),
                if (warning != null) Text(warning),
                const SizedBox(height: 8),
                Text(l10n.speedTierBillingHint),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
