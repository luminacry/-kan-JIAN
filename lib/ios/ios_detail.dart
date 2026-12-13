import 'dart:math' show min;
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/api.dart';
import '../core/chapter_browser.dart';
import '../core/config.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../ui/edge_blur.dart';
import '../ui/format.dart' show formatPopular;
import '../ui/icons.dart';
import '../ui/motion.dart';
import '../ui/tokens.dart' show ScrollEdge, WindowLayout;
import '../ui/widgets.dart' show ContentLane, CoverImage, SampleCover, coverHeightFor, coverHeroTag, kSampleCoverPrefix, revealChapterRow;
import 'ios_app.dart';
import 'ios_discover.dart' show IosNetworkError;
import 'ios_download_picker.dart';
import 'ios_downloads.dart' show ensureDownloadLogin, iosOpenDownloads, runDownloadAction;
import 'ios_theme.dart';

class IosDetailPage extends StatefulWidget {
  const IosDetailPage({super.key, required this.comic, this.heroTag});

  final ComicBrief comic;
  final String? heroTag;

  @override
  State<IosDetailPage> createState() => _IosDetailPageState();
}

class _IosDetailPageState extends State<IosDetailPage> {
  final _store = LibraryStore.instance;
  late final _browser = ChapterBrowser(widget.comic.pathWord);
  final _scroll = ScrollController();
  final _currentKey = GlobalKey();
  final _firstKey = GlobalKey();
  final _summaryKey = GlobalKey();
  bool _twoPane = false;
  ComicDetail? _detail;
  String? _error;
  bool _briefOpen = false;
  bool _pendingLocate = false;
  final _showBarTitle = ValueNotifier<bool>(false);
  final _barProgress = ValueNotifier<double>(0);

  String get _pw => widget.comic.pathWord;
  ComicBrief get _comic => _detail?.comic ?? widget.comic;

  @override
  void initState() {
    super.initState();
    _store.addListener(_refresh);
    _browser.addListener(_onBrowser);
    _scroll.addListener(_onScroll);
    _load();
  }

