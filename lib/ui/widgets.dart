import 'dart:math' show max;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport, SliverConstraints, SliverGridLayout;

import '../core/config.dart';
import '../core/models.dart';
import '../core/store.dart';
import 'cover_frame.dart';
import 'tokens.dart' show Space, WindowLayout;

/// 共享封面 Hero 标签：书架 / 发现 / 搜索 ⇄ 作品详情无缝接力飞行。
String coverHeroTag(String id) => 'cover:$id';

/// 内置示例作品的封面以 `sample:` 开头，由 [SampleCover] 绘制。
const kSampleCoverPrefix = 'sample:';

/// 全部封面的统一宽高比（高 / 宽）。
///
/// 以前每个用到封面的地方各写一个尺寸：书架续读卡片 74×103（1.395）、
/// 藏书网格 3:4（1.333）、详情 112×156（1.393）、发现 104×140（1.346）、
/// 搜索 64×86（1.344）。`BoxFit.cover` 是按容器比例裁切的，容器比例不同，
/// 同一本书裁掉的量就不同——同一屏里并排看就是「大小不一、比例不一」。
///
/// 这里只留一个比例，所有位置的高度都从宽度算（[coverHeightFor]），
/// 尺寸大小仍然可以按层级不同（续读卡片小、详情页大），但形状永远一致。
///
/// 选 3:4 而不是源站的 328×422（1.287）：3:4 是竖版封面最常见的比例，
/// 现有代码里已经是最多处采用的值；源站图放进 3:4 只裁掉 3.5% 的上下边。
const double kCoverAspect = 4 / 3;

/// 按统一比例从宽度算高度。
double coverHeightFor(double width) => width * kCoverAspect;

/// 封面加载中和没有封面时的底色、书名颜色，随主题深浅变化。
bool _darkTheme(BuildContext context) => Theme.of(context).brightness == Brightness.dark;
Color _coverTonal(BuildContext context) => _darkTheme(context) ? const Color(0xFF26272B) : const Color(0xFFEFEFF1);
Color _coverInk(BuildContext context) => _darkTheme(context) ? const Color(0xFF9C9DA5) : const Color(0xFF71727A);

/// 封面文字块规格：书架和发现共用这一份。
///
/// 以前两页各写一套：书架 8 / 15 / 2 行 / 13，发现 7 / 14 / 1 行 / 12，
/// 而且发现页的格子高度是「封面 + 8 + 40」这种手抄的魔术数。两边并排看
/// 就是同一件事两个样子；字号一放大，发现的格子还会先溢出。
///
/// 行高写死而不是交给字体度量：各家 ROM 的 ascent+descent 差零点几像素，
/// SliverGrid 就会报「BOTTOM OVERFLOWED BY 1.00 PIXELS」。
class CoverCaption {
  CoverCaption._();

  static const gapAfterCover = Space.x2;
  static const nameSize = 15.0;
  static const nameLines = 2;
  static const nameLine = 1.3;
  static const gapNameMeta = 2.0;
  static const metaSize = 13.0;
  static const metaLine = 1.45;

  /// 封面底边到格子底边的高度，网格的 `mainAxisExtent` 直接用它。
  static double extent(TextScaler scaler) =>
      gapAfterCover + scaler.scale(nameSize) * nameLine * nameLines + gapNameMeta + scaler.scale(metaSize) * metaLine;
}

class ContentLane extends StatelessWidget {
  const ContentLane({super.key, this.maxWidth = WindowLayout.singleColumn, required this.child});

  final double maxWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child),
        ),
      );
}

class SliverCoverGrid extends StatelessWidget {
  const SliverCoverGrid({super.key, required this.itemCount, required this.itemBuilder, this.rowGap = Space.x4 + 2});

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double rowGap;

  @override
  Widget build(BuildContext context) => SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: Space.page),
        sliver: SliverGrid.builder(
          gridDelegate: _CoverGridDelegate(CoverCaption.extent(MediaQuery.textScalerOf(context)), rowGap),
          itemCount: itemCount,
          itemBuilder: itemBuilder,
        ),
      );
}

class _CoverGridDelegate extends SliverGridDelegate {
  const _CoverGridDelegate(this.caption, this.rowGap);

