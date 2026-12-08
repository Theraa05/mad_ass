// MYREPAIR_CONTRIBUTIONS_V1
import 'package:flutter/material.dart';

import '../routes.dart';
import '../services/contribution_store.dart';
import 'common.dart';

class ContributionPointsLabel extends StatefulWidget {
  const ContributionPointsLabel({super.key});

  @override
  State<ContributionPointsLabel> createState() =>
      _ContributionPointsLabelState();
}

class _ContributionPointsLabelState extends State<ContributionPointsLabel> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return Text(
          _store.summary == null ? '— pts' : '${_store.summary!.points} pts',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        );
      },
    );
  }
}

class ContributionMenuRow extends StatefulWidget {
  const ContributionMenuRow({super.key});

  @override
  State<ContributionMenuRow> createState() => _ContributionMenuRowState();
}

class _ContributionMenuRowState extends State<ContributionMenuRow> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return MenuRow(
          Icons.star_outline_rounded,
          'My Contributions',
          subtitle: _store.summary == null
              ? 'View points and badges'
              : '${_store.summary!.points} points',
          onTap: () {
            Navigator.pushNamed(context, AppRoutes.contributions);
          },
        );
      },
    );
  }
}