  double get _inlineSummaryHeight {
    final summary = _summaryKey.currentContext?.findRenderObject();
    return summary is RenderBox && summary.hasSize ? summary.size.height : 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width = MediaQuery.sizeOf(context).width - MediaQuery.paddingOf(context).horizontal;
    final twoPane = width >= WindowLayout.expanded;
    if (twoPane == _twoPane) return;
    _twoPane = twoPane;
    if (!_scroll.hasClients || _scroll.offset <= 0) return;
    final catalogOffset = _scroll.offset - _inlineSummaryHeight;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || twoPane != _twoPane) return;
      _scroll.jumpTo((catalogOffset + _inlineSummaryHeight).clamp(0.0, _scroll.position.maxScrollExtent));
      _onScroll();
    });
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _showBarTitle.dispose();
    _barProgress.dispose();
    _store.removeListener(_refresh);
    _browser.removeListener(_onBrowser);
    _browser.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final offset = _scroll.offset;
    final show = offset > 200;
    final progress = ((offset - 24) / 180).clamp(0.0, 1.0);
    if (_showBarTitle.value != show) _showBarTitle.value = show;
    final prev = _barProgress.value;
    if ((progress - prev).abs() > .03 || (progress == 0 && prev != 0) || (progress == 1 && prev != 1)) {
      _barProgress.value = progress;
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _onBrowser() {
    _refresh();
    if (_pendingLocate && !_browser.loading && _browser.items != null) {
      _pendingLocate = false;
      final uuid = _store.entry(_pw)?.chapterUuid;
      final index = _browser.items!.indexWhere((c) => c.uuid == uuid);
      if (index >= 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) => revealChapterRow(firstKey: _firstKey, targetKey: _currentKey, index: index, rowExtent: 52));
      }
    }
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final d = await MangaApi.instance.detail(_pw);
      if (!mounted) return;
      _store.applyRemote(d, seen: true);
      final e = _store.entry(_pw);
      _pendingLocate = e?.chapterIndex != null;
      setState(() => _detail = d);
      _browser.setGroups(d.groups, preferGroup: e?.group, locateIndex: e?.chapterIndex);
    } catch (err) {
      if (mounted) setState(() => _error = err.toString());
    }
  }

  Future<void> _toggleFollow() async {
    final d = _detail;
    if (d == null) return;
    final adding = !_store.isFollowed(_pw);
    if (adding) {
      _store.follow(d);
    } else {
      _store.unfollow(_pw);
    }
    if (!AccountService.instance.loggedIn) {
      showIosToast(context, adding ? '已追更，有新话会提醒' : '已取消追更');
      return;
    }
    final err = await AccountService.instance.syncCollect(pathWord: _pw, comicUuid: d.comic.uuid, collect: adding);
    if (!mounted) return;
    if (err == null || err.isEmpty) {
      showIosToast(context, adding ? '已追更并同步至源站' : '已取消追更并同步至源站');
    } else {
      showIosToast(context, adding ? '已追更（源站同步失败：$err）' : '已取消追更（源站同步失败：$err）');
    }
  }

  void _locate() {
    final e = _store.entry(_pw);
    if (e?.chapterIndex == null) {
      showIosToast(context, '还没有开始读这部作品');
      return;
    }
    _pendingLocate = true;
    _browser.locate(e!.chapterIndex!, inGroup: e.group);
  }

  Future<void> _resume() async {
    final e = _store.entry(_pw);
    if (e?.chapterUuid != null) {
      return iosOpenReader(context, comic: _comic, group: e!.group ?? _browser.group, chapterUuid: e.chapterUuid!, initialPage: e.page);
    }
    try {
      final page = await MangaApi.instance.chapters(_pw, _browser.group, limit: 1);
      final first = page.list.firstOrNull;
      if (first != null && mounted) iosOpenReader(context, comic: _comic, group: _browser.group, chapterUuid: first.uuid);
    } catch (err) {
      if (mounted) showIosToast(context, '$err');
    }
  }

  Future<void> _menu() async {
    final following = _store.isFollowed(_pw);
    final i = await showIosChoices(context, title: _comic.name, options: ['刷新', following ? '取消追更' : '追更', '离线下载'], destructiveIndex: following ? 1 : null);
    if (!mounted) return;
    if (i == 0) _load();
    if (i == 1) _toggleFollow();
    if (i == 2) iosOpenDownloads(context);
  }

  Future<void> _download() async {
    if (!await ensureDownloadLogin(context) || !mounted) return;
    if (DownloadStore.instance.unavailable) {
      showIosToast(context, '暂时无法访问本地下载，请检查存储空间后重启应用');
      return;
    }
    final choice = await showAppSheet<DownloadSelection>(
      context,
      (_) => IosDownloadPicker(comic: _comic, browser: _browser, progress: _store.entry(_pw)),
    );
    if (!mounted || choice == null || _detail?.isLock != false) return;
    try {
      final count = await runDownloadAction(context, () => DownloadStore.instance.enqueue(
        comic: _comic, group: choice.group, chapters: choice.chapters, saver: choice.saver,
      ));
      if (!mounted || count == null) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          persist: false,
          backgroundColor: IosColors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18), side: BorderSide(color: IosColors.line)),
          content: Text(count == 0 ? '所选章节已在下载列表中' : '已加入 $count 话下载任务', style: TextStyle(color: IosColors.ink, fontWeight: FontWeight.w600)),
          action: SnackBarAction(
            label: '查看任务',
            textColor: IosColors.dockAccent,
            onPressed: () {
              if (mounted) iosOpenDownloads(context, tasks: true);
            },
          ),
        ));
    } catch (_) {
      if (mounted) showIosToast(context, '无法添加下载任务，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = _store.entry(_pw);
    final d = _detail;
    final padding = MediaQuery.paddingOf(context);
    final top = padding.top;
    final width = MediaQuery.sizeOf(context).width - padding.horizontal;
    final contentWidth = min(width, _twoPane ? 1200.0 : WindowLayout.singleColumn);
    final gutter = (width - contentWidth) / 2;
    final summaryWidth = _twoPane ? (contentWidth * .38).clamp(340.0, 440.0) : 0.0;
    final summary = Column(
      key: _twoPane ? null : _summaryKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(d, entry),
        if (d != null) FadeSlideIn(dy: 12, ms: 320, delayMs: 80, child: _meta(d)),
      ],
    );
    return Scaffold(
      body: Stack(children: [
        // 真实封面全出血柔焦氛围背景：向上延伸至状态栏与灵动岛后方，向下 5 段羽化融进底色。
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: top + 440,
          child: RepaintBoundary(
            child: _CoverBackdrop(url: _comic.cover, title: _comic.name),
          ),
        ),
        Positioned.fill(
          left: padding.left + gutter + summaryWidth,
          right: padding.right + gutter,
          child: CustomScrollView(
            controller: _scroll,
            physics: const BouncingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: SizedBox(height: top + 56)),
              if (!_twoPane) SliverToBoxAdapter(child: summary),
              if (d == null)
                SliverToBoxAdapter(
                  child: _error != null
                      ? IosNetworkError(message: _error!, onRetry: _load)
                      : const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator.adaptive())),
                )
              else ...[
                SliverToBoxAdapter(child: FadeSlideIn(dy: 12, ms: 340, delayMs: 120, child: _catalogHeader(d))),
                _chapterList(entry, d.isLock),
                SliverToBoxAdapter(child: _listStatus()),
              ],
              SliverToBoxAdapter(child: SizedBox(height: _twoPane ? padding.bottom + 48 : 120)),
            ],
          ),
        ),
        if (_twoPane)
          Positioned(
            left: padding.left + gutter,
            width: summaryWidth,
            top: 0,
            bottom: 0,
            child: SingleChildScrollView(
              primary: false,
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.only(top: top + 56, bottom: padding.bottom + 48),
              child: summary,
            ),
          ),
        // 顶部渐进式模糊：不要套在 AnimatedOpacity 里（OpacityLayer 会打断 Impeller 的
        // BackdropFilter 采样），而是随滚动进度直接平滑增大带高与 sigma，且保持通透 tint。
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: ValueListenableBuilder<double>(
            valueListenable: _barProgress,
            builder: (context, progress, _) => EdgeBlur(
              height: top + 24 + 48 * progress,
              sigma: 12 + 10 * progress,
              tint: IosColors.bg,
              tintAlpha: .12 + .42 * progress,
              reduce: GlassScope.reduced(context),
            ),
          ),
        ),
        Positioned(
          top: top + 4,
          left: padding.left + 16,
          right: padding.right + 16,
          child: Row(children: [
            GlassButton(icon: 'chevronLeft', label: '返回', onTap: () => Navigator.pop(context)),
            Expanded(
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _showBarTitle,
                  builder: (context, show, _) => AnimatedOpacity(
                    opacity: show ? 1 : 0,
                    duration: Motion.of(context, 180),
                    curve: Motion.ease,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Text(
                        _comic.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: IosColors.ink),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            GlassButton(icon: 'ellipsis', label: '更多操作', onTap: _detail == null ? null : _menu),
          ]),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: EdgeBlur(
            height: _twoPane ? padding.bottom + 28 : ScrollEdge.bottomHeight(context),
            sigma: ScrollEdge.bottomSigma,
            side: EdgeBlurSide.bottom,
            tint: IosColors.bg,
            tintAlpha: ScrollEdge.bottomTint,
            reduce: GlassScope.reduced(context),
          ),
        ),
        if (d != null && !_twoPane)
          Positioned(
            left: 16,
            right: 16,
            bottom: padding.bottom > 0 ? padding.bottom - 6 : 16,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showBarTitle,
              builder: (context, show, _) => show ? ContentLane(maxWidth: 560, child: _resumeBar(entry, d.isLock)) : const SizedBox.shrink(),
            ),
          ),
      ]),
    );
  }

  /// Nemu 风格居中剧场大封面 Hero：共享封面飞落 + [微缩封 继续阅读] + 液态玻璃圆形追更钮。
  Widget _header(ComicDetail? d, ShelfEntry? entry) {
    final following = _store.isFollowed(_pw);
    final started = entry?.started ?? false;
    final locked = d?.isLock ?? false;
    const coverW = 156.0;
    final coverH = coverHeightFor(coverW);
    final statusLine = [
      _comic.authorText,
      if (d != null && d.status.isNotEmpty) d.status,
      if (d != null && d.region.isNotEmpty) d.region,
    ].join(' · ');
    final ctaLabel = started ? '继续阅读 · ${entry!.chapterName}' : (locked ? '会员章节' : '开始阅读');

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 6, 22, 4),
      child: Column(
        children: [
          Hero(
            tag: widget.heroTag ?? coverHeroTag(_pw),
            createRectTween: (b, end) => MaterialRectArcTween(begin: b, end: end),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: IosColors.isDark ? const Color(0x88000000) : const Color(0x38141518),
                    blurRadius: 30,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: CoverImage(url: _comic.cover, title: _comic.name, width: coverW, height: coverH, radius: 12),
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn(
            dy: 10,
            ms: 280,
            delayMs: 40,
            child: Column(
              children: [
                Text(
                  _comic.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 22, height: 1.25, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: IosColors.ink),
                ),
                const SizedBox(height: 5),
                Text(
                  statusLine,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5, color: IosColors.muted),
                ),
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(child: Opacity(
                      opacity: locked ? .45 : 1,
                      child: Pressable(
                        onTap: (d == null || locked) ? null : _resume,
                        child: Container(
                          height: 46,
                          constraints: const BoxConstraints(maxWidth: 230),
                          padding: const EdgeInsets.fromLTRB(11, 0, 18, 0),
                          decoration: BoxDecoration(
                            color: IosColors.accent,
                            borderRadius: BorderRadius.circular(23),
                            boxShadow: const [BoxShadow(color: Color(0x28141518), blurRadius: 16, offset: Offset(0, 6))],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              CoverImage(url: _comic.cover, title: _comic.name, width: 22, height: 29, radius: 4, spineMask: false),
                              const SizedBox(width: 9),
                              Flexible(
                                child: Text(
                                  ctaLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IosColors.onAccent),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )),
                    const SizedBox(width: 10),
                    Pressable(
                      haptic: true,
                      onTap: d == null ? null : _toggleFollow,
                      semanticLabel: following ? '取消追更' : '追更',
                      child: Glass(
                        radius: 23,
                        child: SizedBox(
                          width: 46,
                          height: 46,
                          child: Center(
                            child: BounceOnChange(
                              value: following,
                              child: AppIcon(following ? 'check' : 'bookmark', size: 19, color: IosColors.ink, stroke: 2),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    GlassButton(
                      icon: 'download',
                      label: '下载章节',
                      size: 46,
                      iconSize: 20,
                      onTap: d == null || locked || d.chapterCount == 0 || _browser.loading ? null : _download,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _meta(ComicDetail d) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (d.themes.isNotEmpty || d.comic.popular > 0)
            Center(
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final t in d.themes)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: IosColors.isDark ? const Color(0x14FFFFFF) : const Color(0x99FFFFFF),
                        border: Border.all(color: IosColors.line, width: .6),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(t, style: TextStyle(fontSize: 12, color: IosColors.muted)),
                    ),
                  if (d.comic.popular > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: IosColors.isDark ? const Color(0x14FFFFFF) : const Color(0x99FFFFFF),
                        border: Border.all(color: IosColors.line, width: .6),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text('人气 ${formatPopular(d.comic.popular)}', style: TextStyle(fontSize: 12, color: IosColors.muted)),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 16),
          Row(children: [
            Text('更新至 ', style: TextStyle(fontSize: 15, color: IosColors.muted)),
            Expanded(child: Text(d.lastChapter, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IosColors.ink))),
            Text(d.comic.updated, style: TextStyle(fontSize: 13, color: IosColors.muted)),
          ]),
          if (d.aliases.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('又名 ${d.aliases.join(' · ')}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: IosColors.muted)),
          ],
          if (d.brief.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(children: [
              Text('简介', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.ink)),
              const Spacer(),
              Pressable(
                onTap: () => setState(() => _briefOpen = !_briefOpen),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(_briefOpen ? '收起' : '展开', style: TextStyle(fontSize: 15, color: IosColors.accent)),
                  const SizedBox(width: 2),
                  AnimatedRotation(turns: _briefOpen ? .5 : 0, duration: Motion.of(context, 180), curve: Motion.ease, child: AppIcon('down', size: 13, color: IosColors.accent, stroke: 2)),
                ]),
              ),
            ]),
            const SizedBox(height: 8),
            AnimatedSize(
              duration: Motion.of(context, 200),
              curve: Motion.ease,
              alignment: Alignment.topCenter,
              child: Text(d.brief,
                  maxLines: _briefOpen ? null : 2,
                  overflow: _briefOpen ? null : TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, height: 1.6, color: IosColors.muted)),
            ),
          ],
        ]),
      );

  Widget _catalogHeader(ComicDetail d) {
    final ranges = _browser.ranges;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, _twoPane ? 6 : 28, 20, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Text('目录', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: IosColors.ink)),
          const SizedBox(width: 8),
          Text('共 ${d.chapterCount} 条', style: TextStyle(fontSize: 13, color: IosColors.muted)),
          const Spacer(),
          Pressable(
            onTap: _browser.toggleOrder,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AppIcon('sort', size: 16, color: IosColors.accent, stroke: 1.9),
                const SizedBox(width: 4),
                Text(_browser.descending ? '降序' : '升序', style: TextStyle(fontSize: 15, color: IosColors.accent)),
              ]),
            ),
          ),
          Pressable(
            onTap: _locate,
            child: Padding(
              padding: EdgeInsets.all(8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AppIcon('locate', size: 16, color: IosColors.accent, stroke: 1.9),
                SizedBox(width: 4),
                Text('定位', style: TextStyle(fontSize: 15, color: IosColors.accent)),
              ]),
            ),
          ),
        ]),
        if (d.groups.length > 1) ...[
          const SizedBox(height: 4),
          UnderlineTabs(
            padding: EdgeInsets.zero,
            options: [for (final g in d.groups) g.name],
            counts: [for (final g in d.groups) g.count],
            selected: d.groups.indexWhere((g) => g.pathWord == _browser.group).clamp(0, d.groups.length - 1),
            onChanged: (i) => _browser.selectGroup(d.groups[i].pathWord),
          ),
        ],
        if (ranges.length > 1) ...[
          const SizedBox(height: 14),
          Text('条目序号', style: TextStyle(fontSize: 13, color: IosColors.muted)),
          const SizedBox(height: 6),
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: ranges.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, i) {
                final idx = _browser.rangeOrder[i];
                final on = idx == _browser.rangeIndex.clamp(0, ranges.length - 1);
                return Pressable(
                  haptic: true,
                  onTap: () => _browser.selectRange(idx),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(color: on ? IosColors.accentSoft : Colors.transparent, borderRadius: BorderRadius.circular(12)),
                    child: Center(
                      widthFactor: 1,
                      child: Text(ChapterBrowser.rangeLabel(ranges[idx]), style: TextStyle(fontSize: 15, color: on ? IosColors.accent : IosColors.muted, fontWeight: on ? FontWeight.w700 : FontWeight.w400)),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 10),
      ]),
    );
  }

  Widget _chapterList(ShelfEntry? entry, bool locked) {
    final items = _browser.items;
    if (_browser.loading || items == null) return const SliverToBoxAdapter(child: SizedBox.shrink());
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      sliver: DecoratedSliver(
        decoration: BoxDecoration(color: IosColors.surface, borderRadius: BorderRadius.circular(18)),
        sliver: SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, i) {
            final ch = items[i];
            final current = entry?.chapterUuid == ch.uuid;
            return KeyedSubtree(
              key: i == 0 ? _firstKey : null,
              child: IosChapterRow(
                key: current ? _currentKey : null,
                chapter: ch,
                read: _store.isRead(_pw, ch.uuid),
                current: current ? entry : null,
                locked: locked || ch.isLock,
                downloadPathWord: _pw,
                first: i == 0,
                onTap: locked || ch.isLock ? null : () => iosOpenReader(context, comic: _comic, group: _browser.group, chapterUuid: ch.uuid, initialPage: current ? entry!.page : 0),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _listStatus() {
    if (_browser.error != null) return Center(child: TextAction(label: '目录加载失败，点按重试', onTap: _browser.retry));
    if (_browser.loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: Column(children: [for (var i = 0; i < 5; i++) const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Redacted(height: 22))]),
      );
    }
    if (_detail?.isLock ?? false) {
      return Padding(
        padding: EdgeInsets.fromLTRB(20, 14, 20, 0),
        child: Text('源站把这部作品标记为付费或会员内容，栞间不提供绕过方式。', style: TextStyle(fontSize: 13, color: IosColors.accent)),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _resumeBar(ShelfEntry? entry, bool locked) {
    final started = entry?.chapterUuid != null;
    final title = started ? entry!.chapterName ?? '' : (locked ? '暂不可读' : '还没有开始读');
    final sub = started
        ? (entry!.pageCount > 0 ? '上次读到 ${entry.page + 1} / ${entry.pageCount} 页' : '上次读到这一话')
        : (locked ? '源站标记为付费内容' : '从第一条开始');
    // 左边说明读到哪，右边是唯一的主操作按钮。
    return Glass(
      radius: 32,
      padding: const EdgeInsets.fromLTRB(20, 10, 10, 10),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.ink)),
            const SizedBox(height: 2),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: IosColors.muted)),
          ]),
        ),
        const SizedBox(width: 12),
        Opacity(
          opacity: locked ? .4 : 1,
          child: Pressable(
            onTap: locked ? null : _resume,
            child: Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 26),
              decoration: BoxDecoration(color: IosColors.accent, borderRadius: BorderRadius.circular(24)),
              child: Center(
                widthFactor: 1,
                child: Text(started ? '继续阅读' : '开始阅读', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.onAccent)),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// 真实封面全出血柔焦氛围层：向上覆盖状态栏后方，向下平滑羽化融进页面底色。
///
/// iOS Impeller (Metal) 下必须显式给 `ImageFilter.blur` 指定 `TileMode.clamp`
/// （默认 `TileMode.decal` 在大 sigma 下会把边界外透明像素大面积卷入导致发白），
/// 同时不能在 `ImageFiltered` 内再叠一层低透明度 `Opacity` + 高浓度底色罩。
class _CoverBackdrop extends StatelessWidget {
  const _CoverBackdrop({required this.url, required this.title});

  final String url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final bg = IosColors.bg;
    final dark = IosColors.isDark;
    final reduced = GlassScope.reduced(context);
    if (url.isEmpty || reduced) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [IosColors.faint, bg],
          ),
        ),
      );
    }

    final Widget raw = url.startsWith(kSampleCoverPrefix)
        ? SampleCover(title: url.substring(kSampleCoverPrefix.length))
        : CachedNetworkImage(
            imageUrl: url,
            httpHeaders: AppConfig.imageHeaders,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            memCacheWidth: 240,
            fadeInDuration: const Duration(milliseconds: 200),
            placeholder: (_, _) => ColoredBox(color: IosColors.faint),
            errorWidget: (_, _, _) => ColoredBox(color: IosColors.faint),
          );

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Transform.scale(
            scale: 1.18,
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26, tileMode: TileMode.clamp),
              child: raw,
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: const [0, .42, .76, 1],
                colors: [
                  bg.withValues(alpha: dark ? .20 : .14),
                  bg.withValues(alpha: dark ? .38 : .32),
                  bg.withValues(alpha: dark ? .86 : .84),
                  bg,
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 一条章节：条目序号、话名、标签（重绘 / 特别篇 / 公告）、已读勾；在读那条高亮并显示页码。
class IosChapterRow extends StatelessWidget {
  const IosChapterRow({super.key, required this.chapter, required this.read, required this.onTap, this.current, this.locked = false, this.dark = false, this.first = false, this.downloadPathWord});

  final Chapter chapter;
  final bool read;
  final VoidCallback? onTap;
  final ShelfEntry? current;
  final bool locked;
  final bool dark;
  final bool first;
  final String? downloadPathWord;

  @override
  Widget build(BuildContext context) {
    final tag = chapterTag(chapter.name);
    final ink = dark ? IosColors.dInk : IosColors.ink;
    final muted = dark ? IosColors.dMuted : IosColors.muted;
    final isCurrent = current != null;
    final e = current;
    return Pressable(
      onTap: onTap,
      child: Container(
        margin: isCurrent ? const EdgeInsets.symmetric(horizontal: 6, vertical: 3) : EdgeInsets.zero,
        decoration: isCurrent
            ? BoxDecoration(color: dark ? IosColors.dFaint : IosColors.accentSoft, borderRadius: BorderRadius.circular(14))
            : BoxDecoration(border: first ? null : Border(top: BorderSide(color: dark ? const Color(0x1FFFFFFF) : IosColors.line, width: .5))),
        padding: EdgeInsets.symmetric(horizontal: isCurrent ? 10 : 16),
        height: 52,
        child: Row(children: [
          SizedBox(width: 40, child: Text('${chapter.index + 1}', style: TextStyle(fontSize: 13, color: isCurrent ? IosColors.ink : muted))),
          Expanded(
            child: Text(chapter.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, color: read && !isCurrent ? muted : ink, fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w400)),
          ),
          if (tag.isNotEmpty && !isCurrent) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: dark ? IosColors.dFaint : IosColors.faint, borderRadius: BorderRadius.circular(6)),
              child: Text(tag, style: TextStyle(fontSize: 12, color: muted)),
            ),
          ],
          if (!locked && downloadPathWord != null) IosDownloadBadge(pathWord: downloadPathWord!, chapterUuid: chapter.uuid, compact: isCurrent || tag.isNotEmpty),
          const SizedBox(width: 8),
          if (isCurrent)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: dark ? const Color(0xFF4A4B53) : IosColors.surface, borderRadius: BorderRadius.circular(8)),
              child: Text(e!.pageCount > 0 ? '在读 ${e.page + 1}/${e.pageCount}' : '在读', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: dark ? IosColors.dInk : IosColors.accent)),
            )
          else if (locked)
            AppIcon('lock', size: 15, color: muted)
          else if (read)
            AppIcon('check', size: 15, color: muted, stroke: 2)
          else
            AppIcon('right', size: 13, color: muted, stroke: 2),
        ]),
      ),
    );
  }
}
