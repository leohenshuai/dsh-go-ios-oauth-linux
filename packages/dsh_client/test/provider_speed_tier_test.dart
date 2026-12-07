import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('older Hosts do not advertise speed; patched Hosts include default', () {
    final old = ProviderSettings.fromSection(const SettingsSection(ns: piAiSettingsNs, value: {}, revision: 1));
    expect(old.supportsSpeedTier, isFalse);
    expect(old.speedTier, ProviderSpeedTier.standard);
    for (final tier in ProviderSpeedTier.values) {
      final settings = ProviderSettings.fromSection(SettingsSection(
        ns: piAiSettingsNs, value: {'speedTier': tier.wire}, revision: 5,
      ));
      expect(settings.supportsSpeedTier, isTrue);
      expect(settings.speedTier, tier);
    }
    final unknown = ProviderSettings.fromSection(const SettingsSection(
      ns: piAiSettingsNs, value: {'speedTier': 'future-tier'}, revision: 2,
    ));
    expect(unknown.supportsSpeedTier, isFalse);
  });

  test('model tier override preserves opaque fields and supports explicit opt-out', () {
    final spec = ProviderModelSpec.fromJson({
      'id': 'gpt-6-astra', 'compat': {'supportsStore': false},
      'service_tiers': [{'id': 'ultrafast'}],
    })!;
    for (final tier in ProviderServiceTier.values) {
      final next = spec.withServiceTier(tier);
      expect(next.serviceTier, tier);
      expect(next.toJson()['serviceTier'], tier.wire);
      expect(next.withServiceTier(null).toJson(), spec.toJson());
    }
    final override = ModelOverride.fromJson({'maxTokens': 100, 'compat': {'supportsStore': false}})!;
    final fast = override.withServiceTier(ProviderServiceTier.priority);
    expect(fast.serviceTier, ProviderServiceTier.priority);
    expect(fast.withContextWindow(200).serviceTier, ProviderServiceTier.priority);
    expect(fast.withServiceTier(null).toJson(), override.toJson());
    expect(const ModelOverride().withServiceTier(ProviderServiceTier.standard).isEmpty, isFalse);
  });

  test('discovered Ultrafast declarations survive adoption and JSON roundtrip', () {
    for (final declaration in [
      {'service_tiers': [{'id': 'ULTRAFAST'}]},
      {'additional_speed_tiers': ['fast', 'ultrafast']},
    ]) {
      final discovered = DiscoveredModel.fromJson({'id': 'gpt-example', ...declaration})!;
      expect(discovered.declaresUltrafast, isTrue);
      final spec = ProviderModelSpec.fromJson(discovered.toSpec().toJson())!;
      expect(spec.extra['additional_speed_tiers'], ['ultrafast']);
    }
    expect(DiscoveredModel.fromJson({'id': 'gpt-example'})!.declaresUltrafast, isFalse);
  });
}
