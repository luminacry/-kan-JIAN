import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/reader_metrics.dart';
import '../core/store.dart';
import '../data/sample_novel.dart';
import '../ui/icons.dart';
import '../ui/motion.dart';
import '../ui/novel_body.dart';
import '../ui/novel_pages.dart';
import '../ui/tokens.dart' show WindowLayout;
import 'ios_catalog.dart';
import 'ios_theme.dart';

/// 纸张：纸白、暖纸、深色。对应偏好里的配色下标 0 / 1 / 3（旧版的雾绿按纸白显示）。
class _Paper {
  const _Paper(this.name, this.index, this.bg, this.ink, this.muted);

  final String name;
  final int index;
  final Color bg;
  final Color ink;
  final Color muted;

  bool get dark => index == 3;

  static const all = [
    _Paper('纸白', 0, Color(0xFFF3F2EE), Color(0xFF2A2B2F), Color(0xFF66676D)),
    _Paper('暖纸', 1, Color(0xFFEFE3CA), Color(0xFF4A3F31), Color(0xFF6E604B)),
    _Paper('深色', 3, Color(0xFF1B1C20), Color(0xFFDADAE0), Color(0xFFA6A7B0)),
  ];

  static _Paper of(int theme) => all.firstWhere((p) => p.index == theme, orElse: () => all.first);
}

TextStyle _bodyStyle(ReaderPrefs p, _Paper paper) {
  final base = p.font == 1 ? const TextStyle() : kIosSerif;
  return base.copyWith(fontSize: p.fontSize, height: p.lineHeight, color: paper.ink, letterSpacing: .3);
}

class IosNovelPage extends StatefulWidget {
  const IosNovelPage({super.key});

  @override
  State<IosNovelPage> createState() => _IosNovelPageState();
}

class _IosNovelPageState extends State<IosNovelPage> {
  final _p = ReaderPrefs.instance;
  final _store = LibraryStore.instance;
  final _bodyKey = GlobalKey<NovelBodyState>();
  int _chapter = 0;
  double _progress = 0;
  int _page = 1;
  int _pages = 1;
  bool _chrome = true;

  @override
  void initState() {
    super.initState();
    ReaderMetrics.enter();
    final e = _store.entry(SampleNovel.id);
    final saved = int.tryParse(e?.chapterUuid?.replaceFirst('c', '') ?? '');
    if (saved != null && saved < SampleNovel.chapters.length) {
      _chapter = saved;
      _progress = e!.progress;
    }
  }

  @override
  void dispose() {
    ReaderMetrics.exit();
    _p.flush();
    _store.flush();
    SystemChrome.setSystemUIOverlayStyle(pageChrome);
    super.dispose();
  }

  void _save() => _store.recordPosition(
    id: SampleNovel.id,
    create: SampleNovel.createEntry,
    chapterUuid: 'c$_chapter',
    chapterName: '${SampleNovel.chapterLabels[_chapter]} · ${SampleNovel.chapters[_chapter].title}',
    progress: _progress,
  );

  void _goChapter(int i) {
    if (i < 0 || i >= SampleNovel.chapters.length) return;
    setState(() {
      _chapter = i;
      _progress = 0;
      _page = 1;
      _pages = 1;
    });
    _save();
  }

  Future<void> _toc() async {
    final i = await showIosCatalog(
      context,
      sections: [
        NovelTocSection(
          name: '全部章节',
          entries: [for (var i = 0; i < SampleNovel.chapters.length; i++) NovelTocEntry(index: i, name: '${SampleNovel.chapterLabels[i]}  ${SampleNovel.chapters[i].title}')],
        ),
      ],
      currentIndex: _chapter,
      title: SampleNovel.title,
      bookmarkKey: SampleNovel.id,
    );
    if (i != null) _goChapter(i);
  }

