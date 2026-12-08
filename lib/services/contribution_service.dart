// MYREPAIR_CONTRIBUTIONS_V1
import 'auth_service.dart';
import 'backend_service.dart';

class ContributionAward {
  const ContributionAward(
    this.reportId,
    this.category,
    this.location,
    this.earnedAt,
  );

  final String reportId;
  final String category;
  final String location;
  final DateTime earnedAt;
}

class ContributionSummary {
  ContributionSummary._(
    this.userId,
    this.points,
    List<ContributionAward> awards,
  ) : awards = List.unmodifiable(awards);

  final String userId;
  final int points;
  final List<ContributionAward> awards;

  int get verifiedReports => awards.length;

  static const badges = [('Rookie', 10), ('Helper', 30), ('Champion', 100)];

  (String, int)? get nextBadge {
    for (final badge in badges) {
      if (points < badge.$2) return badge;
    }
    return null;
  }

  factory ContributionSummary.fromJson(
    Map<String, dynamic> row,
    String expectedId,
  ) {
    final points = row['points'];
    final count = row['verified_reports'];
    final raw = row['awards'];

    if (row['user_id'] != expectedId ||
        points is! int ||
        points < 0 ||
        count is! int ||
        count < 0 ||
        raw is! List ||
        raw.length != count ||
        points != count * 10) {
      throw const FormatException(
        'The contribution totals do not match this account.',
      );
    }

    final ids = <String>{};
    final awards = <ContributionAward>[];

    for (final value in raw) {
      final award = Map<String, dynamic>.from(value as Map);
      final id = award['report_id'];

      if (id is! String ||
          id.isEmpty ||
          !ids.add(id) ||
          award['reporter_id'] != expectedId ||
          award['points'] != 10 ||
          award['work_order_id'] is! String ||
          award['category'] is! String ||
          award['location'] is! String) {
        throw const FormatException('Invalid contribution history.');
      }

      awards.add(
        ContributionAward(
          id,
          award['category'] as String,
          award['location'] as String,
          DateTime.parse(award['earned_at'] as String).toUtc(),
        ),
      );
    }

    return ContributionSummary._(expectedId, points, awards);
  }
}

class ContributionService {
  static void _check(String id) {
    if (AuthService.current?.id != id ||
        AuthService.current?.role != UserRole.reporter ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError('Sign in as the reporter to view contributions.');
    }
  }

  static Future<ContributionSummary> load(String id) async {
    _check(id);

    final raw = await BackendService.client
        .rpc('my_report_contributions')
        .timeout(const Duration(seconds: 25));

    _check(id);

    return ContributionSummary.fromJson(
      Map<String, dynamic>.from(raw as Map),
      id,
    );
  }
}
