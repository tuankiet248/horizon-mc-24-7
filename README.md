# Horizon Minecraft 26.3 Server — 24/7 Vô Hạn Phút trên Public GitHub

## Quản lý máy chủ binbeo

Nhấp đúp **`Quan-Ly-Server.cmd`** (hoặc shortcut **`Quan ly Server Binbeo`** trên Desktop) để mở bảng quản lý tiếng Việt tại **http://127.0.0.1:8765**.

- Xem địa chỉ vào game, trạng thái Minecraft thực tế, số người chơi và thời điểm sao lưu world.
- Bật, tắt, khởi động lại; khi tắt sẽ lưu world và ngừng tự động bật lại.
- Sửa tên máy chủ, OP, danh sách bạn bè, số người chơi, chế độ chơi và độ khó. **Lưu cài đặt**, rồi **Khởi động lại** để áp dụng vào world hiện tại.
- Mở nhanh nhật ký GitHub Actions, bản sao lưu và tunnel playit.

Bảng quản lý chạy trên máy Windows này bằng Python có sẵn, dùng đăng nhập GitHub của Git Credential Manager. Token không được gửi tới trình duyệt. Đóng bảng quản lý không tắt máy chủ trên GitHub. Các trường OP và bạn bè phản ánh danh sách cấu hình áp dụng khi khởi động; thay đổi thủ công trong game không tự đồng bộ ngược về bảng này.

---

Bộ repo tự động vận hành **`horizon-server`** ([`horizon-rust/horizon`](https://github.com/horizon-rust/horizon) — dedicated server Minecraft Java Edition **26.3** viết bằng **Rust**, không tốn JVM khi chạy game, hỗ trợ cả **Vanilla 26.3 client** và **Horizon client**) chạy **24/7 không giới hạn số phút/tháng** trên **Public GitHub Repository**.

---

## Cơ chế Vô Hạn Giờ (Public Repo Hardened)

| Thành phần | Thiết kế cho Public Repo (0 giới hạn phút/tháng) |
| --- | --- |
| **Quota giờ chạy** | Chạy ở chế độ **Public Repo** -> GitHub Actions cấp **vô hạn số phút miễn phí** mỗi tháng trên máy `ubuntu-latest` (**4 vCPU, 16 GB RAM, SSD**). Nếu lỡ để Private, bước `preflight` sẽ cảnh báo ngay và script `deploy_public_github.ps1` tự chuyển sang Public. |
| **Tối đa hóa chu kỳ (`350 phút` = 5h50p)** | Đẩy sát trần cứng 6 tiếng (`360 phút`) của GitHub VM. Từ chu kỳ 2 trở đi, workflow phát hiện đã có cache `resources-26.3.tar.zst.enc` nên **bỏ qua hẳn bước cài Java 25**, khởi động lại binary Rust chỉ mất **~12–15 giây**. |
| **Chống lộ IP / Seed / Save trên Public Repo** | Toàn bộ world, `server.toml`, `ops.json`, `whitelist.json` và cả thư mục `logs/` đều được nén `zstd` + **mã hóa OpenSSL AES-256-CBC (PBKDF2)** bằng `STATE_PASSPHRASE` trước khi lưu lên GitHub Releases. Log public trên tab Actions chỉ in chỉ số `TPS/MSPT/RAM`, tuyệt đối **không** in địa chỉ `playit.gg`, không in IP người chơi hay seed. |
| **Chống cướp nick OP ở chế độ Offline (`MC_WHITELIST=auto`)** | Khi `MC_ONLINE_MODE=false` và có khai báo `MC_OP_PLAYERS`, server tự bật `whitelist = true` để chặn người lạ quét cổng vào bằng tên OP. |
| **Tự dọn sạch lịch sử Actions** | Sau mỗi lần chuyển node 350 phút, hệ thống tự xóa các log run cũ (chỉ giữ 10 bản gần nhất) để repo chạy xuyên tháng/năm không bị rác. |

---

## Cách 1: Triển khai tự động bằng 1 lệnh PowerShell (Khuyên dùng trên Windows)

1. **Chuẩn bị 2 mã:**
   - **`PLAYIT_SECRET`**: Vào [playit.gg](https://playit.gg/) -> **Agents -> Add Agent -> Docker / Linux CLI** lấy Secret Key, và tạo tunnel **Minecraft Java (TCP)** trỏ về `127.0.0.1:25565`.
   - **`GH_PAT`**: Vào GitHub **Settings -> Developer settings -> Personal access tokens -> Fine-grained tokens -> Generate new token** (hoặc Classic token tích `repo` + `workflow`). Nếu dùng Fine-grained token để script tự tạo repo mới, chọn *All repositories* và bật **Administration: Read & write**, **Contents: Read & write**, **Actions: Read & write**, **Variables: Read & write**.
2. **Chạy script triển khai:**
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\deploy_public_github.ps1
   ```
   Script sẽ tự động:
   - Tạo **Public Repository** (hoặc chuyển repo đang Private sang **Public** để mở khóa vô hạn phút Actions).
   - Sinh ngẫu nhiên mật khẩu mã hóa mạnh `STATE_PASSPHRASE` và lưu bản sao an toàn tại `.local-secrets.txt` trên máy bạn.
   - Push toàn bộ code lên nhánh `main` (không lưu token vào `.git/config`).
   - Mở sẵn trang Secrets để bạn dán 3 biến (`PLAYIT_SECRET`, `STATE_PASSPHRASE`, `GH_PAT`), nhấn `Enter` là **kích hoạt server chạy 24/7 ngay lập tức**.

---

## Cách 2: Cài thủ công trên GitHub Web

1. Tạo một repository mới trên GitHub, chọn **Public** (**bắt buộc chọn Public** để có vô hạn phút GitHub Actions).
2. Push thư mục này lên nhánh `main`:
   ```powershell
   git add -A
   git commit -m "Deploy Public Unlimited 24/7 Horizon Server"
   git remote add origin https://github.com/<USERNAME>/<PUBLIC_REPO>.git
   git push -u origin main
   ```
3. Vào **Settings -> Secrets and variables -> Actions**:
   - Tab **Secrets** (3 biến bắt buộc):
     - `PLAYIT_SECRET`: Secret Key từ `playit.gg`.
     - `STATE_PASSPHRASE`: Mật khẩu tự đặt (>= 16 ký tự) để mã hóa AES-256 world save.
     - `GH_PAT`: Personal Access Token có quyền `Actions: Read & write` + `Contents: Read & write`.
   - Tab **Variables** (tùy chọn):
     - `MC_OP_PLAYERS`: Tên người chơi làm OP (vd: `Steve`).
     - `MC_PLAYERS`: Tên bạn bè được vào whitelist (cách nhau dấu phẩy, vd: `Alex,Herobrine`).
     - `MC_ONLINE_MODE`: `false` (mặc định) hoặc `true` (chỉ tài khoản Microsoft bản quyền).
     - `MC_WHITELIST`: `auto` (mặc định), `true`, hoặc `false`.
4. Mở tab **Actions -> Horizon Minecraft 24-7 Node -> Run workflow -> `action: start` (`350` phút)**.

---

## Điều khiển khi đang chạy

- **Dừng server an toàn (lưu toàn bộ đồ & chunk):**
  1. Đặt Variable `SERVER_ENABLED` = `false` (để cron watchdog 30 phút không tự bật lại).
  2. Vào **Actions -> Horizon Minecraft 24-7 Node -> Run workflow -> chọn `action: stop`**.
- **Mở lại server:** Đổi `SERVER_ENABLED` = `true` rồi chạy `action: start`.
