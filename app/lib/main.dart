import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:material_ui/material_ui.dart';
import 'core/app_controller.dart';
import 'core/storage/trek_database.dart';
import 'features/alert_t3/alert_screen.dart';
import 'features/join_t1/join_screen.dart';
import 'features/map_t2/map_screen.dart';
import 'features/rescue_t4/rescue_screen.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = TrekAppController(database: TrekDatabase());
  runApp(TrekkingFlowApp(controller: controller));
}

/// Red strip under the app bar for things that silently break the mesh in the field:
/// a ringing SOS alarm, Bluetooth switched off, or two phones using the same member number.
class _MeshHealthBanner extends StatelessWidget {
  const _MeshHealthBanner({required this.controller});

  final TrekAppController controller;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];

    if (controller.isAlarmRinging) {
      rows.add(_bannerRow(
        icon: Icons.notifications_active,
        text: 'Đang hú còi SOS · Xem màn Hỗ trợ',
        actionLabel: 'Tắt chuông',
        actionKey: const Key('silenceAlarmButton'),
        onAction: () {
          controller.silenceAlarm();
          controller.setTab(3);
        },
      ));
    }
    if (controller.bluetoothOff) {
      rows.add(_bannerRow(
        icon: Icons.bluetooth_disabled,
        text: 'Bluetooth đang TẮT · Mất liên lạc mesh với đoàn',
      ));
    }
    final conflict = controller.memberIdConflict;
    if (conflict != null) {
      rows.add(_bannerRow(
        icon: Icons.warning_amber_rounded,
        text: 'Máy khác cũng dùng số #$conflict · Đổi số ở màn Vào đoàn',
        actionLabel: 'Đổi số',
        onAction: () => controller.setTab(0),
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();

    return Material(
      color: const Color(0xFFB91C1C),
      child: SafeArea(
        top: false,
        bottom: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: rows),
      ),
    );
  }

  Widget _bannerRow({
    required IconData icon,
    required String text,
    String? actionLabel,
    Key? actionKey,
    VoidCallback? onAction,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Icon(icon, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
          if (actionLabel != null)
            TextButton(
              key: actionKey,
              onPressed: onAction,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: Text(actionLabel),
            ),
        ],
      ),
    );
  }
}

class TrekkingFlowApp extends StatefulWidget {
  const TrekkingFlowApp({super.key, this.controller});

  final TrekAppController? controller;

  @override
  State<TrekkingFlowApp> createState() => _TrekkingFlowAppState();
}

class _TrekkingFlowAppState extends State<TrekkingFlowApp> {
  late final TrekAppController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? TrekAppController();
    _controller.initialize();
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final hasAlert = _controller.activeAlert != null;

        return MaterialApp(
          title: 'Trekking Flow',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: _controller.sunlightMode ? ThemeMode.light : ThemeMode.dark,
          home: WithForegroundTask(
            child: Scaffold(
            appBar: AppBar(
              title: Text(
                _controller.initialized
                    ? 'Trekking Flow · ${_controller.session.tripCode}'
                    : 'Trekking Flow · Đang tải...',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              actions: [
                IconButton(
                  tooltip: _controller.sunlightMode
                      ? 'Chế độ tiết kiệm pin (Tối)'
                      : 'Chế độ ngoài nắng (Sáng)',
                  onPressed: _controller.toggleSunlightMode,
                  icon: Icon(_controller.sunlightMode ? Icons.dark_mode : Icons.wb_sunny_outlined),
                ),
              ],
            ),
            body: !_controller.initialized
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      _MeshHealthBanner(controller: _controller),
                      Expanded(
                        child: IndexedStack(
                          index: _controller.activeTab,
                          children: [
                            JoinScreen(controller: _controller),
                            MapScreen(controller: _controller),
                            AlertScreen(controller: _controller),
                            RescueScreen(controller: _controller),
                          ],
                        ),
                      ),
                    ],
                  ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _controller.activeTab,
              onDestinationSelected: _controller.setTab,
              destinations: [
                const NavigationDestination(icon: Icon(Icons.qr_code_2), label: 'Vào đoàn'),
                const NavigationDestination(icon: Icon(Icons.map_outlined), label: 'Đội hình'),
                const NavigationDestination(icon: Icon(Icons.sos), label: 'Cảnh báo'),
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: hasAlert,
                    child: const Icon(Icons.explore_outlined),
                  ),
                  label: 'Hỗ trợ',
                ),
              ],
            ),
            ),
          ),
        );
      },
    );
  }
}
