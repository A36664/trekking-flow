# CLAUDE.md — Context Dự án Trekking Flow

Tài liệu bàn giao ngữ cảnh kỹ thuật cho **Claude / Claude Code** khi làm việc tiếp trên dự án **Trekking Flow**.

---

## 1. Mục tiêu & Nguyên tắc cốt lõi

- **Bài toán**: Ứng dụng mobile hỗ trợ đoàn trekking **10–20 người** đi rừng **không có sóng 4G/internet** (offline-first). Trưởng đoàn (Leader) theo dõi dây chuyền đội hình, khoảng cách giữa các thành viên, phát hiện tụt đoàn/lạc đường/mất tín hiệu; thành viên gửi cảnh báo nhanh hoặc **SOS giữ 2 giây** để người gần nhất và Leader ứng cứu bằng bản đồ + la bàn offline.
- **Yêu cầu sản phẩm**:
  - **Không đăng nhập, không phụ thuộc server/cloud**: Mỗi máy tự sinh định danh cục bộ (`#M-XXXX`, lưu bằng `SharedPreferences`). Nhập đoàn bằng cách quét QR (`TF1:...`) chứa khóa đối xứng `meshPskHex` (16 bytes) + track GPX rút gọn, hoặc đồng bộ qua Wi-Fi Hotspot cục bộ của Leader (`TFW1:...`).
  - **UI tối giản, độ tương phản cao**, chỉ giữ 4 màn hình (**T1 → T4**) và 2 theme: **Tiết kiệm pin (Dark)** và **Ngoài nắng (Light)**.
  - Ngôn ngữ giao diện & trao đổi với người dùng: **Tiếng Việt**.

---

## 2. Cấu trúc thư mục hiện tại

Root workspace: `D:\OutSide\Data\Personal_Projects\Trekking_Flow`

