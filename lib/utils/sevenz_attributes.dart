import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Inspects 7z file attributes before extraction.
///
/// The Flutter 7z plugin does not expose Unix mode bits, and it writes symlink
/// entries as regular files. ZIP extraction already rejects symlink entries
/// during preflight, so 7z archives are scanned here for the same policy.
Future<void> preflightSevenZSymlinks(File input) async {
  final reader = await input.open();
  try {
    final length = await reader.length();
    if (length < 32) {
      throw const FormatException('Unsupported archive type');
    }
    final start = await reader.read(32);
    if (start.length < 32 ||
        start[0] != 0x37 ||
        start[1] != 0x7A ||
        start[2] != 0xBC ||
        start[3] != 0xAF ||
        start[4] != 0x27 ||
        start[5] != 0x1C) {
      throw const FormatException('Unsupported archive type');
    }
    final header = ByteData.sublistView(Uint8List.fromList(start));
    final nextHeaderOffset = header.getUint64(12, Endian.little);
    final nextHeaderSize = header.getUint64(20, Endian.little);
    if (nextHeaderSize == 0) return;
    if (nextHeaderSize > 64 * 1024 * 1024) {
      throw const FormatException('Archive header is too large');
    }
    final headerStart = 32 + nextHeaderOffset;
    if (headerStart < 32 || headerStart + nextHeaderSize > length) {
      throw const FormatException('Archive header is truncated');
    }
    await reader.setPosition(headerStart);
    final nextHeader = await reader.read(nextHeaderSize);
    if (nextHeader.length != nextHeaderSize) {
      throw const FormatException('Archive header is truncated');
    }
    var decoded = Uint8List.fromList(nextHeader);
    final cursor = _SevenZCursor(decoded);
    final type = cursor.readNumber();
    if (type == _kEncodedHeader) {
      decoded = await _decodeEncodedHeader(
        reader,
        cursor,
        packLimit: nextHeaderOffset,
      );
    } else if (type != _kHeader) {
      throw const FormatException('Archive header is invalid');
    }
    if (_headerContainsSymlink(decoded)) {
      throw const FormatException('Archive symlinks are not supported');
    }
  } finally {
    await reader.close();
  }
}

const _kEnd = 0x00;
const _kHeader = 0x01;
const _kArchiveProperties = 0x02;
const _kAdditionalStreamsInfo = 0x03;
const _kMainStreamsInfo = 0x04;
const _kFilesInfo = 0x05;
const _kPackInfo = 0x06;
const _kUnpackInfo = 0x07;
const _kSubStreamsInfo = 0x08;
const _kSize = 0x09;
const _kCRC = 0x0A;
const _kFolder = 0x0B;
const _kCodersUnpackSize = 0x0C;
const _kNumUnpackStream = 0x0D;
const _kWinAttributes = 0x15;
const _kEncodedHeader = 0x17;

const _copyMethod = 0x00;
const _lzmaMethod = 0x030101;
const _lzma2Method = 0x21;

class _SevenZCursor {
  _SevenZCursor(this.bytes);

  final Uint8List bytes;
  int offset = 0;

  int get remaining => bytes.length - offset;

  int readByte() {
    if (offset >= bytes.length) {
      throw const FormatException('Archive header is truncated');
    }
    return bytes[offset++];
  }

  int readUint32() {
    if (remaining < 4) {
      throw const FormatException('Archive header is truncated');
    }
    final value = ByteData.sublistView(
      bytes,
      offset,
      offset + 4,
    ).getUint32(0, Endian.little);
    offset += 4;
    return value;
  }

  Uint8List readBytes(int count) {
    if (count < 0 || remaining < count) {
      throw const FormatException('Archive header is truncated');
    }
    final view = Uint8List.sublistView(bytes, offset, offset + count);
    offset += count;
    return view;
  }

  void skip(int count) {
    if (count < 0 || remaining < count) {
      throw const FormatException('Archive header is truncated');
    }
    offset += count;
  }

