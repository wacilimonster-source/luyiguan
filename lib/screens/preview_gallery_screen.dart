import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/blur_cover_image.dart';
import 'image_viewer_screen.dart';

class PreviewGalleryScreen extends StatelessWidget {
  final String title;
  final List<String> imageRelPaths;

  const PreviewGalleryScreen({
    super.key,
    required this.title,
    required this.imageRelPaths,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('$title · 预览图集 (${imageRelPaths.length})'),
      ),
      body: imageRelPaths.isEmpty
          ? const Center(
              child: Text('暂无预览图片', style: TextStyle(color: AppColors.muted)),
            )
          : GridView.builder(
              padding: const EdgeInsets.all(10),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 0.78,
              ),
              itemCount: imageRelPaths.length,
              itemBuilder: (ctx, i) {
                final rel = imageRelPaths[i];
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => ImageViewerScreen(
                          relPaths: imageRelPaths,
                          initialIndex: i,
                          recordViews: false,
                          allowDelete: false,
                        ),
                      ),
                    );
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: BlurCoverImage(
                          relPath: rel,
                          thumbWidth: 480,
                          allowBlur: true,
                          allowPeekOnLongPress: true,
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        baseName(rel),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: AppColors.muted, fontSize: 10.5),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
