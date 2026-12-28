import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;

/// Raised when a CAPTCHA image cannot be decoded or recognized.
class CaptchaOcrException implements Exception {
  final String message;
  const CaptchaOcrException(this.message);

  @override
  String toString() => message;
}

/// How pixel values are scaled before being fed into the ONNX model.
enum CaptchaNormalization {
  /// `pixel / 255.0` mapped to `[0, 1]`.
  zeroToOne,

  /// `pixel / 127.5 - 1.0` mapped to `[-1, 1]`.
  minusOneToOne,

  /// Raw `0..255` values.
  zeroTo255,
}

/// Tensor memory layout expected by the ONNX model.
enum CaptchaInputLayout { nchw, nhwc }

/// Configuration for the ONNX CAPTCHA OCR model.
///
/// The matching model file must be supplied at [modelAsset]. A sidecar JSON
/// file can override these defaults without changing Dart code.
class CaptchaOcrConfig {
  final String modelAsset;
  final String configAsset;

  /// Character set recognized by the model, **excluding** the CTC blank class.
  final String charset;

  /// When true, class index 0 is the CTC blank and `charset[i]` is class `i+1`.
  /// When false, `charset[i]` is class `i` and the blank (if any) is the last
  /// class (`charset.length`).
  final bool blankAtZero;

  /// Whether the model output includes a CTC blank class.
  final bool hasBlank;

  /// Whether output timesteps should be decoded with CTC collapse rules.
  final bool ctc;

  final int inputHeight;
  final int inputWidth;

  /// When true, the image is resized to [inputHeight] while preserving its
  /// aspect ratio, producing a dynamic-width tensor (useful for CRNN models
  /// with symbolic width dimensions such as ddddocr).
  final bool preserveAspectRatio;

  /// Maximum computed width when [preserveAspectRatio] is true.
  final int maxWidth;

  /// Optional whitelist of characters to keep in the decoded result (e.g.
  /// `"0123456789"` for digit-only CAPTCHAs). Other classes are ignored.
  final String? allowedChars;

  /// Optional required length of the decoded text. When set, a reading with a
  /// different length is treated as an OCR failure and retried.
  final int? expectedLength;

  /// Number of input channels (1 grayscale, 3 RGB).
  final int channels;

  final CaptchaInputLayout layout;
  final CaptchaNormalization normalization;

  /// Invert the grayscale/RGB values before normalization.
  final bool invert;

  /// Optional binarization threshold in `0..255` (applied after [invert]).
  final int? threshold;

  /// Optional explicit tensor names. When omitted the first model input/output
  /// is used.
  final String? inputName;
  final String? outputName;

  const CaptchaOcrConfig({
    this.modelAsset = 'assets/models/captcha_ocr.onnx',
    this.configAsset = 'assets/models/captcha_ocr.json',
    this.charset = '0123456789abcdefghijklmnopqrstuvwxyz',
    this.blankAtZero = true,
    this.hasBlank = true,
    this.ctc = true,
    this.inputHeight = 32,
    this.inputWidth = 128,
    this.preserveAspectRatio = false,
    this.maxWidth = 640,
    this.allowedChars,
    this.expectedLength,
    this.channels = 1,
    this.layout = CaptchaInputLayout.nchw,
    this.normalization = CaptchaNormalization.zeroToOne,
    this.invert = false,
    this.threshold,
    this.inputName,
    this.outputName,
  });

  int get classCount => charset.length + (hasBlank ? 1 : 0);

  int? get blankIndex => hasBlank ? (blankAtZero ? 0 : charset.length) : null;

  String? classToChar(int classIndex) {
    if (classIndex < 0) return null;
    if (hasBlank && classIndex == blankIndex) return null;
    final charIndex = blankAtZero && hasBlank ? classIndex - 1 : classIndex;
    if (charIndex < 0 || charIndex >= charset.length) return null;
    return charset[charIndex];
  }

  factory CaptchaOcrConfig.fromJson(Map<String, dynamic> json) {
    T? pick<T>(String key, T? fallback) {
      final value = json[key];
      return value is T ? value : fallback;
    }

    int parseInt(String key, int fallback) {
      final value = json[key];
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value) ?? fallback;
      return fallback;
    }

