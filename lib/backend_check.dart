import 'package:flutter/material.dart';

import 'services/backend_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  String message;

  try {
    await BackendService.initialize();

    final result = await BackendService.client
        .rpc('backend_ping')
        .timeout(const Duration(seconds: 15));

    if (result != 'MYREPAIR backend connected') {
      throw StateError(
        'The backend returned an unexpected response.',
      );
    }

    message = 'MYREPAIR backend connected';
  } catch (error) {
    message = 'Backend connection failed:\n$error';
  }

  runApp(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        appBar: AppBar(
          title: const Text('MYREPAIR Backend Check'),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SelectableText(
              message,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ),
    ),
  );
}