  void _toggleBookmark() {
    final on = _p.toggleBookmark(SampleNovel.id, _chapter);
    setState(() {});
    HapticFeedback.selectionClick();
    showIosToast(context, on ? '已为本章添加书签' : '已取消本章书签', dark: _Paper.of(_p.theme).dark);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _p,
    builder: (context, _) {
      final paper = _Paper.of(_p.theme);
      SystemChrome.setSystemUIOverlayStyle(paper.dark ? kDarkChrome : kLightChrome);
      final ch = SampleNovel.chapters[_chapter];
      final style = _bodyStyle(_p, paper);
      final top = MediaQuery.paddingOf(context).top;
      final bottom = MediaQuery.paddingOf(context).bottom;
      final barInset = WindowLayout.readerBarInset(MediaQuery.sizeOf(context).width);
      final marked = _p.isBookmarked(SampleNovel.id, _chapter);
      return PopScope(
        onPopInvokedWithResult: (_, _) => _save(),
        child: Scaffold(
          backgroundColor: paper.bg,
          body: Stack(
            children: [
              Positioned.fill(
                child: NovelBody(
                  key: _bodyKey,
                  contentId: '${SampleNovel.id}:$_chapter',
                  blocks: [
                    for (final para in ch.paragraphs) para,
                    const NovelEndBlock(),
                  ],
                  style: style,
                  ink: paper.ink,
                  muted: paper.muted,
                  paged: _p.novelPaged,
                  padding: EdgeInsets.fromLTRB(28, top + 70, 28, bottom + 96),
                  initialProgress: _progress,
                  onProgress: (p, n, v) {
                    if (p == _page && n == _pages) {
                      if (_progress == v) return;
                      _progress = v;
                      _save();
                      return;
                    }
                    setState(() {
                      _page = p;
                      _pages = n;
                      _progress = v;
                    });
                  },
                  onTapCenter: () => setState(() => _chrome = !_chrome),
                  onTapRight: () {
                    if (_chapter >= SampleNovel.chapters.length - 1 || _page < _pages) return false;
                    _goChapter(_chapter + 1);
                    return true;
                  },
                  onTapLeft: () {
                    if (_chapter <= 0 || _page > 1) return false;
                    _goChapter(_chapter - 1);
                    return true;
                  },
                  header: NovelChapterHeader(label: SampleNovel.chapterLabels[_chapter], title: ch.title, ink: paper.ink, muted: paper.muted),
                  endCard: _chapter < SampleNovel.chapters.length - 1
                      ? TextAction(label: '下一章 · ${SampleNovel.chapters[_chapter + 1].title}', color: paper.ink, onTap: () => _goChapter(_chapter + 1))
                      : Text('— 全文完 —', style: TextStyle(fontSize: 13, color: paper.muted)),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: ValueListenableBuilder<double>(
                    valueListenable: _p.brightnessNotifier,
                    builder: (context, b, _) => ColoredBox(color: Colors.black.withValues(alpha: (1 - b) * .7)),
                  ),
                ),
              ),
              // 顶栏下面垫一层纸色渐隐，书名和按钮不直接压在正文上。
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: top + 76,
                child: ChromeReveal(
                  visible: _chrome,
                  dy: -8,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          stops: const [0, .72, 1],
                          colors: [paper.bg, paper.bg.withValues(alpha: .92), paper.bg.withValues(alpha: 0)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: top + 4,
                left: 16,
                right: 16,
                child: ChromeReveal(
                  visible: _chrome,
                  dy: -8,
                  child: Row(
                    children: [
                      GlassButton(icon: 'chevronLeft', label: '返回', dark: paper.dark, onTap: () => Navigator.maybePop(context)),
                      Expanded(
                        child: Text(
                          SampleNovel.title,
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: paper.ink),
                        ),
                      ),
                      GlassButton(icon: marked ? 'bookmarkFilled' : 'bookmark', label: marked ? '取消书签' : '添加书签', dark: paper.dark, color: marked ? IosColors.accent : null, onTap: _toggleBookmark),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: barInset,
                right: barInset,
                bottom: (bottom > 0 ? bottom - 4 : 16),
                child: ChromeReveal(
                  visible: _chrome,
                  dy: 8,
                  child: Glass(
                    dark: paper.dark,
                    radius: 30,
                    child: SizedBox(
                      height: 60,
                      child: Row(
                        children: [
                          Expanded(child: _barButton('list', '目录', paper, _toc)),
                          NovelPageLabel(page: _page, pages: _pages, color: paper.ink),
                          Expanded(
                            child: _barButton('settings', '阅读设置', paper, () {
                              showNovelAppearance(context);
                            }),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _barButton(String icon, String label, _Paper paper, VoidCallback onTap) => Pressable(
    onTap: onTap,
    child: SizedBox(
      height: 60,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AppIcon(icon, size: 18, color: paper.ink, stroke: 1.7),
          const SizedBox(width: 8),
          Text(label, style: TextStyle(fontSize: 15, color: paper.ink)),
        ],
      ),
    ),
  );
}

/// 纸张名称，「阅读设置」里显示当前值用。
String novelPaperName(int theme) => _Paper.of(theme).name;

/// 纸张配色。真实轻小说页（[IosWenkuNovelPage]）复用同一套，保证两处一致。
({Color bg, Color ink, Color muted, bool dark}) novelPaperColors(int theme) {
  final paper = _Paper.of(theme);
  return (bg: paper.bg, ink: paper.ink, muted: paper.muted, dark: paper.dark);
}

/// 正文排版：字号、行距、字色都取自「阅读设置」。
TextStyle novelBodyStyle(ReaderPrefs prefs) => _bodyStyle(prefs, _Paper.of(prefs.theme));

/// 打开阅读外观面板：小说页和「阅读设置 → 纸张与排版」共用。
Future<void> showNovelAppearance(BuildContext context) => showAppSheet<void>(context, (_) => const _AppearanceSheet());

/// 阅读外观（一级）→ 字体与排版（二级），同一个面板内切换。
class _AppearanceSheet extends StatefulWidget {
  const _AppearanceSheet();

  @override
  State<_AppearanceSheet> createState() => _AppearanceSheetState();
}

class _AppearanceSheetState extends State<_AppearanceSheet> {
  final _p = ReaderPrefs.instance;
  bool _typography = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_p, GlassScope.reduce]),
    builder: (context, _) => Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, MediaQuery.paddingOf(context).bottom + 8),
      child: Glass(
        radius: 32,
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 5,
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(color: const Color(0x33000000), borderRadius: BorderRadius.circular(3)),
              ),
            ),
            // 层级切换：下一级从右侧 24px 归位、返回从左侧归位（260ms），旧内容很快淡出不叠影；
            // 面板高度连续调整（280ms）。
            AnimatedSize(
              duration: Motion.of(context, 280),
              curve: Motion.ease,
              alignment: Alignment.bottomCenter,
              child: AnimatedSwitcher(
                duration: Motion.of(context, 260),
                layoutBuilder: (current, previous) => Stack(
                  alignment: Alignment.topCenter,
                  children: [
                    for (final p in previous) Positioned(top: 0, left: 0, right: 0, child: p),
                    ?current,
                  ],
                ),
                transitionBuilder: (child, a) {
                  final incoming = child.key == ValueKey(_typography ? 'typography' : 'appearance');
                  if (!incoming) {
                    return FadeTransition(
                      opacity: CurvedAnimation(parent: a, curve: const Interval(.6, 1)),
                      child: child,
                    );
                  }
                  final dx = _typography ? 24.0 : -24.0;
                  return AnimatedBuilder(
                    animation: a,
                    child: child,
                    builder: (_, c) {
                      final p = Motion.ease.transform(a.value);
                      return Opacity(
                        opacity: .3 + .7 * p,
                        child: Transform.translate(offset: Offset(dx * (1 - p), 0), child: c),
                      );
                    },
                  );
                },
                child: _typography ? _typographyPage() : _appearancePage(),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _header(String title, {bool back = false}) => Row(
    children: [
      if (back) ...[GlassButton(icon: 'chevronLeft', label: '返回阅读外观', onTap: () => setState(() => _typography = false)), const SizedBox(width: 10)],
      Text(
        title,
        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: IosColors.ink),
      ),
      const Spacer(),
      TextAction(label: '完成', onTap: () => Navigator.pop(context)),
    ],
  );

  Widget _card(List<Widget> children) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    decoration: BoxDecoration(color: IosColors.surface, borderRadius: BorderRadius.circular(18)),
    child: Column(children: children),
  );

  Widget _appearancePage() {
    final fontName = _p.font == 1 ? '黑体' : '宋体';
    return Column(
      key: const ValueKey('appearance'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('阅读外观'),
        Padding(
          padding: EdgeInsets.fromLTRB(4, 14, 4, 8),
          child: Text('纸张', style: TextStyle(fontSize: 13, color: IosColors.muted)),
        ),
        Row(
          children: [
            for (final paper in _Paper.all) ...[
              if (paper != _Paper.all.first) const SizedBox(width: 10),
              Expanded(
                child: Pressable(
                  haptic: true,
                  semanticLabel: paper.name,
                  onTap: () => _p.theme = paper.index,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    height: 86,
                    decoration: BoxDecoration(
                      color: paper.bg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: _Paper.of(_p.theme) == paper ? IosColors.accent : const Color(0x14000000), width: _Paper.of(_p.theme) == paper ? 2 : 1),
                    ),
                    child: Stack(
                      children: [
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('文', style: kIosSerif.copyWith(fontSize: 24, color: paper.ink)),
                              const SizedBox(height: 4),
                              Text(paper.name, style: TextStyle(fontSize: 12, color: paper.muted)),
                            ],
                          ),
                        ),
                        if (_Paper.of(_p.theme) == paper) Positioned(top: 8, right: 8, child: AppIcon('check', size: 14, color: IosColors.accent, stroke: 2.4)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        _card([
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Row(
              children: [
                Text('翻页方式', style: TextStyle(fontSize: 15, color: IosColors.ink)),
                const Spacer(),
                SizedBox(
                  width: 168,
                  child: IosSegmented(
                    options: const ['左右翻页', '上下滚动'],
                    selected: _p.novelPaged ? 0 : 1,
                    onChanged: (i) => _p.novelPaged = i == 0,
                  ),
                ),
              ],
            ),
          ),
        ]),
        const SizedBox(height: 14),
        Pressable(
          onTap: () => setState(() => _typography = true),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(color: IosColors.surface, borderRadius: BorderRadius.circular(18)),
            child: Row(
              children: [
                AppIcon('type', size: 22, color: IosColors.ink),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('字体与排版', style: TextStyle(fontSize: 17, color: IosColors.ink)),
                      const SizedBox(height: 2),
                      Text('$fontName · ${_p.fontSize.round()} 磅', style: TextStyle(fontSize: 13, color: IosColors.muted)),
                    ],
                  ),
                ),
                AppIcon('right', size: 14, color: IosColors.muted, stroke: 2),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        _card([
          ValueListenableBuilder<double>(
            valueListenable: _p.brightnessNotifier,
            builder: (context, b, _) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    children: [
                      Text('页面亮度', style: TextStyle(fontSize: 15, color: IosColors.ink)),
                      const Spacer(),
                      Text('${(b * 100).round()}%', style: TextStyle(fontSize: 15, color: IosColors.muted)),
                    ],
                  ),
                ),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoSlider(value: b, min: .3, max: 1, activeColor: IosColors.accent, onChanged: (v) => _p.brightness = v),
                ),
              ],
            ),
          ),
        ]),
      ],
    );
  }

  Widget _typographyPage() {
    final paper = _Paper.of(_p.theme);
    return Column(
      key: const ValueKey('typography'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('字体与排版', back: true),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.only(left: 14),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: IosColors.line, width: 2)),
          ),
          child: Text(
            '风穿过候车室，\n把时刻表的一角轻轻掀起。',
            style: _bodyStyle(_p, paper).copyWith(color: IosColors.ink, fontSize: _p.fontSize.clamp(16, 22)),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
          child: Text('阅读字体', style: TextStyle(fontSize: 13, color: IosColors.muted)),
        ),
        IosSegmented(options: const ['宋体', '黑体'], selected: _p.font == 1 ? 1 : 0, onChanged: (i) => _p.font = i),
        const SizedBox(height: 14),
        _card([
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: [
                Text('文字大小', style: TextStyle(fontSize: 15, color: IosColors.ink)),
                const Spacer(),
                Text('${_p.fontSize.round()} 磅', style: TextStyle(fontSize: 15, color: IosColors.muted)),
              ],
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(value: _p.fontSize, min: 16, max: 26, divisions: 10, activeColor: IosColors.accent, onChanged: (v) => _p.fontSize = v),
          ),
          Divider(height: 1, thickness: .5, color: IosColors.line),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: [
                Text('行间距', style: TextStyle(fontSize: 15, color: IosColors.ink)),
                const Spacer(),
                Text(_p.lineHeight.toStringAsFixed(2), style: TextStyle(fontSize: 15, color: IosColors.muted)),
              ],
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(value: _p.lineHeight, min: 1.4, max: 2.2, divisions: 16, activeColor: IosColors.accent, onChanged: (v) => _p.lineHeight = v),
          ),
        ]),
        const SizedBox(height: 8),
        Center(
          child: TextAction(label: '恢复默认排版', onTap: _p.resetTypography),
        ),
      ],
    );
  }
}