- `app/` — Ứng dụng Flutter chính (`applicationId` / `namespace`: `vn.trekkingflow.trekking_flow`).
  - `app/lib/main.dart` — Entry point (`TrekkingFlowApp`, 4-tab scaffold `Vào đoàn`, `Đội hình`, `Cảnh báo`, `Hỗ trợ`).
  - `app/lib/theme/app_theme.dart` — Dark ("Tiết kiệm pin") & Light ("Ngoài nắng") theme.
  - `app/lib/core/app_controller.dart` — `TrekAppController` (`ChangeNotifier`), `TransportMode` (`sim`, `bleMesh`, `loraMeshtastic`), `PreTripDiagnosticItem`.
  - `app/lib/core/geo/` — `geo_models.dart` (`AlertCode`, `MemberRole`, `FormationConfig`, `MemberState`, `FormationAnalysis`, `ResponderRouting`), `gpx_parser.dart` (`GpxParser`), `geo_engine.dart` (`GeoEngine`).
  - `app/lib/core/identity/device_identity.dart` — `DeviceIdentity`, `IdentityStore` (`SharedPrefsIdentityStore`, `InMemoryIdentityStore`), `IdentityManager`, `QrJoinPack`, `QrJoinCodec` (`TF1:...`).
  - `app/lib/core/alarm/alarm_bridge.dart` — `AlarmBridge` (`MethodChannelAlarmBridge` kênh `vn.trekkingflow/alarm`, `RecordingAlarmBridge` cho test). Controller báo động khi nhận SOS/cần hỗ trợ (id `7101`), cảnh báo đội hình cho Leader/Sweep (`7102`), Bluetooth tắt (`7103`), trùng số thành viên (`7104`).
  - `app/lib/core/background/`:
    - `adaptive_polling.dart` — `AdaptivePollingEngine` (cân bằng chính xác GPS & pin 8–10h).
    - `device_telemetry_service.dart` — `HardwareTelemetryProvider` (GPS + compass + battery) & `MockTelemetryProvider`.
    - `trek_foreground_service.dart` — `TrekForegroundController` (`flutter_foreground_task`) & `NoopForegroundServiceBridge`.
  - `app/lib/core/storage/`:
    - `trek_database.dart` — `TrekDatabase` (SQLite **schema v2**: `trips`, `members`, `alerts`, `app_state` key/value để khôi phục chuyến sau crash/khởi động lại, `packet_log` nhật ký TX/RX/relay để xuất JSON).
    - `mbtiles_tile_provider.dart` — `MbtilesMapArchive`, `MbtilesTileProvider`, `kTransparentTilePng` (đọc raster `.mbtiles`, tự đổi Slippy XYZ → TMS Y).
    - `offline_pack_manager.dart` — `OfflinePackManager`, `MethodChannelFilePickerBridge` (kênh `vn.trekkingflow/file_io`).
    - `local_map_share_server.dart` — `LocalMapShareServer`, `LocalMapShareClient` (HTTP server nhúng chia sẻ QR + GPX + `.mbtiles` qua Hotspot, prefix `TFW1:`).
  - `app/lib/core/transport/`:
    - `packet_codec.dart` — `PacketCodec` (gói binary **20B Position** & **24B Alert** + CRC-8 + `ackMask` 24-bit).
    - `mesh_envelope.dart` — `MeshEnvelope` (frame **23B / 27B**: 2B `tripTag` + 1B `hopMeta` + payload obfuscated bằng SHA-256 stream từ PSK) & `MeshRelayEngine` (chống lặp `(memberId, seq)`, relay tối đa **3 hops**).
    - `mesh_transport.dart` — Interface `MeshTransport`, `TrekSession`, `ActiveAlertState`, `PacketLogItem`.
    - `ble_transport.dart` — `BleTransport` (theo dõi Bluetooth bật/tắt, log TX/RX/relay kèm RSSI, phát hiện trùng số thành viên, dùng chung `seqProvider` với controller), `MethodChannelBleRadioAdapter` (nói chuyện với `MeshNativeBridge.kt` / `AppDelegate.swift`).
    - `meshtastic_protobuf.dart` & `meshtastic_transport.dart` — Protobuf & BLE GATT Meshtastic (`6ba1b218-15a8-461f-9fa8-5dcae273eafd`, hỗ trợ `privateApp=256`, `positionApp=3`, `textMessageApp=1`).
    - `sim_transport.dart` — `SimTransport` mô phỏng 16 thành viên trên cung Tà Năng.
  - `app/lib/features/`:
    - `join_t1/join_screen.dart` — Màn **T1**: Định danh cục bộ, vai trò, QR `TF1:`, nạp `.gpx`/`.mbtiles`, chia sẻ Wi-Fi, Telemetry thật, nút `Chẩn đoán sẵn sàng trước chuyến đi` (`Key('diagnosticsButton')`), chọn kênh Mesh.
    - `map_t2/map_screen.dart` — Màn **T2**: Bản đồ `flutter_map` (`.mbtiles` hoặc lưới tọa độ offline), track GPX, dây chuyền đội hình 1→N, cảnh báo hở đội hình/lạc track/mất sóng, danh sách 16 người, nút giả lập tụt `#12`.
    - `alert_t3/alert_screen.dart` — Màn **T3**: Cảnh báo nhanh, giữ nút **SOS 2 giây** (`Key('sosHoldButton')`), nhật ký gói tin 24B và trạng thái ACK.
    - `rescue_t4/rescue_screen.dart` — Màn **T4**: Bản đồ cứu hộ + la bàn offline (`flutter_compass`), phương vị/khoảng cách đến người gặp nạn, xác nhận `Tôi đang tới hỗ trợ` & `Đã gặp nhau`.
  - `app/android/app/src/main/`:
    - `AndroidManifest.xml` — Full quyền GPS/Background Location, Foreground Service (`location`), `POST_NOTIFICATIONS`, `WAKE_LOCK`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, BLE (`SCAN`, `CONNECT`, `ADVERTISE`), `CAMERA`, `VIBRATE`.
    - `kotlin/vn/trekkingflow/trekking_flow/MainActivity.kt` — Giữ **một FlutterEngine cache cho cả process** (`provideFlutterEngine` + `shouldDestroyEngineWithHost() = false`) để BLE/Dart sống tiếp khi Activity bị vuốt tắt (foreground service giữ process). Kênh `vn.trekkingflow/file_io`: `pickAndCopyFile` (`ACTION_OPEN_DOCUMENT`), `exportFile` (`ACTION_CREATE_DOCUMENT`).
    - `kotlin/vn/trekkingflow/trekking_flow/MeshNativeBridge.kt` — Gắn với engine + applicationContext (không gắn Activity):
      - `MethodChannel("vn.trekkingflow/ble_mesh")`: `startScan`, `stopScan`, `advertiseFrame`, `stopAdvertise`, `isBluetoothEnabled` (`MFG_PRIMARY = 0xCAFE`, `MFG_EXT = 0xCAFF`, `LEGACY_CHUNK_LIMIT = 24`). Scan response luôn kèm Service UUID `0xCAFE`; quét 2 filter (Manufacturer `0xCAFE` cho Android, Service `0xCAFE` cho iPhone) + **GATT client** đọc/notify characteristic `0xCAFF` của iPhone.
      - `EventChannel("vn.trekkingflow/ble_mesh_rx")`: frame + RSSI. `EventChannel("vn.trekkingflow/ble_mesh_state")`: `{"enabled": Bool}`.
      - `MethodChannel("vn.trekkingflow/alarm")`: `raise` (SOS = kênh `tf_sos_alarm_v1`, âm báo thức lặp `FLAG_INSISTENT`), `cancel`, `cancelAll`, `notificationsEnabled`.
  - `app/ios/` — Native iOS (chỉ build được trên macOS → dùng GitHub Actions):
    - `Runner/AppDelegate.swift` — **toàn bộ bridge Swift trong 1 file** (tránh sửa tay `project.pbxproj` trên Windows): `TFFileIoBridge` (`UIDocumentPickerViewController` open/export), `TFAlarmBridge` (local notification + vòng rung/âm `1005` cho SOS + 12 thông báo nhắc lại mỗi 20s, KHÔNG dùng Critical Alerts), `TFBleMeshBridge` (CoreBluetooth: đọc Manufacturer Data `0xCAFE/0xCAFF` của Android; phát GATT service `0000CAFE-…` + characteristic `0000CAFF-…` read/notify chứa frame mới nhất; kết nối GATT tới iPhone khác). Messenger lấy từ `engineBridge.applicationRegistrar.messenger()`.
    - `Podfile` — `platform :ios, '15.0'`, `post_install` ép deployment target 15.0 + macro `PERMISSION_LOCATION/_WHENINUSE/BLUETOOTH/CAMERA/NOTIFICATIONS=1`.
    - `Runner/Info.plist` — quyền GPS/Bluetooth/Camera, `UIBackgroundModes` (`location`, `bluetooth-central`, `bluetooth-peripheral`), `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` (log xuất ra hiện trong app Tệp). **Không có file `.entitlements`** (để ký bằng Free Apple ID qua Sideloadly).
  - `app/assets/tracks/ta-nang-sample.gpx` — Track mẫu Tà Năng (`2432m`).
  - `app/test/` — 6 file test: `adaptive_polling_test.dart`, `core_engine_test.dart`, `mesh_transport_test.dart`, `offline_pack_and_share_test.dart`, `widget_test.dart`, `field_readiness_test.dart` (PSK Leader = QR, SOS gửi lại tới khi ACK, báo động, Bluetooth tắt/bật, trùng số, khôi phục sau restart, xuất log JSON).
