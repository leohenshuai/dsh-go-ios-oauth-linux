import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../state/speed_tier_state.dart';

String speedTierLabel(L10n l10n, ProviderSpeedTier tier) => switch (tier) {
  ProviderSpeedTier.standard => l10n.speedTierStandard,
  ProviderSpeedTier.fast => l10n.speedTierFast,
  ProviderSpeedTier.ultrafast => l10n.speedTierUltrafast,
};

/// Edits only serviceTier. Null deletes the override and inherits the host.
class ModelSpeedField extends StatelessWidget {
  const ModelSpeedField({
    super.key,
    required this.modelId,
    required this.api,
    required this.value,
    required this.onChanged,
    this.supportsSpeedTier = false,
    this.provider = '',
    this.baseUrl = '',
    this.metadata = const {},
  });

  final bool supportsSpeedTier;
  final String modelId;
  final String? api;
  final String provider;
  final String baseUrl;
  final Map<String, Object?> metadata;
  final ProviderServiceTier? value;
  final ValueChanged<ProviderServiceTier?>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (provider == 'openai-siwc' || (!supportsSpeedTier && value == null)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final supported =
        supportsSpeedTier &&
        effectiveServiceTier(
              speed: ProviderSpeedTier.fast,
              modelId: modelId,
              api: api,
              provider: provider,
              baseUrl: baseUrl,
              metadata: metadata,
            ) !=
            null;
    final ultra =
        effectiveServiceTier(
          speed: ProviderSpeedTier.ultrafast,
          modelId: modelId,
          api: api,
          provider: provider,
          baseUrl: baseUrl,
          metadata: metadata,
        ) ==
        ProviderServiceTier.ultrafast;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.speedTierModelTitle, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: Text(l10n.speedTierInherit),
                selected: value == null,
                onSelected: onChanged == null ? null : (_) => onChanged!(null),
              ),
              for (final tier in ProviderServiceTier.values)
                ChoiceChip(
                  label: Text(
                    speedTierLabel(l10n, switch (tier) {
                      ProviderServiceTier.standard => ProviderSpeedTier.standard,
                      ProviderServiceTier.priority => ProviderSpeedTier.fast,
                      ProviderServiceTier.ultrafast => ProviderSpeedTier.ultrafast,
                    }),
                  ),
                  selected: value == tier,
                  onSelected: !supported || onChanged == null ? null : (_) => onChanged!(tier),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            !supportsSpeedTier
                ? l10n.speedTierUnavailable
                : !supported
                ? l10n.speedTierUnsupportedModel
                : value == ProviderServiceTier.ultrafast && !ultra
                ? l10n.speedTierDowngrade
                : l10n.speedTierModelHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