  final double caption;
  final double rowGap;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    const gap = Space.x3 + 2;
    const targetWidth = 150.0;
    final width = constraints.crossAxisExtent;
    final columns = width + Space.page * 2 < WindowLayout.medium ? 3 : max(4, ((width + gap) / (targetWidth + gap)).round());
    final tileWidth = max(0.0, width - gap * (columns - 1)) / columns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      crossAxisSpacing: gap,
      mainAxisSpacing: rowGap,
      mainAxisExtent: coverHeightFor(tileWidth) + caption,
    ).getLayout(constraints);
  }

  @override
  bool shouldRelayout(_CoverGridDelegate oldDelegate) => caption != oldDelegate.caption || rowGap != oldDelegate.rowGap;
}

class CoverImage extends StatelessWidget {
  const CoverImage({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.title = '',
    this.radius = 7,
    this.spineMask = true,
  });

  final String url;
  final double width;
  final double height;
  final String title;
  final double radius;

  /// 平装纸书左脊装订折痕 + 极细内描边遮罩（番茄式书架质感，纯黑白灰）。
  final bool spineMask;

  @override
  Widget build(BuildContext context) {
    // 「自定义封面效果」只加一层绘制，不改布局、不改裁切；关掉时保留轻柔的纸书装订遮罩。
    Widget framed(BuildContext context, Widget base, {required bool plain}) => ValueListenableBuilder<bool>(
          valueListenable: ReaderPrefs.instance.coverFrameNotifier,
          builder: (context, coverFrame, _) => ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: SizedBox(
              width: width,
              height: height,
              child: Stack(fit: StackFit.expand, children: [
                base,
                if (spineMask && width >= 48) _BookSpineOverlay(radius: radius),
                if (coverFrame) CoverFrame(small: width < 64, plain: plain, radius: radius),
              ]),
            ),
          ),
        );

    if (url.startsWith(kSampleCoverPrefix)) {
      return framed(context, SampleCover(title: url.substring(kSampleCoverPrefix.length)), plain: false);
    }
    final fallback = _TitleCover(title: title);
    if (url.isEmpty) return framed(context, fallback, plain: true);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: AppConfig.imageHeaders,
      fit: BoxFit.cover,
      fadeInDuration: const Duration(milliseconds: 180),
      memCacheWidth: (width * MediaQuery.devicePixelRatioOf(context)).round(),
      placeholder: (context, _) => framed(context, ColoredBox(color: _coverTonal(context)), plain: true),
      errorWidget: (context, _, _) => framed(context, fallback, plain: true),
      imageBuilder: (context, provider) => framed(context, Image(image: provider, fit: BoxFit.cover), plain: false),
    );
  }
}

/// 平装书左缘装订折痕 + 顶部/底部微渐变 + 极细内描边，让纯黑白灰书架里的封面更有实体书刊层次。
class _BookSpineOverlay extends StatelessWidget {
  const _BookSpineOverlay({required this.radius});

  final double radius;

  @override
  Widget build(BuildContext context) {
    final dark = _darkTheme(context);
    return IgnorePointer(
      child: Stack(fit: StackFit.expand, children: [
        const Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: 11,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                stops: [0, .24, .44, 1],
                colors: [Color(0x24000000), Color(0x3DFFFFFF), Color(0x1A000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            gradient: const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0, .22, .76, 1],
              colors: [Color(0x0F000000), Color(0x00000000), Color(0x00000000), Color(0x38000000)],
            ),
            border: Border.all(
              color: dark ? const Color(0x1FFFFFFF) : const Color(0x1A141518),
              width: .5,
            ),
          ),
        ),
      ]),
    );
  }
}

/// 统一纯黑白灰纸质书衣占位：无封面或加载失败时漫画与轻小说共用竖排宋体排印。
class _TitleCover extends StatelessWidget {
  const _TitleCover({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final dark = _darkTheme(context);
    final chars = title.trim();
    final compact = chars.length > 9 ? '${chars.substring(0, 8)}…' : chars;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark ? const [Color(0xFF28292E), Color(0xFF1D1E22)] : const [Color(0xFFEAEAE8), Color(0xFFDCDCD9)],
        ),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth < 52) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Text(
                  compact.length > 2 ? compact.substring(0, 2) : compact,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontFamily: 'serif', fontSize: 10, fontWeight: FontWeight.w600, color: _coverInk(context)),
                ),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 24, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Text(
                      compact.split('').join('\n'),
                      maxLines: 7,
                      overflow: TextOverflow.fade,
                      style: TextStyle(
                        fontFamily: 'serif',
                        fontSize: (c.maxWidth * .125).clamp(11.0, 15.0),
                        height: 1.18,
                        fontWeight: FontWeight.w600,
                        color: dark ? const Color(0xFFE8E9EC) : const Color(0xFF1C1D20),
                      ),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.only(top: 5),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: dark ? const Color(0x24FFFFFF) : const Color(0x24141518), width: .5)),
                  ),
                  child: Text(
                    chars,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 9.5, color: _coverInk(context)),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 示例轻小说的排印封面：雨后天色 + 竖排书名。