- `.github/workflows/build-ios.yml` — CI `macos-latest`: Flutter `3.50.3` → `pub get`, `analyze`, `test`, `flutter build ios --release --no-codesign` → artifact **`TrekkingFlow-unsigned-ipa`** (`TrekkingFlow-unsigned.ipa`). Hướng dẫn cài lên iPhone: `HUONG_DAN_IPHONE.md`.
- `engine/src/`, `simulator/`, `tests/`, `package.json` — Bản prototype/reference JS (Node.js) khớp byte-for-byte với Dart `PacketCodec` & `GeoEngine`, kèm web/CLI simulator.
- `tools/map-builder/` — `build-pmtiles.ps1` và `README.md` (hướng dẫn tạo `.pmtiles` / `.mbtiles` bằng Geofabrik + MOBAC/QGIS).
- `mo-may-ao.bat` — Script mở cửa sổ máy ảo Android `TrekTest34` trên Windows Desktop, cài `app-x86_64-release.apk`, ghim GPS Tà Năng và mở app.

---

## 3. Hằng số & Thiết kế giao thức quan trọng

- **Ngưỡng đội hình mặc định** (`FormationConfig` trong `geo_models.dart`):
  - Hở đội hình: `gapThresholdM = 120` m
  - Lạc đường: `offTrackThresholdM = 60` m
  - Đứng yên lâu: `idleThresholdSec = 300` s
  - Mất tín hiệu: `lostSignalSec = 180` s
- **Adaptive Polling mặc định** (`AdaptivePollingConfig` trong `adaptive_polling.dart`):
  - Di chuyển bình thường: tối đa `normalMaxIntervalSec = 45` s, di chuyển tối thiểu `minMoveMeters = 15.0` m, cooldown `minMoveCooldownSec = 15` s
  - Đứng yên (`> 180s`): `idleIntervalSec = 120` s
  - Chế độ SOS: `sosIntervalSec = 8` s
  - Pin yếu: `<= 20%`
- **Các endpoint HTTP chia sẻ offline** (`LocalMapShareServer`, mặc định port `8787`):
  - `GET /manifest.json`, `GET /track.gpx`, `GET /map.mbtiles`

