import 'package:flutter/cupertino.dart' show CupertinoActivityIndicator;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/chapter_browser.dart';
import '../core/downloads.dart';
import '../core/models.dart';
import '../core/store.dart';
import '../ui/icons.dart';
import 'ios_downloads.dart' show ensureDownloadLogin;
import 'ios_theme.dart';

typedef DownloadSelection = ({ComicGroup group, List<Chapter> chapters, bool saver});

Color get _savedColor => IosColors.isDark ? const Color(0xFF54DAAC) : const Color(0xFF008457);

class IosDownloadBadge extends StatefulWidget {
  const IosDownloadBadge({super.key, required this.pathWord, required this.chapterUuid, required this.compact});

  final String pathWord;
  final String chapterUuid;
  final bool compact;

  @override
  State<IosDownloadBadge> createState() => _IosDownloadBadgeState();
}

class _IosDownloadBadgeState extends State<IosDownloadBadge> {
  final _store = DownloadStore.instance;
  DownloadStatus? _status;

  DownloadStatus? get _current => _store.find(widget.pathWord, widget.chapterUuid)?.status;

  @override
  void initState() {
    super.initState();
    _status = _current;
    _store.addListener(_refresh);
  }

  @override
  void didUpdateWidget(IosDownloadBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    _status = _current;
  }

  void _refresh() {
    final status = _current;
    if (status != _status) setState(() => _status = status);
  }

  @override
  void dispose() {
    _store.removeListener(_refresh);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_status == null) return const SizedBox.shrink();
    final (label, icon) = switch (_status!) {
      DownloadStatus.ready => ('已下载', 'check'),
      DownloadStatus.queued => ('排队中', 'history'),
      DownloadStatus.downloading => ('下载中', 'download'),
      DownloadStatus.paused => ('已暂停', 'history'),
      DownloadStatus.failed => ('下载失败', 'info'),
    };
    return Semantics(
      label: label,
      excludeSemantics: true,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(width: 8),
        AppIcon(icon, color: _status == DownloadStatus.ready ? _savedColor : IosColors.muted, size: 15, stroke: 2),
        if (!widget.compact && MediaQuery.sizeOf(context).width >= 360)
          Text(' $label', style: TextStyle(fontSize: 12, color: IosColors.muted)),
      ]),
    );
  }
}

class IosDownloadPicker extends StatefulWidget {
  const IosDownloadPicker({super.key, required this.comic, required this.browser, this.progress});

  final ComicBrief comic;
  final ChapterBrowser browser;
  final ShelfEntry? progress;

  @override
  State<IosDownloadPicker> createState() => _IosDownloadPickerState();
}

class _IosDownloadPickerState extends State<IosDownloadPicker> {
  final _store = DownloadStore.instance;
  final _pages = <(String, int), Future<List<Chapter>>>{};
  final _selected = <String, Chapter>{};
  final _gridScroll = ScrollController();
  late final _groups = widget.browser.groups;
  late final _descending = widget.browser.descending;
  late Map<String, DownloadStatus> _status;
  late ComicGroup _group;
  late int _range;
  int _generation = 0;
  bool _saver = ReaderPrefs.instance.mangaSaver;
  bool _error = false;
  List<Chapter>? _items;
  List<Chapter> _preset = const [];

  List<(int, int)> get _ranges => chapterRanges(_group.count, size: ChapterBrowser.rangeSize);

  int get _start {
    final progress = widget.progress;
    if ((progress?.group ?? 'default') != _group.pathWord) return 0;
    return (progress?.chapterIndex ?? -1) + 1;
  }

  Map<String, DownloadStatus> _statuses() => {
    for (final item in _store.items)
      if (item.comic.pathWord == widget.comic.pathWord) item.chapter.uuid: item.status,
  };

  bool _available(Chapter chapter) => chapter.uuid.trim().isNotEmpty && !chapter.isLock && !_status.containsKey(chapter.uuid)
      && (chapter.groupPathWord.isEmpty || chapter.groupPathWord == _group.pathWord);

