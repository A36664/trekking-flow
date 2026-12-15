import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../core/app_controller.dart';
import '../../core/geo/geo_models.dart';
import '../../core/transport/meshtastic_transport.dart';

class JoinScreen extends StatefulWidget {
  const JoinScreen({super.key, required this.controller});

  final TrekAppController controller;

  @override
  State<JoinScreen> createState() => _JoinScreenState();
}

class _JoinScreenState extends State<JoinScreen> {
  late final TextEditingController _nameController;
  final TextEditingController _tripCodeController = TextEditingController(text: 'TN-1412');

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.controller.identity.displayName);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _tripCodeController.dispose();
    super.dispose();
  }

  Future<void> _openLeaderQrDialog() async {
    await widget.controller.updateProfile(
      _nameController.text,
      MemberRole.lead,
    );
    final pack = await widget.controller.createTripAsLeader(
      tripCode: _tripCodeController.text,
      tripName: widget.controller.track.name,
    );
    if (!mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Mã QR vào đoàn (Offline)',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              Container(
                width: 234,
                height: 234,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: QrImageView(
                  data: pack.qrString,
                  version: QrVersions.auto,
                  size: 210,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Đoàn: ${pack.tripCode} · ${pack.track.name}',
                style: const TextStyle(fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                'Kích thước: ${pack.byteLength} bytes (${pack.simplifiedPointCount} điểm GPX)',
                style: Theme.of(ctx).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    child: const Text('Đóng'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      widget.controller.setTab(1);
                    },
                    child: const Text('Mở bản đồ'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openLoraPickerDialog() async {
    var scanning = true;
    var nodes = <MeshtasticDeviceSummary>[];
    String? errMsg;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          if (scanning && nodes.isEmpty && errMsg == null) {
            widget.controller.scanMeshtasticNodes().then((found) {
              if (!ctx.mounted) return;
              setModalState(() {
                scanning = false;
                nodes = found;
              });
            }).catchError((Object e) {
              if (!ctx.mounted) return;
              setModalState(() {
                scanning = false;
                errMsg = '$e';
              });
            });
          }

          return Dialog(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Chọn thiết bị LoRa Meshtastic',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 8),
                  if (scanning)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (errMsg != null)
                    Text('Lỗi quét BLE: $errMsg', style: const TextStyle(color: Colors.red))
                  else if (nodes.isEmpty)
                    const Text(
                      'Không thấy node Meshtastic nào ở gần.\nHãy bật nguồn thiết bị LoRa (T1000-E / Heltec V3) và bật Bluetooth.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    )
                  else
                    for (final n in nodes)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.router),
                        title: Text(n.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('RSSI ${n.rssi} dBm'),
                        onTap: () async {
                          await widget.controller.connectMeshtasticNode(n.id, n.name);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                      ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Đóng'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openWifiShareDialog() async {
    final urlCtrl = TextEditingController(text: 'http://192.168.43.1:8787');
    var downloading = false;
    String? modalError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final ctrl = widget.controller;
          return Dialog(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Chia sẻ bản đồ & GPX qua Wi-Fi cục bộ',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Bật Điểm phát Wi-Fi trên máy Leader (không cần 4G) để cả đoàn tải bản đồ .mbtiles + GPX.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                  const SizedBox(height: 12),
                  if (!ctrl.isShareServerRunning)
                    FilledButton.icon(
                      onPressed: () async {
                        await ctrl.startLocalWifiShare();
                        if (ctx.mounted) setModalState(() {});
                      },
                      icon: const Icon(Icons.wifi_tethering),
                      label: const Text('Phát Wi-Fi chia sẻ từ máy này'),
                    )
                  else ...[
                    if (ctrl.shareServerQr != null)
                      Center(
                        child: Container(
                          width: 170,
                          height: 170,
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: QrImageView(
                            data: ctrl.shareServerQr!,
                            version: QrVersions.auto,
                            size: 154,
                          ),
                        ),
                      ),
                    const SizedBox(height: 8),
                    SelectableText(
                      ctrl.shareServerUrl ?? '',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () async {
                        await ctrl.stopLocalWifiShare();
                        if (ctx.mounted) setModalState(() {});
                      },
                      child: const Text('Tắt phát Wi-Fi'),
                    ),
                  ],
                  const Divider(height: 22),
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Hoặc nhập địa chỉ từ máy Leader',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  if (modalError != null) ...[
                    const SizedBox(height: 6),
                    Text(modalError!, style: const TextStyle(color: Colors.red, fontSize: 11)),
                  ],
                  const SizedBox(height: 8),
                  if (downloading)
                    LinearProgressIndicator(value: ctrl.wifiDownloadProgress)
                  else
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        setModalState(() {
                          downloading = true;
                          modalError = null;
                        });
                        try {
                          await ctrl.downloadPackFromLocalWifi(urlCtrl.text);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        } catch (e) {
                          if (ctx.mounted) {
                            setModalState(() {
                              downloading = false;
                              modalError = 'Không kết nối được: $e';
                            });
                          }
                        }
                      },
                      icon: const Icon(Icons.download),
                      label: const Text('Tải gói offline từ Leader'),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Đóng'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    urlCtrl.dispose();
  }

  Future<void> _openDiagnosticsDialog() async {
    final items = await widget.controller.runPreTripDiagnostics();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Chẩn đoán trước chuyến đi',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              for (final item in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        item.ok ? Icons.check_circle : Icons.warning_amber_rounded,
                        size: 18,
                        color: item.ok ? const Color(0xFF10B981) : const Color(0xFFF59E0B),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(item.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                            Text(item.detail, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Đã hiểu'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openQrScannerDialog() async {
    final manualCtrl = TextEditingController(
      text: widget.controller.leaderQrPack?.qrString ?? '',
    );
    var handled = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.of(ctx).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Quét QR từ máy Leader',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 220,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: MobileScanner(
                    onDetect: (capture) async {
                      if (handled) return;
                      final code = capture.barcodes.firstOrNull?.rawValue;
                      if (code == null) return;
                      if (code.startsWith('TF1:')) {
                        handled = true;
                        await widget.controller.joinTripFromQr(code);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        widget.controller.setTab(1);
                      } else if (code.startsWith('TFW1:')) {
                        handled = true;
                        await widget.controller.downloadPackFromLocalWifi(code);
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        widget.controller.setTab(1);
                      }
                    },
                    errorBuilder: (ctx, err) => Container(
                      color: Colors.black87,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(16),
                      child: const Text(
                        'Camera không khả dụng trên thiết bị này.\nBạn có thể dán mã QR đoàn bên dưới để vào đoàn.',
                        style: TextStyle(color: Colors.white70),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: manualCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Hoặc dán chuỗi QR (TF1:...)',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: () async {
                  final raw = manualCtrl.text.trim();
                  if (raw.isEmpty) return;
                  try {
                    await widget.controller.joinTripFromQr(raw);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                    widget.controller.setTab(1);
                  } catch (e) {
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        SnackBar(content: Text('Mã QR không hợp lệ: $e')),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.check),
                label: const Text('Xác nhận vào đoàn'),
              ),
            ],
          ),
        ),
      ),
    );
    manualCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final id = ctrl.identity;

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // 1. Thẻ xác thực cục bộ theo máy (không login)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(Icons.smartphone, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ID máy: ${id.deviceId}',
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                      ),
                      const Text(
                        'Xác thực cục bộ · Không cần đăng nhập',
                        style: TextStyle(fontSize: 11, color: Colors.grey),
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
                    'Offline OK',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF10B981),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),

        const Text(
          'Chuẩn bị vào rừng',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        const Text(
          'Thiết lập 1 lần trước khi mất sóng · Lưu trực tiếp trên máy',
          style: TextStyle(fontSize: 12, color: Colors.grey),
        ),
        const SizedBox(height: 12),

        // 2. Nhập tên & chọn vai trò
        TextField(
          controller: _nameController,
          decoration: const InputDecoration(
            labelText: 'Tên hiển thị (ngắn gọn)',
            border: OutlineInputBorder(),
          ),
          onChanged: (val) => ctrl.updateProfile(val, id.role),
        ),
        const SizedBox(height: 10),
        const Text(
          'VAI TRÒ TRONG ĐOÀN',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.grey),
        ),
        const SizedBox(height: 6),
        Row(
          children: MemberRole.values.map((role) {
            final selected = id.role == role;
            return Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: role == MemberRole.sweep ? 0 : 6),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: selected ? Theme.of(context).colorScheme.primary : null,
                    foregroundColor: selected ? Colors.white : null,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: () => ctrl.updateProfile(_nameController.text, role),
                  child: Text(
                    role.labelVi,
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),

        // 3. Quét QR hoặc Tạo đoàn (Leader)
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: _openQrScannerDialog,
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Quét QR từ máy Leader', style: TextStyle(fontWeight: FontWeight.w700)),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
          onPressed: _openLeaderQrDialog,
          icon: const Icon(Icons.qr_code_2),
          label: Text('Tạo đoàn ${ctrl.session.tripCode} & Hiện QR'),
        ),

        if (ctrl.statusMessage != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF10B981).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFF10B981)),
            ),
            child: Text(
              ctrl.statusMessage!,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
          ),
        ],
        const SizedBox(height: 12),

        // 4. Kiểm tra sẵn sàng Offline + Bật GPS/La bàn thật & Chạy nền
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'CẢM BIẾN THẬT & CHẠY NỀN',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.grey),
                    ),
                    Switch.adaptive(
                      key: const Key('realTelemetrySwitch'),
                      value: ctrl.useRealTelemetry,
                      onChanged: (v) => ctrl.toggleRealTelemetry(v),
                    ),
                  ],
                ),
                _ReadyRow(
                  icon: Icons.satellite_alt,
                  label: ctrl.useRealTelemetry ? 'GPS thật + Foreground Service' : 'GPS thiết bị (đang giả lập)',
                  badge: ctrl.lastRealGps != null
                      ? '±${ctrl.lastRealGps!.accuracyM.round()}m · ${ctrl.lastRealGps!.elev}m'
                      : (ctrl.useRealTelemetry ? 'Đang bắt GPS...' : 'Mô phỏng'),
                ),
                const SizedBox(height: 6),
                _ReadyRow(
                  icon: Icons.explore,
                  label: 'La bàn & Pin máy',
                  badge:
                      '${ctrl.deviceHeadingDeg != null ? '${ctrl.deviceHeadingDeg!.round()}°' : '--°'} · ${ctrl.realBatteryPct ?? ctrl.selfMember?.batteryPct ?? 100}%',
                ),
                const SizedBox(height: 6),
                _ReadyRow(
                  icon: Icons.route,
                  label: 'Track GPX: ${ctrl.track.name}',
                  badge: '${ctrl.track.totalDistM}m',
                ),
                const SizedBox(height: 6),
                _ReadyRow(
                  icon: Icons.map_outlined,
                  label: 'Bản đồ nền offline',
                  badge: ctrl.mbtilesArchive != null
                      ? '${ctrl.mbtilesArchive!.metadata.name} (${(ctrl.mbtilesArchive!.fileSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB)'
                      : (ctrl.localTilesDir != null ? 'Thư mục tile' : 'Lưới tọa độ'),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          try {
                            await ctrl.importOfflineFileFromPicker();
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Lỗi nạp file: $e')),
                              );
                            }
                          }
                        },
                        icon: const Icon(Icons.folder_open, size: 16),
                        label: const Text('Nạp .GPX/.MBTiles', style: TextStyle(fontSize: 11)),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _openWifiShareDialog,
                        icon: const Icon(Icons.wifi_tethering, size: 16),
                        label: const Text('Chia sẻ Wi-Fi', style: TextStyle(fontSize: 11)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const Key('diagnosticsButton'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(38)),
                  onPressed: _openDiagnosticsDialog,
                  icon: const Icon(Icons.fact_check_outlined, size: 16),
                  label: const Text('Chẩn đoán sẵn sàng trước chuyến đi', style: TextStyle(fontSize: 12)),
                ),
                if (ctrl.lastBroadcastReason != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Adaptive Polling: phát gói gần nhất (${ctrl.lastBroadcastReason})',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
                if (ctrl.permissionStatus != null && !ctrl.permissionStatus!.batteryOptimizationIgnored) ...[
                  const SizedBox(height: 6),
                  const Text(
                    '⚠ Khuyên tắt "Tối ưu hóa pin" trong cài đặt máy để không bị ngắt GPS khi tắt màn hình.',
                    style: TextStyle(fontSize: 11, color: Color(0xFFF59E0B), fontWeight: FontWeight.w600),
                  ),
                ],
                const SizedBox(height: 10),
                const Text(
                  'KÊNH TRUYỀN OFFLINE (MESH)',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.grey),
                ),
                const SizedBox(height: 6),
                Row(
                  children: TransportMode.values.map((mode) {
                    final selected = ctrl.transportMode == mode;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: mode == TransportMode.loraMeshtastic ? 0 : 4),
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            backgroundColor: selected ? Theme.of(context).colorScheme.primary : null,
                            foregroundColor: selected ? Colors.white : null,
                            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: () => ctrl.setTransportMode(mode),
                          child: Text(
                            mode.labelVi,
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                if (ctrl.transportMode == TransportMode.loraMeshtastic) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _openLoraPickerDialog,
                    icon: const Icon(Icons.bluetooth_searching, size: 18),
                    label: Text(
                      ctrl.isLoraConnected
                          ? 'Đã nối LoRa: ${ctrl.loraDeviceName ?? 'Meshtastic'}'
                          : 'Quét & kết nối cục LoRa Meshtastic',
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: ctrl.selfMemberId,
                  decoration: const InputDecoration(
                    labelText: 'Đang mô phỏng góc nhìn máy số',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('#1 Hùng · Leader')),
                    DropdownMenuItem(value: 8, child: Text('#8 Tuấn · Thành viên giữa đoàn')),
                    DropdownMenuItem(value: 11, child: Text('#11 Nam · Thành viên')),
                    DropdownMenuItem(value: 12, child: Text('#12 Lan · Thành viên')),
                    DropdownMenuItem(value: 16, child: Text('#16 Đạt · Chốt đoàn')),
                  ],
                  onChanged: (v) {
                    if (v != null) ctrl.setSelfMemberId(v);
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ReadyRow extends StatelessWidget {
  const _ReadyRow({
    required this.icon,
    required this.label,
    required this.badge,
  });

  final IconData icon;
  final String label;
  final String badge;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16, color: Colors.grey),
        const SizedBox(width: 6),
        Expanded(
          child: Text(label, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: const Color(0xFF10B981).withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            badge,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: Color(0xFF10B981),
            ),
          ),
        ),
      ],
    );
  }
}
