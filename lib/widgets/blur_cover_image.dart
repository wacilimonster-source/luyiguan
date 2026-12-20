import 'dart:io';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/private_cache_manager.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';

/// Displays a thumbnail or cover image with optional Gaussian blur.
/// - On Android: uses `CachedNetworkImage` backed by the private `.nomedia` cache;
///   long-pressing peeks at the clear image.
/// - On Windows: uses Flutter's native `Image.network` (never invoking `sqflite`)
///   and supports **hover-to-peek** as well as long-press peek.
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

  @override
  State<BlurCoverImage> createState() => _BlurCoverImageState();
}

class _BlurCoverImageState extends State<BlurCoverImage> {
  bool _peeking = false;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final api = state.api;
    if (widget.relPath.isEmpty || api == null) {
      return _buildPlaceholder();
    }

    final url = api.smartThumbUrl(widget.relPath, width: widget.thumbWidth);
    final shouldBlur = widget.allowBlur && state.blurCovers && !_peeking;

    Widget img;
    if (Platform.isWindows) {
      img = Image.network(
        url,
        headers: api.authHeaders,
        fit: widget.fit,
        cacheWidth: widget.thumbWidth,
        gaplessPlayback: true,
        errorBuilder: (ctx, err, st) => _buildPlaceholder(),
        frameBuilder: (ctx, child, frame, wasSync) {
          if (wasSync || frame != null) return child;
          return Container(color: AppColors.panel);
        },
      );
    } else {
      img = CachedNetworkImage(
        imageUrl: url,
        cacheManager: PrivateCacheManager.instance,
        httpHeaders: api.authHeaders,
        fit: widget.fit,
        memCacheWidth: widget.thumbWidth,
        fadeInDuration: const Duration(milliseconds: 140),
        placeholder: (ctx, _) => Container(color: AppColors.panel),
        errorWidget: (ctx, url, err) => _buildPlaceholder(),
      );
    }

    if (shouldBlur) {
      img = ClipRect(
        child: ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Transform.scale(scale: 1.08, child: img),
        ),
      );
    }

    Widget content = Stack(
      fit: StackFit.expand,
      children: [
        img,
        if (shouldBlur)
          Container(color: Colors.black.withValues(alpha: 0.16)),
        if (_peeking && widget.allowBlur && state.blurCovers && !Platform.isWindows)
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
          if (state.blurCovers && mounted) setState(() => _peeking = true);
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
                  if (state.blurCovers && mounted) setState(() => _peeking = true);
                },
                onExit: (_) {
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
