import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/backend_service.dart';
import '../services/report_photo_service.dart';

class ReportInteractionPhoto extends StatefulWidget {
  const ReportInteractionPhoto({super.key, this.path, this.inlinePhoto});

  final String? path, inlinePhoto;

  @override
  State<ReportInteractionPhoto> createState() => _ReportInteractionPhotoState();
}

class _ReportInteractionPhotoState extends State<ReportInteractionPhoto> {
  final _openedFor = AuthService.current?.id;
  late Future<Uint8List> _loading;

  @override
  void initState() {
    super.initState();
    _loading = _load();
  }

  Future<Uint8List> _load() async {
    final uid = _openedFor;
    if (uid == null) {
      throw StateError('Sign in to view the attachment.');
    }

    ReportPhotoService.checkAccount(uid);

    if (widget.path == null) {
      return Uint8List.fromList(base64Decode(widget.inlinePhoto!));
    }

    final data = await BackendService.client.storage
        .from(ReportPhotoService.bucket)
        .download(widget.path!)
        .timeout(const Duration(seconds: 25));

    ReportPhotoService.checkAccount(uid);
    return Uint8List.fromList(data);
  }

  @override
  void didUpdateWidget(covariant ReportInteractionPhoto old) {
    super.didUpdateWidget(old);

    if (old.path != widget.path || old.inlinePhoto != widget.inlinePhoto) {
      _loading = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppUser?>(
      valueListenable: AuthService.account,
      builder: (context, user, _) {
        if (user?.id != _openedFor) {
          return const Text('Sign in again to view this photo.');
        }

        return FutureBuilder<Uint8List>(
          future: _loading,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 160,
                child: Center(child: CircularProgressIndicator()),
              );
            }

            if (snapshot.hasError || snapshot.data == null) {
              return TextButton.icon(
                onPressed: () {
                  setState(() => _loading = _load());
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Retry attachment'),
              );
            }

            return Image.memory(
              snapshot.data!,
              height: 180,
              width: double.infinity,
              fit: BoxFit.contain,
              cacheWidth: 1200,
              errorBuilder: (context, error, stack) {
                return const Text('This photo could not be displayed.');
              },
            );
          },
        );
      },
    );
  }
}
