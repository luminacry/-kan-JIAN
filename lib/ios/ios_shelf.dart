import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/api.dart';
import '../core/models.dart';
import '../core/shelf_sync.dart';
import '../core/store.dart';
import '../core/wenku.dart';
import '../ui/icons.dart';
import '../ui/motion.dart';
import '../ui/tokens.dart' show Dock, Space;
import '../ui/widgets.dart' show CoverCaption, CoverImage, coverHeroTag, kCoverAspect;
import 'ios_app.dart';
import 'ios_theme.dart';
import 'ios_wenku.dart';

class IosShelfPage extends StatefulWidget {
  const IosShelfPage({super.key});

  @override
  State<IosShelfPage> createState() => _IosShelfPageState();
}

/// 顶层分区：漫画 / 轻小说。
enum _Section { manga, novel }

enum _Filter { all, updated, ongoing, finished, reading }

class _IosShelfPageState extends State<IosShelfPage> {
  final _store = LibraryStore.instance;
  final _sync = ShelfSync.instance;
  final _prefs = ReaderPrefs.instance;
  _Filter _filter = _Filter.all;
  double _sectionOpacity = 1;
  Timer? _sectionTimer;

  _Section get _section => _prefs.shelfSection == 1 ? _Section.novel : _Section.manga;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _prefs.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync.refresh());
  }

  @override
  void dispose() {
    _sectionTimer?.cancel();
    _store.removeListener(_changed);
    _prefs.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Widget _fade(Widget child) => AnimatedOpacity(
        opacity: _sectionOpacity,
        duration: Motion.of(context, 150),
        curve: Motion.ease,
        child: child,
      );

  List<ShelfEntry> get _sorted {
    final list = _store.entries;
    if (_prefs.shelfSort == 1) {
      list.sort((a, b) {
        final c = b.latestUpdated.compareTo(a.latestUpdated);
        return c != 0 ? c : b.updatedAt.compareTo(a.updatedAt);
      });
    }
    return list;
  }

  void _setSection(int i) {
    if (i == _prefs.shelfSection) return;
    final fade = Motion.of(context, 140);
    if (fade == Duration.zero) {
      setState(() => _filter = _Filter.all);
      _prefs.shelfSection = i;
      return;
    }
    setState(() => _sectionOpacity = 0);
    _sectionTimer?.cancel();
    _sectionTimer = Timer(fade, () {
      if (!mounted) return;
      setState(() {
        _filter = _Filter.all;
        _prefs.shelfSection = i;
        _sectionOpacity = 1;
      });
    });
  }

  bool _match(ShelfEntry e) {
    if ((e.kind == ShelfKind.novel) != (_section == _Section.novel)) return false;
    return switch (_filter) {
      _Filter.all => true,
      _Filter.updated => e.hasUpdate,
      _Filter.ongoing => e.kind == ShelfKind.manga && !e.finished,
      _Filter.finished => e.kind == ShelfKind.manga && e.finished,
      _Filter.reading => e.started,
    };
  }

  List<_Filter> get _filters =>
      _section == _Section.novel ? const [_Filter.all, _Filter.reading] : const [_Filter.all, _Filter.updated, _Filter.ongoing, _Filter.finished];

  String _labelOf(_Filter f) => switch (f) {
        _Filter.all => '全部',
        _Filter.updated => '有更新',
        _Filter.ongoing => '连载中',
        _Filter.finished => '已完结',
        _Filter.reading => '在读',
      };

  Future<void> _openFilterMenu(List<ShelfEntry> inSection) async {
    final opts = [
      for (final f in _filters)
        if (f == _Filter.updated)
          '有更新（${inSection.where((e) => e.hasUpdate).length}）'
        else
          _labelOf(f),
    ];
    final current = _filters.indexOf(_filter).clamp(0, _filters.length - 1);
    final picked = await showIosChoices(context, title: '筛选藏书', options: opts, selected: current);
    if (picked != null && mounted) setState(() => _filter = _filters[picked]);
  }

  Future<void> _menu() async {
    final i = await showIosChoices(context, title: '书架', options: const ['检查追更', '按最近阅读排序', '按更新时间排序'], selected: _prefs.shelfSort + 1);
    if (i == 0) _sync.refresh(force: true);
    if (i == 1) _prefs.shelfSort = 0;
    if (i == 2) _prefs.shelfSort = 1;
  }

  Future<void> _entryMenu(ShelfEntry e) async {
    final wenkuSync = wenkuAidOf(e.id) != null && WenkuService.instance.loggedIn;
    final mangaSync = e.kind == ShelfKind.manga && AccountService.instance.loggedIn;
    final syncRemove = wenkuSync || mangaSync;
    final options = [e.started ? '继续阅读' : '开始阅读', if (e.kind == ShelfKind.manga) '查看详情', syncRemove ? '移出书架（源站同步移出）' : '移出书架'];
    final i = await showIosChoices(context, title: e.name, options: options, destructiveIndex: options.length - 1);
    if (!mounted || i == null) return;
    if (i == 0) iosContinue(context, e);
    if (options[i] == '查看详情') iosOpenDetail(context, briefOfEntry(e));
    if (i == options.length - 1) {
      final aid = wenkuAidOf(e.id);
      if (aid != null && WenkuService.instance.loggedIn) {
        await wenkuSetOnShelf(context, aid: aid, name: e.name, author: e.author, add: false);
      } else {
        _store.unfollow(e.id);
        if (mangaSync) {
          final err = await AccountService.instance.syncCollect(pathWord: e.id, comicUuid: e.comicUuid, collect: false);
          if (mounted && err != null && err.isNotEmpty) {
            showIosToast(context, '已移出本地书架（源站同步失败：$err）');
          }
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = _sorted;
    final inSection = [for (final e in all) if ((e.kind == ShelfKind.novel) == (_section == _Section.novel)) e];
    final visible = [for (final e in inSection) if (_match(e)) e];
    final updatesCount = inSection.where((e) => e.hasUpdate).length;
    final resume = inSection.where((e) => e.started).firstOrNull;
    final top = MediaQuery.paddingOf(context).top;
    final novel = _section == _Section.novel;

    return CustomScrollView(
      physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: top)),
        CupertinoSliverRefreshControl(onRefresh: () => _sync.refresh(force: true)),
        // 番茄式清爽第一行：大号无框页签（漫画 / 轻小说）+ 右侧轻管理
        SliverToBoxAdapter(
          child: all.isEmpty
              ? LargeTitle('书架', trailing: [GlassButton(icon: 'ellipsis', label: '书架选项', onTap: _menu)])
              : _TomatoHeader(
                  selected: _section.index,
                  mangaCount: all.where((e) => e.kind == ShelfKind.manga).length,
                  novelCount: all.where((e) => e.kind == ShelfKind.novel).length,
                  onSelect: _setSection,
                  onMore: _menu,
                ),
        ),
        if (all.isEmpty)
          const SliverToBoxAdapter(child: _FirstRun())
        else ...[
          // 第二行（方案 A）：左侧 30px 极轻续读胶囊（或藏书统计）+ 右侧「筛选 ⌄」
          SliverToBoxAdapter(
            child: _fade(
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.page, 2, Space.page, Space.x3),
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: resume != null
                            ? _InlineResumePill(entry: resume)
                            : _QuietStatPill(total: inSection.length, updates: updatesCount),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Pressable(
                      onTap: () => _openFilterMenu(inSection),
                      semanticLabel: '筛选',
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _filter == _Filter.all ? '筛选' : _labelOf(_filter),
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, color: IosColors.ink),
                            ),
                            const SizedBox(width: 3),
                            AppIcon('down', size: 13, color: IosColors.ink, stroke: 1.9),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (visible.isEmpty)
            SliverToBoxAdapter(
              child: _fade(
                _ShelfEmpty(
                  novel: novel,
                  filter: _filter,
                  onShowAll: _filter == _Filter.all ? null : () => setState(() => _filter = _Filter.all),
                ),
              ),
            )
          else
            SliverAnimatedOpacity(
              opacity: _sectionOpacity,
              duration: Motion.of(context, 150),
              curve: Motion.ease,
              sliver: SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: Space.page),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: Space.x3 + 2,
                    mainAxisSpacing: Space.x5,
                    mainAxisExtent:
                        (MediaQuery.sizeOf(context).width - Space.page * 2 - (Space.x3 + 2) * 2) / 3 * kCoverAspect +
                        _Tile.spaceBelowCover(MediaQuery.textScalerOf(context)),
                  ),
                  itemCount: visible.length,
                  itemBuilder: (context, i) => _Tile(entry: visible[i], onMenu: () => _entryMenu(visible[i])),
                ),
              ),
            ),
        ],
        SliverToBoxAdapter(child: SizedBox(height: Dock.clearance(context))),
      ],
    );
  }
}