  @override
  void initState() {
    super.initState();
    _status = _statuses();
    _store.addListener(_refresh);
    final browser = widget.browser;
    final cached = browser.items;
    final range = browser.currentRange;
    if (cached != null && range != null) {
      _pages[(browser.group, range.$1)] = Future.value(_descending ? cached.reversed.toList() : cached);
    }
    _openGroup(_groups.firstWhere((group) => group.pathWord == browser.group));
  }

  void _refresh() {
    final next = _statuses();
    if (mapEquals(_status, next)) return;
    setState(() {
      _status = next;
      _selected.removeWhere((_, chapter) => !_available(chapter));
      _preset = _preset.where(_available).toList();
    });
  }

  @override
  void dispose() {
    _store.removeListener(_refresh);
    _gridScroll.dispose();
    super.dispose();
  }

  void _openGroup(ComicGroup group) {
    _group = group;
    _selected.clear();
    _preset = const [];
    final range = _ranges.isEmpty ? 0 : (_start ~/ ChapterBrowser.rangeSize).clamp(0, _ranges.length - 1);
    _openRange(range, suggest: true);
  }

  Future<List<Chapter>> _page(String group, (int, int) range) {
    final key = (group, range.$1);
    return _pages.putIfAbsent(key, () async {
      try {
        final result = await MangaApi.instance.chapters(widget.comic.pathWord, group, offset: range.$1, limit: range.$2);
        return result.list;
      } catch (_) {
        _pages.remove(key);
        rethrow;
      }
    });
  }

  Future<void> _openRange(int index, {bool suggest = false}) async {
    final generation = ++_generation;
    final ranges = _ranges;
    setState(() {
      _range = index;
      _error = false;
      _items = ranges.isEmpty ? const [] : null;
    });
    if (ranges.isEmpty) return;
    try {
      final page = await _page(_group.pathWord, ranges[index]);
      if (!mounted || generation != _generation) return;
      if (suggest) {
        final candidates = page.where((chapter) => chapter.index >= _start && _available(chapter)).take(5).toList();
        if (candidates.length < 5 && index + 1 < ranges.length) {
          try {
            final next = await _page(_group.pathWord, ranges[index + 1]);
            if (!mounted || generation != _generation) return;
            candidates.addAll(next.where(_available).take(5 - candidates.length));
          } catch (_) {
            if (!mounted || generation != _generation) return;
          }
        }
        _preset = candidates.where(_available).toList();
        _select(_preset);
      }
      setState(() => _items = _descending ? page.reversed.toList() : page);
      if (suggest) _focusPreset();
    } catch (_) {
      if (mounted && generation == _generation) setState(() => _error = true);
    }
  }

  void _focusPreset() {
    if (_preset.isEmpty) return;
    final range = _preset.first.index ~/ ChapterBrowser.rangeSize;
    if (range != _range && range < _ranges.length) {
      _openRange(range).then((_) {
        if (mounted && !_error && range == _range) _focusPreset();
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_gridScroll.hasClients || _preset.isEmpty || _range != range) return;
      final position = _items?.indexWhere((chapter) => chapter.uuid == _preset.first.uuid) ?? -1;
      final offset = (position ~/ 5 - 1) * 52.0;
      _gridScroll.jumpTo(offset.clamp(0.0, _gridScroll.position.maxScrollExtent));
    });
  }

  void _select(Iterable<Chapter> chapters) {
    for (final chapter in chapters) {
      _selected[chapter.uuid] = chapter;
    }
  }

