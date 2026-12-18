import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'error_log.dart';
import 'settings.dart';
import 'store.dart';

/// 多服务器配置唯一真源:列表、启用项与持久化都走这里,改值即通知,
/// UI 经 ListenableBuilder 订阅(单例模式对齐 Prefs)。Settings 仍只承载
/// 启用服务器的运行时值,两者由调用方在变更后对齐。
class ServerRegistry extends ChangeNotifier {
  static ServerRegistry instance = ServerRegistry();

  /// 测试重建单例,避免前序用例残留的服务器列表污染后续
  @visibleForTesting
  static void reset() => instance = ServerRegistry();

  final List<ServerProfile> _profiles = [];
  String _activeId = '';
  bool _loaded = false;
  Future<void>? _loading; // 并发 load 只跑一次

  /// 不可变视图:改动请走 upsert/remove,别处不许持有可变列表
  List<ServerProfile> get profiles => List.unmodifiable(_profiles);

  ServerProfile? operator [](String id) {
    final i = _profiles.indexWhere((s) => s.id == id);
    return i == -1 ? null : _profiles[i];
  }

  String get activeId => _activeId;

  /// 启用项;activeId 失配时退回列表首台。只在 load 之后使用(load 会补默认服务器)
  ServerProfile get active => this[_activeId] ?? _profiles.first;

  /// 读取全部服务器 + 启用项;幂等(已加载直接返回,并发只跑一次)。首次使用
  /// (无列表)时从旧版单值键 serverUrl/token/cwd 迁移,或按平台默认值新建,
  /// 保证老安装无缝升级;迁移/默认结果即写回,后续读改写都基于已落盘状态。
  Future<void> load() {
    if (_loaded) return Future.value();
    return _loading ??= _doLoad().whenComplete(() => _loading = null);
  }

  Future<void> _doLoad() async {
    final p = Store.instance;
    var list = <ServerProfile>[];
    final raw = await p.getString(K.servers);
    if (raw != null && raw.isNotEmpty) {
      try {
        // 单条损坏只跳过该条,不拖垮整份配置(曾因一条坏数据丢光所有服务器)
        list = (jsonDecode(raw) as List)
            .cast<Map>()
            .map((j) {
              try {
                return ServerProfile.fromJson(j.cast<String, dynamic>());
              } catch (_) {
                return null;
              }
            })
            .whereType<ServerProfile>()
            .toList();
      } catch (_) {} // 损坏则走迁移/默认
    }
    if (list.isEmpty) {
      list = [
        ServerProfile(
          id: 'srv_${DateTime.now().millisecondsSinceEpoch}',
          name: '默认服务器',
          serverUrl:
              await p.getString(K.serverUrl) ??
              (kIsWeb ? Settings.localUrl : Settings.vpnUrl),
          token: await p.getString(K.token) ?? Settings.defToken,
          cwd: await p.getString(K.cwd) ?? Settings.defCwd,
        ),
      ];
    }
    var active = await p.getString(K.activeServerId);
    if (active == null || !list.any((s) => s.id == active)) {
      active = list.first.id;
    }
    _profiles
      ..clear()
      ..addAll(list);
    _activeId = active;
    _loaded = true;
    await _save();
  }

  /// 按 id 替换或追加,落盘并通知
  Future<void> upsert(ServerProfile p) async {
    final i = _profiles.indexWhere((s) => s.id == p.id);
    if (i == -1) {
      _profiles.add(p);
    } else {
      _profiles[i] = p;
    }
    await _save();
    notifyListeners();
  }

  /// 按 id 删除;删的是启用项则切到列表首台(与设置页删除流程一致)。
  /// 返回删除后的启用项;id 不存在或列表删空返回 null
  Future<ServerProfile?> remove(String id) async {
    final i = _profiles.indexWhere((s) => s.id == id);
    if (i == -1) return null;
    _profiles.removeAt(i);
    if (_activeId == id) {
      _activeId = _profiles.isNotEmpty ? _profiles.first.id : '';
    }
    await _save();
    notifyListeners();
    return _profiles.isEmpty ? null : active;
  }

  /// 切换启用项(未知 id 忽略)
  Future<void> setActive(String id) async {
    if (id == _activeId || this[id] == null) return;
    _activeId = id;
    await _save();
    notifyListeners();
  }

  /// 读改写启用项:只有 f 返回值里 copyWith 带上的字段会变;
  /// 未 load(无启用项)时不动作
  Future<void> updateActive(ServerProfile Function(ServerProfile) f) async {
    if (_profiles.isEmpty) return;
    await upsert(f(active));
  }

  /// 列表 + 启用项落盘。失败只记日志不抛:持久化失败不影响内存态
  Future<void> _save() async {
    try {
      await Store.instance.setString(
        K.servers,
        jsonEncode(_profiles.map((s) => s.toJson()).toList()),
      );
      await Store.instance.setString(K.activeServerId, _activeId);
    } catch (e) {
      ErrorLog.add('服务器配置保存失败: $e');
    }
  }
}