  int readNumber() {
    final first = readByte();
    if ((first & 0x80) == 0) return first;
    var value = readByte();
    if ((first & 0x40) == 0) {
      return ((first & 0x3F) << 8) | value;
    }
    value |= readByte() << 8;
    var mask = 0x20;
    for (var i = 2; i < 8; i++) {
      if ((first & mask) == 0) {
        final high = first & (mask - 1);
        return value | (high << (8 * i));
      }
      value |= readByte() << (8 * i);
      mask >>= 1;
    }
    return value;
  }

  void skipNumbers(int count) {
    for (var i = 0; i < count; i++) {
      readNumber();
    }
  }
}

class _SevenZFolder {
  _SevenZFolder({
    required this.method,
    required this.properties,
    required this.unpackSize,
  });

  final int method;
  final Uint8List properties;
  final int unpackSize;
}

class _StreamsInfo {
  _StreamsInfo({
    required this.packPos,
    required this.packSizes,
    required this.folders,
  });

  final int packPos;
  final List<int> packSizes;
  final List<_SevenZFolder> folders;
}

Future<Uint8List> _decodeEncodedHeader(
  RandomAccessFile reader,
  _SevenZCursor cursor, {
  required int packLimit,
}) async {
  final streams = _readEncodedStreamsInfo(cursor, packLimit: packLimit);
  if (streams.folders.length != 1 || streams.packSizes.isEmpty) {
    throw const FormatException('Archive header is invalid');
  }
  var packedSize = 0;
  for (final size in streams.packSizes) {
    packedSize += size;
  }
  if (packedSize < 0 || packedSize > 64 * 1024 * 1024) {
    throw const FormatException('Archive header is too large');
  }
  await reader.setPosition(32 + streams.packPos);
  final packed = await reader.read(packedSize);
  if (packed.length != packedSize) {
    throw const FormatException('Archive header is truncated');
  }
  return _decodeFolder(streams.folders.first, Uint8List.fromList(packed));
}

_StreamsInfo _readEncodedStreamsInfo(
  _SevenZCursor cursor, {
  required int packLimit,
}) {
  var type = cursor.readNumber();
  var packPos = 0;
  var packSizes = <int>[];
  var folders = <_SevenZFolder>[];
  if (type == _kPackInfo) {
    packPos = cursor.readNumber();
    if (packPos > packLimit) {
      throw const FormatException('Archive header is invalid');
    }
    final numPackStreams = cursor.readNumber();
    if (numPackStreams <= 0 || numPackStreams > 8) {
      throw const FormatException('Archive header is invalid');
    }
    var id = cursor.readNumber();
    if (id != _kSize) {
      throw const FormatException('Archive header is invalid');
    }
    packSizes = [for (var i = 0; i < numPackStreams; i++) cursor.readNumber()];
    id = cursor.readNumber();
    if (id == _kCRC) {
      _skipDigests(cursor, numPackStreams);
      id = cursor.readNumber();
    }
    if (id != _kEnd) {
      throw const FormatException('Archive header is invalid');
    }
    type = cursor.readNumber();
  }
  if (type == _kUnpackInfo) {
    folders = _readEncodedUnpackInfo(cursor);
    type = cursor.readNumber();
  }
  if (type == _kSubStreamsInfo) {
    _skipSubStreamsInfo(cursor, folders.length);
    type = cursor.readNumber();
  }
  if (type != _kEnd) {
    throw const FormatException('Archive header is invalid');
  }
  return _StreamsInfo(packPos: packPos, packSizes: packSizes, folders: folders);
}

List<_SevenZFolder> _readEncodedUnpackInfo(_SevenZCursor cursor) {
  if (cursor.readNumber() != _kFolder) {
    throw const FormatException('Archive header is invalid');
  }
  final numFolders = cursor.readNumber();
  if (numFolders != 1) {
    throw const FormatException('Archive header is invalid');
  }
  if (cursor.readByte() != 0) {
    throw const FormatException('Archive header is invalid');
  }
  final numCoders = cursor.readNumber();
  if (numCoders != 1) {
    throw const FormatException('Archive uses an unsupported header coder');
  }
  final mainByte = cursor.readByte();
  if ((mainByte & 0xC0) != 0 || (mainByte & 0x10) != 0) {
    throw const FormatException('Archive uses an unsupported header coder');
  }
  final idSize = mainByte & 0x0F;
  var method = 0;
  for (var i = 0; i < idSize; i++) {
    method = (method << 8) | cursor.readByte();
  }
  var properties = Uint8List(0);
  if ((mainByte & 0x20) != 0) {
    properties = Uint8List.fromList(cursor.readBytes(cursor.readNumber()));
  }
  if (cursor.readNumber() != _kCodersUnpackSize) {
    throw const FormatException('Archive header is invalid');
  }
  final unpackSize = cursor.readNumber();
  var id = cursor.readNumber();
  if (id == _kCRC) {
    _skipDigests(cursor, 1);
    id = cursor.readNumber();
  }
  if (id != _kEnd) {
    throw const FormatException('Archive header is invalid');
  }
  return [
    _SevenZFolder(
      method: method,
      properties: properties,
      unpackSize: unpackSize,
    ),
  ];
}