/// 番茄小说式清爽第一行：左侧大号字重区分当前分区，右侧单颗 ⋮ 轻操作。
class _TomatoHeader extends StatelessWidget {
  const _TomatoHeader({
    required this.selected,
    required this.mangaCount,
    required this.novelCount,
    required this.onSelect,
    required this.onMore,
  });

  final int selected;
  final int mangaCount;
  final int novelCount;
  final ValueChanged<int> onSelect;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(Space.page, 10, Space.page - 6, 8),
        child: Row(
          children: [
            _TabWord(label: '漫画', active: selected == 0, onTap: () => onSelect(0)),
            const SizedBox(width: 20),
            _TabWord(label: '轻小说', active: selected == 1, onTap: () => onSelect(1)),
            const Spacer(),
            Pressable(
              onTap: onMore,
              semanticLabel: '书架选项',
              child: SizedBox(
                width: 36,
                height: 36,
                child: Center(child: AppIcon('ellipsisVertical', size: 19, color: IosColors.ink)),
              ),
            ),
          ],
        ),
      );
}

class _TabWord extends StatelessWidget {
  const _TabWord({required this.label, required this.active, required this.onTap});

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
        onTap: onTap,
        child: AnimatedDefaultTextStyle(
          duration: Motion.of(context, 180),
          curve: Motion.spring,
          style: TextStyle(
            fontSize: active ? 25 : 17,
            height: 1.2,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            letterSpacing: active ? -0.4 : 0,
            color: active ? IosColors.ink : IosColors.muted,
          ),
          child: Text(label),
        ),
      );
}

