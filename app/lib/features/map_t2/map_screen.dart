import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/app_controller.dart';
import '../../core/geo/geo_engine.dart';
import '../../core/geo/geo_models.dart';
import '../../core/storage/mbtiles_tile_provider.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key, required this.controller});

  final TrekAppController controller;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final MapController _mapController = MapController();

  void _fitAll() {
    final pts = widget.controller.track.points;
    if (pts.isEmpty) return;
    final coords = pts.map((p) => LatLng(p.lat, p.lon)).toList();
    _mapController.fitCamera(
      CameraFit.coordinates(
        coordinates: coords,
        padding: const EdgeInsets.fromLTRB(36, 150, 56, 175),
      ),
    );
  }

  void _centerOnSelf() {
    final me = widget.controller.selfMember;
    if (me == null) return;
    _mapController.move(LatLng(me.lat, me.lon), 16.5);
  }

  void _openMemberListSheet() {
    final formation = widget.controller.formation;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        minChildSize: 0.4,
        maxChildSize: 0.92,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Đội hình ${formation.ordered.length} thành viên (Đầu → Cuối)',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                controller: scrollCtrl,
                padding: const EdgeInsets.all(12),
                itemCount: formation.ordered.length,
                separatorBuilder: (_, _) => const SizedBox(height: 6),
                itemBuilder: (ctx, idx) {
                  final m = formation.ordered[idx];
                  final gapPrev = idx > 0 ? formation.links[idx - 1].trailGapM : null;
                  final badgeColor = _memberColor(m, widget.controller.selfMemberId);
                  final statusText = m.hasActiveAlert
                      ? 'SOS / Cần hỗ trợ'
                      : m.isOffTrack
                          ? 'Lệch đường ${m.offTrackM}m'
                          : m.isIdle
                              ? 'Dừng ${(m.idleSec / 60).round()} phút'
                              : m.role == MemberRole.lead
                                  ? 'Dẫn đoàn'
                                  : m.role == MemberRole.sweep
                                      ? 'Chốt đoàn'
                                      : 'Đang đi';

                  return InkWell(
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _mapController.move(LatLng(m.lat, m.lon), 17.0);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (m.hasActiveAlert || m.isIdle || m.isOffTrack)
                              ? badgeColor
                              : Theme.of(ctx).dividerColor,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 26,
                            height: 26,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: badgeColor,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${m.id}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${m.name} · ${m.elev}m',
                                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                ),
                                Text(
                                  statusText,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: (m.hasActiveAlert || m.isIdle || m.isOffTrack)
                                        ? FontWeight.w700
                                        : FontWeight.normal,
                                    color: (m.hasActiveAlert || m.isIdle || m.isOffTrack)
                                        ? badgeColor
                                        : Colors.grey,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                gapPrev != null ? '+${gapPrev}m' : 'Đầu',
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                              ),
                              Text(
                                'Pin ${m.batteryPct}% · ${m.ageSec}s',
                                style: const TextStyle(fontSize: 11, color: Colors.grey),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Color _memberColor(EnrichedMember m, int selfId) {
    if (m.hasActiveAlert) return const Color(0xFFDC2626);
    if (m.isIdle || m.isOffTrack) return const Color(0xFFD97706);
    if (m.id == selfId) return const Color(0xFF2563EB);
    if (m.role == MemberRole.lead) return const Color(0xFFEA580C);
    if (m.role == MemberRole.sweep) return const Color(0xFF059669);
    return const Color(0xFF475569);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final formation = ctrl.formation;
    final track = ctrl.track;
    final isLight = ctrl.sunlightMode;
    final me = ctrl.selfMember;

    final gpxLatLngs = track.points.map((p) => LatLng(p.lat, p.lon)).toList();
    final initialCenter = me != null
        ? LatLng(me.lat, me.lon)
        : (gpxLatLngs.isNotEmpty ? gpxLatLngs.first : const LatLng(11.57, 108.53));

    final polylines = <Polyline>[
      if (gpxLatLngs.length >= 2)
        Polyline(
          points: gpxLatLngs,
          color: const Color(0xFF94A3B8).withValues(alpha: 0.45),
          strokeWidth: 5,
          pattern: StrokePattern.dashed(segments: const [8, 6]),
        ),
    ];

    for (var i = 0; i < formation.links.length; i++) {
      final a = formation.ordered[i];
      final b = formation.ordered[i + 1];
      final link = formation.links[i];
      polylines.add(Polyline(
        points: [LatLng(a.lat, a.lon), LatLng(b.lat, b.lon)],
        color: link.isGapAlert ? const Color(0xFFF59E0B) : const Color(0xFF3B82F6),
        strokeWidth: link.isGapAlert ? 4 : 3,
        pattern: link.isGapAlert
            ? StrokePattern.dashed(segments: const [6, 5])
            : const StrokePattern.solid(),
      ));
    }

    final alert = ctrl.activeAlert;
    if (alert != null && alert.routing.nearest != null) {
      final vic = formation.ordered.cast<EnrichedMember?>().firstWhere(
            (m) => m?.id == alert.packet.senderId,
            orElse: () => null,
          );
      final resp = formation.ordered.cast<EnrichedMember?>().firstWhere(
            (m) => m?.id == alert.routing.nearest!.responderId,
            orElse: () => null,
          );
      if (vic != null && resp != null) {
        polylines.add(Polyline(
          points: [LatLng(resp.lat, resp.lon), LatLng(vic.lat, vic.lon)],
          color: const Color(0xFFEF4444),
          strokeWidth: 4,
          pattern: StrokePattern.dashed(segments: const [6, 4]),
        ));
      }
    }

    final markers = formation.ordered.map((m) {
      final isMe = m.id == ctrl.selfMemberId;
      final color = _memberColor(m, ctrl.selfMemberId);
      final size = (isMe || m.hasActiveAlert || m.role == MemberRole.lead) ? 28.0 : 22.0;

      return Marker(
        point: LatLng(m.lat, m.lon),
        width: size,
        height: size,
        child: GestureDetector(
          onTap: () => _mapController.move(LatLng(m.lat, m.lon), 17),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: Colors.white, width: 2),
              boxShadow: isMe
                  ? [BoxShadow(color: color.withValues(alpha: 0.45), spreadRadius: 4)]
                  : null,
            ),
            child: Text(
              '${m.id}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      );
    }).toList();

    // Tính khoảng cách từ mình tới Leader & người gần bạn nhất
    final leader = formation.leader;
    final distToLeader = (me != null && leader != null)
        ? (leader.trackDistM - me.trackDistM).abs().round()
        : 0;
    final elevToLeader = (me != null && leader != null) ? (leader.elev - me.elev) : 0;

    String nearestText = 'Chưa có dữ liệu';
    if (me != null && formation.ordered.length > 1) {
      final others = formation.ordered.where((m) => m.id != me.id).toList()
        ..sort((a, b) => GeoEngine.haversineMeters(me.lat, me.lon, a.lat, a.lon)
            .compareTo(GeoEngine.haversineMeters(me.lat, me.lon, b.lat, b.lon)));
      final nearest = others.first;
      final d = GeoEngine.haversineMeters(me.lat, me.lon, nearest.lat, nearest.lon).round();
      nearestText = '#${nearest.id} ${nearest.name} · ${d}m';
    }

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: initialCenter,
            initialZoom: 15.0,
            backgroundColor: isLight ? const Color(0xFFE8EFE6) : const Color(0xFF0F172A),
          ),
          children: [
            if (ctrl.mbtilesArchive != null && ctrl.mbtilesArchive!.metadata.isRaster)
              TileLayer(
                tileProvider: MbtilesTileProvider(ctrl.mbtilesArchive!),
                minZoom: ctrl.mbtilesArchive!.metadata.minZoom.toDouble(),
                maxZoom: ctrl.mbtilesArchive!.metadata.maxZoom.toDouble(),
              )
            else if (ctrl.localTilesDir != null)
              TileLayer(
                tileProvider: FileTileProvider(),
                urlTemplate: '${ctrl.localTilesDir}/{z}/{x}/{y}.png',
              ),
            PolylineLayer(polylines: polylines),
            MarkerLayer(markers: markers),
            const Scalebar(),
          ],
        ),

        // Thanh đầu & thanh nối 16 điểm
        Positioned(
          top: 8,
          left: 10,
          right: 10,
          child: Column(
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${ctrl.session.tripCode} · ${formation.connectedCount}/${formation.ordered.length} kết nối',
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                            ),
                            Text(
                              'Đoàn dài ${formation.totalSpreadM}m · GPX ${track.totalDistM}m (+${track.elevGainM}m)',
                              style: const TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _openMemberListSheet,
                        icon: const Icon(Icons.list, size: 16),
                        label: Text('DS (${formation.ordered.length})'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              if (formation.ordered.isNotEmpty)
                _FormationChainCard(formation: formation, selfId: ctrl.selfMemberId),
            ],
          ),
        ),

        // Các nút thao tác nhanh bên phải
        Positioned(
          right: 10,
          top: 175,
          child: Column(
            children: [
              FloatingActionButton.small(
                heroTag: 'fitAll',
                tooltip: 'Xem cả đoàn',
                onPressed: _fitAll,
                child: const Icon(Icons.fit_screen),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'fitMe',
                tooltip: 'Về vị trí tôi',
                onPressed: _centerOnSelf,
                child: const Icon(Icons.my_location),
              ),
              const SizedBox(height: 8),
              FloatingActionButton.small(
                heroTag: 'goSos',
                backgroundColor: const Color(0xFFDC2626),
                foregroundColor: Colors.white,
                tooltip: 'Phát cảnh báo / SOS',
                onPressed: () => ctrl.setTab(2),
                child: const Text('SOS', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11)),
              ),
            ],
          ),
        ),

        // Thanh đáy + Sim test strip
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: Theme.of(context).scaffoldBackgroundColor,
              border: Border(top: BorderSide(color: Theme.of(context).dividerColor, width: 1.5)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Khoảng cách Leader', style: TextStyle(fontSize: 11, color: Colors.grey)),
                              Text(
                                '${distToLeader}m (${elevToLeader >= 0 ? '+' : ''}${elevToLeader}m)',
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Card(
                        margin: EdgeInsets.zero,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Người gần bạn nhất', style: TextStyle(fontSize: 11, color: Colors.grey)),
                              Text(
                                nearestText,
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _AlertStatusStrip(controller: ctrl),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: ctrl.toggleSimPlay,
                        icon: Icon(ctrl.isSimPlaying ? Icons.pause : Icons.play_arrow, size: 16),
                        label: Text(ctrl.isSimPlaying ? 'Dừng (${ctrl.elapsedSec}s)' : 'Chạy thử'),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: () => ctrl.stepSimulation(15),
                        child: const Text('+15s'),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: ctrl.simulateGapIncident,
                        child: const Text('Giả lập tụt #12'),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        onPressed: ctrl.resetSimulation,
                        child: const Text('Reset'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _FormationChainCard extends StatelessWidget {
  const _FormationChainCard({required this.formation, required this.selfId});

  final FormationAnalysis formation;
  final int selfId;

  @override
  Widget build(BuildContext context) {
    final maxGap = formation.links.isEmpty
        ? null
        : formation.links.reduce((a, b) => b.trailGapM > a.trailGapM ? b : a);

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 6),
        child: Column(
          children: [
            Row(
              children: [
                for (var i = 0; i < formation.ordered.length; i++) ...[
                  _ChainDot(member: formation.ordered[i], isMe: formation.ordered[i].id == selfId),
                  if (i < formation.links.length)
                    Expanded(
                      flex: formation.links[i].isGapAlert ? 3 : 1,
                      child: Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: [
                          Container(
                            height: formation.links[i].isGapAlert ? 4 : 2.5,
                            color: formation.links[i].isGapAlert
                                ? const Color(0xFFF59E0B)
                                : Theme.of(context).dividerColor,
                          ),
                          if (formation.links[i].isGapAlert)
                            Positioned(
                              top: -12,
                              child: Text(
                                '${formation.links[i].trailGapM}m',
                                style: const TextStyle(
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFFF59E0B),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
            const SizedBox(height: 5),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '#${formation.ordered.first.id} ${formation.ordered.first.name}',
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
                if (maxGap != null)
                  Text(
                    maxGap.isGapAlert
                        ? 'Hở ${maxGap.trailGapM}m (#${maxGap.fromId}↔#${maxGap.toId})'
                        : 'Cách đều (max ${maxGap.trailGapM}m)',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: maxGap.isGapAlert ? FontWeight.w800 : FontWeight.normal,
                      color: maxGap.isGapAlert ? const Color(0xFFF59E0B) : Colors.grey,
                    ),
                  ),
                Text(
                  '#${formation.ordered.last.id} ${formation.ordered.last.name}',
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ChainDot extends StatelessWidget {
  const _ChainDot({required this.member, required this.isMe});

  final EnrichedMember member;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    final bg = _MapScreenState._memberColor(member, isMe ? member.id : -1);
    final big = isMe || member.hasActiveAlert || member.role != MemberRole.mem;
    final size = big ? 17.0 : 13.0;

    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: isMe ? Border.all(color: Colors.white, width: 1.5) : null,
      ),
      child: Text(
        '${member.id}',
        style: TextStyle(
          color: Colors.white,
          fontSize: big ? 9 : 8,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _AlertStatusStrip extends StatelessWidget {
  const _AlertStatusStrip({required this.controller});

  final TrekAppController controller;

  @override
  Widget build(BuildContext context) {
    final alert = controller.activeAlert;
    final anomalies = controller.formation.anomalies;

    if (alert != null) {
      final nearest = alert.routing.nearest;
      return InkWell(
        onTap: () => controller.setTab(3),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: const Color(0xFFDC2626).withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: const Color(0xFFEF4444)),
          ),
          child: Row(
            children: [
              const Icon(Icons.sos, color: Color(0xFFEF4444), size: 18),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '#${alert.packet.senderId} ${alert.senderName} · Gần nhất: ${nearest != null ? '#${nearest.responderId} ${nearest.responderName} (${nearest.straightDistM}m)' : 'Đang tìm'}',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Text('Mở T4 →', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
            ],
          ),
        ),
      );
    }

    if (anomalies.isNotEmpty) {
      final first = anomalies.first;
      final text = switch (first.type) {
        AnomalyType.formationGap => 'Cảnh báo hở đội hình #${first.fromId}↔#${first.toId}: ${first.value}m',
        AnomalyType.offTrack => '#${first.memberId} ${first.memberName} lệch đường ${first.value}m',
        AnomalyType.idle => '#${first.memberId} ${first.memberName} dừng ${((first.value ?? 0) / 60).round()} phút',
        AnomalyType.lostSignal => '#${first.memberId} ${first.memberName} mất tín hiệu ${first.value}s',
        AnomalyType.alert => '#${first.memberId} ${first.memberName} có cảnh báo',
      };
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFFF59E0B).withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: const Color(0xFFF59E0B)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Color(0xFFF59E0B), size: 18),
            const SizedBox(width: 6),
            Expanded(
              child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
            ),
          ],
        ),
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFF10B981).withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: const Color(0xFF10B981)),
      ),
      child: const Text(
        'Đội hình ổn định · Chưa có cảnh báo',
        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: Color(0xFF10B981)),
      ),
    );
  }
}
