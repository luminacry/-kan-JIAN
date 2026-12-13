import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/config.dart';
import 'package:pastemangax/core/download_files.dart';

final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
final _jpeg = base64Decode(
  '/9j/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/'
  'wAALCAABAAEBAREA/8QAJgABAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQAAPwA//9k=',
);
final _webp = base64Decode('UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA');
final _gif = base64Decode('R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw==');

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  ResponseBody response = ResponseBody.fromBytes(_png, 200);

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    return response;
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://example.invalid/page.jpg.h1500x.jpg';
  late Directory directory;
  late File target;
  late File part;
  late _Adapter adapter;
  late Dio dio;
  late DownloadFiles files;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('download_files_test_');
    target = File('${directory.path}/chapter/0001');
    part = File('${target.path}.part');
    adapter = _Adapter();
    dio = Dio()..httpClientAdapter = adapter;
    files = DownloadFiles(dio: dio, cachedFile: (_) async => null);
  });

  tearDown(() async {
    dio.close();
    await directory.delete(recursive: true);
  });

  test('按完整 URL 复用同画质缓存，清缓存不影响已下载原图', () async {
    final source = await File('${directory.path}/cache').writeAsBytes(_jpeg);
    final files = DownloadFiles(dio: dio, cachedFile: (key) async => key == url ? source : null);
    expect(await files.save(url, target, CancelToken()), _jpeg.length);
    await source.delete();
    expect(await target.readAsBytes(), _jpeg);
    expect(adapter.requests, isEmpty);
    expect(await part.exists(), isFalse);
  });

  test('缓存截断时带图片请求头分块下载，覆盖遗留半成品', () async {
    await part.create(recursive: true);
    await part.writeAsBytes(_jpeg);
    final source = await File('${directory.path}/cache').writeAsBytes(_jpeg.sublist(0, _jpeg.length - 1));
    final files = DownloadFiles(dio: dio, cachedFile: (_) async => source);
    adapter.response = ResponseBody(
      Stream.fromIterable([_png.sublist(0, 20), _png.sublist(20)]),
      200,
      headers: {Headers.contentLengthHeader: ['${_png.length}']},
    );
    expect(await files.save(url, target, CancelToken()), _png.length);
    final request = adapter.requests.single;
    expect(request.uri.toString(), url);
    expect(request.responseType, ResponseType.stream);
    expect(request.headers['User-Agent'], AppConfig.imageHeaders['User-Agent']);
    expect(await target.readAsBytes(), _png);
    expect(await part.exists(), isFalse);
  });

  test('恢复时验证真实图片及末尾，不依赖扩展名', () async {
    expect(await files.valid(target), isFalse);
    await target.create(recursive: true);
    for (final image in [_jpeg, _png, _webp, _gif]) {
      await target.writeAsBytes(image);
      expect(await files.valid(target), isTrue, reason: '完整文件 ${image.length} B');
      await target.writeAsBytes(image.sublist(0, image.length - 1));
      expect(await files.valid(target), isFalse, reason: '截断文件 ${image.length} B');
    }
    await target.writeAsBytes([..._png.take(12), ...List.filled(32, 0), ..._png.skip(_png.length - 12)]);
    expect(await files.valid(target), isFalse);
  });

  test('空响应、HTML、截断、长度错误及部分响应不替换旧文件', () async {
    await target.create(recursive: true);
    await target.writeAsBytes(_jpeg);
    for (final response in [
      ResponseBody.fromBytes([], 200),
      ResponseBody.fromString('<html>not an image</html>', 200),
      ResponseBody.fromBytes(_png.sublist(0, _png.length - 1), 200),
      ResponseBody.fromBytes(_png, 200, headers: {Headers.contentLengthHeader: ['999']}),
      ResponseBody.fromBytes(_png, 206),
    ]) {
      adapter.response = response;
      await expectLater(files.save(url, target, CancelToken()), throwsA(isA<Exception>()));
      expect(await target.readAsBytes(), _jpeg);
      expect(await part.exists(), isFalse);
    }
  });

  test('不请求非 HTTP(S) 或无主机的图片地址', () async {
    for (final invalid in ['file:///test.png', 'data:image/png;base64,123', 'https:///image.png']) {
      await expectLater(files.save(invalid, target, CancelToken()), throwsFormatException);
    }
    expect(adapter.requests, isEmpty);
    expect(await target.exists(), isFalse);
  });

  test('过大响应立即中断，不影响同一批次其他图片或压缩响应', () async {
    final stream = StreamController<Uint8List>();
    final cancel = CancelToken();
    adapter.response = ResponseBody(stream.stream, 200, headers: {Headers.contentLengthHeader: ['90000000']});
    await expectLater(files.save(url, target, cancel), throwsFormatException);
    expect(stream.hasListener, isFalse);
    await stream.close();
    expect(cancel.isCancelled, isFalse);
    expect(await part.exists(), isFalse);
    adapter.response = ResponseBody.fromBytes(_png, 200, headers: {
      Headers.contentEncodingHeader: ['gzip'],
      Headers.contentLengthHeader: ['80'],
    });
    expect(await files.save(url, target, cancel), _png.length);
  });

  test('缓存查询期间可以取消，不会转为网络下载', () async {
    final start = Completer<void>();
    final lookup = Completer<File?>();
    final cancel = CancelToken();
    final files = DownloadFiles(dio: dio, cachedFile: (_) {
      start.complete();
      return lookup.future;
    });
    final task = files.save(url, target, cancel);
    await start.future;
    cancel.cancel();
    await expectLater(task, throwsA(same(cancel.cancelError)));
    lookup.complete(null);
    expect(adapter.requests, isEmpty);
    expect(await part.exists(), isFalse);
  });

  test('传输中取消会终止响应并清理半成品', () async {
    final started = Completer<void>();
    final stream = StreamController<Uint8List>(onListen: started.complete);
    adapter.response = ResponseBody(stream.stream, 200);
    final cancel = CancelToken();
    final task = files.save(url, target, cancel);
    await started.future;
    stream.add(_png.sublist(0, 20));
    final timer = Stopwatch()..start();
    while (!await part.exists() || await part.length() == 0) {
      if (timer.elapsed > const Duration(seconds: 5)) fail('未收到首块数据');
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(await target.exists(), isFalse);
    cancel.cancel();
    await expectLater(task, throwsA(same(cancel.cancelError)));
    expect(stream.hasListener, isFalse);
    await stream.close();
    expect(await target.exists(), isFalse);
    expect(await part.exists(), isFalse);
  });
}
