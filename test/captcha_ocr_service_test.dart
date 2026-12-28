import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:myipo/services/captcha_ocr_service.dart';

class _FakeBackend implements CaptchaOcrBackend {
  _FakeBackend(this.output);
  CaptchaOutputTensor output;
  CaptchaOcrConfig? loadedConfig;
  List<int>? lastShape;
  bool disposed = false;

  @override
  Future<void> load(CaptchaOcrConfig config) async {
    loadedConfig = config;
  }

  @override
  Future<CaptchaOutputTensor> run(Float32List input, List<int> shape) async {
    lastShape = shape;
    return output;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

List<double> _logits(List<List<double>> steps) => [
  for (final row in steps) ...row,
];

Uint8List _png(int width, int height, int r, int g, int b) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  group('CaptchaOcrConfig', () {
    test('round-trips JSON and maps classes correctly', () {
      const config = CaptchaOcrConfig(
        charset: 'AB',
        blankAtZero: true,
        hasBlank: true,
      );
      final json = CaptchaOcrConfig.fromJson(config.toJson());
      expect(json.charset, 'AB');
      expect(json.classCount, 3);
      expect(json.blankIndex, 0);
      expect(json.classToChar(0), isNull);
      expect(json.classToChar(1), 'A');
      expect(json.classToChar(2), 'B');

      const trailingBlank = CaptchaOcrConfig(
        charset: 'AB',
        blankAtZero: false,
        hasBlank: true,
      );
      expect(trailingBlank.classCount, 3);
      expect(trailingBlank.blankIndex, 2);
      expect(trailingBlank.classToChar(0), 'A');
      expect(trailingBlank.classToChar(1), 'B');
      expect(trailingBlank.classToChar(2), isNull);

      const noBlank = CaptchaOcrConfig(charset: 'AB', hasBlank: false);
      expect(noBlank.classCount, 2);
      expect(noBlank.blankIndex, isNull);
      expect(noBlank.classToChar(1), 'B');
    });
  });

  group('preprocessCaptchaImage', () {
    test('resizes grayscale NCHW tensor and normalizes to 0..1', () {
      final bytes = _png(1, 1, 255, 0, 0);
      const config = CaptchaOcrConfig(
        inputHeight: 2,
        inputWidth: 2,
        channels: 1,
        layout: CaptchaInputLayout.nchw,
        normalization: CaptchaNormalization.zeroToOne,
      );
      final tensor = preprocessCaptchaImage(bytes, config);
      expect(tensor.shape, [1, 1, 2, 2]);
      expect(tensor.values.length, 4);
      final expected = (0.299 * 255) / 255;
      for (final value in tensor.values) {
        expect(value, closeTo(expected, 0.001));
      }
    });

    test('supports RGB NCHW, inversion, threshold and minus-one-one', () {
      final bytes = _png(1, 1, 250, 20, 10);
      const config = CaptchaOcrConfig(
        inputHeight: 1,
        inputWidth: 1,
        channels: 3,
        layout: CaptchaInputLayout.nchw,
        normalization: CaptchaNormalization.minusOneToOne,
        invert: true,
        threshold: 128,
      );
      final tensor = preprocessCaptchaImage(bytes, config);
      expect(tensor.shape, [1, 3, 1, 1]);
      // 250 inverted -> 5 -> below 128 -> 0 -> -1.0
      expect(tensor.values[0], -1.0);
      // 20 inverted -> 235 -> above 128 -> 255 -> +1.0
      expect(tensor.values[1], 1.0);
      expect(tensor.values[2], 1.0);
    });

    test('supports NHWC layout', () {
      final bytes = _png(1, 1, 255, 0, 0);
      const config = CaptchaOcrConfig(
        inputHeight: 1,
        inputWidth: 1,
        channels: 3,
        layout: CaptchaInputLayout.nhwc,
      );
      final tensor = preprocessCaptchaImage(bytes, config);
      expect(tensor.shape, [1, 1, 1, 3]);
      expect(tensor.values[0], 1.0);
      expect(tensor.values[1], 0.0);
      expect(tensor.values[2], 0.0);
    });

    test('throws on invalid image bytes', () {
      expect(
        () => preprocessCaptchaImage(
          Uint8List.fromList([1, 2, 3]),
          const CaptchaOcrConfig(),
        ),
        throwsA(isA<CaptchaOcrException>()),
      );
    });

    test('supports dynamic width with preserveAspectRatio', () {
      final bytes = _png(4, 2, 255, 0, 0);
      const config = CaptchaOcrConfig(
        inputHeight: 32,
        inputWidth: 128,
        preserveAspectRatio: true,
        maxWidth: 640,
        channels: 1,
      );
      final tensor = preprocessCaptchaImage(bytes, config);
      // 4:2 aspect ratio scaled to height 32 => width 64.
      expect(tensor.shape, [1, 1, 32, 64]);
      expect(tensor.values.length, 32 * 64);
    });
  });

  group('decodeCaptchaOutput', () {
    const config = CaptchaOcrConfig(
      charset: 'AB',
      blankAtZero: true,
      hasBlank: true,
      ctc: true,
    );

    test('CTC collapses repeats and removes blanks', () {
      final logits = _logits([
        [10, 0, 0], // blank
        [0, 10, 0], // A
        [0, 10, 0], // A repeat
        [0, 0, 10], // B
        [10, 0, 0], // blank
      ]);
      final result = decodeCaptchaOutput(
        CaptchaOutputTensor(logits, [1, 5, 3]),
        config,
      );
      expect(result.text, 'AB');
      expect(result.confidence, greaterThan(0.9));
    });

    test('CTC keeps repeated chars separated by blank', () {
      final logits = _logits([
        [0, 10, 0], // A
        [10, 0, 0], // blank
        [0, 10, 0], // A
        [10, 0, 0], // blank
      ]);
      final result = decodeCaptchaOutput(
        CaptchaOutputTensor(logits, [4, 3]),
        config,
      );
      expect(result.text, 'AA');
    });

    test('supports per-step argmax when ctc is false', () {
      const fixed = CaptchaOcrConfig(
        charset: 'AB',
        blankAtZero: true,
        ctc: false,
      );
      final logits = _logits([
        [0, 10, 0], // A
        [0, 0, 10], // B
        [10, 0, 0], // blank
      ]);
      final result = decodeCaptchaOutput(
        CaptchaOutputTensor(logits, [1, 3, 3]),
        fixed,
      );
      expect(result.text, 'AB');
    });

    test('filters classes using allowedChars', () {
      const digitsOnly = CaptchaOcrConfig(
        charset: '0123456789',
        allowedChars: '0123456789',
      );
      // classes: blank=0, '0'=1, '1'=2, ..., '9'=10
      final logits = _logits([
        [0, 0, 10, 0, 0, 0, 0, 0, 0, 0, 0], // '1'
        [10, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], // blank
        [0, 0, 0, 10, 0, 0, 0, 0, 0, 0, 0], // '2'
      ]);
      final result = decodeCaptchaOutput(
        CaptchaOutputTensor(logits, [1, 3, 11]),
        digitsOnly,
      );
      expect(result.text, '12');
    });
  });

  group('OnnxCaptchaOcrService', () {
    test('loads fake backend lazily, runs inference, and disposes', () async {
      const config = CaptchaOcrConfig(
        inputHeight: 1,
        inputWidth: 1,
        channels: 1,
        charset: 'AB',
      );
      final backend = _FakeBackend(
        CaptchaOutputTensor(
          _logits([
            [0, 10, 0],
            [0, 0, 10],
          ]),
          [1, 2, 3],
        ),
      );
      final ocr = OnnxCaptchaOcrService(
        config: config,
        backendFactory: () => backend,
        loadConfigFromAsset: false,
      );
      expect(backend.loadedConfig, isNull);

      final result = await ocr.recognize(_png(1, 1, 0, 0, 0));
      expect(result.text, 'AB');
      expect(backend.loadedConfig, config);
      expect(backend.lastShape, [1, 1, 1, 1]);

      await ocr.dispose();
      expect(backend.disposed, isTrue);
    });

    test('throws when reading length differs from expectedLength', () async {
      const config = CaptchaOcrConfig(
        inputHeight: 1,
        inputWidth: 1,
        channels: 1,
        charset: 'AB',
        expectedLength: 2,
      );
      final backend = _FakeBackend(
        CaptchaOutputTensor(
          _logits([
            [0, 10, 0], // A only
          ]),
          [1, 1, 3],
        ),
      );
      final ocr = OnnxCaptchaOcrService(
        config: config,
        backendFactory: () => backend,
        loadConfigFromAsset: false,
      );
      expect(
        () => ocr.recognize(_png(1, 1, 0, 0, 0)),
        throwsA(isA<CaptchaOcrException>()),
      );
      await ocr.dispose();
    });

    test('bundled config asset matches ddddocr model charset', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final config = await CaptchaOcrConfig.loadFromAsset();
      expect(config.charset.length, 8209);
      expect(config.classCount, 8210);
      expect(config.allowedChars, '0123456789');
      expect(config.expectedLength, 5);
      expect(config.preserveAspectRatio, isTrue);
      expect(config.inputHeight, 64);
      expect(config.blankAtZero, isTrue);
      expect(config.classToChar(78), '2');
      expect(config.classToChar(6749), '0');
    });
  });
}
