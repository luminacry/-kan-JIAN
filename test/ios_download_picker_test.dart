import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/downloads.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_account.dart';
import 'package:pastemangax/ios/ios_detail.dart';
import 'package:pastemangax/ios/ios_download_picker.dart';
import 'package:pastemangax/ios/ios_downloads.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _comic = ComicBrief(name: '海风邮局', pathWord: 'post', cover: 'sample:海风邮局');

class _Catalog implements HttpClientAdapter {
  int count = 20;
  bool locked = false;
  final requested = <(String, int)>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = options.uri.path;
    final Map<String, dynamic> result;
    if (path == '/api/kb/web/login') {
      result = {'token': 'widget-test', 'username': 'sample'};
    } else if (path == '/api/v3/member/collect/comics' || path == '/api/v3/member/browse/comics') {
      result = {'list': [], 'total': 0};
    } else if (path == '/api/v3/comic2/post') {
      result = {
        'comic': {'name': _comic.name, 'path_word': _comic.pathWord, 'cover': _comic.cover},
        'is_lock': locked,
        'groups': {
          'default': {'name': '连载', 'count': count},
          'extra': {'name': '番外', 'count': 4},
        },
      };
    } else if (path.endsWith('/chapters')) {
      final group = options.uri.pathSegments.reversed.elementAt(1);
      final offset = int.parse(options.uri.queryParameters['offset']!);
      final limit = int.parse(options.uri.queryParameters['limit']!);
      requested.add((group, offset));
      final total = group == 'default' ? count : 4;
      result = {
        'total': total,
        'list': [
          for (var index = offset; index < total && index < offset + limit; index++)
            {
              'uuid': '$group-$index', 'name': '第${index + 1}话', 'group_path_word': group,
              'index': index, 'size': group == 'default' ? 20 : 0, 'is_lock': index == total - 1,
            },
        ],
      };
    } else {
      throw StateError('Unexpected request: $path');
    }
    return ResponseBody.fromString(jsonEncode({'code': 200, 'results': result}), 200);
  }

  @override
  void close({bool force = false}) {}
}

class _Downloads extends ChangeNotifier implements DownloadStore {
  @override
  bool unavailable = false;

  @override
  final items = <DownloadItem>[];
  DownloadSelection? submitted;
  bool expireOnEnqueue = false;

  @override
  DownloadItem? find(String pathWord, String chapterUuid) => items.where((item) => item.comic.pathWord == pathWord && item.chapter.uuid == chapterUuid).firstOrNull;

  @override
  Future<int> enqueue({required ComicBrief comic, required ComicGroup group, required List<Chapter> chapters, required bool saver}) async {
    if (unavailable) throw StateError('unavailable');
    if (expireOnEnqueue) {
      expireOnEnqueue = false;
      await AccountService.instance.logout();
      throw const DownloadLoginRequired();
    }
    submitted = (group: group, chapters: chapters, saver: saver);
    items.addAll(chapters.map((chapter) => DownloadItem(id: chapter.uuid, comic: comic, chapter: chapter, groupName: group.name, saver: saver)));
    notifyListeners();
    return chapters.length;
  }

