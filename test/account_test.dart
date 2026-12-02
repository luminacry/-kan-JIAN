import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/account.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 假网络层：记录请求，按路径返回预设响应。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.respond);

  final (int, Object) Function(RequestOptions o, String body) respond;
  final requests = <(RequestOptions, String)>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    final raw = body == null ? '' : utf8.decode(await body.expand((b) => b).toList());
    requests.add((o, raw));
    final (status, json) = respond(o, raw);
    return ResponseBody.fromString(jsonEncode(json), status, headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    });
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object?> _comic(String pw, String name, {String uuid = ''}) => {
      'path_word': pw,
      'name': name,
      if (uuid.isNotEmpty) 'uuid': uuid,
      'cover': '',
      'author': [{'name': '作者'}],
      'popular': 1,
    };

Map<String, Object?> _page(List<Object?> list) => {'code': 200, 'message': 'ok', 'results': {'list': list, 'total': list.length, 'limit': 50, 'offset': 0}};

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
    await AccountService.instance.load();
  });

  test('源站条目两种结构都能解析：作品在 comic 里 / 平铺', () {
    final a = RemoteComic.fromJson({'comic': _comic('a', 'A'), 'last_browse': {'last_browse_id': 'u1', 'last_browse_name': '第1话'}});
    expect(a.comic.pathWord, 'a');
    expect(a.chapterId, 'u1');
    expect(a.chapterName, '第1话');
    final b = RemoteComic.fromJson({..._comic('b', 'B'), 'last_chapter_id': 'u2', 'last_chapter_name': '第2话'});
    expect(b.comic.name, 'B');
    expect(b.chapterId, 'u2');
    final c = RemoteComic.fromJson({'comic': _comic('c', 'C'), 'last_browse': null});
    expect(c.chapterId, isNull);
  });

  test('登录：首选拷贝官网协议（copy4000 /api/kb/web/login），6位随机盐、不带App端头，只保存凭证', () async {
    final fake = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/kb/web/login')) {
        return (200, {'code': 200, 'message': '请求成功', 'results': {'token': 't0k', 'username': 'reader', 'nickname': '读者'}});
      }
      return (200, _page(const []));
    });
    MangaApi.instance.adapter = fake;
    await AccountService.instance.login('reader', 'secret');

    final (o, body) = fake.requests.first;
    expect(o.uri.toString(), startsWith('https://www.copy4000.com/api/kb/web/login'));
    expect(o.headers['X-Requested-With'], isNull);
    expect(o.headers['origin'], 'https://www.copy4000.com');
    final form = Uri.splitQueryString(body);
    expect(form['salt'], matches(RegExp(r'^\d{6}$')));
    expect(utf8.decode(base64.decode(form['password']!)), 'secret-${form['salt']}');
    expect(form['platform'], '2');
    expect(form['version'], '2025.12.10');
    expect(form['source'], 'freeSite');

    final account = AccountService.instance;
    expect(account.loggedIn, isTrue);
    expect(account.displayName, '读者');
    expect(fake.requests.skip(1).every((r) => r.$1.headers['authorization'] == 'Token t0k'), isTrue);
    expect(fake.requests[1].$1.queryParameters['free_type'], 1);
    expect(fake.requests[1].$1.queryParameters['ordering'], '-datetime_modifier');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys().where((k) => prefs.get(k).toString().contains('secret')), isEmpty);
  });

  test('登录兼容：官网返回账号不存在时，自动回退一次热辣 /api/v3/login', () async {
    final fake = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/kb/web/login')) {
        return (210, {'code': 210, 'message': '用戶登錄失敗:該賬戶不存在.', 'results': null});
      }
      if (o.path.endsWith('/api/v3/login')) {
        return (200, {'code': 200, 'message': '请求成功', 'results': {'token': 'hot_tok', 'username': 'hotuser', 'nickname': '热辣读者'}});
      }
      return (200, _page(const []));
    });
    MangaApi.instance.adapter = fake;
    await AccountService.instance.login('hotuser', 'secret');

    expect(fake.requests.first.$1.path, endsWith('/api/kb/web/login'));
    expect(fake.requests[1].$1.path, endsWith('/api/v3/login'));
    final form = Uri.splitQueryString(fake.requests[1].$2);
    expect(form['salt'], matches(RegExp(r'^\d{4}$')));
    expect(utf8.decode(base64.decode(form['password']!)), 'secret-${form['salt']}');
    expect(form['source'], 'Official');
    expect(AccountService.instance.loggedIn, isTrue);
    expect(AccountService.instance.displayName, '热辣读者');
  });

  test('登录失败（IP 风控固定文案）：转换为明确的网络/代理/网页登录提示且不换域名重试', () async {
    final fake = _FakeAdapter((o, body) => (200, {
          'code': 210,
          'message': '用戶登錄失敗:請到官網更新最新APP, 您或您身邊的人曾經下載過破解版本的拷貝漫畫',
          'results': null,
        }));
    MangaApi.instance.adapter = fake;
    await expectLater(
      AccountService.instance.login('reader', 'secret'),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('官网网页登录'))),
    );
    expect(fake.requests.length, 1);
    expect(AccountService.instance.loggedIn, isFalse);
  });

  test('登录失败（密码错误 210）：原样提示，不换线重试也不保存凭证', () async {
    final fake = _FakeAdapter((o, body) => (200, {'code': 210, 'message': '用戶名或密碼錯誤', 'results': null}));
    MangaApi.instance.adapter = fake;
    await expectLater(AccountService.instance.login('reader', 'secret'), throwsA(isA<ApiException>().having((e) => e.message, 'message', contains('密碼錯誤'))));
    expect(fake.requests.length, 1);
    expect(AccountService.instance.loggedIn, isFalse);
  });

  test('网页 token 登录：通过 /api/v3/member/info 校验并补全资料，再同步书架', () async {
    final fake = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/v3/member/info')) {
        return (200, {'code': 200, 'results': {'username': 'web_u', 'nickname': '官网读者'}});
      }
      if (o.path.contains('/member/collect/comics')) {
        return (200, _page([{'comic': _comic('a', 'A', uuid: 'uuid-a')}]));
      }
      if (o.path.contains('/member/browse/comics')) return (200, _page(const []));
      return (404, {});
    });
    MangaApi.instance.adapter = fake;
    await AccountService.instance.loginWithToken(token: 'web_tok');

    expect(AccountService.instance.loggedIn, isTrue);
    expect(AccountService.instance.username, 'web_u');
    expect(AccountService.instance.displayName, '官网读者');
    expect(LibraryStore.instance.isFollowed('a'), isTrue);
  });

  test('双向同步书架：追更 / 移出书架调用 /api/v3/member/collect/comic 写回源站', () async {
    final fake = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/kb/web/login')) return (200, {'code': 200, 'results': {'token': 'tok_bi', 'username': 'u'}});
      if (o.path.contains('/member/collect/comics')) {
        return (200, _page([
          {'comic': _comic('a', 'A', uuid: 'uuid-a'), 'last_browse': {'last_browse_id': 'ch-s', 'last_browse_name': '第2话'}},
        ]));
      }
      if (o.path.contains('/member/browse/comics')) return (200, _page(const []));
      if (o.path.endsWith('/api/v3/member/collect/comic')) return (200, {'code': 200, 'message': 'ok', 'results': {}});
      return (404, {});
    });
    MangaApi.instance.adapter = fake;
    await AccountService.instance.login('u', 'p');

    // 源站书架自带 last_browse 与 uuid 都已合并到本地
    final entry = LibraryStore.instance.entry('a')!;
    expect(entry.comicUuid, 'uuid-a');
    expect(entry.chapterUuid, 'ch-s');

    final err = await AccountService.instance.syncCollect(pathWord: 'a', collect: false);
    expect(err, '');
    final last = fake.requests.last;
    expect(last.$1.path, endsWith('/api/v3/member/collect/comic'));
    expect(last.$1.headers['authorization'], 'Token tok_bi');
    final form = Uri.splitQueryString(last.$2);
    expect(form['comic_id'], 'uuid-a');
    expect(form['is_collect'], '0');
  });

  test('登录容灾：copy4000 网络超时时自动切换备用域名 copy5000 完成登录', () async {
    final fake = _FakeAdapter((o, body) {
      if (o.uri.host == 'www.copy4000.com') {
        throw DioException.connectionTimeout(timeout: const Duration(seconds: 5), requestOptions: o);
      }
      if (o.uri.host == 'www.copy5000.com' && o.path.endsWith('/api/kb/web/login')) {
        return (200, {'code': 200, 'message': 'ok', 'results': {'token': 't_fallback', 'username': 'reader', 'nickname': '读者'}});
      }
      return (200, _page(const []));
    });
    MangaApi.instance.adapter = fake;
    await AccountService.instance.login('reader', 'secret');
    expect(fake.requests[0].$1.uri.host, 'www.copy4000.com');
    expect(fake.requests[1].$1.uri.host, 'www.copy5000.com');
    expect(AccountService.instance.loggedIn, isTrue);
  });

  test('同步：书架加入追更，历史只补本机没有的阅读位置', () async {
    final store = LibraryStore.instance;
    // 本机已经读过 b（有页码），不应被源站历史覆盖。
    store.recordPosition(
      id: 'b',
      create: () => ShelfEntry(id: 'b', kind: ShelfKind.manga, name: 'B', cover: '', author: '', followed: false),
      chapterUuid: 'local',
      chapterName: '第9话',
      page: 5,
      pageCount: 20,
      progress: .3,
    );
    MangaApi.instance.adapter = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/kb/web/login')) return (200, {'code': 200, 'results': {'token': 't', 'username': 'u'}});
      if (o.path.contains('/member/collect/comics')) {
        return (200, _page([{'comic': _comic('a', 'A')}, {'comic': _comic('b', 'B')}]));
      }
      if (o.path.contains('/member/browse/comics')) {
        return (200, _page([
          {'comic': _comic('a', 'A'), 'last_browse': {'last_browse_id': 'ra', 'last_browse_name': '第3话'}},
          {'comic': _comic('b', 'B'), 'last_browse': {'last_browse_id': 'rb', 'last_browse_name': '第1话'}},
          {'comic': _comic('c', 'C'), 'last_browse': {'last_browse_id': 'rc', 'last_browse_name': '第7话'}},
        ]));
      }
      return (404, {});
    });
    await AccountService.instance.login('u', 'p');

    final r = AccountService.instance.lastReport!;
    expect(r.shelfTotal, 2);
    expect(r.shelfAdded, 2);
    expect(r.historyFilled, 2);
    expect(store.isFollowed('a'), isTrue);
    expect(store.isFollowed('b'), isTrue);
    expect(store.entry('a')!.chapterName, '第3话');
    expect(store.entry('b')!.chapterUuid, 'local');
    expect(store.entry('b')!.page, 5);
    // 只在源站历史里的作品：记位置，不追更。
    expect(store.isFollowed('c'), isFalse);
    expect(store.entry('c')!.chapterName, '第7话');
  });

  test('凭证失效（401）：清掉凭证，书架不动', () async {
    MangaApi.instance.adapter = _FakeAdapter((o, body) {
      if (o.path.endsWith('/api/kb/web/login')) return (200, {'code': 200, 'results': {'token': 'old', 'username': 'u'}});
      if (o.path.contains('/member/collect/comics') && LibraryStore.instance.entries.isEmpty) return (200, _page([{'comic': _comic('a', 'A')}]));
      return (401, {'detail': 'Invalid token.'});
    });
    await AccountService.instance.login('u', 'p');
    expect(AccountService.instance.loggedIn, isFalse);
    expect(AccountService.instance.error, '登录已失效，请重新登录');
  });
}
