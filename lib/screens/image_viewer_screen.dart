import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../services/private_cache_manager.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/confirm_dialogs.dart';

class ImageViewerScreen extends StatefulWidget {
  final List<String> relPaths;
  final int initialIndex;
  final bool recordViews;
  final bool allowDelete;

  const ImageViewerScreen({
    super.key,
    required this.relPaths,
    this.initialIndex = 0,
    this.recordViews = true,
    this.allowDelete = true,
  });

  @override
  State<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends State<ImageViewerScreen> {
  late List<String> _paths;
  late PageController _pageCtrl;
  late int _index;
  final FocusNode _focusNode = FocusNode();
  bool _chromeVisible = true;
  bool _showFilmstrip = false;
  int _slideshowSec = 0; // 0 = off, else 2/3/5
  Timer? _slideshowTimer;

  @override
  void initState() {
    super.initState();
    _paths = List<String>.from(widget.relPaths);
    _index = widget.initialIndex.clamp(0, _paths.isEmpty ? 0 : _paths.length - 1);
    _pageCtrl = PageController(initialPage: _index);
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _recordCurrentView();
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _slideshowTimer?.cancel();
    _focusNode.dispose();
    _pageCtrl.dispose();
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  void _stepPage(int delta) {
    if (_paths.isEmpty) return;
    final next = (_index + delta).clamp(0, _paths.length - 1);
    if (next == _index) return;
    _pageCtrl.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _stepPage(-1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _stepPage(1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.space) {
      _cycleSlideshow();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _recordCurrentView() {
    if (!widget.recordViews || _paths.isEmpty) return;
    context.read<AppState>().markViewed(_paths[_index]);
  }

  void _cycleSlideshow() {
    _slideshowTimer?.cancel();
    setState(() {
      _slideshowSec = switch (_slideshowSec) {
        0 => 2,
        2 => 3,
        3 => 5,
        _ => 0,
      };
    });
    if (_slideshowSec > 0 && _paths.length > 1) {
      _slideshowTimer = Timer.periodic(Duration(seconds: _slideshowSec), (_) {
        if (!mounted || _paths.isEmpty) return;
        final next = (_index + 1) % _paths.length;
        _pageCtrl.animateToPage(
          next,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
        );
      });
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(milliseconds: 1100),
        content: Text(_slideshowSec == 0 ? '已关闭幻灯片' : '幻灯片自动翻页：每 $_slideshowSec 秒'),
      ),
    );
  }

  Future<void> _deleteCurrent() async {
    if (_paths.isEmpty) return;
    final rel = _paths[_index];
    final res = await showDeleteConfirmDialog(
      context,
      title: '删除当前图片',
      targetName: baseName(rel),
      pathText: rel,
    );
    if (!res.confirmed || !mounted) return;
    try {
      await context.read<AppState>().deleteMediaOrDir(rel, permanent: res.permanent);
      if (!mounted) return;
      setState(() {
        _paths.removeAt(_index);
        if (_index >= _paths.length && _paths.isNotEmpty) {
          _index = _paths.length - 1;
        }
      });
      if (_paths.isEmpty) {
        Navigator.of(context).pop();
      } else {
        _pageCtrl.jumpToPage(_index);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final api = state.api;
    final curRel = _paths.isNotEmpty ? _paths[_index] : '';

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (_paths.isNotEmpty && api != null)
            PageView.builder(
              controller: _pageCtrl,
              itemCount: _paths.length,
              onPageChanged: (i) {
                setState(() => _index = i);
                _recordCurrentView();
              },
              itemBuilder: (ctx, i) {
                final rel = _paths[i];
                final fullUrl = api.viewerImageUrl(rel);
                final localFilePath = (state.isDesktopHost && !needsServerImageConvert(rel))
                    ? state.resolveLocalPath(rel)
                    : null;
                return _ZoomableImagePage(
                  imageUrl: fullUrl,
                  localFilePath: localFilePath,
                  headers: api.authHeaders,
                  onTap: () => setState(() => _chromeVisible = !_chromeVisible),
                  onPullDownDismiss: () => Navigator.of(context).pop(),
                );
              },
            ),

          if (_chromeVisible && _paths.isNotEmpty)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                color: Colors.black.withValues(alpha: 0.65),
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              baseName(curRel),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${_index + 1} / ${_paths.length}',
                              style: const TextStyle(color: Colors.white70, fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '幻灯片',
                        icon: Icon(
                          _slideshowSec > 0 ? Icons.pause_circle_outline : Icons.slideshow_rounded,
                          color: _slideshowSec > 0 ? AppColors.green : Colors.white,
                        ),
                        onPressed: _cycleSlideshow,
                      ),
                      IconButton(
                        tooltip: '收藏',
                        icon: Icon(
                          state.isFavoriteFile(curRel)
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          color: state.isFavoriteFile(curRel) ? AppColors.amber : Colors.white,
                        ),
                        onPressed: () => state.toggleFavorite('files', curRel),
                      ),
                      if (widget.allowDelete && !state.readOnlyMode)
                        IconButton(
                          tooltip: '删除图片',
                          icon: const Icon(Icons.delete_outline_rounded, color: Color(0xFFFCA5A5)),
                          onPressed: _deleteCurrent,
                        ),
                    ],
                  ),
                ),
              ),
            ),

          if (_chromeVisible && _paths.length > 1)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                color: Colors.black.withValues(alpha: 0.72),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_showFilmstrip && api != null)
                        SizedBox(
                          height: 70,
                          child: ListView.builder(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                            itemCount: _paths.length,
                            itemBuilder: (ctx, i) {
                              final active = i == _index;
                              return GestureDetector(
                                onTap: () => _pageCtrl.jumpToPage(i),
                                child: Container(
                                  width: 54,
                                  margin: const EdgeInsets.only(right: 6),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                      color: active ? AppColors.accent : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Platform.isWindows
                                        ? Image.network(
                                            api.imageThumbUrl(_paths[i], width: 240),
                                            headers: api.authHeaders,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, _, _) =>
                                                Container(color: AppColors.panel),
                                          )
                                        : CachedNetworkImage(
                                            imageUrl: api.imageThumbUrl(_paths[i], width: 240),
                                            cacheManager: PrivateCacheManager.instance,
                                            httpHeaders: api.authHeaders,
                                            fit: BoxFit.cover,
                                            errorWidget: (ctx, url, err) =>
                                                Container(color: AppColors.panel),
                                          ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      InkWell(
                        onTap: () => setState(() => _showFilmstrip = !_showFilmstrip),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                _showFilmstrip
                                    ? Icons.keyboard_arrow_down_rounded
                                    : Icons.view_carousel_outlined,
                                color: Colors.white70,
                                size: 18,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                _showFilmstrip ? '收起胶片条' : '展开缩略图胶片条',
                                style: const TextStyle(color: Colors.white70, fontSize: 12),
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
        ],
      ),
    ),
    );
  }
}

class _ZoomableImagePage extends StatefulWidget {
  final String imageUrl;
  final String? localFilePath;
  final Map<String, String> headers;
  final VoidCallback onTap;
  final VoidCallback onPullDownDismiss;

  const _ZoomableImagePage({
    required this.imageUrl,
    this.localFilePath,
    required this.headers,
    required this.onTap,
    required this.onPullDownDismiss,
  });

  @override
  State<_ZoomableImagePage> createState() => _ZoomableImagePageState();
}

/// Builds a double-tap zoom matrix that keeps [focalPoint] centered within
/// [viewportSize] and clamps translation so the image cannot drift off-screen.
Matrix4 buildDoubleTapZoomMatrix({
  required Offset focalPoint,
  required Size viewportSize,
  double scale = 2.4,
}) {
  final minDx = viewportSize.width * (1 - scale);
  final minDy = viewportSize.height * (1 - scale);
  final dx = (focalPoint.dx * (1 - scale)).clamp(minDx, 0.0);
  final dy = (focalPoint.dy * (1 - scale)).clamp(minDy, 0.0);
  return Matrix4.identity()
    ..translateByDouble(dx, dy, 0, 1)
    ..scaleByDouble(scale, scale, 1, 1);
}

class _ZoomableImagePageState extends State<_ZoomableImagePage> {
  final TransformationController _tx = TransformationController();
  Offset? _doubleTapPos;
  double _dragY = 0;

  @override
  void dispose() {
    _tx.dispose();
    super.dispose();
  }

  bool get _isZoomed => _tx.value.getMaxScaleOnAxis() > 1.05;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          onTap: widget.onTap,
          onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
          onDoubleTap: () {
            setState(() {
              if (_isZoomed) {
                _tx.value = Matrix4.identity();
              } else {
                final focal = _doubleTapPos ??
                    Offset(viewportSize.width / 2, viewportSize.height / 2);
                _tx.value = buildDoubleTapZoomMatrix(
                  focalPoint: focal,
                  viewportSize: viewportSize,
                );
              }
            });
          },
          onVerticalDragUpdate: (d) {
            if (_isZoomed) return;
            if (d.delta.dy > 0 || _dragY > 0) {
              setState(() => _dragY = (_dragY + d.delta.dy).clamp(0, 260));
            }
          },
          onVerticalDragEnd: (_) {
            if (_dragY > 110) {
              widget.onPullDownDismiss();
            } else {
              setState(() => _dragY = 0);
            }
          },
          child: Transform.translate(
            offset: Offset(0, _dragY),
            child: InteractiveViewer(
              transformationController: _tx,
              minScale: 1.0,
              maxScale: 5.0,
              child: Center(
                child: (widget.localFilePath != null && File(widget.localFilePath!).existsSync())
                    ? Image.file(
                        File(widget.localFilePath!),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.broken_image_outlined, color: AppColors.muted, size: 42),
                            SizedBox(height: 8),
                            Text('图片加载失败', style: TextStyle(color: AppColors.muted)),
                          ],
                        ),
                      )
                    : Platform.isWindows
                        ? Image.network(
                            widget.imageUrl,
                            headers: widget.headers,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.broken_image_outlined, color: AppColors.muted, size: 42),
                                SizedBox(height: 8),
                                Text('图片加载失败', style: TextStyle(color: AppColors.muted)),
                              ],
                            ),
                          )
                        : CachedNetworkImage(
                            imageUrl: widget.imageUrl,
                            cacheManager: PrivateCacheManager.instance,
                            httpHeaders: widget.headers,
                            fit: BoxFit.contain,
                            placeholder: (ctx, url) => const CircularProgressIndicator(strokeWidth: 2),
                            errorWidget: (ctx, url, err) => const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.broken_image_outlined, color: AppColors.muted, size: 42),
                                SizedBox(height: 8),
                                Text('图片加载失败', style: TextStyle(color: AppColors.muted)),
                              ],
                            ),
                          ),
              ),
            ),
          ),
        );
      },
    );
  }
}
