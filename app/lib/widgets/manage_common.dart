// agent / skill 两个管理页共享的件:错误文案、信任请求、作用域切换、
// 未信任横幅、空态、错误态、徽章、表单字段装饰。
// 只收两页语义完全一致的成员;分类、toggle 语义不同的留在各页。
import 'dart:convert';

import 'package:flutter/material.dart';

import '../api.dart';
import '../tokens.dart';

/// ApiException → 服务端 error 字段(JSON body 里的 `error`);其余原样转字符串
String describeApiError(Object e) {
  if (e is ApiException) {
    try {
      final j = jsonDecode(e.body);
      if (j is Map && j['error'] is String) return j['error'] as String;
    } catch (_) {} // body 非 JSON:退回原样字符串展示
    return e.toString();
  }
  return '$e';
}

/// 信任本项目:POST /api/skills/trust,返回响应载荷
/// (agent 页丢弃只重拉列表;skill 页用响应刷新 catalog);
/// busy 态与 SnackBar 由调用方自理
Future<Map<String, dynamic>> trustProject(Api api, String cwd) => api.post(
  '/api/skills/trust?cwd=${Uri.encodeQueryComponent(cwd)}',
  const {},
);

/// 全局 / 本项目切换(SegmentedButton,单选 [scope])
class ScopeBar extends StatelessWidget {
  final String scope;
  final ValueChanged<String> onChanged;
  const ScopeBar({super.key, required this.scope, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'user', label: Text('全局')),
          ButtonSegment(value: 'project', label: Text('本项目')),
        ],
        selected: {scope},
        showSelectedIcon: false,
        onSelectionChanged: (set) => onChanged(set.first),
      ),
    );
  }
}

/// 未信任横幅:「信任本项目」;[busy] 时按钮禁用并显示「处理中」。
/// 提示文案两页不同,由 [message] 原样传入。
class TrustHint extends StatelessWidget {
  final String message;
  final bool busy;
  final VoidCallback onTrust;
  const TrustHint({
    super.key,
    required this.message,
    required this.busy,
    required this.onTrust,
  });

  @override
  Widget build(BuildContext context) {
    final color = context.palette.warn;
    final line = TextStyle(fontSize: T.fsMicro, height: 1.4, color: color);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(T.rInner),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.shield_outlined, size: 16, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(message, style: line),
            ),
          ),
          TextButton(
            onPressed: busy ? null : onTrust,
            child: Text(busy ? '处理中' : '信任本项目'),
          ),
        ],
      ),
    );
  }
}

/// 列表整包加载失败:云断图标 + 「加载失败」+ describeApiError + 重试
class CatalogErrorBox extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;
  const CatalogErrorBox({
    super.key,
    required this.error,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off_outlined,
              size: 36,
              color: cs.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              '加载失败',
              style: TextStyle(fontSize: T.fsBody, color: cs.onSurface),
            ),
            const SizedBox(height: 4),
            Text(
              describeApiError(error),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: cs.onSurfaceVariant,
                fontSize: T.fsLabel,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }
}

/// 空态:图标 + 标题 + 提示;[hint] 为空串时不渲染提示(如搜索无命中的场景)
class ManageEmpty extends StatelessWidget {
  final IconData icon;
  final String title;
  final String hint;
  const ManageEmpty({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 24),
      child: Column(
        children: [
          Icon(icon, size: 36, color: cs.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(fontSize: T.fsBody, color: cs.onSurface),
          ),
          if (hint.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: T.fsLabel,
                height: 1.4,
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 徽章 pill
class Badge extends StatelessWidget {
  final String text;
  final Color color;
  const Badge(this.text, this.color, {super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(T.rChip),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: T.fsMicro, height: 1.4, color: color),
    ),
  );
}

/// 管理页表单字段(创建 / 编辑底单)的统一 InputDecoration
InputDecoration manageFieldDeco(
  BuildContext context,
  String label, {
  String? hint,
}) {
  final cs = Theme.of(context).colorScheme;
  return InputDecoration(
    labelText: label,
    hintText: hint,
    filled: true,
    fillColor: cs.surfaceContainerHighest.withValues(alpha: 0.35),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(T.rInner),
      borderSide: BorderSide.none,
    ),
  );
}