class SampleCover extends StatelessWidget {
  const SampleCover({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final s = c.maxWidth / 151;
        return DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF6F8FA6), Color(0xFFB9CBD0), Color(0xFFE9E4D4)],
              stops: [0, .55, 1],
            ),
          ),
          child: Stack(children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: c.maxHeight * .22,
              child: Container(height: 1.2 * s, color: const Color(0x80FFFFFF)),
            ),
            Positioned(
              right: 16 * s,
              top: 18 * s,
              child: Text(
                title.split('').join('\n'),
                style: TextStyle(
                  fontFamily: 'serif',
                  fontSize: 20 * s,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                  shadows: const [Shadow(color: Color(0x40263C40), blurRadius: 6)],
                ),
              ),
            ),
            Positioned(
              left: 14 * s,
              bottom: 14 * s,
              child: Text(
                '示例短篇',
                style: TextStyle(fontSize: 10 * s, color: const Color(0xFF4F6364), letterSpacing: 2 * s),
              ),
            ),
          ]),
        );
      });
}

/// 简单的分页加载器：列表 + 加载中 + 错误 + 是否还有更多。
class Pager<T> extends ChangeNotifier {
  Pager(this._fetch);

  final Future<PageResult<T>> Function(int offset) _fetch;

  final items = <T>[];
  bool loading = false;
  String? error;
  bool hasMore = true;
  int total = 0;
  int _generation = 0;
  bool _disposed = false;

  /// 切题材、退出页面时旧分页器会被立刻销毁，但它发出的请求还在路上；
  /// 回来时 `notifyListeners()` 会抛「used after being disposed」。
  /// 销毁后所有通知都吞掉，状态照常写入（对象已经没人引用，写完就回收）。
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++; // 让在途请求的结果落进「代数不符」，直接丢掉。
    super.dispose();
  }

  Future<void> loadMore() async {
    if (_disposed || loading || !hasMore) return;
    loading = true;
    error = null;
    notifyListeners();
    final gen = _generation;
    try {
      final page = await _fetch(items.length);
      if (gen != _generation) return;
      items.addAll(page.list);
      total = page.total;
      hasMore = page.list.isNotEmpty && page.hasMore;
    } catch (e) {
      if (gen != _generation) return;
      error = e.toString();
    } finally {
      if (gen == _generation) {
        loading = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() {
    _generation++;
    items.clear();
    loading = false;
    error = null;
    hasMore = true;
    return loadMore();
  }
}

/// 列表滚到底部附近时触发 [onEnd]。
bool onScrollEnd(ScrollNotification n, VoidCallback onEnd) {
  if (n.depth == 0 && n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 600) onEnd();
  return false;
}

/// 把第 [index] 条章节滚到视口里。列表是懒构建的，远处的行还不存在，
/// 所以先按固定行高 [rowExtent] 从第一行的位置估算并跳过去，再对齐到真实的行。
Future<void> revealChapterRow({required GlobalKey firstKey, required GlobalKey targetKey, required int index, required double rowExtent}) async {
  final built = targetKey.currentContext;
  if (built != null) {
    await Scrollable.ensureVisible(built, alignment: .35, duration: const Duration(milliseconds: 250));
    return;
  }
  final first = firstKey.currentContext;
  final box = first?.findRenderObject();
  if (first == null || box is! RenderBox || !box.attached) return;
  final position = Scrollable.of(first).position;
  final firstOffset = RenderAbstractViewport.of(box).getOffsetToReveal(box, 0).offset;
  final to = (firstOffset + index * rowExtent - position.viewportDimension * .35).clamp(position.minScrollExtent, position.maxScrollExtent);
  position.jumpTo(to);
  await WidgetsBinding.instance.endOfFrame;
  final target = targetKey.currentContext;
  if (target != null && target.mounted) await Scrollable.ensureVisible(target, alignment: .35, duration: const Duration(milliseconds: 200));
}
