import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/report_photo_service.dart';

class ReportPhotoView extends StatefulWidget {
  const ReportPhotoView({super.key, required this.reportId});

  final String reportId;

  @override
  State<ReportPhotoView> createState() => _ReportPhotoViewState();
}

class _ReportPhotoViewState extends State<ReportPhotoView> {
  late Future<Uint8List?> _loading;

  @override
  void initState() {
    super.initState();
    _loading = ReportPhotoService.downloadForReport(widget.reportId);
  }

  @override
  void didUpdateWidget(covariant ReportPhotoView oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.reportId != widget.reportId) {
      _loading = ReportPhotoService.downloadForReport(widget.reportId);
    }
  }

  void _retry() {
    setState(() {
      _loading = ReportPhotoService.downloadForReport(widget.reportId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.hasError) {
          return Column(
            children: [
              const Text('The report photo could not be loaded.'),
              TextButton.icon(
                onPressed: _retry,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry photo'),
              ),
            ],
          );
        }

        final bytes = snapshot.data;

        if (bytes == null) {
          return const Text('No report photo is attached.');
        }

        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Image.memory(
            Uint8List.fromList(bytes),
            cacheWidth: 1600,
            height: 280,
            width: double.infinity,
            fit: BoxFit.contain,
            errorBuilder: (context, error, stackTrace) {
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Text('The attached image could not be displayed.'),
              );
            },
          ),
        );
      },
    );
  }
}
