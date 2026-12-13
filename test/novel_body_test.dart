import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/ui/novel_body.dart';
import 'package:pastemangax/ui/novel_pages.dart';

const _padding = EdgeInsets.fromLTRB(28, 70, 28, 96);
const _header = NovelChapterHeader(
  label: '第一卷 · 第三章',
  title: '一场将从山的另一边席卷而来的雨',
  ink: Colors.black,
  muted: Colors.grey,
);

Future<void> _show(
  WidgetTester tester,
  Size window,
  List<Object> blocks, {
  bool paged = true,
  double scale = 1,
  VoidCallback? onTapCenter,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1600, 1280);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topRight,
        child: SizedBox.fromSize(
          size: window,
          child: MediaQuery(
            data: MediaQueryData(size: window, textScaler: TextScaler.linear(scale)),
            child: NovelBody(
              contentId: 'chapter',
              blocks: blocks,
              style: const TextStyle(fontSize: 19, height: 1.85, letterSpacing: .3),
              ink: Colors.black,
              muted: Colors.grey,
              padding: _padding,
              paged: paged,
              header: _header,
              onTapCenter: onTapCenter,
              imageBuilder: (url, width) => SizedBox(key: ValueKey(url), height: width * kNovelImageRatio, width: width),
            ),
          ),
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  final paragraphs = List.generate(240, (index) => '段落 $index');

  testWidgets('宽窗正文限宽居中，留白仍可点按、拖动，分区以实际窗口为准', (tester) async {
    var centerTaps = 0;
    await _show(tester, const Size(1280, 800), paragraphs, onTapCenter: () => centerTaps++);
    final bounds = tester.getRect(find.byType(NovelBody));
    final first = tester.getRect(find.text('段落 0'));
    expect(first.width, 700);
    expect(first.center.dx, bounds.center.dx);
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    await tester.tapAt(bounds.center);
    await tester.pumpAndSettle();
    expect(centerTaps, 1);
    expect(controller.page, 0);
    await tester.tapAt(bounds.centerRight - const Offset(10, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 1);
    await tester.tapAt(bounds.centerLeft + const Offset(10, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 0);
    await tester.dragFrom(bounds.centerRight - const Offset(10, 0), const Offset(-800, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 1);
  });

  testWidgets('旋转、分屏和放大系统字体后保留原文位置，反复切换不累计误差', (tester) async {
    const narrow = Size(480, 800);
    await _show(tester, narrow, paragraphs);
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    controller.jumpToPage(15);
    await tester.pumpAndSettle();
    final anchor = tester.widget<Text>(find.textContaining('段落 ').first).data!;
    for (final window in [const Size(1280, 800), const Size(800, 1280), const Size(390, 844), narrow]) {
      await _show(tester, window, paragraphs, scale: window.width == 390 ? 1.5 : 1);
      final bounds = tester.getRect(find.byType(NovelBody));
      final visible = tester.getRect(find.text(anchor));
      expect(visible.top, greaterThanOrEqualTo(bounds.top + _padding.top));
      expect(visible.bottom, lessThanOrEqualTo(bounds.bottom - _padding.bottom));
      expect(tester.takeException(), isNull);
    }
    expect(controller.page, 15);
    expect(tester.getSize(find.text(anchor)).width, narrow.width - _padding.horizontal);
  });

  testWidgets('横屏分页插图扣除首屏标题与安全区，横竖切换仍显示同张插图', (tester) async {
    const images = [NovelImageBlock('first'), NovelImageBlock('second'), NovelImageBlock('third')];
    await _show(tester, const Size(1280, 640), images, scale: 1.6);
    final header = tester.getRect(find.byType(NovelChapterHeader));
    final image = tester.getRect(find.byKey(const ValueKey('first')));
    expect(image.top, closeTo(header.bottom, .01));
    expect(image.bottom, closeTo(640 - _padding.bottom, .01));
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    controller.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(const ValueKey('second'))).height, 640 - _padding.vertical);
    await _show(tester, const Size(800, 1280), images);
    expect(controller.page, 1);
    expect(tester.getSize(find.byKey(const ValueKey('second'))).height, 700 * kNovelImageRatio);
  });

  testWidgets('同一窗口放大系统字体时重排正文，标题后最后一行仍完整可见', (tester) async {
    const size = Size(800, 600);
    await _show(tester, size, paragraphs);
    final originalCount = find.textContaining('段落 ').evaluate().length;
    await _show(tester, size, paragraphs, scale: 1.7);
    final visible = find.textContaining('段落 ');
    expect(visible.evaluate().length, inExclusiveRange(0, originalCount));
    expect(tester.getBottomLeft(visible.last).dy, lessThanOrEqualTo(size.height - _padding.bottom));
    final next = visible.evaluate().length;
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    controller.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(visible.first).data, '段落 $next');
    expect(tester.getBottomLeft(visible.last).dy, lessThanOrEqualTo(size.height - _padding.bottom));
  });

  testWidgets('标题独占一页时，缩放窗口区分标题与紧随其后的第一张插图', (tester) async {
    const images = [NovelImageBlock('first')];
    const compact = Size(1280, 300);
    await _show(tester, compact, images);
    final controller = tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(find.byType(NovelChapterHeader), findsOneWidget);
    expect(find.byKey(const ValueKey('first')), findsNothing);
    await _show(tester, const Size(1280, 310), images);
    expect(controller.page, 0);
    controller.jumpToPage(1);
    await tester.pumpAndSettle();
    await _show(tester, const Size(1280, 800), images);
    await _show(tester, compact, images);
    expect(controller.page, 1);
    expect(tester.getSize(find.byKey(const ValueKey('first'))).height, compact.height - _padding.vertical);
  });

  testWidgets('滚动模式图片保持比例，两侧可滚动，缩窗保留进度', (tester) async {
    final content = [const NovelImageBlock('art'), ...paragraphs];
    await _show(tester, const Size(1280, 640), content, paged: false);
    final image = tester.getRect(find.byKey(const ValueKey('art')));
    final bounds = tester.getRect(find.byType(NovelBody));
    expect(image.size, const Size(700, 700 * kNovelImageRatio));
    expect(image.center.dx, bounds.center.dx);
    final position = tester.widget<ListView>(find.byType(ListView)).controller!.position;
    await tester.dragFrom(bounds.centerRight - const Offset(10, 0), const Offset(0, -220));
    await tester.pumpAndSettle();
    final progress = position.pixels / position.maxScrollExtent;
    expect(progress, greaterThan(0));
    await _show(tester, const Size(480, 800), content, paged: false);
    expect(position.pixels, closeTo(position.maxScrollExtent * progress, 1));
  });
}