/// 方案 A：番茄同位极轻单行续读胶囊（30px 高，零额外层叠高度，一秒回到在读处）。
class _InlineResumePill extends StatelessWidget {
  const _InlineResumePill({required this.entry});

  final ShelfEntry entry;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final ep = e.chapterName ?? '';
    return Pressable(
      onTap: () => iosContinue(context, e),
      semanticLabel: '继续阅读 ${e.name}',
      child: Container(
        height: 30,
        padding: const EdgeInsets.fromLTRB(4, 0, 10, 0),
        decoration: BoxDecoration(
          color: IosColors.faint,
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipOval(
              child: CoverImage(url: e.cover, title: e.name, width: 22, height: 22, radius: 11, spineMask: false),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                '继续读 · ${e.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: IosColors.ink),
              ),
            ),
            if (ep.isNotEmpty) ...[
              Container(width: 1, height: 10, margin: const EdgeInsets.symmetric(horizontal: 6), color: IosColors.line),
              Text(
                ep,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: IosColors.muted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(width: 2),
            AppIcon('right', size: 12, color: IosColors.muted, stroke: 1.9),
          ],
        ),
      ),
    );
  }
}

/// 无在读作品时的极轻藏书统计胶囊。
class _QuietStatPill extends StatelessWidget {
  const _QuietStatPill({required this.total, required this.updates});

  final int total;
  final int updates;

  @override
  Widget build(BuildContext context) => Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(color: IosColors.faint, borderRadius: BorderRadius.circular(14)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              updates > 0 ? '共 $total 部 · $updates 部更新' : '共 $total 部藏书',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: IosColors.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );
}

/// 番茄式平装书封网格项：7px 圆角 + 纸书遮罩 + 磨砂「更新/完结」角标 + 14px 书名 + 进度与 ⋮。
class _Tile extends StatelessWidget {
  const _Tile({required this.entry, required this.onMenu});

  final ShelfEntry entry;
  final VoidCallback onMenu;

  static double spaceBelowCover(TextScaler scaler) => CoverCaption.extent(scaler);

  String _progressText(ShelfEntry e) {
    if (e.kind == ShelfKind.novel) {
      return e.started ? (e.chapterName ?? '在读') : '轻小说 · 未读';
    }
    if (!e.started) {
      return e.latestCount > 0 ? '${e.latestCount}话未读' : '未开始';
    }
    if (e.chapterIndex != null && e.latestCount > 0) {
      return '${e.chapterIndex! + 1}话/${e.latestCount}话';
    }
    return e.placeLabel;
  }

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final badgeLabel = e.hasUpdate ? '更新' : (e.finished ? '完结' : null);
    final isDarkBadge = e.hasUpdate;

