import 'package:flutter/material.dart';

const Color _accent = Color(0xFF2563EB);

class HomeScreen extends StatelessWidget {
  final bool nativeReady;
  final bool clipboardFullResolution;
  final ValueChanged<bool> onClipboardFullResolutionChanged;
  final ValueChanged<String> onCapture;
  final VoidCallback onHide;
  final VoidCallback onUnpinAll;

  const HomeScreen({
    super.key,
    required this.nativeReady,
    required this.clipboardFullResolution,
    required this.onClipboardFullResolutionChanged,
    required this.onCapture,
    required this.onHide,
    required this.onUnpinAll,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF6F8FC),
      body: Column(
        children: [
          Container(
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
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.5)),
                      ),
                      child: const Icon(Icons.crop_free,
                          color: Colors.white, size: 22),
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
                            style: TextStyle(
                                color: Colors.white70, fontSize: 11)),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 5),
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
                        style: const TextStyle(
                            color: Colors.white, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(18),
              children: [
                const Text('开始截图',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF334155))),
                const SizedBox(height: 12),
                _ActionCard(
                  icon: Icons.crop_free,
                  color: _accent,
                  title: '区域截图',
                  subtitle: '冻结屏幕后自由拖动框选',
                  hotkey: 'Ctrl + Shift + A',
                  onTap: () => onCapture('region'),
                ),
                const SizedBox(height: 10),
                _ActionCard(
                  icon: Icons.window_outlined,
                  color: const Color(0xFF7C3AED),
                  title: '窗口截图',
                  subtitle: '自动识别鼠标所在窗口边界',
                  hotkey: 'Ctrl + Shift + W',
                  onTap: () => onCapture('window'),
                ),
                const SizedBox(height: 10),
                _ActionCard(
                  icon: Icons.fullscreen,
                  color: const Color(0xFF0891B2),
                  title: '全屏截图',
                  subtitle: '一次捕获整个虚拟桌面（多显示器）',
                  hotkey: 'Ctrl + Shift + S',
                  onTap: () => onCapture('full'),
                ),
                const SizedBox(height: 20),
                const Text('复制设置',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF334155))),
                const SizedBox(height: 10),
                Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  child: SwitchListTile(
                    value: clipboardFullResolution,
                    onChanged: onClipboardFullResolutionChanged,
                    secondary: const Icon(Icons.high_quality,
                        color: _accent, size: 20),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 4),
                    title: const Text('剪贴板保留原始分辨率',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                    subtitle: const Text(
                      '高 DPI 下不缩小、写入 DPI 信息，粘贴文字更清晰；'
                      '若粘贴后图片偏大，关闭此项改为按屏幕尺寸复制',
                      style: TextStyle(fontSize: 10.5, color: Color(0xFF64748B)),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                const Text('功能',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF334155))),
                const SizedBox(height: 10),
                Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  child: const Padding(
                    padding: EdgeInsets.all(14),
                    child: Column(
                      children: [
                        _FeatureRow(Icons.copy, '复制到剪切板',
                            '无损 PNG + DIB 位图，附带 DPI 信息，高清粘贴'),
                        Divider(height: 16),
                        _FeatureRow(Icons.push_pin_outlined, '置顶悬浮',
                            '原生分层窗口，可拖动 / 滚轮缩放 / 右键菜单'),
                        Divider(height: 16),
                        _FeatureRow(Icons.brush, '文字与线框标注',
                            '文字、矩形、直线、箭头、画笔、撤销重做'),
                        Divider(height: 16),
                        _FeatureRow(Icons.save_outlined, '保存 PNG',
                            '输出到 图片 / Sunshot 目录（逻辑尺寸）'),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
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
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFFE2E8F0))),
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
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style: const TextStyle(
                            fontSize: 11, color: Color(0xFF64748B))),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(hotkey,
                    style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xFF475569),
                        fontFeatures: [FontFeature.tabularFigures()])),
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
        Icon(icon, size: 17, color: _accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600)),
              Text(subtitle,
                  style: const TextStyle(
                      fontSize: 10.5, color: Color(0xFF64748B))),
            ],
          ),
        ),
      ],
    );
  }
}
