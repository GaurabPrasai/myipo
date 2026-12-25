import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/calendar_event.dart';
import '../services/feed_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/shared_widgets.dart';

final DateFormat _calendarDateFmt = DateFormat('EEE, MMM d, yyyy');

class CalendarScreen extends StatefulWidget {
  final StorageService storage;
  const CalendarScreen({super.key, required this.storage});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  List<CalendarEvent> _events = [];
  bool _loading = true;
  bool _refreshing = false;
  bool _fromCache = false;
  bool _showPast = false;
  String _filter = 'all';

  static const _filters = [
    ('all', 'All'),
    ('ipo', 'IPOs'),
    ('holiday', 'Holidays'),
    ('agm', 'Meetings / Book close'),
    ('lock_in', 'Lock-in'),
  ];

  @override
  void initState() {
    super.initState();
    final cached = widget.storage.getCachedCalendarEvents();
    if (cached != null && cached.isNotEmpty) {
      _events = cached;
      _loading = false;
      _fromCache = true;
    }
    _loadCalendar(userInitiated: false);
  }

  Future<void> _loadCalendar({required bool userInitiated}) async {
    if (_refreshing) return;
    if (userInitiated) {
      setState(() => _refreshing = true);
    } else {
      _refreshing = true;
    }
    try {
      final result = await FeedService.instance.fetchCalendar(
        storage: widget.storage,
      );
      if (!mounted) return;
      setState(() {
        _events = result.events;
        _fromCache = result.fromCache;
        _loading = false;
        _refreshing = false;
      });
      if (userInitiated && result.fromCache) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not refresh. Showing saved events.'),
          ),
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _refreshing = false;
      });
    }
  }

  List<CalendarEvent> get _filteredEvents {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final byDate = _showPast
        ? (_events.where((e) => e.date.isBefore(today)).toList()
            ..sort((a, b) => b.date.compareTo(a.date)))
        : _events.where((e) => !e.date.isBefore(today)).toList();
    return switch (_filter) {
      'ipo' => byDate
          .where((e) => e.type == 'ipo_open' || e.type == 'ipo_close')
          .toList(),
      'holiday' => byDate.where((e) => e.type == 'holiday').toList(),
      'agm' => byDate
          .where((e) => e.type == 'agm' || e.type == 'book_close')
          .toList(),
      'lock_in' => byDate.where((e) => e.type == 'lock_in').toList(),
      _ => byDate,
    };
  }

  @override
  Widget build(BuildContext context) {
    final visible = _filteredEvents;
    final dateFmt = _calendarDateFmt;

    final grouped = <String, List<CalendarEvent>>{};
    for (final event in visible) {
      final key = dateFmt.format(event.date);
      grouped.putIfAbsent(key, () => []).add(event);
    }

    final (emptyTitle, emptySubtitle) = switch ((_filter != 'all', _showPast)) {
      (true, _) => ('Nothing here right now', 'Try another filter.'),
      (false, true) => (
        'No past events',
        'IPO open/close dates, holidays, AGM, and lock-in unlocks will appear here.',
      ),
      (false, false) => (
        'No upcoming events',
        'IPO open/close dates, holidays, AGM, and lock-in unlocks will appear here.',
      ),
    };

    return Scaffold(
      backgroundColor: context.appBg,
      appBar: AppBar(
        titleSpacing: 4,
        title: Text(_showPast ? 'Past events' : 'Calendar'),
        actions: [
          TextButton(
            onPressed: () => setState(() => _showPast = !_showPast),
            child: Text(_showPast ? 'Upcoming' : 'Show past'),
          ),
          IconButton(
            tooltip: 'Refresh calendar',
            onPressed: _refreshing
                ? null
                : () => _loadCalendar(userInitiated: true),
            icon: _refreshing
                ? const AppSpinner(size: 18)
                : const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => _loadCalendar(userInitiated: true),
        color: context.appAccent,
        child: _loading
            ? const Center(child: AppSpinner(size: 28))
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  0,
                  4,
                  0,
                  32 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Row(
                        children: [
                          for (int i = 0; i < _filters.length; i++) ...[
                            if (i > 0) const SizedBox(width: 8),
                            _buildFilterChip(
                              context,
                              _filters[i].$1,
                              _filters[i].$2,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_fromCache && !FeedService.instance.isConfigured) ...[
                          const SizedBox(height: 12),
                          const NoticeBanner(
                            icon: Icons.cloud_off_rounded,
                            message:
                                'Live calendar updates are not available in this build.',
                          ),
                        ],
                        const SizedBox(height: 16),
                        if (visible.isEmpty)
                          SurfaceCard(
                            radius: 16,
                            child: EmptyState(
                              compact: true,
                              icon: Icons.calendar_today_outlined,
                              title: emptyTitle,
                              subtitle: emptySubtitle,
                            ),
                          )
                        else
                          for (final entry in grouped.entries) ...[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8, top: 6),
                              child: Text(
                                entry.key.toUpperCase(),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.9,
                                  color: context.appInkMuted,
                                ),
                              ),
                            ),
                            ...entry.value.map(
                              (event) => Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: _EventCard(event: event),
                              ),
                            ),
                          ],
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildFilterChip(BuildContext context, String value, String label) {
    final selected = _filter == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      onSelected: (_) => setState(() => _filter = value),
      selectedColor: context.appAccentLight,
      backgroundColor: context.appSurface,
      side: BorderSide(
        color: selected ? context.appAccent : context.appBorder,
      ),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: selected ? context.appAccent : context.appInkMuted,
      ),
    );
  }
}

String _formatEventDescription(String raw) {
  var out = raw.trim();
  if (out.isEmpty) return out;
  out = out.replaceAllMapped(
    RegExp(r'\b(MUTUAL[_\s]+FUND|RIGHT[_\s]+SHARE|RIGHT|DEBENTURE|IPO|FPO)\b'),
    (m) => issueTypeLabel(m[0]!),
  );
  out = out.replaceAllMapped(
    RegExp(r'\b(mutual_fund|right_share)\b', caseSensitive: false),
    (m) => issueTypeLabel(m[0]!),
  );
  out = out.replaceAllMapped(
    RegExp(r'\s*\((min\s+[^)]+)\)', caseSensitive: false),
    (m) => ' · ${m[1]!.trim()}',
  );
  return out.replaceAll('_', ' ').replaceAll(RegExp(r'\s{2,}'), ' ').trim();
}

class _EventCard extends StatelessWidget {
  final CalendarEvent event;
  const _EventCard({required this.event});

  @override
  Widget build(BuildContext context) {
    final (icon, label, color, bg) = switch (event.type) {
      'ipo_open' => (
        Icons.rocket_launch_outlined,
        'Opens',
        context.appSuccess,
        context.appSuccessLight,
      ),
      'ipo_close' => (
        Icons.schedule_rounded,
        'Closes',
        context.appWarning,
        context.appWarningLight,
      ),
      'holiday' => (
        Icons.event_busy_outlined,
        'Holiday',
        context.appError,
        context.appErrorLight,
      ),
      'book_close' => (
        Icons.menu_book_outlined,
        'Book Close',
        context.appAccent,
        context.appAccentLight,
      ),
      'agm' => (
        Icons.groups_outlined,
        'Annual general meeting',
        context.appAccent,
        context.appAccentLight,
      ),
      'lock_in' => (
        Icons.lock_open_rounded,
        'Lock-in',
        context.appWarning,
        context.appWarningLight,
      ),
      _ => (
        Icons.event_outlined,
        'Event',
        context.appInkMuted,
        context.appSurfaceAlt,
      ),
    };
    final hideChips = event.type == 'ipo_open' ||
        (event.type == 'ipo_close' &&
            event.title.toLowerCase().contains('clos'));
    final description = event.description != null &&
            event.description!.trim().isNotEmpty
        ? _formatEventDescription(event.description!)
        : null;

    return SurfaceCard(
      radius: 14,
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: context.appInk,
                  ),
                ),
                if (description != null && description.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.appInkMuted,
                      height: 1.35,
                    ),
                  ),
                ],
                if (!hideChips) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      TagChip(label: label, color: color, bgColor: bg),
                      if (event.symbol != null && event.symbol!.isNotEmpty)
                        TagChip(
                          label: event.symbol!,
                          color: context.appInkMuted,
                          bgColor: context.appSurfaceAlt,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