    bool parseBool(String key, bool fallback) {
      final value = json[key];
      if (value is bool) return value;
      if (value is String) {
        final lower = value.trim().toLowerCase();
        if (lower == 'true' || lower == '1') return true;
        if (lower == 'false' || lower == '0') return false;
      }
      return fallback;
    }

    CaptchaNormalization parseNormalization(String? raw) {
      switch (raw?.trim().toLowerCase()) {
        case 'minusionetoone':
        case 'minus_one_to_one':
        case '-1to1':
          return CaptchaNormalization.minusOneToOne;
        case 'zeroto255':
        case 'zero_to_255':
        case 'raw':
          return CaptchaNormalization.zeroTo255;
        default:
          return CaptchaNormalization.zeroToOne;
      }
    }

    CaptchaInputLayout parseLayout(String? raw) =>
        raw?.trim().toLowerCase() == 'nhwc'
        ? CaptchaInputLayout.nhwc
        : CaptchaInputLayout.nchw;

    const defaults = CaptchaOcrConfig();
    final thresholdValue = json['threshold'];
    int? threshold;
    if (thresholdValue is num) {
      threshold = thresholdValue.round().clamp(0, 255);
    } else if (thresholdValue is String) {
      final parsed = int.tryParse(thresholdValue.trim());
      if (parsed != null) threshold = parsed.clamp(0, 255);
    }

    final charset = pick<String>('charset', defaults.charset) ?? defaults.charset;
    if (charset.isEmpty) {
      throw const CaptchaOcrException(
        'CAPTCHA OCR config has an empty charset.',
      );
    }

    return CaptchaOcrConfig(
      modelAsset:
          pick<String>('modelAsset', defaults.modelAsset) ?? defaults.modelAsset,
      configAsset:
          pick<String>('configAsset', defaults.configAsset) ??
          defaults.configAsset,
      charset: charset,
      blankAtZero: parseBool('blankAtZero', defaults.blankAtZero),
      hasBlank: parseBool('hasBlank', defaults.hasBlank),
      ctc: parseBool('ctc', defaults.ctc),
      inputHeight: parseInt('inputHeight', defaults.inputHeight),
      inputWidth: parseInt('inputWidth', defaults.inputWidth),
      preserveAspectRatio: parseBool(
        'preserveAspectRatio',
        defaults.preserveAspectRatio,
      ),
      maxWidth: parseInt('maxWidth', defaults.maxWidth),
      allowedChars: pick<String>('allowedChars', null),
      expectedLength: json['expectedLength'] == null
          ? null
          : parseInt('expectedLength', 0),
      channels: parseInt('channels', defaults.channels),
      layout: parseLayout(pick<String>('layout', null)),
      normalization: parseNormalization(pick<String>('normalization', null)),
      invert: parseBool('invert', defaults.invert),
      threshold: threshold,
      inputName: pick<String>('inputName', null),
      outputName: pick<String>('outputName', null),
    );
  }

  Map<String, dynamic> toJson() => {
    'modelAsset': modelAsset,
    'configAsset': configAsset,
    'charset': charset,
    'blankAtZero': blankAtZero,
    'hasBlank': hasBlank,
    'ctc': ctc,
    'inputHeight': inputHeight,
    'inputWidth': inputWidth,
    'preserveAspectRatio': preserveAspectRatio,
    'maxWidth': maxWidth,
    'allowedChars': allowedChars,
    'expectedLength': expectedLength,
    'channels': channels,
    'layout': layout.name,
    'normalization': switch (normalization) {
      CaptchaNormalization.zeroToOne => 'zeroToOne',
      CaptchaNormalization.minusOneToOne => 'minusOneToOne',
      CaptchaNormalization.zeroTo255 => 'zeroTo255',
    },
    'invert': invert,
    'threshold': threshold,
    'inputName': inputName,
    'outputName': outputName,
  };

  /// Loads a sidecar JSON config from [configAsset] if present, otherwise
  /// falls back to [defaults].
  static Future<CaptchaOcrConfig> loadFromAsset({
    String configAsset = 'assets/models/captcha_ocr.json',
    AssetBundle? bundle,
    CaptchaOcrConfig? fallback,
  }) async {
    try {
      final raw = await (bundle ?? rootBundle).loadString(configAsset);
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return CaptchaOcrConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {
      // A missing/invalid sidecar is non-fatal; use built-in defaults.
    }
    return fallback ?? const CaptchaOcrConfig();
  }
}

