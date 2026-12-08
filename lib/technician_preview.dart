import 'package:flutter/material.dart';

import 'routes.dart';
import 'screens/technician_jobs_screen.dart';
import 'services/auth_service.dart';

class TechnicianPreview extends StatelessWidget {
  const TechnicianPreview({
    super.key,
    this.initialTechnicianId,
  });

  final String? initialTechnicianId;

  @override
  Widget build(BuildContext context) {
    final user = AuthService.current;
    final technicianId = user?.technicianId;

    if (user?.role != UserRole.technician ||
        technicianId == null ||
        (initialTechnicianId != null &&
            initialTechnicianId != technicianId)) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Technician'),
        ),
        body: Center(
          child: FilledButton(
            onPressed: () {
              Navigator.of(context).pushNamedAndRemoveUntil(
                AppRoutes.signIn,
                    (route) => false,
              );
            },
            child: const Text('Sign in as a technician'),
          ),
        ),
      );
    }

    return TechnicianJobsScreen(
      key: ValueKey(technicianId),
      technicianId: technicianId,
    );
  }
}