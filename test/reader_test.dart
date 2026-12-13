import 'dart:convert';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart' show CupertinoSlider;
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

  testWidgets('漫画：分屏连续拖动只在宽度稳定后预取相邻页，保留页码', (tester) async {
    await openReader(tester, 3);
    images.urls.clear();
    for (final width in [1280.0, 960.0, 800.0, 635.0, 417.0]) {
      tester.view.physicalSize = Size(width * 2, 1600);
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 3);
      final image = tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage).first);
      expect(image.memCacheWidth, (width * 2 * 1.5).round());
    }
    final neighborRequests = images.urls.where((url) => url != _imageUrl(3));
    expect(neighborRequests.length, 0);
    await tester.pump(const Duration(milliseconds: 200));
    expect(neighborRequests, unorderedEquals([for (final index in [0, 1, 2, 4, 5, 6]) _imageUrl(index)]));
    expect(LibraryStore.instance.entry('comic')?.page, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('漫画：连续切换六种翻页方式并跳页，旧视图不改写进度', (tester) async {
    await openReader(tester, 5);
    final controller = tester.widget<ReaderView>(find.byType(ReaderView)).controller;
    for (final mode in [1, 2, 3, 4, 5, 0]) {
      ReaderPrefs.instance.mangaMode = mode;
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.pageIndex, 5);
      expect(LibraryStore.instance.entry('comic')?.page, 5);
    }
    controller.jumpTo(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.byType(ReaderView), findsOneWidget);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 1);
    expect(LibraryStore.instance.entry('comic')?.page, 1);
    expect(tester.takeException(), isNull);
  }, variant: platforms);

  testWidgets('漫画：拖动进度时只预览页码，松手才跳页和预取', (tester) async {
    await openReader(tester, 0);
    final controller = tester.widget<ReaderView>(find.byType(ReaderView)).controller;
    final revision = controller.positionRevision.value;
    final requests = images.urls.toList();
    final slider = tester.getRect(find.byType(CupertinoSlider));
    final gesture = await tester.startGesture(slider.centerLeft + const Offset(18, 0));
    for (var step = 0; step < 6; step++) {
      await gesture.moveBy(Offset(slider.width / 6, 0));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('8 / 8'), findsOneWidget);
    expect(controller.pageIndex, 0);
    expect(LibraryStore.instance.entry('comic')?.page, 0);
    expect(images.urls, requests);
    await gesture.up();
    await tester.pump();
    expect(controller.positionRevision.value, revision + 1);
    expect(controller.pageIndex, 7);
    expect(LibraryStore.instance.entry('comic')?.page, 7);
    expect(images.urls, contains(_imageUrl(6)));
  }, variant: platforms);

  testWidgets('漫画：取消进度拖动不改写阅读位置，无障碍调节可直接翻页', (tester) async {
    await openReader(tester, 0);
    final slider = find.byType(CupertinoSlider);
    final rect = tester.getRect(slider);
    final gesture = await tester.startGesture(rect.centerLeft + const Offset(18, 0));
    await gesture.moveBy(const Offset(35, 0));
    await gesture.moveBy(Offset(rect.width, 0));
    await tester.pump();
    expect(find.text('8 / 8'), findsOneWidget);
    await gesture.cancel();
    await tester.pump();
    expect(find.text('1 / 8'), findsOneWidget);
    expect(LibraryStore.instance.entry('comic')?.page, 0);
    tester.widget<CupertinoSlider>(slider).onChanged!(2);
    await tester.pump();
    expect(LibraryStore.instance.entry('comic')?.page, 1);
  }, variant: platforms);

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
