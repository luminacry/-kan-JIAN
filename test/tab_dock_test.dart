import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/ui/tab_dock.dart';

void main() {
  const platforms = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  late ValueNotifier<int> selected;
  late ValueNotifier<double> pagePosition;
  late ValueNotifier<bool> pageDragging;
  late ValueNotifier<bool> reduced;
  final lens = find.byKey(const ValueKey('tab-dock-lens'));

  setUp(() {
    selected = ValueNotifier(0);
    pagePosition = ValueNotifier(0);
    pageDragging = ValueNotifier(false);
    reduced = ValueNotifier(false);
    IosColors.isDark = false;
  });

  tearDown(() {
    selected.dispose();
    pagePosition.dispose();
    pageDragging.dispose();
    reduced.dispose();
  });

  Future<void> mount(WidgetTester tester, {bool dark = false, bool hasUpdate = false}) async {
    IosColors.isDark = dark;
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final searchKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                height: 64,
                child: ListenableBuilder(
                  listenable: Listenable.merge([selected, reduced]),
                  builder: (context, _) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(disableAnimations: reduced.value),
                    child: ReaderTabDock(
                      selectedIndex: selected.value,
                      pagePosition: pagePosition,
                      pageDragging: pageDragging,
                      searchKey: searchKey,
                      hasUpdate: hasUpdate,
                      onSelected: (index) => selected.value = index,
                      onSearch: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (context) => Scaffold(
                            body: TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消搜索')),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('触下即反馈，松手提交，空闲停止动画', (tester) async {
    await mount(tester);
    final before = tester.getCenter(lens);
    final gesture = await tester.startGesture(tester.getCenter(find.text('我的')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(selected.value, 0);
    expect(tester.getCenter(lens).dx, greaterThan(before.dx + 20));
    await gesture.up();
    expect(selected.value, 2);
    await tester.pumpAndSettle();
    expect(tester.getCenter(lens).dx, closeTo(tester.getCenter(find.text('我的')).dx, .01));
    expect(tester.binding.transientCallbackCount, 0);
  }, variant: platforms);

  testWidgets('连续反向改选保留当前镜片位置，以最后一次为准', (tester) async {
    await mount(tester);
    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final inFlight = tester.getCenter(lens).dx;
    final gesture = await tester.startGesture(tester.getCenter(find.text('书架')));
    expect(tester.getCenter(lens).dx, closeTo(inFlight, .001));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected.value, 0);
    expect(tester.getCenter(lens).dx, closeTo(tester.getCenter(find.text('书架')).dx, .01));
    expect(tester.binding.transientCallbackCount, 0);
  }, variant: platforms);

  testWidgets('拖动跟手，取消不切页，越界松手吸附末项', (tester) async {
    await mount(tester);
    final start = tester.getCenter(find.text('书架'));
    final end = tester.getCenter(find.text('我的'));
    final cancelled = await tester.startGesture(start);
    await cancelled.moveTo(end);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(selected.value, 0);
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(selected.value, 0);
    expect(tester.getCenter(lens).dx, closeTo(start.dx, .01));
    final dragged = await tester.startGesture(start);
    await dragged.moveTo(end + const Offset(90, 0));
    await tester.pump();
    await dragged.up();
    await tester.pumpAndSettle();
    expect(selected.value, 2);
    expect(tester.getCenter(lens).dx, closeTo(end.dx, .01));
  }, variant: platforms);

  testWidgets('实际页面拖拽跟随；程序翻页不把镜片拉回', (tester) async {
    await mount(tester);
    pageDragging.value = true;
    pagePosition.value = .6;
    await tester.pumpAndSettle();
    final shelf = tester.getCenter(find.text('书架')).dx;
    final pitch = tester.getCenter(find.text('发现')).dx - shelf;
    expect(tester.getCenter(lens).dx, closeTo(shelf + pitch * .6, .01));
    selected.value = 1;
    pageDragging.value = false;
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的'));
    await tester.pump();
    pagePosition.value = .9;
    await tester.pumpAndSettle();
    expect(selected.value, 2);
    expect(tester.getCenter(lens).dx, closeTo(tester.getCenter(find.text('我的')).dx, .01));
  }, variant: platforms);

  testWidgets('搜索是独立动作，返回保留页签', (tester) async {
    await mount(tester);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消搜索'));
    await tester.pumpAndSettle();
    expect(selected.value, 2);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  }, variant: platforms);

  testWidgets('减少动态在中途立即归位，仍支持键盘和读屏', (tester) async {
    await mount(tester, dark: true, hasUpdate: true);
    await tester.tap(find.text('我的'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    reduced.value = true;
    await tester.pumpAndSettle();
    expect(tester.getCenter(lens).dx, closeTo(tester.getCenter(find.text('我的')).dx, .01));
    expect(find.bySemanticsLabel('书架，有更新'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(selected.value, 1);
    expect(tester.getCenter(lens).dx, closeTo(tester.getCenter(find.text('发现')).dx, .01));
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }, variant: platforms);
}
