import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the translation files: every English text must exist in Swahili with the
/// same {placeholders}, otherwise a Swahili user would silently see English (or a
/// placeholder would be dropped).
void main() {
  Map<String, dynamic> load(String name) =>
      jsonDecode(File('lib/l10n/$name').readAsStringSync()) as Map<String, dynamic>;

  Set<String> placeholders(String text) =>
      RegExp(r'\{(\w+)[,}]').allMatches(text).map((m) => m.group(1)!).toSet();

  test('Swahili has every English key with the same placeholders', () {
    final en = load('app_en.arb');
    final sw = load('app_sw.arb');
    final keys = en.keys.where((k) => !k.startsWith('@'));

    final missing = [for (final k in keys) if (!sw.containsKey(k)) k];
    expect(missing, isEmpty, reason: 'Missing in app_sw.arb');

    for (final k in keys) {
      expect(
        placeholders(sw[k] as String),
        placeholders(en[k] as String),
        reason: 'Placeholders differ for "$k"',
      );
    }
  });
}
