import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'hotkey_recorder.dart';
import 'hotkeys.dart';
import 'settings.dart';
import 'ui_policy.dart';

class HomeScreen extends StatelessWidget {
  final bool nativeReady;
  final AppSettings settings;
  /// Live virtual-desktop metrics. Refreshed whenever Windows changes the
  /// resolution, a monitor is added or the DPI scaling is adjusted.
  final DisplaySnapshot display;
  /// True when Windows currently asks apps to use a dark theme.
  final bool systemIsDark;
  final ValueChanged<AppSettings> onSettingsChanged;
  final ValueChanged<String> onCapture;
  final VoidCallback onHide;
  final VoidCallback onUnpinAll;

  const HomeScreen({
    super.key,
    required this.nativeReady,
    required this.settings,
    required this.display,
    required this.systemIsDark,
    required this.onSettingsChanged,
    required this.onCapture,
    required this.onHide,
    required this.onUnpinAll,
  });

  Future<void> _recordHotkey(BuildContext context, int index) async {
    final binding = await showHotkeyRecorder(
      context,
      title: hotkeyActionNames[index],
      current: settings.hotkeys[index].label,
    );
    if (binding == null) return;
    _replaceHotkey(index, binding);
  }

  void _replaceHotkey(int index, HotkeyBinding binding) {
    final list = List<HotkeyBinding>.of(settings.hotkeys);
    list[index] = binding;
    onSettingsChanged(settings.copyWith(hotkeys: list));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.ssBackground,
      body: Column(
        children: [
          _buildHeader(context),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                _SectionTitle('开始截图'),
                const SizedBox(height: 12),
                _ActionCard(
                  icon: Icons.crop_free,
                  color: const Color(0xFF2563EB),
                  title: '区域截图',
                  subtitle: '冻结屏幕后自由拖动框选',
                  hotkey: settings.hotkeys[0].label,
                  onTap: () => onCapture('region'),
                ),
                const SizedBox(height: 10),
                _ActionCard(
                  icon: Icons.window_outlined,
                  color: const Color(0xFF7C3AED),
                  title: '窗口截图',
                  subtitle: '自动识别鼠标所在窗口边界',
                  hotkey: settings.hotkeys[1].label,
                  onTap: () => onCapture('window'),
                ),
                const SizedBox(height: 10),
                _ActionCard(
                  icon: Icons.fullscreen,
                  color: const Color(0xFF0891B2),
                  title: '全屏截图',
                  subtitle: '一次捕获整个虚拟桌面（多显示器）',
                  hotkey: settings.hotkeys[2].label,
                  onTap: () => onCapture('full'),
                ),
                const SizedBox(height: 20),
                _SectionTitle('常规设置'),
                const SizedBox(height: 10),
                _SettingsCard(children: [
                  SwitchListTile(
                    value: settings.startMinimized,
                    onChanged: (v) => onSettingsChanged(
                        settings.copyWith(startMinimized: v)),
                    secondary: Icon(Icons.minimize,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('启动时最小化到托盘',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '启动后不弹出主窗口，只在托盘常驻；左键图标可随时打开',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.launchAtStartup,
                    onChanged: nativeReady
                        ? (v) => onSettingsChanged(
                            settings.copyWith(launchAtStartup: v))
                        : null,
                    secondary: Icon(Icons.power_settings_new,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('开机自动启动',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '登录 Windows 后自动在托盘启动；写入当前用户启动项，无需管理员权限。'
                      '便携版移动目录后启动一次会自动更新路径，关闭开关即移除',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.copyClosesWindow,
                    onChanged: (v) => onSettingsChanged(
                        settings.copyWith(copyClosesWindow: v)),
                    secondary: Icon(Icons.content_paste_go,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('复制后自动关闭浮层',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '点「复制」或按 Enter 后立即关闭截图窗口并回到托盘',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.autoCopyToClipboard,
                    onChanged: (v) => onSettingsChanged(
                        settings.copyWith(autoCopyToClipboard: v)),
                    secondary: Icon(Icons.auto_awesome,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('框选完成自动复制到剪贴板',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '选区一确认就写入剪贴板，无需再按 Enter；浮层保留，可继续标注 / 置顶 / 保存',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.clipboardFullResolution,
                    onChanged: (v) => onSettingsChanged(
                        settings.copyWith(clipboardFullResolution: v)),
                    secondary: Icon(Icons.high_quality,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('剪贴板保留原始分辨率',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '高 DPI 下不缩小、写入 DPI 信息，粘贴文字更清晰；'
                      '若粘贴后图片偏大，关闭此项改为按屏幕尺寸复制',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.magnifier,
                    onChanged: (v) =>
                        onSettingsChanged(settings.copyWith(magnifier: v)),
                    secondary:
                        Icon(Icons.zoom_in, color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('区域截图显示放大镜',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '鼠标移动时放大屏幕像素，十字准星定位，'
                      '并显示坐标、RGB 色值与选区尺寸',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Divider(height: 1, indent: 14, endIndent: 14),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.folder_outlined,
                            size: 14, color: context.ssFaint),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            '配置文件：${AppSettings.settingsFile().path}'
                            '${AppSettings.isPortable ? '（便携模式）' : ''}',
                            style: TextStyle(
                                fontSize: 10, color: context.ssFaint),
                          ),
                        ),
                      ],
                    ),
                  ),
                ]),
                const SizedBox(height: 20),
                _SectionTitle('外观与显示'),
                const SizedBox(height: 10),
                _buildAppearanceCard(context),
                const SizedBox(height: 20),
                _SectionTitle('自定义快捷键'),
                const SizedBox(height: 10),
                _SettingsCard(children: [
                  for (var i = 0; i < hotkeyActionNames.length; i++) ...[
                    _HotkeyRow(
                      action: hotkeyActionNames[i],
                      label: settings.hotkeys[i].label,
                      enabled: settings.hotkeys[i].enabled,
                      onRecord: () => _recordHotkey(context, i),
                      onClear: () =>
                          _replaceHotkey(i, HotkeyBinding.disabled),
                    ),
                    if (i < hotkeyActionNames.length - 1)
                      Divider(height: 1, indent: 14, endIndent: 14),
                  ],
                  Divider(height: 1, indent: 14, endIndent: 14),
                  SwitchListTile(
                    value: settings.printScreenHotkey,
                    onChanged: (v) => onSettingsChanged(
                        settings.copyWith(printScreenHotkey: v)),
                    secondary: Icon(Icons.keyboard,
                        color: context.ssAccent, size: 20),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                    title: Text('PrintScreen 触发区域截图',
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      '系统「截图工具」可能已占用该键，占用时会提示',
                      style: TextStyle(fontSize: 10.5, color: context.ssMuted),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '点击热键按钮后直接按下组合键，至少带一个 Ctrl / Alt / Shift / Win；'
                            'Print Screen 需在录制框里选择修饰键组合。设置立即生效并保存到本机。',
                            style: TextStyle(
                                fontSize: 10, color: context.ssFaint),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => onSettingsChanged(settings.copyWith(
                            hotkeys: HotkeyBinding.defaults,
                            printScreenHotkey: true,
                          )),
                          icon: const Icon(Icons.restore, size: 14),
                          label: const Text('恢复默认',
                              style: TextStyle(fontSize: 11)),
                        ),
                      ],
                    ),
                  ),
                ]),
                const SizedBox(height: 20),
                _SectionTitle('功能'),
                const SizedBox(height: 10),
                _buildFeatureCard(context),
              ],
            ),
          ),
          _buildFooter(context),
        ],
      ),
    );
  }

  Widget _buildAppearanceCard(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return _SettingsCard(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 6),
        child: Row(
          children: [
            Icon(Icons.palette_outlined, color: context.ssAccent, size: 18),
            const SizedBox(width: 10),
            Text('界面主题',
                style: TextStyle(
                    color: context.ssText,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<AppThemeMode>(
            segments: const [
              ButtonSegment<AppThemeMode>(
                  value: AppThemeMode.system,
                  label: Text('跟随 Windows', style: TextStyle(fontSize: 10.5))),
              ButtonSegment<AppThemeMode>(
                  value: AppThemeMode.light,
                  label: Text('浅色', style: TextStyle(fontSize: 10.5))),
              ButtonSegment<AppThemeMode>(
                  value: AppThemeMode.dark,
                  label: Text('深色', style: TextStyle(fontSize: 10.5))),
            ],
            selected: <AppThemeMode>{settings.themeMode},
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              side: BorderSide(color: context.ssBorder),
            ),
            onSelectionChanged: (selection) => onSettingsChanged(
                settings.copyWith(themeMode: selection.first)),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        child: Text(
          '当前 Windows 主题：${systemIsDark ? '深色' : '浅色'}；'
          '选择「跟随 Windows」后切换系统主题会立即生效，无需重启。',
          style: TextStyle(fontSize: 10.5, color: context.ssMuted),
        ),
      ),
      Divider(height: 1, indent: 14, endIndent: 14),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        child: Row(
          children: [
            Icon(Icons.monitor_outlined, color: context.ssAccent, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('虚拟桌面 ${display.resolutionLabel}',
                      style: TextStyle(
                          color: context.ssText,
                          fontSize: 12,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 3),
                  Text(
                    '缩放 ${display.scaleLabel} · ${display.dpiLabel} · '
                    '渲染 DPR ${dpr.toStringAsFixed(2)}× · 实时适配',
                    style:
                        TextStyle(fontSize: 10.5, color: context.ssMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        child: Text(
          '修改分辨率、DPI 缩放或插拔显示器后会自动重新测量；'
          '正在截图时会用新尺寸重新冻结画面。',
          style: TextStyle(fontSize: 10.5, color: context.ssFaint),
        ),
      ),
    ]);
  }

  Widget _buildFeatureCard(BuildContext context) {
    return _SettingsCard(children: [
      Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            _FeatureRow(Icons.copy, '复制到剪切板',
                '无损 PNG + DIB 位图，附带 DPI 信息，高清粘贴'),
            Divider(height: 16, color: context.ssBorder),
            _FeatureRow(Icons.bolt, '自动复制到剪贴板',
                '可在「常规设置」开启，框选完成即写入，无需按 Enter'),
            Divider(height: 16, color: context.ssBorder),
            _FeatureRow(Icons.push_pin_outlined, '置顶悬浮',
                '浅蓝边框、单实例托盘，可拖动 / 滚轮缩放 / 右键菜单'),
            Divider(height: 16, color: context.ssBorder),
            _FeatureRow(Icons.brush, '文字与线框标注',
                '直接在选区里标注，不打开新窗口；文字、矩形、箭头、画笔'),
            Divider(height: 16, color: context.ssBorder),
            _FeatureRow(Icons.zoom_in, '像素放大镜',
                '跟随鼠标放大屏幕，十字准星与取色信息'),
            Divider(height: 16, color: context.ssBorder),
            _FeatureRow(Icons.save_outlined, '保存 PNG',
                '输出到 图片 / Sunshot 目录（逻辑尺寸）'),
          ],
        ),
      ),
    ]);
  }

  Widget _buildHeader(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF2563EB), Color(0xFF4F8DF7)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                  border:
                      Border.all(color: Colors.white.withValues(alpha: 0.5)),
                ),
                child:
                    const Icon(Icons.crop_free, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 12),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Sunshot',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w800)),
                  Text('Flutter + Rust · Windows 截图工具',
                      style: TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  nativeReady ? Icons.check_circle : Icons.error_outline,
                  size: 13,
                  color: nativeReady ? Colors.white : Colors.orangeAccent,
                ),
                const SizedBox(width: 6),
                Text(
                  nativeReady ? '托盘常驻中 · 原生引擎已就绪' : '原生动态库加载失败',
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
      decoration: BoxDecoration(
        color: context.ssSurface,
        border: Border(top: BorderSide(color: context.ssBorder)),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: onUnpinAll,
              icon: const Icon(Icons.layers_clear, size: 16),
              label: const Text('关闭全部置顶'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              onPressed: onHide,
              icon: const Icon(Icons.keyboard_arrow_down, size: 16),
              label: const Text('隐藏到托盘'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) => Text(
        text,
        style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: context.ssSection),
      );
}

class _SettingsCard extends StatelessWidget {
  final List<Widget> children;
  const _SettingsCard({required this.children});

  @override
  Widget build(BuildContext context) => Card(
        elevation: 0,
        color: context.ssSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: context.ssBorder),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      );
}

class _HotkeyRow extends StatelessWidget {
  final String action;
  final String label;
  final bool enabled;
  final VoidCallback onRecord;
  final VoidCallback onClear;

  const _HotkeyRow({
    required this.action,
    required this.label,
    required this.enabled,
    required this.onRecord,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: [
          Icon(Icons.keyboard_command_key, color: context.ssAccent, size: 18),
          const SizedBox(width: 10),
          SizedBox(
            width: 76,
            child: Text(action,
                style: TextStyle(
                    color: context.ssText,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
          ),
          const Spacer(),
          OutlinedButton(
            onPressed: onRecord,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              side: BorderSide(color: context.ssBorder),
              textStyle: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()]),
            ),
            child: Text(label),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: '清除该快捷键',
            onPressed: enabled ? onClear : null,
            icon: const Icon(Icons.close, size: 16),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final String hotkey;
  final VoidCallback onTap;

  const _ActionCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.hotkey,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Card(
        elevation: 0,
        color: context.ssSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: context.ssBorder)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            color: context.ssText,
                            fontSize: 14,
                            fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style: TextStyle(
                            fontSize: 11, color: context.ssMuted)),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: context.ssChip,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(hotkey,
                    style: TextStyle(
                        fontSize: 10,
                        color: context.ssChipText,
                        fontFeatures: const [FontFeature.tabularFigures()])),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _FeatureRow(this.icon, this.title, this.subtitle);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 17, color: context.ssAccent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: TextStyle(
                      color: context.ssText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
              Text(subtitle,
                  style:
                      TextStyle(fontSize: 10.5, color: context.ssMuted)),
            ],
          ),
        ),
      ],
    );
  }
}
