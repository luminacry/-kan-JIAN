import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/download_files.dart';
import 'package:pastemangax/core/download_index.dart';
import 'package:pastemangax/core/downloads.dart';
import 'package:pastemangax/core/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _comic = ComicBrief(name: '本地样例', pathWord: 'sample', cover: '');
const _group = ComicGroup(name: '单话', pathWord: 'default', count: 3);
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');

Chapter _chapter(int index, {int size = 24, bool locked = false}) => Chapter(
  uuid: 'ch-$index', name: '第${index + 1}话', index: index, size: size, groupPathWord: 'default',
  isLock: locked, prev: index > 0 ? 'ch-${index - 1}' : null, next: index < 2 ? 'ch-${index + 1}' : null,
);

ChapterContent _content(Chapter chapter, {String signature = 'temporary', bool reverse = false}) {
  final urls = [
    for (var index = 0; index < chapter.size; index++)
      'https://example.invalid/${chapter.uuid}/$index.h1500x.png?sign=$signature',
  ];
  return ChapterContent(chapter: chapter, images: reverse ? urls.reversed.toList() : urls, isLock: chapter.isLock);
}

class _Index implements DownloadIndex {
  final rows = <String, DownloadRow>{};
  bool unavailable = false;
  bool failPause = false;
  Completer<void>? readyCommit;
  final committing = Completer<void>();

  @override
  Future<List<DownloadRow>> open(Directory root) async {
    if (unavailable) throw const FileSystemException();
    return rows.values.toList();
  }

  @override
  Future<void> insert(List<DownloadRow> entries) async {
    for (final row in entries) {
      rows[row['id'] as String] = {...row};
    }
  }

  @override
  Future<void> update(String id, DownloadRow values) async {
    if (values['status'] == 'paused' && failPause) throw const FileSystemException();
    if (values['status'] == 'ready' && readyCommit != null) {
      committing.complete();
      await readyCommit!.future;
    }
    rows[id]!.addAll(values);
  }

  @override
  Future<void> pausePending() async {
    for (final entry in rows.entries) {
      if (entry.value['status'] == 'queued' || entry.value['status'] == 'downloading') {
        await update(entry.key, {'status': 'paused', 'error': null});
      }
    }
  }

  @override
  Future<void> delete(Iterable<String> ids, {bool pending = false}) async {
    for (final id in ids) {
      if (pending) {
        rows[id]!['status'] = 'deleting';
      } else {
        rows.remove(id);
      }
    }
  }
}

class _Images implements HttpClientAdapter {
  final requests = <String>[];
  String? broken;
  int active = 0;
  int peak = 0;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancelFuture) async {
    final page = options.uri.pathSegments.last;
    requests.add(page);
    active++;
    if (active > peak) peak = active;
    await Future<void>.delayed(const Duration(milliseconds: 3));
    active--;
    return ResponseBody.fromBytes(page == broken ? [] : _png, 200);
  }

  @override
  void close({bool force = false}) {}
}

