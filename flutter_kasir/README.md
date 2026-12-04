# ATAYATOKO Kasir — Aplikasi Desktop Windows (Flutter)

Aplikasi kasir desktop Windows offline-first berbasis Flutter + SQLite yang terhubung dengan backend Next.js AtayaToko (`/api/pos/*`).

## Fitur Utama
- **Offline-First (SQLite):** Katalog produk, multi-satuan, harga grosir bertingkat, dan antrean transaksi tersimpan di `%APPDATA%` sehingga kasir tetap berjalan saat internet mati.
- **Sync Otomatis & Manual (`F5`):** Mengirim antrean transaksi offline dengan `idempotency` (anti-dobel order) dan menarik katalog terbaru.
- **Scan Barcode & Shortcut Keyboard:** `F1` / `F2` fokus cari/barcode, `F5` sync, `F8` bayar tunai, `F9` bayar QRIS.
- **Silent Print Struk Thermal (58mm / 80mm):** Pilih printer Windows default dan cetak struk tanpa popup dialog print browser.

## Cara Build `.exe` di PC Windows
1. Pastikan **Flutter SDK** dan **Visual Studio (Desktop development with C++)** sudah terpasang.
2. Buka terminal di folder `flutter_kasir/`:
   ```bat
   flutter create --platforms=windows .
   flutter pub get
   flutter build windows --release
   ```
3. Hasil portable `.exe` berada di:
   `build\windows\x64\runner\Release\atayatoko_kasir.exe`
4. *(Opsional)* Untuk membuat installer `ATAYATOKO-Kasir-Setup-1.0.0.exe`, pasang **Inno Setup 6** lalu compile `installer\atayatoko_kasir.iss`.

## Cara Build Otomatis via GitHub Actions
Workflow `.github/workflows/build-kasir-windows.yml` otomatis membangun aplikasi Windows setiap kali ada perubahan di folder `flutter_kasir/`, atau bisa dijalankan manual dari tab **Actions -> Build ATAYATOKO Kasir Windows (.exe) -> Run workflow**, lalu unduh hasilnya di bagian **Artifacts**.

