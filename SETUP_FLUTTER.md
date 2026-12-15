# Hướng dẫn cài môi trường Flutter & Android để chuyển lõi sang App Mobile

Hiện tại toàn bộ thuật toán lõi (`GeoEngine`, `PacketCodec`, `QrIdentity`, `TrekkingSimulator`) đã được viết và kiểm thử bằng Node.js tại `engine/src/` cùng bộ giả lập web tại `simulator/`.

Khi bạn sẵn sàng đóng gói ra app Android/iOS thật, thực hiện 4 bước sau trên Windows:

## Bước 1: Cài Flutter SDK, OpenJDK 17 & Android SDK
Môi trường chuẩn được cài tại thư mục người dùng (không cần quyền Admin):
* **Flutter SDK:** `%USERPROFILE%\dev\flutter` (tải bản stable từ trang chủ Flutter)
* **OpenJDK 17:** `%USERPROFILE%\dev\jdk-17`
* **Android SDK:** `%LOCALAPPDATA%\Android\Sdk` (Android Studio hoặc Android Command-line Tools với `platform-tools`, `platforms;android-35`, `build-tools;35.0.0`)

Kiểm tra nhanh môi trường:
```powershell
flutter doctor
```

## Bước 2: Khởi tạo khung app Flutter trong `Trekking_Flow/app`
```powershell
cd D:\OutSide\Data\Personal_Projects\Trekking_Flow
flutter create --org vn.trekkingflow app
cd app
flutter pub add flutter_map latlong2 geolocator flutter_compass flutter_foreground_task flutter_blue_plus mobile_scanner qr_flutter sqflite path_provider
```

## Bước 3: Quyền bắt buộc trong `android/app/src/main/AndroidManifest.xml`
* `ACCESS_FINE_LOCATION` & `ACCESS_BACKGROUND_LOCATION`
* `FOREGROUND_SERVICE` & `FOREGROUND_SERVICE_LOCATION`
* `BLUETOOTH_SCAN`, `BLUETOOTH_CONNECT`, `BLUETOOTH_ADVERTISE` (cho BLE / LoRa Meshtastic)
* `CAMERA` (quét QR vào đoàn tại T1)

## Bước 4: Ánh xạ 1-1 từ `engine/src/` sang `app/lib/`
* `engine/src/packet-codec.js` (`DataView`) → Dart `ByteData` (cùng bố cục 20 bytes Position & 24 bytes Alert + CRC-8).
* `engine/src/geo-engine.js` → Dart `GeoEngine` (cùng hàm `snapToTrack`, `analyzeFormation`, `findNearestResponder`).
* `engine/src/identity.js` → Dart `QrJoinPack` (`TF1:...`).
