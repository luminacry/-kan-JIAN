import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/reader/page_fit.dart';
import 'package:pastemangax/reader/reader_controller.dart';
import 'package:pastemangax/reader/reader_navigation.dart';
import 'package:pastemangax/reader/reader_view.dart';
import 'package:pastemangax/reader/reading_mode.dart';

class _Chapters implements HttpClientAdapter {
  late final first = Completer<void>();
  int firstRequests = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final chapter = options.uri.pathSegments.last;
    if (chapter == 'first') {
      firstRequests++;
      await first.future;
    }
    final result = {
      'uuid': chapter,
      'name': chapter,
      if (chapter == 'first') 'next': 'second',
      if (chapter == 'second') 'prev': 'first',
      'contents': [for (var index = 0; index < 100; index++) {'url': 'https://reader.invalid/$chapter/$index.jpg'}],
    };
    return ResponseBody.fromString(jsonEncode({'results': {'chapter': result}}), 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late ReaderController controller;
  late _Chapters chapters;
  double? imageHeight;
  const center = Offset(200, 400);

  setUp(() {
    imageHeight = null;
    chapters = _Chapters();
    MangaApi.instance.adapter = chapters;
    controller = ReaderController(pathWord: 'comic', group: 'default');
  });
  tearDown(() => controller.dispose());

  Future<void> open(WidgetTester tester, String chapter, int page) async {
    unawaited(controller.open(chapter, page: page));
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.current?.isLoaded, isTrue, reason: controller.error);
  }