class _ExpiredSession implements HttpClientAdapter {
  final requested = Completer<void>();
  final respond = Completer<void>();

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancelFuture) async {
    if (!requested.isCompleted) requested.complete();
    await respond.future;
    return ResponseBody.fromString('{}', 401);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _until(DownloadStore store, bool Function() condition) async {
  final done = Completer<void>();
  void check() {
    if (!done.isCompleted && condition()) done.complete();
  }
  store.addListener(check);
  try {
    check();
    await done.future.timeout(const Duration(seconds: 8));
  } finally {
    store.removeListener(check);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory base;
  late _Index index;
  late _Images images;
  late Dio dio;
  late Map<String, File> cache;
  late ChapterContent content;
  late int manifests;

  DownloadStore start({DownloadChapterLoader? loader}) {
    final store = DownloadStore(
      index: index, directory: base,
      files: DownloadFiles(dio: dio, cachedFile: (url) async => cache[url]),
      loadChapter: loader ?? (pathWord, uuid, cancel) async {
        manifests++;
        return content;
      },
    );
    addTearDown(store.dispose);
    return store;
  }

  Future<int> enqueue(DownloadStore store, {List<Chapter>? chapters, bool saver = false, ComicBrief comic = _comic}) =>
      store.enqueue(comic: comic, group: _group, chapters: chapters ?? [_chapter(0)], saver: saver);

  Future<void> mockLogin() async {
    SharedPreferences.setMockInitialValues({'account.token': 'mock'});
    await AccountService.instance.load();
  }

  setUp(() async {
    await mockLogin();
    base = await Directory.systemTemp.createTemp('kanjian_download_test_');
    index = _Index();
    images = _Images();
    dio = Dio()..httpClientAdapter = images;
    cache = {};
    manifests = 0;
    content = _content(_chapter(0));
  });

  tearDown(() async {
    dio.close(force: true);
    await base.delete(recursive: true);
  });

  test('退出登录暂停下载中和排队任务；未登录重启也暂停，重新登录后手动继续', () async {
    final started = Completer<void>();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    final store = start(loader: (pathWord, uuid, cancel) async {
      manifests++;
      if (!started.isCompleted) started.complete();
      await cancel.whenCancel;
      return content;
    });
    await enqueue(store, chapters: [chapter, _chapter(1)]);
    await started.future;
    final interrupted = _Index();
    await interrupted.insert(index.rows.values.toList());
    expect(interrupted.rows.values.map((row) => row['status']), ['downloading', 'queued']);
    await AccountService.instance.logout();
    await _until(store, () => store.items.every((item) => item.status == DownloadStatus.paused));
    expect(index.rows.values.map((row) => row['status']), ['paused', 'paused']);

    index = interrupted;
    final recovered = start();
    await recovered.initialize();
    await _until(recovered, () => recovered.items.every((item) => item.status == DownloadStatus.paused));
    expect(index.rows.values.map((row) => row['status']), ['paused', 'paused']);
    final active = recovered.items.first;
    await expectLater(recovered.resume(active), throwsA(isA<DownloadLoginRequired>()));
    expect(active.status, DownloadStatus.paused);
    expect(manifests, 1);
    expect(images.requests, isEmpty);
    await mockLogin();
    await recovered.resume(active);
    await _until(recovered, () => active.isReady);
    expect(recovered.items.last.status, DownloadStatus.paused);
    expect(manifests, 2);
    expect(images.requests, ['0.h1500x.png']);
  });

  test('未登录不能新建或重试失败任务，已下载章节仍可读、可删', () async {
    final store = start();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter]);
    await _until(store, () => store.items.single.isReady);
    content = _content(_chapter(1, locked: true));
    await enqueue(store, chapters: [_chapter(1)]);
    final failed = store.items.last;
    await _until(store, () => failed.status == DownloadStatus.failed);
    await AccountService.instance.logout();
    await expectLater(enqueue(store, chapters: [_chapter(2)]), throwsA(isA<DownloadLoginRequired>()));
    await expectLater(store.resume(failed), throwsA(isA<DownloadLoginRequired>()));
    expect(failed.status, DownloadStatus.failed);
    final ready = store.readyFor('sample').single;
    final page = File(ready.files.single);
    expect(await page.readAsBytes(), _png);
    await store.remove([ready]);
    expect(await page.exists(), isFalse);
    expect(index.rows.keys, [failed.id]);
    expect(manifests, 2);
    expect(images.requests, hasLength(1));
  });

  test('账号同步检测到凭证过期会取消当前请求，不再调度下一话', () async {
    MangaApi.instance.adapter = _ExpiredSession()..respond.complete();
    final started = Completer<void>();
    final store = start(loader: (pathWord, uuid, cancel) async {
      manifests++;
      started.complete();
      await cancel.whenCancel;
      return content;
    });
    await enqueue(store, chapters: [_chapter(0), _chapter(1)]);
    await started.future;
    expect(await AccountService.instance.sync(), isFalse);
    expect(AccountService.instance.loggedIn, isFalse);
    await _until(store, () => store.items.every((item) => item.status == DownloadStatus.paused));
    expect(manifests, 1);
    expect(images.requests, isEmpty);
    expect(index.rows.values.map((row) => row['status']), ['paused', 'paused']);
  });

  test('旧账号追更请求晚到的 401 不会清掉新登录或阻断下载', () async {
    final adapter = _ExpiredSession();
    MangaApi.instance.adapter = adapter;
    final account = AccountService.instance;
    final oldRequest = account.syncCollect(pathWord: 'sample', comicUuid: 'comic', collect: true);
    await adapter.requested.future;
    await account.logout();
    SharedPreferences.setMockInitialValues({'account.token': 'new-session'});
    await account.load();
    adapter.respond.complete();
    await oldRequest;
    expect(account.loggedIn, isTrue);
    expect(account.error, isNull);
    final store = start();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter]);
    await _until(store, () => store.items.single.isReady);
    expect(images.requests, hasLength(1));
  });

  test('未登录恢复时暂停写盘失败不清空书库，也不联网', () async {
    final store = start();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter]);
    await _until(store, () => store.items.single.isReady);
    await enqueue(store, chapters: [_chapter(1)]);
    await _until(store, () => store.items.last.status == DownloadStatus.failed);
    index.rows[store.items.last.id]!['status'] = 'queued';
    index.failPause = true;
    SharedPreferences.setMockInitialValues({'account.token': '  '});
    await AccountService.instance.load();
    final recovered = start();
    await recovered.initialize();
    expect(recovered.unavailable, isFalse);
    expect(recovered.readyFor('sample').single.chapter.uuid, chapter.uuid);
    expect(recovered.items.last.status, DownloadStatus.failed);
    expect(recovered.items.last.error, contains('暂停状态未保存'));
    expect(manifests, 2);
    expect(images.requests, hasLength(1));
  });

  test('17/24 中断后重启，复用 3 张阅读缓存，只请求 4 张；不持久化临时 URL', () async {
    images.broken = '17.h1500x.png';
    final first = start();
    expect(await enqueue(first), 1);
    await _until(first, () => first.items.single.status == DownloadStatus.failed);
    expect(first.items.single.completedPages, 17);
    expect(first.readyFor('sample'), isEmpty);
    expect(images.peak, inInclusiveRange(1, 2));
    final saved = index.rows.values.single;
    expect(jsonEncode(saved), isNot(contains('temporary')));
    expect(jsonEncode(saved), isNot(contains(base.path)));
    saved['status'] = 'downloading';
    images.requests.clear();
    images.broken = null;
    content = _content(_chapter(0), signature: 'renewed');
    final cached = await File('${base.path}/reader-cache').writeAsBytes(_png);
    for (final url in content.images.skip(17).take(3)) {
      cache[url] = cached;
    }
    final second = start();
    await second.initialize();
    await _until(second, () => second.items.single.isReady);
    expect(manifests, 2);
    expect(images.requests, unorderedEquals([for (var page = 20; page < 24; page++) '$page.h1500x.png']));
    await cached.delete();
    final third = start();
    await third.initialize();
    final item = third.readyFor('sample').single;
    expect(item.files, hasLength(24));
    expect(item.completedPages, 24);
    expect(item.bytes, 24 * _png.length);
    expect(item.chapter.next, 'ch-1');
    expect(await File(item.files[18]).readAsBytes(), _png);
    expect(manifests, 2);
    expect(await enqueue(third, saver: true), 0);
  });

  test('阅读时单并发，画质固定，坏页不挤掉后续页；重试只补坏页和未记账缺页', () async {
    final store = start()..enterReader();
    final chapter = _chapter(0, size: 6);
    content = _content(chapter);
    await enqueue(store, saver: true, chapters: [chapter]);
    final item = store.items.single;
    await _until(store, () => item.isReady);
    expect(images.peak, 1);
    expect(images.requests, everyElement(contains('.h800x.')));
    final last = item.files.last;
    await File(item.files.first).writeAsBytes(_png.take(23).toList());
    await File(item.files[3]).delete();
    await store.markDamaged(item, 2);
    expect(item.completedPages, 3);
    expect(store.readyFor('sample'), isEmpty);
    expect(await File(item.files[2]).exists(), isFalse);
    images.requests.clear();
    store.exitReader();
    await store.resume(item);
    await _until(store, () => item.isReady);
    expect(item.files.last, last);
    expect(images.requests, unorderedEquals(['0.h800x.png', '2.h800x.png', '3.h800x.png']));
    expect(item.bytes, 6 * _png.length);
  });

  test('更换清单页序后不复用旧图，删除时连同封面清理，旧回调不能影响同 ID 新任务', () async {
    const comic = ComicBrief(name: '测试', pathWord: 'sample', cover: 'https://example.invalid/c.png?sign=private');
    final store = start();
    final chapter = _chapter(0, size: 4);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter], comic: comic);
    final item = store.items.single;
    await _until(store, () => item.isReady);
    expect(jsonEncode(index.rows), isNot(contains('private')));
    final old = item.files.first;
    final cover = File(item.coverPath!);
    expect(await cover.exists(), isTrue);
    await store.markDamaged(item, 1);
    images.requests.clear();
    content = _content(chapter, reverse: true);
    await store.resume(item);
    await _until(store, () => item.isReady);
    expect(images.requests, hasLength(4));
    expect(item.files.first, isNot(old));
    expect(await File(old).exists(), isFalse);
    await store.remove([item]);
    expect(index.rows, isEmpty);
    expect(await cover.exists(), isFalse);
    expect(await File(item.files.first).exists(), isFalse);
    await enqueue(store, chapters: [chapter]);
    await store.remove([item]);
    await _until(store, () => store.items.single.isReady);
  });

  test('去重、跳过锁话，拒绝预览、错误 UUID、缺页和不合法页地址', () async {
    final chapter = _chapter(0, size: 3);
    final malformed = ChapterContent.fromJson({
      'chapter': {
        'uuid': chapter.uuid,
        'contents': [{'url': 'https://example.invalid/1'}, {}, {'url': 'https://example.invalid/3'}],
      },
    });
    expect(malformed.hasMissingPages, isTrue);
    expect(malformed.images, hasLength(2));
    expect(Chapter.fromJson({'is_lock': 1}).isLock, isTrue);
    final store = start();
    content = _content(_chapter(0, size: 3, locked: true));
    expect(await enqueue(store, chapters: [chapter, chapter, _chapter(1, locked: true)]), 1);
    final item = store.items.single;
    await _until(store, () => item.status == DownloadStatus.failed);
    for (final invalid in [
      _content(_chapter(0, size: 2)), _content(_chapter(1, size: 3)), malformed,
      ChapterContent(chapter: chapter, images: const [], isLock: false),
      ChapterContent(chapter: chapter, images: List.filled(3, 'file:///not-a-page'), isLock: false),
      ChapterContent.fromJson({'is_lock': true, 'chapter': {'uuid': chapter.uuid}}),
    ]) {
      content = invalid;
      await store.resume(item);
      await _until(store, () => item.status == DownloadStatus.failed);
    }
    expect(images.requests, isEmpty);
    expect(store.readyFor('sample'), isEmpty);
  });

  test('手动暂停重启不自动续下，取消进行中的请求后不会写回', () async {
    final started = Completer<void>();
    Future<ChapterContent> load(String pathWord, String uuid, CancelToken cancel) async {
      if (!started.isCompleted) started.complete();
      await cancel.whenCancel;
      return content;
    }
    final first = start(loader: load);
    await enqueue(first);
    await started.future;
    await first.pause(first.items.single);
    final second = start(loader: load);
    await second.initialize();
    final item = second.items.single;
    expect(item.status, DownloadStatus.paused);
    await second.resume(item);
    await _until(second, () => item.status == DownloadStatus.downloading);
    await second.remove([item]);
    expect(second.items, isEmpty);
    expect(index.rows, isEmpty);
    expect(images.requests, isEmpty);
  });

  test('暂停写入失败不残留下载中状态，可重试原任务', () async {
    final started = Completer<void>();
    final chapter = _chapter(0, size: 1);
    final store = start(loader: (pathWord, uuid, cancel) async {
      if (!started.isCompleted) {
        started.complete();
        await cancel.whenCancel;
      }
      return _content(chapter);
    });
    await enqueue(store, chapters: [chapter]);
    await started.future;
    final item = store.items.single;
    index.failPause = true;
    await expectLater(store.pause(item), throwsA(isA<FileSystemException>()));
    expect(item.status, DownloadStatus.failed);
    expect(item.error, contains('暂停状态未保存'));
    expect(index.rows[item.id]!['status'], 'failed');
    expect(images.requests, isEmpty);
    await store.resume(item);
    await _until(store, () => item.isReady);
    expect(images.requests, hasLength(1));
  });

  test('取消瞬间正好提交为完整章节，不能当作未完成任务删除', () async {
    index.readyCommit = Completer<void>();
    final store = start();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter]);
    await index.committing.future;
    final remove = store.remove(store.items);
    index.readyCommit!.complete();
    await remove;
    expect(store.items.single.isReady, isTrue);
  });

  test('隔离坏索引、补完中断的删除；存储不可用时不启动下载', () async {
    final store = start();
    final chapter = _chapter(0, size: 1);
    content = _content(chapter);
    await enqueue(store, chapters: [chapter]);
    await _until(store, () => store.items.single.isReady);
    final item = store.items.single;
    index.rows['broken'] = {'metadata': '{'};
    final recovered = start();
    await recovered.initialize();
    expect(recovered.items.single.isReady, isTrue);
    index.rows[item.id]!['status'] = 'deleting';
    final removed = start();
    await removed.initialize();
    expect(removed.items, isEmpty);
    expect(await File(item.files.single).exists(), isFalse);
    index.unavailable = true;
    final unavailable = start();
    await unavailable.initialize();
    expect(unavailable.unavailable, isTrue);
    await expectLater(enqueue(unavailable), throwsStateError);
  });
}
