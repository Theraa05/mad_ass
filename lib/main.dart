import 'package:flutter/material.dart';

import 'routes.dart';
import 'services/auth_service.dart';
import 'widgets/report_data_status.dart';
import 'services/report_store.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  try {
    await AuthService.initialize();
    await ReportStore.instance.initializeLocalStorage();

    runApp(const MyRepairApp());
  } catch (error, stackTrace) {
    debugPrint('MYREPAIR startup failed: $error');
    debugPrintStack(stackTrace: stackTrace);

    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'MYREPAIR could not start. '
                        'Check the terminal and try again.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: main,
                    child: const Text('Retry loading'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class MyRepairApp extends StatelessWidget {
  const MyRepairApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MYREPAIR',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      initialRoute: AppRoutes.signIn,
      routes: AppRoutes.table,
      builder: (context, child) => Overlay.wrap(
        child: ReportDataStatus(
          child: child ?? const SizedBox.shrink(),
        ),
      ),
    );
  }
}
