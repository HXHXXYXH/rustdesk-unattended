import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';

/// Persisted reference-screenshot positioning preset for blind touch operation
/// on FLAG_SECURE black screens (lock screen PIN pads, Alipay/WeChat/bank payment
/// keypads) without relying on ADB or Shizuku.
class BlindOverlayPreset {
  final String id;
  final String name;
  final String imagePath;
  final double relLeft;
  final double relTop;
  final double relWidth;
  final double relHeight;
  final double opacity;
  final bool showGrid;

  const BlindOverlayPreset({
    required this.id,
    required this.name,
    required this.imagePath,
    required this.relLeft,
    required this.relTop,
    required this.relWidth,
    required this.relHeight,
    required this.opacity,
    required this.showGrid,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'imagePath': imagePath,
        'relLeft': relLeft,
        'relTop': relTop,
        'relWidth': relWidth,
        'relHeight': relHeight,
        'opacity': opacity,
        'showGrid': showGrid,
      };

  static BlindOverlayPreset? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty) return null;
    double parseDouble(dynamic v, double fallback) {
      if (v is num) return v.toDouble();
      return double.tryParse(v?.toString() ?? '') ?? fallback;
    }

    return BlindOverlayPreset(
      id: id,
      name: name,
      imagePath: raw['imagePath']?.toString() ?? '',
      relLeft: parseDouble(raw['relLeft'], 0.0).clamp(-0.5, 0.95).toDouble(),
      relTop: parseDouble(raw['relTop'], 0.0).clamp(-0.5, 0.95).toDouble(),
      relWidth: parseDouble(raw['relWidth'], 1.0).clamp(0.08, 1.8).toDouble(),
      relHeight: parseDouble(raw['relHeight'], 1.0).clamp(0.08, 1.8).toDouble(),
      opacity: parseDouble(raw['opacity'], 0.50).clamp(0.12, 0.90).toDouble(),
      showGrid: raw['showGrid'] != false,
    );
  }
}

/// Per-peer runtime state for the blind-operation screenshot & positioning box.
class BlindOverlaySessionState {
  final String peerId;
  final RxBool visible = false.obs;
  final RxBool lockedClickThrough = false.obs;
  final RxBool panelExpanded = true.obs;
  final RxBool showGrid = true.obs;
  final RxBool showReferenceImage = true.obs;
  final RxDouble opacity = 0.50.obs;
  final RxString imagePath = ''.obs;
  final RxString activePresetId = ''.obs;
  final RxString activePresetName = ''.obs;

  // Normalized coordinates relative to the live remote display rect (0..1 = 1:1 full screen).
  final RxDouble relLeft = 0.0.obs;
  final RxDouble relTop = 0.0.obs;
  final RxDouble relWidth = 1.0.obs;
  final RxDouble relHeight = 1.0.obs;

  // Draggable floating control pill offset inside the remote viewport.
  final RxDouble pillLeft = 16.0.obs;
  final RxDouble pillTop = 58.0.obs;

  BlindOverlaySessionState(this.peerId);

  void toggleVisibility() {
    BlindOverlayManager.instance.ensureLoaded();
    visible.value = !visible.value;
  }

  void openOverlay() {
    BlindOverlayManager.instance.ensureLoaded();
    visible.value = true;
  }

  void hideOverlay() {
    visible.value = false;
  }

  void applyFullScreenSnap() {
    relLeft.value = 0.0;
    relTop.value = 0.0;
    relWidth.value = 1.0;
    relHeight.value = 1.0;
  }

  void applyBottomKeypadSnap() {
    relLeft.value = 0.0;
    relTop.value = 0.48;
    relWidth.value = 1.0;
    relHeight.value = 0.52;
  }

  void applyCenterSnap() {
    relLeft.value = 0.10;
    relTop.value = 0.20;
    relWidth.value = 0.80;
    relHeight.value = 0.60;
  }

  void applyPreset(BlindOverlayPreset preset) {
    imagePath.value = preset.imagePath;
    relLeft.value = preset.relLeft;
    relTop.value = preset.relTop;
    relWidth.value = preset.relWidth;
    relHeight.value = preset.relHeight;
    opacity.value = preset.opacity;
    showGrid.value = preset.showGrid;
    activePresetId.value = preset.id;
    activePresetName.value = preset.name;
    showReferenceImage.value = true;
    visible.value = true;
    // Saved presets are pre-calibrated, so jump straight into click-through mode.
    lockedClickThrough.value = true;
  }

