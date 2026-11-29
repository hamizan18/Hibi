import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../application/counter_habit_providers.dart';
import '../domain/habit_analytics.dart';
import '../domain/habit_schedule.dart';

/// Read-only, privacy-filtered today's score and scheduled-occurrence streaks.
class TodayHabitInsights extends ConsumerStatefulWidget {
  const TodayHabitInsights({
    super.key,
    required this.date,
    required this.includePrivate,
    required this.revision,
  });

  final LocalDate date;
  final bool includePrivate;
  final int revision;

  @override
  ConsumerState<TodayHabitInsights> createState() => _TodayHabitInsightsState();
}

class _TodayHabitInsightsState extends ConsumerState<TodayHabitInsights> {
  late Future<(List<CalendarHeatmapCell>, List<HabitStreakSummary>)> _data;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant TodayHabitInsights oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.date != widget.date ||
        oldWidget.includePrivate != widget.includePrivate ||
        oldWidget.revision != widget.revision) {
      _load();
    }
  }

  void _load() {
    final date = widget.date;
    final start = date;
    final filter = HabitAnalyticsFilter(includePrivate: widget.includePrivate);
    final heatmap = ref.read(calendarHeatmapReaderProvider);
    final streaks = ref.read(habitStreakReaderProvider);
    _data = () async {
      final cells = await heatmap.readRangeHeatmap(
        startInclusive: start,
        endInclusive: date,
        filter: filter,
      );
      final summaries = await streaks.readAllStreaks(
        asOfDate: date,
        filter: filter,
      );
      return (cells, summaries);
    }();
  }

  String _date(LocalDate date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  String _streak(HabitStreakSummary streak) => switch (streak.state) {
    StreakResolutionState.noApplicableHistory => 'No streak data',
    StreakResolutionState.excluded => 'Streak excluded',
    StreakResolutionState.unresolved => 'Streak unresolved',
    StreakResolutionState.activePendingToday =>
      streak.currentStreak == 0
          ? 'No completed streak yet · today pending'
          : '${streak.currentStreak} scheduled completions · today pending',
    StreakResolutionState.active =>
      '${streak.currentStreak} scheduled completions',
    StreakResolutionState.broken => '0 scheduled days · streak broken',
  };

  String _status(HabitAnalyticsStatus status) => switch (status) {
    HabitAnalyticsStatus.notApplicable => 'Not scheduled or active',
    HabitAnalyticsStatus.unknown => 'Unknown',
    HabitAnalyticsStatus.pending => 'Pending',
    HabitAnalyticsStatus.partial => 'Partial',
    HabitAnalyticsStatus.completed => 'Completed',
    HabitAnalyticsStatus.failed => 'Failed',
    HabitAnalyticsStatus.recovered => 'Recovered',
    HabitAnalyticsStatus.excused => 'Excused',
    HabitAnalyticsStatus.conflict => 'Conflict',
  };

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<(List<CalendarHeatmapCell>, List<HabitStreakSummary>)>(
          // Never retain a private snapshot while the privacy filter changes.
          key: ValueKey(widget.includePrivate),
          future: _data,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Could not load insights.'),
                  TextButton(
                    onPressed: () => setState(_load),
                    child: const Text('Try again'),
                  ),
                ],
              );
            }
            if (snapshot.connectionState != ConnectionState.done ||
                !snapshot.hasData) {
              return const Text('Loading insights…');
            }
            final (cells, streaks) = snapshot.data!;
            final today = cells
                .where((cell) => cell.date == widget.date)
                .firstOrNull;
            final score = today?.scoreSummary.weightedScorePercent;
            final colors = Theme.of(context).colorScheme;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Today's progress",
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                const Text('Weighted score from recorded, eligible habits'),
                const SizedBox(height: 12),
                Text(
                  '${_date(widget.date)} · ${score == null ? 'No score data' : '${score.toStringAsFixed(0)}%'}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (score != null) ...[
                  const SizedBox(height: 8),
                  Semantics(
                    label: "Today's weighted score",
                    value: '${score.toStringAsFixed(0)}%',
                    child: ExcludeSemantics(
                      child: LinearProgressIndicator(
                        value: score / 100,
                        minHeight: 8,
                        color: colors.primary,
                        backgroundColor: colors.surfaceContainerHighest,
                      ),
                    ),
                  ),
                ],
                if (today?.scoreSummary.isIncompleteRecording ?? false)
                  Text(
                    score == null ? 'Some habits are still pending.' : 'Some habits are still pending; this score is partial.',
                  ),
                if ((today?.scoreSummary.unavailableRecordedScoreCount ?? 0) >
                    0)
                  const Text(
                    'Some recorded scores are unavailable; they are excluded from the score.',
                  ),
                if (today == null || today.evaluations.isEmpty)
                  const Text('No visible habit data for this day.')
                else
                  for (final evaluation in today.evaluations)
                    Text('${evaluation.name}: ${_status(evaluation.status)}'),
                const SizedBox(height: 12),
                Text(
                  'Current streaks',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Text(
                  'Completed and recovered scheduled occurrences count; '
                  'unscheduled and excused days do not break a streak.',
                ),
                if (streaks.isEmpty)
                  const Text('No streak data')
                else
                  for (final streak in streaks)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.local_fire_department,
                            color: colors.primary,
                            semanticLabel: 'Streak',
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${streak.habitName}: ${_streak(streak)}',
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            );
          },
        ),
      ),
    );
  }
}
