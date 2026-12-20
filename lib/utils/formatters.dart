String fmtSize(num bytes) {
  final b = bytes.toDouble();
  if (b >= 1073741824) return '${(b / 1073741824).toStringAsFixed(2)} GB';
  if (b >= 1048576) return '${(b / 1048576).toStringAsFixed(1)} MB';
  if (b >= 1024) return '${(b / 1024).round()} KB';
  return '${b.round()} B';
}

String fmtDuration(double seconds) {
  if (!seconds.isFinite || seconds <= 0) return '00:00';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  String p2(int n) => n < 10 ? '0$n' : '$n';
  if (h > 0) return '$h:${p2(m)}:${p2(s)}';
  return '${p2(m)}:${p2(s)}';
}

String fmtDurationFromDuration(Duration d) {
  return fmtDuration(d.inMilliseconds / 1000.0);
}

String fmtViewTime(int tsMs, {bool withSeconds = false}) {
  if (tsMs <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(tsMs);
  String p2(int n) => n < 10 ? '0$n' : '$n';
  final s = '${d.year}-${p2(d.month)}-${p2(d.day)} ${p2(d.hour)}:${p2(d.minute)}';
  return withSeconds ? '$s:${p2(d.second)}' : s;
}

String fmtViewDate(int tsMs) {
  if (tsMs <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(tsMs);
  String p2(int n) => n < 10 ? '0$n' : '$n';
  return '${d.year}-${p2(d.month)}-${p2(d.day)}';
}

String fmtRelativeTime(int tsMs) {
  if (tsMs <= 0) return '';
  final now = DateTime.now().millisecondsSinceEpoch;
  final diffSec = (now - tsMs) ~/ 1000;
  if (diffSec < 60) return '刚刚';
  if (diffSec < 3600) return '${diffSec ~/ 60} 分钟前';
  if (diffSec < 86400) return '${diffSec ~/ 3600} 小时前';
  if (diffSec < 86400 * 7) return '${diffSec ~/ 86400} 天前';
  return fmtViewDate(tsMs);
}

/// Decodes a percent-encoded relative href from 目录总览.html (single decode only)
/// so it can safely be passed as a query parameter value to /api/imgthumb or /api/media.
String decodeHrefToRelPath(String href) {
  if (href.isEmpty) return '';
  try {
    final cleaned = href.replaceFirst(RegExp(r'^/+'), '');
    return Uri.decodeFull(cleaned).replaceAll('\\', '/');
  } catch (_) {
    return href.replaceFirst(RegExp(r'^/+'), '').replaceAll('\\', '/');
  }
}

String joinRelPath(String parent, String child) {
  final p = parent.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final c = child.replaceAll('\\', '/').replaceAll(RegExp(r'^/+'), '');
  if (p.isEmpty) return c;
  if (c.isEmpty) return p;
  return '$p/$c';
}

String baseName(String path) {
  final norm = path.replaceAll('\\', '/');
  final i = norm.lastIndexOf('/');
  return i >= 0 ? norm.substring(i + 1) : norm;
}

String parentRelPath(String path) {
  final norm = path.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');
  final i = norm.lastIndexOf('/');
  return i > 0 ? norm.substring(0, i) : '';
}
