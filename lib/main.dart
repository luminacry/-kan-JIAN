import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'core/account.dart';
import 'core/api.dart';
import 'core/downloads.dart';
import 'core/store.dart';
import 'core/wenku.dart';
import 'core/wenku_web.dart';
import 'ios/ios_app.dart';

/// Android 和 iOS 用同一套界面（按 iOS 26 设计稿实现，代码在 lib/ios）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initStores();
  await AccountService.instance.load();
  await WenkuService.instance.load();
  WenkuService.web = WenkuWebFetcher.instance;
  applyNetworkProxy(ReaderPrefs.instance.proxy);
  // 先发出测速请求，不阻塞首帧；请求会等它算完再挑线路。
  MangaApi.instance.warmUp().ignore();
  await Future.wait([IosApp.syncOrientation(), DownloadStore.instance.initialize()]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  if (Platform.isIOS || ImageFilter.isShaderFilterSupported) {
    await LiquidGlassWidgets.initialize();
  } else {
    await ProgressiveBlur.preload();
  }
  runApp(const IosApp());
}
