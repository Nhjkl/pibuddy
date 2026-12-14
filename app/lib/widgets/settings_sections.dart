part of 'settings_screen.dart';

// ---------------- 设置页各分组卡片 ----------------

/// 版本检测结果:供顶部更新横幅与底部版本行共用,避免重复请求
class _VersionInfo {
  final String current;
  final String? latest;
  final String? apk;
  const _VersionInfo({required this.current, this.latest, this.apk});

  bool get hasUpdate =>
      latest != null && apk != null && isNewer(latest!, current);
}

/// 有新版本时置顶的高亮更新条:接住聊天页顶栏设置图标上的红点
class _UpdateBanner extends StatelessWidget {
  final _VersionInfo info;
  final VoidCallback onDownload;
  const _UpdateBanner({required this.info, required this.onDownload});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: cs.primaryContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(T.rPanel),
          side: BorderSide(color: cs.primary.withValues(alpha: 0.28)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              _iconBox(
                context,
                Icons.system_update_alt_rounded,
                color: cs.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '发现新版本 v${info.latest}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsBody,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: cs.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '当前 v${info.current} · 点击右侧下载安装包',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: T.fsMicro,
                        height: 1.3,
                        color: cs.onPrimaryContainer.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: onDownload,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  '下载',
                  style: TextStyle(
                    fontSize: T.fsLabel,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 连接主卡:顶部展示当前启用服务器(点击直进编辑),底行按数量给「添加」或「切换或管理」
class _ConnectionCard extends StatelessWidget {
  final bool loaded;
  final ServerProfile? active;
  final int serverCount;
  final VoidCallback onEditActive;
  final VoidCallback onManage;
  final VoidCallback onAdd;
  const _ConnectionCard({
    required this.loaded,
    required this.active,
    required this.serverCount,
    required this.onEditActive,
    required this.onManage,
    required this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    if (!loaded || active == null) {
      return _card(
        context,
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 22),
          child: Center(
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
      );
    }
    final s = active!;
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final configured = s.serverUrl.trim().isNotEmpty;
    final title = s.name.isNotEmpty
        ? s.name
        : (configured ? s.serverUrl : '未配置服务器');
    final cwdText = s.cwd.isEmpty ? '' : compactPath(shortHome(s.cwd, ''));
    return _card(
      context,
      Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(T.rInner),
            onTap: onEditActive,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
              child: Row(
                children: [
                  _iconBox(
                    context,
                    Icons.dns_rounded,
                    color: configured ? cs.primary : p.warn,
                    size: 38,
                    iconSize: 20,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: T.fsRead,
                                  height: 1.3,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _statusPill(
                              context,
                              configured ? '使用中' : '待配置',
                              color: configured ? p.success : p.warn,
                              bg: (configured ? p.success : p.warn)
                                  .withValues(alpha: 0.14),
                            ),
                          ],
                        ),
                        if (!configured) ...[
                          const SizedBox(height: 3),
                          Text(
                            '点击填写服务器地址与令牌',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.3,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ] else if (s.name.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            s.serverUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: T.fsMicro,
                              height: 1.3,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (cwdText.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(
                                Icons.folder_outlined,
                                size: 13,
                                color: cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  cwdText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: T.fsMicro,
                                    height: 1.3,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.edit_outlined,
                    size: 18,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          _hairline(context, indent: 6),
          _subActionRow(
            context,
            icon: serverCount > 1
                ? Icons.swap_horiz_rounded
                : Icons.add_rounded,
            label: serverCount > 1 ? '切换或管理服务器' : '添加服务器',
            trailingText: serverCount > 1 ? '共 $serverCount 台' : null,
            onTap: serverCount > 1 ? onManage : onAdd,
          ),
        ],
      ),
    );
  }

  /// 连接卡底部的降级次操作行:左侧 38px 轨道与主区图标列像素对齐
  Widget _subActionRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    String? trailingText,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(T.rInner),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 11),
        child: Row(
          children: [
            SizedBox(
              width: 38,
              child: Icon(icon, size: 19, color: cs.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: T.fsBody,
                  height: 1.3,
                  fontWeight: FontWeight.w500,
                  color: cs.onSurface,
                ),
              ),
            ),
            if (trailingText != null) ...[
              Text(
                trailingText,
                style: TextStyle(
                  fontSize: T.fsMicro,
                  height: 1.3,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 4),
            ],
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: cs.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// Pi 扩展组:高频可管理项在前(Skill / Pi 包),只读查看项在后(MCP / 插件)
class _ExtensionsCard extends StatelessWidget {
  final _ExtSummary? summary;
  final VoidCallback onOpenSkills;
  final VoidCallback onOpenPackages;
  final VoidCallback onOpenMcp;
  final VoidCallback onOpenExtensions;
  const _ExtensionsCard({
    required this.summary,
    required this.onOpenSkills,
    required this.onOpenPackages,
    required this.onOpenMcp,
    required this.onOpenExtensions,
  });

  Widget _countText(BuildContext context, String text) => Text(
    text,
    style: TextStyle(
      fontSize: T.fsMicro,
      height: 1.3,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );

  Widget? _skillsTrailing(BuildContext context) {
    final total = summary?.skillsTotal;
    if (total == null) return null;
    final enabled = summary?.skillsEnabled ?? total;
    if (total == 0) return _countText(context, '0 个');
    if (enabled < total) return _countText(context, '$enabled/$total 启用');
    return _countText(context, '$total 个');
  }

  Widget? _packagesTrailing(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final upd = summary?.packagesUpdatable ?? 0;
    if (upd > 0) {
      return _statusPill(
        context,
        '$upd 个可更新',
        color: cs.primary,
        bg: cs.primary.withValues(alpha: 0.13),
      );
    }
    final fails = summary?.packagesFailures ?? 0;
    if (fails > 0) {
      return _statusPill(
        context,
        '$fails 个异常',
        color: p.warn,
        bg: p.warn.withValues(alpha: 0.14),
      );
    }
    final total = summary?.packagesTotal;
    if (total == null) return null;
    return _countText(context, '$total 个');
  }

  Widget? _mcpTrailing(BuildContext context) {
    final count = summary?.mcpCount;
    if (count == null) return null;
    return _countText(context, count == 0 ? '未配置' : '$count 个');
  }

  Widget? _extTrailing(BuildContext context) {
    final p = context.palette;
    final errs = summary?.extensionsErrors ?? 0;
    if (errs > 0) {
      return _statusPill(
        context,
        '$errs 个报错',
        color: p.dangerText,
        bg: p.danger.withValues(alpha: 0.14),
      );
    }
    final count = summary?.extensionsCount;
    if (count == null) return null;
    return _countText(context, '$count 个');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      Column(
        children: [
          _entryRow(
            context,
            icon: Icons.auto_awesome_outlined,
            color: cs.secondary,
            title: 'Skill 管理',
            subtitle: '启停、详情与新建',
            trailing: _skillsTrailing(context),
            onTap: onOpenSkills,
          ),
          _hairline(context, indent: 52),
          _entryRow(
            context,
            icon: Icons.inventory_2_outlined,
            color: cs.primary,
            title: 'Pi 包管理',
            subtitle: '已装 npm / git / 本地包与更新',
            trailing: _packagesTrailing(context),
            onTap: onOpenPackages,
          ),
          _hairline(context, indent: 52),
          _entryRow(
            context,
            icon: Icons.extension_outlined,
            title: 'MCP 服务器',
            subtitle: '模型可调用的外部工具服务',
            trailing: _mcpTrailing(context),
            onTap: onOpenMcp,
          ),
          _hairline(context, indent: 52),
          _entryRow(
            context,
            icon: Icons.widgets_outlined,
            title: '插件',
            subtitle: '已加载的扩展插件与加载报错',
            trailing: _extTrailing(context),
            onTap: onOpenExtensions,
          ),
        ],
      ),
    );
  }
}

/// 外观与交互组:明暗模式滑块 + 四套配色主题网格 + 触感反馈开关 + Android 桌面小组件入口
class _ExperienceCard extends StatelessWidget {
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onModeChanged;
  final AppColorTheme colorTheme;
  final ValueChanged<AppColorTheme> onColorThemeChanged;
  final bool haptics;
  final ValueChanged<bool> onHapticsChanged;
  final bool showDesktopWidget;
  final int widgetCount;
  final VoidCallback onOpenDesktopWidget;
  const _ExperienceCard({
    required this.mode,
    required this.onModeChanged,
    required this.colorTheme,
    required this.onColorThemeChanged,
    required this.haptics,
    required this.onHapticsChanged,
    required this.showDesktopWidget,
    required this.widgetCount,
    required this.onOpenDesktopWidget,
  });

  Widget _themeBlock(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final opts = <(ThemeMode, IconData, String, String)>[
      (
        ThemeMode.system,
        Icons.brightness_auto_outlined,
        '跟随系统',
        '${colorTheme.label} · 随系统深浅切换',
      ),
      (
        ThemeMode.light,
        Icons.light_mode_outlined,
        '浅色',
        '${colorTheme.label} · 浅色模式',
      ),
      (
        ThemeMode.dark,
        Icons.dark_mode_outlined,
        '深色',
        '${colorTheme.label} · 深色模式',
      ),
    ];
    final cur = opts.firstWhere((o) => o.$1 == mode);
    final thumb = cs.brightness == Brightness.dark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerLowest;
    const seg = BorderRadius.all(Radius.circular(T.rChip - 3));
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 12, 6, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _iconBox(context, cur.$2, color: cs.primary),
              const SizedBox(width: 12),
              _settingsLead('外观', cur.$4, cs),
            ],
          ),
          const SizedBox(height: 12),
          Material(
            color: p.stroke,
            borderRadius: const BorderRadius.all(Radius.circular(T.rChip)),
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Row(
                children: [
                  for (final (m, icon, label, _) in opts)
                    Expanded(
                      child: InkWell(
                        borderRadius: seg,
                        onTap: () => onModeChanged(m),
                        child: AnimatedContainer(
                          duration: T.durFast,
                          curve: T.curve,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: mode == m ? thumb : Colors.transparent,
                            borderRadius: seg,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                icon,
                                size: 15,
                                color: mode == m
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: T.fsMicro,
                                    height: 1.2,
                                    fontWeight: mode == m
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: mode == m
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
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
          ),
          const SizedBox(height: 12),
          _colorThemeGrid(context, cs.brightness),
        ],
      ),
    );
  }

  /// 四套配色主题 2×2 卡片网格:每张按当前深浅模式展示实时微缩色板(底色/主强调/气泡/思考/工具)
  Widget _colorThemeGrid(BuildContext context, Brightness brightness) {
    const themes = AppColorTheme.values;
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _colorThemeTile(context, themes[0], brightness)),
            const SizedBox(width: 8),
            Expanded(child: _colorThemeTile(context, themes[1], brightness)),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _colorThemeTile(context, themes[2], brightness)),
            const SizedBox(width: 8),
            Expanded(child: _colorThemeTile(context, themes[3], brightness)),
          ],
        ),
      ],
    );
  }

  /// 卡片本身就是这套配色的微缩预览:底色梯度上画一条用户气泡(右)和两行助手正文(左),
  /// 文字用该主题自己的 ink/inkMuted(对比度与应用内一致),选中态用该主题的 accent 描边——
  /// 不能借当前主题的 primary:四张卡片要各自说明「选了以后长什么样」,而不是长当前主题的样子
  Widget _colorThemeTile(
    BuildContext context,
    AppColorTheme theme,
    Brightness brightness,
  ) {
    final preview = Palette.of(brightness, theme);
    final tones = SchemeTones.of(brightness, theme);
    final selected = theme == colorTheme;
    const radius = BorderRadius.all(Radius.circular(T.rCard));
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '${theme.label}，${theme.tag}${selected ? '，当前使用' : ''}',
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: Ink(
          decoration: BoxDecoration(
            gradient: preview.bgGradient,
            borderRadius: radius,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: () => onColorThemeChanged(theme),
            child: AnimatedContainer(
              duration: T.durFast,
              curve: T.curve,
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 9),
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: selected ? preview.accent : tones.outline,
                  width: selected ? 1.5 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _themePreview(preview, tones),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          theme.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: T.fsLabel,
                            height: 1.2,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: tones.ink,
                          ),
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.check_circle_rounded,
                          size: 15,
                          color: preview.accent,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    theme.tag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.2,
                      color: tones.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 微缩对话:右上用户气泡(品牌梯度)、左下「状态点 + 两行正文」
  Widget _themePreview(Palette preview, SchemeTones tones) {
    Widget line(double widthFactor, double alpha) => Align(
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: widthFactor,
        child: Container(
          height: 5,
          decoration: BoxDecoration(
            color: tones.ink.withValues(alpha: alpha),
            borderRadius: BorderRadius.circular(2.5),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            height: 9,
            width: 38,
            decoration: BoxDecoration(
              gradient: preview.bubbleGradient,
              borderRadius: BorderRadius.circular(4.5),
            ),
          ),
        ),
        const SizedBox(height: 5),
        Row(
          children: [
            _dot(preview.accent, 5),
            const SizedBox(width: 5),
            Expanded(child: line(0.72, 0.6)),
          ],
        ),
        const SizedBox(height: 4),
        Padding(
          padding: const EdgeInsets.only(left: 10),
          child: line(0.5, 0.3),
        ),
      ],
    );
  }

  Widget _dot(Color color, double size) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return _card(
      context,
      Column(
        children: [
          _themeBlock(context),
          _hairline(context, indent: 6),
          _switchRow(
            context,
            icon: Icons.vibration_outlined,
            color: haptics ? cs.primary : null,
            title: '触感反馈',
            subtitle: '发送、删除等关键操作时轻微震动',
            value: haptics,
            onChanged: onHapticsChanged,
          ),
          if (showDesktopWidget) ...[
            _hairline(context, indent: 52),
            _entryRow(
              context,
              icon: Icons.dashboard_customize_outlined,
              color: cs.primary,
              title: '桌面小组件与后台',
              subtitle: widgetCount > 0
                  ? '任务流卡片、通知与保活设置'
                  : '添加桌面卡片、后台保活与诊断',
              trailing: widgetCount > 0
                  ? _statusPill(
                      context,
                      '已添加 $widgetCount 个',
                      color: cs.primary,
                      bg: cs.primary.withValues(alpha: 0.13),
                    )
                  : null,
              onTap: onOpenDesktopWidget,
            ),
          ],
        ],
      ),
    );
  }
}

/// 诊断与关于组:错误日志(带实时计数)+ 版本与更新(非 Web)
class _AboutCard extends StatelessWidget {
  final int errorCount;
  final VoidCallback onOpenLog;
  final bool showVersion;
  final bool verLoading;
  final _VersionInfo? ver;
  final VoidCallback onDownloadApk;
  const _AboutCard({
    required this.errorCount,
    required this.onOpenLog,
    required this.showVersion,
    required this.verLoading,
    required this.ver,
    required this.onDownloadApk,
  });

  Widget _versionRow(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final info = ver;
    final hasUpdate = info?.hasUpdate == true;
    final subtitle = verLoading
        ? '正在检查更新…'
        : info == null
        ? '无法获取版本信息'
        : info.latest == null
        ? '无法连接服务器检查更新'
        : hasUpdate
        ? 'v${info.current} → v${info.latest} 可用'
        : '已是最新版本';

    Widget? trailing;
    if (verLoading) {
      trailing = const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (hasUpdate) {
      trailing = FilledButton.tonal(
        onPressed: onDownloadApk,
        style: FilledButton.styleFrom(
          backgroundColor: cs.primaryContainer,
          foregroundColor: cs.onPrimaryContainer,
          side: BorderSide(color: cs.primary.withValues(alpha: 0.22)),
          minimumSize: const Size(0, 30),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: const Text(
          '下载',
          style: TextStyle(fontSize: T.fsMicro, fontWeight: FontWeight.w600),
        ),
      );
    } else if (info != null) {
      trailing = Text(
        'v${info.current}',
        style: TextStyle(
          fontSize: T.fsMicro,
          height: 1.3,
          color: cs.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      child: Row(
        children: [
          _iconBox(
            context,
            Icons.system_update_alt_outlined,
            color: hasUpdate ? cs.primary : null,
          ),
          const SizedBox(width: 12),
          _settingsLead('版本与更新', subtitle, cs),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing,
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final p = context.palette;
    final hasErr = errorCount > 0;
    return _card(
      context,
      Column(
        children: [
          _entryRow(
            context,
            icon: Icons.report_outlined,
            color: hasErr ? p.danger : null,
            title: '错误日志',
            subtitle: '连接中断与运行时报错记录',
            trailing: hasErr
                ? _statusPill(
                    context,
                    '$errorCount 条',
                    color: p.dangerText,
                    bg: p.danger.withValues(alpha: 0.14),
                  )
                : Text(
                    '正常',
                    style: TextStyle(
                      fontSize: T.fsMicro,
                      height: 1.3,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
            onTap: onOpenLog,
          ),
          if (showVersion) ...[
            _hairline(context, indent: 52),
            _versionRow(context),
          ],
        ],
      ),
    );
  }
}
