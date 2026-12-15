import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/app_controller.dart';
import '../../core/geo/geo_models.dart';

class AlertScreen extends StatefulWidget {
  const AlertScreen({super.key, required this.controller});

  final TrekAppController controller;

  @override
  State<AlertScreen> createState() => _AlertScreenState();
}

class _AlertScreenState extends State<AlertScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _holdCtrl;
  int _selectedQuickSignal = AlertCode.needHelp;

  @override
  void initState() {
    super.initState();
    _holdCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          HapticFeedback.heavyImpact();
          widget.controller.triggerAlert(AlertCode.sos);
          _holdCtrl.reset();
        }
      });
  }

  @override
  void dispose() {
    _holdCtrl.dispose();
    super.dispose();
  }

  void _sendQuick(int code) {
    setState(() => _selectedQuickSignal = code);
    HapticFeedback.mediumImpact();
    widget.controller.triggerAlert(code);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final alert = ctrl.activeAlert;
    final isSosActive = alert?.packet.alertCode == AlertCode.sos;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Phát cảnh báo', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  Text(
                    'Tự động định tuyến tới Người gần nhất & Leader',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF10B981).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: const Color(0xFF10B981)),
              ),
              child: const Text(
                'Mesh 24B',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF10B981),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Nút giữ 2 giây phát SOS tránh bấm nhầm trong túi
        GestureDetector(
          key: const Key('sosHoldButton'),
          onTapDown: (_) => _holdCtrl.forward(from: 0),
          onTapUp: (_) {
            if (_holdCtrl.isAnimating) _holdCtrl.reset();
          },
          onTapCancel: () {
            if (_holdCtrl.isAnimating) _holdCtrl.reset();
          },
          child: AnimatedBuilder(
            animation: _holdCtrl,
            builder: (context, child) {
              return Container(
                height: 76,
                decoration: BoxDecoration(
                  color: isSosActive ? const Color(0xFF991B1B) : const Color(0xFFDC2626),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: isSosActive ? const Color(0xFFFCA5A5) : Colors.transparent,
                    width: 2,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  children: [
                    FractionallySizedBox(
                      widthFactor: _holdCtrl.value,
                      heightFactor: 1,
                      child: Container(color: Colors.white.withValues(alpha: 0.28)),
                    ),
                    Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isSosActive ? 'ĐÃ PHÁT SOS KHẨN CẤP' : 'GIỮ 2 GIÂY ĐỂ PHÁT SOS',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            isSosActive
                                ? 'Đang phát tọa độ & hú còi máy người gần nhất'
                                : 'Chấn thương, ngã, cần cứu hộ ngay (chống bấm nhầm)',
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),

        // 3 nút báo nhanh 1 chạm
        _QuickSignalCard(
          icon: Icons.favorite_border,
          color: const Color(0xFFF59E0B),
          title: 'Cần hỗ trợ / Đuối sức',
          subtitle: 'Báo người gần nhất quay lại + Leader biết',
          selected: _selectedQuickSignal == AlertCode.needHelp && alert != null,
          onTap: () => _sendQuick(AlertCode.needHelp),
        ),
        const SizedBox(height: 8),
        _QuickSignalCard(
          icon: Icons.explore_off_outlined,
          color: const Color(0xFFEF4444),
          title: 'Lạc dấu / Mất đường mòn',
          subtitle: 'Gửi tọa độ GPS hiện tại để dẫn về track GPX',
          selected: _selectedQuickSignal == AlertCode.lostTrail && alert != null,
          onTap: () => _sendQuick(AlertCode.lostTrail),
        ),
        const SizedBox(height: 8),
        _QuickSignalCard(
          icon: Icons.warning_amber_rounded,
          color: const Color(0xFF3B82F6),
          title: 'Đánh dấu nguy hiểm tại đây',
          subtitle: 'Ghim sạt lở, ong, vắt, suối xiết lên bản đồ đoàn',
          selected: _selectedQuickSignal == AlertCode.hazard && alert != null,
          onTap: () => _sendQuick(AlertCode.hazard),
        ),
        const SizedBox(height: 12),

        // Hộp xác nhận ACK khi offline
        if (alert != null) ...[
          Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: Color(0xFF10B981), width: 1.5),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.check_circle, color: Color(0xFF10B981), size: 18),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Đã phát gói 24B từ #${alert.packet.senderId} ${alert.senderName}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                            color: Color(0xFF10B981),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (alert.routing.nearest != null)
                    Text(
                      '• Người gần nhất (${alert.nearestAck ? '✓ Đã nhận ACK' : 'Đang gửi'}): '
                      '#${alert.routing.nearest!.responderId} ${alert.routing.nearest!.responderName} '
                      '(cách ${alert.routing.nearest!.straightDistM}m)',
                      style: const TextStyle(fontSize: 12),
                    ),
                  if (alert.routing.leader != null)
                    Text(
                      '• Leader (${alert.leaderAck ? '✓ Đã nhận ACK' : 'Đang gửi'}): '
                      '#${alert.routing.leader!.responderId} ${alert.routing.leader!.responderName} '
                      '(cách ${alert.routing.leader!.straightDistM}m)',
                      style: const TextStyle(fontSize: 12),
                    ),
                  if (ctrl.isRetryingAlert) ...[
                    const SizedBox(height: 4),
                    Text(
                      '↻ Đang gửi lại lần ${ctrl.alertRetrySends} · chờ ACK của Leader & người gần nhất',
                      style: const TextStyle(fontSize: 12, color: Color(0xFFF59E0B), fontWeight: FontWeight.w700),
                    ),
                  ],
                  const SizedBox(height: 6),
                  Text(
                    'HEX: ${alert.hex}',
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 10, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => ctrl.setTab(3),
                          icon: const Icon(Icons.explore, size: 16),
                          label: const Text('Mở màn hình T4'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: ctrl.clearAlertAndResetIncident,
                        child: const Text('Kết thúc'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ] else
          const Card(
            child: Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                'Khi phát cảnh báo, hệ thống tự tính người ở gần bạn nhất kèm Leader để gửi gói 24 bytes và hiển thị xác nhận ACK ngay tại đây.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
          ),
        const SizedBox(height: 12),
        _FieldLogCard(controller: ctrl),
      ],
    );
  }
}

/// Export the on-device journal (TX / RX / relay + RSSI, alerts, members) after a field test.
class _FieldLogCard extends StatefulWidget {
  const _FieldLogCard({required this.controller});

  final TrekAppController controller;

  @override
  State<_FieldLogCard> createState() => _FieldLogCardState();
}

class _FieldLogCardState extends State<_FieldLogCard> {
  bool _busy = false;

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      await widget.controller.exportFieldLog();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Không xuất được log: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Nhật ký thử nghiệm thực địa', style: TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            Text(
              'Đã ghi ${ctrl.sessionPacketCount} gói (gửi / nhận / relay kèm RSSI) trong phiên này. '
              'Xuất JSON sau chuyến đi để đo tầm BLE và kiểm tra ACK.',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('exportLogButton'),
                onPressed: _busy ? null : _export,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: const Text('Xuất log test (JSON)'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickSignalCard extends StatelessWidget {
  const _QuickSignalCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.12) : Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? color : Theme.of(context).dividerColor,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                  Text(subtitle, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
            ),
            if (selected) Icon(Icons.check_circle, color: color),
          ],
        ),
      ),
    );
  }
}