---

## 4. Môi trường phát triển trên máy Windows này

- **Flutter**: `3.50.3` (`C:\Users\2001n\dev\flutter\bin`), **Dart**: `3.14.3`
- **OpenJDK**: `17` (`C:\Users\2001n\dev\jdk-17`)
- **Node.js**: `v24.19.0`
- **Android SDK** (`C:\Users\2001n\AppData\Local\Android\Sdk`):
  - Đã có `platforms/android-34..37`, `build-tools`, `platform-tools` (`adb`), `cmdline-tools`, `ndk`, `cmake`, `emulator`, `system-images/android-34/google_apis/x86_64`.
  - AVD đã tạo sẵn: **`TrekTest34`** (`pixel_6`, Android 14 x86_64, tăng tốc phần cứng `WHPX`).
- Nếu shell mới chưa nhận PATH, chạy đầu phiên:
  ```powershell
  $flutterBin = "$env:USERPROFILE\dev\flutter\bin"
  $jdkHome = "$env:USERPROFILE\dev\jdk-17"
  $androidSdk = "$env:LOCALAPPDATA\Android\Sdk"
  $env:JAVA_HOME = $jdkHome
  $env:ANDROID_HOME = $androidSdk
  $env:ANDROID_SDK_ROOT = $androidSdk
  $env:Path = "$flutterBin;$jdkHome\bin;$androidSdk\platform-tools;$androidSdk\emulator;$androidSdk\cmdline-tools\latest\bin;$env:Path"
  ```

---

## 5. Lưu ý & Gotchas kỹ thuật (Tránh lặp lỗi cũ)

1. **`material_ui` thay cho `material.dart`**: Flutter `3.50.3` cảnh báo deprecated với `package:flutter/material.dart`; các UI widget dùng `package:material_ui/material_ui.dart`. File `app_controller.dart` không import UI package (chỉ dùng `flutter/foundation.dart` & `flutter/services.dart`).
2. **Android Gradle trên Windows**:
   - `app/android/app/build.gradle.kts` đặt `compileSdk = 37` (bắt buộc cho `permission_handler`) và `minSdk = maxOf(flutter.minSdkVersion, 23)`.
   - `app/android/gradle.properties` bật **`kotlin.incremental=false`** để tránh lỗi lock file `.tab` của Kotlin daemon trên Windows.
3. **`AlertDialog` vs `QrImageView`**: `AlertDialog` dùng `IntrinsicWidth` gây crash `LayoutBuilder` khi lồng `QrImageView`; luôn dùng `Dialog` với `SingleChildScrollView` hoặc kích thước cố định.
4. **Chạy `flutter test` trên Windows**:
   - `flutter_test` giả lập `defaultTargetPlatform == TargetPlatform.android`, nên tests phải inject `InMemoryIdentityStore`, `MockTelemetryProvider`, `NoopForegroundServiceBridge` và `databaseFactoryFfi` (nhớ `sqfliteFfiInit()`).
   - Trước khi xóa thư mục tạm ở cuối test trên Windows, phải `await` `stopLocalWifiShare()` và `await mbtilesArchive?.close()` vì `TrekAppController.dispose()` chỉ gọi không `await`, dễ gây `PathAccessException` do file SQLite còn mở.
   - Trên màn T1 (`ListView`), cuộn xuống `Key('diagnosticsButton')` có thể đẩy nút `Tạo đoàn ...` lên khỏi cacheExtent phía trên — cần `scrollUntilVisible(..., -250)` khi kiểm thử widget.
5. **Android CLI (`sdkmanager.bat` vs `avdmanager.bat`)**: `sdkmanager.bat` nhận đường dẫn dùng `/` (`system-images/android-34/google_apis/x86_64`), còn `avdmanager.bat` trong PowerShell cần bọc `cmd /c` và dùng `;`.
6. **`flutter build apk` từ Git Bash** có thể lỗi `Unable to determine engine version` (script `update_engine_version.ps1`). Chạy build qua **PowerShell** (`analyze`/`test` từ Bash vẫn chạy được).
7. **Test controller phải inject `alarmBridge: RecordingAlarmBridge()`**: kênh native trong `flutter_test` không bao giờ trả lời → `runPreTripDiagnostics()` (gọi `notificationsEnabled`) treo, hộp thoại chẩn đoán không mở.
8. **Số thứ tự thành viên (`selfMemberId`) là khóa của mesh**: đổi số phải qua `setSelfMemberId()` (dựng lại `TrekSession` + restart transport). `seq` bắt đầu ngẫu nhiên mỗi lần chạy (dedup TTL 180s). `createTripAsLeader()` phải đổi `_session` sang PSK của QR mới.
9. **iOS & BLE**: iOS **không cho phát Manufacturer Data** → iPhone tham gia mesh qua GATT (`0xCAFE`/`0xCAFF`). Khi iPhone chạy nền, Service UUID bị đẩy vào "overflow area" mà **Android không đọc được** → iPhone trong túi gần như vô hình với Android; quét nền của iOS chỉ nhận gói có Service UUID. Flutter 3.50 mặc định build plugin iOS bằng **Swift Package Manager** → macro `permission_handler` phải đặt bằng biến môi trường (đã có trong workflow), không chỉ trong Podfile.

