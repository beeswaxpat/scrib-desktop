import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show Attribute, ChangeSource, QuillController;
import 'package:provider/provider.dart';
import 'package:file_selector/file_selector.dart'
    show XTypeGroup, getDirectoryPath, openFiles;
import 'package:desktop_drop/desktop_drop.dart';
import '../dialogs/about_dialog.dart';
import '../dialogs/calculator_dialog.dart';
import '../dialogs/confirm_dialog.dart';
import '../dialogs/link_dialog.dart';
import '../dialogs/password_dialog.dart';
import '../dialogs/shortcuts_dialog.dart';
import '../providers/editor_provider.dart';
import '../services/atomic_write.dart' show canonicalPath;
import '../services/file_operations.dart';
import '../services/file_service.dart';
import '../services/print_service.dart';
import '../services/rtf_service.dart';
import '../services/settings_service.dart';
import '../widgets/command_palette.dart';
import '../widgets/tab_bar_widget.dart';
import '../widgets/editor_widget.dart';
import '../widgets/image_embed_builder.dart';
import '../widgets/table_embed_builder.dart';
import '../widgets/formatting_toolbar_widget.dart';
import '../widgets/status_bar_widget.dart';
import '../widgets/toolbar_widget.dart';
import '../widgets/search_bar_widget.dart';
import '../widgets/global_search_widget.dart';

/// Extensions Scrib can open. Shared by the file picker and drag-and-drop so
/// both accept exactly the same set.
const List<String> kOpenableExtensions = [
  'txt', 'scrb', 'rtf', 'md', 'log', 'csv', 'json', 'xml', 'yaml', 'yml', 'ini', 'cfg',
];

/// Resolve a Ctrl+digit tab jump: digits 1-8 target that tab (1-based) when it
/// exists; 9 always targets the last tab. Returns null when there is no valid
/// target (out-of-range digit or not enough tabs).
@visibleForTesting
int? tabIndexForDigit(int digit, int tabCount) {
  if (tabCount <= 0) return null;
  if (digit == 9) return tabCount - 1;
  if (digit < 1 || digit > 8) return null;
  final index = digit - 1;
  return index < tabCount ? index : null;
}

/// What File > Print must do first for [tab] (see [PrintService.gate]).
///
/// A tab counts as encrypted when it is flagged for encryption or its file
/// on disk is a `.scrb`: Ctrl+E flips the flag without touching the path, so
/// either one alone means the user treats this note as encrypted.
@visibleForTesting
PrintGate printGateFor(EditorTab tab) => PrintService.gate(
      isLocked: tab.isLocked,
      encrypted: tab.isEncrypted || tab.hasScrbPath,
      richText: tab.mode == EditorMode.richText,
      plainText: tab.controller.text,
      deltaJson: tab.deltaJson,
    );

/// Session-local history of closed, file-backed tabs for Ctrl+Shift+T.
/// Untitled tabs have no on-disk identity and are not restorable. Paths are
/// deduplicated on push (a tab closed twice occupies one slot, at its most
/// recent position) and compared canonically so Windows case/separator
/// variants of one file cannot produce duplicate entries.
@visibleForTesting
class ClosedTabHistory {
  static const int _capacity = 20;
  final List<String> _paths = [];

  void push(String path) {
    final canonical = canonicalPath(path);
    _paths.removeWhere((p) => canonicalPath(p) == canonical);
    _paths.add(path);
    if (_paths.length > _capacity) _paths.removeAt(0);
  }

  /// Pop the most recently closed path that is not currently open. Entries
  /// matching [openPaths] are skipped and dropped (reopening them would just
  /// activate the existing tab). Returns null when nothing is restorable.
  String? popNextToReopen(Iterable<String> openPaths) {
    final open = openPaths.map(canonicalPath).toSet();
    while (_paths.isNotEmpty) {
      final candidate = _paths.removeLast();
      if (!open.contains(canonicalPath(candidate))) return candidate;
    }
    return null;
  }

  bool get isEmpty => _paths.isEmpty;
}

/// Main Scrib Desktop screen. Delegates dialogs to [dialogs/] and the
/// save/save-as decision tree to [FileOperations].
class MainScreen extends StatefulWidget {
  /// File paths passed on launch (e.g. double-clicking a `.scrb` in Explorer).
  final List<String> initialFiles;

  const MainScreen({super.key, this.initialFiles = const []});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  static const _launchChannel = MethodChannel('com.beeswaxpat.scrib_desktop/launch');

  bool _isDragging = false;
  String? _processingMessage; // non-null → show loading overlay
  final _editorKey = GlobalKey<ScribEditorState>();

  /// Closed file-backed tabs this session, most recent last (Ctrl+Shift+T).
  final _closedTabs = ClosedTabHistory();

  /// True from Ctrl+P until the print dialog and the job are done, so a
  /// second Ctrl+P cannot open a second dialog over the first.
  bool _printing = false;

  /// The active tab's QuillController (null in plain-text mode). Published by
  /// ScribEditor so the formatting toolbar and find bar can react without a
  /// post-frame setState round-trip on the whole screen.
  final ValueNotifier<QuillController?> _activeQuill = ValueNotifier(null);

