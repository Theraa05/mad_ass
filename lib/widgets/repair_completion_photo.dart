import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/repair_completion_service.dart';

class RepairCompletionPhoto extends StatefulWidget {
  const RepairCompletionPhoto({
    super.key,
    required this.submission,
    this.height = 230,
    this.onReady,
  });

  final RepairSubmission submission;
  final double height;
  final ValueChanged<bool>? onReady;

  @override
  State<RepairCompletionPhoto> createState() => _RepairCompletionPhotoState();
}

class _RepairCompletionPhotoState extends State<RepairCompletionPhoto> {
  final _openedFor = AuthService.current?.id;

  late Future<Uint8List> _loading;

  bool? _reported;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _generation++;
    _reported = null;

    final path = widget.submission.completionPhotoPath;

    _loading = path == null
        ? Future.value(Uint8List.fromList(widget.submission.completionPhoto))
        : RepairCompletionService.downloadPhoto(path);
  }

  @override
  void didUpdateWidget(covariant RepairCompletionPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.submission.completionPhotoPath !=
            widget.submission.completionPhotoPath ||
        (widget.submission.completionPhotoPath == null &&
            !identical(
              oldWidget.submission.completionPhoto,
              widget.submission.completionPhoto,
            ))) {
      _reload();
    }
  }

  void _ready(bool value) {
    if (_reported == value) return;

    _reported = value;
    final generation = _generation;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _generation || _reported != value) {
        return;
      }

      if (value && AuthService.current?.id != _openedFor) {
        return;
      }

      widget.onReady?.call(value);
    });
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppUser?>(
      valueListenable: AuthService.account,
      builder: (context, user, _) {
        if (user?.id != _openedFor) {
          _ready(false);

          return const Text('Sign in again to view this photo.');
        }

        return FutureBuilder<Uint8List>(
          future: _loading,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              _ready(false);

              return SizedBox(
                height: widget.height,
                child: const Center(child: CircularProgressIndicator()),
              );
            }

            if (snapshot.hasError || snapshot.data == null) {
              _ready(false);

              return Column(
                children: [
                  const Text('The completion photo could not be loaded.'),
                  TextButton.icon(
                    onPressed: () => setState(_reload),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry photo'),
                  ),
                ],
              );
            }

            return Image.memory(
              // Reuse the bytes already copied when the photo loaded.
              snapshot.data!,
              height: widget.height,
              width: double.infinity,
              fit: BoxFit.contain,
              cacheWidth: 1280,
              frameBuilder: (context, child, frame, synchronous) {
                _ready(synchronous || frame != null);
                return child;
              },
              errorBuilder: (context, error, stack) {
                _ready(false);

                return const Text(
                  'The completion photo could not be displayed.',
                );
              },
            );
          },
        );
      },
    );
  }
}
