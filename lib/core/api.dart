import 'dart:convert';
import 'dart:io' show HttpClient, HttpOverrides, SecurityContext;
import 'dart:math' show Random;

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';

import 'config.dart';
import 'models.dart';
import 'routes.dart';
import 'store.dart';
import 'update_service.dart';

class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.proxy);

  final String proxy;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'PROXY $proxy; DIRECT';
}

/// 在启动与设置保存时应用（或清除）全局 HTTP 代理，并重建各 HTTP 客户端连接池，无需重启即可生效。
void applyNetworkProxy(String proxy) {
  final trimmed = proxy.trim().replaceAll('。', '.').replaceAll('：', ':').replaceAll(RegExp(r'\s+'), '');
  HttpOverrides.global = trimmed.isEmpty ? null : _ProxyOverrides(trimmed);
  MangaApi.instance.resetHttpClient();
  UpdateService.instance.resetHttpClient();
}

class ApiException implements Exception {
  const ApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 账号登录已失效（401）：每次登录都会作废旧的登录凭证，在别处登录过就会这样。
class AuthExpired extends ApiException {
  const AuthExpired() : super('登录已失效，请重新登录');
}

/// 书架与浏览历史里的一条：作品，以及源站记录的最后看过的那一话（书架条目可能没有）。
class RemoteComic {
  const RemoteComic({required this.comic, this.chapterId, this.chapterName});

  final ComicBrief comic;
  final String? chapterId;
  final String? chapterName;

  /// 列表项可能把作品放在 `comic` 里，也可能直接就是作品；最后看过的话在 `last_browse` 里或平铺在条目上。
  factory RemoteComic.fromJson(Map<String, dynamic> j) {
    final comic = j['comic'] is Map ? Map<String, dynamic>.from(j['comic'] as Map) : j;
    final browse = j['last_browse'] is Map ? Map<String, dynamic>.from(j['last_browse'] as Map) : j;
    String? str(Object? v) => v is String && v.isNotEmpty ? v : null;
    return RemoteComic(
      comic: ComicBrief.fromJson(comic),
      chapterId: str(browse['last_browse_id']) ?? str(browse['last_chapter_id']),
      chapterName: str(browse['last_browse_name']) ?? str(browse['last_chapter_name']),
    );
  }
}

/// 最近一次失败的请求：哪台主机、什么错误、什么时候。
class ApiDiagnosis {
  const ApiDiagnosis({required this.host, required this.message, required this.at});

  final String host;
  final String message;
  final DateTime at;
}

class MangaApi {
  MangaApi._();

  static final instance = MangaApi._();

  /// 最近一次请求的结果，供「我的」与网络异常页做诊断。
  final lastError = ValueNotifier<ApiDiagnosis?>(null);

  static const _copyWebUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/155.0.0.0 Safari/537.36 Edg/155.0.0.0';
  static const _copyWebSecChUa =
      '"Microsoft Edge";v="155", "Chromium";v="155", "Not(A:Brand";v="24"';
  static const _copyWebAcceptLanguage =
      'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7,en-GB;q=0.6,ru;q=0.5,ja;q=0.4,zh-TW;q=0.3';