  Future<void> _submit() async {
    if (_selected.isEmpty || !await ensureDownloadLogin(context) || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true || _selected.isEmpty) return;
    final chapters = _selected.values.toList()..sort((first, second) => first.index.compareTo(second.index));
    Navigator.pop<DownloadSelection>(context, (group: _group, chapters: chapters, saver: _saver));
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final safe = MediaQuery.paddingOf(context);
    final height = screen.height - safe.top - safe.bottom - 10;
    final compact = height < 505;
    final inset = screen.width < 360 ? 14.0 : 20.0;
    return Container(
      constraints: BoxConstraints(maxHeight: height + safe.bottom),
      padding: EdgeInsets.fromLTRB(inset, 10, inset, safe.bottom + 12),
      decoration: BoxDecoration(color: IosColors.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(28))),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 38, height: 4, decoration: BoxDecoration(color: IosColors.muted.withValues(alpha: .5), borderRadius: BorderRadius.circular(2))),
        if (compact)
          Flexible(child: SingleChildScrollView(child: Column(children: [_header(), _grid(scrollable: false), _controls()])))
        else ...[
          _header(),
          Flexible(child: _grid(scrollable: true)),
          _controls(),
        ],
        _submitButton(),
      ]),
    );
  }

  Widget _header() {
    final saved = _status.values.where((status) => status == DownloadStatus.ready).length;
    final progress = widget.progress?.chapterName;
    final summary = [widget.comic.name, if (progress != null && progress.isNotEmpty) '读至$progress', '已下载 $saved 话'].join(' · ');
    final available = _items?.where(_available).toList() ?? const [];
    final all = available.isNotEmpty && available.every((chapter) => _selected.containsKey(chapter.uuid));
    final ranges = _ranges;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('下载章节', style: TextStyle(color: IosColors.ink, fontSize: 21, fontWeight: FontWeight.w700)),
            const SizedBox(height: 3),
            Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: IosColors.muted, fontSize: 13)),
          ])),
          Pressable(
            semanticLabel: '关闭',
            onTap: () => Navigator.maybePop(context),
            child: Container(width: 36, height: 36, decoration: BoxDecoration(color: IosColors.faint, shape: BoxShape.circle), child: Center(child: AppIcon('xmark', size: 20, color: IosColors.muted))),
          ),
        ]),
      ),
      _presetButton(),
      Row(children: [
        Expanded(child: UnderlineTabs(
          padding: EdgeInsets.zero,
          options: [for (final group in _groups) group.name],
          counts: [for (final group in _groups) group.count],
          selected: _groups.indexOf(_group),
          onChanged: (index) => _openGroup(_groups[index]),
        )),
        TextAction(
          label: ranges.length > 1 ? (all ? '取消本段' : '本段全选') : (all ? '取消全选' : '全选'),
          color: IosColors.dockAccent,
          onTap: available.isEmpty ? null : () => setState(() {
            if (all) {
              for (final chapter in available) {
                _selected.remove(chapter.uuid);
              }
            } else {
              _select(available);
            }
          }),
        ),
      ]),
      if (ranges.length > 1)
        SizedBox(
          height: 42,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: ranges.length,
            itemBuilder: (context, position) {
              final index = _descending ? ranges.length - 1 - position : position;
              final selected = index == _range;
              return Pressable(
                onTap: () => _openRange(index),
                child: Container(
                  alignment: Alignment.center,
                  margin: const EdgeInsets.only(top: 6, right: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(color: selected ? IosColors.faint : Colors.transparent, borderRadius: BorderRadius.circular(12)),
                  child: Text(ChapterBrowser.rangeLabel(ranges[index]), style: TextStyle(fontSize: 14, color: selected ? IosColors.ink : IosColors.muted)),
                ),
              );
            },
          ),
        ),
      const SizedBox(height: 12),
    ]);
  }

  Widget _presetButton() {
    final enabled = _preset.isNotEmpty;
    final selected = enabled && _preset.length == _selected.length && _preset.every((chapter) => _selected.containsKey(chapter.uuid));
    final accent = IosColors.dockAccent;
    final title = enabled ? '接下来 ${_preset.length} 话' : (_items == null ? '接下来 5 话' : '暂无后续章节');
    var hint = '';
    if (enabled) {
      final first = _preset.first.index + 1;
      final last = _preset.last.index + 1;
      hint = first == last ? '第 $first 话' : (last - first + 1 == _preset.length ? '第 $first–$last 话' : '已跳过不可选章节');
    }
    return Pressable(
      onTap: !enabled ? null : () {
        setState(() {
          _selected.clear();
          if (!selected) _select(_preset);
        });
        if (!selected) _focusPreset();
      },
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: accent.withValues(alpha: IosColors.isDark ? .15 : .08), borderRadius: BorderRadius.circular(15)),
        child: Row(children: [
          Icon(Icons.keyboard_double_arrow_right_rounded, color: accent, size: 19),
          const SizedBox(width: 6),
          Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: accent)),
          const SizedBox(width: 6),
          Expanded(child: Text(hint, textAlign: TextAlign.end, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: accent))),
          const SizedBox(width: 6),
          Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked, size: 21, color: accent),
        ]),
      ),
    );
  }

  Widget _grid({required bool scrollable}) {
    final items = _items;
    if (_error || items == null || items.isEmpty) {
      return SizedBox(height: 90, child: Center(child: _error
          ? TextAction(label: '目录加载失败，点按重试', onTap: () => _openRange(_range, suggest: _preset.isEmpty && _selected.isEmpty))
          : items == null ? const CupertinoActivityIndicator() : Text('本组暂无章节', style: TextStyle(color: IosColors.muted))));
    }
    return GridView.builder(
      controller: scrollable ? _gridScroll : null,
      physics: scrollable ? null : const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      shrinkWrap: true,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 5, mainAxisExtent: 44, crossAxisSpacing: 8, mainAxisSpacing: 8),
      itemCount: items.length,
      itemBuilder: (context, index) => _tile(items[index]),
    );
  }

  Widget _tile(Chapter chapter) {
    final available = _available(chapter);
    final selected = _selected.containsKey(chapter.uuid);
    final saved = _status[chapter.uuid] == DownloadStatus.ready;
    final queued = !saved && _status.containsKey(chapter.uuid);
    final state = available ? (selected ? '已选' : '') : (saved ? '已下载' : queued ? '已在任务中' : '不可下载');
    return Pressable(
      semanticLabel: '${chapter.name} $state'.trim(),
      dimWhenDisabled: false,
      onTap: !available ? null : () => setState(() {
        if (selected) {
          _selected.remove(chapter.uuid);
        } else {
          _selected[chapter.uuid] = chapter;
        }
      }),
      child: DecoratedBox(
        decoration: BoxDecoration(color: selected ? IosColors.dockAccent : IosColors.faint, borderRadius: BorderRadius.circular(12)),
        child: Stack(alignment: Alignment.center, children: [
          Text('${chapter.index + 1}'.padLeft(2, '0'), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: selected ? IosColors.onAccent : available ? IosColors.ink : IosColors.muted)),
          if (!available)
            Positioned(top: 3, right: 3, child: AppIcon(saved ? 'check' : queued ? 'history' : 'lock', color: saved ? _savedColor : IosColors.muted, size: 12, stroke: 2)),
        ]),
      ),
    );
  }

  Widget _controls() {
    final style = TextStyle(fontSize: 12, color: IosColors.muted);
    return Column(children: [
      SizedBox(height: 42, child: Row(children: [
        AppIcon('check', color: _savedColor, size: 15, stroke: 2),
        Text(' 已下载', style: style),
        const SizedBox(width: 10),
        AppIcon('lock', color: IosColors.muted, size: 13),
        Text(' 不可下载', style: style),
        const Spacer(),
        Text('已选 ${_selected.length} 话', style: style),
      ])),
      Divider(height: 1, color: IosColors.line),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(children: [
          Text('下载画质', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IosColors.ink)),
          const Spacer(),
          SizedBox(width: 132, child: IosSegmented(compact: true, options: const ['省流', '标准'], selected: _saver ? 0 : 1, onChanged: (index) => setState(() => _saver = index == 0))),
        ]),
      ),
    ]);
  }

  Widget _submitButton() {
    var label = _selected.isEmpty ? '请选择要下载的章节' : '下载 ${_selected.length} 话';
    if (_selected.isNotEmpty && _selected.values.every((chapter) => chapter.size > 0)) {
      final pages = _selected.values.fold(0, (total, chapter) => total + chapter.size);
      final mb = pages * (_saver ? .36 : .71);
      final size = mb >= 1024 ? '${(mb / 1024).toStringAsFixed(1)} GB' : '${mb.ceil()} MB';
      label += ' · 约 $size';
    }
    return Pressable(
      haptic: true,
      onTap: _selected.isEmpty ? null : _submit,
      child: Container(
        height: 50,
        decoration: BoxDecoration(color: IosColors.invert, borderRadius: BorderRadius.circular(16)),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          AppIcon('download', color: IosColors.onAccent, size: 18, stroke: 2),
          const SizedBox(width: 8),
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: IosColors.onAccent, fontSize: 16, fontWeight: FontWeight.w600))),
        ]),
      ),
    );
  }
}