  @override
  void initState() {
    super.initState();
    // Feed the auto-lock idle clock. Pointer events reset it via the Listener
    // in build; this handler covers the keyboard (returning false so the event
    // still reaches the focused widget).
    HardwareKeyboard.instance.addHandler(_onGlobalKey);
    _launchChannel.setMethodCallHandler(_handleLaunchCall);
    if (widget.initialFiles.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await context.read<EditorProvider>().sessionRestoreDone;
        if (mounted) await _openExternalPaths(widget.initialFiles);
      });
    }
  }

  Future<dynamic> _handleLaunchCall(MethodCall call) async {
    if (call.method == 'openFiles' && call.arguments is List) {
      final raw = [
        for (final item in (call.arguments as List))
          if (item is String) item,
      ];
      if (mounted && raw.isNotEmpty) {
        unawaited(_openExternalPaths(raw));
      }
    }
  }

  /// Open one or more file paths received from command-line launch args or a
  /// second-instance handoff (e.g. double-clicking a `.scrb` in Explorer).
  Future<void> _openExternalPaths(List<String> paths) async {
    for (final raw in paths) {
      if (!mounted) return;
      final path = raw.trim();
      if (path.isEmpty || path.startsWith('-')) continue;
      if (FileSystemEntity.isDirectorySync(path)) continue;
      if (!_isSupportedOpenPath(path)) continue;
      if (!File(path).existsSync()) continue;
      await _openFilePath(context, path);
    }
  }

  bool _onGlobalKey(KeyEvent event) {
    context.read<EditorProvider>().noteActivity();
    return false;
  }

  @override
  void dispose() {
    _launchChannel.setMethodCallHandler(null);
    HardwareKeyboard.instance.removeHandler(_onGlobalKey);
    _activeQuill.dispose();
    super.dispose();
  }

  FileOperations get _fileOps => FileOperations(
        context.read<FileService>(),
        context.read<SettingsService>(),
      );

  void _setProcessing(String? message) {
    if (!mounted) return;
    setState(() => _processingMessage = message);
  }

  /// Whether [path]'s extension is one Scrib can open (used to filter drops).
  static bool _isSupportedOpenPath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1 || dot == path.length - 1) return false;
    return kOpenableExtensions.contains(path.substring(dot + 1).toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    final showSearch = context.select<EditorProvider, bool>((e) => e.showSearch);
    final showGlobalSearch = context.select<EditorProvider, bool>((e) => e.showGlobalSearch);
    context.select<EditorProvider, int>((e) => e.activeTabIndex);
    final activeMode = context.select<EditorProvider, EditorMode?>((e) => e.activeTab?.mode);
    context.select<EditorProvider, bool>((e) => e.activeTab?.isEncrypted ?? false);
    final colorScheme = Theme.of(context).colorScheme;

    return CallbackShortcuts(
      bindings: _buildShortcuts(context),
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => context.read<EditorProvider>().noteActivity(),
        onPointerSignal: (_) => context.read<EditorProvider>().noteActivity(),
        child: Focus(
        autofocus: true,
        child: DropTarget(
          onDragEntered: (_) => setState(() => _isDragging = true),
          onDragExited: (_) => setState(() => _isDragging = false),
          onDragDone: (details) {
            setState(() => _isDragging = false);
            bool rejectedAny = false;
            for (final file in details.files) {
              final path = file.path;
              if (FileSystemEntity.isDirectorySync(path)) {
                rejectedAny = true;
                continue;
              }
              if (!_isSupportedOpenPath(path)) {
                rejectedAny = true;
                continue;
              }
              _openFilePath(context, path);
            }
            if (rejectedAny && context.mounted) {
              _showSnack(context, 'Some items were skipped (only text files can be opened).');
            }
          },
          child: Scaffold(
            body: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildMenuBar(context),
                    ScribToolbar(
                      onOpenFile: () => _openFileDialog(context),
                      onSaveFile: () => _saveFile(context),
                      onSaveFileAs: () => _saveFileAs(context),
                      onToggleMode: () => _confirmToggleEditorMode(context),
                      onToggleEncryption: () => _toggleEncryption(context),
                    ),
                    ScribTabBar(
                      onCloseTab: (index) => _closeTabByIndex(context, index),
                      onRenameTab: (index, newName) => _renameTab(context, index, newName),
                      onCloseOthers: (index) => _closeOtherTabs(context, index),
                      onCloseToRight: (index) => _closeTabsToRight(context, index),
                      onCloseAll: () => _closeAllTabs(context),
                    ),
                    const Divider(height: 1),
                    if (showGlobalSearch) const GlobalSearchPanel(),
                    if (showSearch)
                      ValueListenableBuilder<QuillController?>(
                        valueListenable: _activeQuill,
                        builder: (context, quillCtrl, _) =>
                            ScribSearchBar(quillController: quillCtrl),
                      ),
                    if (activeMode == EditorMode.richText)
                      ValueListenableBuilder<QuillController?>(
                        valueListenable: _activeQuill,
                        builder: (context, quillCtrl, _) => quillCtrl == null
                            ? const SizedBox.shrink()
                            : ScribFormattingToolbar(controller: quillCtrl),
                      ),
                    Expanded(
                      child: ScribEditor(
                        key: _editorKey,
                        activeQuillNotifier: _activeQuill,
                        onUnlockRequested: () => _unlockActiveTab(context),
                      ),
                    ),
                    const ScribStatusBar(),
                  ],
                ),
                if (_isDragging)
                  Container(
                    color: colorScheme.primary.withValues(alpha: 0.1),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.file_open, size: 48, color: colorScheme.primary),
                          const SizedBox(height: 12),
                          Text(
                            'Drop file to open',
                            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              color: colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (_processingMessage != null)
                  Container(
                    color: Colors.black54,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: colorScheme.primary),
                          const SizedBox(height: 16),
                          Text(
                            _processingMessage!,
                            style: const TextStyle(color: Colors.white70, fontSize: 14),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  Map<ShortcutActivator, VoidCallback> _buildShortcuts(BuildContext context) {
    final editor = context.read<EditorProvider>();
    return {
      const SingleActivator(LogicalKeyboardKey.keyN, control: true): () => editor.addNewTab(),
      const SingleActivator(LogicalKeyboardKey.keyO, control: true): () => _openFileDialog(context),
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => _saveFile(context),
      const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): () => _saveFileAs(context),
      const SingleActivator(LogicalKeyboardKey.keyP, control: true): () => _printActiveTab(context),
      const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => _closeCurrentTab(context),
      const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => editor.openFind(),
      const SingleActivator(LogicalKeyboardKey.keyH, control: true): () => editor.openFindReplace(),
      const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true): () => editor.toggleGlobalSearch(),
      const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
        final tab = editor.activeTab;
        if (tab == null) return;
        final quillCtrl = _activeQuill.value;
        if (tab.mode == EditorMode.richText && quillCtrl != null) {
          quillCtrl.redo();
        } else {
          tab.undoController.redo();
        }
      },
      const SingleActivator(LogicalKeyboardKey.keyE, control: true): () => _toggleEncryption(context),
      const SingleActivator(LogicalKeyboardKey.tab, control: true): () => _nextTab(context),
      const SingleActivator(LogicalKeyboardKey.tab, control: true, shift: true): () => _prevTab(context),
      // Ctrl+1..8 jump to that tab; Ctrl+9 jumps to the last tab.
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): () => _goToTab(context, 1),
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): () => _goToTab(context, 2),
      const SingleActivator(LogicalKeyboardKey.digit3, control: true): () => _goToTab(context, 3),
      const SingleActivator(LogicalKeyboardKey.digit4, control: true): () => _goToTab(context, 4),
      const SingleActivator(LogicalKeyboardKey.digit5, control: true): () => _goToTab(context, 5),
      const SingleActivator(LogicalKeyboardKey.digit6, control: true): () => _goToTab(context, 6),
      const SingleActivator(LogicalKeyboardKey.digit7, control: true): () => _goToTab(context, 7),
      const SingleActivator(LogicalKeyboardKey.digit8, control: true): () => _goToTab(context, 8),
      const SingleActivator(LogicalKeyboardKey.digit9, control: true): () => _goToTab(context, 9),
      const SingleActivator(LogicalKeyboardKey.keyT, control: true, shift: true): () =>
          _reopenClosedTab(context),
      const SingleActivator(LogicalKeyboardKey.keyG, control: true): () => _goToLine(context),
      const SingleActivator(LogicalKeyboardKey.keyM, control: true): () { _confirmToggleEditorMode(context); },
      const SingleActivator(LogicalKeyboardKey.equal, control: true): () => _zoomIn(context),
      const SingleActivator(LogicalKeyboardKey.minus, control: true): () => _zoomOut(context),
      const SingleActivator(LogicalKeyboardKey.digit0, control: true): () => _resetZoom(context),
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (editor.showGlobalSearch) {
          editor.toggleGlobalSearch();
        } else if (editor.showSearch) {
          editor.closeSearch();
        }
      },
      const SingleActivator(LogicalKeyboardKey.f1): () => showShortcutsDialog(context),
      const SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true):
          () => _openCommandPalette(context),
      const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
          _toggleLockActiveTab(context),
      // Rich-text formatting (Word / Google Docs standard bindings).
      const SingleActivator(LogicalKeyboardKey.digit8, control: true, shift: true):
          () => _toggleListShortcut(Attribute.ul),
      const SingleActivator(LogicalKeyboardKey.digit7, control: true, shift: true):
          () => _toggleListShortcut(Attribute.ol),
      const SingleActivator(LogicalKeyboardKey.digit9, control: true, shift: true):
          () => _toggleListShortcut(Attribute.unchecked),
      const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
          _insertLink(context),
    };
  }

  /// Ctrl+Shift+7/8/9 — toggle a list type on the active rich-text editor.
  void _toggleListShortcut(Attribute target) {
    final quillCtrl = _activeQuill.value;
    if (quillCtrl == null) return; // plain-text tab: no-op
    toggleList(quillCtrl, target);
  }

  Future<void> _insertLink(BuildContext context) async {
    final quillCtrl = _activeQuill.value;
    if (quillCtrl == null) {
      _showSnack(context, 'Switch to Rich Text (Ctrl+M) to insert links.');
      return;
    }
    await showLinkEditor(context, quillCtrl);
  }

  Widget _buildMenuBar(BuildContext context) {
    final editor = context.read<EditorProvider>();
    final themeMode = context.select<SettingsService, int>((s) => s.themeMode);
    final autoSaveOn = context.select<SettingsService, bool>((s) => s.autoSaveInterval > 0);
    final lineNumbersOn = context.select<SettingsService, bool>((s) => s.showLineNumbers);
    final isEncryptedForMenu = context.select<EditorProvider, bool>((e) => e.activeTab?.isEncrypted ?? false);
    final activeMode = context.select<EditorProvider, EditorMode?>((e) => e.activeTab?.mode);
    final isLockedForMenu = context.select<EditorProvider, bool>((e) => e.activeTab?.isLocked ?? false);
    final canLockActive = context.select<EditorProvider, bool>((e) => e.activeTab?.canLock ?? false);
    final hasLockable = context.select<EditorProvider, bool>((e) => e.hasLockableTabs);
    final autoLockMinutes = context.select<SettingsService, int>((s) => s.autoLockMinutes);
    final restoreSessionOn = context.select<SettingsService, bool>((s) => s.restoreSession);
    final settings = context.read<SettingsService>();

    return MenuBar(
      children: [
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyN, control: true),
              onPressed: () => editor.addNewTab(),
              child: const Text('New'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyO, control: true),
              onPressed: () => _openFileDialog(context),
              child: const Text('Open...'),
            ),
            SubmenuButton(
              menuChildren: [
                ...settings.recentFiles.map((path) => MenuItemButton(
                  onPressed: () => _openFilePath(context, path),
                  child: Text(
                    path.length > 60 ? '...${path.substring(path.length - 57)}' : path,
                    style: const TextStyle(fontSize: 12),
                  ),
                )),
                if (settings.recentFiles.isEmpty)
                  const MenuItemButton(onPressed: null, child: Text('No recent files')),
                if (settings.recentFiles.isNotEmpty) ...[
                  const Divider(),
                  MenuItemButton(
                    onPressed: () => settings.clearRecentFiles(),
                    child: const Text('Clear Recent'),
                  ),
                ],
              ],
              child: const Text('Recent Files'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyS, control: true),
              onPressed: () => _saveFile(context),
              child: const Text('Save'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true),
              onPressed: () => _saveFileAs(context),
              child: const Text('Save As...'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyP, control: true),
              onPressed: isLockedForMenu ? null : () => _printActiveTab(context),
              child: const Text('Print...'),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => _showSaveLocationPicker(context),
              child: const Text('Set Save Location...'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyW, control: true),
              onPressed: () => _closeCurrentTab(context),
              child: const Text('Close Tab'),
            ),
          ],
          child: const Text('File'),
        ),
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyZ, control: true),
              onPressed: () {
                final tab = editor.activeTab;
                if (tab == null) return;
                final quillCtrl = _activeQuill.value;
                if (activeMode == EditorMode.richText && quillCtrl != null) {
                  quillCtrl.undo();
                } else {
                  tab.undoController.undo();
                }
              },
              child: const Text('Undo'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true),
              onPressed: () {
                final tab = editor.activeTab;
                if (tab == null) return;
                final quillCtrl = _activeQuill.value;
                if (activeMode == EditorMode.richText && quillCtrl != null) {
                  quillCtrl.redo();
                } else {
                  tab.undoController.redo();
                }
              },
              child: const Text('Redo'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyX, control: true),
              onPressed: () {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  Actions.maybeInvoke(
                    primaryFocus?.context ?? context,
                    const CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
                  );
                });
              },
              child: const Text('Cut'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyC, control: true),
              onPressed: () {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  Actions.maybeInvoke(
                    primaryFocus?.context ?? context,
                    CopySelectionTextIntent.copy,
                  );
                });
              },
              child: const Text('Copy'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyV, control: true),
              onPressed: () {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  Actions.maybeInvoke(
                    primaryFocus?.context ?? context,
                    const PasteTextIntent(SelectionChangedCause.keyboard),
                  );
                });
              },
              child: const Text('Paste'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyA, control: true),
              onPressed: () {
                final quillCtrl = _activeQuill.value;
                if (activeMode == EditorMode.richText && quillCtrl != null) {
                  quillCtrl.updateSelection(
                    TextSelection(
                      baseOffset: 0,
                      extentOffset: quillCtrl.document.length - 1,
                    ),
                    ChangeSource.local,
                  );
                } else {
                  final ctrl = editor.activeTab?.controller;
                  if (ctrl != null) {
                    ctrl.selection = TextSelection(
                      baseOffset: 0,
                      extentOffset: ctrl.text.length,
                    );
                  }
                }
              },
              child: const Text('Select All'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyF, control: true),
              onPressed: () => editor.openFind(),
              child: const Text('Find...'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyH, control: true),
              onPressed: () => editor.openFindReplace(),
              child: const Text('Find & Replace...'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyF, control: true, shift: true),
              onPressed: () => editor.toggleGlobalSearch(),
              child: const Text('Search All Tabs...'),
            ),
          ],
          child: const Text('Edit'),
        ),
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              onPressed: () => _insertImage(context),
              child: const Text('Image...'),
            ),
            MenuItemButton(
              onPressed: () => _insertTable(context),
              child: const Text('Table...'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyK, control: true),
              onPressed: () => _insertLink(context),
              child: const Text('Link...'),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => _openCalculator(context),
              child: const Text('Calculator...'),
            ),
          ],
          child: const Text('Insert'),
        ),
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.equal, control: true),
              onPressed: activeMode != EditorMode.richText ? () => _zoomIn(context) : null,
              child: const Text('Increase Text Size'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.minus, control: true),
              onPressed: activeMode != EditorMode.richText ? () => _zoomOut(context) : null,
              child: const Text('Decrease Text Size'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.digit0, control: true),
              onPressed: activeMode != EditorMode.richText ? () => _resetZoom(context) : null,
              child: const Text('Default Text Size'),
            ),
            const Divider(),
            MenuItemButton(
              onPressed: () => settings.setShowLineNumbers(!lineNumbersOn),
              leadingIcon: lineNumbersOn
                  ? const Icon(Icons.check, size: 16)
                  : const SizedBox(width: 16),
              child: const Text('Line Numbers'),
            ),
            MenuItemButton(
              onPressed: () => settings.setAutoSaveInterval(autoSaveOn ? 0 : 30),
              leadingIcon: autoSaveOn
                  ? const Icon(Icons.check, size: 16)
                  : const SizedBox(width: 16),
              child: const Text('Auto-Save'),
            ),
            MenuItemButton(
              onPressed: () => settings.setRestoreSession(!restoreSessionOn),
              leadingIcon: restoreSessionOn
                  ? const Icon(Icons.check, size: 16)
                  : const SizedBox(width: 16),
              child: const Text('Reopen Tabs on Launch'),
            ),
            const Divider(),
            SubmenuButton(
              menuChildren: [
                MenuItemButton(
                  onPressed: () => settings.setThemeMode(0),
                  leadingIcon: themeMode == 0
                      ? const Icon(Icons.check, size: 16)
                      : const SizedBox(width: 16),
                  child: const Text('System'),
                ),
                MenuItemButton(
                  onPressed: () => settings.setThemeMode(1),
                  leadingIcon: themeMode == 1
                      ? const Icon(Icons.check, size: 16)
                      : const SizedBox(width: 16),
                  child: const Text('Light'),
                ),
                MenuItemButton(
                  onPressed: () => settings.setThemeMode(2),
                  leadingIcon: themeMode == 2
                      ? const Icon(Icons.check, size: 16)
                      : const SizedBox(width: 16),
                  child: const Text('Dark'),
                ),
              ],
              child: const Text('Theme'),
            ),
          ],
          child: const Text('View'),
        ),
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyE, control: true),
              onPressed: isLockedForMenu ? null : () => _toggleEncryption(context),
              child: Text(isEncryptedForMenu && !isLockedForMenu
                  ? 'Decrypt File'
                  : 'Encrypt File'),
            ),
            MenuItemButton(
              onPressed: isEncryptedForMenu && !isLockedForMenu
                  ? () => _changePassword(context)
                  : null,
              child: const Text('Change Password...'),
            ),
            const Divider(),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyL, control: true),
              onPressed: isLockedForMenu
                  ? () => _unlockActiveTab(context)
                  : (canLockActive ? () => _lockActiveTab(context) : null),
              child: Text(isLockedForMenu ? 'Unlock Tab' : 'Lock Tab'),
            ),
            MenuItemButton(
              onPressed: hasLockable ? () => _lockAllTabs(context) : null,
              child: const Text('Lock All Encrypted Tabs'),
            ),
            const Divider(),
            SubmenuButton(
              menuChildren: [
                for (final (minutes, label) in const [
                  (0, 'Off'),
                  (1, 'After 1 minute'),
                  (5, 'After 5 minutes'),
                  (15, 'After 15 minutes'),
                ])
                  MenuItemButton(
                    onPressed: () => settings.setAutoLockMinutes(minutes),
                    leadingIcon: autoLockMinutes == minutes
                        ? const Icon(Icons.check, size: 16)
                        : const SizedBox(width: 16),
                    child: Text(label),
                  ),
              ],
              child: const Text('Auto-Lock Encrypted Tabs'),
            ),
          ],
          child: const Text('Security'),
        ),
        SubmenuButton(
          menuChildren: [
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.keyP,
                  control: true, shift: true),
              onPressed: () => _openCommandPalette(context),
              child: const Text('Command Palette'),
            ),
            MenuItemButton(
              shortcut: const SingleActivator(LogicalKeyboardKey.f1),
              onPressed: () => showShortcutsDialog(context),
              child: const Text('Keyboard Shortcuts'),
            ),
            MenuItemButton(
              onPressed: () => showScribAbout(context),
              child: const Text('About Scrib'),
            ),
          ],
          child: const Text('Help'),
        ),
      ],
    );
  }

  // ── File operations ──────────────────────────────────────────────────────

  Future<void> _openFileDialog(BuildContext context) async {
    final files = await openFiles(acceptedTypeGroups: const [
      XTypeGroup(label: 'Notes', extensions: kOpenableExtensions),
    ]);
    if (files.isEmpty || !context.mounted) return;
    for (final file in files) {
      await _openFilePath(context, file.path);
    }
  }

  Future<void> _openFilePath(BuildContext context, String path) async {
    final editor = context.read<EditorProvider>();
    final ext = path.split('.').last.toLowerCase();

    // If this exact file is already open and unlocked, jump straight to its tab
    // instead of prompting for a password again or opening a duplicate tab.
    // Locked placeholders fall through so reopening or double-clicking them
    // prompts to unlock in place.
    final targetKey = canonicalPath(path);
    for (int i = 0; i < editor.tabs.length; i++) {
      final tab = editor.tabs[i];
      final openPath = tab.filePath;
      if (openPath != null && canonicalPath(openPath) == targetKey) {
        editor.setActiveTab(i);
        if (!tab.isLocked) return;
        break;
      }
    }

    if (ext == 'scrb') {
      final password = await showPasswordPrompt(
        context,
        title: 'Enter Password',
        message: 'This file is encrypted.',
      );
      if (password == null || password.isEmpty) return;
      if (!context.mounted) return;
      _setProcessing('Decrypting...');
      try {
        final success = await editor.openScrbFile(path, password);
        if (!success && context.mounted) {
          _showSnack(context, 'Wrong password or corrupt file');
        }
      } on ScribFileReadException {
        if (context.mounted) _showSnack(context, 'Could not read file');
      } catch (_) {
        if (context.mounted) _showSnack(context, 'Could not open encrypted file');
      } finally {
        _setProcessing(null);
      }
      return;
    }

    if (ext == 'rtf') {
      try {
        final fileService = context.read<FileService>();
        final rtfContent = await fileService.readRtfFile(path);
        final deltaJson = RtfService.rtfToDelta(rtfContent);
        await editor.openRtfFile(path, deltaJson);
      } on ScribFileReadException {
        if (context.mounted) _showSnack(context, 'Could not read RTF file');
      } catch (_) {
        if (context.mounted) _showSnack(context, 'Could not open RTF file');
      }
      return;
    }

    try {
      await editor.openFile(path);
    } on ScribNeedsPasswordException catch (e) {
      if (!context.mounted) return;
      final password = await showPasswordPrompt(
        context,
        title: 'Enter Password',
        message: '${e.fileName} is encrypted.',
      );
      if (password == null || password.isEmpty || !context.mounted) return;
      final success = await editor.openScrbFile(e.path, password);
      if (!success && context.mounted) {
        _showSnack(context, 'Wrong password or corrupt file');
      }
    } on ScribFileReadException {
      if (context.mounted) _showSnack(context, 'Could not read file');
    } catch (_) {
      if (context.mounted) _showSnack(context, 'Could not open file');
    }
  }

  Future<void> _saveFile(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null) return;
    if (tab.isLocked) return; // nothing in memory to save

    if (tab.filePath == null) {
      await _saveFileAs(context);
      return;
    }

    String? password;
    // Pre-flight: if we need a password and the tab doesn't have one, prompt.
    if (tab.isEncrypted && tab.password == null) {
      password = await showSetPasswordDialog(context);
      if (password == null) return;
      if (!context.mounted) return;
    }

    final isEncryptedSave = tab.isEncrypted;
    _setProcessing(isEncryptedSave ? 'Encrypting...' : null);

    try {
      final result = await _fileOps.saveActive(
        editor,
        passwordForNewEncryption: password,
        confirmLossyRtf: () => _confirmLossyRtfSave(context),
        confirmOverwrite: (p) => _confirmOverwrite(context, p),
        confirmExternalChange: (p) => _confirmExternalChange(context, p),
      );
      if (!result.ok) {
        if (!context.mounted) return;
        if (result.error == saveExternalChangeDeclined) {
          _showSnack(context, 'Not saved: this file changed on disk.');
        } else if (result.error == saveOverwriteDeclined) {
          // The user declined the replacement, so nothing was written and the
          // tab is still dirty. Say so — silence after Ctrl+S reads as success.
          _showSnack(context, 'Not saved — the existing file was kept.');
        } else if (result.error != 'Cancelled') {
          _showSnack(context, 'Could not save file');
        }
        return;
      }
      if (result.extensionChanged && context.mounted && result.newPath != null) {
        final newName = result.newPath!.split(Platform.pathSeparator).last;
        _showSnack(context, 'Saved as $newName');
      }
      if (result.warning != null && context.mounted) {
        _showSnack(context, result.warning!);
      }
    } finally {
      _setProcessing(null);
    }
  }

  Future<void> _saveFileAs(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null) return;
    if (tab.isLocked) {
      _showSnack(context, 'Unlock this tab first (Ctrl+L).');
      return;
    }

    bool processing = false;
    try {
      final result = await _fileOps.saveAs(
        editor,
        resolvePassword: () async {
          if (!context.mounted) return null;
          return showSetPasswordDialog(context);
        },
        confirmLossyRtf: () => _confirmLossyRtfSave(context),
        confirmOverwrite: (p) => _confirmOverwrite(context, p),
        // Surface the encryption progress overlay only for actual .scrb
        // writes, and BEFORE the slow key derivation starts (setting it after
        // the awaited save completes showed nothing at all).
        onWillWrite: (encrypted) {
          if (encrypted) {
            processing = true;
            _setProcessing('Encrypting...');
          }
        },
      );
      if (!result.ok) {
        if (!context.mounted) return;
        if (result.error == savePathAlreadyOpen) {
          _showSnack(context,
              'That file is already open in another tab. Close it first.');
        } else if (result.error == saveOverwriteDeclined) {
          _showSnack(context, 'Not saved: the existing file was kept.');
        } else if (result.error == saveTabSwitched) {
          _showSnack(context,
              'Not saved: the tab changed while the Save dialog was open.');
        } else if (result.error != null && result.error != 'Cancelled') {
          _showSnack(context, 'Could not save file');
        }
        return;
      }
      // The name was given the extension the tab's format needs (rich text
      // goes to .rtf, plain to .txt, encrypted to .scrb). Say where it went.
      if (result.extensionChanged && result.newPath != null && context.mounted) {
        final newName = result.newPath!.split(Platform.pathSeparator).last;
        _showSnack(context, 'Saved as $newName');
      }
    } finally {
      if (processing) _setProcessing(null);
    }
  }

  /// Confirmation shown when the file changed on disk since Scrib last read or
  /// wrote it. Saving would replace whatever the other application wrote, and
  /// AtomicWrite leaves no backup, so this is the user's only chance to stop.
  Future<bool> _confirmExternalChange(BuildContext context, String path) {
    if (!context.mounted) return Future.value(false);
    final name = path.split(Platform.pathSeparator).last;
    return showScribConfirm(
      context,
      title: 'File Changed on Disk',
      message: '"$name" was modified by another program since you opened it. '
          'Saving now replaces those changes with your version, and they '
          'cannot be recovered.',
      confirmLabel: 'Overwrite',
    );
  }

  /// Confirmation shown before a save writes over a DIFFERENT file that the
  /// user did not pick — the extension swaps behind Ctrl+E and the mode toggle
  /// choose their own destination, and the write replaces it outright.
  Future<bool> _confirmOverwrite(BuildContext context, String path) {
    if (!context.mounted) return Future.value(false);
    final name = path.split(Platform.pathSeparator).last;
    return showScribConfirm(
      context,
      title: 'Replace File?',
      message: 'A file named "$name" already exists in this folder. '
          'Saving will replace it. Replace it?',
      confirmLabel: 'Replace',
    );
  }

  /// Confirmation shown before any Delta-to-RTF write that would drop a
  /// table or an image RTF cannot hold (RtfService.dropsEmbeds).
  Future<bool> _confirmLossyRtfSave(BuildContext context) {
    if (!context.mounted) return Future.value(false);
    return showScribConfirm(
      context,
      title: 'Remove Content RTF Cannot Store?',
      message: 'This note has tables, SVG images or other images an RTF file '
          'cannot store. Saving as RTF will remove them from the file. To keep '
          'them, cancel and use Save As with the .scrb format.',
      confirmLabel: 'Save Anyway',
    );
  }

  // ── Print ────────────────────────────────────────────────────────────────

  /// Ctrl+P / File > Print. The note goes from memory to RTF to the printer
  /// the user picks in the standard Windows print dialog; nothing is written
  /// to disk on the way (see PrintService).
  Future<void> _printActiveTab(BuildContext context) async {
    if (_printing) return;
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null) return;

    switch (printGateFor(tab)) {
      case PrintGate.locked:
        _showSnack(context, 'Unlock this tab to print it (Ctrl+L).');
        return;
      case PrintGate.empty:
        _showSnack(context, 'Nothing to print: this note is empty.');
        return;
      case PrintGate.confirmEncrypted:
        if (!await _confirmPrintEncrypted(context)) return;
        if (!context.mounted) return;
      case PrintGate.ready:
        break;
    }

    // The auto-lock can fire while a dialog is open, and a lock wipes the
    // note from memory. Check before converting and again before printing,
    // so a locked tab never prints, not even as a blank page.
    bool stillPrintable() =>
        context.mounted && editor.tabs.contains(tab) && !tab.isLocked;
    if (!stillPrintable()) return;

    _printing = true;
    try {
      // Snapshot now: the job prints exactly this content, whatever is typed
      // while the print dialog is open.
      final job = await PrintService.prepare(
        richText: tab.mode == EditorMode.richText,
        plainText: tab.controller.text,
        deltaJson: tab.deltaJson,
        fontFamily: tab.tabFontFamily,
        fontSize: tab.tabFontSize,
        title: tab.fileName,
      );
      if (!stillPrintable() || !context.mounted) return;
      if (job.dropped) {
        if (!await _confirmPrintDropped(context)) return;
        if (!stillPrintable() || !context.mounted) return;
      }

      final outcome = await PrintService.printJob(job);
      if (!context.mounted) return;
      switch (outcome.status) {
        case PrintStatus.printed:
          final pages = outcome.pagesPrinted == 1
              ? '1 page'
              : '${outcome.pagesPrinted} pages';
          final to = outcome.printer == null ? 'the printer' : outcome.printer!;
          _showSnack(context, 'Sent $pages to $to.');
        case PrintStatus.cancelled:
          break;
        case PrintStatus.noPagesInRange:
          final count = outcome.pageCount == 1
              ? '1 page'
              : '${outcome.pageCount} pages';
          _showSnack(context, 'Nothing printed: this note has only $count.');
        case PrintStatus.empty:
          _showSnack(context, 'Nothing to print: this note is empty.');
        case PrintStatus.failed:
          debugPrint('Print failed: ${outcome.detail}');
          _showSnack(context, 'Could not print.');
      }
    } catch (e) {
      debugPrint('Print failed: $e');
      if (context.mounted) _showSnack(context, 'Could not print.');
    } finally {
      _printing = false;
    }
  }

  /// Shown before an encrypted note goes to the printer: the encryption
  /// protects the file, not the paper or the print queue.
  Future<bool> _confirmPrintEncrypted(BuildContext context) {
    if (!context.mounted) return Future.value(false);
    return showScribConfirm(
      context,
      title: 'Print an Encrypted Note?',
      message: 'Printing sends this note to the printer unencrypted. Windows '
          'keeps a copy on disk in its print queue until the printer is done '
          'with it, and cloud printers such as Universal Print upload it.',
      confirmLabel: 'Print',
    );
  }

  /// Shown when the note has content RTF cannot hold, which therefore
  /// cannot print either (RtfExport.dropped).
  Future<bool> _confirmPrintDropped(BuildContext context) {
    if (!context.mounted) return Future.value(false);
    return showScribConfirm(
      context,
      title: 'Some Content Will Not Print',
      message: 'This note has tables, SVG images or other content Scrib '
          'cannot print yet. The rest of the note will print without them.',
      confirmLabel: 'Print Anyway',
    );
  }

  Future<void> _renameTab(BuildContext context, int index, String newName) async {
    final editor = context.read<EditorProvider>();
    final settings = context.read<SettingsService>();
    if (index < 0 || index >= editor.tabs.length) return;
    final tab = editor.tabs[index];

    if (tab.filePath != null) {
      final oldPath = tab.filePath!;
      final sep = oldPath.lastIndexOf(Platform.pathSeparator);
      final dir = sep > 0 ? oldPath.substring(0, sep) : '.';
      final ext = oldPath.split('.').last;
      final newPath = '$dir${Platform.pathSeparator}$newName.$ext';

      // Check for overwrite — never silently clobber another file.
      if (await File(newPath).exists() && newPath != oldPath) {
        if (!context.mounted) return;
        final overwrite = await showScribConfirm(
          context,
          title: 'Replace File?',
          message: 'A file named "$newName.$ext" already exists in this folder. Replace it?',
          confirmLabel: 'Replace',
        );
        if (!overwrite) return;
      }

      try {
        await File(oldPath).rename(newPath);
        // Re-lookup by identity in case any other op shifted tabs during the await.
        final currentIndex = editor.tabs.indexOf(tab);
        if (currentIndex != -1) editor.updateTabFile(currentIndex, newPath);
      } catch (_) {
        if (context.mounted) _showSnack(context, 'Could not rename file');
      }
    } else {
      final defaultDir = settings.defaultSaveLocation;
      if (defaultDir.isNotEmpty) {
        final dir = Directory(defaultDir);
        if (!await dir.exists()) await dir.create(recursive: true);

        // Rich text needs a .rtf: saveActiveTabAs refuses a rich note over a
        // .txt, so naming an untitled rich tab used to write nothing at all.
        final isRich =
            tab.mode == EditorMode.richText && tab.deltaJson.isNotEmpty;
        final ext = tab.isEncrypted ? 'scrb' : (isRich ? 'rtf' : 'txt');
        final path = '$defaultDir${Platform.pathSeparator}$newName.$ext';

        // Two tabs bound to one file overwrite each other's edits. The
        // Replace prompt below would not mention that the file is open here.
        if (editor.isPathOpenInOtherTab(path, tab)) {
          editor.renameTab(index, newName);
          if (context.mounted) {
            _showSnack(context,
                'Not saved: "$newName.$ext" is open in another tab.');
          }
          return;
        }

        // Naming an untitled tab picks a destination the user never browsed
        // to, and the write replaces whatever is there with no backup. The
        // file-backed branch above already asks; this one has to as well.
        if (await File(path).exists()) {
          if (!context.mounted) return;
          if (!await _confirmOverwrite(context, path)) {
            // Keep the new label, but leave the tab untitled so nothing is
            // written over the existing file.
            editor.renameTab(index, newName);
            return;
          }
        }

        if (tab.isEncrypted && tab.password == null) {
          if (!context.mounted) return;
          final password = await showSetPasswordDialog(context);
          if (password == null) {
            editor.renameTab(index, newName);
            return;
          }
          tab.password = password;
        }

        final currentIndex = editor.tabs.indexOf(tab);
        if (currentIndex == -1) return;
        editor.setActiveTab(currentIndex);
        try {
          final saved = await editor.saveActiveTabAs(path,
              encrypted: tab.isEncrypted, password: tab.password);
          if (!saved) {
            // Refused (for example a rich note with images or tables, which
            // RTF cannot hold). Keep the label and leave the tab untitled.
            final i = editor.tabs.indexOf(tab);
            if (i != -1) editor.renameTab(i, newName);
            if (context.mounted) {
              _showSnack(context,
                  'Not saved. Use Save As (Ctrl+Shift+S) to pick a format.');
            }
          }
        } catch (_) {
          if (context.mounted) _showSnack(context, 'Could not save file');
        }
      } else {
        editor.renameTab(index, newName);
      }
    }
  }

  Future<void> _showSaveLocationPicker(BuildContext context) async {
    final settings = context.read<SettingsService>();
    final path = await getDirectoryPath(
      initialDirectory: settings.defaultSaveLocation.isNotEmpty
          ? settings.defaultSaveLocation
          : null,
    );
    if (path == null || !context.mounted) return;
    await settings.setDefaultSaveLocation(path);
    if (!context.mounted) return;
    _showSnack(context, 'Default save location: $path');
  }

  Future<void> _closeCurrentTab(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    if (editor.activeTab == null) return;
    await _closeTabByIndex(context, editor.activeTabIndex);
  }

  Future<void> _closeTabByIndex(BuildContext context, int index) async {
    final editor = context.read<EditorProvider>();
    if (index < 0 || index >= editor.tabs.length) return;
    final tab = editor.tabs[index];

    if (!tab.isDirty) {
      if (editor.closeTab(index) && tab.filePath != null) {
        _closedTabs.push(tab.filePath!);
      }
      return;
    }

    // A dirty tab — including an untitled one the user has typed into — must
    // not be dropped silently. Offer Save / Discard / Cancel; the Save branch
    // below routes untitled tabs through Save As.
    final choice = await showUnsavedChangesDialog(context, fileName: tab.fileName);
    if (!mounted || choice == UnsavedChangesChoice.cancel) return;

    if (choice == UnsavedChangesChoice.save) {
      final currentIndex = editor.tabs.indexOf(tab);
      if (currentIndex == -1) return;
      editor.setActiveTab(currentIndex);
      if (!context.mounted) return;
      // Route through the same flow as Ctrl+S so close-save gets password
      // prompts, encryption/format extension swaps, and refusal handling.
      // Calling editor.saveActiveTab() directly bypassed all of that and
      // could write plaintext over a decrypt-toggled .scrb.
      if (tab.filePath != null) {
        await _saveFile(context);
      } else {
        await _saveFileAs(context);
      }
      // A refused or cancelled save leaves the tab dirty: keep it open, the
      // changes are not on disk.
      if (tab.isDirty) return;
    }

    // Re-lookup — save/dialog may have shifted tab indices.
    final currentIndex = editor.tabs.indexOf(tab);
    if (currentIndex != -1 &&
        editor.closeTab(currentIndex) &&
        tab.filePath != null) {
      _closedTabs.push(tab.filePath!);
    }
  }

  /// Close a set of tabs: clean ones are removed in one pass, dirty ones are
  /// routed through the unsaved-changes prompt one at a time.
  Future<void> _closeTabSet(BuildContext context, List<EditorTab> targets) async {
    final editor = context.read<EditorProvider>();
    // Clean file-backed targets are removed by closeTabs below — record them
    // for Ctrl+Shift+T. Dirty ones route through _closeTabByIndex, which
    // records each on its actual close.
    final cleanPaths = [
      for (final t in targets)
        if (!t.isDirty && t.filePath != null) t.filePath!,
    ];
    final dirty = editor.closeTabs(targets);
    for (final path in cleanPaths) {
      _closedTabs.push(path);
    }
    for (final tab in dirty) {
      if (!mounted) return;
      final idx = editor.tabs.indexOf(tab);
      if (idx == -1) continue;
      await _closeTabByIndex(context, idx);
    }
  }

  Future<void> _insertImage(BuildContext context) async {
    final controller = _activeQuill.value;
    if (controller == null) {
      _showSnack(context, 'Switch to Rich Text (Ctrl+M) to insert images.');
      return;
    }
    final error = await pickAndInsertImage(controller);
    if (error != null && context.mounted) _showSnack(context, error);
  }

  Future<void> _insertTable(BuildContext context) async {
    final controller = _activeQuill.value;
    if (controller == null) {
      _showSnack(context, 'Switch to Rich Text (Ctrl+M) to insert tables.');
      return;
    }
    await pickAndInsertTable(context, controller);
  }

  /// Opens the calculator. The result is inserted at the cursor, working in both
  /// rich-text (Quill) and plain-text tabs.
  void _openCalculator(BuildContext context) {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    showCalculatorDialog(
      context,
      onInsert: (result) {
        if (tab == null || tab.isLocked) return;
        if (tab.mode == EditorMode.richText) {
          final controller = _activeQuill.value;
          if (controller == null) return;
          final sel = controller.selection;
          final index = sel.isValid ? sel.start : 0;
          final length = sel.isValid ? sel.end - sel.start : 0;
          controller.replaceText(
            index,
            length,
            result,
            TextSelection.collapsed(offset: index + result.length),
          );
        } else {
          final c = tab.controller;
          final sel = c.selection;
          final start =
              sel.isValid ? sel.start.clamp(0, c.text.length) : c.text.length;
          final end = sel.isValid ? sel.end.clamp(0, c.text.length) : start;
          final next = c.text.replaceRange(start, end, result);
          c.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: start + result.length),
          );
          editor.onContentChanged();
        }
      },
    );
  }

  Future<void> _closeOtherTabs(BuildContext context, int index) async {
    final editor = context.read<EditorProvider>();
    if (index < 0 || index >= editor.tabs.length) return;
    final keep = editor.tabs[index];
    await _closeTabSet(context, editor.tabs.where((t) => t != keep).toList());
  }

  Future<void> _closeTabsToRight(BuildContext context, int index) async {
    final editor = context.read<EditorProvider>();
    if (index < 0 || index >= editor.tabs.length) return;
    await _closeTabSet(context, editor.tabs.sublist(index + 1).toList());
  }

  Future<void> _closeAllTabs(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    await _closeTabSet(context, editor.tabs.toList());
  }

  Future<void> _toggleEncryption(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null) return;
    if (tab.isLocked) {
      _showSnack(context, 'Unlock this tab first (Ctrl+L).');
      return;
    }

    if (!tab.isEncrypted) {
      editor.toggleEncryption();
      final password = await showSetPasswordDialog(context);
      if (password == null || !context.mounted) {
        editor.toggleEncryption(); // revert
        return;
      }
      tab.password = password;
      await _saveFile(context);
    } else {
      editor.toggleEncryption();
    }
  }

  void _nextTab(BuildContext context) {
    final editor = context.read<EditorProvider>();
    if (editor.tabs.length > 1) {
      editor.setActiveTab((editor.activeTabIndex + 1) % editor.tabs.length);
    }
  }

  void _prevTab(BuildContext context) {
    final editor = context.read<EditorProvider>();
    if (editor.tabs.length > 1) {
      editor.setActiveTab((editor.activeTabIndex - 1 + editor.tabs.length) % editor.tabs.length);
    }
  }

  /// Ctrl+1..8 — jump to that tab; Ctrl+9 — jump to the last tab.
  void _goToTab(BuildContext context, int digit) {
    final editor = context.read<EditorProvider>();
    final index = tabIndexForDigit(digit, editor.tabs.length);
    if (index != null) editor.setActiveTab(index);
  }

  /// Ctrl+Shift+T — reopen the most recently closed file-backed tab.
  Future<void> _reopenClosedTab(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final path = _closedTabs.popNextToReopen(
        [for (final t in editor.tabs) if (t.filePath != null) t.filePath!]);
    if (path == null) {
      _showSnack(context, 'No closed tab to reopen.');
      return;
    }
    if (!await File(path).exists()) {
      if (context.mounted) {
        _showSnack(context, 'Could not reopen: the file no longer exists.');
      }
      return;
    }
    if (!context.mounted) return;
    await _openFilePath(context, path);
  }

  /// Ctrl+G — jump the caret to a line in the active plain-text tab.
  Future<void> _goToLine(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null || tab.isLocked) return;
    if (tab.mode == EditorMode.richText) {
      _showSnack(context, 'Go to Line works in plain text tabs. Switch with Ctrl+M.');
      return;
    }
    final line = await _showGoToLineDialog(context, maxLine: editor.lineCount);
    if (line == null) return;
    _editorKey.currentState?.goToLine(line);
  }

  void _zoomIn(BuildContext context) {
    final editor = context.read<EditorProvider>();
    if (editor.activeTab?.mode == EditorMode.richText) return;
    editor.setTabFontSize((editor.activeTab?.tabFontSize ?? 14.0) + 1);
  }

  void _zoomOut(BuildContext context) {
    final editor = context.read<EditorProvider>();
    if (editor.activeTab?.mode == EditorMode.richText) return;
    editor.setTabFontSize((editor.activeTab?.tabFontSize ?? 14.0) - 1);
  }

  void _resetZoom(BuildContext context) {
    final editor = context.read<EditorProvider>();
    if (editor.activeTab?.mode == EditorMode.richText) return;
    editor.setTabFontSize(14.0);
  }

  Future<void> _confirmToggleEditorMode(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null || tab.isLocked) return;

    if (tab.mode == EditorMode.richText) {
      final confirmed = await showScribConfirm(
        context,
        title: 'Switch to Plain Text?',
        message:
            'Switching to Plain Text will remove all formatting '
            '(bold, italic, colors, fonts, etc.). You can revert within this session.',
        confirmLabel: 'Switch to Plain Text',
      );
      if (!confirmed) return;
    }

    editor.toggleEditorMode();

    // Offer a one-step revert via a SnackBar action.
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tab.mode == EditorMode.richText
            ? 'Switched to Rich Text'
            : 'Switched to Plain Text'),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Revert',
          onPressed: () => editor.revertModeToggle(),
        ),
      ),
    );
  }

  // ── Tab locking ──────────────────────────────────────────────────────────

  /// Ctrl+L: lock the active tab if it is unlockable-encrypted, or start the
  /// unlock flow if it is already locked.
  void _toggleLockActiveTab(BuildContext context) {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null) return;
    if (tab.isLocked) {
      _unlockActiveTab(context);
    } else {
      _lockActiveTab(context);
    }
  }

  Future<void> _lockActiveTab(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null || tab.isLocked) return;
    if (!tab.isEncrypted || tab.filePath == null) {
      _showSnack(context,
          'Only encrypted notes saved to disk can be locked. Encrypt first (Ctrl+E).');
      return;
    }
    final locked = await editor.lockTab(tab);
    if (!locked && context.mounted) {
      _showSnack(context, 'Could not lock: save this note first.');
    }
  }

  Future<void> _lockAllTabs(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final locked = await editor.lockAllEncrypted();
    if (!context.mounted) return;
    _showSnack(
        context,
        locked == 0
            ? 'No encrypted tabs to lock.'
            : 'Locked $locked ${locked == 1 ? 'tab' : 'tabs'}.');
  }

  Future<void> _unlockActiveTab(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null || !tab.isLocked || tab.filePath == null) return;

    final password = await showPasswordPrompt(
      context,
      title: 'Unlock ${tab.fileName}',
      message: 'Enter the password to unlock this note.',
    );
    if (password == null || password.isEmpty || !context.mounted) return;

    _setProcessing('Decrypting...');
    try {
      final success = await editor.openScrbFile(tab.filePath!, password);
      if (!success && context.mounted) {
        _showSnack(context, 'Wrong password or corrupt file');
      }
    } on ScribFileReadException {
      if (context.mounted) _showSnack(context, 'Could not read file');
    } catch (_) {
      if (context.mounted) _showSnack(context, 'Could not unlock this note');
    } finally {
      _setProcessing(null);
    }
  }

  Future<void> _changePassword(BuildContext context) async {
    final editor = context.read<EditorProvider>();
    final tab = editor.activeTab;
    if (tab == null || !tab.isEncrypted || tab.isLocked) return;

    final newPassword = await showSetPasswordDialog(context);
    if (newPassword == null || !context.mounted) return;

    _setProcessing('Encrypting...');
    try {
      final changed = await editor.changeActivePassword(newPassword);
      if (!context.mounted) return;
      if (!changed) {
        _showSnack(context, 'Could not change the password.');
      } else if (tab.filePath != null) {
        _showSnack(context, 'Password changed and file re-encrypted.');
      } else {
        _showSnack(context, 'Password set. It applies when you save.');
      }
    } catch (_) {
      if (context.mounted) _showSnack(context, 'Could not change the password.');
    } finally {
      _setProcessing(null);
    }
  }

  // ── Command palette ──────────────────────────────────────────────────────

  void _openCommandPalette(BuildContext context) {
    showCommandPalette(context, _paletteCommands(context));
  }

  /// Build the palette's command list from current state, so titles like
  /// Encrypt/Decrypt and Lock/Unlock reflect the active tab.
  List<ScribCommand> _paletteCommands(BuildContext context) {
    final editor = context.read<EditorProvider>();
    final settings = context.read<SettingsService>();
    final tab = editor.activeTab;
    final isLocked = tab?.isLocked ?? false;
    final isEncrypted = tab?.isEncrypted ?? false;
    final isRich = tab?.mode == EditorMode.richText;

    return [
      ScribCommand(
        category: 'File', title: 'New Tab', icon: Icons.note_add_outlined,
        shortcut: 'Ctrl+N', action: () => editor.addNewTab(),
      ),
      ScribCommand(
        category: 'File', title: 'Open File...', icon: Icons.folder_open,
        shortcut: 'Ctrl+O', action: () => _openFileDialog(context),
      ),
      ScribCommand(
        category: 'File', title: 'Save', icon: Icons.save_outlined,
        shortcut: 'Ctrl+S', action: () => _saveFile(context),
      ),
      ScribCommand(
        category: 'File', title: 'Save As...', icon: Icons.save_as_outlined,
        shortcut: 'Ctrl+Shift+S', action: () => _saveFileAs(context),
      ),
      if (tab != null && !isLocked)
        ScribCommand(
          category: 'File', title: 'Print...', icon: Icons.print_outlined,
          shortcut: 'Ctrl+P', action: () => _printActiveTab(context),
        ),
      ScribCommand(
        category: 'File', title: 'Close Tab', icon: Icons.close,
        shortcut: 'Ctrl+W', action: () => _closeCurrentTab(context),
      ),
      ScribCommand(
        category: 'File', title: 'Reopen Closed Tab', icon: Icons.restore_page_outlined,
        shortcut: 'Ctrl+Shift+T', action: () => _reopenClosedTab(context),
      ),
      ScribCommand(
        category: 'File', title: 'Set Save Location...', icon: Icons.folder_outlined,
        action: () => _showSaveLocationPicker(context),
      ),
      ScribCommand(
        category: 'File',
        title: settings.restoreSession
            ? 'Reopen Tabs on Launch: Turn Off'
            : 'Reopen Tabs on Launch: Turn On',
        icon: Icons.history,
        action: () => settings.setRestoreSession(!settings.restoreSession),
      ),
      ScribCommand(
        category: 'Edit', title: 'Find...', icon: Icons.search,
        shortcut: 'Ctrl+F', action: () => editor.openFind(),
      ),
      ScribCommand(
        category: 'Edit', title: 'Find & Replace...', icon: Icons.find_replace,
        shortcut: 'Ctrl+H', action: () => editor.openFindReplace(),
      ),
      ScribCommand(
        category: 'Edit', title: 'Search All Tabs...', icon: Icons.manage_search,
        shortcut: 'Ctrl+Shift+F', action: () => editor.toggleGlobalSearch(),
      ),
      // Go to Line targets the plain-text editor only, like the menu's
      // text-size items.
      if (tab != null && !isLocked && !isRich)
        ScribCommand(
          category: 'Edit', title: 'Go to Line...', icon: Icons.arrow_right_alt,
          shortcut: 'Ctrl+G', action: () => _goToLine(context),
        ),
      if (!isLocked)
        ScribCommand(
          category: 'Edit',
          title: isRich ? 'Switch to Plain Text' : 'Switch to Rich Text',
          icon: Icons.text_format,
          shortcut: 'Ctrl+M',
          action: () => _confirmToggleEditorMode(context),
        ),
      if (!isLocked) ...[
        ScribCommand(
          category: 'Insert', title: 'Image...', icon: Icons.image_outlined,
          action: () => _insertImage(context),
        ),
        ScribCommand(
          category: 'Insert', title: 'Table...', icon: Icons.table_chart_outlined,
          action: () => _insertTable(context),
        ),
        ScribCommand(
          category: 'Insert', title: 'Link...', icon: Icons.link,
          shortcut: 'Ctrl+K', action: () => _insertLink(context),
        ),
        ScribCommand(
          category: 'Insert', title: 'Calculator...', icon: Icons.calculate_outlined,
          action: () => _openCalculator(context),
        ),
      ],
      if (!isLocked && isRich) ...[
        ScribCommand(
          category: 'Format', title: 'Bullet List', icon: Icons.format_list_bulleted,
          shortcut: 'Ctrl+Shift+8',
          action: () => _toggleListShortcut(Attribute.ul),
        ),
        ScribCommand(
          category: 'Format', title: 'Numbered List', icon: Icons.format_list_numbered,
          shortcut: 'Ctrl+Shift+7',
          action: () => _toggleListShortcut(Attribute.ol),
        ),
        ScribCommand(
          category: 'Format', title: 'Checklist', icon: Icons.checklist,
          shortcut: 'Ctrl+Shift+9',
          action: () => _toggleListShortcut(Attribute.unchecked),
        ),
      ],
      // Text-size actions only apply to plain-text tabs (rich text sizes via
      // inline attributes); hide them in rich tabs like the View menu disables
      // them, instead of offering commands that silently no-op.
      if (!isRich) ...[
        ScribCommand(
          category: 'View', title: 'Increase Text Size', icon: Icons.text_increase,
          shortcut: 'Ctrl+=', action: () => _zoomIn(context),
        ),
        ScribCommand(
          category: 'View', title: 'Decrease Text Size', icon: Icons.text_decrease,
          shortcut: 'Ctrl+-', action: () => _zoomOut(context),
        ),
        ScribCommand(
          category: 'View', title: 'Default Text Size', icon: Icons.text_fields,
          shortcut: 'Ctrl+0', action: () => _resetZoom(context),
        ),
      ],
      ScribCommand(
        category: 'View',
        title: settings.showLineNumbers ? 'Hide Line Numbers' : 'Show Line Numbers',
        icon: Icons.format_list_numbered,
        action: () => settings.setShowLineNumbers(!settings.showLineNumbers),
      ),
      ScribCommand(
        category: 'View',
        title: settings.autoSaveInterval > 0 ? 'Turn Auto-Save Off' : 'Turn Auto-Save On',
        icon: Icons.save_alt,
        action: () => settings.setAutoSaveInterval(
            settings.autoSaveInterval > 0 ? 0 : 30),
      ),
      ScribCommand(
        category: 'View', title: 'Theme: System', icon: Icons.brightness_auto,
        action: () => settings.setThemeMode(0),
      ),
      ScribCommand(
        category: 'View', title: 'Theme: Light', icon: Icons.light_mode_outlined,
        action: () => settings.setThemeMode(1),
      ),
      ScribCommand(
        category: 'View', title: 'Theme: Dark', icon: Icons.dark_mode_outlined,
        action: () => settings.setThemeMode(2),
      ),
      ScribCommand(
        category: 'View', title: 'Next Tab', icon: Icons.tab,
        shortcut: 'Ctrl+Tab', action: () => _nextTab(context),
      ),
      ScribCommand(
        category: 'View', title: 'Previous Tab', icon: Icons.tab_unselected,
        shortcut: 'Ctrl+Shift+Tab', action: () => _prevTab(context),
      ),
      if (!isLocked)
        ScribCommand(
          category: 'Security',
          title: isEncrypted ? 'Decrypt File' : 'Encrypt File',
          icon: isEncrypted ? Icons.lock_open : Icons.lock_outline,
          shortcut: 'Ctrl+E',
          action: () => _toggleEncryption(context),
        ),
      if (isLocked)
        ScribCommand(
          category: 'Security', title: 'Unlock Tab', icon: Icons.key,
          shortcut: 'Ctrl+L', action: () => _unlockActiveTab(context),
        )
      else if (tab?.canLock ?? false)
        ScribCommand(
          category: 'Security', title: 'Lock Tab', icon: Icons.lock,
          shortcut: 'Ctrl+L', action: () => _lockActiveTab(context),
        ),
      if (editor.hasLockableTabs)
        ScribCommand(
          category: 'Security', title: 'Lock All Encrypted Tabs', icon: Icons.lock,
          action: () => _lockAllTabs(context),
        ),
      if (isEncrypted && !isLocked)
        ScribCommand(
          category: 'Security', title: 'Change Password...', icon: Icons.password,
          action: () => _changePassword(context),
        ),
      for (final (minutes, label) in const [
        (0, 'Auto-Lock: Off'),
        (1, 'Auto-Lock: After 1 Minute'),
        (5, 'Auto-Lock: After 5 Minutes'),
        (15, 'Auto-Lock: After 15 Minutes'),
      ])
        ScribCommand(
          category: 'Security',
          title: label + (settings.autoLockMinutes == minutes ? '  (current)' : ''),
          icon: Icons.lock_clock,
          action: () => settings.setAutoLockMinutes(minutes),
        ),
      ScribCommand(
        category: 'Help', title: 'Keyboard Shortcuts', icon: Icons.keyboard_outlined,
        shortcut: 'F1', action: () => showShortcutsDialog(context),
      ),
      ScribCommand(
        category: 'Help', title: 'About Scrib', icon: Icons.info_outline,
        action: () => showScribAbout(context),
      ),
    ];
  }

  void _showSnack(BuildContext context, String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// Ctrl+G dialog. Returns the 1-based line number (clamped to [maxLine]) or
/// null on cancel.
Future<int?> _showGoToLineDialog(BuildContext context, {required int maxLine}) {
  return showDialog<int>(
    context: context,
    builder: (ctx) => _GoToLineDialog(maxLine: maxLine),
  );
}

/// Owns its controller so the framework disposes it when the route is removed
/// (after the exit animation) — same lifecycle pattern as the password dialogs.
class _GoToLineDialog extends StatefulWidget {
  final int maxLine;
  const _GoToLineDialog({required this.maxLine});

  @override
  State<_GoToLineDialog> createState() => _GoToLineDialogState();
}

class _GoToLineDialogState extends State<_GoToLineDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final line = int.tryParse(_controller.text.trim());
    if (line == null || line < 1) return;
    Navigator.pop(context, line.clamp(1, widget.maxLine));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Go to Line'),
      content: SizedBox(
        width: 260,
        child: TextField(
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: 'Line number (1-${widget.maxLine})',
            border: const OutlineInputBorder(),
            enabledBorder: const OutlineInputBorder(),
            focusedBorder: const OutlineInputBorder(),
          ),
          onSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Go'),
        ),
      ],
    );
  }
}
