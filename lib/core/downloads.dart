import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'account.dart';
import 'api.dart';
import 'download_files.dart';
import 'download_index.dart';
import 'models.dart';
import 'store.dart';

enum DownloadStatus { queued, downloading, paused, failed, ready }

class DownloadLoginRequired implements Exception {
  const DownloadLoginRequired();
}

String _hash(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

String _taskId(String pathWord, Chapter chapter, bool saver) =>
    _hash(['copy', pathWord, chapter.groupPathWord, chapter.uuid, saver]);

Uri? _imageUri(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) return null;
  return uri.isScheme('http') || uri.isScheme('https') ? uri : null;
}

String _coverUrl(String url) => _imageUri(url) == null ? '' : url.split(RegExp('[?#]')).first;

class DownloadItem {
  DownloadItem({
    required this.id,
    required this.comic,
    required this.chapter,
    required this.groupName,
    required this.saver,
    this.status = DownloadStatus.queued,
    this.completedPages = 0,
    this.bytes = 0,
    this.error,
    this.coverPath,
    List<String> files = const [],
  }) : _files = List.unmodifiable(files);

  final String id;
  final ComicBrief comic;
  Chapter chapter;
  final String groupName;
  final bool saver;
  DownloadStatus status;
  int completedPages;
  int bytes;
  String? error;
  final String? coverPath;
  int get totalPages => chapter.size;
  bool get isReady => status == DownloadStatus.ready;

  String? _manifest;
  List<int> _sizes = const [];
  List<String> _files;
  late final String _directory;
  String _pagePath(int index) => '$_directory/$_manifest/$index';
  List<String> get files {
    if (isReady && _files.isEmpty && _manifest != null) {
      _files = List.unmodifiable(List.generate(totalPages, _pagePath));
    }
    return _files;
  }

  void _setSizes(List<int> sizes) {
    _sizes = sizes;
    completedPages = sizes.where((length) => length > 0).length;
    bytes = sizes.fold(0, (sum, length) => sum + length);
  }

  DownloadRow _row() => {
    'id': id,
    'status': status.name,
    'error': error,
    'manifest': _manifest,
    'sizes': jsonEncode(_sizes),
    'metadata': jsonEncode({
      'comic': {
        'path_word': comic.pathWord,
        'name': comic.name,
        'uuid': comic.uuid,
        'cover': _coverUrl(comic.cover),
        'author': [for (final author in comic.authors) {'name': author}],
      },
      'group': groupName,
      'saver': saver,
      'chapter': {
        'uuid': chapter.uuid,
        'name': chapter.name,
        'index': chapter.index,
        'size': chapter.size,
        'group_path_word': chapter.groupPathWord,
        'prev': chapter.prev,
        'next': chapter.next,
        'datetime_created': chapter.created,
      },
    }),
  };
}

typedef DownloadChapterLoader = Future<ChapterContent> Function(String pathWord, String uuid, CancelToken cancel);

class DownloadStore extends ChangeNotifier {
  DownloadStore({DownloadIndex? index, DownloadFiles? files, Directory? directory, DownloadChapterLoader? loadChapter})
      : _index = index ?? DownloadIndex(),
        _files = files ?? DownloadFiles(),
        _base = directory,
        _loadChapter = loadChapter ?? ((pathWord, uuid, cancel) => MangaApi.instance.chapter(pathWord, uuid, cancel: cancel));

  static DownloadStore instance = DownloadStore();

  final DownloadIndex _index;
  final DownloadFiles _files;
  final _account = AccountService.instance;
  final Directory? _base;
  final DownloadChapterLoader _loadChapter;
  final _coversTried = <String>{};
  final _items = <(String, String), DownloadItem>{};
  late final Directory _root;
  Future<void>? _initialization;
  bool _disposed = false;
  bool _unavailable = false;
  bool get unavailable => _unavailable;

