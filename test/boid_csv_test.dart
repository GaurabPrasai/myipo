import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:myipo/models/guest_boid.dart';
import 'package:myipo/utils/boid_csv.dart';

const _a = '1301000000000001';
const _b = '1301000000000002';

BoidCsvResult _decode(String text) => BoidCsv.decode(utf8.encode(text));

List<(String, String)> _pairs(BoidCsvResult r) => [
  for (final e in r.entries) (e.label, e.boid),
];

void main() {
  test('export then import keeps awkward names intact', () {
    const labels = ['Mom, home', 'The "boss"', 'आमा', '=1+1', '@me', "O'Neil"];
    final boids = [
      for (final (i, label) in labels.indexed)
        GuestBoid(id: '$i', label: label, boid: '130100000000000$i'),
    ];
    final bytes = BoidCsv.encode(boids);
    expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
    expect(utf8.decode(bytes), contains("'=1+1,"));

    final result = BoidCsv.decode(bytes);
    expect(result.problems, isEmpty);
    expect(_pairs(result), [for (final b in boids) (b.label, b.boid)]);
  });

  test('finds columns by header in any order and delimiter', () {
    for (final d in [',', ';', '\t']) {
      expect(
        _pairs(_decode('S.N.${d}Demat No.${d}Full Name\n1$d$_a${d}Ram\n')),
        [('Ram', _a)],
      );
    }
  });

  test('reads files without a header, old line endings and blank lines', () {
    expect(_pairs(_decode('Ram,$_a\r\rSita,$_b')), [('Ram', _a), ('Sita', _b)]);
    expect(_pairs(_decode(_a)), [('BOID 0001', _a)]);
  });

  test('accepts spaced, dashed and text-guarded numbers', () {
    expect(
      _pairs(
        _decode(
          'Name,BOID\nRam,1301 0000 0000 0001\nSita,"=""$_b"""\n'
          "Hari,'1301-0000-0000-0003\n",
        ),
      ),
      [('Ram', _a), ('Sita', _b), ('Hari', '1301000000000003')],
    );
  });

  test('reports bad rows with their line and keeps the good ones', () {
    final result = _decode(
      'Name,BOID\nRam,$_a\nSita,1.301E+15\n\nHari,12345678\nRam again,$_a\n',
    );
    expect(_pairs(result), [('Ram', _a)]);
    expect([for (final p in result.problems) p.line], [3, 5, 6]);
    expect(result.problems[0].reason, contains('shortened'));
    expect(result.problems[1].reason, contains('No 16-digit'));
    expect(result.problems[2].reason, contains('already in the file'));
  });

  test('line numbers stay right after a quoted line break', () {
    final result = _decode('Name,BOID\n"Ram\nBahadur",$_a\nSita,1\n');
    expect(_pairs(result), [('Ram Bahadur', _a)]);
    expect(result.problems.single.line, 4);
  });

  test('shortens long names and rejects unusable files', () {
    expect(_decode('${'x' * 60},$_a').entries.single.label, 'x' * 24);
    expect(() => _decode(''), throwsFormatException);
    expect(() => _decode(' \n\n'), throwsFormatException);
    expect(
      () => BoidCsv.decode(Uint8List.fromList([0x50, 0x4B, 3, 4, 0])),
      throwsFormatException,
    );
    final many = [
      for (var i = 0; i < 501; i++) 'x,1301${'$i'.padLeft(12, '0')}',
    ].join('\n');
    expect(() => _decode(many), throwsFormatException);
  });
}