/// Preprocessed NCHW/NHWC image tensor ready for inference.
class CaptchaInputTensor {
  final Float32List values;
  final List<int> shape;

  const CaptchaInputTensor(this.values, this.shape);
}

/// Inference output tensor with its original shape.
class CaptchaOutputTensor {
  final List<double> values;
  final List<int> shape;

  const CaptchaOutputTensor(this.values, this.shape);
}

/// OCR result: decoded text plus an average token confidence (`0..1`).
class CaptchaOcrResult {
  final String text;
  final double confidence;

  const CaptchaOcrResult({required this.text, this.confidence = 0});

  @override
  String toString() =>
      'CaptchaOcrResult(text: $text, confidence: ${confidence.toStringAsFixed(3)})';
}

/// Pluggable inference backend so unit tests can run without native ONNX
/// Runtime and production uses `flutter_onnxruntime`.
abstract class CaptchaOcrBackend {
  Future<void> load(CaptchaOcrConfig config);
  Future<CaptchaOutputTensor> run(Float32List input, List<int> shape);
  Future<void> dispose();
}

/// ONNX Runtime implementation backed by `flutter_onnxruntime`.
class OnnxRuntimeCaptchaBackend implements CaptchaOcrBackend {
  OnnxRuntimeCaptchaBackend({OnnxRuntime? runtime})
    : _runtime = runtime ?? OnnxRuntime();

  final OnnxRuntime _runtime;
  OrtSession? _session;
  String? _inputName;
  String? _outputName;

  @override
  Future<void> load(CaptchaOcrConfig config) async {
    try {
      final session = await _runtime.createSessionFromAsset(
        config.modelAsset,
        options: OrtSessionOptions(
          intraOpNumThreads: 2,
          interOpNumThreads: 1,
          providers: const [OrtProvider.CPU],
          useArena: true,
        ),
      );
      _session = session;
      _inputName = config.inputName ?? session.inputNames.first;
      _outputName = config.outputName ?? session.outputNames.first;
    } on CaptchaOcrException {
      rethrow;
    } catch (e) {
      throw CaptchaOcrException(
        'Could not load ONNX CAPTCHA model at ${config.modelAsset}. '
        'Add a valid model file and retry. ($e)',
      );
    }
  }

  @override
  Future<CaptchaOutputTensor> run(Float32List input, List<int> shape) async {
    final session = _session;
    if (session == null) {
      throw const CaptchaOcrException('ONNX CAPTCHA model is not loaded.');
    }
    final inputName = _inputName ?? session.inputNames.first;
    final outputName = _outputName ?? session.outputNames.first;
    OrtValue? inputValue;
    Map<String, OrtValue>? outputs;
    try {
      inputValue = await OrtValue.fromList(input, shape);
      outputs = await session.run({inputName: inputValue});
      final output = outputs[outputName] ?? outputs.values.first;
      final flat = await output.asFlattenedList();
      final values = <double>[
        for (final value in flat)
          if (value is num) value.toDouble() else 0.0,
      ];
      return CaptchaOutputTensor(values, List<int>.from(output.shape));
    } on CaptchaOcrException {
      rethrow;
    } catch (e) {
      throw CaptchaOcrException('ONNX CAPTCHA inference failed: $e');
    } finally {
      if (inputValue != null) {
        await inputValue.dispose();
      }
      if (outputs != null) {
        for (final output in outputs.values) {
          await output.dispose();
        }
      }
    }
  }

  @override
  Future<void> dispose() async {
    final session = _session;
    _session = null;
    if (session != null) {
      await session.close();
    }
  }
}

