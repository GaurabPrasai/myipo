import 'dart:convert';
import 'dart:typed_data';

import '../models/guest_boid.dart';

/// One readable row of an imported CSV file.
class BoidCsvEntry {
  final String label;
  final String boid;
  const BoidCsvEntry({required this.label, required this.boid});
}

/// A CSV row that was left out, with a reason to show to the user.
class BoidCsvProblem {
  final int line;
  final String reason;
  const BoidCsvProblem({required this.line, required this.reason});
}

class BoidCsvResult {
  final List<BoidCsvEntry> entries;
  final List<BoidCsvProblem> problems;
  const BoidCsvResult({required this.entries, required this.problems});
}

/// Reads and writes family BOID lists as `Name,BOID` CSV files.
abstract final class BoidCsv {
  static const maxFileBytes = 1024 * 1024;
  static const maxEntries = 500;
  static const maxLabelLength = 24;

  static const _labelHeaders = {
    'name', 'label', 'fullname', 'holder', 'holdername', 'accountname', //
    'accountholder', 'member', 'membername',
  };
  static const _boidHeaders = {
    'boid', 'boidnumber', 'boidno', 'demat', 'dematnumber', 'dematno', //
    'demataccount', 'boaccount', '16digitboid',
  };

  static String fileNameFor(DateTime date) =>
      'myipo-boids-${date.toIso8601String().substring(0, 10)}.csv';

  /// Writes UTF-8 with a byte order mark so Excel shows Nepali names properly.
  static Uint8List encode(List<GuestBoid> boids) {
    final out = StringBuffer('\uFEFFName,BOID\r\n');
    for (final item in boids) {
      out.write('${_quote(item.label)},${item.boid}\r\n');
    }
    return utf8.encode(out.toString());
  }

  /// Parses a CSV file. Throws [FormatException] with a readable message when
  /// the file as a whole cannot be used; bad rows are reported as problems.
  static BoidCsvResult decode(Uint8List bytes) {
    // Excel workbooks and UTF-16 text both contain NUL bytes.
    if (bytes.contains(0)) {
      throw const FormatException(
        'This is not a plain CSV file. In Excel or Google Sheets, save it as CSV and try again.',
      );
    }
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);

    final rows = _parseRows(text, _detectDelimiter(text));
    if (rows.isEmpty) throw const FormatException('This CSV file is empty.');

    var labelColumn = -1;
    var boidColumn = -1;
    final header = rows.first.cells.map(_headerKey).toList();
    final hasHeader = !rows.first.cells.any((c) => c.contains(RegExp(r'\d{4}')));
    if (hasHeader) {
      labelColumn = header.indexWhere(_labelHeaders.contains);
      boidColumn = header.indexWhere(_boidHeaders.contains);
    }

    final entries = <BoidCsvEntry>[];
    final problems = <BoidCsvProblem>[];
    final seen = <String>{};
    for (final row in rows.skip(hasHeader ? 1 : 0)) {
      final cells = row.cells;
      final at = boidColumn >= 0
          ? boidColumn
          : cells.indexWhere((c) => _digits(c).length == 16);
      final raw = at >= 0 && at < cells.length ? cells[at] : '';
      final boid = _digits(raw);
      if (boid.length != 16) {
        final shortened = (boidColumn >= 0 ? [raw] : cells).any(_isShortened);
        problems.add(
          BoidCsvProblem(
            line: row.line,
            reason: shortened
                ? 'The spreadsheet shortened this BOID. Format the column as text and enter all 16 digits.'
                : 'No 16-digit BOID found.',
          ),
        );
        continue;
      }
      if (!seen.add(boid)) {
        problems.add(
          BoidCsvProblem(
            line: row.line,
            reason: 'This BOID is already in the file.',
          ),
        );
        continue;
      }
      if (entries.length >= maxEntries) {
        throw const FormatException(
          'This file has more than $maxEntries BOIDs. Split it into smaller files.',
        );
      }
      final label = labelColumn >= 0
          ? (labelColumn < cells.length ? cells[labelColumn] : '')
          : cells.indexed
                .where((c) => c.$1 != at && c.$2.contains(_letter))
                .map((c) => c.$2)
                .firstOrNull ??
                '';
      entries.add(BoidCsvEntry(label: _cleanLabel(label, boid), boid: boid));
    }
    return BoidCsvResult(entries: entries, problems: problems);
  }

  static final _letter = RegExp(r'\p{L}', unicode: true);

  static String _headerKey(String cell) =>
      cell.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

  /// The digits of a cell such as `1301 1200 1234 5678` or `="1301…"`, or an
  /// empty string when it holds anything else.
  static String _digits(String cell) {
    final stripped = cell.replaceAll(
      RegExp('[\\s\\-=\'"\u200B\u200C\u200D\uFEFF]'),
      '',
    );
    return RegExp(r'^\d+$').hasMatch(stripped) ? stripped : '';
  }

  static bool _isShortened(String cell) =>
      RegExp(r'^\d([.,]\d+)?E\+?\d+$', caseSensitive: false).hasMatch(cell);

  static String _cleanLabel(String raw, String boid) {
    var label = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    // Undo the guard added by [_quote].
    if (RegExp(r"^'[=+\-@]").hasMatch(label)) label = label.substring(1);
    if (label.isEmpty) return 'BOID ${boid.substring(12)}';
    return String.fromCharCodes(label.runes.take(maxLabelLength)).trim();
  }

  static String _quote(String value) {
    // A leading apostrophe stops spreadsheets running the name as a formula.
    final safe = RegExp(r'^[=+\-@\t\r]').hasMatch(value) ? "'$value" : value;
    return safe.contains(RegExp('[",;\t\r\n]'))
        ? '"${safe.replaceAll('"', '""')}"'
        : safe;
  }

  static String _detectDelimiter(String text) {
    final firstLine = text.trimLeft().split(RegExp(r'[\r\n]')).first;
    var best = ',';
    for (final candidate in const [';', '\t']) {
      if (candidate.allMatches(firstLine).length >
          best.allMatches(firstLine).length) {
        best = candidate;
      }
    }
    return best;
  }

  /// Splits CSV text into trimmed cells, keeping the line each row starts on.
  static List<({int line, List<String> cells})> _parseRows(
    String text,
    String delimiter,
  ) {
    final rows = <({int line, List<String> cells})>[];
    var cells = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    var line = 1;
    var rowLine = 1;

    void endCell() {
      cells.add(cell.toString().trim());
      cell.clear();
    }

    void endRow() {
      endCell();
      if (cells.any((c) => c.isNotEmpty)) {
        rows.add((line: rowLine, cells: cells));
      }
      cells = [];
    }

    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      final next = i + 1 < text.length ? text[i + 1] : '';
      final newline = char == '\n' || (char == '\r' && next != '\n');
      if (newline) line++;
      if (quoted) {
        if (char == '"' && next == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.toString().trim().isEmpty) {
        cell.clear();
        quoted = true;
      } else if (char == delimiter) {
        endCell();
      } else if (newline) {
        endRow();
        rowLine = line;
      } else {
        cell.write(char);
      }
    }
    endRow();
    return rows;
  }
}
