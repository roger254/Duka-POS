import 'package:duka_pos/src/app.dart';
import 'package:duka_pos/src/app_info.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds the app the same way main() does, but with a fake version and an
/// optional forced language, so the test result never depends on the machine.
Widget buildTestApp({Locale? locale}) {
  return ProviderScope(
    overrides: [appVersionProvider.overrideWithValue('9.9.9-test')],
    child: DukaPosApp(locale: locale),
  );
}

void main() {
  testWidgets('home screen shows greeting and injected version (English)', (tester) async {
    await tester.pumpWidget(buildTestApp(locale: const Locale('en')));
    await tester.pumpAndSettle();

    expect(find.text('Duka POS'), findsOneWidget); // app bar title
    expect(find.text('Duka POS is ready.'), findsOneWidget);
    expect(find.text('Version 9.9.9-test'), findsOneWidget);
  });

  testWidgets('home screen is translated to Swahili', (tester) async {
    await tester.pumpWidget(buildTestApp(locale: const Locale('sw')));
    await tester.pumpAndSettle();

    expect(find.text('Duka POS iko tayari.'), findsOneWidget);
    expect(find.text('Toleo 9.9.9-test'), findsOneWidget);
  });

  test('version defaults to "dev" when no --dart-define is given', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(appVersionProvider), 'dev');
  });
}
