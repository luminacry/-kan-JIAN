import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/downloads.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/reader_metrics.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_app.dart';
import 'package:pastemangax/ios/ios_detail.dart';
import 'package:pastemangax/ios/ios_downloads.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _offline = bool.fromEnvironment('OFFLINE_SMOKE');
const _port = 48347;
const _origin = 'http://127.0.0.1:$_port';
const _pages = 24;
const _counts = {'default': 24, 'extra': 3};
const _comic = {
  'name': '寄往星海',
  'uuid': 'sample-star-post',
  'path_word': 'star-post',
  'cover': '$_origin/cover.png',
  'author': [{'name': '栞间编辑部'}],
  'status': '连载中',
  'theme': [{'name': '奇幻'}, {'name': '旅行'}],
  'last_chapter': {'name': '第24话'},
  'brief': '海边小站每晚只停一班列车。登车的邮差要在天亮之前，把没有地址的信送到星光里。',
};

Future<void> main() async {
  if (!readerDiagnostics || !Platform.isAndroid) {
    throw StateError('仅限 Android 测试包：--dart-define=READER_DIAGNOSTICS=true');
  }
  WidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = _LocalOnly();
  MangaApi.instance.adapter = _SampleApi();
  SharedPreferences.setPrefix('download_smoke.');
  await initStores();
  final samplePrefs = await SharedPreferences.getInstance();
  if (_offline) {
    await samplePrefs.remove('account.token');
  } else {
    await samplePrefs.setString('account.token', 'loopback-sample');
  }
  await AccountService.instance.load();
  if (!_offline) {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, _port);
    server.listen(_serveImage);
  }
  await DownloadStore.instance.initialize();
  if (_offline) {
    final cache = DefaultCacheManager();
    final urls = [
      '$_origin/cover.png',
      for (final item in DownloadStore.instance.readyFor('star-post'))
        for (var page = 1; page <= _pages; page++)
          '$_origin/${item.chapter.uuid}/$page.h${item.saver ? 800 : 1500}x.png',
    ];
    var removed = 0;
    for (final url in urls) {
      if (await cache.getFileFromCache(url) != null) {
        await cache.removeFile(url);
        removed++;
      }
    }
    debugPrint('DOWNLOAD_SMOKE cleared=$removed');
  }
  await IosApp.syncOrientation();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(pageChrome);
  if (ui.ImageFilter.isShaderFilterSupported) {
    await LiquidGlassWidgets.initialize();
  } else {
    await ProgressiveBlur.preload();
  }
  debugPrint('DOWNLOAD_SMOKE offline=$_offline items=${DownloadStore.instance.items.length}');
  runApp(MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(),
    builder: (context, child) => LiquidGlassWidgets.wrap(
      brightnessResolver: Theme.maybeBrightnessOf,
      child: GlassScope(reduce: GlassScope.reduce, child: child!),
    ),
    home: _offline ? const IosDownloadsPage() : IosDetailPage(comic: ComicBrief.fromJson(_comic)),
  ));
}

class _LocalOnly extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..findProxy = (uri) {
      if (!_offline && uri.origin == _origin) return 'DIRECT';
      debugPrint('DOWNLOAD_SMOKE BLOCKED_HTTP');
      throw const SocketException('测试包已禁止外部连接');
    };
}

Map<String, Object?> _chapter(String group, int index) => {
  'name': group == 'default' ? '第${index + 1}话' : '番外 ${index + 1}',
  'uuid': '$group-$index',
  'group_path_word': group,
  'index': index,
  'size': _pages,
  'is_lock': index == 6,
  if (index > 0) 'prev': '$group-${index - 1}',
  if (index + 1 < _counts[group]!) 'next': '$group-${index + 1}',
};

