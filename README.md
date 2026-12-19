# Capture

Vlastní editor RAW fotek pro macOS (Intel, macOS 12 Monterey a novější).

## Stažení a spuštění

1. Otevři [Releases](../../releases/latest) a stáhni `Capture.zip`.
2. Rozbal ho a přesuň `Capture.app` do složky Aplikace.
3. Poprvé: klikni na aplikaci **pravým tlačítkem → Otevřít → Otevřít**.
   (Aplikace není podepsaná u Applu, proto to macOS jednou ověřuje.)

## Co umí (verze 0.1)

- Otevření složky s fotkami, pás náhledů dole (⌘← / ⌘→ přepíná fotky)
- RAW: Apple RAW engine, při neúspěchu automaticky LibRaw (Fujifilm RAF včetně X-Trans)
- Expozice, jas, kontrast, světla, stíny, teplota a tónování, sytost, živost, křivka
- Doostření a redukce šumu
- Ořez s poměry stran, rovnání horizontu, otáčení o 90°
- Histogram s indikací přepalů
- Před / po a dělené porovnání (⌘Y, ⇧⌘Y)
- Zpět / znovu (⌘Z, ⇧⌘Z), kopírování úprav mezi fotkami (⇧⌘C, ⇧⌘V)
- Export JPEG / TIFF 8 nebo 16 bit, sRGB / Display P3 / Adobe RGB, s EXIF

Originál se nikdy nemění. Úpravy se ukládají do
`~/Library/Application Support/Capture/Edits/`.

## Sestavení

Aplikaci sestavuje GitHub Actions (`.github/workflows/build.yml`) na Intel Macu
skriptem `scripts/build.sh`. Každá změna v `main` vytvoří nové vydání.
