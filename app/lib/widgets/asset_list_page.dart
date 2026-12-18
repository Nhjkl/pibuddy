import 'package:flutter/material.dart';

import '../api.dart';
import '../settings.dart';
import '../tokens.dart';

// ---------------- 通用资源列表页(MCP/插件) ----------------

/// MCP/插件只读列表:Stateful 持有 future(避免重建重复请求),
/// 失败给出内联错误 + 重试按钮。Skill 已改走 skill_manage_page.dart(要启停/详情)
class AssetListPage extends StatefulWidget {
  final Settings settings;
  final String title;
  final Future<List<(String, String)>> Function(Api api) fetch;
  const AssetListPage({
    super.key,
    required this.settings,
    required this.title,
    required this.fetch,
  });

  @override
  State<AssetListPage> createState() => _AssetListPageState();
}

class _AssetListPageState extends State<AssetListPage> {
  late Future<List<(String, String)>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.fetch(
      Api(widget.settings.serverUrl, widget.settings.token),
    );
  }

  void _retry() {
    setState(
      () => _future = widget.fetch(
        Api(widget.settings.serverUrl, widget.settings.token),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: FutureBuilder<List<(String, String)>>(
        future: _future,
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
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
                      '${snap.error}',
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
                      onPressed: _retry,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          }
          final items = snap.data ?? const [];
          if (items.isEmpty) {
            return Center(
              child: Text(
                '暂无${widget.title}配置',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: T.fsBody,
                ),
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
            itemCount: items.length,
            itemBuilder: (_, i) {
              final (name, desc) = items[i];
              final color = cs.primary;
              // 卡片行样式对齐 workspace/sessions 弹层(fillSubtle 圆角 + 剩色头像图标)
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: context.palette.fillSubtle,
                  borderRadius: BorderRadius.circular(T.rBubble),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    leading: CircleAvatar(
                      radius: 17,
                      backgroundColor: color.withValues(alpha: 0.13),
                      child: Icon(
                        Icons.extension_outlined,
                        size: 17,
                        color: color,
                      ),
                    ),
                    title: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsBody,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    subtitle: desc.isEmpty
                        ? null
                        : Text(
                            desc,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsLabel,
                              height: 1.35,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
