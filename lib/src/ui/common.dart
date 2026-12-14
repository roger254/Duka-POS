import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/session.dart';
import '../core/errors.dart';
import 'labels.dart';

/// Shows a short message at the bottom of the screen.
void showMessage(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Runs [action] and turns the errors a user can fix into a message instead of a crash.
/// Returns true when the action succeeded.
///
/// Dart idea: `on X catch (e)` is Java's `catch (X e)`. Anything else is rethrown
/// so real bugs still surface during testing.
///
/// Known gap: [UserInputException] messages come from the services in English;
/// translating them needs message codes (planned, see CHANGELOG "Known gaps").
Future<bool> runGuarded(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
    return true;
  } on UserInputException catch (e) {
    if (context.mounted) showMessage(context, e.message);
  } on PermissionDenied catch (e) {
    if (context.mounted) {
      final l10n = context.l10n;
      showMessage(context, l10n.errorNotAllowed(l10n.permission(e.permission)));
    }
  } on ArgumentError catch (e) {
    if (context.mounted) showMessage(context, '${e.message}');
  }
  return false;
}

/// Centres content and stops it getting too wide on a desktop screen.
class FormWidth extends StatelessWidget {
  const FormWidth({super.key, required this.child, this.maxWidth = 520});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

/// A text field for typing a PIN (digits only, hidden).
class PinField extends StatelessWidget {
  const PinField({super.key, required this.controller, required this.label, this.onSubmitted});
  final TextEditingController controller;
  final String label;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      maxLength: 6,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(labelText: label, helperText: context.l10n.pinHelper, counterText: ''),
      onSubmitted: onSubmitted,
    );
  }
}
