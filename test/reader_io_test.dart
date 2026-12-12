import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pastemangax/core/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

ShelfEntry _book(String id) => ShelfEntry(id: id, name: '测试作品', kind: ShelfKind.manga, author: '', cover: '');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/shared_preferences');
  final disk = <String, Object>{};
  final writes = <String>[];
  final library = LibraryStore.instance;
  final prefs = ReaderPrefs.instance;

  Future<void> restart() async {
    SharedPreferences.resetStatic();
    await initStores();
  }

  void turn(String id, int page) => library.recordPosition(
    id: id,
    create: () => _book(id)..followed = false,
    chapterUuid: 'chapter',
    chapterName: '第一话',
    page: page,
    pageCount: 200,
    progress: (page + 1) / 200,
  );

  setUp(() async {
    disk.clear();
    writes.clear();
    disk['flutter.shelf.v1'] = jsonEncode([for (var index = 0; index < 200; index++) _book('book$index').toJson()]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAll') return Map.of(disk);
      final key = call.arguments['key'] as String;
      if (call.method == 'remove') {
        disk.remove(key);
      } else if (call.method == 'setString') {
        writes.add(key);
        disk[key] = call.arguments['value'] as String;
      } else {
        throw UnsupportedError(call.method);
      }
      return true;
    });
    await restart();
  });

  testWidgets('连续翻页合并为一次小记录，重启恢复最后一页且不会改写整张书架', (tester) async {
    final base = disk['flutter.shelf.v1'];
    for (var page = 0; page < 120; page++) {
      turn('book0', page);
    }
    await tester.pump(const Duration(milliseconds: 399));
    expect(writes, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(writes, ['flutter.shelf.resume.v1']);
    expect(disk['flutter.shelf.v1'], base);
    expect((disk[writes.single] as String).length, lessThan(1024));
    await restart();
    expect(library.entry('book0')!.page, 119);
    expect(library.entries, hasLength(200));
  });

  test('切书、已读标记、取消追更和新书记录分别保留', () async {
    turn('book0', 7);
    library.flush();
    await restart();
    turn('book1', 9);
    library.markRead('book0', 'chapter');
    library.flush();
    await restart();
    expect(library.entry('book0')!.page, 7);
    expect(library.entry('book1')!.page, 9);
    expect(library.isRead('book0', 'chapter'), isTrue);
    turn('book1', 11);
    library.flush();
    library.unfollow('book1');
    turn('new', 3);
    turn('new', 5);
    library.flush();
    await restart();
    expect(library.isFollowed('book1'), isFalse);
    expect(library.entry('book1')!.page, 11);
    expect(library.entry('new')!.page, 5);
    expect(library.isFollowed('new'), isFalse);
  });

  test('清历史后不复活旧位置，损坏的单书记录不影响书架加载', () async {
    turn('book0', 7);
    library.flush();
    final old = disk['flutter.shelf.resume.v1']!;
    library.clearHistory();
    library.flush();
    expect(disk.containsKey('flutter.shelf.resume.v1'), isFalse);
    disk['flutter.shelf.resume.v1'] = old;
    await restart();
    expect(library.entry('book0')!.started, isFalse);
    disk['flutter.shelf.resume.v1'] = '{';
    await restart();
    expect(library.entries, hasLength(200));
    expect(library.entry('book0')!.started, isFalse);
  });

  test('亮度拖动后退出和后台事件只保存一次，恢复默认字号也会保存', () async {
    prefs.flush();
    expect(writes, isEmpty);
    for (var tick = 0; tick < 120; tick++) {
      prefs.mangaBrightness = .3 + tick / 200;
    }
    final brightness = prefs.mangaBrightness;
    prefs.flush();
    prefs.flush();
    prefs.flush();
    expect(writes, ['flutter.reader.v1']);
    prefs.fontSize = 22;
    prefs.flush();
    prefs.resetTypography();
    prefs.flush();
    await restart();
    expect(prefs.mangaBrightness, brightness);
    expect(prefs.fontSize, ReaderPrefs.defaults['fontSize']);
  });
}
