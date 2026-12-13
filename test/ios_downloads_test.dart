import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/downloads.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_account.dart';
import 'package:pastemangax/ios/ios_downloads.dart';
import 'package:pastemangax/ios/ios_reader.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/ui/widgets.dart' show CoverImage;
import 'package:shared_preferences/shared_preferences.dart';

class _Store extends ChangeNotifier implements DownloadStore {
  @override
  final items = <DownloadItem>[];

  @override
  bool unavailable = false;

  @override
  DownloadItem? find(String pathWord, String chapterUuid) =>
      items.where((item) => item.comic.pathWord == pathWord && item.chapter.uuid == chapterUuid).firstOrNull;

  void change(DownloadItem item, DownloadStatus status) {
    item.status = status;
    notifyListeners();
  }

  @override
  Future<void> pause(DownloadItem item) async => change(item, DownloadStatus.paused);

  @override
  Future<void> resume(DownloadItem item) async => change(item, DownloadStatus.queued);

  @override
  Future<void> remove(Iterable<DownloadItem> targets) async {
    items.removeWhere(targets.contains);
    notifyListeners();
  }

  @override
  void enterReader() {}

  @override
  void exitReader() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DownloadItem _item(int number, {String book = '海风邮局', DownloadStatus status = DownloadStatus.ready, bool extra = false}) => DownloadItem(
  id: '$book-$number',
  comic: ComicBrief(name: book, pathWord: book, cover: 'https://example.invalid/$book.jpg'),
  chapter: Chapter(uuid: '$number', name: '第$number话', index: number - 1, size: 24, groupPathWord: extra ? 'extra' : 'default'),
  groupName: extra ? '番外' : '单话',
  status: status,
  saver: false,
  completedPages: status == DownloadStatus.ready ? 24 : 7,
  bytes: 1 << 20,
  error: status == DownloadStatus.failed ? '连接中断' : null,
);

void main() {
  late _Store store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
    await AccountService.instance.load();
    final previous = DownloadStore.instance;
    store = _Store();
    DownloadStore.instance = store;
    ReaderPrefs.debounce = LibraryStore.debounce = false;
    addTearDown(() {
      DownloadStore.instance = previous;
      ReaderPrefs.debounce = LibraryStore.debounce = true;
      IosColors.isDark = false;
      store.dispose();
    });
  });

  Future<void> mount(WidgetTester tester, {Widget page = const IosDownloadsPage()}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 736);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: page));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('离线入口实时更新，空书库、空队列与存储不可用分开显示', (tester) async {
    await mount(tester, page: const Scaffold(body: IosDownloadsRow()));
    await tap(tester, '离线下载');
    expect(find.text('还没有离线漫画'), findsOneWidget);
    await tap(tester, '任务');
    expect(find.text('暂无下载任务'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回'));
    await tester.pumpAndSettle();
    final first = _item(1);
    store.items.addAll([first, _item(2)]);
    store.change(first, DownloadStatus.paused);
    await tester.pumpAndSettle();
    expect(find.text('1 部漫画 · 1.0 MB'), findsOneWidget);
    expect(find.text('1 话已暂停'), findsOneWidget);
    store.unavailable = true;
    await store.remove([first, store.items.last]);
    await tester.pumpAndSettle();
    await tap(tester, '离线下载');
    expect(find.text('暂时无法访问本地下载'), findsOneWidget);
    expect(find.text('还没有离线漫画'), findsNothing);
  });

  testWidgets('按作品合并、本地分组排序，续读只恢复匹配章节的页码', (tester) async {
    store.items.addAll([_item(2), _item(1), _item(3, extra: true), _item(4, status: DownloadStatus.failed)]);
    LibraryStore.instance.put(ShelfEntry(
      id: '海风邮局', name: '海风邮局', kind: ShelfKind.manga, author: '', cover: '', chapterUuid: '3', chapterName: '第3话', page: 7,
    ));
    await mount(tester);
    expect(find.text('1 部漫画 · 3 话'), findsOneWidget);
    expect(find.text('已用 3.0 MB'), findsOneWidget);
    expect(find.text('读至第3话'), findsOneWidget);
    await tap(tester, '海风邮局');
    expect(find.byType(CoverImage), findsNothing);
    expect(find.text('单话'), findsOneWidget);
    expect(find.text('番外'), findsOneWidget);
    expect(find.text('第4话'), findsNothing);
    expect(tester.getTopLeft(find.text('第1话')).dx, lessThan(tester.getTopLeft(find.text('第2话')).dx));
    await tap(tester, '继续阅读 · 第3话');
    final reader = tester.widget<IosReaderPage>(find.byType(IosReaderPage));
    expect(reader.offlineOnly, isTrue);
    expect(reader.group, 'extra');
    expect(reader.chapterUuid, '3');
    expect(reader.initialPage, 7);
    Navigator.of(tester.element(find.byType(IosReaderPage))).pop();
    await tester.pumpAndSettle();
    await tap(tester, '海风邮局');
    await tap(tester, '第1话');
    final other = tester.widget<IosReaderPage>(find.byType(IosReaderPage));
    expect(other.offlineOnly, isTrue);
    expect(other.group, 'default');
    expect(other.initialPage, 0);
  });

  testWidgets('未登录继续或重试都提示登录，取消或从账号页直接返回不恢复任务', (tester) async {
    final paused = _item(1, status: DownloadStatus.paused);
    final failed = _item(2, status: DownloadStatus.failed);
    store.items.addAll([paused, failed]);
    await mount(tester, page: const IosDownloadsPage(tasks: true));
    await tester.tap(find.byTooltip('继续下载'));
    await tester.pumpAndSettle();
    expect(find.text('登录后才能下载'), findsOneWidget);
    await tap(tester, '取消');
    expect(paused.status, DownloadStatus.paused);

    await tester.tap(find.byTooltip('重试下载'));
    await tester.pumpAndSettle();
    expect(find.text('登录后才能下载'), findsOneWidget);
    await tap(tester, '去登录');
    expect(find.byType(IosAccountPage), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('继续下载'), findsOneWidget);
    expect(find.byTooltip('重试下载'), findsOneWidget);
    expect(failed.status, DownloadStatus.failed);
  });

  testWidgets('已登录时下载页数、暂停、继续、重试和单个任务取消', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('account.token', 'widget-test');
    await AccountService.instance.load();
    final active = _item(1, status: DownloadStatus.downloading);
    final failed = _item(2, status: DownloadStatus.failed);
    store.items.addAll([active, failed]);
    await mount(tester, page: const IosDownloadsPage(tasks: true));
    expect(find.text('7 / 24 页'), findsOneWidget);
    expect(find.text('29%'), findsOneWidget);
    expect(find.text('连接中断'), findsOneWidget);
    await tester.tap(find.byTooltip('暂停下载'));
    await tester.pumpAndSettle();
    expect(active.status, DownloadStatus.paused);
    await tester.tap(find.byTooltip('继续下载'));
    await tester.pumpAndSettle();
    expect(active.status, DownloadStatus.queued);
    await tester.tap(find.byTooltip('重试下载'));
    await tester.pumpAndSettle();
    expect(failed.status, DownloadStatus.queued);
    await tester.tap(find.byTooltip('取消第2话下载'));
    await tester.pumpAndSettle();
    expect(store.items, hasLength(2));
    await tap(tester, '取消下载');
    expect(store.items, [active]);
  });

  testWidgets('账号状态已更新但手动返回，视为取消继续下载', (tester) async {
    final paused = _item(1, status: DownloadStatus.paused);
    store.items.add(paused);
    await mount(tester, page: const IosDownloadsPage(tasks: true));
    await tester.tap(find.byTooltip('继续下载'));
    await tester.pumpAndSettle();
    await tap(tester, '去登录');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('account.token', 'widget-test');
    await AccountService.instance.load();
    await tester.tap(find.bySemanticsLabel('返回'));
    await tester.pumpAndSettle();
    expect(paused.status, DownloadStatus.paused);
    expect(find.byTooltip('继续下载'), findsOneWidget);
  });

  testWidgets('批量取消只移除确认前选中的未完成任务', (tester) async {
    final active = _item(1, status: DownloadStatus.downloading);
    final waiting = _item(2, status: DownloadStatus.queued);
    final added = _item(3, status: DownloadStatus.queued);
    store.items.addAll([active, waiting]);
    await mount(tester, page: const IosDownloadsPage(tasks: true));
    await tap(tester, '取消任务');
    await tap(tester, '保留');
    expect(store.items, [active, waiting]);
    await tap(tester, '取消任务');
    store.items.add(added);
    store.change(active, DownloadStatus.ready);
    await tap(tester, '取消下载');
    expect(store.items, [active, added]);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('批量删除保留同一漫画未选的任务、刚刚完成的章节和其他漫画', (tester) async {
    final pending = _item(3, status: DownloadStatus.queued);
    final last = _item(4, status: DownloadStatus.downloading);
    final other = _item(1, book: '日夜巡游');
    store.items.addAll([_item(1), _item(2), pending, last, other]);
    await mount(tester);
    await tap(tester, '管理');
    await tap(tester, '海风邮局');
    await tap(tester, '删除已选 · 1 部');
    expect(find.textContaining('将释放 2.0 MB'), findsOneWidget);
    expect(store.items, hasLength(5));
    store.change(last, DownloadStatus.ready);
    await tap(tester, '删除下载');
    expect(store.items, [pending, last, other]);
    expect(find.text('2 部漫画 · 2 话'), findsOneWidget);
  });

  testWidgets('长目录懒加载，深色横屏和窄屏切换不溢出', (tester) async {
    IosColors.isDark = true;
    store.items.addAll([for (var index = 1; index <= 600; index++) _item(index)]);
    await mount(tester);
    await tap(tester, '海风邮局');
    expect(find.text('开始阅读 · 第1话'), findsOneWidget);
    expect(find.text('第600话'), findsNothing);
    for (final size in [const Size(1200, 800), const Size(640, 320), const Size(320, 640)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.text('第1话').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