    final heroTag = coverHeroTag('shelf:${e.id}');

    return Pressable(
      onTap: () => e.kind == ShelfKind.manga ? iosOpenDetail(context, briefOfEntry(e), heroTag: heroTag) : iosContinue(context, e),
      onLongPress: onMenu,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final cover = Stack(children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(7),
                    boxShadow: [
                      BoxShadow(
                        color: IosColors.isDark ? const Color(0x75000000) : const Color(0x14141518),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: CoverImage(url: e.cover, title: e.name, width: c.maxWidth, height: c.maxHeight, radius: 7),
                ),
                if (badgeLabel != null)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: _FrostedCornerBadge(label: badgeLabel, strong: isDarkBadge),
                  ),
                if (e.started && e.progress > 0 && e.progress < 1)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 2.5,
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(7)),
                      child: Stack(children: [
                        const Positioned.fill(child: ColoredBox(color: Color(0x40FFFFFF))),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: e.progress.clamp(0.0, 1.0),
                          child: const ColoredBox(color: Color(0xF2FFFFFF)),
                        ),
                      ]),
                    ),
                  ),
              ]);
              if (e.kind == ShelfKind.manga) {
                return Hero(
                  tag: heroTag,
                  createRectTween: (b, end) => MaterialRectArcTween(begin: b, end: end),
                  child: cover,
                );
              }
              return cover;
            },
          ),
        ),
        const SizedBox(height: CoverCaption.gapAfterCover),
        SizedBox(
          height: MediaQuery.textScalerOf(context).scale(CoverCaption.nameSize) * CoverCaption.nameLine * CoverCaption.nameLines,
          child: Text(
            e.name,
            maxLines: CoverCaption.nameLines,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: CoverCaption.nameSize, height: CoverCaption.nameLine, fontWeight: FontWeight.w500, color: IosColors.ink),
          ),
        ),
        const SizedBox(height: CoverCaption.gapNameMeta),
        Row(
          children: [
            Expanded(
              child: Text(
                _progressText(e),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: CoverCaption.metaSize,
                  height: CoverCaption.metaLine,
                  color: IosColors.muted,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onMenu,
              child: Padding(
                padding: const EdgeInsets.only(left: 2),
                child: AppIcon('ellipsisVertical', size: 13, color: IosColors.muted),
              ),
            ),
          ],
        ),
      ]),
    );
  }
}

/// 番茄同款精巧小圆角角标（纯黑白灰演绎：更新深底白字 / 完结浅底墨字）。
///
/// 18dp 高度且不透明度 88–94% 的角标在每张卡片上使用 `BackdropFilter` 几乎看不出模糊差异，
/// 却会让三列网格在每次滚动重绘时产生 9–12 个独立 GPU SaveLayer 离屏模糊 Pass；
/// 改用高纯度半透明底色 + 0.5px 细描边，外观一致且零离屏模糊开销。
class _FrostedCornerBadge extends StatelessWidget {
  const _FrostedCornerBadge({required this.label, required this.strong});

  final String label;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final dark = IosColors.isDark;
    final bg = strong
        ? (dark ? const Color(0xF0F3F3F5) : const Color(0xE0141518))
        : (dark ? const Color(0xEB18191E) : const Color(0xEBFFFFFF));
    final fg = strong
        ? (dark ? const Color(0xFF111215) : const Color(0xFFFFFFFF))
        : (dark ? const Color(0xFFD6D8DF) : const Color(0xFF3A3C44));
    final borderColor = strong
        ? (dark ? const Color(0x33000000) : const Color(0x26FFFFFF))
        : (dark ? const Color(0x2BFFFFFF) : const Color(0x22141518));
    return Container(
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5.5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: borderColor, width: .5),
      ),
      child: Text(label, style: TextStyle(fontSize: 10, height: 1, fontWeight: FontWeight.w600, color: fg)),
    );
  }
}

class _ShelfEmpty extends StatelessWidget {
  const _ShelfEmpty({required this.novel, required this.filter, this.onShowAll});