  Future<bool> pickScreenshot() async {
    if (isWeb) return false;
    try {
      String? pickedPath;
      try {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
          allowMultiple: false,
          dialogTitle: '选择黑屏参考截图（锁屏 / 支付密码键盘页面）',
        );
        if (result != null && result.files.isNotEmpty) {
          pickedPath = result.files.single.path;
        }
      } catch (pickerErr) {
        debugPrint('BlindOverlay FilePicker failed, trying fallback: $pickerErr');
        if (isWindows) {
          pickedPath = await _pickImageViaWindowsDialog();
        } else {
          rethrow;
        }
      }
      if (pickedPath == null || pickedPath.isEmpty) {
        return false;
      }
      final copiedPath =
          await BlindOverlayManager.instance.importImageFile(pickedPath);
      imagePath.value = copiedPath;
      activePresetId.value = '';
      activePresetName.value = '';
      showReferenceImage.value = true;
      visible.value = true;
      // Enter Adjust Mode right after upload so the positioning box is highlighted
      // for immediate alignment check before locking click-through.
      lockedClickThrough.value = false;
      if (relWidth.value < 0.08 || relHeight.value < 0.08) {
        applyFullScreenSnap();
      }
      showToast('截图已载入定位框：可微调后点「锁定透传」开始盲操点击');
      return true;
    } catch (e) {
      debugPrint('BlindOverlay pickScreenshot error: $e');
      showToast('上传截图失败: $e');
      return false;
    }
  }

  Future<String?> _pickImageViaWindowsDialog() async {
    try {
      const psScript = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$dlg = New-Object System.Windows.Forms.OpenFileDialog
$dlg.Title = 'Select Reference Screenshot'
$dlg.Filter = 'Images (*.png;*.jpg;*.jpeg;*.webp;*.bmp)|*.png;*.jpg;*.jpeg;*.webp;*.bmp|All files (*.*)|*.*'
if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  Write-Output $dlg.FileName
}
''';
      final res = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-WindowStyle', 'Hidden', '-STA', '-Command', psScript],
        stdoutEncoding: utf8,
      );
      final out = res.stdout.toString().trim();
      return out.isNotEmpty ? out : null;
    } catch (e) {
      debugPrint('BlindOverlay Windows fallback dialog error: $e');
      return null;
    }
  }
}

/// Singleton manager for per-peer blind overlay states and locally persisted presets.
class BlindOverlayManager {
  BlindOverlayManager._();
  static final BlindOverlayManager instance = BlindOverlayManager._();

  final Map<String, BlindOverlaySessionState> _sessions = {};
  final RxList<BlindOverlayPreset> presets = <BlindOverlayPreset>[].obs;
  bool _loaded = false;
  Future<void>? _loadingFuture;

  BlindOverlaySessionState session(String peerId) {
    return _sessions.putIfAbsent(peerId, () => BlindOverlaySessionState(peerId));
  }

  void disposeSession(String peerId) {
    final s = _sessions.remove(peerId);
    if (s != null) {
      s.visible.value = false;
    }
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future.value();
    _loadingFuture ??= _loadPresetsFromDisk();
    return _loadingFuture!;
  }

  Future<Directory> _resolveBaseDir() async {
    if (isWindows) {
      final localAppData = Platform.environment['LOCALAPPDATA'];
      if (localAppData != null && localAppData.isNotEmpty) {
        final dir = Directory(p.join(localAppData, 'RustDesk', 'blind_overlays'));
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir;
      }
    } else if (isDesktop) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir =
            Directory(p.join(home, '.config', 'rustdesk', 'blind_overlays'));
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        return dir;
      }
    }
    Directory root;
    try {
      root = await getApplicationSupportDirectory();
    } catch (_) {
      root = await getApplicationDocumentsDirectory();
    }
    final dir = Directory(p.join(root.path, 'blind_overlays'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _presetsFile() async {
    final baseDir = await _resolveBaseDir();
    return File(p.join(baseDir.path, 'presets.json'));
  }

  Future<String> importImageFile(String sourcePath) async {
    final src = File(sourcePath);
    if (!await src.exists()) {
      return sourcePath;
    }
    try {
      final baseDir = await _resolveBaseDir();
      final imagesDir = Directory(p.join(baseDir.path, 'images'));
      if (!await imagesDir.exists()) {
        await imagesDir.create(recursive: true);
      }
      final ext = p.extension(sourcePath).toLowerCase();
      final safeExt =
          const ['.png', '.jpg', '.jpeg', '.webp', '.bmp'].contains(ext)
              ? ext
              : '.png';
      final fileName =
          'overlay_${DateTime.now().millisecondsSinceEpoch}$safeExt';
      final dstPath = p.join(imagesDir.path, fileName);
      await src.copy(dstPath);
      return dstPath;
    } catch (e) {
      debugPrint('BlindOverlay importImageFile fallback to original: $e');
      return sourcePath;
    }
  }

  Future<void> _loadPresetsFromDisk() async {
    if (isWeb) {
      _loaded = true;
      return;
    }
    try {
      final file = await _presetsFile();
      if (await file.exists()) {
        final text = await file.readAsString();
        final decoded = jsonDecode(text);
        if (decoded is List) {
          final parsed = <BlindOverlayPreset>[];
          for (final item in decoded) {
            final preset = BlindOverlayPreset.fromJson(item);
            if (preset != null) {
              parsed.add(preset);
            }
          }
          presets.assignAll(parsed);
        }
      }
    } catch (e) {
      debugPrint('BlindOverlay load presets failed: $e');
    } finally {
      _loaded = true;
    }
  }

  Future<void> _savePresetsToDisk() async {
    if (isWeb) return;
    try {
      final file = await _presetsFile();
      final payload = presets.map((e) => e.toJson()).toList();
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
    } catch (e) {
      debugPrint('BlindOverlay save presets failed: $e');
    }
  }

  Future<BlindOverlayPreset> savePresetFromSession(
    BlindOverlaySessionState state,
    String rawName,
  ) async {
    await ensureLoaded();
    final name = rawName.trim();
    final existingIdx = presets.indexWhere((e) => e.name == name);
    final id = existingIdx >= 0
        ? presets[existingIdx].id
        : 'p_${DateTime.now().millisecondsSinceEpoch}';
    final preset = BlindOverlayPreset(
      id: id,
      name: name,
      imagePath: state.imagePath.value,
      relLeft: state.relLeft.value,
      relTop: state.relTop.value,
      relWidth: state.relWidth.value,
      relHeight: state.relHeight.value,
      opacity: state.opacity.value,
      showGrid: state.showGrid.value,
    );
    if (existingIdx >= 0) {
      presets[existingIdx] = preset;
    } else {
      presets.add(preset);
    }
    state.activePresetId.value = preset.id;
    state.activePresetName.value = preset.name;
    await _savePresetsToDisk();
    return preset;
  }

  Future<void> deletePreset(String presetId) async {
    await ensureLoaded();
    final idx = presets.indexWhere((e) => e.id == presetId);
    if (idx < 0) return;
    final removed = presets.removeAt(idx);
    await _savePresetsToDisk();

    // Clean up managed image copy if no other preset or active session uses it.
    try {
      final baseDir = await _resolveBaseDir();
      final imagesDirPath = p.join(baseDir.path, 'images');
      final stillReferenced =
          presets.any((e) => e.imagePath == removed.imagePath) ||
              _sessions.values.any((s) => s.imagePath.value == removed.imagePath);
      if (!stillReferenced &&
          removed.imagePath.isNotEmpty &&
          p.isWithin(imagesDirPath, removed.imagePath)) {
        final f = File(removed.imagePath);
        if (await f.exists()) {
          await f.delete();
        }
      }
    } catch (_) {}
  }
}

enum _ResizeCorner { topLeft, topRight, bottomLeft, bottomRight }

/// Main remote-session overlay layer rendering:
/// 1. Reference screenshot + crisp positioning box (`定位框`), dynamically aligned
///    to the live remote display bounds (`CanvasModel`), switching cleanly between
///    interactive Adjust Mode and 100% click-through `IgnorePointer` Blind Mode;
/// 2. Compact draggable floating control pill (upload screenshot, lock/adjust,
///    opacity slider, 1:1 / bottom-keypad quick snaps, grid toggle, saved presets).
class BlindOverlayLayer extends StatelessWidget {
  final String id;
  final FFI ffi;
  final bool isMobileView;

  const BlindOverlayLayer({
    Key? key,
    required this.id,
    required this.ffi,
    this.isMobileView = false,
  }) : super(key: key);

  Rect _computeRemoteDisplayRect(
    CanvasModel c,
    FfiModel ffiModel,
    Size viewportSize,
  ) {
    final rect = ffiModel.rect;
    final baseW = rect?.width ?? c.getDisplayWidth().toDouble();
    final baseH = rect?.height ?? c.getDisplayHeight().toDouble();
    double s = c.scale;
    if (isMobileView && ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty && displays[0].scale > 0) {
        s = s / displays[0].scale;
      }
    }
    if (!s.isFinite || s <= 0 || baseW <= 1 || baseH <= 1) {
      return Rect.fromLTWH(0, 0, viewportSize.width, viewportSize.height);
    }

    double rx = c.x;
    double ry = isMobileView ? (c.y + c.getAdjustY()) : c.y;
    if (!isMobileView &&
        (c.viewStyle.style == kRemoteViewStyleOriginal ||
            c.viewStyle.style == kRemoteViewStyleCustom) &&
        c.scrollStyle == ScrollStyle.scrollbar &&
        rect != null) {
      if (rx < 0) rx = -rect.width * c.scale * c.scrollX;
      if (ry < 0) ry = -rect.height * c.scale * c.scrollY;
    }

    final rw = baseW * s;
    final rh = baseH * s;
    if (!rx.isFinite || !ry.isFinite || !rw.isFinite || !rh.isFinite || rw <= 1 || rh <= 1) {
      return Rect.fromLTWH(0, 0, viewportSize.width, viewportSize.height);
    }
    return Rect.fromLTWH(rx, ry, rw, rh);
  }

  void _moveBox(
    BlindOverlaySessionState state,
    Offset delta,
    Rect displayRect,
  ) {
    if (displayRect.width <= 1 || displayRect.height <= 1) return;
    final nextLeft = (state.relLeft.value + delta.dx / displayRect.width)
        .clamp(-0.45, 0.92)
        .toDouble();
    final nextTop = (state.relTop.value + delta.dy / displayRect.height)
        .clamp(-0.45, 0.92)
        .toDouble();
    state.relLeft.value = nextLeft;
    state.relTop.value = nextTop;
  }

  void _resizeBox(
    BlindOverlaySessionState state,
    _ResizeCorner corner,
    Offset delta,
    Rect displayRect,
  ) {
    if (displayRect.width <= 1 || displayRect.height <= 1) return;
    const minSize = 0.08;
    final dRelX = delta.dx / displayRect.width;
    final dRelY = delta.dy / displayRect.height;

    double left = state.relLeft.value;
    double top = state.relTop.value;
    double right = left + state.relWidth.value;
    double bottom = top + state.relHeight.value;

    switch (corner) {
      case _ResizeCorner.topLeft:
        left = (left + dRelX).clamp(-0.45, right - minSize).toDouble();
        top = (top + dRelY).clamp(-0.45, bottom - minSize).toDouble();
        break;
      case _ResizeCorner.topRight:
        right = (right + dRelX).clamp(left + minSize, 1.45).toDouble();
        top = (top + dRelY).clamp(-0.45, bottom - minSize).toDouble();
        break;
      case _ResizeCorner.bottomLeft:
        left = (left + dRelX).clamp(-0.45, right - minSize).toDouble();
        bottom = (bottom + dRelY).clamp(top + minSize, 1.45).toDouble();
        break;
      case _ResizeCorner.bottomRight:
        right = (right + dRelX).clamp(left + minSize, 1.45).toDouble();
        bottom = (bottom + dRelY).clamp(top + minSize, 1.45).toDouble();
        break;
    }

    state.relLeft.value = left;
    state.relTop.value = top;
    state.relWidth.value = (right - left).clamp(minSize, 1.8).toDouble();
    state.relHeight.value = (bottom - top).clamp(minSize, 1.8).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final state = BlindOverlayManager.instance.session(id);
    final canvasModel = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);

    return Obx(() {
      if (state.visible.isFalse) {
        return const SizedBox.shrink();
      }
      final locked = state.lockedClickThrough.value;
      final imgPath = state.imagePath.value;
      final hasImageFile = imgPath.isNotEmpty && File(imgPath).existsSync();
      final showImage = state.showReferenceImage.value && hasImageFile;
      final boxOpacity = state.opacity.value.clamp(0.12, 0.90).toDouble();
      final showGrid = state.showGrid.value;
      // Read ALL Rx geometry observables synchronously inside Obx before entering
      // LayoutBuilder's deferred layout callback so drag/resize/snap rebuilds reliably.
      final relLeft = state.relLeft.value;
      final relTop = state.relTop.value;
      final relWidth = state.relWidth.value;
      final relHeight = state.relHeight.value;
      final pillLeft = state.pillLeft.value;
      final pillTop = state.pillTop.value;

      return LayoutBuilder(builder: (context, constraints) {
        final viewport = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 800,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 600,
        );
        final displayRect =
            _computeRemoteDisplayRect(canvasModel, ffiModel, viewport);

        final boxLeft = displayRect.left + relLeft * displayRect.width;
        final boxTop = displayRect.top + relTop * displayRect.height;
        final boxWidth =
            math.max(40.0, relWidth * displayRect.width);
        final boxHeight =
            math.max(40.0, relHeight * displayRect.height);

        // Positioning frame + optional uploaded screenshot image.
        final Widget frameContent = Stack(
          clipBehavior: Clip.none,
          children: [
            if (showImage)
              Positioned.fill(
                child: Opacity(
                  opacity: boxOpacity,
                  child: Image.file(
                    File(imgPath),
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, __, ___) => Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '参考截图文件已失效，请重新上传',
                          style: TextStyle(color: Colors.orangeAccent, fontSize: 12),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Positioned.fill(
              child: CustomPaint(
                painter: _PositioningFramePainter(
                  locked: locked,
                  showGrid: showGrid,
                  hasImage: showImage,
                ),
              ),
            ),
            if (!showImage)
              Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: (locked
                              ? const Color(0xFF00E5FF)
                              : const Color(0xFFFFB300))
                          .withOpacity(0.75),
                    ),
                  ),
                  child: Text(
                    locked
                        ? '九宫格定位框 · 透传点击中'
                        : '点控制栏「上传截图」或直接拖拽微调九宫格定位框',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            // Compact status tag anchored at top-left of the positioning box.
            Positioned(
              left: 6,
              top: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: locked
                      ? const Color(0xCC00695C)
                      : const Color(0xD9E65100),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      locked ? Icons.touch_app : Icons.open_with,
                      color: Colors.white,
                      size: 12,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      locked
                          ? '定位框 · 透传点击中'
                          : '定位框 · 拖拽移动 / 四角缩放',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Four interactive corner resize handles (only shown in Adjust Mode).
            if (!locked) ...[
              _buildCornerHandle(
                alignment: Alignment.topLeft,
                cursor: SystemMouseCursors.resizeUpLeftDownRight,
                onDrag: (d) =>
                    _resizeBox(state, _ResizeCorner.topLeft, d, displayRect),
              ),
              _buildCornerHandle(
                alignment: Alignment.topRight,
                cursor: SystemMouseCursors.resizeUpRightDownLeft,
                onDrag: (d) =>
                    _resizeBox(state, _ResizeCorner.topRight, d, displayRect),
              ),
              _buildCornerHandle(
                alignment: Alignment.bottomLeft,
                cursor: SystemMouseCursors.resizeUpRightDownLeft,
                onDrag: (d) =>
                    _resizeBox(state, _ResizeCorner.bottomLeft, d, displayRect),
              ),
              _buildCornerHandle(
                alignment: Alignment.bottomRight,
                cursor: SystemMouseCursors.resizeUpLeftDownRight,
                onDrag: (d) =>
                    _resizeBox(state, _ResizeCorner.bottomRight, d, displayRect),
              ),
            ],
          ],
        );

        final Widget positionedBox = Positioned(
          left: boxLeft,
          top: boxTop,
          width: boxWidth,
          height: boxHeight,
          child: IgnorePointer(
            ignoring: locked,
            child: locked
                ? frameContent
                : MouseRegion(
                    cursor: SystemMouseCursors.move,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: (details) =>
                          _moveBox(state, details.delta, displayRect),
                      child: frameContent,
                    ),
                  ),
          ),
        );

        final double maxPillWidth =
            isMobileView ? math.min(316.0, viewport.width - 16.0) : 336.0;
        final double clampedPillLeft = pillLeft
            .clamp(8.0, math.max(8.0, viewport.width - maxPillWidth - 8.0))
            .toDouble();
        final double clampedPillTop = pillTop
            .clamp(8.0, math.max(8.0, viewport.height - 64.0))
            .toDouble();

        return Stack(
          children: [
            // Protective translucent backdrop during Adjust Mode so stray clicks
            // outside the box can never accidentally tap the remote phone screen.
            if (!locked)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  child: Container(
                    color: Colors.black.withOpacity(0.18),
                  ),
                ),
              ),
            positionedBox,
            Positioned(
              left: clampedPillLeft,
              top: clampedPillTop,
              child: _BlindOverlayControlBar(
                state: state,
                ffi: ffi,
                maxWidth: maxPillWidth,
                viewport: viewport,
              ),
            ),
          ],
        );
      });
    });
  }

  Widget _buildCornerHandle({
    required Alignment alignment,
    required MouseCursor cursor,
    required void Function(Offset delta) onDrag,
  }) {
    const double hitSize = 26.0;
    const double knobSize = 14.0;
    final double? left = alignment.x < 0 ? -hitSize / 2 : null;
    final double? right = alignment.x > 0 ? -hitSize / 2 : null;
    final double? top = alignment.y < 0 ? -hitSize / 2 : null;
    final double? bottom = alignment.y > 0 ? -hitSize / 2 : null;

    return Positioned(
      left: left,
      right: right,
      top: top,
      bottom: bottom,
      width: hitSize,
      height: hitSize,
      child: MouseRegion(
        cursor: cursor,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) => onDrag(details.delta),
          child: Center(
            child: Container(
              width: knobSize,
              height: knobSize,
              decoration: BoxDecoration(
                color: const Color(0xFFFFB300),
                border: Border.all(color: Colors.white, width: 2),
                borderRadius: BorderRadius.circular(3),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black54,
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Custom painter for the positioning box border, corner reticles, and optional 3x4 keypad grid.
class _PositioningFramePainter extends CustomPainter {
  final bool locked;
  final bool showGrid;
  final bool hasImage;

  _PositioningFramePainter({
    required this.locked,
    required this.showGrid,
    required this.hasImage,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final accent =
        locked ? const Color(0xFF00E5FF) : const Color(0xFFFFB300);
    final rect = Offset.zero & size;

    // Subtle dark halo behind border for visibility on both black and bright screens.
    final shadowPaint = Paint()
      ..color = Colors.black.withOpacity(0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.6;
    canvas.drawRect(rect, shadowPaint);

    // Outer dashed or solid border.
    final borderPaint = Paint()
      ..color = accent.withOpacity(locked ? 0.85 : 0.96)
      ..style = PaintingStyle.stroke
      ..strokeWidth = locked ? 1.8 : 2.2;
    if (locked) {
      canvas.drawRect(rect, borderPaint);
    } else {
      _drawDashedRect(canvas, rect, borderPaint, dash: 9, gap: 5);
    }

    // Optional 3x4 numeric keypad alignment grid (columns 1..3, rows 1..4).
    if (showGrid) {
      final gridPaint = Paint()
        ..color = accent.withOpacity(hasImage ? 0.32 : 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0;

      for (int c = 1; c < 3; c++) {
        final x = size.width * c / 3.0;
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
      }
      for (int r = 1; r < 4; r++) {
        final y = size.height * r / 4.0;
        canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
      }

      // Draw crisp center crosshair.
      final cx = size.width / 2;
      final cy = size.height / 2;
      final crossPaint = Paint()
        ..color = accent.withOpacity(0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;
      canvas.drawLine(Offset(cx - 8, cy), Offset(cx + 8, cy), crossPaint);
      canvas.drawLine(Offset(cx, cy - 8), Offset(cx, cy + 8), crossPaint);
    }

    // Bold L-shaped corner reticles for instant visual framing.
    final arm = math.min(22.0, math.min(size.width, size.height) * 0.22);
    final cornerPaint = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.square;

    // Top-left
    canvas.drawLine(Offset(0, arm), Offset.zero, cornerPaint);
    canvas.drawLine(Offset.zero, Offset(arm, 0), cornerPaint);
    // Top-right
    canvas.drawLine(Offset(size.width - arm, 0), Offset(size.width, 0), cornerPaint);
    canvas.drawLine(Offset(size.width, 0), Offset(size.width, arm), cornerPaint);
    // Bottom-left
    canvas.drawLine(Offset(0, size.height - arm), Offset(0, size.height), cornerPaint);
    canvas.drawLine(Offset(0, size.height), Offset(arm, size.height), cornerPaint);
    // Bottom-right
    canvas.drawLine(
        Offset(size.width - arm, size.height), Offset(size.width, size.height), cornerPaint);
    canvas.drawLine(
        Offset(size.width, size.height - arm), Offset(size.width, size.height), cornerPaint);
  }

  void _drawDashedRect(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    required double dash,
    required double gap,
  }) {
    void drawEdge(Offset start, Offset end) {
      final total = (end - start).distance;
      if (total <= 0) return;
      final dir = (end - start) / total;
      double dist = 0;
      while (dist < total) {
        final next = math.min(dist + dash, total);
        canvas.drawLine(start + dir * dist, start + dir * next, paint);
        dist += dash + gap;
      }
    }

    drawEdge(rect.topLeft, rect.topRight);
    drawEdge(rect.topRight, rect.bottomRight);
    drawEdge(rect.bottomRight, rect.bottomLeft);
    drawEdge(rect.bottomLeft, rect.topLeft);
  }

  @override
  bool shouldRepaint(covariant _PositioningFramePainter oldDelegate) {
    return oldDelegate.locked != locked ||
        oldDelegate.showGrid != showGrid ||
        oldDelegate.hasImage != hasImage;
  }
}

/// Compact draggable floating control pill (stays interactive even when the
/// positioning box itself is locked in click-through mode).
class _BlindOverlayControlBar extends StatelessWidget {
  final BlindOverlaySessionState state;
  final FFI ffi;
  final double maxWidth;
  final Size viewport;

  const _BlindOverlayControlBar({
    Key? key,
    required this.state,
    required this.ffi,
    required this.maxWidth,
    required this.viewport,
  }) : super(key: key);

  void _dragPill(Offset delta) {
    final double nextX = (state.pillLeft.value + delta.dx)
        .clamp(8.0, math.max(8.0, viewport.width - maxWidth - 8.0))
        .toDouble();
    final double nextY = (state.pillTop.value + delta.dy)
        .clamp(8.0, math.max(8.0, viewport.height - 52.0))
        .toDouble();
    state.pillLeft.value = nextX;
    state.pillTop.value = nextY;
  }

  Future<void> _openSavePresetDialog(BuildContext context) async {
    final defaultName = state.activePresetName.value.isNotEmpty
        ? state.activePresetName.value
        : '锁屏密码';
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _SavePresetDialog(initialName: defaultName),
    );
    if (name == null || name.trim().isEmpty) return;
    final saved =
        await BlindOverlayManager.instance.savePresetFromSession(state, name);
    showToast('已保存定位框预设「${saved.name}」');
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = state.lockedClickThrough.value;
      final expanded = state.panelExpanded.value;
      final opacityPct = (state.opacity.value * 100).round();
      final showGrid = state.showGrid.value;
      final showImg = state.showReferenceImage.value;
      final imgPath = state.imagePath.value;
      final hasImage = imgPath.isNotEmpty && File(imgPath).existsSync();
      final presets = BlindOverlayManager.instance.presets.toList();

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Material(
          color: Colors.transparent,
          elevation: 8,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: expanded ? maxWidth : null,
            constraints: BoxConstraints(maxWidth: maxWidth),
            decoration: BoxDecoration(
              color: const Color(0xEB181C24),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: locked
                    ? const Color(0xAA00E5FF)
                    : const Color(0xCCFFB300),
                width: 1.2,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Draggable header bar
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (d) => _dragPill(d.delta),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      child: Row(
                        mainAxisSize:
                            expanded ? MainAxisSize.max : MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.drag_indicator,
                            size: 16,
                            color: Colors.white54,
                          ),
                          const SizedBox(width: 4),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: locked
                                  ? const Color(0xFF00E676)
                                  : const Color(0xFFFFB300),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            expanded
                                ? '黑屏盲操定位框'
                                : (locked ? '透传点击中' : '定位框微调'),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (expanded) const Spacer() else const SizedBox(width: 8),
                          if (!expanded)
                            _MiniPillButton(
                              label: locked ? '微调' : '锁定透传',
                              color: locked
                                  ? const Color(0xFFE65100)
                                  : const Color(0xFF00897B),
                              onTap: () => state.lockedClickThrough.value = !locked,
                            ),
                          const SizedBox(width: 4),
                          _MiniIconAction(
                            icon: expanded
                                ? Icons.unfold_less
                                : Icons.unfold_more,
                            tooltip: expanded ? '收起控制栏' : '展开控制栏',
                            onTap: () => state.panelExpanded.value = !expanded,
                          ),
                          _MiniIconAction(
                            icon: Icons.close,
                            tooltip: '关闭定位框',
                            color: Colors.redAccent,
                            onTap: state.hideOverlay,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (expanded) ...[
                  const Divider(height: 1, color: Colors.white12),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Row 1: Upload Screenshot + Lock/Adjust Toggle
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 32,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: Colors.white,
                                    side: const BorderSide(
                                        color: Colors.white30),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    textStyle: const TextStyle(fontSize: 12),
                                  ),
                                  icon: const Icon(
                                      Icons.add_photo_alternate_outlined,
                                      size: 15),
                                  label: Text(hasImage ? '更换截图' : '上传截图'),
                                  onPressed: () => state.pickScreenshot(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: SizedBox(
                                height: 32,
                                child: ElevatedButton.icon(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: locked
                                        ? const Color(0xFFE65100)
                                        : const Color(0xFF00897B),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                    textStyle: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  icon: Icon(
                                    locked ? Icons.open_with : Icons.touch_app,
                                    size: 15,
                                  ),
                                  label:
                                      Text(locked ? '微调定位框' : '锁定透传盲操'),
                                  onPressed: () {
                                    state.lockedClickThrough.value = !locked;
                                    if (state.lockedClickThrough.isTrue) {
                                      showToast(
                                          '已锁定透传：现在可直接点击画面数字/按钮盲操');
                                    }
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        // Row 2: Active file / preset summary + Save & Preset switcher
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                state.activePresetName.value.isNotEmpty
                                    ? '预设：${state.activePresetName.value}'
                                    : (hasImage
                                        ? '截图：${p.basename(imgPath)}'
                                        : '未传图（可直接用九宫格，或上传锁屏/支付截图）'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            _MiniIconAction(
                              icon: Icons.bookmark_add_outlined,
                              tooltip: '保存为常用预设（如 锁屏密码 / 支付键盘）',
                              onTap: () => _openSavePresetDialog(context),
                            ),
                            PopupMenuButton<String>(
                              tooltip: '切换已保存预设',
                              padding: EdgeInsets.zero,
                              icon: Icon(
                                Icons.bookmarks_outlined,
                                size: 16,
                                color: presets.isNotEmpty
                                    ? const Color(0xFF80DEEA)
                                    : Colors.white38,
                              ),
                              color: const Color(0xFF232834),
                              onSelected: (value) async {
                                if (value.startsWith('delete:')) {
                                  final delId = value.substring('delete:'.length);
                                  await BlindOverlayManager.instance
                                      .deletePreset(delId);
                                  if (state.activePresetId.value == delId) {
                                    state.activePresetId.value = '';
                                    state.activePresetName.value = '';
                                  }
                                  showToast('已删除该预设');
                                  return;
                                }
                                final match = presets
                                    .where((e) => e.id == value)
                                    .toList();
                                if (match.isNotEmpty) {
                                  state.applyPreset(match.first);
                                  showToast(
                                      '已载入「${match.first.name}」并锁定透传');
                                }
                              },
                              itemBuilder: (ctx) {
                                if (presets.isEmpty) {
                                  return const [
                                    PopupMenuItem<String>(
                                      enabled: false,
                                      value: '__empty__',
                                      child: Text(
                                        '暂无已保存预设（调好框后点左侧书签保存）',
                                        style: TextStyle(
                                            color: Colors.white60,
                                            fontSize: 12),
                                      ),
                                    ),
                                  ];
                                }
                                return presets.map((preset) {
                                  final isCur =
                                      preset.id == state.activePresetId.value;
                                  return PopupMenuItem<String>(
                                    value: preset.id,
                                    child: Row(
                                      children: [
                                        Icon(
                                          isCur
                                              ? Icons.check_circle
                                              : Icons.crop_free,
                                          size: 15,
                                          color: isCur
                                              ? const Color(0xFF00E676)
                                              : Colors.white70,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            preset.name,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 12),
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () {
                                            Navigator.of(ctx)
                                                .pop('delete:${preset.id}');
                                          },
                                          child: const Padding(
                                            padding: EdgeInsets.all(4),
                                            child: Icon(
                                              Icons.delete_outline,
                                              size: 15,
                                              color: Colors.redAccent,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                }).toList();
                              },
                            ),
                          ],
                        ),
                        // Row 3: Opacity Slider + Peek toggle
                        Row(
                          children: [
                            _MiniIconAction(
                              icon: showImg
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                              tooltip: showImg ? '暂时隐藏参考图' : '显示参考图',
                              onTap: () =>
                                  state.showReferenceImage.value = !showImg,
                            ),
                            Text(
                              '透明 $opacityPct%',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                            Expanded(
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 2.5,
                                  thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 6),
                                  overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 11),
                                  activeTrackColor: const Color(0xFF00E5FF),
                                  inactiveTrackColor: Colors.white24,
                                  thumbColor: Colors.white,
                                ),
                                child: Slider(
                                  value: state.opacity.value
                                      .clamp(0.12, 0.90)
                                      .toDouble(),
                                  min: 0.12,
                                  max: 0.90,
                                  onChanged: (v) => state.opacity.value = v,
                                ),
                              ),
                            ),
                          ],
                        ),
                        // Row 4: Quick-Snap Alignment Presets + Grid Toggle
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            _QuickChip(
                              label: '1:1 全屏',
                              onTap: state.applyFullScreenSnap,
                            ),
                            _QuickChip(
                              label: '下半屏键盘',
                              onTap: state.applyBottomKeypadSnap,
                            ),
                            _QuickChip(
                              label: '居中',
                              onTap: state.applyCenterSnap,
                            ),
                            _QuickChip(
                              label: showGrid ? '网格: 开' : '网格: 关',
                              active: showGrid,
                              onTap: () => state.showGrid.value = !showGrid,
                            ),
                            if (ffi.ffiModel.isPeerAndroid)
                              _QuickChip(
                                label: 'Shizuku键入',
                                active: true,
                                onTap: () =>
                                    showShizukuBlindInputDialog(context, ffi),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }
}

class _MiniPillButton extends StatelessWidget {
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _MiniPillButton({
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _MiniIconAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final Color color;

  const _MiniIconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.color = Colors.white70,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

class _QuickChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool active;

  const _QuickChip({
    required this.label,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: active
              ? const Color(0xFF00838F).withOpacity(0.55)
              : Colors.white.withOpacity(0.10),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: active ? const Color(0xFF00E5FF) : Colors.white24,
            width: 0.9,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? const Color(0xFFE0F7FA) : Colors.white70,
            fontSize: 11,
          ),
        ),
      ),
    );
  }
}

/// Self-contained dialog owning its TextEditingController lifecycle cleanly.
class _SavePresetDialog extends StatefulWidget {
  final String initialName;
  const _SavePresetDialog({required this.initialName});

  @override
  State<_SavePresetDialog> createState() => _SavePresetDialogState();
}

class _SavePresetDialogState extends State<_SavePresetDialog> {
  late final TextEditingController _controller;

  static const _quickTags = ['锁屏密码', '微信支付', '支付宝支付', '银行密码'];

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isEmpty) return;
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('保存盲操定位框预设', style: TextStyle(fontSize: 16)),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '保存当前截图、定位框坐标与透明度，下次遇到黑屏时可一键载入并自动锁定透传：',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '预设名称',
                hintText: '例如：锁屏密码 / 微信支付',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _quickTags
                  .map(
                    (tag) => ActionChip(
                      label: Text(tag, style: const TextStyle(fontSize: 11)),
                      onPressed: () {
                        _controller.text = tag;
                        _controller.selection = TextSelection.fromPosition(
                          TextPosition(offset: tag.length),
                        );
                      },
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton(
          onPressed: _submit,
          child: const Text('保存预设'),
        ),
      ],
    );
  }
}

/// [P7] Wireless Shizuku blind PIN/payment input & lock-screen unlock dialog.
/// Sends an end-to-end encrypted control payload over RustDesk's existing
/// sessionInputString channel to Android `InputService.kt` -> `DisplayPowerUserService`
/// (UID 2000), working 100% wirelessly without USB cable or host ADB.
Future<void> showShizukuBlindInputDialog(
  BuildContext context,
  FFI ffi,
) async {
  if (!ffi.ffiModel.isPeerAndroid) {
    showToast('当前远控目标不是 Android 设备');
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _ShizukuBlindInputDialog(ffi: ffi),
  );
}

class _ShizukuBlindInputDialog extends StatefulWidget {
  final FFI ffi;
  const _ShizukuBlindInputDialog({required this.ffi});

  @override
  State<_ShizukuBlindInputDialog> createState() =>
      _ShizukuBlindInputDialogState();
}

class _ShizukuBlindInputDialogState extends State<_ShizukuBlindInputDialog> {
  static const String _shizukuBlindPrefix = '\u001eRDSK_SHIZUKU_BLIND:';

  final TextEditingController _secretCtrl = TextEditingController();
  String _mode = 'payment'; // 'payment' | 'unlock'
  bool _pressEnter = false;
  bool _slowTyping = true;
  bool _showSecret = false;
  String? _errorText;

  @override
  void dispose() {
    _secretCtrl.clear();
    _secretCtrl.dispose();
    super.dispose();
  }

  int? _charToAndroidKeyCode(String ch) {
    if (ch.length != 1) return null;
    final code = ch.codeUnitAt(0);
    if (code >= 48 && code <= 57) {
      return 7 + (code - 48); // KEYCODE_0 (7) .. KEYCODE_9 (16)
    }
    if (code >= 97 && code <= 122) {
      return 29 + (code - 97); // KEYCODE_A (29) .. KEYCODE_Z (54)
    }
    if (code >= 65 && code <= 90) {
      return 29 + (code - 65);
    }
    switch (ch) {
      case ' ':
        return 62;
      case '-':
        return 69;
      case '=':
        return 70;
      case '[':
        return 71;
      case ']':
        return 72;
      case '\\':
        return 73;
      case ';':
        return 74;
      case '\'':
        return 75;
      case '/':
        return 76;
      case ',':
        return 55;
      case '.':
        return 56;
      default:
        return null;
    }
  }

  void _submit() {
    final secret = _secretCtrl.text;
    if (secret.isEmpty && _mode != 'unlock') {
      setState(() => _errorText = '请输入要盲输的数字 PIN 或密码');
      return;
    }
    final codes = <int>[];
    for (int i = 0; i < secret.length; i++) {
      final kc = _charToAndroidKeyCode(secret[i]);
      if (kc == null) {
        setState(() => _errorText = '包含暂不支持的字符，请仅输入数字、字母或常见符号');
        return;
      }
      codes.add(kc);
    }
    final delayMs = _slowTyping ? 80 : 20;
    final payload =
        '$_shizukuBlindPrefix$_mode:${_pressEnter ? 1 : 0}:$delayMs:${codes.join(',')}';
    final count = codes.length;
    _secretCtrl.clear();
    bind.sessionInputString(sessionId: widget.ffi.sessionId, value: payload);
    Navigator.of(context).pop();
    showToast(
      _mode == 'unlock'
          ? '已发送无线 Shizuku 锁屏唤醒解锁指令（共 $count 位，不留明文）'
          : '已发送无线 Shizuku 黑屏盲输指令（共 $count 位，不留明文）',
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: const [
          Icon(Icons.dialpad, size: 22),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '黑屏 Shizuku 无线键入 / 锁屏解锁',
              style: TextStyle(fontSize: 16),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<String>(
                value: _mode,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '使用场景',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'payment',
                    child: Text('支付 / 黑屏密码框直接盲输（不唤醒不上滑）'),
                  ),
                  DropdownMenuItem(
                    value: 'unlock',
                    child: Text('锁屏一键唤醒 + 上滑 + 密码解锁'),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() {
                    _mode = v;
                    _pressEnter = (v == 'unlock');
                    _errorText = null;
                  });
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _secretCtrl,
                autofocus: true,
                obscureText: !_showSecret,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '数字 PIN / 密码（掩码不落盘）',
                  hintText: '直接输入后回车发送（走无线 Shizuku 硬件通道）',
                  errorText: _errorText,
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixIcon: IconButton(
                    tooltip: _showSecret ? '隐藏明文' : '临时显示明文',
                    icon: Icon(
                      _showSecret ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () =>
                        setState(() => _showSecret = !_showSecret),
                  ),
                ),
                onChanged: (_) {
                  if (_errorText != null) setState(() => _errorText = null);
                },
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _pressEnter,
                        onChanged: (v) =>
                            setState(() => _pressEnter = v ?? false),
                      ),
                      const Text('末尾按回车 (Enter)', style: TextStyle(fontSize: 12)),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _slowTyping,
                        onChanged: (v) =>
                            setState(() => _slowTyping = v ?? true),
                      ),
                      const Text('逐键间隔 80ms（防漏键）',
                          style: TextStyle(fontSize: 12)),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '🔒 无需 USB 线或电脑 ADB：通过 RustDesk 端到端加密通道直达手机端 Shizuku（UID 2000）执行硬件级 KeyCode 注入（与方式 B 同权限）；发送后立即清空内存，不落盘、不进日志。需手机端已激活并授权 Shizuku。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton.icon(
          onPressed: _submit,
          icon: const Icon(Icons.bolt, size: 16),
          label: Text(_mode == 'unlock' ? '无线唤醒解锁' : '立即 Shizuku 键入'),
        ),
      ],
    );
  }
}