  Future<void> render(WidgetTester tester, ReadingMode mode, {Size? window, PageFit fit = PageFit.auto, VoidCallback? onMenu}) async {
    tester.view.physicalSize = window ?? const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 8)),
        child: child!,
      ),
      home: ReaderView(
        controller: controller,
        mode: mode,
        fit: fit,
        onMenu: onMenu,
        navigation: ReaderNavigation(mode: mode, area: 1),
        pageBuilder: (_, page) {
          final key = ValueKey('${page.chapter.uuid}/${page.index}');
          if (window == null) return SizedBox(key: key, height: imageHeight ?? 520 + (page.index % 4) * 40);
          return LayoutBuilder(builder: (_, bounds) => SizedBox(key: key, height: bounds.maxWidth * 1.5));
        },
        transitionBuilder: (_, transition) => const SizedBox(height: 600),
      ),
    ));
    await tester.pumpAndSettle();
  }

  void check(WidgetTester tester, int index, [String chapter = 'single']) {
    final page = find.byKey(ValueKey('$chapter/$index'));
    expect(page, findsOneWidget);
    expect(tester.getRect(page).contains(center), isTrue, reason: '$chapter/$index 应在屏幕中央');
    expect(controller.current?.uuid, chapter);
    expect(controller.pageIndex, index);
    expect(controller.pageNotifier.value, index);
  }

  for (final mode in ReadingMode.values) {
    testWidgets('${mode.label}：平板旋转与分屏后保留当前页和图内位置', (tester) async {
      const portrait = Size(800, 1280);
      await open(tester, 'single', 6);
      await render(tester, mode, window: portrait);
      final shift = mode.reversed || mode.gap ? -5 : 5;
      final target = 6 + shift;
      final fraction = mode.continuous ? .55 : .15;
      if (mode.stacked) {
        final height = portrait.width * 1.5;
        final extent = height + (mode.gap ? 8 : 0);
        final anchor = mode.continuous ? portrait.height / 2 : 0;
        tester.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!.jumpTo(shift * extent + height * fraction - anchor);
      } else {
        tester.widget<PageView>(find.byType(PageView)).controller!.jumpToPage(target);
      }
      await tester.pumpAndSettle();
      for (final size in [portrait, const Size(1280, 800), const Size(480, 800), const Size(480, 640), portrait]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(controller.pageIndex, target);
        expect(controller.pageNotifier.value, target);
        final rect = tester.getRect(find.byKey(ValueKey('single/$target')));
        if (mode.stacked) {
          final width = size.width.clamp(0.0, 840.0);
          expect(rect.width, width);
          expect(rect.center.dx, size.width / 2);
          expect(rect.height, closeTo(width * 1.5, .01));
          final anchor = mode.continuous ? size.height / 2 : 0;
          final offset = mode.reversed ? rect.bottom - size.height : anchor - rect.top;
          expect(offset / rect.height, closeTo(fraction, .001));
        } else {
          expect(rect, Offset.zero & size);
        }
      }
    });

    testWidgets('${mode.label}：远页恢复、双向跳页、连续拖动只保留最后位置', (tester) async {
      await open(tester, 'single', 86);
      await render(tester, mode);
      check(tester, 86);
      controller.jumpTo(1);
      await tester.pumpAndSettle();
      check(tester, 1);
      controller.jumpTo(93);
      await tester.pump();
      controller.jumpTo(40);
      controller.jumpTo(6);
      await tester.pumpAndSettle();
      check(tester, 6);
    });

    testWidgets('${mode.label}：自适应点按前进、后退与滑动方向一致', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final delta = (mode.isVertical ? const Offset(0, 230) : const Offset(140, 0)) * (mode.reversed ? -1.0 : 1.0);
      await tester.tapAt(center + delta);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      check(tester, 7);
      await tester.tapAt(center - delta);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      check(tester, 6);
      await tester.timedDragFrom(center + delta, -delta * 2, const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      check(tester, 7);
    });
  }

  testWidgets('条漫：自动限宽不缩小点击范围，显式适应宽度仍铺满平板', (tester) async {
    const window = Size(1280, 800);
    var menus = 0;
    await open(tester, 'single', 6);
    await render(tester, ReadingMode.webtoon, window: window, onMenu: () => menus++);
    final page = find.byKey(const ValueKey('single/6'));
    expect(tester.getRect(page).width, 840);
    await tester.tapAt(const Offset(30, 400));
    await tester.pumpAndSettle();
    expect(menus, 1);
    await render(tester, ReadingMode.webtoon, window: window, fit: PageFit.width);
    expect(tester.getRect(page).width, window.width);
    expect(controller.pageIndex, 6);
  });

  for (final mode in [ReadingMode.leftToRight, ReadingMode.verticalReversed, ReadingMode.webtoon]) {
    testWidgets('${mode.label}：前话预载不顶走当前页，手动切话能落在指定页', (tester) async {
      await open(tester, 'second', 2);
      await render(tester, mode);
      check(tester, 2, 'second');
      chapters.first.complete();
      await tester.pumpAndSettle();
      expect(controller.previous?.isLoaded, isTrue);
      check(tester, 2, 'second');
      await open(tester, 'first', 0);
      await tester.pumpAndSettle();
      check(tester, 0, 'first');
      await open(tester, 'second', 8);
      await tester.pumpAndSettle();
      check(tester, 8, 'second');
    });
  }

  for (final mode in [ReadingMode.leftToRight, ReadingMode.rightToLeft]) {
    testWidgets('${mode.label}：间隔 520ms 连点八次不漏翻，反向连点逐页返回', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final forward = Offset(mode.reversed ? -140 : 140, 0);
      for (final direction in [1, -1]) {
        for (var count = 0; count < 8; count++) {
          final gesture = await tester.startGesture(center + forward * direction.toDouble());
          await tester.pump(const Duration(milliseconds: 32));
          await gesture.up();
          await tester.pump(const Duration(milliseconds: 304));
          await tester.pump(const Duration(milliseconds: 184));
          expect(controller.pageIndex, direction == 1 ? 7 + count : 13 - count);
        }
        await tester.pumpAndSettle();
        check(tester, direction == 1 ? 14 : 6);
      }
    });

    testWidgets('${mode.label}：前一页尚未滑过半屏就再点，仍以前次目标为准', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final forward = center + Offset(mode.reversed ? -140 : 140, 0);
      for (final elapsed in [32, 0]) {
        final start = controller.pageIndex;
        await tester.tapAt(forward);
        await tester.pump(const Duration(milliseconds: 304));
        await tester.pump(Duration(milliseconds: elapsed));
        await tester.tapAt(forward);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pumpAndSettle();
        check(tester, start + 2);
      }
    });

    testWidgets('${mode.label}：菜单或取消手势中断翻页，下一次点按不跳页', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final forward = center + Offset(mode.reversed ? -140 : 140, 0);
      for (final cancel in [false, true]) {
        final start = controller.pageIndex;
        await tester.tapAt(forward);
        await tester.pump(const Duration(milliseconds: 304));
        await tester.pump(const Duration(milliseconds: 32));
        final gesture = await tester.startGesture(center);
        await tester.pump(const Duration(milliseconds: 32));
        if (cancel) {
          await gesture.cancel();
        } else {
          await gesture.up();
        }
        await tester.pumpAndSettle();
        check(tester, start);
        await tester.tapAt(forward);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        check(tester, start + 1);
      }
    });

    testWidgets('${mode.label}：前话预载完成不会中断已经开始的翻页', (tester) async {
      await open(tester, 'second', 2);
      await render(tester, mode);
      final forward = center + Offset(mode.reversed ? -140 : 140, 0);
      await tester.tapAt(forward);
      await tester.pump(const Duration(milliseconds: 304));
      await tester.pump(const Duration(milliseconds: 32));
      chapters.first.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      expect(controller.previous?.isLoaded, isTrue);
      await tester.pumpAndSettle();
      check(tester, 3, 'second');
      await tester.tapAt(forward);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      check(tester, 4, 'second');
    });

    testWidgets('${mode.label}：跨话连点双向接续，手动跳页取消旧点按', (tester) async {
      chapters.first.complete();
      await open(tester, 'first', 98);
      await render(tester, mode);
      expect(controller.next?.isLoaded, isTrue);
      final forward = Offset(mode.reversed ? -140 : 140, 0);
      for (final direction in [forward, -forward]) {
        for (var count = 0; count < 2; count++) {
          await tester.tapAt(center + direction);
          await tester.pump(const Duration(milliseconds: 304));
          await tester.pump(const Duration(milliseconds: 184));
        }
        await tester.pumpAndSettle();
        if (direction == forward) {
          check(tester, 0, 'second');
        } else {
          check(tester, 98, 'first');
        }
      }
      await tester.tapAt(center + forward);
      await tester.pump(const Duration(milliseconds: 100));
      controller.jumpTo(20);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      check(tester, 20, 'first');
    });

    testWidgets('${mode.label}：边缘双击缩放，不触发翻页', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final forward = center + Offset(mode.reversed ? -140 : 140, 0);
      await tester.tapAt(forward);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(forward);
      await tester.pumpAndSettle();
      final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
      expect(viewer.transformationController!.value.getMaxScaleOnAxis(), greaterThan(2));
      check(tester, 6);
    });

    testWidgets('${mode.label}：平板双击放大后缩至分屏，当前页完整可见且可翻页', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode, window: const Size(1280, 800));
      final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
      const point = Offset(1000, 350);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      final page = find.byKey(const ValueKey('single/6'));
      expect(tester.getTopLeft(page).dx, closeTo(-1500, .01));

      const split = Size(480, 800);
      tester.view.physicalSize = split;
      await tester.pumpAndSettle();
      expect(tester.widget<PageView>(find.byType(PageView)).controller, same(pager));
      expect(pager.page, 6);
      expect(tester.getRect(page), Offset.zero & split);
      check(tester, 6);
      await tester.tapAt(Offset(mode.reversed ? 60 : 420, 400));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      check(tester, 7);
    });

    testWidgets('${mode.label}：快速单指滑动不被缩放控件吞掉', (tester) async {
      await open(tester, 'single', 6);
      await render(tester, mode);
      final direction = mode.reversed ? -1.0 : 1.0;
      final gesture = await tester.startGesture(center + Offset(140 * direction, 0));
      for (var step = 0; step < 14; step++) {
        await gesture.moveBy(Offset(-20 * direction, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      check(tester, 7);
    });
  }

  for (final mode in [ReadingMode.vertical, ReadingMode.verticalReversed]) {
    testWidgets('${mode.label}：一屏多张跨页图时，点按逐张前进和后退', (tester) async {
      imageHeight = 240;
      await open(tester, 'single', 6);
      await render(tester, mode);
      final delta = Offset(0, mode.reversed ? -230 : 230);
      for (final target in [7, 8, 7, 6, 5, 6]) {
        await tester.tapAt(target > controller.pageIndex ? center + delta : center - delta);
        await tester.pumpAndSettle();
        expect(controller.pageIndex, target);
        final page = tester.getRect(find.byKey(ValueKey('single/$target')));
        expect(mode.reversed ? page.bottom : page.top, closeTo(mode.reversed ? 800 : 0, .01));
      }
    });

    testWidgets('${mode.label}：短页点按一次只翻一页', (tester) async {
      imageHeight = 440;
      await open(tester, 'single', 6);
      await render(tester, mode);
      final delta = Offset(0, mode.reversed ? -230 : 230);
      await tester.tapAt(center + delta);
      await tester.pumpAndSettle();
      check(tester, 7);
      await tester.tapAt(center - delta);
      await tester.pumpAndSettle();
      check(tester, 6);
    });
  }

  testWidgets('横向翻页：双指缩放和放大后平移不翻页，双击恢复', (tester) async {
    await open(tester, 'single', 6);
    await render(tester, ReadingMode.leftToRight);
    final transform = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer)).transformationController!;
    final left = await tester.startGesture(center - const Offset(50, 0));
    final right = await tester.startGesture(center + const Offset(50, 0));
    await tester.pump();
    for (var step = 0; step < 8; step++) {
      await left.moveBy(const Offset(-10, 0));
      await right.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), greaterThan(1.5));
    final previous = transform.value.getTranslation().x;
    await tester.timedDragFrom(center + const Offset(130, 0), const Offset(-260, 0), const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(transform.value.getTranslation().x, lessThan(previous));
    expect(controller.pageIndex, 6);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(transform.value.getMaxScaleOnAxis(), closeTo(1, .001));
    check(tester, 6);
  });

  testWidgets('切到预载中的章节后再次选页，只使用最后一次的位置', (tester) async {
    await open(tester, 'second', 2);
    await render(tester, ReadingMode.webtoon);
    unawaited(controller.open('first', page: 3));
    unawaited(controller.open('first', page: 8));
    await tester.pump();
    chapters.first.complete();
    await tester.pumpAndSettle();
    expect(chapters.firstRequests, 1);
    expect(controller.next?.uuid, 'second');
    check(tester, 8, 'first');
  });
}
