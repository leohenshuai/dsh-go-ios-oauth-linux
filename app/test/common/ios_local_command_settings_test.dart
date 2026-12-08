import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/settings/command_environment_page.dart';
import 'package:dsh_app/ui/settings/external_folders_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart';

final _zh = lookupL10n(AppLocale.zhCN);
const _folders = MethodChannel('dsh/external-folders');
const _variables = MethodChannel('dsh/command-environment');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(_folders, null);
    messenger.setMockMethodCallHandler(_variables, null);
  });

  testWidgets('browsing does not copy an external file without confirmation', (tester) async {
    const id = '64F40436-004B-4EF0-8718-91794AFD07E8';
    final copies = <Object?>[];
    messenger.setMockMethodCallHandler(_folders, (call) async {
      switch (call.method) {
        case 'list':
          return [
            {'id': id, 'name': 'Fixture folder'},
          ];
        case 'browse':
          expect(call.arguments, {'id': id, 'components': <String>[]});
          return [
            {'name': 'fixture.tar.gz', 'isDirectory': false, 'bytes': 512},
          ];
        case 'copyIntoWorkspace':
          copies.add(call.arguments);
          return 'DSH-Go/ImportedExternal/copy/fixture.tar.gz';
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    usePhoneSurface(tester);
    await tester.pumpWidget(goldenApp(brightness: Brightness.light, home: const ExternalFoldersPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixture folder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('fixture.tar.gz'));
    await tester.pumpAndSettle();
    expect(copies, isEmpty);
    expect(find.text(_zh.externalFoldersCopyBody), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, _zh.externalFoldersCopy));
    await tester.pumpAndSettle();
    expect(copies, [
      {'id': id, 'components': ['fixture.tar.gz']},
    ]);
    expect(find.text('DSH-Go/ImportedExternal/copy/fixture.tar.gz'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextButton)));
    await tester.pumpAndSettle();
  });

  testWidgets('revocation follows confirmation and uses only the bookmark ID', (tester) async {
    const id = '64F40436-004B-4EF0-8718-91794AFD07E8';
    final removals = <Object?>[];
    messenger.setMockMethodCallHandler(_folders, (call) async {
      switch (call.method) {
        case 'list':
          return [
            if (removals.isEmpty) {'id': id, 'name': 'Fixture folder'},
          ];
        case 'remove':
          removals.add(call.arguments);
          return null;
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    usePhoneSurface(tester);
    await tester.pumpWidget(goldenApp(brightness: Brightness.light, home: const ExternalFoldersPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(_zh.externalFoldersRemove));
    await tester.pumpAndSettle();
    expect(removals, isEmpty);
    expect(find.text(_zh.externalFoldersRevokeBody), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, _zh.externalFoldersRemove));
    await tester.pumpAndSettle();
    expect(removals, [
      {'id': id},
    ]);
    expect(find.text(_zh.externalFoldersEmpty), findsOneWidget);
  });

  testWidgets('external mount settings default to read-only and can be disabled', (tester) async {
    const id = '64F40436-004B-4EF0-8718-91794AFD07E8';
    final requests = <Object?>[];
    var configured = false;
    messenger.setMockMethodCallHandler(_folders, (call) async {
      switch (call.method) {
        case 'list':
          return [
            {
              'id': id,
              'name': 'Fixture folder',
              if (configured) ...{
                'alias': 'docs',
                'guestPath': '/mnt/external/docs',
                'writable': false,
              },
            },
          ];
        case 'configureMount':
          requests.add(call.arguments);
          configured = (call.arguments as Map<Object?, Object?>)['enabled'] == true;
          return null;
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    usePhoneSurface(tester);
    await tester.pumpWidget(goldenApp(brightness: Brightness.light, home: const ExternalFoldersPage()));
    await tester.pumpAndSettle();
    final configure = find.byTooltip(_zh.externalFoldersMountConfigure);
    await tester.tap(configure);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    expect(requests, isEmpty);
    await tester.enterText(find.byType(TextFormField), 'docs');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, _zh.externalFoldersMountSave));
    await tester.pumpAndSettle();
    expect(requests, [
      {'id': id, 'enabled': true, 'alias': 'docs', 'writable': false},
    ]);
    final path = find.text(_zh.externalFoldersMountPath('/mnt/external/docs'));
    expect(path, findsOneWidget);
    await tester.tap(configure);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, _zh.externalFoldersMountDisable));
    await tester.pumpAndSettle();
    expect(requests.last, {'id': id, 'enabled': false});
    expect(path, findsNothing);
    expect(find.text('Fixture folder'), findsOneWidget);
  });

  testWidgets('environment settings do not request values when listing or toggling', (tester) async {
    var enabled = true;
    var reveals = 0;
    final writes = <Object?>[];
    messenger.setMockMethodCallHandler(_variables, (call) async {
      switch (call.method) {
        case 'list':
          return [
            {'name': 'PROJECT_MODE', 'enabled': enabled},
          ];
        case 'save':
          writes.add(call.arguments);
          enabled = (call.arguments as Map<Object?, Object?>)['enabled'] as bool;
          return null;
        case 'reveal':
          reveals++;
          return 'fixture-value';
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    usePhoneSurface(tester);
    await tester.pumpWidget(goldenApp(brightness: Brightness.light, home: const CommandEnvironmentPage()));
    await tester.pumpAndSettle();
    expect(find.text('PROJECT_MODE'), findsOneWidget);
    expect(find.text('fixture-value'), findsNothing);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(writes, [
      {'name': 'PROJECT_MODE', 'enabled': false},
    ]);
    expect(reveals, 0);
    await tester.tap(find.byTooltip(_zh.iosCommandEnvReveal));
    await tester.pumpAndSettle();
    expect(reveals, 1);
    expect(find.text('fixture-value'), findsOneWidget);
  });
}
