import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/reader_metrics.dart';
import 'package:pastemangax/core/shelf_sync.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/core/update_service.dart';
import 'package:pastemangax/data/sample_novel.dart';
import 'package:pastemangax/ios/ios_account.dart';
import 'package:pastemangax/ios/ios_app.dart';
import 'package:pastemangax/ios/ios_mine.dart';
import 'package:pastemangax/ios/ios_novel.dart';
import 'package:pastemangax/ios/ios_settings.dart';
import 'package:pastemangax/ios/ios_shelf.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/ui/novel_body.dart';
import 'package:pastemangax/ui/tab_dock.dart';
import 'package:pastemangax/ui/widgets.dart' show CoverImage;
import 'package:shared_preferences/shared_preferences.dart';

/// 两端用同一套界面，每个用例在 iOS 和 Android 上各跑一遍。
void uiTest(String name, WidgetTesterCallback body) =>
    testWidgets(name, body, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

/// 界面：按 393×852 手机尺寸渲染，检查布局溢出与关键交互。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(appName: '栞间', packageName: 'com.pastemangax.reader', version: '0.3.0', buildNumber: '3', buildSignature: '');
    await initStores();
    await AccountService.instance.load();
    AccountService.autoSync = false;
    ShelfSync.enabled = false;
    IosShell.autoUpdateCheck = false;
    IosShell.tab.value = 0;
    GlassScope.reduce.value = false;
    IosColors.isDark = false;
  });

  // 偏好写入默认去抖 320ms。测试里关掉：否则用例结束时会挂着定时器，
  // flutter_test 会报「A Timer is still pending even after the widget tree was disposed」。
  // （tearDown 太晚，那个断言在用例体结束时就跑了。）
  setUp(() => ReaderPrefs.debounce = LibraryStore.debounce = false);
  tearDown(() => ReaderPrefs.debounce = LibraryStore.debounce = true);

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 177, bottom: 102);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, c) => GlassScope(reduce: GlassScope.reduce, child: c!),
      home: Scaffold(body: child),
    ));
    await tester.pump(const Duration(milliseconds: 100));
  }

  ShelfEntry manga(String id, {int latest = 10, int seen = 10, bool started = false, String status = '連載中'}) => ShelfEntry(
        id: id,
        kind: ShelfKind.manga,
        name: '作品$id',
        cover: '',
        author: '作者',
        status: status,
        latestChapter: '第$latest话',
        latestUpdated: '2026-11-03',
        latestCount: latest,
        seenCount: seen,
        chapterUuid: started ? 'u$id' : null,
        chapterName: started ? '第245话' : null,
        page: 2,
        pageCount: 16,
        progress: started ? .19 : 0,
      );

  uiTest('书架：首次使用', (tester) async {
    await pump(tester, const IosShelfPage());
    expect(find.text('好故事，从第一本开始'), findsOneWidget);
    await tester.tap(find.text('去发现'));
    expect(IosShell.tab.value, 1);
  });

  uiTest('书架：番茄式页头、方案 A 续读胶囊、磨砂角标与筛选菜单', (tester) async {
    final store = LibraryStore.instance;
    store.put(manga('a', started: true));
    store.put(manga('b', latest: 12, seen: 10));
    store.put(manga('c', status: '已完結'));
    await pump(tester, const IosShelfPage());

    // 方案 A：顶部不再堆叠大卡片，改为第二行单行极轻续读胶囊 + 右侧「筛选 ⌄」
    expect(find.text('继续读 · 作品a'), findsOneWidget);
    expect(find.text('第245话'), findsOneWidget);
    expect(find.text('更新'), findsOneWidget);
    expect(find.text('完结'), findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);

    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完结'));
    await tester.pumpAndSettle();
    expect(find.text('作品c'), findsWidgets);
    expect(find.text('作品b'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  uiTest('书架：同一窗口按父容器宽度重排封面，保留筛选和 3:4 比例', (tester) async {
    final store = LibraryStore.instance;
    for (var index = 0; index < 9; index++) {
      store.put(manga('$index'));
    }
    store.put(manga('完结', status: '已完結'));
    final paneWidth = ValueNotifier<double>(390);
    addTearDown(paneWidth.dispose);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 1200);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => GlassScope(reduce: GlassScope.reduce, child: child!),
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<double>(
            valueListenable: paneWidth,
            builder: (context, width, child) => SizedBox(width: width, child: child),
            child: const IosShelfPage(),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('连载中'));
    await tester.pumpAndSettle();
    final covers = find.byType(CoverImage);
    for (final (width, columns) in const [(390, 3), (480, 3), (599, 3), (600, 4), (800, 5), (840, 5), (1280, 8), (480, 3)]) {
      paneWidth.value = width.toDouble();
      await tester.pumpAndSettle();
      expect(find.text('连载中'), findsOneWidget);
      expect(find.text('作品完结'), findsNothing);
      expect(covers, findsNWidgets(9));
      final rects = [for (var index = 0; index < 9; index++) tester.getRect(covers.at(index))];
      final firstRow = rects.where((rect) => rect.top == rects.first.top);
      expect(firstRow, hasLength(columns), reason: '书架宽度 $width dp');
      expect(firstRow.first.left, closeTo((1280 - width) / 2 + 20, .01));
      expect(firstRow.last.right, closeTo((1280 + width) / 2 - 20, .01));
      for (final rect in rects) {
        expect(rect.height, closeTo(rect.width * 4 / 3, .5), reason: '书架宽度 $width dp');
      }
      expect(tester.takeException(), isNull);
    }
  });

  uiTest('标签栏：三个标签 + 搜索', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('书架'), findsWidgets);
    expect(find.bySemanticsLabel('搜索'), findsWidgets);
    await tester.tap(find.text('我的').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(IosShell.tab.value, 2);
    await tester.tap(find.byKey(IosShell.searchBallKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final field = find.byType(CupertinoSearchTextField);
    await tester.enterText(field, '测试');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.cancel_rounded));
    await tester.pump();
    expect(tester.widget<CupertinoSearchTextField>(field).controller!.text, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(field, findsNothing);
    expect(IosShell.tab.value, 2);
  });

  uiTest('屏幕方向：Android 大屏展开时跟随系统，分屏不锁定，折叠后恢复竖屏', (tester) async {
    final display = tester.view.display;
    addTearDown(tester.view.reset);
    addTearDown(display.resetSize);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(960, 1600);
    display.size = const Size(1198, 2000);
    await tester.pumpWidget(const IosApp());
    await tester.pumpAndSettle();

    final orientations = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') orientations.add(call.arguments);
      return null;
    });
    final android = defaultTargetPlatform == TargetPlatform.android;
    display.size = const Size(1200, 2000);
    await tester.pump();
    expect(orientations, android ? [<String>[]] : isEmpty);
    display.size = const Size(2000, 1200);
    tester.view.physicalSize = const Size(800, 1200);
    await tester.pump();
    expect(orientations, android ? [<String>[]] : isEmpty);
    display.size = const Size(2000, 1198);
    await tester.pump();
    expect(orientations, android ? [<String>[], ['DeviceOrientation.portraitUp']] : isEmpty);
    expect(tester.takeException(), isNull);
  });

  uiTest('标签栏：横竖屏和分屏下居中限宽，保留页面、搜索输入和返回行为', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.padding = const FakeViewPadding(left: 24, right: 8, bottom: 20);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    final dock = find.byType(ReaderTabDock);
    final mine = find.descendant(of: dock, matching: find.text('我的'));
    await tester.tap(mine);
    await tester.pumpAndSettle();
    final mineState = tester.state(find.byType(IosMinePage));
    final mineList = find.descendant(of: find.byType(IosMinePage), matching: find.byType(ListView));

    void checkMine(Rect bounds, double contentWidth) {
      expect(tester.getRect(dock), bounds);
      expect(tester.getSize(mineList).width, contentWidth);
      expect(tester.getCenter(mineList).dx, bounds.center.dx);
      expect(tester.state(find.byType(IosMinePage)), same(mineState));
      expect(IosShell.tab.value, 2);
      expect(IosShell.pagePos.value, closeTo(2, .001));
      expect(tester.getCenter(find.byKey(const ValueKey('tab-dock-lens'))).dx, closeTo(tester.getCenter(mine).dx, .01));
      expect(tester.takeException(), isNull);
    }

    checkMine(const Rect.fromLTWH(408, 708, 480, 64), 760);
    tester.view.physicalSize = const Size(800, 1280);
    await tester.pumpAndSettle();
    checkMine(const Rect.fromLTWH(168, 1188, 480, 64), 760);
    await tester.tap(find.byKey(IosShell.searchBallKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final field = find.byType(CupertinoSearchTextField);
    final searchContent = find.ancestor(of: field, matching: find.byType(Column)).first;
    expect(tester.getSize(searchContent).width, 760);
    expect(tester.getCenter(searchContent).dx, 408);
    await tester.enterText(field, '分屏测试');
    tester.view.physicalSize = const Size(480, 800);
    await tester.pump();
    expect(tester.getSize(searchContent).width, 448);
    expect(tester.getCenter(searchContent).dx, 248);
    expect(tester.widget<CupertinoSearchTextField>(field).controller!.text, '分屏测试');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(field, findsNothing);
    checkMine(const Rect.fromLTWH(24, 708, 448, 64), 448);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(IosShell.tab.value, 0);
    expect(IosShell.pagePos.value, closeTo(0, .001));
    expect(tester.takeException(), isNull);
  });

  uiTest('返回键：在发现 / 我的上先回到书架', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('发现').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(IosShell.tab.value, 1);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(IosShell.tab.value, 0);
  });

  uiTest('标签栏：未到半页时反向改选，页面和镜片都回书架', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('我的').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(IosShell.pagePos.value, lessThan(.5));
    await tester.tap(find.text('书架').last);
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(IosShell.tab.value, 0);
    expect(IosShell.pagePos.value, closeTo(0, .001));
    expect(tester.getCenter(find.byKey(const ValueKey('tab-dock-lens'))).dx, closeTo(tester.getCenter(find.text('书架').last).dx, .01));
    expect(tester.takeException(), isNull);
  });

  uiTest('内容横滑与底栏拖动共用选中状态，取消底栏拖动不翻页', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.dragFrom(const Offset(320, 470), const Offset(-300, 0));
    for (var frame = 0; frame < 50; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(IosShell.tab.value, 1);
    expect(IosShell.pagePos.value, closeTo(1, .001));
    expect(IosShell.pageDragging.value, isFalse);
    final gesture = await tester.startGesture(tester.getCenter(find.text('发现').last));
    await gesture.moveTo(tester.getCenter(find.text('我的').last));
    await tester.pump(const Duration(milliseconds: 80));
    await gesture.cancel();
    for (var frame = 0; frame < 50; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(IosShell.tab.value, 1);
    expect(IosShell.pagePos.value, closeTo(1, .001));
    expect(tester.takeException(), isNull);
    await tester.dragFrom(const Offset(80, 470), const Offset(240, 0));
    await tester.tap(find.text('我的').last);
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(IosShell.tab.value, 2);
    expect(IosShell.pagePos.value, closeTo(2, .001));
    expect(IosShell.pageDragging.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  uiTest('更新弹窗：本平台的安装包、更新内容、跳过此版本', (tester) async {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    final r = UpdateService.resolve(200, {
      'tag_name': 'v0.4.0',
      'name': 'v0.4.0',
      'body': '## 新增\n- 两端界面统一\n- **省流**画质',
      'html_url': 'https://github.com/luminacry/-kan-JIAN/releases/tag/v0.4.0',
      'published_at': '2026-11-05T08:00:00Z',
      'assets': [
        {'name': 'kanjian-v0.4.0.apk', 'size': 19293798, 'browser_download_url': 'https://example.com/a.apk'},
        {'name': 'kanjian-v0.4.0-unsigned.ipa', 'size': 7757782, 'browser_download_url': 'https://example.com/a.ipa'},
      ],
    }, '0.3.0', ext: ios ? '.ipa' : '.apk', requirePackage: ios);
    expect(r.release!.packageUrl, ios ? 'https://example.com/a.ipa' : 'https://example.com/a.apk');

    await pump(tester, Builder(builder: (context) => CupertinoButton(onPressed: () => showIosUpdateDialog(context, r), child: const Text('open'))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 v0.4.0'), findsOneWidget);
    expect(find.textContaining(ios ? '安装包 7.4 MB' : '安装包 18.4 MB'), findsOneWidget);
    expect(find.textContaining('• 省流画质'), findsOneWidget);

    await tester.tap(find.text('跳过此版本'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.skipVersion, '0.4.0');
    expect(find.text('发现新版本 v0.4.0'), findsNothing);
  });

  uiTest('我的：母项列表，阅读器与外观入口、关于里的版本号', (tester) async {
    await pump(tester, const IosMinePage());
    await tester.pump(const Duration(milliseconds: 50));
    // 设置页是「母项 → 子项」：一屏只列入口，深层开关不铺在这里。
    expect(find.text('阅读器'), findsOneWidget);
    expect(find.text('外观'), findsOneWidget);
    expect(find.text('数据管理'), findsOneWidget);
    expect(find.text('关于 栞间'), findsOneWidget);
    expect(find.text('阅读设置'), findsNothing);
    expect(find.text('跟随系统'), findsNothing);

    await tester.tap(find.text('阅读器'));
    await tester.pumpAndSettle();
    // 阅读方式把「单页横/纵 × 正反 + 条漫」合成一个选项，不再单列「翻页方向」。
    expect(find.text('阅读方式'), findsOneWidget);
    expect(find.text('手势分区'), findsOneWidget);
    expect(find.text('纸白 · 19 磅'), findsOneWidget);
    await tester.tap(find.text('阅读方式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('条漫 · 无缝').last);
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.mangaScroll, isTrue);
    expect(ReaderPrefs.instance.mangaMode, 4);
  });

  uiTest('阅读器设置：条漫留白和 Kindle 分区可以从我的页面打开', (tester) async {
    ReaderPrefs.instance.mangaMode = 5;
    ReaderPrefs.instance.mangaArea = 5;
    await pump(tester, const IosReadingSettingsPage());
    expect(find.text('条漫 · 留白'), findsOneWidget);
    expect(find.text('Kindle'), findsOneWidget);
    await tester.tap(find.text('手势分区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('边缘').last);
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.mangaArea, 4);
  });

  uiTest('我的：仅诊断构建允许查看无书名的性能摘要', (tester) async {
    LibraryStore.instance.put(manga('private-title'));
    await pump(tester, const IosMinePage());
    final entry = find.text('阅读性能');
    expect(entry, readerDiagnostics ? findsOneWidget : findsNothing);
    if (!readerDiagnostics) return;
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.textContaining('提交给存储插件'), findsOneWidget);
    expect(find.textContaining('private-title'), findsNothing);
    expect(find.text('复制报告'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('复制报告'), findsNothing);
  });

  // 版本号是 PackageInfo → UpdateService.currentVersion() 读回来的，这条链路
  // 以前没有断言：mock 的 version 字段换了、或者版本号渲染位置挪了，测试也不会红。
  // 单独一条用例，因为返回钮是自绘的 GlassButton，没法在同一个页面树里回来。
  uiTest('我的：关于里的版本号', (tester) async {
    await pump(tester, const IosMinePage());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('关于 栞间'));
    await tester.pumpAndSettle();
    expect(find.text('关于 栞间'), findsOneWidget);
    expect(find.textContaining('当前 v0.3.0'), findsOneWidget);
  });

  uiTest('账号同步：未登录显示登录表单，填好账号密码才能登录', (tester) async {
    await pump(tester, const IosAccountPage());
    expect(find.text('拷贝漫画账号'), findsOneWidget);
    expect(find.text('登录并同步'), findsOneWidget);
    expect(find.textContaining('不保存在本机'), findsOneWidget);
    final fields = find.byType(CupertinoTextField);
    expect(fields, findsNWidgets(2));
    expect(tester.widget<CupertinoTextField>(fields.last).obscureText, isTrue);

    // 没填密码时按钮不可用。
    await tester.enterText(fields.first, 'reader');
    await tester.pump();
    await tester.tap(find.text('登录并同步'));
    await tester.pump();
    expect(AccountService.instance.busy, isFalse);
    expect(AccountService.instance.loggedIn, isFalse);
  });

  uiTest('外观设置：深色模式整体切换，减少透明度，封面效果默认关闭', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const IosApp());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();

    // 第一个开关是「减少透明度」；封面效果是第二个，默认关闭。
    expect(ReaderPrefs.instance.coverFrame, isFalse);
    await tester.tap(find.byType(AppSwitch).first);
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.reduceTransparency, isTrue);
    expect(GlassScope.reduce.value, isTrue);

    await tester.tap(find.text('自定义封面效果'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.coverFrame, isTrue);
    await tester.tap(find.text('自定义封面效果'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.coverFrame, isFalse);

    await tester.tap(find.text('深色模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色').last);
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.appearance, 2);
    expect(IosColors.isDark, isTrue);
    // 切换后当前页面还在，背景已经换成深色。
    expect(find.text('跟随系统'), findsOneWidget);
    expect(tester.widget<Scaffold>(find.byType(Scaffold).last).backgroundColor, IosColors.dBg);

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(IosColors.isDark, isFalse);
  });

  ScrollPosition novelPosition(WidgetTester tester) => tester.widget<ListView>(
    find.descendant(of: find.byType(NovelBody), matching: find.byType(ListView)),
  ).controller!.position;

  uiTest('小说：滚动停下保存进度，连续滚动不重建整章', (tester) async {
    ReaderPrefs.instance.novelPaged = false;
    await pump(tester, const IosNovelPage());
    final position = novelPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    final paragraph = find.text(SampleNovel.chapters.first.paragraphs.first);
    final original = tester.widget<Text>(paragraph);
    final gesture = await tester.startGesture(tester.getCenter(find.byType(NovelBody)));
    await gesture.moveBy(const Offset(0, -50));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pumpAndSettle();
    final ratio = position.pixels / position.maxScrollExtent;
    expect(ratio, inExclusiveRange(0, 1));
    expect(LibraryStore.instance.entry(SampleNovel.id)?.progress, closeTo(ratio, .001));
    expect(tester.widget<Text>(paragraph), same(original));
    await tester.pumpWidget(const SizedBox.shrink());
    await initStores();
    expect(LibraryStore.instance.entry(SampleNovel.id)?.progress, closeTo(ratio, .001));
  });

  uiTest('小说：滚动模式恢复上次位置，换章归零', (tester) async {
    ReaderPrefs.instance.novelPaged = false;
    LibraryStore.instance.put(SampleNovel.createEntry()
      ..chapterUuid = 'c0'
      ..progress = .65);
    await pump(tester, const IosNovelPage());
    await tester.pumpAndSettle();
    final position = novelPosition(tester);
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.pixels, closeTo(position.maxScrollExtent * .65, 1));
    await tester.scrollUntilVisible(find.textContaining('下一章 · '), 250, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('下一章 · '));
    await tester.pumpAndSettle();
    expect(LibraryStore.instance.entry(SampleNovel.id)?.chapterUuid, 'c1');
    expect(novelPosition(tester).pixels, 0);
  });

  uiTest('小说：切回分页再调整字号，续读位置不跳回开头', (tester) async {
    final prefs = ReaderPrefs.instance;
    prefs.novelPaged = false;
    await pump(tester, const IosNovelPage());
    await tester.pumpAndSettle();
    final position = novelPosition(tester);
    position.jumpTo(position.maxScrollExtent * .8);
    await tester.pumpAndSettle();
    prefs.novelPaged = true;
    await tester.pumpAndSettle();
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(controller.page, greaterThan(0));
    prefs.fontSize += 2;
    await tester.pumpAndSettle();
    expect(controller.page, greaterThan(0));
  });

  uiTest('小说：阅读外观 → 字体与排版', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, c) => GlassScope(reduce: GlassScope.reduce, child: c!),
      home: const IosNovelPage(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('雨停之前'), findsWidgets);
    expect(find.text('1  /  1'), findsNothing);

    await tester.tap(find.text('阅读设置'));
    await tester.pumpAndSettle();
    expect(find.text('阅读外观'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('暖纸'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.theme, 1);

    expect(find.byType(AppSwitch), findsNothing);

    await tester.tap(find.text('字体与排版'));
    await tester.pumpAndSettle();
    expect(find.text('阅读字体'), findsOneWidget);
    await tester.tap(find.text('黑体'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.font, 1);
    await tester.tap(find.text('恢复默认排版'));
    await tester.pumpAndSettle();
    expect(ReaderPrefs.instance.font, 0);
    expect(ReaderPrefs.instance.lineHeight, 1.85);
  });
}