/// Decodes CAPTCHA image bytes and resizes/normalizes them into a tensor.
CaptchaInputTensor preprocessCaptchaImage(
  Uint8List imageBytes,
  CaptchaOcrConfig config,
) {
  if (imageBytes.isEmpty) {
    throw const CaptchaOcrException('CAPTCHA image is empty.');
  }
  img.Image? decoded;
  try {
    decoded = img.decodeImage(imageBytes);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) {
    throw const CaptchaOcrException(
      'Could not decode the CAPTCHA image returned by CDSC.',
    );
  }
  if (config.inputHeight <= 0 ||
      (!config.preserveAspectRatio && config.inputWidth <= 0) ||
      (config.channels != 1 && config.channels != 3)) {
    throw const CaptchaOcrException('Invalid CAPTCHA model input dimensions.');
  }

  final int width;
  if (config.preserveAspectRatio) {
    var computed = (decoded.width * config.inputHeight / decoded.height)
        .round();
    if (computed < 1) computed = 1;
    final maxWidth = config.maxWidth > 0 ? config.maxWidth : computed;
    width = computed > maxWidth ? maxWidth : computed;
  } else {
    width = config.inputWidth;
  }
  final height = config.inputHeight;

  final resized = img.copyResize(
    decoded,
    width: width,
    height: height,
    interpolation: img.Interpolation.cubic,
  );

  final channels = config.channels;
  final pixelCount = width * height;
  final values = Float32List(pixelCount * channels);

  double normalize(double value) {
    switch (config.normalization) {
      case CaptchaNormalization.zeroToOne:
        return value / 255.0;
      case CaptchaNormalization.minusOneToOne:
        return value / 127.5 - 1.0;
      case CaptchaNormalization.zeroTo255:
        return value;
    }
  }

  double maybeInvert(double value) =>
      config.invert ? 255.0 - value : value;

  double maybeThreshold(double value) {
    final threshold = config.threshold;
    if (threshold == null) return value;
    return value >= threshold ? 255.0 : 0.0;
  }

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final pixel = resized.getPixel(x, y);
      var r = pixel.r.toDouble();
      var g = pixel.g.toDouble();
      var b = pixel.b.toDouble();
      if (config.channels == 1) {
        var gray = 0.299 * r + 0.587 * g + 0.114 * b;
        gray = maybeThreshold(maybeInvert(gray));
        final value = normalize(gray);
        if (config.layout == CaptchaInputLayout.nchw) {
          values[y * width + x] = value;
        } else {
          values[(y * width + x) * channels] = value;
        }
      } else {
        r = maybeThreshold(maybeInvert(r));
        g = maybeThreshold(maybeInvert(g));
        b = maybeThreshold(maybeInvert(b));
        final channelValues = [normalize(r), normalize(g), normalize(b)];
        final pixelIndex = y * width + x;
        if (config.layout == CaptchaInputLayout.nchw) {
          for (var c = 0; c < channels; c++) {
            values[c * pixelCount + pixelIndex] = channelValues[c];
          }
        } else {
          for (var c = 0; c < channels; c++) {
            values[pixelIndex * channels + c] = channelValues[c];
          }
        }
      }
    }
  }

  final shape = config.layout == CaptchaInputLayout.nchw
      ? <int>[1, channels, height, width]
      : <int>[1, height, width, channels];
  return CaptchaInputTensor(values, shape);
}

