// MYREPAIR_DRAFT_BACK_FIX_V1
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/report_draft_autosave.dart';

class ReportDraftGate extends StatefulWidget {
  const ReportDraftGate({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  State<ReportDraftGate> createState() => _ReportDraftGateState();
}

class _ReportDraftGateState extends State<ReportDraftGate>
    with WidgetsBindingObserver {
  final save = ReportDraftAutosave.instance;
  bool leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(save.open());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(save.flush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(save.flush());
    super.dispose();
  }

  Future<void> saveAndLeave(Object? result) async {
    if (leaving) return;

    final route = ModalRoute.of(context);

    setState(() => leaving = true);

    final ok = await save.flush();

    if (!mounted) return;

    setState(() => leaving = false);

    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            save.saveError ??
                'The draft is not saved yet. '
                    'Retry the draft save before leaving.',
          ),
        ),
      );
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          route != null &&
          route.isCurrent &&
          ModalRoute.of(context) == route) {
        unawaited(Navigator.of(context).maybePop(result));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: save,
      builder: (context, _) {
        if (save.ready) {
          return PopScope<Object?>(
            canPop: !leaving && !save.dirty && !save.saving,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop &&
                  !leaving &&
                  (save.dirty || save.saving)) {
                unawaited(saveAndLeave(result));
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                AbsorbPointer(
                  absorbing: leaving,
                  child: widget.child,
                ),
                if (leaving)
                  const Positioned.fill(
                    child: ColoredBox(
                      color: Color(0x44000000),
                      child: Center(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: const Text('Report an Issue'),
          ),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: save.loading
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          save.loadError ??
                              'Open the report form again to continue.',
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () => save.open(reload: true),
                          child: const Text('Retry loading draft'),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

class ReportDraftStatus extends StatelessWidget {
  const ReportDraftStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final save = ReportDraftAutosave.instance;

    return ListenableBuilder(
      listenable: save,
      builder: (context, _) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                save.message,
                style: TextStyle(
                  fontSize: 12,
                  color: save.saveError == null
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : Theme.of(context).colorScheme.error,
                ),
              ),
              if (save.saveError != null)
                TextButton(
                  onPressed: save.saving
                      ? null
                      : () => save.conflict
                          ? save.open(reload: true)
                          : save.flush(),
                  child: Text(
                    save.conflict
                        ? 'Reload saved draft'
                        : 'Retry draft save',
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
