import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/providers_state.dart';
import 'package:dsh_app/state/speed_tier_state.dart';
import 'package:dsh_app/ui/chat/chat_header.dart';
import 'package:dsh_app/ui/chat/speed_tier_menu.dart';
import 'package:dsh_app/ui/common/status_dot.dart';
import 'package:dsh_app/ui/providers/model_speed_field.dart';
import 'package:dsh_app/ui/providers/provider_model_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart' show goldenApp, loadGoldenFonts;
import 'support.dart';

Future<void> _surface(WidgetTester tester) async {
  await tester.runAsync(loadGoldenFonts);
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(780, 3000);
  tester.view.padding = const FakeViewPadding(top: 64, bottom: 48);
  tester.view.viewPadding = const FakeViewPadding(top: 64, bottom: 48);
  addTearDown(tester.view.reset);
}

Future<void> _menu(WidgetTester tester, _SpeedBackend backend, {ModelSelection? selection, Size? size}) async {
  await _surface(tester);
  if (size != null) tester.view.physicalSize = size * tester.view.devicePixelRatio;
  await tester.pumpWidget(
    goldenApp(
      home: Scaffold(body: SpeedTierButton(selection: selection)),
      brightness: Brightness.light,
      overrides: providerOverrides(backend),
    ),
  );
  await tester.pumpAndSettle();
  final button = find.byKey(const ValueKey('chat-speed-tier'));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> _tapTier(WidgetTester tester, String label) async {
  final tile = find.widgetWithText(ListTile, label);
  await tester.ensureVisible(tile);
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

Future<void> _openModel(WidgetTester tester, ProviderModelPage page) async {
  await _surface(tester);
  await tester.pumpWidget(
    goldenApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page)),
            child: const Text('open'),
          ),
        ),
      ),
      brightness: Brightness.light,
      overrides: providerOverrides(FakeProviderBackend()),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

class _SpeedBackend extends FakeProviderBackend {
  _SpeedBackend({this.speedSupported = true, super.hostLabel = 'Speed host'});
  final bool speedSupported;
  ProviderSpeedTier tier = ProviderSpeedTier.standard;
  int? writtenRevision;
  Object? writeError;
  Object? readError;
  int writeAttempts = 0;
  int readAttempts = 0;

  @override
  Future<ProviderSettings?> read() async {
    readAttempts++;
    if (readError case final error?) throw error;
    return ProviderSettings(
      profiles: profiles,
      revision: revision,
      writable: writable,
      speedTier: tier,
      supportsSpeedTier: speedSupported,
    );
  }

  @override
  Future<ProviderSettings> setSpeedTier(ProviderSpeedTier value, {int? expectedRevision}) async {
    writeAttempts++;
    if (writeError case final error?) throw error;
    writtenRevision = expectedRevision;
    tier = value;
    revision++;
    notifyChanged();
    return (await read())!;
  }
}