  List<DownloadItem> get items => List.unmodifiable(_items.values);
  DownloadItem? find(String pathWord, String chapterUuid) => _items[(pathWord, chapterUuid)];
  List<DownloadItem> readyFor(String pathWord) => [
    for (final item in _items.values)
      if (item.isReady && item.comic.pathWord == pathWord) item,
  ]..sort((first, second) {
    final group = first.chapter.groupPathWord.compareTo(second.chapter.groupPathWord);
    return group != 0 ? group : first.chapter.index.compareTo(second.chapter.index);
  });

  int _readers = 0;
  void enterReader() => _readers++;
  void exitReader() {
    if (_readers > 0) _readers--;
  }

  Future<void> initialize() => _initialization ??= _initialize();

  Future<void> _initialize() async {
    try {
      final base = _base ?? await getApplicationSupportDirectory();
      _root = await Directory('${base.path}/comic_downloads').create(recursive: true);
      if (Platform.isIOS) {
        await const MethodChannel('kanjian/downloads').invokeMethod<void>('excludeFromBackup');
      }
      final deleting = <DownloadItem>[];
      for (final row in await _index.open(_root)) {
        try {
          final item = _restore(row);
          _items[(item.comic.pathWord, item.chapter.uuid)] = item;
          if (row['status'] == 'deleting') deleting.add(item);
        } catch (_) {
          continue;
        }
      }
      if (deleting.isNotEmpty) {
        try {
          await _deleteFiles(deleting);
        } on Exception {
          for (final item in deleting) {
            item.status = DownloadStatus.failed;
            item.error = '删除未完成，请重新删除';
          }
        }
      }
      if (_disposed) return;
      _account.addListener(_onAccountChanged);
      if (_account.loggedIn) {
        _schedule();
      } else {
        await _pausePending();
      }
    } catch (_) {
      _items.clear();
      _unavailable = true;
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _account.removeListener(_onAccountChanged);
    _cancel?.cancel();
    super.dispose();
  }

  void _onAccountChanged() {
    if (_account.loggedIn) return;
    _cancel?.cancel();
    unawaited(_exclusive(_pausePending));
  }

  Future<void> _pausePending() async {
    await _running;
    final pending = _items.values.where((item) =>
        item.status == DownloadStatus.queued || item.status == DownloadStatus.downloading).toList();
    if (pending.isEmpty) return;
    try {
      await _index.pausePending();
    } catch (_) {
      for (final item in pending) {
        await _fail(item, '暂停状态未保存，请检查可用空间');
      }
      return;
    }
    for (final item in pending) {
      item.status = DownloadStatus.paused;
      item.error = null;
    }
    _coversTried.clear();
    if (!_disposed) notifyListeners();
  }

  String _coverPath(String pathWord) => '${_root.path}/covers/${_hash(pathWord)}';

  DownloadItem _restore(DownloadRow row) {
    final data = jsonDecode(row['metadata'] as String) as Map<String, dynamic>;
    final comic = ComicBrief.fromJson(data['comic']);
    final chapter = Chapter.fromJson(data['chapter']);
    final saver = data['saver'] as bool;
    final id = _taskId(comic.pathWord, chapter, saver);
    final manifest = row['manifest'] as String?;
    if (id != row['id'] || manifest != null && !RegExp(r'^[a-f0-9]{64}$').hasMatch(manifest)) {
      throw const FormatException('下载索引无效');
    }
    final status = row['status'] == 'deleting' ? DownloadStatus.paused : DownloadStatus.values.byName(row['status'] as String);
    final item = DownloadItem(
      id: id,
      comic: comic,
      chapter: chapter,
      groupName: data['group'] as String,
      saver: saver,
      status: status == DownloadStatus.downloading ? DownloadStatus.queued : status,
      error: row['error'] as String?,
      coverPath: _coverPath(comic.pathWord),
    )
      .._directory = '${_root.path}/$id'
      .._manifest = manifest
      .._setSizes(List<int>.from(jsonDecode(row['sizes'] as String)));
    if (item.isReady && (manifest == null || item.totalPages <= 0 || item._sizes.length != item.totalPages || item.completedPages != item.totalPages)) {
      item.status = DownloadStatus.failed;
      item.error = '页数不完整，请重试';
    }
    return item;
  }

  Future<void> _tail = Future.value();
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<int> enqueue({
    required ComicBrief comic,
    required ComicGroup group,
    required List<Chapter> chapters,
    required bool saver,
  }) async {
    if (!_account.loggedIn) throw const DownloadLoginRequired();
    await initialize();
    if (_unavailable) throw StateError('下载存储不可用');
    return _exclusive(() async {
      if (!_account.loggedIn) throw const DownloadLoginRequired();
      if (comic.pathWord.trim().isEmpty || group.pathWord.trim().isEmpty) return 0;
      final additions = <(String, String), DownloadItem>{};
      for (final chapter in chapters) {
        final key = (comic.pathWord, chapter.uuid);
        if (chapter.isLock || chapter.uuid.trim().isEmpty || _items.containsKey(key) || additions.containsKey(key)) continue;
        if (chapter.groupPathWord.isNotEmpty && chapter.groupPathWord != group.pathWord) continue;
        final normalized = Chapter(
          uuid: chapter.uuid, name: chapter.name, index: chapter.index, size: chapter.size,
          groupPathWord: group.pathWord, prev: chapter.prev, next: chapter.next, created: chapter.created,
        );
        final id = _taskId(comic.pathWord, normalized, saver);
        additions[key] = DownloadItem(
          id: id, comic: comic, chapter: normalized, groupName: group.name, saver: saver,
          coverPath: _coverPath(comic.pathWord),
        ).._directory = '${_root.path}/$id';
      }
      if (additions.isEmpty) return 0;
      await _index.insert([for (final item in additions.values) item._row()]);
      _items.addAll(additions);
      notifyListeners();
      _schedule();
      return additions.length;
    });
  }

  bool _contains(DownloadItem item) => identical(find(item.comic.pathWord, item.chapter.uuid), item);

  Future<void> pause(DownloadItem item) => _exclusive(() async {
    if (!_contains(item) || item.status != DownloadStatus.queued && item.status != DownloadStatus.downloading) return;
    await _stop(item);
    if (item.isReady) return;
    try {
      await _status(item, DownloadStatus.paused);
    } catch (_) {
      await _fail(item, '暂停状态未保存，请检查可用空间');
      rethrow;
    }
  });

  Future<void> resume(DownloadItem item) => _exclusive(() async {
    if (!_account.loggedIn) throw const DownloadLoginRequired();
    if (!_contains(item) || item.status != DownloadStatus.paused && item.status != DownloadStatus.failed) return;
    await _status(item, DownloadStatus.queued);
    _schedule();
  });

  Future<void> remove(Iterable<DownloadItem> items) {
    final requested = {for (final item in items) item: item.isReady};
    return _exclusive(() async {
      final targets = <DownloadItem>[];
      for (final item in requested.keys.where(_contains)) {
        await _stop(item);
        if (item.isReady == requested[item]) targets.add(item);
      }
      if (targets.isEmpty) return;
      try {
        await _index.delete(targets.map((item) => item.id), pending: true);
        await _deleteFiles(targets);
      } catch (_) {
        for (final item in targets) {
          item.status = DownloadStatus.failed;
          item.error = '删除未完成，请重新删除';
        }
        rethrow;
      } finally {
        notifyListeners();
      }
    });
  }

  Future<void> _deleteFiles(List<DownloadItem> targets) async {
    final ids = targets.map((item) => item.id).toSet();
    final remaining = {for (final item in _items.values) if (!ids.contains(item.id)) item.comic.pathWord};
    for (final item in targets) {
      final directory = Directory(item._directory);
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    for (final book in targets.map((item) => item.comic.pathWord).toSet().difference(remaining)) {
      for (final suffix in ['', '.part']) {
        final cover = File('${_coverPath(book)}$suffix');
        if (await cover.exists()) await cover.delete();
      }
      _coversTried.remove(book);
    }
    await _index.delete(ids);
    for (final item in targets) {
      _items.remove((item.comic.pathWord, item.chapter.uuid));
    }
  }

  Future<void> markDamaged(DownloadItem item, int index) => _exclusive(() async {
    if (!_contains(item) || !item.isReady || index < 0 || index >= item.totalPages) return;
    final damaged = File(item._pagePath(index));
    final sizes = [...item._sizes]..[index] = 0;
    for (var page = 0; page < sizes.length; page++) {
      if (page == index) continue;
      final stat = await File(item._pagePath(page)).stat();
      if (stat.type != FileSystemEntityType.file || stat.size != sizes[page]) sizes[page] = 0;
    }
    const message = '图片损坏或缺失，请重试修复';
    await _index.update(item.id, {'status': DownloadStatus.failed.name, 'error': message, 'sizes': jsonEncode(sizes)});
    item
      ..status = DownloadStatus.failed
      ..error = message
      .._setSizes(sizes);
    notifyListeners();
    if (await damaged.exists()) await damaged.delete();
  });

  DownloadItem? _current;
  CancelToken? _cancel;
  Future<void>? _running;

  Future<void> _stop(DownloadItem item) async {
    if (!identical(item, _current)) return;
    _cancel?.cancel();
    await _running;
  }

  void _schedule() {
    unawaited(_exclusive(() async {
      if (_disposed || !_account.loggedIn || _current != null) return;
      final next = _items.values.where((item) => item.status == DownloadStatus.queued).firstOrNull;
      if (next == null) {
        _coversTried.clear();
        return;
      }
      _current = next;
      final cancel = _cancel = CancelToken();
      _running = _download(next, cancel).whenComplete(() {
        _current = null;
        _cancel = null;
        _running = null;
        _schedule();
      });
    }));
  }

  Future<void> _status(DownloadItem item, DownloadStatus status, [String? error]) async {
    await _index.update(item.id, {'status': status.name, 'error': error});
    item.status = status;
    item.error = error;
    notifyListeners();
  }

  Future<void> _fail(DownloadItem item, String message) async {
    try {
      await _status(item, DownloadStatus.failed, message);
    } catch (_) {
      item.status = DownloadStatus.failed;
      item.error = '保存任务失败，请检查可用空间';
      notifyListeners();
    }
  }

  Future<void> _download(DownloadItem item, CancelToken cancel) async {
    try {
      await _status(item, DownloadStatus.downloading);
      if (cancel.isCancelled) return;
      final result = await _loadChapter(item.comic.pathWord, item.chapter.uuid, cancel);
      if (cancel.isCancelled) return;
      if (result.isLock || result.chapter.isLock) {
        await _status(item, DownloadStatus.failed, '本话受限，不能下载');
        return;
      }
      final urls = [for (final image in result.images) imageUrlFor(image, saver: item.saver)];
      final chapter = result.chapter;
      if (chapter.uuid != item.chapter.uuid ||
          chapter.groupPathWord.isNotEmpty && chapter.groupPathWord != item.chapter.groupPathWord ||
          result.hasMissingPages || urls.isEmpty || urls.any((url) => _imageUri(url) == null) ||
          chapter.size > 0 && chapter.size != urls.length ||
          item.totalPages > 0 && item.totalPages != urls.length) {
        await _status(item, DownloadStatus.failed, '章节或页数不完整，请稍后重试');
        return;
      }
      await _prepare(item, chapter, urls, cancel);
      if (cancel.isCancelled) return;
      await _cover(item, cancel);
      for (var start = 0; start < urls.length && !cancel.isCancelled;) {
        final end = (start + (_readers > 0 ? 1 : 2)).clamp(0, urls.length);
        await Future.wait([
          for (var index = start; index < end; index++)
            if (item._sizes[index] == 0) _savePage(item, index, urls[index], cancel),
        ]);
        start = end;
      }
      if (cancel.isCancelled) return;
      if (item.completedPages != item.totalPages) throw const FormatException();
      await _status(item, DownloadStatus.ready);
    } catch (error) {
      if (cancel.isCancelled) return;
      final message = switch (error) {
        FileSystemException() || PlatformException() => '写入失败，请检查可用空间',
        FormatException() => '图片不完整，请重试',
        _ => '下载中断，请检查网络后重试',
      };
      await _fail(item, message);
    }
  }

  Future<void> _prepare(DownloadItem item, Chapter chapter, List<String> urls, CancelToken cancel) async {
    final manifest = _hash([for (final url in urls) _pageIdentity(Uri.parse(url))]);
    if (item._manifest != null && item._manifest != manifest) {
      final old = Directory('${item._directory}/${item._manifest}');
      if (await old.exists()) await old.delete(recursive: true);
    }
    item._manifest = manifest;
    item._files = const [];
    item.chapter = Chapter(
      uuid: chapter.uuid, name: chapter.name.isEmpty ? item.chapter.name : chapter.name,
      index: item.chapter.index, size: urls.length, groupPathWord: item.chapter.groupPathWord,
      prev: chapter.prev ?? item.chapter.prev, next: chapter.next ?? item.chapter.next,
      created: chapter.created.isEmpty ? item.chapter.created : chapter.created,
    );
    final sizes = List.filled(urls.length, 0);
    final directory = Directory('${item._directory}/$manifest');
    if (await directory.exists()) {
      for (var index = 0; index < urls.length; index++) {
        if (cancel.isCancelled) return;
        final file = File(item._pagePath(index));
        if (await file.exists() && await _files.valid(file)) sizes[index] = await file.length();
      }
    }
    item._setSizes(sizes);
    await _index.update(item.id, item._row());
    notifyListeners();
  }

  static Object _pageIdentity(Uri uri) {
    const volatile = {'token', 'signature', 'sign', 'expires', 'timestamp', 'auth_key'};
    return [uri.host, uri.path, {
      for (final entry in uri.queryParametersAll.entries)
        if (!volatile.contains(entry.key.toLowerCase())) entry.key: entry.value,
    }];
  }

  Future<void> _cover(DownloadItem item, CancelToken cancel) async {
    if (_imageUri(item.comic.cover) == null || !_coversTried.add(item.comic.pathWord)) return;
    final file = File(item.coverPath!);
    final coverCancel = CancelToken();
    cancel.whenCancel.then((_) => coverCancel.cancel());
    final timeout = Timer(const Duration(seconds: 4), coverCancel.cancel);
    try {
      if (!await _files.valid(file) && !cancel.isCancelled) await _files.save(item.comic.cover, file, coverCancel);
    } on Exception {
      return;
    } finally {
      timeout.cancel();
    }
  }

  Future<void> _savePage(DownloadItem item, int index, String url, CancelToken cancel) async {
    final file = File(item._pagePath(index));
    int length;
    try {
      length = await _files.save(url, file, cancel);
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (cancel.isCancelled || status != null && status < 500) rethrow;
      await Future.any([Future<void>.delayed(const Duration(milliseconds: 700)), cancel.whenCancel]);
      if (cancel.isCancelled) return;
      length = await _files.save(url, file, cancel);
    }
    if (cancel.isCancelled) return;
    if (length <= 0) throw const FormatException();
    item._sizes[index] = length;
    await _index.update(item.id, {'sizes': jsonEncode(item._sizes)});
    item.completedPages++;
    item.bytes += length;
    notifyListeners();
  }
}
