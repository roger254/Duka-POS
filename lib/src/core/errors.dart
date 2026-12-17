/// A problem the user can fix (empty name, duplicate barcode, weak PIN...).
/// Screens show [message] as-is, so write it for a shop assistant, not a developer.
///
/// Services throw subclasses of this; `runGuarded` (ui/common.dart) turns it into
/// a message bar instead of a crash.
class UserInputException implements Exception {
  const UserInputException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The shop already has as many active products as its free trial allows.
/// `runGuarded` shows it in the user's language.
class ProductLimitReached implements Exception {
  const ProductLimitReached(this.limit);
  final int limit;

  @override
  String toString() => 'The free trial allows $limit products.';
}
