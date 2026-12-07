import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers_state.dart';

/// Authoritative host settings only: never persist a session-local imitation.
/// Like the header schedule catalog, failures wait for an explicit retry or
/// host change/ready event; do not repeatedly probe legacy/offline hosts.
final speedTierProvider = FutureProvider.autoDispose<ProviderSettings?>((ref) async {
  final backend = ref.watch(providerBackendProvider);
  if (backend == null) return null;
  final sub = backend.changes.listen((_) => ref.invalidateSelf());
  ref.onDispose(() => unawaited(sub.cancel()));
  return backend.read();
}, retry: (_, _) => null);

/// Independent behavioral implementation; compared with OpenMinis
/// SpeedTier.swift at 1a71df0f38 (no Swift source copied).
/// Null means the request must not carry a service_tier parameter.
ProviderServiceTier? effectiveServiceTier({
  required ProviderSpeedTier speed,
  required String modelId,
  required String? api,
  String provider = '',
  String baseUrl = '',
  Map<String, Object?> metadata = const {},
  ProviderServiceTier? override,
}) {
  final requested =
      override ??
      switch (speed) {
        ProviderSpeedTier.standard => ProviderServiceTier.standard,
        ProviderSpeedTier.fast => ProviderServiceTier.priority,
        ProviderSpeedTier.ultrafast => ProviderServiceTier.ultrafast,
      };
  if (requested == ProviderServiceTier.standard) return null;
  final id = modelId.trim().toLowerCase().replaceFirst(RegExp(r'^openai/'), '');
  final responses = api == 'openai-responses' || api == 'openai-codex-responses';
  final xai =
      provider == 'xai' || RegExp(r'^(?:xai/)?grok[-/]').hasMatch(id) || Uri.tryParse(baseUrl)?.host == 'api.x.ai';
  if (xai && (responses || api == 'openai-completions')) return ProviderServiceTier.priority;
  if (!responses || !id.startsWith('gpt-')) return null;
  if (requested == ProviderServiceTier.ultrafast && (id.startsWith('gpt-6-astra') || declaresUltrafast(metadata))) {
    return ProviderServiceTier.ultrafast;
  }
  return ProviderServiceTier.priority;
}

bool declaresUltrafast(Map<String, Object?> metadata) {
  final tiers = metadata['service_tiers'];
  final additional = metadata['additional_speed_tiers'];
  return (tiers is List &&
          tiers.any(
            (tier) => tier is Map && tier['id'] is String && (tier['id'] as String).toLowerCase() == 'ultrafast',
          )) ||
      (additional is List && additional.any((tier) => tier is String && tier.toLowerCase() == 'ultrafast'));
}

/// The active route's persisted override wins; unknown catalog metadata is not
/// treated as proof of Ultrafast. The menu explains that the host checks it.
({String? api, String baseUrl, Map<String, Object?> metadata, ProviderServiceTier? override}) speedModelSettings(
  ProviderSettings settings,
  ModelSelection selection,
) {
  ProviderProfile? profile;
  for (final candidate in settings.profiles) {
    if (candidate.route == selection.provider) profile = candidate;
  }
  ProviderModelSpec? model;
  for (final candidate in profile?.models ?? const <ProviderModelSpec>[]) {
    if (candidate.id == selection.model) model = candidate;
  }
  final override = profile?.modelOverrides[selection.model];
  return (
    api:
        profile?.api ??
        switch (selection.provider) {
          'openai-codex' || 'chatgpt' => 'openai-codex-responses',
          'openai' || 'openai-siwc' => 'openai-responses',
          'xai' => 'openai-completions',
          _ => null,
        },
    baseUrl: profile?.baseUrl ?? '',
    metadata: {...?model?.extra, ...?override?.extra},
    override: selection.provider == 'openai-siwc' ? null : override?.serviceTier ?? model?.serviceTier,
  );
}

/// A preview of request policy, never a server acceleration acknowledgement.
enum SpeedModelNotice { standard, priority, ultrafast, gptFallback, xaiFallback, unsupported }

SpeedModelNotice speedModelNotice(ProviderSettings settings, ModelSelection selection) {
  final model = speedModelSettings(settings, selection);
  final requested =
      model.override ??
      switch (settings.speedTier) {
        ProviderSpeedTier.standard => ProviderServiceTier.standard,
        ProviderSpeedTier.fast => ProviderServiceTier.priority,
        ProviderSpeedTier.ultrafast => ProviderServiceTier.ultrafast,
      };
  final supported = effectiveServiceTier(
    speed: ProviderSpeedTier.fast,
    modelId: selection.model,
    api: model.api,
    provider: selection.provider,
    baseUrl: model.baseUrl,
    metadata: model.metadata,
  );
  if (supported == null) return SpeedModelNotice.unsupported;
  if (requested == ProviderServiceTier.standard) return SpeedModelNotice.standard;
  final effective = effectiveServiceTier(
    speed: settings.speedTier,
    modelId: selection.model,
    api: model.api,
    provider: selection.provider,
    baseUrl: model.baseUrl,
    metadata: model.metadata,
    override: model.override,
  );
  if (effective == ProviderServiceTier.ultrafast) return SpeedModelNotice.ultrafast;
  if (requested == ProviderServiceTier.ultrafast) {
    final id = selection.model.trim().toLowerCase();
    final xai =
        selection.provider == 'xai' ||
        RegExp(r'^(?:xai/)?grok[-/]').hasMatch(id) ||
        Uri.tryParse(model.baseUrl)?.host == 'api.x.ai';
    return xai ? SpeedModelNotice.xaiFallback : SpeedModelNotice.gptFallback;
  }
  return SpeedModelNotice.priority;
}