void _skipSubStreamsInfo(_SevenZCursor cursor, int numFolders) {
  var type = cursor.readNumber();
  var numUnpackStreams = numFolders;
  var unpackSizesInData = 0;
  if (type == _kNumUnpackStream) {
    numUnpackStreams = 0;
    for (var i = 0; i < numFolders; i++) {
      final numStreams = cursor.readNumber();
      numUnpackStreams += numStreams;
      if (numStreams != 0) unpackSizesInData += numStreams - 1;
    }
    type = cursor.readNumber();
  }
  if (type == _kSize) {
    cursor.skipNumbers(unpackSizesInData);
    type = cursor.readNumber();
  }
  if (type == _kCRC) {
    _skipDigests(cursor, numUnpackStreams);
    type = cursor.readNumber();
  }
  if (type != _kEnd) {
    throw const FormatException('Archive header is invalid');
  }
}

void _skipDigests(_SevenZCursor cursor, int count) {
  final allDefined = cursor.readByte();
  var defined = count;
  if (allDefined == 0) {
    final bytes = cursor.readBytes((count + 7) >> 3);
    defined = 0;
    for (var i = 0; i < count; i++) {
      if (_packedBitIsSet(bytes, i)) defined++;
    }
  }
  cursor.skip(defined * 4);
}

Uint8List _decodeFolder(_SevenZFolder folder, Uint8List packed) {
  if (folder.unpackSize < 0 || folder.unpackSize > 64 * 1024 * 1024) {
    throw const FormatException('Archive header is too large');
  }
  try {
    switch (folder.method) {
      case _copyMethod:
        if (packed.length < folder.unpackSize) {
          throw const FormatException('Archive header is truncated');
        }
        return Uint8List.fromList(
          Uint8List.sublistView(packed, 0, folder.unpackSize),
        );
      case _lzmaMethod:
        return _decodeLzma(packed, folder.properties, folder.unpackSize);
      case _lzma2Method:
        return _decodeLzma2(packed, folder.properties, folder.unpackSize);
      default:
        throw const FormatException('Archive uses an unsupported header coder');
    }
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException('Archive header is invalid');
  }
}

Uint8List _decodeLzma(Uint8List packed, Uint8List properties, int unpackSize) {
  if (properties.length < 5 || properties[0] >= 9 * 5 * 5) {
    throw const FormatException('Archive header is invalid');
  }
  final bits = properties[0];
  final dictionarySize =
      properties[1] |
      (properties[2] << 8) |
      (properties[3] << 16) |
      (properties[4] << 24);
  final decoder = LzmaDecoder()
    ..dictionaryLimit = dictionarySize < 4096 ? 4096 : dictionarySize
    ..reset(
      literalContextBits: bits % 9,
      literalPositionBits: bits ~/ 9 % 5,
      positionBits: bits ~/ 45,
      resetDictionary: true,
    );
  final output = OutputMemoryStream();
  decoder.decodeToOutput(InputMemoryStream(packed), unpackSize, output);
  return output.getBytes();
}