  void seed(int index, DownloadStatus status) {
    final chapter = Chapter(uuid: 'default-$index', name: '第${index + 1}话', index: index, size: 20, groupPathWord: 'default');
    items.add(DownloadItem(id: chapter.uuid, comic: _comic, chapter: chapter, groupName: '连载', saver: false, status: status));
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Catalog catalog;
  late _Downloads downloads;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'account.token': 'widget-test'});
    await initStores();
    await AccountService.instance.load();
    MangaApi.instance.adapter = catalog = _Catalog();
    final previous = DownloadStore.instance;
    DownloadStore.instance = downloads = _Downloads();
    addTearDown(() {
      DownloadStore.instance = previous;
      downloads.dispose();
      IosColors.isDark = false;
    });
  });

  Future<void> detail(WidgetTester tester, {int? read, Size screen = const Size(1200, 840)}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen;
    addTearDown(tester.view.reset);
    if (read != null) {
      LibraryStore.instance
        ..put(ShelfEntry(
          id: _comic.pathWord, kind: ShelfKind.manga, name: _comic.name, cover: _comic.cover, author: _comic.authorText,
          group: 'default', chapterUuid: 'default-${read - 1}', chapterName: '第$read话', chapterIndex: read - 1,
        ))
        ..flush();
    }
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const IosDetailPage(comic: _comic)));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder inside(String text) => find.descendant(of: find.byType(IosDownloadPicker), matching: find.text(text));

  Future<void> completeLogin(WidgetTester tester) async {
    await tap(tester, find.text('去登录'));
    final fields = find.descendant(of: find.byType(IosAccountPage), matching: find.byType(EditableText));
    await tester.enterText(fields.first, 'sample');
    await tester.enterText(fields.last, 'sample-only');
    await tester.pump();
    await tap(tester, find.text('登录并同步'));
    expect(AccountService.instance.loggedIn, isTrue);
    expect(find.byType(IosAccountPage), findsNothing);
  }

  testWidgets('未登录点下载先提示，取消或从账号页直接返回都留在详情，不选话也不入队', (tester) async {
    await AccountService.instance.logout();
    await detail(tester);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(find.text('登录后才能下载'), findsOneWidget);
    expect(find.byType(IosDownloadPicker), findsNothing);
    await tap(tester, find.text('取消'));
    expect(find.byType(IosDetailPage), findsOneWidget);
    expect(find.byType(IosDownloadPicker), findsNothing);

    await tap(tester, find.bySemanticsLabel('下载章节'));
    await tap(tester, find.text('去登录'));
    expect(find.byType(IosAccountPage), findsOneWidget);
    await tap(tester, find.bySemanticsLabel('返回'));
    expect(find.byType(IosDetailPage), findsOneWidget);
    expect(find.byType(IosDownloadPicker), findsNothing);
    expect(find.text('登录后才能下载'), findsNothing);
    expect(downloads.submitted, isNull);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('从下载提示完成登录后自动回到选话，不直接下载', (tester) async {
    await AccountService.instance.logout();
    await detail(tester, screen: const Size(390, 844));
    await tap(tester, find.bySemanticsLabel('下载章节'));
    await completeLogin(tester);
    expect(inside('已选 5 话'), findsOneWidget);
    expect(downloads.submitted, isNull);
  });

  testWidgets('入队瞬间登录失效，重新登录后按原选择和画质只入队一次', (tester) async {
    downloads.expireOnEnqueue = true;
    await detail(tester);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    await tap(tester, inside('01'));
    await tap(tester, inside('省流'));
    await tap(tester, find.textContaining('下载 4 话'));
    expect(find.text('登录后才能下载'), findsOneWidget);
    expect(downloads.items, isEmpty);
    await completeLogin(tester);
    expect(downloads.items.map((item) => item.chapter.index), [1, 2, 3, 4]);
    expect(downloads.submitted!.saver, isTrue);
    expect(find.text('已加入 4 话下载任务'), findsOneWidget);
  });

  testWidgets('选话时退出登录，提交先提示，取消后保留手动选择且不入队', (tester) async {
    await detail(tester);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    await tap(tester, inside('01'));
    expect(inside('已选 4 话'), findsOneWidget);
    await AccountService.instance.logout();
    await tap(tester, find.textContaining('下载 4 话'));
    expect(find.text('登录后才能下载'), findsOneWidget);
    await tap(tester, find.text('取消'));
    expect(inside('已选 4 话'), findsOneWidget);
    expect(downloads.submitted, isNull);
  });

  testWidgets('封面快捷下载按阅读顺序选择，沿用目录，省流入队后可查看任务', (tester) async {
    await detail(tester, read: 12);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 750));
    await tester.pumpAndSettle();
    await tap(tester, find.text('升序'));
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(catalog.requested, [('default', 0)]);
    expect(inside('第 13–17 话'), findsOneWidget);
    expect(inside('下载 5 话 · 约 71 MB'), findsOneWidget);
    expect(tester.getCenter(inside('20')).dx, lessThan(tester.getCenter(inside('19')).dx));
    await tap(tester, inside('省流'));
    await tap(tester, inside('下载 5 话 · 约 36 MB'));
    expect(downloads.submitted!.saver, isTrue);
    expect(downloads.submitted!.chapters.map((chapter) => chapter.index), [12, 13, 14, 15, 16]);
    expect(find.text('已加入 5 话下载任务'), findsOneWidget);
    await tap(tester, find.text('查看任务'));
    expect(tester.widget<IosDownloadsPage>(find.byType(IosDownloadsPage)).tasks, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('小屏深色：已下载、队列、锁定项不可选，换组后清空，未知页数不估算', (tester) async {
    IosColors.isDark = true;
    downloads
      ..seed(0, DownloadStatus.ready)
      ..seed(1, DownloadStatus.queued);
    await detail(tester, screen: const Size(320, 650));
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(inside('第 3–7 话'), findsOneWidget);
    for (final label in ['01', '02', '20']) {
      await tap(tester, inside(label));
      expect(inside('已选 5 话'), findsOneWidget);
    }
    await tap(tester, inside('全选'));
    expect(inside('已选 17 话'), findsOneWidget);
    await tap(tester, inside('取消全选'));
    expect(inside('请选择要下载的章节'), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(IosDownloadPicker), matching: find.textContaining('番外', findRichText: true)));
    expect(inside('下载 3 话'), findsOneWidget);
    expect(catalog.requested, [('default', 0), ('extra', 0)]);
    await tap(tester, inside('01'));
    expect(inside('已选 2 话'), findsOneWidget);
    tester.view.physicalSize = const Size(650, 320);
    await tester.pumpAndSettle();
    await tap(tester, inside('下载 2 话'));
    expect(downloads.submitted!.group.pathWord, 'extra');
    expect(downloads.submitted!.chapters.map((chapter) => chapter.index), [1, 2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('跨百话自动补足后五话，切换分段保留选择且不重复加载', (tester) async {
    catalog.count = 110;
    await detail(tester, read: 98);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(inside('第 99–103 话'), findsOneWidget);
    await tap(tester, inside('101–110'));
    await tap(tester, inside('103'));
    expect(inside('已选 4 话'), findsOneWidget);
    await tap(tester, inside('本段全选'));
    expect(inside('已选 11 话'), findsOneWidget);
    await tap(tester, inside('取消本段'));
    expect(inside('已选 2 话'), findsOneWidget);
    await tap(tester, inside('接下来 5 话'));
    expect(inside('已选 5 话'), findsOneWidget);
    expect(inside('99').hitTestable(), findsOneWidget);
    expect(catalog.requested, [('default', 0), ('default', 100)]);
    await tap(tester, find.bySemanticsLabel('关闭'));
    expect(downloads.submitted, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('作品锁定时禁用封面下载入口', (tester) async {
    catalog.locked = true;
    await detail(tester);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(find.byType(IosDownloadPicker), findsNothing);
    expect(downloads.submitted, isNull);
  });

  testWidgets('本地存储异常时显示提示，不误报已加入下载', (tester) async {
    downloads.unavailable = true;
    await detail(tester);
    await tap(tester, find.bySemanticsLabel('下载章节'));
    expect(find.textContaining('暂时无法访问本地下载'), findsOneWidget);
    expect(find.byType(IosDownloadPicker), findsNothing);
    expect(downloads.submitted, isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });
}
