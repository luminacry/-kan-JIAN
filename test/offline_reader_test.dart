import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/downloads.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_reader.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/reader/page_fit.dart';
import 'package:pastemangax/reader/reader_controller.dart';
import 'package:pastemangax/reader/reader_models.dart';
import 'package:pastemangax/reader/reader_navigation.dart';
import 'package:pastemangax/reader/reader_view.dart';
import 'package:pastemangax/reader/reading_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _comic = ComicBrief(name: '离线测试', pathWord: 'comic', cover: '');

class _Downloads extends Fake implements DownloadStore {
  final entries = <String, DownloadItem>{};
  final damaged = <(String, int)>[];
  int readers = 0;

  void add(String uuid, int index, {
    String? prev,
    String? next,
    String group = 'default',
    bool saver = false,
    bool locked = false,
    List<String> files = const ['last.png', 'first.png'],
    DownloadStatus status = DownloadStatus.ready,
  }) {
    entries[uuid] = DownloadItem(
      id: uuid,
      comic: _comic,
      chapter: Chapter(
        uuid: uuid,
        name: '第${index + 1}话',
        index: index,
        size: 2,
        groupPathWord: group,
        prev: prev,
        next: next,
        isLock: locked,
      ),
      groupName: group == 'default' ? '正篇' : '番外',
      saver: saver,
      status: status,
      completedPages: files.length,
      files: files,
    );
  }

  @override
  DownloadItem? find(String pathWord, String chapterUuid) => pathWord == _comic.pathWord ? entries[chapterUuid] : null;

  @override
  List<DownloadItem> readyFor(String pathWord) => entries.values.where((item) => item.comic.pathWord == pathWord && item.isReady).toList();

  @override
  Future<void> markDamaged(DownloadItem item, int index) async => damaged.add((item.id, index));

  @override
  void enterReader() => readers++;

  @override
  void exitReader() => readers--;
}