Uint8List _decodeLzma2(Uint8List packed, Uint8List properties, int unpackSize) {
  if (properties.length != 1 || properties[0] > 40) {
    throw const FormatException('Archive header is invalid');
  }
  final dictionarySize = _lzma2DictionarySize(properties[0]);
  final decoder = LzmaDecoder()
    ..dictionaryLimit = dictionarySize < 4096 ? 4096 : dictionarySize;
  final input = InputMemoryStream(packed);
  final output = OutputMemoryStream();
  var needDictionaryReset = true;
  var needProperties = true;
  var lc = 3;
  var lp = 0;
  var pb = 2;
  while (!input.isEOS && output.length < unpackSize) {
    final control = input.readByte();
    if (control == 0) break;
    if (control == 1 || control == 2) {
      if (needDictionaryReset && control != 1) {
        throw const FormatException('Archive header is invalid');
      }
      needDictionaryReset = false;
      if (control == 1) {
        decoder.reset(resetDictionary: true);
      }
      final size = ((input.readByte() << 8) | input.readByte()) + 1;
      output.writeBytes(decoder.decodeUncompressed(input, size));
      decoder.trimDictionary(dictionarySize < 4096 ? 4096 : dictionarySize);
      continue;
    }
    if (control < 0x80) {
      throw const FormatException('Archive header is invalid');
    }
    final reset = (control >> 5) & 0x3;
    if (needDictionaryReset && reset != 3) {
      throw const FormatException('Archive header is invalid');
    }
    needDictionaryReset = false;
    final unpackChunk =
        (((control & 0x1F) << 16) |
            (input.readByte() << 8) |
            input.readByte()) +
        1;
    final packChunk = ((input.readByte() << 8) | input.readByte()) + 1;
    if (reset >= 2) {
      final prop = input.readByte();
      if (prop >= 9 * 5 * 5) {
        throw const FormatException('Archive header is invalid');
      }
      lc = prop % 9;
      lp = prop ~/ 9 % 5;
      pb = prop ~/ 45;
      needProperties = false;
    } else if (needProperties) {
      throw const FormatException('Archive header is invalid');
    }
    decoder.reset(
      literalContextBits: lc,
      literalPositionBits: lp,
      positionBits: pb,
      resetDictionary: reset == 3,
    );
    decoder.decodeToOutput(
      InputMemoryStream(input.readBytes(packChunk).toUint8List()),
      unpackChunk,
      output,
    );
    decoder.trimDictionary(dictionarySize < 4096 ? 4096 : dictionarySize);
  }
  final decoded = output.getBytes();
  if (decoded.length < unpackSize) {
    throw const FormatException('Archive header is truncated');
  }
  return decoded.length == unpackSize
      ? decoded
      : Uint8List.sublistView(decoded, 0, unpackSize);
}

int _lzma2DictionarySize(int prop) {
  if (prop == 40) return 0xFFFFFFFF;
  return (2 | (prop & 1)) << ((prop >> 1) + 11);
}

bool _headerContainsSymlink(Uint8List header) {
  final cursor = _SevenZCursor(header);
  var type = cursor.readNumber();
  if (type == _kHeader) {
    type = cursor.readNumber();
  }
  if (type == _kArchiveProperties) {
    while (true) {
      final id = cursor.readNumber();
      if (id == _kEnd) break;
      cursor.skip(cursor.readNumber());
    }
    type = cursor.readNumber();
  }
  if (type == _kAdditionalStreamsInfo) {
    throw const FormatException('Archive uses an unsupported header coder');
  }
  if (type == _kMainStreamsInfo) {
    _skipMainStreamsInfo(cursor);
    type = cursor.readNumber();
  }
  if (type == _kEnd) return false;
  if (type != _kFilesInfo) {
    throw const FormatException('Archive header is invalid');
  }
  final numFiles = cursor.readNumber();
  if (numFiles < 0 || numFiles > 20000) {
    throw const FormatException('Archive contains too many entries');
  }
  while (true) {
    final id = cursor.readNumber();
    if (id == _kEnd) break;
    final size = cursor.readNumber();
    final end = cursor.offset + size;
    if (size < 0 || end > cursor.bytes.length) {
      throw const FormatException('Archive header is truncated');
    }
    if (id == _kWinAttributes && _attributesContainSymlink(cursor, numFiles)) {
      return true;
    }
    cursor.offset = end;
  }
  return false;
}