  final _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 20),
    headers: AppConfig.apiHeaders,
  ));

  /// 独立于 [_dio] 的官网登录客户端：严禁混入 `X-Requested-With: com.manga2020.app`
  /// 或 Android WebView 请求头，1:1 按 `caolib/kira` 浏览器头直发 `/api/kb/web/login`。
  final _webDio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 15),
    followRedirects: false,
    validateStatus: (_) => true,
  ));

  bool _customAdapter = false;

  /// 测试或离线截图时替换网络层，返回本地样例数据。
  @visibleForTesting
  set adapter(HttpClientAdapter a) {
    _customAdapter = true;
    _dio.httpClientAdapter = a;
    _webDio.httpClientAdapter = a;
  }

  /// 代理变更后重建真实连接池；测试注入的假 adapter 保持不动。
  void resetHttpClient() {
    if (_customAdapter) return;
    _dio.httpClientAdapter.close(force: true);
    _dio.httpClientAdapter = IOHttpClientAdapter();
    _webDio.httpClientAdapter.close(force: true);
    _webDio.httpClientAdapter = IOHttpClientAdapter();
  }

  /// 最近一次成功的主机，供界面显示。
  String get activeHost => RouteSelector.instance.activeHost;

  /// 选路：按 [RouteSelector.candidates] 的顺序尝试。网络失败换下一台（该台冷却
  /// 60 秒）；`results == null` 是请求头/版本被判不合格，换主机也没用，直接报错。
  Future<Map<String, dynamic>> _get(String path, [Map<String, Object?> query = const {}, String? token, CancelToken? cancel]) async {
    final params = {...query, 'platform': 3, 'region': 0};
    final options = token == null ? null : Options(headers: {'authorization': 'Token $token'});
    final selector = RouteSelector.instance;
    final hosts = selector.candidates();
    Object? lastFailure;
    var authRejected = false;
    var lastHost = hosts.isEmpty ? selector.activeBase : hosts.first;
    for (final host in hosts) {
      final sw = Stopwatch()..start();
      lastHost = host;
      try {
        final res = await _dio.get<Object>('$host$path', queryParameters: params, options: options, cancelToken: cancel);
        final body = res.data is String ? jsonDecode(res.data as String) : res.data;
        if (body is Map && body['results'] is Map) {
          selector.reportSuccess(host, sw.elapsedMilliseconds);
          if (lastError.value != null) lastError.value = null;
          return Map<String, dynamic>.from(body['results'] as Map);
        }
        // 请求头或版本被判不合格：换线路不会变好，不用白试剩下的主机。
        final failure = ApiException(
          body is Map ? '数据源拒绝请求（${body['code']}：${body['message']}）' : '数据源返回了无法识别的内容',
        );
        lastError.value = ApiDiagnosis(host: Uri.parse(host).host, message: failure.message, at: DateTime.now());
        throw failure;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        // 带凭证的请求被判 401：凭证失效，不是这台主机的网络问题，不冷却它。
        if (token != null && e.response?.statusCode == 401) {
          authRejected = true;
          continue;
        }
        selector.reportFailure(host);
        lastFailure = e;
      } on FormatException {
        selector.reportFailure(host);
        lastFailure = const ApiException('数据源返回了无法识别的内容');
      }
    }
    if (authRejected) throw const AuthExpired();
    final failure = lastFailure is ApiException ? lastFailure : ApiException(_describe(lastFailure));
    lastError.value = ApiDiagnosis(host: Uri.parse(lastHost).host, message: failure.message, at: DateTime.now());
    throw failure;
  }

  /// 启动时按当前模式测一次速；「自动」下这是选出最快线路的唯一依据。
  Future<void> warmUp() async {
    final prefs = ReaderPrefs.instance;
    if (prefs.apiMode == 2 && RouteSelector.normalizeBase(prefs.apiCustom).isNotEmpty) return;
    await RouteSelector.instance.probe(_dio, all: prefs.apiMode == 0);
  }

  static String _describe(Object? e) {
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.sendTimeout:
          return '连接超时，请检查网络或代理设置';
        case DioExceptionType.badResponse:
          return '数据源响应异常（HTTP ${e.response?.statusCode}）';
        case DioExceptionType.connectionError:
          return '无法连接数据源，请检查网络或代理设置';
        default:
          return '网络请求失败：${e.message ?? e.type.name}';
      }
    }
    return '网络请求失败';
  }

  /// [ordering]：`-datetime_updated` 最新，`-popular` 热门。[theme] 为题材 path_word（见 [AppConfig.themes]）。
  Future<PageResult<ComicBrief>> comics({
    String ordering = '-datetime_updated',
    String? theme,
    int offset = 0,
    int limit = 21,
  }) async =>
      PageResult.parse(
        await _get('/api/v3/comics', {
          'ordering': ordering,
          'theme': ?theme,
          'limit': limit,
          'offset': offset,
        }),
        ComicBrief.fromJson,
      );

  /// [dateType]：day / week / month / total。
  Future<PageResult<RankItem>> ranks({
    String dateType = 'day',
    int offset = 0,
    int limit = 20,
  }) async =>
      PageResult.parse(
        await _get('/api/v3/ranks', {
          'type': 1,
          'date_type': dateType,
          'limit': limit,
          'offset': offset,
        }),
        RankItem.fromJson,
      );

  Future<PageResult<ComicBrief>> search(String q, {int offset = 0, int limit = 20}) async =>
      PageResult.parse(
        await _get('/api/v3/search/comic', {'q': q, 'q_type': '', 'limit': limit, 'offset': offset}),
        ComicBrief.fromJson,
      );

  Future<ComicDetail> detail(String pathWord) async {
    final d = ComicDetail.fromJson(await _get('/api/v3/comic2/$pathWord'));
    // `results` 是空表或没有作品字段时，源站实际返回的是「这条线路不认识这部作品」，
    // 不是网络故障。早先这种响应会让详情页显示一句 Dart 类型错误；现在直接当
    // 空数据处理，交给界面说人话。
    if (d.comic.pathWord.isEmpty) throw const ApiException('这条线路没有这部作品的详情');
    return d;
  }

  Future<PageResult<Chapter>> chapters(
    String pathWord,
    String group, {
    int offset = 0,
    int limit = 100,
  }) async =>
      PageResult.parse(
        await _get('/api/v3/comic/$pathWord/group/$group/chapters', {'limit': limit, 'offset': offset}),
        Chapter.fromJson,
      );

  Future<ChapterContent> chapter(String pathWord, String uuid, {CancelToken? cancel}) async =>
      ChapterContent.fromJson(await _get('/api/v3/comic/$pathWord/chapter/$uuid', const {}, null, cancel));

  /// 账号登录（参考 `caolib/kira`）：
  /// 1. 优先走拷贝漫画官网通道 `POST {copy4000/copy5000}/api/kb/web/login`
  ///    （6 位随机数 salt、`base64(密码-salt)`、1:1 浏览器头），**真正支持拷贝官网账号**；
  /// 2. 仅当源站返回「账户不存在」时再试一次热辣线路 `POST /api/v3/login`
  ///    （4 位随机数、`source=Official`），兼容早年注册在热辣的账号；
  /// 3. 收到 IP 风控 / 密码错误等业务拒绝立即抛出，不重复发包触发风控。
  Future<Map<String, dynamic>> login(String username, String password) async {
    final cleanUser = username.trim();
    Object? webError;
    for (final host in AppConfig.copyWebHosts) {
      final salt = (100000 + Random.secure().nextInt(900000)).toString();
      final encoded = base64.encode(utf8.encode('$password-$salt'));
      try {
        final res = await _webDio.post<Object>(
          '$host/api/kb/web/login',
          data: Uri(queryParameters: {
            'username': cleanUser,
            'password': encoded,
            'salt': salt,
            'platform': '2',
            'version': '2025.12.10',
            'source': 'freeSite',
          }).query,
          options: Options(
            contentType: 'application/x-www-form-urlencoded; charset=UTF-8',
            headers: {
              'sec-ch-ua-platform': '"Windows"',
              'user-agent': _copyWebUserAgent,
              'accept': 'application/json, text/plain, */*',
              'sec-ch-ua': _copyWebSecChUa,
              'sec-ch-ua-mobile': '?0',
              'platform': '2',
              'origin': host,
              'sec-fetch-site': 'same-origin',
              'sec-fetch-mode': 'cors',
              'sec-fetch-dest': 'empty',
              'referer': '$host/web/login/loginByAccount?url=person%2Fhome',
              'accept-language': _copyWebAcceptLanguage,
              'cookie': 'webp=1',
              'priority': 'u=1, i',
            },
          ),
        );
        if (res.statusCode != null && res.statusCode! >= 500) {
          webError = ApiException('官网登录接口暂时不可用（HTTP ${res.statusCode}）');
          continue;
        }
        final body = res.data is String ? jsonDecode(res.data as String) : res.data;
        if (body is Map) {
          if (res.statusCode == 200 && body['code'] == 200 && body['results'] is Map) {
            final results = Map<String, dynamic>.from(body['results'] as Map);
            if ('${results['token'] ?? ''}'.isNotEmpty) {
              if ('${results['username'] ?? ''}'.trim().isEmpty) results['username'] = cleanUser;
              return results;
            }
          }
          final detail = body['results'] is Map ? (body['results'] as Map)['detail'] : null;
          final raw = '${body['message'] ?? body['detail'] ?? detail ?? ''}'.trim();
          // 官网明确说账号不存在时，回退试一次热辣 `/api/v3/login`。
          if (raw.contains('不存在')) {
            return await _loginHotManga(cleanUser, password);
          }
          throw ApiException(_friendlyLoginError(raw, res.statusCode));
        }
        webError = const ApiException('登录接口返回了无法识别的内容');
      } on ApiException {
        rethrow;
      } on DioException catch (e) {
        webError = e;
      } on FormatException {
        webError = const ApiException('登录接口返回了无法识别的内容');
      }
    }
    if (webError is ApiException) throw webError;
    if (webError is DioException) throw ApiException(_describe(webError));
    throw const ApiException('无法连接拷贝官网，请检查网络、代理或使用网页登录');
  }

  /// 热辣漫画多线路登录兜底（4 位随机数、`source=Official`、`version=2.2.0`）。
  Future<Map<String, dynamic>> _loginHotManga(String username, String password) async {
    final salt = (1000 + Random.secure().nextInt(9000)).toString();
    final payload = {
      'username': username,
      'password': base64.encode(utf8.encode('$password-$salt')),
      'salt': salt,
      'source': 'Official',
      'version': '2.2.0',
      'platform': 3,
    };
    final selector = RouteSelector.instance;
    final hosts = selector.candidates();
    Object? lastFailure;
    for (final host in hosts) {
      final sw = Stopwatch()..start();
      try {
        final res = await _dio.post<Object>(
          '$host/api/v3/login',
          data: payload,
          options: Options(
            contentType: 'application/x-www-form-urlencoded;charset=utf-8',
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        final body = res.data is String ? jsonDecode(res.data as String) : res.data;
        if (body is Map) {
          if (body['code'] == 200 && body['results'] is Map && (body['results'] as Map)['token'] is String) {
            selector.reportSuccess(host, sw.elapsedMilliseconds);
            return Map<String, dynamic>.from(body['results'] as Map);
          }
          final detail = body['results'] is Map ? (body['results'] as Map)['detail'] : null;
          final raw = '${body['message'] ?? body['detail'] ?? detail ?? ''}'.trim();
          throw ApiException(_friendlyLoginError(raw, res.statusCode));
        }
        selector.reportFailure(host);
        lastFailure = const ApiException('登录接口返回了无法识别的内容');
      } on ApiException {
        rethrow;
      } on DioException catch (e) {
        selector.reportFailure(host);
        lastFailure = e;
      } on FormatException {
        selector.reportFailure(host);
        lastFailure = const ApiException('登录接口返回了无法识别的内容');
      }
    }
    if (lastFailure is ApiException) throw lastFailure;
    if (lastFailure is DioException) throw ApiException(_describe(lastFailure));
    throw const ApiException('登录失败，请检查网络或切换数据源线路');
  }

  /// 获取当前凭证的个人资料（用于网页登录后校验 token 并补全用户名/昵称）。
  Future<Map<String, dynamic>> memberInfo(String token) => _get('/api/v3/member/info', const {}, token);

  /// 识别拷贝漫画 IP 风控固定文案（参考 `caolib/kira` `isIpBlockedLoginError`），
  /// 避免用户把出口 IP 风控误当成密码错误。
  static String _friendlyLoginError(String raw, int? statusCode) {
    if (raw.isEmpty) return '登录失败（HTTP $statusCode）';
    const ipBlockHints = [
      '請到官網更新最新APP',
      '請到官网更新最新APP',
      '下載過破解版本',
      '下载过破解版本',
      '限制會自動解除',
      '限制会自动解除',
    ];
    for (final hint in ipBlockHints) {
      if (raw.contains(hint)) {
        return '当前网络 IP 被源站暂时风控，请切换网络/代理，或改用「官网网页登录」';
      }
    }
    return raw;
  }

  /// 源站书架（漫画），补齐 `free_type` / `ordering` / `_update`（参考 `caolib/kira`）。
  Future<PageResult<RemoteComic>> collectedComics(String token, {int offset = 0, int limit = 50}) async => PageResult.parse(
        await _get(
          '/api/v3/member/collect/comics',
          {
            'free_type': 1,
            'limit': limit,
            'offset': offset,
            'ordering': '-datetime_modifier',
            '_update': true,
          },
          token,
        ),
        RemoteComic.fromJson,
      );

  /// 源站浏览历史（漫画），最近的在前。
  Future<PageResult<RemoteComic>> browsedComics(String token, {int offset = 0, int limit = 50}) async => PageResult.parse(
        await _get(
          '/api/v3/member/browse/comics',
          {
            'free_type': 1,
            'limit': limit,
            'offset': offset,
            '_update': true,
          },
          token,
        ),
        RemoteComic.fromJson,
      );

  /// 双向收藏同步：向源站加入或移出书架（参考 `caolib/kira` `MangaApi.toggleCollect`）。
  Future<void> setCollect(String token, String comicUuid, {required bool collect}) async {
    final selector = RouteSelector.instance;
    final hosts = selector.candidates();
    Object? lastFailure;
    var authRejected = false;
    for (final host in hosts) {
      final sw = Stopwatch()..start();
      try {
        final res = await _dio.post<Object>(
          '$host/api/v3/member/collect/comic',
          data: {'comic_id': comicUuid, 'is_collect': collect ? 1 : 0},
          options: Options(
            contentType: Headers.formUrlEncodedContentType,
            headers: {'authorization': 'Token $token'},
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        if (res.statusCode == 401) {
          authRejected = true;
          continue;
        }
        final body = res.data is String ? jsonDecode(res.data as String) : res.data;
        if (body is Map && (body['code'] == 200 || res.statusCode == 200 && body['code'] == null)) {
          selector.reportSuccess(host, sw.elapsedMilliseconds);
          return;
        }
        if (body is Map && body['code'] == 401) {
          authRejected = true;
          continue;
        }
        final msg = body is Map ? '${body['message'] ?? body['detail'] ?? ''}'.trim() : '';
        throw ApiException(msg.isEmpty ? '源站书架更新失败（HTTP ${res.statusCode}）' : msg);
      } on ApiException {
        rethrow;
      } on DioException catch (e) {
        if (e.response?.statusCode == 401) {
          authRejected = true;
          continue;
        }
        selector.reportFailure(host);
        lastFailure = e;
      } on FormatException {
        selector.reportFailure(host);
        lastFailure = const ApiException('源站返回了无法识别的内容');
      }
    }
    if (authRejected) throw const AuthExpired();
    if (lastFailure is ApiException) throw lastFailure;
    if (lastFailure is DioException) throw ApiException(_describe(lastFailure));
    throw const ApiException('源站书架更新失败');
  }

  /// 用最新列表接口测一次连通性，返回耗时。
  Future<Duration> ping() async {
    final sw = Stopwatch()..start();
    await comics(limit: 1);
    return sw.elapsed;
  }
}
