/// 请求代际:交错的加载只让最新一次落状态。
/// 非加载路径拿到新状态(如 toggle/trust 的 POST 结果直接 adopt)时调 [invalidate],
/// 作废在途的旧 GET——它晚到时会被 [isCurrent] 判掉,不会把新状态覆盖回去。
class LoadGate {
  int _g = 0;

  /// 开启新一轮加载,返回代际号;响应回来后用 [isCurrent] 判断是否仍然有效。
  int begin() => ++_g;

  /// 该代际是否仍是最新一轮(被更新的 [begin]/[invalidate] 超越后为 false)。
  bool isCurrent(int g) => g == _g;

  /// 作废在途的所有代际:新状态已从别的路径落库,在途 GET 晚到时必须被丢弃。
  void invalidate() => _g++;
}

/// 按 key 分流的 LoadGate:不同 key(如各工作区 cwd)的加载互不影响。
class LoadGateMap {
  final Map<String, int> _g = {};

  int begin(String key) => _g[key] = (_g[key] ?? 0) + 1;

  bool isCurrent(String key, int g) => _g[key] == g;

  void invalidate(String key) => _g[key] = (_g[key] ?? 0) + 1;
}