void _skipMainStreamsInfo(_SevenZCursor cursor) {
  var type = cursor.readNumber();
  if (type == _kPackInfo) {
    cursor.readNumber(); // pack pos
    final numPackStreams = cursor.readNumber();
    var id = cursor.readNumber();
    if (id == _kSize) {
      cursor.skipNumbers(numPackStreams);
      id = cursor.readNumber();
    }
    if (id == _kCRC) {
      _skipDigests(cursor, numPackStreams);
      id = cursor.readNumber();
    }
    if (id != _kEnd) {
      throw const FormatException('Archive header is invalid');
    }
    type = cursor.readNumber();
  }
  var numFolders = 0;
  if (type == _kUnpackInfo) {
    if (cursor.readNumber() != _kFolder) {
      throw const FormatException('Archive header is invalid');
    }
    numFolders = cursor.readNumber();
    var coderOutputs = 0;
    if (cursor.readByte() != 0) {
      throw const FormatException('Archive uses an unsupported header coder');
    }
    for (var folder = 0; folder < numFolders; folder++) {
      coderOutputs += _skipFolder(cursor);
    }
    if (cursor.readNumber() != _kCodersUnpackSize) {
      throw const FormatException('Archive header is invalid');
    }
    cursor.skipNumbers(coderOutputs);
    while (true) {
      final id = cursor.readNumber();
      if (id == _kEnd) break;
      if (id == _kCRC) {
        _skipDigests(cursor, numFolders);
        continue;
      }
      cursor.skip(cursor.readNumber());
    }
    type = cursor.readNumber();
  }
  if (type == _kSubStreamsInfo) {
    _skipSubStreamsInfo(cursor, numFolders);
    type = cursor.readNumber();
  }
  if (type != _kEnd) {
    throw const FormatException('Archive header is invalid');
  }
}

int _skipFolder(_SevenZCursor cursor) {
  final numCoders = cursor.readNumber();
  if (numCoders <= 0 || numCoders > 4) {
    throw const FormatException('Archive header is invalid');
  }
  var numInStreams = 0;
  var numOutStreams = 0;
  for (var i = 0; i < numCoders; i++) {
    final mainByte = cursor.readByte();
    cursor.skip(mainByte & 0x0F);
    var inStreams = 1;
    var outStreams = 1;
    if ((mainByte & 0x10) != 0) {
      inStreams = cursor.readNumber();
      outStreams = cursor.readNumber();
    }
    numInStreams += inStreams;
    numOutStreams += outStreams;
    if ((mainByte & 0x20) != 0) {
      cursor.skip(cursor.readNumber());
    }
  }
  final numBonds = numCoders - 1;
  for (var i = 0; i < numBonds; i++) {
    cursor.readNumber();
    cursor.readNumber();
  }
  final numPackStreams = numInStreams - numBonds;
  if (numPackStreams > 1) {
    cursor.skipNumbers(numPackStreams);
  }
  return numOutStreams;
}

bool _attributesContainSymlink(_SevenZCursor cursor, int numFiles) {
  final defs = _readBitVector(cursor, numFiles);
  if (cursor.readByte() != 0) {
    throw const FormatException('Archive uses an unsupported header coder');
  }
  for (var i = 0; i < numFiles; i++) {
    if (!_packedBitIsSet(defs, i)) continue;
    if (_isSymlinkAttribute(cursor.readUint32())) return true;
  }
  return false;
}

Uint8List _readBitVector(_SevenZCursor cursor, int count) {
  final allDefined = cursor.readByte();
  final numBytes = (count + 7) >> 3;
  if (allDefined != 0) {
    final bytes = Uint8List(numBytes);
    for (var i = 0; i < count; i++) {
      bytes[i >> 3] |= 0x80 >> (i & 7);
    }
    return bytes;
  }
  return Uint8List.fromList(cursor.readBytes(numBytes));
}

bool _packedBitIsSet(List<int> bits, int index) =>
    (bits[index >> 3] & (0x80 >> (index & 7))) != 0;

bool _isSymlinkAttribute(int attr) {
  final unixMode = (attr >> 16) & 0xFFFF;
  if ((unixMode & 0xF000) == 0xA000) return true;
  const fileAttributeReparsePoint = 0x400;
  return (attr & fileAttributeReparsePoint) != 0;
}
