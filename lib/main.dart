import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/app.dart';

/// Entry point, like `public static void main` in Java.
///
/// ProviderScope is Riverpod's container: it stores the state of every provider.
/// It must wrap the whole app, exactly once, at the top.
void main() {
  runApp(const ProviderScope(child: DukaPosApp()));
}
