import 'dart:convert';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_reader.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/reader/page_fit.dart';
import 'package:pastemangax/reader/reader_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _imageUrl(int page) => 'https://reader.invalid/$page.jpg';

class _ChapterAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final result = {
      'chapter': {
        'uuid': 'chapter',
        'name': '第一话',
        'contents': [for (var page = 0; page < 8; page++) {'url': _imageUrl(page)}],
      },
    };
    return ResponseBody.fromString(jsonEncode({'results': result}), 200);
  }

  @override
  void close({bool force = false}) {}
}

class _ImageRequests extends Fake implements BaseCacheManager {
  final urls = <String>[];

  @override
  Stream<FileResponse> getFileStream(String url, {String? key, Map<String, String>? headers, bool withProgress = false}) {
    urls.add(url);
    return const Stream.empty();
  }
}

void main() {
  const platforms = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  late _ImageRequests images;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
    ReaderPrefs.instance.mangaTipSeen = true;
    MangaApi.instance.adapter = _ChapterAdapter();
    images = _ImageRequests();
    CachedNetworkImageProvider.defaultCacheManager = images;
  });

  tearDown(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  Future<void> openReader(WidgetTester tester, int page) async {
    tester.view.physicalSize = const Size(786, 1704);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => GlassScope(reduce: GlassScope.reduce, child: child!),
      home: IosReaderPage(
        comic: const ComicBrief(name: '测试漫画', pathWord: 'comic', cover: ''),
        group: 'default',
        chapterUuid: 'chapter',
        initialPage: page,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
    expect(find.byType(ReaderView), findsOneWidget);
  }

  for (final page in [0, 2]) {
    testWidgets('漫画：从第 ${page + 1} 页进入，载入后预取相邻图片并保留页码', (tester) async {
      await openReader(tester, page);
      expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, page.toDouble());
      expect(LibraryStore.instance.entry('comic')?.page, page);
      expect(images.urls, contains(_imageUrl(page + ReaderPrefs.instance.mangaPrefetch)));
      if (page > 0) expect(images.urls, contains(_imageUrl(0)));
      expect(images.urls, isNot(contains(_imageUrl(page + 4))));
      ReaderPrefs.instance.mangaPrefetch = 4;
      await tester.pump();
      expect(images.urls, contains(_imageUrl(page + 4)));
    }, variant: platforms);
  }

  testWidgets('漫画：调亮度时遮罩即时变化，正文和阅读位置保持不变', (tester) async {
    ReaderPrefs.instance.mangaFit = PageFit.original.value;
    await openReader(tester, 2);
    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.ensureVisible(find.text('100%'));
    await tester.pump();
    final reader = tester.widget<ReaderView>(find.byType(ReaderView));
    final row = find.ancestor(of: find.text('100%'), matching: find.byType(Row)).first;
    final slider = tester.getRect(find.descendant(of: row, matching: find.byType(GestureDetector)));
    final mask = find.descendant(of: find.byType(ValueListenableBuilder<double>), matching: find.byType(ColoredBox));
    expect(tester.widget<ColoredBox>(mask).color.a, 0);

    await tester.tapAt(slider.center);
    await tester.pump();
    expect(find.text('65%'), findsOneWidget);
    expect(ReaderPrefs.instance.mangaBrightness, closeTo(.65, .001));
    expect(tester.widget<ColoredBox>(mask).color.a, closeTo(.35 * .75, .001));

    await tester.tapAt(slider.centerRight - const Offset(1, 0));
    await tester.pump();
    expect(tester.widget<ColoredBox>(mask).color.a, 0);
    expect(tester.widget<ReaderView>(find.byType(ReaderView)), same(reader));
    expect(reader.controller.pageIndex, 2);
  }, variant: platforms);
}