  final bool novel;
  final _Filter filter;
  final VoidCallback? onShowAll;

  @override
  Widget build(BuildContext context) {
    final (title, sub) = _copy;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.page, 40, Space.page, Space.x4),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(title, textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: IosColors.ink)),
        const SizedBox(height: Space.x2),
        Text(sub, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, height: 1.5, color: IosColors.muted)),
        if (onShowAll != null) ...[
          const SizedBox(height: Space.x4),
          Center(
            child: Pressable(
              onTap: onShowAll,
              child: Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                decoration: BoxDecoration(color: IosColors.faint, borderRadius: BorderRadius.circular(21)),
                child: Center(
                  widthFactor: 1,
                  child: Text('查看全部', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: IosColors.ink)),
                ),
              ),
            ),
          ),
        ],
        if (novel && filter == _Filter.all) ...[
          const SizedBox(height: Space.x3),
          TextAction(label: '登录轻小说账号，同步源站书架', onTap: () => Navigator.of(context).push(appRoute<void>((_) => const IosWenkuPage()))),
          const SizedBox(height: Space.x2),
          TextAction(label: '打开示例《雨停之前》', onTap: () => iosOpenNovel(context)),
        ],
      ]),
    );
  }

  (String, String) get _copy => switch (filter) {
        _Filter.finished => ('暂无已完结的藏书', '你的藏书仍保留在「全部」中'),
        _Filter.ongoing => ('暂无连载中的藏书', '你的藏书仍保留在「全部」中'),
        _Filter.updated => ('暂时没有新话', '追更的作品都没有更新，下拉可以重新检查'),
        _Filter.reading => ('还没有在读的作品', novel ? '翻开一本，进度会记在这里' : '打开作品开始阅读，就会出现在这里'),
        _Filter.all => novel ? ('书架上还没有轻小说', '登录账号可以同步源站书架') : ('书架上还没有作品', '去发现里挑一本，点追更就会出现在这里'),
      };
}

/// 首次使用：说明作品怎么进书架，给出热门推荐。
class _FirstRun extends StatefulWidget {
  const _FirstRun();

  @override
  State<_FirstRun> createState() => _FirstRunState();
}

class _FirstRunState extends State<_FirstRun> {
  late final _top = MangaApi.instance.ranks(dateType: 'total', limit: 3);

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 40),
        Unavailable(
          icon: 'book',
          title: '好故事，从第一本开始',
          message: '打开作品详情，点一下追更书签。\n新话更新、读到哪页，都帮你记着。',
          actions: [
            AccentButton(label: '去发现', icon: 'arrow', onTap: () => IosShell.tab.value = 1),
            Builder(
              builder: (inner) => TextAction(label: '搜索作品', onTap: () => openSearch(inner, origin: rectOf(inner))),
            ),
          ],
        ),
        const IosSection('热门推荐', note: '从这里翻开'),
        FutureBuilder<PageResult<RankItem>>(
          future: _top,
          builder: (context, snap) {
            if (snap.hasError) {
              return Padding(padding: const EdgeInsets.symmetric(horizontal: 20), child: Text('暂时拿不到推荐', style: TextStyle(fontSize: 13, color: IosColors.muted)));
            }
            final items = snap.data?.list;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(children: [
                for (var i = 0; i < 3; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(
                    child: items == null || i >= items.length
                        ? const AspectRatio(aspectRatio: 1 / kCoverAspect, child: Redacted(height: double.infinity))
                        : Pressable(
                            onTap: () => iosOpenDetail(context, items[i].comic, heroTag: coverHeroTag('first-run:${items[i].comic.pathWord}')),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              AspectRatio(
                                aspectRatio: 1 / kCoverAspect,
                                child: LayoutBuilder(
                                  builder: (context, c) => Hero(
                                    tag: coverHeroTag('first-run:${items[i].comic.pathWord}'),
                                    createRectTween: (b, end) => MaterialRectArcTween(begin: b, end: end),
                                    child: CoverImage(url: items[i].comic.cover, title: items[i].comic.name, width: c.maxWidth, height: c.maxHeight, radius: 7),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 7),
                              Text(items[i].comic.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, color: IosColors.ink)),
                            ]),
                          ),
                  ),
                ],
              ]),
            );
          },
        ),
      ]);
}
