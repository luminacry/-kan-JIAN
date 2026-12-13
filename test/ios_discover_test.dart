import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/api.dart';
import 'package:pastemangax/core/config.dart';
import 'package:pastemangax/core/store.dart';
import 'package:pastemangax/ios/ios_discover.dart';
import 'package:pastemangax/ios/ios_theme.dart';
import 'package:pastemangax/ui/widgets.dart' show SliverCoverGrid;
import 'package:shared_preferences/shared_preferences.dart';

class _DiscoverAdapter implements HttpClientAdapter {
  final offsets = <int>[];
  int rankRequests = 0;
  bool failNextPage = false;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body, Future<void>? cancel) async {
    final offset = int.parse(options.uri.queryParameters['offset']!);
    final ranking = options.uri.path == '/api/v3/ranks';
    if (ranking) {
      rankRequests++;
    } else {
      offsets.add(offset);
      if (failNextPage && offset > 0) {
        failNextPage = false;
        return ResponseBody.fromString('{"results":null}', 200);
      }
    }
    final items = [
      for (var index = 1; index <= (ranking ? 3 : 8); index++)
        if (ranking)
          {'sort': index, 'comic': _comic('排行$index')}
        else
          _comic('作品${offset + index}'),
    ];
    final results = {'offset': offset, 'total': ranking ? 3 : 80, 'list': items};
    return ResponseBody.fromString(jsonEncode({'results': results}), 200);
  }

  Map<String, String> _comic(String name) => {'name': name, 'path_word': name, 'cover': 'sample:$name'};

  @override
  void close({bool force = false}) {}
}

void main() {
  late _DiscoverAdapter adapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await initStores();
    adapter = _DiscoverAdapter();
    MangaApi.instance.adapter = adapter;
  });

  Future<void> open(WidgetTester tester, Widget page, Size size) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: page));
    await tester.pumpAndSettle();
  }

  testWidgets('最近更新：手机已满不预取，窗口展开后连续补到可滚动即停止', (tester) async {
    await open(tester, const IosLatestPage(), const Size(390, 680));
    expect(adapter.offsets, [0]);
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(adapter.offsets, [0, 8, 16]);
    expect(tester.widget<SliverCoverGrid>(find.byType(SliverCoverGrid)).itemCount, 24);
    expect(tester.getTopLeft(find.text('作品8')).dy, tester.getTopLeft(find.text('作品1')).dy);
    expect(tester.getTopLeft(find.text('作品9')).dy, greaterThan(tester.getTopLeft(find.text('作品8')).dy));
    tester.view.physicalSize = const Size(480, 800);
    await tester.pumpAndSettle();
    expect(adapter.offsets, [0, 8, 16]);
  });

  testWidgets('最近更新：宽屏补页失败后保留已加载内容，等待手动重试', (tester) async {
    adapter.failNextPage = true;
    await open(tester, const IosLatestPage(), const Size(1280, 800));
    tester.view.physicalSize = const Size(1280, 820);
    await tester.pumpAndSettle();
    expect(adapter.offsets, [0, 8]);
    expect(find.text('作品1'), findsOneWidget);
    await tester.tap(find.text('加载失败，点按重试'));
    await tester.pumpAndSettle();
    expect(adapter.offsets, [0, 8, 8, 16]);
    expect(find.text('加载失败，点按重试'), findsNothing);
  });

  testWidgets('发现：840dp 起排行按行双列，缩窗后顺序和请求数不变，题材使用封面网格', (tester) async {
    const page = Scaffold(body: Padding(padding: EdgeInsets.symmetric(horizontal: 20), child: IosDiscoverPage()));
    await open(tester, page, const Size(880, 1000));
    Offset position(int rank) => tester.getTopLeft(find.text('排行$rank'));
    expect(position(1).dy, closeTo(position(2).dy, .5));
    expect(position(1).dx, lessThan(position(2).dx));
    expect(position(3).dx, position(1).dx);
    expect(position(3).dy, greaterThan(position(1).dy));
    tester.view.physicalSize = const Size(879, 1000);
    await tester.pumpAndSettle();
    expect(position(1).dy, lessThan(position(2).dy));
    expect(position(2).dy, lessThan(position(3).dy));
    expect(position(1).dx, position(2).dx);
    expect(adapter.rankRequests, 1);
    expect(adapter.offsets, [0]);
    await tester.tap(find.text(AppConfig.themes.first.$1));
    await tester.pumpAndSettle();
    expect(find.byType(SliverCoverGrid), findsOneWidget);
    expect(tester.getTopLeft(find.text('作品1')).dy, tester.getTopLeft(find.text('作品5')).dy);
    expect(tester.getTopLeft(find.text('作品6')).dy, greaterThan(tester.getTopLeft(find.text('作品5')).dy));
  });
}
