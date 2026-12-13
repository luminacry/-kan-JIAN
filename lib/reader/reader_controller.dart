import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/api.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/reader_metrics.dart';
import '../core/store.dart';
import 'reader_models.dart';

/// 阅读器的数据层：管当前话、上一话、下一话的载入与预载。
///
/// 照搬 Mihon 的 `ReaderViewModel` 里和阅读直接相关的部分（Apache-2.0）：维护一个
/// 「当前 ± 相邻一话」的三话窗口，进入时就把两侧排进预载。翻到话尾时不用等网络，
/// 因为两话的页在视图里本来就是连续的一条。
class ReaderController extends ChangeNotifier {
  ReaderController({required this.pathWord, required this.group, this.offlineOnly = false});

  final String pathWord;
  final String group;
  final bool offlineOnly;

  ReaderChapter? _curr;
  ReaderChapter? _prev;
  ReaderChapter? _next;

  /// 按 uuid 缓存，来回翻时复用，不重复请求。
  final _cache = <String, ReaderChapter>{};

  /// 正在请求的 uuid，避免同一话并发请求两次。
  final _inflight = <String, Future<void>>{};
  final _damaged = <String>{};

  bool _disposed = false;

  /// 当前阅读位置：话内页下标。
  int pageIndex = 0;

  /// 页码专用通知器：条漫/单页翻页时只通知页码胶囊与进度滑块，
  /// 不触发整个阅读器页面和 `ReaderView` 重建。
  final pageNotifier = ValueNotifier<int>(0);

  /// 主动切话、跳页才重定位；滑动和相邻话预载保留原有视口。
  final positionRevision = ValueNotifier<int>(0);

  ReaderChapter? get current => _curr;
  ReaderChapter? get previous => _prev;
  ReaderChapter? get next => _next;

  /// 首次载入中（当前话还没有页，也没出错）。
  bool get loading => _curr != null && _curr!.pages == null && _curr!.state != ChapterState.error;

  String? get error => _curr?.error;
  bool get locked => _curr?.locked ?? false;

  ViewerChapters? get chapters => _curr == null ? null : ViewerChapters(curr: _curr!, prev: _prev, next: _next);

