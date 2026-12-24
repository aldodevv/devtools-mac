# DevTools

Satu aplikasi menu bar untuk mengontrol Mac. Native Swift, macOS 26 ke atas.

    ./scripts/build.sh            # build/DevTools.app
    ./scripts/build.sh install    # pindahkan ke /Applications dan buka
    ./scripts/dmg.sh              # dist/DevTools-<versi>.dmg, versi dari Info.plist
    ./scripts/dmg.sh 0.3.0        # naikkan versi dulu, lalu buat DMG
    . scripts/env.sh && swift test

DMG ditandatangani dengan sertifikat Apple Development dan tidak dinotarisasi. Di Mac lain macOS akan memblokirnya sampai diizinkan di Privacy & Security.

`scripts/env.sh` mengunci toolchain Xcode standar, karena iXGuard di Mac ini mengambil alih `clang`.

## Struktur

- `Sources/DevToolsCore`: logika murni yang diuji (kipas, clipboard, uninstaller, energi, parser, aturan apa yang boleh dihapus)
- `Sources/CShim`: SMC, energi proses, ukuran folder
- `Sources/FanHelper`: helper root, hanya bisa mengatur kipas di dalam rentang hardware
- `Sources/NowPlayingHelper`: library kecil yang membaca lagu yang sedang diputar
- `Sources/DevTools`: aplikasi (`Model`, `UI`, `Island`)

Build debug punya `--snapshot <folder>` (render semua halaman ke PNG) dan `--selftest` (baca data asli tanpa mengubah apa pun).

Hasil bedah Vorssaint: [docs/vorssaint.md](docs/vorssaint.md)
