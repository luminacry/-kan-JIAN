import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/account.dart';
import '../core/config.dart';
import 'ios_theme.dart';

/// 拷贝漫画官网网页登录页（参考 `caolib/kira` 的网页通道）：
/// 使用移动端专属入口 `/h5/login`，适配手机屏幕且无桌面首页弹窗遮挡；
/// 用户完成登录或注册后自动探测 Cookie / LocalStorage 中的 `token` 并同步书架。
class IosCopyWebLoginPage extends StatefulWidget {
  const IosCopyWebLoginPage({super.key, this.initialUsername = ''});

  final String initialUsername;

  @override
  State<IosCopyWebLoginPage> createState() => _IosCopyWebLoginPageState();
}

class _IosCopyWebLoginPageState extends State<IosCopyWebLoginPage> {
  static const _loginPath = '/h5/login';

  late final WebViewController _controller;
  int _hostIndex = 0;
  bool _loading = true;
  bool _saving = false;
  bool _done = false;
  String? _error;

  String get _host => AppConfig.copyWebHosts[_hostIndex];

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) setState(() => _loading = true);
        },
        onPageFinished: (url) {
          if (!mounted) return;
          setState(() => _loading = false);
          _prefillUsernameIfNeeded();
          if (!_saving && !_done && !url.contains('/login')) {
            _grab(quiet: true);
          }
        },
        onUrlChange: (change) {
          final url = change.url ?? '';
          if (mounted &&
              url.isNotEmpty &&
              !url.contains('/login') &&
              !url.contains('/register') &&
              !url.contains('/init') &&
              !_saving &&
              !_done) {
            Future<void>.delayed(const Duration(milliseconds: 500), () {
              if (mounted && !_saving && !_done) _grab(quiet: true);
            });
          }
        },
      ))
      ..loadRequest(Uri.parse('$_host$_loginPath'));
  }

  Future<void> _prefillUsernameIfNeeded() async {
    final u = widget.initialUsername.trim();
    if (u.isEmpty) return;
    try {
      await _controller.runJavaScript('''
        (() => {
          const el = document.querySelector('form.van-form input.van-field__control, form.el-form input.el-input__inner');
          if (!el || el.value) return;
          const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
          setter.call(el, ${jsonEncode(u)});
          el.dispatchEvent(new Event('input', { bubbles: true }));
        })();
      ''');
    } catch (_) {}
  }

  void _switchHost() {
    setState(() {
      _hostIndex = (_hostIndex + 1) % AppConfig.copyWebHosts.length;
      _error = null;
      _loading = true;
    });
    _controller.loadRequest(Uri.parse('$_host$_loginPath'));
  }

  static String _unquote(String raw) {
    final v = raw.trim();
    if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
      return v.substring(1, v.length - 1);
    }
    return v;
  }

  static Map<String, String> _parseCookieHeader(String raw) {
    final out = <String, String>{};
    for (final part in raw.split(';')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final k = part.substring(0, idx).trim();
      final v = _unquote(part.substring(idx + 1));
      if (k.isNotEmpty && v.isNotEmpty) out[k] = v;
    }
    return out;
  }

  Future<({String token, String username, String nickname})?> _extractCredentials() async {
    final cookies = <String, String>{};
    try {
      final mgr = await WebViewCookieManager().getCookies(domain: Uri.parse(_host));
      for (final c in mgr) {
        final v = _unquote(c.value);
        if (v.isNotEmpty) cookies[c.name] = v;
      }
    } catch (_) {}

    if ((cookies['token'] ?? '').isEmpty) {
      try {
        final raw = await _controller.runJavaScriptReturningResult('document.cookie');
        String text;
        if (raw is String) {
          try {
            final decoded = jsonDecode(raw);
            text = decoded is String ? decoded : _unquote(raw);
          } catch (_) {
            text = _unquote(raw);
          }
        } else {
          text = raw.toString();
        }
        cookies.addAll(_parseCookieHeader(text));
      } catch (_) {}
    }

    var token = _unquote(cookies['token'] ?? '');
    var username = _unquote(cookies['username'] ?? '');
    var nickname = '';
    try {
      nickname = Uri.decodeComponent(_unquote(cookies['name'] ?? ''));
    } catch (_) {
      nickname = _unquote(cookies['name'] ?? '');
    }

    if (token.isEmpty) {
      try {
        final lsRaw = await _controller.runJavaScriptReturningResult(
          'JSON.stringify({ls: Object.assign({}, localStorage), ss: Object.assign({}, sessionStorage)})',
        );
        final decodedStr = lsRaw is String ? jsonDecode(lsRaw) : lsRaw;
        final obj = decodedStr is String ? jsonDecode(decodedStr) : decodedStr;
        if (obj is Map) {
          for (final scope in [obj['ls'], obj['ss']]) {
            if (scope is! Map) continue;
            final directTok = scope['token'];
            if (directTok is String && _unquote(directTok).isNotEmpty) {
              token = _unquote(directTok);
            }
            for (final v in scope.values) {
              if (v is! String) continue;
              final t = v.trim();
              if (!t.startsWith('{')) continue;
              try {
                final m = jsonDecode(t);
                if (m is Map && m['token'] is String && _unquote(m['token'] as String).isNotEmpty) {
                  token = _unquote(m['token'] as String);
                  if (username.isEmpty) username = '${m['username'] ?? ''}'.trim();
                  if (nickname.isEmpty) nickname = '${m['nickname'] ?? ''}'.trim();
                  break;
                }
              } catch (_) {}
            }
            if (token.isNotEmpty) break;
          }
        }
      } catch (_) {}
    }

    if (token.isEmpty) return null;
    return (token: token, username: username, nickname: nickname);
  }

  Future<void> _grab({bool quiet = false}) async {
    if (_saving || _done) return;
    setState(() {
      _saving = true;
      if (!quiet) _error = null;
    });
    try {
      final creds = await _extractCredentials();
      if (creds == null) {
        if (!quiet && mounted) {
          setState(() => _error = '尚未检测到登录凭证，请先在网页中完成登录');
        }
        return;
      }
      await AccountService.instance.loginWithToken(
        token: creds.token,
        username: creds.username,
        nickname: creds.nickname,
      );
      _done = true;
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      final msg = '$e';
      setState(() => _error = quiet ? null : msg);
      if (!quiet) showIosToast(context, msg);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Scaffold(
      backgroundColor: IosColors.bg,
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, top + 4, 16, 8),
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  GlassButton(icon: 'chevronLeft', label: '返回', onTap: () => Navigator.pop(context)),
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_loading) ...[
                          const CupertinoActivityIndicator(radius: 8),
                          const SizedBox(width: 8),
                        ],
                        Text(
                          '拷贝漫画官网登录',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.ink),
                        ),
                      ],
                    ),
                  ),
                  TextAction(
                    label: '换域名',
                    color: IosColors.muted,
                    onTap: _switchHost,
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: WebViewWidget(controller: _controller)),
          Container(
            padding: EdgeInsets.fromLTRB(20, 12, 20, bottom + 12),
            decoration: BoxDecoration(
              color: IosColors.bg,
              border: Border(top: BorderSide(color: IosColors.line, width: .5)),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: IosColors.accent)),
                ),
              Pressable(
                onTap: _saving ? null : _grab,
                semanticLabel: '已完成登录',
                child: Container(
                  height: 50,
                  decoration: BoxDecoration(color: IosColors.accent, borderRadius: BorderRadius.circular(25)),
                  child: Center(
                    child: _saving
                        ? CupertinoActivityIndicator(color: IosColors.onAccent)
                        : Text('我已登录，读取凭证', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IosColors.onAccent)),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '在官网页面完成登录或注册后会自动识别，也可点上方按钮手动读取。应用只保存登录凭证，不保存密码。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, height: 1.4, color: IosColors.muted),
              ),
            ]),
          ),
        ],
      ),
    );
  }
}
