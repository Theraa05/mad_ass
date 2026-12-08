import 'package:flutter/material.dart';

import '../routes.dart';
import '../services/auth_service.dart';

Future<void> signOutToLogin(BuildContext context) async {
  try {
    await AuthService.signOut();
  } catch (error) {
    debugPrint('Sign-out failed: $error');

    if (!context.mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Unable to finish signing out. Please try again.'),
      ),
    );
    return;
  }

  if (!context.mounted) return;

  Navigator.of(context)
      .pushNamedAndRemoveUntil(AppRoutes.signIn, (route) => false);
}
