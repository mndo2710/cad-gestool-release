# STools Distribution (AutoCAD & ZWCAD 2026)

## Cài đặt nhanh (không cần token, không cần Git)
1. Tải file `install.bat` từ repository này.
2. Đóng hoàn toàn AutoCAD và ZWCAD (nếu đang mở).
3. Chạy `install.bat`.

Tool sẽ tự động tải bản mới nhất về `C:\STools\` (AutoCAD) và `C:\STools_ZWCAD\` (ZWCAD 2026), cấu hình `acaddoc.lsp` / `zwcaddoc.lsp`, và tự động cập nhật ở những lần mở CAD tiếp theo.

## Gỡ cài đặt
Chạy `uninstall.bat` để xóa `C:\STools\`, `C:\STools_ZWCAD\` và dọn cấu hình Registry / `acaddoc.lsp` / `zwcaddoc.lsp` mà không làm ảnh hưởng code LISP gốc của bạn.