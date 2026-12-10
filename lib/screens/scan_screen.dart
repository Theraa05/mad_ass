import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../data/categories.dart';
import '../routes.dart';
import '../services/report_store.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/scanner_frame.dart';

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  _ScannedEquipment? _scanned;
  String? _scanError;
  String? _lastInvalidQr;

  void _onDetect(BarcodeCapture result) {
    if (!mounted || _scanned != null) return;

    for (final barcode in result.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw == null || raw.isEmpty) continue;

      final equipment = _ScannedEquipment.tryParse(raw);
      if (equipment == null) {
        // Avoid refreshing the screen continuously for the same unsupported QR.
        if (_lastInvalidQr != raw) {
          _lastInvalidQr = raw;
          setState(() {
            _scanError = 'This QR code does not contain a valid equipment ID. '
                'Try an equipment-label QR code instead.';
          });
        }
        continue;
      }

      setState(() {
        _scanned = equipment;
        _scanError = null;
      });
      // Removing MobileScanner after a successful scan releases the camera.
      return;
    }
  }

  void _useEquipmentDetails() {
    final equipment = _scanned;
    if (equipment == null) return;

    final draft = ReportStore.instance.draft;
    draft.equipmentId = equipment.id;

    // Apply metadata only if present and supported by the existing form.
    if (equipment.category != null &&
        repairCategories.any((item) => item.label == equipment.category)) {
      draft.category = equipment.category!;
    }
    if (equipment.building != null &&
        const {'Block A', 'Block B', 'Block C', 'Block D'}
            .contains(equipment.building)) {
      draft.building = equipment.building!;
    }
    if (equipment.room != null &&
        const {'201H', '202H', '203H'}.contains(equipment.room)) {
      draft.room = equipment.room!;
    }

    Navigator.pushNamed(context, AppRoutes.details);
  }

  void _enterManually() {
    ReportStore.instance.resetDraft();
    Navigator.pushNamed(context, AppRoutes.details);
  }

  @override
  Widget build(BuildContext context) {
    final equipment = _scanned;
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text('Report an Issue', style: TextStyle(fontSize: 14)),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const ScreenTitle('Scan equipment'),
                      const SizedBox(height: 4),
                      const Text(
                        'Align the equipment QR label inside the guide.',
                        style: TextStyle(color: TarumtColors.muted),
                      ),
                      const SizedBox(height: 16),
                      ScannerFrame(
                        hintText: equipment == null
                            ? 'Point the camera at the QR label'
                            : 'QR code scanned successfully',
                        cameraPreview: equipment == null
                            ? MobileScanner(
                          onDetect: _onDetect,
                        )
                            : null,
                      ),
                      const SizedBox(height: 16),
                      if (_scanError != null) ...[
                        Text(
                          _scanError!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (equipment == null)
                        const AppCard(
                          child: Row(
                            children: [
                              IconBadge(Icons.qr_code_scanner_rounded),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'No QR code scanned yet. Camera permission '
                                      'is required to scan equipment.',
                                ),
                              ),
                            ],
                          ),
                        )
                      else ...[
                        AppCard(
                          child: Row(
                            children: [
                              const IconBadge(
                                Icons.check_circle_rounded,
                                color: TarumtColors.success,
                                background: TarumtColors.successTint,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'QR scanned',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: TarumtColors.success,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      equipment.id,
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    Text(
                                      equipment.category == null &&
                                          equipment.building == null &&
                                          equipment.room == null
                                          ? 'Review category and location on the next screen.'
                                          : [
                                        equipment.category,
                                        equipment.building,
                                        equipment.room,
                                      ]
                                          .whereType<String>()
                                          .join(' · '),
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: TarumtColors.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            setState(() {
                              _scanned = null;
                              _scanError = null;
                              _lastInvalidQr = null;
                            });
                          },
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Scan another QR code'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: equipment == null ? null : _useEquipmentDetails,
                icon: const Icon(Icons.check_rounded),
                label: const Text('Use Equipment Details'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _enterManually,
                icon: const Icon(Icons.keyboard_alt_outlined),
                label: const Text('Enter Manually'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Supported QR formats:
///   1. A plain equipment ID: AC-D203H-101
///   2. JSON: {"equipmentId":"AC-D203H-101", "category":"Air Conditioning",
///            "building":"Block D", "room":"203H"}
/// A successful QR decode does NOT imply a lookup against the equipment database.
class _ScannedEquipment {
  const _ScannedEquipment({
    required this.id,
    this.category,
    this.building,
    this.room,
  });

  final String id;
  final String? category;
  final String? building;
  final String? room;

  static final _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{1,99}$');

  static _ScannedEquipment? tryParse(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;

    if (text.startsWith('{')) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic>) return null;
        final id = (decoded['equipmentId'] ?? decoded['equipment_id'])
            ?.toString()
            .trim();
        if (id == null || !_idPattern.hasMatch(id)) return null;

        String? optionalString(String key) {
          final result = decoded[key];
          return result is String && result.trim().isNotEmpty
              ? result.trim()
              : null;
        }

        return _ScannedEquipment(
          id: id,
          category: optionalString('category'),
          building: optionalString('building'),
          room: optionalString('room'),
        );
      } on FormatException {
        return null;
      }
    }

    if (!_idPattern.hasMatch(text)) return null;
    return _ScannedEquipment(id: text);
  }
}
