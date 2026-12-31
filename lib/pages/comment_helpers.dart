import 'package:venera/foundation/appdata.dart';
import 'package:venera/foundation/comic_source/comic_source.dart';

/// Shared comment filtering used by comic-detail and chapter comment lists.
bool shouldBlockComment(Comment comment) {
  var blockedWords = appdata.settings["blockedCommentWords"] as List;
  if (blockedWords.isEmpty) return false;

  var content = comment.content.toLowerCase();
  for (var word in blockedWords) {
    if (content.contains(word.toString().toLowerCase())) {
      return true;
    }
  }
  return false;
}

/// Reply threads require both a reply count and a stable comment id.
bool canReplyToComment(Comment comment) =>
    comment.replyCount != null && comment.id != null;
