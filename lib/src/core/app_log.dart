/// One recorded problem: a failure the app handled but did not show, kept so the
/// owner (and whoever supports them) can see what actually went wrong in the field.
///
/// The row lives in the `app_log` table (schema v13). Keep [message] short and free of
/// anything secret: it is shown on the Diagnostics screen and can be shared.
class AppLogEntry {
  const AppLogEntry({required this.id, required this.at, required this.source, required this.message, this.detail});

  final int id;
  final DateTime at;

  /// Where it happened: 'sync', 'backup', 'push', 'hub', 'image', ...
  final String source;

  /// One line: what failed, in plain words.
  final String message;

  /// Stack trace or the raw error text. Null when there is nothing more to say.
  final String? detail;

  @override
  String toString() => '[$source] $message${detail == null ? '' : '\n$detail'}';
}
