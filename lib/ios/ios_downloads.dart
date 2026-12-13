import 'dart:io';

import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/downloads.dart';
import '../core/store.dart';
import '../ui/format.dart' show formatBytes;
import '../ui/icons.dart';
import '../ui/motion.dart';
import '../ui/tokens.dart' show Space;
import '../ui/widgets.dart' show ContentLane, coverHeightFor;
import 'ios_account.dart';
import 'ios_app.dart' show iosOpenDetail, iosOpenReader;
import 'ios_theme.dart';

Future<void> iosOpenDownloads(BuildContext context, {bool tasks = false}) =>
    Navigator.of(context).push(appRoute<void>((_) => IosDownloadsPage(tasks: tasks)));

Future<bool> ensureDownloadLogin(BuildContext context) async {
  if (ModalRoute.of(context)?.isCurrent != true) return false;
  final account = AccountService.instance;
  if (account.loggedIn) return true;
  final confirmed = await showAppConfirm(
    context,
    title: '登录后才能下载',
    message: '请先登录拷贝漫画账号。已下载的章节仍可离线阅读。',
    confirm: '去登录',
  );
  if (!confirmed || !context.mounted || ModalRoute.of(context)?.isCurrent != true) return false;
  final success = await Navigator.of(context).push(appRoute<bool>((_) => const IosAccountPage(returnAfterLogin: true)));
  return success == true && context.mounted && ModalRoute.of(context)?.isCurrent == true && account.loggedIn;
}

Future<T?> runDownloadAction<T>(BuildContext context, Future<T> Function() action) async {
  for (var attempt = 0; attempt < 2 && context.mounted; attempt++) {
    if (!await ensureDownloadLogin(context) || !context.mounted) return null;
    try {
      return await action();
    } on DownloadLoginRequired {
      continue;
    }
  }
  if (context.mounted) showIosToast(context, '登录已失效，请重新登录');
  return null;
}

int _bytes(Iterable<DownloadItem> items) => items.fold(0, (total, item) => total + item.bytes);

class IosDownloadsRow extends StatelessWidget {
  const IosDownloadsRow({super.key});

  @override
  Widget build(BuildContext context) {
    final store = DownloadStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final books = <String>{};
        var bytes = 0, pending = 0, paused = 0, failed = 0;
        for (final item in store.items) {
          switch (item.status) {
            case DownloadStatus.ready:
              books.add(item.comic.pathWord);
              bytes += item.bytes;
            case DownloadStatus.failed:
              failed++;
            case DownloadStatus.paused:
              paused++;
            case DownloadStatus.queued:
            case DownloadStatus.downloading:
              pending++;
          }
        }
        final status = failed > 0 ? '$failed 话失败' : pending > 0 ? '$pending 话下载中' : paused > 0 ? '$paused 话已暂停' : null;
        return IosRow(
          icon: 'download',
          title: '离线下载',
          subtitle: store.unavailable ? '暂时无法访问本地下载' : books.isEmpty ? '将章节保存到本机，随时阅读' : '${books.length} 部漫画 · ${formatBytes(bytes)}',
          valueWidget: status == null ? null : Text(status, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: IosColors.dockAccent)),
          onTap: () => iosOpenDownloads(context, tasks: status != null && books.isEmpty),
        );
      },
    );
  }
}

class IosDownloadsPage extends StatefulWidget {
  const IosDownloadsPage({super.key, this.tasks = false});

  final bool tasks;

  @override
  State<IosDownloadsPage> createState() => _IosDownloadsPageState();
}

class _IosDownloadsPageState extends State<IosDownloadsPage> {
  final _store = DownloadStore.instance;
  late bool _tasks = widget.tasks;
  bool _managing = false;
  final _selected = <String>{};

  void _manage(bool enabled) => setState(() {
    _managing = enabled;
    _selected.clear();
  });

  void _tab(int index) {
    _tasks = index == 1;
    _manage(false);
  }