/// Decodes raw model logits into captcha text using greedy CTC or per-step
/// argmax decoding.
CaptchaOcrResult decodeCaptchaOutput(
  CaptchaOutputTensor output,
  CaptchaOcrConfig config,
) {
  final values = output.values;
  if (values.isEmpty) {
    return const CaptchaOcrResult(text: '', confidence: 0);
  }

  final expectedClasses = config.classCount;
  var classes = expectedClasses;
  if (output.shape.isNotEmpty) {
    final lastDim = output.shape.last;
    if (lastDim > 0) {
      if (lastDim == expectedClasses) {
        classes = lastDim;
      } else if (values.length % lastDim == 0 && lastDim > 1) {
        classes = lastDim;
      }
    }
  }
  if (classes <= 0 || values.length % classes != 0) {
    throw CaptchaOcrException(
      'Unexpected ONNX output shape ${output.shape} for ${config.classCount} classes.',
    );
  }
  final timesteps = values.length ~/ classes;
  final blank = config.blankIndex;

  String result = '';
  var confidenceSum = 0.0;
  var kept = 0;
  var previous = -1;

  for (var t = 0; t < timesteps; t++) {
    final offset = t * classes;
    var bestIndex = -1;
    var bestValue = double.negativeInfinity;
    for (var c = 0; c < classes; c++) {
      final value = values[offset + c];
      if (value > bestValue) {
        bestValue = value;
        bestIndex = c;
      }
    }
    if (bestIndex < 0) continue;

    // Stable softmax probability for the winning class.
    var expSum = 0.0;
    for (var c = 0; c < classes; c++) {
      expSum += math.exp(values[offset + c] - bestValue);
    }
    final probability = expSum > 0 ? 1.0 / expSum : 0.0;

    if (config.ctc) {
      final isRepeat = bestIndex == previous;
      previous = bestIndex;
      if (bestIndex == blank || isRepeat) continue;
    } else if (bestIndex == blank) {
      continue;
    }

    final char = config.classToChar(bestIndex);
    if (char == null) continue;
    final allowed = config.allowedChars;
    if (allowed != null && !allowed.contains(char)) continue;
    result += char;
    confidenceSum += probability;
    kept++;
  }

  final confidence = kept > 0 ? confidenceSum / kept : 0.0;
  return CaptchaOcrResult(text: result.trim(), confidence: confidence);
}

/// OCR engine interface.
abstract class CaptchaOcrEngine {
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes);
  Future<void> dispose();
}

/// ONNX-backed CAPTCHA OCR engine.
///
/// Loading the model and sidecar config happens lazily on first [recognize],
/// so creating the engine does not touch platform channels in widget tests.
class OnnxCaptchaOcrService implements CaptchaOcrEngine {
  OnnxCaptchaOcrService({
    CaptchaOcrConfig? config,
    CaptchaOcrBackend Function()? backendFactory,
    AssetBundle? assetBundle,
    bool loadConfigFromAsset = true,
  }) : _explicitConfig = config,
       _backendFactory = backendFactory ?? OnnxRuntimeCaptchaBackend.new,
       _assetBundle = assetBundle,
       _loadConfigFromAsset = loadConfigFromAsset;

  final CaptchaOcrConfig? _explicitConfig;
  final CaptchaOcrBackend Function() _backendFactory;
  final AssetBundle? _assetBundle;
  final bool _loadConfigFromAsset;

  CaptchaOcrConfig? _config;
  CaptchaOcrBackend? _backend;
  Future<void>? _initFuture;
  bool _disposed = false;

  Future<void> _ensureReady() async {
    if (_disposed) {
      throw const CaptchaOcrException('CAPTCHA OCR engine was disposed.');
    }
    if (_backend != null) return;
    final pending = _initFuture;
    if (pending != null) return pending;

    final future = () async {
      var config = _explicitConfig;
      if (config == null) {
        config = _loadConfigFromAsset
            ? await CaptchaOcrConfig.loadFromAsset(bundle: _assetBundle)
            : const CaptchaOcrConfig();
      }
      final backend = _backendFactory();
      await backend.load(config);
      if (_disposed) {
        await backend.dispose();
        throw const CaptchaOcrException('CAPTCHA OCR engine was disposed.');
      }
      _config = config;
      _backend = backend;
    }();
    _initFuture = future;
    try {
      await future;
    } finally {
      if (_backend == null) _initFuture = null;
    }
  }

  @override
  Future<CaptchaOcrResult> recognize(Uint8List imageBytes) async {
    await _ensureReady();
    final config = _config!;
    final backend = _backend!;
    final input = preprocessCaptchaImage(imageBytes, config);
    final output = await backend.run(input.values, input.shape);
    final result = decodeCaptchaOutput(output, config);
    if (result.text.isEmpty) {
      throw const CaptchaOcrException(
        'ONNX OCR returned an empty CAPTCHA reading.',
      );
    }
    final expected = config.expectedLength;
    if (expected != null && expected > 0 && result.text.length != expected) {
      throw CaptchaOcrException(
        'ONNX OCR read ${result.text.length} characters, expected $expected.',
      );
    }
    return result;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final pending = _initFuture;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        // Ignore failed initialization while disposing.
      }
    }
    final backend = _backend;
    _backend = null;
    if (backend != null) {
      await backend.dispose();
    }
  }
}
