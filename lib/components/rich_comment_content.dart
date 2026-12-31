import 'dart:collection';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:venera/foundation/context.dart';
import 'package:venera/foundation/image_provider/cached_image.dart';
import 'package:venera/foundation/widget_utils.dart';
import 'package:venera/utils/app_links.dart';
import 'package:venera/utils/ext.dart';

/// A widget that displays comment content with support for rich text formatting.
///
/// This widget intelligently decides whether to use simple text or rich formatting
/// based on the content. It supports HTML tags and auto-linking of URLs.
class CommentContent extends StatelessWidget {
  const CommentContent({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    if (!text.contains('<') && !text.contains('http')) {
      return SelectableText(text);
    } else {
      return RichCommentContent(text: text);
    }
  }
}

class _Tag {
  final String name;
  final Map<String, String> attributes;

  const _Tag(this.name, this.attributes);

  TextSpan merge(
    TextSpan s,
    BuildContext context, {
    List<TapGestureRecognizer>? recognizers,
  }) {
    var style = s.style ?? ts;
    style = switch (name) {
      'b' => style.bold,
      'i' => style.italic,
      'u' => style.underline,
      's' => style.lineThrough,
      'a' => style.withColor(context.colorScheme.primary),
      'strong' => style.bold,
      'span' => () {
        if (attributes.containsKey('style')) {
          var s = attributes['style']!;
          var css = s.split(';');
          for (var c in css) {
            var kv = c.split(':');
            if (kv.length == 2) {
              var key = kv[0].trim();
              var value = kv[1].trim();
              switch (key) {
                case 'color':
                  // Color is not supported, we should make text display well in light and dark mode.
                  break;
                case 'font-weight':
                  if (value == 'bold') {
                    style = style.bold;
                  } else if (value == 'lighter') {
                    style = style.light;
                  }
                  break;
                case 'font-style':
                  if (value == 'italic') {
                    style = style.italic;
                  }
                  break;
                case 'text-decoration':
                  if (value == 'underline') {
                    style = style.underline;
                  } else if (value == 'line-through') {
                    style = style.lineThrough;
                  }
                  break;
                case 'font-size':
                  // Font size is not supported.
                  break;
              }
            }
          }
        }
        return style;
      }(),
      _ => style,
    };
    if (style.color != null) {
      style = style.copyWith(decorationColor: style.color);
    }
    var recognizer = s.recognizer;
    if (name == 'a') {
      var link = attributes['href'];
      if (link != null && link.isURL) {
        final tapRecognizer = TapGestureRecognizer()
          ..onTap = () {
            handleLink(link);
          };
        recognizers?.add(tapRecognizer);
        recognizer = tapRecognizer;
      }
    }
    return TextSpan(text: s.text, style: style, recognizer: recognizer);
  }

  static void handleLink(String link) async {
    if (link.isURL) {
      if (await handleAppLink(Uri.parse(link))) {
        return;
      }
      launchUrlString(link);
    }
  }
}

class _CommentImage {
  final String url;
  final String? link;

  const _CommentImage(this.url, this.link);
}

class RichCommentContent extends StatefulWidget {
  const RichCommentContent({
    super.key,
    required this.text,
    this.showImages = true,
  });

  final String text;

  final bool showImages;

  @override
  State<RichCommentContent> createState() => _RichCommentContentState();
}

class _RichCommentContentState extends State<RichCommentContent> {
  var textSpan = <InlineSpan>[];
  var images = <_CommentImage>[];
  final _recognizers = <TapGestureRecognizer>[];
  bool isRendered = false;

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void didChangeDependencies() {
    if (!isRendered) {
      render();
      isRendered = true;
    }
    super.didChangeDependencies();
  }

