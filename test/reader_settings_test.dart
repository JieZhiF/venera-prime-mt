import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/app.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/res.dart';
import 'package:venera/pages/settings/settings_page.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/translations.dart';

import 'support/test_translations.dart';

class _NoDataSync extends Fake implements DataSync {
  @override
  void onDataChanged() {}

  @override
  Future<Res<bool>> uploadData({
    bool force = false,
    bool allowOverwriteNewer = false,
  }) async => const Res(true);
}

void main() {
  test('reader settings resolve global, device, and comic priority', () {
    final settings = appdata.settings;
    const comicId = 'settings-test-comic';
    const sourceKey = 'settings-test-source';

    settings['readerBackground'] = 'white';
    settings['deviceId'] = 'settings-test-device';
    settings.resetDeviceReaderSettings();
    settings.resetComicReaderSettings('$comicId@$sourceKey');

    expect(
      settings.getReaderSetting(comicId, sourceKey, 'readerBackground'),
      'white',
    );

    settings.setEnabledDeviceSpecificSettings(true);
    settings.setDeviceReaderSetting('readerBackground', 'gray');
    expect(
      settings.getReaderSetting(comicId, sourceKey, 'readerBackground'),
      'gray',
    );

    settings.setEnabledComicSpecificSettings(comicId, sourceKey, true);
    settings.setReaderSetting(comicId, sourceKey, 'readerBackground', 'black');
    expect(
      settings.getReaderSetting(comicId, sourceKey, 'readerBackground'),
      'black',
    );

    settings.resetComicReaderSettings('$comicId@$sourceKey');
    expect(
      settings.getReaderSetting(comicId, sourceKey, 'readerBackground'),
      'gray',
    );

    settings.resetDeviceReaderSettings();
    settings['deviceId'] = '';
    settings['readerBackground'] = 'theme';
  });

  test('reader status info visibility follows reader setting priority', () {
    final settings = appdata.settings;
    const comicId = 'status-info-test-comic';
    const sourceKey = 'status-info-test-source';

    settings['deviceId'] = 'status-info-test-device';
    settings['enableClockAndBatteryInfoInReader'] = false;
    settings.resetDeviceReaderSettings();
    settings.resetComicReaderSettings('$comicId@$sourceKey');

    expect(
      settings.getReaderSetting(
        comicId,
        sourceKey,
        'enableClockAndBatteryInfoInReader',
      ),
      isFalse,
    );

    settings.setEnabledDeviceSpecificSettings(true);
    settings.setDeviceReaderSetting('enableClockAndBatteryInfoInReader', true);
    expect(
      settings.getReaderSetting(
        comicId,
        sourceKey,
        'enableClockAndBatteryInfoInReader',
      ),
      isTrue,
    );

    settings.setEnabledComicSpecificSettings(comicId, sourceKey, true);
    settings.setReaderSetting(
      comicId,
      sourceKey,
      'enableClockAndBatteryInfoInReader',
      false,
    );
    expect(
      settings.getReaderSetting(
        comicId,
        sourceKey,
        'enableClockAndBatteryInfoInReader',
      ),
      isFalse,
    );

    settings.resetComicReaderSettings('$comicId@$sourceKey');
    settings.resetDeviceReaderSettings();
    settings['deviceId'] = '';
    settings['enableClockAndBatteryInfoInReader'] = true;
  });

  testWidgets(
    'toggling and clearing comic specific settings persists to disk',
    (tester) async {
      await ensureTestTranslations();
      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('reader-settings-persist-'),
      ))!;
      String? previousDataPath;
      try {
        previousDataPath = App.dataPath;
      } catch (_) {}
      final previousSync = DataSync.instance;
      const comicId = 'persist-test-comic';
      const sourceKey = 'persist-test-source';
      const comicKey = '$comicId@$sourceKey';
      final previousComicSettings = appdata.settings['comicSpecificSettings'];

      App.dataPath = tempDir.path;
      DataSync.instance = _NoDataSync();
      appdata.settings['comicSpecificSettings'] =
          <String, Map<String, dynamic>>{};

      addTearDown(() async {
        // Restore global state even if an in-flight test save stalls.
        appdata.settings['comicSpecificSettings'] = previousComicSettings;
        DataSync.instance = previousSync;
        if (previousDataPath != null) {
          App.dataPath = previousDataPath;
        }
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      Future<void> waitForCondition(bool Function() check) async {
        for (var i = 0; i < 40; i++) {
          if (check()) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
      }

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ReaderSettings(comicId: comicId, comicSource: sourceKey),
          ),
        ),
      );
      await tester.pump();

      final toggleFinder = find.widgetWithText(
        SwitchListTile,
        'Enable comic specific settings'.tl,
      );
      expect(toggleFinder, findsOneWidget);

      await tester.tap(toggleFinder);
      await tester.pump();
      expect(
        appdata.settings.isComicSpecificSettingsEnabled(comicId, sourceKey),
        isTrue,
      );

      final afterEnableFile = File('${tempDir.path}/appdata.json');
      await waitForCondition(() {
        if (!afterEnableFile.existsSync()) return false;
        final parsed =
            jsonDecode(afterEnableFile.readAsStringSync())
                as Map<String, dynamic>;
        final comicMap =
            (parsed['settings']
                    as Map<String, dynamic>)['comicSpecificSettings']
                as Map;
        return (comicMap[comicKey] as Map?)?['enabled'] == true;
      });
      expect(afterEnableFile.existsSync(), isTrue);
      final enabledJson =
          jsonDecode(afterEnableFile.readAsStringSync())
              as Map<String, dynamic>;
      final enabledComicMap =
          (enabledJson['settings']
                  as Map<String, dynamic>)['comicSpecificSettings']
              as Map;
      expect((enabledComicMap[comicKey] as Map?)?['enabled'], isTrue);

      final clearFinder = find.widgetWithText(
        TextButton,
        'Clear specific reader settings for this comic'.tl,
      );
      expect(clearFinder, findsOneWidget);

      await tester.tap(clearFinder);
      await tester.pump();

      await waitForCondition(() {
        if (!afterEnableFile.existsSync()) return false;
        final parsed =
            jsonDecode(afterEnableFile.readAsStringSync())
                as Map<String, dynamic>;
        final comicMap =
            (parsed['settings']
                    as Map<String, dynamic>)['comicSpecificSettings']
                as Map;
        return !comicMap.containsKey(comicKey);
      });
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(afterEnableFile.existsSync(), isTrue);
      final clearedJson =
          jsonDecode(afterEnableFile.readAsStringSync())
              as Map<String, dynamic>;
      final clearedComicMap =
          (clearedJson['settings']
                  as Map<String, dynamic>)['comicSpecificSettings']
              as Map;
      expect(clearedComicMap.containsKey(comicKey), isFalse);
    },
  );
}
