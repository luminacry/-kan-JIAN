import 'dart:math' show min;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../core/reader_metrics.dart';
import 'novel_pages.dart';

/// 小说正文：左右分页（默认）或整章上下滚动。
///
/// 排版沿用设计稿：段间留白、不缩进、两端对齐。分页是按可用宽高用
/// [paginateNovel] 现算的，所以改字号、行距、转屏后都会重新分页，并按
/// 「已读字数」估算新的页码，不会跳回第一页。
class NovelBody extends StatefulWidget {
  const NovelBody({
    super.key,
    required this.contentId,
    required this.blocks,
    required this.style,
    required this.ink,
    required this.muted,
    required this.padding,
    required this.paged,
    this.initialProgress = 0,
    this.onProgress,
    this.onTapLeft,
    this.onTapCenter,
    this.onTapRight,
    this.header,
    this.endCard,
    this.imageBuilder,
  });

  /// 内容的身份（例如 `书号:章节 id`）。只有它变了才算换了一章，
  /// 否则父组件重建时传入的新列表会把分页结果冲掉。
  final String contentId;

  /// [String] 段落、[NovelImageBlock] 插图、[NovelEndBlock] 章末卡片的混合列表。
  final List<Object> blocks;
  final TextStyle style;
  final Color ink;
  final Color muted;

  /// 正文区域内边距：左右是留白，上下要避开顶栏和底栏。
  final EdgeInsets padding;

  /// true 为左右分页，false 为整章上下滚动。
  final bool paged;

  /// 上次读到这一章的百分比（0–1）。
  final double initialProgress;

  /// 页码变化时回调：当前页（从 1 开始）、总页数、百分比。
  final void Function(int page, int pages, double progress)? onProgress;

  /// 三个点按区。返回 true 表示外层已经处理（例如翻到上一章）。
  final bool Function()? onTapLeft;
  final VoidCallback? onTapCenter;
  final bool Function()? onTapRight;

  /// 章节标题，只出现在第一页顶部（滚动模式在顶部）。
  final Widget? header;

  /// 章末卡片（上一章 / 下一章 / 加入书架），放在 [NovelEndBlock] 里。
  final Widget? endCard;

  /// 插图渲染，宽度由正文决定。
  final Widget Function(String url, double width)? imageBuilder;

  @override
  State<NovelBody> createState() => NovelBodyState();
}

class NovelBodyState extends State<NovelBody> {
  static const _maxWidth = 700.0;
  PageController? _pager;
  final _scroll = ScrollController(keepScrollOffset: false);
  List<NovelPage> _pages = const [];
  Size _size = Size.zero;
  double _headerHeight = 0;
  int _index = 0;
  int? _anchor;
  late double _scrollProgress = widget.initialProgress;
  TextScaler _scaler = TextScaler.noScaling;

  int get page => _pages.isEmpty ? 1 : _index + 1;
  int get pages => _pages.isEmpty ? 1 : _pages.length;

  @override
  void didUpdateWidget(covariant NovelBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 只在「换了一章」或改排版时才重排；父组件每次 setState 都会给一个新列表，
    // 按列表身份比较会导致翻页时反复重算，页码永远回不到第一页之后。
    final reset = oldWidget.contentId != widget.contentId || oldWidget.paged != widget.paged;
    if (reset) {
      _pages = const [];
      _anchor = null;
      _scrollProgress = widget.initialProgress;
    }
    if (reset || oldWidget.style != widget.style) _size = Size.zero;
  }

