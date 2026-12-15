# Cài Trekking Flow lên iPhone từ Windows (không cần Mac)

Quy trình: **GitHub Actions** (máy Mac trên cloud) build file `TrekkingFlow-unsigned.ipa` → tải về Windows → **Sideloadly** ký bằng Apple ID miễn phí và cài qua cáp → bật **Chế độ nhà phát triển** + **Tin cậy** trên iPhone.

> ⚠️ Lần build đầu trên GitHub cũng là lần đầu tiên code Swift được biên dịch. Nếu bước *Build iOS app* báo lỗi, gửi lại log cho Claude để sửa.

---

## Bước 1 — Đưa code lên GitHub (làm 1 lần)

1. Vào <https://github.com/new>, tạo repository **trống** (không tick README / .gitignore / license), ví dụ tên `trekking-flow`.
   - **Private**: code kín, nhưng GitHub chỉ cho khoảng 2.000 phút miễn phí/tháng và máy macOS tính **gấp 10 lần** → khoảng **8–12 lần build iOS/tháng** (mỗi lần ~15–25 phút).
   - **Public**: build không giới hạn, nhưng ai cũng xem được code.
2. Mở PowerShell tại thư mục dự án và chạy lần lượt (thay `<tai-khoan>` bằng tên GitHub của bạn):

```powershell
cd D:\OutSide\Data\Personal_Projects\Trekking_Flow
```
```powershell
git init -b main
```
```powershell
git add .
```
```powershell
git commit -m "Trekking Flow: P0 thuc dia + iOS bridge + CI build IPA"
```
```powershell
git remote add origin https://github.com/<tai-khoan>/trekking-flow.git
```
```powershell
git push -u origin main
```

Lần `push` đầu, Windows sẽ mở cửa sổ đăng nhập GitHub — đăng nhập bằng trình duyệt là xong.

## Bước 2 — Lấy file `.ipa` từ tab Actions

1. Mỗi lần `push` lên `main`, workflow **Build iOS (unsigned IPA)** tự chạy. Muốn chạy tay: tab **Actions** → chọn workflow → **Run workflow**.
2. Đợi dấu ✅ xanh (khoảng 15–25 phút).
3. Mở lần chạy đó → mục **Artifacts** → tải **`TrekkingFlow-unsigned-ipa`** (file `.zip`).
4. Giải nén → được **`TrekkingFlow-unsigned.ipa`**.

## Bước 3 — Cài bằng Sideloadly (Windows)

1. Cài **iTunes** và **iCloud** bản tải từ trang Apple (**không** dùng bản Microsoft Store) — Sideloadly cần driver của chúng. Tải Sideloadly tại <https://sideloadly.io>.
2. Cắm cáp iPhone vào PC → trên iPhone bấm **Tin cậy máy tính này** và nhập mã mở khóa.
3. Mở Sideloadly:
   - Ô *iDevice*: chọn iPhone của bạn.
   - Kéo file `TrekkingFlow-unsigned.ipa` vào cửa sổ.
   - Ô *Apple account*: nhập Apple ID (nên dùng một Apple ID phụ). Mật khẩu chỉ được gửi tới Apple để ký app.
   - Bấm **Start**. Nếu Apple ID bật xác thực 2 lớp, nhập mã gửi về máy.
4. Đợi dòng **Done**.

## Bước 4 — Bật Chế độ nhà phát triển & Tin cậy (trên iPhone)

1. **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển** → bật → **Khởi động lại** → sau khi mở máy bấm **Bật** để xác nhận.
   (Mục này chỉ xuất hiện sau khi đã cài 1 app sideload, iOS 16 trở lên.)
2. **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** → mục *Ứng dụng nhà phát triển* chọn Apple ID của bạn → **Tin cậy "…"** → **Tin cậy**.
3. Mở **Trekking Flow**. Lần đầu app sẽ hỏi quyền Vị trí, Bluetooth (khi chọn kênh BLE), Thông báo (khi có cảnh báo đầu tiên), Camera (khi quét QR) → chọn **Cho phép**.

## Bước 5 — Gia hạn sau 7 ngày

App ký bằng Apple ID miễn phí **hết hạn sau 7 ngày** (mở lên sẽ bị thoát ngay). Khi đó cắm cáp và chạy lại Bước 3 với cùng file `.ipa` — dữ liệu chuyến đi trong app vẫn giữ nguyên. Apple ID miễn phí chỉ cho tối đa **3 app sideload** cùng lúc.

---

## Thử được gì khi chỉ có 1 iPhone?

| Chức năng | Một iPhone tự thử được? |
|---|---|
| Giả lập 16 người, bản đồ, GPX, T1→T4 | ✅ |
| GPS thật, la bàn, chế độ ngoài nắng | ✅ |
| Thông báo cảnh báo đội hình: **Tạo đoàn** (thành Leader) → màn Đội hình bấm **Giả lập tụt #12** → iPhone rung + hiện thông báo | ✅ |
| Còi SOS khi **người khác** phát SOS | ❌ cần máy thứ 2 (máy tự phát SOS sẽ không tự hú còi chính mình) |
| Nạp `.gpx`/`.mbtiles` từ app Tệp, xuất log JSON (xem trong *Tệp → Trên iPhone → Trekking Flow → exports*) | ✅ |
| BLE mesh | ❌ cần **ít nhất 2 máy** (iPhone + iPhone, hoặc iPhone + Android). Lưu ý: iPhone khóa màn hình gần như vô hình với máy Android |
| LoRa Meshtastic | ✅ nếu có 1 cục Meshtastic (Heltec V3, T-Beam…) |
