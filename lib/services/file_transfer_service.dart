import 'package:flutter/services.dart';

/// A file problem with a message that is safe to show to the user.
class FileTransferException implements Exception {
  final String message;
  const FileTransferException(this.message);

  @override
  String toString() => message;
}

/// Saves and opens files through Android's own file picker, so the app needs
/// no storage permission and only sees the file the user picks.
class FileTransferService {
  static const _channel = MethodChannel('com.gp.myipo/files');

  const FileTransferService();

  /// Returns false when the user cancels.
  Future<bool> save({
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('save', {
            'name': name,
            'mimeType': mimeType,
            'bytes': bytes,
          }) ??
          false;
    } on PlatformException {
      throw const FileTransferException(
        'Could not save the file. Try another folder.',
      );
    } on MissingPluginException {
      throw const FileTransferException(
        'Saving files is not supported on this device.',
      );
    }
  }

  /// Returns null when the user cancels.
  Future<Uint8List?> open({required int maxBytes}) async {
    try {
      return await _channel.invokeMethod<Uint8List>('open', {
        'maxBytes': maxBytes,
      });
    } on PlatformException catch (e) {
      throw FileTransferException(
        e.code == 'too_large'
            ? 'This file is too large to be the right one.'
            : 'Could not open the file. Try copying it to your phone first.',
      );
    } on MissingPluginException {
      throw const FileTransferException(
        'Opening files is not supported on this device.',
      );
    }
  }
}