  @override
  void dispose() {
    _pager?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _syncScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.paged || !_scroll.hasClients) return;
      final position = _scroll.position;
      final target = position.maxScrollExtent * _scrollProgress.clamp(0.0, 1.0);
      if (position.pixels != target) position.jumpTo(target);
      widget.onProgress?.call(1, 1, _scrollProgress);
    });
  }

  /// 按当前尺寸与排版重新分页；旧页还在时按已读字数找回位置。
  void _rebuild(BuildContext context) {
    if (!widget.paged) {
      _pages = const [];
      _syncScroll();
      return;
    }
    if (_size.isEmpty) return;
    if (_pages.isNotEmpty) {
      _anchor ??= _pages.take(_index).fold<int>(0, (total, page) => total + page.contentLength);
    }
    final header = widget.header;
    _headerHeight = header is NovelChapterHeader ? header.measureHeight(context, _size.width) : 0;
    _pages = ReaderMetric.layout.measure(() => paginateNovel(
      widget.blocks,
      style: DefaultTextStyle.of(context).style.merge(widget.style),
      width: _size.width,
      height: _size.height,
      headerHeight: _headerHeight,
      textScaler: _scaler,
    ));
    if (_pages.isEmpty) {
      _index = 0;
      return;
    }
    if (_anchor == null) {
      final progress = widget.initialProgress.clamp(0.0, 1.0);
      _index = ((_pages.length - 1) * progress).round();
    } else {
      var remaining = _anchor!;
      _index = 0;
      while (remaining > 0 && _index < _pages.length - 1) {
        remaining -= _pages[_index].contentLength;
        if (remaining < 0) break;
        _index++;
      }
    }
    _syncPager();
  }

  void _syncPager() {
    if (!widget.paged) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.paged) return;
      if (_pager?.hasClients ?? false) {
        _pager!.jumpToPage(_index);
      }
      widget.onProgress?.call(page, pages, _pages.length <= 1 ? 1 : _index / (_pages.length - 1));
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final available = constraints.deflate(widget.padding).biggest;
        final size = Size(min(available.width, _maxWidth), available.height);
        final scaler = MediaQuery.textScalerOf(context);
        if (size != _size || scaler != _scaler) {
          _size = size;
          _scaler = scaler;
          _rebuild(context);
        }
        if (size.isEmpty) return const SizedBox.shrink();
        final extra = (available.width - size.width) / 2;
        final padding = widget.padding.copyWith(left: widget.padding.left + extra, right: widget.padding.right + extra);
        return widget.paged ? _paged(padding) : _scrolled(padding);
      },
    );
  }

  Widget _paged(EdgeInsets padding) {
    if (_pages.isEmpty) {
      return const Center(child: CupertinoActivityIndicator());
    }
    final controller = _pager ??= PageController(initialPage: _index);
    return PageView.builder(
      controller: controller,
      itemCount: _pages.length,
      onPageChanged: (index) {
        if (_index == index) return;
        _anchor = null;
        _index = index;
        widget.onProgress?.call(page, pages, _pages.length <= 1 ? 1 : index / (_pages.length - 1));
      },
      itemBuilder: (context, index) => _pageView(_pages[index], index, padding),
    );
  }

  /// 点按分区：左右三分之一翻页，中间切换工具层。
  ///
  /// 这个手势必须放在每一页内部，不能盖在 PageView 上面——盖上去的
  /// [GestureDetector] 会把横向拖动一并吞掉，左右滑动就翻不了页了。
  void _handleTap(TapUpDetails details, BoxConstraints constraints) {
    final offset = details.localPosition.dx;
    final third = constraints.maxWidth / 3;
    if (offset < third) {
      if (widget.onTapLeft?.call() ?? false) return;
      if (_index > 0) _pager?.previousPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
      return;
    }
    if (offset > third * 2) {
      if (widget.onTapRight?.call() ?? false) return;
      if (_index < _pages.length - 1) _pager?.nextPage(duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
      return;
    }
    widget.onTapCenter?.call();
  }

  Widget _pageView(NovelPage page, int index, EdgeInsets padding) => LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => _handleTap(details, constraints),
          child: Padding(
            padding: padding,
            child: SingleChildScrollView(
              physics: page.isEmpty ? null : const NeverScrollableScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (index == 0 && widget.header != null) widget.header!,
                  _column(page.blocks, imageLimit: _size.height - (index == 0 ? _headerHeight : 0)),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _scrolled(EdgeInsets padding) => NotificationListener<ScrollEndNotification>(
        onNotification: (notification) {
          final metrics = notification.metrics;
          if (notification.depth != 0 || metrics.maxScrollExtent <= 0) return false;
          final progress = (metrics.pixels / metrics.maxScrollExtent).clamp(0.0, 1.0);
          if ((progress - _scrollProgress).abs() < 1e-6) return false;
          _scrollProgress = progress;
          widget.onProgress?.call(1, 1, progress);
          return false;
        },
        child: ListView(
          controller: _scroll,
          physics: const BouncingScrollPhysics(),
          padding: padding,
          children: [
            if (widget.header != null) widget.header!,
            _column(widget.blocks),
          ],
        ),
      );

  Widget _column(List<Object> blocks, {double imageLimit = double.infinity}) {
    final gap = (widget.style.fontSize ?? 18) * .9;
    final width = _size.width;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final b in blocks)
          // 滚动模式直接拿到原始段落字符串；分页模式拿到切好的 [NovelTextBlock]。
          if (b is String)
            Padding(
              padding: EdgeInsets.only(bottom: gap),
              child: Text(b, style: widget.style, textAlign: TextAlign.justify),
            )
          else if (b is NovelTextBlock)
            Padding(
              padding: EdgeInsets.only(bottom: b.paragraphEnd ? gap : 0),
              child: Text(b.text, style: widget.style, textAlign: TextAlign.justify),
            )
          else if (b is NovelImageBlock)
            Padding(
              padding: const EdgeInsets.only(bottom: kNovelImageGap),
              child: SizedBox(
                height: novelImageHeight(width, imageLimit),
                child: widget.imageBuilder?.call(b.url, width) ?? const Center(child: Icon(Icons.broken_image_outlined, size: 28)),
              ),
            )
          else if (b is NovelEndBlock)
            SizedBox(height: b.height, child: Center(child: widget.endCard)),
      ],
    );
  }
}

/// 页码：`3 / 31`，等宽数字不跳动。
class NovelPageLabel extends StatelessWidget {
  const NovelPageLabel({super.key, required this.page, required this.pages, required this.color});

  final int page;
  final int pages;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
        '$page / $pages',
        style: TextStyle(fontSize: 15, color: color, fontFeatures: const [FontFeature.tabularFigures()]),
      );
}

/// 章节头：小字章节号 + 大标题。
class NovelChapterHeader extends StatelessWidget {
  const NovelChapterHeader({super.key, required this.label, required this.title, required this.ink, required this.muted});

  final String label;
  final String title;
  final Color ink;
  final Color muted;

  static const _spacing = 6.0;
  static const _bottom = 20.0;
  TextStyle get _labelStyle => TextStyle(fontSize: 13, color: muted);
  TextStyle get _titleStyle => TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ink);

  double measureHeight(BuildContext context, double width) {
    final base = DefaultTextStyle.of(context).style;
    final painter = TextPainter(textDirection: Directionality.of(context), textScaler: MediaQuery.textScalerOf(context));
    double heightOf(String text, TextStyle style) {
      painter.text = TextSpan(text: text, style: base.merge(style));
      painter.layout(maxWidth: width);
      return painter.height;
    }

    final height = heightOf(label, _labelStyle) + _spacing + heightOf(title, _titleStyle) + _bottom;
    painter.dispose();
    return height;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: _bottom),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: _labelStyle),
            const SizedBox(height: _spacing),
            Text(title, style: _titleStyle),
          ],
        ),
      );
}
