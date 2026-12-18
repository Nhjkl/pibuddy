import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../error_log.dart';
import '../tokens.dart';

// ---------------- 错误日志页 ----------------

class LogScreen extends StatefulWidget {
  const LogScreen({super.key});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = ErrorLog.entries.toList().reversed.toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('错误日志'),
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: () => Clipboard.setData(
              ClipboardData(text: list.reversed.join('\n')),
            ),
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () async {
              await ErrorLog.clear();
              if (context.mounted) setState(() {});
            },
          ),
        ],
      ),
      body: list.isEmpty
          ? Center(
              child: Text(
                '暂无错误记录',
                style: TextStyle(color: cs.onSurfaceVariant),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: list.length,
              itemBuilder: (_, i) => SelectableText(
                list[i],
                style: TextStyle(
                  fontSize: T.fsLabel,
                  color: cs.onSurface,
                  fontFamily: 'monospace',
                ),
              ),
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: cs.outlineVariant),
            ),
    );
  }
}