  Future<void> _remove(List<DownloadItem> items, {required bool ready}) async {
    if (items.isEmpty) return;
    final ids = items.map((item) => item.id).toSet();
    final confirmed = await showAppConfirm(
      context,
      title: ready ? '删除 ${_selected.length} 部漫画的下载？' : items.length == 1 ? '取消「${items.first.chapter.name}」下载？' : '取消剩余 ${ids.length} 个任务？',
      message: ready
          ? '将释放 ${formatBytes(_bytes(items))}。保留书架和阅读进度，其他下载任务不受影响。'
          : '未完成的文件将被移除，已下载章节仍可离线阅读。要保留下载进度，请选择暂停。',
      confirm: ready ? '删除下载' : '取消下载',
      cancel: '保留',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    final current = _store.items.where((item) => ids.contains(item.id) && item.isReady == ready).toList();
    try {
      if (current.isNotEmpty) await _store.remove(current);
      if (mounted && ready) _manage(false);
    } catch (_) {
      if (mounted) showIosToast(context, '移除失败，请重试');
    }
  }

  Future<void> _toggleTask(DownloadItem item) async {
    try {
      if (item.status == DownloadStatus.failed || item.status == DownloadStatus.paused) {
        await runDownloadAction(context, () => _store.resume(item));
      } else if (!item.isReady) {
        await _store.pause(item);
      }
    } catch (_) {
      if (mounted) showIosToast(context, '无法更改下载状态，请重试');
    }
  }

  Future<void> _openBook(List<DownloadItem> items) async {
    final comic = items.first.comic;
    final selected = await showAppSheet<DownloadItem>(context, (sheet) => _BookSheet(
      items: items,
      onMore: () async {
        if (ModalRoute.of(sheet)?.isCurrent != true) return;
        Navigator.pop(sheet);
        await iosOpenDetail(context, comic);
        if (mounted) setState(() {});
      },
    ));
    if (selected == null || !mounted) return;
    final chapter = selected.chapter;
    if (_store.find(comic.pathWord, chapter.uuid)?.isReady != true) {
      showIosToast(context, '本地章节已不可用');
      return;
    }
    final entry = LibraryStore.instance.entry(comic.pathWord);
    await iosOpenReader(context, comic: comic, group: chapter.groupPathWord, chapterUuid: chapter.uuid,
        initialPage: entry?.chapterUuid == chapter.uuid ? entry!.page : 0, offlineOnly: true);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: IosColors.bg,
    body: ContentLane(child: SafeArea(child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.page),
      child: ListenableBuilder(listenable: _store, builder: (context, _) {
        final ready = <DownloadItem>[];
        final tasks = <DownloadItem>[];
        final books = <String, List<DownloadItem>>{};
        for (final item in _store.items) {
          if (item.isReady) {
            ready.add(item);
            (books[item.comic.pathWord] ??= []).add(item);
          } else {
            tasks.add(item);
          }
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: Space.x1),
          SizedBox(height: 48, child: NavigationToolbar(
            leading: Center(widthFactor: 1, child: GlassButton(icon: 'chevronLeft', label: '返回', onTap: () => Navigator.pop(context))),
            middle: Text('离线下载', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.ink)),
            trailing: (_tasks ? tasks.isNotEmpty : books.isNotEmpty)
                ? TextAction(
                    label: _tasks ? '取消任务' : _managing ? '完成' : '管理',
                    color: IosColors.dockAccent,
                    onTap: _tasks ? () => _remove(tasks, ready: false) : () => _manage(!_managing),
                  )
                : null,
          )),
          const SizedBox(height: Space.x3),
          IosSegmented(options: const ['已下载', '任务'], counts: [null, tasks.isEmpty ? null : tasks.length], selected: _tasks ? 1 : 0, onChanged: _tab),
          Expanded(child: CustomScrollView(
            key: PageStorageKey(_tasks),
            physics: const BouncingScrollPhysics(),
            slivers: [
              if (tasks.isEmpty && books.isEmpty && _store.unavailable)
                const SliverFillRemaining(hasScrollBody: false, child: Center(child: Unavailable(
                  icon: 'database', title: '暂时无法访问本地下载', message: '请检查本机存储空间，重启应用后再试。',
                )))
              else if (_tasks)
                ..._taskList(tasks, ready.isNotEmpty)
              else
                ..._bookList(books.values.toList(), ready),
              const SliverToBoxAdapter(child: SizedBox(height: Space.x6)),
            ],
          )),
          if (_managing && books.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.x3),
              child: _BottomButton(
                label: _selected.isEmpty ? '删除已选' : '删除已选 · ${_selected.length} 部',
                onTap: _selected.isEmpty ? null : () => _remove(ready.where((item) => _selected.contains(item.comic.pathWord)).toList(), ready: true),
              ),
            ),
        ]);
      }),
    ))),
  );

  List<Widget> _bookList(List<List<DownloadItem>> books, List<DownloadItem> ready) {
    if (books.isEmpty) {
      return const [SliverFillRemaining(hasScrollBody: false, child: Center(child: Unavailable(
        icon: 'download', title: '还没有离线漫画', message: '登录拷贝漫画账号后，在漫画详情页点击下载按钮，选择要离线阅读的章节。',
      )))];
    }
    return [
      _heading('${books.length} 部漫画 · ${ready.length} 话', '已用 ${formatBytes(_bytes(ready))}'),
      _section(books.length, (context, index) {
        final items = books[index];
        final comic = items.first.comic;
        final path = comic.pathWord;
        final entry = LibraryStore.instance.entry(path);
        final current = items.where((item) => item.chapter.uuid == entry?.chapterUuid).firstOrNull;
        return Pressable(
          onTap: () {
            if (!_managing) {
              _openBook(items);
              return;
            }
            setState(() {
              if (!_selected.add(path)) _selected.remove(path);
            });
          },
          child: Padding(padding: const EdgeInsets.all(14), child: Row(children: [
            _cover(items),
            const SizedBox(width: Space.x3),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _title(comic.name),
              const SizedBox(height: Space.x1),
              _meta('${items.length} 话 · ${formatBytes(_bytes(items))}'),
              _meta(current != null ? '读至${current.chapter.name}' : entry?.started == true ? '上次阅读的章节未下载' : '未开始阅读'),
            ])),
            const SizedBox(width: Space.x2),
            if (_managing)
              Icon(_selected.contains(path) ? Icons.check_circle : Icons.radio_button_unchecked, color: _selected.contains(path) ? IosColors.dockAccent : IosColors.muted)
            else
              AppIcon('right', size: 15, color: IosColors.muted),
          ])),
        );
      }),
      SliverToBoxAdapter(child: Padding(
        padding: const EdgeInsets.only(top: Space.x4),
        child: Center(child: _meta('清理图片缓存不会删除已下载章节')),
      )),
    ];
  }

  List<Widget> _taskList(List<DownloadItem> tasks, bool hasBooks) {
    if (tasks.isEmpty) {
      return [SliverFillRemaining(hasScrollBody: false, child: Center(child: Unavailable(
        icon: 'download', title: '暂无下载任务', message: hasBooks ? '下载完成的章节可以随时离线阅读。' : '在漫画详情选择章节后，下载进度会显示在这里。',
        actions: [if (hasBooks) TextAction(label: '查看已下载', color: IosColors.dockAccent, onTap: () => _tab(0))],
      )))];
    }
    final sections = <Widget>[];
    for (final group in const {
      DownloadStatus.downloading: '正在下载', DownloadStatus.queued: '等待中', DownloadStatus.paused: '已暂停', DownloadStatus.failed: '下载失败',
    }.entries) {
      final jobs = tasks.where((item) => item.status == group.key).toList();
      if (jobs.isEmpty) continue;
      sections.add(_heading('${group.value} · ${jobs.length} 话', ''));
      sections.add(_section(jobs.length, (context, index) => _taskRow(jobs[index])));
    }
    return sections;
  }

  Widget _taskRow(DownloadItem item) {
    final active = item.status == DownloadStatus.downloading;
    final retry = item.status == DownloadStatus.failed;
    final resume = item.status == DownloadStatus.paused;
    final pages = item.totalPages;
    final progress = pages > 0 ? (item.completedPages / pages).clamp(0.0, 1.0) : 0.0;
    final count = pages > 0 ? '${item.completedPages} / $pages 页' : '正在获取页数';
    final name = item.chapter.name;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, Space.x3, Space.x1, Space.x3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (active) ...[_cover([item], width: 48), const SizedBox(width: Space.x3)],
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _title(item.comic.name),
            _meta(name),
            _meta([item.saver ? '省流画质' : '标准画质', if (!active && pages > 0) count].join(' · ')),
          ])),
          IconButton(
            tooltip: retry ? '重试下载' : resume ? '继续下载' : '暂停下载',
            onPressed: () => _toggleTask(item),
            style: active ? IconButton.styleFrom(backgroundColor: IosColors.dockAccent.withValues(alpha: .11)) : null,
            icon: Icon(retry ? Icons.refresh_rounded : resume ? Icons.play_arrow_rounded : Icons.pause_rounded, color: IosColors.dockAccent),
          ),
          IconButton(tooltip: '取消$name下载', icon: AppIcon('close', size: 18, color: IosColors.muted), onPressed: () => _remove([item], ready: false)),
        ]),
        if (active) ...[
          const SizedBox(height: Space.x3),
          Padding(padding: const EdgeInsets.only(right: 10), child: LinearProgressIndicator(
            value: progress, minHeight: 6, color: IosColors.dockAccent, backgroundColor: IosColors.faint, borderRadius: BorderRadius.circular(3),
          )),
          const SizedBox(height: Space.x1),
          Padding(padding: const EdgeInsets.only(right: 10), child: Row(children: [
            Expanded(child: _meta(count)),
            if (pages > 0) _meta('${(progress * 100).round()}%'),
          ])),
        ],
        if (retry) _meta(item.error ?? '下载未完成，请重试', lines: 2),
      ]),
    );
  }
}

