import 'dart:math' as math;
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/app_controller.dart';
import '../../core/geo/geo_engine.dart';
import '../../core/geo/geo_models.dart';
import '../../core/storage/mbtiles_tile_provider.dart';

class RescueScreen extends StatelessWidget {
  const RescueScreen({super.key, required this.controller});

  final TrekAppController controller;

  @override
  Widget build(BuildContext context) {
    final alert = controller.activeAlert;

    if (alert == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.shield_outlined, size: 42, color: Color(0xFF10B981)),
                  const SizedBox(height: 10),
                  const Text(
                    'Đoàn đang an toàn',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Chưa có cảnh báo cần hỗ trợ. Khi có thành viên phát SOS, la bàn và khoảng cách cứu hộ offline sẽ hiện ngay tại đây.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: () {
                      controller.simulateGapIncident();
                      controller.triggerAlert(AlertCode.sos, fromMemberId: 12);
                    },
                    icon: const Icon(Icons.sos),
                    label: const Text('Thử nghiệm: Giả lập #12 Lan phát SOS'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final me = controller.selfMember;
    final victim = alert.routing.victim;
    final nearest = alert.routing.nearest;
    final leader = alert.routing.leader;

    // Tính trực tiếp hướng & khoảng cách từ máy mình (selfMember) tới nạn nhân
    final myDistM = me != null
        ? GeoEngine.haversineMeters(me.lat, me.lon, victim.lat, victim.lon).round()
        : (nearest?.straightDistM ?? 0);
    final myElevDiff = me != null ? (victim.elev - me.elev) : (nearest?.elevDiffM ?? 0);
    final myBearing = me != null
        ? GeoEngine.bearingDegrees(me.lat, me.lon, victim.lat, victim.lon).round()
        : (nearest?.bearingDeg ?? 0);
    final myDirVi = GeoEngine.cardinalDirectionVi(myBearing.toDouble());
    final relativeAngleDeg =
        controller.deviceHeadingDeg != null ? (myBearing - controller.deviceHeadingDeg!) : myBearing.toDouble();

    final isMeNearest = nearest != null && me != null && nearest.responderId == me.id;
    final headerSub = isMeNearest
        ? 'Bạn (#${me.id} ${me.name}) ở gần #${victim.id} nhất'
        : nearest != null
            ? 'Gần nhất: #${nearest.responderId} ${nearest.responderName} (${nearest.straightDistM}m)'
            : 'Đang định tuyến cứu hộ';

    final isLight = controller.sunlightMode;
    final mapCenter = LatLng(
      ((me?.lat ?? victim.lat) + victim.lat) / 2,
      ((me?.lon ?? victim.lon) + victim.lon) / 2,
    );

    return Column(
      children: [
        // Banner đỏ trên cùng
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          color: const Color(0xFF991B1B),
          child: Row(
            children: [
              const Icon(Icons.notifications_active, color: Colors.white),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'CẦN HỖ TRỢ · #${victim.id} ${victim.name}',
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14),
                    ),
                    Text(
                      headerSub,
                      style: const TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (controller.pingActive)
                const Chip(
                  label: Text('Đang kêu bíp!', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
        ),

        // Bản đồ thu nhỏ nối Bạn -> Nạn nhân
        Expanded(
          flex: 4,
          child: FlutterMap(
            options: MapOptions(
              initialCenter: mapCenter,
              initialZoom: 16.0,
              backgroundColor: isLight ? const Color(0xFFE8EFE6) : const Color(0xFF0F172A),
            ),
            children: [
              if (controller.mbtilesArchive != null && controller.mbtilesArchive!.metadata.isRaster)
                TileLayer(
                  tileProvider: MbtilesTileProvider(controller.mbtilesArchive!),
                  minZoom: controller.mbtilesArchive!.metadata.minZoom.toDouble(),
                  maxZoom: controller.mbtilesArchive!.metadata.maxZoom.toDouble(),
                )
              else if (controller.localTilesDir != null)
                TileLayer(
                  tileProvider: FileTileProvider(),
                  urlTemplate: '${controller.localTilesDir}/{z}/{x}/{y}.png',
                ),
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: controller.track.points.map((p) => LatLng(p.lat, p.lon)).toList(),
                    color: const Color(0xFF94A3B8).withValues(alpha: 0.4),
                    strokeWidth: 4,
                  ),
                  if (me != null)
                    Polyline(
                      points: [LatLng(me.lat, me.lon), LatLng(victim.lat, victim.lon)],
                      color: const Color(0xFFEF4444),
                      strokeWidth: 4,
                      pattern: StrokePattern.dashed(segments: const [6, 4]),
                    ),
                ],
              ),
              MarkerLayer(
                markers: [
                  if (me != null)
                    Marker(
                      point: LatLng(me.lat, me.lon),
                      width: 28,
                      height: 28,
                      child: _RescueDot(label: '${me.id}', color: const Color(0xFF2563EB)),
                    ),
                  Marker(
                    point: LatLng(victim.lat, victim.lon),
                    width: 30,
                    height: 30,
                    child: _RescueDot(label: '${victim.id}', color: const Color(0xFFDC2626)),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Bảng La bàn & hành động cứu hộ offline
        Expanded(
          flex: 6,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    _CompassDial(angleDeg: relativeAngleDeg),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'LA BÀN OFFLINE (KHÔNG CẦN MẠNG)',
                            style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: Colors.grey),
                          ),
                          Text(
                            'Đi hướng $myDirVi ($myBearing°)',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            'Pin nạn nhân: ${victim.batteryPct}% · Cập nhật ${victim.ageSec}s trước',
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _StatBox(value: '${myDistM}m', label: 'Khoảng cách'),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _StatBox(
                        value: '${myElevDiff >= 0 ? '+' : ''}${myElevDiff}m',
                        label: myElevDiff >= 0 ? 'Cao hơn bạn' : 'Thấp hơn bạn',
                        valueColor: const Color(0xFFF59E0B),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _StatBox(
                        value: leader != null ? '${leader.straightDistM}m' : '—',
                        label: 'Tới Leader',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                  onPressed: controller.markGoing,
                  icon: Icon(
                    alert.responderGoingId != null ? Icons.check_circle : Icons.directions_walk,
                  ),
                  label: Text(
                    alert.responderGoingId != null
                        ? 'Đã báo #${alert.responderGoingId} đang tới hỗ trợ'
                        : 'Tôi đang tới hỗ trợ #${victim.id} ${victim.name}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: controller.togglePingVictim,
                        icon: const Icon(Icons.volume_up_outlined, size: 18),
                        label: Text(controller.pingActive ? 'Tắt kêu máy' : 'Kêu máy'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: controller.clearAlertAndResetIncident,
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Đã gặp nhau'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _RescueDot extends StatelessWidget {
  const _RescueDot({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white, width: 2),
      ),
      child: Text(
        label,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 11),
      ),
    );
  }
}

class _StatBox extends StatelessWidget {
  const _StatBox({required this.value, required this.label, this.valueColor});

  final String value;
  final String label;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: valueColor),
            ),
            Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}

class _CompassDial extends StatelessWidget {
  const _CompassDial({required this.angleDeg});

  final double angleDeg;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 66,
      height: 66,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Theme.of(context).colorScheme.surface,
        border: Border.all(color: Theme.of(context).dividerColor, width: 2),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          const Positioned(
            top: 3,
            child: Text('B', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Colors.grey)),
          ),
          Transform.rotate(
            angle: angleDeg * math.pi / 180.0,
            child: const Icon(Icons.navigation, color: Color(0xFFEF4444), size: 30),
          ),
        ],
      ),
    );
  }
}
