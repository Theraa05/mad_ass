import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/report_persistence.dart';
import '../services/report_store.dart';
import '../services/shared_reports.dart';
import '../services/shared_work_orders.dart';

class ReportDataStatus extends StatelessWidget {
  const ReportDataStatus({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final store = ReportStore.instance;
    final shared = store.sharedReports;
    final workOrders = store.sharedWorkOrders;

    return ListenableBuilder(
      listenable: Listenable.merge([
        AuthService.account,
        shared,
        workOrders,
        store.persistence.status,
      ]),
      child: child,
      builder: (context, page) {
        final onlineData = store.usesSharedReports;
        final local = store.persistence.status.value;

        if (!onlineData && local == DeviceSaveStatus.inactive) {
          return page!;
        }

        final loading = onlineData
            ? shared.status == SharedReportsStatus.loading ||
                  workOrders.status == SharedWorkOrdersStatus.loading
            : local == DeviceSaveStatus.saving;

        final failed = onlineData
            ? shared.status == SharedReportsStatus.failed ||
                  workOrders.status == SharedWorkOrdersStatus.failed ||
                  shared.cacheError != null ||
                  workOrders.cacheError != null
            : local == DeviceSaveStatus.failed;

        final message = onlineData
            ? shared.status == SharedReportsStatus.failed ||
                      workOrders.status == SharedWorkOrdersStatus.failed
                  ? 'Could not refresh shared data. Showing the last available records.'
                  : loading
                  ? 'Loading shared reports and work orders...'
                  : shared.cacheError != null || workOrders.cacheError != null
                  ? 'Shared data loaded. Could not save a device copy.'
                  : 'Shared reports and work orders loaded'
            : failed
            ? 'Changes are not saved on this device.'
            : loading
            ? 'Saving on this device...'
            : 'Saved on this device';

        final colors = Theme.of(context).colorScheme;

        return Material(
          color: colors.surface,
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Container(
                  color: failed
                      ? colors.errorContainer
                      : colors.primaryContainer,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      if (loading)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        Icon(
                          failed
                              ? Icons.error_outline
                              : Icons.check_circle_outline,
                          size: 18,
                        ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(message)),
                      if (onlineData)
                        IconButton(
                          tooltip: 'Refresh shared data',
                          onPressed: loading ? null : store.refreshSharedData,
                          icon: const Icon(Icons.refresh),
                        )
                      else if (failed)
                        TextButton(
                          onPressed: store.persistence.retry,
                          child: const Text('Retry save'),
                        ),
                    ],
                  ),
                ),
                Expanded(child: page!),
              ],
            ),
          ),
        );
      },
    );
  }
}
