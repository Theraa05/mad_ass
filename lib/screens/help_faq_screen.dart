import 'package:flutter/material.dart';

class HelpFaqScreen extends StatefulWidget {
  const HelpFaqScreen({super.key});

  @override
  State<HelpFaqScreen> createState() => _HelpFaqScreenState();
}

class _HelpFaqScreenState extends State<HelpFaqScreen> {
  final _search = TextEditingController();

  String _category = 'All';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim().toLowerCase();

    final categories = ['All', ..._faqs.map((item) => item.category).toSet()];

    final visible = _faqs.where((item) {
      final categoryMatches = _category == 'All' || item.category == _category;

      final searchable = '${item.question} ${item.answer} ${item.category}'
          .toLowerCase();

      return categoryMatches && (query.isEmpty || searchable.contains(query));
    }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Help & FAQ')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 850),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              const Text(
                'Your MYREPAIR reporter guide',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Find out how to report an issue, '
                'follow a repair and get help.',
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Submit your first report',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (var i = 0; i < _quickSteps.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 13,
                                child: Text(
                                  '${i + 1}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(child: Text(_quickSteps[i])),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Search help',
                  hintText: 'Try photo, draft, password or points',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            setState(() => _search.clear());
                          },
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final category in categories)
                    ChoiceChip(
                      label: Text(category),
                      selected: _category == category,
                      onSelected: (_) {
                        setState(() => _category = category);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                '${visible.length} '
                'question${visible.length == 1 ? '' : 's'}',
              ),
              const SizedBox(height: 8),
              if (visible.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'No matching questions. '
                      'Choose All or try another search word.',
                    ),
                  ),
                ),
              for (final item in visible)
                Card(
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    key: PageStorageKey(item.question),
                    title: Text(
                      item.question,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      item.category,
                      style: const TextStyle(fontSize: 12),
                    ),
                    onExpansionChanged: (open) {
                      if (open) {
                        FocusScope.of(context).unfocus();
                      }
                    },
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: SelectableText(
                          item.answer,
                          style: const TextStyle(height: 1.5),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              const Text(
                'Need more help? Contact your maintenance '
                'coordinator through the official campus contact '
                'channels and include your report ID.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Faq {
  const _Faq(this.category, this.question, this.answer);

  final String category;
  final String question;
  final String answer;
}

const _quickSteps = [
  'Sign in with your registered MYREPAIR reporter account.',
  'Choose Start Report, or Scan Equipment QR if the equipment '
      'has a supported QR label.',
  'Check the equipment ID, category, building and room. '
      'Describe the fault clearly. Add GPS location if available.',
  'Press Continue. Select the urgency, explain the impact '
      'and attach a clear JPG or PNG photo if useful.',
  'Press Submit Report and wait for the Issue submitted '
      'confirmation and report ID.',
  'Open My Reports to follow updates, reply to information '
      'requests and provide feedback after approval.',
];

const _faqs = <_Faq>[
  _Faq(
    'Getting started',
    'How do I get a reporter account?',
    'Use an account registered for MYREPAIR reporter access. '
        'Contact your coordinator if you do not have an account '
        'or your role is incorrect. Signing in with an email '
        'address does not create a new account.',
  ),
  _Faq(
    'Getting started',
    'How do I submit a useful report?',
    '1. Choose Start Report and select the correct building, '
        'room and category.\n'
        '2. Enter the equipment ID from its label.\n'
        '3. Explain what is wrong, when it happens and how '
        'it affects the space.\n'
        '4. Press Continue, select the urgency and add '
        'a useful photo if available.\n'
        '5. Press Submit Report and wait for confirmation.\n\n'
        'For example: "The ceiling fan in Room 203H does '
        'not turn on. The room becomes uncomfortable '
        'during afternoon classes."',
  ),
  _Faq(
    'Getting started',
    'How should I choose the urgency?',
    'Choose the level that best describes how much the fault '
        'affects the space. Explain which equipment or '
        'activities cannot be used and why the issue matters.\n\n'
        'The coordinator assesses the report and confirms '
        'the repair priority and schedule. Selecting High '
        'urgency does not guarantee an immediate repair.',
  ),
  _Faq(
    'Getting started',
    'How do I scan equipment, and what if the camera fails?',
    '1. Choose Scan Equipment QR and allow camera access.\n'
        '2. Point the camera at the equipment-label QR code.\n'
        '3. Check the scanned information and press '
        'Use Equipment Details.\n'
        '4. Review the category and location before continuing.\n\n'
        'If the code is unsupported or the camera cannot open, '
        'choose Enter Manually. You can still report the issue '
        'using the equipment ID printed on its label.',
  ),
  _Faq(
    'Drafts & connection',
    'Will my unfinished report be saved?',
    'The form saves changes automatically while you type '
        'when connected to the internet. Wait until Draft saved '
        'appears before leaving.\n\n'
        'Open Start Report again with the same account to '
        'restore the saved draft. If you see a saving error, '
        'use the draft retry action. Changes without a '
        'successful save confirmation may be lost.',
  ),
  _Faq(
    'Drafts & connection',
    'How long is my draft kept?',
    'An unfinished draft expires 7 days after its last saved '
        'change. Saving another change extends its expiry. '
        'A successful report submission clears the matching '
        'draft. Submitting a report is different from saving a draft.',
  ),
  _Faq(
    'Drafts & connection',
    'Can I use MYREPAIR without internet?',
    'Some previously cached information may remain available '
        'on your device. Signing in, submitting reports, saving '
        'cloud drafts and loading new updates require internet.\n\n'
        'Reconnect and check the displayed save or submission '
        'result. Do not assume a report or draft reached the '
        'server while you were offline.',
  ),
  _Faq(
    'Drafts & connection',
    'What should I do if submission fails?',
    '1. Keep the current report form open and check your connection.\n'
        '2. Read the error message and use Retry submission '
        'for that same report.\n'
        '3. Wait for the Issue submitted screen and report ID.\n\n'
        'Avoid starting a second copy just because confirmation '
        'was delayed. If the problem continues, contact the '
        'coordinator with the error and any report ID shown.',
  ),
  _Faq(
    'Photos & location',
    'How do I add a GPS location?',
    'Use the location control on Issue details and allow '
        'location access. Wait for capture to finish, '
        'then check the result.\n\n'
        'GPS helps identify the position, but it does not '
        'automatically identify an indoor room. Always check '
        'the building and room. If permission is denied or GPS '
        'is inaccurate, enter the correct location details manually. '
        'A saved GPS position over 24 hours old must be captured '
        'again or removed before a new submission.',
  ),
  _Faq(
    'Photos & location',
    'Which photos can I attach?',
    'Choose a JPG, JPEG or PNG image up to 5 MB. Show the '
        'equipment and fault clearly, with its label or surroundings '
        'when helpful. Wait for the preview to appear before submitting.\n\n'
        'The initial report photo is optional. If the coordinator '
        'later requests a photo, attach it when providing '
        'the requested information.',
  ),
  _Faq(
    'Photos & location',
    'Where can I view my uploaded photos?',
    'Open Settings, select Uploaded photos and tap a thumbnail '
        'to enlarge it. Use the zoom controls or pinch gesture '
        'to inspect the image.\n\n'
        'This gallery lists the current account\'s uploads. '
        'Other photographic evidence linked to a repair may '
        'be viewed from that report\'s details.',
  ),
  _Faq(
    'Photos & location',
    'Does Clear Cached Photos delete my uploaded photos?',
    'Clear Cached Photos removes temporary image-cache '
        'entries for the current app session. The screen '
        'shows the measured Before, After and Cleared amounts.\n\n'
        'Your uploaded photos, submitted reports and saved '
        'drafts are kept. Images can load again when you reopen '
        'them. The displayed cache figure is not the phone\'s '
        'total storage or browser disk usage.',
  ),
  _Faq(
    'Tracking & feedback',
    'How do I check progress, and what do the statuses mean?',
    'Open My Reports and select your report.\n\n'
        'Submitted: the report has been received.\n'
        'Under review: the coordinator is assessing it.\n'
        'Needs info: you need to provide the requested details.\n'
        'Assigned: a technician has been allocated.\n'
        'In progress: repair work is underway.\n'
        'Pending verification: completion was submitted '
        'and awaits inspection.\n'
        'Rework required: further repair work is needed.\n'
        'Resolved: the coordinator has approved the repair.\n\n'
        'Read the timeline for explanations of delays, '
        'schedule changes or paused work.',
  ),
  _Faq(
    'Tracking & feedback',
    'What do I do when my report says Needs info?',
    '1. Open My Reports and select the report.\n'
        '2. Open Messages and feedback, then choose '
        'Provide More Information when available.\n'
        '3. Read the coordinator\'s question and answer it clearly.\n'
        '4. Attach a photo if one was requested, then press Send.\n\n'
        'Keep the reply in the existing report so its '
        'history stays together.',
  ),
  _Faq(
    'Tracking & feedback',
    'The report is resolved, but the equipment still fails. What now?',
    'Open the resolved report, choose Messages and feedback, '
        'then Review Repair when available. Select Still Not Working, '
        'describe the remaining fault and attach a useful photo '
        'if available. Send the feedback for coordinator review.\n\n'
        'Feedback becomes available after repair approval '
        'and can be submitted once per repair submission. '
        'The coordinator decides the follow-up action; '
        'feedback does not automatically reopen the job.',
  ),
  _Faq(
    'Tracking & feedback',
    'What does the notification bell show?',
    'The bell opens updates about your reports, such as '
        'information requests, assignments and repair decisions. '
        'Tap an update to open its report. Use All or Unread '
        'to filter the list, and Read all to mark the '
        'available updates as read.\n\n'
        'Read status is saved on the current device. '
        'The bell is an in-app update list.',
  ),
  _Faq(
    'Tracking & feedback',
    'When will I receive an email, and what if it is missing?',
    'A resolution email is queued after the coordinator approves '
        'the repair as resolved. Submitting a report or a technician '
        'finishing work does not by itself mean the repair is approved.\n\n'
        'Check your registered email address, Inbox and Spam/Junk. '
        'Allow time for email processing, and check My Reports '
        'for the saved status. Contact the coordinator with your '
        'report ID if an expected resolution email remains missing.',
  ),
  _Faq(
    'Account & support',
    'How do contribution points and badges work?',
    'A qualifying report earns 10 points once after verified '
        'repair approval. Points are not awarded simply for '
        'submitting a report. Retrying the same report does '
        'not earn another award.\n\n'
        'Open My Contributions to view your points, '
        'badge progress and contribution history.',
  ),
  _Faq(
    'Account & support',
    'What if I forget my MYREPAIR password?',
    '1. On the sign-in screen, select Forgot password?.\n'
        '2. Enter your registered email and choose Send reset code.\n'
        '3. Check Inbox and Spam/Junk, then enter the code in MYREPAIR.\n'
        '4. Enter matching new passwords with at least 8 characters '
        'and select Reset password.\n'
        '5. Sign in using the new password.\n\n'
        'Use the latest email code. If it expires, request another '
        'code when Resend code becomes available. For '
        'email-delivery problems, contact the coordinator.',
  ),
  _Faq(
    'Account & support',
    'Who can see my report?',
    'Your reporter account can access its own reports. '
        'Authorised coordinators manage the maintenance workflow, '
        'and assigned technicians receive the information needed '
        'for their work. Other reporters do not receive access '
        'to your reports through the reporter screens.',
  ),
  _Faq(
    'Account & support',
    'Can I edit or delete a submitted report?',
    'The current reporter workflow does not provide general '
        'editing or deletion after submission. Reply in the '
        'existing report when the coordinator requests clarification. '
        'For an incorrect equipment ID, location or other submitted '
        'information, contact the coordinator and quote the '
        'report ID before creating another report.',
  ),
  _Faq(
    'Account & support',
    'What should I do about an urgent safety problem?',
    'For immediate danger, contact campus security or the '
        'maintenance team through the official campus emergency '
        'channels. Do not wait for an app response. Submit a '
        'maintenance report when it is safe to do so.',
  ),
];
