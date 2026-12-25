import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/api_client.dart';
import '../services/private_cache_manager.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';

/// Displays a thumbnail or cover image with optional privacy Gaussian blur.
/// - Subscribes via `context.select` so unrelated [AppState] updates never
///   trigger cascade rebuilds across media grids.
/// - On Windows desktop: reads cached thumbnails directly from local disk via
///   [AppState.resolveThumbFile] (`Image.file`), completely decoupled from the
///   LAN HTTP server (continues working even when LAN sharing is turned off).
/// - On Android: uses `CachedNetworkImage` backed by the private `.nomedia`
///   cache; long-pressing peeks cleanly at the sharp cover.
/// - Smoothly transitions blur sigma and debounces desktop hover by 130ms so
///   sweeping the cursor across a grid never causes harsh visual flicker.
class BlurCoverImage extends StatefulWidget {
  final String relPath;
  final int thumbWidth;
  final BoxFit fit;
  final bool allowBlur;
  final bool allowPeekOnLongPress;
  final IconData fallbackIcon;
  final BorderRadius? borderRadius;

  const BlurCoverImage({
    super.key,
    required this.relPath,
    this.thumbWidth = 480,
    this.fit = BoxFit.cover,
    this.allowBlur = true,
    this.allowPeekOnLongPress = true,
    this.fallbackIcon = Icons.broken_image_outlined,
    this.borderRadius,
  });

  /// Lightweight in-memory LRU mapping `(relPath|width) -> cached File` so
  /// scrolling back to previously resolved Windows thumbnails renders on the
  /// first frame with zero async flash.
  static final LinkedHashMap<String, File> _desktopFileCache =
      LinkedHashMap<String, File>();
  static const int _maxCacheEntries = 600;

  static File? _getCachedDesktopFile(String key) {
    final hit = _desktopFileCache.remove(key);
    if (hit == null) return null;
    if (!hit.existsSync()) return null;
    _desktopFileCache[key] = hit;
    return hit;
  }

  static void _putCachedDesktopFile(String key, File file) {
    _desktopFileCache.remove(key);
    _desktopFileCache[key] = file;
    while (_desktopFileCache.length > _maxCacheEntries) {
      _desktopFileCache.remove(_desktopFileCache.keys.first);
    }
  }

  static void clearDesktopMemoryCache() {
    _desktopFileCache.clear();
  }

  @override
  State<BlurCoverImage> createState() => _BlurCoverImageState();
}

class _BlurCoverImageState extends State<BlurCoverImage> {
  bool _peeking = false;
  Timer? _hoverTimer;
  File? _localFile;
  bool _localResolved = false;
  int _loadToken = 0;

  String get _cacheKey => '${widget.relPath}|${widget.thumbWidth}';

  @override
  void initState() {
    super.initState();
    _initLocalThumb();
  }