  @override
  void didUpdateWidget(covariant RichCommentContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      render();
      isRendered = true;
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  bool isValidUrlChar(String char) {
    return RegExp(r'[a-zA-Z0-9%:/.@\-_?&=#*!+;]').hasMatch(char);
  }

  /// Parses a start tag, keeping quoted attribute values that contain spaces.
  static ({String name, Map<String, String> attributes})? _parseTag(
    String tagContent,
  ) {
    final trimmed = tagContent.trim();
    if (trimmed.isEmpty) return null;
    var i = 0;
    while (i < trimmed.length && trimmed[i] != ' ' && trimmed[i] != '/') {
      i++;
    }
    final name = trimmed.substring(0, i);
    if (name.isEmpty) return null;
    final attributes = <String, String>{};
    while (i < trimmed.length) {
      while (i < trimmed.length && (trimmed[i] == ' ' || trimmed[i] == '/')) {
        i++;
      }
      if (i >= trimmed.length) break;
      final keyStart = i;
      while (i < trimmed.length &&
          trimmed[i] != '=' &&
          trimmed[i] != ' ' &&
          trimmed[i] != '/') {
        i++;
      }
      final key = trimmed.substring(keyStart, i);
      if (key.isEmpty) break;
      while (i < trimmed.length && trimmed[i] == ' ') {
        i++;
      }
      if (i >= trimmed.length || trimmed[i] != '=') {
        attributes[key] = '';
        continue;
      }
      i++; // skip '='
      while (i < trimmed.length && trimmed[i] == ' ') {
        i++;
      }
      if (i >= trimmed.length) {
        attributes[key] = '';
        break;
      }
      final quote = trimmed[i];
      if (quote == '"' || quote == "'") {
        i++;
        final valueStart = i;
        while (i < trimmed.length && trimmed[i] != quote) {
          i++;
        }
        attributes[key] = trimmed.substring(valueStart, i);
        if (i < trimmed.length) i++;
      } else {
        final valueStart = i;
        while (i < trimmed.length && trimmed[i] != ' ') {
          i++;
        }
        attributes[key] = trimmed.substring(valueStart, i);
      }
    }
    return (name: name, attributes: attributes);
  }

  void render() {
    _disposeRecognizers();
    textSpan.clear();
    images.clear();
    var s = Queue<_Tag>();

    int i = 0;
    var buffer = StringBuffer();
    var text = widget.text;
    text = text.replaceAll('\r\n', '\n');
    text = text.replaceAll('&amp;', '&');

    void writeBuffer() {
      if (buffer.isEmpty) return;
      var span = TextSpan(text: buffer.toString());
      for (var tag in s) {
        span = tag.merge(span, context, recognizers: _recognizers);
      }
      textSpan.add(span);
      buffer.clear();
    }

    while (i < text.length) {
      if (text[i] == '<' && i != text.length - 1) {
        if (text[i + 1] != '/') {
          // start tag
          var j = text.indexOf('>', i);
          if (j != -1) {
            var tagContent = text.substring(i + 1, j);
            var parsed = _parseTag(tagContent);
            if (parsed == null) {
              buffer.write(text[i]);
              i++;
              continue;
            }
            var tagName = parsed.name;
            var attributes = parsed.attributes;
            const acceptedTags = [
              'img',
              'a',
              'b',
              'i',
              'u',
              's',
              'br',
              'span',
              'strong',
            ];
            if (acceptedTags.contains(tagName)) {
              writeBuffer();
              if (tagName == 'img') {
                var url = attributes['src'];
                String? link;
                for (var tag in s) {
                  if (tag.name == 'a') {
                    link = tag.attributes['href'];
                    break;
                  }
                }
                if (url != null) {
                  images.add(_CommentImage(url, link));
                }
              } else if (tagName == 'br') {
                buffer.write('\n');
              } else {
                s.add(_Tag(tagName, attributes));
              }
              i = j + 1;
              continue;
            }
          }
        } else {
          // end tag
          var j = text.indexOf('>', i);
          if (j != -1) {
            var tagContent = text.substring(i + 2, j);
            var splits = tagContent.split(' ');
            splits.removeWhere((element) => element.isEmpty);
            if (splits.isEmpty) {
              buffer.write(text[i]);
              i++;
              continue;
            }
            var tagName = splits[0];
            if (s.isNotEmpty && s.last.name == tagName) {
              writeBuffer();
              s.removeLast();
              i = j + 1;
              continue;
            }
            if (tagName == 'br') {
              i = j + 1;
              buffer.write('\n');
              continue;
            }
          }
        }
      } else if (text.length - i > 8 &&
          text.substring(i, i + 4) == 'http' &&
          !s.any((e) => e.name == 'a')) {
        // auto link
        int j = i;
        for (; j < text.length; j++) {
          if (!isValidUrlChar(text[j])) {
            break;
          }
        }
        var url = text.substring(i, j);
        if (url.isURL) {
          writeBuffer();
          final recognizer = TapGestureRecognizer()
            ..onTap = () {
              _Tag.handleLink(url);
            };
          _recognizers.add(recognizer);
          textSpan.add(
            TextSpan(
              text: url,
              style: ts.withColor(context.colorScheme.primary),
              recognizer: recognizer,
            ),
          );
          i = j;
          continue;
        }
      }
      buffer.write(text[i]);
      i++;
    }
    writeBuffer();
  }

  @override
  Widget build(BuildContext context) {
    Widget content = SelectableText.rich(
      TextSpan(style: DefaultTextStyle.of(context).style, children: textSpan),
    );
    if (images.isNotEmpty && widget.showImages) {
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          content,
          Wrap(
            runSpacing: 4,
            spacing: 4,
            children: images.map((e) {
              Widget image = Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                ),
                width: 100,
                height: 100,
                child: Image(
                  width: 100,
                  height: 100,
                  image: CachedImageProvider(e.url),
                ),
              );
              if (e.link != null) {
                image = InkWell(
                  onTap: () {
                    _Tag.handleLink(e.link!);
                  },
                  child: image,
                );
              }
              return image;
            }).toList(),
          ),
        ],
      );
    }
    return content;
  }
}
