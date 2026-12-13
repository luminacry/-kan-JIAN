import 'dart:math' show min;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderSliverList, ScrollCacheExtent;

import '../ui/zoomable_page.dart';
import 'page_fit.dart';
import 'reader_controller.dart';
import 'reader_models.dart';
import 'reader_navigation.dart';
import 'reading_mode.dart';

/// 阅读区本体。分页和纵向滚动共用一个按阅读顺序排列的三话窗口。
class ReaderView extends StatelessWidget {
  const ReaderView({
    super.key,
    required this.controller,
    required this.mode,
    required this.navigation,
    required this.pageBuilder,
    required this.transitionBuilder,
    this.fit = PageFit.auto,
    this.onMenu,
  });

  final ReaderController controller;
  final ReadingMode mode;
  final ReaderNavigation navigation;
  final PageFit fit;
  final Widget Function(BuildContext context, ReaderPage page) pageBuilder;
  final Widget Function(BuildContext context, ChapterTransition transition) transitionBuilder;
  final VoidCallback? onMenu;

  static double pageWidth(double width, ReadingMode mode, PageFit fit) =>
      mode.stacked && fit == PageFit.auto ? min(width, 840.0) : width;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([controller, controller.positionRevision]),
        builder: (context, _) {
          final pages = controller.current?.pages;
          if (pages == null || pages.isEmpty) return const SizedBox.shrink();
          final revision = controller.positionRevision.value;
          final window = mode.stacked ? MediaQuery.sizeOf(context) : Size.zero;
          return _ReaderViewport(
            key: ValueKey((controller, mode, revision)),
            reader: this,
            revision: revision,
            viewport: Size(pageWidth(window.width, mode, fit), window.height),
            items: controller.chapters!.items,
            target: pages[controller.pageIndex.clamp(0, pages.length - 1)],
          );
        },
      );
}

class _ReaderViewport extends StatefulWidget {
  const _ReaderViewport({required super.key, required this.reader, required this.revision, required this.viewport, required this.items, required this.target});

  final ReaderView reader;
  final int revision;
  final Size viewport;
  final List<Object> items;
  final ReaderPage target;

  @override
  State<_ReaderViewport> createState() => _ReaderViewportState();
}

class _ReaderViewportState extends State<_ReaderViewport> {
  ReaderView get reader => widget.reader;
  ReaderController get controller => reader.controller;
  bool get _active => mounted && widget.revision == controller.positionRevision.value && TickerMode.valuesOf(context).enabled;

  var _before = GlobalKey();
  var _after = GlobalKey();
  late ReaderPage _origin = widget.target;
  late int _split = widget.items.indexOf(_origin);
  late ScrollController _scroll = _newController();
  bool _pendingRead = false;
  Object? _tapTarget;
  Object? _tapOrigin;

  ScrollController _newController({double offset = 0}) => reader.mode.stacked
      ? ScrollController(initialScrollOffset: offset, keepScrollOffset: false)
      : PageController(initialPage: _split, keepPage: false);

