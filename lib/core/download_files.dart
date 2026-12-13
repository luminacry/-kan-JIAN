import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import 'config.dart';

class DownloadFiles {
  DownloadFiles({this._dio, Future<File?> Function(String)? cachedFile}) : _cachedFile = cachedFile ?? _readerCache;

  final Dio? _dio;
  final Future<File?> Function(String) _cachedFile;
  static const _maxBytes = 64 * 1024 * 1024;
  static Dio? _sharedClient;
  static HttpOverrides? _overrides;

  static Future<File?> _readerCache(String url) async {
    final info = await DefaultCacheManager().getFileFromCache(url);
    return info == null ? null : File(info.file.path);
  }

  static Dio get _client {
    if (!identical(_overrides, HttpOverrides.current)) {
      _sharedClient?.close();
      _sharedClient = null;
      _overrides = HttpOverrides.current;
    }
    return _sharedClient ??= Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 20),
    ));
  }

  static void _check(CancelToken cancel) {
    if (cancel.isCancelled) throw cancel.cancelError!;
  }

  Future<int> save(String url, File target, CancelToken cancel) async {
    final part = File('${target.path}.part');
    try {
      _check(cancel);
      final uri = Uri.tryParse(url);
      if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || uri.host.isEmpty) {
        throw const FormatException('图片地址无效');
      }
      await target.parent.create(recursive: true);
      final copied = await _copyCached(url, part, cancel);
      _check(cancel);
      final length = copied ?? await _download(url, part, cancel);
      _check(cancel);
      await part.rename(target.path);
      return length;
    } catch (_) {
      await part.delete().onError<FileSystemException>((_, _) => part);
      rethrow;
    }
  }

  Future<int?> _copyCached(String url, File part, CancelToken cancel) async {
    try {
      final cached = await Future.any([_cachedFile(url), cancel.whenCancel.then<File?>((error) => throw error)]);
      _check(cancel);
      if (cached == null || await cached.length() > _maxBytes) return null;
      final length = await _write(cached.openRead(), part, cancel);
      return await valid(part) ? length : null;
    } catch (error) {
      _check(cancel);
      if (error is FileSystemException && error.path == part.path) rethrow;
      return null;
    }
  }

  Future<int> _download(String url, File part, CancelToken cancel) async {
    final request = CancelToken();
    final active = WeakReference(request);
    cancel.whenCancel.then((_) => active.target?.cancel());
    try {
      final response = await (_dio ?? _client).get<ResponseBody>(
        url,
        cancelToken: request,
        options: Options(
          headers: AppConfig.imageHeaders,
          responseType: ResponseType.stream,
          validateStatus: (status) => status == HttpStatus.ok,
          receiveDataWhenStatusError: false,
        ),
      );
      final encoding = response.headers.value(Headers.contentEncodingHeader);
      final size = response.headers.value(Headers.contentLengthHeader);
      final expected = size != null && (encoding == null || encoding == 'identity') ? int.parse(size) : null;
      if (expected != null && expected > _maxBytes) throw const FormatException('图片过大');
      final length = await _write(response.data!.stream, part, cancel);
      if (expected != null && expected != length) throw const FormatException('图片长度不符');
      if (!await valid(part)) throw const FormatException('图片不完整或无法解码');
      return length;
    } catch (_) {
      if (!request.isCancelled) request.cancel();
      _check(cancel);
      rethrow;
    }
  }

  Future<int> _write(Stream<List<int>> chunks, File part, CancelToken cancel) async {
    final output = await part.open(mode: FileMode.write);
    var length = 0;
    try {
      await for (final chunk in chunks) {
        _check(cancel);
        length += chunk.length;
        if (length > _maxBytes) throw const FormatException('图片过大');
        await output.writeFrom(chunk);
      }
      _check(cancel);
      await output.flush();
      return length;
    } finally {
      await output.close();
    }
  }

  Future<bool> valid(File target) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      if (!await _complete(target)) return false;
      buffer = await ui.ImmutableBuffer.fromFilePath(target.path);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      codec = await descriptor.instantiateCodec(targetWidth: 1, targetHeight: 1);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      return true;
    } catch (_) {
      return false;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<bool> _complete(File target) async {
    final input = await target.open();
    try {
      final length = await input.length();
      if (length < 24 || length > _maxBytes) return false;
      final head = ByteData.sublistView(await input.read(12));
      final webp = head.getUint32(0) == 0x52494646 && head.getUint32(8) == 0x57454250;
      if (webp) return head.getUint32(4, Endian.little) + 8 == length;
      await input.setPosition(length - 12);
      final tail = ByteData.sublistView(await input.read(12));
      final jpeg = head.getUint16(0) == 0xffd8;
      final gif = head.getUint32(0) == 0x47494638;
      final png = head.getUint32(0) == 0x89504e47;
      if (jpeg) return tail.getUint16(10) == 0xffd9;
      if (gif) return tail.getUint8(11) == 0x3b;
      return png && tail.getUint32(0) == 0 && tail.getUint32(4) == 0x49454e44 && tail.getUint32(8) == 0xae426082;
    } finally {
      await input.close();
    }
  }
}