Widget _title(String text) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: IosColors.ink));

Widget _meta(String text, {int lines = 1}) => Text(text, maxLines: lines, overflow: TextOverflow.ellipsis,
    style: TextStyle(fontSize: 13, height: 1.5, color: IosColors.muted));

Widget _heading(String title, String detail) => SliverToBoxAdapter(child: Padding(
  padding: const EdgeInsets.fromLTRB(Space.x1, Space.x5, Space.x1, Space.x2),
  child: Row(children: [Expanded(child: _meta(title)), if (detail.isNotEmpty) _meta(detail)]),
));

Widget _section(int count, IndexedWidgetBuilder builder) => DecoratedSliver(
  decoration: BoxDecoration(color: IosColors.surface, borderRadius: BorderRadius.circular(18)),
  sliver: SliverList.separated(
    itemCount: count,
    itemBuilder: builder,
    separatorBuilder: (context, index) => Divider(height: 1, thickness: .5, color: IosColors.line, indent: 14, endIndent: 14),
  ),
);

Widget _cover(List<DownloadItem> items, {double width = 56}) {
  final path = items.map((item) => item.coverPath).whereType<String>().firstOrNull;
  final fallback = Center(child: AppIcon('book', color: IosColors.muted));
  return Container(
    width: width,
    height: coverHeightFor(width),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(color: IosColors.faint, borderRadius: BorderRadius.circular(8)),
    child: path == null ? fallback : Image.file(
      File(path),
      key: ValueKey((path, items.first.completedPages > 0)),
      cacheWidth: (width * 3).round(),
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => fallback,
    ),
  );
}

