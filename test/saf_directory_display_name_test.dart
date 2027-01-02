import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/utils/io.dart';

String _safRoot(String contentUri) {
  final encoded = base64Url
      .encode(utf8.encode(contentUri))
      .replaceAll('=', '');
  return 'android://tree:$encoded';
}

void main() {
  test('decodes Android SAF tree root path to readable folder name', () {
    final uri =
        'content://com.android.externalstorage.documents/tree/'
        '${Uri.encodeComponent('primary:Download/這樣算是殭屍嗎？ 是的，都是你的新娘')}';
    expect(
      displayNameForDirectoryPath(_safRoot(uri)),
      '這樣算是殭屍嗎？ 是的，都是你的新娘',
    );
  });

  test('handles SD card, colon in folder name, and custom providers', () {
    final sdUri =
        'content://com.android.externalstorage.documents/tree/'
        '${Uri.encodeComponent('1A2B-3C4D:Comics/Re:Zero')}';
    expect(displayNameForDirectoryPath(_safRoot(sdUri)), 'Re:Zero');

    final customUri =
        'content://com.example.webdav/tree/${Uri.encodeComponent('root/Manga/Title')}';
    expect(displayNameForDirectoryPath(_safRoot(customUri)), 'Title');
  });

  test('leaves normal paths and SAF child paths unchanged', () {
    final root = _safRoot(
      'content://com.android.externalstorage.documents/tree/primary%3ADownload',
    );
    expect(displayNameForDirectoryPath('$root/MyComic'), 'MyComic');
    expect(displayNameForDirectoryPath('/storage/emulated/0/MyComic'), 'MyComic');
    expect(displayNameForDirectoryPath('android://tree:not-valid!'), 'tree:not-valid!');
  });
}
