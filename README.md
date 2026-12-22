# STools Distribution (AutoCAD & ZWCAD 2026)

## Cài đặt nhanh (khuyên dùng: SToolsSetup.exe)
1. Tải file `SToolsSetup.exe` (hoặc `install.bat`) từ bản phát hành này.
2. Đóng hoàn toàn AutoCAD và ZWCAD (hoặc bấm **Close CAD** trực tiếp trên giao diện app).
3. Chạy `SToolsSetup.exe` để chọn cài đặt / cập nhật / thêm-xóa lệnh / gỡ cài đặt.

Tool sẽ tự động tải bản mới nhất về `C:\STools\` (AutoCAD) và `C:\STools_ZWCAD\` (ZWCAD 2026), cấu hình `acaddoc.lsp` / `zwcaddoc.lsp`, và tự động cập nhật ở những lần mở CAD tiếp theo.

## Gỡ cài đặt
Mở `SToolsSetup.exe` (hoặc mục **STools** trong Windows Settings → Apps) để chọn **Uninstall All**, hoặc chạy `uninstall.bat` để xóa `C:\STools\`, `C:\STools_ZWCAD\` và dọn cấu hình Registry / `acaddoc.lsp` / `zwcaddoc.lsp` mà không làm ảnh hưởng code LISP gốc của bạn.