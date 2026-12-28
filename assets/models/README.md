# CAPTCHA ONNX OCR Model

This directory bundles a pretrained digit-capable CRNN + CTC ONNX model that
runs fully on-device via `flutter_onnxruntime`.

## Bundled model

- `captcha_ocr.onnx` — ddddocr `common_old.onnx` (13.6 MB, ONNX opset 11,
  dynamic input width `[1, 1, 64, W]`, grayscale normalized to `[0, 1]`).
- `captcha_ocr.json` — model preprocessing/decoding config. The full 8,210-class
  ddddocr charset is included, decoding is restricted to digits `0-9` via
  `allowedChars`, and `expectedLength` is `5` for the CDSC result portal CAPTCHA.
- `LICENSE-ddddocr.txt` — MIT license for the ddddocr model.

Source: <https://github.com/sml2h3/ddddocr> (MIT License).

The CDSC portal presents a 5-digit image CAPTCHA. The app preprocesses each
CAPTCHA (resize height to 64 px preserving aspect ratio, grayscale, normalize
to `0..1`), runs inference locally, decodes with greedy CTC, filters to digits,
and retries with a fresh CAPTCHA if the reading is rejected or has the wrong
length.

## Configuration fields (`captcha_ocr.json`)

- `modelAsset`: path to the bundled `.onnx` model.
- `charset`: model output classes excluding the CTC blank (index 0).
- `allowedChars`: optional whitelist of characters to keep after decoding
  (set to `"0123456789"` for CDSC).
- `expectedLength`: optional required output length; mismatches trigger a
  fresh CAPTCHA retry.
- `hasBlank` / `blankAtZero`: class index layout (`blank = 0` and chars at
  `1..N`, or chars at `0..N-1` and blank at `N`).
- `ctc`: use CTC collapse rules; set `false` for fixed-position classifiers.
- `inputHeight` / `inputWidth` / `channels`: model input dimensions (`1`
  grayscale, `3` RGB).
- `preserveAspectRatio` / `maxWidth`: resize to `inputHeight` keeping aspect
  ratio and produce a dynamic-width tensor capped at `maxWidth`.
- `layout`: `nchw` or `nhwc`.
- `normalization`: `zeroToOne`, `minusOneToOne`, or `zeroTo255`.
- `invert` / `threshold`: optional image adjustments for dark/light captchas.
- `inputName` / `outputName`: optional explicit ONNX tensor names.

To swap models, replace `captcha_ocr.onnx` and update `captcha_ocr.json`
(character set, input shape, preprocessing). Keep model assets within the app's
APK size budget and confirm the model license permits redistribution.
