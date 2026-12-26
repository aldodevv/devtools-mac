# Bedah Vorssaint 3.4.4

Diperiksa dari bundle di `/Applications` (Info.plist, entitlement, framework, nama simbol) dan proses yang sedang berjalan. Tidak ada kode yang disalin.

## Temuan

- Native Swift, SwiftUI + AppKit, satu proses menu bar. Bundle 86 MB, 78 MB di antaranya satu binary.
- Sekitar 65 fitur, 15 bahasa. Framework berat (AVFoundation, ScreenCaptureKit, Vision, Metal, EventKit, CoreBluetooth) ikut ditautkan di binary utama.
- Kipas: helper root terpisah lewat LaunchDaemon + XPC, menulis ke AppleSMC.
- Musik: `now-playing.pl` + dylib untuk membaca MediaRemote yang dibatasi macOS.
- API privat: SkyLight, DisplayServices, CoreBrightness, MultitouchSupport.

## Yang dibuat berbeda di DevTools

| Hal | Vorssaint | DevTools |
|---|---|---|
| Fitur mati | Tetap di daftar panjang | Tidak membuat timer, tap, atau observer |
| Statistik | "Checks on an interval" | Dibaca hanya saat ada tampilan yang memakainya |
| Input | Banyak service mouse/keyboard | Satu event tap, hanya jenis event yang diperlukan, di thread sendiri |
| Remap tombol | Super key di aplikasi | `hidutil`, dikerjakan macOS |
| Musik | Helper Perl + MediaRemote | Cara yang sama dengan library sendiri (satu file kecil); hanya jalan kalau island menyala |
| Jendela | - | Dibangun saat dibuka, dibuang saat ditutup |
| Pengelompokan | 8 grup, ±65 baris | 26 halaman dalam 9 grup; bagian yang tidak dipasang hilang dari sidebar |

## Status fitur

**Ada:** monitor CPU/GPU/memori/jaringan/disk/daya, suhu, kipas (manual dan kurva), baterai per app, proses, port, storage + cleaner + uninstaller dalam satu halaman, Homebrew, riwayat clipboard 10 item, tempel tanpa format, bersihkan URL, Dynamic Island (musik, timer, shelf, clipboard, statistik, info charger), pengaturan keyboard, remap, snippet, debounce, proteksi ⌘Q, balik arah scroll, tombol samping mouse, tata letak jendela, keep awake, mode gelap, mute mic, OCR layar, color picker, mode bersih-bersih, eject.

**Ditambah di 0.2:** pasang/lepas fitur, peringatan app boros baterai (hitung mundur, lalu dijeda sampai dicas), volume dan output per app, Bluetooth otomatis, window switcher, editor config dengan pemeriksaan dan muat ulang shell, brankas password (Secure Enclave), pengaturan OCR, daftar shortcut dengan deteksi bentrok, pengaturan island, tema dan Liquid Glass.

**Ditambah setelah 0.2:** Dev Cleanup (build, paket, cache, simulator, versi SDK), kipas Auto cool di atas suhu pilihan, peringatan panas yang menyebut app penyebabnya, server lokal (buka, restart, hentikan), pin dan perapih teks di clipboard, mode di panel dan klik kanan ikon menu bar, screenshot dan perekam layar, jadwal + build + lirik di island.

**Belum ada:** preview di Dock, brightness monitor eksternal, smooth scrolling, notifikasi di island, pemantau AI agent, update app di luar Homebrew, radial menu, kompresi media, pilihan bahasa, aturan switcher per app.

**Batasan:** AutoFill password bawaan macOS butuh provisioning profile Apple, jadi pengisian dilakukan dengan mengetik lewat shortcut. Melepas fitur menghentikan kerjanya dan menghapus datanya, tetapi kodenya tetap di dalam app (seluruh app 4,5 MB).