class _Api implements HttpClientAdapter {
  final requests = <String>[];
  final started = Completer<void>();
  Completer<void>? delayed;
  bool fail = false;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final uuid = options.uri.pathSegments.last;
    requests.add(uuid);
    if (!started.isCompleted) started.complete();
    await delayed?.future;
    if (fail) return ResponseBody.fromString('{"results":null}', 200);
    final chapter = {
      'uuid': uuid,
      'name': '在线章节',
      'contents': [for (var index = 0; index < 2; index++) {'url': 'https://reader.invalid/$index.jpg'}],
    };
    return ResponseBody.fromString(jsonEncode({'results': {'chapter': chapter}}), 200);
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
  late _Api api;
  late _Downloads downloads;
  late _ImageRequests images;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
    ReaderPrefs.instance.mangaTipSeen = true;
    api = _Api();
    MangaApi.instance.adapter = api;
    downloads = _Downloads();
    final original = DownloadStore.instance;
    DownloadStore.instance = downloads;
    images = _ImageRequests();
    CachedNetworkImageProvider.defaultCacheManager = images;
    addTearDown(() {
      DownloadStore.instance = original;
      imageCache.clear();
      imageCache.clearLiveImages();
    });
  });

  ReaderController controller({bool offlineOnly = true}) {
    final reader = ReaderController(pathWord: _comic.pathWord, group: 'default', offlineOnly: offlineOnly);
    addTearDown(reader.dispose);
    return reader;
  }

  test('离线按清单顺序读相邻章节，缺话不跳读、不联网，补齐后能重试', () async {
    downloads
      ..add('first', 0, next: 'second', saver: true)
      ..add('second', 1, prev: 'first', next: 'third')
      ..add('fourth', 3, prev: 'third');
    final reader = controller();
    await reader.open('first', page: 20);
    await Future<void>.delayed(Duration.zero);
    expect(reader.pageIndex, 1);
    expect(reader.current!.pages!.map((page) => page.filePath), ['last.png', 'first.png']);
    expect(reader.current!.pages!.every((page) => page.url.isEmpty), isTrue);
    expect(reader.next!.isLoaded, isTrue);
    reader.promote(reader.next!);
    expect(reader.previous!.uuid, 'first');
    expect(reader.next!.uuid, 'third');
    expect(reader.next!.state, ChapterState.error);
    expect(reader.chapters!.items.last, isA<NextTransition>());
    downloads.add('third', 2, prev: 'second', next: 'fourth');
    await reader.retryChapter(reader.next!);
    expect(reader.next!.isLoaded, isTrue);
    expect(api.requests, isEmpty);
  });

  test('连载旧末话按同组唯一反向关联衔接新话，缺话和歧义不跳读', () async {
    downloads
      ..add('first', 0)
      ..add('second', 1, prev: 'first')
      ..add('extra', 0, prev: 'first', group: 'extra')
      ..add('fourth', 3, prev: 'missing');
    for (final offlineOnly in [true, false]) {
      final reader = controller(offlineOnly: offlineOnly);
      await reader.open('first');
      await Future<void>.delayed(Duration.zero);
      expect(reader.next!.uuid, 'second');
      expect(reader.next!.pages!.first.filePath, 'last.png');
      reader.promote(reader.next!);
      expect(reader.next, isNull);
      reader.promote(reader.previous!);
      expect(reader.next!.isLoaded, isTrue);
    }
    downloads.add('other', 2, prev: 'first');
    final reader = controller();
    await reader.open('first');
    expect(reader.next, isNull);
    expect(api.requests, isEmpty);
  });

  test('未完成、残缺、受限或没有下载的章节不能作为离线源', () async {
    downloads
      ..add('paused', 0, status: DownloadStatus.paused)
      ..add('failed', 1, status: DownloadStatus.failed)
      ..add('partial', 2, files: ['first.png'])
      ..add('locked', 3, locked: true);
    final reader = controller();
    for (final uuid in [...downloads.entries.keys, 'missing']) {
      await reader.open(uuid);
      expect(reader.error, contains('离线目录'));
      expect(reader.current!.pages, isNull);
    }
    expect(api.requests, isEmpty);
  });

  for (final mode in ReadingMode.values) {
    testWidgets('离线 ${mode.label}：跨三话往返，文件和阅读位置一致且不联网', (tester) async {
      downloads
        ..add('first', 0, next: 'second', files: ['first/0', 'first/1'])
        ..add('second', 1, prev: 'first', next: 'third', saver: true, files: ['second/0', 'second/1'])
        ..add('third', 2, prev: 'second', files: ['third/0', 'third/1']);
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final reader = controller();
      await reader.open('first', page: 1);
      await tester.pumpWidget(MaterialApp(
        home: ReaderView(
          controller: reader,
          mode: mode,
          navigation: ReaderNavigation(mode: mode, area: 1),
          pageBuilder: (_, page) => SizedBox(key: ValueKey(page.filePath), height: 620),
          transitionBuilder: (_, _) => const SizedBox(height: 600),
        ),
      ));
      await tester.pumpAndSettle();

      const center = Offset(200, 400);
      final forward = (mode.isVertical ? const Offset(0, 230) : const Offset(140, 0)) * (mode.reversed ? -1.0 : 1.0);
      void check(String chapter, int index) {
        final path = '$chapter/$index';
        expect(reader.current!.uuid, chapter);
        expect(reader.pageIndex, index);
        expect(reader.pageNotifier.value, index);
        expect(reader.current!.pages![index].filePath, path);
        expect(reader.current!.pages![index].url, isEmpty);
        expect(tester.getRect(find.byKey(ValueKey<String?>(path))).contains(center), isTrue, reason: '$path 应在屏幕中央');
      }

      check('first', 1);
      const route = [('first', 1), ('second', 0), ('second', 1), ('third', 0)];
      for (final direction in [forward, -forward]) {
        final targets = direction == forward ? route : route.reversed;
        for (final (chapter, index) in targets.skip(1)) {
          await tester.tapAt(center + direction);
          await tester.pump(const Duration(milliseconds: 350));
          await tester.pumpAndSettle();
          check(chapter, index);
        }
      }
      expect(api.requests, isEmpty);
      expect(images.urls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  test('在线仅复用同画质下载，切换画质时保留页码', () async {
    downloads.add('current', 0);
    final reader = controller(offlineOnly: false);
    await reader.open('current', page: 1);
    expect(reader.current!.pages!.last.filePath, 'first.png');
    expect(api.requests, isEmpty);
    ReaderPrefs.instance.mangaSaver = true;
    await reader.refreshQuality();
    expect(api.requests, ['current']);
    expect(reader.current!.pages!.last.url, 'https://reader.invalid/1.jpg');
    expect(reader.pageIndex, 1);
    ReaderPrefs.instance.mangaSaver = false;
    await reader.refreshQuality();
    expect(reader.current!.pages!.last.filePath, 'first.png');
    expect(reader.pageIndex, 1);
    expect(api.requests, ['current']);
  });

  test('切换画质失败后重试或切回本地都保留原页码', () async {
    downloads.add('current', 0);
    final reader = controller(offlineOnly: false);
    await reader.open('current', page: 1);
    api.fail = true;
    ReaderPrefs.instance.mangaSaver = true;
    await reader.refreshQuality();
    expect(reader.error, isNotNull);
    expect(reader.pageIndex, 1);
    await reader.retry();
    expect(reader.error, isNotNull);
    ReaderPrefs.instance.mangaSaver = false;
    await reader.refreshQuality();
    expect(reader.current!.pages!.last.filePath, 'first.png');
    expect(reader.pageIndex, 1);
    api.fail = false;
    ReaderPrefs.instance.mangaSaver = true;
    await reader.retry();
    expect(reader.pageIndex, 1);
    expect(reader.current!.pages!.last.filePath, isNull);
  });

  test('首次在线续读请求未完成就切回本地时保留目标页', () async {
    downloads.add('current', 0);
    final reader = controller(offlineOnly: false);
    api.delayed = Completer<void>();
    ReaderPrefs.instance.mangaSaver = true;
    final initial = reader.open('current', page: 1);
    await api.started.future;
    ReaderPrefs.instance.mangaSaver = false;
    await reader.refreshQuality();
    expect(reader.current!.pages!.last.filePath, 'first.png');
    expect(reader.pageIndex, 1);
    api.delayed!.complete();
    await initial;
    expect(reader.pageIndex, 1);
  });

  test('快速切回本地画质无需等待在线请求，晚到的响应不改写位置', () async {
    downloads.add('current', 0);
    final reader = controller(offlineOnly: false);
    await reader.open('current', page: 1);
    api.delayed = Completer<void>();
    ReaderPrefs.instance.mangaSaver = true;
    final pending = reader.refreshQuality();
    await api.started.future;
    ReaderPrefs.instance.mangaSaver = false;
    await reader.refreshQuality();
    expect(reader.current!.pages!.last.filePath, 'first.png');
    reader.jumpTo(0);
    api.delayed!.complete();
    await pending;
    expect(reader.current!.pages!.last.filePath, 'first.png');
    expect(reader.pageIndex, 0);
  });

  test('同一坏页只上报一次，在线手动重试绕开坏文件并保留阅读位置', () async {
    downloads.add('current', 0);
    final reader = controller(offlineOnly: false);
    await reader.open('current', page: 1);
    final page = reader.current!.pages!.last;
    await Future.wait([reader.reportDamage(page), reader.reportDamage(page)]);
    expect(downloads.damaged, [('current', 1)]);
    expect(reader.canReadLocally('current'), isFalse);
    expect(api.requests, isEmpty);
    await reader.retry();
    expect(api.requests, ['current']);
    expect(reader.pageIndex, 1);
    expect(reader.current!.pages!.last.filePath, isNull);
  });

  Future<void> openReader(WidgetTester tester, List<String> files) async {
    downloads.add('current', 1, next: 'missing', files: files, saver: true);
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ReaderPrefs.instance.mangaFit = PageFit.original.value;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (_, child) => GlassScope(reduce: GlassScope.reduce, child: child!),
      home: const IosReaderPage(comic: _comic, group: 'default', chapterUuid: 'current', initialPage: 1, offlineOnly: true),
    ));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ReaderView), findsOneWidget);
    expect(downloads.readers, 1);
  }

  testWidgets('离线显示与预取均走文件，目录只列完成章节，允许排序、分组和定位', (tester) async {
    final directory = Directory.systemTemp.createTempSync('pmx-reader-');
    final data = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    final pages = [for (final name in ['a.png', 'b.png']) File.fromUri(directory.uri.resolve(name))..writeAsBytesSync(data)];
    addTearDown(() {
      for (final page in pages) {
        page.deleteSync();
      }
      directory.deleteSync();
    });
    final files = pages.map((page) => page.path).toList();
    downloads
      ..add('extra', 9, group: 'extra', files: files)
      ..add('fourth', 3, files: files)
      ..add('missing', 2, status: DownloadStatus.paused);
    await openReader(tester, files);
    final visible = tester.widget<Image>(find.byKey(ValueKey(files.last)));
    expect(visible.image, FileImage(pages.last));
    expect(imageCache.statusForKey(FileImage(pages.first)).tracked, isTrue);
    expect(LibraryStore.instance.entry('comic')?.page, 1);
    await tester.tap(find.text('下一话'));
    await tester.pump();
    expect(find.textContaining('这一话未下载'), findsOneWidget);
    expect(LibraryStore.instance.entry('comic')?.chapterUuid, 'current');
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('目录').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('离线目录'), findsOneWidget);
    expect(find.text('第3话'), findsNothing);
    expect(tester.getTopLeft(find.text('第2话')).dy, lessThan(tester.getTopLeft(find.text('第4话')).dy));
    await tester.tap(find.text('升序'));
    await tester.pump();
    expect(tester.getTopLeft(find.text('第2话')).dy, greaterThan(tester.getTopLeft(find.text('第4话')).dy));
    await tester.tap(find.text('番外'));
    await tester.pump();
    expect(find.text('第10话'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('定位到在读'));
    await tester.pump();
    expect(find.text('第2话'), findsOneWidget);
    await tester.tap(find.text('番外'));
    await tester.pump();
    await tester.tap(find.text('第10话'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(LibraryStore.instance.entry('comic')?.chapterUuid, 'extra');
    expect(LibraryStore.instance.entry('comic')?.group, 'extra');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(downloads.readers, 0);
    expect(downloads.damaged, isEmpty);
    expect(api.requests, isEmpty);
    expect(images.urls, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
