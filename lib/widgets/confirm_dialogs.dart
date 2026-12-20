import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/formatters.dart';

class DeleteConfirmResult {
  final bool confirmed;
  final bool permanent;

  const DeleteConfirmResult({required this.confirmed, required this.permanent});
}

Future<DeleteConfirmResult> showDeleteConfirmDialog(
  BuildContext context, {
  required String title,
  required String targetName,
  required String pathText,
  int? sizeBytes,
  bool isDir = false,
}) async {
  var permanent = false;
  final res = await showDialog<DeleteConfirmResult>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 17))),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              targetName,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            if (sizeBytes != null && sizeBytes > 0) ...[
              const SizedBox(height: 4),
              Text(
                '体积：${fmtSize(sizeBytes)}',
                style: const TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ],
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: AppColors.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Text(
                pathText,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              permanent
                  ? '⚠ 警告：将彻底删除${isDir ? "整个文件夹" : "该文件"}，无法恢复！'
                  : '默认移入 PC 的 Windows 回收站，可随时恢复。',
              style: TextStyle(
                color: permanent ? AppColors.danger : AppColors.amber,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 6),
            CheckboxListTile(
              value: permanent,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              dense: true,
              activeColor: AppColors.danger,
              title: const Text(
                '彻底删除（不进入回收站，不可恢复）',
                style: TextStyle(fontSize: 12.5),
              ),
              onChanged: (v) => setState(() => permanent = v ?? false),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(
              const DeleteConfirmResult(confirmed: false, permanent: false),
            ),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(
              DeleteConfirmResult(confirmed: true, permanent: permanent),
            ),
            child: Text(permanent ? '彻底删除' : '移入回收站'),
          ),
        ],
      ),
    ),
  );
  return res ?? const DeleteConfirmResult(confirmed: false, permanent: false);
}

Future<String?> showRenameFolderDialog(
  BuildContext context, {
  required String currentName,
  required String currentPath,
}) async {
  final ctrl = TextEditingController(text: currentName);
  String? errorText;
  final invalidRe = RegExp(r'[<>:"/\\|?*\x00-\x1f]');

  final res = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.drive_file_rename_outline_rounded, color: AppColors.accent),
            SizedBox(width: 8),
            Text('重命名文件夹', style: TextStyle(fontSize: 17)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              currentPath,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '新文件夹名称',
                errorText: errorText,
              ),
              onChanged: (_) {
                if (errorText != null) setState(() => errorText = null);
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
            ),
            onPressed: () {
              final next = ctrl.text.trim();
              if (next.isEmpty) {
                setState(() => errorText = '名称不能为空');
                return;
              }
              if (next == currentName) {
                setState(() => errorText = '新名称与原名称相同');
                return;
              }
              if (invalidRe.hasMatch(next)) {
                setState(() => errorText = '不能包含 < > : " / \\ | ? *');
                return;
              }
              Navigator.of(ctx).pop(next);
            },
            child: const Text('确认重命名'),
          ),
        ],
      ),
    ),
  );
  ctrl.dispose();
  return res;
}
