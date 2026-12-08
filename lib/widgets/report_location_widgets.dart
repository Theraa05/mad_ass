// MYREPAIR_LOCATION_V1
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/auth_service.dart';
import '../services/report_location.dart';
import '../services/report_location_service.dart';
import '../services/report_store.dart';

Future<void> _openLocation(BuildContext context, ReportLocation point) async {
  try {
    final opened = await launchUrl(
      point.mapsUri,
      mode: LaunchMode.externalApplication,
    );

    if (!opened) {
      throw StateError('Could not open Maps.');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open Maps. Please try again.')),
      );
    }
  }
}

class ReportLocationInput extends StatefulWidget {
  const ReportLocationInput({super.key});

  @override
  State<ReportLocationInput> createState() => _ReportLocationInputState();
}

class _ReportLocationInputState extends State<ReportLocationInput> {
  late final ReportDraft _draft;
  Object? _token;
  String? _error;

  @override
  void initState() {
    super.initState();
    _draft = ReportStore.instance.draft;
  }

  @override
  void dispose() {
    if (identical(_draft.locationCaptureToken, _token)) {
      _draft.locationCaptureToken = null;
    }
    super.dispose();
  }

  Future<void> _capture() async {
    if (_draft.locationLoading || _draft.pendingSubmission != null) {
      return;
    }

    final id = AuthService.current?.id;

    if (id == null) {
      setState(() {
        _error = 'Sign in before capturing a location.';
      });
      return;
    }

    final token = Object();
    _token = token;

    setState(() {
      _draft.locationCaptureToken = token;
      _error = null;
    });

    try {
      final point = await ReportLocationService.capture(id);

      if (mounted &&
          AuthService.current?.id == id &&
          identical(ReportStore.instance.draft, _draft) &&
          identical(_draft.locationCaptureToken, token) &&
          _draft.pendingSubmission == null) {
        setState(() {
          _draft.reportLocation = point;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _error =
              'Could not get a location in time. '
              'Move near a window or try again.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is StateError
              ? error.message
              : 'Could not get a location. '
                    'Check device location and permissions.';
        });
      }
    } finally {
      if (identical(_draft.locationCaptureToken, token)) {
        _draft.locationCaptureToken = null;
      }

      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final point = _draft.reportLocation;
    final locked = _draft.locationLoading || _draft.pendingSubmission != null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Report location',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Use this while you are near the affected equipment. '
              'Keep the building and room details accurate.',
            ),
            OutlinedButton.icon(
              onPressed: locked ? null : _capture,
              icon: const Icon(Icons.my_location),
              label: Text(
                _draft.locationLoading
                    ? 'Getting location…'
                    : point == null
                    ? 'Use Current Location'
                    : 'Capture Again',
              ),
            ),
            if (point != null) ...[
              Text(point.coordinates),
              Text(
                'Estimated accuracy: '
                '±${point.accuracyMetres.round()} m',
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => _openLocation(context, point),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Open in Maps'),
                  ),
                  TextButton(
                    onPressed: locked
                        ? null
                        : () {
                            setState(() {
                              _draft.reportLocation = null;
                            });
                          },
                    child: const Text('Remove location'),
                  ),
                ],
              ),
            ],
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }
}

class SavedReportLocation extends StatefulWidget {
  const SavedReportLocation({super.key, this.reportId, this.workOrderId})
    : assert((reportId == null) != (workOrderId == null));

  final String? reportId;
  final String? workOrderId;

  @override
  State<SavedReportLocation> createState() => _SavedReportLocationState();
}

class _SavedReportLocationState extends State<SavedReportLocation> {
  String? _userId;
  late Future<ReportLocation?> _future;

  void _load() {
    _userId = AuthService.current?.id;

    _future = _userId == null
        ? Future.value(null)
        : ReportLocationService.load(
            reportId: widget.reportId,
            workOrderId: widget.workOrderId,
          );
  }

  void _accountChanged() {
    if (mounted) setState(_load);
  }

  @override
  void initState() {
    super.initState();
    _load();
    AuthService.account.addListener(_accountChanged);
  }

  @override
  void didUpdateWidget(covariant SavedReportLocation old) {
    super.didUpdateWidget(old);

    if (old.reportId != widget.reportId ||
        old.workOrderId != widget.workOrderId) {
      _load();
    }
  }

  @override
  void dispose() {
    AuthService.account.removeListener(_accountChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_userId == null || AuthService.current?.id != _userId) {
      return const SizedBox.shrink();
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<ReportLocation?>(
          key: ValueKey('$_userId/${widget.reportId}/${widget.workOrderId}'),
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Text('Loading saved location…');
            }

            if (snapshot.hasError) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Could not load the saved location.'),
                  TextButton(
                    onPressed: () => setState(_load),
                    child: const Text('Retry'),
                  ),
                ],
              );
            }

            final point = snapshot.data;

            if (point == null) {
              return const Text(
                'No GPS location was attached. '
                'Use the building and room details.',
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Captured report location',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                Text(point.coordinates),
                Text(
                  'Estimated accuracy: '
                  '±${point.accuracyMetres.round()} m',
                ),
                OutlinedButton.icon(
                  onPressed: () => _openLocation(context, point),
                  icon: const Icon(Icons.map_outlined),
                  label: const Text('Open in Maps'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
