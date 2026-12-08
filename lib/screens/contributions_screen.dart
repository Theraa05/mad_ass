// MYREPAIR_CONTRIBUTIONS_V1
import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/contribution_service.dart';
import '../services/contribution_store.dart';

class ContributionsScreen extends StatefulWidget {
  const ContributionsScreen({super.key});

  @override
  State<ContributionsScreen> createState() => _ContributionsScreenState();
}

class _ContributionsScreenState extends State<ContributionsScreen> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  Widget _card(Widget child) {
    return Card(
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Contributions'),
        actions: [
          ListenableBuilder(
            listenable: _store,
            builder: (context, _) {
              return IconButton(
                tooltip: 'Refresh contributions',
                onPressed: _store.loading ? null : _store.refresh,
                icon: const Icon(Icons.refresh_rounded),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          if (AuthService.current?.role != UserRole.reporter) {
            return const Center(child: Text('Reporter access is required.'));
          }

          final data = _store.summary;

          if (data == null && _store.loading) {
            return const Center(child: CircularProgressIndicator());
          }

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 850),
              child: RefreshIndicator(
                onRefresh: _store.refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_store.error != null)
                      _card(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Could not refresh contributions. '
                              'Please try again.',
                            ),
                            TextButton(
                              onPressed: _store.loading ? null : _store.refresh,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),

                    if (data != null) ...[
                      if (_store.loading) const LinearProgressIndicator(),

                      _card(
                        Column(
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 44,
                              color: Colors.amber,
                            ),
                            Text(
                              '${data.points}',
                              style: Theme.of(context).textTheme.displayMedium,
                            ),
                            Text(
                              'points · ${data.verifiedReports} '
                              'verified '
                              '${data.verifiedReports == 1 ? 'report' : 'reports'}',
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Earn 10 points once for each report '
                              'approved by the coordinator.',
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      const Text(
                        'Badges',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                        ),
                      ),

                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final badge in ContributionSummary.badges)
                            Chip(
                              avatar: Icon(
                                data.points >= badge.$2
                                    ? Icons.verified_rounded
                                    : Icons.lock_outline_rounded,
                              ),
                              label: Text('${badge.$1} · ${badge.$2} pts'),
                            ),
                        ],
                      ),

                      _card(
                        data.nextBadge == null
                            ? const Text('All badges earned!')
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Next badge: '
                                    '${data.nextBadge!.$1}',
                                  ),
                                  Text(
                                    '${data.points} / '
                                    '${data.nextBadge!.$2} points',
                                  ),
                                  const SizedBox(height: 8),
                                  LinearProgressIndicator(
                                    value: (data.points / data.nextBadge!.$2)
                                        .clamp(0.0, 1.0)
                                        .toDouble(),
                                  ),
                                ],
                              ),
                      ),

                      const SizedBox(height: 16),

                      const Text(
                        'Contribution history',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                        ),
                      ),

                      if (data.awards.isEmpty)
                        _card(
                          const Text(
                            'No verified contributions yet. '
                            'Points appear after a coordinator '
                            'approves a repair for your report.',
                          ),
                        ),

                      for (final award in data.awards)
                        _card(
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.verified_rounded),
                            title: Text(award.reportId),
                            subtitle: Text(
                              '${award.category}\n'
                              '${award.location}\n'
                              '${MaterialLocalizations.of(context).formatMediumDate(award.earnedAt.toUtc().add(const Duration(hours: 8)))}',
                            ),
                            trailing: const Text(
                              '+10 pts',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
