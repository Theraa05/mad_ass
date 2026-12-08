import 'package:flutter/material.dart';
import '../data/categories.dart';
import '../routes.dart';
import '../services/report_draft_autosave.dart';
import '../services/report_store.dart';
import '../widgets/category_grid.dart';
import '../widgets/common.dart';
import '../widgets/report_draft_widgets.dart';
import '../widgets/report_location_widgets.dart';

class IssueDetailsScreen extends StatelessWidget {
  const IssueDetailsScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const ReportDraftGate(child: _IssueDetailsForm());
}

class _IssueDetailsForm extends StatefulWidget {
  const _IssueDetailsForm();

  @override
  State<_IssueDetailsForm> createState() => _IssueDetailsFormState();
}

class _IssueDetailsFormState extends State<_IssueDetailsForm> {
  static const buildings = ['Block A', 'Block B', 'Block C', 'Block D'];
  static const rooms = ['201H', '202H', '203H'];

  final draft = ReportStore.instance.draft;

  late String building =
      buildings.contains(draft.building) ? draft.building : buildings.first;
  late String room = rooms.contains(draft.room) ? draft.room : rooms.first;
  late int category = initialCategory();

  late final equipment = TextEditingController(text: draft.equipmentId);
  late final description = TextEditingController(text: draft.description);

  bool get locked => draft.pendingSubmission != null;

  int initialCategory() {
    final index =
        repairCategories.indexWhere((c) => c.label == draft.category);
    return index < 0 ? 0 : index;
  }

  @override
  void dispose() {
    equipment.dispose();
    description.dispose();
    super.dispose();
  }

  void changed([String? value]) {
    if (locked || !identical(ReportStore.instance.draft, draft)) return;

    draft.category = repairCategories[category].label;
    draft.building = building;
    draft.room = room;
    draft.equipmentId = equipment.text;
    draft.description = description.text;

    ReportDraftAutosave.instance.changed();
  }

  void next() {
    if (draft.locationLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for location capture to finish.'),
        ),
      );
      return;
    }

    if (ReportDraftAutosave.instance.staleLocation) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This saved GPS location is over 24 hours old. '
            'Capture it again or remove it.',
          ),
        ),
      );
      return;
    }

    if (!locked &&
        (equipment.text.trim().isEmpty ||
            description.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please fill in the equipment ID and description.',
          ),
        ),
      );
      return;
    }

    if (!locked) changed();
    Navigator.pushNamed(context, AppRoutes.impact);
  }

  Widget dropdown(
    IconData icon,
    String value,
    List<String> items,
    ValueChanged<String> update,
  ) =>
      DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(
          prefixIcon: Icon(icon, size: 20),
        ),
        items: items
            .map((v) => DropdownMenuItem(value: v, child: Text(v)))
            .toList(),
        onChanged: locked
            ? null
            : (v) {
                if (v != null) {
                  setState(() => update(v));
                  changed();
                }
              },
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text('Report an Issue'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            const StepHeader(
              step: 1,
              total: 2,
              title: 'Issue details',
            ),
            const ReportDraftStatus(),
            const ReportLocationInput(),
            const FieldLabel('Building *'),
            dropdown(
              Icons.apartment_rounded,
              building,
              buildings,
              (v) => building = v,
            ),
            const FieldLabel('Room / Area *'),
            dropdown(
              Icons.meeting_room_outlined,
              room,
              rooms,
              (v) => room = v,
            ),
            const FieldLabel('Category *'),
            IgnorePointer(
              ignoring: locked,
              child: CategoryGrid(
                selected: category,
                onSelected: (i) {
                  setState(() => category = i);
                  changed();
                },
              ),
            ),
            const FieldLabel('Equipment ID *'),
            TextField(
              controller: equipment,
              readOnly: locked,
              maxLength: 100,
              onChanged: changed,
              decoration: const InputDecoration(
                hintText: 'AC-D203H-101',
                prefixIcon: Icon(Icons.qr_code_2_rounded, size: 20),
              ),
            ),
            const FieldLabel('Description *'),
            TextField(
              controller: description,
              readOnly: locked,
              maxLines: 4,
              maxLength: 2000,
              onChanged: changed,
              decoration: const InputDecoration(
                hintText: 'Describe the equipment problem.',
              ),
            ),
            if (locked)
              const Text(
                'A submission is awaiting confirmation. '
                'Continue to retry the same submission.',
              ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: next,
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
  }
}