void main() {
  for (final supported in [false, true]) {
    testWidgets('header reserves speed space only for capable hosts: $supported', (tester) async {
      await _surface(tester);
      await tester.pumpWidget(
        goldenApp(
          home: const Scaffold(
            body: ChatHeader(
              title: 'Chat',
              status: HeaderStatus(StatusTone.error, 'Offline'),
              speedSelection: ModelSelection(provider: 'deepseek-official', model: 'deepseek-v4-pro'),
            ),
          ),
          brightness: Brightness.light,
          overrides: providerOverrides(_SpeedBackend(speedSupported: supported)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-speed-tier')), supported ? findsOneWidget : findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  test('capability matrix mirrors request routing, not marketing names', () {
    ProviderServiceTier? resolve(String id, String api, {Map<String, Object?> metadata = const {}}) =>
        effectiveServiceTier(speed: ProviderSpeedTier.ultrafast, modelId: id, api: api, metadata: metadata);
    expect(resolve('gpt-6-astra', 'openai-responses'), ProviderServiceTier.ultrafast);
    expect(resolve('OpenAI/gpt-6-astra-mini', 'openai-codex-responses'), ProviderServiceTier.ultrafast);
    expect(resolve('gpt-6.1-sol-ultrafast', 'openai-responses'), ProviderServiceTier.priority);
    expect(
      resolve(
        'gpt-catalog',
        'openai-responses',
        metadata: {
          'service_tiers': [
            {'id': 'ULTRAFAST'},
          ],
        },
      ),
      ProviderServiceTier.ultrafast,
    );
    expect(
      resolve(
        'gpt-catalog',
        'openai-responses',
        metadata: {
          'additional_speed_tiers': ['ultrafast'],
        },
      ),
      ProviderServiceTier.ultrafast,
    );
    expect(
      resolve(
        'gpt-catalog',
        'openai-responses',
        metadata: {
          'service_tiers': ['ultrafast'],
        },
      ),
      ProviderServiceTier.priority,
    );
    expect(resolve('grok-4', 'openai-completions'), ProviderServiceTier.priority);
    expect(resolve('gpt-6-astra', 'openai-completions'), isNull);
    expect(resolve('claude-sonnet', 'anthropic-messages'), isNull);
    expect(
      effectiveServiceTier(
        speed: ProviderSpeedTier.fast,
        modelId: 'custom',
        api: 'openai-responses',
        baseUrl: 'https://api.x.ai/v1',
      ),
      ProviderServiceTier.priority,
    );
    expect(
      effectiveServiceTier(speed: ProviderSpeedTier.standard, modelId: 'gpt-6-astra', api: 'openai-responses'),
      isNull,
    );
    expect(
      effectiveServiceTier(
        speed: ProviderSpeedTier.ultrafast,
        modelId: 'gpt-6-astra',
        api: 'openai-responses',
        override: ProviderServiceTier.standard,
      ),
      isNull,
    );
  });

  test('official SIWC defaults to Responses and ignores all per-model tiers', () {
    const settings = ProviderSettings(
      profiles: [
        ProviderProfile(
          route: 'openai-siwc',
          models: [
            ProviderModelSpec(id: 'gpt-6-astra', extra: {'serviceTier': 'standard'}),
          ],
          modelOverrides: {
            'gpt-6-astra': ModelOverride(extra: {'serviceTier': 'priority'}),
          },
        ),
      ],
      revision: 7,
      supportsSpeedTier: true,
      speedTier: ProviderSpeedTier.ultrafast,
    );
    const selection = ModelSelection(provider: 'openai-siwc', model: 'gpt-6-astra');
    final model = speedModelSettings(settings, selection);
    expect(model.api, 'openai-responses');
    expect(model.override, isNull);
    expect(speedModelNotice(settings, selection), SpeedModelNotice.ultrafast);
  });

  test('model notices cover each request outcome and override precedence', () {
    SpeedModelNotice notice(
      ProviderSpeedTier tier,
      String route,
      String id, {
      List<ProviderProfile> profiles = const [],
    }) => speedModelNotice(
      ProviderSettings(profiles: profiles, revision: 1, supportsSpeedTier: true, speedTier: tier),
      ModelSelection(provider: route, model: id),
    );
    expect(notice(ProviderSpeedTier.standard, 'openai', 'gpt-6-astra'), SpeedModelNotice.standard);
    expect(notice(ProviderSpeedTier.fast, 'openai', 'gpt-6-astra'), SpeedModelNotice.priority);
    expect(notice(ProviderSpeedTier.ultrafast, 'openai-codex', 'gpt-6-astra'), SpeedModelNotice.ultrafast);
    expect(notice(ProviderSpeedTier.ultrafast, 'openai', 'gpt-6.1-sol'), SpeedModelNotice.gptFallback);
    expect(notice(ProviderSpeedTier.ultrafast, 'xai', 'grok-4'), SpeedModelNotice.xaiFallback);
    expect(notice(ProviderSpeedTier.fast, 'anthropic', 'claude-sonnet'), SpeedModelNotice.unsupported);
    expect(
      notice(
        ProviderSpeedTier.ultrafast,
        'openai',
        'gpt-6-astra',
        profiles: const [
          ProviderProfile(
            route: 'openai',
            modelOverrides: {
              'gpt-6-astra': ModelOverride(extra: {'serviceTier': 'standard'}),
            },
          ),
        ],
      ),
      SpeedModelNotice.standard,
    );
    expect(
      notice(
        ProviderSpeedTier.standard,
        'openai',
        'gpt-custom',
        profiles: const [
          ProviderProfile(
            route: 'openai',
            models: [
              ProviderModelSpec(id: 'gpt-custom', extra: {'serviceTier': 'priority'}),
            ],
            modelOverrides: {
              'gpt-custom': ModelOverride(
                extra: {
                  'serviceTier': 'ultrafast',
                  'additional_speed_tiers': ['ultrafast'],
                },
              ),
            },
          ),
        ],
      ),
      SpeedModelNotice.ultrafast,
    );
  });

  testWidgets('failed capability probe waits for host events instead of background retries', (tester) async {
    const error = ProviderFailure('legacy host settings unavailable');
    final backend = _SpeedBackend()..readError = error;
    final container = ProviderContainer(overrides: [providerBackendProvider.overrideWithValue(backend)]);
    addTearDown(container.dispose);
    final subscription = container.listen(speedTierProvider, (_, _) {});
    addTearDown(subscription.close);
    await expectLater(container.read(speedTierProvider.future), throwsA(same(error)));
    await tester.pump(const Duration(seconds: 3));
    expect(backend.readAttempts, 1);
    expect(container.read(speedTierProvider).hasError, isTrue);
    backend.readError = null;
    backend.notifyChanged();
    await tester.pump();
    expect((await container.read(speedTierProvider.future))?.speedTier, ProviderSpeedTier.standard);
    expect(backend.readAttempts, 2);
    // Flush Riverpod's zero-delay refresh scheduled by the change event.
    await tester.pumpAndSettle();
  });

  test('state reads host settings, follows events and never carries another host tier', () async {
    final first = _SpeedBackend()..tier = ProviderSpeedTier.fast;
    final second = _SpeedBackend(hostLabel: 'Other host');
    final container = ProviderContainer(overrides: [providerBackendProvider.overrideWithValue(first)]);
    addTearDown(container.dispose);
    final subscription = container.listen(speedTierProvider, (_, _) {});
    addTearDown(subscription.close);
    expect((await container.read(speedTierProvider.future))?.speedTier, ProviderSpeedTier.fast);
    first.tier = ProviderSpeedTier.ultrafast;
    first.notifyChanged();
    await Future<void>.delayed(Duration.zero);
    expect((await container.read(speedTierProvider.future))?.speedTier, ProviderSpeedTier.ultrafast);
    container.updateOverrides([providerBackendProvider.overrideWithValue(second)]);
    expect((await container.read(speedTierProvider.future))?.speedTier, ProviderSpeedTier.standard);
  });

  testWidgets('chat menu is host-global and writes only the requested tier with revision', (tester) async {
    final backend = _SpeedBackend();
    await _menu(
      tester,
      backend,
      selection: const ModelSelection(provider: 'openai-codex', model: 'gpt-6.1-sol', reasoningEffort: 'high'),
    );
    for (final label in ['标准', '快速', '极速']) {
      expect(find.widgetWithText(ListTile, label), findsOneWidget);
    }
    expect(find.text(appL10n.speedTierHostHint), findsNothing);
    expect(find.text(appL10n.speedTierUltraShort), findsOneWidget);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    await _tapTier(tester, appL10n.speedTierFast);
    expect(backend.tier, ProviderSpeedTier.fast);
    expect(backend.writtenRevision, 3);
    expect(
      backend.calls.where((entry) => entry.$1 != 'read'),
      isEmpty,
      reason: 'no session, model, OAuth or reasoning settings are written',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact first screen keeps all tiers and billing visible, with details collapsed', (tester) async {
    await _menu(
      tester,
      _SpeedBackend(),
      size: const Size(390, 700),
      selection: const ModelSelection(provider: 'openai', model: 'gpt-6-astra'),
    );
    expect(find.text('Speed host · ${appL10n.speedTierHostScope}'), findsOneWidget);
    for (final subtitle in [appL10n.speedTierStandardShort, appL10n.speedTierFastShort, appL10n.speedTierUltraShort]) {
      expect(find.text(subtitle), findsOneWidget);
    }
    expect(find.text('openai / gpt-6-astra'), findsNothing);
    expect(find.text(appL10n.speedTierModelStandard), findsNothing);
    expect(find.byKey(const ValueKey('speed-model-result')), findsNothing);
    expect(find.text(appL10n.speedTierHostHint), findsNothing);
    expect(find.text(appL10n.speedTierModelHint), findsNothing);
    for (final label in [appL10n.speedTierStandard, appL10n.speedTierFast, appL10n.speedTierUltrafast]) {
      final tile = find.widgetWithText(ListTile, label);
      expect(tile.hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(tile).dy, lessThan(676));
    }
    final billing = find.byKey(const ValueKey('speed-billing-notice'));
    expect(billing.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(billing).dy, lessThan(676));
    expect(find.text(appL10n.speedTierDetails).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(appL10n.speedTierDetails));
    await tester.pumpAndSettle();
    expect(find.text(appL10n.speedTierHostHint), findsOneWidget);
    expect(find.text(appL10n.speedTierModelHint), findsOneWidget);
    expect(find.text(appL10n.speedTierUltraHint), findsOneWidget);
    expect(find.text(appL10n.speedTierBillingHint), findsOneWidget);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    await tester.ensureVisible(find.text(appL10n.speedTierDetails));
    await tester.tap(find.text(appL10n.speedTierDetails));
    await tester.pumpAndSettle();
    expect(find.text(appL10n.speedTierHostHint), findsNothing);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('fallback and unsupported status stay visible outside details', (tester) async {
    final backend = _SpeedBackend()..tier = ProviderSpeedTier.ultrafast;
    await _menu(
      tester,
      backend,
      selection: const ModelSelection(provider: 'openai', model: 'gpt-6.1-sol'),
    );
    expect(find.text(appL10n.speedTierFallbackShort), findsOneWidget);
    expect(find.text(appL10n.speedTierGptFallback), findsNothing);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await _menu(
      tester,
      backend,
      selection: const ModelSelection(provider: 'anthropic', model: 'claude-sonnet'),
    );
    expect(find.text(appL10n.speedTierUnsupportedShort), findsOneWidget);
    expect(find.text(appL10n.speedTierUnsupportedModel), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('explicit override is visible without expanding technical details', (tester) async {
    final backend = _SpeedBackend();
    backend.profiles.add(
      const ProviderProfile(
        route: 'openai',
        modelOverrides: {
          'gpt-6-astra': ModelOverride(extra: {'serviceTier': 'standard'}),
        },
      ),
    );
    await _menu(
      tester,
      backend,
      selection: const ModelSelection(provider: 'openai', model: 'gpt-6-astra'),
    );
    expect(find.text(appL10n.speedTierOverrideShort), findsOneWidget);
    expect(find.text(appL10n.speedTierOverrideActive), findsNothing);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed host save keeps authoritative tier and reports the failure', (tester) async {
    final backend = _SpeedBackend()..writeError = const ProviderFailure('speed write refused');
    await _menu(tester, backend);
    await _tapTier(tester, appL10n.speedTierFast);
    expect(backend.writeAttempts, 1);
    expect(backend.tier, ProviderSpeedTier.standard);
    expect(find.textContaining('speed write refused'), findsOneWidget);
    final standard = find.widgetWithText(ListTile, appL10n.speedTierStandard);
    expect(tester.widget<ListTile>(standard).trailing, isA<Icon>());
    expect(tester.takeException(), isNull);
  });

  testWidgets('read failure is visible with retry, billing and disabled tiers', (tester) async {
    final backend = _SpeedBackend()..readError = const ProviderFailure('speed read refused');
    await _menu(tester, backend);
    expect(find.textContaining('speed read refused'), findsOneWidget);
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    for (final label in [appL10n.speedTierStandard, appL10n.speedTierFast, appL10n.speedTierUltrafast]) {
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, label)).onTap, isNull);
    }
    backend.readError = null;
    await tester.tap(find.text(appL10n.speedTierRetry));
    await tester.pumpAndSettle();
    expect(find.textContaining('speed read refused'), findsNothing);
    expect(tester.widget<ListTile>(find.widgetWithText(ListTile, appL10n.speedTierFast)).onTap, isNotNull);
    expect(backend.writeAttempts, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('read-only host disables all writes', (tester) async {
    final backend = _SpeedBackend()..writable = false;
    await _menu(tester, backend);
    expect(find.text(appL10n.speedTierReadOnly), findsOneWidget);
    for (final label in [appL10n.speedTierStandard, appL10n.speedTierFast, appL10n.speedTierUltrafast]) {
      final tile = tester.widget<ListTile>(find.widgetWithText(ListTile, label));
      expect(tile.enabled, isFalse);
      expect(tile.onTap, isNull);
    }
    expect(find.text(appL10n.speedTierBillingShort), findsOneWidget);
    expect(backend.writeAttempts, 0);
  });

  testWidgets('open menu cannot write to either host after host switch, even via stale callback', (tester) async {
    final first = _SpeedBackend();
    final second = _SpeedBackend(hostLabel: 'Other host')..tier = ProviderSpeedTier.ultrafast;
    await _menu(tester, first);
    final staleSave = tester.widget<ListTile>(find.widgetWithText(ListTile, appL10n.speedTierFast)).onTap!;
    final container = ProviderScope.containerOf(tester.element(find.byType(SpeedTierButton)));
    // Keep the golden harness overrides as well as the provider-page overrides.
    // Riverpod updates require the same complete set as the original scope.
    final updatedApp = goldenApp(
      home: const SizedBox.shrink(),
      brightness: Brightness.light,
      overrides: providerOverrides(second),
    );
    container.updateOverrides((updatedApp as ProviderScope).overrides);
    await tester.pumpAndSettle();
    staleSave();
    await tester.pumpAndSettle();
    expect(first.writeAttempts, 0);
    expect(second.writeAttempts, 0);
    expect(first.tier, ProviderSpeedTier.standard);
    expect(second.tier, ProviderSpeedTier.ultrafast);
    expect(find.text(appL10n.speedTierUnavailable), findsOneWidget);
    for (final label in [appL10n.speedTierStandard, appL10n.speedTierFast, appL10n.speedTierUltrafast]) {
      expect(tester.widget<ListTile>(find.widgetWithText(ListTile, label)).onTap, isNull);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('old hosts and unsupported model protocols cannot claim acceleration', (tester) async {
    final backend = _SpeedBackend(speedSupported: false);
    await _menu(tester, backend);
    final fast = tester.widget<ListTile>(find.widgetWithText(ListTile, appL10n.speedTierFast));
    expect(fast.enabled, isFalse);
    expect(fast.onTap, isNull);
    expect(find.text(appL10n.speedTierUnavailable), findsOneWidget);
    ProviderServiceTier? changed = ProviderServiceTier.priority;
    // Dispose the previous Navigator and its open menu before testing the field.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      goldenApp(
        home: Scaffold(
          body: ModelSpeedField(
            supportsSpeedTier: true,
            modelId: 'claude-sonnet',
            api: 'anthropic-messages',
            value: ProviderServiceTier.priority,
            onChanged: (value) => changed = value,
          ),
        ),
        brightness: Brightness.light,
        overrides: providerOverrides(backend),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, appL10n.speedTierUltrafast)).onSelected, isNull);
    await tester.tap(find.widgetWithText(ChoiceChip, appL10n.speedTierInherit));
    expect(changed, isNull);
  });

  testWidgets('old host model edit cannot add a tier, but can clear an existing one', (tester) async {
    const extra = {
      'reasoningEfforts': {'off': null, 'high': 'high'},
      'thinkingLevel': 'kept',
      'vendorField': {'retained': true},
    };
    await _openModel(
      tester,
      const ProviderModelPage(
        model: ProviderModelSpec(id: 'gpt-6-astra', extra: extra),
        api: ProviderApi.openaiResponses,
      ),
    );
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text(appL10n.speedTierModelTitle), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());

    ProviderModelSpec? saved;
    final model = const ProviderModelSpec(
      id: 'gpt-6-astra',
      extra: extra,
    ).withServiceTier(ProviderServiceTier.priority);
    await _openModel(
      tester,
      ProviderModelPage(model: model, api: ProviderApi.openaiResponses, onSave: (value) async => saved = value),
    );
    for (final label in [appL10n.speedTierStandard, appL10n.speedTierFast, appL10n.speedTierUltrafast]) {
      expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label)).onSelected, isNull);
    }
    final inherit = find.widgetWithText(ChoiceChip, appL10n.speedTierInherit);
    await tester.ensureVisible(inherit);
    await tester.tap(inherit);
    await tester.pumpAndSettle();
    await tester.tap(find.text(appL10n.commonSave));
    await tester.pumpAndSettle();
    expect(saved, isNotNull);
    expect(saved!.serviceTier, isNull);
    expect(saved!.extra, extra);
    expect(tester.takeException(), isNull);
  });

  testWidgets('official SIWC offers no per-model speed entry even on a capable host', (tester) async {
    await _openModel(
      tester,
      const ProviderModelPage(
        model: ProviderModelSpec(id: 'gpt-6-astra', extra: {'serviceTier': 'priority'}),
        api: ProviderApi.openaiResponses,
        provider: 'openai-siwc',
        supportsSpeedTier: true,
      ),
    );
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text(appL10n.speedTierModelTitle), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('model save failure leaves edits open and reports the error', (tester) async {
    await _openModel(
      tester,
      ProviderModelPage(
        model: const ProviderModelSpec(id: 'gpt-6-astra'),
        api: ProviderApi.openaiResponses,
        supportsSpeedTier: true,
        onSave: (_) async => throw const ProviderFailure('model speed save refused'),
      ),
    );
    final chip = find.widgetWithText(ChoiceChip, appL10n.speedTierFast);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    await tester.tap(find.text(appL10n.commonSave));
    await tester.pumpAndSettle();
    expect(find.byType(ProviderModelPage), findsOneWidget);
    expect(find.textContaining('model speed save refused'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('model speed edits preserve OAuth-adjacent extras and explicit reasoning keys', (tester) async {
    const model = ProviderModelSpec(
      id: 'gpt-6-astra',
      extra: {
        'reasoningEfforts': {'off': null, 'high': 'high'},
        'thinkingLevel': 'kept',
        'vendorField': {'retained': true},
      },
    );
    ProviderModelSpec? saved;
    await _openModel(
      tester,
      ProviderModelPage(
        model: model,
        api: ProviderApi.openaiResponses,
        supportsSpeedTier: true,
        onSave: (value) async => saved = value,
      ),
    );
    final chip = find.widgetWithText(ChoiceChip, appL10n.speedTierFast);
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pump();
    await tester.tap(find.text(appL10n.commonSave));
    await tester.pumpAndSettle();
    expect(saved?.serviceTier, ProviderServiceTier.priority);
    expect(saved?.extra['reasoningEfforts'], model.extra['reasoningEfforts']);
    expect(saved?.extra['thinkingLevel'], 'kept');
    expect(saved?.extra['vendorField'], model.extra['vendorField']);
  });
}
