import 'package:flutter_test/flutter_test.dart';
import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/log.dart';

void main() {
  test('scoped reader setting helper follows comic, device, then global', () {
    final settings = appdata.settings;
    const comicId = 'p3-scope-comic';
    const sourceKey = 'p3-scope-source';
    const comicKey = '$comicId@$sourceKey';

    final previousBackground = settings['readerBackground'];
    final previousDeviceId = settings['deviceId'];
    settings['readerBackground'] = 'white';
    settings['deviceId'] = 'p3-scope-device';
    settings.resetDeviceReaderSettings();
    settings.resetComicReaderSettings(comicKey);

    addTearDown(() {
      settings.resetComicReaderSettings(comicKey);
      settings.resetDeviceReaderSettings();
      settings['deviceId'] = previousDeviceId;
      settings['readerBackground'] = previousBackground;
    });

    expect(settings.readScopedReaderSetting('readerBackground'), 'white');

    settings.setEnabledDeviceSpecificSettings(true);
    settings.writeScopedReaderSetting(
      'readerBackground',
      'gray',
      useDeviceSettings: true,
    );
    expect(settings['readerBackground'], 'white');
    expect(
      settings.readScopedReaderSetting(
        'readerBackground',
        useDeviceSettings: true,
      ),
      'gray',
    );

    settings.setEnabledComicSpecificSettings(comicId, sourceKey, true);
    settings.writeScopedReaderSetting(
      'readerBackground',
      'black',
      comicId: comicId,
      sourceKey: sourceKey,
    );
    expect(
      settings.readScopedReaderSetting(
        'readerBackground',
        comicId: comicId,
        sourceKey: sourceKey,
      ),
      'black',
    );
    expect(
      settings.readScopedReaderSetting(
        'readerBackground',
        useDeviceSettings: true,
      ),
      'gray',
    );
    expect(settings['readerBackground'], 'white');
  });

  test(
    'LogItem equality ignores timestamp so consecutive duplicates collapse',
    () {
      final first = LogItem(LogLevel.warning, 'P3', 'same');
      final second = LogItem(LogLevel.warning, 'P3', 'same');
      expect(first, second);
      expect(first.hashCode, second.hashCode);
      expect(first == LogItem(LogLevel.info, 'P3', 'same'), isFalse);
    },
  );
}
