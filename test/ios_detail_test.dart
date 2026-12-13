import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' show ProgressiveBlur, ProgressiveBlurDirection;
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/models.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_detail.dart';
import 'package:pastemangax/ios/ios_discover.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/ui/widgets.dart' show CoverImage, SampleCover;
import 'package:shared_preferences/shared_preferences.dart';

class _DetailAdapter implements HttpClientAdapter {
  final ready = Completer<void>();
  int detailRequests = 0;
  int catalogRequests = 0;
  static const comic = {'name': '远山来信', 'path_word': 'letters', 'cover': 'sample:远山来信', 'brief': '写给远山的信'};

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final path = options.uri.path;
    if (path == '/api/v3/comic2/letters') {
      detailRequests++;
      await ready.future;
    }
    if (path.endsWith('/chapters')) catalogRequests++;
    final results = switch (path) {
      '/api/v3/comics' => {'list': [], 'total': 0},
      '/api/v3/ranks' => {'list': [{'sort': 1, 'comic': comic}], 'total': 1},
      '/api/v3/comic2/letters' => {
        'comic': comic,
        'groups': {'default': {'name': '单话', 'count': 20}},
      },
      '/api/v3/comic/letters/group/default/chapters' => {
        'list': [for (var index = 0; index < 20; index++) {'uuid': 'id$index', 'name': '第${index + 1}话', 'index': index}],
        'total': 20,
      },
      _ => throw StateError(path),
    };
    return ResponseBody.fromString(jsonEncode({'results': results}), 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
  });

  testWidgets('发现榜单进入详情：加载完成及续读栏显隐后仍可滚动和返回', (tester) async {
    final adapter = _DetailAdapter();
    MangaApi.instance.adapter = adapter;
    tester.view.physicalSize = const Size(1320, 2868);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 186, bottom: 102);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: const Scaffold(body: IosDiscoverPage())));
    await tester.pumpAndSettle();
    await tester.tap(find.text('远山来信'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final scroll = find.descendant(of: find.byType(IosDetailPage), matching: find.byType(CustomScrollView));
    const screen = Size(440, 956);
    expect(tester.getSize(scroll), screen);

    adapter.ready.complete();
    await tester.pumpAndSettle();
    expect(tester.getSize(scroll), screen);
    expect(find.text('第1话').hitTestable(), findsOneWidget);
    expect(find.text('还没有开始读'), findsNothing);

    await tester.drag(scroll, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(find.text('还没有开始读'), findsOneWidget);
    expect(tester.getSize(scroll), screen);
    await tester.drag(scroll, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('还没有开始读'), findsNothing);
    expect(tester.getSize(scroll), screen);
    await tester.tap(find.bySemanticsLabel('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(IosDetailPage), findsNothing);
    expect(find.text('远山来信').hitTestable(), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.android}));

  testWidgets('详情跨越双栏断点：简介与目录独立滚动，缩放保留章节、排序和展开状态', (tester) async {
    final adapter = _DetailAdapter()..ready.complete();
    MangaApi.instance.adapter = adapter;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: IosDetailPage(comic: ComicBrief.fromJson(_DetailAdapter.comic)),
    ));
    await tester.pumpAndSettle();
    final scroll = find.byType(CustomScrollView);
    final cover = find.byType(Hero);
    final initialCover = tester.getRect(cover);
    expect(initialCover.right, lessThan(tester.getTopLeft(scroll).dx));
    await tester.tap(find.text('展开'));
    await tester.tap(find.text('升序'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('第20话')).dy, lessThan(tester.getTopLeft(find.text('第19话')).dy));
    await tester.drag(scroll, const Offset(0, -360));
    await tester.pumpAndSettle();
    expect(tester.getRect(cover), initialCover);
    expect(find.text('还没有开始读'), findsNothing);
    final chapter = find.text('第12话').hitTestable();
    final initialTop = tester.getTopLeft(chapter).dy;

    for (final width in [480.0, 840.0, 839.0, 1280.0]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(chapter).dy, closeTo(initialTop, 24));
      expect(find.text('还没有开始读'), width >= 840 ? findsNothing : findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await tester.drag(scroll, const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(find.text('降序').hitTestable(), findsOneWidget);
    expect(find.text('收起').hitTestable(), findsOneWidget);
    expect(adapter.detailRequests, 1);
    expect(adapter.catalogRequests, 1);
  });

  testWidgets('详情页：只柔焦封面背景，上下边缘模糊与背景柔焦都遵循减少透明度和高对比度', (tester) async {
    MangaApi.instance.adapter = _DetailAdapter()..ready.complete();
    final reduce = ValueNotifier(false);
    addTearDown(reduce.dispose);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => GlassScope(reduce: reduce, child: child!),
      home: IosDetailPage(comic: ComicBrief.fromJson(_DetailAdapter.comic)),
    ));
    await tester.pumpAndSettle();

    void checkBlur({required bool enabled}) {
      final filtered = find.byType(ImageFiltered);
      expect(find.descendant(of: filtered, matching: find.byType(SampleCover)), enabled ? findsOneWidget : findsNothing);
      expect(find.descendant(of: filtered, matching: find.byType(CoverImage)), findsNothing);
      expect(find.descendant(of: find.byType(Hero), matching: find.byType(SampleCover)), findsOneWidget);
      final directions = tester.widgetList<ProgressiveBlur>(find.byType(ProgressiveBlur)).map((blur) => blur.direction);
      expect(directions, enabled ? [ProgressiveBlurDirection.topToBottom, ProgressiveBlurDirection.bottomToTop] : isEmpty);
    }

    checkBlur(enabled: true);
    reduce.value = true;
    await tester.pumpAndSettle();
    checkBlur(enabled: false);
    reduce.value = false;
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(highContrast: true);
    await tester.pumpAndSettle();
    checkBlur(enabled: false);
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pumpAndSettle();
    checkBlur(enabled: true);
  });
}