class _SampleApi implements HttpClientAdapter {
  int requests = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    if (_offline) {
      debugPrint('DOWNLOAD_SMOKE BLOCKED_API');
      throw const ApiException('离线测试禁止请求');
    }
    debugPrint('DOWNLOAD_SMOKE api=${++requests}');
    final uri = options.uri;
    final query = uri.queryParameters;
    final Map<String, Object?> results;
    switch (uri.pathSegments) {
      case ['api', 'v3', 'comic2', 'star-post']:
        results = {
          'comic': _comic,
          'groups': {
            for (final group in _counts.keys)
              group: {'name': group == 'default' ? '单话' : '番外', 'count': _counts[group]},
          },
        };
      case ['api', 'v3', 'comic', 'star-post', 'group', final group, 'chapters']:
        final offset = int.parse(query['offset'] ?? '0');
        final limit = int.parse(query['limit'] ?? '100');
        final count = _counts[group]!;
        results = {
          'list': [for (var index = offset; index < count && index < offset + limit; index++) _chapter(group, index)],
          'total': count,
          'offset': offset,
        };
      case ['api', 'v3', 'comic', 'star-post', 'chapter', final uuid]:
        final parts = uuid.split('-');
        final chapter = _chapter(parts.first, int.parse(parts.last));
        final locked = chapter['is_lock'] == true;
        results = {
          'is_lock': locked,
          'chapter': {
            ...chapter,
            'contents': [if (!locked) for (var page = 1; page <= _pages; page++) {'url': '$_origin/$uuid/$page.h1500x.png'}],
          },
        };
      default:
        throw const ApiException('样例未提供该接口');
    }
    return ResponseBody.fromString(jsonEncode({'results': results}), 200);
  }

  @override
  void close({bool force = false}) {}
}

int _images = 0;

Future<void> _serveImage(HttpRequest request) async {
  final path = request.uri.path;
  final cover = path == '/cover.png';
  final match = RegExp(r'^/(default|extra)-(\d+)/(\d+)\.h(800|1500)x\.png$').firstMatch(path);
  final response = request.response;
  try {
    if (!cover && match == null) {
      response.statusCode = HttpStatus.notFound;
    } else {
      final page = cover ? 0 : int.parse(match![3]!);
      final saver = match?[4] == '800';
      debugPrint('DOWNLOAD_SMOKE images=${++_images} cover=$cover saver=$saver');
      if (!cover) await Future<void>.delayed(const Duration(milliseconds: 250));
      final label = cover ? '寄往星海' : _chapter(match![1]!, int.parse(match[2]!))['name'] as String;
      final bytes = await _drawPage(label, page, saver);
      response.headers.contentType = ContentType('image', 'png');
      response.headers.set(HttpHeaders.cacheControlHeader, 'max-age=86400');
      response.contentLength = bytes.length;
      response.add(bytes);
    }
    await response.close();
  } on IOException {
    debugPrint('DOWNLOAD_SMOKE interrupted');
  }
}

Future<Uint8List> _drawPage(String title, int page, bool saver) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  if (saver) canvas.scale(.5);
  const paper = Color(0xfffff5d8);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 720, 960), Paint()..shader = ui.Gradient.linear(
    Offset.zero, const Offset(0, 820), const [Color(0xff142648), Color(0xff696caa), Color(0xfffeb397)], const [0, .56, 1],
  ));
  final light = Paint()..color = paper;
  for (var star = 0; star < 78; star++) {
    canvas.drawCircle(Offset((star * 179.0) % 720, (star * star * 29.0) % 520), 1.0 + star % 3, light);
  }
  canvas.drawCircle(Offset(500 - page * 11.0, 473), 127, light);
  for (final (layer, color) in const [Color(0xff72649a), Color(0xff464677), Color(0xff182947)].indexed) {
    final path = Path()..moveTo(0, 960);
    for (var peak = 0; peak < 12; peak++) {
      path.lineTo(peak * 72.0, 526.0 + layer * 86 + (peak * 67 + layer * 42) % 115);
    }
    canvas.drawPath(path..lineTo(720, 960)..close(), Paint()..color = color);
  }
  void text(String value, double size, double top) {
    final painter = TextPainter(
      text: TextSpan(text: value, style: TextStyle(color: paper, fontSize: size, letterSpacing: 6, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, Offset((720 - painter.width) / 2, top));
    painter.dispose();
  }
  text(title, 106, 106);
  text(page == 0 ? 'STAR POST' : '$page  /  $_pages', 38, 835);
  final picture = recorder.endRecording();
  final image = await picture.toImage(saver ? 360 : 720, saver ? 480 : 960);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}