---

## 6. Trạng thái kiểm thử & Build gần nhất

Cả **6 giai đoạn** dựng app đã hoàn thành mã nguồn và vượt qua các kiểm tra tự động:
- **Node core tests** (`D:\OutSide\Data\Personal_Projects\Trekking_Flow`):
  - `node --test tests/*.test.js` → **7/7 pass**.
- **Flutter checks** (`D:\OutSide\Data\Personal_Projects\Trekking_Flow\app`):
  - `flutter analyze` → **No issues found!**.
  - `flutter test` → **22/22 pass** trên 6 file test (sau đợt P0 thực địa + iOS bridge).
  - `flutter build apk --release --split-per-abi` (qua PowerShell) → build sạch, gồm `MeshNativeBridge.kt` có GATT client: `app-arm64-v8a-release.apk` (25.0 MB), `app-armeabi-v7a-release.apk` (21.3 MB), `app-x86_64-release.apk` (27.2 MB).
- **iOS**: `AppDelegate.swift`, `Podfile`, workflow **chưa từng được biên dịch** (không có Mac) — lần chạy GitHub Actions đầu tiên là lần kiểm tra biên dịch đầu tiên.
- **Emulator**: Lần kiểm tra trên `TrekTest34` là bản trước đợt P0; bản mới chưa cài lại lên emulator.

---

## 7. Những phần CHƯA kiểm chứng thực tế / Cần làm tiếp

1. **BLE Mesh giữa 2+ điện thoại Android thật (`BleTransport` + `MainActivity.kt`)**:
   - Đã pass unit test giả lập `BleRadioAdapter`, **chưa test thực tế trên phần cứng BLE thật** (máy ảo Windows không giả lập BLE Advertising/Scanning giữa 2 máy). Cần kiểm tra kỹ cơ chế chia chunk `LEGACY_CHUNK_LIMIT = 24` bytes (`0xCAFE` / `0xCAFF`) và tốc độ xoay vòng quảng bá trên các máy Android thật khác nhau (Android 8–14, Xiaomi/Samsung tiết kiệm pin nền).
2. **Phần cứng LoRa Meshtastic thật (`MeshtasticTransport`)**:
   - Mới test encode/decode Protobuf trong unit test, **chưa kết nối với node LoRa thật** (Heltec V3, T-Beam, RAK...).
3. **Chia sẻ Wi-Fi Hotspot thực tế (`LocalMapShareServer`)**:
   - Mới test qua HTTP loopback `127.0.0.1`; **chưa test truyền file `.mbtiles` thật (20–100 MB)** giữa Hotspot Leader và điện thoại Member.
4. **Release Signing Key**:
   - `app/android/app/build.gradle.kts` hiện vẫn dùng `signingConfigs.getByName("debug")` cho build `release` — cần cấu hình keystore riêng nếu phát hành chính thức.
5. **Nền tảng iOS (`app/ios/`)**:
   - Đã viết Swift cho đủ 5 kênh + Podfile + CI, **chưa biên dịch lần nào** và **chưa chạy trên iPhone thật**. Cần kiểm tra: lần build CI đầu tiên, quyền Bluetooth/thông báo, ghép mảnh `0xCAFE`+`0xCAFF` từ Android (iOS chỉ trả 1 giá trị Manufacturer Data cho mỗi lần quét), GATT iPhone↔Android, hành vi khi iPhone khóa màn hình.
   - Người dùng hiện chỉ có **PC Windows + iPhone** (không Mac, không Android thật): cài bằng Sideloadly + Free Apple ID (hết hạn sau 7 ngày, tối đa 3 app).
6. **Foreground service khi app bị vuốt tắt (Android)**: engine cache + `stopWithTask: false` chưa được kiểm chứng trên máy thật (Xiaomi/Oppo có thể force-stop cả process).