  @override
  void didUpdateWidget(covariant BlurCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.relPath != widget.relPath ||
        oldWidget.thumbWidth != widget.thumbWidth) {
      _localFile = null;
      _localResolved = false;
      _initLocalThumb();
    }
  }

  @override
  void dispose() {
    _hoverTimer?.cancel();
    super.dispose();
  }

  void _initLocalThumb() {
    if (!Platform.isWindows || widget.relPath.isEmpty) return;
    final cached = BlurCoverImage._getCachedDesktopFile(_cacheKey);
    if (cached != null) {
      _localFile = cached;
      _localResolved = true;
      return;
    }
    final token = ++_loadToken;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || token != _loadToken) return;
      final state = context.read<AppState>();
      if (!state.isDesktopHost) return;
      final file = await state.resolveThumbFile(
        widget.relPath,
        width: widget.thumbWidth,
      );
      if (!mounted || token != _loadToken) return;
      if (file != null) {
        BlurCoverImage._putCachedDesktopFile(_cacheKey, file);
      }
      setState(() {
        _localFile = file;
        _localResolved = true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final (blurCovers, isDesktopHost, api) =
        context.select<AppState, (bool, bool, ApiClient?)>(
      (s) => (s.blurCovers, s.isDesktopHost, s.api),
    );

    if (widget.relPath.isEmpty) {
      return _buildPlaceholder();
    }

    final shouldBlur = widget.allowBlur && blurCovers && !_peeking;

    Widget img;
    if (isDesktopHost) {
      if (_localFile != null) {
        img = Image.file(
          _localFile!,
          fit: widget.fit,
          cacheWidth: widget.thumbWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildPlaceholder(),
        );
      } else if (!_localResolved) {
        img = Container(color: AppColors.panel);
      } else if (api != null) {
        // Fallback when running desktop widget tests without LocalThumbService
        final url = api.smartThumbUrl(widget.relPath, width: widget.thumbWidth);
        img = Image.network(
          url,
          headers: api.authHeaders,
          fit: widget.fit,
          cacheWidth: widget.thumbWidth,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildPlaceholder(),
          frameBuilder: (_, child, frame, wasSync) {
            if (wasSync || frame != null) return child;
            return Container(color: AppColors.panel);
          },
        );
      } else {
        img = _buildPlaceholder();
      }
    } else {
      if (api == null) return _buildPlaceholder();
      final url = api.smartThumbUrl(widget.relPath, width: widget.thumbWidth);
      img = CachedNetworkImage(
        imageUrl: url,
        cacheManager: PrivateCacheManager.instance,
        httpHeaders: api.authHeaders,
        fit: widget.fit,
        memCacheWidth: widget.thumbWidth,
        fadeInDuration: const Duration(milliseconds: 140),
        placeholder: (_, _) => Container(color: AppColors.panel),
        errorWidget: (_, _, _) => _buildPlaceholder(),
      );
    }

    Widget renderedImg = img;
    if (widget.allowBlur) {
      renderedImg = TweenAnimationBuilder<double>(
        tween: Tween<double>(end: shouldBlur ? 16.0 : 0.0),
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        child: img,
        builder: (context, sigma, child) {
          if (sigma <= 0.25) return child!;
          final scale = 1.0 + (sigma / 16.0) * 0.08;
          return ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
              child: Transform.scale(scale: scale, child: child),
            ),
          );
        },
      );
    }

    Widget content = Stack(
      fit: StackFit.expand,
      children: [
        renderedImg,
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: shouldBlur ? 0.16 : 0.0,
            duration: const Duration(milliseconds: 160),
            child: const ColoredBox(color: Colors.black),
          ),
        ),
        if (_peeking && widget.allowBlur && blurCovers && !Platform.isWindows)
          Positioned(
            top: 6,
            left: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(5),
              ),
              child: const Text(
                '预览中',
                style: TextStyle(fontSize: 10, color: AppColors.green),
              ),
            ),
          ),
      ],
    );

    if (widget.allowBlur && widget.allowPeekOnLongPress) {
      content = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPressStart: (_) {
          if (blurCovers && mounted) setState(() => _peeking = true);
        },
        onLongPressEnd: (_) {
          if (_peeking && mounted) setState(() => _peeking = false);
        },
        onLongPressCancel: () {
          if (_peeking && mounted) setState(() => _peeking = false);
        },
        child: Platform.isWindows
            ? MouseRegion(
                onEnter: (_) {
                  if (!blurCovers) return;
                  _hoverTimer?.cancel();
                  _hoverTimer = Timer(const Duration(milliseconds: 130), () {
                    if (mounted && blurCovers) setState(() => _peeking = true);
                  });
                },
                onExit: (_) {
                  _hoverTimer?.cancel();
                  if (_peeking && mounted) setState(() => _peeking = false);
                },
                child: content,
              )
            : content,
      );
    }

    if (widget.borderRadius != null) {
      return ClipRRect(borderRadius: widget.borderRadius!, child: content);
    }
    return content;
  }

  Widget _buildPlaceholder() {
    return Container(
      color: AppColors.panel,
      alignment: Alignment.center,
      child: Icon(widget.fallbackIcon, color: AppColors.muted, size: 28),
    );
  }
}