  @override
  void didUpdateWidget(_ReaderViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSplit = widget.items.indexOf(_origin);
    final resized = widget.viewport != oldWidget.viewport;
    if (reader.mode.stacked && nextSplit >= 0 && !resized) {
      _split = nextSplit;
      return;
    }
    final targetIndex = widget.items.indexOf(widget.target);
    if (!reader.mode.stacked && oldWidget.items.indexOf(widget.target) == targetIndex) return;

    final previous = _scroll;
    final start = reader.mode.stacked ? _pageStart(oldWidget.items.indexOf(widget.target)) : null;
    var offset = start != null && previous.hasClients ? previous.offset - start : 0.0;
    if (resized && start != null && !oldWidget.viewport.isEmpty) {
      final anchor = reader.mode.continuous ? .5 : 0.0;
      final scale = switch (reader.fit.resolve(mode: reader.mode)) {
        PageFit.height => widget.viewport.height / oldWidget.viewport.height,
        PageFit.original => 1.0,
        _ => widget.viewport.width / oldWidget.viewport.width,
      };
      offset = (offset + oldWidget.viewport.height * anchor) * scale - widget.viewport.height * anchor;
    }
    final pending = _tapTarget;
    final resume = pending is ReaderPage && widget.items.contains(pending) ? pending : null;
    _origin = resume ?? widget.target;
    _split = resume == null ? targetIndex : widget.items.indexOf(resume);
    _tapTarget = null;
    if (resized) {
      _before = GlobalKey();
      _after = GlobalKey();
    }
    _scroll = _newController(offset: offset);
    final replacement = _scroll;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previous.dispose();
      if (resume != null && identical(_scroll, replacement)) _adopt(resume);
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _adopt(Object item) {
    if (!_active || item is! ReaderPage) return;
    if (identical(item.chapter, controller.current)) {
      controller.setPage(item.index);
    } else {
      controller.promote(item.chapter, page: item.index);
    }
  }

  void _tap(TapUpDetails details) {
    if (!_active) return;
    final size = MediaQuery.sizeOf(context);
    final point = details.globalPosition;
    switch (reader.navigation.actionAt(Offset(point.dx / size.width, point.dy / size.height))) {
      case ReaderAction.menu:
        reader.onMenu?.call();
      case ReaderAction.forward:
        _move(1);
      case ReaderAction.backward:
        _move(-1);
    }
  }

  void _move(int direction) {
    if (!_active || !_scroll.hasClients) return;
    if (reader.mode.stacked) {
      final position = _scroll.position;
      var offset = position.pixels + direction * position.viewportDimension * .78;
      if (!reader.mode.continuous) {
        final current = _readingIndex();
        final adjacent = current == null ? null : _pageStart(current + direction);
        if (adjacent != null && (adjacent - position.pixels).abs() <= position.viewportDimension) {
          offset = adjacent;
        }
      }
      final target = offset.clamp(position.minScrollExtent, position.maxScrollExtent);
      _scroll.animateTo(target, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    } else {
      final pager = _scroll as PageController;
      final origin = _tapOrigin;
      final index = origin == null ? -1 : widget.items.indexOf(origin);
      final current = index >= 0 ? index : (pager.page ?? 0).round();
      final next = (current + direction).clamp(0, widget.items.length - 1);
      _tapTarget = widget.items[next];
      pager.animateToPage(next, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);
    }
  }

  RenderSliverList? _list(bool before) => (before ? _before : _after).currentContext?.findRenderObject() as RenderSliverList?;

  double? _pageStart(int index) {
    final before = index < _split;
    final list = _list(before);
    if (list == null) return null;
    final local = before ? _split - index - 1 : index - _split;
    for (var child = list.firstChild; child != null; child = list.childAfter(child)) {
      if (list.indexOf(child) != local) continue;
      final start = list.childScrollOffset(child)!;
      return before ? -start - child.size.height : start;
    }
    return null;
  }

  int? _readingIndex() {
    final halfScreen = _scroll.position.viewportDimension / 2;
    final continuous = reader.mode.continuous;
    final anchor = _scroll.offset + (continuous ? halfScreen : 0);
    final before = anchor < 0;
    final list = _list(before);
    if (list == null) return null;
    for (var child = list.firstChild; child != null; child = list.childAfter(child)) {
      final offset = list.childScrollOffset(child)!;
      final height = child.size.height;
      final start = before ? -offset - height : offset;
      if (anchor < start || anchor >= start + height) continue;
      final local = list.indexOf(child);
      final index = before ? _split - local - 1 : _split + local;
      if (continuous) return index;
      final remaining = start + height - anchor;
      if (remaining < height / 2 && remaining < halfScreen && index + 1 < widget.items.length) return index + 1;
      return index;
    }
    return null;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _pendingRead) return false;
    if (notification is! ScrollUpdateNotification && notification is! ScrollEndNotification) return false;
    _pendingRead = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingRead = false;
      if (!_active || !_scroll.hasClients) return;
      final index = _readingIndex();
      if (index != null) _adopt(widget.items[index]);
    });
    return false;
  }

  Widget _item(BuildContext context, int index) {
    final item = widget.items[index];
    var child = item is ReaderPage
        ? reader.pageBuilder(context, item)
        : reader.transitionBuilder(context, item as ChapterTransition);
    if (!reader.mode.stacked) {
      if (item is! ReaderPage) return child;
      return ZoomablePage(key: ValueKey((ObjectKey(item), MediaQuery.sizeOf(context))), child: child);
    }
    if (item is ReaderPage && widget.viewport.width < MediaQuery.sizeOf(context).width) {
      child = Center(child: SizedBox(width: widget.viewport.width, child: child));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: _tap,
      child: reader.mode.gap ? Padding(padding: const EdgeInsets.only(bottom: 8), child: child) : child,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!reader.mode.stacked) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: _tap,
        child: Listener(
          onPointerDown: (_) {
            _tapOrigin = _tapTarget;
            _tapTarget = null;
          },
          child: PageView.builder(
            key: ObjectKey(_scroll),
            controller: _scroll as PageController,
            reverse: reader.mode.reversed,
            physics: const BouncingScrollPhysics(),
            itemCount: widget.items.length,
            onPageChanged: (index) {
              if (identical(widget.items[index], _tapTarget)) _tapTarget = null;
              _adopt(widget.items[index]);
            },
            itemBuilder: _item,
          ),
        ),
      );
    }

    // 前半段向负偏移生长，预载上一话与图片高度变化都不会挤走零点上的目标页。
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: CustomScrollView(
        key: ObjectKey(_scroll),
        controller: _scroll,
        center: _after,
        reverse: reader.mode.reversed,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        scrollCacheExtent: const ScrollCacheExtent.pixels(2400),
        slivers: [
          SliverList.builder(key: _before, itemCount: _split, itemBuilder: (context, index) => _item(context, _split - index - 1)),
          SliverList.builder(key: _after, itemCount: widget.items.length - _split, itemBuilder: (context, index) => _item(context, _split + index)),
        ],
      ),
    );
  }
}
