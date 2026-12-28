import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/calendar_event.dart';
import '../models/ipo.dart';
import 'storage_service.dart';

class FeedIssuesResult {
  final List<Ipo> open;
  final List<Ipo> upcoming;
  final List<Ipo> results;
  final DateTime? updatedAt;
  final bool fromCache;

  const FeedIssuesResult({
    required this.open,
    required this.upcoming,
    required this.results,
    this.updatedAt,
    this.fromCache = false,
  });
}

class FeedCalendarResult {
  final List<CalendarEvent> events;
  final DateTime? updatedAt;
  final bool fromCache;

  const FeedCalendarResult({
    required this.events,
    this.updatedAt,
    this.fromCache = false,
  });
}

/// Client for `myipo`'s zero-credential Cloudflare Worker feed (`/v1/issues`,
/// `/v1/calendar`) with graceful offline cache fallback.
class FeedService {
  /// Configure at build time with `--dart-define=MYIPO_API_BASE_URL=https://...`
  static const String defaultBaseUrl = String.fromEnvironment(
    'MYIPO_API_BASE_URL',
    defaultValue: 'https://myipo-api.gauravprasaigp.workers.dev',
  );

  static FeedService? _instance;
  static FeedService get instance => _instance ??= FeedService();

  final String baseUrl;
  final http.Client _client;
  final Duration timeout;
  final DateTime Function() _now;

  FeedService({
    this.baseUrl = defaultBaseUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    DateTime Function()? now,
  })  : _client = client ?? http.Client(),
        _now = now ?? DateTime.now;

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  Uri _uri(String path) {
    final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$trimmed$path');
  }

  /// Merges live MeroShare `applicableIssue/` data with normalized Worker feed
  /// open issues. MeroShare entries stay authoritative for Apply IDs.
  static List<Ipo> mergeOpenIpos({
    required List<Ipo> meroshareOpen,
    required List<Ipo> feedOpen,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final filteredMero = Ipo.filterOpenAt(meroshareOpen, ref);
    if (filteredMero.isEmpty) {
      return Ipo.filterOpenAt(feedOpen, ref);
    }
    final bySymbol = <String, Ipo>{};
    final byName = <String, Ipo>{};
    for (final issue in filteredMero) {
      if (issue.symbol.trim().isNotEmpty) {
        bySymbol[issue.symbol.trim().toUpperCase()] = issue;
      }
      byName[issue.companyName.trim().toLowerCase()] = issue;
    }

    final merged = List<Ipo>.of(filteredMero);
    for (final item in Ipo.filterOpenAt(feedOpen, ref)) {
      final sym = item.symbol.trim().toUpperCase();
      final name = item.companyName.trim().toLowerCase();
      final match = (sym.isNotEmpty ? bySymbol[sym] : null) ?? byName[name];
      if (match != null) {
        final idx = merged.indexWhere((e) => e.id == match.id);
        if (idx >= 0) {
          merged[idx] = merged[idx].copyWith(
            issueManager: merged[idx].issueManager ?? item.issueManager,
            subscriptionRatio:
                merged[idx].subscriptionRatio ?? item.subscriptionRatio,
          );
        }
      } else {
        merged.add(item);
      }
    }
    return Ipo.filterOpenAt(merged, ref);
  }

  Future<FeedIssuesResult> fetchIssues({StorageService? storage}) async {
    if (!isConfigured) {
      return _cachedIssues(storage);
    }
    try {
      final response = await _client
          .get(_uri('/v1/issues'), headers: const {'Accept': 'application/json'})
          .timeout(timeout);
      if (response.statusCode != 200) {
        return _cachedIssues(storage);
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return _cachedIssues(storage);
      final rawList = decoded['issues'];
      if (rawList is! List) return _cachedIssues(storage);

      final parsed = rawList
          .whereType<Map>()
          .map((m) => Ipo.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      final now = _now();
      final open = Ipo.filterOpenAt(parsed, now);
      final upcoming = Ipo.filterUpcomingAt(parsed, now);
      final results = Ipo.filterRecentResultsAt(parsed, now);
      final updatedAt = DateTime.tryParse(decoded['updatedAt']?.toString() ?? '');

      if (storage != null) {
        unawaited(storage.cacheUpcomingIpos(upcoming));
        unawaited(storage.cacheResultIpos(results));
        if (open.isNotEmpty && (storage.getCachedOpenIpos()?.isEmpty ?? true)) {
          unawaited(storage.cacheOpenIpos(open));
        }
      }

      return FeedIssuesResult(
        open: open,
        upcoming: upcoming,
        results: results,
        updatedAt: updatedAt,
      );
    } catch (_) {
      return _cachedIssues(storage);
    }
  }

  FeedIssuesResult _cachedIssues(StorageService? storage) {
    final now = _now();
    return FeedIssuesResult(
      open: Ipo.filterOpenAt(storage?.getCachedOpenIpos() ?? const [], now),
      upcoming: Ipo.filterUpcomingAt(
        storage?.getCachedUpcomingIpos() ?? const [],
        now,
      ),
      results: Ipo.filterRecentResultsAt(
        storage?.getCachedResultIpos() ?? const [],
        now,
      ),
      fromCache: true,
    );
  }

  Future<FeedCalendarResult> fetchCalendar({StorageService? storage}) async {
    if (!isConfigured) {
      return FeedCalendarResult(
        events: storage?.getCachedCalendarEvents() ?? const [],
        fromCache: true,
      );
    }
    try {
      final response = await _client
          .get(
            _uri('/v1/calendar'),
            headers: const {'Accept': 'application/json'},
          )
          .timeout(timeout);
      if (response.statusCode != 200) {
        return FeedCalendarResult(
          events: storage?.getCachedCalendarEvents() ?? const [],
          fromCache: true,
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        return FeedCalendarResult(
          events: storage?.getCachedCalendarEvents() ?? const [],
          fromCache: true,
        );
      }
      final rawEvents = decoded['events'];
      if (rawEvents is! List) {
        return FeedCalendarResult(
          events: storage?.getCachedCalendarEvents() ?? const [],
          fromCache: true,
        );
      }
      final events = rawEvents
          .whereType<Map>()
          .map((m) => CalendarEvent.fromJson(Map<String, dynamic>.from(m)))
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));
      final updatedAt = DateTime.tryParse(decoded['updatedAt']?.toString() ?? '');
      if (storage != null) {
        unawaited(storage.cacheCalendarEvents(events));
      }
      return FeedCalendarResult(events: events, updatedAt: updatedAt);
    } catch (_) {
      return FeedCalendarResult(
        events: storage?.getCachedCalendarEvents() ?? const [],
        fromCache: true,
      );
    }
  }
}
