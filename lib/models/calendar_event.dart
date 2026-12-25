class CalendarEvent {
  final String id;
  final String title;
  final DateTime date;
  final String type; // holiday, ipo_open, ipo_close, book_close, agm, lock_in, other
  final String? symbol;
  final String? issueId;
  final String? description;

  const CalendarEvent({
    required this.id,
    required this.title,
    required this.date,
    required this.type,
    this.symbol,
    this.issueId,
    this.description,
  });

  static DateTime _parseDate(dynamic raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(raw.trim().split(' ').first);
      if (parsed != null) return DateTime(parsed.year, parsed.month, parsed.day);
    }
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  factory CalendarEvent.fromJson(Map<String, dynamic> json) => CalendarEvent(
    id: (json['id'] ?? '').toString(),
    title: (json['title'] ?? '').toString(),
    date: _parseDate(json['date']),
    type: (json['type'] ?? 'other').toString(),
    symbol: json['symbol']?.toString(),
    issueId: json['issueId']?.toString(),
    description: json['description']?.toString(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'date': date.toIso8601String(),
    'type': type,
    if (symbol != null) 'symbol': symbol,
    if (issueId != null) 'issueId': issueId,
    if (description != null) 'description': description,
  };
}