  @override
  void dispose() {
    pageNotifier.dispose();
    positionRevision.dispose();
    _disposed = true;
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// 进入某一话。已在缓存里的立即切换，否则先占位再载入。
  Future<void> open(String uuid, {int page = 0}) async {
    final target = _neighborOf(uuid)!;
    _curr = target;
    final revision = ++positionRevision.value;
    if (!target.isLoaded) {
      _prev = _next = null;
      setPage(page < 0 ? 0 : page);
      _notify();
      await _load(target);
      if (_disposed || !identical(_curr, target) || positionRevision.value != revision) return;
    }
    final count = target.pages?.length ?? 0;
    if (target.isLoaded) setPage(count == 0 ? 0 : page.clamp(0, count - 1));
    _rebuildWindow();
    _notify();
  }

  /// 阅读中翻到了相邻话（跨话接续时调用）。
  ///
  /// 不重新请求：预载好的那一话直接成为当前话，窗口整体平移一格。
  void promote(ReaderChapter target, {int page = 0}) {
    if (identical(target, _curr)) return;
    _curr = target;
    pageIndex = page;
    pageNotifier.value = page;
    _rebuildWindow();
    _notify();
  }

  /// 回到当前话的某一页（目录跳转、回到本话开头）。
  ///
  /// 只更新 [pageNotifier]，不调用 [_notify] 重建 `ReaderView` 与整棵阅读树，
  /// 避免在快速滑动条漫时每过一页就触发整页 rebuild。
  void setPage(int index) {
    if (pageIndex == index) return;
    pageIndex = index;
    pageNotifier.value = index;
  }

  /// 请求阅读区跳到第 [index] 页。
  void jumpTo(int index) {
    final pages = _curr?.pages;
    if (pages == null || pages.isEmpty) return;
    setPage(index.clamp(0, pages.length - 1));
    positionRevision.value++;
  }

  /// 以当前话为中心重建「当前 ±1」三话窗口。
  void _rebuildWindow() {
    final curr = _curr;
    if (curr == null) return;
    var previous = curr.chapter.prev;
    var next = curr.chapter.next;
    if ((previous == null || next == null) && curr.pages?.firstOrNull?.filePath != null) {
      final siblings = DownloadStore.instance.readyFor(pathWord).map((item) => item.chapter).where((chapter) =>
          chapter.groupPathWord == curr.chapter.groupPathWord && chapter.uuid != curr.uuid && !chapter.isLock);
      previous ??= siblings.where((chapter) => chapter.next == curr.uuid).singleOrNull?.uuid;
      next ??= siblings.where((chapter) => chapter.prev == curr.uuid).singleOrNull?.uuid;
    }
    _prev = _neighborOf(previous);
    _next = _neighborOf(next);
    _evictFar(curr);
    unawaited(_preloadNeighbors());
  }

  ReaderChapter? _neighborOf(String? uuid) {
    if (uuid == null) return null;
    return _cache[uuid] ??= ReaderChapter(Chapter(uuid: uuid, name: '', index: 0, size: 0, groupPathWord: group));
  }

  /// 预载窗口里还没载入的话。串行发送，避免一次打出两个请求。
  Future<void> _preloadNeighbors() async {
    for (final ch in [_prev, _next]) {
      if (_disposed) return;
      if (ch == null || ch.isLoaded || (ch != _prev && ch != _next)) continue;
      await _load(ch);
      // 预载完成后把过渡页换掉（过渡页 → 实际页），需要重画。
      if (ch == _prev || ch == _next) _notify();
    }
  }

  Future<void> _load(ReaderChapter ch) {
    final local = _download(ch.uuid);
    if (local != null) {
      return Future<void>.microtask(() => ch.fill(local.chapter, local.files, local: true));
    }
    if (offlineOnly) {
      ch
        ..state = ChapterState.error
        ..error = '请从离线目录选择已下载的章节。';
      return Future.value();
    }
    return _inflight.putIfAbsent(
      ch.uuid,
      () => _fetch(ch).whenComplete(() {
        _inflight.remove(ch.uuid);
      }),
    );
  }

  DownloadItem? _download(String uuid) {
    final item = DownloadStore.instance.find(pathWord, uuid);
    if (item == null || !item.isReady || item.chapter.isLock || _damaged.contains(item.id)) return null;
    if (!offlineOnly && item.saver != ReaderPrefs.instance.mangaSaver) return null;
    if (item.totalPages <= 0 || item.completedPages != item.totalPages || item.files.length != item.totalPages) return null;
    return item;
  }

  bool canReadLocally(String uuid) => _download(uuid) != null;

  Future<void> reportDamage(ReaderPage page) async {
    if (_disposed || page.filePath == null) return;
    final item = _download(page.chapter.uuid);
    if (item == null || item.files.elementAtOrNull(page.index) != page.filePath) return;
    _damaged.add(item.id);
    final store = DownloadStore.instance;
    await Future<void>.microtask(() => store.markDamaged(item, page.index));
  }

  Future<void> refreshQuality() async {
    final current = _curr;
    if (offlineOnly || current == null) return;
    var changed = false;
    for (final chapter in [_prev, current, _next]) {
      if (chapter == null || chapter.locked) continue;
      if ((chapter.pages?.firstOrNull?.filePath != null) == canReadLocally(chapter.uuid)) continue;
      chapter
        ..state = ChapterState.wait
        ..pages = null;
      changed = true;
    }
    if (changed) await open(current.uuid, page: pageIndex);
  }

  Future<void> _fetch(ReaderChapter ch) async {
    ch
      ..state = ChapterState.loading
      ..error = null;
    try {
      final c = await ReaderMetric.comic.track(() => MangaApi.instance.chapter(pathWord, ch.uuid));
      if (_disposed || ch.isLoaded) return;
      // 原地补齐：视图里已经拿到的引用仍然有效。
      final downloaded = _download(ch.uuid);
      if (!c.isLock && !c.chapter.isLock && downloaded != null) {
        ch.fill(downloaded.chapter, downloaded.files, local: true);
      } else {
        ch.fill(c.chapter, c.images, locked: c.isLock || c.chapter.isLock);
      }
    } catch (e) {
      if (_disposed || ch.isLoaded) return;
      ch
        ..state = ChapterState.error
        ..error = e.toString();
    }
  }

  /// 缓存里只留当前 ±1，其余释放页，避免长集数读下来内存堆积。
  void _evictFar(ReaderChapter curr) {
    final keep = <String>{curr.uuid, ?_prev?.uuid, ?_next?.uuid};
    _cache.removeWhere((uuid, ch) {
      if (keep.contains(uuid)) return false;
      ch
        ..pages = null
        ..state = ChapterState.wait;
      return false;
    });
  }

  /// 错误页上的重试：清掉当前话的状态重新载入。
  Future<void> retry() async {
    final curr = _curr;
    if (curr == null) return;
    curr
      ..state = ChapterState.wait
      ..error = null
      ..pages = null;
    await open(curr.uuid, page: pageIndex);
  }

  /// 重试某一话（跨话过渡页上的「重试」按钮用）。
  Future<void> retryChapter(ReaderChapter ch) async {
    ch
      ..state = ChapterState.wait
      ..error = null
      ..pages = null;
    _notify();
    await _load(ch);
    if (ch == _prev || ch == _next) _notify();
  }
}
