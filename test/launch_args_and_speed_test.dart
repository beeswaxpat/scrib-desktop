import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:provider/provider.dart';
import 'package:scrib_desktop/main.dart';
import 'package:scrib_desktop/providers/editor_provider.dart';
import 'package:scrib_desktop/services/file_service.dart';
import 'package:scrib_desktop/services/settings_service.dart';
import 'package:scrib_desktop/widgets/tab_bar_widget.dart';

/// SettingsService test double that skips Hive disk writes for `addRecentFile`.
/// In Flutter's `testWidgets` FakeAsync zone, Hive's VM file-backend write lock
/// (`ReadWriteSync`) hangs `Hive.close()` in `tearDown` when a `put()` starts
/// inside a post-frame callback rather than `runAsync`.
class _NoRecentDiskWriteSettings extends SettingsService {
  final List<String> recordedRecent = [];

  @override
  Future<void> addRecentFile(String path) async {
    recordedRecent.remove(path);
    recordedRecent.insert(0, path);
  }
}

void main() {
  group('resolveDefaultSaveDir (OneDrive-safe default folder)', () {
    test('places Scrib directly under the user home directory', () {
      expect(
        resolveDefaultSaveDir(r'C:\Users\Pat'),
        'C:\\Users\\Pat${Platform.pathSeparator}Scrib',
      );
    });

    test('trims trailing slashes and surrounding whitespace', () {
      expect(
        resolveDefaultSaveDir('  C:\\Users\\Pat\\\\  '),
        'C:\\Users\\Pat${Platform.pathSeparator}Scrib',
      );
      expect(
        resolveDefaultSaveDir('C:/Users/Pat/'),
        'C:/Users/Pat${Platform.pathSeparator}Scrib',
      );
    });

    test('returns null for missing or empty profile paths', () {
      expect(resolveDefaultSaveDir(null), isNull);
      expect(resolveDefaultSaveDir(''), isNull);
      expect(resolveDefaultSaveDir('   '), isNull);
      expect(resolveDefaultSaveDir(r'\\\'), isNull);
    });
  });

  group('filterOpenableArgs (Explorer double-click launch args)', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('scrib_args_');
    });

    tearDown(() async {
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    test('keeps existing supported note files and skips flags, dirs and junk',
        () async {
      final scrb = File('${tmp.path}${Platform.pathSeparator}secret.SCRB')
        ..writeAsStringSync('stub');
      final txt = File('${tmp.path}${Platform.pathSeparator}note.txt')
        ..writeAsStringSync('hello');
      final rtf = File('${tmp.path}${Platform.pathSeparator}doc.rtf')
        ..writeAsStringSync(r'{\rtf1 hi}');
      final md = File('${tmp.path}${Platform.pathSeparator}readme.md')
        ..writeAsStringSync('# hi');
      final exe = File('${tmp.path}${Platform.pathSeparator}tool.exe')
        ..writeAsStringSync('mz');
      final noExt = File('${tmp.path}${Platform.pathSeparator}LICENSE')
        ..writeAsStringSync('mit');
      final subDir = Directory('${tmp.path}${Platform.pathSeparator}folder')
        ..createSync();
      final missing = '${tmp.path}${Platform.pathSeparator}does_not_exist.txt';

      final filtered = filterOpenableArgs([
        '--verbose',
        '-x',
        '',
        '   ',
        subDir.path,
        missing,
        exe.path,
        noExt.path,
        scrb.path,
        txt.path,
        rtf.path,
        md.path,
        // Canonical duplicate (different case on Windows)
        txt.path.toUpperCase(),
      ]);

      expect(filtered, [scrb.path, txt.path, rtf.path, md.path]);
    });
  });

  group('ScribTabBar instant tab switching and closing', () {
    late Directory tmp;
    late SettingsService settings;
    late EditorProvider editor;
    late FileService fs;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('scrib_speed_');
      settings = SettingsService();
      await settings.initForTests(tmp.path);
      fs = FileService();
      editor = EditorProvider(fs, settings);
    });

    tearDown(() async {
      editor.dispose();
      await Hive.close();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    Widget harness() => MaterialApp(
          home: ChangeNotifierProvider<EditorProvider>.value(
            value: editor,
            child: Scaffold(
              body: ScribTabBar(
                onCloseTab: (i) => editor.closeTab(i),
                onRenameTab: (_, _) {},
                onCloseOthers: (_) {},
                onCloseToRight: (_) {},
                onCloseAll: () {},
              ),
            ),
          ),
        );

    testWidgets('clicking another tab switches immediately without 300ms delay',
        (t) async {
      editor.addNewTab();
      editor.setActiveTab(0);
      final secondTabName = editor.tabs[1].displayName;

      await t.pumpWidget(harness());
      expect(editor.activeTabIndex, 0);

      await t.tap(find.text(secondTabName));
      // A single 16ms frame pump must already switch tabs (no 300ms
      // DoubleTapGestureRecognizer arena hold).
      await t.pump(const Duration(milliseconds: 16));
      expect(editor.activeTabIndex, 1);
    });

    testWidgets('clicking tab X closes immediately without 300ms delay',
        (t) async {
      editor.addNewTab();
      expect(editor.tabs.length, 2);

      await t.pumpWidget(harness());
      await t.tap(find.byIcon(Icons.close).first);
      await t.pump(const Duration(milliseconds: 16));
      expect(editor.tabs.length, 1);
    });

    testWidgets(
        'closing tab 0 and clicking its successor does not misfire rename',
        (t) async {
      editor.addNewTab();
      editor.setActiveTab(0);
      final firstName = editor.tabs[0].displayName;
      final secondName = editor.tabs[1].displayName;

      await t.pumpWidget(harness());
      await t.tap(find.text(firstName));
      await t.pump(const Duration(milliseconds: 16));

      await t.tap(find.byIcon(Icons.close).first);
      await t.pump(const Duration(milliseconds: 16));

      await t.tap(find.text(secondName));
      await t.pump(const Duration(milliseconds: 16));

      expect(find.byType(TextField), findsNothing);
    });
  });

  group('MainScreen launch arguments and single-instance handoff', () {
    const windowChannel = MethodChannel('window_manager');
    const launchChannel = MethodChannel('com.beeswaxpat.scrib_desktop/launch');

    late Directory tmp;
    late SettingsService settings;
    late EditorProvider editor;
    late FileService fs;
    late List<MethodCall> windowCalls;
    late bool editorDisposed;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('scrib_launch_');
      settings = _NoRecentDiskWriteSettings();
      await settings.initForTests(tmp.path);
      fs = FileService();
      editor = EditorProvider(fs, settings);
      editorDisposed = false;
      windowCalls = [];
    });

    tearDown(() async {
      if (!editorDisposed) {
        editor.dispose();
        editorDisposed = true;
      }
      await Hive.close();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    VoidCallback ignoreTestFontOverflow() {
      final original = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          return;
        }
        original?.call(details);
      };
      return () => FlutterError.onError = original;
    }

    Future<void> waitUntil(WidgetTester t, bool Function() condition) async {
      for (var i = 0; i < 50 && !condition(); i++) {
        await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
    }

    Future<void> pumpApp(
      WidgetTester t, {
      List<String> initialFiles = const [],
    }) async {
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(windowChannel, (call) async {
        windowCalls.add(call);
        return null;
      });
      messenger.setMockMethodCallHandler(
          const MethodChannel('desktop_drop'), (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(windowChannel, null);
        messenger.setMockMethodCallHandler(
            const MethodChannel('desktop_drop'), null);
      });
      await t.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));

      await t.pumpWidget(ScribDesktopApp(
        settingsService: settings,
        editorProvider: editor,
        fileService: fs,
        initialFiles: initialFiles,
      ));
      await t.pump(const Duration(milliseconds: 50));
    }

    testWidgets(
        'opens initialFiles on launch, accepts second-instance openFiles, and deduplicates open tabs',
        (t) async {
      final restore = ignoreTestFontOverflow();
      addTearDown(restore);
      final noteA = File('${tmp.path}${Platform.pathSeparator}alpha.txt')
        ..writeAsStringSync('Alpha content');
      final noteB = File('${tmp.path}${Platform.pathSeparator}beta.txt')
        ..writeAsStringSync('Beta note content');

      await pumpApp(t, initialFiles: [noteA.path]);
      // Wait until openFile() finishes stampDiskState + addRecentFile (Hive
      // write) and calls _invalidateActiveText() so wordCount reflects Alpha.
      await waitUntil(
          t,
          () =>
              editor.activeTab?.filePath == noteA.path &&
              editor.wordCount == 2);
      await t.pump();

      expect(editor.tabs.length, 1);
      expect(editor.activeTab?.filePath, noteA.path);
      expect(editor.activeTab?.controller.text, 'Alpha content');

      // Simulate a second Scrib process handing off noteB via WM_COPYDATA.
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        launchChannel.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall('openFiles', [noteB.path])),
        (_) {},
      );
      await waitUntil(
          t,
          () =>
              editor.activeTab?.filePath == noteB.path &&
              editor.wordCount == 3);
      await t.pump();

      expect(editor.tabs.length, 2);
      expect(editor.activeTab?.filePath, noteB.path);
      expect(editor.activeTab?.controller.text, 'Beta note content');

      // Re-opening noteA activates its existing tab instead of duplicating.
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        launchChannel.name,
        const StandardMethodCodec()
            .encodeMethodCall(MethodCall('openFiles', [noteA.path])),
        (_) {},
      );
      await waitUntil(t, () => editor.activeTab?.filePath == noteA.path);
      await t.pump();

      expect(editor.tabs.length, 2);
      expect(editor.activeTab?.filePath, noteA.path);
    });

    testWidgets(
        'quitting hides window immediately before allowClose and close',
        (t) async {
      final restore = ignoreTestFontOverflow();
      addTearDown(restore);
      await pumpApp(t);

      await t.runAsync(() async {
        await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          windowChannel.name,
          const StandardMethodCodec()
              .encodeMethodCall(const MethodCall('onEvent', {'eventName': 'close'})),
          (_) {},
        );
        await t.pump();
      });
      await waitUntil(t, () => windowCalls.any((c) => c.method == 'close'));
      await t.pump(const Duration(milliseconds: 100));
      // onWindowClose disposes editorProvider as part of teardown.
      editorDisposed = true;

      final methods = windowCalls.map((c) => c.method).toList();
      final hideIdx = methods.indexOf('hide');
      final closeIdx = methods.indexOf('close');
      expect(hideIdx, greaterThanOrEqualTo(0),
          reason: 'window must hide immediately so quit feels instant');
      expect(closeIdx, greaterThan(hideIdx),
          reason: 'hide must happen before teardown finishes and calls close()');
      expect(methods, isNot(contains('destroy')));
    });
  });
}
