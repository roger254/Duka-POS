import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'src/app.dart';
import 'src/core/app_log_service.dart';

/// Entry point, like `public static void main` in Java.
///
/// ProviderScope is Riverpod's container: it stores the state of every provider.
/// It must wrap the whole app, exactly once, at the top.
void main() {
  // Failures that reach the framework are handled and reported, then also written to
  // the app log so the Diagnostics screen can show them. Without this, an uncaught
  // error in release is simply gone: no console, no log.
  final container = ProviderContainer();
  final log = container.read(appLogProvider);

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    unawaited(log.record('ui', _firstLine(details.exceptionAsString()), detail: details.stack?.toString()));
  };

  // Errors outside the widget tree (a background sync, a timer, a Future nobody
  // awaited). The framework prints them; we keep a copy too.
  PlatformDispatcher.instance.onError = (error, stack) {
    unawaited(log.record('background', _firstLine(error.toString()), detail: stack.toString()));
    return false; // let the platform report it as usual as well
  };

  runApp(UncontrolledProviderScope(container: container, child: const DukaPosApp()));
}

/// The one line worth showing: exception text can span many lines with a stack
/// attached. Keeps the Diagnostics list readable.
String _firstLine(String text) {
  final line = text.split('\n').first.trim();
  return line.isEmpty ? text : line;
}