class _BookSheet extends StatelessWidget {
  const _BookSheet({required this.items, required this.onMore});

  final List<DownloadItem> items;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final comic = items.first.comic;
    final entry = LibraryStore.instance.entry(comic.pathWord);
    final groups = <String, List<DownloadItem>>{};
    for (final item in items) {
      (groups[item.chapter.groupPathWord] ??= []).add(item);
    }
    for (final group in groups.values) {
      group.sort((left, right) => left.chapter.index.compareTo(right.chapter.index));
    }
    final current = items.where((item) => item.chapter.uuid == entry?.chapterUuid).firstOrNull;
    final target = current ?? groups.values.first.first;
    final height = MediaQuery.sizeOf(context).height;
    final padding = MediaQuery.paddingOf(context);
    return Container(
      constraints: BoxConstraints(maxHeight: height < 500 ? height - padding.top - 10 : height * .84),
      padding: EdgeInsets.fromLTRB(Space.page, 10, Space.page, padding.bottom + Space.x3),
      decoration: BoxDecoration(color: IosColors.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: Container(width: 38, height: 4, decoration: BoxDecoration(color: IosColors.muted.withValues(alpha: .5), borderRadius: BorderRadius.circular(2)))),
        Row(children: [
          Expanded(child: Text(comic.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: IosColors.ink))),
          IconButton(tooltip: '关闭', style: IconButton.styleFrom(backgroundColor: IosColors.faint), onPressed: () => Navigator.maybePop(context), icon: AppIcon('close', color: IosColors.muted, size: 18)),
        ]),
        Flexible(child: CustomScrollView(shrinkWrap: true, slivers: [
          SliverToBoxAdapter(child: Row(children: [
            _cover(items, width: 46),
            const SizedBox(width: Space.x3),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _meta('已下载 ${items.length} 话 · ${formatBytes(_bytes(items))}', lines: 2),
              _meta('已保存在此设备，可离线阅读', lines: 2),
            ])),
            TextAction(label: '在线选话', color: IosColors.dockAccent, onTap: onMore),
          ])),
          for (final group in groups.values) ...[
            _heading(group.first.groupName, '${group.length} 话'),
            SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 112, mainAxisExtent: 48, crossAxisSpacing: Space.x2, mainAxisSpacing: Space.x2,
              ),
              itemCount: group.length,
              itemBuilder: (context, index) {
                final item = group[index];
                final selected = item == current;
                return Pressable(
                  semanticLabel: '离线阅读${item.chapter.name}',
                  onTap: () => Navigator.pop(context, item),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: Space.x1),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: selected ? IosColors.dockAccent : IosColors.faint, borderRadius: BorderRadius.circular(12)),
                    child: Text(item.chapter.name, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: selected ? IosColors.onAccent : IosColors.ink)),
                  ),
                );
              },
            ),
          ],
        ])),
        const SizedBox(height: Space.x4),
        _BottomButton(label: '${current == null ? '开始阅读' : '继续阅读'} · ${target.chapter.name}', onTap: () => Navigator.pop(context, target)),
      ]),
    );
  }
}

class _BottomButton extends StatelessWidget {
  const _BottomButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    haptic: true,
    child: Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: Space.x4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: IosColors.invert, borderRadius: BorderRadius.circular(16)),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: IosColors.onAccent)),
    ),
  );
}
